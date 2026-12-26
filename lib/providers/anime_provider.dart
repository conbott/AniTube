import 'dart:async';
import 'package:flutter/material.dart';
import '../core/models/anime.dart';
import '../core/services/anilist_service.dart';
import '../core/services/anisearch_service.dart';
import '../core/services/live_action_service.dart';
import '../core/services/os_notification_service.dart';
import '../core/services/storage_service.dart';
import 'bookmark_provider.dart';
import 'settings_provider.dart';

class AnimeProvider with ChangeNotifier {
  final AniListService _aniListService;
  final AniSearchService _aniSearchService;
  final LiveActionService _liveActionService;
  final StorageService? _storage;

  BookmarkProvider? _bookmarkProvider;
  SettingsProvider? _settingsProvider;
  OsNotificationService? _osNotifications;
  Timer? _autoRefreshTimer;
  VoidCallback? _onPeriodicRefresh;

  List<Anime> _trending = [];
  List<Anime> _popularSeason = [];
  List<Anime> _topRated = [];
  List<Anime> _upcoming = [];
  List<AiringEpisodeItem> _recentEpisodes = [];
  List<Anime> _searchResults = [];
  List<Anime> _movies = [];

  bool _isHomeLoading = false;
  bool _isSearchLoading = false;
  bool _isLoadingMoreSearch = false;
  bool _hasMoreSearch = true;
  int _searchPage = 1;
  bool _isMoviesLoading = false;
  bool _isLoadingMoreHome = false;
  String? _homeError;
  String? _searchError;
  String? _moviesError;
  String _currentSearchQuery = '';
  String _moviesSearchQuery = '';
  int _moviesPage = 1;
  bool _hasMoreMovies = true;
  bool _isLoadingMoreMovies = false;
  String _moviesCategory = 'recent'; // 'recent', 'popular', 'upcoming'
  String _homeCategory = 'all'; // 'all', 'latest', 'trending', 'popular', 'top_rated', 'upcoming'
  bool _includeNsfw = false;
  int _searchRequestId = 0;
  Future<void>? _homeFetchInFlight;
  Future<void>? _moviesFetchInFlight;
  String _moviesFetchInFlightKey = '';

  static String formatLoadError(Object error, {required String fallback}) {
    final msg = error.toString().toLowerCase();
    if (msg.contains('429') ||
        msg.contains('too many requests') ||
        msg.contains('rate limit')) {
      return 'AniList rate limit reached. Wait a few seconds and tap Retry.';
    }
    return fallback;
  }

  // Subscribed chronological episode feed + infinite scroll
  List<AiringEpisodeItem> _subscribedEpisodes = [];
  bool _isLoadingSubEps = false;
  bool _isLoadingMoreSubEps = false;
  bool _subEpsHasMore = true;
  int _subEpsPage = 1;
  bool _subEpsDescending = true;
  String _subEpsIdsKey = '';
  List<int> _subEpsMediaIds = [];

  final Map<String, int> _homePages = {
    'latest': 2, // fetchMultiplePages loads pages 1 & 2 initially
    'trending': 1,
    'popular': 1,
    'top_rated': 1,
    'upcoming': 1,
  };
  final Map<String, bool> _homeHasMore = {
    'latest': true,
    'trending': true,
    'popular': true,
    'top_rated': true,
    'upcoming': true,
  };

  AnimeProvider(
    this._aniListService, {
    AniSearchService? aniSearchService,
    LiveActionService? liveActionService,
    StorageService? storage,
  })  : _aniSearchService = aniSearchService ?? AniSearchService(),
        _liveActionService = liveActionService ?? LiveActionService(),
        _storage = storage;

  /// Attaches notification dependencies so airing episode refreshes
  /// (including startup `getHomeFeeds()`) automatically alert for subscribed series.
  void attachNotificationHooks({
    BookmarkProvider? bookmarks,
    SettingsProvider? settings,
    OsNotificationService? notifications,
    VoidCallback? onPeriodicRefresh,
  }) {
    if (bookmarks != null) _bookmarkProvider = bookmarks;
    if (settings != null) _settingsProvider = settings;
    if (notifications != null) _osNotifications = notifications;
    if (onPeriodicRefresh != null) _onPeriodicRefresh = onPeriodicRefresh;
  }

