import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/episode.dart';
import '../../core/services/anisearch_service.dart';
import '../../core/services/live_action_service.dart';
import '../../core/services/nsfw_sources_service.dart';
import '../../providers/player_provider.dart';
import '../../providers/settings_provider.dart';
import '../widgets/ai_filter_dropdown.dart';
import '../widgets/horizontal_fade_scroll_bar.dart';
import '../widgets/rating_source_selector.dart';
import 'player_screen.dart';

/// Live Action / Asian Drama & Movie section powered by OneTouchTV, AsiaFlix, and AniSearch.
/// Strictly gates 18+ Video sources (`AmateurSubs`, `Hentai.tv`) behind `settings.showNsfw`.
class LiveActionScreen extends StatefulWidget {
  final LiveActionService? liveActionService;
  final NsfwSourcesService? nsfwService;

  const LiveActionScreen({
    super.key,
    this.liveActionService,
    this.nsfwService,
  });

  @override
  State<LiveActionScreen> createState() => _LiveActionScreenState();
}

class _LiveActionScreenState extends State<LiveActionScreen> {
  late final LiveActionService _service;
  late final NsfwSourcesService _nsfw;
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  Timer? _debounce;

  String _source = 'all'; // 'all', 'arc018', 'beta_cno', 'onetouchtv', 'asiaflix', ('cinecat' alias; nsfw: 'nsfw_all', 'hentaitv', 'amateursubs')
  String _category = 'popular'; // 'popular', 'latest', 'movies', 'top'
  String _mediaTypeFilter = 'all'; // 'all', 'live_action', 'movies', 'anime'
  String _searchQuery = '';
  bool _includeNsfw = false;
  bool _didInit = false;

  bool _isLoading = false;
  bool _isLoadingMore = false;
  bool _hasMore = true;
  bool _isOpeningItem = false;
  int _page = 1;
  String? _error;
  List<LiveActionItem> _items = [];
  List<NsfwVideoItem> _nsfwItems = [];

  bool get _isNsfwVideoMode =>
      _includeNsfw &&
      (_source == 'nsfw_all' || _source == 'amateursubs' || _source == 'hentaitv');

  @override
  void initState() {
    super.initState();
    _service = widget.liveActionService ?? LiveActionService();
    _nsfw = widget.nsfwService ?? NsfwSourcesService();
    _scrollController.addListener(_onScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    SettingsProvider? settings;
    try {
      settings = Provider.of<SettingsProvider>(context);
    } catch (_) {
      settings = null;
    }
    final nextNsfw = settings?.showNsfw ?? _includeNsfw;
    if (!_didInit) {
      _didInit = true;
      _includeNsfw = nextNsfw;
      final prefSource = settings?.defaultLiveActionProvider;
      if (prefSource != null &&
          const ['all', 'arc018', 'beta_cno', 'onetouchtv', 'asiaflix', 'cinecat']
              .contains(prefSource)) {
        _source = prefSource == 'cinecat' ? 'beta_cno' : prefSource;
      }
      _loadData(refresh: true);
    } else if (nextNsfw != _includeNsfw) {
      _includeNsfw = nextNsfw;
      if (!_includeNsfw &&
          (_source == 'nsfw_all' || _source == 'amateursubs' || _source == 'hentaitv')) {
        _source = 'all';
      }
      _loadData(refresh: true);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_isLoading || _isLoadingMore || !_hasMore) return;
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 260) {
      _loadMore();
    }
  }

