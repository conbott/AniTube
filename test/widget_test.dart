import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:anitube/main.dart';
import 'package:anitube/core/services/storage_service.dart';
import 'package:anitube/core/services/anilist_service.dart';
import 'package:anitube/core/services/hianime_scraper.dart';
import 'package:anitube/core/services/gogo_scraper.dart';
import 'package:anitube/core/services/animegg_scraper.dart';
import 'package:anitube/core/services/aniskip_service.dart';
import 'package:anitube/core/services/anizip_service.dart';
import 'package:anitube/core/services/mangakatana_service.dart';
import 'package:anitube/core/services/news_service.dart';
import 'package:anitube/core/services/download_service.dart';
import 'package:anitube/core/services/comix_scraper.dart';
import 'package:anitube/core/services/bookmark_import_service.dart';
import 'package:archive/archive.dart';
import 'package:anitube/core/services/mal_score_service.dart';
import 'package:anitube/core/services/epub_reader_service.dart';
import 'package:anitube/core/services/novel_service.dart';
import 'package:anitube/core/services/mangaball_service.dart';
import 'package:anitube/core/services/mgeko_service.dart';
import 'package:anitube/core/services/xcomic_service.dart';
import 'package:anitube/core/utils/manga_chapter_merger.dart';
import 'package:anitube/core/services/anisearch_service.dart';
import 'package:anitube/core/services/live_action_service.dart';
import 'package:anitube/core/services/nsfw_sources_service.dart';
import 'package:anitube/core/services/google_oauth_helper.dart';
import 'package:anitube/core/services/google_sync_service.dart';
import 'package:anitube/core/services/appwrite_sync_service.dart';
import 'package:anitube/core/services/tracker_sync_service.dart';
import 'package:anitube/core/services/subtitle_service.dart';
import 'package:anitube/core/services/hls_proxy_service.dart';
import 'package:anitube/core/utils/search_relevance.dart';
import 'package:anitube/core/models/user_profile.dart';
import 'package:anitube/ui/screens/author_works_screen.dart';
import 'package:anitube/ui/widgets/ai_filter_dropdown.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:anitube/ui/widgets/episode_thumb_card.dart';
import 'package:anitube/ui/widgets/rating_source_selector.dart';
import 'package:anitube/core/models/anime.dart';
import 'package:anitube/core/models/episode.dart';
import 'package:anitube/core/models/manga.dart';
import 'package:anitube/core/models/stream_source.dart';
import 'package:anitube/core/models/downloaded_episode.dart';
import 'package:anitube/core/models/watch_history.dart';
import 'package:anitube/ui/helpers/media_navigation_helper.dart';
import 'package:anitube/providers/settings_provider.dart';
import 'package:anitube/providers/bookmark_provider.dart';
import 'package:anitube/providers/history_provider.dart';
import 'package:anitube/providers/anime_provider.dart';
import 'package:anitube/providers/player_provider.dart';
import 'package:anitube/providers/download_provider.dart';
import 'package:anitube/ui/screens/main_nav_screen.dart';
import 'package:anitube/ui/screens/home_screen.dart';
import 'package:anitube/ui/screens/subscriptions_screen.dart';
import 'package:anitube/ui/screens/manga_screen.dart';
import 'package:anitube/ui/screens/manga_detail_screen.dart';
import 'package:anitube/ui/screens/live_action_screen.dart';
import 'package:anitube/ui/screens/settings_screen.dart';
import 'package:anitube/ui/screens/news_screen.dart';
import 'package:anitube/ui/screens/library_screen.dart';
import 'package:anitube/ui/screens/novel_reader_screen.dart';