  /// Starts a lightweight periodic foreground refresh timer (default 30 min)
  /// so open Windows/Android sessions pick up new anime & manga releases.
  void startAutoRefreshTimer({
    Duration interval = const Duration(minutes: 30),
  }) {
    _autoRefreshTimer?.cancel();
    _autoRefreshTimer = Timer.periodic(interval, (_) {
      unawaited(fetchHomeData(forceRefresh: true));
      _onPeriodicRefresh?.call();
    });
  }

  void stopAutoRefreshTimer() {
    _autoRefreshTimer?.cancel();
    _autoRefreshTimer = null;
  }

  void _dispatchAnimeEpisodeAlerts(
    List<AiringEpisodeItem> episodes, {
    List<Anime> extraAnimeMetadata = const [],
  }) {
    final notifier = _osNotifications;
    final bookmarks = _bookmarkProvider;
    if (notifier == null || bookmarks == null) return;
    final enabled = _settingsProvider?.notifyAnimeEpisodes ?? true;
    final subIds = bookmarks.bookmarks.map((a) => a.id).toSet();
    if (!enabled) {
      unawaited(notifier.cancelScheduledEpisodeAlerts());
      return;
    }
    if (subIds.isEmpty) return;

    if (episodes.isNotEmpty) {
      unawaited(
        notifier.notifyNewEpisodes(
          episodes,
          subscribedAnimeIds: subIds,
          seenEpisodes: bookmarks.seenEpisodes,
          enabled: enabled,
        ),
      );
    }

    // Refresh OS-scheduled airing alerts for subscribed anime using already-fetched metadata.
    final byId = <int, Anime>{
      for (final a in bookmarks.bookmarks) a.id: a,
    };
    for (final a in extraAnimeMetadata) {
      if (subIds.contains(a.id) && a.nextAiringAt != null) {
        byId[a.id] = a;
      }
    }
    for (final ep in episodes) {
      if (subIds.contains(ep.anime.id) && ep.anime.nextAiringAt != null) {
        byId[ep.anime.id] = ep.anime;
      }
    }
    unawaited(
      notifier.scheduleUpcomingEpisodes(
        subscribedAnime: byId.values.toList(),
        subscribedAnimeIds: subIds,
        enabled: enabled,
      ),
    );
  }

  @override
  void dispose() {
    _autoRefreshTimer?.cancel();
    super.dispose();
  }

  List<Anime> get trending => _trending;
  List<Anime> get popularSeason => _popularSeason;
  List<Anime> get topRated => _topRated;
  List<Anime> get upcoming => _upcoming;
  List<AiringEpisodeItem> get recentEpisodes => _recentEpisodes;
  List<Anime> get searchResults => _searchResults;
  List<Anime> get movies => _movies;
  Anime? get spotlightAnime => _trending.isNotEmpty ? _trending.first : null;
  bool get includeNsfw => _includeNsfw;
  List<AiringEpisodeItem> get subscribedEpisodes => _subscribedEpisodes;
  bool get isLoadingSubEps => _isLoadingSubEps;
  bool get isLoadingMoreSubEps => _isLoadingMoreSubEps;
  bool get subEpsHasMore => _subEpsHasMore;
  bool get subEpsDescending => _subEpsDescending;

  Future<void> setIncludeNsfw(bool value, {bool reload = true}) async {
    if (_includeNsfw == value) return;
    _includeNsfw = value;
    notifyListeners();
    if (!reload) return;
    await fetchHomeData();
    if (_movies.isNotEmpty || _moviesSearchQuery.isNotEmpty) {
      await fetchMovies(refresh: true);
    }
    if (_currentSearchQuery.isNotEmpty) {
      await search(_currentSearchQuery);
    }
    if (_subEpsMediaIds.isNotEmpty) {
      await fetchSubscribedEpisodes(_subEpsMediaIds, refresh: true);
    }
  }

