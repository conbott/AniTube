import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, HttpRequest, HttpServer, InternetAddress, Platform, Process;
import 'package:flutter/foundation.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../providers/bookmark_provider.dart';
import '../../providers/history_provider.dart';
import 'storage_service.dart';

/// Appwrite Cloud configuration constants.
/// Pass `--dart-define=APPWRITE_PROJECT_ID=... --dart-define=APPWRITE_ENDPOINT=...`
/// or replace the placeholder constant below directly.
class AppwriteConfig {
  static const String endpoint = String.fromEnvironment(
    'APPWRITE_ENDPOINT',
    defaultValue: 'https://cloud.appwrite.io/v1',
  );
  static const String projectId = String.fromEnvironment(
    'APPWRITE_PROJECT_ID',
    defaultValue: 'YOUR_APPWRITE_PROJECT_ID',
  );
  static const String databaseId = String.fromEnvironment(
    'APPWRITE_DATABASE_ID',
    defaultValue: 'anitube_sync',
  );
  static const String collectionId = String.fromEnvironment(
    'APPWRITE_COLLECTION_ID',
    defaultValue: 'user_backups',
  );

  static Map<String, String>? _cachedDotEnv;

  /// Reads gitignored local `.env` on desktop/dev builds when `--dart-define` wasn't passed.
  static Map<String, String> readDotEnv() {
    if (_cachedDotEnv != null) return _cachedDotEnv!;
    final map = <String, String>{};
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      _cachedDotEnv = map;
      return map;
    }
    try {
      for (final path in const ['.env', '../.env']) {
        final f = File(path);
        if (!f.existsSync()) continue;
        for (final line in f.readAsLinesSync()) {
          final clean = line.trim();
          if (clean.isEmpty || clean.startsWith('#') || !clean.contains('=')) continue;
          final idx = clean.indexOf('=');
          final k = clean.substring(0, idx).trim();
          final v = clean.substring(idx + 1).trim();
          if (k.isNotEmpty && v.isNotEmpty) map[k] = v;
        }
        if (map.isNotEmpty) break;
      }
    } catch (_) {}
    _cachedDotEnv = map;
    return map;
  }

  static String resolveEndpoint([String? customEndpoint]) {
    if (customEndpoint != null && customEndpoint.trim().isNotEmpty) {
      return customEndpoint.trim();
    }
    if (endpoint != 'https://cloud.appwrite.io/v1') {
      return endpoint;
    }
    return readDotEnv()['APPWRITE_ENDPOINT'] ?? endpoint;
  }

  static String resolveProjectId([String? customProjectId]) {
    if (customProjectId != null &&
        customProjectId.trim().isNotEmpty &&
        !customProjectId.contains('YOUR_APPWRITE_PROJECT_ID')) {
      return customProjectId.trim();
    }
    if (!projectId.contains('YOUR_APPWRITE_PROJECT_ID')) {
      return projectId;
    }
    return readDotEnv()['APPWRITE_PROJECT_ID'] ?? projectId;
  }

  static bool isConfiguredProject(String? customProjectId) {
    final pid = resolveProjectId(customProjectId);
    return pid.isNotEmpty && !pid.contains('YOUR_APPWRITE_PROJECT_ID');
  }
}

/// Manages 1-click Google OAuth & private document sync via Appwrite Cloud
/// across Windows, Android, iOS, and Web using pure-Dart Appwrite v1 REST calls
/// (no native C++ notification/ATL dependencies).
class AppwriteSyncService {
  AppwriteSyncService._({http.Client? client})
      : _client = client ?? http.Client();

  @visibleForTesting
  AppwriteSyncService.forTest({required http.Client client})
      : _client = client;

  static final AppwriteSyncService instance = AppwriteSyncService._();

  static const String _sessionPrefPrefix = 'anitube_appwrite_session_';
  static const Duration _httpTimeout = Duration(seconds: 15);

  final http.Client _client;
  String? _activeEndpoint;
  String? _activeProjectId;
  String? _sessionCookie;
  String? _cachedUserId;
  bool _didInitialPullThisSession = false;
  Future<bool>? _inFlightSync;
  HttpServer? _pendingOAuthServer;
  StreamSubscription<HttpRequest>? _pendingOAuthSub;
  Completer<Uri?>? _pendingOAuthCompleter;

