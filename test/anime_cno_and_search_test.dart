import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anitube/core/models/anime.dart';
import 'package:anitube/core/models/episode.dart';
import 'package:anitube/core/models/stream_source.dart';
import 'package:anitube/core/services/anilist_service.dart';
import 'package:anitube/core/services/animegg_scraper.dart';
import 'package:anitube/core/services/anisearch_service.dart';
import 'package:anitube/core/services/aniskip_service.dart';
import 'package:anitube/core/services/anizip_service.dart';
import 'package:anitube/core/services/gogo_scraper.dart';
import 'package:anitube/core/services/hianime_scraper.dart';
import 'package:anitube/core/services/hls_proxy_service.dart';
import 'package:anitube/core/services/live_action_service.dart';
import 'package:anitube/core/services/nsfw_sources_service.dart';
import 'package:anitube/core/services/storage_service.dart';
import 'package:anitube/core/services/subtitle_service.dart';
import 'package:anitube/providers/anime_provider.dart';
import 'package:anitube/providers/player_provider.dart';
import 'package:anitube/providers/settings_provider.dart';
import 'package:anitube/ui/screens/search_screen.dart';

class _NoOpSubtitleService extends SubtitleService {
  _NoOpSubtitleService(http.Client client) : super(client: client);

  @override
  Future<List<SubtitleTrack>> fetchMultiProviderSubtitles({
    required String title,
    int? season,
    int? episode,
    bool isMovie = false,
    int? year,
    String? imdbId,
    String? tmdbId,
  }) async =>
      const [];

  @override
  Future<List<SubtitleCue>> loadSubtitles(
    String url, {
    Map<String, String>? headers,
  }) async =>
      const [];
}