  Future<void> fetchSubscribedEpisodes(
    List<int> mediaIds, {
    bool refresh = false,
    bool? descending,
  }) async {
    final cleanIds = mediaIds.where((id) => id > 0).toSet().toList()..sort();
    if (cleanIds.isEmpty) {
      _subscribedEpisodes = [];
      _subEpsIdsKey = '';
      _subEpsMediaIds = [];
      _subEpsHasMore = false;
      notifyListeners();
      return;
    }

    final nextDesc = descending ?? _subEpsDescending;
    final idsKey = '${cleanIds.join(",")}_$nextDesc$_includeNsfw';
    if (!refresh && idsKey == _subEpsIdsKey && _subscribedEpisodes.isNotEmpty) {
      return;
    }

    _subEpsMediaIds = cleanIds;
    _subEpsDescending = nextDesc;
    _subEpsIdsKey = idsKey;
    _subEpsPage = 1;
    _subEpsHasMore = true;
    _isLoadingSubEps = true;
    notifyListeners();

    try {
      final fetched = await _aniListService.getSubscribedEpisodes(
        cleanIds,
        page: 1,
        perPage: 30,
        descending: _subEpsDescending,
        includeNsfw: _includeNsfw,
      );
      _subscribedEpisodes = fetched;
      _subEpsHasMore = fetched.length >= 25;
      _dispatchAnimeEpisodeAlerts(fetched);
    } catch (_) {
      _subEpsHasMore = false;
    } finally {
      _isLoadingSubEps = false;
      notifyListeners();
    }
  }

  Future<void> loadMoreSubscribedEpisodes() async {
    if (_isLoadingMoreSubEps || _isLoadingSubEps || !_subEpsHasMore || _subEpsMediaIds.isEmpty) {
      return;
    }
    _isLoadingMoreSubEps = true;
    notifyListeners();
    try {
      final nextPage = _subEpsPage + 1;
      final fetched = await _aniListService.getSubscribedEpisodes(
        _subEpsMediaIds,
        page: nextPage,
        perPage: 30,
        descending: _subEpsDescending,
        includeNsfw: _includeNsfw,
      );
      final seen = _subscribedEpisodes.map((e) => '${e.anime.id}_${e.episode}').toSet();
      final unique = fetched.where((e) => seen.add('${e.anime.id}_${e.episode}')).toList();
      _subEpsPage = nextPage;
      _subscribedEpisodes.addAll(unique);
      _subEpsHasMore = fetched.length >= 25 && unique.isNotEmpty;
    } catch (_) {
      _subEpsHasMore = false;
    } finally {
      _isLoadingMoreSubEps = false;
      notifyListeners();
    }
  }

  bool get isHomeLoading => _isHomeLoading;
  bool get isLoadingMoreHome => _isLoadingMoreHome;
  bool get hasMoreHomeCategory => _homeHasMore[_homeCategory] ?? false;
  bool get isSearchLoading => _isSearchLoading;
  bool get isLoadingMoreSearch => _isLoadingMoreSearch;
  bool get hasMoreSearch => _hasMoreSearch;
  bool get isMoviesLoading => _isMoviesLoading;
  bool get isLoadingMoreMovies => _isLoadingMoreMovies;
  bool get hasMoreMovies => _hasMoreMovies;
  String? get homeError => _homeError;
  String? get searchError => _searchError;
  String? get moviesError => _moviesError;
  String get currentSearchQuery => _currentSearchQuery;
  String get moviesSearchQuery => _moviesSearchQuery;
  String get moviesCategory => _moviesCategory;
  String get homeCategory => _homeCategory;

  Future<void> setHomeCategory(String category) async {
    if (_homeCategory == category) return;
    _homeCategory = category;
    notifyListeners();
    if (category == 'upcoming' && _upcoming.isEmpty) {
      await loadMoreHomeCategory(reset: true);
    }
  }