void main() {
  group('AniTube Unit Tests', () {
    test('ZokoAnime XOR deobfuscator test', () {
      // Test XOR roundtrip
      const originalText = '{"src":"https://test.m3u8","subtitles":[]}';
      const key = 'otaku-embed-v1';
      final rawBytes = utf8.encode(originalText);
      final keyBytes = utf8.encode(key);
      final encryptedBytes = Uint8List(rawBytes.length);
      for (int i = 0; i < rawBytes.length; i++) {
        encryptedBytes[i] = rawBytes[i] ^ keyBytes[i % keyBytes.length];
      }
      final b64Blob = base64Encode(encryptedBytes);

      // Decrypt using scraper static method
      final decrypted = HiAnimeScraper.deobfuscateZokoBlob(b64Blob, key: key);
      expect(decrypted, equals(originalText));
    });

    test('Anime model serialization test', () {
      final anime = Anime(
        id: 12345,
        malId: 54321,
        title: 'Sousou no Frieren',
        englishTitle: "Frieren: Beyond Journey's End",
        nativeTitle: '葬送のフリーレン',
        coverImage: 'https://img.jpg',
        description: 'An elf mage journey.',
        format: 'TV',
        status: 'FINISHED',
        averageScore: 92.0,
        genres: ['Adventure', 'Drama', 'Fantasy'],
        studios: ['Madhouse'],
      );

      final json = anime.toJson();
      final revived = Anime.fromJson(json);

      expect(revived.id, equals(12345));
      expect(revived.malId, equals(54321));
      expect(revived.displayTitle, equals("Frieren: Beyond Journey's End"));
      expect(revived.scoreFormatted, equals('9.2'));
    });

    test('WatchHistoryItem progress percentage test', () {
      final history = WatchHistoryItem(
        animeId: 100,
        animeTitle: 'Test Anime',
        animeCover: 'https://cover.jpg',
        episodeNumber: 1,
        episodeId: '9227',
        positionMs: 600000, // 10 minutes
        durationMs: 1200000, // 20 minutes
        updatedAt: DateTime.now(),
      );

      expect(history.progressPercentage, equals(0.5));
      expect(history.formattedRemainingTime, equals('10m left'));
    });

    test('PlayerProvider servers include Gogo-1 (Direct HD)', () {
      final hianimeScraper = HiAnimeScraper();
      final gogoScraper = GogoScraper();
      final player = PlayerProvider(hianimeScraper, gogoScraper: gogoScraper);
      
      final testAnime = Anime(
        id: 1,
        malId: 52991,
        title: 'Sousou no Frieren',
        englishTitle: "Frieren: Beyond Journey's End",
        nativeTitle: '葬送のフリーレン',
        coverImage: 'https://img.jpg',
        description: 'Test',
        format: 'TV',
        status: 'FINISHED',
        averageScore: 92.0,
        genres: ['Adventure', 'Drama', 'Fantasy'],
        studios: ['Madhouse'],
      );

      player.loadAnime(testAnime, autoPlay: false);
      expect(player.currentAnime?.id, equals(1));
    });

    test('Anime upcoming and cover image validation', () {
      final upcomingAnime = Anime(
        id: 10,
        malId: 99999,
        title: 'Future Movie',
        englishTitle: 'Future Movie',
        nativeTitle: '未来映画',
        coverImage: 'https://s4.anilist.co/file/anilistcdn/media/anime/cover/medium/default.jpg',
        description: 'Upcoming',
        format: 'MOVIE',
        status: 'NOT_YET_RELEASED',
        averageScore: 0.0,
        genres: ['Action'],
        studios: ['Ufotable'],
      );

      expect(upcomingAnime.isUpcoming, isTrue);
      expect(upcomingAnime.scoreFormatted, equals('UPCOMING'));
      expect(upcomingAnime.hasValidCover, isFalse);

      final releasedAnime = Anime(
        id: 11,
        malId: 88888,
        title: 'Released Movie',
        englishTitle: 'Released Movie',
        nativeTitle: '公開映画',
        coverImage: 'https://img.com/poster.jpg',
        description: 'Released',
        format: 'MOVIE',
        status: 'FINISHED',
        averageScore: 85.0,
        genres: ['Drama'],
        studios: ['Kyoto Animation'],
      );

      expect(releasedAnime.isUpcoming, isFalse);
      expect(releasedAnime.scoreFormatted, equals('8.5'));
      expect(releasedAnime.hasValidCover, isTrue);

      final futureStartAnime = Anime(
        id: 12,
        malId: 77777,
        title: 'Future Start Movie',
        englishTitle: 'Future Start Movie',
        nativeTitle: '未来',
        coverImage: 'https://img.com/poster.jpg',
        description: 'Future start',
        format: 'MOVIE',
        status: 'RELEASING',
        startDateNum: 20291201,
        nextAiringEpisode: 5,
        averageScore: 0.0,
        genres: ['Action'],
        studios: ['MAPPA'],
      );
      expect(futureStartAnime.isUpcoming, isTrue);
      expect(futureStartAnime.isEpisodeUnreleased(1), isTrue);

      final airingAnime = Anime(
        id: 13,
        malId: 66666,
        title: 'Ongoing Anime',
        englishTitle: 'Ongoing Anime',
        nativeTitle: '継続',
        coverImage: 'https://img.com/poster.jpg',
        description: 'Airing',
        format: 'TV',
        status: 'RELEASING',
        nextAiringEpisode: 12,
        averageScore: 80.0,
        genres: ['Adventure'],
        studios: ['Toei'],
      );
      expect(airingAnime.isEpisodeUnreleased(11), isFalse);
      expect(airingAnime.isEpisodeUnreleased(12), isTrue);
    });

    test('SettingsProvider persists defaultProvider and preferredServer order in PlayerProvider', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final settings = SettingsProvider(storage);

      expect(settings.defaultProvider, equals('MegaPlay (Mirror HD)'));
      expect(settings.defaultQuality, equals('auto'));
      await settings.updateProfile(defaultProvider: 'Gogo-1 (Direct HD)', defaultQuality: '720p');
      expect(settings.defaultProvider, equals('Gogo-1 (Direct HD)'));
      expect(settings.defaultQuality, equals('720p'));

      final reloaded = SettingsProvider(storage);
      expect(reloaded.defaultProvider, equals('Gogo-1 (Direct HD)'));

      final player = PlayerProvider(HiAnimeScraper());
      final testAnime = Anime(
        id: 1,
        malId: 52991,
        title: 'Sousou no Frieren',
        englishTitle: "Frieren: Beyond Journey's End",
        nativeTitle: '葬送のフリーレン',
        coverImage: 'https://img.jpg',
        description: 'Test',
        format: 'TV',
        status: 'FINISHED',
        averageScore: 92.0,
        genres: ['Adventure'],
        studios: ['Madhouse'],
      );
      await player.loadAnime(
        testAnime,
        preferredQuality: settings.defaultQuality,
        preferredServer: settings.defaultProvider,
        autoPlay: false,
      );
      expect(player.selectedQuality, equals('720p'));
      expect(player.servers.first.serverName, equals('Gogo-1 (Direct HD)'));
      expect(player.currentServer?.serverName, equals('Gogo-1 (Direct HD)'));
    });

    test('AniListService upcoming movies and clean search filtering', () async {
      final mockClient = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final query = body['query'] as String? ?? '';
        if (query.contains('NOT_YET_RELEASED')) {
          expect(query.contains('START_DATE_ASC'), isFalse);
          return http.Response.bytes(utf8.encode(jsonEncode({
            'data': {
              'Page': {
                'media': [
                  {
                    'id': 195200,
                    'idMal': 62546,
                    'title': {
                      'romaji': 'Kimetsu no Yaiba: Mugenjou-hen Movie 2',
                      'english': 'Demon Slayer: Kimetsu no Yaiba Infinity Castle Part 2',
                      'native': '鬼滅の刃',
                    },
                    'coverImage': {'large': 'https://img.com/ds2.jpg'},
                    'format': 'MOVIE',
                    'status': 'NOT_YET_RELEASED',
                    'genres': ['Action'],
                    'studios': {'nodes': []},
                    'relations': {'edges': []},
                  }
                ]
              }
            }
          })), 200, headers: {'content-type': 'application/json; charset=utf-8'});
        }
        return http.Response.bytes(utf8.encode(jsonEncode({
          'data': {
            'Page': {
              'media': [
                {
                  'id': 1,
                  'idMal': 1,
                  'title': {'romaji': 'Sentakuya Shin-chan', 'english': 'Dirty Laundry', 'native': ''},
                  'coverImage': {'large': 'https://img.com/1.jpg'},
                  'format': 'OVA',
                  'status': 'FINISHED',
                  'genres': ['Hentai'],
                  'studios': {'nodes': []},
                  'relations': {'edges': []},
                },
                {
                  'id': 2,
                  'idMal': 966,
                  'title': {'romaji': 'Crayon Shin-chan', 'english': 'Shin Chan', 'native': ''},
                  'coverImage': {'large': 'https://img.com/2.jpg'},
                  'format': 'TV',
                  'status': 'RELEASING',
                  'genres': ['Comedy'],
                  'studios': {'nodes': []},
                  'relations': {'edges': []},
                },
              ]
            }
          }
        })), 200, headers: {'content-type': 'application/json; charset=utf-8'});
      });

      final aniList = AniListService(client: mockClient);
      final upcoming = await aniList.getMovies(category: 'upcoming', perPage: 10);
      expect(upcoming, hasLength(1));
      expect(upcoming.first.isUpcoming, isTrue);

      final shinchanResults = await aniList.search('shinchan', perPage: 10);
      expect(shinchanResults, hasLength(1));
      expect(shinchanResults.first.displayTitle, equals('Shin Chan'));
    });

    test('HiAnimeScraper parses hianime.fm links, episodes, servers, and URL-safe MegaPlay enc', () async {
      final mockClient = MockClient((request) async {
        final url = request.url.toString();
        if (url.contains('/search?')) {
          return http.Response('''
            <div class="film_list-wrap">
              <div class="flw-item">
                <h3 class="film-name"><a href="https://hianime.fm/frieren-beyond-journeys-end-481">Frieren: Beyond Journey's End</a></h3>
              </div>
            </div>
          ''', 200);
        }
        if (url.contains('/episode/list/481')) {
          return http.Response(jsonEncode({
            'html': '<a title="The Journey\'s End" class="ssl-item ep-item" data-number="1" data-id="9227" href="https://hianime.fm/watch/frieren-481?ep=9227">1</a>'
          }), 200);
        }
        if (url.contains('/episode/servers')) {
          final b64 = base64Encode(utf8.encode('https://megaplay.buzz/stream/s-2/107257/sub?s=tcdn'));
          return http.Response(jsonEncode({
            'html': '<div class="item server-item" data-type="sub" data-server-name="HD-1" data-hash="$b64">HD-1</div>'
          }), 200);
        }
        if (url.contains('megaplay.buzz/videojs/stream/getSources')) {
          return http.Response(jsonEncode({
            'tracks': [{'file': 'https://subs.test/en.vtt', 'label': 'English', 'kind': 'captions'}],
            'enc': 'wdeBruh3qqn_i5wUNnyaPW3GxFWAz0PzUtHz-gGMUfUL0Yv_2EXjpJ23BLSiz0-ctkQMJ-YZOISUqmJOK_rbln16vKvLIIRkSfrDeNxOwQ3xhW-XbsZyXFl0sGX15xXtbwl1djOM_DsTjq1MNjY_WNKH36R21rEhDWfbkPjj3aw',
          }), 200);
        }
        return http.Response('#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1600000,RESOLUTION=1920x1080\nindex.m3u8', 200);
      });

      final scraper = HiAnimeScraper(client: mockClient);
      final slug = await scraper.searchAnimeSlug("Frieren: Beyond Journey's End");
      expect(slug, equals('481'));

      final episodes = await scraper.getEpisodes('481');
      expect(episodes, hasLength(1));
      expect(episodes.first.id, equals('9227'));
      expect(episodes.first.title, equals("The Journey's End"));

      final servers = await scraper.getEpisodeServers('9227');
      expect(servers, hasLength(1));

      final stream = await scraper.extractStream(servers.first.embedUrl, 'MegaPlay (Mirror HD)', 'sub');
      expect(stream, isNotNull);
      expect(stream!.masterUrl, contains('master.m3u8'));
      expect(stream.qualities['1080p'], isNotNull);
    });

    test('HiAnimeScraper strictly rejects mismatched older movies on partial franchise match', () async {
      final mockClient = MockClient((request) async {
        return http.Response('''
          <div class="film_list-wrap">
            <div class="flw-item">
              <h3 class="film-name"><a href="https://hianime.fm/crayon-shin-chan-mononoke-ninja-1234">Crayon Shin-chan: Mononoke Ninja Chinpuuden</a></h3>
            </div>
            <div class="flw-item">
              <h3 class="film-name"><a href="https://hianime.fm/crayon-shin-chan-rakuga-kingdom-5678">Crayon Shin-chan: Crash! Rakuga-Kingdom</a></h3>
            </div>
          </div>
        ''', 200);
      });

      final scraper = HiAnimeScraper(client: mockClient);
      final slug = await scraper.searchAnimeSlug('Crayon Shin-chan: Kikikaikai! Ora no Youkai Vacation');
      expect(slug, isNull);
    });

    test('AniListService.search splits compound single-word queries like shinchan to include TV series', () async {
      final queriesSeen = <String>[];
      final mockClient = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final vars = body['variables'] as Map<String, dynamic>;
        final q = vars['search'] as String? ?? '';
        queriesSeen.add(q);
        if (q == 'shinchan') {
          return http.Response.bytes(utf8.encode(jsonEncode({
            'data': {
              'Page': {
                'media': [
                  {
                    'id': 142748,
                    'title': {'romaji': 'Crayon Shin-chan: Mononoke Ninja', 'english': 'Crayon Shinchan the Movie', 'native': ''},
                    'coverImage': {'large': 'https://img.com/m.jpg'},
                    'format': 'MOVIE',
                    'status': 'FINISHED',
                    'genres': ['Comedy'],
                    'studios': {'nodes': []},
                    'relations': {'edges': []},
                  }
                ]
              }
            }
          })), 200, headers: {'content-type': 'application/json; charset=utf-8'});
        }
        return http.Response.bytes(utf8.encode(jsonEncode({
          'data': {
            'Page': {
              'media': [
                {
                  'id': 966,
                  'title': {'romaji': 'Crayon Shin-chan', 'english': 'Shin Chan', 'native': ''},
                  'coverImage': {'large': 'https://img.com/tv.jpg'},
                  'format': 'TV',
                  'status': 'RELEASING',
                  'genres': ['Comedy'],
                  'studios': {'nodes': []},
                  'relations': {'edges': []},
                }
              ]
            }
          }
        })), 200, headers: {'content-type': 'application/json; charset=utf-8'});
      });

      final svc = AniListService(client: mockClient);
      final results = await svc.search('shinchan', perPage: 25);
      expect(queriesSeen, containsAll(['shinchan', 'shin chan']));
      expect(results.any((a) => a.format == 'TV' && a.displayTitle == 'Shin Chan'), isTrue);
      expect(results.any((a) => a.format == 'MOVIE'), isTrue);
      expect(results.first.format, equals('TV'));
    });

    test('AnimeProvider movies state initializes empty and handles search and category', () {
      final aniListService = AniListService();
      final provider = AnimeProvider(aniListService);

      expect(provider.movies, isEmpty);
      expect(provider.isMoviesLoading, isFalse);
      expect(provider.moviesSearchQuery, isEmpty);
      expect(provider.moviesCategory, equals('recent'));

      provider.clearMoviesSearch();
      expect(provider.moviesSearchQuery, isEmpty);
    });

    testWidgets('AniTubeApp pump test', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final aniListService = AniListService();
      final hianimeScraper = HiAnimeScraper();

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => SettingsProvider(storage)),
            ChangeNotifierProvider(create: (_) => BookmarkProvider(storage)),
            ChangeNotifierProvider(create: (_) => HistoryProvider(storage)),
            ChangeNotifierProvider(
              create: (_) => AnimeProvider(aniListService),
            ),
            ChangeNotifierProvider(create: (_) => PlayerProvider(hianimeScraper)),
            ChangeNotifierProvider(create: (_) => DownloadProvider(storage, DownloadService())),
          ],
          child: const AniTubeApp(),
        ),
      );

      await tester.pump();
      expect(find.byType(MainNavScreen), findsOneWidget);
    });

    test('AniSkipService parses OP/ED intervals and SkipInterval.contains matches cleanly', () async {
      final mockClient = MockClient((request) async {
        return http.Response.bytes(
          utf8.encode(jsonEncode({
            'found': true,
            'results': [
              {
                'interval': {'startTime': 90.0, 'endTime': 180.0},
                'skipType': 'op',
              },
              {
                'interval': {'startTime': 1320.0, 'endTime': 1410.0},
                'skipType': 'ed',
              },
            ],
          })),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final aniSkip = AniSkipService(client: mockClient);
      final intervals = await aniSkip.getSkipTimes(malId: 52991, episodeNumber: 1);
      expect(intervals.length, equals(2));
      expect(intervals.first.buttonLabel, equals('Skip Intro'));
      expect(intervals.first.contains(const Duration(seconds: 95)), isTrue);
      expect(intervals.first.contains(const Duration(seconds: 10)), isFalse);
      expect(intervals.last.buttonLabel, equals('Skip Outro'));
      expect(intervals.last.contains(const Duration(seconds: 1350)), isTrue);
    });

    test('HiAnimeScraper getEpisodes detects filler episodes via ssl-item-filler', () async {
      final mockClient = MockClient((request) async {
        return http.Response.bytes(
          utf8.encode(jsonEncode({
            'status': true,
            'html': '''
              <a class="ssl-item ep-item" data-number="1" data-id="1001" title="Ep 1"><div class="ep-name">Canon Ep</div></a>
              <a class="ssl-item ep-item ssl-item-filler" data-number="2" data-id="1002" title="Ep 2"><div class="ep-name">Beach Filler</div></a>
            ''',
          })),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final scraper = HiAnimeScraper(client: mockClient);
      final eps = await scraper.getEpisodes('481');
      expect(eps.length, equals(2));
      expect(eps[0].isFiller, isFalse);
      expect(eps[1].isFiller, isTrue);
    });

    test('StorageService exports and imports Subscriptions, History, Profile, and Downloads JSON backup', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();

      final anime = Anime(
        id: 21,
        malId: 21,
        title: 'One Piece',
        englishTitle: 'One Piece',
        nativeTitle: 'ワンピース',
        coverImage: 'https://img.jpg',
        description: 'Pirates',
        format: 'TV',
        status: 'RELEASING',
        averageScore: 88.0,
        genres: ['Action'],
        studios: ['Toei'],
      );
      await storage.saveSubscriptions([anime]);
      await storage.saveDownloads([
        DownloadedEpisode(
          animeId: 21,
          malId: 21,
          animeTitle: 'One Piece',
          animeCover: 'https://img.jpg',
          episodeNumber: 1,
          episodeTitle: 'I\'m Luffy!',
          quality: 'SUB • 1080p',
          localPath: 'C:/tmp/nonexistent_demo.ts',
          fileSizeBytes: 1024,
          downloadedAt: DateTime(2026, 11, 25),
        ),
      ]);

      final exported = storage.exportBackupJson();
      expect(exported, contains('One Piece'));

      // Wipe and restore
      await storage.saveSubscriptions([]);
      expect(storage.loadSubscriptions(), isEmpty);

      final restoredOk = await storage.importBackupJson(exported);
      expect(restoredOk, isTrue);
      expect(storage.loadSubscriptions().length, equals(1));
      expect(storage.loadSubscriptions().first.title, equals('One Piece'));
      expect(storage.loadDownloads().length, equals(1));
    });

    test('SkipInterval getter returns active interval in PlayerProvider', () {
      expect(
        const SkipInterval(startSec: 85, endSec: 175, type: 'op').contains(const Duration(seconds: 90)),
        isTrue,
      );
      expect(
        const SkipInterval(startSec: 85, endSec: 175, type: 'op').contains(const Duration(seconds: 175)),
        isFalse,
      );
    });

    test('AnimeggScraper strictly parses #subbed-Animegg vs #dubbed-Animegg and videoSources', () {
      const sampleHtml = '''
        <div id="subbed-Animegg"><iframe src="/embed/131519"></iframe></div>
        <div id="dubbed-Animegg"><iframe src="/embed/131769"></iframe></div>
      ''';
      expect(AnimeggScraper.extractCategoryEmbedPath(sampleHtml, 'sub'), equals('/embed/131519'));
      expect(AnimeggScraper.extractCategoryEmbedPath(sampleHtml, 'dub'), equals('/embed/131769'));

      const onlyDubHtml = '''
        <div id="dubbed-Animegg"><iframe src="/embed/99999"></iframe></div>
      ''';
      expect(AnimeggScraper.extractCategoryEmbedPath(onlyDubHtml, 'sub'), isNull);

      const embedJs = '''
        <script>
        var videoSources = [{file: "/play/445670/video.mp4?for=1", label: "720p", isBk: false},{file: "/play/445672/video.mp4?for=2", label: "1080p", isBk: false}];
        </script>
      ''';
      final parsed = AnimeggScraper.parseVideoSources(embedJs);
      expect(parsed['720p'], equals('https://www.animegg.org/play/445670/video.mp4?for=1'));
      expect(parsed['1080p'], equals('https://www.animegg.org/play/445672/video.mp4?for=2'));
    });

    test('PlayerProvider never falls back to DUB when SUB is requested', () async {
      final mockHiAnime = MockClient((req) async {
        final u = req.url.toString();
        if (u.contains('search?keyword=')) {
          return http.Response(
            '<div class="flw-item"><h3 class="film-name"><a href="https://hianime.fm/gintama-1237">Gintama</a></h3></div>',
            200,
          );
        }
        if (u.contains('episode/list/1237')) {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'status': true,
              'html': '<a class="ep-item" data-number="2" data-id="20739" title="Ep 2">Ep 2</a>',
            })),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (u.contains('episode/servers?episodeId=20739')) {
          final dubHash = base64Encode(utf8.encode('https://megaplay.buzz/stream/s-2/507/dub?s=tcdn'));
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'status': true,
              'html': '<div class="server-item" data-type="dub" data-server-name="HD-1" data-hash="$dubHash">HD-1</div>',
            })),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('', 404);
      });

      final offlineEmptyClient = MockClient((_) async => http.Response('', 404));
      final player = PlayerProvider(
        HiAnimeScraper(client: mockHiAnime),
        gogoScraper: GogoScraper(client: offlineEmptyClient),
        animeggScraper: AnimeggScraper(client: offlineEmptyClient),
      );

      final gintama = Anime(
        id: 918,
        malId: 918,
        title: 'Gintama',
        englishTitle: 'Gintama',
        nativeTitle: '銀魂',
        coverImage: 'https://img.jpg',
        description: '',
        format: 'TV',
        status: 'FINISHED',
        episodes: 201,
        averageScore: 89.0,
        genres: const ['Comedy'],
        studios: const ['Sunrise'],
      );

      await player.loadAnime(gintama, targetEpisodeNumber: 2, preferredCategory: 'sub');
      await player.selectEpisode(player.currentEpisode!);

      expect(player.activeVideoUrl, isNull);
      expect(player.alternateCategoryAvailable, equals('dub'));
      expect(player.errorMessage, contains('DUB'));
    });

    test('Anime.isInTheatricalWindow identifies recent cinema premieres', () {
      final now = DateTime.now();
      final twentyDaysAgo = now.subtract(const Duration(days: 20));
      final ymd = twentyDaysAgo.year * 10000 + twentyDaysAgo.month * 100 + twentyDaysAgo.day;

      final recentCinemaMovie = Anime(
        id: 143103,
        title: 'Mahoutsukai no Yoru',
        englishTitle: 'Witch on the Holy Night',
        nativeTitle: '',
        coverImage: 'https://img.jpg',
        description: '',
        format: 'MOVIE',
        status: 'FINISHED',
        startDateNum: ymd,
        seasonYear: twentyDaysAgo.year,
        averageScore: 78.0,
        genres: const ['Fantasy'],
        studios: const ['ufotable'],
      );
      expect(recentCinemaMovie.isInTheatricalWindow, isTrue);

      final olderMovie = recentCinemaMovie.copyWith(startDateNum: 20240101, seasonYear: 2024);
      expect(olderMovie.isInTheatricalWindow, isFalse);
    });

    test('AniZipService parses TVDB episode thumbnails, titles, runtimes, and skips non-numeric keys', () {
      final bundle = AniZipService.parseBundle({
        'mappings': {'mal_id': 44074},
        'episodes': {
          '1': {
            'title': {'en': 'Emma'},
            'image': 'https://artworks.thetvdb.com/ep1.jpg',
            'airdate': '2021-04-30',
            'runtime': 24,
            'overview': 'Cheng Xiaoshi enters a photo.',
          },
          'S1': {
            'title': {'en': 'Special'},
          },
        },
      });

      expect(bundle.malId, equals(44074));
      expect(bundle.episodes.length, equals(1));
      expect(bundle.episodes[1]?.title, equals('Emma'));
      expect(bundle.episodes[1]?.image, equals('https://artworks.thetvdb.com/ep1.jpg'));
      expect(bundle.episodes[1]?.airDate, equals('2021-04-30'));
      expect(bundle.episodes[1]?.runtimeMinutes, equals(24));
    });

    test('PlayerProvider enriches episodes with AniZip thumbnails while preserving HiAnime episode IDs', () async {
      final mockHiAnime = MockClient((req) async {
        final u = req.url.toString();
        if (u.contains('search?keyword=')) {
          return http.Response(
            '<div class="flw-item"><h3 class="film-name"><a href="https://hianime.fm/link-click-100">Link Click</a></h3></div>',
            200,
          );
        }
        if (u.contains('episode/list/100')) {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'status': true,
              'html': '<a class="ep-item" data-number="1" data-id="9988" title="Episode 1">Ep 1</a>',
            })),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('', 404);
      });

      final mockAniZip = MockClient((req) async {
        return http.Response.bytes(
          utf8.encode(jsonEncode({
            'mappings': {'mal_id': 44074},
            'episodes': {
              '1': {
                'title': {'en': 'Emma'},
                'image': 'https://img.tvdb/ep1.jpg',
                'airdate': '2021-04-30',
                'runtime': 24,
              },
            },
          })),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final player = PlayerProvider(
        HiAnimeScraper(client: mockHiAnime),
        aniZipService: AniZipService(client: mockAniZip),
      );
      final anime = Anime(
        id: 126403,
        title: 'Shiguang Dailiren',
        englishTitle: 'Link Click',
        nativeTitle: '',
        coverImage: 'https://cover.jpg',
        description: '',
        format: 'ONA',
        status: 'FINISHED',
        episodes: 11,
        averageScore: 86.0,
        genres: const ['Mystery'],
        studios: const ['LAN Studio'],
      );

      await player.loadAnime(anime, autoPlay: false);
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final ep1 = player.episodes.first;
      expect(ep1.id, equals('9988'));
      expect(ep1.title, equals('Emma'));
      expect(ep1.thumbnail, equals('https://img.tvdb/ep1.jpg'));
      expect(ep1.airDate, equals('2021-04-30'));
      expect(ep1.runtimeMinutes, equals(24));
    });

    test('MangaKatanaService parses list cards, details, chapters, thzq & ytaw fallback pages', () {
      const listHtml = '''
        <div id="book_list">
          <div class="item" data-id="49">
            <div class="wrap_img"><a href="https://mangakatana.com/manga/one-piece.49"><img src="https://mangakatana.com/imgs/cover.jpg"/></a></div>
            <h3 class="title"><a href="https://mangakatana.com/manga/one-piece.49">One Piece</a></h3>
            <div class="status">Ongoing</div>
            <div class="chapter"><a href="https://mangakatana.com/manga/one-piece.49/c1199">Chapter 1199</a></div>
          </div>
        </div>
      ''';
      final list = MangaKatanaService.parseListHtml(listHtml);
      expect(list.length, equals(1));
      expect(list.first.title, equals('One Piece'));
      expect(list.first.latestChapter, equals('Chapter 1199'));

      const detailHtml = '''
        <div class="info">
          <h1 class="heading">One Piece</h1>
          <div class="authors"><a href="/author/oda">Eiichiro Oda</a></div>
          <div class="genres"><a href="/genre/action">Action</a><a href="/genre/adventure">Adventure</a></div>
          <div class="summary"><p>Gol D. Roger left One Piece.</p></div>
        </div>
        <div class="chapters">
          <table>
            <tr>
              <td><a href="https://mangakatana.com/manga/one-piece.49/c1199">Chapter 1199: Final</a></td>
              <td><span class="update_time">Nov-25-2026</span></td>
            </tr>
          </table>
        </div>
      ''';
      final detail = MangaKatanaService.parseDetailHtml(detailHtml, list.first);
      expect(detail.authors, equals('Eiichiro Oda'));
      expect(detail.genres, equals(['Action', 'Adventure']));
      expect(detail.chapters.length, equals(1));
      expect(detail.chapters.first.chapterNumber, equals(1199.0));

      const chHtmlPrimary = "var thzq=['https://i1.mangakatana.com/0.jpg','https://i1.mangakatana.com/1.jpg'];";
      expect(MangaKatanaService.parseChapterPagesHtml(chHtmlPrimary).length, equals(2));

      const chHtmlFallback = "var ytaw=['https://i2.mangakatana.com/0.jpg'];";
      expect(MangaKatanaService.parseChapterPagesHtml(chHtmlFallback), equals(['https://i2.mangakatana.com/0.jpg']));
    });

    test('NewsService parses ANN RSS XML, decodes HTML entities, and attaches thumbnails by article ID', () {
      const html = '<img data-src="/thumbnails/crop348x200/cms/news.10/244230/otaro.jpg">';
      final thumbs = NewsService.parseThumbnailsById(html);
      expect(thumbs['244230'], equals('https://www.animenewsnetwork.com/thumbnails/crop348x200/cms/news.10/244230/otaro.jpg'));

      const rssXml = '''
        <rss><channel>
          <item>
            <title>Fool Night &amp; Friends</title>
            <link>https://www.animenewsnetwork.com/news/2026-11-26/fool-night/.244230</link>
            <description><![CDATA[<p>Entire series debuted.</p>]]></description>
            <pubDate>Thu, 26 Nov 2026 07:15:00 -0500</pubDate>
            <category>Anime</category>
          </item>
        </channel></rss>
      ''';
      final items = NewsService.parseRssXml(rssXml, thumbById: thumbs);
      expect(items.length, equals(1));
      expect(items.first.title, equals('Fool Night & Friends'));
      expect(items.first.summary, equals('Entire series debuted.'));
      expect(items.first.thumbnailUrl, equals(thumbs['244230']));
    });

    test('HistoryProvider accumulates watch time accurately, ignores invalid deltas, and persists via StorageService', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final historyProv = HistoryProvider(storage);

      expect(historyProv.totalWatchedSeconds, equals(0));
      expect(historyProv.formattedTotalWatched, equals('0h 0m 0s'));

      await historyProv.addWatchTime(3665); // ignored > 120s anti-seek guard
      expect(historyProv.totalWatchedSeconds, equals(0));
      await historyProv.addWatchTime(-5);
      expect(historyProv.totalWatchedSeconds, equals(0));

      await historyProv.addWatchTime(65);
      await historyProv.addWatchTime(5);
      expect(historyProv.totalWatchedSeconds, equals(70));
      expect(historyProv.formattedTotalWatched, equals('0h 1m 10s'));

      // Verify JSON backup preserves totalWatchedSeconds and customAvatarPath
      await storage.saveProfile(storage.loadProfile().copyWith(customAvatarPath: 'C:/avatars/me.png'));
      final exported = storage.exportBackupJson();
      await storage.saveTotalWatchedSeconds(0);
      await storage.saveProfile(storage.loadProfile().copyWith(clearCustomAvatar: true));

      expect(await storage.importBackupJson(exported), isTrue);
      expect(storage.loadTotalWatchedSeconds(), equals(70));
      expect(storage.loadProfile().customAvatarPath, equals('C:/avatars/me.png'));
    });

    testWidgets('MangaScreen, NewsScreen, LibraryScreen collapsible history, and narrow MainNavScreen build without overflow', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();

      final mockMangaClient = MockClient((req) async {
        return http.Response('''
          <div id="book_list">
            <div class="item" data-id="1">
              <div class="wrap_img"><a href="https://mangakatana.com/manga/demo.1"><img src=""></a></div>
              <h3 class="title"><a href="https://mangakatana.com/manga/demo.1">Demo Manga</a></h3>
              <div class="chapter"><a href="https://mangakatana.com/manga/demo.1/c10">Chapter 10</a></div>
            </div>
          </div>
        ''', 200);
      });

      await tester.pumpWidget(
        ChangeNotifierProvider(
          create: (_) => BookmarkProvider(storage),
          child: MaterialApp(home: MangaScreen(service: MangaKatanaService(client: mockMangaClient))),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Demo Manga'), findsOneWidget);

      final mockNewsClient = MockClient((req) async {
        if (req.url.toString().contains('rss.xml')) {
          return http.Response(
            '<rss><channel><item><title>Gintama Movie Update</title><link>https://www.animenewsnetwork.com/news/.99999</link><description>Premiere news.</description><category>Anime</category></item></channel></rss>',
            200,
          );
        }
        return http.Response('', 200);
      });

      await tester.pumpWidget(MaterialApp(home: NewsScreen(service: NewsService(client: mockNewsClient))));
      await tester.pumpAndSettle();
      expect(find.text('Gintama Movie Update'), findsOneWidget);

      // LibraryScreen with watch history tests collapsible behavior + Total Watched stat
      final historyProv = HistoryProvider(storage);
      await historyProv.updateProgress(
        animeId: 1,
        animeTitle: 'Chainsaw Man',
        animeCover: '',
        episodeNumber: 1,
        episodeId: '1',
        positionMs: 600000,
        durationMs: 1400000,
      );
      await historyProv.addWatchTime(65);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => SettingsProvider(storage)),
            ChangeNotifierProvider.value(value: historyProv),
            ChangeNotifierProvider(create: (_) => BookmarkProvider(storage)),
            ChangeNotifierProvider(create: (_) => DownloadProvider(storage, DownloadService())),
          ],
          child: const MaterialApp(home: LibraryScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('History (1)'), findsOneWidget);
      expect(find.textContaining('1 watched title hidden'), findsOneWidget);
      expect(find.text('Total Watched'), findsOneWidget);

      // Expand History
      await tester.tap(find.textContaining('1 watched title hidden'));
      await tester.pumpAndSettle();
      expect(find.text('Chainsaw Man'), findsOneWidget);

      // Narrow 360px screen check for 7-item MainNavScreen
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => SettingsProvider(storage)),
            ChangeNotifierProvider(create: (_) => BookmarkProvider(storage)),
            ChangeNotifierProvider.value(value: historyProv),
            ChangeNotifierProvider(create: (_) => AnimeProvider(AniListService())),
            ChangeNotifierProvider(create: (_) => PlayerProvider(HiAnimeScraper())),
            ChangeNotifierProvider(create: (_) => DownloadProvider(storage, DownloadService())),
          ],
          child: const AniTubeApp(),
        ),
      );
      await tester.pump();
      expect(find.byType(MainNavScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('ComixService token signing, query serializer, and item parsing', () {
      final qs = ComixService.serializeQuery({
        'page': 1,
        'order': {'number': 'desc'},
        'types': ['manga', 'manhwa'],
      });
      expect(qs, equals('order[number]=desc&page=1&types[0]=manga&types[1]=manhwa'));

      final tok = ComixService.signPathAndQuery('/manga/0e8d/chapters?limit=5&order[number]=desc&page=1');
      expect(tok, startsWith('fdj.'));
      expect(tok.length, equals(20));
      expect(() => ComixService.decryptEnc2('AA=='), throwsFormatException);

      final parsed = ComixService.parseMangaItem({
        'id': 11993,
        'hid': '0e8d',
        'title': 'Inochi no Tabekata',
        'altTitles': ['How to Eat Life'],
        'type': 'manga',
        'status': 'releasing',
        'poster': {'medium': '/images/covers/7d/e0/test@280.jpg'},
        'latestChapter': 19.1,
        'ratedAvg': 9.6,
        'followsTotal': 576,
      });
      expect(parsed.source, equals('comix'));
      expect(parsed.id, equals('0e8d'));
      expect(parsed.altTitles, contains('How to Eat Life'));
      expect(parsed.coverImage, equals('https://comix.to/images/covers/7d/e0/test@280.jpg'));
      expect(parsed.status, equals('Ongoing'));
    });

    test('BookmarkImportService parses MAL XML, JSON, plain text, and empty input safely', () {
      const xml = '''
        <myanimelist>
          <anime><series_title><![CDATA[Gintama &amp; Friends]]></series_title></anime>
          <manga><manga_title>Inochi no Tabekata</manga_title></manga>
        </myanimelist>
      ''';
      final fromXml = BookmarkImportService.extractTitlesFromRawInput(xml);
      expect(fromXml.animeTitles, equals(['Gintama & Friends']));
      expect(fromXml.mangaTitles, equals(['Inochi no Tabekata']));

      final fromJson = BookmarkImportService.extractTitlesFromRawInput(
        '{"subscriptions":[{"title":"Frieren"}],"manga":[{"title":"Vagabond"}]}',
      );
      expect(fromJson.animeTitles, equals(['Frieren']));
      expect(fromJson.mangaTitles, equals(['Vagabond']));

      final fromText = BookmarkImportService.extractTitlesFromRawInput(
        '1. Berserk\n- Vinland Saga\n',
        defaultKind: 'manga',
      );
      expect(fromText.mangaTitles, equals(['Berserk', 'Vinland Saga']));

      final empty = BookmarkImportService.extractTitlesFromRawInput('   ');
      expect(empty.animeTitles, isEmpty);
      expect(empty.mangaTitles, isEmpty);
    });

    test('AniListService currentSeasonAndYear & BookmarkProvider episode notifications & manga persistence', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final bookmarks = BookmarkProvider(storage);

      expect(AniListService.currentSeasonAndYear(now: DateTime(2026, 2, 10)).season, equals('WINTER'));
      expect(AniListService.currentSeasonAndYear(now: DateTime(2026, 5, 10)).season, equals('SPRING'));
      expect(AniListService.currentSeasonAndYear(now: DateTime(2026, 8, 10)).season, equals('SUMMER'));
      final fall = AniListService.currentSeasonAndYear(now: DateTime(2026, 11, 26));
      expect(fall.season, equals('FALL'));
      expect(fall.year, equals(2026));

      final subAnime = Anime(
        id: 777,
        title: 'Apothecary Diaries',
        englishTitle: 'The Apothecary Diaries',
        nativeTitle: '',
        coverImage: '',
        description: '',
        format: 'TV',
        status: 'RELEASING',
        averageScore: 89.0,
        genres: ['Mystery'],
        studios: [],
      );
      await bookmarks.toggleBookmark(subAnime);

      final recentEp = AiringEpisodeItem(
        id: 1,
        episode: 5,
        airingAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 - 3600,
        anime: subAnime,
      );
      expect(bookmarks.isEpisodeUnseen(recentEp), isTrue);
      expect(bookmarks.countUnreadEpisodes([recentEp]), equals(1));

      await bookmarks.markEpisodeSeen(777, 5);
      expect(bookmarks.isEpisodeUnseen(recentEp), isFalse);
      expect(bookmarks.countUnreadEpisodes([recentEp]), equals(0));

      const demoManga = MangaSummary(
        id: '0e8d',
        title: 'Inochi no Tabekata',
        url: 'https://comix.to/title/0e8d-inochi-no-tabekata',
        coverImage: '',
        source: 'comix',
      );
      await bookmarks.toggleMangaBookmark(demoManga);
      final reloaded = BookmarkProvider(storage);
      expect(reloaded.isMangaBookmarked('0e8d', source: 'comix'), isTrue);
    });

    testWidgets('HomeScreen category tabs, Subscriptions episodes feed, and Comix MangaScreen/Detail build cleanly', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final bookmarks = BookmarkProvider(storage);

      final mockAniList = MockClient((req) async {
        return http.Response(jsonEncode({
          'data': {
            'Page': {
              'media': [
                {
                  'id': 501,
                  'idMal': 501,
                  'title': {'romaji': 'Kusuriya 3', 'english': 'Apothecary Diaries S3', 'native': ''},
                  'coverImage': {'large': ''},
                  'description': 'Airing hit.',
                  'format': 'TV',
                  'status': 'RELEASING',
                  'episodes': 24,
                  'averageScore': 88,
                  'genres': ['Drama'],
                  'studios': {'nodes': []},
                }
              ],
              'airingSchedules': [
                {
                  'id': 90,
                  'episode': 8,
                  'airingAt': DateTime.now().millisecondsSinceEpoch ~/ 1000 - 1200,
                  'media': {
                    'id': 501,
                    'idMal': 501,
                    'title': {'romaji': 'Kusuriya 3', 'english': 'Apothecary Diaries S3', 'native': ''},
                    'coverImage': {'large': ''},
                    'description': '',
                    'format': 'TV',
                    'status': 'RELEASING',
                    'episodes': 24,
                    'averageScore': 88,
                    'genres': ['Drama'],
                    'studios': {'nodes': []},
                  },
                }
              ],
            }
          }
        }), 200);
      });

      final animeProv = AnimeProvider(AniListService(client: mockAniList));
      await animeProv.fetchHomeData();

      final historyProv = HistoryProvider(storage);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: animeProv),
            ChangeNotifierProvider.value(value: historyProv),
            ChangeNotifierProvider.value(value: bookmarks),
          ],
          child: const MaterialApp(home: HomeScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('ALL'), findsOneWidget);
      expect(find.text('TRENDING'), findsOneWidget);
      await tester.tap(find.text('TRENDING'));
      await tester.pumpAndSettle();
      expect(find.text('Apothecary Diaries S3'), findsWidgets);

      // Subscriptions feed shows subscribed anime + matching recent episode with NEW badge
      await bookmarks.toggleBookmark(animeProv.trending.first);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: animeProv),
            ChangeNotifierProvider.value(value: bookmarks),
          ],
          child: MaterialApp(home: SubscriptionsScreen(onExploreTap: () {})),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Subscribed Series'), findsOneWidget);
      expect(find.text('Subscribed Episodes'), findsOneWidget);
      expect(find.text('EP 8'), findsOneWidget);
      expect(find.text('NEW'), findsOneWidget);

      // Comix MangaScreen + Author toggle + MangaDetailScreen group selector
      final mockComix = MockClient((req) async {
        final path = req.url.path;
        if (path.endsWith('/groups')) {
          return http.Response(jsonEncode({'status': 'ok', 'result': {'items': [{'id': 7, 'name': 'Asura Scans'}]}}), 200);
        }
        if (path.endsWith('/chapters')) {
          return http.Response(jsonEncode({
            'status': 'ok',
            'result': {
              'items': [
                {
                  'id': 999,
                  'number': 12,
                  'volume': 2,
                  'name': 'Showdown',
                  'groupId': 7,
                  'group': {'id': 7, 'name': 'Asura Scans'},
                  'url': '/title/0e8d/999-chapter-12',
                }
              ]
            }
          }), 200);
        }
        if (path.contains('/manga/0e8d')) {
          return http.Response(jsonEncode({
            'status': 'ok',
            'result': {
              'id': 11993,
              'hid': '0e8d',
              'title': 'Inochi no Tabekata',
              'authors': [{'title': 'Eve'}],
              'genres': [{'title': 'Action'}],
              'synopsis': 'Tobi seeks his missing brother.',
            }
          }), 200);
        }
        return http.Response(jsonEncode({
          'status': 'ok',
          'result': {
            'items': [
              {
                'id': 11993,
                'hid': '0e8d',
                'title': 'Inochi no Tabekata',
                'altTitles': ['How to Eat Life'],
                'type': 'manga',
                'status': 'releasing',
                'latestChapter': 19.1,
                'url': '/title/0e8d-inochi-no-tabekata',
              }
            ]
          }
        }), 200);
      });

      final comix = ComixService(client: mockComix);
      await tester.pumpWidget(
        MultiProvider(
          providers: [ChangeNotifierProvider.value(value: bookmarks)],
          child: MaterialApp(home: MangaScreen(comixService: comix)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Inochi no Tabekata'), findsOneWidget);
      expect(find.text('Title'), findsOneWidget);
      await tester.tap(find.text('Title'));
      await tester.pumpAndSettle();
      expect(find.text('Author'), findsOneWidget);

      await tester.pumpWidget(
        MultiProvider(
          providers: [ChangeNotifierProvider.value(value: bookmarks)],
          child: MaterialApp(
            home: MangaDetailScreen(
              summary: const MangaSummary(
                id: '0e8d',
                title: 'Inochi no Tabekata',
                url: 'https://comix.to/title/0e8d-inochi-no-tabekata',
                coverImage: '',
                source: 'comix',
              ),
              comixService: comix,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Story: Eve'), findsOneWidget);
      expect(find.text('All groups'), findsOneWidget);
      expect(find.textContaining('Asura Scans'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('AniTube Latest Feature & Edge-Case Tests', () {
    test('WatchHistoryItem.isCompleted threshold (94%) & edge cases', () {
      final zeroDur = WatchHistoryItem(
        animeId: 1,
        animeTitle: 'Test',
        animeCover: '',
        episodeNumber: 1,
        episodeId: '1',
        positionMs: 10000,
        durationMs: 0,
        updatedAt: DateTime.now(),
      );
      expect(zeroDur.isCompleted, isFalse);

      final partial = WatchHistoryItem(
        animeId: 1,
        animeTitle: 'Test',
        animeCover: '',
        episodeNumber: 3,
        episodeId: '3',
        positionMs: 850000,
        durationMs: 1400000,
        updatedAt: DateTime.now(),
      );
      expect(partial.isCompleted, isFalse);

      final finished = WatchHistoryItem(
        animeId: 1,
        animeTitle: 'Test',
        animeCover: '',
        episodeNumber: 3,
        episodeId: '3',
        positionMs: 1320000,
        durationMs: 1400000,
        updatedAt: DateTime.now(),
      );
      expect(finished.isCompleted, isTrue);
    });

    test('MangaKatana HTML bookmark parsing + strict append-only merge', () async {
      const htmlExport =
          '<a href="https://mangakatana.com/manga/kindergarten-wars.26652">Kindergarten Wars</a> :|: Currently-reading: c111<br>'
          '<a href="https://mangakatana.com/manga/vagabond.3120">Vagabond</a><br>'
          '<a href="https://mangakatana.com/manga/too-many-losing-heroines.26443">Too Many Losing Heroines!</a> :|: Currently-reading: c20.3<br>';

      final parsed = BookmarkImportService.parseHtmlBookmarks(htmlExport);
      expect(parsed.length, equals(3));
      expect(parsed[0].title, equals('Kindergarten Wars'));
      expect(parsed[0].progressChapter, equals('Ch. 111'));
      expect(parsed[1].title, equals('Vagabond'));
      expect(parsed[1].progressChapter, isNull);
      expect(parsed[2].progressChapter, equals('Ch. 20.3'));

      final importer = BookmarkImportService();
      final imported = await importer.importFromRawText(htmlExport, defaultKind: 'manga');
      expect(imported.mangaList.length, equals(3));
      expect(imported.mangaList.first.source, equals('mangakatana'));
      expect(imported.mangaList.first.latestChapter, contains('Ch. 111'));

      // Append-only test on StorageService & BookmarkProvider
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final bookmarks = BookmarkProvider(storage);

      const existingManga = MangaSummary(
        id: 'mk_existing',
        title: 'Berserk',
        url: 'https://mangakatana.com/manga/berserk.1087',
        coverImage: '',
        source: 'mangakatana',
      );
      await bookmarks.toggleMangaBookmark(existingManga);
      final addedCount = await bookmarks.importMangaBookmarks(imported.mangaList);
      expect(addedCount, equals(3));
      expect(bookmarks.mangaBookmarks.length, equals(4));
      expect(bookmarks.mangaBookmarks.any((m) => m.title == 'Berserk'), isTrue);
      expect(bookmarks.mangaBookmarks.any((m) => m.title == 'Kindergarten Wars'), isTrue);

      // Re-importing same list must not overwrite or duplicate
      final addedAgain = await bookmarks.importMangaBookmarks(imported.mangaList);
      expect(addedAgain, equals(0));
      expect(bookmarks.mangaBookmarks.length, equals(4));
    });

    test('MalScoreService.parseScoreFromHtml & MangaPageItem aspectRatio edge cases', () {
      const malHtml = '<div class="score-label score-9">9.24</div>';
      expect(MalScoreService.parseScoreFromHtml(malHtml), equals(9.24));

      const schemaHtml = '{"ratingValue": 8.76}';
      expect(MalScoreService.parseScoreFromHtml(schemaHtml), equals(8.76));

      expect(MalScoreService.parseScoreFromHtml('<span>N/A</span>'), isNull);

      const page = MangaPageItem(url: 'https://img/p1.webp', width: 800, height: 1200);
      expect(page.aspectRatio, closeTo(0.6667, 0.001));
      const zeroPage = MangaPageItem(url: 'https://img/p2.webp', width: 0, height: 1200);
      expect(zeroPage.aspectRatio, isNull);
    });

    test('NSFW filtering OFF by default across AniList, Comix, and ANN News', () async {
      final mockAniListClient = MockClient((req) async {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        final vars = body['variables'] as Map<String, dynamic>? ?? const {};
        if (vars.containsKey('ids')) {
          return http.Response(
            jsonEncode({
              'data': {
                'Page': {
                  'airingSchedules': [
                    {
                      'episode': 28,
                      'airingAt': DateTime.now().millisecondsSinceEpoch ~/ 1000 - 3600,
                      'media': {
                        'id': 1,
                        'title': {'romaji': 'Frieren'},
                        'coverImage': {'large': 'https://img/1.jpg'},
                        'format': 'TV',
                        'status': 'FINISHED',
                        'averageScore': 91,
                        'genres': ['Fantasy'],
                        'isAdult': false,
                      }
                    },
                    {
                      'episode': 2,
                      'airingAt': DateTime.now().millisecondsSinceEpoch ~/ 1000 - 7200,
                      'media': {
                        'id': 99,
                        'title': {'romaji': 'NTR Kishi'},
                        'coverImage': {'large': 'https://img/99.jpg'},
                        'format': 'OVA',
                        'status': 'RELEASING',
                        'averageScore': 60,
                        'genres': ['Hentai'],
                        'isAdult': true,
                      }
                    }
                  ]
                }
              }
            }),
            200,
          );
        }
        return http.Response(jsonEncode({'data': {'Page': {'media': [], 'airingSchedules': []}}}), 200);
      });

      final aniList = AniListService(client: mockAniListClient);
      final safeSubEps = await aniList.getSubscribedEpisodes([1, 99], includeNsfw: false);
      expect(safeSubEps.length, equals(1));
      expect(safeSubEps.first.anime.id, equals(1));

      final nsfwSubEps = await aniList.getSubscribedEpisodes([1, 99], includeNsfw: true);
      expect(nsfwSubEps.length, equals(2));

      // NewsService ANN DOM thumbnail + NSFW filtering
      final mockNewsClient = MockClient((req) async {
        if (req.url.path.contains('rss.xml')) {
          return http.Response(
            '''<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"><channel>
  <item>
    <title>New Gintama Movie Announced</title>
    <link>https://www.animenewsnetwork.com/news/2026-11-26/new-gintama/.244001</link>
    <guid>https://www.animenewsnetwork.com/news/2026-11-26/new-gintama/.244001</guid>
    <pubDate>Thu, 26 Nov 2026 07:00:00 -0500</pubDate>
    <category>Anime</category>
    <description>Official staff revealed.</description>
  </item>
  <item>
    <title>Adult Hentai Showcase Game</title>
    <link>https://www.animenewsnetwork.com/news/2026-11-26/adult-hentai/.244002</link>
    <guid>https://www.animenewsnetwork.com/news/2026-11-26/adult-hentai/.244002</guid>
    <pubDate>Thu, 26 Nov 2026 06:00:00 -0500</pubDate>
    <category>Games</category>
    <description>18+ adult eroge announcement.</description>
  </item>
</channel></rss>''',
            200,
          );
        }
        if (req.url.path == '/' || req.url.path.isEmpty) {
          return http.Response(
            '''<div class="herald box">
  <div class="thumbnail lazyload" data-src="//cdn.animenewsnetwork.com/thumbnails/max500x500/cms/news.9/111.jpg"></div>
  <a href="/news/2026-11-26/new-gintama/.244001">New Gintama Movie Announced</a>
</div>''',
            200,
          );
        }
        return http.Response('', 404);
      });

      final newsService = NewsService(client: mockNewsClient);
      final safeNews = await newsService.fetchLatestNews(includeNsfw: false);
      expect(safeNews.length, equals(1));
      expect(safeNews.first.thumbnailUrl, equals('https://cdn.animenewsnetwork.com/thumbnails/max500x500/cms/news.9/111.jpg'));

      final nsfwNews = await newsService.fetchLatestNews(includeNsfw: true);
      expect(nsfwNews.length, equals(2));
    });

    testWidgets('MangaScreen "All" source merges & deduplicates Comix + MangaKatana', (tester) async {
      final mockComix = MockClient((req) async {
        return http.Response(
          jsonEncode({
            'status': 'ok',
            'result': {
              'items': [
                {
                  'id': 1,
                  'hid': 'cx1',
                  'title': 'Dandadan',
                  'type': 'manga',
                  'status': 'releasing',
                  'contentRating': 'suggestive',
                  'links': {'mal': '141999'},
                  'url': '/title/cx1-dandadan',
                },
                {
                  'id': 2,
                  'hid': 'cx2',
                  'title': 'Mature Ero Manga',
                  'type': 'manga',
                  'contentRating': 'erotica',
                  'url': '/title/cx2-mature',
                }
              ]
            }
          }),
          200,
        );
      });
      final mockMk = MockClient((req) async {
        return http.Response(
          '''<div id="book_list">
  <div class="item">
    <h3 class="title"><a href="https://mangakatana.com/manga/dandadan.25818">Dandadan</a></h3>
    <img src="https://mk/dandadan.jpg" />
    <div class="chapter"><a href="https://mangakatana.com/manga/dandadan.25818/c198">Chapter 198</a></div>
  </div>
  <div class="item">
    <h3 class="title"><a href="https://mangakatana.com/manga/kagurabachi.27050">Kagurabachi</a></h3>
    <img src="https://mk/kagura.jpg" />
    <div class="chapter"><a href="https://mangakatana.com/manga/kagurabachi.27050/c91">Chapter 91</a></div>
  </div>
</div>''',
          200,
        );
      });

      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final bookmarks = BookmarkProvider(storage);
      final settings = SettingsProvider(storage);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: bookmarks),
            ChangeNotifierProvider.value(value: settings),
          ],
          child: MaterialApp(
            home: MangaScreen(
              comixService: ComixService(client: mockComix),
              mangaKatanaService: MangaKatanaService(client: mockMk),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Default tab is All (both source chip + AiFilterDropdown display 'All'), NSFW is OFF
      expect(find.text('All'), findsAtLeastNWidgets(1));
      expect(find.text('All AI'), findsNothing);
      expect(find.text('Novels'), findsOneWidget);
      expect(find.text('Dandadan'), findsOneWidget);
      expect(find.text('Kagurabachi'), findsOneWidget);
      expect(find.text('Mature Ero Manga'), findsNothing);
    });

    testWidgets('AniZip readable title filter, Unreleased Season guard, RatingSourceDropdown & EPUB/Novels', (tester) async {
      // 1. AniZip must never surface raw Japanese kanji/kana when 'en' is null
      final azBundle = AniZipService.parseBundle({
        'mappings': {'mal_id': 60000},
        'episodes': {
          '1': {
            'title': {
              'ja': 'オスガキにも穴はあるんだよな…',
              'en': null,
            },
            'image': 'https://img/ep1.jpg',
            'runtime': 24,
          },
          '2': {
            'title': {
              'ja': '第二話',
              'en': 'The Elf Mage',
            },
            'image': 'https://img/ep2.jpg',
            'runtime': 24,
          },
        },
      });
      expect(azBundle.episodes[1]?.title, isNull);
      expect(azBundle.episodes[2]?.title, equals('The Elf Mage'));
      expect(azBundle.episodes[1]?.image, equals('https://img/ep1.jpg'));

      // 2. RatingSourceDropdown formatting + Kitsu parser
      expect(
        RatingSourceDropdown.formatBadgeText(ratingSource: 'all', alScore: 8.5, malScore: 8.6),
        equals('8.5·M8.6'),
      );
      expect(
        RatingSourceDropdown.formatBadgeText(ratingSource: 'anilist', alScore: 8.5, malScore: 8.6),
        equals('AL 8.5'),
      );
      expect(
        RatingSourceDropdown.formatBadgeText(ratingSource: 'mal', alScore: 8.5, malScore: 8.6),
        equals('MAL 8.6'),
      );
      expect(
        RatingSourceDropdown.formatBadgeText(ratingSource: 'kitsu', alScore: 8.5, malScore: 8.6, kitsuScore: 8.88),
        equals('KT 8.9'),
      );
      expect(
        MalScoreService.parseKitsuRating({
          'data': [
            {
              'attributes': {'averageRating': '88.88'}
            }
          ]
        }),
        closeTo(8.888, 0.001),
      );

      // 3. Popular Season excludes theatrical-window & NOT_YET_RELEASED titles
      final now = DateTime.now();
      final recentTheatricalDate = now.subtract(const Duration(days: 5));
      final mockSeasonClient = MockClient((req) async {
        return http.Response(
          jsonEncode({
            'data': {
              'Page': {
                'media': [
                  {
                    'id': 1,
                    'title': {'romaji': 'Apothecary S3', 'english': 'The Apothecary Diaries Season 3'},
                    'coverImage': {'large': 'https://img/a3.jpg'},
                    'format': 'TV',
                    'status': 'RELEASING',
                    'averageScore': 86,
                    'startDate': {'year': now.year - 1, 'month': 1, 'day': 10},
                    'genres': ['Drama'],
                    'isAdult': false,
                  },
                  {
                    'id': 2,
                    'title': {'romaji': 'Witch Movie', 'english': 'Witch on the Holy Night'},
                    'coverImage': {'large': 'https://img/witch.jpg'},
                    'format': 'MOVIE',
                    'status': 'FINISHED',
                    'averageScore': 78,
                    'startDate': {
                      'year': recentTheatricalDate.year,
                      'month': recentTheatricalDate.month,
                      'day': recentTheatricalDate.day,
                    },
                    'genres': ['Fantasy'],
                    'isAdult': false,
                  },
                  {
                    'id': 3,
                    'title': {'romaji': 'Future Show', 'english': 'Future Show'},
                    'coverImage': {'large': 'https://img/future.jpg'},
                    'format': 'TV',
                    'status': 'NOT_YET_RELEASED',
                    'genres': ['Action'],
                    'isAdult': false,
                  },
                ]
              }
            }
          }),
          200,
        );
      });
      final seasonService = AniListService(client: mockSeasonClient);
      final pop = await seasonService.getPopularThisSeason(perPage: 10);
      expect(pop.length, equals(1));
      expect(pop.first.id, equals(1));

      // 4. Minimal valid EPUB Archive parse verification
      final epubArch = Archive();
      void addStr(String name, String text) {
        final b = utf8.encode(text);
        epubArch.addFile(ArchiveFile(name, b.length, b));
      }
      addStr('META-INF/container.xml',
          '<?xml version="1.0"?><container><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>');
      addStr('OEBPS/content.opf',
          '<package><manifest><item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest><spine toc="ncx"><itemref idref="c1"/></spine></package>');
      addStr('OEBPS/toc.ncx',
          '<ncx><navMap><navPoint id="n1"><navLabel><text>Prologue: White Room</text></navLabel><content src="ch1.xhtml"/></navPoint></navMap></ncx>');
      addStr('OEBPS/ch1.xhtml',
          '<html><body><h1>Prologue</h1><p>First paragraph of the novel.</p><p>Second paragraph.</p></body></html>');
      final encodedEpub = Uint8List.fromList(ZipEncoder().encode(epubArch));
      final parsedEpub = EpubReaderService.parseEpubBytes(encodedEpub);
      expect(parsedEpub.length, equals(1));
      expect(parsedEpub.first.title, equals('Prologue: White Room'));
      expect(parsedEpub.first.paragraphs.length, greaterThanOrEqualTo(2));

      // 5. Novel service merges latest AnimeAnyway Y3V5 + Bunkobon cleanly & volume-grouped UI renders
      final mockNovelClient = MockClient((req) async {
        final host = req.url.host;
        final path = req.url.path;
        if (host.contains('animeanyway')) {
          return http.Response(
            '''<html><script id="__NEXT_DATA__" type="application/json">${jsonEncode({
              'props': {
                'pageProps': {
                  'vols': [
                    {
                      '_id': 'v5',
                      'seriesTitle': 'Classroom of the Elite',
                      'title': 'Year 3 Volume 5',
                      'volkeyword': 'y3v5',
                      'releaseDate': '2026-10-23',
                      'chapters': [
                        {'chkeyword': 'prologue', 'title': 'Prologue: Ichika'},
                        {'chkeyword': 'ch1', 'title': 'Chapter 1: Center'},
                      ]
                    }
                  ]
                }
              }
            })}</script></html>''',
            200,
          );
        }
        if (host.contains('bunkobon') && path.contains('/api/series')) {
          return http.Response(
            jsonEncode({
              'id': 4557,
              'mal_id': 89357,
              'books': [
                {'id': 50947, 'title': 'Classroom of the Elite: Year 3 Vol. 3', 'c_release_date': '20260525'}
              ]
            }),
            200,
          );
        }
        if (host.contains('bunkobon')) {
          return http.Response(
            jsonEncode({
              'items': [
                {'path': 'ut/classroom-of-the-elite', 'cat': 'ut', 'title': 'Classroom of the Elite', 'ranobedbId': 4557, 'date': '2026-05-25', 'genres': ['drama'], 'tags': []}
              ]
            }),
            200,
          );
        }
        if (host.contains('cyrisia') && path.contains('/api/titles')) {
          return http.Response(jsonEncode([]), 200);
        }
        return http.Response('', 404);
      });

      final novelSvc = UnifiedNovelService(client: mockNovelClient);
      final novelDetail = await novelSvc.getNovelDetail(const MangaSummary(
        id: 'aa_cote',
        title: 'Classroom of the Elite',
        url: 'https://animeanyway.com/volumes',
        coverImage: '',
        source: 'novel',
        type: 'novel',
      ));
      expect(novelDetail.volumes.length, greaterThanOrEqualTo(2));
      expect(novelDetail.volumes.first.title, equals('Year 3 Volume 5'));
      expect(novelDetail.volumes.first.chapters.length, equals(2));

      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final bookmarks = BookmarkProvider(storage);
      final settings = SettingsProvider(storage);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: bookmarks),
            ChangeNotifierProvider.value(value: settings),
          ],
          child: MaterialApp(
            home: MangaDetailScreen(
              summary: novelDetail.summary,
              novelService: novelSvc,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Volumes ('), findsOneWidget);
      expect(find.text('Year 3 Volume 5'), findsOneWidget);
      expect(find.text('Prologue: Ichika'), findsOneWidget);

      // 6. EpisodeThumbCard YouTube-style 16:9 widget check
      final dummyShow = Anime(
        id: 1,
        title: 'Frieren',
        englishTitle: 'Frieren',
        nativeTitle: '',
        coverImage: '',
        description: '',
        format: 'TV',
        status: 'FINISHED',
        duration: 24,
        averageScore: 91,
        genres: [],
        studios: [],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 240,
              child: EpisodeThumbCard(
                item: AiringEpisodeItem(
                  id: 1,
                  episode: 8,
                  airingAt: now.millisecondsSinceEpoch ~/ 1000 - 3600,
                  anime: dummyShow,
                ),
                isNew: true,
                onTap: () {},
              ),
            ),
          ),
        ),
      );
      expect(find.text('EP 8'), findsOneWidget);
      expect(find.text('NEW'), findsOneWidget);
      expect(find.textContaining('24m'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'Unreleased theatrical exclusion, MangaBall + Comix soft-fail, Following covers, Live Action, AniSearch & strict NSFW gating',
      (WidgetTester tester) async {
        // 1. Theatrical movie published today MUST be excluded from Latest Released feed
        final today = DateTime.now();
        final mockAniListClient = MockClient((req) async {
          return http.Response(
            jsonEncode({
              'data': {
                'Page': {
                  'airingSchedules': [
                    {
                      'id': 1,
                      'episode': 1,
                      'airingAt': today.millisecondsSinceEpoch ~/ 1000 - 3600,
                      'media': {
                        'id': 701,
                        'title': {'romaji': 'Takopii Movie', 'english': 'Takopii Movie'},
                        'format': 'MOVIE',
                        'status': 'FINISHED',
                        'startDate': {'year': today.year, 'month': today.month, 'day': today.day},
                        'coverImage': {'large': ''},
                        'genres': ['Drama'],
                        'studios': {'nodes': []},
                        'relations': {'edges': []},
                      }
                    },
                    {
                      'id': 2,
                      'episode': 5,
                      'airingAt': today.millisecondsSinceEpoch ~/ 1000 - 1800,
                      'media': {
                        'id': 702,
                        'title': {'romaji': 'Weekly TV Anime', 'english': 'Weekly TV Anime'},
                        'format': 'TV',
                        'status': 'RELEASING',
                        'coverImage': {'large': ''},
                        'genres': ['Action'],
                        'studios': {'nodes': []},
                        'relations': {'edges': []},
                      }
                    }
                  ]
                }
              }
            }),
            200,
          );
        });
        final alSvc = AniListService(client: mockAniListClient);
        final recentEps = await alSvc.getRecentlyReleasedEpisodes(fetchMultiplePages: false);
        expect(recentEps.map((e) => e.anime.id), equals([702]));

        // 2. MangaBall JSON parsing, adult gating, cdn_1 filtering & chapter page sorting
        final mbItems = MangaBallService.parseTitleJsonList([
          {
            'id': 'mb_10',
            'name': 'Solo Leveling',
            'slug': 'solo-leveling',
            'originalLanguage': 'ko',
            'image': {'file': 'https://s4.anilist.co/sl.webp'},
            'is18plus': false,
            'ratings': {'rating_average': 9.1},
            'recent_chapters': [
              {'number': 200}
            ],
          },
          {
            'id': 'mb_blocked',
            'name': 'Dandadan',
            'slug': 'dandadan',
            'originalLanguage': 'ja',
            'image': {'cdn_mangadex': 'https://uploads.mangadex.org/covers/dandadan.jpg'},
            'is18plus': false,
          },
          {
            'id': 'mb_stale_mu',
            'name': 'Sensen Senki',
            'slug': 'sensen-senki',
            'originalLanguage': 'ja',
            'image': {'file': 'https://cdn.mangaupdates.com/image/i528899.jpg'},
            'is18plus': false,
          },
          {
            'id': 'mb_11',
            'name': 'Mature Work',
            'slug': 'mature-work',
            'originalLanguage': 'ja',
            'is18plus': true,
          }
        ], includeNsfw: false);
        expect(mbItems.length, equals(3));
        expect(mbItems.first.type, equals('manhwa'));
        expect(mbItems.first.coverImage, equals('https://s4.anilist.co/sl.webp'));
        expect(mbItems[1].coverImage, isEmpty); // blocked uploads.mangadex.org skipped
        expect(mbItems[2].coverImage, isEmpty); // stale cdn.mangaupdates.com inside raw JSON skipped
        final mbDetail = MangaBallService.parseDetailJson(
          mbItems.first,
          titleJson: {
            'description': '<p>Rise of the Shadow Monarch</p>',
            'authors': [
              {'name': 'Chugong'}
            ],
            'tags': [
              {'name': 'Action'}
            ],
          },
          chapterListJson: [
            {'id': 'c1', 'lang': 'en', 'number': 10, 'storage': 'cdn_1', 'name': 'CF Blocked'},
            {'id': 'c2', 'lang': 'en', 'number': 10, 'storage': 'cdn_2', 'name': 'Readable 10'},
            {'id': 'c3', 'lang': 'en', 'number': 11, 'storage': 'cdn_2', 'name': ''},
          ],
        );
        expect(mbDetail.chapters.length, equals(2));
        expect(mbDetail.chapters.first.chapterNumber, equals(11.0));
        expect(mbDetail.chapters.last.url, contains('chapter-detail/c2'));
        final mbPages = MangaBallService.parseChapterPagesHtml(
          '"https://chikorita.red-and-blue.net/storage/mb_10/0/10/bato/en/ch-002.webp",'
          '"https://chikorita.red-and-blue.net/storage/mb_10/0/10/bato/en/ch-001.webp",'
          '"https://mangaball.net/storage/groups/icons/default.png",'
          '"https://bulbasaur.poke-black-and-white.net/storage/mb_10/ignored.webp"',
        );
        expect(mbPages.length, equals(2));
        expect(mbPages.first.url, endsWith('ch-001.webp'));
        expect(mbPages.last.url, endsWith('ch-002.webp'));

        // Batch cover enrichment populates blocked-CDN covers via AniList
        final enrichMockClient = MockClient((req) async {
          if (req.url.host == 'mangaball.net') {
            return http.Response(
              jsonEncode({
                'data': [
                  {
                    'id': 'mb_enrich_1',
                    'name': 'Kaguya-sama: Love is War',
                    'slug': 'kaguya',
                    'image': {'cdn_mangadex': 'https://uploads.mangadex.org/covers/k.jpg'},
                  }
                ]
              }),
              200,
            );
          }
          if (req.url.host == 'graphql.anilist.co') {
            return http.Response(
              jsonEncode({
                'data': {
                  'm0': {
                    'title': {'romaji': 'Kaguya-sama wa Kokurasetai', 'english': 'Kaguya-sama: Love is War'},
                    'coverImage': {'large': 'https://s4.anilist.co/kaguya.jpg'},
                  }
                }
              }),
              200,
            );
          }
          return http.Response('', 404);
        });
        final enrichedMb = await MangaBallService(client: enrichMockClient).browse();
        expect(enrichedMb.first.coverImage, equals('https://s4.anilist.co/kaguya.jpg'));

        // 3. MangaScreen soft-fail when Comix returns HTTP 403 + strict NSFW chip gating
        final comix403Client = MockClient((_) async => http.Response('{"message":"Missing token."}', 403));
        final mbMockClient = MockClient((req) async {
          return http.Response(
            jsonEncode({
              'data': [
                {
                  'id': '33407',
                  'name': 'MangaBall Fallback Series',
                  'slug': 'mangaball-fallback-series',
                  'originalLanguage': 'ja',
                  'is18plus': false,
                }
              ]
            }),
            200,
          );
        });
        final mkMockClient = MockClient((_) async => http.Response('', 200));

        SharedPreferences.setMockInitialValues({});
        final storage = await StorageService.init();
        final bookmarks = BookmarkProvider(storage);
        final settings = SettingsProvider(storage);
        await bookmarks.importMangaBookmarks([
          const MangaSummary(
            id: 'mk_1',
            title: 'Followed Blank Cover',
            url: 'https://mangakatana.com/manga/test.1',
            coverImage: '',
            source: 'mangakatana',
          ),
        ]);
        await bookmarks.updateMangaBookmarkCovers({'mangakatana:mk_1': 'https://cdn.example/cover.jpg'});
        expect(bookmarks.mangaBookmarks.first.coverImage, equals('https://cdn.example/cover.jpg'));

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: bookmarks),
              ChangeNotifierProvider.value(value: settings),
            ],
            child: MaterialApp(
              home: MangaScreen(
                comixService: ComixService(client: comix403Client),
                mangaBallService: MangaBallService(client: mbMockClient),
                mangaKatanaService: MangaKatanaService(client: mkMockClient),
                aniListService: alSvc,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('MangaBall Fallback Series'), findsOneWidget);
        expect(find.textContaining('Failed to load manga'), findsNothing);
        expect(find.text('18+ E-Hentai'), findsNothing);

        await settings.toggleShowNsfw(true);
        await tester.pumpAndSettle();
        expect(find.text('18+ E-Hentai'), findsOneWidget);

        // 4. OneTouchTV AES-256-CBC roundtrip + AsiaFlix ng-state + AniSearch HTML
        const otvKeyStr = 'im72charPasswordofdInitVectorStm';
        final encrypter = enc.Encrypter(
          enc.AES(enc.Key.fromUtf8(otvKeyStr), mode: enc.AESMode.cbc),
        );
        final sampleOtvJson = jsonEncode({
          'success': true,
          'result': [
            {
              'id': 'drama-1',
              'title': 'Signal (2026)',
              'image': '',
              'country': 'korean',
              'year': '2026',
            }
          ]
        });
        final encrypted = encrypter.encrypt(sampleOtvJson, iv: enc.IV.fromUtf8(otvKeyStr.substring(0, 16))).base64;
        final wirePayload = encrypted.replaceAll('+', '@').replaceAll('/', '-_.');
        final decryptedOtv = LiveActionService.decryptOtvPayload(wirePayload);
        expect(jsonDecode(decryptedOtv)['result'][0]['title'], equals('Signal (2026)'));

        final afHtml = '<script id="ng-state" type="application/json">${jsonEncode({
          "1": {
            "u": "https://api.asiaflix.net/v1/home",
            "b": [
              {
                "type": "trending",
                "data": [
                  {"slug": "ashes-to-crown", "name": "Ashes to Crown", "image": ""}
                ]
              }
            ]
          }
        })}</script>';
        final afParsed = LiveActionService.parseAsiaFlixListHtml(afHtml);
        expect(afParsed.length, equals(1));
        expect(afParsed.first.title, equals('Ashes to Crown'));

        final asMovies = AniSearchService.parseMovieCards(
          '<ul class="covers fullsizeA"><li><a href="movie/38731,one-piece-live"><img src="https://cdn.anisearch.com/1.webp"><span class="date">2026</span><span class="title">One Piece Live</span></a><div class="rating"><div title="4.1 Good"></div></div></li></ul>',
        );
        expect(asMovies.length, equals(1));
        expect(asMovies.first.rating, equals(8.2));

        // 5. Strict NSFW gating on NsfwSourcesService + LiveActionScreen
        final mockNsfw = NsfwSourcesService(client: MockClient((_) async => http.Response('', 200)));
        expect(await mockNsfw.browseEHentai(includeNsfw: false), isEmpty);
        expect(await mockNsfw.browseNsfwVideos(includeNsfw: false), isEmpty);

        final htvParsed = NsfwSourcesService.parseHentaiTvHtml(
          r'{\"id\":\"id1\",\"slug\":\"show-episode-1\",\"title\":\"Sample Show\"}',
        );
        expect(htvParsed.first.pageUrl, equals('https://hentai.tv/hentai/show-episode-1'));

        await settings.toggleShowNsfw(false);
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: settings),
              ChangeNotifierProvider.value(
                value: PlayerProvider(HiAnimeScraper()),
              ),
            ],
            child: MaterialApp(
              home: LiveActionScreen(
                liveActionService: LiveActionService(
                  client: MockClient((_) async => http.Response(wirePayload, 200)),
                ),
                nsfwService: mockNsfw,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Signal (2026)'), findsOneWidget);
        expect(find.text('18+ AmateurSubs'), findsNothing);

        await settings.toggleShowNsfw(true);
        await tester.pumpAndSettle();
        expect(find.text('18+ AmateurSubs'), findsOneWidget);

        // 6. Google OAuth credentials JSON discovery + normal Sign in with Google button
        final creds = GoogleOAuthConfigHelper.parseCredentialsJson(
          jsonEncode({
            'installed': {
              'client_id': '12345.apps.googleusercontent.com',
              'client_secret': 'sec123',
            }
          }),
        );
        expect(creds?.clientId, equals('12345.apps.googleusercontent.com'));
        expect(creds?.clientSecret, equals('sec123'));

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: settings),
              ChangeNotifierProvider.value(value: bookmarks),
            ],
            child: const MaterialApp(home: SettingsScreen()),
          ),
        );
        await tester.pumpAndSettle();
        await tester.drag(find.byType(ListView), const Offset(0, -600));
        await tester.pumpAndSettle();
        expect(find.text('Sign in with Google'), findsOneWidget);

        // 7. AI-generated works detection + filter modes + Mixdrop unpacker + nHentai v2 + Hitomi chunked decode
        expect(
          AiFilterHelper.isAiGenerated(title: '[Artist] A New Flames [AI Generated]'),
          isTrue,
        );
        expect(
          AiFilterHelper.isAiGenerated(title: 'The Apothecary Diaries Season 3'),
          isFalse,
        );
        expect(
          AiFilterHelper.isAiGenerated(title: 'Fairytale of Rain', genres: const ['Fantasy']),
          isFalse,
        );
        settings.setAiFilter(AiFilterHelper.noAi);
        expect(settings.aiFilter, equals('no_ai'));

        // nHentai API v2 list + detail parsing
        final nhList = NsfwSourcesService.parseNHentaiListJson({
          'result': [
            {
              'id': 700417,
              'english_title': 'Test Doujin [AI Generated]',
              'thumbnail': 'galleries/4358783/thumb.webp',
              'num_pages': 12,
            },
          ],
        });
        expect(nhList.length, equals(1));
        expect(nhList.first.source, equals('nhentai'));
        expect(nhList.first.coverImage, equals('https://t3.nhentai.net/galleries/4358783/thumb.webp'));
        final nhDet = NsfwSourcesService.parseNHentaiDetailJson(nhList.first, {
          'title': {'english': 'Test Doujin [AI Generated]'},
          'thumbnail': {'path': 'galleries/4358783/thumb.webp'},
          'tags': [
            {'type': 'artist', 'name': 'TestArtist'},
            {'type': 'tag', 'name': 'ai generated'},
          ],
          'pages': [
            {'number': 1, 'path': 'galleries/4358783/1.webp'},
          ],
        });
        expect(nhDet.authors, equals('TestArtist'));
        expect(nhDet.chapters.first.url, contains('https://i3.nhentai.net/galleries/4358783/1.webp'));

        // Hitomi chunked Transfer-Encoding JSON decode
        const hitomiPayload = 'var galleryinfo = {"id":3800,"title":"Hitomi Dechunk Test","files":[{"hash":"abc123def"}]};';
        final hexLen = hitomiPayload.length.toRadixString(16);
        final rawChunkedHttp =
            'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n$hexLen\r\n$hitomiPayload\r\n0\r\n\r\n';
        final parsedHitomi = NsfwSourcesService.parseHitomiGalleryHttpBytes(rawChunkedHttp.codeUnits);
        expect(parsedHitomi?['title'], equals('Hitomi Dechunk Test'));

        // Mixdrop p-a-c-k-e-d unpacker + resolveEpisodeStream AsiaFlix fallback
        const packedHtml =
            '''<script>eval(function(p,a,c,k,e,d){e=function(c){return c};if(!''.replace(/^/,String)){while(c--){d[c]=k[c]||c}k=[function(e){return d[e]}];e=function(){return'\\\\w+'};c=1};while(c--){if(k[c]){p=p.replace(new RegExp('\\\\b'+e(c)+'\\\\b','g'),k[c])}}return p}('1.3="//2.4/5/v.6?s=abc";',7,7,'|MDCore|s3|wurl|mxcontent|files|mp4'.split('|'),0,{}))</script>''';
        final unpacked = LiveActionService.unpackPackedJs(packedHtml);
        expect(unpacked, contains('MDCore.wurl="//s3.mxcontent/files/v.mp4?s=abc"'));

        // Verify Comix.to & AniSearch chips are removed from MangaScreen, while 18+ All & 18+ nHentai render
        settings.setAiFilter(AiFilterHelper.all);
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: settings),
              ChangeNotifierProvider.value(value: bookmarks),
            ],
            child: MaterialApp(
              home: MangaScreen(
                mangaBallService: MangaBallService(
                  client: MockClient((_) async => http.Response('{"data":[]}', 200)),
                ),
                mangaKatanaService: MangaKatanaService(
                  client: MockClient((_) async => http.Response('<html></html>', 200)),
                ),
                nsfwService: mockNsfw,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Comix.to'), findsNothing);
        expect(find.text('AniSearch'), findsNothing);
        expect(find.text('18+ All'), findsOneWidget);
        expect(find.text('18+ nHentai'), findsOneWidget);

        // Verify Hentai.tv /api/search JSON parser (`Overflow Season`) + double-escaped News XML `&#039;` + Cinecat TMDB JSON
        final htvJson = NsfwSourcesService.parseHentaiTvSearchJson({
          'videos': [
            {
              'id': 'cmp1',
              'slug': 'overflow-season-episode-1',
              'title': 'Overflow Season',
              'ep': 1,
              'cover': '/uploads/media/2023/09/poster_8406.jpg',
              'duration': '12:20',
            }
          ]
        });
        expect(htvJson.length, equals(1));
        expect(htvJson.first.title, equals('Overflow Season (Ep 1)'));
        expect(htvJson.first.thumbnailUrl, equals('https://hentai.tv/uploads/media/2023/09/poster_8406.jpg'));

        final rssParsed = NewsService.parseRssXml(
          '<rss><channel><item><title>&amp;#039;Kaze wo Tsugumono&amp;#039;</title><link>https://myanimelist.net/news/1</link><description>Premieres &amp;#039;Soon&amp;#039;</description></item></channel></rss>',
        );
        expect(rssParsed.first.title, equals("'Kaze wo Tsugumono'"));
        expect(rssParsed.first.summary, equals("Premieres 'Soon'"));

        final ccParsed = LiveActionService.parseCinecatTmdbJson({
          'results': [
            {
              'id': 1034660,
              'media_type': 'movie',
              'title': 'Black Night Parade',
              'release_date': '2022-12-23',
              'vote_average': 7.1,
              'poster_path': '/poster.jpg',
              'original_language': 'ja',
            }
          ]
        });
        expect(ccParsed.length, equals(1));
        expect(ccParsed.first.source, equals('beta_cno'));
        expect(ccParsed.first.rating, equals(7.1));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'All AI renamed to All, MangaBall API author + clickable badge -> AuthorWorksScreen, OpenSubtitles v3 multi-lang + offset, & customSyncDir',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = await StorageService.init();
        final settings = SettingsProvider(storage);
        final bookmarks = BookmarkProvider(storage);

        // 1. UserProfile customSyncDir roundtrip + discoverSyncedFolders
        final p1 = UserProfile(username: 'Tester', customSyncDir: 'C:/OneDrive/AniTube Sync');
        final p2 = UserProfile.fromJson(p1.toJson());
        expect(p2.customSyncDir, equals('C:/OneDrive/AniTube Sync'));
        expect(GoogleSyncService.discoverSyncedFolders(), isA<List<String>>());

        // 2. AiFilterDropdown shows 'All' instead of 'All AI'
        expect(AiFilterDropdown.modes.first.shortLabel, equals('All'));
        await tester.pumpWidget(
          ChangeNotifierProvider.value(
            value: settings,
            child: const MaterialApp(
              home: Scaffold(
                body: AiFilterDropdown(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('All AI'), findsNothing);
        expect(find.text('All'), findsOneWidget);

        // 3. MangaBall API author + readable chapter extraction + clickable author chip on MangaDetailScreen
        final mbTitleJson = {
          'id': '5336',
          'name': 'How to Eat Life',
          'description': 'Ongoing action fantasy',
          'authors': [
            {'name': 'Eve'}
          ],
          'tags': [
            {'name': 'Fantasy'}
          ],
        };
        final mbChaptersJson = [
          {'id': 'ch191', 'lang': 'en', 'number': 19.1, 'storage': 'cdn_2', 'name': 'Chapter 19.1'},
        ];
        final parsedSummary = MangaSummary(
          id: '5336',
          title: 'How to Eat Life',
          coverImage: '',
          url: 'https://mangaball.net/title-detail/5336',
          source: 'mangaball',
        );
        final parsedDetail = MangaBallService.parseDetailJson(
          parsedSummary,
          titleJson: mbTitleJson,
          chapterListJson: mbChaptersJson,
        );
        expect(parsedDetail.authors, equals('Eve'));
        expect(parsedDetail.chapters, isNotEmpty);
        expect(parsedDetail.chapters.first.chapterNumber, closeTo(19.1, 0.01));

        final mockMb = MangaBallService(
          client: MockClient((req) async {
            if (req.url.path.contains('/chapter-listing-by-title-id')) {
              return http.Response(jsonEncode({'data': mbChaptersJson}), 200);
            }
            return http.Response(jsonEncode({'data': mbTitleJson}), 200);
          }),
        );
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: settings),
              ChangeNotifierProvider.value(value: bookmarks),
            ],
            child: MaterialApp(
              home: MangaDetailScreen(
                summary: parsedDetail.summary,
                mangaBallService: mockMb,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Eve'), findsOneWidget);
        await tester.tap(find.text('Eve'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byType(AuthorWorksScreen), findsOneWidget);

        // 4. SubtitleService OpenSubtitles v3 parser + \N/ASS tag cleanup + PlayerProvider provider/offset switching
        const osJson = '{"subtitles":[{"url":"https://subs5.strem.io/en/1.srt","lang":"eng"},{"url":"https://subs5.strem.io/ar/1.srt","lang":"ara"},{"url":"https://subs5.strem.io/hi/1.srt","lang":"hin"}]}';
        final tracks = SubtitleService.parseOpenSubtitlesJson(osJson);
        expect(tracks.length, equals(3));
        expect(tracks.map((t) => t.label), containsAll(['English', 'Arabic', 'Hindi']));
        expect(tracks.every((t) => t.provider == 'opensubtitles'), isTrue);

        final mockSubClient = MockClient((req) async {
          final u = req.url.toString();
          if (u.contains('v3-cinemeta.strem.io')) {
            return http.Response('{"metas":[{"imdb_id":"tt11737520"}]}', 200);
          }
          if (u.contains('opensubtitles-v3.strem.io')) {
            return http.Response(osJson, 200);
          }
          if (u.contains('subs5.strem.io')) {
            return http.Response('1\n00:00:05,000 --> 00:00:08,000\n{\\an8}Set sail!\\NLuffy!', 200);
          }
          return http.Response('', 404);
        });
        final subSvc = SubtitleService(client: mockSubClient);
        final fetched = await subSvc.fetchOpenSubtitles(title: 'One Piece', season: 1, episode: 1);
        expect(fetched.length, equals(3));

        final cues = await subSvc.loadSubtitles('https://subs5.strem.io/en/1.srt');
        expect(cues.single.text, equals('Set sail!\nLuffy!'));

        final player = PlayerProvider(HiAnimeScraper(), subtitleService: subSvc);
        await player.selectSubtitleTrack(fetched.first);
        player.updatePosition(const Duration(seconds: 6));
        expect(player.currentSubtitleText, equals('Set sail!\nLuffy!'));

        // +1500ms offset shifts 4.0s query -> 5.5s inside cue
        player.setSubtitleOffsetMs(1500);
        player.updatePosition(const Duration(seconds: 4));
        expect(player.currentSubtitleText, equals('Set sail!\nLuffy!'));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Malformed VTT semicolon Content-Type + GZIP/YIFY parsers, LiveAction switchServer, Separated Settings providers, Appwrite & AniList/MAL sync',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = await StorageService.init();
        final settings = SettingsProvider(storage);
        final bookmarks = BookmarkProvider(storage);
        final history = HistoryProvider(storage);

        // 1. Malformed `Content-Type: text/vtt; charset=utf-8;` (OneTouchTV/Loklok bug) + GZIP `.gz` SRT decode
        const rawVtt = '\uFEFFWEBVTT\n\n1\n00:00:01.000 --> 00:00:04.000\nAhoy!\n';
        final gzBytes = GZipEncoder().encode(utf8.encode('1\n00:00:02,000 --> 00:00:05,000\nRest SRT!'));
        final mockSub = SubtitleService(
          client: MockClient((req) async {
            final u = req.url.toString();
            if (u.endsWith('.vtt')) {
              return http.Response.bytes(
                utf8.encode(rawVtt),
                200,
                headers: {'content-type': 'text/vtt; charset=utf-8;'},
              );
            }
            if (u.endsWith('.gz')) {
              return http.Response.bytes(gzBytes, 200);
            }
            return http.Response('', 404);
          }),
        );
        final vttCues = await mockSub.loadSubtitles('https://aapanel.devcorp.me/sub.vtt');
        expect(vttCues.length, equals(1));
        expect(vttCues.first.text, equals('Ahoy!'));

        final gzCues = await mockSub.loadSubtitles('https://dl.opensubtitles.org/file/1.srt.gz');
        expect(gzCues.length, equals(1));
        expect(gzCues.first.text, equals('Rest SRT!'));

        // 2. OpenSubtitles Archive REST + YIFY HTML parsers
        final osRest = SubtitleService.parseOpenSubtitlesRestJson(jsonEncode([
          {
            'SubLanguageID': 'eng',
            'SubDownloadLink': 'https://dl.opensubtitles.org/en/1.gz',
          },
          {
            'SubLanguageID': 'ara',
            'SubDownloadLink': 'https://dl.opensubtitles.org/ar/1.gz',
          },
        ]));
        expect(osRest.length, equals(2));
        expect(osRest.every((t) => t.provider == 'opensubtitles_rest'), isTrue);

        final ytsTracks = SubtitleService.parseYtsSubsHtml(
          '<a href="/subtitles/fight-club-1999-english-yify-118445">English</a>',
        );
        expect(ytsTracks.length, equals(1));
        expect(ytsTracks.first.provider, equals('yify'));

        // 3. PlayerProvider switchServer on cached LiveAction sources does NOT fall back to HiAnime
        final mockLaClient = MockClient((req) async {
          final u = req.url.toString();
          if (u.contains('web/vod/10/episode/1')) {
            return http.Response(
              jsonEncode({
                'result': {
                  'sources': [
                    {'name': 'loklok', 'quality': 'auto', 'url': 'https://cdn.test/otv.m3u8'},
                    {'name': 'backup', 'quality': '720p', 'url': 'https://cdn.test/backup.mp4'},
                  ],
                  'track': [
                    {'file': 'https://aapanel.devcorp.me/sub.vtt', 'label': 'captions', 'srclang': 'eng'},
                  ],
                },
              }),
              200,
            );
          }
          return http.Response('', 404);
        });
        final liveSvc = LiveActionService(client: mockLaClient);
        const laItem = LiveActionItem(
          id: '10',
          title: 'One Piece',
          posterUrl: '',
          source: 'onetouchtv',
          year: '2023',
        );
        final laEp = LiveActionEpisode(id: '1', number: 1, title: 'Episode 1');
        final laPlayer = PlayerProvider(
          HiAnimeScraper(),
          liveActionService: liveSvc,
          subtitleService: mockSub,
        );
        laPlayer.loadExternalCatalog(
          anime: LiveActionService.toPlayableAnime(laItem, const LiveActionDetail(item: laItem)),
          episodes: [Episode(id: '1', number: 1, title: 'Episode 1')],
          liveActionItem: laItem,
          liveActionEpisodes: [laEp],
        );
        HlsProxyService.instance.debugFixedPort = 60381;
        addTearDown(() => HlsProxyService.instance.debugFixedPort = null);
        await laPlayer.selectEpisode(laPlayer.episodes.first);
        expect(laPlayer.servers.length, equals(2));
        expect(laPlayer.activeVideoUrl, startsWith('http://127.0.0.1:60381/playlist.m3u8'));
        final proxiedUri = Uri.parse(laPlayer.activeVideoUrl!);
        expect(
          utf8.decode(base64Url.decode(proxiedUri.queryParameters['u']!)),
          equals('https://cdn.test/otv.m3u8'),
        );

        await laPlayer.switchServer(laPlayer.servers[1]);
        expect(laPlayer.activeVideoUrl, equals('https://cdn.test/backup.mp4'));

        // 4. SettingsProvider Appwrite Cloud session, AniList/MAL tracker sync & separated providers UI
        expect(AppwriteConfig.endpoint, isNotEmpty);
        await settings.saveAppwriteConfig(projectId: 'proj_demo_123');
        expect(settings.appwriteProjectId, equals('proj_demo_123'));
        await settings.handleAppwriteSession('user@gmail.com', 'Gintoki');
        expect(settings.isGoogleSignedIn, isTrue);
        expect(settings.googleEmail, equals('user@gmail.com'));
        await settings.signOutGoogle();
        expect(settings.isGoogleSignedIn, isFalse);

        // TrackerSyncService PKCE verifier & two-way AniList mock sync
        final pkce = TrackerSyncService.generatePkceVerifier();
        expect(pkce.length, greaterThanOrEqualTo(43));
        final mockTrackerClient = MockClient((req) async {
          final body = req.body;
          if (body.contains('MediaListCollection')) {
            return http.Response(
              jsonEncode({
                'data': {
                  'MediaListCollection': {
                    'lists': [
                      {
                        'name': 'Watching',
                        'entries': [
                          {
                            'status': 'CURRENT',
                            'media': {
                              'id': 154587,
                              'idMal': 52991,
                              'title': {'romaji': 'Sousou no Frieren', 'english': "Frieren: Beyond Journey's End", 'native': ''},
                              'format': 'TV',
                              'status': 'FINISHED',
                              'episodes': 28,
                              'averageScore': 91,
                              'coverImage': {'large': ''},
                              'genres': ['Adventure'],
                              'studios': {'nodes': []},
                            },
                          },
                        ],
                      },
                    ],
                  },
                },
              }),
              200,
            );
          }
          return http.Response('{"data":{"Viewer":{"name":"Gintoki"}}}', 200);
        });
        final trackerSvc = TrackerSyncService(client: mockTrackerClient);
        final importedCount = await settings.connectAniList(
          username: 'Gintoki',
          trackerService: trackerSvc,
        );
        expect(importedCount, equals(1));
        expect(settings.isAniListConnected, isTrue);
        expect(settings.anilistUsername, equals('Gintoki'));
        await settings.signOutAniList();
        expect(settings.isAniListConnected, isFalse);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: settings),
              ChangeNotifierProvider.value(value: bookmarks),
              ChangeNotifierProvider.value(value: history),
              ChangeNotifierProvider(create: (_) => AnimeProvider(AniListService())),
            ],
            child: const MaterialApp(home: SettingsScreen()),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Service Providers (Separated by Section)'), findsOneWidget);
        expect(find.text('Anime Streaming Server'), findsOneWidget);
        expect(find.text('Live Action Source'), findsOneWidget);
        expect(find.text('Subtitle Provider'), findsOneWidget);
        expect(find.text('Manga & Novels Source'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('Custom OAuth (Advanced)'),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Custom OAuth (Advanced)'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'WatchHistoryItem mediaSlug resume avoids HiAnime, Cinecat filters Doomsday/theatrical, & strict title match blocks wrong shows',
      (tester) async {
        // 1. WatchHistoryItem preserves mediaSlug & mediaFormat across JSON roundtrip
        final h1 = WatchHistoryItem(
          animeId: -123456,
          animeTitle: 'One Piece (2023)',
          animeCover: 'https://cover.jpg',
          episodeNumber: 3,
          episodeId: 'la::onetouchtv::one-piece::3',
          totalEpisodes: 8,
          positionMs: 120000,
          durationMs: 3600000,
          mediaSlug: 'live_action::onetouchtv::one-piece',
          mediaFormat: 'LIVE ACTION',
          updatedAt: DateTime(2026, 11, 27),
        );
        final h2 = WatchHistoryItem.fromJson(h1.toJson());
        expect(h2.mediaSlug, equals('live_action::onetouchtv::one-piece'));
        expect(h2.mediaFormat, equals('LIVE ACTION'));

        // 2. Cinecat excludes unreleased `Avengers: Doomsday` (future date) & 2-day theatrical movies from active feeds
        final ccParsed = LiveActionService.parseCinecatTmdbJson({
          'results': [
            {
              'id': 1003596,
              'media_type': 'movie',
              'title': 'Avengers: Doomsday',
              'release_date': '2026-12-16',
              'vote_average': 0.0,
            },
            {
              'id': 1538497,
              'media_type': 'movie',
              'title': 'Hexed',
              'release_date': '2026-11-25',
              'vote_average': 5.7,
            },
            {
              'id': 137113,
              'media_type': 'tv',
              'name': 'One Piece (2023)',
              'first_air_date': '2023-08-31',
              'vote_average': 8.2,
            },
          ],
        }, excludeUnreleased: true);
        expect(ccParsed.length, equals(1));
        expect(ccParsed.first.title, equals('One Piece (2023)'));

        final ccWithUpcoming = LiveActionService.parseCinecatTmdbJson({
          'results': [
            {
              'id': 1003596,
              'media_type': 'movie',
              'title': 'Avengers: Doomsday',
              'release_date': '2026-12-16',
              'vote_average': 0.0,
            },
          ],
        }, excludeUnreleased: false);
        expect(LiveActionService.isUnreleasedOrTheatrical(ccWithUpcoming.first), isTrue);

        // 3. Strict title matching rejects false cross-matches like You Can See Everything -> I Can See Your Voice
        expect(LiveActionService.titlesStrictlyMatch('You Can See Everything', 'I Can See Your Voice'), isFalse);
        expect(LiveActionService.titlesStrictlyMatch('The Odyssey', 'Hong Kong Space Capsule'), isFalse);
        expect(LiveActionService.titlesStrictlyMatch('One Piece (2023)', 'One Piece'), isTrue);

        // 4. Resuming LiveAction history item via MediaNavigationHelper loads 8-ep LiveAction catalog, NOT 1180-ep HiAnime
        SharedPreferences.setMockInitialValues({});
        final storage = await StorageService.init();
        final mockLaClient = MockClient((req) async {
          final u = req.url.toString();
          if (u.contains('web/vod/one-piece/detail')) {
            return http.Response(
              jsonEncode({
                'result': {
                  'description': 'Live action adaptation.',
                  'episodes': List.generate(8, (i) => {'id': '${i + 1}', 'episode': i + 1, 'title': 'Ep ${i + 1}'}),
                },
              }),
              200,
            );
          }
          if (u.contains('web/vod/one-piece/episode/')) {
            return http.Response(
              jsonEncode({
                'result': {
                  'sources': [{'name': 'loklok', 'quality': 'auto', 'url': 'https://cdn.test/op3.m3u8'}],
                },
              }),
              200,
            );
          }
          return http.Response('', 404);
        });

        final playerProv = PlayerProvider(HiAnimeScraper(), liveActionService: LiveActionService(client: mockLaClient));
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider(create: (_) => SettingsProvider(storage)),
              ChangeNotifierProvider(create: (_) => BookmarkProvider(storage)),
              ChangeNotifierProvider(create: (_) => HistoryProvider(storage)),
              ChangeNotifierProvider(create: (_) => AnimeProvider(AniListService())),
              ChangeNotifierProvider.value(value: playerProv),
              ChangeNotifierProvider(create: (_) => DownloadProvider(storage, DownloadService())),
            ],
            child: MaterialApp(
              home: Builder(
                builder: (ctx) => ElevatedButton(
                  onPressed: () => MediaNavigationHelper.openFromHistory(
                    ctx,
                    h1,
                    liveActionService: LiveActionService(client: mockLaClient),
                  ),
                  child: const Text('Resume'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Resume'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(playerProv.episodes.length, equals(8));
        expect(playerProv.currentEpisode?.number, equals(3));
        expect(playerProv.servers.first.serverName, contains('ONETOUCHTV'));
        expect(tester.takeException(), isNull);
      },
    );

    test('AppwriteSyncService pure-Dart REST token exchange, merge & signOut', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = StorageService(prefs);

      String? storedDocJson;
      bool deletedSession = false;

      final mockClient = MockClient((req) async {
        expect(req.headers['X-Appwrite-Project'], equals('test_proj_123'));
        if (req.method == 'POST' && req.url.path.endsWith('/account/sessions/token')) {
          final body = jsonDecode(req.body) as Map;
          expect(body['userId'], equals('user_42'));
          expect(body['secret'], equals('sec_abc'));
          return http.Response(
            jsonEncode({'\$id': 'sess_1', 'userId': 'user_42'}),
            201,
            headers: {
              'x-fallback-cookies': jsonEncode({'a_session_test_proj_123': 'cookie_xyz'}),
            },
          );
        }
        if (req.method == 'GET' && req.url.path.endsWith('/account')) {
          expect(req.headers['Cookie'], equals('a_session_test_proj_123=cookie_xyz'));
          return http.Response(
            jsonEncode({
              '\$id': 'user_42',
              'email': 'otaku@example.com',
              'name': 'Otaku User',
            }),
            200,
          );
        }
        if (req.method == 'GET' && req.url.path.endsWith('/documents/user_42')) {
          if (storedDocJson == null) return http.Response('{"message":"Not found"}', 404);
          return http.Response(
            jsonEncode({'\$id': 'user_42', 'backupJson': storedDocJson}),
            200,
          );
        }
        if (req.method == 'POST' && req.url.path.endsWith('/documents')) {
          final body = jsonDecode(req.body) as Map;
          expect(body['documentId'], equals('user_42'));
          expect((body['permissions'] as List).first, equals('read("user:user_42")'));
          storedDocJson = (body['data'] as Map)['backupJson'] as String?;
          return http.Response(jsonEncode({'\$id': 'user_42'}), 201);
        }
        if (req.method == 'PATCH' && req.url.path.endsWith('/documents/user_42')) {
          final body = jsonDecode(req.body) as Map;
          storedDocJson = (body['data'] as Map)['backupJson'] as String?;
          return http.Response(jsonEncode({'\$id': 'user_42'}), 200);
        }
        if (req.method == 'DELETE' && req.url.path.endsWith('/account/sessions/current')) {
          deletedSession = true;
          return http.Response('', 204);
        }
        return http.Response('', 404);
      });

      final service = AppwriteSyncService.forTest(client: mockClient);
      await service.initialize(customProjectId: 'test_proj_123');
      expect(service.isInitialized, isTrue);

      final user = await service.exchangeTokenAndFetchUser(
        userId: 'user_42',
        secret: 'sec_abc',
      );
      expect(user, isNotNull);
      expect(user!.email, equals('otaku@example.com'));
      expect(user.displayName, equals('Otaku User'));

      final firstSync = await service.syncBackupNow(storage);
      expect(firstSync, isTrue);
      expect(storedDocJson, isNotNull);

      final secondSync = await service.syncBackupNow(storage);
      expect(secondSync, isTrue);
      expect(storage.loadProfile().lastCloudSyncIso, isNotNull);

      await service.signOut();
      expect(deletedSession, isTrue);
      expect(await service.getCurrentUser(), isNull);
    });

    test('LiveActionService resolves Cinecat ZCDN movies/TV & prevents 1999/2023 One Piece mismatch', () async {
      // 1. Year-aware strict matching prevents 1999 anime from stealing 2023 live action episodes
      expect(
        LiveActionService.titlesStrictlyMatch(
          'One Piece',
          'ONE PIECE',
          yearA: '1999',
          yearB: '2023',
        ),
        isFalse,
      );
      expect(
        LiveActionService.titlesStrictlyMatch(
          'ONE PIECE',
          'One Piece',
          yearA: '2023',
          yearB: '2023',
        ),
        isTrue,
      );
      expect(
        LiveActionService.titlesStrictlyMatch('Squid Game', 'Squid Game Season 3 (2025)'),
        isFalse,
      );
      expect(
        LiveActionService.titlesStrictlyMatch('Squid Game Season 2', 'Squid Game Season 3'),
        isFalse,
      );

      // 2. Multi-search prefers live-action entries over Animation (genre_id 16)
      final ranked = LiveActionService.parseCinecatTmdbJson({
        'results': [
          {
            'media_type': 'tv',
            'id': 37854,
            'name': 'One Piece',
            'first_air_date': '1999-10-20',
            'vote_average': 8.7,
            'genre_ids': [10759, 16],
          },
          {
            'media_type': 'tv',
            'id': 111110,
            'name': 'ONE PIECE',
            'first_air_date': '2023-08-31',
            'vote_average': 8.2,
            'genre_ids': [10759, 10765],
          },
        ],
      }, excludeUnreleased: false, preferLiveAction: true);
      expect(ranked.length, equals(2));
      expect(ranked.first.id, equals('cc_tv_111110'));

      // 3. Cinecat movie & TV resolveEpisodeStream resolves clean VidSrc.buzz HLS (preferring non-dubbed servers + forwarding session cookies)
      final mockClient = MockClient((req) async {
        if (req.url.host == 'vidsrc.buzz' && req.url.path == '/embed/movie/1368337') {
          return http.Response(
            '"list":[{"ref":"hindi_ref","name":"Server SWS1-Hindi","lang":"Hindi"},{"ref":"en_ref","name":"Server SWC1","lang":null}]',
            200,
            headers: {'set-cookie': 'PHPSESSID=abc123; path=/; HttpOnly'},
          );
        }
        if (req.url.host == 'vidsrc.buzz' && req.url.path == '/embed/tv/111110/1/1') {
          return http.Response(
            '"list":[{"ref":"tv_en_ref","name":"Server SWC1","lang":null}]',
            200,
            headers: {'set-cookie': 'PHPSESSID=xyz789; path=/'},
          );
        }
        if (req.url.host == 'vidsrc.buzz' && req.url.path == '/pl/api.php') {
          final ref = req.url.queryParameters['ref'];
          if (ref == 'en_ref') {
            expect(req.headers['Cookie'], contains('PHPSESSID=abc123'));
            return http.Response(
              jsonEncode({'url': '/_stream?id=odyssey_hls', 'type': 'hls'}),
              200,
            );
          }
          if (ref == 'hindi_ref') {
            return http.Response(
              jsonEncode({'url': '/_stream?id=odyssey_hi', 'type': 'hls'}),
              200,
            );
          }
          if (ref == 'tv_en_ref') {
            expect(req.headers['Cookie'], contains('PHPSESSID=xyz789'));
            return http.Response(
              jsonEncode({'url': '/_stream?id=op_ep1_hls', 'type': 'hls'}),
              200,
            );
          }
        }
        if (req.url.path == '/screen-api/movie/1368337') {
          return http.Response(jsonEncode({'imdbId': 'tt33764258'}), 200);
        }
        if (req.url.path == '/screen-api/tv/93405') {
          return http.Response(
            jsonEncode({
              'id': 93405,
              'title': 'Squid Game',
              'date': '2021-09-17',
              'overview': 'Survival drama',
              'episodeCount': 22,
              'seasonList': [
                {'season': 1, 'episodeCount': 9},
                {'season': 2, 'episodeCount': 7},
                {'season': 3, 'episodeCount': 6},
              ],
            }),
            200,
          );
        }
        return http.Response('', 404);
      });

      final laService = LiveActionService(client: mockClient);
      final sgDetail = await laService.getDetail(
        const LiveActionItem(
          id: 'cc_tv_93405',
          title: 'Squid Game',
          posterUrl: '',
          source: 'cinecat',
          status: 'TV',
          detailSlug: 'cc_tv_93405',
        ),
      );
      expect(sgDetail.item.year, equals('2021'));
      expect(sgDetail.episodes.length, equals(22));
      expect(sgDetail.relations.length, equals(3));

      expect(
        await laService.fetchImdbIdForTmdb('cc_movie_1368337', isMovie: true),
        equals('tt33764258'),
      );

      final movieRes = await laService.resolveEpisodeStream(
        const LiveActionItem(
          id: 'cc_movie_1368337',
          title: 'The Odyssey',
          posterUrl: '',
          source: 'cinecat',
          year: '2026',
          status: 'MOVIE',
          detailSlug: '1368337',
        ),
        const LiveActionEpisode(id: 'movie_1', number: 1, title: 'Full Movie'),
      );
      expect(movieRes.sources, isNotEmpty);
      expect(movieRes.sources.first.serverName, equals('VidSrc (Server SWC1)'));
      expect(movieRes.sources.first.masterUrl, equals('https://vidsrc.buzz/_stream?id=odyssey_hls'));
      expect(movieRes.sources.first.headers['Cookie'], contains('PHPSESSID=abc123'));

      final tvRes = await laService.resolveEpisodeStream(
        ranked.first,
        const LiveActionEpisode(id: 's1_e1', number: 1, title: 'Episode 1'),
      );
      expect(tvRes.sources.first.masterUrl, equals('https://vidsrc.buzz/_stream?id=op_ep1_hls'));

      // Verify SubtitleService strips Season suffix before searching Cinemeta
      final subMockClient = MockClient((req) async {
        expect(Uri.decodeFull(req.url.path), contains('search=Squid Game.json'));
        return http.Response(
          jsonEncode({
            'metas': [
              {'id': 'tt10919420', 'releaseInfo': '2021-2025'},
            ],
          }),
          200,
        );
      });
      final subService = SubtitleService(client: subMockClient);
      expect(
        await subService.resolveImdbId(title: 'Squid Game Season 3 (2025)', isMovie: false),
        equals('tt10919420'),
      );
    });

    test('AppwriteSyncService signInWithEmailPassword auto-registers on first use', () async {
      SharedPreferences.setMockInitialValues({});
      bool registered = false;

      final mockClient = MockClient((req) async {
        if (req.method == 'POST' && req.url.path.endsWith('/account/sessions/email')) {
          if (!registered) {
            return http.Response('{"type":"user_invalid_credentials"}', 401);
          }
          return http.Response(
            jsonEncode({'\$id': 'sess_e', 'userId': 'u_email'}),
            201,
            headers: {
              'x-fallback-cookies': jsonEncode({'a_session_proj_e': 'cook_e'}),
            },
          );
        }
        if (req.method == 'POST' && req.url.path.endsWith('/account')) {
          registered = true;
          return http.Response(jsonEncode({'\$id': 'u_email'}), 201);
        }
        if (req.method == 'GET' && req.url.path.endsWith('/account')) {
          return http.Response(
            jsonEncode({'\$id': 'u_email', 'email': 'user@test.dev', 'name': 'user'}),
            200,
          );
        }
        return http.Response('', 404);
      });

      final service = AppwriteSyncService.forTest(client: mockClient);
      final res = await service.signInWithEmailPassword(
        email: 'user@test.dev',
        password: 'supersecret123',
        customProjectId: 'proj_e',
        customEndpoint: 'https://sgp.cloud.appwrite.io/v1',
      );
      expect(registered, isTrue);
      expect(res, isNotNull);
      expect(res!.email, equals('user@test.dev'));
    });

    test('History deletion & clear tombstones survive cloud backup merge', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = StorageService(prefs);

      final oldTime = DateTime.now().subtract(const Duration(minutes: 10));
      final remoteBackup = jsonEncode({
        'version': 2,
        'history': [
          WatchHistoryItem(
            animeId: 101,
            animeTitle: 'Deleted Show',
            animeCover: '',
            episodeNumber: 2,
            episodeId: 'ep-2',
            positionMs: 5000,
            durationMs: 100000,
            updatedAt: oldTime,
          ).toJson(),
        ],
      });

      await storage.markHistoryDeleted(101);
      await storage.mergeBackupJson(remoteBackup);
      expect(storage.loadHistory(), isEmpty);

      // Re-watching later with a newer timestamp restores the show cleanly
      final newerBackup = jsonEncode({
        'version': 2,
        'history': [
          WatchHistoryItem(
            animeId: 101,
            animeTitle: 'Deleted Show',
            animeCover: '',
            episodeNumber: 3,
            episodeId: 'ep-3',
            positionMs: 9000,
            durationMs: 100000,
            updatedAt: DateTime.now().add(const Duration(seconds: 5)),
          ).toJson(),
        ],
      });
      await storage.mergeBackupJson(newerBackup);
      expect(storage.loadHistory().length, equals(1));
      expect(storage.loadHistory().first.episodeNumber, equals(3));
    });

    test('HlsProxyService unmasks disguised .png/.jpg TS segments & /_stream playlists', () {
      final otvSource = StreamSource(
        serverName: 'OneTouchTV (loklok)',
        category: 'sub',
        masterUrl: 'https://aapanel.devcorp.me/live/123/index.m3u8',
        qualities: {'auto': 'https://aapanel.devcorp.me/live/123/index.m3u8'},
        subtitles: const [],
        headers: const {'Referer': 'https://onetouchtv.xyz/'},
      );
      final vidsrcSource = StreamSource(
        serverName: 'VidSrc (HD)',
        category: 'sub',
        masterUrl: 'https://vidsrc.buzz/_stream?id=abc123',
        qualities: {'auto': 'https://vidsrc.buzz/_stream?id=abc123'},
        subtitles: const [],
      );
      expect(HlsProxyService.shouldProxyStream(otvSource), isTrue);
      expect(HlsProxyService.shouldProxyStream(vidsrcSource), isTrue);

      const playlist = '''
#EXTM3U
#EXT-X-VERSION:3
#EXTINF:4.0,
https://bn.getmynecky18.site/assets/seg0.png
#EXTINF:4.0,
https://img.hscow.com/hls_mps/240/0.jpg?t=1
''';
      final rewritten = HlsProxyService.rewriteM3u8Playlist(
        playlist,
        Uri.parse('https://vidsrc.buzz/_stream?id=abc'),
        51234,
        's1',
      );
      expect(rewritten, contains('http://127.0.0.1:51234/seg.ts?u='));
      expect(rewritten, isNot(contains('seg0.png\n')));

      // Strip leading 4-byte fake PNG magic before MPEG-TS sync byte 0x47 at stride 188
      final raw = Uint8List(4 + 190);
      raw[0] = 0x89;
      raw[1] = 0x50;
      raw[4] = 0x47;
      raw[4 + 188] = 0x47;
      final unmasked = HlsProxyService.unmaskMpegTsBytes(raw);
      expect(unmasked.length, equals(190));
      expect(unmasked[0], equals(0x47));
    });

    test('OneTouchTV track parser reads code/name & prevents duplicate English labels', () {
      final tracks = LiveActionService.parseOtvTracks([
        {'file': 'https://cdn.example.com/en1.vtt', 'name': 'English', 'code': 'en'},
        {'file': 'https://cdn.example.com/fr.vtt', 'name': 'Français', 'code': 'fr'},
        {'file': 'https://cdn.example.com/es.vtt', 'name': 'Español', 'code': 'es'},
        {'file': 'https://cdn.example.com/en2.vtt', 'name': 'English', 'code': 'en'},
      ]);
      expect(tracks.map((t) => t.label).toList(), equals([
        'English',
        'French',
        'Spanish',
        'English (2)',
      ]));
    });

    test('LiveAction category filter separates All, Live Action, Movies, and Anime/Cartoons', () {
      final tmdbJson = {
        'results': [
          {
            'id': 111110,
            'name': 'ONE PIECE',
            'media_type': 'tv',
            'first_air_date': '2023-08-31',
            'genre_ids': [10759, 10765],
            'vote_average': 8.2,
          },
          {
            'id': 37854,
            'name': 'One Piece',
            'media_type': 'tv',
            'first_air_date': '1999-10-20',
            'genre_ids': [16, 10759],
            'vote_average': 8.7,
          },
          {
            'id': 1300968,
            'title': 'The Odyssey',
            'media_type': 'movie',
            'release_date': '2026-07-17',
            'genre_ids': [12, 18],
            'vote_average': 8.0,
          },
        ],
      };
      final parsed = LiveActionService.parseCinecatTmdbJson(
        tmdbJson,
        excludeUnreleased: false,
      );
      expect(parsed.length, equals(3));
      expect(LiveActionService.applyMediaTypeFilter(parsed, 'all').length, equals(3));
      expect(
        LiveActionService.applyMediaTypeFilter(parsed, 'live_action')
            .map((e) => e.id)
            .toList(),
        equals(['cc_tv_111110']),
      );
      expect(
        LiveActionService.applyMediaTypeFilter(parsed, 'movies')
            .map((e) => e.id)
            .toList(),
        equals(['cc_movie_1300968']),
      );
      expect(
        LiveActionService.applyMediaTypeFilter(parsed, 'anime')
            .map((e) => e.id)
            .toList(),
        equals(['cc_tv_37854']),
      );
    });

    test('SubSource parser & SearchRelevanceHelper filter unrelated titles cleanly', () async {
      final slug = SubtitleService.pickSubSourceSlug(
        jsonEncode({
          'results': [
            {
              'id': 111231,
              'title': 'One Piece',
              'type': 'tvseries',
              'releaseYear': 2023,
              'link': '/subtitles/one-piece-2023',
              'seasons': [
                {'season': 1, 'link': '/subtitles/one-piece-2023/season=1'},
              ],
            }
          ],
        }),
        title: 'One Piece',
        isMovie: false,
        season: 1,
        year: 2023,
      );
      expect(slug, equals('one-piece-2023/season=1'));

      final subTracks = SubtitleService.parseSubSourceListJson(
        jsonEncode({
          'subtitles': [
            {
              'language': 'english',
              'release_type': 'web',
              'release_info': 'One.Piece.2023.S01E01.1080p.WEB-DL-ETHEL',
              'link': 'one-piece-2023/english/999',
              'episode': 1,
            },
            {
              'language': 'english',
              'release_type': 'web',
              'release_info': 'One.Piece.2023.S01E02.1080p.WEB-DL',
              'link': 'one-piece-2023/english/1000',
              'episode': 2,
            },
          ],
        }),
        episode: 1,
      );
      expect(subTracks.length, equals(1));
      expect(subTracks.first.provider, equals('subsource'));
      expect(subTracks.first.label, contains('English'));

      final zipBytes = ZipEncoder().encode(
        Archive()
          ..addFile(ArchiveFile.string('ep1.srt', '1\n00:00:01,000 --> 00:00:03,000\nAhoy!\n')),
      );
      final mockSubClient = MockClient((req) async {
        if (req.url.path == '/v1/subtitle/one-piece-2023/english/999') {
          return http.Response(
            jsonEncode({'subtitle': {'download_token': 'tok123'}}),
            200,
          );
        }
        if (req.url.path == '/v1/subtitle/download/tok123') {
          return http.Response.bytes(zipBytes, 200);
        }
        return http.Response('', 404);
      });
      final loadedCues = await SubtitleService(client: mockSubClient)
          .loadSubtitles(subTracks.first.file);
      expect(loadedCues.length, equals(1));
      expect(loadedCues.first.text, equals('Ahoy!'));

      final ranked = SearchRelevanceHelper.filterAndRank<String>(
        [
          'CHIP-IN',
          'IZ*ONE Arcade II',
          'One Day: Seiya no kara Sawagi',
          'Oneiric Theater',
          'One Piece (2023)',
          'One Piece',
          'One Piece Season 2: Into the Grand Line',
        ],
        'one piece',
        (s) => [s],
      );
      expect(ranked, equals([
        'One Piece (2023)',
        'One Piece',
        'One Piece Season 2: Into the Grand Line',
      ]));
    });

    test('Arc018 HTML parsers, Beta Cno catalog parser, and Vidmoly+qqqcdn resolution work cleanly', () async {
      const arcListHtml = '''
        <a class="block" href="https://arc018.stream/watch-series/squid-game-2021-watch-online/">
          <article>
            <img src="https://image.tmdb.org/t/p/w342/sg.jpg" alt="Squid Game Online with English Subtitels" />
            <span>Returning Series</span>
            <span>2021</span>
            <h3>Squid Game</h3>
          </article>
        </a>
        <a class="block" href="https://arc018.stream/watch-movie/interstellar-2014-watch-online/">
          <article>
            <img src="https://image.tmdb.org/t/p/w342/int.jpg" alt="Interstellar Online with English Subtitels" />
            <span>HD</span>
            <span>2014</span>
            <h3>Interstellar</h3>
          </article>
        </a>
      ''';
      final parsedArc = LiveActionService.parseArc018ListHtml(arcListHtml);
      expect(parsedArc.length, 2);
      expect(parsedArc[0].source, 'arc018');
      expect(parsedArc[0].title, 'Squid Game');
      expect(parsedArc[0].year, '2021');
      expect(parsedArc[1].isMovieItem, isTrue);

      const arcSeriesHtml = '''
        <script type="application/ld+json">{"description":"Deadly games.","genre":["Drama","Thriller"],"aggregateRating":{"ratingValue":7.9}}</script>
        <a href="https://arc018.stream/episode/squid-game-2021-watch-online/s01-e01/">S1E1</a>
        <a href="https://arc018.stream/episode/squid-game-2021-watch-online/s02-e01/">S2E1</a>
      ''';
      final detail = LiveActionService.parseArc018DetailHtml(
        parsedArc.first,
        arcSeriesHtml,
        'https://arc018.stream/watch-series/squid-game-2021-watch-online/',
      );
      expect(detail.description, 'Deadly games.');
      expect(detail.episodes.length, 2);
      expect(detail.episodes[0].id, 's1_e1');
      expect(detail.episodes[1].id, 's2_e1');
      expect(detail.episodes[1].title, contains('S02E01'));

      final betaItems = LiveActionService.parseBetaCnoJson({
        'results': [
          {
            'type': 'tv',
            'id': 37854,
            'title': 'One Piece',
            'year': 1999,
            'date': '1999-10-20',
            'poster': '/op.jpg',
            'genres': ['Animation', 'Action & Adventure'],
            'rating': 8.8,
          }
        ],
      }, excludeUnreleased: false);
      expect(betaItems.length, 1);
      expect(betaItems.first.source, 'beta_cno');
      expect(betaItems.first.isAnimeOrCartoon, isTrue);

      final mockClient = MockClient((req) async {
        final u = req.url.toString();
        if (u.contains('/episode/squid-game-2021-watch-online/s01-e01/')) {
          return http.Response('<section data-token="tok_ep1"></section>', 200);
        }
        if (u.endsWith('/ajax/ajax.php')) {
          expect(req.body, contains('players_show=tok_ep1'));
          return http.Response(
            jsonEncode([
              {
                'name': 'Vidmoly',
                'link':
                    'https://kaembed.net/embed-xyz.html?subget=https%3A%2F%2Fqqqcdn.cloud%2Fsubs.json',
              },
            ]),
            200,
          );
        }
        if (u.startsWith('https://kaembed.net/embed-xyz.html')) {
          return http.Response(
            'file: "https://cdn.vmpx.online/hls2/master.m3u8?t=123"',
            200,
          );
        }
        if (u == 'https://qqqcdn.cloud/subs.json') {
          return http.Response(
            jsonEncode([
              {
                'file': 'https://qqqcdn.cloud/en.vtt',
                'label': 'English - [Eng]',
                'default': true,
              },
            ]),
            200,
          );
        }
        return http.Response('', 404);
      });

      final laService = LiveActionService(client: mockClient);
      final resolved = await laService.resolveEpisodeStream(
        detail.item,
        detail.episodes.first,
      );
      expect(resolved.sources.length, 1);
      expect(resolved.sources.first.serverName, contains('Arc018'));
      expect(resolved.sources.first.masterUrl, 'https://cdn.vmpx.online/hls2/master.m3u8?t=123');
      expect(resolved.tracks.length, 1);
      expect(resolved.tracks.first.file, 'https://qqqcdn.cloud/en.vtt');
    });

    test('HlsProxyService proxies Arc018/Vidmoly streams & strips I-frame playlists', () {
      expect(
        HlsProxyService.shouldProxyStream(
          StreamSource(
            serverName: 'Arc018 (Vidmoly HD)',
            category: 'sub',
            masterUrl: 'https://cdn.vmpx.online/hls2/master.m3u8?t=1',
            qualities: const {'auto': 'https://cdn.vmpx.online/hls2/master.m3u8?t=1'},
            subtitles: const [],
            headers: const {'Referer': 'https://vidmoly.net/'},
          ),
        ),
        isTrue,
      );

      const masterPlaylist = '''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=1800000,RESOLUTION=1280x720
https://cdn.vmpx.online/hls2/720p/index.m3u8
#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=180000,RESOLUTION=1280x720,URI="https://cdn.vmpx.online/hls2/720p/iframe.m3u8"
''';
      final rewritten = HlsProxyService.rewriteM3u8Playlist(
        masterPlaylist,
        Uri.parse('https://cdn.vmpx.online/hls2/master.m3u8'),
        51234,
        'arc1',
      );
      expect(rewritten, contains('http://127.0.0.1:51234/playlist.m3u8?u='));
      expect(rewritten, isNot(contains('EXT-X-I-FRAME-STREAM-INF')));
    });

    test('mergeAndDedupe propagates isAnimated across sources without merging different years', () {
      final arcItems = [
        const LiveActionItem(
          id: 'watch-tv/one-piece-1999-watch-online',
          title: 'One Piece',
          posterUrl: '',
          source: 'arc018',
          year: '1999',
          status: 'TV',
          isAnimated: false,
        ),
        const LiveActionItem(
          id: 'watch-tv/one-piece-2023-watch-online',
          title: 'One Piece',
          posterUrl: '',
          source: 'arc018',
          year: '2023',
          status: 'TV',
          isAnimated: false,
        ),
      ];
      final cnoItems = [
        const LiveActionItem(
          id: 'cc_tv_37854',
          title: 'One Piece',
          posterUrl: 'https://img.example/op1999.jpg',
          source: 'beta_cno',
          year: '1999',
          status: 'ANIME / CARTOON',
          isAnimated: true,
        ),
      ];
      final merged = LiveActionService.mergeAndDedupe(arcItems, cnoItems);
      expect(merged.length, 2);
      final y1999 = merged.firstWhere((e) => e.year == '1999');
      final y2023 = merged.firstWhere((e) => e.year == '2023');
      expect(y1999.isAnimeOrCartoon, isTrue);
      expect(y2023.isAnimeOrCartoon, isFalse);
    });

    test('LiveAction filter excludes untagged anime specials & LEGO cartons but keeps live-action remake', () async {
      final mockClient = MockClient((req) async {
        final u = req.url.toString();
        if (u.startsWith('https://arc018.stream/search')) {
          return http.Response('''
            <a class="block" href="https://arc018.stream/watch-series/one-piece-1999-watch-online/">
              <img data-src="https://img/op1999.jpg" />
              <h3>One Piece</h3>
              <span>1999</span>
            </a>
            <a class="block" href="https://arc018.stream/watch-series/one-piece-2023-watch-online/">
              <img data-src="https://img/op2023.jpg" />
              <h3>One Piece</h3>
              <span>2023</span>
            </a>
            <a class="block" href="https://arc018.stream/watch-series/lego-one-piece-2026-watch-online/">
              <img data-src="https://img/lego.jpg" />
              <h3>LEGO ONE PIECE</h3>
              <span>2026</span>
            </a>
          ''', 200);
        }
        if (u.startsWith('https://beta.cno.to/screen-api/search')) {
          return http.Response(jsonEncode({
            'results': [
              {
                'id': 37854,
                'type': 'tv',
                'title': 'One Piece',
                'year': 1999,
                'genres': ['Action & Adventure', 'Animation'],
              },
              {
                'id': 334601,
                'type': 'tv',
                'title': 'One Piece Log: Fish-Man Island Saga',
                'year': 2024,
                'genres': ['Action & Adventure'],
              },
              {
                'id': 111110,
                'type': 'tv',
                'title': 'One Piece',
                'year': 2023,
                'genres': ['Action & Adventure'],
              },
            ],
          }), 200);
        }
        if (u == 'https://beta.cno.to/screen-api/tv/334601') {
          return http.Response(jsonEncode({
            'id': 334601,
            'genres': ['Action & Adventure'],
            'keywords': [{'name': 'anime'}, {'name': 'animated'}],
          }), 200);
        }
        if (u == 'https://beta.cno.to/screen-api/tv/111110') {
          return http.Response(jsonEncode({
            'id': 111110,
            'genres': ['Action & Adventure'],
            'keywords': [{'name': 'based on anime'}],
          }), 200);
        }
        if (u.contains('/watch-series/lego-one-piece-2026-watch-online')) {
          return http.Response(
            '<script type="application/ld+json">{"@type":"TVSeries","genre":["Animation","Action"]}</script>',
            200,
          );
        }
        if (u.contains('/watch-series/one-piece-2023-watch-online')) {
          return http.Response(
            '<script type="application/ld+json">{"@type":"TVSeries","genre":["Action","Adventure"]}</script>',
            200,
          );
        }
        return http.Response('', 404);
      });

      final svc = LiveActionService(client: mockClient);
      final liveOnly = await svc.browse(
        source: 'all',
        mediaTypeFilter: 'live_action',
        query: 'one piece',
      );
      expect(liveOnly.length, 1);
      expect(liveOnly.first.title, 'One Piece');
      expect(liveOnly.first.year, '2023');

      final animOnly = await svc.browse(
        source: 'all',
        mediaTypeFilter: 'anime',
        query: 'one piece',
      );
      expect(animOnly.map((e) => e.title).toSet(), {
        'One Piece',
        'One Piece Log: Fish-Man Island Saga',
        'LEGO ONE PIECE',
      });
    });

    test('PeerTube trailer sources are labeled and removed when full non-trailer streams exist', () async {
      final otvData = {
        'result': {
          'sources': [
            {'name': 'peertube', 'url': 'https://pt.example/trailer.m3u8', 'quality': '1080p'},
            {'name': 'loklok', 'url': 'https://cdn.example/full.m3u8', 'quality': '720p'},
          ],
          'track': const [],
        },
      };
      // Encrypt not needed if we test via decryptOtvPayload bypass — MockClient returns plain JSON
      final mockBoth = MockClient((req) async {
        final u = req.url.toString();
        if (u.contains('/web/vod/sm1/episode/1')) {
          return http.Response(jsonEncode(otvData), 200);
        }
        return http.Response('', 404);
      });
      final svcBoth = LiveActionService(client: mockBoth);
      const item = LiveActionItem(
        id: 'sm1',
        title: 'Test Movie',
        posterUrl: '',
        source: 'onetouchtv',
        year: '2026',
        status: 'MOVIE',
      );
      const ep = LiveActionEpisode(id: '1', number: 1, title: 'Full Movie');
      final resolvedBoth = await svcBoth.resolveEpisodeStream(item, ep);
      expect(resolvedBoth.sources.length, 1);
      expect(resolvedBoth.sources.first.serverName, 'OneTouchTV (loklok)');

      final mockTrailerOnly = MockClient((req) async {
        final u = req.url.toString();
        if (u.contains('/web/vod/sm1/episode/1')) {
          return http.Response(jsonEncode({
            'result': {
              'sources': [
                {'name': 'peertube', 'url': 'https://pt.example/trailer.m3u8', 'quality': '1080p'},
              ],
              'track': const [],
            },
          }), 200);
        }
        return http.Response('', 404);
      });
      final svcTrailer = LiveActionService(client: mockTrailerOnly);
      final resolvedTrailer = await svcTrailer.resolveEpisodeStream(item, ep);
      expect(resolvedTrailer.sources.length, 1);
      expect(resolvedTrailer.sources.first.serverName, 'OneTouchTV (PeerTube Trailer)');
    });

    test('stripSeasonFromTitle & browse(all) stay on Arc018/Beta Cno for Season N queries and Beta Cno keeps TMDB detail over OTV', () async {
      final parsed = LiveActionService.stripSeasonFromTitle(
        'One Piece Season 2: Into the Grand Line (2026)',
      );
      expect(parsed.baseTitle, 'One Piece');
      expect(parsed.season, 2);

      var hitOtv = false;
      final mockClient = MockClient((req) async {
        final u = req.url.toString();
        if (u.contains('devcorp.me') || u.contains('onetouchtv')) {
          hitOtv = true;
          return http.Response(jsonEncode({'result': []}), 200);
        }
        if (u.contains('arc018.stream/search')) {
          final kw = req.url.queryParameters['keyword'] ?? '';
          if (kw == 'One Piece') {
            return http.Response('''
              <a class="block" href="https://arc018.stream/watch-series/one-piece-2023-watch-online/">
                <h3>ONE PIECE</h3>
                <span>2023</span>
              </a>
            ''', 200);
          }
          return http.Response('', 200);
        }
        if (u.contains('beta.cno.to/screen-api/search')) {
          final q = req.url.queryParameters['q'] ?? '';
          if (q == 'One Piece') {
            return http.Response(jsonEncode({
              'results': [
                {'id': 111110, 'type': 'tv', 'title': 'ONE PIECE', 'year': 2023, 'genres': ['Action & Adventure']},
              ],
            }), 200);
          }
          return http.Response(jsonEncode({'results': []}), 200);
        }
        if (u == 'https://beta.cno.to/screen-api/tv/999') {
          return http.Response(jsonEncode({
            'id': 999,
            'year': 2025,
            'overview': 'Beta Cno show',
            'genres': ['Drama'],
            'seasonList': [
              {'season': 1, 'episodeCount': 4},
            ],
          }), 200);
        }
        return http.Response('', 404);
      });

      final svc = LiveActionService(client: mockClient);
      final s2Hits = await svc.browse(source: 'all', query: 'One Piece Season 2');
      expect(s2Hits, isNotEmpty);
      expect(s2Hits.first.source, 'arc018');
      expect(hitOtv, isFalse);

      // Beta Cno getDetail should NOT call OneTouchTV when Arc018 misses and TMDB detail exists.
      const betaOnly = LiveActionItem(
        id: 'cc_tv_999',
        title: 'Beta Exclusive Show',
        posterUrl: '',
        source: 'beta_cno',
        year: '2025',
        status: 'TV',
        detailSlug: '999',
      );
      final det = await svc.getDetail(betaOnly);
      expect(det.item.source, 'beta_cno');
      expect(det.episodes.length, 4);
      expect(hitOtv, isFalse);
    });

    test('LiveAction getDetail & toPlayableAnime populate Cast actors and Season relations', () async {
      final mockClient = MockClient((req) async {
        final u = req.url.toString();
        if (u.contains('arc018.stream/watch-series/breaking-bad-2008-watch-online')) {
          return http.Response('''
            <script type="application/ld+json">{"@type":"TVSeries","description":"Chem teacher","genre":["Drama","Thriller"]}</script>
            <a href="https://arc018.stream/episode/breaking-bad-2008-watch-online/s01-e01/">S1E1</a>
            <a href="https://arc018.stream/episode/breaking-bad-2008-watch-online/s02-e01/">S2E1</a>
          ''', 200);
        }
        if (u.contains('beta.cno.to/screen-api/search')) {
          return http.Response(jsonEncode({
            'results': [
              {'id': 1396, 'type': 'tv', 'title': 'Breaking Bad', 'year': 2008},
            ],
          }), 200);
        }
        if (u == 'https://beta.cno.to/screen-api/tv/1396') {
          return http.Response(jsonEncode({
            'id': 1396,
            'genres': ['Drama'],
            'cast': [
              {'id': 17419, 'name': 'Bryan Cranston', 'role': 'Walter White', 'photo': '/kNy.jpg'},
              {'id': 84497, 'name': 'Aaron Paul', 'role': 'Jesse Pinkman', 'photo': '/8Ac.jpg'},
            ],
            'seasonList': [
              {'number': 1, 'name': 'Season 1', 'episodes': 7, 'year': 2008, 'poster': '/s1.jpg'},
              {'number': 2, 'name': 'Season 2', 'episodes': 13, 'year': 2009, 'poster': '/s2.jpg'},
            ],
          }), 200);
        }
        return http.Response('', 404);
      });

      final svc = LiveActionService(client: mockClient);
      const bbItem = LiveActionItem(
        id: 'watch-series/breaking-bad-2008-watch-online',
        title: 'Breaking Bad',
        posterUrl: 'https://img/bb.jpg',
        source: 'arc018',
        year: '2008',
        status: 'TV',
      );
      final detail = await svc.getDetail(bbItem);
      expect(detail.characters.map((c) => '${c.name}:${c.role}').toList(), [
        'Bryan Cranston:Walter White',
        'Aaron Paul:Jesse Pinkman',
      ]);
      expect(detail.relations.map((r) => '${r.relationType}:${r.episodes}').toList(), [
        'SEASON 1:7',
        'SEASON 2:13',
      ]);

      final anime = LiveActionService.toPlayableAnime(bbItem, detail);
      expect(anime.characters.length, 2);
      expect(anime.cleanRelations.length, 2);
      expect(anime.tvSeasons.length, 2);

      // Fallback synthesis works even when TMDB relations are empty
      final synth = LiveActionService.synthesizeSeasonsFromEpisodes(bbItem, detail.episodes);
      expect(synth.map((r) => r.relationType).toList(), ['SEASON 1', 'SEASON 2']);
    });

    test('LiveActionService prioritizes IMDb rating via Cinemeta over TMDB and sets externalScoreSource', () async {
      final mockClient = MockClient((req) async {
        final u = req.url.toString();
        if (u.contains('beta.cno.to/screen-api/search')) {
          return http.Response(jsonEncode({
            'results': [
              {'id': 1396, 'type': 'tv', 'title': 'Breaking Bad', 'year': 2008, 'rating': 8.9},
            ],
          }), 200);
        }
        if (u == 'https://beta.cno.to/screen-api/tv/1396') {
          return http.Response(jsonEncode({
            'id': 1396,
            'imdbId': 'tt0903747',
            'rating': 8.9,
          }), 200);
        }
        if (u == 'https://v3-cinemeta.strem.io/meta/series/tt0903747.json') {
          return http.Response(jsonEncode({
            'meta': {'imdb_id': 'tt0903747', 'imdbRating': '9.5'},
          }), 200);
        }
        return http.Response('', 404);
      });

      final svc = LiveActionService(client: mockClient);
      final rec = await svc.fetchExternalRatingRecord('Breaking Bad', year: '2008');
      expect(rec, isNotNull);
      expect(rec!.source, 'IMDb');
      expect(rec.rating, 9.5);

      final anime = LiveActionService.toPlayableAnime(
        const LiveActionItem(
          id: 'cc_tv_1396',
          title: 'Breaking Bad',
          posterUrl: '',
          source: 'beta_cno',
          year: '2008',
          status: 'TV',
          rating: 9.5,
          ratingSource: 'IMDb',
        ),
        const LiveActionDetail(
          item: LiveActionItem(
            id: 'cc_tv_1396',
            title: 'Breaking Bad',
            posterUrl: '',
            source: 'beta_cno',
            year: '2008',
            status: 'TV',
            rating: 9.5,
            ratingSource: 'IMDb',
          ),
        ),
      );
      expect(anime.externalScoreSource, 'IMDb');
      expect(anime.scoreFormatted, '9.5');
    });

    test('ReadHistoryItem & HistoryProvider track Last Read for Manga and Novels with cloud merge/tombstones', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final histProv = HistoryProvider(storage);

      await histProv.updateReadProgress(
        seriesId: 'solo-leveling',
        source: 'comix',
        type: 'manhwa',
        title: 'Solo Leveling',
        chapterId: 'ch-102',
        chapterTitle: 'Chapter 102',
        chapterNumber: 102,
        chapterIndex: 101,
        pageIndex: 11,
        totalPages: 24,
      );

      await histProv.updateReadProgress(
        seriesId: 'cote-ln',
        source: 'novel',
        type: 'novel',
        title: 'Classroom of the Elite',
        chapterId: 'vol-3',
        chapterTitle: 'Chapter 2',
        chapterNumber: 2,
        chapterIndex: 1,
        volumeIndex: 2,
        volumeTitle: 'Volume 3',
        pageIndex: 1,
        totalPages: 6,
      );

      expect(histProv.readHistory.length, 2);
      expect(histProv.readHistory.first.title, 'Classroom of the Elite');
      expect(histProv.readHistory.first.progressLabel, contains('Volume 3'));
      final fetchedManga = histProv.getLastReadForSeries('comix', 'solo-leveling');
      expect(fetchedManga, isNotNull);
      expect(fetchedManga!.progressLabel, 'Ch. 102 • p. 12/24');

      // Deletion tombstone prevents stale cloud backup from restoring deleted item
      final staleBackup = storage.exportBackupJson();
      await histProv.removeReadHistoryItem('comix', 'solo-leveling');
      expect(histProv.readHistory.length, 1);

      await storage.mergeBackupJson(staleBackup);
      histProv.reload();
      expect(histProv.readHistory.length, 1);
      expect(histProv.readHistory.first.seriesId, 'cote-ln');
    });

    test('Appwrite sync skips unchanged PATCH/account requests, ignores scroll jitter, and compacts cloud payload', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final histProv = HistoryProvider(storage);

      await histProv.updateReadProgress(
        seriesId: 'opm',
        source: 'comix',
        title: 'One Punch Man',
        chapterId: 'ch-1',
        chapterTitle: 'Chapter 1',
        chapterNumber: 1,
        chapterIndex: 0,
        pageIndex: 0,
        totalPages: 25,
      );
      final sigPage1 = storage.computeSyncStateSignature();

      // Scrolling to page 10 in the SAME chapter keeps cloud sync signature identical
      await histProv.updateReadProgress(
        seriesId: 'opm',
        source: 'comix',
        title: 'One Punch Man',
        chapterId: 'ch-1',
        chapterTitle: 'Chapter 1',
        chapterNumber: 1,
        chapterIndex: 0,
        pageIndex: 10,
        totalPages: 25,
      );
      expect(storage.computeSyncStateSignature(), equals(sigPage1));

      // Moving to Chapter 2 DOES change signature
      await histProv.updateReadProgress(
        seriesId: 'opm',
        source: 'comix',
        title: 'One Punch Man',
        chapterId: 'ch-2',
        chapterTitle: 'Chapter 2',
        chapterNumber: 2,
        chapterIndex: 1,
        pageIndex: 0,
        totalPages: 25,
      );
      expect(storage.computeSyncStateSignature(), isNot(equals(sigPage1)));

      // Compact cloud payload omits bulky descriptions, relations, and downloads
      await storage.saveSubscriptions([
        Anime(
          id: 99,
          title: 'Test Show',
          englishTitle: 'Test Show',
          nativeTitle: '',
          coverImage: 'https://img/test.jpg',
          description: 'Very long synopsis ' * 40,
          format: 'TV',
          status: 'RELEASING',
          averageScore: 85,
          genres: const ['Action'],
          studios: const ['MAPPA'],
          relations: [
            AnimeRelation(
              id: 100,
              title: 'Season 2',
              relationType: 'SEQUEL',
              format: 'TV',
              status: 'FINISHED',
            ),
          ],
        ),
      ]);
      final compactCloud = storage.exportCloudBackupJson();
      final fullExport = storage.exportBackupJson();
      expect(compactCloud.length, lessThan(fullExport.length));
      expect(compactCloud.contains('"relations"'), isFalse);

      int patchCount = 0;
      int getCount = 0;
      String? savedDocJson;
      final mockClient = MockClient((req) async {
        if (req.url.path.endsWith('/account/sessions/token')) {
          return http.Response(jsonEncode({'secret': 'sess_1'}), 201);
        }
        if (req.url.path.endsWith('/account')) {
          return http.Response(jsonEncode({'\$id': 'u1', 'email': 'u@example.com', 'name': 'U'}), 200);
        }
        if (req.method == 'GET' && req.url.path.endsWith('/documents/u1')) {
          getCount++;
          if (savedDocJson == null) return http.Response('', 404);
          return http.Response(jsonEncode({'\$id': 'u1', 'backupJson': savedDocJson}), 200);
        }
        if (req.method == 'POST' && req.url.path.endsWith('/documents')) {
          patchCount++;
          savedDocJson = (jsonDecode(req.body)['data'] as Map)['backupJson'] as String?;
          return http.Response(jsonEncode({'\$id': 'u1'}), 201);
        }
        if (req.method == 'PATCH' && req.url.path.endsWith('/documents/u1')) {
          patchCount++;
          savedDocJson = (jsonDecode(req.body)['data'] as Map)['backupJson'] as String?;
          return http.Response(jsonEncode({'\$id': 'u1'}), 200);
        }
        return http.Response('', 404);
      });

      final aw = AppwriteSyncService.forTest(client: mockClient);
      await aw.initialize(customProjectId: 'proj_abc');
      await aw.exchangeTokenAndFetchUser(userId: 'u1', secret: 's1');

      expect(await aw.syncBackupNow(storage), isTrue);
      expect(patchCount, 1);

      // Unchanged non-forced sync makes ZERO network calls
      final getsBefore = getCount;
      expect(await aw.syncBackupNow(storage), isTrue);
      expect(getCount, getsBefore);
      expect(patchCount, 1);

      // Forced manual sync pulls once, sees identical signature, and SKIPS PATCH upload!
      expect(await aw.syncBackupNow(storage, force: true), isTrue);
      expect(getCount, getsBefore + 1);
      expect(patchCount, 1);
    });

    test('EpubReaderService extracts inline img, SVG image inserts, and image-only sections in order', () {
      final pngBytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
      );
      final archive = Archive()
        ..addFile(ArchiveFile.string(
          'META-INF/container.xml',
          '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>',
        ))
        ..addFile(ArchiveFile.string(
          'OEBPS/content.opf',
          '<package xmlns="http://www.idpf.org/2007/opf" version="3.0"><manifest>'
              '<item id="art" href="Text/insert.xhtml" media-type="application/xhtml+xml"/>'
              '<item id="ch1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>'
              '<item id="img1" href="Images/insert.png" media-type="image/png"/>'
              '<item id="img2" href="Images/scene.png" media-type="image/png"/>'
              '</manifest><spine><itemref idref="art"/><itemref idref="ch1"/></spine></package>',
        ))
        ..addFile(ArchiveFile.string(
          'OEBPS/Text/insert.xhtml',
          '<html><body><svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"><image xlink:href="../Images/insert.png"/></svg></body></html>',
        ))
        ..addFile(ArchiveFile.string(
          'OEBPS/Text/ch1.xhtml',
          '<html><body><h1>Chapter 1</h1><p>First line.</p><div class="illus"><img src="../Images/scene.png" alt="Scene"/></div><p>Second line.</p></body></html>',
        ))
        ..addFile(ArchiveFile('OEBPS/Images/insert.png', pngBytes.length, pngBytes))
        ..addFile(ArchiveFile('OEBPS/Images/scene.png', pngBytes.length, pngBytes));

      final epubBytes = Uint8List.fromList(ZipEncoder().encode(archive));
      final sections = EpubReaderService.parseEpubBytes(epubBytes);

      expect(sections.length, 2);
      // Image-only insert page is preserved (not dropped!)
      expect(sections[0].blocks.length, 1);
      expect(sections[0].blocks[0].isImage, isTrue);
      expect(sections[0].blocks[0].imageBytes, equals(pngBytes));

      // Inline illustration stays ordered between paragraphs
      expect(sections[1].paragraphs, ['Chapter 1', 'First line.', 'Second line.']);
      expect(sections[1].blocks.map((b) => b.type).toList(), [
        NovelBlockType.heading,
        NovelBlockType.text,
        NovelBlockType.image,
        NovelBlockType.text,
      ]);
      expect(sections[1].blocks[2].imageBytes, equals(pngBytes));
    });

    test('UnifiedNovelService extracts AnimeAnyway Sanity illustration blocks in order', () {
      final section = UnifiedNovelService.parseAnimeAnywayNextData(
        'Chapter 1',
        {
          'props': {
            'pageProps': {
              'chapter': {
                'content': [
                  {
                    '_type': 'block',
                    'style': 'normal',
                    'children': [
                      {'_type': 'span', 'text': 'Ichinose extended her hand.'},
                    ],
                  },
                  {'_type': 'horizontalLine'},
                  {'_type': 'readerSection', 'label': 'Part 2'},
                  {
                    '_type': 'image',
                    'asset': {
                      '_ref': 'image-09779d2ff988ea23846805b0c78a8ec1dbeaa1e6-2000x2808-webp',
                      '_type': 'reference',
                    },
                  },
                  {
                    '_type': 'block',
                    'style': 'normal',
                    'children': [
                      {'_type': 'span', 'text': 'Horikita nodded slowly.'},
                    ],
                  },
                ],
              },
            },
          },
        },
      );

      expect(section.paragraphs, [
        'Ichinose extended her hand.',
        'Horikita nodded slowly.',
      ]);
      expect(section.blocks.map((b) => b.type).toList(), [
        NovelBlockType.text,
        NovelBlockType.divider,
        NovelBlockType.heading,
        NovelBlockType.image,
        NovelBlockType.text,
      ]);
      expect(
        section.blocks[3].imageUrl,
        'https://cdn.sanity.io/images/m1xj6lbt/production/09779d2ff988ea23846805b0c78a8ec1dbeaa1e6-2000x2808.webp',
      );
    });

    testWidgets('NovelReaderScreen renders inline EPUB illustration Image alongside text', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = StorageService(prefs);
      final historyProv = HistoryProvider(storage);

      final pngBytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
      );
      final archive = Archive()
        ..addFile(ArchiveFile.string(
          'META-INF/container.xml',
          '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>',
        ))
        ..addFile(ArchiveFile.string(
          'content.opf',
          '<package xmlns="http://www.idpf.org/2007/opf"><manifest>'
              '<item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>'
              '<item id="p1" href="p1.png" media-type="image/png"/>'
              '</manifest><spine><itemref idref="c1"/></spine></package>',
        ))
        ..addFile(ArchiveFile.string(
          'ch1.xhtml',
          '<html><body><p>Opening line.</p><img src="p1.png"/></body></html>',
        ))
        ..addFile(ArchiveFile('p1.png', pngBytes.length, pngBytes));
      final epubBytes = ZipEncoder().encode(archive);

      final mockClient = MockClient((req) async {
        return http.Response.bytes(epubBytes, 200);
      });
      final novelSvc = UnifiedNovelService(client: mockClient);

      await tester.pumpWidget(
        ChangeNotifierProvider<HistoryProvider>.value(
          value: historyProv,
          child: MaterialApp(
            home: NovelReaderScreen(
              seriesTitle: 'Test LN',
              volumes: const [
                NovelVolume(
                  id: 'v1',
                  title: 'Volume 1',
                  sourceName: 'bunkobon',
                  sourceBadge: 'Bunkobon • Official',
                  readerType: 'bunkobon_epub',
                  epubUrl: 'https://example.com/v1.epub',
                ),
              ],
              novelService: novelSvc,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Opening line.'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
    });

    testWidgets('MangaDetailScreen recovers Kaguya chapters from MangaKatana when MangaBall only has cdn_1', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = StorageService(prefs);
      final bookmarkProv = BookmarkProvider(storage);
      final historyProv = HistoryProvider(storage);
      final settingsProv = SettingsProvider(storage);

      final mockClient = MockClient((req) async {
        final url = req.url.toString();
        if (url == 'https://mangaball.net/api/v1/title/197') {
          return http.Response(
            jsonEncode({
              'data': {
                'id': '197',
                'name': 'Kaguya-sama: Love is War',
                'alternateName': ["Kaguya-sama wa Kokurasetai: Tensai-tachi no Ren'ai Zunousen"],
                'description': 'Student council romance.',
                'tags': [
                  {'name': 'Comedy'},
                  {'name': 'Romance'}
                ],
                'status': 'completed',
              },
            }),
            200,
          );
        }
        if (url == 'https://mangaball.net/api/v1/chapter/chapter-listing-by-title-id') {
          return http.Response(
            jsonEncode({
              'data': [
                {'id': 'cf1', 'lang': 'en', 'number': 1, 'storage': 'cdn_1'},
              ],
            }),
            200,
          );
        }
        if (req.url.host == 'comix.to') {
          return http.Response('', 403);
        }
        if (req.url.host == 'mangakatana.com' && req.url.queryParameters.containsKey('search')) {
          return http.Response('''
            <div id="book_list">
              <div class="item" data-id="991">
                <div class="wrap_img"><img src="https://example.com/color.jpg"/></div>
                <h3 class="title"><a href="https://mangakatana.com/manga/kaguya-color.991">Kaguya-sama: Love is War - Full Color</a></h3>
              </div>
              <div class="item" data-id="15524">
                <div class="wrap_img"><img src="https://example.com/main.jpg"/></div>
                <h3 class="title"><a href="https://mangakatana.com/manga/kaguya-main.15524">Kaguya-sama wa Kokurasetai - Tensai-tachi no Renai Zunousen</a></h3>
              </div>
            </div>
          ''', 200);
        }
        if (url == 'https://mangakatana.com/manga/kaguya-main.15524') {
          return http.Response('''
            <div class="info"><h1 class="heading">Kaguya-sama wa Kokurasetai - Tensai-tachi no Renai Zunousen</h1></div>
            <div class="chapters"><table><tbody>
              <tr><td><div class="chapter"><a href="https://mangakatana.com/manga/kaguya-main.15524/c2">Chapter 2</a></div></td><td class="update_time">Oct-25-2022</td></tr>
              <tr><td><div class="chapter"><a href="https://mangakatana.com/manga/kaguya-main.15524/c1">Chapter 1</a></div></td><td class="update_time">Oct-24-2022</td></tr>
            </tbody></table></div>
          ''', 200);
        }
        return http.Response('', 404);
      });

      const mbSummary = MangaSummary(
        id: '197',
        title: 'Kaguya-sama: Love is War',
        url: 'https://mangaball.net/title-detail/197',
        coverImage: '',
        status: 'Completed',
        source: 'mangaball',
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<BookmarkProvider>.value(value: bookmarkProv),
            ChangeNotifierProvider<HistoryProvider>.value(value: historyProv),
            ChangeNotifierProvider<SettingsProvider>.value(value: settingsProv),
          ],
          child: MaterialApp(
            home: MangaDetailScreen(
              summary: mbSummary,
              mangaBallService: MangaBallService(client: mockClient),
              mangaKatanaService: MangaKatanaService(client: mockClient),
              comixService: ComixService(client: mockClient),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Chapters (2)'), findsOneWidget);
      expect(find.text('Chapter 2'), findsOneWidget);
      expect(find.text('No chapters found.'), findsNothing);
    });

    test('MGekoService HTML parsers & MangaChapterMerger complete gapped MangaBall chapters', () async {
      const searchHtml = '''
        <li class="novel-item">
          <a href="/manga/inochi-no-tabekata/" title="Inochi no Tabekata">
            <img class="lazy" data-src="/media/manga_covers/inochi.jpg" />
            <h4 class="novel-title">Inochi no Tabekata</h4>
          </a>
        </li>
      ''';
      final hits = MGekoService.parseSearchHtml(searchHtml);
      expect(hits.length, equals(1));
      expect(hits.first.source, equals('mgeko'));
      expect(hits.first.url, equals('https://www.mgeko.cc/manga/inochi-no-tabekata/'));
      expect(hits.first.coverImage, equals('https://www.mgeko.cc/media/manga_covers/inochi.jpg'));

      const chaptersHtml = '''
        <li data-chapterno="1"><a href="/reader/en/inochi-no-tabekata-chapter-19-2-eng-li/"><strong class="chapter-title"> 19-2-eng-li </strong><time datetime="Nov. 27, 2026"></time></a></li>
        <li data-chapterno="1"><a href="/reader/en/inochi-no-tabekata-chapter-10-5-eng-li/"><strong class="chapter-title"> 10-5-eng-li </strong><time datetime="Jul. 29, 2026"></time></a></li>
        <li data-chapterno="1"><a href="/reader/en/inochi-no-tabekata-chapter-1-eng-li/"><strong class="chapter-title"> 1-eng-li </strong><time datetime="Jan. 1, 2026"></time></a></li>
      ''';
      final mgekoChapters = MGekoService.parseChaptersHtml(chaptersHtml);
      expect(mgekoChapters.map((c) => c.chapterNumber).toList(), equals([19.2, 10.5, 1.0]));

      const readerHtml = '''
        <div id="chapter-reader">
          <img class="mgr-page" src="https://imgsrv5.com/mg2/ch1/0.jpg" id="image-1">
          <img class="mgr-page" src="https://imgsrv5.com/mg2/ch1/1.jpg" id="image-2">
        </div>
      ''';
      final pages = MGekoService.parsePageImagesHtml(readerHtml);
      expect(pages.map((p) => p.url).toList(), equals([
        'https://imgsrv5.com/mg2/ch1/0.jpg',
        'https://imgsrv5.com/mg2/ch1/1.jpg',
      ]));

      // Sparse MangaBall chapters starting at 10.5 or jumping 61 -> 142 should trigger merge
      final sparseInochi = [
        const MangaChapter(title: 'Ch. 19.2', url: 'https://mangaball.net/chapter-detail/192/', chapterNumber: 19.2),
        const MangaChapter(title: 'Ch. 10.5', url: 'https://mangaball.net/chapter-detail/105/', chapterNumber: 10.5),
      ];
      expect(MangaChapterMerger.isChapterListIncomplete(sparseInochi), isTrue);

      final merged = MangaChapterMerger.mergeChapters(sparseInochi, mgekoChapters);
      expect(merged.length, equals(3));
      expect(merged.map((c) => c.url).toList(), equals([
        'https://mangaball.net/chapter-detail/192/',
        'https://mangaball.net/chapter-detail/105/',
        'https://www.mgeko.cc/reader/en/inochi-no-tabekata-chapter-1-eng-li/',
      ]));

      final completeShort = [
        const MangaChapter(title: 'Ch. 2', url: 'u2', chapterNumber: 2.0),
        const MangaChapter(title: 'Ch. 1', url: 'u1', chapterNumber: 1.0),
      ];
      expect(MangaChapterMerger.isChapterListIncomplete(completeShort), isFalse);
    });

    testWidgets('MangaDetailScreen automatically merges missing early chapters from MGeko when MangaBall is sparse', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final bookmarkProv = BookmarkProvider(storage);
      final historyProv = HistoryProvider(storage);
      final settingsProv = SettingsProvider(storage);

      final mockClient = MockClient((request) async {
        final url = request.url.toString();
        if (url.contains('mangaball.net/title-detail/inochi')) {
          return http.Response('<meta name="csrf-token" content="tok123"><div data-title-id="68515499702284f834178386"><h1>Inochi no Tabekata</h1></div>', 200);
        }
        if (url.contains('chapter-listing-by-title-id')) {
          return http.Response(jsonEncode({
            'code': 200,
            'ALL_CHAPTERS': [
              {
                'number_float': 19.2,
                'translations': [
                  {'id': 'mb192', 'name': 'Ch. 19.2', 'url': 'https://mangaball.net/chapter-detail/mb192/', 'language': 'en', 'storage': 'cdn_2', 'date': '2026-11-27'}
                ],
              },
              {
                'number_float': 10.5,
                'translations': [
                  {'id': 'mb105', 'name': 'Ch. 10.5', 'url': 'https://mangaball.net/chapter-detail/mb105/', 'language': 'en', 'storage': 'cdn_2', 'date': '2026-07-29'}
                ],
              },
              {
                'number_float': 1.0,
                'translations': [
                  {'id': 'mb1', 'name': 'Ch. 1', 'url': 'https://mangaball.net/chapter-detail/mb1/', 'language': 'en', 'storage': 'cdn_1', 'date': '2025-01-01'}
                ],
              },
            ],
          }), 200);
        }
        return http.Response('', 404);
      });

      final fakeMgeko = _FakeMGekoService();
      const mbSummary = MangaSummary(
        id: '68515499702284f834178386',
        title: 'Inochi no Tabekata',
        url: 'https://mangaball.net/title-detail/inochi-68515499702284f834178386',
        coverImage: '',
        status: 'Ongoing',
        source: 'mangaball',
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<BookmarkProvider>.value(value: bookmarkProv),
            ChangeNotifierProvider<HistoryProvider>.value(value: historyProv),
            ChangeNotifierProvider<SettingsProvider>.value(value: settingsProv),
          ],
          child: MaterialApp(
            home: MangaDetailScreen(
              summary: mbSummary,
              mangaBallService: MangaBallService(client: mockClient),
              mangaKatanaService: MangaKatanaService(client: mockClient),
              comixService: ComixService(client: mockClient),
              mgekoService: fakeMgeko,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Chapters (4)'), findsOneWidget);
      expect(find.text('Ch. 19.2'), findsOneWidget);
      expect(find.text('Ch. 10.5'), findsOneWidget);
      expect(find.text('Ch. 2'), findsOneWidget);
      expect(find.text('Ch. 1'), findsOneWidget);
    });

    test('MangaKatanaService handles exact-title single-manga redirect even with author sidebar cards', () {
      const redirectedDetailHtml = '''
        <html>
          <head>
            <link rel="canonical" href="https://mangakatana.com/manga/genshin-impact.25322" />
          </head>
          <body>
            <div class="info">
              <h1 class="heading">Genshin Impact</h1>
              <div class="alt_name">Yuanshen ; 原神 project</div>
              <div class="d-cell-small value status ongoing">Ongoing</div>
              <div class="genres"><a href="/genre/fantasy">Fantasy</a><a href="/genre/manhua">Manhua</a></div>
            </div>
            <div class="cover"><img src="https://mangakatana.com/imgs/genshin.jpg" /></div>
            <div id="single_book_sidebar">
              <div class="item" data-id="19448">
                <h3 class="title"><a href="https://mangakatana.com/manga/honkai-impact-3.19448">Honkai Impact 3</a></h3>
              </div>
              <div class="item" data-id="21263">
                <h3 class="title"><a href="https://mangakatana.com/manga/honkai-impact-3-moon-shadow.21263">Honkai Impact 3 - Moon Shadow</a></h3>
              </div>
            </div>
          </body>
        </html>
      ''';

      final items = MangaKatanaService.parseListHtml(redirectedDetailHtml);
      expect(items.length, equals(1));
      expect(items.first.id, equals('25322'));
      expect(items.first.title, equals('Genshin Impact'));
      expect(items.first.url, equals('https://mangakatana.com/manga/genshin-impact.25322'));
      expect(items.first.altTitles, contains('Yuanshen'));
      expect(items.first.status, equals('Ongoing'));
    });

    test('XComicService parses search cards, deduplicates detail chapters, and extracts Qwik imageUrls', () {
      const searchHtml = '''
        <div class="flex border-b border-b-base-200 pb-5 relative">
          <div><a href="/title/jwxbab"><img alt="Sweet Fever - Genshin Impact dj" src="/_f/31/Qp/yN9pQ.webp"></a></div>
          <div>
            <div><a href="/title/jwxbab" class="link link-hover link-pri">Sweet Fever - <span class="highlight-text">Genshin</span> <span class="highlight-text">Impact</span> dj</a></div>
            <div class="text-sm opacity-75">PCROW</div>
          </div>
        </div>
        <div class="flex border-b border-b-base-200 pb-5 relative">
          <div><a href="/title/qmayx"><img alt="Genshin Impact" src="/_f/1b/3d9/genshin.webp"></a></div>
          <div>
            <div><a href="/title/qmayx" class="link link-hover link-pri"><span class="highlight-text">Genshin</span> <span class="highlight-text">Impact</span></a></div>
            <div class="text-xs opacity-60">Genshin Selevents / Yuanshen</div>
            <div class="text-yellow-500">★</div><span>9.1</span>
            <a href="/chapter/bbaokw7">Chapter 16: Pouring Wine</a>
          </div>
        </div>
      ''';

      final parsed = XComicService.parseListHtml(searchHtml);
      expect(parsed.length, equals(2));
      expect(parsed[0].isNsfw, isTrue);
      expect(parsed[1].id, equals('qmayx'));
      expect(parsed[1].isNsfw, isFalse);
      expect(parsed[1].coverImage, equals('https://xcomic.me/_f/1b/3d9/genshin.webp'));
      expect(parsed[1].rating, equals(9.1));
      expect(parsed[1].altTitles, containsAll(['Genshin Selevents', 'Yuanshen']));

      const detailHtml = '''
        <html>
          <head><meta name="description" content="Aeons ago, the elder elemental gods..."></head>
          <body>
            <h1><a href="/title/qmayx">Genshin Impact</a></h1>
            <img src="/_f/1b/3d9/genshin.webp">
            <a href="/chapter/agoxoqp">Ch.016</a>
            <a href="/chapter/bbaokw7">Chapter 16: Pouring Wine</a>
            <a href="/chapter/ma52jq">Chapter 4</a>
          </body>
        </html>
      ''';
      final detail = XComicService.parseDetailHtml(detailHtml, parsed[1]);
      expect(detail.description, startsWith('Aeons ago'));
      expect(detail.chapters.length, equals(2));
      expect(detail.chapters.first.title, equals('Chapter 16: Pouring Wine'));
      expect(detail.chapters.first.chapterNumber, equals(16.0));
      expect(detail.chapters.last.chapterNumber, equals(4.0));

      const readerHtml = '''
        <script type="qwik/json">{"refs":{},"objs":["imageUrls",4,[0,"https://i05.img01.org/p1.webp",0,"https://i01.img02.org/p2.webp"]]}</script>
      ''';
      final pages = XComicService.parseChapterPagesHtml(readerHtml);
      expect(pages.map((p) => p.url).toList(), equals([
        'https://i05.img01.org/p1.webp',
        'https://i01.img02.org/p2.webp',
      ]));
    });

    testWidgets('MangaDetailScreen recovers Genshin Impact chapters from MangaKatana single-page redirect when MangaBall has 0 cdn_2 chapters', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final bookmarkProv = BookmarkProvider(storage);
      final historyProv = HistoryProvider(storage);
      final settingsProv = SettingsProvider(storage);

      final mockClient = MockClient((request) async {
        final url = request.url.toString();
        if (url.contains('mangaball.net/title-detail/genshin')) {
          return http.Response('<meta name="csrf-token" content="tok1"><div data-title-id="685270e56908629fc2c824f8"><h1>Genshin Impact</h1></div>', 200);
        }
        if (url.contains('chapter-listing-by-title-id')) {
          return http.Response(jsonEncode({'code': 200, 'ALL_CHAPTERS': []}), 200);
        }
        if (url.contains('mangakatana.com/?search=Genshin')) {
          return http.Response('''
            <link rel="canonical" href="https://mangakatana.com/manga/genshin-impact.25322" />
            <div class="info"><h1 class="heading">Genshin Impact</h1></div>
            <div class="item" data-id="19448"><h3 class="title"><a href="https://mangakatana.com/manga/honkai-impact-3.19448">Honkai Impact 3</a></h3></div>
          ''', 200);
        }
        if (url == 'https://mangakatana.com/manga/genshin-impact.25322') {
          return http.Response('''
            <div class="info"><h1 class="heading">Genshin Impact</h1></div>
            <div class="chapters"><table><tbody>
              <tr><td><div class="chapter"><a href="https://mangakatana.com/manga/genshin-impact.25322/c16">Chapter 16: Pouring wine</a></div></td><td class="update_time">Nov-08-2020</td></tr>
              <tr><td><div class="chapter"><a href="https://mangakatana.com/manga/genshin-impact.25322/c1">Chapter 1</a></div></td><td class="update_time">Nov-07-2020</td></tr>
            </tbody></table></div>
          ''', 200);
        }
        return http.Response('', 404);
      });

      const mbSummary = MangaSummary(
        id: '685270e56908629fc2c824f8',
        title: 'Genshin Impact',
        url: 'https://mangaball.net/title-detail/genshin-impact-685270e56908629fc2c824f8',
        coverImage: '',
        status: 'Ongoing',
        source: 'mangaball',
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<BookmarkProvider>.value(value: bookmarkProv),
            ChangeNotifierProvider<HistoryProvider>.value(value: historyProv),
            ChangeNotifierProvider<SettingsProvider>.value(value: settingsProv),
          ],
          child: MaterialApp(
            home: MangaDetailScreen(
              summary: mbSummary,
              mangaBallService: MangaBallService(client: mockClient),
              mangaKatanaService: MangaKatanaService(client: mockClient),
              comixService: ComixService(client: mockClient),
              xcomicService: XComicService(client: mockClient),
              mgekoService: MGekoService(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Chapters (2)'), findsOneWidget);
      expect(find.text('Chapter 16: Pouring wine'), findsOneWidget);
      expect(find.text('Chapter 1'), findsOneWidget);
      expect(find.text('No chapters found.'), findsNothing);
    });

    test('MangaBallService keeps non-cdn_1 storages while skipping Cloudflare-gated cdn_1', () {
      const summary = MangaSummary(
        id: 't1',
        title: 'Test Title',
        url: 'https://mangaball.net/title-detail/t1',
        coverImage: '',
        source: 'mangaball',
      );
      final detail = MangaBallService.parseDetailJson(
        summary,
        chapterListJson: [
          {'id': 'c1', 'number': 1, 'storage': 'cdn_1', 'lang': 'en'},
          {'id': 'c2', 'number': 2, 'storage': 'cdn_2', 'lang': 'en'},
          {'id': 'c3', 'number': 3, 'storage': 'cdn_3', 'lang': 'en'},
        ],
      );
      expect(detail.chapters.map((c) => c.chapterNumber).toList(), equals([3.0, 2.0]));
    });

    testWidgets('MangaDetailScreen source dropdown switches between All Sources and individual sources', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final bookmarkProv = BookmarkProvider(storage);
      final historyProv = HistoryProvider(storage);
      final settingsProv = SettingsProvider(storage);

      final mockClient = MockClient((request) async {
        final url = request.url.toString();
        if (url.contains('api.mangaball.net/api/v1/title/or1')) {
          return http.Response(jsonEncode({'code': 200, 'status': 'success', 'data': {'id': 'or1', 'name': 'Omniscient Reader'}}), 200);
        }
        if (url.contains('chapter-listing-by-title-id')) {
          return http.Response(jsonEncode({
            'code': 200,
            'status': 'success',
            'data': [
              {'id': 'mb316', 'number': 316, 'name': 'Ch. 316', 'storage': 'cdn_2', 'lang': 'en'},
            ],
          }), 200);
        }
        if (url.contains('xcomic.me/search')) {
          return http.Response('''
            <div class="flex border-b">
              <a href="/title/ae7py"><img alt="Omniscient Reader" src="/_f/or.webp"></a>
              <a href="/title/ae7py" class="link link-hover link-pri">Omniscient Reader</a>
            </div>
          ''', 200);
        }
        if (url.contains('xcomic.me/title/ae7py')) {
          return http.Response('''
            <h1><a href="/title/ae7py">Omniscient Reader</a></h1>
            <a href="/chapter/xc318">Chapter 318</a>
            <a href="/chapter/xc317">Chapter 317</a>
          ''', 200);
        }
        return http.Response('', 404);
      });

      const mbSummary = MangaSummary(
        id: 'or1',
        title: 'Omniscient Reader',
        url: 'https://mangaball.net/title-detail/or1',
        coverImage: '',
        status: 'Ongoing',
        source: 'mangaball',
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<BookmarkProvider>.value(value: bookmarkProv),
            ChangeNotifierProvider<HistoryProvider>.value(value: historyProv),
            ChangeNotifierProvider<SettingsProvider>.value(value: settingsProv),
          ],
          child: MaterialApp(
            home: MangaDetailScreen(
              summary: mbSummary,
              mangaBallService: MangaBallService(client: mockClient),
              mangaKatanaService: MangaKatanaService(client: mockClient),
              comixService: ComixService(client: mockClient),
              xcomicService: XComicService(client: mockClient),
              mgekoService: MGekoService(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Merged default: All Sources has all 3 chapters
      expect(find.text('Chapters (3)'), findsOneWidget);
      expect(find.text('Chapter 318'), findsOneWidget);
      expect(find.text('Ch. 316'), findsOneWidget);

      // Switch dropdown to XComic (2) — verify Comix.to is not offered
      await tester.tap(find.text('All Sources'));
      await tester.pumpAndSettle();
      expect(find.text('Comix.to'), findsNothing);
      await tester.tap(find.text('XComic (2)').last);
      await tester.pumpAndSettle();

      expect(find.text('Chapters (2)'), findsOneWidget);
      expect(find.text('Chapter 318'), findsOneWidget);
      expect(find.text('Ch. 316'), findsNothing);

      // Switch dropdown to MangaBall (1)
      await tester.tap(find.text('XComic (2)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('MangaBall (1)').last);
      await tester.pumpAndSettle();

      expect(find.text('Chapters (1)'), findsOneWidget);
      expect(find.text('Ch. 316'), findsOneWidget);
      expect(find.text('Chapter 318'), findsNothing);
    });
  });
}

class _FakeMGekoService extends MGekoService {
  @override
  Future<List<MangaSummary>> searchManga(String query) async {
    return const [
      MangaSummary(
        id: 'inochi-no-tabekata',
        title: 'Inochi no Tabekata',
        url: 'https://www.mgeko.cc/manga/inochi-no-tabekata/',
        coverImage: '',
        source: 'mgeko',
      ),
    ];
  }

  @override
  Future<MangaDetail?> getMangaDetail(MangaSummary summary) async {
    return MangaDetail(
      summary: summary,
      chapters: const [
        MangaChapter(title: 'Ch. 19.2', url: 'https://www.mgeko.cc/reader/en/ch-19-2/', chapterNumber: 19.2, groupName: 'MGeko'),
        MangaChapter(title: 'Ch. 10.5', url: 'https://www.mgeko.cc/reader/en/ch-10-5/', chapterNumber: 10.5, groupName: 'MGeko'),
        MangaChapter(title: 'Ch. 2', url: 'https://www.mgeko.cc/reader/en/ch-2/', chapterNumber: 2.0, groupName: 'MGeko'),
        MangaChapter(title: 'Ch. 1', url: 'https://www.mgeko.cc/reader/en/ch-1/', chapterNumber: 1.0, groupName: 'MGeko'),
      ],
    );
  }
}
