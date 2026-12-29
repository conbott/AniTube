import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:anitube/core/models/anime.dart';
import 'package:anitube/core/models/manga.dart';
import 'package:anitube/core/models/stream_source.dart';
import 'package:anitube/core/models/watch_history.dart';
import 'package:anitube/core/services/appwrite_sync_service.dart';
import 'package:anitube/core/services/download_service.dart';
import 'package:anitube/core/services/google_sync_service.dart';
import 'package:anitube/core/services/hls_proxy_service.dart';
import 'package:anitube/core/services/storage_service.dart';
import 'package:anitube/core/services/tracker_sync_service.dart';
import 'package:anitube/providers/bookmark_provider.dart';
import 'package:anitube/providers/history_provider.dart';
import 'package:anitube/providers/settings_provider.dart';
import 'package:anitube/ui/screens/settings_screen.dart';

/// Raw HTTP GET helper allowing exact control over `Host` and `Origin` headers.
Future<({int statusCode, Map<String, String> headers, Uint8List body})>
    _rawProxyGet({
  required int port,
  required String pathAndQuery,
  String? hostHeader,
  String? originHeader,
}) async {
  final client = HttpClient();
  try {
    final req = await client.open('GET', '127.0.0.1', port, pathAndQuery);
    req.followRedirects = false;
    if (hostHeader != null) {
      req.headers.set(HttpHeaders.hostHeader, hostHeader);
    }
    if (originHeader != null) {
      req.headers.set('Origin', originHeader);
    }
    final res = await req.close();
    final bytes = await res.fold<List<int>>([], (acc, c) => acc..addAll(c));
    final hdrs = <String, String>{};
    res.headers.forEach((k, v) {
      hdrs[k.toLowerCase()] = v.join(',');
    });
    return (
      statusCode: res.statusCode,
      headers: hdrs,
      body: Uint8List.fromList(bytes),
    );
  } finally {
    client.close(force: true);
  }
}

