import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/manga.dart';
import '../../core/services/anilist_service.dart';
import '../../core/services/comix_scraper.dart';
import '../../core/services/doh_http_client.dart';
import '../../core/services/mal_score_service.dart';
import '../../core/services/mangaball_service.dart';
import '../../core/services/mangadex_service.dart';
import '../../core/services/mgeko_service.dart';
import '../../core/services/xcomic_service.dart';
import '../../core/utils/manga_chapter_merger.dart';
import '../../core/utils/manga_deduplicator.dart';
import '../../core/utils/network_error_helper.dart';
import '../../core/services/mangakatana_service.dart';
import '../../core/services/novel_service.dart';
import '../../core/services/nsfw_sources_service.dart';
import '../../core/utils/search_relevance.dart';
import '../../providers/bookmark_provider.dart';
import '../../providers/download_provider.dart';
import '../../providers/history_provider.dart';
import '../../providers/settings_provider.dart';
import '../widgets/magnet_handoff_dialog.dart';
import '../widgets/manga_network_image.dart';
import 'author_works_screen.dart';
import 'manga_reader_screen.dart';
import 'novel_reader_screen.dart';

class MangaDetailScreen extends StatefulWidget {
  final MangaSummary summary;
  final ComixService? comixService;
  final MangaDexService? mangaDexService;
  final MangaKatanaService? mangaKatanaService;
  final MangaBallService? mangaBallService;
  final MGekoService? mgekoService;
  final XComicService? xcomicService;
  final UnifiedNovelService? novelService;
  final NsfwSourcesService? nsfwService;
  final AniListService? aniListService;

  const MangaDetailScreen({
    super.key,
    required this.summary,
    this.comixService,
    this.mangaDexService,
    this.mangaKatanaService,
    this.mangaBallService,
    this.mgekoService,
    this.xcomicService,
    this.novelService,
    this.nsfwService,
    this.aniListService,
  });

  @override
  State<MangaDetailScreen> createState() => _MangaDetailScreenState();
}

class _MangaDetailScreenState extends State<MangaDetailScreen> {
  late final ComixService _comix;
  late final MangaDexService _md;
  late final MangaKatanaService _mk;
  late final MangaBallService _mb;
  late final MGekoService _mgeko;
  late final XComicService _xcomic;
  late final UnifiedNovelService _novels;
  late final NsfwSourcesService _nsfw;
  late final AniListService _aniList;
  MangaDetail? _detail;
  NovelSeriesDetail? _novelDetail;
  String _novelSourceFilter = 'all';
  bool _isLoading = true;
  bool _isLoadingChapters = false;
  bool _isAscending = false;
  bool _synopsisExpanded = false;

  String _chapterSourceFilter = 'all';
  final Map<String, List<MangaChapter>> _chaptersBySource = {};
  final Set<String> _checkedSources = {};
  String? _chapterError;
  bool _chapterErrorIsConnection = false;

  static const List<({String id, String label})> _chapterSourceOptions = [
    (id: 'all', label: 'All Sources'),
    (id: 'mangadex', label: 'MangaDex'),
    (id: 'mangaball', label: 'MangaBall'),
    (id: 'mangakatana', label: 'MangaKatana'),
    (id: 'xcomic', label: 'XComic'),
    (id: 'mgeko', label: 'MGeko'),
  ];

  static const Set<String> _specificMangaSources = {
    'mangadex',
    'mangaball',
    'mangakatana',
    'xcomic',
    'mgeko',
  };

  int _selectedGroupId = -1; // -1 = All groups
  String _sortBy = 'number'; // 'number' (Chapter) or 'volume' (Volume)
  String _chapterQuery = '';
  final TextEditingController _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _comix = widget.comixService ?? ComixService();
    _md = widget.mangaDexService ?? MangaDexService();
    _mk = widget.mangaKatanaService ?? MangaKatanaService();
    _mb = widget.mangaBallService ?? MangaBallService();
    _mgeko = widget.mgekoService ?? MGekoService();
    _xcomic = widget.xcomicService ?? XComicService();
    _novels = widget.novelService ?? UnifiedNovelService();
    _nsfw = widget.nsfwService ?? NsfwSourcesService();
    _aniList = widget.aniListService ?? AniListService();
    _loadDetail(emitStartState: false);
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<MangaDetail?> _fetchDirectDetail(String src, MangaSummary target) async {
    return switch (src) {
      'mangadex' => _md.getMangaDetail(target),
      'mangaball' => _mb.getMangaDetail(target),
      'mangakatana' => _mk.getMangaDetail(target),
      'xcomic' => _xcomic.getMangaDetail(target),
      'mgeko' => _mgeko.getMangaDetail(target),
      'comix' => _comix.getMangaDetail(
          target,
          groupId: _selectedGroupId,
          sortField: _sortBy,
          order: _isAscending ? 'asc' : 'desc',
        ),
      _ => null,
    };
  }

  ({String? error, bool isConnection}) _serviceErrorFor(String src) {
    return switch (src.trim().toLowerCase()) {
      'mangadex' => (error: _md.lastError, isConnection: _md.lastErrorIsConnection),
      'mangakatana' => (error: _mk.lastError, isConnection: _mk.lastErrorIsConnection),
      'mangaball' => (error: _mb.lastError, isConnection: _mb.lastErrorIsConnection),
      'xcomic' => (error: _xcomic.lastError, isConnection: _xcomic.lastErrorIsConnection),
      _ => (error: null, isConnection: false),
    };
  }