void main() {
  group('Beta Cno Anime Fallback & General Search', () {
    test(
      'PlayerProvider falls back to Beta Cno when primary Anime servers fail or return empty',
      () async {
        addTearDown(HlsProxyService.instance.stop);

        final requestedUrls = <String>[];
        final mockClient = MockClient((request) async {
          final url = request.url.toString();
          requestedUrls.add(url);

          if (url.contains('beta.cno.to/screen-api/search')) {
            return http.Response(
              jsonEncode({
                'results': [
                  {
                    'id': 99881,
                    'type': 'tv',
                    'title': 'Chainsaw Man',
                    'poster': '/csm.jpg',
                    'date': '2022-10-12',
                    'rating': 8.6,
                    'genre_ids': [16, 10759],
                    'overview': 'Devil hunter story.',
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }

          if (url.contains('vidsrc.buzz/embed/tv/99881/2/3')) {
            return http.Response(
              '<script>var cfg={"list":[{"ref":"subRef1","name":"Original","lang":""},{"ref":"dubRef2","name":"English Dub","lang":"en"}]};</script>',
              200,
              headers: {'set-cookie': 'PHPSESSID=test123; path=/'},
            );
          }

          if (url.contains('vidsrc.buzz/pl/api.php') &&
              request.url.queryParameters['ref'] == 'dubRef2') {
            return http.Response(
              jsonEncode({
                'url': 'https://cdn.example.com/csm-s2-e3-dub.m3u8',
                'type': 'hls',
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }

          // Primary anime scrapers & auxiliary lookups fail fast offline
          return http.Response('Not Found', 404);
        });

        final liveAction = LiveActionService(
          client: mockClient,
          aniSearch: AniSearchService(client: mockClient),
        );
        final player = PlayerProvider(
          HiAnimeScraper(client: mockClient),
          aniListService: AniListService(client: mockClient),
          gogoScraper: GogoScraper(client: mockClient),
          animeggScraper: AnimeggScraper(client: mockClient),
          aniZipService: AniZipService(client: mockClient),
          aniSkipService: AniSkipService(client: mockClient),
          liveActionService: liveAction,
          nsfwService: NsfwSourcesService(client: mockClient),
          subtitleService: _NoOpSubtitleService(mockClient),
        );
        addTearDown(player.dispose);

        final anime = Anime(
          id: 173544,
          malId: 57555,
          title: 'Chainsaw Man 2nd Season',
          englishTitle: 'Chainsaw Man Season 2',
          nativeTitle: '',
          coverImage: '',
          description: '',
          format: 'TV',
          status: 'RELEASING',
          episodes: 12,
          seasonYear: 2025,
          averageScore: 86,
          genres: const ['Action'],
          studios: const [],
        );

        await player.loadAnime(
          anime,
          targetEpisodeNumber: 3,
          preferredCategory: 'dub',
          autoPlay: false,
        );

        expect(
          player.servers.any((s) => s.serverName == 'Beta Cno (Fallback)'),
          isTrue,
        );

        await player.selectEpisode(
          Episode(id: 'ep-3', number: 3, title: 'Episode 3'),
        );

        expect(player.errorMessage, isNull);
        expect(player.currentServer?.serverName, 'Beta Cno (Fallback)');
        expect(player.currentStream, isNotNull);
        expect(player.currentStream!.category, 'dub');
        // Wrapped via HlsProxyService because Beta Cno / VidSrc streams use session proxy relay
        expect(player.activeVideoUrl, startsWith('http://127.0.0.1:'));
        expect(
          requestedUrls.any((u) => u.contains('vidsrc.buzz/embed/tv/99881/2/3')),
          isTrue,
        );
        expect(
          requestedUrls.any((u) => u.contains('ref=dubRef2')),
          isTrue,
        );
      },
    );

    test(
      'AnimeProvider.search falls back to Beta Cno animated results when primary providers return empty',
      () async {
        final mockClient = MockClient((request) async {
          final url = request.url.toString();
          if (url.contains('graphql.anilist.co')) {
            return http.Response(
              jsonEncode({
                'data': {
                  'Page': {'media': []}
                }
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (url.contains('beta.cno.to/screen-api/search')) {
            return http.Response(
              jsonEncode({
                'results': [
                  {
                    'id': 4242,
                    'type': 'tv',
                    'title': 'Pluto Animated Special',
                    'poster': '/pluto.jpg',
                    'date': '2023-10-26',
                    'rating': 8.4,
                    'genre_ids': [16, 18],
                    'overview': 'Animated thriller missing from primary index.',
                  },
                  {
                    'id': 93405,
                    'type': 'tv',
                    'title': 'Squid Game',
                    'poster': '/squid.jpg',
                    'date': '2021-09-17',
                    'rating': 7.8,
                    'genre_ids': [18, 9648],
                    'overview': 'Live-action survival drama.',
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('Error', 400);
        });

        final animeProv = AnimeProvider(
          AniListService(client: mockClient),
          aniSearchService: AniSearchService(client: mockClient),
          liveActionService: LiveActionService(
            client: mockClient,
            aniSearch: AniSearchService(client: mockClient),
          ),
        );
        addTearDown(animeProv.dispose);

        await animeProv.search('pluto');

        expect(animeProv.isSearchLoading, isFalse);
        expect(animeProv.searchResults.length, 1);
        expect(animeProv.searchResults.first.displayTitle, 'Pluto Animated Special');
        expect(animeProv.searchResults.first.hianimeSlug, startsWith('live_action::beta_cno::'));
      },
    );

    testWidgets(
      'SearchScreen returns mocked Live Action results under All & Live Action, hides them under Anime, with zero overflows at 360x800',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = await StorageService.init();
        final settings = SettingsProvider(storage);
        settings.setDefaultLiveActionProvider('beta_cno');

        final mockClient = MockClient((request) async {
          final url = request.url.toString();
          if (url.contains('graphql.anilist.co')) {
            return http.Response(
              jsonEncode({
                'data': {
                  'Page': {'media': []}
                }
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (url.contains('beta.cno.to/screen-api/search')) {
            final q = (request.url.queryParameters['q'] ?? '').toLowerCase();
            if (q.contains('zzznomatchzzz')) {
              return http.Response(
                jsonEncode({'results': []}),
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            return http.Response(
              jsonEncode({
                'results': [
                  {
                    'id': 93405,
                    'type': 'tv',
                    'title': 'Squid Game',
                    'poster': '',
                    'date': '2021-09-17',
                    'rating': 7.8,
                    'genre_ids': [18, 9648],
                    'overview': 'Korean survival thriller series.',
                  },
                  {
                    'id': 93406,
                    'type': 'movie',
                    'title': 'Squid Game: The Movie',
                    'poster': '',
                    'date': '2024-05-01',
                    'rating': 7.1,
                    'genre_ids': [28, 18],
                    'overview': 'Feature cut.',
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('Bad Request', 400);
        });

        final aniSearch = AniSearchService(client: mockClient);
        final liveAction = LiveActionService(
          client: mockClient,
          aniSearch: aniSearch,
        );
        final animeProv = AnimeProvider(
          AniListService(client: mockClient),
          aniSearchService: aniSearch,
          liveActionService: liveAction,
        );

        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<SettingsProvider>.value(value: settings),
              ChangeNotifierProvider<AnimeProvider>.value(value: animeProv),
            ],
            child: MaterialApp(
              theme: ThemeData.dark(),
              home: SearchScreen(liveActionService: liveAction),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('All'), findsAtLeastNWidgets(1));
        expect(find.text('Anime'), findsOneWidget);
        expect(find.text('Live Action'), findsOneWidget);

        await tester.enterText(find.byType(TextField), 'squid game');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();

        // Scope: All -> shows Live Action & Movie badges and cards
        expect(tester.takeException(), isNull);
        expect(find.text('Squid Game'), findsAtLeastNWidgets(1));
        expect(find.text('Squid Game: The Movie'), findsAtLeastNWidgets(1));
        expect(find.text('LIVE ACTION'), findsOneWidget);
        expect(find.text('MOVIE'), findsOneWidget);

        // Scope: Live Action -> keeps Squid Game results
        await tester.tap(find.text('Live Action'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Squid Game'), findsAtLeastNWidgets(1));

        // Scope: Anime -> hides Live Action results cleanly and shows empty state
        await tester.tap(find.text('Anime'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Squid Game'), findsNothing);
        expect(find.text('No anime found for "squid game"'), findsOneWidget);

        // Switching back to All and searching a query with zero matches shows 'No results found for "..."'
        await tester.tap(find.text('All').first);
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'zzznomatchzzz');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('No results found for "zzznomatchzzz"'), findsOneWidget);
      },
    );
  });
}