  @visibleForTesting
  Future<bool> Function(String url)? debugLaunchExternalUrl;

  /// Immediately cancels any active desktop loopback OAuth sign-in flow,
  /// closing the local HTTP server and resolving the pending future with `null`.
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

  bool get isInitialized =>
      _activeEndpoint != null &&
      _activeProjectId != null &&
      AppwriteConfig.isConfiguredProject(_activeProjectId);

  String? get activeProjectId => _activeProjectId;

  String get _normalizedEndpoint {
    final raw = (_activeEndpoint ?? AppwriteConfig.endpoint).trim();
    return raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
  }

  String _sessionPrefKey(String pid) => '$_sessionPrefPrefix$pid';

  Future<void> initialize({
    String? customEndpoint,
    String? customProjectId,
  }) async {
    final ep = AppwriteConfig.resolveEndpoint(customEndpoint);
    final pid = AppwriteConfig.resolveProjectId(customProjectId);

    if (!AppwriteConfig.isConfiguredProject(pid)) {
      _activeEndpoint = null;
      _activeProjectId = null;
      _sessionCookie = null;
      return;
    }

    final changed = _activeEndpoint != ep || _activeProjectId != pid;
    _activeEndpoint = ep;
    _activeProjectId = pid;

    if (changed) {
      _sessionCookie = null;
      _cachedUserId = null;
      _didInitialPullThisSession = false;
    }

    // Load persisted Appwrite session cookie if available
    if (_sessionCookie == null) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final saved = prefs.getString(_sessionPrefKey(pid));
        if (saved != null && saved.trim().isNotEmpty) {
          _sessionCookie = saved.trim();
        }
      } catch (_) {}
    }
  }

  Map<String, String> _headers({bool includeJson = false}) {
    final pid = _activeProjectId ?? '';
    final headers = <String, String>{
      'X-Appwrite-Project': pid,
      'X-Appwrite-Response-Format': '1.6.0',
    };
    if (includeJson) {
      headers['Content-Type'] = 'application/json';
    }
    final cookieVal = _sessionCookie;
    if (cookieVal != null && cookieVal.isNotEmpty) {
      final cookieName = 'a_session_$pid';
      headers['Cookie'] = '$cookieName=$cookieVal';
      headers['X-Fallback-Cookies'] = jsonEncode({cookieName: cookieVal});
    }
    return headers;
  }

  Future<void> _saveSessionCookie(String? value) async {
    _sessionCookie = value;
    final pid = _activeProjectId;
    if (pid == null || pid.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (value == null || value.isEmpty) {
        await prefs.remove(_sessionPrefKey(pid));
      } else {
        await prefs.setString(_sessionPrefKey(pid), value);
      }
    } catch (_) {}
  }

  String? _extractSessionCookie(http.Response res, String pid) {
    // 1. Appwrite standard fallback cookies header: {"a_session_<pid>": "..."}
    final fallbackRaw = res.headers['x-fallback-cookies'];
    if (fallbackRaw != null && fallbackRaw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(fallbackRaw);
        if (decoded is Map) {
          final exact = decoded['a_session_$pid'];
          if (exact is String && exact.isNotEmpty) return exact;
          for (final entry in decoded.entries) {
            if (entry.key.toString().startsWith('a_session_') &&
                entry.value is String &&
                (entry.value as String).isNotEmpty) {
              return entry.value as String;
            }
          }
        }
      } catch (_) {}
    }

    // 2. Standard Set-Cookie header
    final setCookie = res.headers['set-cookie'];
    if (setCookie != null && setCookie.isNotEmpty) {
      final escapedPid = RegExp.escape(pid);
      final exactMatch = RegExp('a_session_$escapedPid=([^;,\\s]+)')
          .firstMatch(setCookie);
      if (exactMatch != null) return exactMatch.group(1);

      final anyMatch = RegExp(r'a_session_[^=]+=([^;,\s]+)').firstMatch(setCookie);
      if (anyMatch != null) return anyMatch.group(1);
    }

    // 3. Fallback to session JSON `secret` field
    try {
      final body = jsonDecode(res.body);
      if (body is Map) {
        final secret = body['secret']?.toString().trim();
        if (secret != null && secret.isNotEmpty) return secret;
      }
    } catch (_) {}

    return null;
  }

  /// Opens Google Account selector via Appwrite OAuth2 Token flow
  /// (`/account/tokens/oauth2/google` -> `/account/sessions/token`),
  /// handling HTTP loopback on Desktop and `appwrite-callback-<pid>://auth` on Mobile.
  Future<({String userId, String email, String? displayName})?> signInWithGoogle({
    String? customEndpoint,
    String? customProjectId,
  }) async {
    await initialize(
      customEndpoint: customEndpoint,
      customProjectId: customProjectId,
    );
    if (!isInitialized) {
      throw StateError(
        'Appwrite Project ID is not configured yet. '
        'Enter your Appwrite Project ID in Settings -> Appwrite Cloud Setup '
        '(or pass --dart-define=APPWRITE_PROJECT_ID=...).',
      );
    }

    final pid = _activeProjectId!;
    Uri? callbackUri;

    if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      callbackUri = await _runDesktopOAuthFlow(pid);
    } else if (!kIsWeb) {
      final redirect = 'appwrite-callback-$pid://auth';
      final authUrl = _buildOAuthTokenUrl(
        pid: pid,
        successUrl: redirect,
        failureUrl: '$redirect?error=oauth_failed',
      );
      final result = await FlutterWebAuth2.authenticate(
        url: authUrl.toString(),
        callbackUrlScheme: 'appwrite-callback-$pid',
      );
      callbackUri = Uri.tryParse(result);
    } else {
      final webSuccess = '${Uri.base.origin}/auth.html';
      final authUrl = _buildOAuthTokenUrl(
        pid: pid,
        successUrl: webSuccess,
        failureUrl: '${Uri.base.origin}/',
      );
      await launchUrl(authUrl, mode: LaunchMode.platformDefault);
      return null;
    }

    if (callbackUri == null) return null;

    final errorMsg = callbackUri.queryParameters['error'];
    if (errorMsg != null && errorMsg.isNotEmpty) {
      throw StateError(
        'Appwrite Google OAuth failed ($errorMsg). '
        'Make sure Google OAuth2 is enabled under Auth -> Settings in Appwrite Console, '
        'or use Appwrite Email Sync in AniTube Settings.',
      );
    }

    final userId = callbackUri.queryParameters['userId']?.trim() ?? '';
    final secret = callbackUri.queryParameters['secret']?.trim() ?? '';
    if (userId.isEmpty || secret.isEmpty) {
      return null;
    }

    return await exchangeTokenAndFetchUser(userId: userId, secret: secret);
  }

  /// Signs in (or creates an account automatically on first sign-in) using Appwrite Email + Password.
  /// Works immediately with any Appwrite project without requiring Google Cloud Console OAuth credentials.
  Future<({String userId, String email, String? displayName})?> signInWithEmailPassword({
    required String email,
    required String password,
    String? name,
    String? customEndpoint,
    String? customProjectId,
  }) async {
    await initialize(
      customEndpoint: customEndpoint,
      customProjectId: customProjectId,
    );
    if (!isInitialized) {
      throw StateError(
        'Appwrite Project ID is not configured yet. Enter it in Appwrite Project Setup.',
      );
    }

    final cleanEmail = email.trim();
    if (cleanEmail.isEmpty || password.length < 8) {
      throw StateError('Enter a valid email and a password of at least 8 characters.');
    }

    final pid = _activeProjectId!;
    Future<http.Response> createEmailSession() => _client
        .post(
          Uri.parse('$_normalizedEndpoint/account/sessions/email'),
          headers: _headers(includeJson: true),
          body: jsonEncode({'email': cleanEmail, 'password': password}),
        )
        .timeout(_httpTimeout);

    var sessionRes = await createEmailSession();
    if (sessionRes.statusCode == 401 || sessionRes.statusCode == 404) {
      // Attempt first-time registration seamlessly
      final createRes = await _client
          .post(
            Uri.parse('$_normalizedEndpoint/account'),
            headers: _headers(includeJson: true),
            body: jsonEncode({
              'userId': 'unique()',
              'email': cleanEmail,
              'password': password,
              'name': (name != null && name.trim().isNotEmpty)
                  ? name.trim()
                  : cleanEmail.split('@').first,
            }),
          )
          .timeout(_httpTimeout);

      if (createRes.statusCode >= 200 && createRes.statusCode < 300) {
        sessionRes = await createEmailSession();
      } else if (createRes.statusCode == 409) {
        throw StateError('Incorrect password for existing Appwrite account ($cleanEmail).');
      } else {
        throw StateError('Appwrite account creation failed (${createRes.statusCode}): ${createRes.body}');
      }
    }

    if (sessionRes.statusCode < 200 || sessionRes.statusCode >= 300) {
      throw StateError('Appwrite email sign-in failed (${sessionRes.statusCode}): ${sessionRes.body}');
    }

    final sessionCookie = _extractSessionCookie(sessionRes, pid);
    if (sessionCookie != null && sessionCookie.isNotEmpty) {
      await _saveSessionCookie(sessionCookie);
    }
    return await getCurrentUser();
  }

  /// Exchanges Appwrite OAuth token `(userId, secret)` for a persistent session
  /// and fetches the signed-in user profile.
  @visibleForTesting
  Future<({String userId, String email, String? displayName})?>
      exchangeTokenAndFetchUser({
    required String userId,
    required String secret,
  }) async {
    if (!isInitialized) return null;
    final pid = _activeProjectId!;
    final tokenUrl = Uri.parse('$_normalizedEndpoint/account/sessions/token');
    final res = await _client
        .post(
          tokenUrl,
          headers: _headers(includeJson: true),
          body: jsonEncode({'userId': userId, 'secret': secret}),
        )
        .timeout(_httpTimeout);

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(
        'Appwrite token exchange failed (${res.statusCode}): ${res.body}',
      );
    }

    final sessionCookie = _extractSessionCookie(res, pid);
    if (sessionCookie != null && sessionCookie.isNotEmpty) {
      await _saveSessionCookie(sessionCookie);
    }

    return await getCurrentUser();
  }

  Uri _buildOAuthTokenUrl({
    required String pid,
    required String successUrl,
    required String failureUrl,
  }) {
    final base = Uri.parse('$_normalizedEndpoint/account/tokens/oauth2/google');
    final qp = <String>[
      'project=${Uri.encodeQueryComponent(pid)}',
      'success=${Uri.encodeQueryComponent(successUrl)}',
      'failure=${Uri.encodeQueryComponent(failureUrl)}',
      'scopes[]=${Uri.encodeQueryComponent('email')}',
      'scopes[]=${Uri.encodeQueryComponent('profile')}',
    ].join('&');
    return Uri.parse('${base.toString()}?$qp');
  }

  Future<Uri?> _runDesktopOAuthFlow(String pid) async {
    await cancelPendingOAuth();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;
    final redirect = 'http://127.0.0.1:$port/appwrite_callback';
    final authUrl = _buildOAuthTokenUrl(
      pid: pid,
      successUrl: redirect,
      failureUrl: '$redirect?error=oauth_failed',
    );

    final completer = Completer<Uri?>();
    late final StreamSubscription<HttpRequest> sub;
    _pendingOAuthServer = server;
    _pendingOAuthCompleter = completer;

    sub = server.listen(
      (req) async {
        final uri = req.uri;
        if (uri.path != '/appwrite_callback') {
          req.response.statusCode = 404;
          await req.response.close();
          return;
        }

        req.response.statusCode = 200;
        req.response.headers.set('Content-Type', 'text/html; charset=utf-8');
        final hasErr = uri.queryParameters.containsKey('error');
        req.response.write('''
<!DOCTYPE html>
<html>
  <head><meta charset="utf-8"><title>AniTube Sync</title></head>
  <body style="font-family:system-ui,-apple-system,sans-serif;background:#111;color:#fff;display:flex;align-items:center;justify-content:center;height:100vh;margin:0;">
    <div style="text-align:center;padding:32px;border-radius:16px;background:#1d1d1d;max-width:420px;">
      <h2 style="color:${hasErr ? '#f87171' : '#84cc16'};margin-top:0;">
        ${hasErr ? 'Google Sign-In Cancelled' : 'Signed In to AniTube'}
      </h2>
      <p style="color:#ccc;">You can close this browser tab and return to AniTube.</p>
    </div>
  </body>
</html>
''');
        await req.response.close();
        if (!completer.isCompleted) {
          completer.complete(uri);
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
      final launched = await _launchExternalUrl(authUrl.toString());
      if (!launched) {
        throw StateError('Could not open browser for Appwrite Google Sign-In.');
      }
      return await completer.future.timeout(const Duration(minutes: 3));
    } on TimeoutException {
      return null;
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

  Future<bool> _launchExternalUrl(String url) async {
    final override = debugLaunchExternalUrl;
    if (override != null) return await override(url);
    final uri = Uri.tryParse(url);
    if (uri != null) {
      try {
        if (await launchUrl(uri, mode: LaunchMode.externalApplication)) {
          return true;
        }
      } catch (_) {}
    }
    try {
      if (Platform.isWindows) {
        await Process.start('rundll32', ['url.dll,FileProtocolHandler', url]);
        return true;
      } else if (Platform.isMacOS) {
        await Process.start('open', [url]);
        return true;
      } else if (Platform.isLinux) {
        await Process.start('xdg-open', [url]);
        return true;
      }
    } catch (_) {}
    return false;
  }

  /// Returns current signed-in Appwrite user if session cookie is active.
  Future<({String userId, String email, String? displayName})?> getCurrentUser() async {
    if (!isInitialized) return null;
    if (_sessionCookie == null || _sessionCookie!.isEmpty) return null;
    try {
      final res = await _client
          .get(
            Uri.parse('$_normalizedEndpoint/account'),
            headers: _headers(),
          )
          .timeout(_httpTimeout);
      if (res.statusCode < 200 || res.statusCode >= 300) return null;
      final body = jsonDecode(res.body);
      if (body is! Map) return null;
      final userId = body['\$id']?.toString().trim() ?? '';
      final email = body['email']?.toString().trim() ?? '';
      final name = body['name']?.toString().trim() ?? '';
      if (userId.isEmpty || email.isEmpty) return null;
      _cachedUserId = userId;
      return (
        userId: userId,
        email: email,
        displayName: name.isNotEmpty ? name : null,
      );
    } catch (_) {
      return null;
    }
  }

  /// Shared two-way bidirectional sync against Appwrite Cloud:
  /// pull remote state -> merge per-item with local state -> persist merged state
  /// locally and refresh Providers immediately -> push back to cloud only if
  /// merged state differs from remote.
  Future<bool> syncBidirectional(
    StorageService storage, {
    bool force = false,
    BookmarkProvider? bookmarkProvider,
    HistoryProvider? historyProvider,
    VoidCallback? onMerged,
  }) {
    final active = _inFlightSync;
    if (active != null) return active;

    final future = _runSyncBidirectional(
      storage,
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

  Future<bool> _runSyncBidirectional(
    StorageService storage, {
    bool force = false,
    BookmarkProvider? bookmarkProvider,
    HistoryProvider? historyProvider,
    VoidCallback? onMerged,
  }) async {
    if (!isInitialized) return false;
    try {
      final localSigBefore = storage.computeSyncStateSignature();
      final lastSyncedSig = storage.loadLastSyncedCloudSignature();
      if (!force &&
          _didInitialPullThisSession &&
          lastSyncedSig != null &&
          localSigBefore == lastSyncedSig) {
        return true;
      }

      var userId = _cachedUserId;
      if (userId == null || userId.isEmpty) {
        final user = await getCurrentUser();
        if (user == null) return false;
        userId = user.userId;
      }
      final docId = userId;
      final dbId = AppwriteConfig.databaseId;
      final colId = AppwriteConfig.collectionId;
      final docUrl = Uri.parse(
        '$_normalizedEndpoint/databases/$dbId/collections/$colId/documents/$docId',
      );

      bool docExists = false;
      String? remoteExactSig;
      try {
        var getRes = await _client
            .get(docUrl, headers: _headers())
            .timeout(_httpTimeout);
        if (getRes.statusCode == 401) {
          final refreshedUser = await getCurrentUser();
          if (refreshedUser == null) return false;
          getRes = await _client
              .get(docUrl, headers: _headers())
              .timeout(_httpTimeout);
        }
        if (getRes.statusCode >= 200 && getRes.statusCode < 300) {
          docExists = true;
          final docJson = jsonDecode(getRes.body);
          if (docJson is Map) {
            final payload = (docJson['backupJson'] ?? '').toString();
            if (payload.trim().isNotEmpty) {
              remoteExactSig =
                  StorageService.computeExactSyncStateSignatureForJson(payload);
              await storage.mergeBackupJson(payload);
            }
          }
        }
      } catch (_) {
        docExists = false;
      }

      // Refresh live Providers immediately after persisting merged state locally.
      bookmarkProvider?.reload();
      historyProvider?.reload();
      onMerged?.call();

      final mergedSig = storage.computeSyncStateSignature();
      final mergedExactSig = storage.computeExactSyncStateSignature();
      _didInitialPullThisSession = true;

      // Skip PATCH write completely when Appwrite already holds this exact merged state.
      if (docExists &&
          remoteExactSig != null &&
          remoteExactSig == mergedExactSig) {
        await storage.saveLastSyncedCloudSignature(mergedSig);
        final updated = storage.loadProfile().copyWith(
              lastCloudSyncIso: DateTime.now().toUtc().toIso8601String(),
            );
        await storage.saveProfile(updated);
        return true;
      }

      final mergedJson = storage.exportCloudBackupJson();
      final dataMap = {
        'backupJson': mergedJson,
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
      };
      final perms = [
        'read("user:$docId")',
        'update("user:$docId")',
        'delete("user:$docId")',
      ];

      http.Response writeRes;
      if (docExists) {
        writeRes = await _client
            .patch(
              docUrl,
              headers: _headers(includeJson: true),
              body: jsonEncode({
                'data': dataMap,
                'permissions': perms,
              }),
            )
            .timeout(_httpTimeout);
      } else {
        final createUrl = Uri.parse(
          '$_normalizedEndpoint/databases/$dbId/collections/$colId/documents',
        );
        writeRes = await _client
            .post(
              createUrl,
              headers: _headers(includeJson: true),
              body: jsonEncode({
                'documentId': docId,
                'data': dataMap,
                'permissions': perms,
              }),
            )
            .timeout(_httpTimeout);
      }

      if (writeRes.statusCode < 200 || writeRes.statusCode >= 300) {
        return false;
      }

      await storage.saveLastSyncedCloudSignature(mergedSig);
      final updated = storage.loadProfile().copyWith(
            lastCloudSyncIso: DateTime.now().toUtc().toIso8601String(),
          );
      await storage.saveProfile(updated);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Backward-compatible alias routed through [syncBidirectional].
  Future<bool> syncBackupNow(
    StorageService storage, {
    bool force = false,
    BookmarkProvider? bookmarkProvider,
    HistoryProvider? historyProvider,
    VoidCallback? onMerged,
  }) =>
      syncBidirectional(
        storage,
        force: force,
        bookmarkProvider: bookmarkProvider,
        historyProvider: historyProvider,
        onMerged: onMerged,
      );

  /// Clears active Appwrite session so the Google account chooser appears on next login.
  Future<void> signOut() async {
    if (isInitialized && _sessionCookie != null && _sessionCookie!.isNotEmpty) {
      try {
        await _client
            .delete(
              Uri.parse('$_normalizedEndpoint/account/sessions/current'),
              headers: _headers(),
            )
            .timeout(_httpTimeout);
      } catch (_) {}
    }
    _cachedUserId = null;
    _didInitialPullThisSession = false;
    await _saveSessionCookie(null);
  }
}