  Future<void> _loadDetail({bool emitStartState = true}) async {
    if (emitStartState && mounted) {
      setState(() {
        _isLoading = true;
        _chapterError = null;
        _chapterErrorIsConnection = false;
      });
    } else {
      _chapterError = null;
      _chapterErrorIsConnection = false;
    }
    try {
      if (widget.summary.source == 'novel' || widget.summary.type == 'novel') {
        final nd = await _novels.getNovelDetail(widget.summary);
        if (!mounted) return;
        final synthetic = MangaDetail(
          summary: nd.summary,
          authors: nd.authors.join(', '),
          description: nd.description,
          genres: nd.genres,
        );
        setState(() {
          _novelDetail = nd;
          _detail = synthetic;
          _isLoading = false;
        });
        if (nd.summary.malId != null && nd.summary.malId! > 0) {
          MalScoreService.instance.fetchScore(kind: 'manga', malId: nd.summary.malId!);
        } else {
          MalScoreService.instance.lookupByTitle(kind: 'manga', title: nd.summary.title);
        }
        return;
      }

      String preferredMangaSource = 'all';
      try {
        preferredMangaSource =
            Provider.of<SettingsProvider>(context, listen: false).defaultMangaProvider;
      } catch (_) {}

      final isSpecialSource = const ['ehentai', 'nhentai', 'hitomi', 'novel']
          .contains(widget.summary.source);
      final strictSingleSource = !isSpecialSource &&
          _specificMangaSources.contains(preferredMangaSource);
      if (strictSingleSource) {
        _chapterSourceFilter = preferredMangaSource;
      }

      MangaDetail? d;
      if (widget.summary.source == 'ehentai') {
        d = await _nsfw.getEHentaiDetail(widget.summary, includeNsfw: true);
      } else if (widget.summary.source == 'nhentai') {
        d = await _nsfw.getNHentaiDetail(widget.summary, includeNsfw: true);
      } else if (widget.summary.source == 'hitomi') {
        d = await _nsfw.getHitomiDetail(widget.summary, includeNsfw: true);
      } else if (strictSingleSource) {
        if (widget.summary.source == preferredMangaSource) {
          d = await _fetchDirectDetail(preferredMangaSource, widget.summary);
        } else if (widget.summary.effectiveSourceIds.containsKey(preferredMangaSource)) {
          final matchedSummary = widget.summary.copyWith(
            id: widget.summary.effectiveSourceIds[preferredMangaSource],
            url: widget.summary.effectiveSourceUrls[preferredMangaSource] ?? widget.summary.url,
            source: preferredMangaSource,
          );
          d = await _fetchDirectDetail(preferredMangaSource, matchedSummary);
        } else {
          d = await _fetchDetailFromSource(preferredMangaSource, widget.summary);
        }
        _recordSourceChapters(preferredMangaSource, d?.chapters);
        d ??= MangaDetail(
          summary: widget.summary,
          authors: widget.summary.authors.join(', '),
          altNames: widget.summary.altTitles,
        );
      } else if (widget.summary.source == 'mangadex') {
        d = await _md.getMangaDetail(widget.summary);
        _recordSourceChapters('mangadex', d?.chapters);
        if (d == null ||
            MangaChapterMerger.isChapterListIncomplete(
              d.chapters,
              summary: d.summary,
            )) {
          d = await _resolveChaptersFromFallback(
            d?.summary ?? widget.summary,
            d,
            trySources: const ['mangakatana', 'mangaball', 'xcomic', 'mgeko'],
          );
        }
      } else if (widget.summary.source == 'mangaball') {
        d = await _mb.getMangaDetail(widget.summary);
        _recordSourceChapters('mangaball', d?.chapters);
        if (d == null ||
            MangaChapterMerger.isChapterListIncomplete(
              d.chapters,
              summary: d.summary,
            )) {
          d = await _resolveChaptersFromFallback(
            d?.summary ?? widget.summary,
            d,
            trySources: const ['mangadex', 'mangakatana', 'xcomic', 'mgeko'],
          );
        }
      } else if (widget.summary.source == 'anisearch' || widget.summary.source == 'anilist_author') {
        if (widget.summary.type == 'novel') {
          final ndHits = await _novels.browseNovels(query: widget.summary.title, limit: 1);
          if (ndHits.isNotEmpty) {
            final nd = await _novels.getNovelDetail(ndHits.first);
            if (!mounted) return;
            _novelDetail = nd;
            d = MangaDetail(
              summary: widget.summary,
              authors: widget.summary.authors.isNotEmpty
                  ? widget.summary.authors.join(', ')
                  : nd.authors.join(', '),
              description: nd.description,
              genres: nd.genres,
            );
          }
        }
        d ??= await _resolveChaptersFromFallback(
          widget.summary,
          null,
          trySources: const ['mangadex', 'mangakatana', 'mangaball', 'xcomic', 'mgeko'],
        );
      } else if (widget.summary.source == 'comix') {
        // If placeholder from AniList import (`al_...`), search Comix first; fall back if Comix blocks (403)
        var target = widget.summary;
        if (target.id.startsWith('al_')) {
          try {
            final hits = await _comix.search(target.title, limit: 5);
            final picked = _pickBestFallbackCandidate(hits, target);
            if (picked != null) target = picked;
          } catch (_) {}
        }
        try {
          d = await _comix.getMangaDetail(
            target,
            groupId: _selectedGroupId,
            sortField: _sortBy,
            order: _isAscending ? 'asc' : 'desc',
          );
        } catch (_) {}
        _recordSourceChapters('comix', d?.chapters);
        if (d == null ||
            MangaChapterMerger.isChapterListIncomplete(
              d.chapters,
              summary: d.summary,
            )) {
          d = await _resolveChaptersFromFallback(
            d?.summary ?? target,
            d,
            trySources: const ['mangadex', 'mangakatana', 'mangaball', 'xcomic', 'mgeko'],
          );
        }
      } else {
        d = widget.summary.source == 'xcomic'
            ? await _xcomic.getMangaDetail(widget.summary)
            : (widget.summary.source == 'mgeko'
                ? await _mgeko.getMangaDetail(widget.summary)
                : await _mk.getMangaDetail(widget.summary));
        _recordSourceChapters(widget.summary.source, d?.chapters);
        if (d == null ||
            MangaChapterMerger.isChapterListIncomplete(
              d.chapters,
              summary: d.summary,
            )) {
          d = await _resolveChaptersFromFallback(
            d?.summary ?? widget.summary,
            d,
            trySources: const ['mangadex', 'mangakatana', 'mangaball', 'xcomic', 'mgeko'],
          );
        }
      }
      if (!mounted) return;
      String? loadErr;
      bool loadErrConn = false;
      if (d == null || d.chapters.isEmpty) {
        final activeSrc = strictSingleSource
            ? preferredMangaSource
            : widget.summary.source;
        final svcErr = _serviceErrorFor(activeSrc);
        if (svcErr.error != null) {
          bool isDoh = DohHttpClient.useDnsOverHttps;
          try {
            isDoh = Provider.of<SettingsProvider>(context, listen: false).useDnsOverHttps;
          } catch (_) {}
          loadErrConn = svcErr.isConnection;
          loadErr = NetworkErrorHelper.sanitizeErrorMessage(
            sourceName: NetworkErrorHelper.sourceDisplayName(activeSrc),
            isConnectionError: svcErr.isConnection,
            isDohEnabled: isDoh,
            fallbackMessage: svcErr.error,
          );
        }
      }
      setState(() {
        _detail = d;
        _chapterError = loadErr;
        _chapterErrorIsConnection = loadErrConn;
        _isLoading = false;
      });
      if (d != null && d.chapters.isNotEmpty) {
        try {
          final bookmarks = Provider.of<BookmarkProvider>(context, listen: false);
          final sum = d.summary;
          if (bookmarks.isMangaBookmarked(sum.id, source: sum.source) ||
              bookmarks.isMangaBookmarked(widget.summary.id, source: widget.summary.source)) {
            final best = d.chapters.reduce((a, b) {
              final na = a.chapterNumber > 0
                  ? a.chapterNumber
                  : MangaUpdateState.parseChapterNumber(a.title);
              final nb = b.chapterNumber > 0
                  ? b.chapterNumber
                  : MangaUpdateState.parseChapterNumber(b.title);
              return nb > na ? b : a;
            });
            final bestNum = best.chapterNumber > 0
                ? best.chapterNumber
                : MangaUpdateState.parseChapterNumber(best.title);
            if (bestNum > 0) {
              double lastRead = 0.0;
              try {
                final rh = Provider.of<HistoryProvider>(context, listen: false)
                    .getLastReadForSeries(
                  widget.summary.source,
                  widget.summary.id,
                  fallbackTitle: widget.summary.title,
                );
                if (rh != null) lastRead = rh.chapterNumber;
              } catch (_) {}
              bookmarks.recordMangaLatestChapter(
                widget.summary,
                latestChapter: 'Ch. ${MangaUpdateState.formatChapterNumber(bestNum)}',
                chapterNumber: bestNum,
                chapterDate: best.uploadDate,
                lastReadChapter: lastRead,
                notify: false,
              );
            }
          }
        } catch (_) {}
      }
      if (d != null) {
        final sum = d.summary;
        if (_extractAuthorList(d, sum).isEmpty) {
          _aniList.fetchMangaAuthors(sum.title).then((foundAuthors) {
            if (!mounted || foundAuthors.isEmpty || _detail == null) return;
            final cur = _detail!;
            if (_extractAuthorList(cur, cur.summary).isNotEmpty) return;
            setState(() {
              _detail = MangaDetail(
                summary: cur.summary.copyWith(authors: foundAuthors),
                authors: foundAuthors.join(', '),
                artists: cur.artists,
                description: cur.description,
                genres: cur.genres,
                demographics: cur.demographics,
                tags: cur.tags,
                altNames: cur.altNames,
                groups: cur.groups,
                chapters: cur.chapters,
                ratedScore: cur.ratedScore,
                followsTotal: cur.followsTotal,
                anilistUrl: cur.anilistUrl,
                malUrl: cur.malUrl,
                authorUrls: cur.authorUrls,
              );
            });
          });
        }
        if (sum.malId != null && sum.malId! > 0) {
          MalScoreService.instance.fetchScore(kind: 'manga', malId: sum.malId!);
        } else if (sum.malScore == null) {
          MalScoreService.instance.lookupByTitle(kind: 'manga', title: sum.title).then((res) {
            if (!mounted || res.score == null) return;
            setState(() {
              _detail = MangaDetail(
                summary: sum.copyWith(malId: res.malId, malScore: res.score),
                authors: d!.authors,
                artists: d.artists,
                description: d.description,
                genres: d.genres,
                demographics: d.demographics,
                tags: d.tags,
                altNames: d.altNames,
                groups: d.groups,
                chapters: d.chapters,
                ratedScore: d.ratedScore,
                followsTotal: d.followsTotal,
                anilistUrl: d.anilistUrl,
                malUrl: d.malUrl,
                authorUrls: d.authorUrls,
              );
            });
          });
        }
      }
    } catch (e) {
      debugPrint('[MangaDetailScreen] Load error for ${widget.summary.source}: $e');
      if (mounted) {
        bool isDoh = DohHttpClient.useDnsOverHttps;
        try {
          isDoh = Provider.of<SettingsProvider>(context, listen: false).useDnsOverHttps;
        } catch (_) {}
        final isConn = NetworkErrorHelper.isConnectionError(e);
        _chapterErrorIsConnection = isConn;
        _chapterError = NetworkErrorHelper.sanitizeErrorMessage(
          sourceName: NetworkErrorHelper.sourceDisplayName(widget.summary.source),
          isConnectionError: isConn,
          isDohEnabled: isDoh,
        );
      }
    } finally {
      if (mounted && _isLoading) {
        setState(() => _isLoading = false);
      }
    }
  }

