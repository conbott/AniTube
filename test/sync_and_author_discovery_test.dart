import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:anitube/core/models/anime.dart';
import 'package:anitube/core/models/manga.dart';
import 'package:anitube/core/models/read_history.dart';
import 'package:anitube/core/models/watch_history.dart';
import 'package:anitube/core/services/anilist_service.dart';
import 'package:anitube/core/services/appwrite_sync_service.dart';
import 'package:anitube/core/services/download_service.dart';
import 'package:anitube/core/services/google_sync_service.dart';
import 'package:anitube/core/services/hianime_scraper.dart';
import 'package:anitube/core/services/mangaball_service.dart';
import 'package:anitube/core/services/mangadex_service.dart';
import 'package:anitube/core/services/mangakatana_service.dart';
import 'package:anitube/core/services/storage_service.dart';
import 'package:anitube/core/services/xcomic_service.dart';
import 'package:anitube/core/utils/manga_deduplicator.dart';
import 'package:anitube/providers/anime_provider.dart';
import 'package:anitube/providers/bookmark_provider.dart';
import 'package:anitube/providers/download_provider.dart';
import 'package:anitube/providers/history_provider.dart';
import 'package:anitube/providers/player_provider.dart';
import 'package:anitube/providers/settings_provider.dart';
import 'package:anitube/ui/screens/author_works_screen.dart';
import 'package:anitube/ui/screens/main_nav_screen.dart';
import 'package:anitube/ui/screens/manga_detail_screen.dart';
import 'package:anitube/ui/widgets/manga_network_image.dart';

