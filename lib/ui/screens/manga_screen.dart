import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/manga.dart';
import '../../core/utils/manga_deduplicator.dart';
import '../../core/utils/network_error_helper.dart';
import '../../core/utils/search_relevance.dart';
import '../../core/services/anilist_service.dart';
import '../../core/services/anisearch_service.dart';
import '../../core/services/comix_scraper.dart';
import '../../core/services/doh_http_client.dart';
import '../../core/services/mal_score_service.dart';
import '../../core/services/mangaball_service.dart';
import '../../core/services/mangadex_service.dart';
import '../../core/services/mangakatana_service.dart';
import '../../core/services/mgeko_service.dart';
import '../../core/services/novel_service.dart';
import '../../core/services/nsfw_sources_service.dart';
import '../../core/services/os_notification_service.dart';
import '../../core/services/xcomic_service.dart';
import '../../providers/bookmark_provider.dart';
import '../../providers/history_provider.dart';
import '../../providers/settings_provider.dart';
import '../helpers/media_navigation_helper.dart';
import '../widgets/ai_filter_dropdown.dart';
import '../widgets/bookmark_import_dialog.dart';
import '../widgets/horizontal_fade_scroll_bar.dart';
import '../widgets/manga_network_image.dart';
import '../widgets/rating_source_selector.dart';
import 'manga_detail_screen.dart';

class MangaScreen extends StatefulWidget {
  final ComixService? comixService;
  final MangaDexService? mangaDexService;
  final MangaKatanaService? mangaKatanaService;
  final MangaKatanaService? service;
  final MangaBallService? mangaBallService;
  final MGekoService? mgekoService;
  final XComicService? xcomicService;
  final AniSearchService? aniSearchService;
  final NsfwSourcesService? nsfwService;
  final AniListService? aniListService;
  final UnifiedNovelService? novelService;
  final bool isActive;

  const MangaScreen({
    super.key,
    this.comixService,
    this.mangaDexService,
    this.mangaKatanaService,
    this.service,
    this.mangaBallService,
    this.mgekoService,
    this.xcomicService,
    this.aniSearchService,
    this.nsfwService,
    this.aniListService,
    this.novelService,
    this.isActive = true,
  });

  @override
  State<MangaScreen> createState() => _MangaScreenState();
}

class _MangaScreenState extends State<MangaScreen> {
  late final ComixService _comix;
  late final MangaDexService _md;
  late final MangaKatanaService _mk;
  late final MangaBallService _mb;
  late final MGekoService _mgeko;
  late final XComicService _xcomic;
  late final AniSearchService _aniSearch;
  late final NsfwSourcesService _nsfw;
  late final AniListService _aniList;
  late final UnifiedNovelService _novels;
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  Timer? _debounce;

  late String _source; // 'all', 'mangadex', 'mangaball', 'mangakatana', 'xcomic', 'novel', 'following', ...
  String? _lastPrefManga;
  int _loadToken = 0;
  String _novelProvider = 'all'; // 'all', 'animeanyway', 'bunkobon', 'cyrisia'
  String _category = 'latest'; // comix/md: latest, trending, follows, recent, complete; mk: latest, popular
  String _followingSort = 'latest'; // 'latest', 'unread', 'az'
  String _typeFilter = 'all'; // 'all', 'manga', 'manhwa', 'manhua', 'novel'
  String _searchQuery = '';
  bool _searchByAuthor = false;
  bool _includeNsfw = false;
  bool _didInit = false;
  bool _pendingActivationLoad = false;
  bool _isResolvingCovers = false;
  final Set<String> _coverResolveAttempted = {};

  bool _isLoading = false;
  bool _isLoadingMore = false;
  bool _hasMore = true;
  int _page = 1;
  String? _error;
  bool _errorIsConnection = false;
  List<MangaSummary> _items = [];

  @override
  void initState() {
    super.initState();
    _comix = widget.comixService ?? ComixService();
    _md = widget.mangaDexService ?? MangaDexService();
    _mk = widget.mangaKatanaService ?? widget.service ?? MangaKatanaService();
    _mb = widget.mangaBallService ?? MangaBallService();
    _mgeko = widget.mgekoService ?? MGekoService();
    _xcomic = widget.xcomicService ?? XComicService();
    _aniSearch = widget.aniSearchService ?? AniSearchService();
    _nsfw = widget.nsfwService ?? NsfwSourcesService();
    _aniList = widget.aniListService ?? AniListService();
    _novels = widget.novelService ?? UnifiedNovelService();
    if (widget.service != null && widget.comixService == null) {
      _source = 'mangakatana';
    } else if (widget.comixService != null && widget.mangaKatanaService == null) {
      _source = 'comix';
    } else {
      _source = 'all';
    }
    _scrollController.addListener(_onScroll);
  }