Anime _sampleAnime(int id, String title) => Anime(
      id: id,
      title: title,
      englishTitle: title,
      nativeTitle: title,
      coverImage: 'https://example.com/$id.jpg',
      description: 'Desc',
      format: 'TV',
      status: 'FINISHED',
      averageScore: 80.0,
      genres: const ['Action'],
      studios: const ['Studio'],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('HLS Proxy Hardening', () {
    late HlsProxyService proxy;
    late int proxyPort;
    HttpOverrides? savedOverrides;

    setUpAll(() {
      savedOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
    });

    tearDownAll(() {
      HttpOverrides.global = savedOverrides;
    });

    setUp(() async {
      proxy = HlsProxyService.instance;
      proxy.debugFixedPort = null;
      proxy.debugDnsLookup = null;
      proxy.debugAllowLoopbackUpstream = false;
      proxy.clearSessionsForTest();
      proxyPort = await proxy.ensureStarted();
    });

    tearDown(() async {
      proxy.debugDnsLookup = null;
      proxy.debugAllowLoopbackUpstream = false;
      proxy.clearSessionsForTest();
      await proxy.stop();
    });

    test('generates random non-sequential base64Url session keys without padding', () async {
      final src = StreamSource(
        serverName: 'VidSrc (HD)',
        category: 'sub',
        masterUrl: 'https://cdn.example.com/_stream?id=1',
        qualities: const {'auto': 'https://cdn.example.com/_stream?id=1'},
        subtitles: const [],
      );
      final w1 = await proxy.wrapStreamIfNeeded(src);
      final w2 = await proxy.wrapStreamIfNeeded(src);
      final k1 = Uri.parse(w1.masterUrl).queryParameters['k'] ?? '';
      final k2 = Uri.parse(w2.masterUrl).queryParameters['k'] ?? '';

      expect(k1, isNotEmpty);
      expect(k2, isNotEmpty);
      expect(k1, isNot(equals(k2)));
      expect(k1, isNot(matches(RegExp(r'^s\d+$'))));
      expect(k1.contains('='), isFalse);
      // 16 bytes base64Url without padding is always 22 characters
      expect(k1.length, equals(22));
      expect(k2.length, equals(22));
    });

    test('isBlockedAddress blocks loopback, private, link-local, CGNAT, multicast, IPv6, and IPv4-mapped IPv6', () {
      const blocked = [
        '127.0.0.1',
        '127.255.255.254',
        '10.0.0.1',
        '172.16.0.1',
        '172.31.255.255',
        '192.168.1.1',
        '169.254.169.254',
        '0.0.0.0',
        '0.1.2.3',
        '100.64.0.1',
        '100.127.255.254',
        '224.0.0.1',
        '239.255.255.250',
        '240.0.0.1',
        '::1',
        '::',
        'fc00::1',
        'fd12:3456::1',
        'fe80::1',
        'ff02::1',
        '::ffff:127.0.0.1',
        '::ffff:192.168.1.1',
        '::ffff:10.0.0.5',
        '::ffff:169.254.169.254',
      ];
      for (final ip in blocked) {
        final addr = InternetAddress(ip);
        expect(
          HlsProxyService.isBlockedAddress(addr),
          isTrue,
          reason: 'Expected $ip to be blocked',
        );
      }

      const allowed = [
        '1.1.1.1',
        '8.8.8.8',
        '93.184.216.34',
        '100.63.255.255',
        '100.128.0.0',
        '172.15.255.255',
        '172.32.0.1',
        '2606:2800:220:1:248:1893:25c8:1946',
      ];
      for (final ip in allowed) {
        final addr = InternetAddress(ip);
        expect(
          HlsProxyService.isBlockedAddress(addr),
          isFalse,
          reason: 'Expected $ip to be allowed',
        );
      }
    });

    test('rejects missing/unknown k, mismatched Host, Origin header, and non-http(s) schemes', () async {
      final key = proxy.registerSessionForTest({'Referer': 'https://cdn.example.com/'});
      final encHttp = base64Url.encode(utf8.encode('http://93.184.216.34/a.m3u8'));
      final encFile = base64Url.encode(utf8.encode('file:///etc/passwd'));

      // Missing k -> 403
      final missingK = await _rawProxyGet(
        port: proxyPort,
        pathAndQuery: '/playlist.m3u8?u=$encHttp',
      );
      expect(missingK.statusCode, HttpStatus.forbidden);

      // Unknown k -> 403
      final unknownK = await _rawProxyGet(
        port: proxyPort,
        pathAndQuery: '/playlist.m3u8?u=$encHttp&k=does_not_exist',
      );
      expect(unknownK.statusCode, HttpStatus.forbidden);

      // Mismatched Host (DNS rebinding) -> 403
      final badHost = await _rawProxyGet(
        port: proxyPort,
        pathAndQuery: '/playlist.m3u8?u=$encHttp&k=$key',
        hostHeader: 'evil.example.com:$proxyPort',
      );
      expect(badHost.statusCode, HttpStatus.forbidden);

      // Present Origin header (browser request) -> 403
      final badOrigin = await _rawProxyGet(
        port: proxyPort,
        pathAndQuery: '/playlist.m3u8?u=$encHttp&k=$key',
        originHeader: 'https://evil.example.com',
      );
      expect(badOrigin.statusCode, HttpStatus.forbidden);

      // Invalid scheme -> 400
      final badScheme = await _rawProxyGet(
        port: proxyPort,
        pathAndQuery: '/playlist.m3u8?u=$encFile&k=$key',
      );
      expect(badScheme.statusCode, HttpStatus.badRequest);

      // rewriteM3u8Playlist drops non-http(s) URIs across tags & segments
      const maliciousPlaylist = '''
#EXTM3U
#EXT-X-KEY:METHOD=AES-128,URI="file:///etc/passwd"
#EXT-X-MAP:URI="data:text/plain,abc"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="x",URI="ftp://bad.host/a.m3u8"
#EXTINF:4.0,
file:///etc/shadow
#EXTINF:4.0,
https://cdn.example.com/ok.png
''';
      final rewritten = HlsProxyService.rewriteM3u8Playlist(
        maliciousPlaylist,
        Uri.parse('https://cdn.example.com/master.m3u8'),
        proxyPort,
        key,
      );
      expect(rewritten, isNot(contains('file://')));
      expect(rewritten, isNot(contains('data:')));
      expect(rewritten, isNot(contains('ftp://')));
      expect(rewritten, contains('/seg.ts?u='));
    });

    test('blocks loopback upstream by default and blocks redirect to private IP', () async {
      final mockServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => mockServer.close(force: true));
      mockServer.listen((req) async {
        if (req.uri.path == '/redir-private') {
          req.response.statusCode = HttpStatus.found;
          req.response.headers.set('Location', 'http://192.168.1.10/secret.m3u8');
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.ok;
        req.response.write('#EXTM3U\n');
        await req.response.close();
      });

      final key = proxy.registerSessionForTest({});
      final encLoop = base64Url.encode(
        utf8.encode('http://127.0.0.1:${mockServer.port}/ok.m3u8'),
      );

      // Default debugAllowLoopbackUpstream = false -> 403
      final blockedRes = await _rawProxyGet(
        port: proxyPort,
        pathAndQuery: '/playlist.m3u8?u=$encLoop&k=$key',
      );
      expect(blockedRes.statusCode, HttpStatus.forbidden);

      // Even when loopback test server is allowed, redirect to 192.168.x.x -> 403
      proxy.debugAllowLoopbackUpstream = true;
      final encRedir = base64Url.encode(
        utf8.encode('http://127.0.0.1:${mockServer.port}/redir-private'),
      );
      final redirRes = await _rawProxyGet(
        port: proxyPort,
        pathAndQuery: '/playlist.m3u8?u=$encRedir&k=$key',
      );
      expect(redirRes.statusCode, HttpStatus.forbidden);
    });

    test('cross-host redirect strips Cookie & Authorization while preserving Referer', () async {
      final targetServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => targetServer.close(force: true));
      Map<String, String> seenHeaders = {};
      targetServer.listen((req) async {
        seenHeaders = {};
        req.headers.forEach((k, v) {
          seenHeaders[k.toLowerCase()] = v.join(',');
        });
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set('Content-Type', 'application/vnd.apple.mpegurl');
        req.response.write('#EXTM3U\n#EXTINF:4.0,\nseg0.png\n');
        await req.response.close();
      });

      final originServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => originServer.close(force: true));
      originServer.listen((req) async {
        req.response.statusCode = HttpStatus.found;
        // Different host string ("localhost" vs "127.0.0.1") triggers cross-host strip
        req.response.headers.set(
          'Location',
          'http://localhost:${targetServer.port}/final.m3u8',
        );
        await req.response.close();
      });

      proxy.debugAllowLoopbackUpstream = true;
      proxy.debugDnsLookup = (host) async => [InternetAddress.loopbackIPv4];

      final key = proxy.registerSessionForTest({
        'Cookie': 'sid=secret',
        'Authorization': 'Bearer tok',
        'Referer': 'https://cdn-origin.example/',
        'Origin': 'https://cdn-origin.example',
      });
      final encStart = base64Url.encode(
        utf8.encode('http://127.0.0.1:${originServer.port}/start.m3u8'),
      );
      final res = await _rawProxyGet(
        port: proxyPort,
        pathAndQuery: '/playlist.m3u8?u=$encStart&k=$key',
      );
      expect(res.statusCode, HttpStatus.ok);
      expect(res.headers.containsKey('access-control-allow-origin'), isFalse);
      expect(seenHeaders.containsKey('cookie'), isFalse);
      expect(seenHeaders.containsKey('authorization'), isFalse);
      expect(seenHeaders['referer'], 'https://cdn-origin.example/');
      expect(seenHeaders['origin'], 'https://cdn-origin.example');
    });

    test('plays nested playlist + #EXT-X-KEY + disguised .png segment without CORS wildcard', () async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));

      final fakeTs = Uint8List(4 + 190);
      fakeTs[0] = 0x89;
      fakeTs[1] = 0x50;
      fakeTs[4] = 0x47;
      fakeTs[4 + 188] = 0x47;
      final keyBytes = Uint8List.fromList(List.generate(16, (i) => i + 1));

      upstream.listen((req) async {
        if (req.uri.path == '/master.m3u8') {
          req.response.headers.set('Content-Type', 'application/vnd.apple.mpegurl');
          req.response.write(
            '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000000\nsub/index.m3u8\n',
          );
        } else if (req.uri.path == '/sub/index.m3u8') {
          req.response.headers.set('Content-Type', 'application/vnd.apple.mpegurl');
          req.response.write(
            '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="enc.key"\n#EXTINF:4.0,\nseg0.png\n',
          );
        } else if (req.uri.path == '/sub/enc.key') {
          req.response.headers.set('Content-Type', 'application/octet-stream');
          req.response.add(keyBytes);
        } else if (req.uri.path == '/sub/seg0.png') {
          req.response.headers.set('Content-Type', 'image/png');
          req.response.add(fakeTs);
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      proxy.debugAllowLoopbackUpstream = true;
      final key = proxy.registerSessionForTest({'Referer': 'https://player.example/'});

      final masterUrl = 'http://127.0.0.1:${upstream.port}/master.m3u8';
      final encMaster = base64Url.encode(utf8.encode(masterUrl));
      final masterRes = await _rawProxyGet(
        port: proxyPort,
        pathAndQuery: '/playlist.m3u8?u=$encMaster&k=$key',
      );
      expect(masterRes.statusCode, HttpStatus.ok);
      expect(masterRes.headers.containsKey('access-control-allow-origin'), isFalse);
      final masterBody = utf8.decode(masterRes.body);
      final subProxyLine = const LineSplitter()
          .convert(masterBody)
          .firstWhere((l) => l.startsWith('http://127.0.0.1:$proxyPort/playlist.m3u8'));

      final subUri = Uri.parse(subProxyLine);
      final subRes = await _rawProxyGet(
        port: proxyPort,
        pathAndQuery: '${subUri.path}?${subUri.query}',
      );
      expect(subRes.statusCode, HttpStatus.ok);
      expect(subRes.headers.containsKey('access-control-allow-origin'), isFalse);
      final subBody = utf8.decode(subRes.body);

      final keyMatch = RegExp(r'URI="([^"]+)"').firstMatch(subBody);
      expect(keyMatch, isNotNull);
      final keyUri = Uri.parse(keyMatch!.group(1)!);
      final keyRes = await _rawProxyGet(
        port: proxyPort,
        pathAndQuery: '${keyUri.path}?${keyUri.query}',
      );
      expect(keyRes.statusCode, HttpStatus.ok);
      expect(keyRes.body, equals(keyBytes));

      final segProxyLine = const LineSplitter()
          .convert(subBody)
          .firstWhere((l) => l.startsWith('http://127.0.0.1:$proxyPort/seg.ts'));
      final segUri = Uri.parse(segProxyLine);
      final segRes = await _rawProxyGet(
        port: proxyPort,
        pathAndQuery: '${segUri.path}?${segUri.query}',
      );
      expect(segRes.statusCode, HttpStatus.ok);
      expect(segRes.headers.containsKey('access-control-allow-origin'), isFalse);
      expect(segRes.body.length, equals(190));
      expect(segRes.body[0], equals(0x47));
    });

    test('rejects playlists larger than 5 MB with 502 Bad Gateway', () async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));
      final bigChunk = Uint8List.fromList(List.filled(64 * 1024, 0x41));
      final extm3u = utf8.encode('#EXTM3U\n');

      upstream.listen((req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(
          'Content-Type',
          req.uri.path == '/direct.m3u8'
              ? 'application/vnd.apple.mpegurl'
              : 'application/octet-stream',
        );
        req.response.add(extm3u);
        // Write > 5 MB
        for (int i = 0; i < 82; i++) {
          req.response.add(bigChunk);
        }
        await req.response.close();
      });

      proxy.debugAllowLoopbackUpstream = true;
      final key = proxy.registerSessionForTest({});

      // Direct playlist path
      final encDirect = base64Url.encode(
        utf8.encode('http://127.0.0.1:${upstream.port}/direct.m3u8'),
      );
      final directRes = await _rawProxyGet(
        port: proxyPort,
        pathAndQuery: '/playlist.m3u8?u=$encDirect&k=$key',
      );
      expect(directRes.statusCode, HttpStatus.badGateway);

      // Detected playlist path (served as octet-stream on /seg.ts starting with #EXTM3U)
      final encDetected = base64Url.encode(
        utf8.encode('http://127.0.0.1:${upstream.port}/detected.bin'),
      );
      final detectedRes = await _rawProxyGet(
        port: proxyPort,
        pathAndQuery: '/seg.ts?u=$encDetected&k=$key',
      );
      expect(detectedRes.statusCode, HttpStatus.badGateway);
    });
  });

  group('OAuth Cancellation & Stuck Spinner Fix', () {
    test('AppwriteSyncService.cancelPendingOAuth resolves pending flow with null', () async {
      final aw = AppwriteSyncService.forTest(
        client: MockClient((_) async => http.Response('{}', 200)),
      );
      final launched = Completer<void>();
      aw.debugLaunchExternalUrl = (_) async {
        if (!launched.isCompleted) launched.complete();
        return true;
      };

      final flow = aw.signInWithGoogle(
        customEndpoint: 'https://cloud.appwrite.io/v1',
        customProjectId: 'proj_test_123',
      );
      await launched.future;
      await aw.cancelPendingOAuth();
      final result = await flow;
      expect(result, isNull);
    });

    test('GoogleSyncService.cancelPendingOAuth & SettingsProvider.cancelPendingSignIn clear spinner cleanly', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final google = GoogleSyncService(
        storage,
        client: MockClient((_) async => http.Response('{}', 200)),
      );
      final launched = Completer<void>();
      google.debugLaunchExternalBrowser = (_) async {
        if (!launched.isCompleted) launched.complete();
      };

      final settings = SettingsProvider(storage, syncService: google);
      final signInFuture = settings.signInWithGoogle(clientId: 'test-client.apps.googleusercontent.com');
      await launched.future;
      expect(settings.isSyncing, isTrue);

      await settings.cancelPendingSignIn();
      final ok = await signInFuture;
      expect(ok, isFalse);
      expect(settings.isSyncing, isFalse);
    });

    testWidgets('SettingsScreen shows clickable Cancel Sign-In button while syncing', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final settings = SettingsProvider(storage);
      final bookmarks = BookmarkProvider(storage);
      final history = HistoryProvider(storage);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: bookmarks),
            ChangeNotifierProvider.value(value: history),
          ],
          child: const MaterialApp(home: SettingsScreen()),
        ),
      );
      await tester.pump();

      final pending = Completer<({String userId, String email, String? displayName})?>();
      final signInFuture = settings.signInWithGoogle(
        appwriteSignInOverride: () => pending.future,
      );
      await tester.pump();
      expect(settings.isSyncing, isTrue);

      final cancelFinder = find.text('Cancel Sign-In');
      await tester.scrollUntilVisible(
        cancelFinder,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(cancelFinder, findsOneWidget);

      await tester.tap(cancelFinder);
      await tester.pump();
      expect(settings.isSyncing, isFalse);
      expect(find.text('Sign in with Google'), findsOneWidget);

      pending.complete(null);
      expect(await signInFuture, isFalse);
      expect(settings.isSyncing, isFalse);
    });
  });

  group('MAL OAuth state Validation', () {
    HttpOverrides? savedOverrides;

    setUpAll(() {
      savedOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
    });

    tearDownAll(() {
      HttpOverrides.global = savedOverrides;
    });
    test('desktop loopback verifies state and rejects missing/mismatched state', () async {
      int tokenHits = 0;
      final client = MockClient((req) async {
        if (req.url.path.contains('/oauth2/token')) {
          tokenHits++;
          return http.Response(
            jsonEncode({'access_token': 'mal_tok', 'refresh_token': 'mal_ref'}),
            200,
          );
        }
        if (req.url.path.contains('/v2/users/@me')) {
          return http.Response(jsonEncode({'name': 'MalTester'}), 200);
        }
        return http.Response('Not found', 404);
      });

      final tracker = TrackerSyncService(client: client)
        ..debugIsDesktopOverride = true;

      // 1. Missing state -> rejected, no token exchange
      Uri? capturedAuth;
      final launched1 = Completer<void>();
      tracker.debugLaunchBrowser = (url) async {
        capturedAuth = Uri.parse(url);
        if (!launched1.isCompleted) launched1.complete();
      };
      final f1 = tracker.signInMal(clientId: 'mal-client');
      await launched1.future;
      expect(capturedAuth?.queryParameters['state'], isNotEmpty);
      final redir1 = Uri.parse(capturedAuth!.queryParameters['redirect_uri']!);
      final c1 = HttpClient();
      final r1 = await (await c1.getUrl(redir1.replace(queryParameters: {'code': 'abc'}))).close();
      expect(r1.statusCode, HttpStatus.forbidden);
      await r1.drain<void>();
      c1.close();
      expect(await f1, isNull);
      expect(tokenHits, 0);

      // 2. Mismatched state -> rejected, no token exchange
      final launched2 = Completer<void>();
      tracker.debugLaunchBrowser = (url) async {
        capturedAuth = Uri.parse(url);
        if (!launched2.isCompleted) launched2.complete();
      };
      final f2 = tracker.signInMal(clientId: 'mal-client');
      await launched2.future;
      final redir2 = Uri.parse(capturedAuth!.queryParameters['redirect_uri']!);
      final c2 = HttpClient();
      final r2 = await (await c2.getUrl(
        redir2.replace(queryParameters: {'code': 'abc', 'state': 'wrong_state'}),
      ))
          .close();
      expect(r2.statusCode, HttpStatus.forbidden);
      await r2.drain<void>();
      c2.close();
      expect(await f2, isNull);
      expect(tokenHits, 0);

      // 3. Matching state -> accepted and exchanges token
      final launched3 = Completer<void>();
      tracker.debugLaunchBrowser = (url) async {
        capturedAuth = Uri.parse(url);
        if (!launched3.isCompleted) launched3.complete();
      };
      final f3 = tracker.signInMal(clientId: 'mal-client');
      await launched3.future;
      final validState = capturedAuth!.queryParameters['state']!;
      final redir3 = Uri.parse(capturedAuth!.queryParameters['redirect_uri']!);
      final c3 = HttpClient();
      final r3 = await (await c3.getUrl(
        redir3.replace(queryParameters: {'code': 'good_code', 'state': validState}),
      ))
          .close();
      expect(r3.statusCode, HttpStatus.ok);
      await r3.drain<void>();
      c3.close();
      final res = await f3;
      expect(res, isNotNull);
      expect(res!.username, 'MalTester');
      expect(res.accessToken, 'mal_tok');
      expect(tokenHits, 1);
    });

    test('mobile callback validates state strictly', () async {
      int tokenHits = 0;
      final client = MockClient((req) async {
        if (req.url.path.contains('/oauth2/token')) {
          tokenHits++;
          return http.Response(jsonEncode({'access_token': 'mob_tok'}), 200);
        }
        return http.Response(jsonEncode({'name': 'MobileMal'}), 200);
      });

      final tracker = TrackerSyncService(client: client)
        ..debugIsDesktopOverride = false;

      tracker.debugWebAuth = (url, scheme) async {
        return 'anitube://mal-callback?code=c1&state=wrong';
      };
      expect(await tracker.signInMal(clientId: 'mal-client'), isNull);
      expect(tokenHits, 0);

      tracker.debugWebAuth = (url, scheme) async {
        final state = Uri.parse(url).queryParameters['state']!;
        return 'anitube://mal-callback?code=c2&state=$state';
      };
      final ok = await tracker.signInMal(clientId: 'mal-client');
      expect(ok, isNotNull);
      expect(ok!.accessToken, 'mob_tok');
      expect(tokenHits, 1);
    });
  });

  group('Account-Switching Safeguard', () {
    test('detects conflict when switching A -> B, supports cancel, clear-local, and same-account re-sign-in', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      await storage.saveLastSyncedAccountId('alice@example.com');
      await storage.saveSubscriptions([_sampleAnime(1, 'Alice Show')]);
      await storage.saveMangaBookmarks([
        const MangaSummary(
          id: 'm1',
          title: 'Alice Manga',
          coverImage: '',
          url: 'https://mangadex.org/title/m1',
          source: 'mangadex',
        ),
      ]);
      await storage.markSubscriptionDeleted(999);
      await storage.saveHistory([
        WatchHistoryItem(
          animeId: 1,
          animeTitle: 'Alice Show',
          animeCover: '',
          episodeNumber: 2,
          episodeId: 'ep2',
          totalEpisodes: 12,
          positionMs: 1000,
          durationMs: 2000,
          updatedAt: DateTime.utc(2026, 1, 1),
        ),
      ]);
      await storage.saveProfile(storage.loadProfile().copyWith(themeMode: 'light'));

      final fakeGoogle = GoogleSyncService(
        storage,
        client: MockClient((_) async => http.Response('{}', 200)),
      );
      final fakeAppwrite = AppwriteSyncService.forTest(
        client: MockClient((_) async => http.Response('{}', 200)),
      );
      final settings = SettingsProvider(storage, syncService: fakeGoogle);
      final bookmarks = BookmarkProvider(storage);
      final history = HistoryProvider(storage);
      settings.attachSyncProviders(bookmarks: bookmarks, history: history);

      // Regular sign-out preserves lastSyncedAccountId
      await settings.signOutGoogle();
      expect(storage.loadLastSyncedAccountId(), 'alice@example.com');

      // 1. Background session restore never prompts
      await settings.handleAppwriteSession('alice@example.com', 'Alice', triggerSync: false);
      expect(settings.needsAccountSwitchConfirmation('ALICE@EXAMPLE.COM'), isFalse);

      // 2. Switching to Bob with local data detects conflict; cancelling preserves Alice data
      bool prompted = false;
      final cancelled = await settings.signInWithGoogle(
        appwriteService: fakeAppwrite,
        appwriteSignInOverride: () async =>
            (userId: 'bob-id', email: 'bob@example.com', displayName: 'Bob'),
        onAccountSwitch: (prev, next) async {
          prompted = true;
          expect(prev, 'alice@example.com');
          expect(next, 'bob@example.com');
          return AccountSwitchChoice.cancel;
        },
      );
      expect(prompted, isTrue);
      expect(cancelled, isFalse);
      expect(storage.loadSubscriptions().map((a) => a.id), [1]);
      expect(storage.loadDeletedSubscriptions().containsKey(999), isTrue);
      expect(storage.loadLastSyncedAccountId(), 'alice@example.com');

      // 3. Clear Local & Load Cloud wipes Alice local data & tombstones, preserves UI theme
      final switched = await settings.signInWithGoogle(
        appwriteService: fakeAppwrite,
        appwriteSignInOverride: () async =>
            (userId: 'bob-id', email: 'bob@example.com', displayName: 'Bob'),
        onAccountSwitch: (_, _) async => AccountSwitchChoice.clearLocalAndLoadCloud,
      );
      expect(switched, isTrue);
      expect(storage.loadSubscriptions(), isEmpty);
      expect(storage.loadMangaBookmarks(), isEmpty);
      expect(storage.loadHistory(), isEmpty);
      expect(storage.loadDeletedSubscriptions(), isEmpty);
      expect(storage.loadLastSyncedAccountId(), 'bob@example.com');
      expect(storage.loadProfile().themeMode, 'light');

      // 4. Re-signing into Bob (case-insensitive) triggers zero conflict prompt
      bool rePrompted = false;
      final reSigned = await settings.signInWithGoogle(
        appwriteService: fakeAppwrite,
        appwriteSignInOverride: () async =>
            (userId: 'bob-id', email: 'BOB@EXAMPLE.COM', displayName: 'Bob'),
        onAccountSwitch: (_, _) async {
          rePrompted = true;
          return AccountSwitchChoice.cancel;
        },
      );
      expect(reSigned, isTrue);
      expect(rePrompted, isFalse);
    });
  });

  group('Atomic Episode Downloads', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('anitube_dl_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('MP4 download leaves neither .part nor final file on cancel/error, and atomically writes on success', () async {
      bool cancelMid = false;
      final cancelClient = MockClient.streaming((req, _) async {
        final ctrl = StreamController<List<int>>();
        scheduleMicrotask(() {
          ctrl.add([1, 2, 3, 4]);
          cancelMid = true;
          ctrl.add([5, 6, 7, 8]);
          ctrl.close();
        });
        return http.StreamedResponse(ctrl.stream, 200, contentLength: 8);
      });
      final dlCancel = DownloadService(
        client: cancelClient,
        downloadsDirOverride: () async => tempDir,
      );
      await expectLater(
        dlCancel.downloadEpisodeStream(
          streamUrl: 'https://cdn.example.com/ep1.mp4',
          headers: const {},
          fileBaseName: 'cancel_ep',
          onProgress: (_) {},
          isCancelled: () => cancelMid,
        ),
        throwsException,
      );
      expect(File('${tempDir.path}${Platform.pathSeparator}cancel_ep.mp4').existsSync(), isFalse);
      expect(File('${tempDir.path}${Platform.pathSeparator}cancel_ep.mp4.part').existsSync(), isFalse);

      // Failed download does not delete a pre-existing completed file
      final existing = File('${tempDir.path}${Platform.pathSeparator}existing_ep.mp4');
      await existing.writeAsBytes([9, 9, 9]);
      final errClient = MockClient.streaming((req, _) async {
        final ctrl = StreamController<List<int>>();
        scheduleMicrotask(() {
          ctrl.add([1, 2]);
          ctrl.addError(const SocketException('dropped'));
          ctrl.close();
        });
        return http.StreamedResponse(ctrl.stream, 200, contentLength: 10);
      });
      final dlErr = DownloadService(
        client: errClient,
        downloadsDirOverride: () async => tempDir,
      );
      await expectLater(
        dlErr.downloadEpisodeStream(
          streamUrl: 'https://cdn.example.com/existing_ep.mp4',
          headers: const {},
          fileBaseName: 'existing_ep',
          onProgress: (_) {},
        ),
        throwsException,
      );
      expect(existing.existsSync(), isTrue);
      expect(await existing.readAsBytes(), [9, 9, 9]);
      expect(File('${existing.path}.part').existsSync(), isFalse);

      // Successful download produces final file with no .part residue
      final okClient = MockClient.streaming((req, _) async {
        return http.StreamedResponse(
          Stream.value(const [0x00, 0x00, 0x00, 0x18]),
          200,
          contentLength: 4,
        );
      });
      final dlOk = DownloadService(
        client: okClient,
        downloadsDirOverride: () async => tempDir,
      );
      final out = await dlOk.downloadEpisodeStream(
        streamUrl: 'https://cdn.example.com/ok_ep.mp4',
        headers: const {},
        fileBaseName: 'ok_ep',
        onProgress: (_) {},
      );
      expect(out.existsSync(), isTrue);
      expect(await out.readAsBytes(), [0x00, 0x00, 0x00, 0x18]);
      expect(File('${out.path}.part').existsSync(), isFalse);
    });

    test('HLS .ts download cleans .part on failure and renames atomically on success', () async {
      final failClient = MockClient((req) async {
        if (req.url.path.endsWith('.m3u8')) {
          return http.Response('#EXTM3U\n#EXTINF:4.0,\nseg0.ts\n#EXTINF:4.0,\nseg1.ts\n', 200);
        }
        return http.Response('err', 500);
      });
      final dlFail = DownloadService(
        client: failClient,
        downloadsDirOverride: () async => tempDir,
      );
      await expectLater(
        dlFail.downloadEpisodeStream(
          streamUrl: 'https://cdn.example.com/ep2.m3u8',
          headers: const {},
          fileBaseName: 'hls_fail',
          onProgress: (_) {},
        ),
        throwsException,
      );
      expect(File('${tempDir.path}${Platform.pathSeparator}hls_fail.ts').existsSync(), isFalse);
      expect(File('${tempDir.path}${Platform.pathSeparator}hls_fail.ts.part').existsSync(), isFalse);

      final okClient = MockClient((req) async {
        if (req.url.path.endsWith('.m3u8')) {
          return http.Response('#EXTM3U\n#EXTINF:4.0,\nseg0.ts\n', 200);
        }
        return http.Response.bytes([0x47, 0x01, 0x02], 200);
      });
      final dlOk = DownloadService(
        client: okClient,
        downloadsDirOverride: () async => tempDir,
      );
      final out = await dlOk.downloadEpisodeStream(
        streamUrl: 'https://cdn.example.com/ep2.m3u8',
        headers: const {},
        fileBaseName: 'hls_ok',
        onProgress: (_) {},
      );
      expect(out.existsSync(), isTrue);
      expect(await out.readAsBytes(), [0x47, 0x01, 0x02]);
      expect(File('${out.path}.part').existsSync(), isFalse);
    });
  });
}