  Future<void> loadMoreHomeCategory({bool reset = false}) async {
    if (_homeCategory == 'all') return;
    if (_isLoadingMoreHome) return;
    if (!reset && !hasMoreHomeCategory) return;

    _isLoadingMoreHome = true;
    notifyListeners();

    try {
      final cat = _homeCategory;
      final nextPage = reset ? 1 : (_homePages[cat] ?? 1) + 1;

      if (cat == 'latest') {
        final fetched = await _aniListService.getRecentlyReleasedEpisodes(
          page: nextPage,
          perPage: 30,
          fetchMultiplePages: false,
          includeNsfw: _includeNsfw,
        );
        if (reset) _recentEpisodes = [];
        final existingKeys = _recentEpisodes.map((e) => '${e.anime.id}_${e.episode}').toSet();
        final unique = fetched.where((e) => existingKeys.add('${e.anime.id}_${e.episode}')).toList();
        _recentEpisodes.addAll(unique);
        _homePages[cat] = nextPage;
        _homeHasMore[cat] = fetched.length >= 20 && unique.isNotEmpty;
      } else {
        List<Anime> fetched;
        if (cat == 'trending') {
          fetched = await _aniListService.getTrending(page: nextPage, perPage: 25, includeNsfw: _includeNsfw);
        } else if (cat == 'popular') {
          fetched = await _aniListService.getPopularThisSeason(page: nextPage, perPage: 25, includeNsfw: _includeNsfw);
        } else if (cat == 'top_rated') {
          fetched = await _aniListService.getTopRated(page: nextPage, perPage: 25, includeNsfw: _includeNsfw);
        } else {
          fetched = await _aniListService.getUpcoming(page: nextPage, perPage: 25, includeNsfw: _includeNsfw);
        }

        final target = switch (cat) {
          'trending' => _trending,
          'popular' => _popularSeason,
          'top_rated' => _topRated,
          'upcoming' => _upcoming,
          _ => <Anime>[],
        };
        if (reset) target.clear();
        final seen = target.map((a) => a.id).toSet();
        final unique = fetched.where((a) => seen.add(a.id)).toList();
        target.addAll(unique);
        _homePages[cat] = nextPage;
        _homeHasMore[cat] = fetched.length >= 20 && unique.isNotEmpty;
      }
    } catch (_) {
      _homeHasMore[_homeCategory] = false;
    } finally {
      _isLoadingMoreHome = false;
      notifyListeners();
    }
  }

  Future<void> fetchHomeData({bool forceRefresh = false}) {
    if (!forceRefresh && _homeFetchInFlight != null) {
      return _homeFetchInFlight!;
    }
    final future = _runFetchHomeData(forceRefresh: forceRefresh);
    _homeFetchInFlight = future;
    future.whenComplete(() {
      if (identical(_homeFetchInFlight, future)) {
        _homeFetchInFlight = null;
      }
    });
    return future;
  }

  Future<void> _runFetchHomeData({bool forceRefresh = false}) async {
    _isHomeLoading = true;
    _homeError = null;
    notifyListeners();

    try {
      final feeds = await _aniListService.getHomeFeeds(
        perPage: 20,
        includeNsfw: _includeNsfw,
        forceRefresh: forceRefresh,
      );

      _trending = feeds.trending;
      _popularSeason = feeds.popularSeason;
      _topRated = feeds.topRated;
      _recentEpisodes = feeds.recentEpisodes;
      _upcoming = feeds.upcoming;
      _dispatchAnimeEpisodeAlerts(
        feeds.recentEpisodes,
        extraAnimeMetadata: [
          ...feeds.trending,
          ...feeds.popularSeason,
          ...feeds.upcoming,
        ],
      );

      if (_moviesCategory == 'recent' &&
          _moviesSearchQuery.isEmpty &&
          feeds.recentMovies.isNotEmpty) {
        _movies = feeds.recentMovies;
        _moviesPage = 1;
        _hasMoreMovies = feeds.recentMovies.length >= 25;
        _moviesError = null;
        if (!_includeNsfw) {
          await _storage?.saveCachedDefaultMovies(feeds.recentMovies);
        }
      }

      _homePages['latest'] = 2;
      _homePages['trending'] = 1;
      _homePages['popular'] = 1;
      _homePages['top_rated'] = 1;
      _homePages['upcoming'] = 1;
      for (final k in _homeHasMore.keys) {
        _homeHasMore[k] = true;
      }
    } catch (e) {
      debugPrint('[AnimeProvider] fetchHomeData error: $e');
      _homeError = formatLoadError(
        e,
        fallback: 'Failed to load anime feed. Check internet connection.',
      );
    } finally {
      _isHomeLoading = false;
      notifyListeners();
    }
  }

  Future<void> search(String query) async {
    final reqId = ++_searchRequestId;
    _currentSearchQuery = query.trim();
    if (_currentSearchQuery.isEmpty) {
      _searchResults = [];
      _searchPage = 1;
      _hasMoreSearch = false;
      _searchError = null;
      _isSearchLoading = false;
      notifyListeners();
      return;
    }

    _searchPage = 1;
    _hasMoreSearch = true;
    _isSearchLoading = true;
    _searchError = null;
    notifyListeners();

    try {
      final results = await Future.wait([
        _aniListService
            .search(_currentSearchQuery, page: 1, perPage: 25, includeNsfw: _includeNsfw)
            .catchError((_) => const <Anime>[]),
        _aniSearchService
            .browseAnime(page: 1, query: _currentSearchQuery)
            .catchError((_) => const <Anime>[]),
      ]);
      if (reqId != _searchRequestId) return;

      final primary = List<Anime>.from(results[0]);
      final seenTitles = primary
          .map((a) => a.displayTitle.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), ''))
          .toSet();
      for (final item in results[1]) {
        final key = item.displayTitle.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
        if (key.isEmpty || seenTitles.add(key)) {
          primary.add(item);
        }
      }

