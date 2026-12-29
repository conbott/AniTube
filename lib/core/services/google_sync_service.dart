import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../../providers/bookmark_provider.dart';
import '../../providers/history_provider.dart';
import 'storage_service.dart';
import 'appwrite_sync_service.dart';

class GoogleSignInResult {
  final String email;
  final String displayName;
  final String refreshToken;
  final String accessToken;

  const GoogleSignInResult({
    required this.email,
    required this.displayName,
    required this.refreshToken,
    required this.accessToken,
  });
}

/// Optional Google Account Cloud Sync backed by Google Drive `appDataFolder`
/// (OAuth 2.0 PKCE loopback) plus a durable local user-folder snapshot mirror.
/// Merging is strictly non-destructive (appends bookmarks/history without overwriting).
class GoogleSyncService {
  static const String _syncFileName = 'anitube_cloud_sync_v1.json';
  static const String _scopes =
      'https://www.googleapis.com/auth/drive.appdata https://www.googleapis.com/auth/userinfo.email https://www.googleapis.com/auth/userinfo.profile';

  final StorageService _storage;
  final http.Client _client;
  String? _cachedAccessToken;
  DateTime? _tokenExpiry;
  HttpServer? _pendingOAuthServer;
  StreamSubscription<HttpRequest>? _pendingOAuthSub;
  Completer<String?>? _pendingOAuthCompleter;

  @visibleForTesting
  Future<void> Function(String url)? debugLaunchExternalBrowser;

