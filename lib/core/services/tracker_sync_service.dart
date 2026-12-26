import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:http/http.dart' as http;
import '../models/anime.dart';
import '../models/watch_history.dart';
import '../utils/text_encoding_helper.dart';
import 'anilist_service.dart';
import 'storage_service.dart';

/// Optional build-time AniList / MyAnimeList OAuth Client IDs.
class TrackerOAuthConfig {
  static const String anilistClientId = String.fromEnvironment('ANILIST_CLIENT_ID');
  static const String malClientId = String.fromEnvironment('MAL_CLIENT_ID');
}

/// Handles native AniList & MyAnimeList (MAL) OAuth sign-in plus two-way
/// watchlist/progress synchronization without relying on third-party BaaS DBs.
class TrackerSyncService {
  final http.Client _client;
  final AniListService _aniList;

  TrackerSyncService({
    http.Client? client,
    AniListService? aniList,
  })  : _client = client ?? http.Client(),
        _aniList = aniList ?? AniListService(client: client);

  /// Generates a compliant PKCE code verifier (43-128 chars, valid for MAL OAuth2 `plain` mode).
  static String generatePkceVerifier() {
    const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~';
    final rng = Random.secure();
    return List.generate(64, (_) => chars[rng.nextInt(chars.length)]).join();
  }

