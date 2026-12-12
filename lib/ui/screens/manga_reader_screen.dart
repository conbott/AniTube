import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/manga.dart';
import '../../core/services/comix_scraper.dart';
import '../../core/services/mangaball_service.dart';
import '../../core/services/mangadex_service.dart';
import '../../core/services/mgeko_service.dart';
import '../../core/services/xcomic_service.dart';
import '../../core/services/mangakatana_service.dart';
import '../../core/services/nsfw_sources_service.dart';
import '../../providers/history_provider.dart';
import '../widgets/manga_network_image.dart';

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
  late final ComixService _comix;
  late final MangaDexService _md;
  late final MangaKatanaService _mk;
  late final MangaBallService _mb;
  late final MGekoService _mgeko;
  late final XComicService _xcomic;
  late final NsfwSourcesService _nsfw;
  final ScrollController _scrollController = ScrollController();
  final FocusNode _focusNode = FocusNode();

  late int _currentIndex;
  late int _pendingInitialPage;
  int _lastPageIndex = 0;
  int _lastRecordedPage = -1;
  HistoryProvider? _historyProv;
  List<MangaPageItem> _pages = [];
  List<String> _altHosts = const [];
  bool _isLoading = true;
  bool _showOverlay = true;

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
    _recordReadProgress(_lastPageIndex);
    _scrollController.dispose();
    _focusNode.dispose();
    super.dispose();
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
    if (startPage > 0 && pages.length > 1) {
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
    _loadPages();
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.space) {
      if (_scrollController.hasClients) {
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
      if (_scrollController.hasClients) {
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
    if (key == LogicalKeyboardKey.arrowRight && _currentIndex + 1 < widget.chapters.length) {
      _goToChapter(_currentIndex + 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft && _currentIndex > 0) {
      _goToChapter(_currentIndex - 1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final chapter = widget.chapters.isNotEmpty ? widget.chapters[_currentIndex] : null;

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKey,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          children: [
            GestureDetector(
              onTap: () {
                _focusNode.requestFocus();
                setState(() => _showOverlay = !_showOverlay);
              },
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator(color: AppColors.lemonGreen))
                  : _pages.isEmpty
                      ? Center(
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
                        )
                      : ListView.builder(
                          controller: _scrollController,
                          cacheExtent: 5000,
                          itemCount: _pages.length + 1,
                          itemBuilder: (context, index) {
                            if (index == _pages.length) {
                              return Padding(
                                padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 20),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    if (_currentIndex > 0)
                                      OutlinedButton.icon(
                                        onPressed: () => _goToChapter(_currentIndex - 1),
                                        icon: const Icon(Icons.chevron_left),
                                        label: const Text('Previous Chapter'),
                                      ),
                                    if (_currentIndex > 0 && _currentIndex + 1 < widget.chapters.length)
                                      const SizedBox(width: 14),
                                    if (_currentIndex + 1 < widget.chapters.length)
                                      ElevatedButton.icon(
                                        onPressed: () => _goToChapter(_currentIndex + 1),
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
                            );
                          },
                        ),
            ),
            if (_showOverlay)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: SafeArea(
                  child: Container(
                    color: Colors.black.withValues(alpha: 0.78),
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    child: Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.arrow_back, color: Colors.white),
                          onPressed: () => Navigator.pop(context),
                        ),
                        Expanded(
                          child: Column(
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
                                  style: const TextStyle(color: AppColors.lemonGreen, fontSize: 11),
                                ),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: Icon(
                            Icons.chevron_left,
                            color: _currentIndex > 0 ? Colors.white : Colors.white24,
                          ),
                          onPressed: _currentIndex > 0 ? () => _goToChapter(_currentIndex - 1) : null,
                        ),
                        IconButton(
                          icon: Icon(
                            Icons.chevron_right,
                            color: _currentIndex + 1 < widget.chapters.length ? Colors.white : Colors.white24,
                          ),
                          onPressed: _currentIndex + 1 < widget.chapters.length
                              ? () => _goToChapter(_currentIndex + 1)
                              : null,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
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

  const _MangaReaderPageTile({
    super.key,
    required this.page,
    required this.altHosts,
    required this.pageIndex,
    required this.totalPages,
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
        constraints: const BoxConstraints(maxWidth: 880),
        child: AspectRatio(
          aspectRatio: aspectRatio,
          child: MangaNetworkImage(
            imageUrl: widget.page.url,
            altHosts: widget.altHosts,
            fit: BoxFit.contain,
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
