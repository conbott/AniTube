import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show ImageFilter;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/manga.dart';
import '../../core/services/comix_scraper.dart';
import '../../core/services/mangaball_service.dart';
import '../../core/services/mangadex_service.dart';
import '../../core/services/mgeko_service.dart';
import '../../core/services/platform_window_service.dart';
import '../../core/services/xcomic_service.dart';
import '../../core/services/mangakatana_service.dart';
import '../../core/services/nsfw_sources_service.dart';
import '../../providers/history_provider.dart';
import '../widgets/manga_chapters_modal.dart';
import '../widgets/manga_network_image.dart';

enum MangaReaderFitMode { fitWidth, fullWidth, paged }

class MangaReaderScreen extends StatefulWidget {
  final String mangaTitle;
  final String source; // 'mangadex', 'comix', 'mangakatana', 'mangaball', 'ehentai'
  final List<MangaChapter> chapters; // sorted ascending
  final int initialIndex;
  final int initialPageIndex;
  final MangaSummary? seriesSummary;
  final ComixService? comixService;
  final MangaDexService? mangaDexService;
  final MangaKatanaService? mangaKatanaService;
  final MangaBallService? mangaBallService;
  final MGekoService? mgekoService;
  final XComicService? xcomicService;
  final NsfwSourcesService? nsfwService;

  const MangaReaderScreen({
    super.key,
    required this.mangaTitle,
    this.source = 'mangakatana',
    required this.chapters,
    required this.initialIndex,
    this.initialPageIndex = 0,
    this.seriesSummary,
    this.comixService,
    this.mangaDexService,
    this.mangaKatanaService,
    this.mangaBallService,
    this.mgekoService,
    this.xcomicService,
    this.nsfwService,
  });

  @override
  State<MangaReaderScreen> createState() => _MangaReaderScreenState();
}

class _MangaReaderScreenState extends State<MangaReaderScreen> {
  static const Duration _hudAutoHideDuration = Duration(milliseconds: 3500);

  late final ComixService _comix;
  late final MangaDexService _md;
  late final MangaKatanaService _mk;
  late final MangaBallService _mb;
  late final MGekoService _mgeko;
  late final XComicService _xcomic;
  late final NsfwSourcesService _nsfw;
  final ScrollController _scrollController = ScrollController();
  final PageController _pageController = PageController();
  final FocusNode _focusNode = FocusNode();

  late int _currentIndex;
  late int _pendingInitialPage;
  int _lastPageIndex = 0;
  int _lastRecordedPage = -1;
  HistoryProvider? _historyProv;
  List<MangaPageItem> _pages = [];
  List<String> _altHosts = const [];
  bool _isLoading = true;
  bool _showTopBar = true;
  bool _showOverlay = false;
  bool _lockToCurrentSource = false;
  bool _isFullscreen = false;
  MangaReaderFitMode _fitMode = MangaReaderFitMode.fitWidth;
  Timer? _hudTimer;
  double _scrollHideDelta = 0.0;
  static const double _scrollHideThreshold = 12.0;

  bool get _isDesktop {
    if (kIsWeb) return false;
    return Platform.isWindows || Platform.isLinux || Platform.isMacOS;
  }

  @override
  void initState() {
    super.initState();
    _comix = widget.comixService ?? ComixService();
    _md = widget.mangaDexService ?? MangaDexService();
    _mk = widget.mangaKatanaService ?? MangaKatanaService();
    _mb = widget.mangaBallService ?? MangaBallService();
    _mgeko = widget.mgekoService ?? MGekoService();
    _xcomic = widget.xcomicService ?? XComicService();
    _nsfw = widget.nsfwService ?? NsfwSourcesService();
    _currentIndex = widget.initialIndex.clamp(0, (widget.chapters.length - 1).clamp(0, 99999));
    _pendingInitialPage = widget.initialPageIndex;
    _scrollController.addListener(_onScrollProgress);
    _loadPages();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    try {
      _historyProv = Provider.of<HistoryProvider>(context, listen: false);
    } catch (_) {}
  }

