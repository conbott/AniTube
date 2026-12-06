import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'package:anitube/core/models/anime.dart';
import 'package:anitube/core/models/manga.dart';
import 'package:anitube/ui/screens/player_screen.dart';
import 'package:anitube/core/services/anilist_service.dart';
import 'package:anitube/core/services/bookmark_import_service.dart';
import 'package:anitube/core/services/comix_scraper.dart';
import 'package:anitube/core/services/download_service.dart';
import 'package:anitube/core/services/hianime_scraper.dart';
import 'package:anitube/core/services/live_action_service.dart';
import 'package:anitube/core/services/mangaball_service.dart';
import 'package:anitube/core/services/mangadex_service.dart';
import 'package:anitube/core/services/mangakatana_service.dart';
import 'package:anitube/core/services/news_service.dart';
import 'package:anitube/core/services/nsfw_sources_service.dart';
import 'package:anitube/core/services/storage_service.dart';
import 'package:anitube/core/services/xcomic_service.dart';
import 'package:anitube/providers/anime_provider.dart';
import 'package:anitube/providers/bookmark_provider.dart';
import 'package:anitube/providers/download_provider.dart';
import 'package:anitube/providers/history_provider.dart';
import 'package:anitube/providers/player_provider.dart';
import 'package:anitube/providers/settings_provider.dart';
import 'package:anitube/ui/screens/live_action_screen.dart';
import 'package:anitube/ui/screens/main_nav_screen.dart';
import 'package:anitube/ui/screens/manga_detail_screen.dart';
import 'package:anitube/ui/screens/manga_screen.dart';
import 'package:anitube/ui/screens/movies_screen.dart';
import 'package:anitube/ui/screens/news_screen.dart';
import 'package:anitube/ui/screens/search_screen.dart';
import 'package:anitube/ui/screens/settings_screen.dart';
import 'package:anitube/ui/widgets/bookmark_import_dialog.dart';
import 'package:anitube/ui/widgets/horizontal_fade_scroll_bar.dart';

