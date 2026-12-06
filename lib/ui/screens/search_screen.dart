import 'dart:async';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/anime.dart';
import '../../core/models/episode.dart';
import '../../core/services/anisearch_service.dart';
import '../../core/services/live_action_service.dart';
import '../../providers/anime_provider.dart';
import '../../providers/player_provider.dart';
import '../../providers/settings_provider.dart';
import '../widgets/ai_filter_dropdown.dart';
import '../widgets/anime_card.dart';
import '../widgets/horizontal_fade_scroll_bar.dart';
import '../widgets/rating_source_selector.dart';
import 'player_screen.dart';

class SearchScreen extends StatefulWidget {
  final LiveActionService? liveActionService;

  const SearchScreen({super.key, this.liveActionService});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchResultEntry {
  final Anime? anime;
  final LiveActionItem? liveAction;

  const _SearchResultEntry.anime(Anime this.anime) : liveAction = null;
  const _SearchResultEntry.liveAction(LiveActionItem this.liveAction) : anime = null;

  bool get isLiveAction => liveAction != null;
}

class _SearchScreenState extends State<SearchScreen> {
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  late final LiveActionService _liveActionService;
  Timer? _debounceTimer;

  String _selectedGenre = 'All';
  String _selectedScope = 'all'; // 'all', 'anime', 'live_action'
  bool _isLiveActionLoading = false;
  bool _isOpeningItem = false;
  int _liveActionRequestId = 0;
  List<LiveActionItem> _liveActionResults = const [];

  final List<String> _genres = const [
    'All',
    'Action',
    'Adventure',
    'Fantasy',
    'Comedy',
    'Romance',
    'Sci-Fi',
    'Supernatural',
    'Mystery',
    'Sports',
  ];

  @override
  void initState() {
    super.initState();
    _liveActionService = widget.liveActionService ?? LiveActionService();
    _scrollController.addListener(_onScroll);
  }

  void _onScroll() {
    if (_selectedScope == 'live_action') return;
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 380) {
      Provider.of<AnimeProvider>(context, listen: false).loadMoreSearch();
    }
  }