  void _recordSourceChapters(String src, List<MangaChapter>? chapters) {
    _checkedSources.add(src);
    if (chapters != null && chapters.isNotEmpty) {
      _chaptersBySource[src] = chapters;
    } else {
      _chaptersBySource.putIfAbsent(src, () => const []);
    }
  }

  Future<MangaDetail?> _fetchDetailFromSource(
    String src,
    MangaSummary target, {
    List<String>? preloadedAliases,
  }) async {
    bool includeNsfw = target.isNsfw;
    if (mounted) {
      try {
        includeNsfw = includeNsfw || Provider.of<SettingsProvider>(context, listen: false).showNsfw;
      } catch (_) {}
    }

    // Direct source ID shortcut from cross-source merged search result.
    final attachedId = target.effectiveSourceIds[src];
    if (attachedId != null && attachedId.isNotEmpty) {
      try {
        final directTarget = target.copyWith(
          id: attachedId,
          url: target.effectiveSourceUrls[src] ?? target.url,
          source: src,
        );
        final directDetail = await _fetchDirectDetail(src, directTarget);
        if (directDetail != null && directDetail.chapters.isNotEmpty) {
          return directDetail;
        }
      } catch (_) {}
    }

    final queries = _buildFallbackQueries(target, limit: 6);
    if (preloadedAliases != null) {
      for (final alt in preloadedAliases) {
        final cleaned = MangaDeduplicator.cleanDisplayTitle(alt);
        if (cleaned.isNotEmpty &&
            RegExp(r'[A-Za-z0-9]').hasMatch(cleaned) &&
            !queries.any((q) => q.toLowerCase() == cleaned.toLowerCase())) {
          queries.add(cleaned);
        }
      }
    } else if (target.altTitles.length < 2) {
      try {
        final alAliases = await _aniList
            .searchMangaAliases(MangaDeduplicator.cleanDisplayTitle(target.title));
        for (final alt in alAliases) {
          final cleaned = MangaDeduplicator.cleanDisplayTitle(alt);
          if (cleaned.isNotEmpty &&
              RegExp(r'[A-Za-z0-9]').hasMatch(cleaned) &&
              !queries.any((q) => q.toLowerCase() == cleaned.toLowerCase())) {
            queries.add(cleaned);
          }
        }
      } catch (_) {}
    }

    MangaDetail? bestLowConfidence;
    MangaDetail? bestEmpty;
    final seenCandidateIds = <String>{};

    for (final q in queries.take(6)) {
      try {
        List<MangaSummary> hits = const [];
        if (src == 'comix') {
          hits = await _comix.search(q, limit: 8, includeNsfw: includeNsfw);
        } else if (src == 'mangadex') {
          hits = await _md.searchManga(
            q,
            includeNsfw: includeNsfw,
            aliasQueries: target.altTitles,
          );
        } else if (src == 'mangaball') {
          hits = await _mb.searchManga(
            q,
            includeNsfw: includeNsfw,
            aliasQueries: target.altTitles,
          );
        } else if (src == 'mangakatana') {
          hits = await _mk.searchManga(
            q,
            includeNsfw: includeNsfw,
            aliasQueries: target.altTitles,
          );
        } else if (src == 'mgeko') {
          hits = await _mgeko.searchManga(q);
        } else if (src == 'xcomic') {
          hits = await _xcomic.searchManga(
            q,
            includeNsfw: includeNsfw,
            aliasQueries: target.altTitles,
          );
        }

        final picked = _pickBestFallbackCandidateScored(hits, target);
        if (picked == null) continue;
        if (!seenCandidateIds.add('${picked.candidate.source}:${picked.candidate.id}')) {
          continue;
        }

        final detail = await _fetchDirectDetail(src, picked.candidate);
        if (detail == null) continue;
        if (detail.chapters.isNotEmpty) {
          if (picked.score >= 80) {
            return detail;
          }
          if (bestLowConfidence == null ||
              detail.chapters.length > bestLowConfidence.chapters.length) {
            bestLowConfidence = detail;
          }
        } else {
          bestEmpty ??= detail;
        }
      } catch (_) {}
    }
    return bestLowConfidence ?? bestEmpty;
  }

  Future<void> _switchChapterSource(
    String nextSource, {
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh && _chapterSourceFilter == nextSource) return;
    setState(() {
      _chapterSourceFilter = nextSource;
      _chapterError = null;
      _chapterErrorIsConnection = false;
    });
    final target = _detail?.summary ?? widget.summary;
    if (nextSource == 'all') {
      final unchecked = _specificMangaSources
          .where((s) => forceRefresh || !_checkedSources.contains(s))
          .toList();
      if (unchecked.isEmpty) return;
      setState(() => _isLoadingChapters = true);
      try {
        final sharedAliases = target.altTitles.length < 2
            ? await _aniList
                .searchMangaAliases(MangaDeduplicator.cleanDisplayTitle(target.title))
                .catchError((_) => const <String>[])
            : target.altTitles;
        await Future.wait(unchecked.map((src) async {
          final fb = await _fetchDetailFromSource(
            src,
            target,
            preloadedAliases: sharedAliases,
          );
          _recordSourceChapters(src, fb?.chapters);
        }));
      } finally {
        if (mounted) {
          setState(() => _isLoadingChapters = false);
        }
      }
      return;
    }
    if (!forceRefresh && _checkedSources.contains(nextSource)) return;

    setState(() => _isLoadingChapters = true);
    try {
      final fb = await _fetchDetailFromSource(nextSource, target);
      if (!mounted) return;
      String? srcErr;
      bool srcErrConn = false;
      if (fb == null || fb.chapters.isEmpty) {
        final svcErr = _serviceErrorFor(nextSource);
        if (svcErr.error != null) {
          bool isDoh = DohHttpClient.useDnsOverHttps;
          try {
            isDoh = Provider.of<SettingsProvider>(context, listen: false).useDnsOverHttps;
          } catch (_) {}
          srcErrConn = svcErr.isConnection;
          srcErr = NetworkErrorHelper.sanitizeErrorMessage(
            sourceName: NetworkErrorHelper.sourceDisplayName(nextSource),
            isConnectionError: svcErr.isConnection,
            isDohEnabled: isDoh,
            fallbackMessage: svcErr.error,
          );
        }
      }
      setState(() {
        _recordSourceChapters(nextSource, fb?.chapters);
        _chapterError = srcErr;
        _chapterErrorIsConnection = srcErrConn;
        _isLoadingChapters = false;
      });
    } finally {
      if (mounted && _isLoadingChapters) {
        setState(() => _isLoadingChapters = false);
      }
    }
  }