  @override
  void dispose() {
    _hudTimer?.cancel();
    if (_isFullscreen) {
      PlatformWindowService.setFullscreen(false);
    }
    _recordReadProgress(_lastPageIndex);
    _scrollController.dispose();
    _pageController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _showHud({bool autoHide = true}) {
    _hudTimer?.cancel();
    if (!mounted) return;
    setState(() => _showOverlay = true);
    if (autoHide) {
      _hudTimer = Timer(_hudAutoHideDuration, () {
        if (mounted && _showOverlay) {
          setState(() => _showOverlay = false);
        }
      });
    }
  }

  void _hideHud() {
    _hudTimer?.cancel();
    if (!mounted || !_showOverlay) return;
    setState(() => _showOverlay = false);
  }

  void _toggleHud() {
    _focusNode.requestFocus();
    if (_showOverlay) {
      _hideHud();
    } else {
      _showHud();
    }
  }

  void _toggleTopBar() {
    _focusNode.requestFocus();
    if (!mounted) return;
    _scrollHideDelta = 0.0;
    setState(() => _showTopBar = !_showTopBar);
  }

  void _showTopBarOverlay() {
    if (!mounted || _showTopBar) return;
    _scrollHideDelta = 0.0;
    setState(() => _showTopBar = true);
  }

  void _hideBarsOnScrollDelta(double delta) {
    if (delta == 0.0 || (!_showTopBar && !_showOverlay)) return;
    _scrollHideDelta += delta.abs();
    if (_scrollHideDelta <= _scrollHideThreshold) return;
    _scrollHideDelta = 0.0;
    _hudTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _showTopBar = false;
      _showOverlay = false;
    });
  }

  void _resetHudAutoHide() {
    if (_showOverlay) {
      _showHud();
    }
  }

  void _recordReadProgress(int pageIdx) {
    final hist = _historyProv;
    if (hist == null || widget.chapters.isEmpty) return;
    final chapter = widget.chapters[_currentIndex];
    final summary = widget.seriesSummary;
    final clampedPage = _pages.isNotEmpty
        ? pageIdx.clamp(0, _pages.length - 1)
        : (pageIdx > 0 ? pageIdx : 0);
    _lastRecordedPage = clampedPage;
    hist.updateReadProgress(
      seriesId: summary?.id ?? widget.mangaTitle.toLowerCase(),
      source: summary?.source ?? widget.source,
      type: summary?.type ?? 'manga',
      title: summary?.title ?? widget.mangaTitle,
      coverImage: summary?.coverImage ?? '',
      seriesUrl: summary?.url ?? '',
      chapterId: chapter.id.isNotEmpty ? chapter.id : chapter.url,
      chapterTitle: chapter.title,
      chapterNumber: chapter.chapterNumber,
      chapterIndex: _currentIndex,
      pageIndex: clampedPage,
      totalPages: _pages.length,
    );
  }

  void _onScrollProgress() {
    if (_pages.isEmpty || !_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.maxScrollExtent <= 0) return;
    final approxIndex = ((pos.pixels / pos.maxScrollExtent) * (_pages.length - 1))
        .round()
        .clamp(0, _pages.length - 1);
    _lastPageIndex = approxIndex;
    if (approxIndex != _lastRecordedPage) {
      _recordReadProgress(approxIndex);
    }
    final start = approxIndex.clamp(0, _pages.length);
    final end = (approxIndex + 4).clamp(0, _pages.length);
    if (end > start) {
      MangaImageLoader.prefetchUrls(
        _pages.sublist(start, end).map((e) => e.url).toList(),
        altHosts: _altHosts,
      );
    }
  }

  Future<void> _loadPages() async {
    if (widget.chapters.isEmpty) {
      setState(() => _isLoading = false);
      return;
    }
    setState(() {
      _isLoading = true;
      _pages = [];
      _altHosts = const [];
    });

    final chapter = widget.chapters[_currentIndex];
    List<MangaPageItem> pages = [];
    List<String> alts = const [];

    if (chapter.url.startsWith('ehpages::') || widget.source == 'ehentai') {
      final urls = await _nsfw.resolveEHentaiPages(chapter.url, includeNsfw: true);
      pages = urls.map((u) => MangaPageItem(url: u)).toList();
    } else if (chapter.url.startsWith('nhpages::') || widget.source == 'nhentai') {
      final urls = await _nsfw.resolveNHentaiPages(chapter.url, includeNsfw: true);
      pages = urls.map((u) => MangaPageItem(url: u)).toList();
    } else if (chapter.url.startsWith('htpages::') || widget.source == 'hitomi') {
      final urls = await _nsfw.resolveHitomiPages(chapter.url, includeNsfw: true);
      pages = urls.map((u) => MangaPageItem(url: u)).toList();
    } else if (chapter.url.contains('mangadex.org')) {
      pages = await _md.getChapterPages(chapter.id.isNotEmpty ? chapter.id : chapter.url);
    } else if (chapter.url.contains('mgeko.cc')) {
      pages = await _mgeko.getChapterPages(chapter.url);
    } else if (chapter.url.contains('xcomic.me')) {
      pages = await _xcomic.getChapterPages(chapter.url);
    } else if (chapter.url.contains('mangaball.net') || chapter.url.contains('mangaball.com')) {
      pages = await _mb.getChapterPages(chapter.url);
    } else if (chapter.url.contains('mangakatana.com')) {
      final urls = await _mk.getChapterPages(chapter.url);
      pages = urls.map((u) => MangaPageItem(url: u)).toList();
    } else if (chapter.url.contains('comix.to') || widget.source == 'comix') {
      final res = await _comix.getChapterPages(chapter);
      pages = res.pages;
      alts = res.altHosts;
      for (final p in pages) {
        MangaImageLoader.setCachedAspectRatio(p.url, p.aspectRatio);
      }
    } else if (widget.source == 'mangadex') {
      pages = await _md.getChapterPages(chapter.id.isNotEmpty ? chapter.id : chapter.url);
    } else if (widget.source == 'mgeko') {
      pages = await _mgeko.getChapterPages(chapter.url);
    } else if (widget.source == 'xcomic') {
      pages = await _xcomic.getChapterPages(chapter.url);
    } else if (widget.source == 'mangaball') {
      pages = await _mb.getChapterPages(chapter.url);
    } else {
      final urls = await _mk.getChapterPages(chapter.url);
      pages = urls.map((u) => MangaPageItem(url: u)).toList();
    }

    if (!mounted) return;
    setState(() {
      _pages = pages;
      _altHosts = alts;
      _isLoading = false;
    });

    // Immediately pre-cache the first 5 pages in the background
    final startPage = _pendingInitialPage.clamp(0, (pages.length - 1).clamp(0, 99999));
    _pendingInitialPage = 0;
    _lastPageIndex = startPage;
    _recordReadProgress(startPage);
    if (pages.isNotEmpty) {
      MangaImageLoader.prefetchUrls(
        pages.take(5).map((e) => e.url).toList(),
        altHosts: alts,
      );
    }
    if (_fitMode == MangaReaderFitMode.paged) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pageController.hasClients) {
          _pageController.jumpToPage(startPage);
        }
      });
    } else if (startPage > 0 && pages.length > 1) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scrollController.hasClients) {
          final maxExt = _scrollController.position.maxScrollExtent;
          if (maxExt > 0) {
            _scrollController.jumpTo(maxExt * (startPage / (pages.length - 1)));
          }
        }
      });
    } else if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
  }

  void _goToChapter(int newIndex) {
    if (newIndex < 0 || newIndex >= widget.chapters.length) return;
    setState(() {
      _currentIndex = newIndex;
      _pendingInitialPage = 0;
      _lastPageIndex = 0;
      _lastRecordedPage = -1;
    });
    _recordReadProgress(0);
    _resetHudAutoHide();
    _loadPages();
  }

  int? _adjacentChapterIndex(int delta) {
    return MangaChapterSourceUtils.findAdjacentChapterIndex(
      chapters: widget.chapters,
      currentIndex: _currentIndex,
      delta: delta,
      lockToCurrentSource: _lockToCurrentSource,
      fallbackSource: widget.seriesSummary?.source ?? widget.source,
    );
  }

  Future<void> _openChaptersModal() async {
    if (widget.chapters.isEmpty) return;
    _hudTimer?.cancel();
    final summary = widget.seriesSummary;
    final selectedIdx = await showMangaChaptersModal(
      context: context,
      chapters: widget.chapters,
      currentIndex: _currentIndex,
      fallbackSource: summary?.source ?? widget.source,
      seriesId: summary?.id ?? widget.mangaTitle.toLowerCase(),
      seriesTitle: summary?.title ?? widget.mangaTitle,
      lockToCurrentSource: _lockToCurrentSource,
      onLockToSourceChanged: (val) {
        if (mounted) {
          setState(() => _lockToCurrentSource = val);
        }
      },
      historyProvider: _historyProv,
    );
    if (!mounted) return;
    if (selectedIdx != null && selectedIdx != _currentIndex) {
      _goToChapter(selectedIdx);
    } else if (_showOverlay) {
      _showHud();
    }
  }

  void _cycleFitMode() {
    _resetHudAutoHide();
    final nextMode = switch (_fitMode) {
      MangaReaderFitMode.fitWidth => MangaReaderFitMode.fullWidth,
      MangaReaderFitMode.fullWidth => MangaReaderFitMode.paged,
      MangaReaderFitMode.paged => MangaReaderFitMode.fitWidth,
    };
    setState(() => _fitMode = nextMode);
    if (nextMode == MangaReaderFitMode.paged && _pages.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pageController.hasClients) {
          _pageController.jumpToPage(_lastPageIndex.clamp(0, _pages.length - 1));
        }
      });
    }
    final label = switch (nextMode) {
      MangaReaderFitMode.fitWidth => 'Fit Width',
      MangaReaderFitMode.fullWidth => 'Full Width',
      MangaReaderFitMode.paged => 'Paged (Fit Screen)',
    };
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('Reader mode: $label'),
          duration: const Duration(milliseconds: 1400),
        ),
      );
  }

  void _toggleFullscreen() {
    _resetHudAutoHide();
    setState(() {
      _isFullscreen = !_isFullscreen;
      PlatformWindowService.setFullscreen(_isFullscreen);
    });
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.keyM && event is KeyDownEvent) {
      _toggleHud();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape && event is KeyDownEvent) {
      if (_isFullscreen) {
        _toggleFullscreen();
        if (!_showTopBar && mounted) {
          setState(() => _showTopBar = true);
        }
        return KeyEventResult.handled;
      }
      if (_showOverlay) {
        _hideHud();
        return KeyEventResult.handled;
      }
      if (!_showTopBar) {
        _showTopBarOverlay();
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.space) {
      if (_fitMode == MangaReaderFitMode.paged) {
        if (_pageController.hasClients && _lastPageIndex + 1 < _pages.length) {
          _pageController.nextPage(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
          );
        }
      } else if (_scrollController.hasClients) {
        final target = (_scrollController.offset + 440)
            .clamp(0.0, _scrollController.position.maxScrollExtent);
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.pageUp) {
      if (_fitMode == MangaReaderFitMode.paged) {
        if (_pageController.hasClients && _lastPageIndex > 0) {
          _pageController.previousPage(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
          );
        }
      } else if (_scrollController.hasClients) {
        final target = (_scrollController.offset - 440)
            .clamp(0.0, _scrollController.position.maxScrollExtent);
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (_fitMode == MangaReaderFitMode.paged && _lastPageIndex + 1 < _pages.length) {
        _pageController.nextPage(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
        return KeyEventResult.handled;
      }
      final nextIdx = _adjacentChapterIndex(1);
      if (nextIdx != null) {
        _goToChapter(nextIdx);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (_fitMode == MangaReaderFitMode.paged && _lastPageIndex > 0) {
        _pageController.previousPage(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
        return KeyEventResult.handled;
      }
      final prevIdx = _adjacentChapterIndex(-1);
      if (prevIdx != null) {
        _goToChapter(prevIdx);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final chapter = widget.chapters.isNotEmpty ? widget.chapters[_currentIndex] : null;
    final prevChapterIdx = _adjacentChapterIndex(-1);
    final nextChapterIdx = _adjacentChapterIndex(1);
    final scoped = MangaChapterSourceUtils.scopedPosition(
      chapters: widget.chapters,
      currentIndex: _currentIndex,
      lockToCurrentSource: _lockToCurrentSource,
      fallbackSource: widget.seriesSummary?.source ?? widget.source,
    );
    final chLabelNum = chapter != null && chapter.chapterNumber > 0
        ? MangaChapterSourceUtils.formatChapterNumber(chapter.chapterNumber)
        : '${scoped.position}';
    final pillLabel = 'Ch. $chLabelNum / ${scoped.total}';

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKey,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          children: [
            Listener(
              onPointerSignal: (event) {
                if (event is PointerScrollEvent) {
                  final delta = event.scrollDelta.dy.abs() + event.scrollDelta.dx.abs();
                  _hideBarsOnScrollDelta(delta);
                }
              },
              child: NotificationListener<ScrollNotification>(
                onNotification: (notification) {
                  if (notification is ScrollStartNotification &&
                      notification.dragDetails != null) {
                    _scrollHideDelta = 0.0;
                  } else if (notification is ScrollUpdateNotification &&
                      notification.dragDetails != null) {
                    _hideBarsOnScrollDelta(notification.scrollDelta ?? 0.0);
                  }
                  return false;
                },
                child: GestureDetector(
                  key: const ValueKey('manga_reader_canvas'),
                  behavior: HitTestBehavior.translucent,
                  onTap: _toggleTopBar,
                  onDoubleTap: _toggleHud,
                  child: _buildReaderContent(chapter, prevChapterIdx, nextChapterIdx),
                ),
              ),
            ),

            // Floating Top Bar Overlay (single-tap / single-click to toggle, auto-hides on scroll)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: AnimatedSlide(
                key: const ValueKey('manga_reader_topbar_slide'),
                offset: _showTopBar ? Offset.zero : const Offset(0, -1),
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeInOut,
                child: AnimatedOpacity(
                  key: const ValueKey('manga_reader_topbar_opacity'),
                  opacity: _showTopBar ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeInOut,
                  child: IgnorePointer(
                    ignoring: !_showTopBar,
                    child: Container(
                      color: const Color(0xEE0A0A0D),
                      child: SafeArea(
                        bottom: false,
                        child: AppBar(
                          primary: false,
                          backgroundColor: Colors.transparent,
                          foregroundColor: Colors.white,
                          elevation: 0,
                          scrolledUnderElevation: 0,
                          leading: IconButton(
                            key: const ValueKey('reader_appbar_back'),
                            tooltip: 'Back',
                            icon: const Icon(Icons.arrow_back, color: Colors.white),
                            onPressed: () => Navigator.pop(context),
                          ),
                          title: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.mangaTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 14,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              if (chapter != null)
                                Text(
                                  '${chapter.title} • ${_pages.length} pages',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: AppColors.lemonGreen,
                                    fontSize: 11,
                                  ),
                                ),
                            ],
                          ),
                          actions: [
                            IconButton(
                              key: const ValueKey('reader_appbar_prev_chapter'),
                              tooltip: 'Previous Chapter',
                              icon: Icon(
                                Icons.chevron_left,
                                color: prevChapterIdx != null ? Colors.white : Colors.white24,
                              ),
                              onPressed: prevChapterIdx != null ? () => _goToChapter(prevChapterIdx) : null,
                            ),
                            IconButton(
                              key: const ValueKey('reader_appbar_next_chapter'),
                              tooltip: 'Next Chapter',
                              icon: Icon(
                                Icons.chevron_right,
                                color: nextChapterIdx != null ? Colors.white : Colors.white24,
                              ),
                              onPressed: nextChapterIdx != null ? () => _goToChapter(nextChapterIdx) : null,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // Fade-In / Fade-Out Floating Chapter Selector Overlay (double-tap / M key)
            Positioned.fill(
              child: AnimatedOpacity(
                key: const ValueKey('manga_reader_hud_opacity'),
                opacity: _showOverlay ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeInOut,
                child: IgnorePointer(
                  ignoring: !_showOverlay,
                  child: SafeArea(
                    child: Stack(
                      children: [
                        AnimatedPositioned(
                          duration: const Duration(milliseconds: 200),
                          curve: Curves.easeInOut,
                          top: _showTopBar ? kToolbarHeight + 12 : 12,
                          left: 12,
                          right: 12,
                          child: Align(
                            alignment: Alignment.topRight,
                            child: Wrap(
                              alignment: WrapAlignment.end,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 14,
                              runSpacing: 10,
                              children: [
                                _buildGlassPill(
                                  borderRadius: 26,
                                  padding: EdgeInsets.zero,
                                  child: Material(
                                    color: Colors.transparent,
                                    child: ConstrainedBox(
                                      constraints: const BoxConstraints(minHeight: 48),
                                      child: InkWell(
                                        key: const ValueKey('hud_chapter_pill_label'),
                                        borderRadius: BorderRadius.circular(26),
                                        onTap: _openChaptersModal,
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 18,
                                            vertical: 12,
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              if (_lockToCurrentSource) ...[
                                                const Icon(
                                                  Icons.lock_rounded,
                                                  size: 15,
                                                  color: AppColors.lemonGreen,
                                                ),
                                                const SizedBox(width: 6),
                                              ],
                                              Text(
                                                pillLabel,
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 16,
                                                  fontWeight: FontWeight.w600,
                                                  letterSpacing: 0.2,
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              const Icon(
                                                Icons.keyboard_arrow_down_rounded,
                                                size: 22,
                                                color: AppColors.lemonGreen,
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                _buildGlassPill(
                                  key: const ValueKey('hud_controls_pill'),
                                  borderRadius: 26,
                                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        key: const ValueKey('hud_fit_mode_button'),
                                        tooltip: switch (_fitMode) {
                                          MangaReaderFitMode.fitWidth => 'Mode: Fit Width',
                                          MangaReaderFitMode.fullWidth => 'Mode: Full Width',
                                          MangaReaderFitMode.paged => 'Mode: Paged',
                                        },
                                        constraints: const BoxConstraints(
                                          minWidth: 46,
                                          minHeight: 46,
                                        ),
                                        padding: EdgeInsets.zero,
                                        icon: Icon(
                                          switch (_fitMode) {
                                            MangaReaderFitMode.fitWidth => Icons.fit_screen_rounded,
                                            MangaReaderFitMode.fullWidth => Icons.width_full_rounded,
                                            MangaReaderFitMode.paged => Icons.menu_book_rounded,
                                          },
                                          color: Colors.white,
                                          size: 22,
                                        ),
                                        onPressed: _cycleFitMode,
                                      ),
                                      if (_isDesktop) ...[
                                        const SizedBox(width: 8),
                                        IconButton(
                                          key: const ValueKey('hud_fullscreen_button'),
                                          tooltip: _isFullscreen ? 'Exit Fullscreen' : 'Fullscreen',
                                          constraints: const BoxConstraints(
                                            minWidth: 46,
                                            minHeight: 46,
                                          ),
                                          padding: EdgeInsets.zero,
                                          icon: Icon(
                                            _isFullscreen
                                                ? Icons.fullscreen_exit_rounded
                                                : Icons.fullscreen_rounded,
                                            color: Colors.white,
                                            size: 22,
                                          ),
                                          onPressed: _toggleFullscreen,
                                        ),
                                      ],
                                    ],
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
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGlassPill({
    Key? key,
    required Widget child,
    double borderRadius = 24,
    EdgeInsetsGeometry padding = const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
  }) {
    return ClipRRect(
      key: key,
      borderRadius: BorderRadius.circular(borderRadius),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: const Color(0xB8111319),
            borderRadius: BorderRadius.circular(borderRadius),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.14),
              width: 1,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.40),
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: child,
        ),
      ),
    );
  }

  Widget _buildReaderContent(
    MangaChapter? chapter,
    int? prevChapterIdx,
    int? nextChapterIdx,
  ) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator(color: AppColors.lemonGreen));
    }
    if (_pages.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.broken_image_outlined, color: Colors.grey, size: 42),
            const SizedBox(height: 10),
            const Text(
              'Could not load chapter pages.',
              style: TextStyle(color: Colors.white70),
            ),
            const SizedBox(height: 12),
            ElevatedButton(
              onPressed: _loadPages,
              style: ElevatedButton.styleFrom(backgroundColor: AppColors.lemonGreen),
              child: const Text('Retry', style: TextStyle(color: Colors.black)),
            ),
          ],
        ),
      );
    }

    if (_fitMode == MangaReaderFitMode.paged) {
      return PageView.builder(
        controller: _pageController,
        itemCount: _pages.length,
        onPageChanged: (idx) {
          _lastPageIndex = idx;
          _recordReadProgress(idx);
          if (_showOverlay) _hideHud();
          final end = (idx + 4).clamp(0, _pages.length);
          if (end > idx) {
            MangaImageLoader.prefetchUrls(
              _pages.sublist(idx, end).map((e) => e.url).toList(),
              altHosts: _altHosts,
            );
          }
        },
        itemBuilder: (context, index) {
          final page = _pages[index];
          final imageChild = Center(
            child: MangaNetworkImage(
              imageUrl: page.url,
              altHosts: _altHosts,
              fit: BoxFit.contain,
              placeholder: const Center(
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: AppColors.lemonGreen,
                ),
              ),
            ),
          );
          if (_isDesktop) return imageChild;
          return InteractiveViewer(
            minScale: 1.0,
            maxScale: 3.0,
            child: imageChild,
          );
        },
      );
    }

    final maxPageWidth = _fitMode == MangaReaderFitMode.fullWidth
        ? double.infinity
        : 880.0;
    final boxFit = _fitMode == MangaReaderFitMode.fullWidth
        ? BoxFit.fitWidth
        : BoxFit.contain;

    return ListView.builder(
      controller: _scrollController,
      padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top + kToolbarHeight),
      cacheExtent: 5000,
      itemCount: _pages.length + 1,
      itemBuilder: (context, index) {
        if (index == _pages.length) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 20),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (prevChapterIdx != null)
                  OutlinedButton.icon(
                    onPressed: () => _goToChapter(prevChapterIdx),
                    icon: const Icon(Icons.chevron_left),
                    label: const Text('Previous Chapter'),
                  ),
                if (prevChapterIdx != null && nextChapterIdx != null)
                  const SizedBox(width: 14),
                if (nextChapterIdx != null)
                  ElevatedButton.icon(
                    onPressed: () => _goToChapter(nextChapterIdx),
                    icon: const Icon(Icons.chevron_right, color: Colors.black),
                    label: const Text(
                      'Next Chapter',
                      style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
                    ),
                    style: ElevatedButton.styleFrom(backgroundColor: AppColors.lemonGreen),
                  ),
              ],
            ),
          );
        }

        final page = _pages[index];
        return _MangaReaderPageTile(
          key: ValueKey('${chapter?.url ?? _currentIndex}_${index}_${page.url}'),
          page: page,
          altHosts: _altHosts,
          pageIndex: index,
          totalPages: _pages.length,
          maxWidth: maxPageWidth,
          fit: boxFit,
        );
      },
    );
  }
}

/// Keeps decoded manga reader pages alive & aspect-ratio locked so scrolling back
/// upward never snaps to fixed placeholders or accelerates/skips pages.
class _MangaReaderPageTile extends StatefulWidget {
  final MangaPageItem page;
  final List<String> altHosts;
  final int pageIndex;
  final int totalPages;
  final double maxWidth;
  final BoxFit fit;

  const _MangaReaderPageTile({
    super.key,
    required this.page,
    required this.altHosts,
    required this.pageIndex,
    required this.totalPages,
    this.maxWidth = 880,
    this.fit = BoxFit.contain,
  });

  @override
  State<_MangaReaderPageTile> createState() => _MangaReaderPageTileState();
}

class _MangaReaderPageTileState extends State<_MangaReaderPageTile>
    with AutomaticKeepAliveClientMixin {
  double? _resolvedRatio;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _resolvedRatio = widget.page.aspectRatio ??
        MangaImageLoader.getCachedAspectRatio(widget.page.url);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final aspectRatio = _resolvedRatio ??
        MangaImageLoader.getCachedAspectRatio(widget.page.url) ??
        0.70;

    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widget.maxWidth),
        child: AspectRatio(
          aspectRatio: aspectRatio,
          child: MangaNetworkImage(
            imageUrl: widget.page.url,
            altHosts: widget.altHosts,
            fit: widget.fit,
            onAspectRatioResolved: (ratio) {
              if (!mounted) return;
              // Only update if API didn't supply exact width/height and ratio drifted meaningfully.
              if (widget.page.aspectRatio == null &&
                  (_resolvedRatio == null || (_resolvedRatio! - ratio).abs() > 0.04)) {
                setState(() => _resolvedRatio = ratio);
              }
            },
            placeholder: Container(
              color: const Color(0xFF141414),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppColors.lemonGreen,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'Loading page ${widget.pageIndex + 1} / ${widget.totalPages}...',
                      style: const TextStyle(color: Colors.white54, fontSize: 12),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
