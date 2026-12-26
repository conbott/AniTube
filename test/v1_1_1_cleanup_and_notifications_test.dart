import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:anitube/core/models/anime.dart';
import 'package:anitube/core/models/manga.dart';
import 'package:anitube/core/services/anilist_service.dart';
import 'package:anitube/core/services/background_notification_worker.dart';
import 'package:anitube/core/services/mangadex_service.dart';
import 'package:anitube/core/services/novel_service.dart';
import 'package:anitube/core/services/os_notification_service.dart';
import 'package:anitube/core/services/storage_service.dart';
import 'package:anitube/core/utils/text_encoding_helper.dart';
import 'package:anitube/providers/bookmark_provider.dart';
import 'package:anitube/providers/history_provider.dart';
import 'package:anitube/providers/settings_provider.dart';
import 'package:anitube/ui/screens/manga_screen.dart';
import 'package:anitube/ui/screens/settings_screen.dart';

class _RecordedNotification {
  final int id;
  final String title;
  final String body;
  final String channelId;
  final String channelName;
  final String? payload;

  const _RecordedNotification({
    required this.id,
    required this.title,
    required this.body,
    required this.channelId,
    required this.channelName,
    this.payload,
  });
}

class _ScheduledNotification {
  final int id;
  final String title;
  final String body;
  final tz.TZDateTime scheduledDate;
  final String channelId;
  final String? payload;

  const _ScheduledNotification({
    required this.id,
    required this.title,
    required this.body,
    required this.scheduledDate,
    required this.channelId,
    this.payload,
  });
}

class _FakeNotificationBackend implements OsNotificationBackend {
  int initCalls = 0;
  int permissionCalls = 0;
  final List<_RecordedNotification> shown = [];
  final List<_ScheduledNotification> scheduled = [];
  final List<int> cancelledIds = [];

  @override
  Future<bool> initialize() async {
    initCalls++;
    return true;
  }

  @override
  Future<bool> requestPermission() async {
    permissionCalls++;
    return true;
  }

  @override
  Future<void> show({
    required int id,
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    String? channelDescription,
    String? payload,
  }) async {
    shown.add(_RecordedNotification(
      id: id,
      title: title,
      body: body,
      channelId: channelId,
      channelName: channelName,
      payload: payload,
    ));
  }

  @override
  Future<void> zonedSchedule({
    required int id,
    required String title,
    required String body,
    required tz.TZDateTime scheduledDate,
    required String channelId,
    required String channelName,
    String? channelDescription,
    String? payload,
  }) async {
    scheduled.removeWhere((s) => s.id == id);
    scheduled.add(_ScheduledNotification(
      id: id,
      title: title,
      body: body,
      scheduledDate: scheduledDate,
      channelId: channelId,
      payload: payload,
    ));
  }

  @override
  Future<void> cancel({required int id}) async {
    cancelledIds.add(id);
    scheduled.removeWhere((s) => s.id == id);
  }
}