  void _retryChapters({bool enableDns = false}) {
    if (enableDns) {
      try {
        Provider.of<SettingsProvider>(context, listen: false).toggleDnsOverHttps(true);
      } catch (_) {
        DohHttpClient.useDnsOverHttps = true;
      }
    }
    _checkedSources.clear();
    if (_chapterSourceFilter == 'all') {
      _loadDetail();
    } else {
      _switchChapterSource(_chapterSourceFilter, forceRefresh: true);
    }
  }

  Future<MangaDetail?> _resolveChaptersFromFallback(
    MangaSummary target,
    MangaDetail? primary, {
    required List<String> trySources,
  }) async {
    if (primary != null &&
        !MangaChapterMerger.isChapterListIncomplete(
          primary.chapters,
          summary: primary.summary,
        )) {
      return primary;
    }

    MangaDetail? current = primary;
    final sharedAliases = target.altTitles.length < 2
        ? await _aniList
            .searchMangaAliases(MangaDeduplicator.cleanDisplayTitle(target.title))
            .catchError((_) => const <String>[])
        : target.altTitles;

    for (final src in trySources) {
      if (src == target.source) continue;
      final fb = await _fetchDetailFromSource(
        src,
        target,
        preloadedAliases: sharedAliases,
      );
      _recordSourceChapters(src, fb?.chapters);
      if (fb != null && fb.chapters.isNotEmpty) {
        final existingChapters = current?.chapters ?? const <MangaChapter>[];
        final combinedChapters = existingChapters.isEmpty
            ? fb.chapters
            : MangaChapterMerger.mergeChapters(existingChapters, fb.chapters);
        final baseSummary = current != null && current.chapters.isNotEmpty
            ? current.summary
            : fb.summary.copyWith(
                title: target.title.isNotEmpty ? target.title : fb.summary.title,
                coverImage: target.coverImage.isNotEmpty
                    ? target.coverImage
                    : fb.summary.coverImage,
                altTitles: {
                  ...target.altTitles,
                  ...fb.summary.altTitles,
                }.toList(),
                authors:
                    target.authors.isNotEmpty ? target.authors : fb.summary.authors,
                rating: target.rating ?? fb.summary.rating,
                malId: target.malId ?? fb.summary.malId,
                malScore: target.malScore ?? fb.summary.malScore,
              );
        current = MangaDetail(
          summary: baseSummary,
          authors: (current?.authors.isNotEmpty ?? false)
              ? current!.authors
              : fb.authors,
          artists: (current?.artists.isNotEmpty ?? false)
              ? current!.artists
              : fb.artists,
          description: (current?.description.isNotEmpty ?? false)
              ? current!.description
              : fb.description,
          genres: (current?.genres.isNotEmpty ?? false)
              ? current!.genres
              : fb.genres,
          demographics: (current?.demographics.isNotEmpty ?? false)
              ? current!.demographics
              : fb.demographics,
          tags: (current?.tags.isNotEmpty ?? false) ? current!.tags : fb.tags,
          altNames: {
            ...?current?.altNames,
            ...fb.altNames,
            ...target.altTitles,
          }.toList(),
          groups: (current?.groups.isNotEmpty ?? false)
              ? current!.groups
              : fb.groups,
          chapters: combinedChapters,
          ratedScore: current?.ratedScore ?? fb.ratedScore,
          followsTotal: current?.followsTotal ?? fb.followsTotal,
          anilistUrl: current?.anilistUrl ?? fb.anilistUrl,
          malUrl: current?.malUrl ?? fb.malUrl,
          authorUrls: {
            ...fb.authorUrls,
            ...?current?.authorUrls,
          },
        );
        if (!MangaChapterMerger.isChapterListIncomplete(
          combinedChapters,
          summary: baseSummary,
        )) {
          return current;
        }
      }
    }
    return current;
  }

  static List<String> _buildFallbackQueries(MangaSummary target, {int limit = 8}) {
    final querySet = <String>{};
    void addQuery(String raw) {
      final t = raw.trim();
      final cleaned = MangaDeduplicator.cleanDisplayTitle(t);
      if (cleaned.isNotEmpty && RegExp(r'[A-Za-z0-9]').hasMatch(cleaned)) {
        querySet.add(cleaned);
      }
      if (t.isNotEmpty && RegExp(r'[A-Za-z0-9]').hasMatch(t)) {
        querySet.add(t);
      }
    }

    addQuery(target.title);
    for (final alt in target.altTitles) {
      addQuery(alt);
    }
    return querySet.take(limit).toList();
  }

  static ({MangaSummary candidate, int score})? _pickBestFallbackCandidateScored(
    List<MangaSummary> hits,
    MangaSummary target,
  ) {
    if (hits.isEmpty) return null;
    final targetQueries = _buildFallbackQueries(target);
    final targetLower = target.title.toLowerCase();
    const spinOffWords = ['colored', 'full color', 'doujin', 'anthology', 'official comic'];
    final targetWantsSpinoff = spinOffWords.any(targetLower.contains);

    MangaSummary? best;
    int bestScore = 0;
    for (final hit in hits) {
      int score = 0;
      if (target.anilistId != null &&
          target.anilistId! > 0 &&
          hit.anilistId == target.anilistId) {
        score = 150;
      } else if (target.malId != null &&
          target.malId! > 0 &&
          hit.malId == target.malId) {
        score = 145;
      } else {
        for (final q in targetQueries) {
          final s = SearchRelevanceHelper.scoreCandidate(
            q,
            [
              MangaDeduplicator.cleanDisplayTitle(hit.title),
              hit.title,
              ...hit.altTitles,
            ],
          );
          if (s > score) score = s;
        }
      }
      if (score <= 0) continue;
      if (!targetWantsSpinoff) {
        final hLower = hit.title.toLowerCase();
        if (spinOffWords.any(hLower.contains)) {
          score -= 25;
        }
      }
      if (score > bestScore) {
        bestScore = score;
        best = hit;
      }
    }
    return best != null ? (candidate: best, score: bestScore) : null;
  }

  static MangaSummary? _pickBestFallbackCandidate(
    List<MangaSummary> hits,
    MangaSummary target,
  ) =>
      _pickBestFallbackCandidateScored(hits, target)?.candidate;

  Future<void> _reloadComixChapters() async {
    final detail = _detail;
    if (detail == null || detail.summary.source != 'comix') return;
    setState(() => _isLoadingChapters = true);
    try {
      final chapters = await _comix.getChapters(
        detail.summary.id,
        limit: 120,
        groupId: _selectedGroupId,
        sortField: _sortBy,
        order: _isAscending ? 'asc' : 'desc',
      );
      if (!mounted) return;
      setState(() {
        _detail = MangaDetail(
          summary: detail.summary,
          authors: detail.authors,
          artists: detail.artists,
          description: detail.description,
          genres: detail.genres,
          demographics: detail.demographics,
          tags: detail.tags,
          altNames: detail.altNames,
          groups: detail.groups,
          chapters: chapters,
          ratedScore: detail.ratedScore,
          followsTotal: detail.followsTotal,
          anilistUrl: detail.anilistUrl,
          malUrl: detail.malUrl,
        );
        _isLoadingChapters = false;
      });
    } catch (_) {
      if (mounted) setState(() => _isLoadingChapters = false);
    }
  }