void main() {
  group('Bidirectional Startup Cloud Sync', () {
    test(
      'Remote newer watch/read progress on phone wins on Windows startup, refreshes Providers immediately, and skips redundant PATCH',
      () async {
        SharedPreferences.setMockInitialValues({});
        final storage = await StorageService.init();
        await storage.saveHistory([
          WatchHistoryItem(
            animeId: 21,
            animeTitle: 'One Piece',
            animeCover: 'https://img/op.jpg',
            episodeNumber: 1,
            episodeId: 'ep-1',
            totalEpisodes: 1100,
            positionMs: 120000,
            durationMs: 1440000,
            updatedAt: DateTime.utc(2026, 6, 1, 10, 0, 0),
          ),
        ]);
        await storage.saveReadHistory([
          ReadHistoryItem(
            seriesId: 'solo-leveling',
            source: 'mangadex',
            title: 'Solo Leveling',
            coverImage: 'https://img/sl.jpg',
            chapterId: 'ch-1',
            chapterTitle: 'Ch. 1',
            chapterNumber: 1,
            chapterIndex: 0,
            pageIndex: 2,
            totalPages: 20,
            updatedAt: DateTime.utc(2026, 6, 1, 10, 0, 0),
          ),
        ]);

        final bookmarks = BookmarkProvider(storage);
        final history = HistoryProvider(storage);
        expect(history.getHistoryForAnime(21)?.episodeNumber, equals(1));
        expect(history.getHistoryForAnime(21)?.positionMs, equals(120000));

        final remoteJson = jsonEncode({
          'version': 2,
          'profile': storage.loadProfile().toJson()
            ..remove('customAvatarPath')
            ..remove('customSyncDir')
            ..remove('lastCloudSyncIso'),
          'totalWatchedSeconds': history.totalWatchedSeconds,
          'subscriptions': [],
          'mangaBookmarks': [],
          'seenEpisodes': {},
          'history': [
            WatchHistoryItem(
              animeId: 21,
              animeTitle: 'One Piece',
              animeCover: 'https://img/op.jpg',
              episodeNumber: 2,
              episodeId: 'ep-2',
              totalEpisodes: 1100,
              positionMs: 450000,
              durationMs: 1440000,
              updatedAt: DateTime.utc(2026, 6, 1, 12, 0, 0),
            ).toJson(),
          ],
          'readHistory': [
            ReadHistoryItem(
              seriesId: 'solo-leveling',
              source: 'mangadex',
              title: 'Solo Leveling',
              coverImage: 'https://img/sl.jpg',
              chapterId: 'ch-5',
              chapterTitle: 'Ch. 5',
              chapterNumber: 5,
              chapterIndex: 4,
              pageIndex: 10,
              totalPages: 20,
              updatedAt: DateTime.utc(2026, 6, 1, 12, 0, 0),
            ).toJson(),
          ],
        });

        int patchCount = 0;
        final mockClient = MockClient((req) async {
          if (req.url.path.endsWith('/account/sessions/token')) {
            return http.Response(jsonEncode({'secret': 'sess_1'}), 201);
          }
          if (req.url.path.endsWith('/account')) {
            return http.Response(
              jsonEncode({'\$id': 'u1', 'email': 'u@example.com', 'name': 'User'}),
              200,
            );
          }
          if (req.method == 'GET' && req.url.path.endsWith('/documents/u1')) {
            return http.Response(
              jsonEncode({'\$id': 'u1', 'backupJson': remoteJson}),
              200,
            );
          }
          if (req.method == 'PATCH' && req.url.path.endsWith('/documents/u1')) {
            patchCount++;
            return http.Response(jsonEncode({'\$id': 'u1'}), 200);
          }
          return http.Response('', 404);
        });

        final aw = AppwriteSyncService.forTest(client: mockClient);
        await aw.initialize(customProjectId: 'proj_sync_1');
        await aw.exchangeTokenAndFetchUser(userId: 'u1', secret: 'sec_1');

        final ok = await aw.syncBidirectional(
          storage,
          bookmarkProvider: bookmarks,
          historyProvider: history,
        );
        expect(ok, isTrue);

        // Live Providers updated immediately from remote newer progress
        final updatedWatch = history.getHistoryForAnime(21);
        expect(updatedWatch, isNotNull);
        expect(updatedWatch!.episodeNumber, equals(2));
        expect(updatedWatch.positionMs, equals(450000));

        final updatedRead = history.getLastReadForSeries('mangadex', 'solo-leveling');
        expect(updatedRead, isNotNull);
        expect(updatedRead!.chapterNumber, equals(5.0));
        expect(updatedRead.pageIndex, equals(10));

        // Merged state == remote state, so no PATCH write was issued
        expect(patchCount, equals(0));
      },
    );

    test(
      'Offline local newer progress and UTC tie-break higher progress win and push merged state to cloud',
      () async {
        SharedPreferences.setMockInitialValues({});
        final storage = await StorageService.init();
        final tieUtc = DateTime.utc(2026, 6, 1, 15, 0, 0);

        await storage.saveHistory([
          WatchHistoryItem(
            animeId: 21,
            animeTitle: 'One Piece',
            animeCover: 'https://img/op.jpg',
            episodeNumber: 4,
            episodeId: 'ep-4',
            totalEpisodes: 1100,
            positionMs: 600000,
            durationMs: 1440000,
            updatedAt: DateTime.utc(2026, 6, 1, 14, 0, 0),
          ),
          WatchHistoryItem(
            animeId: 99,
            animeTitle: 'Gintama',
            animeCover: 'https://img/gin.jpg',
            episodeNumber: 3,
            episodeId: 'ep-3',
            totalEpisodes: 201,
            positionMs: 500000,
            durationMs: 1440000,
            updatedAt: tieUtc,
          ),
        ]);
        await storage.saveReadHistory([
          ReadHistoryItem(
            seriesId: 'berserk',
            source: 'mangakatana',
            title: 'Berserk',
            coverImage: '',
            chapterId: 'ch-10',
            chapterTitle: 'Ch. 10',
            chapterNumber: 10,
            chapterIndex: 9,
            pageIndex: 15,
            totalPages: 30,
            updatedAt: tieUtc,
          ),
        ]);

        final remoteJson = jsonEncode({
          'version': 2,
          'profile': storage.loadProfile().toJson()
            ..remove('customAvatarPath')
            ..remove('customSyncDir')
            ..remove('lastCloudSyncIso'),
          'totalWatchedSeconds': 0,
          'subscriptions': [],
          'mangaBookmarks': [],
          'seenEpisodes': {},
          'history': [
            WatchHistoryItem(
              animeId: 21,
              animeTitle: 'One Piece',
              animeCover: 'https://img/op.jpg',
              episodeNumber: 2,
              episodeId: 'ep-2',
              totalEpisodes: 1100,
              positionMs: 450000,
              durationMs: 1440000,
              updatedAt: DateTime.utc(2026, 6, 1, 12, 0, 0),
            ).toJson(),
            WatchHistoryItem(
              animeId: 99,
              animeTitle: 'Gintama',
              animeCover: 'https://img/gin.jpg',
              episodeNumber: 3,
              episodeId: 'ep-3',
              totalEpisodes: 201,
              positionMs: 300000,
              durationMs: 1440000,
              updatedAt: tieUtc,
            ).toJson(),
          ],
          'readHistory': [
            ReadHistoryItem(
              seriesId: 'berserk',
              source: 'mangakatana',
              title: 'Berserk',
              coverImage: '',
              chapterId: 'ch-10',
              chapterTitle: 'Ch. 10',
              chapterNumber: 10,
              chapterIndex: 9,
              pageIndex: 6,
              totalPages: 30,
              updatedAt: tieUtc,
            ).toJson(),
          ],
        });

        String? pushedBackupJson;
        int patchCount = 0;
        final mockClient = MockClient((req) async {
          if (req.url.path.endsWith('/account/sessions/token')) {
            return http.Response(jsonEncode({'secret': 'sess_1'}), 201);
          }
          if (req.url.path.endsWith('/account')) {
            return http.Response(
              jsonEncode({'\$id': 'u1', 'email': 'u@example.com', 'name': 'User'}),
              200,
            );
          }
          if (req.method == 'GET' && req.url.path.endsWith('/documents/u1')) {
            return http.Response(
              jsonEncode({'\$id': 'u1', 'backupJson': remoteJson}),
              200,
            );
          }
          if (req.method == 'PATCH' && req.url.path.endsWith('/documents/u1')) {
            patchCount++;
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            pushedBackupJson = (body['data'] as Map<String, dynamic>)['backupJson'] as String?;
            return http.Response(jsonEncode({'\$id': 'u1'}), 200);
          }
          return http.Response('', 404);
        });

        final history = HistoryProvider(storage);
        final aw = AppwriteSyncService.forTest(client: mockClient);
        await aw.initialize(customProjectId: 'proj_sync_2');
        await aw.exchangeTokenAndFetchUser(userId: 'u1', secret: 'sec_2');

        final ok = await aw.syncBidirectional(
          storage,
          historyProvider: history,
        );
        expect(ok, isTrue);
        expect(patchCount, equals(1));
        expect(pushedBackupJson, isNotNull);

        expect(history.getHistoryForAnime(21)!.episodeNumber, equals(4));
        expect(history.getHistoryForAnime(21)!.positionMs, equals(600000));
        expect(history.getHistoryForAnime(99)!.positionMs, equals(500000));
        expect(
          history.getLastReadForSeries('mangakatana', 'berserk')!.pageIndex,
          equals(15),
        );

        final pushedMap = jsonDecode(pushedBackupJson!) as Map<String, dynamic>;
        final pushedHist = (pushedMap['history'] as List<dynamic>)
            .cast<Map<String, dynamic>>()
            .map(WatchHistoryItem.fromJson)
            .toList();
        expect(pushedHist.firstWhere((h) => h.animeId == 21).episodeNumber, equals(4));
        expect(pushedHist.firstWhere((h) => h.animeId == 99).positionMs, equals(500000));
      },
    );

    test(
      'Bookmark removal tombstones sync across Windows and Android without resurrecting deleted entries',
      () async {
        // Shared mock Appwrite cloud state
        String? cloudBackupJson;

        MockClient makeClient() => MockClient((req) async {
              if (req.url.path.endsWith('/account/sessions/token')) {
                return http.Response(jsonEncode({'secret': 'sess_1'}), 201);
              }
              if (req.url.path.endsWith('/account')) {
                return http.Response(
                  jsonEncode({'\$id': 'u1', 'email': 'u@example.com', 'name': 'User'}),
                  200,
                );
              }
              if (req.method == 'GET' && req.url.path.endsWith('/documents/u1')) {
                if (cloudBackupJson == null) return http.Response('', 404);
                return http.Response(
                  jsonEncode({'\$id': 'u1', 'backupJson': cloudBackupJson}),
                  200,
                );
              }
              if (req.method == 'POST' && req.url.path.endsWith('/documents')) {
                cloudBackupJson =
                    (jsonDecode(req.body)['data'] as Map<String, dynamic>)['backupJson']
                        as String?;
                return http.Response(jsonEncode({'\$id': 'u1'}), 201);
              }
              if (req.method == 'PATCH' && req.url.path.endsWith('/documents/u1')) {
                cloudBackupJson =
                    (jsonDecode(req.body)['data'] as Map<String, dynamic>)['backupJson']
                        as String?;
                return http.Response(jsonEncode({'\$id': 'u1'}), 200);
              }
              return http.Response('', 404);
            });

        final animeA = Anime(
          id: 101,
          title: 'Frieren',
          englishTitle: 'Frieren',
          nativeTitle: '',
          coverImage: 'https://img/frieren.jpg',
          description: '',
          format: 'TV',
          status: 'FINISHED',
          averageScore: 91,
          genres: const ['Adventure'],
          studios: const ['Madhouse'],
        );
        const mangaA = MangaSummary(
          id: 'md-101',
          title: 'Witch Hat Atelier',
          url: 'https://mangadex.org/title/md-101',
          coverImage: 'https://img/wha.jpg',
          source: 'mangadex',
        );

        // 1. Windows bookmarks both and syncs to cloud at T1
        SharedPreferences.setMockInitialValues({});
        final winStorage = await StorageService.init();
        final winBookmarks = BookmarkProvider(winStorage);
        await winBookmarks.toggleBookmark(animeA);
        await winBookmarks.toggleMangaBookmark(mangaA);

        final winAw = AppwriteSyncService.forTest(client: makeClient());
        await winAw.initialize(customProjectId: 'proj_tomb');
        await winAw.exchangeTokenAndFetchUser(userId: 'u1', secret: 's1');
        expect(
          await winAw.syncBidirectional(winStorage, bookmarkProvider: winBookmarks),
          isTrue,
        );
        final staleBackupFromT1 = cloudBackupJson!;

        // 2. Android starts up and pulls both bookmarks from cloud
        SharedPreferences.setMockInitialValues({});
        final androidStorage = await StorageService.init();
        final androidBookmarks = BookmarkProvider(androidStorage);
        final androidAw = AppwriteSyncService.forTest(client: makeClient());
        await androidAw.initialize(customProjectId: 'proj_tomb');
        await androidAw.exchangeTokenAndFetchUser(userId: 'u1', secret: 's1');
        expect(
          await androidAw.syncBidirectional(
            androidStorage,
            bookmarkProvider: androidBookmarks,
          ),
          isTrue,
        );
        expect(androidBookmarks.isBookmarked(101), isTrue);
        expect(
          androidBookmarks.isMangaBookmarked('md-101', source: 'mangadex'),
          isTrue,
        );

        // 3. Windows removes both bookmarks at T2 > T1 and syncs tombstones to cloud
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await winBookmarks.removeBookmark(101);
        await winBookmarks.toggleMangaBookmark(mangaA);
        expect(
          await winAw.syncBidirectional(
            winStorage,
            force: true,
            bookmarkProvider: winBookmarks,
          ),
          isTrue,
        );
        expect(winBookmarks.bookmarks, isEmpty);
        expect(winBookmarks.mangaBookmarks, isEmpty);

        // Merging stale pre-deletion backup does NOT resurrect deleted bookmarks
        await winStorage.mergeBackupJson(staleBackupFromT1);
        winBookmarks.reload();
        expect(winBookmarks.bookmarks, isEmpty);
        expect(winBookmarks.mangaBookmarks, isEmpty);

        // 4. Android syncs on startup -> tombstones remove both entries locally & refresh Provider
        expect(
          await androidAw.syncBidirectional(
            androidStorage,
            force: true,
            bookmarkProvider: androidBookmarks,
          ),
          isTrue,
        );
        expect(androidBookmarks.bookmarks, isEmpty);
        expect(androidBookmarks.mangaBookmarks, isEmpty);

        // 5. Re-adding on Android at T3 > T2 succeeds and overrides old tombstone
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await androidBookmarks.toggleBookmark(animeA);
        expect(
          await androidAw.syncBidirectional(
            androidStorage,
            force: true,
            bookmarkProvider: androidBookmarks,
          ),
          isTrue,
        );
        expect(
          await winAw.syncBidirectional(
            winStorage,
            force: true,
            bookmarkProvider: winBookmarks,
          ),
          isTrue,
        );
        expect(winBookmarks.isBookmarked(101), isTrue);
      },
    );

    testWidgets(
      'MainNavScreen executes guarded one-time initial bidirectional sync on launch and routes Sync Now through syncBidirectional',
      (tester) async {
        final remoteBackup = jsonEncode({
          'version': 2,
          'profile': {'username': 'Anime Fan'},
          'totalWatchedSeconds': 0,
          'subscriptions': [],
          'mangaBookmarks': [],
          'seenEpisodes': {},
          'history': [
            WatchHistoryItem(
              animeId: 555,
              animeTitle: 'Steins;Gate',
              animeCover: 'https://img/sg.jpg',
              episodeNumber: 12,
              episodeId: 'sg-12',
              totalEpisodes: 24,
              positionMs: 720000,
              durationMs: 1440000,
              updatedAt: DateTime.utc(2026, 6, 2, 12, 0, 0),
            ).toJson(),
          ],
          'readHistory': [],
        });

        int drivePulls = 0;
        final mockDriveClient = MockClient((req) async {
          if (req.url.host == 'oauth2.googleapis.com') {
            return http.Response(
              jsonEncode({'access_token': 'tok_123', 'expires_in': 3600}),
              200,
            );
          }
          if (req.url.path == '/drive/v3/files') {
            return http.Response(
              jsonEncode({
                'files': [
                  {'id': 'drive_file_1'}
                ]
              }),
              200,
            );
          }
          if (req.url.path == '/drive/v3/files/drive_file_1') {
            drivePulls++;
            return http.Response(remoteBackup, 200);
          }
          if (req.url.path.startsWith('/upload/drive/v3/files')) {
            return http.Response(jsonEncode({'id': 'drive_file_1'}), 200);
          }
          return http.Response('', 404);
        });

        SharedPreferences.setMockInitialValues({
          'anitube_profile': jsonEncode({
            'googleEmail': 'user@example.com',
            'googleRefreshToken': 'refresh_tok',
            'googleClientId': 'client_123',
          }),
        });
        final storage = await StorageService.init();
        final syncService = GoogleSyncService(storage, client: mockDriveClient);
        final settings = SettingsProvider(storage, syncService: syncService);
        final bookmarks = BookmarkProvider(storage);
        final history = HistoryProvider(storage);

        final emptyClient = MockClient(
          (_) async => http.Response('{"data":{"Page":{"media":[]}}}', 200),
        );

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: settings),
              ChangeNotifierProvider.value(value: bookmarks),
              ChangeNotifierProvider.value(value: history),
              ChangeNotifierProvider(
                create: (_) => DownloadProvider(storage, DownloadService()),
              ),
              ChangeNotifierProvider(
                create: (_) => AnimeProvider(AniListService(client: emptyClient)),
              ),
              ChangeNotifierProvider(
                create: (_) => PlayerProvider(HiAnimeScraper(client: emptyClient)),
              ),
            ],
            child: const MaterialApp(home: MainNavScreen()),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        // Guarded one-time initial bidirectional sync ran on launch and refreshed HistoryProvider
        expect(drivePulls, equals(1));
        expect(history.getHistoryForAnime(555)?.episodeNumber, equals(12));
        expect(history.getHistoryForAnime(555)?.positionMs, equals(720000));

        // Rebuild does NOT re-trigger initial sync
        await tester.pump();
        expect(drivePulls, equals(1));

        // Manual Sync Now routes through syncBidirectional()
        final manualOk = await settings.syncCloudNow();
        expect(manualOk, isTrue);
        expect(drivePulls, equals(2));
      },
    );
  });

  group('General Author Works Discovery', () {
    test(
      'MangaDeduplicator.authorMatchesAnyAlias folds romanization, punctuation/spaces, and token order without hardcoding names',
      () {
        final nishioVariants = [
          'Nishio Ishin',
          'NISIOISIN',
          'Nisio Isin',
          'Ishin Nishio',
          'Nisio, Ishin',
          'Nisio-Isin',
          'Nisio. Isin',
        ];
        for (final a in nishioVariants) {
          for (final b in nishioVariants) {
            expect(
              MangaDeduplicator.authorMatchesAnyAlias([a], [b]),
              isTrue,
              reason: 'Expected "$a" to match "$b"',
            );
          }
        }

        expect(
          MangaDeduplicator.authorMatchesAnyAlias(
            ['Eiichiro Oda'],
            ['Eiichirou Oda'],
          ),
          isTrue,
        );
        expect(
          MangaDeduplicator.authorMatchesAnyAlias(
            ['Oda, Eiichirou'],
            ['Eiichiro Oda'],
          ),
          isTrue,
        );
        expect(
          MangaDeduplicator.authorMatchesAnyAlias(
            ['Fujiwara Tatsuya'],
            ['Hujiwara Tatuya'],
          ),
          isTrue,
        );
        expect(
          MangaDeduplicator.authorMatchesAnyAlias(
            ['Chihiro Yuu'],
            ['Tihiro Yu'],
          ),
          isTrue,
        );
        expect(
          MangaDeduplicator.authorMatchesAnyAlias(
            ['Shounen Author'],
            ['Syonen Author'],
          ),
          isTrue,
        );

        // Unrelated authors must not match
        expect(
          MangaDeduplicator.authorMatchesAnyAlias(
            ['Nishio Ishin'],
            ['Tite Kubo'],
          ),
          isFalse,
        );
        expect(
          MangaDeduplicator.authorMatchesAnyAlias(
            ['John Doe'],
            ['John Smith'],
          ),
          isFalse,
        );
      },
    );

    test(
      'AniListService.fetchStaffByName returns name aliases and staffMedia titles/synonyms',
      () async {
        final capturedQueries = <String>[];
        final aniList = AniListService(
          client: MockClient((req) async {
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            final q = (body['query'] ?? '').toString();
            final vars = body['variables'] as Map<String, dynamic>? ?? const {};
            capturedQueries.add((vars['search'] ?? '').toString());
            expect(q, contains('name { full native alternative }'));
            expect(q, contains('staffMedia(type: MANGA'));

            return http.Response(
              jsonEncode({
                'data': {
                  'Staff': {
                    'name': {
                      'full': 'Nisio Isin',
                      'native': '西尾維新',
                      'alternative': ['NISIOISIN'],
                    },
                    'staffMedia': {
                      'nodes': [
                        {
                          'id': 31489,
                          'idMal': 1489,
                          'isAdult': false,
                          'format': 'NOVEL',
                          'status': 'FINISHED',
                          'chapters': 10,
                          'countryOfOrigin': 'JP',
                          'startDate': {'year': 2006},
                          'averageScore': 86,
                          'title': {
                            'romaji': 'Bakemonogatari',
                            'english': 'Bakemonogatari',
                            'native': '化物語',
                          },
                          'synonyms': ['Monogatari Series'],
                          'coverImage': {'large': 'https://img/bake.jpg'},
                        },
                      ],
                    },
                  },
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }),
        );

        final staff = await aniList.fetchStaffByName('Nishio Ishin');
        expect(staff, isNotNull);
        expect(staff!.fullName, equals('Nisio Isin'));
        expect(staff.nativeName, equals('西尾維新'));
        expect(staff.alternativeNames, contains('NISIOISIN'));
        expect(staff.allNameAliases, containsAll(['Nisio Isin', '西尾維新', 'NISIOISIN']));
        expect(
          staff.mediaTitles,
          containsAll(['Bakemonogatari', '化物語', 'Monogatari Series']),
        );
        expect(staff.works.length, equals(1));
        expect(staff.works.first.type, equals('novel'));
      },
    );

    test(
      'MangaDexService.searchMangaByAuthor resolves UUIDs across top aliases, paginates limit=100, and covers authors[] + artists[]',
      () async {
        final authorLookups = <String>[];
        final mangaRequests = <Uri>[];

        final md = MangaDexService(
          enableThrottle: false,
          client: MockClient((req) async {
            if (req.url.path == '/author') {
              final name = req.url.queryParameters['name'] ?? '';
              authorLookups.add(name);
              if (name.toLowerCase() == 'nisio isin') {
                return http.Response(
                  jsonEncode({
                    'data': [
                      {
                        'id': 'uuid-nisio-1',
                        'attributes': {'name': 'Nisio Isin'},
                      },
                    ],
                  }),
                  200,
                );
              }
              if (name == 'NISIOISIN') {
                return http.Response(
                  jsonEncode({
                    'data': [
                      {
                        'id': 'uuid-nisio-2',
                        'attributes': {'name': 'NISIOISIN'},
                      },
                    ],
                  }),
                  200,
                );
              }
              return http.Response(jsonEncode({'data': []}), 200);
            }

            if (req.url.path == '/manga') {
              mangaRequests.add(req.url);
              expect(req.url.queryParameters['limit'], equals('100'));
              expect(
                req.url.queryParametersAll['includes[]'],
                equals(['cover_art', 'author', 'artist']),
              );

              final isArtistQuery = req.url.queryParametersAll.containsKey('artists[]');
              final offset = int.tryParse(req.url.queryParameters['offset'] ?? '0') ?? 0;

              if (!isArtistQuery && offset == 0) {
                // Return 100 items on page 1 with total=101 to verify pagination
                final items = List.generate(
                  100,
                  (i) => {
                    'id': 'md-auth-$i',
                    'attributes': {
                      'title': {'en': 'Author Work $i'},
                      'altTitles': [],
                      'contentRating': 'safe',
                      'status': 'completed',
                      'originalLanguage': 'ja',
                    },
                    'relationships': [
                      {
                        'type': 'author',
                        'attributes': {'name': 'Nisio Isin'},
                      },
                    ],
                  },
                );
                return http.Response(
                  jsonEncode({'data': items, 'total': 101}),
                  200,
                );
              }
              if (!isArtistQuery && offset == 100) {
                return http.Response(
                  jsonEncode({
                    'data': [
                      {
                        'id': 'md-auth-100',
                        'attributes': {
                          'title': {'en': 'Medaka Box'},
                          'altTitles': [],
                          'contentRating': 'safe',
                          'status': 'completed',
                          'originalLanguage': 'ja',
                        },
                        'relationships': [
                          {
                            'type': 'author',
                            'attributes': {'name': 'NISIOISIN'},
                          },
                        ],
                      },
                    ],
                    'total': 101,
                  }),
                  200,
                );
              }
              if (isArtistQuery && offset == 0) {
                return http.Response(
                  jsonEncode({
                    'data': [
                      {
                        'id': 'md-art-1',
                        'attributes': {
                          'title': {'en': 'Artist Credited Work'},
                          'altTitles': [],
                          'contentRating': 'safe',
                          'status': 'ongoing',
                          'originalLanguage': 'ja',
                        },
                        'relationships': [
                          {
                            'type': 'artist',
                            'attributes': {'name': 'Nisio Isin'},
                          },
                        ],
                      },
                    ],
                    'total': 1,
                  }),
                  200,
                );
              }
            }
            return http.Response(jsonEncode({'data': []}), 200);
          }),
        );

        final works = await md.searchMangaByAuthor(
          'Nishio Ishin',
          aliasVariants: const ['Nisio Isin', 'NISIOISIN'],
        );

        // Queried across alias variants without stopping on the first match
        expect(authorLookups.length, greaterThanOrEqualTo(2));
        expect(
          mangaRequests.any((u) =>
              u.queryParametersAll['authors[]']?.toSet().containsAll(['uuid-nisio-1', 'uuid-nisio-2']) ??
              false),
          isTrue,
        );
        expect(
          mangaRequests.any((u) =>
              u.queryParametersAll['artists[]']?.toSet().containsAll(['uuid-nisio-1', 'uuid-nisio-2']) ??
              false),
          isTrue,
        );
        expect(works.length, equals(102));
        expect(works.any((w) => w.title == 'Medaka Box'), isTrue);
        expect(works.any((w) => w.title == 'Artist Credited Work'), isTrue);
      },
    );

    testWidgets(
      'MangaDetailScreen passes MangaKatana /author/... URL to AuthorWorksScreen and blocks XComic directory leaks',
      (tester) async {
        MangaImageLoader.debugHttpClient =
            MockClient((_) async => http.Response('', 200));
        addTearDown(() => MangaImageLoader.debugHttpClient = null);

        const mkDetailHtml = '''
          <html><body>
            <div class="info">
              <h1 class="heading">Bakemonogatari</h1>
              <div class="authors"><a href="https://mangakatana.com/author/nisio-isin.42">Nisio Isin</a></div>
              <div class="genres"><a href="/genre/mystery">Mystery</a></div>
            </div>
            <div class="chapters"><table><tr><td><a href="https://mangakatana.com/manga/bake.1/c1">Chapter 1</a></td></tr></table></div>
          </body></html>
        ''';

        const mkAuthorHtml = '''
          <html>
            <head><link rel="canonical" href="https://mangakatana.com/author/nisio-isin.42" /></head>
            <body>
              <div id="book_list">
                <h1 class="heading">Author: Nisio Isin</h1>
                <div class="item" data-id="mk-kata-1">
                  <h3 class="title"><a href="https://mangakatana.com/manga/katanagatari.55">Katanagatari</a></h3>
                  <div class="wrap_img"><img data-src="https://mangakatana.com/imgs/kata.jpg" /></div>
                </div>
              </div>
            </body>
          </html>
        ''';

        const xcomicLeakHtml = '''
          <html>
            <head><title>Search Nishio Ishin</title></head>
            <body>
              <input name="word" value="Nishio Ishin" />
              <div class="flex border-b">
                <a class="link-pri" href="/title/leak-1">Unrelated XComic Directory Leak</a>
              </div>
              <div class="flex border-b">
                <a class="link-pri" href="/title/bake-xc">Bakemonogatari</a>
              </div>
            </body>
          </html>
        ''';

        final requestedUrls = <String>[];
        final mockClient = MockClient((req) async {
          final url = req.url.toString();
          requestedUrls.add(url);
          if (url == 'https://mangakatana.com/manga/bake.1') {
            return http.Response(mkDetailHtml, 200);
          }
          if (url == 'https://mangakatana.com/author/nisio-isin.42') {
            return http.Response(mkAuthorHtml, 200);
          }
          if (url.contains('xcomic.me/search')) {
            return http.Response(xcomicLeakHtml, 200);
          }
          if (url.contains('graphql.anilist.co')) {
            return http.Response(
              jsonEncode({
                'data': {
                  'Staff': {
                    'name': {
                      'full': 'Nisio Isin',
                      'native': '西尾維新',
                      'alternative': ['NISIOISIN'],
                    },
                    'staffMedia': {
                      'nodes': [
                        {
                          'id': 31489,
                          'idMal': 1489,
                          'isAdult': false,
                          'format': 'MANGA',
                          'status': 'FINISHED',
                          'chapters': 22,
                          'countryOfOrigin': 'JP',
                          'startDate': {'year': 2018},
                          'averageScore': 82,
                          'title': {
                            'english': 'Bakemonogatari',
                            'romaji': 'Bakemonogatari',
                            'native': '化物語',
                          },
                          'synonyms': [],
                          'coverImage': {'large': 'https://img/bake.jpg'},
                        },
                      ],
                    },
                  },
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (url.contains('api.mangadex.org/author')) {
            return http.Response(
              jsonEncode({
                'data': [
                  {
                    'id': 'uuid-nisio',
                    'attributes': {'name': 'NISIOISIN'},
                  },
                ],
              }),
              200,
            );
          }
          if (url.contains('api.mangadex.org/manga')) {
            return http.Response(
              jsonEncode({
                'data': [
                  {
                    'id': 'md-medaka',
                    'attributes': {
                      'title': {'en': 'Medaka Box'},
                      'altTitles': [],
                      'contentRating': 'safe',
                      'status': 'completed',
                      'originalLanguage': 'ja',
                    },
                    'relationships': [
                      {
                        'type': 'author',
                        'attributes': {'name': 'NISIOISIN'},
                      },
                    ],
                  },
                ],
                'total': 1,
              }),
              200,
            );
          }
          return http.Response(jsonEncode({'data': []}), 200);
        });

        SharedPreferences.setMockInitialValues({});
        final storage = await StorageService.init();
        final settings = SettingsProvider(storage);
        final bookmarks = BookmarkProvider(storage);
        final history = HistoryProvider(storage);

        const summary = MangaSummary(
          id: 'bake.1',
          title: 'Bakemonogatari',
          url: 'https://mangakatana.com/manga/bake.1',
          coverImage: 'https://mangakatana.com/imgs/bake.jpg',
          source: 'mangakatana',
        );

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: settings),
              ChangeNotifierProvider.value(value: bookmarks),
              ChangeNotifierProvider.value(value: history),
            ],
            child: MaterialApp(
              home: MangaDetailScreen(
                summary: summary,
                aniListService: AniListService(client: mockClient),
                mangaDexService: MangaDexService(enableThrottle: false, client: mockClient),
                mangaBallService: MangaBallService(client: mockClient),
                mangaKatanaService: MangaKatanaService(client: mockClient),
                xcomicService: XComicService(client: mockClient),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Tap author badge -> opens AuthorWorksScreen with dedicated MangaKatana /author/... URL
        await tester.tap(find.text('Nisio Isin'));
        await tester.pumpAndSettle();

        expect(find.byType(AuthorWorksScreen), findsOneWidget);
        expect(
          requestedUrls,
          contains('https://mangakatana.com/author/nisio-isin.42'),
        );

        // Verified works from MangaKatana /author/, MangaDex, and AniList/XComic match appear
        expect(find.text('Katanagatari'), findsOneWidget);
        expect(find.text('Medaka Box'), findsOneWidget);
        expect(find.text('Bakemonogatari'), findsOneWidget);

        // Unrelated XComic directory leak is blocked (fail-closed)
        expect(find.text('Unrelated XComic Directory Leak'), findsNothing);
      },
    );

    test(
      'MangaKatana /author/... scopes strictly to direct #book_list > .item children, ignores #hot_book / sidebars, and rejects homepage redirects',
      () async {
        const mkAuthorWithSidebarsHtml = '''
          <html>
            <head>
              <title>Nisio Isin Manga List</title>
              <link rel="canonical" href="https://mangakatana.com/author/nisio-isin.42" />
            </head>
            <body>
              <div id="book_list">
                <h1 class="heading">Author: Nisio Isin</h1>
                <div class="item" data-id="mk-101">
                  <h3 class="title"><a href="https://mangakatana.com/manga/katanagatari.101">Katanagatari</a></h3>
                  <div class="wrap_img"><img data-src="https://mangakatana.com/imgs/kata.jpg" /></div>
                </div>
                <div class="item" data-id="mk-102">
                  <h3 class="title"><a href="https://mangakatana.com/manga/zaregoto.102">Zaregoto Series</a></h3>
                  <div class="wrap_img"><img data-src="https://mangakatana.com/imgs/zare.jpg" /></div>
                </div>
              </div>
              <div id="hot_book">
                <div class="item" data-id="901">
                  <h3 class="title"><a href="https://mangakatana.com/manga/tonikaku-cawaii.901">Tonikaku Cawaii</a></h3>
                </div>
              </div>
              <div id="hot_update">
                <div class="item" data-id="902">
                  <h3 class="title"><a href="https://mangakatana.com/manga/dungeon-odyssey.902">Dungeon Odyssey</a></h3>
                </div>
              </div>
              <aside id="sidebar">
                <div class="item" data-id="903">
                  <h3 class="title"><a href="https://mangakatana.com/manga/sidebar-leak.903">Sidebar Trending Leak</a></h3>
                </div>
              </aside>
            </body>
          </html>
        ''';

        final mk = MangaKatanaService(
          client: MockClient((req) async {
            if (req.url.path == '/author/nisio-isin.42') {
              return http.Response(mkAuthorWithSidebarsHtml, 200);
            }
            if (req.url.path == '/author/missing-redirect.99') {
              return http.Response(
                '',
                302,
                headers: {'Location': 'https://mangakatana.com/'},
              );
            }
            if (req.url.path == '/') {
              return http.Response('''
                <html><body>
                  <div id="book_list">
                    <div class="item" data-id="901">
                      <h3 class="title"><a href="https://mangakatana.com/manga/tonikaku-cawaii.901">Tonikaku Cawaii</a></h3>
                    </div>
                  </div>
                </body></html>
              ''', 200);
            }
            return http.Response('', 404);
          }),
        );

        final authorWorks = await mk.fetchAuthorWorksByUrl(
          'https://mangakatana.com/author/nisio-isin.42',
          authorName: 'Nisio Isin',
          aliasQueries: const ['Nishio Ishin', 'NISIOISIN'],
        );
        expect(
          authorWorks.map((w) => w.title).toList(),
          equals(['Katanagatari', 'Zaregoto Series']),
        );
        expect(
          authorWorks.any((w) =>
              w.title == 'Tonikaku Cawaii' ||
              w.title == 'Dungeon Odyssey' ||
              w.title == 'Sidebar Trending Leak'),
          isFalse,
        );

        // HTTP 302 redirect from /author/... to homepage must return []
        final redirectedWorks = await mk.fetchAuthorWorksByUrl(
          'https://mangakatana.com/author/missing-redirect.99',
          authorName: 'Missing Author',
        );
        expect(redirectedWorks, isEmpty);
      },
    );

    test(
      'MangaDex /author?name=... filters out fuzzy-matched unrelated authors and aborts /manga if no verified UUID remains',
      () async {
        final queriedMangaUris = <Uri>[];
        final md = MangaDexService(
          enableThrottle: false,
          client: MockClient((req) async {
            if (req.url.path == '/author') {
              final name = (req.url.queryParameters['name'] ?? '').toLowerCase();
              if (name.contains('kenjiro') || name.contains('hata')) {
                return http.Response(
                  jsonEncode({
                    'data': [
                      {
                        'id': 'uuid-fuzzy-unrelated-1',
                        'attributes': {'name': 'Hata Ken'},
                      },
                      {
                        'id': 'uuid-fuzzy-unrelated-2',
                        'attributes': {'name': 'Kenjiro Takahashi'},
                      },
                      {
                        'id': 'uuid-target-hata',
                        'attributes': {'name': 'Hata Kenjirou'},
                      },
                    ],
                  }),
                  200,
                );
              }
              return http.Response(
                jsonEncode({
                  'data': [
                    {
                      'id': 'uuid-only-fuzzy',
                      'attributes': {'name': 'Takashi Miike'},
                    },
                  ],
                }),
                200,
              );
            }
            if (req.url.path == '/manga') {
              queriedMangaUris.add(req.url);
              return http.Response(
                jsonEncode({
                  'data': [
                    {
                      'id': 'md-tonikawa',
                      'attributes': {
                        'title': {'en': 'Tonikaku Cawaii'},
                        'altTitles': [],
                        'contentRating': 'safe',
                        'status': 'ongoing',
                        'originalLanguage': 'ja',
                      },
                      'relationships': [
                        {
                          'type': 'author',
                          'attributes': {'name': 'Hata Kenjirou'},
                        },
                      ],
                    },
                  ],
                  'total': 1,
                }),
                200,
              );
            }
            return http.Response(jsonEncode({'data': []}), 200);
          }),
        );

        final works = await md.searchMangaByAuthor(
          'Kenjiro Hata',
          aliasVariants: const ['Hata Kenjiro'],
        );
        expect(works.map((w) => w.title).toList(), equals(['Tonikaku Cawaii']));
        expect(queriedMangaUris, isNotEmpty);
        for (final uri in queriedMangaUris) {
          final authorParams = [
            ...?uri.queryParametersAll['authors[]'],
            ...?uri.queryParametersAll['artists[]'],
          ];
          expect(authorParams, equals(['uuid-target-hata']));
          expect(authorParams, isNot(contains('uuid-fuzzy-unrelated-1')));
          expect(authorParams, isNot(contains('uuid-fuzzy-unrelated-2')));
        }

        // When /author returns only fuzzy-matched unrelated names, /manga is never called
        queriedMangaUris.clear();
        final emptyWorks = await md.searchMangaByAuthor('Takashi');
        expect(emptyWorks, isEmpty);
        expect(queriedMangaUris, isEmpty);
      },
    );

    test(
      'MangaBall author search discards unrelated latest-updated manga with empty or mismatched authors',
      () async {
        final mb = MangaBallService(
          client: MockClient((req) async {
            if (req.url.path == '/api/v1/title/search') {
              return http.Response(
                jsonEncode({
                  'data': [
                    {
                      'id': 'mb-latest-empty-author',
                      'name': 'Dungeon Odyssey',
                      'slug': 'dungeon-odyssey',
                      'originalLanguage': 'ko',
                      'status': 'ongoing',
                      'cover': 'https://example.com/do.jpg',
                    },
                    {
                      'id': 'mb-mismatched-author',
                      'name': 'Unrelated Fantasy',
                      'slug': 'unrelated-fantasy',
                      'originalLanguage': 'ja',
                      'status': 'ongoing',
                      'cover': 'https://example.com/uf.jpg',
                      'authors': [
                        {'name': 'Someone Else'},
                      ],
                    },
                    {
                      'id': 'mb-mismatched-verified-title',
                      'name': 'Bakemonogatari',
                      'slug': 'bakemonogatari-fake',
                      'originalLanguage': 'ja',
                      'status': 'ongoing',
                      'cover': 'https://example.com/bf.jpg',
                      'authors': [
                        {'name': 'Wrong Author'},
                      ],
                    },
                    {
                      'id': 'mb-verified-author',
                      'name': 'Katanagatari',
                      'slug': 'katanagatari',
                      'originalLanguage': 'ja',
                      'status': 'completed',
                      'cover': 'https://example.com/kata.jpg',
                      'authors': [
                        {'name': 'NISIOISIN'},
                      ],
                    },
                    {
                      'id': 'mb-verified-title-only',
                      'name': 'Medaka Box',
                      'slug': 'medaka-box',
                      'originalLanguage': 'ja',
                      'status': 'completed',
                      'cover': 'https://example.com/mb.jpg',
                    },
                  ],
                }),
                200,
              );
            }
            return http.Response(jsonEncode({'data': []}), 200);
          }),
        );

        final results = await mb.searchManga(
          'Nisio Isin',
          byAuthor: true,
          aliasQueries: const ['Nishio Ishin', 'NISIOISIN'],
          verifiedTitleKeys: {
            MangaDeduplicator.normalizeTitle('Bakemonogatari'),
            MangaDeduplicator.normalizeTitle('Medaka Box'),
          },
        );
        expect(
          results.map((r) => r.title).toList(),
          equals(['Katanagatari', 'Medaka Box']),
        );

        // Without verifiedTitleKeys, empty-author latest updates are all discarded
        final strictNoStaff = await mb.searchManga(
          'Nisio Isin',
          byAuthor: true,
          aliasQueries: const ['Nishio Ishin', 'NISIOISIN'],
        );
        expect(strictNoStaff.map((r) => r.title).toList(), equals(['Katanagatari']));
      },
    );

    testWidgets(
      'AuthorWorksScreen defense-in-depth rejects mismatched non-empty authors even from dedicated endpoints and discards MangaBall latest updates',
      (tester) async {
        MangaImageLoader.debugHttpClient =
            MockClient((_) async => http.Response('', 200));
        addTearDown(() => MangaImageLoader.debugHttpClient = null);

        const mkAuthorHtml = '''
          <html>
            <head><link rel="canonical" href="https://mangakatana.com/author/nisio-isin.42" /></head>
            <body>
              <div id="book_list">
                <h1 class="heading">Author: Nisio Isin</h1>
                <div class="item" data-id="mk-valid">
                  <h3 class="title"><a href="https://mangakatana.com/manga/katanagatari.55">Katanagatari</a></h3>
                  <div class="author"><a href="/author/nisio-isin.42">Nisio Isin</a></div>
                </div>
                <div class="item" data-id="mk-wrong-author">
                  <h3 class="title"><a href="https://mangakatana.com/manga/wrong-author.66">Mismatched Co-Listing</a></h3>
                  <div class="author"><a href="/author/other.99">Completely Different Author</a></div>
                </div>
              </div>
              <div id="hot_book">
                <div class="item" data-id="mk-hot">
                  <h3 class="title"><a href="https://mangakatana.com/manga/tonikaku-cawaii.901">Tonikaku Cawaii</a></h3>
                </div>
              </div>
            </body>
          </html>
        ''';

        final mockClient = MockClient((req) async {
          final url = req.url.toString();
          if (url == 'https://mangakatana.com/author/nisio-isin.42') {
            return http.Response(mkAuthorHtml, 200);
          }
          if (url.contains('mangaball.net/api/v1/title/search')) {
            return http.Response(
              jsonEncode({
                'data': [
                  {
                    'id': 'mb-leak-1',
                    'name': 'Dungeon Odyssey',
                    'slug': 'dungeon-odyssey',
                    'cover': 'https://example.com/do.jpg',
                  },
                  {
                    'id': 'mb-leak-2',
                    'name': 'Random Latest Update',
                    'slug': 'random-latest',
                    'cover': 'https://example.com/rl.jpg',
                    'authors': [
                      {'name': 'Random Author'},
                    ],
                  },
                ],
              }),
              200,
            );
          }
          if (url.contains('graphql.anilist.co')) {
            return http.Response(jsonEncode({'data': {'Staff': null}}), 200);
          }
          return http.Response(jsonEncode({'data': []}), 200);
        });

        SharedPreferences.setMockInitialValues({});
        final storage = await StorageService.init();
        final settings = SettingsProvider(storage);
        final bookmarks = BookmarkProvider(storage);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: settings),
              ChangeNotifierProvider.value(value: bookmarks),
            ],
            child: MaterialApp(
              home: AuthorWorksScreen(
                authorName: 'Nisio Isin',
                originSource: 'mangakatana',
                authorUrl: 'https://mangakatana.com/author/nisio-isin.42',
                aniListService: AniListService(client: mockClient),
                mangaDexService: MangaDexService(enableThrottle: false, client: mockClient),
                mangaBallService: MangaBallService(client: mockClient),
                mangaKatanaService: MangaKatanaService(client: mockClient),
                xcomicService: XComicService(client: mockClient),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Katanagatari'), findsOneWidget);
        expect(find.text('Mismatched Co-Listing'), findsNothing);
        expect(find.text('Tonikaku Cawaii'), findsNothing);
        expect(find.text('Dungeon Odyssey'), findsNothing);
        expect(find.text('Random Latest Update'), findsNothing);
      },
    );
  });

  group('MangaBall Domain Migration & POST Redirects', () {
    test(
      'MangaBallService uses https://mangaball.net and follows mocked HTTP 301/308 POST redirects cleanly',
      () async {
        expect(MangaBallService.baseUrl, equals('https://mangaball.net'));
        expect(MangaBallService.apiBase, equals('https://mangaball.net/api/v1'));

        final seenRequests = <({String method, Uri url, Map<String, String> headers, String body})>[];

        final mb = MangaBallService(
          client: MockClient((req) async {
            seenRequests.add((
              method: req.method,
              url: req.url,
              headers: Map<String, String>.from(req.headers),
              body: req.body,
            ));

            if (req.url.toString() == 'https://mangaball.net/api/v1/title/search') {
              return http.Response(
                '',
                301,
                headers: {'Location': 'https://cdn.mangaball.net/api/v2/title/search'},
              );
            }
            if (req.url.toString() == 'https://cdn.mangaball.net/api/v2/title/search') {
              return http.Response(
                jsonEncode({
                  'data': [
                    {
                      'id': 'mb-redirect-1',
                      'name': 'Childhood Friend Complex',
                      'slug': 'childhood-friend-complex',
                      'originalLanguage': 'ko',
                      'status': 'ongoing',
                      'cover': 'https://example.com/cfc.jpg',
                    },
                  ],
                }),
                200,
              );
            }
            if (req.url.toString() == 'https://mangaball.net/api/v1/title/mb-redirect-1') {
              return http.Response(
                jsonEncode({
                  'data': {
                    'id': 'mb-redirect-1',
                    'name': 'Childhood Friend Complex',
                    'cover': 'https://example.com/cfc.jpg',
                  },
                }),
                200,
              );
            }
            if (req.url.toString() ==
                'https://mangaball.net/api/v1/chapter/chapter-listing-by-title-id') {
              return http.Response(
                '',
                308,
                headers: {'location': '/api/v2/chapter/listing'},
              );
            }
            if (req.url.toString() == 'https://mangaball.net/api/v2/chapter/listing') {
              return http.Response(
                jsonEncode({
                  'data': [
                    {
                      'id': 'ch-1',
                      'number': 1,
                      'storage': 'cdn_2',
                      'lang': 'en',
                    },
                  ],
                }),
                200,
              );
            }
            return http.Response('', 404);
          }),
        );

        expect(mb.standardHeaders['Referer'], equals('https://mangaball.net/'));

        final hits = await mb.searchManga('Childhood Friend Complex');
        expect(hits.length, equals(1));
        expect(hits.first.id, equals('mb-redirect-1'));
        expect(hits.first.url, startsWith('https://mangaball.net/title-detail/'));

        // Verify POST method, Referer/Origin/Content-Type headers, and JSON body preserved across 301
        final searchPosts = seenRequests
            .where((r) => r.url.path.endsWith('/title/search'))
            .toList();
        expect(searchPosts.length, equals(2));
        expect(searchPosts[0].url.host, equals('mangaball.net'));
        expect(searchPosts[1].url.host, equals('cdn.mangaball.net'));
        for (final req in searchPosts) {
          expect(req.method, equals('POST'));
          expect(req.headers['Referer'], equals('https://mangaball.net/'));
          expect(req.headers['Origin'], equals('https://mangaball.net'));
          expect(req.headers['Content-Type'], equals('application/json'));
          expect(jsonDecode(req.body)['keyword'], equals('Childhood Friend Complex'));
        }

        // Verify getMangaDetail chapter POST also follows 308 relative Location redirect
        final detail = await mb.getMangaDetail(hits.first);
        expect(detail, isNotNull);
        expect(detail!.chapters.length, equals(1));
        expect(detail.chapters.first.url, startsWith('https://mangaball.net/chapter-detail/'));
      },
    );
  });
}
