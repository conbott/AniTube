import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../providers/anime_provider.dart';
import '../../providers/settings_provider.dart';
import '../widgets/ai_filter_dropdown.dart';
import '../widgets/anime_card.dart';
import '../widgets/horizontal_fade_scroll_bar.dart';
import '../widgets/rating_source_selector.dart';
import 'player_screen.dart';

class MoviesScreen extends StatefulWidget {
  const MoviesScreen({super.key});

  @override
  State<MoviesScreen> createState() => _MoviesScreenState();
}

class _MoviesScreenState extends State<MoviesScreen> {
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final provider = Provider.of<AnimeProvider>(context, listen: false);
      if (provider.movies.isEmpty) {
        provider.fetchMovies();
      }
    });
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
      final provider = Provider.of<AnimeProvider>(context, listen: false);
      provider.searchMovies(query);
    });
  }

  void _clearSearch() {
    _searchController.clear();
    final provider = Provider.of<AnimeProvider>(context, listen: false);
    provider.clearMoviesSearch();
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

          // Category Filter Tabs + Portrait Movie Count Row
          if (!isSearching)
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
                            const AiFilterDropdown(),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (isPortrait && movies.isNotEmpty) ...[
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

          // Main Movies Content with Infinite Scroll
          Expanded(
            child: RefreshIndicator(
              color: AppColors.lemonGreen,
              onRefresh: () async {
                if (isSearching) {
                  await animeProvider.searchMovies(_searchController.text);
                } else {
                  await animeProvider.fetchMovies(refresh: true);
                }
              },
              child: _buildMoviesContent(animeProvider, isDark),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCategoryChip(
    String label,
    String categoryKey,
    AnimeProvider provider,
    bool isDark,
  ) {
    final isSelected = provider.moviesCategory == categoryKey;
    return InkWell(
      onTap: () => provider.setMoviesCategory(categoryKey),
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
    if (provider.isMoviesLoading) {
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

    if (provider.moviesError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 48, color: Colors.redAccent),
              const SizedBox(height: 12),
              Text(
                provider.moviesError!,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 14),
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: () => provider.fetchMovies(refresh: true),
                icon: const Icon(Icons.refresh, color: Colors.black),
                label: const Text('Try Again', style: TextStyle(color: Colors.black)),
                style: ElevatedButton.styleFrom(backgroundColor: AppColors.lemonGreen),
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