  void _openChapter(
    List<MangaChapter> orderedAscending,
    int indexInAsc, {
    int initialPageIndex = 0,
  }) {
    final summary = _detail?.summary ?? widget.summary;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => MangaReaderScreen(
          mangaTitle: summary.title,
          source: summary.source,
          chapters: orderedAscending,
          initialIndex: indexInAsc,
          initialPageIndex: initialPageIndex,
          seriesSummary: summary,
          comixService: _comix,
          mangaDexService: _md,
          mangaKatanaService: _mk,
          mangaBallService: _mb,
          mgekoService: _mgeko,
          xcomicService: _xcomic,
          nsfwService: _nsfw,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bookmarks = Provider.of<BookmarkProvider>(context);
    HistoryProvider? historyProv;
    try {
      historyProv = Provider.of<HistoryProvider>(context);
    } catch (_) {}
    final detail = _detail;
    final summary = detail?.summary ?? widget.summary;
    final isFollowed = bookmarks.isMangaBookmarked(summary.id, source: summary.source);
    final lastRead = historyProv?.getLastReadForSeries(
      summary.source,
      summary.id,
      fallbackTitle: summary.title,
    );

    final List<MangaChapter> chapters;
    if (_chapterSourceFilter == 'all') {
      var merged = List<MangaChapter>.from(_chaptersBySource[summary.source] ?? const []);
      for (final entry in _chaptersBySource.entries) {
        if (entry.key == summary.source || entry.value.isEmpty) continue;
        merged = MangaChapterMerger.mergeChapters(merged, entry.value);
      }
      chapters = merged.isNotEmpty
          ? merged
          : List<MangaChapter>.from(detail?.chapters ?? const []);
    } else {
      chapters = List<MangaChapter>.from(
        _chaptersBySource[_chapterSourceFilter] ?? const [],
      );
    }
    final chaptersAsc = List<MangaChapter>.from(chapters)
      ..sort((a, b) => a.chapterNumber.compareTo(b.chapterNumber));

    final displayed = List<MangaChapter>.from(chapters);
    displayed.sort((a, b) {
      if (_sortBy == 'volume') {
        final av = a.volume ?? 0;
        final bv = b.volume ?? 0;
        if (av != bv) return _isAscending ? av.compareTo(bv) : bv.compareTo(av);
      }
      return _isAscending
          ? a.chapterNumber.compareTo(b.chapterNumber)
          : b.chapterNumber.compareTo(a.chapterNumber);
    });

    final q = _chapterQuery.trim().toLowerCase();
    final filtered = q.isEmpty
        ? displayed
        : displayed
            .where((c) =>
                c.title.toLowerCase().contains(q) ||
                c.chapterNumber.toString().contains(q) ||
                (c.groupName?.toLowerCase().contains(q) ?? false))
            .toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(
          summary.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Chip(
              label: Text(
                summary.source == 'novel' || summary.type == 'novel'
                    ? 'Light Novel'
                    : switch (summary.source) {
                        'comix' => 'Comix.to',
                        'mangadex' => 'MangaDex',
                        'mangaball' => 'MangaBall',
                        'xcomic' => 'XComic',
                        'mgeko' => 'MGeko',
                        'anisearch' => 'AniSearch',
                        'ehentai' => 'E-Hentai',
                        'nhentai' => 'nHentai',
                        'hitomi' => 'Hitomi',
                        _ => 'MangaKatana',
                      },
                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
              ),
              visualDensity: VisualDensity.compact,
            ),
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator(color: AppColors.lemonGreen))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: SizedBox(
                        width: 122,
                        height: 178,
                        child: MangaNetworkImage(
                          imageUrl: summary.coverImage,
                          fit: BoxFit.cover,
                          cacheWidth: 400,
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            summary.title,
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                          ),
                          if (detail != null && detail.authors.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Text(
                              'Story: ${detail.authors}',
                              style: TextStyle(
                                fontSize: 12,
                                color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
                              ),
                            ),
                          ],
                          if (detail != null && detail.artists.isNotEmpty)
                            Text(
                              'Art: ${detail.artists.join(', ')}',
                              style: TextStyle(
                                fontSize: 12,
                                color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
                              ),
                            ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              if (summary.status.isNotEmpty)
                                _badge(summary.status, AppColors.lemonGreen),
                              if (summary.type.isNotEmpty)
                                _badge(summary.displayType, Colors.white70),
                              ListenableBuilder(
                                listenable: MalScoreService.instance,
                                builder: (_, _) {
                                  String ratingSource = 'all';
                                  try {
                                    ratingSource = Provider.of<SettingsProvider>(context).ratingSource;
                                  } catch (_) {}
                                  if (ratingSource == 'kitsu' &&
                                      MalScoreService.instance.getCachedKitsuScore('manga', summary.title) == null) {
                                    MalScoreService.instance.fetchKitsuScore(kind: 'manga', title: summary.title);
                                  }
                                  final mal = summary.malScore ??
                                      MalScoreService.instance.getCachedMangaScore(summary.malId);
                                  final kt = MalScoreService.instance.getCachedKitsuScore('manga', summary.title);
                                  final alAvailable = summary.rating != null && summary.rating! > 0;

                                  return Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      if ((ratingSource == 'all' || ratingSource == 'anilist') && alAvailable)
                                        _badge(
                                          '${summary.source == 'comix' ? 'Comix' : 'AL'} ★ ${summary.rating!.toStringAsFixed(1)}',
                                          Colors.amber,
                                        ),
                                      if ((ratingSource == 'all' || ratingSource == 'mal') &&
                                          mal != null &&
                                          mal > 0)
                                        _badge('MAL ★ ${mal.toStringAsFixed(2)}', AppColors.lemonGreen),
                                      if (ratingSource == 'kitsu')
                                        _badge(
                                          kt != null && kt > 0 ? 'Kitsu ★ ${kt.toStringAsFixed(1)}' : 'Kitsu N/A',
                                          Colors.orangeAccent,
                                        ),
                                    ],
                                  );
                                },
                              ),
                                if (detail?.followsTotal != null && detail!.followsTotal! > 0)
                                  _badge('${detail.followsTotal} follows', Colors.lightBlueAccent),
                                ..._extractAuthorList(detail, summary).map(
                                  (authorName) {
                                    final originSource =
                                        detail?.summary.source ?? summary.source;
                                    String? matchedAuthorUrl = detail?.authorUrls[
                                        MangaDeduplicator.normalizeAuthor(authorName)];
                                    if (matchedAuthorUrl == null &&
                                        detail != null &&
                                        detail.authorUrls.isNotEmpty) {
                                      for (final entry in detail.authorUrls.entries) {
                                        if (MangaDeduplicator.authorMatchesQuery(
                                            authorName, [entry.key])) {
                                          matchedAuthorUrl = entry.value;
                                          break;
                                        }
                                      }
                                    }
                                    return InkWell(
                                      onTap: () {
                                        Navigator.push(
                                          context,
                                          MaterialPageRoute(
                                            builder: (_) => AuthorWorksScreen(
                                              authorName: authorName,
                                              originSource: originSource,
                                              authorUrl: matchedAuthorUrl,
                                              aniListService: _aniList,
                                              mangaDexService: _md,
                                              mangaBallService: _mb,
                                              mangaKatanaService: _mk,
                                              xcomicService: _xcomic,
                                            ),
                                          ),
                                        );
                                      },
                                    borderRadius: BorderRadius.circular(6),
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxWidth: MediaQuery.sizeOf(context).width < 600 ? 185 : 220,
                                      ),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                        decoration: BoxDecoration(
                                          color: AppColors.lemonGreen.withValues(alpha: 0.14),
                                          borderRadius: BorderRadius.circular(6),
                                          border: Border.all(
                                            color: AppColors.lemonGreen.withValues(alpha: 0.55),
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            const Icon(Icons.person_search_rounded, size: 12, color: AppColors.lemonGreen),
                                            const SizedBox(width: 4),
                                            Flexible(
                                              child: Text(
                                                authorName,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                  color: AppColors.lemonGreen,
                                                  fontWeight: FontWeight.bold,
                                                  decoration: TextDecoration.underline,
                                                  decorationColor: AppColors.lemonGreen,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  );
                                  },
                                ),
                              ],
                            ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              ElevatedButton.icon(
                                onPressed: () => bookmarks.toggleMangaBookmark(summary),
                                icon: Icon(
                                  isFollowed ? Icons.bookmark : Icons.bookmark_add_outlined,
                                  color: Colors.black,
                                  size: 16,
                                ),
                                label: Text(
                                  isFollowed ? 'Following' : 'Follow',
                                  style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
                                ),
                                style: ElevatedButton.styleFrom(backgroundColor: AppColors.lemonGreen),
                              ),
                              if (lastRead != null && chaptersAsc.isNotEmpty) ...[
                                OutlinedButton.icon(
                                  onPressed: () {
                                    var idx = chaptersAsc.indexWhere((c) =>
                                        (lastRead.chapterId.isNotEmpty &&
                                            (c.id == lastRead.chapterId || c.url == lastRead.chapterId)) ||
                                        (lastRead.chapterNumber > 0 &&
                                            c.chapterNumber == lastRead.chapterNumber));
                                    if (idx < 0) {
                                      idx = lastRead.chapterIndex.clamp(0, chaptersAsc.length - 1);
                                    }
                                    _openChapter(
                                      chaptersAsc,
                                      idx,
                                      initialPageIndex: lastRead.pageIndex,
                                    );
                                  },
                                  icon: const Icon(Icons.play_arrow_rounded, color: AppColors.lemonGreen, size: 17),
                                  label: Text(
                                    'Continue (${lastRead.progressLabel})',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                              if (lastRead != null &&
                                  chaptersAsc.isEmpty &&
                                  (_novelDetail?.volumes.isNotEmpty ?? false)) ...[
                                OutlinedButton.icon(
                                  onPressed: () {
                                    final vols = _novelDetail!.volumes;
                                    final vIdx = lastRead.volumeIndex.clamp(0, vols.length - 1);
                                    Navigator.push(
                                      context,
                                      MaterialPageRoute(
                                        builder: (_) => NovelReaderScreen(
                                          seriesTitle: summary.title,
                                          volumes: vols,
                                          initialVolumeIndex: vIdx,
                                          initialChapterIndex: lastRead.chapterIndex,
                                          seriesSummary: summary,
                                          novelService: _novels,
                                        ),
                                      ),
                                    );
                                  },
                                  icon: const Icon(Icons.play_arrow_rounded, color: AppColors.lemonGreen, size: 17),
                                  label: Text(
                                    'Continue (${lastRead.progressLabel})',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                              if (chaptersAsc.isNotEmpty) ...[
                                OutlinedButton.icon(
                                  onPressed: () => _openChapter(chaptersAsc, 0),
                                  icon: const Icon(Icons.menu_book_rounded, color: AppColors.lemonGreen, size: 16),
                                  label: const Text('Read Ch. 1'),
                                ),
                                OutlinedButton.icon(
                                  onPressed: () => _openChapter(chaptersAsc, chaptersAsc.length - 1),
                                  icon: const Icon(Icons.bolt_rounded, color: AppColors.lemonGreen, size: 16),
                                  label: const Text('Latest'),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (detail != null && (detail.genres.isNotEmpty || detail.demographics.isNotEmpty)) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      ...detail.demographics.map((d) => Chip(
                            label: Text(d, style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold)),
                            backgroundColor: AppColors.lemonGreen.withValues(alpha: 0.16),
                            padding: EdgeInsets.zero,
                            visualDensity: VisualDensity.compact,
                          )),
                      ...detail.genres.map((g) => Chip(
                            label: Text(g, style: const TextStyle(fontSize: 10.5)),
                            padding: EdgeInsets.zero,
                            visualDensity: VisualDensity.compact,
                          )),
                    ],
                  ),
                ],
                if (detail != null && detail.altNames.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Alt titles: ${detail.altNames.take(4).join(' • ')}',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
                    ),
                  ),
                ],
                if (detail != null && detail.description.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  InkWell(
                    onTap: () => setState(() => _synopsisExpanded = !_synopsisExpanded),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          detail.description,
                          maxLines: _synopsisExpanded ? 50 : 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.45,
                            color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _synopsisExpanded ? 'Show less' : 'Read more',
                          style: const TextStyle(
                            color: AppColors.lemonGreen,
                            fontSize: 11.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 16),

                // Volume-Grouped Light Novel Section vs Manga Chapter Section
                if (_novelDetail != null) ..._buildNovelVolumesSection(context, _novelDetail!, isDark) else ...[
                  // Comix-style Translation Group & Chapter/Volume Sort Toolbar
                  Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'Chapters (${chapters.length})',
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    if (!const ['ehentai', 'nhentai', 'hitomi'].contains(summary.source))
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          color: isDark ? AppColors.darkCard : AppColors.lightCard,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                          ),
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            value: _chapterSourceFilter,
                            isDense: true,
                            style: TextStyle(
                              fontSize: 12,
                              color: isDark ? Colors.white : Colors.black,
                            ),
                            items: _chapterSourceOptions.map((opt) {
                              String label = opt.label;
                              if (opt.id != 'all' && _checkedSources.contains(opt.id)) {
                                final cnt = _chaptersBySource[opt.id]?.length ?? 0;
                                label = '${opt.label} ($cnt)';
                              }
                              return DropdownMenuItem<String>(
                                value: opt.id,
                                child: Text(label),
                              );
                            }).toList(),
                            onChanged: (val) {
                              if (val != null) _switchChapterSource(val);
                            },
                          ),
                        ),
                      ),
                    if (summary.source == 'comix' && detail != null && detail.groups.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          color: isDark ? AppColors.darkCard : AppColors.lightCard,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                          ),
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<int>(
                            value: detail.groups.any((g) => g.id == _selectedGroupId)
                                ? _selectedGroupId
                                : -1,
                            isDense: true,
                            style: TextStyle(
                              fontSize: 12,
                              color: isDark ? Colors.white : Colors.black,
                            ),
                            items: [
                              const DropdownMenuItem(
                                value: -1,
                                child: Text('All groups', maxLines: 1, overflow: TextOverflow.ellipsis),
                              ),
                              ...detail.groups.map(
                                (g) => DropdownMenuItem(
                                  value: g.id,
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(maxWidth: 220),
                                    child: Text(
                                      g.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                            onChanged: (val) {
                              if (val == null || val == _selectedGroupId) return;
                              setState(() => _selectedGroupId = val);
                              _reloadComixChapters();
                            },
                          ),
                        ),
                      ),
                    if (summary.source == 'comix')
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          color: isDark ? AppColors.darkCard : AppColors.lightCard,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                          ),
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            value: _sortBy,
                            isDense: true,
                            style: TextStyle(
                              fontSize: 12,
                              color: isDark ? Colors.white : Colors.black,
                            ),
                            items: const [
                              DropdownMenuItem(value: 'number', child: Text('Sort: Chapter')),
                              DropdownMenuItem(value: 'volume', child: Text('Sort: Volume')),
                            ],
                            onChanged: (val) {
                              if (val == null || val == _sortBy) return;
                              setState(() => _sortBy = val);
                              _reloadComixChapters();
                            },
                          ),
                        ),
                      ),
                    SizedBox(
                      width: 135,
                      height: 36,
                      child: TextField(
                        controller: _searchController,
                        style: const TextStyle(fontSize: 12),
                        decoration: InputDecoration(
                          hintText: 'Filter Ch #',
                          prefixIcon: const Icon(Icons.search, size: 16),
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(vertical: 8),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                        ),
                        onChanged: (v) => setState(() => _chapterQuery = v),
                      ),
                    ),
                    IconButton(
                      icon: Icon(
                        _isAscending ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
                        color: AppColors.lemonGreen,
                      ),
                      tooltip: _isAscending ? 'Ascending' : 'Descending',
                      onPressed: () {
                        setState(() => _isAscending = !_isAscending);
                        if (summary.source == 'comix') {
                          _reloadComixChapters();
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (_isLoadingChapters)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator(color: AppColors.lemonGreen)),
                  )
                else if (filtered.isEmpty)
                  Builder(
                    builder: (context) {
                      bool isDohEnabled = DohHttpClient.useDnsOverHttps;
                      try {
                        isDohEnabled = Provider.of<SettingsProvider>(context).useDnsOverHttps;
                      } catch (_) {}
                      final activeSrc = _chapterSourceFilter == 'all'
                          ? summary.source
                          : _chapterSourceFilter;
                      final displayChapterErr = _chapterError == null
                          ? null
                          : (_chapterErrorIsConnection
                              ? NetworkErrorHelper.friendlyConnectionMessage(
                                  sourceName: NetworkErrorHelper.sourceDisplayName(activeSrc),
                                  isDohEnabled: isDohEnabled,
                                )
                              : _chapterError!);
                      final showEnableDns = _chapterErrorIsConnection && !isDohEnabled;
                      return Padding(
                        padding: const EdgeInsets.all(24),
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (displayChapterErr != null && _chapterQuery.trim().isEmpty) ...[
                                Icon(
                                  showEnableDns ? Icons.dns_outlined : Icons.error_outline,
                                  color: showEnableDns ? AppColors.lemonGreen : Colors.redAccent,
                                  size: 30,
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  displayChapterErr,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(fontSize: 12.5),
                                ),
                                const SizedBox(height: 12),
                                Wrap(
                                  spacing: 10,
                                  runSpacing: 8,
                                  alignment: WrapAlignment.center,
                                  children: [
                                    if (showEnableDns)
                                      ElevatedButton.icon(
                                        onPressed: () => _retryChapters(enableDns: true),
                                        icon: const Icon(Icons.security_rounded, color: Colors.black, size: 17),
                                        label: const Text(
                                          'Enable DNS & Retry',
                                          style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
                                        ),
                                        style: ElevatedButton.styleFrom(backgroundColor: AppColors.lemonGreen),
                                      ),
                                    if (showEnableDns)
                                      OutlinedButton.icon(
                                        onPressed: () => _retryChapters(),
                                        icon: const Icon(Icons.refresh, size: 17),
                                        label: const Text('Retry'),
                                      )
                                    else
                                      ElevatedButton.icon(
                                        onPressed: () => _retryChapters(),
                                        icon: const Icon(Icons.refresh, color: Colors.black, size: 17),
                                        label: const Text('Retry', style: TextStyle(color: Colors.black)),
                                        style: ElevatedButton.styleFrom(backgroundColor: AppColors.lemonGreen),
                                      ),
                                  ],
                                ),
                              ] else ...[
                                const Text(
                                  'No chapters found.',
                                  style: TextStyle(color: Colors.grey, fontWeight: FontWeight.w600),
                                ),
                                if (_chapterQuery.trim().isEmpty) ...[
                                  const SizedBox(height: 8),
                                  const Text(
                                    'This entry has 0 readable chapters on the selected source. Try switching the source dropdown above (e.g. All Sources, MangaDex, or MangaKatana).',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(fontSize: 12, color: Colors.grey),
                                  ),
                                ],
                              ],
                            ],
                          ),
                        ),
                      );
                    },
                  )
                else
                  ...filtered.map((ch) {
                    final ascIdx = chaptersAsc.indexWhere((c) => c.url == ch.url);
                    final isLastRead = lastRead != null &&
                        ((lastRead.chapterId.isNotEmpty &&
                                (ch.id == lastRead.chapterId || ch.url == lastRead.chapterId)) ||
                            (lastRead.chapterNumber > 0 &&
                                ch.chapterNumber == lastRead.chapterNumber));
                    final metaParts = <String>[
                      if (isLastRead) 'LAST READ',
                      if (ch.volume != null) 'Vol. ${ch.volume}',
                      if (ch.groupName != null && ch.groupName!.isNotEmpty) ch.groupName!,
                      if (ch.uploadDate != null && ch.uploadDate!.isNotEmpty) ch.uploadDate!,
                    ];
                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      shape: isLastRead
                          ? RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                              side: const BorderSide(color: AppColors.lemonGreen, width: 1.2),
                            )
                          : null,
                      child: ListTile(
                        title: Text(
                          ch.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: isLastRead ? AppColors.lemonGreen : null,
                          ),
                        ),
                        subtitle: metaParts.isNotEmpty
                            ? Text(
                                metaParts.join(' • '),
                                style: TextStyle(
                                  fontSize: 11,
                                  color: isLastRead ? AppColors.lemonGreen : Colors.grey,
                                ),
                              )
                            : null,
                        trailing: const Icon(Icons.chevron_right, color: AppColors.lemonGreen),
                        onTap: () => _openChapter(
                          chaptersAsc,
                          ascIdx >= 0 ? ascIdx : 0,
                          initialPageIndex: isLastRead ? lastRead.pageIndex : 0,
                        ),
                      ),
                    );
                  }),
                ],
              ],
            ),
    );
  }

  List<Widget> _buildNovelVolumesSection(
    BuildContext context,
    NovelSeriesDetail nd,
    bool isDark,
  ) {
    final allVols = nd.volumes;
    final filteredVols = allVols.where((v) {
      if (_novelSourceFilter != 'all' && v.sourceName != _novelSourceFilter) return false;
      final q = _chapterQuery.trim().toLowerCase();
      if (q.isEmpty) return true;
      return v.title.toLowerCase().contains(q) ||
          v.chapters.any((c) => c.title.toLowerCase().contains(q));
    }).toList();

    if (_isAscending) {
      filteredVols.sort(
        (a, b) => UnifiedNovelService.compareVolumes(a, b, ascending: true),
      );
    }

    final availableSources = <String>{'all', ...allVols.map((v) => v.sourceName)};
    DownloadProvider? downloadProv;
    try {
      downloadProv = Provider.of<DownloadProvider>(context);
    } catch (_) {
      downloadProv = null;
    }

    final offlineEpubPaths = <String, String>{};
    if (downloadProv != null) {
      for (final d in downloadProv.epubDownloads) {
        offlineEpubPaths[d.volumeId] = d.localPath;
      }
    }

    return [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            'Volumes (${filteredVols.length})',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          if (availableSources.length > 2)
            ...availableSources.map((src) {
              final label = switch (src) {
                'animeanyway' => 'AnimeAnyway',
                'bunkobon' => 'Bunkobon',
                'cyrisia' => 'Cyrisia',
                'sway' => 'Sway',
                'archive_org' => 'Archive.org',
                _ => 'All Sources',
              };
              final sel = _novelSourceFilter == src;
              return ChoiceChip(
                label: Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: sel ? Colors.black : null)),
                selected: sel,
                selectedColor: AppColors.lemonGreen,
                onSelected: (_) => setState(() => _novelSourceFilter = src),
              );
            }),
          SizedBox(
            width: 145,
            height: 36,
            child: TextField(
              controller: _searchController,
              style: const TextStyle(fontSize: 12),
              decoration: InputDecoration(
                hintText: 'Filter volume...',
                prefixIcon: const Icon(Icons.search, size: 16),
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 8),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              ),
              onChanged: (v) => setState(() => _chapterQuery = v),
            ),
          ),
          IconButton(
            icon: Icon(
              _isAscending ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
              color: AppColors.lemonGreen,
            ),
            tooltip: _isAscending ? 'Vol. Ascending' : 'Newest / Latest First',
            onPressed: () => setState(() => _isAscending = !_isAscending),
          ),
        ],
      ),
      const SizedBox(height: 10),
      if (filteredVols.isEmpty)
        const Padding(
          padding: EdgeInsets.all(24),
          child: Center(
            child: Text('No volumes available for this filter.', style: TextStyle(color: Colors.grey)),
          ),
        )
      else
        ...List.generate(filteredVols.length, (i) {
          final vol = filteredVols[i];
          if (vol.hasExternalFallback) {
            final hostTag = vol.downloadHostLabel ?? 'External Link';
            return Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: ListTile(
                leading: vol.coverImage != null && vol.coverImage!.isNotEmpty
                    ? ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: SizedBox(
                          width: 42,
                          height: 58,
                          child: MangaNetworkImage(
                            imageUrl: vol.coverImage!,
                            fit: BoxFit.cover,
                            cacheWidth: 200,
                          ),
                        ),
                      )
                    : const Icon(Icons.open_in_browser_rounded, color: AppColors.lemonGreen),
                title: Text(
                  vol.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold),
                ),
                subtitle: Text(
                  '${vol.sourceBadge} • External ($hostTag)',
                  style: const TextStyle(fontSize: 11.5, color: Colors.amberAccent),
                ),
                trailing: const Icon(Icons.open_in_new_rounded, color: AppColors.lemonGreen),
                onTap: () async {
                  final rawUrl = vol.externalUrl ?? '';
                  final uri = Uri.tryParse(rawUrl);
                  bool launched = false;
                  if (uri != null) {
                    try {
                      launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
                    } catch (_) {
                      launched = false;
                    }
                  }
                  if (!launched && context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Could not open external $hostTag link.')),
                    );
                  }
                },
              ),
            );
          }

          if (vol.isEpubBacked || vol.chapters.isEmpty) {
            final downloaded = downloadProv?.getDownloadedEpub(vol.id);
            final isDownloading = downloadProv?.isDownloadingEpub(vol.id) ?? false;
            final progress = downloadProv?.epubProgressFor(vol.id);

            return Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: ListTile(
                leading: vol.coverImage != null && vol.coverImage!.isNotEmpty
                    ? ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: SizedBox(
                          width: 42,
                          height: 58,
                          child: MangaNetworkImage(
                            imageUrl: vol.coverImage!,
                            fit: BoxFit.cover,
                            cacheWidth: 200,
                          ),
                        ),
                      )
                    : const Icon(Icons.menu_book_rounded, color: AppColors.lemonGreen),
                title: Text(
                  vol.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold),
                ),
                subtitle: Text(
                  downloaded != null
                      ? '${vol.sourceBadge} • Offline (${downloaded.formattedSize})'
                      : '${vol.sourceBadge}${vol.releaseDate != null ? " • ${vol.releaseDate}" : ""}',
                  style: const TextStyle(fontSize: 11.5, color: AppColors.lemonGreen),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (vol.torrentUrl != null && vol.torrentUrl!.isNotEmpty)
                      IconButton(
                        tooltip: 'Open public .torrent / magnet hand-off',
                        icon: const Icon(Icons.link_rounded, size: 19, color: Colors.amberAccent),
                        onPressed: () {
                          confirmAndLaunchTorrentHandoff(
                            context,
                            title: vol.title,
                            uri: vol.torrentUrl!,
                          );
                        },
                      ),
                    if (vol.isEpubBacked && downloadProv != null)
                      isDownloading
                          ? IconButton(
                              tooltip: 'Cancel download',
                              icon: SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  value: (progress != null && progress > 0) ? progress : null,
                                  strokeWidth: 2.2,
                                  color: AppColors.lemonGreen,
                                ),
                              ),
                              onPressed: () => downloadProv!.cancelEpubDownload(vol.id),
                            )
                          : (downloaded != null
                              ? IconButton(
                                  key: ValueKey('delete_epub_${vol.id}'),
                                  tooltip: 'Delete offline EPUB',
                                  icon: const Icon(Icons.delete_outline_rounded, size: 20, color: Colors.redAccent),
                                  onPressed: () => downloadProv!.deleteEpubDownload(vol.id),
                                )
                              : IconButton(
                                  key: ValueKey('download_epub_${vol.id}'),
                                  tooltip: 'Download EPUB for offline reading',
                                  icon: const Icon(Icons.download_for_offline_outlined, size: 21, color: AppColors.lemonGreen),
                                  onPressed: () async {
                                    final ok = await downloadProv!.downloadEpub(
                                      series: nd.summary,
                                      volume: vol,
                                    );
                                    if (!context.mounted) return;
                                    final savedItem =
                                        downloadProv.getDownloadedEpub(vol.id);
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          ok
                                              ? 'Saved to ${savedItem?.displayPath ?? vol.title}'
                                              : 'Download failed: ${downloadProv.lastError ?? "Check connection"}',
                                        ),
                                      ),
                                    );
                                  },
                                )),
                    const Icon(Icons.chrome_reader_mode_rounded, color: AppColors.lemonGreen),
                  ],
                ),
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => NovelReaderScreen(
                        seriesTitle: nd.summary.title,
                        volumes: filteredVols,
                        initialVolumeIndex: i,
                        seriesSummary: nd.summary,
                        novelService: _novels,
                        offlineEpubPaths: offlineEpubPaths,
                      ),
                    ),
                  );
                },
              ),
            );
          }

          // Collapsible Volume card containing its exact chapter list (e.g. AnimeAnyway Y3V5 / Cyrisia WebNovel volumes)
          return Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: ExpansionTile(
              initiallyExpanded: i == 0,
              leading: vol.coverImage != null && vol.coverImage!.isNotEmpty
                  ? ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: SizedBox(
                        width: 42,
                        height: 58,
                        child: MangaNetworkImage(
                          imageUrl: vol.coverImage!,
                          fit: BoxFit.cover,
                          cacheWidth: 200,
                        ),
                      ),
                    )
                  : const Icon(Icons.collections_bookmark_rounded, color: AppColors.lemonGreen),
              title: Text(
                vol.title,
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
              ),
              subtitle: Text(
                '${vol.sourceBadge} • ${vol.chapters.length} Chapters',
                style: const TextStyle(fontSize: 11.5, color: AppColors.lemonGreen),
              ),
              children: List.generate(vol.chapters.length, (ci) {
                final ch = vol.chapters[ci];
                return ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 0),
                  title: Text(
                    ch.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                  ),
                  trailing: const Icon(Icons.chevron_right, size: 18, color: AppColors.lemonGreen),
                  onTap: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => NovelReaderScreen(
                          seriesTitle: nd.summary.title,
                          volumes: filteredVols,
                          initialVolumeIndex: i,
                          initialChapterIndex: ci,
                          seriesSummary: nd.summary,
                          novelService: _novels,
                        ),
                      ),
                    );
                  },
                );
              }),
            ),
          );
        }),
    ];
  }

  List<String> _extractAuthorList(MangaDetail? detail, MangaSummary summary) {
    final out = <String>[];
    final seen = <String>{};
    void addRaw(String raw) {
      for (final part in raw.split(RegExp(r'[,;/|]'))) {
        final clean = part.trim();
        if (clean.isEmpty ||
            clean.toLowerCase() == 'unknown' ||
            clean.toLowerCase() == 'n/a') {
          continue;
        }
        if (seen.add(clean.toLowerCase())) {
          out.add(clean);
        }
      }
    }

    if (detail != null && detail.authors.trim().isNotEmpty) {
      addRaw(detail.authors);
    }
    for (final a in summary.authors) {
      addRaw(a);
    }
    return out;
  }

  Widget _badge(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.bold,
          color: color,
        ),
      ),
    );
  }
}