      var usedBetaCnoFallback = false;
      if (primary.isEmpty) {
        final fallbackHits = await _liveActionService
            .browseBetaCno(
              query: _currentSearchQuery,
              mediaTypeFilter: 'anime',
              page: 1,
            )
            .catchError((_) => const <LiveActionItem>[]);
        if (reqId != _searchRequestId) return;

        final animatedHits = fallbackHits.where((h) => h.isAnimated).toList();
        if (animatedHits.isNotEmpty) {
          usedBetaCnoFallback = true;
          for (final item in animatedHits) {
            final converted = LiveActionService.toPlayableAnime(
              item,
              LiveActionDetail(
                item: item,
                description: item.description,
                genres: const ['Animation'],
                episodes: const [],
              ),
            ).copyWith(
              format: item.isMovieItem ? 'MOVIE' : 'ANIME',
            );
            final key = converted.displayTitle
                .toLowerCase()
                .replaceAll(RegExp(r'[^a-z0-9]'), '');
            if (key.isEmpty || seenTitles.add(key)) {
              primary.add(converted);
            }
          }
        }
      }

      _searchResults = primary;
      _hasMoreSearch = !usedBetaCnoFallback && primary.isNotEmpty;
    } catch (e) {
      if (reqId == _searchRequestId) {
        _searchError = 'Error searching anime.';
        _hasMoreSearch = false;
      }
    } finally {
      if (reqId == _searchRequestId) {
        _isSearchLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> loadMoreSearch() async {
    if (_isLoadingMoreSearch || !_hasMoreSearch || _currentSearchQuery.isEmpty) return;
    _isLoadingMoreSearch = true;
    notifyListeners();
    try {
      final nextPage = _searchPage + 1;
      final results = await Future.wait([
        _aniListService
            .search(_currentSearchQuery, page: nextPage, perPage: 25, includeNsfw: _includeNsfw)
            .catchError((_) => const <Anime>[]),
        _aniSearchService
            .browseAnime(page: nextPage, query: _currentSearchQuery)
            .catchError((_) => const <Anime>[]),
      ]);
      final existingIds = _searchResults.map((a) => a.id).toSet();
      final existingTitles = _searchResults
          .map((a) => a.displayTitle.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), ''))
          .toSet();
      final added = <Anime>[];
      for (final item in [...results[0], ...results[1]]) {
        final tKey = item.displayTitle.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
        if (existingIds.add(item.id) && (tKey.isEmpty || existingTitles.add(tKey))) {
          added.add(item);
        }
      }
      _searchPage = nextPage;
      _searchResults.addAll(added);
      _hasMoreSearch = added.isNotEmpty;
    } catch (_) {
      _hasMoreSearch = false;
    } finally {
      _isLoadingMoreSearch = false;
      notifyListeners();
    }
  }

  void clearSearch() {
    ++_searchRequestId;
    _currentSearchQuery = '';
    _searchResults = [];
    _searchPage = 1;
    _hasMoreSearch = false;
    _searchError = null;
    _isSearchLoading = false;
    notifyListeners();
  }

  /// Switch Movies Category tab ('recent', 'popular', 'upcoming')
  Future<void> setMoviesCategory(String category) async {
    if (_moviesCategory == category && _movies.isNotEmpty) return;
    _moviesCategory = category;
    _moviesSearchQuery = '';
    await fetchMovies(refresh: true);
  }

  /// Fetch Anime Movies with pagination and category support
  Future<void> fetchMovies({bool refresh = false}) {
    if (_movies.isNotEmpty && !refresh) return Future.value();
    final key = '${_moviesCategory}_${_moviesSearchQuery}_$_includeNsfw';
    if (!refresh && _moviesFetchInFlight != null && _moviesFetchInFlightKey == key) {
      return _moviesFetchInFlight!;
    }
    _moviesFetchInFlightKey = key;
    final future = _runFetchMovies(forceRefresh: refresh);
    _moviesFetchInFlight = future;
    future.whenComplete(() {
      if (identical(_moviesFetchInFlight, future)) {
        _moviesFetchInFlight = null;
      }
    });
    return future;
  }

  Future<void> _runFetchMovies({bool forceRefresh = false}) async {
    _moviesPage = 1;
    _hasMoreMovies = true;
    _isMoviesLoading = true;
    _moviesError = null;
    if (_movies.isEmpty &&
        _moviesCategory == 'recent' &&
        _moviesSearchQuery.isEmpty &&
        !_includeNsfw &&
        _storage != null) {
      final cached = _storage.loadCachedDefaultMovies();
      if (cached.isNotEmpty) {
        _movies = cached;
        _hasMoreMovies = false;
      }
    }
    notifyListeners();

    try {
      final fetched = await _aniListService.getMovies(
        page: _moviesPage,
        perPage: 25,
        category: _moviesCategory,
        search: _moviesSearchQuery.isNotEmpty ? _moviesSearchQuery : null,
        includeNsfw: _includeNsfw,
        forceRefresh: forceRefresh,
      );
      _movies = fetched;
      _hasMoreMovies = fetched.length >= 25;
      if (_moviesCategory == 'recent' &&
          _moviesSearchQuery.isEmpty &&
          !_includeNsfw &&
          fetched.isNotEmpty) {
        await _storage?.saveCachedDefaultMovies(fetched);
      }
    } catch (e) {
      debugPrint('[AnimeProvider] fetchMovies error: $e');
      if (_movies.isEmpty &&
          _moviesCategory == 'recent' &&
          _moviesSearchQuery.isEmpty &&
          !_includeNsfw &&
          _storage != null) {
        final cached = _storage.loadCachedDefaultMovies();
        if (cached.isNotEmpty) {
          _movies = cached;
          _hasMoreMovies = false;
        }
      }
      _moviesError = formatLoadError(
        e,
        fallback: 'Failed to load movies. Check internet connection.',
      );
    } finally {
      _isMoviesLoading = false;
      notifyListeners();
    }
  }

  /// Load next page of Anime Movies (infinite scroll)
  Future<void> loadMoreMovies() async {
    if (_isLoadingMoreMovies || !_hasMoreMovies || _isMoviesLoading) return;

    _isLoadingMoreMovies = true;
    notifyListeners();

    try {
      final nextPage = _moviesPage + 1;
      final fetched = await _aniListService.getMovies(
        page: nextPage,
        perPage: 25,
        category: _moviesCategory,
        search: _moviesSearchQuery.isNotEmpty ? _moviesSearchQuery : null,
        includeNsfw: _includeNsfw,
      );

      if (fetched.isNotEmpty) {
        _moviesPage = nextPage;
        final existingIds = _movies.map((m) => m.id).toSet();
        final newItems = fetched.where((m) => !existingIds.contains(m.id)).toList();
        _movies.addAll(newItems);
        _hasMoreMovies = fetched.length >= 25;
      } else {
        _hasMoreMovies = false;
      }
    } catch (_) {
      // Non-fatal error on pagination
    } finally {
      _isLoadingMoreMovies = false;
      notifyListeners();
    }
  }

  /// Search exclusively within Anime Movies
  Future<void> searchMovies(String query) async {
    _moviesSearchQuery = query.trim();
    _moviesPage = 1;
    _hasMoreMovies = true;
    _isMoviesLoading = true;
    _moviesError = null;
    notifyListeners();

    try {
      final fetched = await _aniListService.getMovies(
        page: 1,
        perPage: 25,
        search: _moviesSearchQuery.isNotEmpty ? _moviesSearchQuery : null,
        category: _moviesCategory,
        includeNsfw: _includeNsfw,
      );
      _movies = fetched;
      _hasMoreMovies = fetched.length >= 25;
    } catch (e) {
      debugPrint('[AnimeProvider] searchMovies error: $e');
      _moviesError = formatLoadError(
        e,
        fallback: 'Error searching movies.',
      );
    } finally {
      _isMoviesLoading = false;
      notifyListeners();
    }
  }

  void clearMoviesSearch() {
    _moviesSearchQuery = '';
    fetchMovies(refresh: true);
  }
}
