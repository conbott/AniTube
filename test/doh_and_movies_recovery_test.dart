import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anitube/core/models/anime.dart';
import 'package:anitube/core/services/anilist_service.dart';
import 'package:anitube/core/services/animegg_scraper.dart';
import 'package:anitube/core/services/doh_http_client.dart';
import 'package:anitube/core/services/download_service.dart';
import 'package:anitube/core/services/hianime_scraper.dart';
import 'package:anitube/core/services/storage_service.dart';
import 'package:anitube/core/services/update_check_service.dart';
import 'package:anitube/providers/anime_provider.dart';
import 'package:anitube/providers/bookmark_provider.dart';
import 'package:anitube/providers/download_provider.dart';
import 'package:anitube/providers/history_provider.dart';
import 'package:anitube/providers/player_provider.dart';
import 'package:anitube/providers/settings_provider.dart';
import 'package:anitube/ui/screens/main_nav_screen.dart';
import 'package:anitube/ui/screens/movies_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  tearDown(() {
    DohHttpClient.setEnabled(false);
    DohHttpClient.resetAll(clearDns: true);
    AniListService.resetSharedThrottleState();
  });

  group('DohHttpClient Startup & Bidirectional Fallback Tests', () {
    test('SettingsProvider initializes DohHttpClient on startup and resets on toggle', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final profile = storage.loadProfile().copyWith(useDnsOverHttps: true);
      await storage.saveProfile(profile);

      DohHttpClient.useDnsOverHttps = false;
      final settings = SettingsProvider(storage);
      expect(settings.useDnsOverHttps, isTrue);
      expect(DohHttpClient.useDnsOverHttps, isTrue);

      settings.toggleDnsOverHttps(false);
      expect(settings.useDnsOverHttps, isFalse);
      expect(DohHttpClient.useDnsOverHttps, isFalse);
    });

    test('DoH ON falls back once to system DNS on DoH socket/TLS failure for GET and POST', () async {
      var dohCalls = 0;
      var directCalls = 0;

      final dohClient = DohHttpClient(
        isDohEnabled: () => true,
        dohClientOverride: MockClient((req) async {
          dohCalls++;
          if (req.method == 'POST') {
            throw const HandshakeException('TLS handshake failed on DoH IP');
          }
          throw const SocketException('DoH resolution failed');
        }),
        directClientOverride: MockClient((req) async {
          directCalls++;
          return http.Response(
            jsonEncode({'method': req.method, 'body': req.body, 'via': 'direct'}),
            200,
          );
        }),
      );

      final getRes = await dohClient.get(Uri.parse('https://example.com/feed'));
      expect(getRes.statusCode, equals(200));
      expect(jsonDecode(getRes.body)['via'], equals('direct'));
      expect(dohCalls, equals(1));
      expect(directCalls, equals(1));

      final postRes = await dohClient.post(
        Uri.parse('https://graphql.anilist.co'),
        headers: {'Content-Type': 'application/json'},
        body: '{"query":"{Viewer{id}}"}',
      );
      expect(postRes.statusCode, equals(200));
      final decoded = jsonDecode(postRes.body) as Map<String, dynamic>;
      expect(decoded['via'], equals('direct'));
      expect(decoded['method'], equals('POST'));
      expect(decoded['body'], equals('{"query":"{Viewer{id}}"}'));
      expect(dohCalls, equals(2));
      expect(directCalls, equals(2));
    });

    test('DoH OFF falls back once to DoH on connection-reset, handshake, or DNS lookup failure',
        () async {
      var directCalls = 0;
      var dohCalls = 0;

      final client = DohHttpClient(
        isDohEnabled: () => false,
        directClientOverride: MockClient((req) async {
          directCalls++;
          if (directCalls == 1) {
            throw const SocketException('Connection reset by peer');
          }
          if (directCalls == 2) {
            throw const HandshakeException('Connection terminated during handshake');
          }
          throw http.ClientException('Failed host lookup: graphql.anilist.co');
        }),
        dohClientOverride: MockClient((req) async {
          dohCalls++;
          return http.Response(
            jsonEncode({'via': 'doh', 'body': req.body}),
            200,
          );
        }),
      );

      final r1 = await client.post(
        Uri.parse('https://graphql.anilist.co'),
        body: '{"q":1}',
      );
      expect(r1.statusCode, equals(200));
      expect(jsonDecode(r1.body)['via'], equals('doh'));
      expect(jsonDecode(r1.body)['body'], equals('{"q":1}'));

      final r2 = await client.get(Uri.parse('https://graphql.anilist.co'));
      expect(r2.statusCode, equals(200));
      expect(jsonDecode(r2.body)['via'], equals('doh'));

      final r3 = await client.get(Uri.parse('https://graphql.anilist.co'));
      expect(r3.statusCode, equals(200));
      expect(jsonDecode(r3.body)['via'], equals('doh'));
      expect(directCalls, equals(3));
      expect(dohCalls, equals(3));
    });

    test('resolveHost returns null cleanly when DoH endpoints return empty Answer', () async {
      final client = DohHttpClient(
        isDohEnabled: () => true,
        dohLookupClient: MockClient(
          (_) async => http.Response(jsonEncode({'Answer': []}), 200),
        ),
      );
      final ip = await client.resolveHost('blocked.example.com');
      expect(ip, isNull);
    });

    test('dohConnectionFactory upgrades https connections via SecureSocket.secure with SNI',
        () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => await server.close());

      final receivedBytesCompleter = Completer<List<int>>();
      final sub = server.listen((clientSocket) {
        final collected = <int>[];
        clientSocket.listen(
          (chunk) {
            collected.addAll(chunk);
            if (!receivedBytesCompleter.isCompleted && collected.length >= 20) {
              receivedBytesCompleter.complete(collected);
              clientSocket.destroy();
            }
          },
          onError: (_) {},
        );
      });
      addTearDown(sub.cancel);

      final dohClient = DohHttpClient(
        isDohEnabled: () => true,
        dohLookupClient: MockClient((_) async {
          return http.Response(
            jsonEncode({
              'Answer': [
                {'type': 1, 'data': '127.0.0.1', 'TTL': 60},
              ],
            }),
            200,
          );
        }),
      );
      addTearDown(dohClient.close);

      final task = await dohClient.dohConnectionFactoryForTest(
        Uri.parse('https://graphql.anilist.co:${server.port}/'),
      );

      // SecureSocket.secure sends a TLS ClientHello (0x16 0x03) with SNI 'graphql.anilist.co',
      // and rejects cleanly when the loopback raw server destroys the socket.
      await expectLater(task.socket, throwsA(isA<Exception>()));

      final helloBytes = await receivedBytesCompleter.future.timeout(
        const Duration(seconds: 3),
      );
      expect(helloBytes[0], equals(0x16)); // TLS Handshake record
      expect(helloBytes[1], equals(0x03)); // TLS version major
      final helloAscii = String.fromCharCodes(helloBytes);
      expect(helloAscii, contains('graphql.anilist.co'));
    });

    test('dohConnectionFactory keeps plain Socket for non-https URIs', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => await server.close());
      final sub = server.listen((s) => s.destroy());
      addTearDown(sub.cancel);

      final dohClient = DohHttpClient(
        isDohEnabled: () => true,
        dohLookupClient: MockClient((_) async {
          return http.Response(
            jsonEncode({
              'Answer': [
                {'type': 1, 'data': '127.0.0.1', 'TTL': 60},
              ],
            }),
            200,
          );
        }),
      );
      addTearDown(dohClient.close);

      final task = await dohClient.dohConnectionFactoryForTest(
        Uri.parse('http://plain.example.test:${server.port}/'),
      );
      final sock = await task.socket;
      expect(sock, isNot(isA<SecureSocket>()));
      sock.destroy();
    });

    test('DoH ON falls back on HTTP 400 TLS/protocol mismatch but preserves normal 400 errors',
        () async {
      var mode = 'tls_400';
      var directCalls = 0;

      final client = DohHttpClient(
        isDohEnabled: () => true,
        dohClientOverride: MockClient((_) async {
          if (mode == 'tls_400') {
            return http.Response(
              '<html><body>400 Bad Request: The plain HTTP request was sent to HTTPS port</body></html>',
              400,
            );
          }
          return http.Response('{"errors":[{"message":"Validation failed"}]}', 400);
        }),
        directClientOverride: MockClient((req) async {
          directCalls++;
          return http.Response(jsonEncode({'recovered': true, 'body': req.body}), 200);
        }),
      );

      final recovered = await client.post(
        Uri.parse('https://graphql.anilist.co'),
        body: '{"query":"test"}',
      );
      expect(recovered.statusCode, equals(200));
      expect(jsonDecode(recovered.body)['recovered'], isTrue);
      expect(directCalls, equals(1));

      mode = 'api_400';
      final apiErr = await client.post(
        Uri.parse('https://graphql.anilist.co'),
        body: '{"query":"bad"}',
      );
      expect(apiErr.statusCode, equals(400));
      expect(apiErr.body, contains('Validation failed'));
      expect(directCalls, equals(1));
    });

    test('AniListService respects Retry-After header (clamped 1s..3s), 600ms fallback, and maxAttempts=2 cap on 429',
        () async {
      final recordedBackoffs = <Duration>[];
      var callNum = 0;

      final svc = AniListService(
        retryDelay: Duration.zero,
        onBackoff: recordedBackoffs.add,
        client: MockClient((_) async {
          callNum++;
          if (callNum == 1) {
            return http.Response('Rate limited', 429, headers: {'Retry-After': '10'});
          }
          return http.Response(
            jsonEncode({
              'data': {'Page': {'media': []}},
            }),
            200,
          );
        }),
      );

      final movies = await svc.getMovies();
      expect(movies, isEmpty);
      expect(callNum, equals(2));
      expect(recordedBackoffs, equals([const Duration(seconds: 3)]));

      // Verify unheadered 429 uses 600ms backoff and caps at maxAttempts = 2 (at most 1 retry)
      AniListService.resetSharedThrottleState();
      recordedBackoffs.clear();
      var persistentCalls = 0;
      final persistentSvc = AniListService(
        retryDelay: Duration.zero,
        onBackoff: recordedBackoffs.add,
        client: MockClient((req) async {
          if (req.url.host == 'graphql.anilist.co') {
            persistentCalls++;
            return http.Response('Rate limited', 429);
          }
          return http.Response('Unavailable', 503);
        }),
      );
      await expectLater(persistentSvc.getMovies(forceRefresh: true), throwsException);
      expect(persistentCalls, equals(2));
      expect(recordedBackoffs, equals([const Duration(milliseconds: 600)]));
    });
  });

  group('MoviesScreen Error State, Retry Recovery & Lazy-Load Tests', () {
    Map<String, dynamic> sampleMoviePayload() {
      return {
        'data': {
          'Page': {
            'media': [
              {
                'id': 21519,
                'idMal': 32281,
                'title': {
                  'romaji': 'Kimi no Na wa.',
                  'english': 'Your Name.',
                  'native': '君の名は。',
                },
                'coverImage': {'large': ''},
                'format': 'MOVIE',
                'status': 'FINISHED',
                'seasonYear': 2016,
                'averageScore': 88,
                'genres': ['Drama', 'Romance'],
                'studios': {'nodes': []},
                'relations': {'edges': []},
              },
            ],
          },
        },
      };
    }

    Widget wrapMoviesApp({
      required StorageService storage,
      required AnimeProvider animeProvider,
      required Widget child,
    }) {
      return MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsProvider(storage)),
          ChangeNotifierProvider(create: (_) => BookmarkProvider(storage)),
          ChangeNotifierProvider(create: (_) => HistoryProvider(storage)),
          ChangeNotifierProvider(create: (_) => DownloadProvider(storage, DownloadService())),
          ChangeNotifierProvider<AnimeProvider>.value(value: animeProvider),
          ChangeNotifierProvider(
            create: (_) => PlayerProvider(
              HiAnimeScraper(client: MockClient((_) async => http.Response('', 200))),
              animeggScraper: AnimeggScraper(client: MockClient((_) async => http.Response('', 200))),
            ),
          ),
        ],
        child: MaterialApp(theme: ThemeData.dark(), home: child),
      );
    }

    testWidgets('MoviesScreen renders Retry error state on fetch failure and recovers on Retry tap',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();

      var shouldFail = true;
      final aniList = AniListService(
        retryDelay: Duration.zero,
        client: MockClient((_) async {
          if (shouldFail) {
            throw const SocketException('Connection reset');
          }
          return http.Response.bytes(
            utf8.encode(jsonEncode(sampleMoviePayload())),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      final animeProv = AnimeProvider(aniList);

      await tester.pumpWidget(
        wrapMoviesApp(
          storage: storage,
          animeProvider: animeProv,
          child: const MoviesScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('No anime movies available'), findsNothing);
      expect(
        find.text('Failed to load movies. Check internet connection.'),
        findsOneWidget,
      );
      expect(find.text('Retry'), findsOneWidget);

      // Recover on Retry tap
      shouldFail = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(find.text('Retry'), findsNothing);
      expect(find.text('Your Name.'), findsAtLeastNWidgets(1));
    });

    testWidgets('MoviesScreen inside MainNavScreen lazy-loads on Movies tab visit and auto-retries after error',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();

      var moviesFetchCalls = 0;
      var failMovies = true;

      final aniList = AniListService(
        retryDelay: Duration.zero,
        client: MockClient((req) async {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          final q = body['query'] as String? ?? '';
          if (q.contains('format: MOVIE')) {
            moviesFetchCalls++;
            if (failMovies) {
              throw const SocketException('Simulated transient failure');
            }
            return http.Response.bytes(
              utf8.encode(jsonEncode(sampleMoviePayload())),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response.bytes(
            utf8.encode(jsonEncode({'data': {'Page': {'media': [], 'airingSchedules': []}}})),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      final animeProv = AnimeProvider(aniList);
      final prefs = await SharedPreferences.getInstance();
      final silentUpdateSvc = UpdateCheckService(
        prefs: prefs,
        versionReader: () async => '1.0.1',
        client: MockClient((_) async => http.Response('', 500)),
      );

      await tester.pumpWidget(
        wrapMoviesApp(
          storage: storage,
          animeProvider: animeProv,
          child: MainNavScreen(updateCheckService: silentUpdateSvc),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Cold launch on Home tab (index 0) must NOT fire Movies fetch eagerly!
      expect(moviesFetchCalls, equals(0));

      // Switch to Movies tab -> triggers lazy load (fails first time)
      await tester.tap(find.text('Movies'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(moviesFetchCalls, greaterThanOrEqualTo(1));
      expect(find.text('Retry'), findsOneWidget);

      // Switch away to Home tab, allow Movies to succeed, then switch back -> auto-retries!
      failMovies = false;
      await tester.tap(find.text('Home'));
      await tester.pump();
      await tester.tap(find.text('Movies'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Your Name.'), findsAtLeastNWidgets(1));
      expect(find.text('Retry'), findsNothing);
    });

    testWidgets('MoviesScreen keeps loaded movies grid visible with compact retry banner on refresh failure',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();

      var shouldFail = false;
      final aniList = AniListService(
        retryDelay: Duration.zero,
        client: MockClient((_) async {
          if (shouldFail) {
            throw const SocketException('Temporary refresh timeout');
          }
          return http.Response.bytes(
            utf8.encode(jsonEncode(sampleMoviePayload())),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      final animeProv = AnimeProvider(aniList);

      await tester.pumpWidget(
        wrapMoviesApp(
          storage: storage,
          animeProvider: animeProv,
          child: const MoviesScreen(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Your Name.'), findsAtLeastNWidgets(1));
      expect(find.byKey(const ValueKey('movies_refresh_error_banner')), findsNothing);

      // Fail a refresh -> loaded movies stay visible AND compact retry banner appears
      shouldFail = true;
      await animeProv.fetchMovies(refresh: true);
      await tester.pumpAndSettle();

      expect(find.text('Your Name.'), findsAtLeastNWidgets(1));
      expect(find.byKey(const ValueKey('movies_refresh_error_banner')), findsOneWidget);
      expect(find.byKey(const ValueKey('movies_banner_retry_button')), findsOneWidget);

      // Tap Retry on banner -> recovers and removes banner
      shouldFail = false;
      await tester.tap(find.byKey(const ValueKey('movies_banner_retry_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('movies_refresh_error_banner')), findsNothing);
      expect(find.text('Your Name.'), findsAtLeastNWidgets(1));
    });
  });

  group('AniList Single-Query Home, Caching & 429 Handling Tests', () {
    Map<String, dynamic> mediaJson(
      int id,
      String title, {
      String status = 'RELEASING',
      String format = 'TV',
    }) =>
        {
          'id': id,
          'idMal': id,
          'title': {'romaji': title, 'english': title, 'native': ''},
          'coverImage': {'large': ''},
          'format': format,
          'status': status,
          'averageScore': 85,
          'genres': ['Action'],
          'studios': {'nodes': []},
          'relations': {'edges': []},
        };

    test('fetchHomeData / getHomeFeeds fetches all 5 home feeds in 1 HTTP POST and deduplicates concurrent calls',
        () async {
      var httpPostCount = 0;
      final svc = AniListService(
        retryDelay: Duration.zero,
        client: MockClient((req) async {
          httpPostCount++;
          await Future<void>.delayed(const Duration(milliseconds: 10));
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'data': {
                'trending': {
                  'media': [mediaJson(1, 'Trending Show')],
                },
                'popularSeason': {
                  'media': [mediaJson(2, 'Season Show')],
                },
                'popularReleasing': {
                  'media': [mediaJson(3, 'Releasing Show')],
                },
                'topRated': {
                  'media': [mediaJson(4, 'Top Show', status: 'FINISHED')],
                },
                'upcomingNotReleased': {
                  'media': [mediaJson(5, 'Upcoming Show', status: 'NOT_YET_RELEASED')],
                },
                'upcomingTheatrical': {'media': []},
                'recentSchedules1': {
                  'airingSchedules': [
                    {
                      'id': 101,
                      'episode': 4,
                      'airingAt': 1700000000,
                      'media': mediaJson(6, 'Recent Episode Show'),
                    },
                  ],
                },
                'recentSchedules2': {'airingSchedules': []},
              },
            })),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      final prov = AnimeProvider(svc);
      // Fire 3 simultaneous fetchHomeData() calls
      await Future.wait([
        prov.fetchHomeData(),
        prov.fetchHomeData(),
        prov.fetchHomeData(),
      ]);

      expect(httpPostCount, equals(1));
      expect(prov.trending.map((a) => a.displayTitle), contains('Trending Show'));
      expect(prov.popularSeason.map((a) => a.displayTitle), containsAll(['Season Show', 'Releasing Show']));
      expect(prov.topRated.map((a) => a.displayTitle), contains('Top Show'));
      expect(prov.upcoming.map((a) => a.displayTitle), contains('Upcoming Show'));
      expect(prov.recentEpisodes.map((e) => e.anime.displayTitle), contains('Recent Episode Show'));
    });

    test('Identical AniList queries within cache TTL hit memory cache and persistent 429 shows rate-limit error',
        () async {
      var now = DateTime.utc(2026, 6, 1, 12, 0);
      var httpCalls = 0;
      var return429 = false;

      final svc = AniListService(
        retryDelay: Duration.zero,
        cacheTtl: const Duration(minutes: 3),
        clock: () => now,
        client: MockClient((_) async {
          httpCalls++;
          if (return429) {
            return http.Response('Too Many Requests', 429, headers: {'Retry-After': '2'});
          }
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'data': {
                'Page': {
                  'media': [mediaJson(10, 'Cached Anime')],
                },
              },
            })),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      final first = await svc.getTrending(page: 1, perPage: 20);
      expect(first.length, equals(1));
      expect(httpCalls, equals(1));

      // Within 3-minute TTL -> served from cache (0 additional HTTP calls)
      now = now.add(const Duration(minutes: 2));
      final second = await svc.getTrending(page: 1, perPage: 20);
      expect(second.length, equals(1));
      expect(httpCalls, equals(1));

      // After 3-minute TTL expires and AniList returns 429 -> AnimeProvider sets rate-limit message
      now = now.add(const Duration(minutes: 2));
      return429 = true;
      final prov = AnimeProvider(svc);
      await prov.fetchHomeData();
      expect(
        prov.homeError,
        equals('AniList rate limit reached. Wait a few seconds and tap Retry.'),
      );

      await prov.fetchMovies(refresh: true);
      expect(
        prov.moviesError,
        equals('AniList rate limit reached. Wait a few seconds and tap Retry.'),
      );
    });

    test('When AniList returns 429 on fetchMovies, Jikan v4 fallback populates movies with no error',
        () async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final requestedUrls = <Uri>[];

      final svc = AniListService(
        retryDelay: Duration.zero,
        client: MockClient((request) async {
          requestedUrls.add(request.url);
          if (request.url.host == 'graphql.anilist.co') {
            return http.Response('Too Many Requests', 429, headers: {'Retry-After': '1'});
          }
          if (request.url.host == 'api.jikan.moe') {
            return http.Response.bytes(
              utf8.encode(jsonEncode({
                'pagination': {'has_next_page': true},
                'data': [
                  {
                    'mal_id': 5114,
                    'title': 'Spirited Away Fallback',
                    'title_english': 'Spirited Away',
                    'title_japanese': 'Sen to Chihiro no Kamikakushi',
                    'synopsis': 'Chihiro wanders into a spirit world.',
                    'type': 'Movie',
                    'episodes': 1,
                    'status': 'Finished Airing',
                    'score': 8.9,
                    'popularity': 42,
                    'year': 2001,
                    'genres': [
                      {'name': 'Adventure'},
                      {'name': 'Fantasy'},
                    ],
                    'images': {
                      'jpg': {
                        'large_image_url': 'https://cdn.example.com/spirited.jpg',
                        'image_url': 'https://cdn.example.com/spirited_sm.jpg',
                      },
                    },
                  },
                ],
              })),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response('Not found', 404);
        }),
      );

      final prov = AnimeProvider(svc, storage: storage);
      await prov.fetchMovies(refresh: true);

      expect(prov.moviesError, isNull);
      expect(prov.movies.length, equals(1));
      expect(prov.movies.first.id, equals(5114));
      expect(prov.movies.first.englishTitle, equals('Spirited Away'));
      expect(prov.movies.first.averageScore, equals(89));
      expect(
        requestedUrls.any(
          (u) =>
              u.host == 'api.jikan.moe' &&
              u.path == '/v4/anime' &&
              u.queryParameters['type'] == 'movie' &&
              u.queryParameters['sfw'] == 'true',
        ),
        isTrue,
      );

      // Default movies (recent page 1) were also persisted in StorageService cache
      final persisted = storage.loadCachedDefaultMovies();
      expect(persisted.length, equals(1));
      expect(persisted.first.englishTitle, equals('Spirited Away'));
    });

    test('If both AniList 429 and Jikan fail, cached default Movies restore onto MoviesScreen with compact banner',
        () async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();

      // Seed cache via a successful first fetch
      final okClient = MockClient((request) async {
        return http.Response.bytes(
          utf8.encode(jsonEncode({
            'data': {
              'Page': {
                'pageInfo': {'hasNextPage': false},
                'media': [mediaJson(777, 'Cached Film')],
              },
            },
          })),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final warmupProv = AnimeProvider(
        AniListService(retryDelay: Duration.zero, client: okClient),
        storage: storage,
      );
      await warmupProv.fetchMovies(refresh: true);
      expect(storage.loadCachedDefaultMovies().length, equals(1));

      // Cold relaunch where both AniList (429) and Jikan (503) fail
      final offlineSvc = AniListService(
        retryDelay: Duration.zero,
        client: MockClient((request) async {
          if (request.url.host == 'graphql.anilist.co') {
            return http.Response('Too Many Requests', 429);
          }
          return http.Response('Service Unavailable', 503);
        }),
      );
      final prov = AnimeProvider(offlineSvc, storage: storage);
      await prov.fetchMovies(refresh: true);

      expect(prov.movies.length, equals(1));
      expect(prov.movies.first.displayTitle, equals('Cached Film'));
      expect(
        prov.moviesError,
        equals('AniList rate limit reached. Wait a few seconds and tap Retry.'),
      );
    });

    test('fetchHomeData populates provider.movies in the same 1 HTTP POST and fetchMovies triggers 0 extra HTTP calls',
        () async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      var httpPostCount = 0;

      final svc = AniListService(
        retryDelay: Duration.zero,
        client: MockClient((req) async {
          httpPostCount++;
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'data': {
                'trending': {
                  'media': [mediaJson(1, 'Home Trending')],
                },
                'popularSeason': {'media': []},
                'popularReleasing': {'media': []},
                'topRated': {'media': []},
                'upcomingNotReleased': {'media': []},
                'upcomingTheatrical': {'media': []},
                'recentSchedules1': {'airingSchedules': []},
                'recentSchedules2': {'airingSchedules': []},
                'recentMovies': {
                  'media': [mediaJson(701, 'Piggybacked Film', format: 'MOVIE', status: 'FINISHED')],
                },
              },
            })),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      final prov = AnimeProvider(svc, storage: storage);
      await prov.fetchHomeData();

      expect(httpPostCount, equals(1));
      expect(prov.movies.length, equals(1));
      expect(prov.movies.first.displayTitle, equals('Piggybacked Film'));
      expect(prov.moviesError, isNull);
      expect(storage.loadCachedDefaultMovies().first.displayTitle, equals('Piggybacked Film'));

      // Switching to Movies tab calls fetchMovies() -> 0 extra HTTP requests
      await prov.fetchMovies();
      expect(httpPostCount, equals(1));
    });

    test('Slow timing-out Jikan fallback aborts quickly (4s) and hydrates cached movies immediately before network',
        () async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      await storage.saveCachedDefaultMovies([
        Anime.fromAniListJson(mediaJson(901, 'Pre-Cached Film', format: 'MOVIE', status: 'FINISHED')),
      ]);

      final svc = AniListService(
        retryDelay: Duration.zero,
        client: MockClient((request) async {
          if (request.url.host == 'graphql.anilist.co') {
            return http.Response('Too Many Requests', 429);
          }
          // Hang Jikan well beyond the 4s timeout to prove fast abort
          await Future<void>.delayed(const Duration(seconds: 25));
          return http.Response('{"data":[]}', 200);
        }),
      );

      final prov = AnimeProvider(svc, storage: storage);
      var sawCachedWhileLoading = false;
      prov.addListener(() {
        if (prov.isMoviesLoading && prov.movies.any((m) => m.displayTitle == 'Pre-Cached Film')) {
          sawCachedWhileLoading = true;
        }
      });

      final sw = Stopwatch()..start();
      await prov.fetchMovies(refresh: true);
      sw.stop();

      expect(sawCachedWhileLoading, isTrue);
      expect(sw.elapsed, lessThan(const Duration(seconds: 8)));
      expect(prov.movies.length, equals(1));
      expect(prov.movies.first.displayTitle, equals('Pre-Cached Film'));
      expect(
        prov.moviesError,
        equals('AniList rate limit reached. Wait a few seconds and tap Retry.'),
      );
    });

    test('Global static AniList throttle shares 429 cooldown across separate AniListService instances',
        () async {
      var now = DateTime.utc(2026, 6, 1, 12, 0);
      final seenBackoffs = <Duration>[];

      final svcA = AniListService(
        retryDelay: Duration.zero,
        clock: () => now,
        onBackoff: seenBackoffs.add,
        client: MockClient((_) async => http.Response('Too Many Requests', 429, headers: {'Retry-After': '10'})),
      );
      final svcB = AniListService(
        retryDelay: Duration.zero,
        clock: () => now,
        onBackoff: seenBackoffs.add,
        client: MockClient((_) async {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'data': {'Page': {'media': []}}})),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      // 429 on svcA sets shared cooldown (clamped to 3s max!)
      await expectLater(svcA.getTrending(page: 1, perPage: 5), throwsException);
      expect(seenBackoffs.any((d) => d == const Duration(seconds: 3)), isTrue);

      seenBackoffs.clear();
      // Subsequent call on a brand new AniListService instance sees the remaining shared cooldown
      await svcB.getTrending(page: 1, perPage: 5);
      expect(seenBackoffs, contains(const Duration(seconds: 3)));
    });
  });
}
