import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:anitube/core/models/anime.dart';
import 'package:anitube/core/models/manga.dart';
import 'package:anitube/core/services/anilist_service.dart';
import 'package:anitube/core/services/doh_http_client.dart';
import 'package:anitube/core/services/mangaball_service.dart';
import 'package:anitube/core/services/mangadex_service.dart';
import 'package:anitube/core/services/mangakatana_service.dart';
import 'package:anitube/core/services/storage_service.dart';
import 'package:anitube/core/services/xcomic_service.dart';
import 'package:anitube/core/utils/manga_chapter_merger.dart';
import 'package:anitube/core/utils/manga_deduplicator.dart';
import 'package:anitube/providers/bookmark_provider.dart';
import 'package:anitube/providers/history_provider.dart';
import 'package:anitube/providers/settings_provider.dart';
import 'package:anitube/ui/screens/author_works_screen.dart';
import 'package:anitube/ui/screens/manga_screen.dart';
import 'package:anitube/ui/widgets/manga_network_image.dart';

void main() {
  group('Manga Deduplication, Single-Source Isolation, MangaDex & Cast Tests', () {
    test(
      'Merges XComic "(Official)" stub (1 ch) and MangaKatana (110 ch) sharing alt title into one item retaining 110 chapters',
      () {
        const xcomicEntry = MangaSummary(
          id: 'xc-yamada-999',
          title: 'Loving Yamada at Lv999 (Official)',
          url: 'https://xcomic.me/title/xc-yamada-999',
          coverImage: 'https://xcomic.me/_f/yamada.jpg',
          latestChapter: 'Chapter 1',
          source: 'xcomic',
          altTitles: ['Yamada-kun to Lv999 no Koi wo Suru'],
          authors: ['Mashiro'],
        );

        const mkEntry = MangaSummary(
          id: 'mk-yamada-999',
          title: 'My Lv999 Love for Yamada-kun',
          url: 'https://mangakatana.com/manga/yamada.12345',
          coverImage: 'https://mangakatana.com/imgs/cover/yamada.jpg',
          latestChapter: 'Ch. 110',
          source: 'mangakatana',
          altTitles: ['Yamada-kun to Lv999 no Koi wo Suru'],
          authors: ['Mashiro'],
        );

        final merged = MangaDeduplicator.mergeAndDedupe([xcomicEntry, mkEntry]);

        expect(merged.length, equals(1));
        final item = merged.first;
        expect(item.source, equals('mangakatana'));
        expect(item.title, equals('My Lv999 Love for Yamada-kun'));
        expect(item.latestChapter, equals('Ch. 110'));
        expect(item.effectiveSourceIds['xcomic'], equals('xc-yamada-999'));
        expect(item.effectiveSourceIds['mangakatana'], equals('mk-yamada-999'));
        expect(
          item.altTitles.any((t) => t.contains('Loving Yamada at Lv999')),
          isTrue,
        );

        // Verify chapter merger retains all 110 chapters when supplementing XComic's 1 chapter
        final xcChapters = [
          const MangaChapter(
            id: 'xc-1',
            title: 'Chapter 1',
            url: 'https://xcomic.me/chapter/xc-1',
            chapterNumber: 1,
          ),
        ];
        final mkChapters = List.generate(
          110,
          (i) => MangaChapter(
            id: 'mk-${i + 1}',
            title: 'Chapter ${i + 1}',
            url: 'https://mangakatana.com/manga/yamada.12345/c${i + 1}',
            chapterNumber: (i + 1).toDouble(),
          ),
        ).reversed.toList();

        final combinedChapters =
            MangaChapterMerger.mergeChapters(xcChapters, mkChapters);
        expect(combinedChapters.length, equals(110));
        expect(combinedChapters.first.chapterNumber, equals(110.0));
        expect(combinedChapters.last.chapterNumber, equals(1.0));
      },
    );

    test(
      'Merges entries sharing AniList/MAL IDs and cleans bracketed title suffixes',
      () {
        expect(
          MangaDeduplicator.cleanDisplayTitle('Loving Yamada at Lv999 (Official)'),
          equals('Loving Yamada at Lv999'),
        );
        expect(
          MangaDeduplicator.cleanDisplayTitle('Solo Leveling [Digital] (Colored)'),
          equals('Solo Leveling'),
        );

        const mdEntry = MangaSummary(
          id: 'md-uuid-1',
          title: 'Yamada-kun to Lv999 no Koi wo Suru',
          url: 'https://mangadex.org/title/md-uuid-1',
          coverImage: 'https://uploads.mangadex.org/covers/md-uuid-1/cov.512.jpg',
          latestChapter: 'Ch. 108',
          source: 'mangadex',
          anilistId: 108999,
          malId: 120000,
        );
        const xcStub = MangaSummary(
          id: 'xc-uuid-1',
          title: 'Completely Different Localized Name (Digital)',
          url: 'https://xcomic.me/title/xc-uuid-1',
          coverImage: '',
          latestChapter: 'Chapter 1',
          source: 'xcomic',
          anilistId: 108999,
        );

        final merged = MangaDeduplicator.mergeAndDedupe([xcStub, mdEntry]);
        expect(merged.length, equals(1));
        expect(merged.first.source, equals('mangadex'));
        expect(merged.first.effectiveSourceIds['mangadex'], equals('md-uuid-1'));
        expect(merged.first.effectiveSourceIds['xcomic'], equals('xc-uuid-1'));
      },
    );

    testWidgets(
      'Selecting a single source (MangaKatana or MangaDex) excludes results from other sources',
      (tester) async {
        MangaImageLoader.debugHttpClient =
            MockClient((_) async => http.Response('', 200));
        addTearDown(() => MangaImageLoader.debugHttpClient = null);

        final mockMd = MangaDexService(
          enableThrottle: false,
          client: MockClient((req) async {
            expect(req.headers['User-Agent'], equals('AniTube/1.0'));
            expect(req.headers.containsKey('Referer'), isFalse);
            expect(req.headers.containsKey('Via'), isFalse);
            return http.Response(
              jsonEncode({
                'data': [
                  {
                    'id': 'md-only-1',
                    'attributes': {
                      'title': {'en': 'MangaDex Exclusive Title'},
                      'altTitles': [],
                      'contentRating': 'safe',
                      'status': 'ongoing',
                      'originalLanguage': 'ja',
                      'lastChapter': '42',
                    },
                    'relationships': [
                      {
                        'type': 'cover_art',
                        'attributes': {'fileName': 'cover.jpg'},
                      },
                    ],
                  },
                ],
              }),
              200,
            );
          }),
        );

        final mockMk = MangaKatanaService(
          client: MockClient((req) async {
            return http.Response(
              '''
              <html><body>
                <div id="book_list">
                  <div class="item" data-id="mk-only-1">
                    <h3 class="title"><a href="https://mangakatana.com/manga/mk-exclusive.1">MangaKatana Exclusive Title</a></h3>
                    <div class="wrap_img"><img data-src="https://mangakatana.com/imgs/mk.jpg" /></div>
                    <div class="chapter"><a href="https://mangakatana.com/manga/mk-exclusive.1/c55">Chapter 55</a></div>
                  </div>
                </div>
              </body></html>
              ''',
              200,
            );
          }),
        );

        final mockMb = MangaBallService(
          client: MockClient((_) async => http.Response(
                jsonEncode({
                  'data': [
                    {
                      'id': 'mb-only-1',
                      'name': 'MangaBall Noise Title',
                      'originalLanguage': 'ja',
                    },
                  ],
                }),
                200,
              )),
        );

        final mockXc = XComicService(
          client: MockClient((_) async => http.Response(
                '''
                <div class="flex border-b">
                  <a class="link-pri" href="/title/xc-noise">XComic Noise Title</a>
                </div>
                ''',
                200,
              )),
        );

        final mockAl = AniListService(
          client: MockClient((_) async => http.Response(
                jsonEncode({'data': {}}),
                200,
              )),
        );

        // 1. Settings set strictly to MangaKatana
        SharedPreferences.setMockInitialValues({
          'anitube_profile': jsonEncode({'defaultMangaProvider': 'mangakatana'}),
        });
        final storageMk = await StorageService.init();
        final settingsMk = SettingsProvider(storageMk);
        final bookmarksMk = BookmarkProvider(storageMk);
        final historyMk = HistoryProvider(storageMk);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: settingsMk),
              ChangeNotifierProvider.value(value: bookmarksMk),
              ChangeNotifierProvider.value(value: historyMk),
            ],
            child: MaterialApp(
              home: MangaScreen(
                mangaDexService: mockMd,
                mangaKatanaService: mockMk,
                mangaBallService: mockMb,
                xcomicService: mockXc,
                aniListService: mockAl,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('MangaKatana Exclusive Title'), findsOneWidget);
        expect(find.text('MangaDex Exclusive Title'), findsNothing);
        expect(find.text('MangaBall Noise Title'), findsNothing);
        expect(find.text('XComic Noise Title'), findsNothing);

        // 2. Settings switched strictly to MangaDex
        settingsMk.setDefaultMangaProvider('mangadex');
        await tester.pumpAndSettle();

        expect(find.text('MangaDex Exclusive Title'), findsOneWidget);
        expect(find.text('MangaKatana Exclusive Title'), findsNothing);
        expect(find.text('MangaBall Noise Title'), findsNothing);
        expect(find.text('XComic Noise Title'), findsNothing);

        // 3. Settings switched back to MangaKatana
        settingsMk.setDefaultMangaProvider('mangakatana');
        await tester.pumpAndSettle();

        expect(find.text('MangaKatana Exclusive Title'), findsOneWidget);
        expect(find.text('MangaDex Exclusive Title'), findsNothing);
        expect(find.text('MangaBall Noise Title'), findsNothing);
        expect(find.text('XComic Noise Title'), findsNothing);
      },
    );

    test(
      'MangaDex chapter filtering skips externalUrl != null or pages == 0 and keeps scanlation group',
      () {
        final feedJson = <String, dynamic>{
          'data': [
            {
              'id': 'ch-ext',
              'attributes': {
                'chapter': '10',
                'title': 'Official External',
                'externalUrl': 'https://mangaplus.shueisha.co.jp/viewer/123',
                'pages': 22,
                'translatedLanguage': 'en',
              },
              'relationships': [],
            },
            {
              'id': 'ch-zero',
              'attributes': {
                'chapter': '11',
                'title': 'Empty Pages',
                'externalUrl': null,
                'pages': 0,
                'translatedLanguage': 'en',
              },
              'relationships': [],
            },
            {
              'id': 'ch-valid',
              'attributes': {
                'volume': '2',
                'chapter': '12',
                'title': 'Festival Night',
                'externalUrl': null,
                'pages': 24,
                'translatedLanguage': 'en',
                'publishAt': '2026-01-15T12:00:00+00:00',
              },
              'relationships': [
                {
                  'id': 'grp-1',
                  'type': 'scanlation_group',
                  'attributes': {'name': 'Cathedral Scans'},
                },
              ],
            },
          ],
        };

        final chapters = MangaDexService.parseFeedChaptersJson(feedJson);
        expect(chapters.length, equals(1));
        expect(chapters.first.id, equals('ch-valid'));
        expect(chapters.first.chapterNumber, equals(12.0));
        expect(chapters.first.volume, equals(2));
        expect(chapters.first.groupName, equals('Cathedral Scans'));
      },
    );

    test(
      'MangaDex aborts immediately on HTTP 403 without retrying and builds .512.jpg cover URLs',
      () async {
        int calls = 0;
        final service = MangaDexService(
          enableThrottle: false,
          client: MockClient((req) async {
            calls++;
            expect(req.headers['User-Agent'], equals('AniTube/1.0'));
            expect(req.headers.containsKey('Referer'), isFalse);
            expect(req.headers.containsKey('Via'), isFalse);
            return http.Response('Forbidden', 403);
          }),
        );

        final results = await service.searchManga('Frieren');
        expect(results, isEmpty);
        expect(calls, equals(1));

        expect(
          MangaDexService.buildCoverUrl('abc-123', 'cover.png'),
          equals('https://uploads.mangadex.org/covers/abc-123/cover.png.512.jpg'),
        );
        expect(
          MangaDexService.smallCoverFallbackUrl(
            'https://uploads.mangadex.org/covers/abc-123/cover.png.512.jpg',
          ),
          equals('https://uploads.mangadex.org/covers/abc-123/cover.png.256.jpg'),
        );
      },
    );

    test(
      'MangaKatana detail genres stay scoped and author search rejects Latest Updates fallback',
      () {
        const detailHtml = '''
          <html><body>
            <nav class="site-nav"><div class="genres"><a href="/genre/isekai">Isekai</a><a href="/genre/mecha">Mecha</a></div></nav>
            <div class="info">
              <h1 class="heading">Scoped Title</h1>
              <div class="meta_val"><div class="genres"><a href="/genre/romance">Romance</a><a href="/genre/comedy">Comedy</a></div></div>
            </div>
          </body></html>
        ''';
        final detail = MangaKatanaService.parseDetailHtml(
          detailHtml,
          const MangaSummary(id: '1', title: 'Scoped Title', url: 'https://mangakatana.com/manga/scoped.1', coverImage: ''),
        );
        expect(detail.genres, equals(['Romance', 'Comedy']));

        const fallbackLatestHtml = '''
          <html>
            <head><title>Read Manga Online - Latest Updates</title></head>
            <body>
              <div id="book_list">
                <h1 class="heading">Latest Updates</h1>
                <div class="item" data-id="999">
                  <h3 class="title"><a href="https://mangakatana.com/manga/random.999">Completely Unrelated Manga</a></h3>
                  <div class="wrap_img"><img data-lazy-src="https://mangakatana.com/imgs/r.jpg" /></div>
                </div>
              </div>
            </body>
          </html>
        ''';
        final authorHits = MangaKatanaService.parseListHtml(
          fallbackLatestHtml,
          authorFilter: 'StanLee',
        );
        expect(authorHits, isEmpty);
        expect(
          MangaDeduplicator.authorMatchesQuery('StanLee', ['Stan Lee']),
          isTrue,
        );
      },
    );

    test(
      'AniList character JSON parsing extracts character info and JAPANESE / ENGLISH voiceActors',
      () {
        final edgeJson = <String, dynamic>{
          'role': 'MAIN',
          'voiceActors': [
            {
              'id': 107423,
              'name': {'full': 'Atsumi Tanezaki', 'native': '種﨑敦美'},
              'languageV2': 'JAPANESE',
              'image': {'medium': 'https://s4.anilist.co/file/va/jp.jpg'},
            },
            {
              'id': 119001,
              'name': {'full': 'Mallorie Rodak', 'native': null},
              'languageV2': 'ENGLISH',
              'image': {'medium': 'https://s4.anilist.co/file/va/en.jpg'},
            },
          ],
          'node': {
            'id': 176754,
            'name': {'full': 'Frieren', 'native': 'フリーレン'},
            'image': {'large': 'https://s4.anilist.co/file/char/frieren.jpg'},
          },
        };

        final character = AnimeCharacter.fromEdgeJson(edgeJson);
        expect(character.id, equals(176754));
        expect(character.name, equals('Frieren'));
        expect(character.nativeName, equals('フリーレン'));
        expect(character.role, equals('MAIN'));
        expect(character.imageUrl, equals('https://s4.anilist.co/file/char/frieren.jpg'));
        expect(character.voiceActors.length, equals(2));

        final jp = character.japaneseVoiceActor;
        expect(jp, isNotNull);
        expect(jp!.name, equals('Atsumi Tanezaki'));
        expect(jp.nativeName, equals('種﨑敦美'));
        expect(jp.language, equals('JAPANESE'));
        expect(jp.shortLanguageCode, equals('JP'));
        expect(jp.imageUrl, equals('https://s4.anilist.co/file/va/jp.jpg'));

        final en = character.englishVoiceActor;
        expect(en, isNotNull);
        expect(en!.name, equals('Mallorie Rodak'));
        expect(en.language, equals('ENGLISH'));
        expect(en.shortLanguageCode, equals('EN'));
        expect(en.imageUrl, equals('https://s4.anilist.co/file/va/en.jpg'));
      },
    );

    testWidgets(
      'MangaDex parses browse results with empty-list description/links and selecting MangaDex pill renders them',
      (tester) async {
        MangaImageLoader.debugHttpClient =
            MockClient((_) async => http.Response('', 200));
        addTearDown(() => MangaImageLoader.debugHttpClient = null);

        final seenUris = <Uri>[];
        final mockMd = MangaDexService(
          enableThrottle: false,
          client: MockClient((req) async {
            seenUris.add(req.url);
            return http.Response(
              jsonEncode({
                'result': 'ok',
                'data': [
                  {
                    'id': 'md-list-quirk-1',
                    'type': 'manga',
                    'attributes': {
                      'title': {'en': 'Quirk Empty Links Manga'},
                      'altTitles': [
                        {'ja-ro': 'Kuse Manga'},
                      ],
                      'description': [], // MangaDex quirk: empty List instead of Map
                      'links': [], // MangaDex quirk: empty List instead of Map
                      'contentRating': 'safe',
                      'status': 'ongoing',
                      'originalLanguage': 'ja',
                      'lastChapter': '15',
                    },
                    'relationships': [
                      {
                        'id': 'cov-1',
                        'type': 'cover_art',
                        'attributes': {'fileName': 'cover1.jpg'},
                      },
                      {
                        'id': 'auth-1',
                        'type': 'author',
                        'attributes': {'name': 'Author Test'},
                      },
                    ],
                  },
                  {
                    'id': 'md-no-cover-2',
                    'type': 'manga',
                    'attributes': {
                      'title': {'ja-ro': 'Coverless Entry'},
                      'altTitles': [],
                      'description': null,
                      'links': null,
                      'contentRating': 'suggestive',
                      'status': 'completed',
                      'originalLanguage': 'ko',
                      'lastChapter': '',
                    },
                    'relationships': [],
                  },
                ],
              }),
              200,
            );
          }),
        );

        final mockEmpty = MockClient((_) async => http.Response('', 200));
        final mockEmptyJson = MockClient((_) async => http.Response('{"data":[]}', 200));

        // Verify query parameter serialization for MangaDex browse tabs
        final browseItems = await mockMd.browse(category: 'latest');
        expect(browseItems.length, equals(2));
        expect(browseItems[0].title, equals('Quirk Empty Links Manga'));
        expect(
          browseItems[0].coverImage,
          equals('https://uploads.mangadex.org/covers/md-list-quirk-1/cover1.jpg.512.jpg'),
        );
        expect(browseItems[0].authors, equals(['Author Test']));
        expect(browseItems[1].title, equals('Coverless Entry'));
        expect(browseItems[1].coverImage, equals(''));
        expect(browseItems[1].type, equals('manhwa'));

        final latestUri = seenUris.last;
        expect(latestUri.queryParametersAll['includes[]'], equals(['cover_art', 'author']));
        expect(latestUri.queryParametersAll['contentRating[]'], equals(['safe', 'suggestive']));
        expect(latestUri.queryParametersAll['availableTranslatedLanguage[]'], equals(['en']));
        expect(latestUri.queryParameters['order[latestUploadedChapter]'], equals('desc'));

        await mockMd.browse(category: 'complete');
        expect(seenUris.last.queryParametersAll['status[]'], equals(['completed']));
        expect(seenUris.last.queryParameters['order[followedCount]'], equals('desc'));

        // Verify tapping the MangaDex pill in MangaScreen when Settings is 'all' renders those items
        SharedPreferences.setMockInitialValues({
          'anitube_profile': jsonEncode({'defaultMangaProvider': 'all'}),
        });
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
            child: MaterialApp(
              home: MangaScreen(
                mangaDexService: mockMd,
                mangaKatanaService: MangaKatanaService(client: mockEmpty),
                mangaBallService: MangaBallService(client: mockEmptyJson),
                xcomicService: XComicService(client: mockEmpty),
                aniListService: AniListService(client: mockEmptyJson),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('MangaDex'));
        await tester.pumpAndSettle();

        expect(find.text('Quirk Empty Links Manga'), findsOneWidget);
        expect(find.text('Coverless Entry'), findsOneWidget);
      },
    );

    testWidgets(
      'MangaDex connection error shows friendly DNS prompt (no raw URI) and Enable DNS & Retry recovers',
      (tester) async {
        MangaImageLoader.debugHttpClient =
            MockClient((_) async => http.Response('', 200));
        addTearDown(() {
          MangaImageLoader.debugHttpClient = null;
          DohHttpClient.useDnsOverHttps = false;
        });

        SharedPreferences.setMockInitialValues({
          'anitube_profile': jsonEncode({
            'defaultMangaProvider': 'mangadex',
            'useDnsOverHttps': false,
          }),
        });
        final storage = await StorageService.init();
        final settings = SettingsProvider(storage);
        final bookmarks = BookmarkProvider(storage);
        final history = HistoryProvider(storage);
        expect(settings.useDnsOverHttps, isFalse);

        int mdCalls = 0;
        final mockMd = MangaDexService(
          enableThrottle: false,
          client: MockClient((req) async {
            mdCalls++;
            if (!settings.useDnsOverHttps) {
              throw http.ClientException(
                'Connection closed before full header was received',
                req.url,
              );
            }
            return http.Response(
              jsonEncode({
                'result': 'ok',
                'data': [
                  {
                    'id': 'md-recovered-1',
                    'type': 'manga',
                    'attributes': {
                      'title': {'en': 'Recovered After DoH Manga'},
                      'altTitles': [],
                      'description': [],
                      'links': [],
                      'contentRating': 'safe',
                      'status': 'ongoing',
                      'originalLanguage': 'ja',
                      'lastChapter': '77',
                    },
                    'relationships': [],
                  },
                ],
              }),
              200,
            );
          }),
        );

        final mockEmpty = MockClient((_) async => http.Response('', 200));
        final mockEmptyJson = MockClient((_) async => http.Response('{"data":[]}', 200));

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: settings),
              ChangeNotifierProvider.value(value: bookmarks),
              ChangeNotifierProvider.value(value: history),
            ],
            child: MaterialApp(
              home: MangaScreen(
                mangaDexService: mockMd,
                mangaKatanaService: MangaKatanaService(client: mockEmpty),
                mangaBallService: MangaBallService(client: mockEmptyJson),
                xcomicService: XComicService(client: mockEmpty),
                aniListService: AniListService(client: mockEmptyJson),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(mdCalls, greaterThan(0));
        expect(find.textContaining('turn on DNS over HTTPS'), findsOneWidget);
        expect(find.textContaining('uri=https://'), findsNothing);
        expect(find.textContaining('ClientException'), findsNothing);
        expect(find.text('Enable DNS & Retry'), findsOneWidget);
        expect(find.text('Retry'), findsOneWidget);

        await tester.tap(find.text('Enable DNS & Retry'));
        await tester.pumpAndSettle();

        expect(settings.useDnsOverHttps, isTrue);
        expect(find.text('Recovered After DoH Manga'), findsOneWidget);
      },
    );

    test(
      'XComicService extracts authorUrls, sets type Comic, ignores relative timestamps in altTitles, and parses fetchAuthorWorksByUrl',
      () async {
        const detailHtml = '''
          <html>
            <head><meta name="description" content="Historic DC/Marvel crossover." /></head>
            <body>
              <h1><a href="/title/superman-spiderman">Superman vs. The Amazing Spider-Man</a></h1>
              <img src="/_f/cover-supes-spidey.jpg" />
              <div class="opacity-60">
                <span>Battle of the Century</span>
                <span>/</span>
                <span>Superman vs Spider-Man</span>
              </div>
              <a href="/search?word=CarmineInfantino">CarmineInfantino</a>
              <a href="/search?word=StanLee">StanLee</a>
              <a href="/tag/action">Action</a>
              <a href="/chapter/ch-1">
                <span>Chapter 1: Crossover</span>
                <span class="opacity-60"><span>1,217d ago</span></span>
              </a>
            </body>
          </html>
        ''';

        const listHtml = '''
          <html>
            <body>
              <h1>Search results for CarmineInfantino</h1>
              <input name="word" value="CarmineInfantino" />
              <div class="flex border-b">
                <a class="link-pri" href="/title/superman-spiderman">Superman vs. The Amazing Spider-Man</a>
                <img src="/_f/cover-supes-spidey.jpg" />
                <div class="text-xs opacity-60">1,217d ago</div>
                <a href="/chapter/ch-1">Chapter 1</a>
              </div>
            </body>
          </html>
        ''';

        const baseSummary = MangaSummary(
          id: 'superman-spiderman',
          title: 'Superman vs. The Amazing Spider-Man',
          url: 'https://xcomic.me/title/superman-spiderman',
          coverImage: '',
          source: 'xcomic',
        );

        final detail = XComicService.parseDetailHtml(detailHtml, baseSummary);
        expect(detail.summary.type, equals('Comic'));
        expect(detail.authors, contains('Carmine Infantino'));
        expect(detail.authors, contains('Stan Lee'));
        expect(detail.altNames, contains('Battle of the Century'));
        expect(detail.altNames.any((t) => t.contains('1,217d ago')), isFalse);
        expect(detail.summary.altTitles.any((t) => t.contains('1,217d ago')), isFalse);
        expect(
          detail.authorUrls[MangaDeduplicator.normalizeAuthor('Carmine Infantino')],
          equals('https://xcomic.me/search?word=CarmineInfantino'),
        );
        expect(
          detail.authorUrls[MangaDeduplicator.normalizeAuthor('Stan Lee')],
          equals('https://xcomic.me/search?word=StanLee'),
        );

        final listCards = XComicService.parseListHtml(listHtml);
        expect(listCards.length, equals(1));
        expect(listCards.first.type, equals('Comic'));
        expect(listCards.first.altTitles, isEmpty);

        final xcService = XComicService(
          client: MockClient((req) async {
            if (req.url.path == '/search' &&
                req.url.queryParameters['word'] == 'CarmineInfantino') {
              return http.Response(listHtml, 200);
            }
            return http.Response(
              '<html><head><link rel="canonical" href="https://xcomic.me/" /></head><body><h1>Latest Updates</h1>$listHtml</body></html>',
              200,
            );
          }),
        );

        final works = await xcService.fetchAuthorWorksByUrl(
          'https://xcomic.me/search?word=CarmineInfantino',
          authorName: 'Carmine Infantino',
        );
        expect(works.length, equals(1));
        expect(works.first.title, equals('Superman vs. The Amazing Spider-Man'));
        expect(works.first.type, equals('Comic'));
        expect(works.first.authors, equals(['Carmine Infantino']));

        // Fallback redirect to homepage/latest canonical is rejected cleanly.
        final rejected = await xcService.fetchAuthorWorksByUrl(
          'https://xcomic.me/latest',
          authorName: 'Carmine Infantino',
        );
        expect(rejected, isEmpty);
      },
    );

    test(
      'Scrapers return 0 items when directory fallback omits card authors even if title/input echo author name',
      () async {
        const echoedDirectoryHtml = '''
          <html>
            <head>
              <title>Search results for CarmineInfantino - MangaKatana</title>
            </head>
            <body>
              <input id="input_search" value="CarmineInfantino" />
              <div id="book_list">
                <h2 class="heading">Latest Updates</h2>
                <div class="item" data-id="1">
                  <h3 class="title"><a href="https://mangakatana.com/manga/asuras-verdict.1">Asura's Verdict</a></h3>
                </div>
                <div class="item" data-id="2">
                  <h3 class="title"><a href="https://mangakatana.com/manga/kengan-omega.2">Kengan Omega</a></h3>
                </div>
              </div>
            </body>
          </html>
        ''';

        const echoedSearchWithoutLatestLabel = '''
          <html>
            <head>
              <title>Search: CarmineInfantino</title>
            </head>
            <body>
              <input id="input_search" value="CarmineInfantino" />
              <div id="book_list">
                <div class="item" data-id="1">
                  <h3 class="title"><a href="https://mangakatana.com/manga/asuras-verdict.1">Asura's Verdict</a></h3>
                </div>
                <div class="item" data-id="2">
                  <h3 class="title"><a href="https://mangakatana.com/manga/kengan-omega.2">Kengan Omega</a></h3>
                </div>
              </div>
            </body>
          </html>
        ''';

        expect(
          MangaKatanaService.parseListHtml(
            echoedDirectoryHtml,
            authorFilter: 'CarmineInfantino',
          ),
          isEmpty,
        );
        expect(
          MangaKatanaService.parseListHtml(
            echoedSearchWithoutLatestLabel,
            authorFilter: 'CarmineInfantino',
          ),
          isEmpty,
        );

        const xcomicEchoedFallback = '''
          <html>
            <head><title>Search CarmineInfantino</title></head>
            <body>
              <input name="word" value="CarmineInfantino" />
              <div class="flex border-b">
                <a class="link-pri" href="/title/kengan-omega">Kengan Omega</a>
              </div>
            </body>
          </html>
        ''';
        final xc = XComicService(
          client: MockClient((_) async => http.Response(xcomicEchoedFallback, 200)),
        );
        final xcHits = await xc.searchManga('CarmineInfantino', byAuthor: true);
        expect(xcHits, isEmpty);
      },
    );

    testWidgets(
      'AuthorWorksScreen prioritizes verified XComic comics and deduplicates overlapping AniList + MangaDex entries',
      (tester) async {
        MangaImageLoader.debugHttpClient =
            MockClient((_) async => http.Response('', 200));
        addTearDown(() => MangaImageLoader.debugHttpClient = null);

        const xcomicAuthorHtml = '''
          <html>
            <body>
              <input name="word" value="StanLee" />
              <div class="flex border-b">
                <a class="link-pri" href="/title/supes-spidey">Superman vs. The Amazing Spider-Man</a>
                <img src="https://xcomic.me/_f/supes.jpg" />
                <a href="/chapter/ch-1">Chapter 1</a>
              </div>
            </body>
          </html>
        ''';

        final aniListQueries = <String>[];
        final mockClient = MockClient((req) async {
          final url = req.url.toString();
          if (url.contains('xcomic.me/search')) {
            return http.Response(xcomicAuthorHtml, 200);
          }
          if (url.contains('graphql.anilist.co')) {
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            final vars = body['variables'] as Map<String, dynamic>? ?? const {};
            final search = (vars['search'] ?? '').toString();
            aniListQueries.add(search);
            return http.Response(
              jsonEncode({
                'data': {
                  'Staff': {
                    'name': {'full': 'Stan Lee', 'native': '', 'alternative': []},
                    'staffMedia': {
                      'nodes': [
                        {
                          'id': 110023,
                          'idMal': 123456,
                          'isAdult': false,
                          'format': 'MANGA',
                          'status': 'FINISHED',
                          'chapters': 14,
                          'countryOfOrigin': 'JP',
                          'startDate': {'year': 2019},
                          'averageScore': 78,
                          'title': {
                            'english': 'Spider-Man: Fake Red',
                            'romaji': 'Spider-Man: Fake Red',
                            'native': '',
                          },
                          'synonyms': [],
                          'coverImage': {
                            'large': 'https://s4.anilist.co/file/al-fake-red.jpg',
                          },
                        },
                        {
                          'id': 110024,
                          'idMal': null,
                          'isAdult': false,
                          'format': 'ONE_SHOT',
                          'status': 'FINISHED',
                          'chapters': 1,
                          'countryOfOrigin': 'JP',
                          'startDate': {'year': 2019},
                          'averageScore': 70,
                          'title': {
                            'english': 'MARVEL × Shōnen Jump+ SUPER COLLABORATION',
                            'romaji': 'MARVEL × Shōnen Jump+ SUPER COLLABORATION',
                            'native': '',
                          },
                          'synonyms': [],
                          'coverImage': {
                            'large': 'https://s4.anilist.co/file/al-collab.jpg',
                          },
                        },
                      ],
                    },
                  },
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (url.contains('api.mangadex.org/author')) {
            return http.Response(
              jsonEncode({
                'result': 'ok',
                'data': [
                  {
                    'id': 'md-stan-lee-uuid',
                    'type': 'author',
                    'attributes': {'name': 'Stan Lee'},
                  },
                ],
              }),
              200,
            );
          }
          if (url.contains('api.mangadex.org/manga')) {
            return http.Response(
              jsonEncode({
                'result': 'ok',
                'data': [
                  {
                    'id': 'md-fake-red',
                    'type': 'manga',
                    'attributes': {
                      'title': {'en': 'Spider-Man: Fake Red'},
                      'altTitles': [],
                      'description': [],
                      'links': {'al': '110023'},
                      'contentRating': 'safe',
                      'status': 'completed',
                      'originalLanguage': 'ja',
                      'lastChapter': '14',
                    },
                    'relationships': [
                      {
                        'id': 'cov-fr',
                        'type': 'cover_art',
                        'attributes': {'fileName': 'fakered.jpg'},
                      },
                      {
                        'id': 'auth-sl',
                        'type': 'author',
                        'attributes': {'name': 'Stan Lee'},
                      },
                    ],
                  },
                  {
                    'id': 'md-sj-collab',
                    'type': 'manga',
                    'attributes': {
                      'title': {'en': 'MARVEL x Shounen Jump+ SUPER COLLABORATION'},
                      'altTitles': [],
                      'description': [],
                      'links': {},
                      'contentRating': 'safe',
                      'status': 'completed',
                      'originalLanguage': 'ja',
                      'lastChapter': '1',
                    },
                    'relationships': [
                      {
                        'id': 'cov-col',
                        'type': 'cover_art',
                        'attributes': {'fileName': 'collab.jpg'},
                      },
                      {
                        'id': 'auth-sl',
                        'type': 'author',
                        'attributes': {'name': 'Stan Lee'},
                      },
                    ],
                  },
                ],
              }),
              200,
            );
          }
          return http.Response('{"data":[]}', 200);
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
                authorName: 'StanLee',
                originSource: 'xcomic',
                authorUrl: 'https://xcomic.me/search?word=StanLee',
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

        expect(aniListQueries.first, equals('Stan Lee'));
        expect(
          MangaDeduplicator.normalizeTitle('MARVEL × Shōnen Jump+ SUPER COLLABORATION'),
          equals(
            MangaDeduplicator.normalizeTitle('MARVEL x Shounen Jump+ SUPER COLLABORATION'),
          ),
        );
        expect(find.text('Stan Lee'), findsOneWidget);
        expect(find.text('3 works found'), findsOneWidget);
        expect(find.text('Superman vs. The Amazing Spider-Man'), findsOneWidget);
        expect(find.text('Spider-Man: Fake Red'), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is Text &&
                (w.data ?? '').contains('Jump+ SUPER COLLABORATION'),
          ),
          findsOneWidget,
        );
      },
    );
  });
}