  @override
  void didUpdateWidget(covariant MangaScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isActive && widget.isActive && _pendingActivationLoad) {
      _pendingActivationLoad = false;
      _isLoading = _source != 'following';
      _loadData(refresh: true, emitStartState: true);
    }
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
    final prefManga = settings?.defaultMangaProvider.trim().toLowerCase();
    const validSettingsSources = [
      'all',
      'mangadex',
      'mangaball',
      'mangakatana',
      'xcomic',
      'novel',
    ];
    if (!_didInit) {
      _didInit = true;
      _includeNsfw = nextNsfw;
      _lastPrefManga = prefManga;
      _source = _source.trim().toLowerCase();
      if (_source == 'all' &&
          prefManga != null &&
          validSettingsSources.contains(prefManga)) {
        _source = prefManga;
      }
      _items = [];
      _page = 1;
      _hasMore = true;
      _error = null;
      if (widget.isActive) {
        _pendingActivationLoad = false;
        _isLoading = _source != 'following';
        _loadData(refresh: true, emitStartState: false);
      } else {
        _pendingActivationLoad = true;
        _isLoading = false;
      }
    } else if (prefManga != _lastPrefManga &&
        prefManga != null &&
        validSettingsSources.contains(prefManga)) {
      _lastPrefManga = prefManga;
      if (_source.trim().toLowerCase() != prefManga) {
        _source = prefManga;
        _items = [];
        _page = 1;
        _hasMore = true;
        _error = null;
        if (_source == 'mangakatana' &&
            _category != 'latest' &&
            _category != 'popular') {
          _category = 'latest';
        }
        if (widget.isActive) {
          _pendingActivationLoad = false;
          _isLoading = _source != 'following';
          _loadData(refresh: true, emitStartState: false);
        } else {
          _pendingActivationLoad = true;
          _isLoading = false;
        }
      }
    } else if (nextNsfw != _includeNsfw) {
      _includeNsfw = nextNsfw;
      if (!_includeNsfw &&
          (_source == 'nsfw_all' || _source == 'ehentai' || _source == 'nhentai' || _source == 'hitomi')) {
        _source = 'all';
      }
      _items = [];
      _page = 1;
      _hasMore = true;
      _error = null;
      if (widget.isActive) {
        _pendingActivationLoad = false;
        _isLoading = _source != 'following';
        _loadData(refresh: true, emitStartState: false);
      } else {
        _pendingActivationLoad = true;
        _isLoading = false;
      }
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
    if (_source == 'following' || _isLoading || _isLoadingMore || !_hasMore) return;
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 380) {
      _loadMore();
    }
  }

  static List<MangaSummary> _mergeAndDedupe(
    List<MangaSummary> primary,
    List<MangaSummary> secondary,
  ) {
    return MangaDeduplicator.mergeAndDedupe([...primary, ...secondary]);
  }

  Future<List<MangaSummary>> _resolveAuthorCovers(List<MangaSummary> items) async {
    final out = List<MangaSummary>.from(items);
    final missing = <int>[
      for (int i = 0; i < out.length; i++)
        if (out[i].coverImage.trim().isEmpty) i,
    ];
    for (int start = 0; start < missing.length && start < 12; start += 4) {
      final chunk = missing.sublist(start, (start + 4).clamp(0, missing.length));
      await Future.wait(chunk.map((idx) async {
        final item = out[idx];
        String? cover = await _aniList.fetchMangaCover(item.title);
        if (cover == null || cover.trim().isEmpty) {
          final mdHits = await _md
              .searchManga(item.title, limit: 1, includeNsfw: _includeNsfw)
              .catchError((_) => const <MangaSummary>[]);
          if (mdHits.isNotEmpty && mdHits.first.coverImage.isNotEmpty) {
            cover = mdHits.first.coverImage;
          }
        }
        if (cover != null && cover.trim().isNotEmpty) {
          out[idx] = item.copyWith(coverImage: cover.trim());
        }
      }));
    }
    return out;
  }

  Future<List<MangaSummary>> _fetchPage(int page) async {
    final q = _searchQuery.trim();
    final normSource = _source.trim().toLowerCase();
    if (normSource == 'novel' || _typeFilter == 'novel') {
      return _novels.browseNovels(
        query: q,
        page: page,
        sourceFilter: _novelProvider,
        includeNsfw: _includeNsfw,
      );
    }

    if (normSource == 'nsfw_all') {
      if (!_includeNsfw) return const [];
      final results = await Future.wait([
        _nsfw.browseNHentai(page: page, query: q, includeNsfw: true).catchError((_) => const <MangaSummary>[]),
        _nsfw.browseEHentai(page: page, query: q, includeNsfw: true).catchError((_) => const <MangaSummary>[]),
        page == 1 && q.isNotEmpty
            ? _nsfw.browseHitomi(page: 1, query: q, includeNsfw: true).catchError((_) => const <MangaSummary>[])
            : Future.value(const <MangaSummary>[]),
      ]);
      var merged = _mergeAndDedupe(results[0], results[1]);
      if (results[2].isNotEmpty) merged = _mergeAndDedupe(merged, results[2]);
      return merged;
    }

    if (_source == 'nhentai') {
      if (!_includeNsfw) return const [];
      return _nsfw.browseNHentai(page: page, query: q, includeNsfw: _includeNsfw);
    }

    if (_source == 'ehentai') {
      if (!_includeNsfw) return const [];
      return _nsfw.browseEHentai(page: page, query: q, includeNsfw: _includeNsfw);
    }

    if (_source == 'hitomi') {
      if (!_includeNsfw) return const [];
      var hits = await _nsfw.browseHitomi(page: page, query: q, includeNsfw: _includeNsfw);
      // Hitomi has no server-side text search; cross-search nHentai/E-Hentai cleanly when Hitomi search returns empty
      if (hits.isEmpty && q.isNotEmpty) {
        final fallback = await Future.wait([
          _nsfw.browseNHentai(page: page, query: q, includeNsfw: true).catchError((_) => const <MangaSummary>[]),
          _nsfw.browseEHentai(page: page, query: q, includeNsfw: true).catchError((_) => const <MangaSummary>[]),
        ]);
        hits = _mergeAndDedupe(fallback[0], fallback[1]);
      }
      return hits;
    }

    // Author mode resolves via AniList Staff + MangaDex /author + author-verified scrapers,
    // strictly honoring the currently selected source when a single provider is active.
    if (q.isNotEmpty && _searchByAuthor && page == 1) {
      if (normSource == 'mangadex') {
        final mdHits = await _md
            .searchMangaByAuthor(q, includeNsfw: _includeNsfw)
            .catchError((_) => const <MangaSummary>[]);
        return MangaDeduplicator.mergeAndDedupe(mdHits);
      }
      if (normSource == 'mangakatana') {
        final mkHits = await _mk
            .searchManga(q, page: 1, byAuthor: true, includeNsfw: _includeNsfw)
            .catchError((_) => const <MangaSummary>[]);
        return MangaDeduplicator.mergeAndDedupe(mkHits);
      }
      if (normSource == 'mangaball') {
        final mbHits = await _mb
            .searchManga(q, page: 1, byAuthor: true, includeNsfw: _includeNsfw)
            .catchError((_) => const <MangaSummary>[]);
        return MangaDeduplicator.mergeAndDedupe(mbHits);
      }
      if (normSource == 'xcomic') {
        final xcHits = await _xcomic
            .searchManga(q, page: 1, byAuthor: true, includeNsfw: _includeNsfw)
            .catchError((_) => const <MangaSummary>[]);
        return MangaDeduplicator.mergeAndDedupe(xcHits);
      }

      final results = await Future.wait([
        _aniList.searchMangaByAuthorWorks(q, includeNsfw: _includeNsfw).catchError((_) => const <MangaSummary>[]),
        _md.searchMangaByAuthor(q, includeNsfw: _includeNsfw).catchError((_) => const <MangaSummary>[]),
        _mk.searchManga(q, page: 1, byAuthor: true, includeNsfw: _includeNsfw).catchError((_) => const <MangaSummary>[]),
        _mb.searchManga(q, page: 1, byAuthor: true, includeNsfw: _includeNsfw).catchError((_) => const <MangaSummary>[]),
        _xcomic.searchManga(q, page: 1, byAuthor: true, includeNsfw: _includeNsfw).catchError((_) => const <MangaSummary>[]),
      ]);
      final merged = MangaDeduplicator.mergeAndDedupe([
        ...results[0],
        ...results[1],
        ...results[2],
        ...results[3],
        ...results[4],
      ]);
      return _resolveAuthorCovers(merged);
    } else if (q.isNotEmpty && _searchByAuthor && page > 1) {
      return const [];
    }

    if (normSource == 'mangadex') {
      final tf = _typeFilter == 'all' ? null : _typeFilter;
      if (q.isNotEmpty) {
        var hits = await _md.searchManga(
          q,
          page: page,
          typeFilter: tf,
          includeNsfw: _includeNsfw,
        );
        final firstErr = _md.lastError;
        if (hits.isEmpty && page == 1) {
          final aliases = await _aniList.searchMangaAliases(q);
          for (final alt in aliases.take(2)) {
            if (alt.toLowerCase() == q.toLowerCase()) continue;
            hits = await _md.searchManga(
              alt,
              page: 1,
              typeFilter: tf,
              includeNsfw: _includeNsfw,
              aliasQueries: aliases,
            );
            if (hits.isNotEmpty) break;
          }
          if (hits.isEmpty && _md.lastError == null) {
            _md.lastError = firstErr;
          }
        }
        return MangaDeduplicator.mergeAndDedupe(hits);
      }
      return _md.browse(
        category: _category,
        page: page,
        typeFilter: tf,
        includeNsfw: _includeNsfw,
      );
    }

    if (normSource == 'mangaball') {
      final tf = _typeFilter == 'all' ? null : _typeFilter;
      if (q.isNotEmpty) {
        var hits = await _mb.searchManga(
          q,
          page: page,
          typeFilter: tf,
          includeNsfw: _includeNsfw,
        );
        if (hits.isEmpty && page == 1) {
          final aliases = await _aniList.searchMangaAliases(q);
          for (final alt in aliases.take(2)) {
            hits = await _mb.searchManga(alt, page: 1, typeFilter: tf, includeNsfw: _includeNsfw);
            if (hits.isNotEmpty) break;
          }
        }
        return MangaDeduplicator.mergeAndDedupe(hits);
      }
      return _mb.browse(
        category: _category,
        page: page,
        typeFilter: tf,
        includeNsfw: _includeNsfw,
      );
    }

    if (_source == 'xcomic') {
      if (q.isNotEmpty) {
        var hits = await _xcomic.searchManga(
          q,
          page: page,
          includeNsfw: _includeNsfw,
        );
        if (hits.isEmpty && page == 1) {
          final aliases = await _aniList.searchMangaAliases(q);
          for (final alt in aliases.take(2)) {
            hits = await _xcomic.searchManga(alt, page: 1, includeNsfw: _includeNsfw);
            if (hits.isNotEmpty) break;
          }
        }
        return MangaDeduplicator.mergeAndDedupe(hits);
      }
      return _xcomic.browse(page: page, includeNsfw: _includeNsfw);
    }

    if (_source == 'anisearch') {
      return _aniSearch.browseManga(
        page: page,
        query: q,
        includeNsfw: _includeNsfw,
      );
    }

    if (_source == 'all') {
      final tf = _typeFilter == 'all' ? null : _typeFilter;
      Future<List<T>> soft<T>(Future<List<T>> f) =>
          f.catchError((_) => const <Never>[]);

      if (q.isNotEmpty) {
        final includeNovelInAll = widget.novelService != null ||
            (widget.comixService == null && widget.mangaKatanaService == null);
        final results = await Future.wait([
          soft(_md.searchManga(q, page: page, typeFilter: tf, includeNsfw: _includeNsfw)),
          soft(_mb.searchManga(q, page: page, typeFilter: tf, includeNsfw: _includeNsfw)),
          soft(_mk.searchManga(q, page: page, includeNsfw: _includeNsfw)),
          soft(_xcomic.searchManga(q, page: page, includeNsfw: _includeNsfw)),
          soft(_mgeko.searchManga(q)),
          if (includeNovelInAll && _typeFilter == 'all' && page == 1)
            soft(_novels.browseNovels(query: q, page: 1, limit: 8, includeNsfw: _includeNsfw))
          else
            Future.value(const <MangaSummary>[]),
        ]);
        var merged = MangaDeduplicator.mergeAndDedupe([
          ...results[0],
          ...results[1],
          ...results[2],
          ...results[3],
          ...results[4],
          ...results[5],
        ]);
        merged = SearchRelevanceHelper.filterAndRank<MangaSummary>(
          merged,
          q,
          (m) => [m.title, ...m.altTitles],
        );
        if (merged.isEmpty && page == 1) {
          final aliases = await _aniList.searchMangaAliases(q);
          for (final alt in aliases.take(2)) {
            if (alt.toLowerCase() == q.toLowerCase()) continue;
            final altResults = await Future.wait([
              soft(_md.searchManga(alt, page: 1, typeFilter: tf, includeNsfw: _includeNsfw)),
              soft(_mb.searchManga(alt, page: 1, includeNsfw: _includeNsfw)),
              soft(_mk.searchManga(alt, page: 1, includeNsfw: _includeNsfw)),
              soft(_xcomic.searchManga(alt, page: 1, includeNsfw: _includeNsfw)),
            ]);
            merged = MangaDeduplicator.mergeAndDedupe([
              ...altResults[0],
              ...altResults[1],
              ...altResults[2],
              ...altResults[3],
            ]);
            if (merged.isNotEmpty) break;
          }
        }
        return merged;
      }

      final mdFuture = soft(_md.browse(
        category: _category,
        page: page,
        typeFilter: tf,
        includeNsfw: _includeNsfw,
      ));
      final mbFuture = soft(_mb.browse(
        category: _category,
        page: page,
        typeFilter: tf,
        includeNsfw: _includeNsfw,
      ));
      final mkFuture = soft((_category == 'trending' || _category == 'popular' || _category == 'follows')
          ? _mk.getPopularManga(page: page, includeNsfw: _includeNsfw)
          : _mk.getLatestUpdates(page: page, includeNsfw: _includeNsfw));
      final xcFuture = soft(_xcomic.browse(page: page, includeNsfw: _includeNsfw));
      final results = await Future.wait([mdFuture, mbFuture, mkFuture, xcFuture]);
      return MangaDeduplicator.mergeAndDedupe([
        ...results[0],
        ...results[1],
        ...results[2],
        ...results[3],
      ]);
    }

    if (_source == 'mangakatana') {
      if (q.isNotEmpty) {
        var hits = await _mk.searchManga(
          q,
          page: page,
          includeNsfw: _includeNsfw,
        );
        if (hits.isEmpty && page == 1) {
          final aliases = await _aniList.searchMangaAliases(q);
          for (final alt in aliases.take(2)) {
            hits = await _mk.searchManga(alt, page: 1, includeNsfw: _includeNsfw);
            if (hits.isNotEmpty) break;
          }
        }
        return MangaDeduplicator.mergeAndDedupe(hits);
      }
      return _category == 'popular'
          ? _mk.getPopularManga(page: page, includeNsfw: _includeNsfw)
          : _mk.getLatestUpdates(page: page, includeNsfw: _includeNsfw);
    }

    // Primary rich source: Comix.to
    if (q.isNotEmpty) {
      var hits = await _comix.search(
        q,
        page: page,
        byAuthor: _searchByAuthor,
        includeNsfw: _includeNsfw,
      );
      if (hits.isEmpty && page == 1) {
        // Misspelling or alternate title fallback via AniList Manga
        final aliases = await _aniList.searchMangaAliases(q, byAuthor: _searchByAuthor);
        for (final alt in aliases.take(2)) {
          if (alt.toLowerCase() == q.toLowerCase()) continue;
          hits = await _comix.search(alt, page: 1, includeNsfw: _includeNsfw);
          if (hits.isNotEmpty) break;
        }
      }
      return hits;
    }

    return _comix.browse(
      category: _category,
      page: page,
      typeFilter: _typeFilter == 'all' ? null : _typeFilter,
      includeNsfw: _includeNsfw,
    );
  }

  Future<void> _resolveMissingCovers(BookmarkProvider bookmarks) async {
    if (_isResolvingCovers) return;
    final pending = bookmarks.mangaBookmarks
        .where((m) =>
            m.coverImage.trim().isEmpty &&
            !_coverResolveAttempted.contains('${m.source}:${m.id}'))
        .take(12)
        .toList();
    if (pending.isEmpty) return;

    _isResolvingCovers = true;
    final resolved = <String, String>{};
    try {
      for (int i = 0; i < pending.length; i += 4) {
        final batch = pending.sublist(i, (i + 4).clamp(0, pending.length));
        await Future.wait(batch.map((m) async {
          final key = '${m.source}:${m.id}';
          _coverResolveAttempted.add(key);
          String? cover;
          if (m.url.contains('mangakatana.com')) {
            cover = await _mk.fetchCoverForUrl(m.url);
          }
          if (cover == null || cover.trim().isEmpty) {
            cover = await _aniList.fetchMangaCover(m.title);
          }
          if (cover != null && cover.trim().isNotEmpty) {
            resolved[key] = cover.trim();
          }
        }));
      }
      if (resolved.isNotEmpty) {
        await bookmarks.updateMangaBookmarkCovers(resolved);
      }
    } finally {
      _isResolvingCovers = false;
      // Schedule next chunk if more followed items still lack covers
      if (mounted &&
          _source == 'following' &&
          bookmarks.mangaBookmarks.any((m) =>
              m.coverImage.trim().isEmpty &&
              !_coverResolveAttempted.contains('${m.source}:${m.id}'))) {
        Future.microtask(() {
          if (mounted) _resolveMissingCovers(bookmarks);
        });
      }
    }
  }

  Future<void> _loadData({
    bool refresh = true,
    bool emitStartState = true,
  }) async {
    final token = ++_loadToken;
    if (_source == 'following') {
      if (emitStartState && mounted) {
        setState(() {
          _isLoading = false;
          _error = null;
          _hasMore = false;
        });
      } else {
        _isLoading = false;
        _error = null;
        _hasMore = false;
      }
      try {
        final bm = Provider.of<BookmarkProvider>(context, listen: false);
        _resolveMissingCovers(bm);
        final isFlutterTest =
            !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');
        if (!isFlutterTest && bm.mangaBookmarks.isNotEmpty) {
          HistoryProvider? hp;
          SettingsProvider? sp;
          try {
            hp = Provider.of<HistoryProvider>(context, listen: false);
          } catch (_) {}
          try {
            sp = Provider.of<SettingsProvider>(context, listen: false);
          } catch (_) {}
          unawaited(
            bm.checkFollowedMangaForUpdates(
              mangaDexService: _md,
              mangaKatanaService: _mk,
              mangaBallService: _mb,
              xcomicService: _xcomic,
              historyProvider: hp,
              notifications: OsNotificationService.instance,
              notificationsEnabled: sp?.notifyMangaChapters ?? true,
            ),
          );
        }
      } catch (_) {}
      return;
    }

    if (emitStartState && mounted) {
      setState(() {
        if (refresh) {
          _page = 1;
          _hasMore = true;
          _items = [];
        }
        _isLoading = true;
        _error = null;
        _errorIsConnection = false;
      });
    } else {
      _error = null;
      _errorIsConnection = false;
    }

    bool isDohEnabled = DohHttpClient.useDnsOverHttps;
    try {
      isDohEnabled = Provider.of<SettingsProvider>(context, listen: false).useDnsOverHttps;
    } catch (_) {}

    try {
      final results = await _fetchPage(1);
      if (!mounted || token != _loadToken) return;
      const singleMangaSources = {
        'mangadex',
        'mangaball',
        'mangakatana',
        'xcomic',
        'mgeko',
        'comix',
      };
      final normSource = _source.trim().toLowerCase();
      final scoped = singleMangaSources.contains(normSource)
          ? results
              .where((m) => m.source.trim().toLowerCase() == normSource)
              .toList()
          : results;
      String? fetchError;
      bool fetchErrorIsConn = false;
      if (scoped.isEmpty && singleMangaSources.contains(normSource)) {
        final svcErr = switch (normSource) {
          'mangadex' => (err: _md.lastError, isConn: _md.lastErrorIsConnection),
          'mangakatana' => (err: _mk.lastError, isConn: _mk.lastErrorIsConnection),
          'mangaball' => (err: _mb.lastError, isConn: _mb.lastErrorIsConnection),
          'xcomic' => (err: _xcomic.lastError, isConn: _xcomic.lastErrorIsConnection),
          _ => (err: null, isConn: false),
        };
        if (svcErr.err != null) {
          fetchErrorIsConn = svcErr.isConn;
          fetchError = NetworkErrorHelper.sanitizeErrorMessage(
            sourceName: NetworkErrorHelper.sourceDisplayName(normSource),
            isConnectionError: svcErr.isConn,
            isDohEnabled: isDohEnabled,
            fallbackMessage: svcErr.err,
          );
        }
      }
      setState(() {
        _items = scoped;
        _error = fetchError;
        _errorIsConnection = fetchErrorIsConn;
        _isLoading = false;
        _hasMore = scoped.isNotEmpty &&
            !(_searchByAuthor && _searchQuery.trim().isNotEmpty);
      });
      MangaImageLoader.prefetchUrls(
        scoped.take(8).map((e) => e.coverImage).toList(),
      );
      _scheduleScrollFill();
    } catch (e) {
      debugPrint('[MangaScreen] Load error for $_source: $e');
      if (!mounted || token != _loadToken) return;
      final isConn = NetworkErrorHelper.isConnectionError(e);
      setState(() {
        _errorIsConnection = isConn;
        _error = NetworkErrorHelper.sanitizeErrorMessage(
          sourceName: NetworkErrorHelper.sourceDisplayName(_source),
          isConnectionError: isConn,
          isDohEnabled: isDohEnabled,
        );
        _isLoading = false;
      });
    } finally {
      if (mounted && token == _loadToken && _isLoading) {
        setState(() => _isLoading = false);
      }
    }
  }

  void _scheduleScrollFill() {
    // Only auto-fill if initial page returned just a handful of items (< 8) and NOT on slow NSFW/Hitomi hosts
    if (_source == 'hitomi' || _source == 'ehentai' || _source == 'nsfw_all' || _source == 'nhentai') {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients || _isLoading || _isLoadingMore || !_hasMore) {
        return;
      }
      if (_scrollController.position.maxScrollExtent <= 40 && _items.length < 8 && _page < 2) {
        _loadMore();
      }
    });
  }

  Future<void> _loadMore() async {
    if (_isLoadingMore || !_hasMore || _source == 'following') return;
    final token = _loadToken;
    setState(() => _isLoadingMore = true);
    try {
      final nextPage = _page + 1;
      final fetched = await _fetchPage(nextPage);
      if (!mounted || token != _loadToken) return;
      const singleMangaSources = {
        'mangadex',
        'mangaball',
        'mangakatana',
        'xcomic',
        'mgeko',
        'comix',
      };
      final normSource = _source.trim().toLowerCase();
      final scoped = singleMangaSources.contains(normSource)
          ? fetched
              .where((m) => m.source.trim().toLowerCase() == normSource)
              .toList()
          : fetched;
      final existingKeys = _items.map((e) => '${e.source}:${e.id}').toSet();
      final uniqueNew = scoped.where((e) => existingKeys.add('${e.source}:${e.id}')).toList();
      setState(() {
        _page = nextPage;
        _items.addAll(uniqueNew);
        _hasMore = uniqueNew.isNotEmpty;
        _isLoadingMore = false;
      });
    } catch (_) {
      if (mounted && token == _loadToken) {
        setState(() {
          _isLoadingMore = false;
          _hasMore = false;
        });
      }
    }
  }

  void _enableDnsAndRetry() {
    try {
      Provider.of<SettingsProvider>(context, listen: false).toggleDnsOverHttps(true);
    } catch (_) {
      DohHttpClient.useDnsOverHttps = true;
    }
    _loadData(refresh: true);
  }

  void _switchSource(String nextSource) {
    final normalized = nextSource.trim().toLowerCase();
    if (_source.trim().toLowerCase() == normalized) return;
    setState(() {
      _source = normalized;
      _items = [];
      _error = null;
      _errorIsConnection = false;
      if (normalized == 'mangakatana' &&
          _category != 'latest' &&
          _category != 'popular') {
        _category = 'latest';
      }
    });
    _loadData(refresh: true);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bookmarks = Provider.of<BookmarkProvider>(context);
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
              _buildSourceChip('mangadex', 'MangaDex', isDark),
              const SizedBox(width: 6),
              _buildSourceChip('mangaball', 'MangaBall', isDark),
              const SizedBox(width: 6),
              _buildSourceChip('mangakatana', 'MangaKatana', isDark),
              const SizedBox(width: 6),
              _buildSourceChip('xcomic', 'XComic', isDark),
              const SizedBox(width: 6),
              _buildSourceChip('novel', 'Novels', isDark),
              if (_includeNsfw) ...[
                const SizedBox(width: 6),
                _buildSourceChip('nsfw_all', '18+ All', isDark),
                const SizedBox(width: 6),
                _buildSourceChip('nhentai', '18+ nHentai', isDark),
                const SizedBox(width: 6),
                _buildSourceChip('ehentai', '18+ E-Hentai', isDark),
                const SizedBox(width: 6),
                _buildSourceChip('hitomi', '18+ Hitomi', isDark),
              ],
              const SizedBox(width: 6),
              _buildSourceChip(
                'following',
                'Following (${bookmarks.mangaBookmarks.length})',
                isDark,
              ),
            ],
          ),
        ),
      );
    }

    Widget buildHeaderUtilities() {
      final unreadManga = bookmarks.unreadMangaCount;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (bookmarks.mangaBookmarks.isNotEmpty)
            IconButton(
              tooltip: unreadManga > 0
                  ? '$unreadManga followed manga updated'
                  : 'New Manga Chapters',
              onPressed: () => _showNewMangaChaptersSheet(context, bookmarks),
              icon: Stack(
                clipBehavior: Clip.none,
                children: [
                  Icon(
                    unreadManga > 0
                        ? Icons.notifications_active_rounded
                        : Icons.notifications_none_rounded,
                    size: 21,
                    color: unreadManga > 0 ? AppColors.lemonGreen : null,
                  ),
                  if (unreadManga > 0)
                    Positioned(
                      right: -4,
                      top: -4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: Colors.redAccent,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '$unreadManga',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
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
                setState(() => _includeNsfw = next);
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
          IconButton(
            icon: const Icon(Icons.download_for_offline_outlined, size: 21),
            color: AppColors.lemonGreen,
            tooltip: 'Import Manga / Anime Bookmarks',
            onPressed: () {
              showDialog(
                context: context,
                builder: (_) => const BookmarkImportDialog(defaultKind: 'manga'),
              );
            },
          ),
        ],
      );
    }

    String aiFilter = AiFilterHelper.all;
    try {
      aiFilter = Provider.of<SettingsProvider>(context).aiFilter;
    } catch (_) {}

    const singleMangaSources = {
      'mangadex',
      'mangaball',
      'mangakatana',
      'xcomic',
      'mgeko',
      'comix',
    };
    final normSource = _source.trim().toLowerCase();
    final rawList = normSource == 'following'
        ? bookmarks.mangaBookmarks.where((m) {
            if (!_includeNsfw && m.isNsfw) return false;
            final q = _searchQuery.trim().toLowerCase();
            if (q.isEmpty) return true;
            return m.title.toLowerCase().contains(q) ||
                m.authors.any((a) => a.toLowerCase().contains(q)) ||
                m.altTitles.any((t) => t.toLowerCase().contains(q));
          }).toList()
        : (singleMangaSources.contains(normSource)
            ? _items
                .where((m) => m.source.trim().toLowerCase() == normSource)
                .toList()
            : _items);

    final displayedItems = rawList
        .where((m) => AiFilterHelper.matchesManga(aiFilter, m))
        .toList();

    if (normSource == 'following' && displayedItems.length > 1) {
      displayedItems.sort((a, b) {
        final sa = bookmarks.getMangaUpdateState(a);
        final sb = bookmarks.getMangaUpdateState(b);
        if (_followingSort == 'az') {
          return a.title.toLowerCase().compareTo(b.title.toLowerCase());
        }
        if (_followingSort == 'unread') {
          final ua = sa?.hasNewChapter == true ? 1 : 0;
          final ub = sb?.hasNewChapter == true ? 1 : 0;
          if (ua != ub) return ub.compareTo(ua);
        }
        final da = sa?.latestChapterDate ?? a.updatedAt ?? '';
        final db = sb?.latestChapterDate ?? b.updatedAt ?? '';
        if (da.isNotEmpty && db.isNotEmpty && da != db) {
          return db.compareTo(da);
        }
        if (da.isNotEmpty != db.isNotEmpty) {
          return da.isNotEmpty ? -1 : 1;
        }
        return a.title.toLowerCase().compareTo(b.title.toLowerCase());
      });
    }

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            // Header + Source Switcher + Import Button
            if (isPortrait) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 8, 4),
                child: Row(
                  children: [
                    const Icon(Icons.menu_book_rounded, color: AppColors.lemonGreen, size: 22),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Manga / Novels',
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
                    const Icon(Icons.menu_book_rounded, color: AppColors.lemonGreen, size: 22),
                    const SizedBox(width: 8),
                    const Text(
                      'Manga / Novels',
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

            // Search Bar with Title / Author Mode Toggle
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Container(
                      height: 44,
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
                          hintText: _searchByAuthor
                              ? 'Search by author / artist (e.g. Eve, Inoue Takehiko)...'
                              : 'Search title or alt title (e.g. How to Eat Life, Berserk)...',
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
                          contentPadding: const EdgeInsets.symmetric(vertical: 11),
                        ),
                        onSubmitted: (val) {
                          setState(() => _searchQuery = val);
                          _loadData(refresh: true);
                        },
                        onChanged: (val) {
                          setState(() => _searchQuery = val);
                          if (_source == 'following') return;
                          _debounce?.cancel();
                          _debounce = Timer(const Duration(milliseconds: 500), () {
                            if (mounted) _loadData(refresh: true);
                          });
                        },
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  InkWell(
                    onTap: () {
                      setState(() => _searchByAuthor = !_searchByAuthor);
                      if (_searchQuery.trim().isNotEmpty && _source != 'following') {
                        _loadData(refresh: true);
                      }
                    },
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      height: 44,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: _searchByAuthor
                            ? AppColors.lemonGreen
                            : (isDark ? AppColors.darkCard : AppColors.lightCard),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: _searchByAuthor
                              ? AppColors.lemonGreen
                              : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _searchByAuthor ? Icons.person_search : Icons.title_rounded,
                            size: 16,
                            color: _searchByAuthor ? Colors.black : AppColors.lemonGreen,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            _searchByAuthor ? 'Author' : 'Title',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: _searchByAuthor ? Colors.black : null,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Following Sort Strip (Latest Updated / Unread First / A–Z)
            if (_source == 'following' && bookmarks.mangaBookmarks.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: HorizontalFadeScrollBar(
                        builder: (context, controller) => SingleChildScrollView(
                          controller: controller,
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              _buildFollowingSortChip('latest', 'Latest Updated', isDark),
                              const SizedBox(width: 8),
                              _buildFollowingSortChip(
                                'unread',
                                bookmarks.unreadMangaCount > 0
                                    ? 'Unread First (${bookmarks.unreadMangaCount})'
                                    : 'Unread First',
                                isDark,
                              ),
                              const SizedBox(width: 8),
                              _buildFollowingSortChip('az', 'A–Z', isDark),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton.icon(
                      onPressed: bookmarks.isCheckingMangaUpdates
                          ? null
                          : () => _triggerMangaUpdateCheck(bookmarks),
                      icon: bookmarks.isCheckingMangaUpdates
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppColors.lemonGreen,
                              ),
                            )
                          : const Icon(
                              Icons.refresh_rounded,
                              size: 16,
                              color: AppColors.lemonGreen,
                            ),
                      label: Text(
                        bookmarks.isCheckingMangaUpdates ? 'Checking...' : 'Check Now',
                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
              ),

            // Category + Type Filter Strip
            if ((_searchQuery.trim().isEmpty || _source == 'novel' || _typeFilter == 'novel') &&
                _source != 'following')
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: HorizontalFadeScrollBar(
                        builder: (context, controller) => SingleChildScrollView(
                          controller: controller,
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              ...(_source == 'novel' || _typeFilter == 'novel')
                                  ? [
                                      _buildNovelFilterChip('all', 'All Novel Sites', isDark),
                                      const SizedBox(width: 8),
                                      _buildNovelFilterChip('animeanyway', 'AnimeAnyway', isDark),
                                      const SizedBox(width: 8),
                                      _buildNovelFilterChip('bunkobon', 'Bunkobon', isDark),
                                      const SizedBox(width: 8),
                                      _buildNovelFilterChip('cyrisia', 'Cyrisia', isDark),
                                      const SizedBox(width: 8),
                                      _buildNovelFilterChip('sway', 'Sway', isDark),
                                      const SizedBox(width: 8),
                                      _buildNovelFilterChip('archive_org', 'Archive.org', isDark),
                                    ]
                                  : (_source == 'comix' || _source == 'all' || _source == 'mangadex')
                                      ? [
                                          _buildCategoryChip('latest', 'Latest Updates', isDark),
                                          const SizedBox(width: 8),
                                          _buildCategoryChip('trending', 'Most Popular', isDark),
                                          const SizedBox(width: 8),
                                          _buildCategoryChip('follows', 'Most Follows', isDark),
                                          const SizedBox(width: 8),
                                          _buildCategoryChip('recent', 'Recently Added', isDark),
                                          const SizedBox(width: 8),
                                          _buildCategoryChip('complete', 'Completed', isDark),
                                        ]
                                      : [
                                          _buildCategoryChip('latest', 'Latest Updates', isDark),
                                          const SizedBox(width: 8),
                                          _buildCategoryChip('popular', 'Popular Manga', isDark),
                                        ],
                              const SizedBox(width: 8),
                              const AiFilterDropdown(),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (_source == 'comix' ||
                        _source == 'all' ||
                        _source == 'mangadex' ||
                        _source == 'mangaball' ||
                        _source == 'novel') ...[
                      const SizedBox(width: 8),
                      DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: _source == 'novel' ? 'novel' : _typeFilter,
                          isDense: true,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: isDark ? Colors.white : Colors.black,
                          ),
                          items: const [
                            DropdownMenuItem(value: 'all', child: Text('All Types')),
                            DropdownMenuItem(value: 'manga', child: Text('Manga')),
                            DropdownMenuItem(value: 'manhwa', child: Text('Manhwa')),
                            DropdownMenuItem(value: 'manhua', child: Text('Manhua')),
                            DropdownMenuItem(value: 'novel', child: Text('Light Novels')),
                          ],
                          onChanged: (val) {
                            if (val == null) return;
                            setState(() {
                              _typeFilter = val;
                              if (val == 'novel' && _source != 'novel') {
                                _source = 'novel';
                              } else if (val != 'novel' && _source == 'novel') {
                                _source = 'all';
                              }
                            });
                            _loadData(refresh: true);
                          },
                        ),
                      ),
                    ],
                  ],
                ),
              ),

            // Grid Body with Infinite Scroll Pagination
            Expanded(
              child: Builder(
                builder: (context) {
                  HistoryProvider? historyProv;
                  try {
                    historyProv = Provider.of<HistoryProvider>(context);
                  } catch (_) {}
                  final readItems = historyProv?.readHistory ?? const [];
                  final showLastRead = readItems.isNotEmpty &&
                      _searchQuery.trim().isEmpty &&
                      _source != 'following' &&
                      !_isLoading;

                  return Column(
                    children: [
                      if (showLastRead)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Icon(Icons.menu_book_rounded, size: 15, color: AppColors.lemonGreen),
                                  const SizedBox(width: 6),
                                  const Text(
                                    'Continue Reading',
                                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                                  ),
                                  const Spacer(),
                                  Text(
                                    '${readItems.length} tracked',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              SizedBox(
                                height: 64,
                                child: HorizontalFadeScrollBar(
                                  child: ListView.separated(
                                    scrollDirection: Axis.horizontal,
                                    itemCount: readItems.length.clamp(0, 12),
                                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                                    itemBuilder: (_, idx) {
                                      final rh = readItems[idx];
                                      return InkWell(
                                        onTap: () => MediaNavigationHelper.openFromReadHistory(context, rh),
                                        borderRadius: BorderRadius.circular(8),
                                        child: Container(
                                          width: 210,
                                          padding: const EdgeInsets.all(6),
                                          decoration: BoxDecoration(
                                            color: isDark ? AppColors.darkCard : AppColors.lightCard,
                                            borderRadius: BorderRadius.circular(8),
                                            border: Border.all(
                                              color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                                            ),
                                          ),
                                          child: Row(
                                            children: [
                                              ClipRRect(
                                                borderRadius: BorderRadius.circular(5),
                                                child: SizedBox(
                                                  width: 36,
                                                  height: 50,
                                                  child: rh.coverImage.isNotEmpty
                                                      ? MangaNetworkImage(
                                                          imageUrl: rh.coverImage,
                                                          fit: BoxFit.cover,
                                                          cacheWidth: 160,
                                                        )
                                                      : Container(
                                                          color: Colors.black26,
                                                          child: const Icon(Icons.menu_book_rounded, size: 16, color: Colors.grey),
                                                        ),
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: Column(
                                                  mainAxisAlignment: MainAxisAlignment.center,
                                                  crossAxisAlignment: CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      rh.title,
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                                                    ),
                                                    const SizedBox(height: 2),
                                                    Text(
                                                      rh.progressLabel,
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: const TextStyle(fontSize: 10.5, color: AppColors.lemonGreen),
                                                    ),
                                                  ],
                                                ),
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
                          ),
                        ),
                      Expanded(
                        child: _isLoading
                  ? const Center(child: CircularProgressIndicator(color: AppColors.lemonGreen))
                  : _error != null
                      ? Builder(
                          builder: (context) {
                            bool isDohEnabled = DohHttpClient.useDnsOverHttps;
                            try {
                              isDohEnabled = Provider.of<SettingsProvider>(context).useDnsOverHttps;
                            } catch (_) {}
                            final displayErr = _errorIsConnection
                                ? NetworkErrorHelper.friendlyConnectionMessage(
                                    sourceName: NetworkErrorHelper.sourceDisplayName(_source),
                                    isDohEnabled: isDohEnabled,
                                  )
                                : _error!;
                            final showEnableDns = _errorIsConnection && !isDohEnabled;
                            return Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      showEnableDns ? Icons.dns_outlined : Icons.error_outline,
                                      color: showEnableDns ? AppColors.lemonGreen : Colors.redAccent,
                                      size: 38,
                                    ),
                                    const SizedBox(height: 10),
                                    Text(
                                      displayErr,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(fontSize: 13.5),
                                    ),
                                    const SizedBox(height: 14),
                                    Wrap(
                                      spacing: 10,
                                      runSpacing: 8,
                                      alignment: WrapAlignment.center,
                                      children: [
                                        if (showEnableDns)
                                          ElevatedButton.icon(
                                            onPressed: _enableDnsAndRetry,
                                            icon: const Icon(Icons.security_rounded, color: Colors.black, size: 18),
                                            label: const Text(
                                              'Enable DNS & Retry',
                                              style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
                                            ),
                                            style: ElevatedButton.styleFrom(backgroundColor: AppColors.lemonGreen),
                                          ),
                                        if (showEnableDns)
                                          OutlinedButton.icon(
                                            onPressed: () => _loadData(refresh: true),
                                            icon: const Icon(Icons.refresh, size: 18),
                                            label: const Text('Retry'),
                                          )
                                        else
                                          ElevatedButton.icon(
                                            onPressed: () => _loadData(refresh: true),
                                            icon: const Icon(Icons.refresh, color: Colors.black),
                                            label: const Text('Retry', style: TextStyle(color: Colors.black)),
                                            style: ElevatedButton.styleFrom(backgroundColor: AppColors.lemonGreen),
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        )
                      : displayedItems.isEmpty
                          ? Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _source == 'following'
                                        ? Icons.bookmark_border_rounded
                                        : Icons.menu_book_outlined,
                                    size: 46,
                                    color: Colors.grey,
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    _source == 'following'
                                        ? 'No followed manga yet. Tap Bookmark on any manga or Import from AniList/MAL.'
                                        : (_searchQuery.isNotEmpty
                                            ? 'No manga found for "$_searchQuery"'
                                            : 'No manga loaded right now.'),
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(color: Colors.grey, fontSize: 13),
                                  ),
                                ],
                              ),
                            )
                          : RefreshIndicator(
                              color: AppColors.lemonGreen,
                              onRefresh: () => _loadData(refresh: true),
                              child: CustomScrollView(
                                controller: _scrollController,
                                slivers: [
                                  SliverPadding(
                                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                                    sliver: SliverGrid(
                                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                        crossAxisCount: crossAxisCount,
                                        childAspectRatio: 0.60,
                                        crossAxisSpacing: 12,
                                        mainAxisSpacing: 14,
                                      ),
                                      delegate: SliverChildBuilderDelegate(
                                        (context, index) =>
                                            _buildMangaCard(displayedItems[index], isDark, bookmarks),
                                        childCount: displayedItems.length,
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
                                  else if (_hasMore && _source != 'following')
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
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSourceChip(String id, String label, bool isDark) {
    final selected = _source == id;
    return InkWell(
      onTap: () => _switchSource(id),
      borderRadius: BorderRadius.circular(18),
      child: Container(
        constraints: const BoxConstraints(minHeight: 40),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.lemonGreen
              : (isDark ? AppColors.darkCard : AppColors.lightCard),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: selected
                ? AppColors.lemonGreen
                : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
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

  Widget _buildNovelFilterChip(String id, String label, bool isDark) {
    final selected = _novelProvider == id;
    return InkWell(
      onTap: () {
        if (_novelProvider == id) return;
        setState(() => _novelProvider = id);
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

  Widget _buildFollowingSortChip(String id, String label, bool isDark) {
    final selected = _followingSort == id;
    return InkWell(
      onTap: () {
        if (_followingSort == id) return;
        setState(() => _followingSort = id);
      },
      borderRadius: BorderRadius.circular(20),
      child: Container(
        constraints: const BoxConstraints(minHeight: 36),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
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
            fontSize: 11.5,
            fontWeight: FontWeight.bold,
            color: selected ? Colors.black : (isDark ? Colors.white : Colors.black),
          ),
        ),
      ),
    );
  }

  Future<void> _triggerMangaUpdateCheck(BookmarkProvider bookmarks) async {
    HistoryProvider? hp;
    SettingsProvider? sp;
    try {
      hp = Provider.of<HistoryProvider>(context, listen: false);
    } catch (_) {}
    try {
      sp = Provider.of<SettingsProvider>(context, listen: false);
    } catch (_) {}
    final found = await bookmarks.checkFollowedMangaForUpdates(
      mangaDexService: _md,
      mangaKatanaService: _mk,
      mangaBallService: _mb,
      xcomicService: _xcomic,
      historyProvider: hp,
      notifications: OsNotificationService.instance,
      notificationsEnabled: sp?.notifyMangaChapters ?? true,
      force: true,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          found > 0
              ? 'Found $found followed manga with new chapters!'
              : 'All followed manga are up to date.',
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _showNewMangaChaptersSheet(
    BuildContext context,
    BookmarkProvider bookmarks,
  ) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).brightness == Brightness.dark
          ? AppColors.darkCard
          : AppColors.lightCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (sheetCtx) {
        return Consumer<BookmarkProvider>(
          builder: (ctx, bm, _) {
            final isDark = Theme.of(ctx).brightness == Brightness.dark;
            final updated = bm.updatedFollowedManga;
            HistoryProvider? hp;
            try {
              hp = Provider.of<HistoryProvider>(ctx, listen: false);
            } catch (_) {}

            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(ctx).height * 0.72,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 12, 8),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.notifications_active_rounded,
                            color: AppColors.lemonGreen,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              'New Manga Chapters',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          TextButton.icon(
                            onPressed: bm.isCheckingMangaUpdates
                                ? null
                                : () => _triggerMangaUpdateCheck(bm),
                            icon: bm.isCheckingMangaUpdates
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: AppColors.lemonGreen,
                                    ),
                                  )
                                : const Icon(Icons.refresh_rounded, size: 16),
                            label: const Text('Check Now'),
                          ),
                          if (updated.isNotEmpty)
                            TextButton(
                              onPressed: () => bm.markAllMangaRead(),
                              child: const Text(
                                'Mark All Read',
                                style: TextStyle(color: AppColors.lemonGreen),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    if (updated.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 32,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.check_circle_outline_rounded,
                              size: 40,
                              color: isDark
                                  ? AppColors.darkTextMuted
                                  : AppColors.lightTextMuted,
                            ),
                            const SizedBox(height: 10),
                            const Text(
                              'All caught up on followed manga!',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Tap "Check Now" to scan followed titles for new chapters.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: isDark
                                    ? AppColors.darkTextSecondary
                                    : AppColors.lightTextSecondary,
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      Flexible(
                        child: ListView.separated(
                          shrinkWrap: true,
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          itemCount: updated.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (_, idx) {
                            final m = updated[idx];
                            final state = bm.getMangaUpdateState(m);
                            final rh = hp?.getLastReadForSeries(
                              m.source,
                              m.id,
                              fallbackTitle: m.title,
                            );
                            final readCh = (rh?.chapterNumber ?? 0) > (state?.lastReadChapter ?? 0)
                                ? rh!.chapterNumber
                                : (state?.lastReadChapter ?? 0);
                            final readLabel = readCh > 0
                                ? 'Currently reading: Ch. ${MangaUpdateState.formatChapterNumber(readCh)}'
                                : 'Not started yet';
                            return ListTile(
                              leading: ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: SizedBox(
                                  width: 40,
                                  height: 56,
                                  child: m.coverImage.isNotEmpty
                                      ? MangaNetworkImage(
                                          imageUrl: m.coverImage,
                                          fit: BoxFit.cover,
                                          cacheWidth: 160,
                                        )
                                      : Container(
                                          color: AppColors.darkCard,
                                          child: const Icon(Icons.menu_book, size: 18),
                                        ),
                                ),
                              ),
                              title: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      m.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                        fontSize: 13.5,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppColors.lemonGreen,
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: const Text(
                                      'NEW',
                                      style: TextStyle(
                                        color: Colors.black,
                                        fontSize: 9,
                                        fontWeight: FontWeight.w900,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              subtitle: Text(
                                '${state?.latestChapter.isNotEmpty == true ? state!.latestChapter : m.latestChapter} • $readLabel',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: isDark
                                      ? AppColors.darkTextSecondary
                                      : AppColors.lightTextSecondary,
                                ),
                              ),
                              onTap: () {
                                Navigator.pop(sheetCtx);
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => MangaDetailScreen(
                                      summary: m,
                                      comixService: _comix,
                                      mangaDexService: _md,
                                      mangaKatanaService: _mk,
                                      mangaBallService: _mb,
                                      mgekoService: _mgeko,
                                      xcomicService: _xcomic,
                                      novelService: _novels,
                                      nsfwService: _nsfw,
                                    ),
                                  ),
                                );
                              },
                            );
                          },
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildMangaCard(MangaSummary item, bool isDark, BookmarkProvider bookmarks) {
    final followed = bookmarks.isMangaBookmarked(item.id, source: item.source);
    final updateState = _source == 'following' ? bookmarks.getMangaUpdateState(item) : null;
    final hasNewChapter = updateState?.hasNewChapter == true;
    double readingChapter = updateState?.lastReadChapter ?? 0.0;
    if (_source == 'following') {
      try {
        final rh = Provider.of<HistoryProvider>(context, listen: false).getLastReadForSeries(
          item.source,
          item.id,
          fallbackTitle: item.title,
        );
        if (rh != null && rh.chapterNumber > readingChapter) {
          readingChapter = rh.chapterNumber;
        }
      } catch (_) {}
    }
    if (item.malId != null &&
        item.malId! > 0 &&
        MalScoreService.instance.getCachedMangaScore(item.malId) == null) {
      MalScoreService.instance.fetchScore(kind: 'manga', malId: item.malId!);
    }

    return InkWell(
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => MangaDetailScreen(
              summary: item,
              comixService: _comix,
              mangaDexService: _md,
              mangaKatanaService: _mk,
              mangaBallService: _mb,
              mgekoService: _mgeko,
              xcomicService: _xcomic,
              novelService: _novels,
              nsfwService: _nsfw,
            ),
          ),
        );
      },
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
                  MangaNetworkImage(
                    imageUrl: item.coverImage,
                    fit: BoxFit.cover,
                    cacheWidth: 420,
                    errorWidget: Container(
                      color: AppColors.darkCard,
                      child: const Icon(Icons.menu_book, color: Colors.grey),
                    ),
                  ),
                  if ((item.source == 'comix' && item.type.isNotEmpty) ||
                      item.source == 'novel' ||
                      item.type == 'novel' ||
                      _source == 'all')
                    Positioned(
                      top: 6,
                      left: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.78),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          (item.source == 'novel' || item.type == 'novel')
                              ? 'NOVEL'
                              : (item.type.isNotEmpty
                                      ? (_source == 'all'
                                          ? '${item.displayType.toUpperCase()} • ${switch (item.source) {
                                              'comix' => 'CX',
                                              'mangadex' => 'MD',
                                              'mangaball' => 'MB',
                                              'xcomic' => 'XC',
                                              'mgeko' => 'MG',
                                              'anisearch' => 'AS',
                                              'anilist_author' => 'AL',
                                              'nhentai' => 'NH',
                                              'ehentai' => 'EH',
                                              'hitomi' => 'HT',
                                              _ => 'MK',
                                            }}'
                                          : item.displayType.toUpperCase())
                                  : item.source.toUpperCase()),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        if (hasNewChapter)
                          Container(
                            margin: const EdgeInsets.only(bottom: 4),
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.redAccent,
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: const Text(
                              'NEW',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 9,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        if (followed)
                          Container(
                            padding: const EdgeInsets.all(4),
                            decoration: const BoxDecoration(
                              color: AppColors.lemonGreen,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(Icons.bookmark, size: 12, color: Colors.black),
                          ),
                        ListenableBuilder(
                          listenable: MalScoreService.instance,
                          builder: (_, _) {
                            String ratingSource = 'all';
                            try {
                              ratingSource = Provider.of<SettingsProvider>(context).ratingSource;
                            } catch (_) {}
                            if (ratingSource == 'kitsu' &&
                                MalScoreService.instance.getCachedKitsuScore('manga', item.title) == null) {
                              MalScoreService.instance.fetchKitsuScore(kind: 'manga', title: item.title);
                            }
                            final mal = item.malScore ??
                                MalScoreService.instance.getCachedMangaScore(item.malId);
                            final kt = MalScoreService.instance.getCachedKitsuScore('manga', item.title);
                            final label = RatingSourceDropdown.formatBadgeText(
                              ratingSource: ratingSource,
                              alScore: item.rating,
                              malScore: mal,
                              kitsuScore: kt,
                            );
                            if (label == 'N/A') return const SizedBox.shrink();
                            return Container(
                              margin: EdgeInsets.only(top: followed ? 4 : 0),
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
                                    label,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 9,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                  if (item.latestChapter.isNotEmpty ||
                      (updateState != null && updateState.latestChapter.isNotEmpty) ||
                      readingChapter > 0)
                    Positioned(
                      bottom: 6,
                      left: 6,
                      right: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.82),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if ((updateState?.latestChapter ?? item.latestChapter).isNotEmpty)
                              Text(
                                (updateState?.latestChapter.isNotEmpty == true)
                                    ? updateState!.latestChapter
                                    : item.latestChapter,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AppColors.lemonGreen,
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            if (_source == 'following' && readingChapter > 0)
                              Text(
                                'Reading: Ch. ${MangaUpdateState.formatChapterNumber(readingChapter)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 9.2,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                          ],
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
}