  void _onSearchChanged(String query) {
    setState(() {});
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 400), () {
      if (mounted) {
        _runSearch(query);
      }
    });
  }

  Future<void> _runSearch(String rawQuery) async {
    final query = rawQuery.trim();
    final animeProv = Provider.of<AnimeProvider>(context, listen: false);
    if (query.isEmpty) {
      ++_liveActionRequestId;
      animeProv.clearSearch();
      if (mounted) {
        setState(() {
          _liveActionResults = const [];
          _isLiveActionLoading = false;
        });
      }
      return;
    }

    String liveActionSource = 'all';
    try {
      liveActionSource =
          Provider.of<SettingsProvider>(context, listen: false).defaultLiveActionProvider;
    } catch (_) {}
    if (liveActionSource == 'cinecat') liveActionSource = 'beta_cno';

    final reqId = ++_liveActionRequestId;
    if (mounted) {
      setState(() {
        _isLiveActionLoading = true;
      });
    }

    await Future.wait([
      animeProv.search(query),
      _fetchLiveActionSearch(query, liveActionSource, reqId),
    ]);
  }

  Future<void> _fetchLiveActionSearch(
    String query,
    String source,
    int reqId,
  ) async {
    try {
      final fetched = await _liveActionService.browse(
        category: 'popular',
        source: source,
        mediaTypeFilter: 'all',
        query: query,
        page: 1,
      );
      if (!mounted || reqId != _liveActionRequestId) return;
      setState(() {
        _liveActionResults = fetched;
      });
    } catch (_) {
      if (!mounted || reqId != _liveActionRequestId) return;
      setState(() {
        _liveActionResults = const [];
      });
    } finally {
      if (mounted && reqId == _liveActionRequestId) {
        setState(() {
          _isLiveActionLoading = false;
        });
      }
    }
  }

  Future<void> _openLiveActionItem(LiveActionItem item) async {
    if (_isOpeningItem) return;
    setState(() => _isOpeningItem = true);
    try {
      final detail = await _liveActionService.getDetail(item);
      if (!mounted) return;
      final playable = LiveActionService.toPlayableAnime(item, detail);
      final episodes = detail.episodes.isNotEmpty
          ? detail.episodes
              .map((ep) => Episode(
                    id: ep.id.isNotEmpty
                        ? ep.id
                        : 'la::${item.source}::${item.id}::${ep.number}',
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
        anime: playable,
        episodes: episodes,
        liveActionItem: detail.item,
        liveActionEpisodes: detail.episodes,
      );

      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => PlayerScreen(
            anime: playable,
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

  Future<void> _openAnimeEntry(Anime anime) async {
    final slug = anime.hianimeSlug ?? '';
    if (slug.startsWith('live_action::')) {
      final parts = slug.split('::');
      final source = parts.length > 1 && parts[1].isNotEmpty ? parts[1] : 'beta_cno';
      final id = parts.length > 2 && parts[2].isNotEmpty ? parts[2] : '${anime.id}';
      final cleanSlug = id.replaceFirst(RegExp(r'^cc_(?:movie|tv)_'), '');
      await _openLiveActionItem(
        LiveActionItem(
          id: id,
          title: anime.displayTitle,
          posterUrl: anime.coverImage,
          source: source,
          country: anime.countryOfOrigin ?? '',
          year: anime.seasonYear?.toString() ?? '',
          status: anime.format,
          description: anime.description,
          detailSlug: cleanSlug,
          isAnimated: true,
        ),
      );
      return;
    }

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerScreen(anime: anime),
      ),
    );
  }

  String _normKey(String title) =>
      title.toLowerCase().replaceAll(RegExp(r'\(\d{4}\)|[^a-z0-9]'), '');

  List<_SearchResultEntry> _buildVisibleEntries(
    List<Anime> animeResults,
    String aiFilter,
  ) {
    final filteredAnime = animeResults
        .where((a) => AiFilterHelper.matchesAnime(aiFilter, a))
        .toList();
    final filteredLive = _liveActionResults
        .where(
          (item) => AiFilterHelper.matchesFields(
            aiFilter,
            title: item.title,
            description: item.description,
          ),
        )
        .toList();

    if (_selectedScope == 'anime') {
      return filteredAnime.map(_SearchResultEntry.anime).toList();
    }
    if (_selectedScope == 'live_action') {
      return filteredLive.map(_SearchResultEntry.liveAction).toList();
    }

    final entries = <_SearchResultEntry>[];
    final animatedBetaKeys = <String>{};
    for (final a in filteredAnime) {
      entries.add(_SearchResultEntry.anime(a));
      if ((a.hianimeSlug ?? '').startsWith('live_action::beta_cno::')) {
        animatedBetaKeys.add(_normKey(a.displayTitle));
      }
    }
    for (final item in filteredLive) {
      if (item.isAnimated && animatedBetaKeys.contains(_normKey(item.title))) {
        continue;
      }
      entries.add(_SearchResultEntry.liveAction(item));
    }
    return entries;
  }

  Widget _buildMediaBadge(String label, {required bool isLiveAction}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: (isLiveAction ? Colors.cyanAccent : AppColors.lemonGreen)
              .withValues(alpha: 0.55),
          width: 0.8,
        ),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.3,
          color: isLiveAction ? Colors.cyanAccent : AppColors.lemonGreen,
        ),
      ),
    );
  }

  Widget _buildLiveActionCard(LiveActionItem item, bool isDark) {
    final topBadge = item.isMovieItem
        ? 'MOVIE'
        : (item.isAnimeOrCartoon ? 'ANIME' : 'LIVE ACTION');
    final bottomType = item.isMovieItem
        ? 'MOVIE'
        : (item.isAnimeOrCartoon ? 'ANIME' : 'TV');

    return InkWell(
      onTap: () => _openLiveActionItem(item),
      borderRadius: BorderRadius.circular(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Stack(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: AspectRatio(
                  aspectRatio: 0.7,
                  child: item.posterUrl.isNotEmpty
                      ? CachedNetworkImage(
                          imageUrl: item.posterUrl,
                          fit: BoxFit.cover,
                          memCacheWidth: 360,
                          placeholder: (context, url) => Container(
                            color: isDark ? AppColors.darkCard : AppColors.lightCard,
                            child: const Center(
                              child: SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              ),
                            ),
                          ),
                          errorWidget: (context, url, error) =>
                              _buildLiveActionPlaceholder(item.title, isDark),
                        )
                      : _buildLiveActionPlaceholder(item.title, isDark),
                ),
              ),
              Positioned(
                top: 6,
                left: 6,
                child: _buildMediaBadge(
                  topBadge,
                  isLiveAction: !item.isAnimeOrCartoon,
                ),
              ),
              if (item.rating != null && item.rating! > 0)
                Positioned(
                  top: 6,
                  right: 6,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.star, size: 11, color: AppColors.scoreBadge),
                        const SizedBox(width: 3),
                        Text(
                          item.rating!.toStringAsFixed(1),
                          style: const TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              Positioned(
                bottom: 6,
                left: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: item.isMovieItem ? Colors.cyanAccent : Colors.white,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    item.year.isNotEmpty ? '$bottomType • ${item.year}' : bottomType,
                    style: const TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w900,
                      color: Colors.black,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            item.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: 13,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLiveActionPlaceholder(String title, bool isDark) {
    return Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF181818) : const Color(0xFFE8E8E8),
      ),
      padding: const EdgeInsets.all(8),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.movie_filter_outlined,
              size: 30,
              color: Colors.cyanAccent.withValues(alpha: 0.85),
            ),
            const SizedBox(height: 6),
            Text(
              title,
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w600,
                color: isDark ? Colors.white70 : Colors.black87,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildScopeChip(String scope, String label, bool isDark) {
    final selected = _selectedScope == scope;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      selectedColor: AppColors.lemonGreen,
      visualDensity: VisualDensity.compact,
      labelStyle: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.bold,
        color: selected ? Colors.black : (isDark ? Colors.white : Colors.black),
      ),
      onSelected: (_) {
        if (_selectedScope != scope) {
          setState(() => _selectedScope = scope);
        }
      },
    );
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final animeProv = Provider.of<AnimeProvider>(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isPortrait = MediaQuery.sizeOf(context).width < 600;

    String aiFilter = AiFilterHelper.all;
    try {
      aiFilter = Provider.of<SettingsProvider>(context).aiFilter;
    } catch (_) {}

    final visibleEntries = _buildVisibleEntries(animeProv.searchResults, aiFilter);
    final queryText = _searchController.text.trim();
    final isScopeLoading = switch (_selectedScope) {
      'anime' => animeProv.isSearchLoading,
      'live_action' => _isLiveActionLoading,
      _ => (animeProv.isSearchLoading || _isLiveActionLoading) && visibleEntries.isEmpty,
    };
    final isAnyBackgroundLoading = _selectedScope == 'all' &&
        (animeProv.isSearchLoading || _isLiveActionLoading) &&
        visibleEntries.isNotEmpty;

    final searchBox = Container(
      height: 44,
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkCard : AppColors.lightCard,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
        ),
      ),
      child: TextField(
        controller: _searchController,
        onChanged: _onSearchChanged,
        onSubmitted: (val) {
          _debounceTimer?.cancel();
          _runSearch(val);
        },
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: 'Search anime, movies, live action...',
          hintStyle: TextStyle(
            fontSize: 14,
            color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
          ),
          prefixIcon: const Icon(Icons.search, size: 20),
          suffixIcon: _searchController.text.isNotEmpty
              ? IconButton(
                  icon: const Icon(Icons.clear, size: 18),
                  onPressed: () {
                    _debounceTimer?.cancel();
                    _searchController.clear();
                    setState(() {
                      _selectedGenre = 'All';
                    });
                    _runSearch('');
                  },
                )
              : null,
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(vertical: 12),
        ),
      ),
    );

    final emptyLabel = queryText.isEmpty
        ? switch (_selectedScope) {
            'anime' => 'Type to search anime across HiAnime & AniList',
            'live_action' => 'Type to search Live Action movies & dramas',
            _ => 'Type to search Anime, Movies & Live Action',
          }
        : switch (_selectedScope) {
            'anime' => 'No anime found for "$queryText"',
            'live_action' => 'No live action results found for "$queryText"',
            _ => 'No results found for "$queryText"',
          };

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: isPortrait
            ? const Row(
                children: [
                  Icon(Icons.search_rounded, color: AppColors.lemonGreen, size: 22),
                  SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      'Search Anime',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
                    ),
                  ),
                ],
              )
            : searchBox,
        actions: [
          const Padding(
            padding: EdgeInsets.only(right: 6),
            child: Center(child: RatingSourceDropdown()),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Center(
              child: InkWell(
                onTap: () {
                  final next = !animeProv.includeNsfw;
                  try {
                    Provider.of<SettingsProvider>(context, listen: false)
                        .toggleShowNsfw(next);
                  } catch (_) {}
                  animeProv.setIncludeNsfw(next);
                },
                borderRadius: BorderRadius.circular(14),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                  decoration: BoxDecoration(
                    color: animeProv.includeNsfw
                        ? Colors.redAccent.withValues(alpha: 0.18)
                        : (isDark ? AppColors.darkCard : AppColors.lightCard),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: animeProv.includeNsfw
                          ? Colors.redAccent
                          : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
                    ),
                  ),
                  child: Text(
                    animeProv.includeNsfw ? '18+ ON' : 'Safe',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: animeProv.includeNsfw ? Colors.redAccent : Colors.grey,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          if (isPortrait)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
              child: searchBox,
            ),
          // Scope Chips Bar (All / Anime / Live Action) + AI Filter
          SizedBox(
            height: 44,
            child: HorizontalFadeScrollBar(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                scrollDirection: Axis.horizontal,
                children: [
                  _buildScopeChip('all', 'All', isDark),
                  const SizedBox(width: 8),
                  _buildScopeChip('anime', 'Anime', isDark),
                  const SizedBox(width: 8),
                  _buildScopeChip('live_action', 'Live Action', isDark),
                  const SizedBox(width: 10),
                  const Center(child: AiFilterDropdown()),
                ],
              ),
            ),
          ),
          // Genre Chips Bar
          SizedBox(
            height: 44,
            child: HorizontalFadeScrollBar(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                scrollDirection: Axis.horizontal,
                children: [
                  for (int index = 0; index < _genres.length; index++) ...[
                    ChoiceChip(
                      label: Text(_genres[index]),
                      selected: _selectedGenre == _genres[index],
                      selectedColor: AppColors.lemonGreen,
                      visualDensity: VisualDensity.compact,
                      labelStyle: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: _selectedGenre == _genres[index]
                            ? Colors.black
                            : (isDark ? Colors.white : Colors.black),
                      ),
                      onSelected: (_) {
                        final genre = _genres[index];
                        setState(() => _selectedGenre = genre);
                        if (genre != 'All') {
                          _searchController.text = genre;
                          _debounceTimer?.cancel();
                          _runSearch(genre);
                        } else {
                          _searchController.clear();
                          _debounceTimer?.cancel();
                          _runSearch('');
                        }
                      },
                    ),
                    if (index < _genres.length - 1) const SizedBox(width: 8),
                  ],
                ],
              ),
            ),
          ),
          if (isAnyBackgroundLoading)
            const LinearProgressIndicator(
              minHeight: 2,
              color: AppColors.lemonGreen,
            ),
          // Search Results or Empty State
          Expanded(
            child: isScopeLoading
                ? const Center(
                    child: CircularProgressIndicator(color: AppColors.lemonGreen),
                  )
                : visibleEntries.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.search_outlined,
                                size: 64,
                                color: isDark
                                    ? AppColors.darkTextMuted
                                    : AppColors.lightTextMuted,
                              ),
                              const SizedBox(height: 12),
                              Text(
                                queryText.isNotEmpty &&
                                        aiFilter != AiFilterHelper.all &&
                                        (animeProv.searchResults.isNotEmpty ||
                                            _liveActionResults.isNotEmpty)
                                    ? 'No results match the selected AI filter.'
                                    : emptyLabel,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 14,
                                  color: isDark
                                      ? AppColors.darkTextSecondary
                                      : AppColors.lightTextSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                    : CustomScrollView(
                        controller: _scrollController,
                        slivers: [
                          SliverPadding(
                            padding: const EdgeInsets.all(16),
                            sliver: SliverGrid(
                              gridDelegate:
                                  const SliverGridDelegateWithMaxCrossAxisExtent(
                                maxCrossAxisExtent: 180,
                                childAspectRatio: 0.54,
                                crossAxisSpacing: 12,
                                mainAxisSpacing: 16,
                              ),
                              delegate: SliverChildBuilderDelegate(
                                (context, index) {
                                  final entry = visibleEntries[index];
                                  if (entry.liveAction != null) {
                                    return _buildLiveActionCard(
                                      entry.liveAction!,
                                      isDark,
                                    );
                                  }
                                  final anime = entry.anime!;
                                  return Stack(
                                    children: [
                                      AnimeCard(
                                        anime: anime,
                                        width: double.infinity,
                                        height: null,
                                        onTap: () => _openAnimeEntry(anime),
                                      ),
                                      Positioned(
                                        top: 6,
                                        left: 6,
                                        child: _buildMediaBadge(
                                          'ANIME',
                                          isLiveAction: false,
                                        ),
                                      ),
                                    ],
                                  );
                                },
                                childCount: visibleEntries.length,
                              ),
                            ),
                          ),
                          if (_selectedScope != 'live_action' &&
                              animeProv.isLoadingMoreSearch)
                            const SliverToBoxAdapter(
                              child: Padding(
                                padding: EdgeInsets.symmetric(vertical: 16),
                                child: Center(
                                  child: CircularProgressIndicator(
                                    color: AppColors.lemonGreen,
                                  ),
                                ),
                              ),
                            )
                          else if (_selectedScope != 'live_action' &&
                              animeProv.hasMoreSearch &&
                              animeProv.searchResults.isNotEmpty)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(vertical: 14),
                                child: Center(
                                  child: OutlinedButton.icon(
                                    onPressed: () => animeProv.loadMoreSearch(),
                                    icon: const Icon(
                                      Icons.expand_more_rounded,
                                      size: 18,
                                      color: AppColors.lemonGreen,
                                    ),
                                    label: const Text('Load More Results'),
                                  ),
                                ),
                              ),
                            ),
                          const SliverToBoxAdapter(child: SizedBox(height: 20)),
                        ],
                      ),
          ),
        ],
      ),
    );
  }
}