  /// Immediately cancels any pending desktop loopback Google OAuth flow,
  /// closing the local HTTP server and completing the pending future with `null`.
  Future<void> cancelPendingOAuth() async {
    final completer = _pendingOAuthCompleter;
    _pendingOAuthCompleter = null;
    final sub = _pendingOAuthSub;
    _pendingOAuthSub = null;
    final srv = _pendingOAuthServer;
    _pendingOAuthServer = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete(null);
    }
    try {
      await sub?.cancel();
    } catch (_) {}
    try {
      await srv?.close(force: true);
    } catch (_) {}
  }

  /// Shared across all provider instances so state changes batch cleanly into at
  /// most one background cloud sync every 5 minutes, only when data actually changed.
  static const Duration autoSyncInterval = Duration(minutes: 5);
  static final ValueNotifier<bool> pendingChangesNotifier = ValueNotifier<bool>(false);
  static Timer? _sharedBatchTimer;
  static DateTime? _lastLocalSnapshotAt;
  static bool _didCloudSyncThisSession = false;
  static Future<bool>? _inFlightSync;
  static BookmarkProvider? _attachedBookmarks;
  static HistoryProvider? _attachedHistory;

  static void attachProviders({
    BookmarkProvider? bookmarks,
    HistoryProvider? history,
  }) {
    if (bookmarks != null) _attachedBookmarks = bookmarks;
    if (history != null) _attachedHistory = history;
  }

  static void resetSessionSyncState() {
    _didCloudSyncThisSession = false;
    _sharedBatchTimer?.cancel();
    _sharedBatchTimer = null;
  }

  GoogleSyncService(this._storage, {http.Client? client})
      : _client = client ?? http.Client();

  static File _localSnapshotFile() {
    final base = Platform.environment['LOCALAPPDATA'] ??
        Platform.environment['HOME'] ??
        Directory.systemTemp.path;
    return File('$base${Platform.pathSeparator}AniTube${Platform.pathSeparator}$_syncFileName');
  }

  /// Writes a durable snapshot to `%LOCALAPPDATA%\AniTube\anitube_cloud_sync_v1.json`
  /// AND to any user-configured Cloud Sync Folder (OneDrive, Google Drive Desktop, etc.).
  Future<void> writeLocalSnapshot() async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;
    try {
      final jsonStr = _storage.exportBackupJson();
      final f = _localSnapshotFile();
      await f.parent.create(recursive: true);
      await f.writeAsString(jsonStr);

      final customDir = _storage.loadProfile().customSyncDir;
      if (customDir != null && customDir.trim().isNotEmpty) {
        final cf = File('${customDir.trim()}${Platform.pathSeparator}$_syncFileName');
        await cf.parent.create(recursive: true);
        await cf.writeAsString(jsonStr);
      }
    } catch (_) {}
  }

  /// Auto-detects user cloud-synced desktop folders (Google Drive, OneDrive, Dropbox, Documents).
  static List<String> discoverSyncedFolders() {
    final home = Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? '';
    if (home.isEmpty) return const [];
    final sep = Platform.pathSeparator;
    final candidates = <String>[
      if (Platform.environment['OneDrive'] != null)
        '${Platform.environment['OneDrive']}${sep}AniTube Sync',
      '$home${sep}Google Drive${sep}AniTube Sync',
      '$home${sep}My Drive${sep}AniTube Sync',
      '$home${sep}OneDrive${sep}AniTube Sync',
      '$home${sep}Dropbox${sep}AniTube Sync',
      '$home${sep}Documents${sep}AniTube Sync',
    ];
    final existing = <String>[];
    final seen = <String>{};
    for (final c in candidates) {
      final parent = Directory(c).parent;
      if (parent.existsSync() && seen.add(c)) {
        existing.add(c);
      }
    }
    return existing;
  }

  /// Two-way non-destructive merge with the configured Sync Folder (zero login required).
  Future<bool> syncCustomFolderNow() async {
    final customDir = _storage.loadProfile().customSyncDir;
    if (customDir == null || customDir.trim().isEmpty) return false;
    try {
      final cf = File('${customDir.trim()}${Platform.pathSeparator}$_syncFileName');
      await cf.parent.create(recursive: true);
      if (await cf.exists()) {
        final raw = await cf.readAsString();
        if (raw.trim().isNotEmpty) {
          await _storage.mergeBackupJson(raw);
        }
      }
      await cf.writeAsString(_storage.exportBackupJson());
      final updated = _storage.loadProfile().copyWith(
            lastCloudSyncIso: DateTime.now().toIso8601String(),
          );
      await _storage.saveProfile(updated);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Restores any missing entries from custom sync folder or `%LOCALAPPDATA%\AniTube\anitube_cloud_sync_v1.json`
  /// by append-merging without overwriting current local entries.
  Future<bool> mergeFromLocalSnapshot() async {
    bool merged = false;
    try {
      final customDir = _storage.loadProfile().customSyncDir;
      if (customDir != null && customDir.trim().isNotEmpty) {
        final cf = File('${customDir.trim()}${Platform.pathSeparator}$_syncFileName');
        if (await cf.exists()) {
          final raw = await cf.readAsString();
          if (raw.trim().isNotEmpty && await _storage.mergeBackupJson(raw)) {
            merged = true;
          }
        }
      }
      final f = _localSnapshotFile();
      if (await f.exists()) {
        final raw = await f.readAsString();
        if (raw.trim().isNotEmpty && await _storage.mergeBackupJson(raw)) {
          merged = true;
        }
      }
    } catch (_) {}
    return merged;
  }

  static String _randomUrlSafe(int length) {
    const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~';
    final rng = Random.secure();
    return List.generate(length, (_) => chars[rng.nextInt(chars.length)]).join();
  }

  static String _pkceChallenge(String verifier) {
    final digest = sha256.convert(utf8.encode(verifier));
    return base64UrlEncode(digest.bytes).replaceAll('=', '');
  }

  /// Opens the user's browser for standard Google OAuth 2.0 PKCE loopback login
  /// using a Desktop/Installed-App OAuth Client ID and exchanges tokens.
  /// Returns `null` when cancelled via [cancelPendingOAuth] or timed out.
  Future<GoogleSignInResult?> signInWithLoopback({
    required String clientId,
    String? clientSecret,
    Duration timeout = const Duration(minutes: 2),
  }) async {
    final trimmedId = clientId.trim();
    if (trimmedId.isEmpty) {
      throw ArgumentError('A Google OAuth Desktop Client ID is required.');
    }

    await cancelPendingOAuth();

    final verifier = _randomUrlSafe(64);
    final challenge = _pkceChallenge(verifier);
    final state = _randomUrlSafe(24);

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final redirectUri = 'http://127.0.0.1:${server.port}/oauth2callback';
    final completer = Completer<String?>();
    late final StreamSubscription<HttpRequest> sub;
    _pendingOAuthServer = server;
    _pendingOAuthCompleter = completer;

    sub = server.listen(
      (HttpRequest req) async {
        final qState = req.uri.queryParameters['state'];
        final qCode = req.uri.queryParameters['code'];
        final qErr = req.uri.queryParameters['error'];

        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.html;
        req.response.write(
          qCode != null && qState == state
              ? '<html><body style="background:#0C0C0C;color:#CCFF00;font-family:sans-serif;text-align:center;padding:60px;"><h2>AniTube Connected!</h2><p style="color:#fff;">You can close this tab and return to AniTube.</p></body></html>'
              : '<html><body style="background:#0C0C0C;color:#ff5555;font-family:sans-serif;text-align:center;padding:60px;"><h2>Sign-in Cancelled or Failed</h2><p>${qErr ?? "Invalid state"}</p></body></html>',
        );
        await req.response.close();

        if (req.uri.path.contains('favicon')) return;
        if (completer.isCompleted) return;
        if (qErr != null) {
          completer.completeError(Exception('Google OAuth error: $qErr'));
        } else if (qCode == null || qState != state) {
          completer.completeError(Exception('Missing auth code'));
        } else {
          completer.complete(qCode);
        }
      },
      onError: (_) {
        if (!completer.isCompleted) completer.complete(null);
      },
      onDone: () {
        if (!completer.isCompleted) completer.complete(null);
      },
    );
    _pendingOAuthSub = sub;

    try {
      final authUri = Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
        'client_id': trimmedId,
        'redirect_uri': redirectUri,
        'response_type': 'code',
        'scope': _scopes,
        'code_challenge': challenge,
        'code_challenge_method': 'S256',
        'access_type': 'offline',
        'prompt': 'select_account consent',
        'state': state,
      });

      final launcher = debugLaunchExternalBrowser ?? _launchExternalBrowser;
      await launcher(authUri.toString());

      String? code;
      try {
        code = await completer.future.timeout(timeout);
      } on TimeoutException {
        return null;
      }
      if (code == null || code.isEmpty) return null;

      final tokenBody = <String, String>{
        'client_id': trimmedId,
        'code': code,
        'code_verifier': verifier,
        'grant_type': 'authorization_code',
        'redirect_uri': redirectUri,
        if (clientSecret != null && clientSecret.isNotEmpty) 'client_secret': clientSecret,
      };

      final tokenRes = await _client
          .post(Uri.https('oauth2.googleapis.com', '/token'), body: tokenBody)
          .timeout(const Duration(seconds: 15));
      if (tokenRes.statusCode != 200) {
        throw Exception('Token exchange failed (${tokenRes.statusCode}): ${tokenRes.body}');
      }
      final tokJson = jsonDecode(tokenRes.body) as Map<String, dynamic>;
      final accessToken = tokJson['access_token'] as String? ?? '';
      final refreshToken = tokJson['refresh_token'] as String? ?? '';
      final expiresIn = tokJson['expires_in'] as int? ?? 3600;
      _cachedAccessToken = accessToken;
      _tokenExpiry = DateTime.now().add(Duration(seconds: expiresIn - 60));

      final userRes = await _client.get(
        Uri.https('www.googleapis.com', '/oauth2/v2/userinfo'),
        headers: {'Authorization': 'Bearer $accessToken'},
      ).timeout(const Duration(seconds: 10));
      final userJson = userRes.statusCode == 200
          ? jsonDecode(userRes.body) as Map<String, dynamic>
          : const <String, dynamic>{};

      return GoogleSignInResult(
        email: (userJson['email'] as String?) ?? 'Google Account',
        displayName: (userJson['name'] as String?) ?? 'AniTube User',
        refreshToken: refreshToken.isNotEmpty ? refreshToken : accessToken,
        accessToken: accessToken,
      );
    } finally {
      if (identical(_pendingOAuthCompleter, completer)) {
        _pendingOAuthCompleter = null;
      }
      if (identical(_pendingOAuthSub, sub)) {
        _pendingOAuthSub = null;
      }
      if (identical(_pendingOAuthServer, server)) {
        _pendingOAuthServer = null;
      }
      try {
        await sub.cancel();
      } catch (_) {}
      try {
        await server.close(force: true);
      } catch (_) {}
    }
  }

  static Future<void> _launchExternalBrowser(String url) async {
    if (Platform.isWindows) {
      // IMPORTANT: Never use `cmd /c start "" <url>` because cmd.exe truncates URLs at the first `&`
      // (causing Google OAuth Error 400: Missing required parameter: response_type).
      await Process.start('rundll32', ['url.dll,FileProtocolHandler', url]);
    } else if (Platform.isMacOS) {
      await Process.start('open', [url]);
    } else if (Platform.isLinux) {
      await Process.start('xdg-open', [url]);
    }
  }

  Future<String?> _getValidAccessToken() async {
    if (_cachedAccessToken != null &&
        _tokenExpiry != null &&
        DateTime.now().isBefore(_tokenExpiry!)) {
      return _cachedAccessToken;
    }
    final profile = _storage.loadProfile();
    final clientId = profile.googleClientId;
    final refresh = profile.googleRefreshToken;
    if (clientId == null ||
        clientId.isEmpty ||
        refresh == null ||
        refresh.isEmpty ||
        refresh == 'appwrite') {
      return null;
    }
    try {
      final res = await _client.post(
        Uri.https('oauth2.googleapis.com', '/token'),
        body: {
          'client_id': clientId,
          'refresh_token': refresh,
          'grant_type': 'refresh_token',
        },
      ).timeout(const Duration(seconds: 12));
      if (res.statusCode == 200) {
        final j = jsonDecode(res.body) as Map<String, dynamic>;
        _cachedAccessToken = j['access_token'] as String?;
        final exp = j['expires_in'] as int? ?? 3600;
        _tokenExpiry = DateTime.now().add(Duration(seconds: exp - 60));
        return _cachedAccessToken;
      }
    } catch (_) {}
    return null;
  }

  /// Updates [pendingChangesNotifier] and schedules a quiet background sync ONLY when
  /// syncable state differs from the last synced snapshot, batched every 5 minutes.
  void scheduleAutoSync() {
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;
    final now = DateTime.now();
    if (_lastLocalSnapshotAt == null ||
        now.difference(_lastLocalSnapshotAt!) >= const Duration(seconds: 30)) {
      _lastLocalSnapshotAt = now;
      unawaited(writeLocalSnapshot());
    }

    final profile = _storage.loadProfile();
    if (!profile.isGoogleSignedIn) {
      pendingChangesNotifier.value = false;
      return;
    }

    final currentSig = _storage.computeSyncStateSignature();
    final lastSyncedSig = _storage.loadLastSyncedCloudSignature();
    if (lastSyncedSig != null && currentSig == lastSyncedSig) {
      pendingChangesNotifier.value = false;
      return;
    }

    pendingChangesNotifier.value = true;
    if (_sharedBatchTimer != null && _sharedBatchTimer!.isActive) {
      return; // Keep the existing 5-minute batch window running
    }
    _sharedBatchTimer = Timer(autoSyncInterval, () {
      _sharedBatchTimer = null;
      unawaited(syncBidirectional(force: true));
    });
  }

  /// Shared bidirectional cloud sync:
  /// pull remote state -> merge per-item with local state -> persist merged state
  /// locally and refresh Providers immediately -> push back to cloud only if
  /// merged state differs from remote.
  Future<bool> syncBidirectional({
    bool force = false,
    BookmarkProvider? bookmarkProvider,
    HistoryProvider? historyProvider,
    VoidCallback? onMerged,
  }) {
    final active = _inFlightSync;
    if (active != null) return active;

    final future = _runSyncBidirectional(
      force: force,
      bookmarkProvider: bookmarkProvider,
      historyProvider: historyProvider,
      onMerged: onMerged,
    );
    _inFlightSync = future;
    future.whenComplete(() {
      if (identical(_inFlightSync, future)) {
        _inFlightSync = null;
      }
    });
    return future;
  }

  Future<bool> _runSyncBidirectional({
    bool force = false,
    BookmarkProvider? bookmarkProvider,
    HistoryProvider? historyProvider,
    VoidCallback? onMerged,
  }) async {
    _sharedBatchTimer?.cancel();
    _sharedBatchTimer = null;
    await writeLocalSnapshot();

    final bp = bookmarkProvider ?? _attachedBookmarks;
    final hp = historyProvider ?? _attachedHistory;

    final profile = _storage.loadProfile();
    if (!profile.isGoogleSignedIn) {
      pendingChangesNotifier.value = false;
      return false;
    }

    final currentSig = _storage.computeSyncStateSignature();
    final lastSyncedSig = _storage.loadLastSyncedCloudSignature();
    if (!force &&
        _didCloudSyncThisSession &&
        lastSyncedSig != null &&
        currentSig == lastSyncedSig) {
      pendingChangesNotifier.value = false;
      return true;
    }

    if (profile.googleRefreshToken == 'appwrite') {
      final folderOk = (profile.customSyncDir ?? '').trim().isNotEmpty
          ? await syncCustomFolderNow()
          : false;
      final appwriteOk = await AppwriteSyncService.instance.syncBidirectional(
        _storage,
        force: force,
        bookmarkProvider: bp,
        historyProvider: hp,
        onMerged: onMerged,
      );
      if (appwriteOk) {
        _didCloudSyncThisSession = true;
        pendingChangesNotifier.value = false;
      }
      return appwriteOk || folderOk;
    }
    final token = await _getValidAccessToken();
    if (token == null) return false;

    try {
      // 1. Find existing sync file in Google Drive hidden appDataFolder
      final listUri = Uri.https('www.googleapis.com', '/drive/v3/files', {
        'spaces': 'appDataFolder',
        'q': "name = '$_syncFileName'",
        'fields': 'files(id, modifiedTime)',
      });
      final listRes = await _client.get(
        listUri,
        headers: {'Authorization': 'Bearer $token'},
      ).timeout(const Duration(seconds: 12));

      String? fileId;
      if (listRes.statusCode == 200) {
        final files = (jsonDecode(listRes.body)['files'] as List<dynamic>?) ?? const [];
        if (files.isNotEmpty) {
          fileId = (files.first as Map<String, dynamic>)['id'] as String?;
        }
      }

      // 2. Pull remote cloud state and merge per-item into local storage
      String? remoteExactSig;
      if (fileId != null) {
        final pullRes = await _client.get(
          Uri.https('www.googleapis.com', '/drive/v3/files/$fileId', {'alt': 'media'}),
          headers: {'Authorization': 'Bearer $token'},
        ).timeout(const Duration(seconds: 12));
        if (pullRes.statusCode == 200 && pullRes.body.trim().isNotEmpty) {
          remoteExactSig =
              StorageService.computeExactSyncStateSignatureForJson(pullRes.body);
          await _storage.mergeBackupJson(pullRes.body);
        }
      }

      // Refresh live Providers immediately after local merge.
      bp?.reload();
      hp?.reload();
      onMerged?.call();

      final mergedSig = _storage.computeSyncStateSignature();
      final mergedExactSig = _storage.computeExactSyncStateSignature();
      if (fileId != null &&
          remoteExactSig != null &&
          remoteExactSig == mergedExactSig) {
        await _storage.saveLastSyncedCloudSignature(mergedSig);
        _didCloudSyncThisSession = true;
        pendingChangesNotifier.value = false;
        return true;
      }

      // 3. Push compact backup JSON back to Google Drive appDataFolder
      final payload = _storage.exportCloudBackupJson();
      final uploadOk = await _uploadAppDataFile(token: token, existingFileId: fileId, jsonBody: payload);
      if (uploadOk) {
        await _storage.saveLastSyncedCloudSignature(mergedSig);
        _didCloudSyncThisSession = true;
        pendingChangesNotifier.value = false;
        final updated = _storage.loadProfile().copyWith(
              lastCloudSyncIso: DateTime.now().toUtc().toIso8601String(),
            );
        await _storage.saveProfile(updated);
      }
      return uploadOk;
    } catch (_) {
      return false;
    }
  }

  /// Backward-compatible alias routed through [syncBidirectional].
  Future<bool> syncNow({
    bool force = false,
    BookmarkProvider? bookmarkProvider,
    HistoryProvider? historyProvider,
    VoidCallback? onMerged,
  }) =>
      syncBidirectional(
        force: force,
        bookmarkProvider: bookmarkProvider,
        historyProvider: historyProvider,
        onMerged: onMerged,
      );

  Future<bool> _uploadAppDataFile({
    required String token,
    String? existingFileId,
    required String jsonBody,
  }) async {
    final boundary = 'anitube_sync_${DateTime.now().millisecondsSinceEpoch}';
    final meta = existingFileId == null
        ? jsonEncode({
            'name': _syncFileName,
            'parents': ['appDataFolder'],
          })
        : jsonEncode({'name': _syncFileName});

    final multipartBody = StringBuffer()
      ..write('--$boundary\r\n')
      ..write('Content-Type: application/json; charset=UTF-8\r\n\r\n')
      ..write('$meta\r\n')
      ..write('--$boundary\r\n')
      ..write('Content-Type: application/json; charset=UTF-8\r\n\r\n')
      ..write('$jsonBody\r\n')
      ..write('--$boundary--\r\n');

    final uri = existingFileId == null
        ? Uri.https('www.googleapis.com', '/upload/drive/v3/files', {'uploadType': 'multipart'})
        : Uri.https('www.googleapis.com', '/upload/drive/v3/files/$existingFileId',
            {'uploadType': 'multipart'});

    final req = http.Request(existingFileId == null ? 'POST' : 'PATCH', uri)
      ..headers['Authorization'] = 'Bearer $token'
      ..headers['Content-Type'] = 'multipart/related; boundary=$boundary'
      ..body = multipartBody.toString();

    final streamed = await _client.send(req).timeout(const Duration(seconds: 15));
    return streamed.statusCode >= 200 && streamed.statusCode < 300;
  }
}
