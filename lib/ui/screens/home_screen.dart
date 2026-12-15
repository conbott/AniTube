import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/anime.dart';
import '../../core/services/anizip_service.dart';
import '../../providers/anime_provider.dart';
import '../../providers/history_provider.dart';
import '../../providers/bookmark_provider.dart';
import '../../providers/settings_provider.dart';
import '../widgets/ai_filter_dropdown.dart';
import '../widgets/anime_card.dart';
import '../widgets/episode_thumb_card.dart';
import '../widgets/horizontal_fade_scroll_bar.dart';
import '../widgets/rating_source_selector.dart';
import '../widgets/section_header.dart';
import '../helpers/media_navigation_helper.dart';
import 'player_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final ScrollController _recentScrollCtrl = ScrollController();
  final ScrollController _historyScrollCtrl = ScrollController();
  final ScrollController _readHistoryScrollCtrl = ScrollController();
  final ScrollController _trendingScrollCtrl = ScrollController();
  final ScrollController _popularScrollCtrl = ScrollController();
  final ScrollController _upcomingScrollCtrl = ScrollController();
  final ScrollController _topRatedScrollCtrl = ScrollController();
  final ScrollController _categoryGridCtrl = ScrollController();

  @override
  void initState() {
    super.initState();
    _categoryGridCtrl.addListener(_onCategoryScroll);
  }

  @override
  void dispose() {
    _recentScrollCtrl.dispose();
    _historyScrollCtrl.dispose();
    _readHistoryScrollCtrl.dispose();
    _trendingScrollCtrl.dispose();
    _popularScrollCtrl.dispose();
    _upcomingScrollCtrl.dispose();
    _topRatedScrollCtrl.dispose();
    _categoryGridCtrl.dispose();
    super.dispose();
  }

  void _onCategoryScroll() {
    if (!_categoryGridCtrl.hasClients) return;
    final pos = _categoryGridCtrl.position;
    if (pos.pixels >= pos.maxScrollExtent - 360) {
      Provider.of<AnimeProvider>(context, listen: false).loadMoreHomeCategory();
    }
  }

  void _scrollBy(ScrollController ctrl, double offset) {
    if (ctrl.hasClients) {
      final target = (ctrl.offset + offset).clamp(0.0, ctrl.position.maxScrollExtent);
      ctrl.animateTo(
        target,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final animeProv = Provider.of<AnimeProvider>(context);
    final historyProv = Provider.of<HistoryProvider>(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    String aiFilter = AiFilterHelper.all;
    try {
      aiFilter = Provider.of<SettingsProvider>(context).aiFilter;
    } catch (_) {}
    bool keepAnime(Anime a) => AiFilterHelper.matchesAnime(aiFilter, a);
    final trendingList = animeProv.trending.where(keepAnime).toList();
    final popularList = animeProv.popularSeason.where(keepAnime).toList();
    final upcomingList = animeProv.upcoming.where(keepAnime).toList();
    final topRatedList = animeProv.topRated.where(keepAnime).toList();
    final recentEpsList = animeProv.recentEpisodes.where((e) => keepAnime(e.anime)).toList();

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: AppColors.lemonGreen,
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(Icons.play_arrow_rounded, color: Colors.black, size: 20),
            ),
            const SizedBox(width: 8),
            RichText(
              text: TextSpan(
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
                children: [
                  TextSpan(
                    text: 'Ani',
                    style: TextStyle(
                      color: isDark ? Colors.white : Colors.black,
                    ),
                  ),
                  const TextSpan(
                    text: 'Tube',
                    style: TextStyle(color: AppColors.lemonGreen),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: const [
          Padding(
            padding: EdgeInsets.only(right: 14),
            child: Center(child: RatingSourceDropdown()),
          ),
        ],
      ),
      body: animeProv.isHomeLoading && animeProv.trending.isEmpty
          ? const Center(
              child: CircularProgressIndicator(color: AppColors.lemonGreen),
            )
          : animeProv.homeError != null && animeProv.trending.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.wifi_off, size: 48, color: Colors.grey),
                      const SizedBox(height: 12),
                      Text(animeProv.homeError!),
                      const SizedBox(height: 12),
                      ElevatedButton(
                        onPressed: () =>
                            animeProv.fetchHomeData(forceRefresh: true),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.lemonGreen,
                        ),
                        child: const Text('Retry', style: TextStyle(color: Colors.black)),
                      ),
                    ],
                  ),
                )
              : Column(
                  children: [
                    _buildCategoryTabs(context, animeProv, isDark),
                    Expanded(
                      child: RefreshIndicator(
                        color: AppColors.lemonGreen,
                        onRefresh: () =>
                            animeProv.fetchHomeData(forceRefresh: true),
                        child: animeProv.homeCategory == 'all'
                            ? ListView(
                                padding: const EdgeInsets.only(bottom: 24),
                                children: [
                                  if (animeProv.spotlightAnime != null)
                                    _buildSpotlightBanner(context, animeProv.spotlightAnime!),

                                  if (historyProv.history.isNotEmpty)
                                    _buildContinueWatching(context, historyProv),

                                  if (historyProv.readHistory.isNotEmpty)
                                    _buildContinueReading(context, historyProv),

                                  if (recentEpsList.isNotEmpty)
                                    _buildRecentEpisodesSection(context, recentEpsList),

                                  SectionHeader(
                                    title: 'Trending Now',
                                    subtitle: 'Most watched anime this week',
                                    onPrevious: () => _scrollBy(_trendingScrollCtrl, -320),
                                    onNext: () => _scrollBy(_trendingScrollCtrl, 320),
                                  ),
                                  _buildAnimeCarousel(context, trendingList, _trendingScrollCtrl),

                                  const SizedBox(height: 12),

                                  SectionHeader(
                                    title: 'Popular This Season',
                                    subtitle: 'Top airing & current season hits',
                                    onPrevious: () => _scrollBy(_popularScrollCtrl, -320),
                                    onNext: () => _scrollBy(_popularScrollCtrl, 320),
                                  ),
                                  _buildAnimeCarousel(context, popularList, _popularScrollCtrl),

                                  const SizedBox(height: 12),

                                  if (upcomingList.isNotEmpty) ...[
                                    SectionHeader(
                                      title: 'Upcoming / Not Released',
                                      subtitle: 'Not yet released & pre-digital theatrical releases',
                                      onPrevious: () => _scrollBy(_upcomingScrollCtrl, -320),
                                      onNext: () => _scrollBy(_upcomingScrollCtrl, 320),
                                    ),
                                    _buildAnimeCarousel(context, upcomingList, _upcomingScrollCtrl),
                                    const SizedBox(height: 12),
                                  ],

                                  SectionHeader(
                                    title: 'Top Rated Classics',
                                    subtitle: 'Critically acclaimed masterpieces',
                                    onPrevious: () => _scrollBy(_topRatedScrollCtrl, -320),
                                    onNext: () => _scrollBy(_topRatedScrollCtrl, 320),
                                  ),
                                  _buildAnimeCarousel(context, topRatedList, _topRatedScrollCtrl),
                                ],
                              )
                            : _buildFocusedCategoryGrid(context, animeProv),
                      ),
                    ),
                  ],
                ),
    );
  }

  Widget _buildCategoryTabs(BuildContext context, AnimeProvider animeProv, bool isDark) {
    const tabs = [
      (id: 'all', label: 'ALL'),
      (id: 'latest', label: 'LATEST'),
      (id: 'trending', label: 'TRENDING'),
      (id: 'popular', label: 'POPULAR SEASON'),
      (id: 'upcoming', label: 'UPCOMING / NOT RELEASED'),
      (id: 'top_rated', label: 'TOP RATED'),
    ];

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      child: HorizontalFadeScrollBar(
        builder: (context, controller) => SingleChildScrollView(
          controller: controller,
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              ...tabs.map((tab) {
                final selected = animeProv.homeCategory == tab.id;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: InkWell(
                    onTap: () => animeProv.setHomeCategory(tab.id),
                    borderRadius: BorderRadius.circular(20),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 40),
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      decoration: BoxDecoration(
                        color: selected
                            ? AppColors.lemonGreen
                            : (isDark ? AppColors.darkCard : AppColors.lightCard),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: selected
                              ? AppColors.lemonGreen
                              : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
                        ),
                      ),
                      child: Text(
                        tab.label,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.4,
                          color: selected ? Colors.black : (isDark ? Colors.white : Colors.black),
                        ),
                      ),
                    ),
                  ),
                );
              }),
              const SizedBox(width: 4),
              const AiFilterDropdown(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFocusedCategoryGrid(BuildContext context, AnimeProvider animeProv) {
    final width = MediaQuery.of(context).size.width;
    final crossAxisCount = width > 1150 ? 6 : (width > 780 ? 4 : (width > 500 ? 3 : 2));
    final cat = animeProv.homeCategory;
    String aiFilter = AiFilterHelper.all;
    try {
      aiFilter = Provider.of<SettingsProvider>(context).aiFilter;
    } catch (_) {}

    if (cat == 'latest') {
      final list = animeProv.recentEpisodes
          .where((e) => AiFilterHelper.matchesAnime(aiFilter, e.anime))
          .toList();
      if (animeProv.recentEpisodes.isEmpty) {
        return const Center(child: CircularProgressIndicator(color: AppColors.lemonGreen));
      }
      final thumbCols = width > 1150 ? 4 : (width > 760 ? 3 : (width > 460 ? 2 : 1));
      return CustomScrollView(
        controller: _categoryGridCtrl,
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
            sliver: SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: thumbCols,
                childAspectRatio: 1.24,
                crossAxisSpacing: 14,
                mainAxisSpacing: 14,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, index) => _buildRecentEpisodeTile(context, list[index]),
                childCount: list.length,
              ),
            ),
          ),
          if (animeProv.isLoadingMoreHome)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(child: CircularProgressIndicator(color: AppColors.lemonGreen)),
              ),
            )
          else if (animeProv.hasMoreHomeCategory)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Center(
                  child: OutlinedButton.icon(
                    onPressed: () => animeProv.loadMoreHomeCategory(),
                    icon: const Icon(Icons.expand_more_rounded, size: 18, color: AppColors.lemonGreen),
                    label: const Text('Load More'),
                  ),
                ),
              ),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ],
      );
    }

    final rawList = switch (cat) {
      'trending' => animeProv.trending,
      'popular' => animeProv.popularSeason,
      'upcoming' => animeProv.upcoming,
      'top_rated' => animeProv.topRated,
      _ => animeProv.trending,
    };

    if (rawList.isEmpty) {
      return const Center(child: CircularProgressIndicator(color: AppColors.lemonGreen));
    }
    final list = rawList.where((a) => AiFilterHelper.matchesAnime(aiFilter, a)).toList();

    return CustomScrollView(
      controller: _categoryGridCtrl,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: crossAxisCount,
              childAspectRatio: 0.56,
              crossAxisSpacing: 12,
              mainAxisSpacing: 14,
            ),
            delegate: SliverChildBuilderDelegate(
              (context, index) {
                final anime = list[index];
                return AnimeCard(
                  anime: anime,
                  width: double.infinity,
                  height: null,
                  onTap: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => PlayerScreen(anime: anime),
                      ),
                    );
                  },
                );
              },
              childCount: list.length,
            ),
          ),
        ),
        if (animeProv.isLoadingMoreHome)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(child: CircularProgressIndicator(color: AppColors.lemonGreen)),
            ),
          )
        else if (animeProv.hasMoreHomeCategory)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Center(
                child: OutlinedButton.icon(
                  onPressed: () => animeProv.loadMoreHomeCategory(),
                  icon: const Icon(Icons.expand_more_rounded, size: 18, color: AppColors.lemonGreen),
                  label: const Text('Load More'),
                ),
              ),
            ),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }

  Widget _buildRecentEpisodeTile(BuildContext context, AiringEpisodeItem item) {
    return EpisodeThumbCard(
      item: item,
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => PlayerScreen(
              anime: item.anime,
              initialEpisodeNumber: item.episode,
            ),
          ),
        );
      },
    );
  }

  Widget _buildSpotlightBanner(BuildContext context, Anime anime) {
    final bookmarks = Provider.of<BookmarkProvider>(context);
    final isBookmarked = bookmarks.isBookmarked(anime.id);

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      height: 220,
      child: Stack(
        children: [
          // Banner Background
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: SizedBox(
              width: double.infinity,
              height: 220,
              child: CachedNetworkImage(
                imageUrl: anime.bannerImage ?? anime.coverImage,
                fit: BoxFit.cover,
                errorWidget: (context, url, error) => Container(color: AppColors.darkCard),
              ),
            ),
          ),
          // Gradient Vignette
          Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.transparent,
                  Colors.black.withValues(alpha: 0.3),
                  Colors.black.withValues(alpha: 0.95),
                ],
                stops: const [0.2, 0.6, 1.0],
              ),
            ),
          ),
          // Content
          Positioned(
            bottom: 16,
            left: 16,
            right: 16,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppColors.lemonGreen,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: const Text(
                    '#1 SPOTLIGHT',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      color: Colors.black,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  anime.displayTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    ElevatedButton.icon(
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => PlayerScreen(anime: anime),
                          ),
                        );
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.lemonGreen,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      icon: const Icon(Icons.play_arrow, size: 20),
                      label: const Text(
                        'Watch Now',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                    const SizedBox(width: 10),
                    OutlinedButton.icon(
                      onPressed: () => bookmarks.toggleBookmark(anime),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Colors.white60),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      icon: Icon(isBookmarked ? Icons.check : Icons.add, size: 18),
                      label: Text(isBookmarked ? 'Subscribed' : 'Subscribe'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildContinueWatching(BuildContext context, HistoryProvider historyProv) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: 'Continue Watching',
          subtitle: 'Pick up where you left off',
          onPrevious: () => _scrollBy(_historyScrollCtrl, -260),
          onNext: () => _scrollBy(_historyScrollCtrl, 260),
        ),
        SizedBox(
          height: 135,
          child: HorizontalFadeScrollBar(
            controller: _historyScrollCtrl,
            child: ListView.separated(
              controller: _historyScrollCtrl,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            scrollDirection: Axis.horizontal,
            itemCount: historyProv.history.length,
            separatorBuilder: (context, index) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final item = historyProv.history[index];
              if (item.animeId > 0 &&
                  AniZipService.instance.getCachedEpisodeMeta(item.animeId, item.episodeNumber) == null) {
                AniZipService.instance.fetchBundle(item.animeId);
              }
              return InkWell(
                onTap: () {
                  MediaNavigationHelper.openFromHistory(context, item);
                },
                child: SizedBox(
                  width: 160,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Stack(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: SizedBox(
                              width: 160,
                              height: 90,
                              child: ListenableBuilder(
                                listenable: AniZipService.instance,
                                builder: (_, _) {
                                  final epThumb = AniZipService.instance
                                      .getCachedEpisodeThumbnail(item.animeId, item.episodeNumber);
                                  final imgUrl = (epThumb != null && epThumb.isNotEmpty)
                                      ? epThumb
                                      : item.animeCover;
                                  if (imgUrl.isEmpty) {
                                    return Container(
                                      color: AppColors.darkCard,
                                      child: const Icon(Icons.movie_outlined, color: Colors.white54),
                                    );
                                  }
                                  return CachedNetworkImage(
                                    imageUrl: imgUrl,
                                    fit: BoxFit.cover,
                                    memCacheWidth: 400,
                                    errorWidget: (context, url, error) => Container(
                                      color: AppColors.darkCard,
                                      child: const Icon(Icons.movie_outlined, color: Colors.white54),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                          // Resume Play Button
                          Positioned.fill(
                            child: Center(
                              child: Container(
                                padding: const EdgeInsets.all(6),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.6),
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(
                                  Icons.play_arrow,
                                  color: AppColors.lemonGreen,
                                  size: 24,
                                ),
                              ),
                            ),
                          ),
                          // Progress Bar along bottom
                          Positioned(
                            bottom: 0,
                            left: 0,
                            right: 0,
                            child: ClipRRect(
                              borderRadius: const BorderRadius.vertical(bottom: Radius.circular(8)),
                              child: LinearProgressIndicator(
                                value: item.progressPercentage,
                                backgroundColor: Colors.black45,
                                color: AppColors.lemonGreen,
                                minHeight: 4,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Ep ${item.episodeNumber} • ${item.animeTitle}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
          ),
        ),
      ],
    );
  }

  Widget _buildContinueReading(BuildContext context, HistoryProvider historyProv) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: 'Continue Reading',
          subtitle: 'Last read manga & light novels',
          onPrevious: () => _scrollBy(_readHistoryScrollCtrl, -260),
          onNext: () => _scrollBy(_readHistoryScrollCtrl, 260),
        ),
        SizedBox(
          height: 158,
          child: HorizontalFadeScrollBar(
            controller: _readHistoryScrollCtrl,
            child: ListView.separated(
              controller: _readHistoryScrollCtrl,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            scrollDirection: Axis.horizontal,
            itemCount: historyProv.readHistory.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final item = historyProv.readHistory[index];
              return InkWell(
                onTap: () => MediaNavigationHelper.openFromReadHistory(context, item),
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 112,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Stack(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: SizedBox(
                              width: 112,
                              height: 116,
                              child: item.coverImage.isNotEmpty
                                  ? CachedNetworkImage(
                                      imageUrl: item.coverImage,
                                      fit: BoxFit.cover,
                                      memCacheWidth: 320,
                                      errorWidget: (_, _, _) => Container(
                                        color: AppColors.darkCard,
                                        child: const Icon(Icons.menu_book_rounded, color: Colors.white54),
                                      ),
                                    )
                                  : Container(
                                      color: AppColors.darkCard,
                                      child: const Icon(Icons.menu_book_rounded, color: Colors.white54),
                                    ),
                            ),
                          ),
                          Positioned(
                            top: 5,
                            left: 5,
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.78),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                item.isNovel ? 'NOVEL' : 'MANGA',
                                style: const TextStyle(
                                  color: AppColors.lemonGreen,
                                  fontSize: 8.5,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                          if (item.totalPages > 0)
                            Positioned(
                              bottom: 0,
                              left: 0,
                              right: 0,
                              child: ClipRRect(
                                borderRadius: const BorderRadius.vertical(bottom: Radius.circular(8)),
                                child: LinearProgressIndicator(
                                  value: item.progressPercentage,
                                  backgroundColor: Colors.black45,
                                  color: AppColors.lemonGreen,
                                  minHeight: 4,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                      ),
                      Text(
                        item.progressLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 10, color: AppColors.lemonGreen),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
          ),
        ),
      ],
    );
  }

  Widget _buildRecentEpisodesSection(BuildContext context, List<AiringEpisodeItem> recentEpisodes) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: 'Recently Released Episodes',
          subtitle: 'Fresh anime episodes just aired',
          onPrevious: () => _scrollBy(_recentScrollCtrl, -280),
          onNext: () => _scrollBy(_recentScrollCtrl, 280),
        ),
        SizedBox(
          height: 186,
          child: HorizontalFadeScrollBar(
            controller: _recentScrollCtrl,
            child: ListView.separated(
              controller: _recentScrollCtrl,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              scrollDirection: Axis.horizontal,
              itemCount: recentEpisodes.length,
              separatorBuilder: (context, index) => const SizedBox(width: 14),
              itemBuilder: (context, index) {
                final item = recentEpisodes[index];
                return EpisodeThumbCard(
                  item: item,
                  width: 222,
                  onTap: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => PlayerScreen(
                          anime: item.anime,
                          initialEpisodeNumber: item.episode,
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ),
        const SizedBox(height: 12),
      ],
    );
  }

  Widget _buildAnimeCarousel(BuildContext context, List<Anime> list, ScrollController ctrl) {
    if (list.isEmpty) {
      return const SizedBox(
        height: 180,
        child: Center(child: CircularProgressIndicator(color: AppColors.lemonGreen)),
      );
    }

    return SizedBox(
      height: 268,
      child: HorizontalFadeScrollBar(
        controller: ctrl,
        child: ListView.separated(
          controller: ctrl,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          scrollDirection: Axis.horizontal,
          itemCount: list.length,
          separatorBuilder: (context, index) => const SizedBox(width: 12),
          itemBuilder: (context, index) {
            final anime = list[index];
            return AnimeCard(
              anime: anime,
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => PlayerScreen(anime: anime),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}