void main() {
  group('HorizontalFadeScrollBar', () {
    testWidgets('shows right chevron when overflowing, left chevron when scrolled, and hides both when fitting',
        (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);

      Widget buildStrip(double width) {
        return MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                height: 48,
                child: HorizontalFadeScrollBar(
                  controller: controller,
                  child: SingleChildScrollView(
                    controller: controller,
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: List.generate(
                        8,
                        (i) => Container(
                          width: 80,
                          height: 40,
                          margin: const EdgeInsets.only(right: 8),
                          color: Colors.amber,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildStrip(220));
      await tester.pump();
      expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);
      expect(find.byIcon(Icons.chevron_left_rounded), findsNothing);

      controller.jumpTo(120);
      await tester.pump();
      expect(find.byIcon(Icons.chevron_left_rounded), findsOneWidget);
      expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);

      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pump();
      expect(find.byIcon(Icons.chevron_left_rounded), findsOneWidget);
      expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);

      await tester.pumpWidget(buildStrip(900));
      await tester.pump();
      expect(find.byIcon(Icons.chevron_left_rounded), findsNothing);
      expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
    });
  });

  group('Portrait Responsive Layouts (360x800)', () {
    testWidgets('MainNavScreen switches between scrollable portrait nav and fixed desktop nav',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final emptyClient = MockClient((_) async => http.Response('{"data":{"Page":{"media":[]}}}', 200));

      Widget wrapApp(Widget home) {
        return MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => SettingsProvider(storage)),
            ChangeNotifierProvider(create: (_) => BookmarkProvider(storage)),
            ChangeNotifierProvider(create: (_) => HistoryProvider(storage)),
            ChangeNotifierProvider(create: (_) => DownloadProvider(storage, DownloadService())),
            ChangeNotifierProvider(create: (_) => AnimeProvider(AniListService(client: emptyClient))),
            ChangeNotifierProvider(create: (_) => PlayerProvider(HiAnimeScraper(client: emptyClient))),
          ],
          child: MaterialApp(home: home),
        );
      }

      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(wrapApp(const MainNavScreen()));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(BottomNavigationBar), findsNothing);
      expect(find.text('Home'), findsOneWidget);
      expect(find.text('Manga/Novels'), findsOneWidget);

      tester.view.physicalSize = const Size(1280, 800);
      await tester.pumpWidget(wrapApp(const MainNavScreen()));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(BottomNavigationBar), findsOneWidget);
    });

    testWidgets('MangaScreen, LiveActionScreen, MoviesScreen, SearchScreen, NewsScreen, SettingsScreen, and MangaDetailScreen render cleanly at 360x800',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final emptyClient = MockClient((_) async => http.Response('{"data":{"Page":{"media":[]}}}', 200));
      final mockMangaClient = MockClient((_) async => http.Response('', 200));
      final mockNewsClient = MockClient((_) async => http.Response('<rss><channel></channel></rss>', 200));
      final mockLiveClient = MockClient((_) async => http.Response('', 200));
      final mockNsfw = NsfwSourcesService(client: MockClient((_) async => http.Response('', 200)));

      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Widget wrap(Widget child) {
        return MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => SettingsProvider(storage)),
            ChangeNotifierProvider(create: (_) => BookmarkProvider(storage)),
            ChangeNotifierProvider(create: (_) => HistoryProvider(storage)),
            ChangeNotifierProvider(create: (_) => DownloadProvider(storage, DownloadService())),
            ChangeNotifierProvider(create: (_) => AnimeProvider(AniListService(client: emptyClient))),
            ChangeNotifierProvider(create: (_) => PlayerProvider(HiAnimeScraper(client: emptyClient))),
          ],
          child: MaterialApp(home: child),
        );
      }

      await tester.pumpWidget(wrap(MangaScreen(service: MangaKatanaService(client: mockMangaClient))));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Manga / Novels'), findsOneWidget);

      await tester.pumpWidget(wrap(
        LiveActionScreen(
          liveActionService: LiveActionService(client: mockLiveClient),
          nsfwService: mockNsfw,
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Live Action'), findsOneWidget);

      await tester.pumpWidget(wrap(const MoviesScreen()));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Anime Movies'), findsOneWidget);

      await tester.pumpWidget(wrap(const SearchScreen()));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Search Anime'), findsOneWidget);

      await tester.pumpWidget(wrap(NewsScreen(service: NewsService(client: mockNewsClient))));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(wrap(const SettingsScreen()));
      await tester.pump();
      expect(tester.takeException(), isNull);

      const longAuthorSummary = MangaSummary(
        id: 'test-long-author',
        title: 'Long Author Portrait Overflow Regression Check',
        coverImage: '',
        url: 'https://mangakatana.com/manga/test-long-author.1',
        source: 'mangakatana',
        authors: [
          'Extremely Long Mangaka Collective Name That Would Otherwise Overflow A Narrow Portrait Screen',
        ],
      );
      await tester.pumpWidget(wrap(
        MangaDetailScreen(
          summary: longAuthorSummary,
          mangaDexService: MangaDexService(enableThrottle: false, client: mockMangaClient),
          mangaKatanaService: MangaKatanaService(client: mockMangaClient),
          mangaBallService: MangaBallService(client: mockMangaClient),
          xcomicService: XComicService(client: mockMangaClient),
          comixService: ComixService(client: mockMangaClient),
          aniListService: AniListService(client: emptyClient),
        ),
      ));
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 5),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('PlayerScreen Fullscreen Landscape (800x360)', () {
    testWidgets('preserves VideoPlayer GlobalKey, toggles Fit/Zoom modes, and clamps buffered Slider track',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final emptyClient = MockClient((_) async => http.Response('{"data":{"Page":{"media":[]}}}', 200));

      tester.view.physicalSize = const Size(800, 360);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final previousVideoPlatform = VideoPlayerPlatform.instance;
      VideoPlayerPlatform.instance = _FakeVideoPlayerPlatform();
      addTearDown(() {
        VideoPlayerPlatform.instance = previousVideoPlatform;
      });

      final fakeController = _FakeVideoPlayerController(
        VideoPlayerValue(
          duration: const Duration(minutes: 24),
          position: const Duration(minutes: 5),
          size: const Size(1920, 1080),
          isInitialized: true,
          buffered: [
            DurationRange(Duration.zero, const Duration(minutes: 26)),
          ],
        ),
      );
      addTearDown(fakeController.dispose);

      final anime = Anime(
        id: 1,
        malId: 1,
        title: 'Fullscreen Test Anime',
        englishTitle: 'Fullscreen Test Anime',
        nativeTitle: '',
        coverImage: '',
        description: '',
        format: 'TV',
        status: 'FINISHED',
        averageScore: 85.0,
        genres: const [],
        studios: const [],
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => SettingsProvider(storage)),
            ChangeNotifierProvider(create: (_) => BookmarkProvider(storage)),
            ChangeNotifierProvider(create: (_) => HistoryProvider(storage)),
            ChangeNotifierProvider(create: (_) => DownloadProvider(storage, DownloadService())),
            ChangeNotifierProvider(create: (_) => AnimeProvider(AniListService(client: emptyClient))),
            ChangeNotifierProvider(create: (_) => PlayerProvider(HiAnimeScraper(client: emptyClient))),
          ],
          child: MaterialApp(
            home: PlayerScreen(
              anime: anime,
              debugController: fakeController,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);

      final inlinePlayer = tester.widget<VideoPlayer>(find.byType(VideoPlayer));
      expect(inlinePlayer.key, isA<GlobalKey>());
      final surfaceKey = inlinePlayer.key;

      await tester.tap(find.byIcon(Icons.fullscreen));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
      expect(find.byIcon(Icons.fullscreen_exit), findsOneWidget);

      final fullscreenPlayer = tester.widget<VideoPlayer>(find.byType(VideoPlayer));
      expect(fullscreenPlayer.key, equals(surfaceKey));

      final fitBoxFinder = find.ancestor(
        of: find.byType(VideoPlayer),
        matching: find.byType(FittedBox),
      );
      expect(tester.widget<FittedBox>(fitBoxFinder).fit, equals(BoxFit.contain));
      expect(find.byIcon(Icons.zoom_out_map_rounded), findsOneWidget);

      await tester.tap(find.byIcon(Icons.zoom_out_map_rounded));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(tester.widget<FittedBox>(fitBoxFinder).fit, equals(BoxFit.cover));
      expect(find.byIcon(Icons.fit_screen_rounded), findsOneWidget);

      final slider = tester.widget<Slider>(find.byType(Slider));
      final maxDuration = const Duration(minutes: 24).inMilliseconds.toDouble();
      expect(slider.max, equals(maxDuration));
      expect(slider.value, equals(const Duration(minutes: 5).inMilliseconds.toDouble()));
      expect(slider.secondaryTrackValue, equals(maxDuration));

      await tester.tap(find.byIcon(Icons.fullscreen_exit));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
      expect(find.byIcon(Icons.fullscreen), findsOneWidget);
    });
  });

  group('BookmarkImportDialog Portrait & Keyboard (360x800)', () {
    testWidgets(
      'renders cleanly with simulated keyboard and imports pasted/picked HTML bookmarks',
      timeout: const Timeout(Duration(seconds: 15)),
      (tester) async {
        final bookmarkProvider = _InMemoryBookmarkProvider();
        final offlineHttp = MockClient(
          (_) async => http.Response('{"data":{"Page":{"media":[]}}}', 200),
        );
        final importer = BookmarkImportService(
          aniList: AniListService(client: offlineHttp),
          comix: ComixService(client: offlineHttp),
        );

        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetViewInsets);

        String? fakeClipboardText;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              final args = call.arguments as Map<dynamic, dynamic>?;
              fakeClipboardText = args?['text'] as String?;
              return null;
            }
            if (call.method == 'Clipboard.getData') {
              if (fakeClipboardText == null) return null;
              return <String, dynamic>{'text': fakeClipboardText};
            }
            if (call.method == 'Clipboard.hasStrings') {
              return <String, dynamic>{
                'value': fakeClipboardText != null && fakeClipboardText!.isNotEmpty,
              };
            }
            return null;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          );
        });

        const windowChannel = MethodChannel('anitube/window');
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(windowChannel, (call) async {
          if (call.method == 'pickBookmarkFile') {
            return <String, dynamic>{
              'name': 'bookmarks.html',
              'bytes': Uint8List.fromList(
                utf8.encode('<a href="https://mangakatana.com/manga/kingdom.123">Kingdom</a>'),
              ),
            };
          }
          return null;
        });
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(windowChannel, null);
        });

        await tester.pumpWidget(
          ChangeNotifierProvider<BookmarkProvider>.value(
            value: bookmarkProvider,
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => Center(
                    child: ElevatedButton(
                      onPressed: () {
                        showDialog(
                          context: context,
                          builder: (_) => BookmarkImportDialog(
                            defaultKind: 'manga',
                            importer: importer,
                          ),
                        );
                      },
                      child: const Text('Open Import'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Import'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);

        expect(find.text('AniList'), findsOneWidget);
        expect(find.text('File / HTML'), findsOneWidget);

        await tester.tap(find.text('File / HTML'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
        expect(find.text('Choose File'), findsOneWidget);
        expect(find.text('Paste'), findsOneWidget);

        // Paste HTML snippet into the box and import cleanly.
        await tester.enterText(
          find.byType(TextField),
          '<a href="https://mangakatana.com/manga/vagabond">Vagabond</a>',
        );
        await tester.pump();
        await tester.tap(find.text('Import'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.textContaining('1 new manga'),
          ),
          findsOneWidget,
        );
        expect(
          bookmarkProvider.mangaBookmarks.any((m) => m.title == 'Vagabond' && m.source == 'mangakatana'),
          isTrue,
        );

        // Verify large (> 20 KB) clipboard paste uses pending badge instead of stuffing TextField.
        final largeHtml =
            '<!-- ${'x' * 22000} -->\n<a href="https://mangakatana.com/manga/one-piece.13">One Piece</a>';
        await Clipboard.setData(ClipboardData(text: largeHtml));
        await tester.tap(find.text('Paste'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
        expect(find.textContaining('ready to import'), findsAtLeastNWidgets(1));
        expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, isEmpty);

        await tester.tap(find.text('Import'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
        expect(
          bookmarkProvider.mangaBookmarks.any((m) => m.title == 'One Piece' && m.source == 'mangakatana'),
          isTrue,
        );

        // Verify Android-style byte-backed file picker flow also imports cleanly.
        await tester.tap(find.text('Choose File'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
        expect(find.textContaining('bookmarks.html'), findsAtLeastNWidgets(1));

        await tester.tap(find.text('Import'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
        expect(
          bookmarkProvider.mangaBookmarks.any((m) => m.title == 'Kingdom' && m.source == 'mangakatana'),
          isTrue,
        );
      },
    );
  });
}

class _InMemoryBookmarkProvider extends ChangeNotifier
    with Fake
    implements BookmarkProvider {
  final List<Anime> _anime = [];
  final List<MangaSummary> _manga = [];

  @override
  List<Anime> get bookmarks => List.unmodifiable(_anime);

  @override
  List<MangaSummary> get mangaBookmarks => List.unmodifiable(_manga);

  @override
  Future<int> importAnimeBookmarks(List<Anime> incoming) async {
    final ids = _anime.map((a) => a.id).toSet();
    int added = 0;
    for (final a in incoming) {
      if (ids.add(a.id)) {
        _anime.add(a);
        added++;
      }
    }
    if (added > 0) notifyListeners();
    return added;
  }

  @override
  Future<int> importMangaBookmarks(List<MangaSummary> incoming) async {
    final keys = _manga.map((m) => '${m.source}:${m.id}').toSet();
    int added = 0;
    for (final m in incoming) {
      if (keys.add('${m.source}:${m.id}')) {
        _manga.add(m);
        added++;
      }
    }
    if (added > 0) notifyListeners();
    return added;
  }
}

class _FakeVideoPlayerController extends ValueNotifier<VideoPlayerValue>
    with Fake
    implements VideoPlayerController {
  _FakeVideoPlayerController(super.value);

  @override
  int get playerId => 1;

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> seekTo(Duration position) async {}

  @override
  Future<void> dispose() async {
    super.dispose();
  }
}

class _FakeVideoPlayerPlatform extends VideoPlayerPlatform {
  @override
  Future<void> init() async {}

  @override
  Future<void> dispose(int playerId) async {}

  @override
  Future<int?> create(DataSource dataSource) async => 1;

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> play(int playerId) async {}

  @override
  Future<void> pause(int playerId) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => const Stream<VideoEvent>.empty();

  @override
  Widget buildView(int playerId) => const SizedBox.shrink();
}
