import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/models/anime.dart';
import '../../core/models/episode.dart';
import '../../core/models/read_history.dart';
import '../../core/models/watch_history.dart';
import '../../core/services/anisearch_service.dart';
import '../../core/services/live_action_service.dart';
import '../../providers/anime_provider.dart';
import '../../providers/player_provider.dart';
import '../screens/manga_detail_screen.dart';
import '../screens/player_screen.dart';

/// Restores the exact Anime or Live Action catalog context when resuming from
/// `Continue Watching` or `History` so Live Action shows never fall back to
/// HiAnime / MegaPlay servers with mismatched episode lists.
class MediaNavigationHelper {
  MediaNavigationHelper._();

  static Future<void> openFromHistory(
    BuildContext context,
    WatchHistoryItem item, {
    LiveActionService? liveActionService,
  }) async {
    final slug = item.mediaSlug ?? '';
    final isLiveAction = slug.startsWith('live_action::') ||
        (item.animeId < 0 && !slug.startsWith('nsfw_video::'));

    if (isLiveAction) {
      await _openLiveActionHistory(
        context,
        item,
        liveActionService: liveActionService ?? LiveActionService(),
      );
      return;
    }

    final animeProv = Provider.of<AnimeProvider>(context, listen: false);
    Anime? cached;
    for (final a in [
      ...animeProv.trending,
      ...animeProv.popularSeason,
      ...animeProv.topRated,
      ...animeProv.movies,
      ...animeProv.recentEpisodes.map((e) => e.anime),
    ]) {
      if (a.id == item.animeId) {
        cached = a;
        break;
      }
    }

    final targetAnime = cached ??
        Anime(
          id: item.animeId,
          malId: item.malId,
          title: item.animeTitle,
          englishTitle: item.animeTitle,
          nativeTitle: '',
          coverImage: item.animeCover,
          description: '',
          format: item.mediaFormat.isNotEmpty ? item.mediaFormat : 'TV',
          status: '',
          episodes: item.totalEpisodes > 0 ? item.totalEpisodes : null,
          averageScore: 0,
          genres: const [],
          studios: const [],
          hianimeSlug: item.mediaSlug,
        );

    if (!context.mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          anime: targetAnime,
          initialEpisodeNumber: item.episodeNumber,
        ),
      ),
    );
  }

  static Future<void> _openLiveActionHistory(
    BuildContext context,
    WatchHistoryItem item, {
    required LiveActionService liveActionService,
  }) async {
    String source = 'arc018';
    String itemId = '';
    String parsedYear = RegExp(r'\((\d{4})\)').firstMatch(item.animeTitle)?.group(1) ?? '';
    final slug = item.mediaSlug ?? '';
    if (slug.startsWith('live_action::')) {
      final parts = slug.split('::');
      if (parts.length >= 3) {
        source = parts[1];
        final tail = parts.sublist(2);
        if (tail.last.startsWith('yr=')) {
          final yrVal = tail.last.substring(3).trim();
          if (yrVal.isNotEmpty) parsedYear = yrVal;
          itemId = tail.sublist(0, tail.length - 1).join('::');
        } else {
          itemId = tail.join('::');
        }
      }
    }

    LiveActionItem? laItem;
    int? bridgedSeason;
    final cleanQuery = item.animeTitle.replaceAll(RegExp(r'\(\d{4}\)'), '').trim();
    final isLegacySource = itemId.isEmpty ||
        source == 'onetouchtv' ||
        source == 'asiaflix' ||
        source == 'cinecat';

    if (isLegacySource && cleanQuery.isNotEmpty) {
      // Upgrade legacy / OneTouchTV / AsiaFlix / Cinecat history entries to the
      // default Arc018 + Beta Cno catalog when available.
      try {
        final hits = await liveActionService.browse(
          source: 'all',
          query: cleanQuery,
          page: 1,
        );
        laItem = hits
            .where((h) =>
                (h.source == 'arc018' || h.source == 'beta_cno') &&
                LiveActionService.titlesStrictlyMatch(
                  item.animeTitle,
                  h.title,
                  yearA: parsedYear,
                  yearB: h.year,
                ))
            .firstOrNull;

        if (laItem == null) {
          final stripped = LiveActionService.stripSeasonFromTitle(item.animeTitle);
          if (stripped.season != null &&
              stripped.season! > 1 &&
              stripped.baseTitle.isNotEmpty) {
            final baseHits = await liveActionService.browse(
              source: 'all',
              mediaTypeFilter: 'live_action',
              query: stripped.baseTitle,
              page: 1,
            );
            laItem = baseHits
                .where((h) =>
                    (h.source == 'arc018' || h.source == 'beta_cno') &&
                    LiveActionService.titlesStrictlyMatch(
                      stripped.baseTitle,
                      h.title,
                    ))
                .firstOrNull;
            if (laItem != null) {
              bridgedSeason = stripped.season;
            }
          }
        }
      } catch (_) {}
    }

    if (laItem == null && itemId.isNotEmpty) {
      final cleanDetailSlug = itemId.replaceFirst(RegExp(r'^cc_(?:movie|tv)_'), '');
      laItem = LiveActionItem(
        id: itemId,
        title: item.animeTitle,
        posterUrl: item.animeCover,
        source: source,
        year: parsedYear,
        status: item.mediaFormat == 'MOVIE' ? 'MOVIE' : 'TV',
        detailSlug: cleanDetailSlug.isNotEmpty ? cleanDetailSlug : itemId,
      );
    }

    if (laItem != null) {
      try {
        final detail = await liveActionService.getDetail(laItem);
        final anime = LiveActionService.toPlayableAnime(laItem, detail);
        final episodes = detail.episodes.isNotEmpty
            ? detail.episodes
                .map((ep) => Episode(
                      id: 'la::${laItem!.source}::${laItem.id}::${ep.number}',
                      number: ep.number,
                      title: ep.title,
                    ))
                .toList()
            : [
                Episode(
                  id: 'la::${laItem.source}::${laItem.id}::${item.episodeNumber}',
                  number: item.episodeNumber,
                  title: 'Episode ${item.episodeNumber}',
                ),
              ];
        var resumeEpisodeNumber = item.episodeNumber;
        if (bridgedSeason != null && detail.episodes.isNotEmpty) {
          final targetId = 's${bridgedSeason}_e${item.episodeNumber}';
          final match = detail.episodes.where((e) => e.id == targetId).firstOrNull;
          if (match != null) resumeEpisodeNumber = match.number;
        }
        if (!context.mounted) return;
        final playerProv = Provider.of<PlayerProvider>(context, listen: false);
        playerProv.loadExternalCatalog(
          anime: anime,
          episodes: episodes,
          liveActionItem: detail.item,
          liveActionEpisodes: detail.episodes,
        );
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => PlayerScreen(
              anime: anime,
              initialEpisodeNumber: resumeEpisodeNumber,
            ),
          ),
        );
        return;
      } catch (_) {}
    }

    if (!context.mounted) return;
    final fallbackAnime = Anime(
      id: item.animeId,
      malId: item.malId,
      title: item.animeTitle,
      englishTitle: item.animeTitle,
      nativeTitle: '',
      coverImage: item.animeCover,
      description: '',
      format: item.mediaFormat.isNotEmpty ? item.mediaFormat : 'LIVE ACTION',
      status: '',
      episodes: item.totalEpisodes > 0 ? item.totalEpisodes : 1,
      averageScore: 0,
      genres: const [],
      studios: const [],
      hianimeSlug: item.mediaSlug ?? 'live_action::arc018::${item.animeTitle}',
    );
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          anime: fallbackAnime,
          initialEpisodeNumber: item.episodeNumber,
        ),
      ),
    );
  }

  /// Opens a Manga, Manhwa, Manhua, or Light Novel directly from Last Read History.
  static Future<void> openFromReadHistory(
    BuildContext context,
    ReadHistoryItem item,
  ) async {
    if (!context.mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => MangaDetailScreen(summary: item.toSummary()),
      ),
    );
  }
}
