import 'dart:async';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/episode.dart';
import '../../core/services/archive_org_service.dart';
import '../../core/services/live_action_service.dart';
import '../../providers/anime_provider.dart';
import '../../providers/player_provider.dart';
import '../../providers/settings_provider.dart';
import '../widgets/ai_filter_dropdown.dart';
import '../widgets/anime_card.dart';
import '../widgets/horizontal_fade_scroll_bar.dart';
import '../widgets/magnet_handoff_dialog.dart';
import '../widgets/rating_source_selector.dart';
import 'player_screen.dart';

class MoviesScreen extends StatefulWidget {
  final bool isActive;
  final ArchiveOrgService? archiveOrgService;

  const MoviesScreen({
    super.key,
    this.isActive = true,
    this.archiveOrgService,
  });

  @override
  State<MoviesScreen> createState() => _MoviesScreenState();
}

class _MoviesScreenState extends State<MoviesScreen> {
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  late final ArchiveOrgService _archiveOrg;
  Timer? _debounce;

  bool _isArchiveMode = false;
  bool _isArchiveLoading = false;
  bool _isOpeningArchiveItem = false;
  String? _archiveError;
  List<ArchiveVideoItem> _archiveItems = const [];

  @override
  void initState() {
    super.initState();
    _archiveOrg = widget.archiveOrgService ?? ArchiveOrgService();
    _scrollController.addListener(_onScroll);
    if (widget.isActive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadIfNeeded();
      });
    }
  }

  @override
  void didUpdateWidget(covariant MoviesScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isActive && widget.isActive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadIfNeeded();
      });
    }
  }

  void _loadIfNeeded() {
    final provider = Provider.of<AnimeProvider>(context, listen: false);
    if (provider.isMoviesLoading) return;
    if (provider.moviesError != null && provider.movies.isEmpty) {
      if (provider.moviesSearchQuery.isNotEmpty) {
        provider.searchMovies(provider.moviesSearchQuery);
      } else {
        provider.fetchMovies(refresh: true);
      }
    } else if (provider.movies.isEmpty) {
      provider.fetchMovies();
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
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 400) {
      final provider = Provider.of<AnimeProvider>(context, listen: false);
      if (!provider.isLoadingMoreMovies && provider.hasMoreMovies && !provider.isMoviesLoading) {
        provider.loadMoreMovies();
      }
    }
  }

  void _onSearchChanged(String query) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      if (_isArchiveMode) {
        _loadArchiveVideos(query: query);
        return;
      }
      final provider = Provider.of<AnimeProvider>(context, listen: false);
      provider.searchMovies(query);
    });
  }

  void _clearSearch() {
    _searchController.clear();
    if (_isArchiveMode) {
      _loadArchiveVideos(query: '');
      return;
    }
    final provider = Provider.of<AnimeProvider>(context, listen: false);
    provider.clearMoviesSearch();
  }

  Future<void> _loadArchiveVideos({String? query}) async {
    final q = (query ?? _searchController.text).trim();
    setState(() {
      _isArchiveLoading = true;
      _archiveError = null;
    });
    try {
      final hits = await _archiveOrg.searchVideos(q);
      if (!mounted) return;
      setState(() {
        _archiveItems = hits;
        _isArchiveLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isArchiveLoading = false;
        _archiveError = 'Failed to search Internet Archive: $e';
      });
    }
  }

  Future<void> _openArchiveVideoItem(
    ArchiveVideoItem item, {
    bool openTorrentOnly = false,
  }) async {
    if (_isOpeningArchiveItem) return;
    setState(() => _isOpeningArchiveItem = true);
    try {
      final detail = await _archiveOrg.getVideoDetail(
        item.identifier,
        baseItem: item,
      );
      if (!mounted) return;
      if (detail == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('This Internet Archive item is access-restricted.')),
        );
        return;
      }
      if (openTorrentOnly) {
        final tUrl = detail.primaryTorrentUrl;
        if (tUrl == null || tUrl.isEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('No public .torrent file listed on this item.')),
          );
          return;
        }
        await confirmAndLaunchTorrentHandoff(
          context,
          title: item.title,
          uri: tUrl,
        );
        return;
      }
      if (detail.videoFiles.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No playable MP4 files found (>= 5 min) on this item.')),
        );
        return;
      }
      final laDetail = detail.toLiveActionDetail();
      final anime = LiveActionService.toPlayableAnime(laDetail.item, laDetail);
      final episodes = laDetail.episodes
          .map((ep) => Episode(
                id: 'ia::${item.identifier}::${ep.number}',
                number: ep.number,
                title: ep.title,
              ))
          .toList();
      final playerProv = Provider.of<PlayerProvider>(context, listen: false);
      playerProv.loadExternalCatalog(
        anime: anime,
        episodes: episodes,
        liveActionItem: laDetail.item,
        liveActionEpisodes: laDetail.episodes,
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
    } finally {
      if (mounted) setState(() => _isOpeningArchiveItem = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final animeProvider = Provider.of<AnimeProvider>(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isPortrait = MediaQuery.sizeOf(context).width < 600;
    final movies = animeProvider.movies;
    final isSearching = animeProvider.moviesSearchQuery.isNotEmpty;

    Widget buildCountBadge({EdgeInsets margin = EdgeInsets.zero}) {
      return Container(
        margin: margin,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: isDark ? AppColors.darkCard : AppColors.lightCard,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
          ),
        ),
        child: Text(
          isSearching
              ? '${movies.length} Results'
              : '${movies.length}${animeProvider.hasMoreMovies ? "+" : ""} Movies',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: isDark ? AppColors.lemonGreen : const Color(0xFF6B9400),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Row(
          children: [
            Icon(Icons.movie_filter_rounded, color: AppColors.lemonGreen, size: 24),
            SizedBox(width: 8),
            Flexible(
              child: Text(
                'Anime Movies',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
              ),
            ),
          ],
        ),
        actions: [
          const Padding(
            padding: EdgeInsets.only(right: 8),
            child: Center(child: RatingSourceDropdown()),
          ),
          Padding(
            padding: EdgeInsets.only(right: isPortrait || movies.isEmpty ? 14 : 8),
            child: Center(
              child: InkWell(
                onTap: () {
                  final next = !animeProvider.includeNsfw;
                  try {
                    Provider.of<SettingsProvider>(context, listen: false)
                        .toggleShowNsfw(next);
                  } catch (_) {}
                  animeProvider.setIncludeNsfw(next);
                },
                borderRadius: BorderRadius.circular(14),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                  decoration: BoxDecoration(
                    color: animeProvider.includeNsfw
                        ? Colors.redAccent.withValues(alpha: 0.18)
                        : (isDark ? AppColors.darkCard : AppColors.lightCard),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: animeProvider.includeNsfw
                          ? Colors.redAccent
                          : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
                    ),
                  ),
                  child: Text(
                    animeProvider.includeNsfw ? '18+ ON' : 'Safe',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: animeProvider.includeNsfw ? Colors.redAccent : Colors.grey,
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (!isPortrait && movies.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Center(child: buildCountBadge()),
            ),
        ],
      ),
      body: Column(
        children: [
          // Movies Dedicated Search Bar
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: TextField(
              controller: _searchController,
              onChanged: _onSearchChanged,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Search anime movies (e.g. Gintama, Mugen Train, Suzume)...',
                hintStyle: TextStyle(
                  fontSize: 13,
                  color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
                ),
                prefixIcon: const Icon(Icons.search, size: 20, color: AppColors.lemonGreen),
                suffixIcon: _searchController.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: _clearSearch,
                      )
                    : null,
                filled: true,
                fillColor: isDark ? AppColors.darkCard : AppColors.lightCard,
                contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(
                    color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                  ),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(
                    color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(
                    color: AppColors.lemonGreen,
                    width: 1.5,
                  ),
                ),
              ),
            ),
          ),

          // Category Filter Tabs + On-Demand Internet Archive Toggle
          if (!isSearching || _isArchiveMode)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: HorizontalFadeScrollBar(
                      builder: (context, controller) => SingleChildScrollView(
                        controller: controller,
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            _buildCategoryChip('Recent Releases', 'recent', animeProvider, isDark),
                            const SizedBox(width: 8),
                            _buildCategoryChip('Popular / Top Rated', 'popular', animeProvider, isDark),
                            const SizedBox(width: 8),
                            _buildCategoryChip('Upcoming', 'upcoming', animeProvider, isDark),
                            const SizedBox(width: 8),
                            _buildArchiveChip(isDark),
                            const SizedBox(width: 8),
                            const AiFilterDropdown(),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (isPortrait && (_isArchiveMode ? _archiveItems.isNotEmpty : movies.isNotEmpty)) ...[
                    const SizedBox(width: 8),
                    buildCountBadge(),
                  ],
                ],
              ),
            )
          else if (isPortrait && movies.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Align(
                alignment: Alignment.centerRight,
                child: buildCountBadge(),
              ),
            ),

          const SizedBox(height: 4),

          if (!_isArchiveMode &&
              animeProvider.isMoviesLoading &&
              movies.isNotEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: LinearProgressIndicator(
                minHeight: 2,
                color: AppColors.lemonGreen,
                backgroundColor: Colors.transparent,
              ),
            ),

          if (!_isArchiveMode && animeProvider.moviesError != null && movies.isNotEmpty)
            Container(
              key: const ValueKey('movies_refresh_error_banner'),
              margin: const EdgeInsets.fromLTRB(16, 2, 16, 6),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.redAccent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: Colors.redAccent.withValues(alpha: 0.45),
                ),
              ),
              child: Row(
                children: [
                  const Icon(Icons.wifi_off_rounded, size: 16, color: Colors.redAccent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      animeProvider.moviesError!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    key: const ValueKey('movies_banner_retry_button'),
                    onPressed: () {
                      if (isSearching) {
                        animeProvider.searchMovies(_searchController.text);
                      } else {
                        animeProvider.fetchMovies(refresh: true);
                      }
                    },
                    child: const Text(
                      'Retry',
                      style: TextStyle(
                        color: AppColors.lemonGreen,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
            ),

          // Main Movies Content with Infinite Scroll
          Expanded(
            child: RefreshIndicator(
              color: AppColors.lemonGreen,
              onRefresh: () async {
                if (_isArchiveMode) {
                  await _loadArchiveVideos();
                } else if (isSearching) {
                  await animeProvider.searchMovies(_searchController.text);
                } else {
                  await animeProvider.fetchMovies(refresh: true);
                }
              },
              child: _isArchiveMode
                  ? _buildArchiveContent(isDark)
                  : _buildMoviesContent(animeProvider, isDark),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildArchiveChip(bool isDark) {
    final isSelected = _isArchiveMode;
    return InkWell(
      key: const ValueKey('movies_internet_archive_chip'),
      onTap: () {
        setState(() => _isArchiveMode = true);
        _loadArchiveVideos();
      },
      borderRadius: BorderRadius.circular(20),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        constraints: const BoxConstraints(minHeight: 40),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected
              ? AppColors.lemonGreen
              : (isDark ? AppColors.darkCard : AppColors.lightCard),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: isSelected
                ? AppColors.lemonGreen
                : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.account_balance_outlined,
              size: 14,
              color: isSelected
                  ? Colors.black
                  : (isDark ? AppColors.lemonGreen : Colors.black87),
            ),
            const SizedBox(width: 6),
            Text(
              'Internet Archive',
              style: TextStyle(
                fontSize: 12,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                color: isSelected
                    ? Colors.black
                    : (isDark ? Colors.white70 : Colors.black87),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildArchiveContent(bool isDark) {
    if (_isArchiveLoading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: AppColors.lemonGreen),
            SizedBox(height: 14),
            Text(
              'Searching Internet Archive...',
              style: TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ],
        ),
      );
    }
    if (_archiveError != null && _archiveItems.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.wifi_off, size: 48, color: Colors.grey),
              const SizedBox(height: 12),
              Text(_archiveError!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              ElevatedButton(
                onPressed: () => _loadArchiveVideos(),
                style: ElevatedButton.styleFrom(backgroundColor: AppColors.lemonGreen),
                child: const Text('Retry', style: TextStyle(color: Colors.black)),
              ),
            ],
          ),
        ),
      );
    }
    if (_archiveItems.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.video_library_outlined,
              size: 54,
              color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
            ),
            const SizedBox(height: 12),
            const Text(
              'No Internet Archive videos found',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Text(
              'Search classic anime, public-domain films, or multi-episode uploads.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
              ),
            ),
          ],
        ),
      );
    }

    return GridView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 180,
        childAspectRatio: 0.56,
        crossAxisSpacing: 12,
        mainAxisSpacing: 16,
      ),
      itemCount: _archiveItems.length,
      itemBuilder: (context, index) {
        final item = _archiveItems[index];
        return InkWell(
          onTap: () => _openArchiveVideoItem(item),
          borderRadius: BorderRadius.circular(10),
          child: Container(
            decoration: BoxDecoration(
              color: isDark ? AppColors.darkCard : AppColors.lightCard,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ClipRRect(
                        borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
                        child: CachedNetworkImage(
                          imageUrl: item.coverUrl,
                          fit: BoxFit.cover,
                          memCacheWidth: 320,
                          errorWidget: (_, _, _) => Container(
                            color: Colors.black38,
                            child: const Icon(Icons.movie_outlined, color: Colors.grey),
                          ),
                        ),
                      ),
                      Positioned(
                        top: 6,
                        left: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.black87,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Text(
                            'ARCHIVE',
                            style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.bold,
                              color: AppColors.lemonGreen,
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        bottom: 4,
                        right: 4,
                        child: Material(
                          color: Colors.black87,
                          borderRadius: BorderRadius.circular(14),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(14),
                            onTap: () => _openArchiveVideoItem(item, openTorrentOnly: true),
                            child: const Padding(
                              padding: EdgeInsets.all(5),
                              child: Icon(
                                Icons.link_rounded,
                                size: 15,
                                color: Colors.amberAccent,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          height: 1.2,
                        ),
                      ),
                      if (item.year.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          item.year,
                          style: const TextStyle(fontSize: 11, color: Colors.grey),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildCategoryChip(
    String label,
    String categoryKey,
    AnimeProvider provider,
    bool isDark,
  ) {
    final isSelected = !_isArchiveMode && provider.moviesCategory == categoryKey;
    return InkWell(
      onTap: () {
        if (_isArchiveMode) {
          setState(() => _isArchiveMode = false);
        }
        provider.setMoviesCategory(categoryKey);
      },
      borderRadius: BorderRadius.circular(20),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        constraints: const BoxConstraints(minHeight: 40),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected
              ? AppColors.lemonGreen
              : (isDark ? AppColors.darkCard : AppColors.lightCard),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: isSelected
                ? AppColors.lemonGreen
                : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
            color: isSelected
                ? Colors.black
                : (isDark ? Colors.white70 : Colors.black87),
          ),
        ),
      ),
    );
  }

  Widget _buildMoviesContent(AnimeProvider provider, bool isDark) {
    if (provider.isMoviesLoading && provider.movies.isEmpty) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: AppColors.lemonGreen),
            SizedBox(height: 14),
            Text(
              'Loading anime movies...',
              style: TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ],
        ),
      );
    }

    if (provider.moviesError != null && provider.movies.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.wifi_off, size: 48, color: Colors.grey),
              const SizedBox(height: 12),
              Text(
                provider.moviesError!,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 14),
              ),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: () {
                  if (provider.moviesSearchQuery.isNotEmpty) {
                    provider.searchMovies(provider.moviesSearchQuery);
                  } else {
                    provider.fetchMovies(refresh: true);
                  }
                },
                style: ElevatedButton.styleFrom(backgroundColor: AppColors.lemonGreen),
                child: const Text('Retry', style: TextStyle(color: Colors.black)),
              ),
            ],
          ),
        ),
      );
    }

    if (provider.movies.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.movie_outlined,
              size: 56,
              color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
            ),
            const SizedBox(height: 12),
            Text(
              provider.moviesSearchQuery.isNotEmpty
                  ? 'No movies found matching "${provider.moviesSearchQuery}"'
                  : 'No anime movies available',
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            if (provider.moviesSearchQuery.isNotEmpty) ...[
              const SizedBox(height: 12),
              TextButton.icon(
                onPressed: _clearSearch,
                icon: const Icon(Icons.clear, size: 16, color: AppColors.lemonGreen),
                label: const Text('Clear search', style: TextStyle(color: AppColors.lemonGreen)),
              ),
            ],
          ],
        ),
      );
    }

    String aiFilter = AiFilterHelper.all;
    try {
      aiFilter = Provider.of<SettingsProvider>(context).aiFilter;
    } catch (_) {}
    final displayedMovies = provider.movies
        .where((m) => AiFilterHelper.matchesAnime(aiFilter, m))
        .toList();

    return CustomScrollView(
      controller: _scrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          sliver: SliverGrid(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 180,
              childAspectRatio: 0.54,
              crossAxisSpacing: 12,
              mainAxisSpacing: 16,
            ),
            delegate: SliverChildBuilderDelegate(
              (context, index) {
                final movie = displayedMovies[index];
                return AnimeCard(
                  anime: movie,
                  width: double.infinity,
                  height: null,
                  onTap: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => PlayerScreen(anime: movie),
                      ),
                    );
                  },
                );
              },
              childCount: displayedMovies.length,
            ),
          ),
        ),
        if (provider.isLoadingMoreMovies)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: SizedBox(
                  width: 28,
                  height: 28,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.5,
                    color: AppColors.lemonGreen,
                  ),
                ),
              ),
            ),
          )
        else if (provider.hasMoreMovies)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 18),
              child: Center(
                child: OutlinedButton.icon(
                  onPressed: () => provider.loadMoreMovies(),
                  icon: const Icon(Icons.expand_more_rounded, size: 18, color: AppColors.lemonGreen),
                  label: const Text('Load More Movies'),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
