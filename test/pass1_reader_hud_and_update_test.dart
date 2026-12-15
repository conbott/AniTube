import 'dart:convert';

import 'package:anitube/core/models/manga.dart';
import 'package:anitube/core/services/animegg_scraper.dart';
import 'package:anitube/core/services/anilist_service.dart';
import 'package:anitube/core/services/download_service.dart';
import 'package:anitube/core/services/epub_reader_service.dart';
import 'package:anitube/core/services/hianime_scraper.dart';
import 'package:anitube/core/services/mangadex_service.dart';
import 'package:anitube/core/services/mangakatana_service.dart';
import 'package:anitube/core/services/novel_service.dart';
import 'package:anitube/core/services/storage_service.dart';
import 'package:anitube/core/services/update_check_service.dart';
import 'package:anitube/providers/anime_provider.dart';
import 'package:anitube/providers/bookmark_provider.dart';
import 'package:anitube/providers/download_provider.dart';
import 'package:anitube/providers/history_provider.dart';
import 'package:anitube/providers/player_provider.dart';
import 'package:anitube/providers/settings_provider.dart';
import 'package:anitube/ui/screens/library_screen.dart';
import 'package:anitube/ui/screens/main_nav_screen.dart';
import 'package:anitube/ui/screens/manga_reader_screen.dart';
import 'package:anitube/ui/screens/novel_reader_screen.dart';
import 'package:anitube/ui/widgets/manga_network_image.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 1x1 transparent PNG bytes so MangaNetworkImage resolves cleanly offline.
final Uint8List _kTransparentPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

class _FakeNovelService extends UnifiedNovelService {
  @override
  Future<EpubChapterSection> loadSingleWebChapter(
    NovelVolume volume,
    NovelChapter chapter,
  ) async {
    return EpubChapterSection(
      title: chapter.title,
      paragraphs: [
        'Paragraph from ${chapter.title}',
        ...List.generate(
          35,
          (i) => 'Extra readable paragraph line $i for scroll auto-hide verification in NovelReaderScreen.',
        ),
      ],
    );
  }
}