Anime _makeAnime(int id, String title) => Anime(
      id: id,
      title: title,
      englishTitle: title,
      nativeTitle: '',
      coverImage: '',
      description: '',
      format: 'TV',
      status: 'RELEASING',
      averageScore: 80,
      genres: const [],
      studios: const [],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AnimeAnyway post-maintenance routing & 404 recovery', () {
    test(
        'builds namespaced URL for seriesUsesRootPath:false (Saekano) and root URL for true (COTE)',
        () async {
      final volumesPayload = {
        'props': {
          'pageProps': {
            'vols': [
              {
                '_id': 'vol_saekano_1',
                'seriesTitle': 'Saekano',
                'series': 'saekano',
                'seriesUsesRootPath': false,
                'hasNoSeries': false,
                'title': 'Volume 1',
                'volkeyword': 'v1',
                'releaseDate': '2026-01-10',
                'chapters': [
                  {'chkeyword': 'prologue', 'title': 'Prologue'},
                ],
              },
              {
                '_id': 'vol_cote_y3v2',
                'seriesTitle': 'Classroom of the Elite',
                'series': 'cote',
                'seriesUsesRootPath': true,
                'hasNoSeries': false,
                'title': 'Year 3 Volume 2',
                'volkeyword': 'y3v2',
                'releaseDate': '2026-03-01',
                'chapters': [
                  {'chkeyword': 'prologue', 'title': 'Prologue'},
                ],
              },
              {
                '_id': 'vol_noseries_1',
                'seriesTitle': 'Standalone Novel',
                'series': '',
                'seriesUsesRootPath': false,
                'hasNoSeries': true,
                'title': 'Volume 1',
                'volkeyword': 's1',
                'chapters': [
                  {'chkeyword': 'ch1', 'title': 'Chapter 1'},
                ],
              },
            ],
          },
        },
      };

      final client = MockClient((req) async {
        if (req.url.toString() == 'https://animeanyway.com/volumes') {
          return http.Response(
            '<html><script id="__NEXT_DATA__" type="application/json">${jsonEncode(volumesPayload)}</script></html>',
            200,
            headers: const {'content-type': 'text/html; charset=utf-8'},
          );
        }
        return http.Response('Not Found', 404);
      });

      final service = UnifiedNovelService(client: client);
      final saekano = await service.getNovelDetail(const MangaSummary(
        id: 'aa_saekano',
        title: 'Saekano',
        url: 'https://animeanyway.com/volumes',
        coverImage: '',
        source: 'novel',
        type: 'novel',
      ));
      expect(saekano.volumes, isNotEmpty);
      expect(
        saekano.volumes.first.chapters.first.url,
        'https://animeanyway.com/saekano/v1/prologue',
      );
      expect(saekano.volumes.first.chapters.first.seriesSlug, 'saekano');

      final cote = await service.getNovelDetail(const MangaSummary(
        id: 'aa_cote',
        title: 'Classroom of the Elite',
        url: 'https://animeanyway.com/volumes',
        coverImage: '',
        source: 'novel',
        type: 'novel',
      ));
      expect(cote.volumes, isNotEmpty);
      expect(
        cote.volumes.first.chapters.first.url,
        'https://animeanyway.com/y3v2/prologue',
      );
      expect(cote.volumes.first.chapters.first.seriesSlug, 'cote');

      expect(
        UnifiedNovelService.buildAnimeAnywayChapterUrl(
          volKey: 's1',
          chKey: 'ch1',
          seriesSlug: '',
          hasNoSeries: true,
        ),
        'https://animeanyway.com/s1/ch1',
      );
    });

    test('parseAnimeAnywayNextData handles live chapter payload cleanly', () {
      final livePayload = {
        'props': {
          'pageProps': {
            'chapter': {
              '_key': 'ch_key_01',
              'chkeyword': 'prologue',
              'duration': 7,
              'title': 'Prologue: Quiet Morning',
              'content': [
                {
                  '_type': 'block',
                  'style': 'h2',
                  'children': [
                    {'_type': 'span', 'text': 'Opening Scene'},
                  ],
                },
                {
                  '_type': 'block',
                  'style': 'normal',
                  'children': [
                    {'_type': 'span', 'text': 'A gentle breeze passed through.'},
                  ],
                },
              ],
            },
          },
        },
      };

      final parsed = UnifiedNovelService.parseAnimeAnywayNextData(
        '',
        livePayload,
      );
      expect(parsed.title, 'Prologue: Quiet Morning');
      expect(parsed.paragraphs, ['Opening Scene', 'A gentle breeze passed through.']);
      expect(parsed.blocks.length, 2);
    });

    test('404 recovery tries alternate route once, then refreshes /volumes slug, then reports clear error',
        () async {
      final requestedUrls = <String>[];
      final chapterHtml = '<html><script id="__NEXT_DATA__" type="application/json">${jsonEncode({
            'props': {
              'pageProps': {
                'chapter': {
                  '_key': 'k1',
                  'chkeyword': 'prologue',
                  'duration': 5,
                  'title': 'Prologue',
                  'content': [
                    {
                      '_type': 'block',
                      'style': 'normal',
                      'children': [
                        {'_type': 'span', 'text': 'Recovered text!'},
                      ],
                    },
                  ],
                },
              },
            },
          })}</script></html>';

      // Case 1: Alternate route succeeds.
      final altClient = MockClient((req) async {
        requestedUrls.add(req.url.toString());
        if (req.url.toString() == 'https://animeanyway.com/saekano/v1/prologue') {
          return http.Response('Not Found', 404);
        }
        if (req.url.toString() == 'https://animeanyway.com/v1/prologue') {
          return http.Response(chapterHtml, 200);
        }
        return http.Response('Not Found', 404);
      });

      final altService = UnifiedNovelService(client: altClient);
      const vol = NovelVolume(
        id: 'aa_v1',
        title: 'Volume 1',
        sourceName: 'animeanyway',
        sourceBadge: 'AnimeAnyway',
        readerType: 'animeanyway',
      );
      const ch = NovelChapter(
        title: 'Prologue',
        url: 'https://animeanyway.com/saekano/v1/prologue',
        volKeyword: 'v1',
        chKeyword: 'prologue',
        seriesSlug: 'saekano',
      );
      final section = await altService.loadSingleWebChapter(vol, ch);
      expect(section.paragraphs, ['Recovered text!']);
      expect(requestedUrls, [
        'https://animeanyway.com/saekano/v1/prologue',
        'https://animeanyway.com/v1/prologue',
      ]);

      // Case 2: Both original & alternate 404 -> refreshes /volumes for new slug and succeeds.
      final slugRequests = <String>[];
      final slugClient = MockClient((req) async {
        final u = req.url.toString();
        slugRequests.add(u);
        if (u == 'https://animeanyway.com/volumes') {
          return http.Response(
            '<html><script id="__NEXT_DATA__" type="application/json">${jsonEncode({
                  'props': {
                    'pageProps': {
                      'vols': [
                        {
                          '_id': 'v1_new',
                          'seriesTitle': 'Saekano',
                          'series': 'saekano-ln',
                          'seriesUsesRootPath': false,
                          'hasNoSeries': false,
                          'title': 'Volume 1',
                          'volkeyword': 'v1',
                          'chapters': [
                            {'chkeyword': 'prologue', 'title': 'Prologue'},
                          ],
                        },
                      ],
                    },
                  },
                })}</script></html>',
            200,
          );
        }
        if (u == 'https://animeanyway.com/saekano-ln/v1/prologue') {
          return http.Response(chapterHtml, 200);
        }
        return http.Response('Not Found', 404);
      });
      final slugService = UnifiedNovelService(client: slugClient);
      final recoveredFromRefresh = await slugService.loadSingleWebChapter(vol, ch);
      expect(recoveredFromRefresh.paragraphs, ['Recovered text!']);
      expect(slugRequests, [
        'https://animeanyway.com/saekano/v1/prologue',
        'https://animeanyway.com/v1/prologue',
        'https://animeanyway.com/volumes',
        'https://animeanyway.com/saekano-ln/v1/prologue',
      ]);

      // Case 3: Still 404 everywhere -> clear maintenance error.
      final deadClient = MockClient((_) async => http.Response('Not Found', 404));
      final deadService = UnifiedNovelService(client: deadClient);
      await expectLater(
        () => deadService.loadSingleWebChapter(vol, ch),
        throwsA(
          predicate((e) => e.toString().contains('Chapter unavailable or site under maintenance')),
        ),
      );
    });
  });

  group('OsNotificationService deduplication & batching', () {
    test('deduplicates repeated episodes across restarts and groups 3+ updates into 1 notification',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final backend = _FakeNotificationBackend();
      final svc = OsNotificationService(prefs: prefs, backend: backend);
      await svc.init(prefs);

      final ep1 = AiringEpisodeItem(
        id: 1,
        episode: 12,
        airingAt: 1700000000,
        anime: _makeAnime(101, 'The Apothecary Diaries Season 3'),
      );

      final firstCount = await svc.notifyNewEpisodes([ep1]);
      expect(firstCount, 1);
      expect(backend.shown.length, 1);
      expect(backend.shown.first.title, 'The Apothecary Diaries Season 3');
      expect(backend.shown.first.body, 'Episode 12 is now available');
      expect(backend.shown.first.channelId, OsNotificationService.animeChannelId);

      // Repeat with a brand-new service instance simulating app restart.
      final backend2 = _FakeNotificationBackend();
      final svc2 = OsNotificationService(prefs: prefs, backend: backend2);
      await svc2.init(prefs);
      final dupCount = await svc2.notifyNewEpisodes([ep1]);
      expect(dupCount, 0);
      expect(backend2.shown, isEmpty);

      // 4 new manga updates -> 1 grouped summary notification.
      final mangaBatch = const [
        MangaUpdateAlert(
          seriesKey: 'mangadex:1',
          title: 'Kindergarten Wars',
          chapterLabel: 'Ch. 151',
          chapterNumber: 151,
        ),
        MangaUpdateAlert(
          seriesKey: 'mangadex:2',
          title: 'Dandadan',
          chapterLabel: 'Ch. 256',
          chapterNumber: 256,
        ),
        MangaUpdateAlert(
          seriesKey: 'mangadex:3',
          title: 'Sakamoto Days',
          chapterLabel: 'Ch. 200',
          chapterNumber: 200,
        ),
        MangaUpdateAlert(
          seriesKey: 'mangadex:4',
          title: 'Kagurabachi',
          chapterLabel: 'Ch. 80',
          chapterNumber: 80,
        ),
      ];
      final batchCount = await svc2.notifyNewMangaChapters(mangaBatch);
      expect(batchCount, 4);
      expect(backend2.shown.length, 1);
      expect(backend2.shown.first.title, '4 Followed Manga Updated');
      expect(
        backend2.shown.first.body,
        'Kindergarten Wars Ch. 151, Dandadan Ch. 256, +2 more',
      );
      expect(backend2.shown.first.channelId, OsNotificationService.mangaChannelId);

      // Re-sending same manga batch emits zero alerts.
      final repeatBatch = await svc2.notifyNewMangaChapters(mangaBatch);
      expect(repeatBatch, 0);
      expect(backend2.shown.length, 1);
    });
  });

  group('Manga unread-chapter tracking, notifications & UI', () {
    test('detects latest > lastRead, dispatches OS notification once, and updates bell/badge UI',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = StorageService(prefs);
      final history = HistoryProvider(storage);
      final bookmarks = BookmarkProvider(storage);
      final backend = _FakeNotificationBackend();
      final osNotif = OsNotificationService(prefs: prefs, backend: backend);
      await osNotif.init(prefs);

      const kw = MangaSummary(
        id: 'kw-1',
        title: 'Kindergarten Wars',
        url: 'https://mangadex.org/title/kw-1',
        coverImage: '',
        latestChapter: 'Ch. 150',
        source: 'mangadex',
      );
      await bookmarks.toggleMangaBookmark(kw);
      await history.updateReadProgress(
        seriesId: kw.id,
        source: kw.source,
        title: kw.title,
        chapterTitle: 'Chapter 150',
        chapterNumber: 150,
      );

      final notifiedCount = await bookmarks.checkFollowedMangaForUpdates(
        historyProvider: history,
        notifications: osNotif,
        notificationsEnabled: true,
        force: true,
        customFetcher: (_) async => (
          latestChapter: 'Ch. 151',
          chapterNumber: 151.0,
          chapterDate: '2026-12-26',
        ),
      );
      expect(notifiedCount, 1);
      expect(bookmarks.unreadMangaCount, 1);
      expect(bookmarks.hasNewMangaChapter(kw), isTrue);
      expect(backend.shown.length, 1);
      expect(backend.shown.first.title, 'Kindergarten Wars');
      expect(backend.shown.first.body, 'New chapter: Ch. 151');

      // Re-check same chapter -> no duplicate OS alert.
      final repeat = await bookmarks.checkFollowedMangaForUpdates(
        historyProvider: history,
        notifications: osNotif,
        notificationsEnabled: true,
        force: true,
        customFetcher: (_) async => (
          latestChapter: 'Ch. 151',
          chapterNumber: 151.0,
          chapterDate: '2026-12-26',
        ),
      );
      expect(repeat, 0);
      expect(backend.shown.length, 1);
    });

    testWidgets('MangaScreen shows notification bell badge and New Manga Chapters sheet',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = StorageService(prefs);
      final settings = SettingsProvider(storage);
      final history = HistoryProvider(storage);
      final bookmarks = BookmarkProvider(storage);

      const kw = MangaSummary(
        id: 'kw-ui',
        title: 'Kindergarten Wars',
        url: 'https://mangadex.org/title/kw-ui',
        coverImage: '',
        latestChapter: 'Ch. 151',
        source: 'mangadex',
      );
      await bookmarks.toggleMangaBookmark(kw);
      await bookmarks.recordMangaLatestChapter(
        kw,
        latestChapter: 'Ch. 151',
        chapterNumber: 151,
        lastReadChapter: 148,
      );

      final fakeMd = MangaDexService(
        client: MockClient((_) async => http.Response('{"data":[]}', 200)),
        enableThrottle: false,
      );
      final fakeAl = AniListService(
        client: MockClient((_) async => http.Response('{"data":{}}', 200)),
        retryDelay: Duration.zero,
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: history),
            ChangeNotifierProvider.value(value: bookmarks),
          ],
          child: MaterialApp(
            home: MangaScreen(
              mangaDexService: fakeMd,
              aniListService: fakeAl,
              isActive: false,
            ),
          ),
        ),
      );
      await tester.pump();

      // Bell icon with unread count badge "1".
      expect(find.byIcon(Icons.notifications_active_rounded), findsOneWidget);
      expect(find.text('1'), findsOneWidget);

      await tester.tap(find.byTooltip('1 followed manga updated'));
      await tester.pumpAndSettle();

      expect(find.text('New Manga Chapters'), findsOneWidget);
      expect(find.text('Kindergarten Wars'), findsOneWidget);
      expect(find.textContaining('Currently reading: Ch. 148'), findsOneWidget);
      expect(find.text('Check Now'), findsOneWidget);
      expect(find.text('Mark All Read'), findsOneWidget);

      await tester.tap(find.text('Mark All Read'));
      await tester.pumpAndSettle();

      expect(bookmarks.unreadMangaCount, 0);
      expect(find.text('All caught up on followed manga!'), findsOneWidget);
    });

    testWidgets('SettingsScreen displays Notifications section with toggles and Test button',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = StorageService(prefs);
      final settings = SettingsProvider(storage);
      final history = HistoryProvider(storage);
      final bookmarks = BookmarkProvider(storage);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: history),
            ChangeNotifierProvider.value(value: bookmarks),
          ],
          child: const MaterialApp(
            home: SettingsScreen(),
          ),
        ),
      );
      await tester.pump();

      await tester.scrollUntilVisible(
        find.text('Send Test Notification'),
        300,
        scrollable: find.byType(Scrollable).first,
      );

      expect(find.text('Notifications'), findsOneWidget);
      expect(find.text('New Anime Episode Alerts'), findsOneWidget);
      expect(find.text('New Manga Chapter Alerts'), findsOneWidget);
      expect(find.text('Send Test Notification'), findsOneWidget);
      expect(find.text('Test'), findsOneWidget);
    });
  });

  group('UTF-8 mojibake repair', () {
    test('repairs common UTF-8-as-Latin-1/CP1252 sequences and preserves clean UTF-8', () {
      expect(
        repairMojibake('Frieren: Beyond Journeyâ€™s End'),
        'Frieren: Beyond Journey’s End',
      );
      expect(
        repairMojibake('Saintâ˜†Onii-san'),
        'Saint☆Onii-san',
      );
      expect(repairMojibake('PokÃ©mon'), 'Pokémon');
      expect(repairMojibake('â€œHelloâ€'), '“Hello”');
      expect(repairMojibake('Part 1 â€” Finale'), 'Part 1 — Finale');

      // Clean UTF-8 must remain untouched.
      expect(
        repairMojibake('Frieren: Beyond Journey’s End'),
        'Frieren: Beyond Journey’s End',
      );
      expect(repairMojibake('呪術廻戦'), '呪術廻戦');
    });

    test('StorageService repairs already-stored mojibake subscription titles on load',
        () async {
      final corruptedAnime = _makeAnime(777, 'Frieren: Beyond Journeyâ€™s End');
      final corruptedManga = const MangaSummary(
        id: 'saint-1',
        title: 'Saintâ˜†Onii-san',
        url: 'https://mangadex.org/title/saint-1',
        coverImage: '',
        source: 'mangadex',
      );

      SharedPreferences.setMockInitialValues({
        'anitube_subscriptions': [jsonEncode(corruptedAnime.toJson())],
        'anitube_manga_bookmarks': [jsonEncode(corruptedManga.toJson())],
      });
      final prefs = await SharedPreferences.getInstance();
      final storage = StorageService(prefs);

      final subs = storage.loadSubscriptions();
      expect(subs.single.title, 'Frieren: Beyond Journey’s End');
      expect(subs.single.englishTitle, 'Frieren: Beyond Journey’s End');

      final manga = storage.loadMangaBookmarks();
      expect(manga.single.title, 'Saint☆Onii-san');
    });
  });

  group('Multi-year Light Novel volume deduplication & sorting (COTE)', () {
    test(
        'keeps Year 1 (Bunkobon), Year 2, and Year 3 (AnimeAnyway) Vol. 2–5 distinct and sorts Y3 > Y2 > Y1',
        () {
      final all = <NovelVolume>[
        // Bunkobon Official Year 1 (Vol. 2–5, Vol. 11.5)
        for (final v in [2, 3, 4, 5])
          NovelVolume(
            id: 'bk_y1_$v',
            title: 'Volume $v',
            volumeNumber: v.toDouble(),
            sourceName: 'bunkobon',
            sourceBadge: 'Bunkobon • Official',
            readerType: 'bunkobon_epub',
            epubUrl: 'https://bunkobon.moe/y1_$v.epub',
          ),
        const NovelVolume(
          id: 'bk_y1_11_5',
          title: 'Volume 11.5',
          volumeNumber: 11.5,
          sourceName: 'bunkobon',
          sourceBadge: 'Bunkobon • Official',
          readerType: 'bunkobon_epub',
          epubUrl: 'https://bunkobon.moe/y1_11_5.epub',
        ),
        // Year 2 (Vol. 1, Vol. 2, Vol. 12.5)
        const NovelVolume(
          id: 'bk_y2_1',
          title: 'Year 2 Vol. 1',
          volumeNumber: 1.0,
          sourceName: 'bunkobon',
          sourceBadge: 'Bunkobon • Official',
          readerType: 'bunkobon_epub',
          epubUrl: 'https://bunkobon.moe/y2_1.epub',
        ),
        const NovelVolume(
          id: 'bk_y2_2',
          title: 'Year 2 Vol. 2',
          volumeNumber: 2.0,
          sourceName: 'bunkobon',
          sourceBadge: 'Bunkobon • Official',
          readerType: 'bunkobon_epub',
          epubUrl: 'https://bunkobon.moe/y2_2.epub',
        ),
        const NovelVolume(
          id: 'bk_y2_12_5',
          title: 'Year 2 Vol. 12.5',
          volumeNumber: 12.5,
          sourceName: 'bunkobon',
          sourceBadge: 'Bunkobon • Official',
          readerType: 'bunkobon_epub',
          epubUrl: 'https://bunkobon.moe/y2_12_5.epub',
        ),
        // AnimeAnyway Year 3 (y3v2–y3v5)
        for (final v in [2, 3, 4, 5])
          NovelVolume(
            id: 'aa_y3v$v',
            title: 'Year 3 Volume $v',
            volumeNumber: UnifiedNovelService.extractVolumeNumber('y3v$v Year 3 Volume $v'),
            sourceName: 'animeanyway',
            sourceBadge: 'AnimeAnyway',
            readerType: 'animeanyway',
            chapters: [
              NovelChapter(
                title: 'Prologue',
                url: 'https://animeanyway.com/y3v$v/prologue',
                volKeyword: 'y3v$v',
                chKeyword: 'prologue',
                seriesSlug: 'cote',
              ),
            ],
          ),
      ];

      final merged = UnifiedNovelService.mergeAndDeduplicateVolumes(all);
      // All 12 distinct volumes must survive without Year 1 overwriting Year 3!
      expect(merged.length, 12);
      expect(
        merged.where((v) => v.sourceName == 'animeanyway').length,
        4,
      );

      final desc = List<NovelVolume>.from(merged)
        ..sort((a, b) => UnifiedNovelService.compareVolumes(a, b, ascending: false));
      expect(desc.first.title, 'Year 3 Volume 5');
      expect(desc[3].title, 'Year 3 Volume 2');
      expect(desc[4].title, 'Year 2 Vol. 12.5');
      expect(desc[6].title, 'Year 2 Vol. 1');
      expect(desc[7].title, 'Volume 11.5');
      expect(desc.last.title, 'Volume 2');

      final asc = List<NovelVolume>.from(merged)
        ..sort((a, b) => UnifiedNovelService.compareVolumes(a, b, ascending: true));
      expect(asc.first.title, 'Volume 2');
      expect(asc.last.title, 'Year 3 Volume 5');
    });

    test('getNovelDetail preserves AnimeAnyway source chip alongside Bunkobon for COTE',
        () async {
      final aaPayload = {
        'props': {
          'pageProps': {
            'vols': [
              {
                '_id': 'aa_y3v5_id',
                'seriesTitle': 'Classroom of the Elite',
                'series': 'cote',
                'seriesUsesRootPath': true,
                'hasNoSeries': false,
                'title': 'Year 3 Volume 5',
                'volkeyword': 'y3v5',
                'releaseDate': '2026-04-01',
                'chapters': [
                  {'chkeyword': 'ch1', 'title': 'Chapter 1'},
                ],
              },
            ],
          },
        },
      };
      final bkPayload = {
        'mal_id': 999,
        'books': [
          {'id': 501, 'title': 'Volume 5', 'c_release_date': '20180501'},
          {'id': 502, 'title': 'Volume 2', 'c_release_date': '20170101'},
        ],
      };

      final client = MockClient((req) async {
        final u = req.url.toString();
        if (u == 'https://animeanyway.com/volumes') {
          return http.Response(
            '<html><script id="__NEXT_DATA__" type="application/json">${jsonEncode(aaPayload)}</script></html>',
            200,
          );
        }
        if (u.contains('bunkobon.moe/api/series?id=123&lang=en')) {
          return http.Response(jsonEncode(bkPayload), 200);
        }
        if (u.contains('bunkobon.moe/api/series?id=123&lang=ut')) {
          return http.Response(jsonEncode({'books': []}), 200);
        }
        return http.Response('{}', 404);
      });

      final service = UnifiedNovelService(client: client);
      final detail = await service.getNovelDetail(const MangaSummary(
        id: 'bk_123_en',
        title: 'Classroom of the Elite',
        url: 'https://bunkobon.moe/series/123/en',
        coverImage: '',
        source: 'novel',
        type: 'novel',
      ));

      expect(detail.sourcesUsed, containsAll(['AnimeAnyway', 'Bunkobon']));
      expect(detail.volumes.length, 3);
      expect(detail.volumes.first.title, 'Year 3 Volume 5');
      expect(
        detail.volumes.first.chapters.first.url,
        'https://animeanyway.com/y3v5/ch1',
      );
    });
  });

  group('Closed-app OS-scheduled alerts & Android background worker', () {
    test(
        'scheduleUpcomingEpisodes uses deterministic IDs, skips past/far/notified, and cancels when disabled',
        () async {
      SharedPreferences.setMockInitialValues({
        OsNotificationService.keyNotifiedEpisodes: ['anime_30_ep_5'],
      });
      final prefs = await SharedPreferences.getInstance();
      final backend = _FakeNotificationBackend();
      final svc = OsNotificationService(prefs: prefs, backend: backend);
      await svc.init(prefs);

      final now = DateTime.utc(2026, 12, 27, 12, 0);
      int sec(DateTime dt) => dt.millisecondsSinceEpoch ~/ 1000;

      final upcomingAnime = [
        _makeAnime(10, 'Frieren S2').copyWith(
          nextAiringEpisode: 8,
          nextAiringAt: sec(now.add(const Duration(hours: 6))),
        ),
        // Past timestamp -> must be skipped
        _makeAnime(20, 'Past Show').copyWith(
          nextAiringEpisode: 2,
          nextAiringAt: sec(now.subtract(const Duration(hours: 1))),
        ),
        // Already notified -> must be skipped
        _makeAnime(30, 'Already Alerted').copyWith(
          nextAiringEpisode: 5,
          nextAiringAt: sec(now.add(const Duration(days: 2))),
        ),
        // Beyond 7 days -> must be skipped
        _makeAnime(40, 'Far Future Show').copyWith(
          nextAiringEpisode: 1,
          nextAiringAt: sec(now.add(const Duration(days: 10))),
        ),
      ];

      final count1 = await svc.scheduleUpcomingEpisodes(
        subscribedAnime: upcomingAnime,
        subscribedAnimeIds: {10, 20, 30, 40},
        enabled: true,
        now: now,
      );
      expect(count1, 1);
      expect(backend.scheduled.length, 1);
      final expectedId = OsNotificationService.scheduledEpisodeNotificationId(10, 8);
      expect(backend.scheduled.first.id, expectedId);
      expect(backend.scheduled.first.title, 'Frieren S2');

      // Re-syncing updates in place without duplicating.
      final count2 = await svc.scheduleUpcomingEpisodes(
        subscribedAnime: upcomingAnime,
        subscribedAnimeIds: {10, 20, 30, 40},
        enabled: true,
        now: now,
      );
      expect(count2, 1);
      expect(backend.scheduled.length, 1);
      expect(backend.scheduled.first.id, expectedId);

      // Turning off cancels all scheduled episode alerts.
      final countOff = await svc.scheduleUpcomingEpisodes(
        subscribedAnime: upcomingAnime,
        enabled: false,
        now: now,
      );
      expect(countOff, 0);
      expect(backend.scheduled, isEmpty);
      expect(backend.cancelledIds, contains(expectedId));
    });

    test('runBackgroundReleaseCheck respects toggles and deduplicates against already-notified keys',
        () async {
      final now = DateTime.utc(2026, 12, 27, 12, 0);
      final futureAir = now.add(const Duration(days: 1)).millisecondsSinceEpoch ~/ 1000;

      final subAnime = _makeAnime(501, 'Apothecary Diaries').copyWith(
        nextAiringEpisode: 13,
        nextAiringAt: futureAir,
      );
      const subManga = MangaSummary(
        id: 'kw-bg',
        title: 'Kindergarten Wars',
        url: 'https://mangadex.org/title/kw-bg',
        coverImage: '',
        latestChapter: 'Ch. 150',
        source: 'mangadex',
      );

      final fakeAniListJson = {
        'data': {
          'Page': {
            'airingSchedules': [
              {
                'id': 1,
                'episode': 12,
                'airingAt': now.subtract(const Duration(hours: 2)).millisecondsSinceEpoch ~/ 1000,
                'media': {
                  'id': 501,
                  'title': {'romaji': 'Apothecary Diaries', 'english': 'Apothecary Diaries'},
                  'format': 'TV',
                  'status': 'RELEASING',
                  'nextAiringEpisode': {
                    'episode': 13,
                    'airingAt': futureAir,
                  },
                },
              },
            ],
          },
        },
      };

      final fakeAl = AniListService(
        client: MockClient((_) async => http.Response(jsonEncode(fakeAniListJson), 200)),
        retryDelay: Duration.zero,
      );

      // Case 1: Both toggles OFF -> zero notifications and zero scheduled.
      SharedPreferences.setMockInitialValues({
        'anitube_profile': jsonEncode({
          'notifyAnimeEpisodes': false,
          'notifyMangaChapters': false,
        }),
        'anitube_subscriptions': [jsonEncode(subAnime.toJson())],
        'anitube_manga_bookmarks': [jsonEncode(subManga.toJson())],
      });
      final prefsOff = await SharedPreferences.getInstance();
      final backendOff = _FakeNotificationBackend();
      final notifOff = OsNotificationService(prefs: prefsOff, backend: backendOff);
      final resOff = await runBackgroundReleaseCheck(
        prefs: prefsOff,
        aniListService: fakeAl,
        notifications: notifOff,
        customMangaFetcher: (_) async => (
          latestChapter: 'Ch. 151',
          chapterNumber: 151.0,
          chapterDate: '2026-12-27',
        ),
        now: now,
      );
      expect(resOff.animeNotified, 0);
      expect(resOff.mangaNotified, 0);
      expect(resOff.animeScheduled, 0);
      expect(backendOff.shown, isEmpty);

      // Case 2: Both toggles ON -> notifies anime Ep 12, schedules Ep 13, notifies manga Ch 151.
      SharedPreferences.setMockInitialValues({
        'anitube_profile': jsonEncode({
          'notifyAnimeEpisodes': true,
          'notifyMangaChapters': true,
        }),
        'anitube_subscriptions': [jsonEncode(subAnime.toJson())],
        'anitube_manga_bookmarks': [jsonEncode(subManga.toJson())],
      });
      final prefsOn = await SharedPreferences.getInstance();
      final backendOn = _FakeNotificationBackend();
      final notifOn = OsNotificationService(prefs: prefsOn, backend: backendOn);
      final res1 = await runBackgroundReleaseCheck(
        prefs: prefsOn,
        aniListService: fakeAl,
        notifications: notifOn,
        customMangaFetcher: (_) async => (
          latestChapter: 'Ch. 151',
          chapterNumber: 151.0,
          chapterDate: '2026-12-27',
        ),
        now: now,
      );
      expect(res1.animeNotified, 1);
      expect(res1.mangaNotified, 1);
      expect(res1.animeScheduled, 1);
      expect(backendOn.shown.length, 2);
      expect(backendOn.scheduled.length, 1);

      // Case 3: Re-run with fresh notifier using same SharedPreferences -> 0 duplicate notifications.
      final backend2 = _FakeNotificationBackend();
      final notif2 = OsNotificationService(prefs: prefsOn, backend: backend2);
      final res2 = await runBackgroundReleaseCheck(
        prefs: prefsOn,
        aniListService: fakeAl,
        notifications: notif2,
        customMangaFetcher: (_) async => (
          latestChapter: 'Ch. 151',
          chapterNumber: 151.0,
          chapterDate: '2026-12-27',
        ),
        now: now,
      );
      expect(res2.animeNotified, 0);
      expect(res2.mangaNotified, 0);
      expect(backend2.shown, isEmpty);
    });
  });
}