  Future<void> _loadData({bool refresh = true}) async {
    setState(() {
      if (refresh) {
        _page = 1;
        _hasMore = true;
      }
      _isLoading = true;
      _error = null;
    });

    try {
      if (_isNsfwVideoMode) {
        final apiSource = _source == 'nsfw_all' ? 'all' : _source;
        var hits = await _nsfw.browseNsfwVideos(
          source: apiSource,
          query: _searchQuery,
          page: 1,
          includeNsfw: _includeNsfw,
        );
        // If user searched inside a smaller 18+ feed (`18+ AmateurSubs`) and got 0, cross-search all 18+ video feeds cleanly
        if (hits.isEmpty && _searchQuery.trim().isNotEmpty && apiSource != 'all') {
          hits = await _nsfw.browseNsfwVideos(
            source: 'all',
            query: _searchQuery,
            page: 1,
            includeNsfw: _includeNsfw,
          );
        }
        if (!mounted) return;
        setState(() {
          _nsfwItems = hits;
          _items = const [];
          _isLoading = false;
          _hasMore = hits.isNotEmpty;
        });
      } else {
        final hits = await _service.browse(
          category: _category,
          source: _source,
          mediaTypeFilter: _mediaTypeFilter,
          query: _searchQuery,
          page: 1,
        );
        if (!mounted) return;
        setState(() {
          _items = hits;
          _nsfwItems = const [];
          _isLoading = false;
          _hasMore = hits.isNotEmpty;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Failed to load Live Action catalog: $e';
        _isLoading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_isLoadingMore || !_hasMore) return;
    setState(() => _isLoadingMore = true);
    try {
      final nextPage = _page + 1;
      if (_isNsfwVideoMode) {
        final apiSource = _source == 'nsfw_all' ? 'all' : _source;
        final fetched = await _nsfw.browseNsfwVideos(
          source: apiSource,
          query: _searchQuery,
          page: nextPage,
          includeNsfw: _includeNsfw,
        );
        if (!mounted) return;
        final seen = _nsfwItems.map((e) => e.id).toSet();
        final unique = fetched.where((e) => seen.add(e.id)).toList();
        setState(() {
          _page = nextPage;
          _nsfwItems.addAll(unique);
          _hasMore = unique.isNotEmpty;
          _isLoadingMore = false;
        });
      } else {
        final fetched = await _service.browse(
          category: _category,
          source: _source,
          mediaTypeFilter: _mediaTypeFilter,
          query: _searchQuery,
          page: nextPage,
        );
        if (!mounted) return;
        final seen = _items.map((e) => '${e.source}:${e.id}').toSet();
        final unique = fetched.where((e) => seen.add('${e.source}:${e.id}')).toList();
        setState(() {
          _page = nextPage;
          _items.addAll(unique);
          _hasMore = unique.isNotEmpty;
          _isLoadingMore = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _isLoadingMore = false;
          _hasMore = false;
        });
      }
    }
  }

  Future<void> _openLiveActionItem(LiveActionItem item) async {
    if (_isOpeningItem) return;
    setState(() => _isOpeningItem = true);
    try {
      final detail = await _service.getDetail(item);
      if (!mounted) return;
      final anime = LiveActionService.toPlayableAnime(item, detail);
      final episodes = detail.episodes.isNotEmpty
          ? detail.episodes
              .map((ep) => Episode(
                    id: 'la::${item.source}::${item.id}::${ep.number}',
                    number: ep.number,
                    title: ep.title,
                  ))
              .toList()
          : [
              Episode(
                id: 'la::${item.source}::${item.id}::1',
                number: 1,
                title: 'Episode 1',
              ),
            ];

      final playerProv = Provider.of<PlayerProvider>(context, listen: false);
      playerProv.loadExternalCatalog(
        anime: anime,
        episodes: episodes,
        liveActionItem: detail.item,
        liveActionEpisodes: detail.episodes,
      );

      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => PlayerScreen(
            anime: anime,
            initialEpisodeNumber: episodes.first.number,
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not open "${item.title}": $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isOpeningItem = false);
    }
  }

  Future<void> _openNsfwVideoItem(NsfwVideoItem item) async {
    if (!_includeNsfw || _isOpeningItem) return;
    setState(() => _isOpeningItem = true);
    try {
      final anime = NsfwSourcesService.toPlayableAnime(item);
      final ep = Episode(
        id: 'nsfw::${item.source}::${item.id}',
        number: 1,
        title: item.title,
      );
      final playerProv = Provider.of<PlayerProvider>(context, listen: false);
      playerProv.loadExternalCatalog(
        anime: anime,
        episodes: [ep],
        nsfwVideoItem: item,
      );
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => PlayerScreen(anime: anime, initialEpisodeNumber: 1),
        ),
      );
    } finally {
      if (mounted) setState(() => _isOpeningItem = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final width = MediaQuery.of(context).size.width;
    final isPortrait = width < 600;
    final crossAxisCount = width > 1150 ? 6 : (width > 780 ? 4 : (width > 500 ? 3 : 2));

    Widget buildSourceStrip() {
      return HorizontalFadeScrollBar(
        builder: (context, controller) => SingleChildScrollView(
          controller: controller,
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _buildSourceChip('all', 'All', isDark),
              const SizedBox(width: 6),
              _buildSourceChip('arc018', 'Arc018', isDark),
              const SizedBox(width: 6),
              _buildSourceChip('beta_cno', 'Beta Cno', isDark),
              const SizedBox(width: 6),
              _buildSourceChip('onetouchtv', 'OneTouchTV', isDark),
              const SizedBox(width: 6),
              _buildSourceChip('asiaflix', 'AsiaFlix', isDark),
              if (_includeNsfw) ...[
                const SizedBox(width: 6),
                _buildSourceChip('nsfw_all', '18+ All', isDark),
                const SizedBox(width: 6),
                _buildSourceChip('hentaitv', '18+ Hentai.tv', isDark),
                const SizedBox(width: 6),
                _buildSourceChip('amateursubs', '18+ AmateurSubs', isDark),
              ],
            ],
          ),
        ),
      );
    }

    Widget buildHeaderUtilities() {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Padding(
            padding: EdgeInsets.only(right: 6),
            child: RatingSourceDropdown(),
          ),
          InkWell(
            onTap: () {
              final next = !_includeNsfw;
              try {
                Provider.of<SettingsProvider>(context, listen: false)
                    .toggleShowNsfw(next);
              } catch (_) {
                setState(() {
                  _includeNsfw = next;
                  if (!next && (_source == 'amateursubs' || _source == 'hentaitv')) {
                    _source = 'all';
                  }
                });
                _loadData(refresh: true);
              }
            },
            borderRadius: BorderRadius.circular(14),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: _includeNsfw
                    ? Colors.redAccent.withValues(alpha: 0.18)
                    : (isDark ? AppColors.darkCard : AppColors.lightCard),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: _includeNsfw
                      ? Colors.redAccent
                      : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
                ),
              ),
              child: Text(
                _includeNsfw ? '18+ ON' : 'Safe',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: _includeNsfw ? Colors.redAccent : Colors.grey,
                ),
              ),
            ),
          ),
        ],
      );
    }
    String aiFilter = AiFilterHelper.all;
    try {
      aiFilter = Provider.of<SettingsProvider>(context).aiFilter;
    } catch (_) {}
    final filteredLiveItems = _items
        .where((e) => AiFilterHelper.matchesLiveAction(aiFilter, e))
        .toList();
    final filteredNsfwItems = _nsfwItems
        .where((e) => AiFilterHelper.matchesNsfwVideo(aiFilter, e))
        .toList();
    final count = _isNsfwVideoMode ? filteredNsfwItems.length : filteredLiveItems.length;

    return Scaffold(
      body: SafeArea(
        child: Stack(
          children: [
            Column(
              children: [
                if (isPortrait) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 12, 4),
                    child: Row(
                      children: [
                        const Icon(Icons.live_tv_rounded, color: AppColors.lemonGreen, size: 22),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Live Action',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              letterSpacing: -0.4,
                            ),
                          ),
                        ),
                        buildHeaderUtilities(),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
                    child: SizedBox(
                      width: double.infinity,
                      child: buildSourceStrip(),
                    ),
                  ),
                ] else
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 12, 6),
                    child: Row(
                      children: [
                        const Icon(Icons.live_tv_rounded, color: AppColors.lemonGreen, size: 22),
                        const SizedBox(width: 8),
                        const Text(
                          'Live Action',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            letterSpacing: -0.4,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(child: buildSourceStrip()),
                        const SizedBox(width: 8),
                        buildHeaderUtilities(),
                      ],
                    ),
                  ),

                // Search Bar
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  child: Container(
                    height: 42,
                    decoration: BoxDecoration(
                      color: isDark ? AppColors.darkCard : AppColors.lightCard,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                      ),
                    ),
                    child: TextField(
                      controller: _searchController,
                      style: const TextStyle(fontSize: 14),
                      decoration: InputDecoration(
                        hintText: _isNsfwVideoMode
                            ? 'Search 18+ episodes...'
                            : 'Search K-Dramas, C-Dramas, J-Dramas, live action movies...',
                        hintStyle: TextStyle(
                          fontSize: 12.5,
                          color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
                        ),
                        prefixIcon: const Icon(Icons.search, color: AppColors.lemonGreen),
                        suffixIcon: _searchQuery.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear, size: 18),
                                onPressed: () {
                                  _searchController.clear();
                                  setState(() => _searchQuery = '');
                                  _loadData(refresh: true);
                                },
                              )
                            : null,
                        border: InputBorder.none,
                        contentPadding: const EdgeInsets.symmetric(vertical: 10),
                      ),
                      onSubmitted: (val) {
                        setState(() => _searchQuery = val);
                        _loadData(refresh: true);
                      },
                      onChanged: (val) {
                        setState(() => _searchQuery = val);
                        _debounce?.cancel();
                        _debounce = Timer(const Duration(milliseconds: 500), () {
                          if (mounted) _loadData(refresh: true);
                        });
                      },
                    ),
                  ),
                ),

                // Category + Content Type + AI Filter Strip
                if (!_isNsfwVideoMode && _searchQuery.trim().isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: HorizontalFadeScrollBar(
                        builder: (context, controller) => SingleChildScrollView(
                          controller: controller,
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              _buildMediaTypeDropdown(isDark),
                              const SizedBox(width: 8),
                              _buildCategoryChip('popular', 'Popular Dramas', isDark),
                              const SizedBox(width: 8),
                              _buildCategoryChip('latest', 'Latest Releases', isDark),
                              const SizedBox(width: 8),
                              _buildCategoryChip('movies', 'Asian Movies', isDark),
                              const SizedBox(width: 8),
                              _buildCategoryChip('top', 'Top Rated', isDark),
                              const SizedBox(width: 8),
                              _buildCategoryChip('upcoming', 'Upcoming / Not Uploaded', isDark),
                              const SizedBox(width: 8),
                              const AiFilterDropdown(),
                            ],
                          ),
                        ),
                      ),
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (!_isNsfwVideoMode) _buildMediaTypeDropdown(isDark),
                          const AiFilterDropdown(),
                        ],
                      ),
                    ),
                  ),

                Expanded(
                  child: _isLoading
                      ? const Center(child: CircularProgressIndicator(color: AppColors.lemonGreen))
                      : _error != null
                          ? Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.error_outline, color: Colors.redAccent, size: 38),
                                  const SizedBox(height: 10),
                                  Text(_error!, textAlign: TextAlign.center),
                                  const SizedBox(height: 12),
                                  ElevatedButton.icon(
                                    onPressed: () => _loadData(refresh: true),
                                    icon: const Icon(Icons.refresh, color: Colors.black),
                                    label: const Text('Retry', style: TextStyle(color: Colors.black)),
                                    style: ElevatedButton.styleFrom(backgroundColor: AppColors.lemonGreen),
                                  ),
                                ],
                              ),
                            )
                          : count == 0
                              ? Center(
                                  child: Text(
                                    _searchQuery.isNotEmpty
                                        ? 'No titles found for "$_searchQuery".'
                                        : 'No titles available right now.',
                                    style: const TextStyle(color: Colors.grey),
                                  ),
                                )
                              : RefreshIndicator(
                                  color: AppColors.lemonGreen,
                                  onRefresh: () => _loadData(refresh: true),
                                  child: CustomScrollView(
                                    controller: _scrollController,
                                    slivers: [
                                      SliverPadding(
                                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
                                        sliver: SliverGrid(
                                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                            crossAxisCount: crossAxisCount,
                                            childAspectRatio: _isNsfwVideoMode ? 0.85 : 0.62,
                                            crossAxisSpacing: 12,
                                            mainAxisSpacing: 14,
                                          ),
                                          delegate: SliverChildBuilderDelegate(
                                            (context, idx) {
                                              if (_isNsfwVideoMode) {
                                                return _buildNsfwCard(filteredNsfwItems[idx], isDark);
                                              }
                                              return _buildLiveActionCard(filteredLiveItems[idx], isDark);
                                            },
                                            childCount: count,
                                          ),
                                        ),
                                      ),
                                      if (_isLoadingMore)
                                        const SliverToBoxAdapter(
                                          child: Padding(
                                            padding: EdgeInsets.symmetric(vertical: 18),
                                            child: Center(
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2.5,
                                                color: AppColors.lemonGreen,
                                              ),
                                            ),
                                          ),
                                        )
                                      else if (_hasMore)
                                        SliverToBoxAdapter(
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(vertical: 14),
                                            child: Center(
                                              child: OutlinedButton.icon(
                                                onPressed: _loadMore,
                                                icon: const Icon(Icons.expand_more_rounded, size: 18, color: AppColors.lemonGreen),
                                                label: const Text('Load More'),
                                              ),
                                            ),
                                          ),
                                        ),
                                      const SliverToBoxAdapter(child: SizedBox(height: 20)),
                                    ],
                                  ),
                                ),
                ),
              ],
            ),
            if (_isOpeningItem)
              Container(
                color: Colors.black45,
                child: const Center(
                  child: CircularProgressIndicator(color: AppColors.lemonGreen),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildLiveActionCard(LiveActionItem item, bool isDark) {
    LiveActionRatingCache.instance.lookupIfNeeded(item, _service);
    final badgeSource = switch (item.source) {
      'arc018' => 'ARC',
      'beta_cno' => 'CNO',
      'onetouchtv' => 'OTV',
      'asiaflix' => 'AF',
      'cinecat' => 'CNO',
      _ => 'LA',
    };
    final countryOrYear = [
      if (item.country.isNotEmpty) item.country.toUpperCase(),
      if (item.year.isNotEmpty) item.year,
    ].join(' • ');

    return InkWell(
      onTap: () => _openLiveActionItem(item),
      borderRadius: BorderRadius.circular(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  item.posterUrl.isNotEmpty
                      ? CachedNetworkImage(
                          imageUrl: item.posterUrl,
                          fit: BoxFit.cover,
                          memCacheWidth: 420,
                          placeholder: (_, _) => Container(color: AppColors.darkCard),
                          errorWidget: (_, _, _) => Container(
                            color: AppColors.darkCard,
                            child: const Icon(Icons.live_tv_rounded, color: Colors.grey),
                          ),
                        )
                      : Container(
                          color: AppColors.darkCard,
                          child: const Icon(Icons.live_tv_rounded, color: Colors.grey),
                        ),
                  Positioned(
                    top: 6,
                    left: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.8),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        badgeSource,
                        style: const TextStyle(
                          color: AppColors.lemonGreen,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                  ListenableBuilder(
                    listenable: LiveActionRatingCache.instance,
                    builder: (_, _) {
                      final cached = LiveActionRatingCache.instance.getCachedInfo(
                        item.title,
                        year: item.year,
                        isMovie: item.isMovieItem,
                      );
                      final score = cached?.rating ??
                          ((item.rating != null && item.rating! > 0) ? item.rating : null);
                      if (score == null || score <= 0) return const SizedBox.shrink();
                      final rSrc = (cached?.source.isNotEmpty ?? false)
                          ? cached!.source
                          : (item.ratingSource.isNotEmpty ? item.ratingSource : 'IMDb');
                      return Positioned(
                        top: 6,
                        right: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.8),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.star, size: 10, color: AppColors.scoreBadge),
                              const SizedBox(width: 2),
                              Text(
                                '${rSrc == 'IMDb' ? 'IMDb ' : (rSrc == 'TMDB' ? 'TMDB ' : '')}${score.toStringAsFixed(1)}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                  if (countryOrYear.isNotEmpty)
                    Positioned(
                      bottom: 6,
                      left: 6,
                      right: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.78),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          countryOrYear,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            item.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              height: 1.18,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNsfwCard(NsfwVideoItem item, bool isDark) {
    return InkWell(
      onTap: () => _openNsfwVideoItem(item),
      borderRadius: BorderRadius.circular(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  item.thumbnailUrl.isNotEmpty
                      ? CachedNetworkImage(
                          imageUrl: item.thumbnailUrl,
                          fit: BoxFit.cover,
                          memCacheWidth: 480,
                          placeholder: (_, _) => Container(color: AppColors.darkCard),
                          errorWidget: (_, _, _) => Container(
                            color: AppColors.darkCard,
                            child: const Icon(Icons.movie, color: Colors.grey),
                          ),
                        )
                      : Container(
                          color: AppColors.darkCard,
                          child: const Icon(Icons.movie, color: Colors.grey),
                        ),
                  Positioned(
                    top: 6,
                    left: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.redAccent.withValues(alpha: 0.9),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        item.source == 'amateursubs' ? '18+ AS' : '18+ HTV',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 9,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            item.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              height: 1.18,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSourceChip(String id, String label, bool isDark) {
    final selected = _source == id;
    return InkWell(
      onTap: () {
        if (_source == id) return;
        setState(() => _source = id);
        _loadData(refresh: true);
      },
      borderRadius: BorderRadius.circular(18),
      child: Container(
        constraints: const BoxConstraints(minHeight: 40),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? AppColors.lemonGreen : (isDark ? AppColors.darkCard : AppColors.lightCard),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected ? AppColors.lemonGreen : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.bold,
            color: selected ? Colors.black : (isDark ? Colors.white : Colors.black),
          ),
        ),
      ),
    );
  }

  Widget _buildMediaTypeDropdown(bool isDark) {
    const options = <String, String>{
      'all': 'All Types',
      'live_action': 'Live Action',
      'movies': 'Movies',
      'anime': 'Anime / Cartoons',
    };
    final active = _mediaTypeFilter != 'all';
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: active ? AppColors.lemonGreen : (isDark ? AppColors.darkCard : AppColors.lightCard),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: active ? AppColors.lemonGreen : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
        ),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: _mediaTypeFilter,
          isDense: true,
          dropdownColor: isDark ? AppColors.darkCard : Colors.white,
          icon: Icon(
            Icons.keyboard_arrow_down_rounded,
            size: 16,
            color: active ? Colors.black : (isDark ? Colors.white70 : Colors.black87),
          ),
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.bold,
            color: active ? Colors.black : (isDark ? Colors.white : Colors.black87),
          ),
          items: options.entries
              .map(
                (e) => DropdownMenuItem<String>(
                  value: e.key,
                  child: Text(e.value),
                ),
              )
              .toList(),
          onChanged: (val) {
            if (val == null || val == _mediaTypeFilter) return;
            setState(() => _mediaTypeFilter = val);
            _loadData(refresh: true);
          },
        ),
      ),
    );
  }

  Widget _buildCategoryChip(String id, String label, bool isDark) {
    final selected = _category == id;
    return InkWell(
      onTap: () {
        if (_category == id) return;
        setState(() => _category = id);
        _loadData(refresh: true);
      },
      borderRadius: BorderRadius.circular(20),
      child: Container(
        constraints: const BoxConstraints(minHeight: 40),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? AppColors.lemonGreen : (isDark ? AppColors.darkCard : AppColors.lightCard),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected ? AppColors.lemonGreen : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.bold,
            color: selected ? Colors.black : (isDark ? Colors.white : Colors.black),
          ),
        ),
      ),
    );
  }
}
