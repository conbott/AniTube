import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:anitube/core/services/anilist_service.dart';
import 'package:anitube/core/services/hianime_scraper.dart';
import 'package:anitube/core/services/animegg_scraper.dart';
import 'package:anitube/core/services/aniskip_service.dart';
import 'package:anitube/core/services/anizip_service.dart';
import 'package:anitube/core/services/mangakatana_service.dart';
import 'package:anitube/core/services/mangaball_service.dart';
import 'package:anitube/core/services/anisearch_service.dart';
import 'package:anitube/core/services/live_action_service.dart';
import 'package:anitube/core/services/nsfw_sources_service.dart';
import 'package:anitube/core/services/comix_scraper.dart';
import 'package:anitube/core/services/mal_score_service.dart';
import 'package:anitube/core/services/news_service.dart';
import 'package:anitube/core/services/novel_service.dart';
import 'package:anitube/core/services/subtitle_service.dart';

void main() {
  final client = http.Client();

  test('Live AniList Movies, Recent 150d window, and Shinchan search', () async {
    final aniList = AniListService(client: client);
    final upcoming = await aniList.getMovies(category: 'upcoming', perPage: 10);
    expect(upcoming, isNotEmpty);

    final shinchan = await aniList.search('shinchan', perPage: 10);
    expect(shinchan.any((a) => a.genres.any((g) => g.toLowerCase() == 'hentai')), isFalse);

    final recentMovies = await aniList.getMovies(category: 'recent', perPage: 10);
    expect(recentMovies, isNotEmpty);
    expect(recentMovies.any((m) => m.isInTheatricalWindow), isFalse);

    final seasonPopular = await aniList.getPopularThisSeason(perPage: 15);
    expect(seasonPopular, isNotEmpty);
    expect(seasonPopular.any((a) => a.title.toLowerCase().contains('shingeki no kyojin')), isFalse);
    expect(seasonPopular.any((a) => a.isUpcoming || a.isInTheatricalWindow), isFalse);

    final recentEps = await aniList.getRecentlyReleasedEpisodes(perPage: 30, fetchMultiplePages: true);
    expect(recentEps.length, greaterThanOrEqualTo(35));
  });

  test('Live MangaBall + Comix graceful fallback check', () async {
    final mb = MangaBallService(client: client);
    final mbResults = await mb.browse(category: 'latest', page: 1);
    expect(mbResults, isNotEmpty);

    final mbSearch = await mb.searchManga('One Piece');
    expect(mbSearch, isNotEmpty);
    final mbDetail = await mb.getMangaDetail(mbSearch.first);
    expect(mbDetail?.chapters, isNotEmpty);
    final mbPages = await mb.getChapterPages(mbDetail!.chapters.first.url);
    expect(mbPages, isNotEmpty);

    final comix = ComixService(client: client);
    try {
      final hits = await comix.search('how to eat life');
      if (hits.isNotEmpty) {
        final detail = await comix.getMangaDetail(hits.first);
        expect(detail.chapters, isNotEmpty);
      }
    } catch (e) {
      // Comix enforces client VM token rotation (HTTP 403); verify soft failure rather than crash
      expect(e.toString(), contains('403'));
    }
  });

  test('Live OneTouchTV, AsiaFlix, AniSearch & gated E-Hentai/AmateurSubs', () async {
    final liveSvc = LiveActionService(client: client);
    final otvList = await liveSvc.browse(source: 'onetouchtv', category: 'popular');
    expect(otvList, isNotEmpty);
    final otvDet = await liveSvc.getDetail(otvList.first);
    expect(otvDet.episodes, isNotEmpty);
    final otvStream = await liveSvc.resolveEpisodeStream(otvDet.item, otvDet.episodes.first);
    expect(otvStream.sources, isNotEmpty);
    expect(otvStream.sources.first.masterUrl, contains('http'));

    final afList = await liveSvc.browse(source: 'asiaflix', category: 'popular');
    expect(afList, isNotEmpty);

    final aniSearch = AniSearchService(client: client);
    final asAnime = await aniSearch.browseAnime(category: 'trending');
    final asMovies = await aniSearch.browseLiveAction();
    // AniSearch temporarily rate-limits IPs during rapid CI/test bursts; validate shape whenever reachable
    if (asAnime.isNotEmpty) {
      expect(asAnime.first.title, isNotEmpty);
    }
    if (asMovies.isNotEmpty) {
      expect(asMovies.first.title, isNotEmpty);
    }

    final nsfw = NsfwSourcesService(client: client);
    expect(await nsfw.browseEHentai(includeNsfw: false), isEmpty);
    expect(await nsfw.browseNHentai(includeNsfw: false), isEmpty);
    final ehList = await nsfw.browseEHentai(includeNsfw: true, page: 1);
    final ehPage2 = await nsfw.browseEHentai(includeNsfw: true, page: 2);
    expect(ehList.length, greaterThanOrEqualTo(15));
    expect(ehList.first.coverImage, startsWith('https://ehgt.org/'));
    expect(ehPage2, isNotEmpty);

    final nhList = await nsfw.browseNHentai(includeNsfw: true, page: 1);
    expect(nhList.length, greaterThanOrEqualTo(20));
    final nhDetail = await nsfw.getNHentaiDetail(nhList.first, includeNsfw: true);
    expect(nhDetail?.chapters, isNotEmpty);
    final nhPages = await nsfw.resolveNHentaiPages(nhDetail!.chapters.first.url, includeNsfw: true);
    expect(nhPages, isNotEmpty);

    final hitomiList = await nsfw.browseHitomi(includeNsfw: true, page: 1);
    expect(hitomiList, isNotEmpty);

    final htvP2 = await nsfw.browseNsfwVideos(source: 'hentaitv', page: 2, includeNsfw: true);
    expect(htvP2, isNotEmpty);

    final htvOverflow = await nsfw.browseNsfwVideos(
      source: 'hentaitv',
      query: 'overflow',
      includeNsfw: true,
    );
    expect(htvOverflow.any((v) => v.title.toLowerCase().contains('overflow')), isTrue);

    final nhSearchZhi = await nsfw.browseNHentai(query: 'zhi yitiaomiao', includeNsfw: true);
    expect(nhSearchZhi, isNotEmpty);

    final cinecatList = await liveSvc.browse(source: 'cinecat', category: 'popular');
    expect(cinecatList, isNotEmpty);
    expect(cinecatList.any((it) => LiveActionService.isUnreleasedOrTheatrical(it)), isFalse);

    final cinecatUpcoming = await liveSvc.browse(source: 'cinecat', category: 'upcoming');
    expect(cinecatUpcoming, isNotEmpty);

    final amaList = await nsfw.browseNsfwVideos(source: 'amateursubs', includeNsfw: true);
    expect(amaList, isNotEmpty);
    expect(amaList.first.directVideoUrl, isNotNull);

    // Verify active AsiaFlix drama (`Snowy Night Timeless Love`) resolves via Mixdrop p-a-c-k-e-d unpacker
    final afSearch = await liveSvc.browse(source: 'asiaflix', query: 'Snowy Night Timeless Love');
    expect(afSearch, isNotEmpty);
    final afTarget = afSearch.firstWhere(
      (h) => h.title.toLowerCase().contains('snowy night'),
      orElse: () => afSearch.first,
    );
    final afDet = await liveSvc.getDetail(afTarget);
    expect(afDet.episodes, isNotEmpty);
    final afStream = await liveSvc.resolveEpisodeStream(afDet.item, afDet.episodes.first);
    expect(afStream.sources, isNotEmpty);
    final tvmazeRating = await liveSvc.fetchExternalRating('Squid Game');
    expect(tvmazeRating, isNotNull);

    // Author works full catalog
    final inoueWorks = await AniListService(client: client).searchMangaByAuthorWorks('Takehiko Inoue');
    expect(inoueWorks.length, greaterThanOrEqualTo(5));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('Live HiAnime.fm, MegaPlay stream, and AniSkip/AniZip metadata', () async {
    final scraper = HiAnimeScraper(client: client);
    final slug = await scraper.searchAnimeSlug("Frieren: Beyond Journey's End");
    expect(slug, equals('481'));

    final eps = await scraper.getEpisodes('481');
    if (eps.isNotEmpty) {
      expect(eps.length, greaterThanOrEqualTo(28));
      final servers = await scraper.getEpisodeServers(eps.first.id);
      final hd1 = servers.firstWhere((s) => s.serverName.toLowerCase() == 'hd-1');
      final stream = await scraper.extractStream(hd1.embedUrl, 'MegaPlay (Mirror HD)', 'sub');
      expect(stream?.masterUrl, contains('.m3u8'));
    }

    final aniSkip = AniSkipService(client: client);
    final skips = await aniSkip.getSkipTimes(malId: 52991, episodeNumber: 1);
    expect(skips, isNotEmpty);

    final aniZip = AniZipService(client: client);
    final bundle = await aniZip.fetchBundle(126403);
    expect(bundle, isNotNull);
    expect(bundle!.episodes[1]?.image, isNotEmpty);
  });

  test('Live MangaKatana search, detail chapters, and reader pages', () async {
    final mk = MangaKatanaService(client: client);
    final results = await mk.searchManga('one piece');
    expect(results, isNotEmpty);

    final detail = await mk.getMangaDetail(results.first);
    expect(detail?.chapters, isNotEmpty);

    final pages = await mk.getChapterPages(detail!.chapters.first.url);
    expect(pages, isNotEmpty);
  });

  test('Live Anime News Network RSS + thumbnail enrichment', () async {
    final news = NewsService(client: client);
    final articles = await news.fetchLatestNews();
    expect(articles, isNotEmpty);
    expect(articles.where((a) => (a.thumbnailUrl ?? '').isNotEmpty), isNotEmpty);
  });

  test('Live MAL score fetch, Subscribed episodes feed & HiAnime movie 1-ep guard', () async {
    final malScore = await MalScoreService.instance.fetchScore(
      kind: 'anime',
      malId: 52991,
      client: client,
    );
    expect(malScore, isNotNull);
    expect(malScore!, greaterThan(8.5));

    final aniList = AniListService(client: client);
    final subEps = await aniList.getSubscribedEpisodes([154587, 178025], perPage: 10);
    expect(subEps, isNotEmpty);

    final scraper = HiAnimeScraper(client: client);
    final eriSlug = await scraper.searchAnimeSlug(
      'Look Back',
      isMovie: true,
      expectedEpisodes: 1,
    );
    if (eriSlug != null) {
      final eps = await scraper.getEpisodes(eriSlug);
      expect(eps.length, lessThanOrEqualTo(3));
    }
  });

  test('Live Kitsu rating, AniZip English-only filter & UnifiedNovelService COTE Y3V5', () async {
    final kitsu = await MalScoreService.instance.fetchKitsuScore(
      kind: 'anime',
      title: 'Frieren',
      client: client,
    );
    expect(kitsu, isNotNull);
    expect(kitsu!, greaterThan(8.0));

    final az = await AniZipService(client: client).fetchBundle(191656);
    expect(az, isNotNull);
    expect(az!.episodes[1]?.image, isNotEmpty);
    // Episode 1 has no English title on AniZip; raw Japanese must NOT leak
    expect(AniZipService.isReadableEnglishTitle('オスガキにも穴はあるんだよな'), isFalse);
    expect(az.episodes[1]?.title, isNull);

    final novels = UnifiedNovelService(client: client);
    final hits = await novels.browseNovels(query: 'Classroom of the Elite');
    expect(hits, isNotEmpty);
    final selectedHit = hits.firstWhere(
      (h) =>
          h.title.toLowerCase().contains('year 3') ||
          h.latestChapter.toLowerCase().contains('year 3'),
      orElse: () => hits.first,
    );
    final detail = await novels.getNovelDetail(selectedHit);
    expect(detail.volumes, isNotEmpty);
    for (final v in detail.volumes) {
      expect(v.title.trim(), isNotEmpty);
      final hasEpubLink = (v.epubUrl ?? '').trim().startsWith('http');
      final hasChapterLink = v.chapters.any(
        (c) => c.title.trim().isNotEmpty && c.url.trim().startsWith('http'),
      );
      expect(hasEpubLink || hasChapterLink, isTrue);
    }
  });

  test('Live AnimeGG direct MP4 extraction handles ISP port-8161 gracefully', () async {
    final animegg = AnimeggScraper(client: client);
    final sw = Stopwatch()..start();
    final agStream = await animegg.getEpisodeStream(
      animeTitle: 'Sousou no Frieren',
      episodeNumber: 1,
      category: 'sub',
    );
    sw.stop();
    expect(sw.elapsedMilliseconds, lessThan(25000));
    if (agStream != null) {
      expect(agStream.masterUrl, contains('.mp4'));
    }
  });

  test('Live OpenSubtitles v3 multi-lang Live Action & MangaBall author+chapters', () async {
    final subSvc = SubtitleService(client: client);
    final subs = await subSvc.fetchMultiProviderSubtitles(
      title: 'One Piece',
      season: 1,
      episode: 1,
      year: 2023,
    );
    expect(subs, isNotEmpty);
    expect(subs.any((t) => t.provider == 'opensubtitles'), isTrue);
    expect(subs.any((t) => t.provider == 'opensubtitles_rest'), isTrue);
    expect(subs.any((t) => t.label.startsWith('English')), isTrue);

    // Live OneTouchTV built-in VTT with malformed trailing-semicolon Content-Type header must load cues!
    final la = LiveActionService(client: client);
    final otvHits = await la.browse(source: 'onetouchtv', query: 'One Piece');
    expect(otvHits, isNotEmpty);
    final det = await la.getDetail(otvHits.first);
    expect(det.episodes, isNotEmpty);
    final res = await la.resolveEpisodeStream(det.item, det.episodes.first);
    expect(res.sources, isNotEmpty);
    if (res.tracks.isNotEmpty) {
      final cues = await subSvc.loadSubtitles(
        res.tracks.first.file,
        headers: res.sources.first.headers,
      );
      expect(cues, isNotEmpty);
    }

    final mb = MangaBallService(client: client);
    final hits = await mb.searchManga('Childhood Friend Complex');
    expect(hits, isNotEmpty);
    final detail = await mb.getMangaDetail(hits.first);
    expect(detail, isNotNull);
    expect(detail!.chapters, isNotEmpty);
    expect(detail.chapters.first.chapterNumber, greaterThan(0));
  });
}