void main() {
  group('UpdateCheckService Unit Tests', () {
    test('SemVer numeric comparison handles multi-digit segments, v prefix, and +build', () {
      expect(UpdateCheckService.isNewerVersion('v1.0.10', 'v1.0.2'), isTrue);
      expect(UpdateCheckService.isNewerVersion('1.0.10', '1.0.2+5'), isTrue);
      expect(UpdateCheckService.isNewerVersion('v1.1.0', '1.0.99+2'), isTrue);
      expect(UpdateCheckService.isNewerVersion('2.0.0', '1.9.9'), isTrue);

      // Equal or older must return false
      expect(UpdateCheckService.isNewerVersion('v1.0.2', '1.0.2'), isFalse);
      expect(UpdateCheckService.isNewerVersion('v1.0.2+9', '1.0.2+2'), isFalse);
      expect(UpdateCheckService.isNewerVersion('v1.0.1', '1.0.2'), isFalse);
      expect(UpdateCheckService.isNewerVersion('0.9.9', '1.0.0'), isFalse);
      expect(UpdateCheckService.isNewerVersion('v1.1.0-beta.1', '1.1.0'), isFalse);
      expect(UpdateCheckService.isNewerVersion('1.1.0', '1.1.0-beta.1'), isTrue);
    });

    test('ETag 304 handling sends If-None-Match and reuses cached release cleanly', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var currentTime = DateTime.utc(2026, 6, 1, 12, 0);
      final seenIfNoneMatch = <String?>[];
      var callCount = 0;

      final client = MockClient((request) async {
        expect(request.url.toString(), equals(UpdateCheckService.latestReleaseEndpoint));
        expect(request.headers['Accept'], equals('application/vnd.github+json'));
        expect(request.headers['User-Agent'], equals('AniTube'));
        seenIfNoneMatch.add(request.headers['If-None-Match']);
        callCount++;

        if (callCount == 1) {
          return http.Response(
            jsonEncode({
              'tag_name': 'v1.1.0',
              'name': 'AniTube v1.1.0',
              'html_url': 'https://github.com/conbott/AniTube/releases/tag/v1.1.0',
              'body': '- Immersive reader HUD\n- In-app updater',
            }),
            200,
            headers: {'ETag': '"release-etag-1"'},
          );
        }
        return http.Response('', 304);
      });

      final service = UpdateCheckService(
        client: client,
        prefs: prefs,
        versionReader: () async => '1.0.1',
        clock: () => currentTime,
      );

      final first = await service.checkForUpdates(force: false);
      expect(first.status, equals(UpdateCheckStatus.updateAvailable));
      expect(first.update?.version, equals('1.1.0'));
      expect(seenIfNoneMatch.first, isNull);
      expect(prefs.getString(UpdateCheckService.keyEtag), equals('"release-etag-1"'));

      // Advance past 6-hour cooldown and hit 304
      currentTime = currentTime.add(const Duration(hours: 7));
      final second = await service.checkForUpdates(force: false);
      expect(seenIfNoneMatch.last, equals('"release-etag-1"'));
      expect(second.status, equals(UpdateCheckStatus.updateAvailable));
      expect(second.update?.tagName, equals('v1.1.0'));
    });

    test('304 with no cached payload or equal installed version returns upToDate', () async {
      SharedPreferences.setMockInitialValues({
        UpdateCheckService.keyEtag: '"etag-abc"',
      });
      final prefs = await SharedPreferences.getInstance();
      String? sentHeader;

      final client = MockClient((request) async {
        sentHeader = request.headers['If-None-Match'];
        return http.Response('', 304);
      });

      final service = UpdateCheckService(
        client: client,
        prefs: prefs,
        versionReader: () async => '1.1.0',
      );

      final res = await service.checkForUpdates(force: false);
      expect(sentHeader, equals('"etag-abc"'));
      expect(res.status, equals(UpdateCheckStatus.upToDate));
    });

    test('Skipped-version suppression and 6-hour cooldown are bypassed by manual check', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var currentTime = DateTime.utc(2026, 6, 1, 10, 0);
      var networkCalls = 0;

      final client = MockClient((_) async {
        networkCalls++;
        return http.Response(
          jsonEncode({
            'tag_name': 'v1.2.0',
            'html_url': 'https://github.com/conbott/AniTube/releases/tag/v1.2.0',
            'body': 'Release 1.2.0 notes',
          }),
          200,
        );
      });

      final service = UpdateCheckService(
        client: client,
        prefs: prefs,
        versionReader: () async => '1.0.1',
        clock: () => currentTime,
      );

      // Initial launch check detects v1.2.0
      final first = await service.checkForUpdates(force: false);
      expect(first.status, equals(UpdateCheckStatus.updateAvailable));
      expect(networkCalls, equals(1));

      // Within 6 hours, auto check is skipped by cooldown without HTTP call
      currentTime = currentTime.add(const Duration(hours: 2));
      final cooled = await service.checkForUpdates(force: false);
      expect(cooled.status, equals(UpdateCheckStatus.skippedByCooldown));
      expect(networkCalls, equals(1));

      // Skip this version and advance past cooldown
      await service.skipVersion('v1.2.0');
      currentTime = currentTime.add(const Duration(hours: 7));
      final suppressed = await service.checkForUpdates(force: false);
      expect(suppressed.status, equals(UpdateCheckStatus.skippedVersion));
      expect(networkCalls, equals(2));

      // Manual check (force: true) bypasses BOTH cooldown and skipped-version flag!
      final manual = await service.checkForUpdates(force: true);
      expect(manual.status, equals(UpdateCheckStatus.updateAvailable));
      expect(manual.update?.version, equals('1.2.0'));
      expect(networkCalls, equals(3));
    });

    test('PackageInfo integration reads version from Platform without hardcoding', () async {
      PackageInfo.setMockInitialValues(
        appName: 'AniTube',
        packageName: 'com.anitube.app',
        version: '1.1.0',
        buildNumber: '3',
        buildSignature: '',
      );
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      final service = UpdateCheckService(
        client: MockClient((_) async => http.Response('', 500)),
        prefs: prefs,
      );
      expect(await service.getInstalledVersion(), equals('1.1.0'));
    });

    test('Network errors and rate-limit responses return error cleanly without throwing', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      final rateLimited = UpdateCheckService(
        client: MockClient((_) async => http.Response('{"message":"rate limit"}', 403)),
        prefs: prefs,
        versionReader: () async => '1.0.1',
      );
      final res403 = await rateLimited.checkForUpdates(force: false);
      expect(res403.status, equals(UpdateCheckStatus.error));

      final offline = UpdateCheckService(
        client: MockClient((_) async => throw Exception('No network')),
        prefs: prefs,
        versionReader: () async => '1.0.1',
      );
      final resErr = await offline.checkForUpdates(force: true);
      expect(resErr.status, equals(UpdateCheckStatus.error));
    });
  });

  group('MangaReaderScreen Immersive HUD & Chapters Modal Widget Tests', () {
    setUp(() {
      MangaImageLoader.debugHttpClient = MockClient(
        (_) async => http.Response.bytes(_kTransparentPng, 200),
      );
    });

    tearDown(() {
      MangaImageLoader.debugHttpClient = null;
    });

    List<MangaChapter> sampleChapters() {
      return const [
        MangaChapter(
          id: 'md-1',
          title: 'Chapter 1: Dawn',
          url: 'https://mangadex.org/chapter/md-1',
          chapterNumber: 1,
          uploadDate: '2026-01-10',
          source: 'mangadex',
        ),
        MangaChapter(
          id: 'mk-2',
          title: 'Chapter 2: Journey',
          url: 'https://mangakatana.com/manga/test/c2',
          chapterNumber: 2,
          uploadDate: '2026-01-15',
          source: 'mangakatana',
        ),
        MangaChapter(
          id: 'md-3',
          title: 'Chapter 3: Summit',
          url: 'https://mangadex.org/chapter/md-3',
          chapterNumber: 3,
          uploadDate: '2026-01-20',
          source: 'mangadex',
        ),
        MangaChapter(
          id: 'mk-4',
          title: 'Chapter 4: Horizon',
          url: 'https://mangakatana.com/manga/test/c4',
          chapterNumber: 4,
          uploadDate: '2026-01-12',
          source: 'mangakatana',
        ),
      ];
    }

    Future<HistoryProvider> buildReaderHarness(
      WidgetTester tester, {
      required List<MangaChapter> chapters,
      int initialIndex = 0,
      HistoryProvider? existingHistory,
    }) async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final historyProv = existingHistory ?? HistoryProvider(storage);

      final md = MangaDexService(
        enableThrottle: false,
        client: MockClient((req) async {
          if (req.url.toString().contains('/at-home/server/')) {
            return http.Response(
              jsonEncode({
                'baseUrl': 'https://uploads.mangadex.org',
                'chapter': {
                  'hash': 'h1',
                  'data': ['p1.png', 'p2.png'],
                  'dataSaver': ['p1.png', 'p2.png'],
                },
              }),
              200,
            );
          }
          return http.Response('', 200);
        }),
      );
      final mk = MangaKatanaService(
        client: MockClient((_) async {
          return http.Response(
            "<script>var thzq=['https://mangakatana.com/p1.jpg','https://mangakatana.com/p2.jpg'];</script>",
            200,
          );
        }),
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<HistoryProvider>.value(value: historyProv),
          ],
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: MangaReaderScreen(
              mangaTitle: 'Test Manga',
              source: 'mangadex',
              chapters: chapters,
              initialIndex: initialIndex,
              seriesSummary: const MangaSummary(
                id: 'series-1',
                title: 'Test Manga',
                url: 'https://mangadex.org/title/series-1',
                coverImage: '',
                source: 'mangadex',
              ),
              mangaDexService: md,
              mangaKatanaService: mk,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return historyProv;
    }

    testWidgets('Permanent AppBar is always visible; double-tap toggles floating chapter selector only',
        (tester) async {
      await buildReaderHarness(tester, chapters: sampleChapters());

      // Permanent top AppBar is immediately visible without double-tapping
      expect(find.byType(AppBar), findsOneWidget);
      expect(find.byKey(const ValueKey('reader_appbar_back')), findsOneWidget);
      expect(find.text('Test Manga'), findsOneWidget);
      expect(find.text('Chapter 1: Dawn • 2 pages'), findsOneWidget);
      expect(find.byKey(const ValueKey('reader_appbar_prev_chapter')), findsOneWidget);
      expect(find.byKey(const ValueKey('reader_appbar_next_chapter')), findsOneWidget);

      // Floating chapter selector overlay starts hidden
      AnimatedOpacity hudOpacity() => tester.widget<AnimatedOpacity>(
            find.byKey(const ValueKey('manga_reader_hud_opacity')),
          );
      expect(hudOpacity().opacity, equals(0.0));
      // No redundant Back button inside floating overlay
      expect(find.byKey(const ValueKey('hud_back_button')), findsNothing);

      // Double-tap reader canvas to show floating chapter selector
      final canvas = find.byKey(const ValueKey('manga_reader_canvas'));
      final center = tester.getCenter(canvas);
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(center);
      await tester.pumpAndSettle();

      expect(hudOpacity().opacity, equals(1.0));
      expect(find.byKey(const ValueKey('hud_chapter_pill_label')), findsOneWidget);
      expect(find.text('Ch. 1 / 4'), findsOneWidget);
      expect(find.byKey(const ValueKey('hud_controls_pill')), findsOneWidget);
      expect(find.byKey(const ValueKey('hud_fit_mode_button')), findsOneWidget);
      expect(find.byKey(const ValueKey('hud_back_button')), findsNothing);

      // Verify comfortable tap-target size (>= 48 height) and >= 12px gap between pills
      final chapterBox = tester.getRect(find.byKey(const ValueKey('hud_chapter_pill_label')));
      final controlsBox = tester.getRect(find.byKey(const ValueKey('hud_controls_pill')));
      final fitBox = tester.getRect(find.byKey(const ValueKey('hud_fit_mode_button')));
      expect(chapterBox.height, greaterThanOrEqualTo(48.0));
      expect(fitBox.width, greaterThanOrEqualTo(44.0));
      expect(fitBox.height, greaterThanOrEqualTo(44.0));
      expect(controlsBox.left - chapterBox.right, greaterThanOrEqualTo(12.0));

      // Double-tap again to hide immediately
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(hudOpacity().opacity, equals(0.0));

      // Show via 'M' key and verify auto-hide after 4 seconds
      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      await tester.pumpAndSettle();
      expect(hudOpacity().opacity, equals(1.0));

      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(hudOpacity().opacity, equals(0.0));
    });

    testWidgets('Floating chapter selector overlay renders without overflow on 360x800 portrait',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await buildReaderHarness(tester, chapters: sampleChapters());
      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('hud_chapter_pill_label')), findsOneWidget);
      expect(find.byKey(const ValueKey('hud_controls_pill')), findsOneWidget);
    });

    testWidgets('Mouse-wheel PointerScrollEvent scrolls vertically with zero zoom/scaling',
        (tester) async {
      await buildReaderHarness(tester, chapters: sampleChapters());

      // No InteractiveViewer wrapping the vertical manga strip
      expect(find.byType(InteractiveViewer), findsNothing);

      final listFinder = find.byType(ListView);
      expect(listFinder, findsOneWidget);
      final scrollableState = tester.state<ScrollableState>(find.byType(Scrollable));
      expect(scrollableState.position.pixels, equals(0.0));

      final center = tester.getCenter(listFinder);
      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.hover(center));
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 240)));
      await tester.pumpAndSettle();

      final afterDown = scrollableState.position.pixels;
      expect(afterDown, greaterThan(0.0));

      // Scroll back up with negative wheel delta -> must scroll up, never zoom
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, -120)));
      await tester.pumpAndSettle();
      expect(scrollableState.position.pixels, lessThan(afterDown));
      expect(find.byType(InteractiveViewer), findsNothing);
    });

    testWidgets(
        'MangaReaderScreen single-tap toggles floating top bar without scroll jump and >12px scroll auto-hides it',
        (tester) async {
      await buildReaderHarness(tester, chapters: sampleChapters());

      AnimatedOpacity topBarOpacity() => tester.widget<AnimatedOpacity>(
            find.byKey(const ValueKey('manga_reader_topbar_opacity')),
          );
      AnimatedOpacity hudOpacity() => tester.widget<AnimatedOpacity>(
            find.byKey(const ValueKey('manga_reader_hud_opacity')),
          );

      expect(topBarOpacity().opacity, equals(1.0));
      expect(hudOpacity().opacity, equals(0.0));

      final canvas = find.byKey(const ValueKey('manga_reader_canvas'));
      final center = tester.getCenter(canvas);
      final scrollableState = tester.state<ScrollableState>(find.byType(Scrollable));
      final scrollBeforeTap = scrollableState.position.pixels;

      // Single tap -> fades out floating top bar with zero scroll shift
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(topBarOpacity().opacity, equals(0.0));
      expect(hudOpacity().opacity, equals(0.0));
      expect(scrollableState.position.pixels, equals(scrollBeforeTap));

      // Single tap again -> fades top bar back in with zero scroll shift
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(topBarOpacity().opacity, equals(1.0));
      expect(scrollableState.position.pixels, equals(scrollBeforeTap));

      // Open floating chapter pill via double-tap -> top bar remains visible underneath
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(topBarOpacity().opacity, equals(1.0));
      expect(hudOpacity().opacity, equals(1.0));

      // Scrolling > 12px hides BOTH floating top bar and floating chapter pill
      await tester.drag(find.byType(ListView), const Offset(0, -140));
      await tester.pumpAndSettle();
      expect(topBarOpacity().opacity, equals(0.0));
      expect(hudOpacity().opacity, equals(0.0));

      // Pressing Escape restores top bar cleanly
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(topBarOpacity().opacity, equals(1.0));

      // Mouse wheel scroll > 12px on desktop also auto-hides the top bar
      final mouse = TestPointer(2, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.hover(center));
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 60)));
      await tester.pumpAndSettle();
      expect(topBarOpacity().opacity, equals(0.0));
    });

    testWidgets(
      'Chapters modal supports search/source filter, sorting, read dimming, lock-to-source prev/next, and selection',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = await StorageService.init();
        final historyProv = HistoryProvider(storage);
        // Mark Chapter 4 as already read so it renders dimmed in the modal
        await historyProv.updateReadProgress(
          seriesId: 'series-1',
          source: 'mangadex',
          title: 'Test Manga',
          chapterId: 'mk-4',
          chapterTitle: 'Chapter 4: Horizon',
          chapterNumber: 4,
          chapterIndex: 3,
          pageIndex: 1,
          totalPages: 2,
        );

        await buildReaderHarness(
          tester,
          chapters: sampleChapters(),
          initialIndex: 0,
          existingHistory: historyProv,
        );

        // Open HUD via M key
        await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
        await tester.pumpAndSettle();

        // Tap Ch. 1 / 4 pill to open Chapters modal
        await tester.tap(find.byKey(const ValueKey('hud_chapter_pill_label')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('manga_chapters_modal')), findsOneWidget);

        // Verify Chapter 4 is dimmed in modal
        final ch4OpacityFinder = find
            .ancestor(
              of: find.text('Chapter 4: Horizon'),
              matching: find.byType(Opacity),
            )
            .first;
        expect(tester.widget<Opacity>(ch4OpacityFinder).opacity, lessThan(0.7));

        // Search filter: "Summit"
        await tester.enterText(
          find.byKey(const ValueKey('chapters_modal_search')),
          'Summit',
        );
        await tester.pumpAndSettle();
        expect(find.text('Chapter 3: Summit'), findsOneWidget);
        expect(find.text('Chapter 1: Dawn'), findsNothing);

        // Clear search filter
        await tester.enterText(
          find.byKey(const ValueKey('chapters_modal_search')),
          '',
        );
        await tester.pumpAndSettle();

        // Source filter: select MangaDex only
        await tester.tap(find.byKey(const ValueKey('chapters_modal_source_dropdown')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('MangaDex').last);
        await tester.pumpAndSettle();
        expect(find.text('Chapter 1: Dawn'), findsOneWidget);
        expect(find.text('Chapter 3: Summit'), findsOneWidget);
        expect(find.text('Chapter 2: Journey'), findsNothing);

        // Reset source filter to All sources
        await tester.tap(find.byKey(const ValueKey('chapters_modal_source_dropdown')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('All sources').last);
        await tester.pumpAndSettle();

        // Sort: toggle Chapter sort ascending, then switch to Date sort
        await tester.tap(find.byKey(const ValueKey('chapters_sort_chapter')));
        await tester.pumpAndSettle();
        final ch1Y = tester.getTopLeft(find.text('Chapter 1: Dawn')).dy;
        final ch4Y = tester.getTopLeft(find.text('Chapter 4: Horizon')).dy;
        expect(ch1Y, lessThan(ch4Y));

        await tester.tap(find.byKey(const ValueKey('chapters_sort_date')));
        await tester.pumpAndSettle();
        // Date sort defaults descending -> 2026-01-20 (Ch. 3) comes before 2026-01-10 (Ch. 1)
        final ch3DateY = tester.getTopLeft(find.text('Chapter 3: Summit')).dy;
        final ch1DateY = tester.getTopLeft(find.text('Chapter 1: Dawn')).dy;
        expect(ch3DateY, lessThan(ch1DateY));

        // Enable "Lock to this source when prev, next chap"
        await tester.tap(find.byKey(const ValueKey('chapters_lock_source_checkbox')));
        await tester.pumpAndSettle();

        // Close modal via X button
        await tester.tap(find.byKey(const ValueKey('chapters_modal_close')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('manga_chapters_modal')), findsNothing);

        // With Lock enabled on MangaDex (Ch. 1 & Ch. 3), pill shows Ch. 1 / 2
        expect(find.text('Ch. 1 / 2'), findsOneWidget);

        // Tap AppBar '>' -> skips Ch. 2 (MangaKatana) and lands directly on Ch. 3 (MangaDex)
        await tester.tap(find.byKey(const ValueKey('reader_appbar_next_chapter')));
        await tester.pumpAndSettle();
        expect(find.text('Ch. 3 / 2'), findsOneWidget);
        expect(
          historyProv.getLastReadForSeries('mangadex', 'series-1')?.chapterNumber,
          equals(3.0),
        );

        // Open modal via floating chapter pill and select Chapter 2 (MangaKatana)
        await tester.tap(find.byKey(const ValueKey('hud_chapter_pill_label')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Chapter 2: Journey'));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('manga_chapters_modal')), findsNothing);
        final latest = historyProv.getLastReadForSeries('mangadex', 'series-1');
        expect(latest?.chapterNumber, equals(2.0));
        expect(latest?.pageIndex, equals(0));
      },
    );

    testWidgets('NovelReaderScreen opens Volume & Chapter jump modal and switches section', (tester) async {
      final volumes = [
        NovelVolume(
          id: 'vol-1',
          title: 'Volume 1',
          sourceName: 'animeanyway',
          sourceBadge: 'AnimeAnyway • FanTL',
          readerType: 'animeanyway',
          chapters: const [
            NovelChapter(title: 'Prologue', url: 'https://example.com/v1/c1'),
            NovelChapter(title: 'Chapter 1: Arrival', url: 'https://example.com/v1/c2'),
          ],
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: NovelReaderScreen(
            seriesTitle: 'Test Light Novel',
            volumes: volumes,
            novelService: _FakeNovelService(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('novel_jump_modal_button')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('novel_jump_modal_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('novel_jump_modal')), findsOneWidget);
      await tester.tap(find.text('Chapter 1: Arrival'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('novel_jump_modal')), findsNothing);
      expect(find.text('Paragraph from Chapter 1: Arrival'), findsOneWidget);
    });

    testWidgets(
        'NovelReaderScreen single-tap toggles top bar, >12px scroll auto-hides it, and double-tap opens HUD jump pill',
        (tester) async {
      final volumes = [
        NovelVolume(
          id: 'vol-1',
          title: 'Volume 1',
          sourceName: 'animeanyway',
          sourceBadge: 'AnimeAnyway • FanTL',
          readerType: 'animeanyway',
          chapters: const [
            NovelChapter(title: 'Prologue', url: 'https://example.com/v1/c1'),
            NovelChapter(title: 'Chapter 1: Arrival', url: 'https://example.com/v1/c2'),
          ],
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: NovelReaderScreen(
            seriesTitle: 'Test Light Novel',
            volumes: volumes,
            novelService: _FakeNovelService(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      AnimatedOpacity topBarOpacity() => tester.widget<AnimatedOpacity>(
            find.byKey(const ValueKey('novel_reader_topbar_opacity')),
          );
      AnimatedOpacity hudOpacity() => tester.widget<AnimatedOpacity>(
            find.byKey(const ValueKey('novel_reader_hud_opacity')),
          );

      expect(topBarOpacity().opacity, equals(1.0));
      expect(hudOpacity().opacity, equals(0.0));
      expect(find.byKey(const ValueKey('novel_appbar_back')), findsOneWidget);
      expect(find.byKey(const ValueKey('novel_appbar_prev_chapter')), findsOneWidget);
      expect(find.byKey(const ValueKey('novel_appbar_next_chapter')), findsOneWidget);

      final scrollableState = tester.state<ScrollableState>(find.byType(Scrollable));
      final scrollBeforeTap = scrollableState.position.pixels;

      // Single-tap directly on novel text -> hides floating top bar without shifting scroll
      final textCenter = tester.getCenter(find.text('Paragraph from Prologue'));
      await tester.tapAt(textCenter);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(topBarOpacity().opacity, equals(0.0));
      expect(scrollableState.position.pixels, equals(scrollBeforeTap));

      // Single-tap again -> restores floating top bar
      await tester.tapAt(textCenter);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(topBarOpacity().opacity, equals(1.0));

      // Double-tap -> toggles enlarged floating jump pill only
      await tester.tapAt(textCenter);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(textCenter);
      await tester.pumpAndSettle();
      expect(hudOpacity().opacity, equals(1.0));
      expect(topBarOpacity().opacity, equals(1.0));
      expect(find.byKey(const ValueKey('novel_hud_jump_pill')), findsOneWidget);

      // Drag scroll > 12px hides BOTH top bar and HUD jump pill
      await tester.drag(find.byType(ListView), const Offset(0, -140));
      await tester.pumpAndSettle();
      expect(topBarOpacity().opacity, equals(0.0));
      expect(hudOpacity().opacity, equals(0.0));

      // Mouse wheel scroll after showing top bar also auto-hides top bar cleanly
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(topBarOpacity().opacity, equals(1.0));

      final listCenter = tester.getCenter(find.byType(ListView));
      final mouse = TestPointer(3, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.hover(listCenter));
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 60)));
      await tester.pumpAndSettle();
      expect(topBarOpacity().opacity, equals(0.0));
    });
  });

  group('You Tab & Launch Update Checker Widget Tests', () {
    Widget wrapProviders({
      required StorageService storage,
      required Widget child,
    }) {
      final emptyClient = MockClient(
        (_) async => http.Response('{"data":{"Page":{"media":[]}}}', 200),
      );
      return MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsProvider(storage)),
          ChangeNotifierProvider(create: (_) => BookmarkProvider(storage)),
          ChangeNotifierProvider(create: (_) => HistoryProvider(storage)),
          ChangeNotifierProvider(create: (_) => DownloadProvider(storage, DownloadService())),
          ChangeNotifierProvider(create: (_) => AnimeProvider(AniListService(client: emptyClient))),
          ChangeNotifierProvider(
            create: (_) => PlayerProvider(
              HiAnimeScraper(client: emptyClient),
              animeggScraper: AnimeggScraper(client: emptyClient),
            ),
          ),
        ],
        child: MaterialApp(theme: ThemeData.dark(), home: child),
      );
    }

    testWidgets('You tab shows dynamic version and handles Check for Updates states', (tester) async {
      PackageInfo.setMockInitialValues(
        appName: 'AniTube',
        packageName: 'com.anitube.app',
        version: '1.0.1',
        buildNumber: '2',
        buildSignature: '',
      );
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final prefs = await SharedPreferences.getInstance();

      var mode = 'update';
      final service = UpdateCheckService(
        prefs: prefs,
        client: MockClient((_) async {
          if (mode == 'update') {
            return http.Response(
              jsonEncode({
                'tag_name': 'v1.1.0',
                'html_url': 'https://github.com/conbott/AniTube/releases/tag/v1.1.0',
                'body': 'Changelog line 1\nChangelog line 2',
              }),
              200,
            );
          }
          if (mode == 'latest') {
            return http.Response(
              jsonEncode({
                'tag_name': 'v1.0.1',
                'html_url': 'https://github.com/conbott/AniTube/releases/tag/v1.0.1',
                'body': '',
              }),
              200,
            );
          }
          return http.Response('', 503);
        }),
      );

      await tester.pumpWidget(
        wrapProviders(
          storage: storage,
          child: LibraryScreen(updateCheckService: service),
        ),
      );
      await tester.pumpAndSettle();

      // Scroll down to You tab version/update card
      final versionFinder = find.byKey(const ValueKey('you_app_version_text'));
      await tester.scrollUntilVisible(versionFinder, 300);
      expect(find.text('AniTube v1.0.1'), findsOneWidget);

      // 1. Update available opens dialog
      final checkBtnFinder = find.byKey(const ValueKey('check_for_updates_button'));
      await tester.ensureVisible(checkBtnFinder);
      await tester.pumpAndSettle();
      await tester.tap(checkBtnFinder);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('update_available_dialog')), findsOneWidget);
      expect(find.text('v1.0.1'), findsOneWidget);
      expect(find.text('v1.1.0'), findsOneWidget);
      expect(find.text('Update Now'), findsOneWidget);
      expect(find.text('Later'), findsOneWidget);
      expect(find.text('Skip This Version'), findsOneWidget);

      // Skip this version via button
      await tester.tap(find.byKey(const ValueKey('update_skip_button')));
      await tester.pumpAndSettle();
      expect(await service.getSkippedVersion(), equals('1.1.0'));

      // 2. Manual check still bypasses skipped version & cooldown!
      await tester.tap(find.byKey(const ValueKey('check_for_updates_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('update_available_dialog')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('update_later_button')));
      await tester.pumpAndSettle();

      // 3. Up-to-date SnackBar
      mode = 'latest';
      await tester.tap(find.byKey(const ValueKey('check_for_updates_button')));
      await tester.pumpAndSettle();
      expect(find.text("You're on the latest version"), findsOneWidget);

      // 4. Error SnackBar
      mode = 'error';
      await tester.tap(find.byKey(const ValueKey('check_for_updates_button')));
      await tester.pumpAndSettle();
      expect(find.text('Could not check for updates right now'), findsOneWidget);
    });

    testWidgets('MainNavScreen shows update dialog on cold launch and fails silently on error',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final prefs = await SharedPreferences.getInstance();

      final updateSvc = UpdateCheckService(
        prefs: prefs,
        versionReader: () async => '1.0.1',
        client: MockClient((_) async {
          return http.Response(
            jsonEncode({
              'tag_name': 'v1.1.0',
              'html_url': 'https://github.com/conbott/AniTube/releases/tag/v1.1.0',
              'body': 'New release',
            }),
            200,
          );
        }),
      );

      await tester.pumpWidget(
        wrapProviders(
          storage: storage,
          child: MainNavScreen(
            key: const ValueKey('nav_update'),
            updateCheckService: updateSvc,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('update_available_dialog')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('update_later_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('update_available_dialog')), findsNothing);

      // Silent error case
      final errorSvc = UpdateCheckService(
        prefs: prefs,
        versionReader: () async => '1.0.1',
        client: MockClient((_) async => throw Exception('offline')),
      );
      await tester.pumpWidget(
        wrapProviders(
          storage: storage,
          child: MainNavScreen(
            key: const ValueKey('nav_error'),
            updateCheckService: errorSvc,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('update_available_dialog')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