  /// Signs in to AniList using OAuth2 Implicit Token flow (`flutter_web_auth_2` on mobile,
  /// localhost token bridge on Windows desktop) or validates a pasted personal token.
  Future<({String username, String accessToken})?> signInAniList({
    String? clientId,
    String? directToken,
  }) async {
    if (directToken != null && directToken.trim().isNotEmpty) {
      final token = directToken.trim();
      final name = await fetchAniListViewerName(token);
      if (name == null || name.isEmpty) {
        throw StateError('AniList access token could not be verified.');
      }
      return (username: name, accessToken: token);
    }

    final cid = (clientId != null && clientId.trim().isNotEmpty)
        ? clientId.trim()
        : TrackerOAuthConfig.anilistClientId.trim();
    if (cid.isEmpty) {
      throw StateError('AniList Client ID or Personal Token is required.');
    }

    final authUrl = Uri.https('anilist.co', '/api/v2/oauth/authorize', {
      'client_id': cid,
      'response_type': 'token',
    });

    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final completer = Completer<String?>();
      final timer = Timer(const Duration(minutes: 2), () {
        if (!completer.isCompleted) completer.complete(null);
        server.close(force: true);
      });

      // Because AniList implicit grant returns `#access_token=...` in URL fragment, serve a tiny local bridge script
      server.listen((req) async {
        final tokenParam = req.uri.queryParameters['token'];
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.html;
        if (tokenParam != null && tokenParam.isNotEmpty) {
          req.response.write(
            '<html><body style="font-family:system-ui;background:#111;color:#fff;display:flex;align-items:center;justify-content:center;height:100vh">'
            '<div><h2 style="color:#c6ff00">AniList Connected!</h2><p>You can close this tab and return to AniTube.</p></div></body></html>',
          );
          await req.response.close();
          if (!completer.isCompleted) completer.complete(tokenParam);
        } else {
          req.response.write(
            '<html><body style="font-family:system-ui;background:#111;color:#fff">'
            '<script>const m=location.hash.match(/access_token=([^&]+)/);'
            'if(m){location.replace("/done?token="+encodeURIComponent(m[1]));}</script>'
            '<p>Completing AniList sign-in...</p></body></html>',
          );
          await req.response.close();
        }
      });

      // Note: AniList OAuth returns `#access_token=...` in URL fragment to our loopback bridge.
      try {
        await Process.start('rundll32', ['url.dll,FileProtocolHandler', authUrl.toString()]);
        final tok = await completer.future;
        timer.cancel();
        await server.close(force: true);
        if (tok == null || tok.isEmpty) return null;
        final name = await fetchAniListViewerName(tok);
        if (name == null) return null;
        return (username: name, accessToken: tok);
      } catch (_) {
        timer.cancel();
        await server.close(force: true);
        rethrow;
      }
    } else {
      final resultUrl = await FlutterWebAuth2.authenticate(
        url: authUrl.toString(),
        callbackUrlScheme: 'anitube',
      );
      final uri = Uri.parse(resultUrl);
      final fragParams = Uri.splitQueryString(uri.fragment);
      final tok = fragParams['access_token'] ?? uri.queryParameters['access_token'];
      if (tok == null || tok.isEmpty) return null;
      final name = await fetchAniListViewerName(tok);
      if (name == null) return null;
      return (username: name, accessToken: tok);
    }
  }

  /// Authenticates MyAnimeList (MAL v2 API) via standard OAuth2 PKCE (`plain` challenge).
  Future<({String username, String accessToken, String? refreshToken})?> signInMal({
    required String clientId,
  }) async {
    final cid = clientId.trim().isNotEmpty
        ? clientId.trim()
        : TrackerOAuthConfig.malClientId.trim();
    if (cid.isEmpty) {
      throw StateError('MyAnimeList Client ID is required.');
    }

    final verifier = generatePkceVerifier();
    String redirectUri;
    String? authCode;

    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      redirectUri = 'http://127.0.0.1:${server.port}/mal_callback';
      final completer = Completer<String?>();
      final timer = Timer(const Duration(minutes: 2), () {
        if (!completer.isCompleted) completer.complete(null);
        server.close(force: true);
      });

      server.listen((req) async {
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.html;
        req.response.write(
          '<html><body style="font-family:system-ui;background:#111;color:#fff;display:flex;align-items:center;justify-content:center;height:100vh">'
          '<div style="text-align:center"><h2 style="color:#c6ff00">MyAnimeList Connected!</h2>'
          '<p>You can close this browser tab and return to AniTube.</p></div></body></html>',
        );
        await req.response.close();
        if (!req.uri.path.contains('favicon') && !completer.isCompleted) {
          completer.complete(req.uri.queryParameters['code']);
        }
      });

      final authUrl = Uri.https('myanimelist.net', '/v1/oauth2/authorize', {
        'response_type': 'code',
        'client_id': cid,
        'code_challenge': verifier,
        'code_challenge_method': 'plain',
        'redirect_uri': redirectUri,
      });

      try {
        await Process.start('rundll32', ['url.dll,FileProtocolHandler', authUrl.toString()]);
        authCode = await completer.future;
      } finally {
        timer.cancel();
        await server.close(force: true);
      }
    } else {
      redirectUri = 'anitube://mal-callback';
      final authUrl = Uri.https('myanimelist.net', '/v1/oauth2/authorize', {
        'response_type': 'code',
        'client_id': cid,
        'code_challenge': verifier,
        'code_challenge_method': 'plain',
        'redirect_uri': redirectUri,
      });
      final callbackUrl = await FlutterWebAuth2.authenticate(
        url: authUrl.toString(),
        callbackUrlScheme: 'anitube',
      );
      authCode = Uri.parse(callbackUrl).queryParameters['code'];
    }

    if (authCode == null || authCode.isEmpty) return null;

    final tokenRes = await _client.post(
      Uri.https('myanimelist.net', '/v1/oauth2/token'),
      body: {
        'client_id': cid,
        'code': authCode,
        'code_verifier': verifier,
        'grant_type': 'authorization_code',
        'redirect_uri': redirectUri,
      },
    ).timeout(const Duration(seconds: 12));

    if (tokenRes.statusCode != 200) {
      throw StateError('MAL token exchange failed (${tokenRes.statusCode}).');
    }
    final tokJson = jsonDecode(decodeHttpBody(tokenRes)) as Map<String, dynamic>;
    final access = (tokJson['access_token'] ?? '').toString();
    final refresh = (tokJson['refresh_token'] ?? '').toString();
    if (access.isEmpty) return null;

    final name = await fetchMalViewerName(access) ?? 'MAL User';
    return (
      username: name,
      accessToken: access,
      refreshToken: refresh.isNotEmpty ? refresh : null,
    );
  }

  Future<String?> fetchAniListViewerName(String accessToken) async {
    try {
      final res = await _client.post(
        Uri.parse('https://graphql.anilist.co'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $accessToken',
        },
        body: jsonEncode({'query': '{ Viewer { id name } }'}),
      ).timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return null;
      final data = jsonDecode(decodeHttpBody(res)) as Map<String, dynamic>;
      return data['data']?['Viewer']?['name']?.toString().trim();
    } catch (_) {
      return null;
    }
  }

  Future<String?> fetchMalViewerName(String accessToken) async {
    try {
      final res = await _client.get(
        Uri.https('api.myanimelist.net', '/v2/users/@me'),
        headers: {'Authorization': 'Bearer $accessToken'},
      ).timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return null;
      final data = jsonDecode(decodeHttpBody(res)) as Map<String, dynamic>;
      return data['name']?.toString().trim();
    } catch (_) {
      return null;
    }
  }

  /// Pushes a single watched anime progress entry to AniList (`SaveMediaListEntry`) if signed in.
  Future<bool> pushAniListProgress({
    required String accessToken,
    required int animeId,
    required int episodeNumber,
    bool completed = false,
  }) async {
    if (animeId <= 0 || accessToken.trim().isEmpty) return false;
    const mutation = '''
      mutation (\$mediaId: Int, \$progress: Int, \$status: MediaListStatus) {
        SaveMediaListEntry(mediaId: \$mediaId, progress: \$progress, status: \$status) {
          id
          progress
        }
      }
    ''';
    try {
      final res = await _client.post(
        Uri.parse('https://graphql.anilist.co'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $accessToken',
        },
        body: jsonEncode({
          'query': mutation,
          'variables': {
            'mediaId': animeId,
            'progress': episodeNumber,
            'status': completed ? 'COMPLETED' : 'CURRENT',
          },
        }),
      ).timeout(const Duration(seconds: 10));
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Pushes episode progress to MyAnimeList (`PATCH /v2/anime/{malId}/my_list_status`).
  Future<bool> pushMalProgress({
    required String accessToken,
    required int malId,
    required int episodeNumber,
    bool completed = false,
  }) async {
    if (malId <= 0 || accessToken.trim().isEmpty) return false;
    try {
      final res = await _client.patch(
        Uri.https('api.myanimelist.net', '/v2/anime/$malId/my_list_status'),
        headers: {'Authorization': 'Bearer $accessToken'},
        body: {
          'status': completed ? 'completed' : 'watching',
          'num_watched_episodes': '$episodeNumber',
        },
      ).timeout(const Duration(seconds: 10));
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Imports public or authenticated AniList user list entries into local Bookmarks/History
  /// (and pushes local Anime progress back up if [accessToken] is present).
  Future<int> syncAniListAccount(
    StorageService storage, {
    required String username,
    String? accessToken,
  }) async {
    int imported = 0;
    final mediaMaps = await _aniList.fetchUserMediaList(username, type: 'ANIME');
    final existingBookmarks = storage.loadSubscriptions();
    final seenIds = existingBookmarks.map((b) => b.id).toSet();

    for (final m in mediaMaps) {
      final anime = Anime.fromAniListJson(m);
      if (seenIds.add(anime.id)) {
        existingBookmarks.add(anime);
        imported++;
      }
    }
    if (imported > 0) {
      await storage.saveSubscriptions(existingBookmarks);
    }

    if (accessToken != null && accessToken.isNotEmpty) {
      final hist = storage.loadHistory();
      for (final h in hist.where((e) => e.animeId > 0).take(15)) {
        await pushAniListProgress(
          accessToken: accessToken,
          animeId: h.animeId,
          episodeNumber: h.episodeNumber,
          completed: h.isCompleted,
        );
      }
    }
    return imported;
  }

  /// Pulls user's MyAnimeList anime list via MAL v2 API into local Bookmarks & History
  /// and pushes recent MAL watch progress.
  Future<int> syncMalAccount(
    StorageService storage, {
    required String accessToken,
  }) async {
    int synced = 0;
    final res = await _client.get(
      Uri.https('api.myanimelist.net', '/v2/users/@me/animelist', {
        'fields': 'list_status,num_episodes,mean',
        'limit': '100',
      }),
      headers: {'Authorization': 'Bearer $accessToken'},
    ).timeout(const Duration(seconds: 12));

    if (res.statusCode == 200) {
      final body = jsonDecode(decodeHttpBody(res)) as Map<String, dynamic>;
      final dataList = (body['data'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>();
      final hist = storage.loadHistory();
      final histByMal = <int, WatchHistoryItem>{
        for (final h in hist)
          if (h.malId != null && h.malId! > 0) h.malId!: h,
      };
      final bookmarks = storage.loadSubscriptions();
      final seenMal = bookmarks.map((b) => b.malId).whereType<int>().toSet();

      for (final entry in dataList) {
        final node = entry['node'] as Map<String, dynamic>? ?? const {};
        final listStatus = entry['list_status'] as Map<String, dynamic>? ?? const {};
        final malId = (node['id'] as num?)?.toInt() ?? 0;
        final title = (node['title'] ?? '').toString().trim();
        final pic = (node['main_picture']?['large'] ??
                node['main_picture']?['medium'] ??
                '')
            .toString();
        final numEps = (node['num_episodes'] as num?)?.toInt() ?? 1;
        final epWatched = (listStatus['num_episodes_watched'] as num?)?.toInt() ?? 0;
        if (malId <= 0 || title.isEmpty) continue;

        if (!seenMal.contains(malId)) {
          bookmarks.add(Anime(
            id: malId,
            malId: malId,
            title: title,
            englishTitle: title,
            nativeTitle: '',
            coverImage: pic,
            description: '',
            format: 'TV',
            status: '',
            episodes: numEps > 0 ? numEps : null,
            averageScore: ((node['mean'] as num?)?.toDouble() ?? 0.0) * 10,
            genres: const [],
            studios: const [],
          ));
          seenMal.add(malId);
          synced++;
        }

        if (epWatched > 0 && !histByMal.containsKey(malId)) {
          hist.add(WatchHistoryItem(
            animeId: malId,
            malId: malId,
            animeTitle: title,
            animeCover: pic,
            episodeNumber: epWatched,
            episodeId: 'ep-$epWatched',
            totalEpisodes: numEps > 0 ? numEps : epWatched,
            positionMs: 60000,
            durationMs: 1440000,
            updatedAt: DateTime.now(),
          ));
        }
      }
      await storage.saveSubscriptions(bookmarks);
      await storage.saveHistory(hist);
    }

    // Push recent local MAL entries back up
    final hist = storage.loadHistory();
    for (final h in hist.where((e) => (e.malId ?? 0) > 0).take(15)) {
      await pushMalProgress(
        accessToken: accessToken,
        malId: h.malId!,
        episodeNumber: h.episodeNumber,
        completed: h.isCompleted,
      );
    }
    return synced;
  }
}
