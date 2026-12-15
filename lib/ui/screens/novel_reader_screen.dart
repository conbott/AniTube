import 'dart:async';
import 'dart:math' as math;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/manga.dart';
import '../../core/services/epub_reader_service.dart';
import '../../core/services/novel_service.dart';
import '../../providers/download_provider.dart';
import '../../providers/history_provider.dart';

/// Volume-aware Light Novel & Web Novel Reader supporting EPUB volumes
/// (Bunkobon, Cyrisia, Sway, Archive.org, and offline downloaded EPUBs)
/// as well as streamed web chapters (AnimeAnyway & Cyrisia).
class NovelReaderScreen extends StatefulWidget {
  final String seriesTitle;
  final List<NovelVolume> volumes;
  final int initialVolumeIndex;
  final int initialChapterIndex;
  final MangaSummary? seriesSummary;
  final UnifiedNovelService? novelService;
  final Map<String, String> offlineEpubPaths;

  const NovelReaderScreen({
    super.key,
    required this.seriesTitle,
    required this.volumes,
    this.initialVolumeIndex = 0,
    this.initialChapterIndex = 0,
    this.seriesSummary,
    this.novelService,
    this.offlineEpubPaths = const {},
  });

  @override
  State<NovelReaderScreen> createState() => _NovelReaderScreenState();
}

class _NovelReaderScreenState extends State<NovelReaderScreen> {
  late final UnifiedNovelService _service;
  final ScrollController _scrollController = ScrollController();
  final FocusNode _focusNode = FocusNode();

  late int _volIndex;
  late int _chapIndex;
  HistoryProvider? _historyProv;
  DownloadProvider? _downloadProv;
  bool _didInitialLoad = false;
  bool _isLoading = true;
  bool _loadedFromOfflineFile = false;
  String? _error;

  // For EPUB-backed volumes, all chapters in the volume are parsed once cleanly.
  List<EpubChapterSection> _epubSections = const [];
  // For chapter-URL volumes (AnimeAnyway / Cyrisia txt), currently loaded chapter content:
  EpubChapterSection? _webSection;

  double _fontSize = 17.5;
  int _paperTheme = 0; // 0 = OLED Dark, 1 = Warm Sepia, 2 = Light Paper
  bool _showTopBar = true;
  bool _showOverlay = false;
  Timer? _hudTimer;
  double _scrollHideDelta = 0.0;
  static const double _scrollHideThreshold = 12.0;
  static const Duration _hudAutoHideDuration = Duration(milliseconds: 3500);

  @override
  void initState() {
    super.initState();
    _service = widget.novelService ?? UnifiedNovelService();
    _volIndex = widget.initialVolumeIndex.clamp(0, (widget.volumes.length - 1).clamp(0, 9999));
    _chapIndex = widget.initialChapterIndex.clamp(0, 9999);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    try {
      _historyProv = Provider.of<HistoryProvider>(context, listen: false);
    } catch (_) {}
    try {
      _downloadProv = Provider.of<DownloadProvider>(context, listen: false);
    } catch (_) {}
    if (!_didInitialLoad) {
      _didInitialLoad = true;
      _loadVolumeAndChapter();
    }
  }

  @override
  void dispose() {
    _hudTimer?.cancel();
    Future.microtask(_recordReadProgress);
    _scrollController.dispose();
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

  void _recordReadProgress() {
    final hist = _historyProv;
    if (hist == null || widget.volumes.isEmpty) return;
    final vol = _currentVolume;
    final summary = widget.seriesSummary;
    final totalCh = _chapterCount;
    final safeChIdx = totalCh > 0 ? _chapIndex.clamp(0, totalCh - 1) : 0;
    final chapTitle = vol.isEpubBacked
        ? (_epubSections.isNotEmpty ? _epubSections[safeChIdx].title : vol.title)
        : (vol.chapters.isNotEmpty ? vol.chapters[safeChIdx].title : vol.title);
    hist.updateReadProgress(
      seriesId: summary?.id ?? widget.seriesTitle.toLowerCase(),
      source: summary?.source ?? 'novel',
      type: 'novel',
      title: summary?.title ?? widget.seriesTitle,
      coverImage: summary?.coverImage ?? (vol.coverImage ?? ''),
      seriesUrl: summary?.url ?? '',
      chapterId: vol.id,
      chapterTitle: chapTitle,
      chapterNumber: (safeChIdx + 1).toDouble(),
      chapterIndex: safeChIdx,
      volumeIndex: _volIndex,
      volumeTitle: vol.title,
      pageIndex: safeChIdx,
      totalPages: totalCh,
    );
  }

  NovelVolume get _currentVolume => widget.volumes[_volIndex];

  int get _chapterCount =>
      _currentVolume.isEpubBacked ? _epubSections.length : _currentVolume.chapters.length;

  Future<void> _loadVolumeAndChapter({bool reloadVolume = true}) async {
    if (widget.volumes.isEmpty) {
      setState(() => _isLoading = false);
      return;
    }

    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final vol = _currentVolume;
      if (vol.isEpubBacked || widget.offlineEpubPaths.containsKey(vol.id)) {
        final localPath = widget.offlineEpubPaths[vol.id] ??
            _downloadProv?.getDownloadedEpub(vol.id)?.localPath;
        final hasOffline = localPath != null && localPath.isNotEmpty;
        if (reloadVolume || _epubSections.isEmpty) {
          final parsed = await _service.loadVolumeChapters(
            vol,
            localFilePath: localPath,
          );
          if (!mounted) return;
          _epubSections = parsed;
          _loadedFromOfflineFile = hasOffline;
        }
        if (_epubSections.isNotEmpty) {
          _chapIndex = _chapIndex.clamp(0, _epubSections.length - 1);
        } else {
          _chapIndex = 0;
        }
        setState(() => _isLoading = false);
      } else {
        if (vol.chapters.isEmpty) {
          setState(() {
            _isLoading = false;
            _error = 'No readable chapters found in this volume.';
          });
          return;
        }
        _chapIndex = _chapIndex.clamp(0, vol.chapters.length - 1);
        final section = await _service.loadSingleWebChapter(vol, vol.chapters[_chapIndex]);
        if (!mounted) return;
        setState(() {
          _webSection = section;
          _isLoading = false;
        });
      }
      _recordReadProgress();
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = 'Failed to load volume content: $e';
      });
    }
  }

  void _goToChapter(int idx) {
    if (idx < 0 || idx >= _chapterCount) return;
    setState(() => _chapIndex = idx);
    _loadVolumeAndChapter(reloadVolume: false);
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyM && event is KeyDownEvent) {
      _toggleHud();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape && event is KeyDownEvent) {
      if (_showOverlay) {
        _hideHud();
        return KeyEventResult.handled;
      }
      if (!_showTopBar) {
        _showTopBarOverlay();
        return KeyEventResult.handled;
      }
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight && _chapIndex + 1 < _chapterCount) {
      _goToChapter(_chapIndex + 1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft && _chapIndex > 0) {
      _goToChapter(_chapIndex - 1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown ||
        event.logicalKey == LogicalKeyboardKey.pageDown) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          (_scrollController.offset + 380).clamp(0.0, _scrollController.position.maxScrollExtent),
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
        );
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp ||
        event.logicalKey == LogicalKeyboardKey.pageUp) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          (_scrollController.offset - 380).clamp(0.0, _scrollController.position.maxScrollExtent),
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
        );
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final bgColor = switch (_paperTheme) {
      1 => const Color(0xFFF4ECD8),
      2 => const Color(0xFFFAFAFA),
      _ => const Color(0xFF0E0E0E),
    };
    final textColor = switch (_paperTheme) {
      1 => const Color(0xFF3E3022),
      2 => const Color(0xFF1A1A1A),
      _ => const Color(0xFFE5E5E5),
    };

    final activeSection = _currentVolume.isEpubBacked
        ? (_epubSections.isNotEmpty ? _epubSections[_chapIndex.clamp(0, _epubSections.length - 1)] : null)
        : _webSection;

    final topBarBg = switch (_paperTheme) {
      1 => const Color(0xF0EDE2CA),
      2 => const Color(0xF0F2F2F2),
      _ => const Color(0xEE111114),
    };
    final topBarFg = _paperTheme == 0 ? Colors.white : textColor;
    final topBarAccent = _paperTheme == 0 ? AppColors.lemonGreen : const Color(0xFF4C6B00);
    final safeTopPadding = MediaQuery.paddingOf(context).top;

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKey,
      child: Scaffold(
        backgroundColor: bgColor,
        body: Stack(
          children: [
            if (_isLoading)
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(color: AppColors.lemonGreen),
                    const SizedBox(height: 12),
                    Text(
                      _currentVolume.isEpubBacked
                          ? 'Downloading & unpacking EPUB volume...'
                          : 'Loading chapter...',
                      style: TextStyle(color: textColor.withValues(alpha: 0.7), fontSize: 13),
                    ),
                  ],
                ),
              )
            else if (_error != null)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.error_outline, color: Colors.redAccent, size: 40),
                      const SizedBox(height: 10),
                      Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: textColor)),
                      const SizedBox(height: 12),
                      ElevatedButton(
                        onPressed: () => _loadVolumeAndChapter(reloadVolume: true),
                        style: ElevatedButton.styleFrom(backgroundColor: AppColors.lemonGreen),
                        child: const Text('Retry', style: TextStyle(color: Colors.black)),
                      ),
                    ],
                  ),
                ),
              )
            else if (activeSection == null)
              Center(child: Text('Empty section', style: TextStyle(color: textColor)))
            else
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
                  child: SelectionArea(
                    child: GestureDetector(
                      key: const ValueKey('novel_reader_canvas'),
                      behavior: HitTestBehavior.translucent,
                      onTap: _toggleTopBar,
                      onDoubleTap: _toggleHud,
                      child: ListView(
                        controller: _scrollController,
                        padding: EdgeInsets.fromLTRB(
                          24,
                          safeTopPadding + kToolbarHeight + 20,
                          24,
                          20,
                        ),
                        children: [
                          Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 740),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    activeSection.title,
                                    style: TextStyle(
                                      fontSize: _fontSize + 5,
                                      fontWeight: FontWeight.bold,
                                      color: textColor,
                                      height: 1.3,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    'Section ${_chapIndex + 1} of $_chapterCount • ${_currentVolume.title}${_loadedFromOfflineFile ? " • Offline" : ""}',
                                    style: const TextStyle(
                                        fontSize: 12,
                                        color: AppColors.lemonGreen,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    const Divider(height: 28),
                                    ...activeSection.effectiveBlocks.map(
                                      (block) => _buildContentBlock(block, textColor),
                                    ),
                                    const SizedBox(height: 24),
                                    Wrap(
                                      spacing: 12,
                                      runSpacing: 10,
                                      alignment: WrapAlignment.spaceBetween,
                                      children: [
                                        if (_chapIndex > 0)
                                          OutlinedButton.icon(
                                            onPressed: () => _goToChapter(_chapIndex - 1),
                                            icon: const Icon(Icons.chevron_left),
                                            label: const Text('Previous Section'),
                                          ),
                                        if (_chapIndex + 1 < _chapterCount)
                                          ElevatedButton.icon(
                                            onPressed: () => _goToChapter(_chapIndex + 1),
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor: AppColors.lemonGreen,
                                              foregroundColor: Colors.black,
                                            ),
                                            icon: const Icon(Icons.chevron_right),
                                            label: const Text(
                                              'Next Section',
                                              style: TextStyle(fontWeight: FontWeight.bold),
                                            ),
                                          ),
                                        if (widget.volumes.length > 1)
                                          OutlinedButton.icon(
                                            onPressed: () => _showVolumeSwitcher(context),
                                            icon: const Icon(Icons.collections_bookmark_outlined, size: 16),
                                            label: const Text('Switch Volume'),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 36),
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

            // Floating Top Bar Overlay (single-tap / single-click to toggle, auto-hides on scroll)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: AnimatedSlide(
                key: const ValueKey('novel_reader_topbar_slide'),
                offset: _showTopBar ? Offset.zero : const Offset(0, -1),
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeInOut,
                child: AnimatedOpacity(
                  key: const ValueKey('novel_reader_topbar_opacity'),
                  opacity: _showTopBar ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeInOut,
                  child: IgnorePointer(
                    ignoring: !_showTopBar,
                    child: Container(
                      color: topBarBg,
                      child: SafeArea(
                        bottom: false,
                        child: AppBar(
                          primary: false,
                          backgroundColor: Colors.transparent,
                          foregroundColor: topBarFg,
                          elevation: 0,
                          scrolledUnderElevation: 0,
                          leading: IconButton(
                            key: const ValueKey('novel_appbar_back'),
                            tooltip: 'Back',
                            icon: Icon(Icons.arrow_back, color: topBarFg),
                            onPressed: () => Navigator.pop(context),
                          ),
                          title: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.seriesTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                  color: topBarFg,
                                ),
                              ),
                              Text(
                                '${_currentVolume.title} • ${_currentVolume.sourceBadge}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 11, color: topBarAccent),
                              ),
                            ],
                          ),
                          actions: [
                            IconButton(
                              key: const ValueKey('novel_appbar_prev_chapter'),
                              tooltip: 'Previous Section',
                              constraints: const BoxConstraints(minWidth: 34, minHeight: 40),
                              padding: const EdgeInsets.symmetric(horizontal: 2),
                              icon: Icon(
                                Icons.chevron_left,
                                color: _chapIndex > 0
                                    ? topBarFg
                                    : topBarFg.withValues(alpha: 0.28),
                              ),
                              onPressed:
                                  _chapIndex > 0 ? () => _goToChapter(_chapIndex - 1) : null,
                            ),
                            IconButton(
                              key: const ValueKey('novel_appbar_next_chapter'),
                              tooltip: 'Next Section',
                              constraints: const BoxConstraints(minWidth: 34, minHeight: 40),
                              padding: const EdgeInsets.symmetric(horizontal: 2),
                              icon: Icon(
                                Icons.chevron_right,
                                color: _chapIndex + 1 < _chapterCount
                                    ? topBarFg
                                    : topBarFg.withValues(alpha: 0.28),
                              ),
                              onPressed: _chapIndex + 1 < _chapterCount
                                  ? () => _goToChapter(_chapIndex + 1)
                                  : null,
                            ),
                            IconButton(
                              tooltip: 'Decrease font',
                              constraints: const BoxConstraints(minWidth: 34, minHeight: 40),
                              padding: const EdgeInsets.symmetric(horizontal: 2),
                              icon: Icon(Icons.text_decrease_rounded, size: 19, color: topBarFg),
                              onPressed: () => setState(
                                () => _fontSize = (_fontSize - 1.5).clamp(13.0, 26.0),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Increase font',
                              constraints: const BoxConstraints(minWidth: 34, minHeight: 40),
                              padding: const EdgeInsets.symmetric(horizontal: 2),
                              icon: Icon(Icons.text_increase_rounded, size: 19, color: topBarFg),
                              onPressed: () => setState(
                                () => _fontSize = (_fontSize + 1.5).clamp(13.0, 26.0),
                              ),
                            ),
                            PopupMenuButton<int>(
                              tooltip: 'Paper theme',
                              padding: const EdgeInsets.symmetric(horizontal: 4),
                              icon: Icon(Icons.palette_outlined, size: 19, color: topBarFg),
                              initialValue: _paperTheme,
                              onSelected: (v) => setState(() => _paperTheme = v),
                              itemBuilder: (_) => const [
                                PopupMenuItem(value: 0, child: Text('Dark (OLED)')),
                                PopupMenuItem(value: 1, child: Text('Warm Sepia')),
                                PopupMenuItem(value: 2, child: Text('Light Paper')),
                              ],
                            ),
                            if (widget.volumes.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: TextButton.icon(
                                  key: const ValueKey('novel_jump_modal_button'),
                                  onPressed: () => _showVolumeChapterModal(context),
                                  style: TextButton.styleFrom(
                                    foregroundColor: topBarAccent,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                    backgroundColor: topBarAccent.withValues(alpha: 0.12),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(18),
                                      side: BorderSide(
                                        color: topBarAccent.withValues(alpha: 0.35),
                                      ),
                                    ),
                                  ),
                                  icon: const Icon(Icons.format_list_bulleted_rounded, size: 16),
                                  label: Text(
                                    _chapterCount > 0
                                        ? 'Ch. ${_chapIndex + 1}/$_chapterCount'
                                        : 'Vol. ${_volIndex + 1}/${widget.volumes.length}',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // Double-Tap / M-Key Floating Volume/Chapter Selector Pill
            if (widget.volumes.isNotEmpty)
              Positioned.fill(
                child: AnimatedOpacity(
                  key: const ValueKey('novel_reader_hud_opacity'),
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
                              child: Material(
                                color: Colors.transparent,
                                child: InkWell(
                                  key: const ValueKey('novel_hud_jump_pill'),
                                  onTap: () {
                                    _hideHud();
                                    _showVolumeChapterModal(context);
                                  },
                                  borderRadius: BorderRadius.circular(26),
                                  child: Ink(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 18,
                                      vertical: 12,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xEB141418),
                                      borderRadius: BorderRadius.circular(26),
                                      border: Border.all(
                                        color: Colors.white.withValues(alpha: 0.14),
                                      ),
                                      boxShadow: [
                                        BoxShadow(
                                          color: Colors.black.withValues(alpha: 0.48),
                                          blurRadius: 16,
                                          offset: const Offset(0, 6),
                                        ),
                                      ],
                                    ),
                                    child: ConstrainedBox(
                                      constraints: const BoxConstraints(minHeight: 24),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            _chapterCount > 0
                                                ? 'Ch. ${_chapIndex + 1} / $_chapterCount'
                                                : 'Vol. ${_volIndex + 1} / ${widget.volumes.length}',
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 15.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          const Icon(
                                            Icons.expand_more_rounded,
                                            color: AppColors.lemonGreen,
                                            size: 22,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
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

  void _openVolumeAndChapter(int nextVolIdx, int nextChapIdx) {
    if (nextVolIdx < 0 || nextVolIdx >= widget.volumes.length) return;
    if (nextVolIdx == _volIndex) {
      _goToChapter(nextChapIdx);
      return;
    }
    setState(() {
      _volIndex = nextVolIdx;
      _chapIndex = nextChapIdx.clamp(0, 9999);
      _epubSections = const [];
      _webSection = null;
    });
    _loadVolumeAndChapter(reloadVolume: true);
  }

  void _showVolumeChapterModal(BuildContext context) {
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Volumes & Chapters',
      barrierColor: Colors.black.withValues(alpha: 0.65),
      transitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (dialogCtx, _, _) {
        return _NovelJumpModalDialog(
          volumes: widget.volumes,
          activeVolIndex: _volIndex,
          activeChapIndex: _chapIndex,
          activeEpubSections: _epubSections,
          onSelectVolumeChapter: (vIdx, cIdx) {
            Navigator.of(dialogCtx).pop();
            _openVolumeAndChapter(vIdx, cIdx);
          },
        );
      },
      transitionBuilder: (_, anim, _, child) {
        final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.95, end: 1.0).animate(curved),
            child: child,
          ),
        );
      },
    );
  }

  void _showVolumeSwitcher(BuildContext context) {
    _showVolumeChapterModal(context);
  }

  Widget _buildContentBlock(NovelContentBlock block, Color textColor) {
    switch (block.type) {
      case NovelBlockType.heading:
        return Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 14),
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              decoration: BoxDecoration(
                color: textColor.withValues(alpha: 0.07),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: AppColors.lemonGreen.withValues(alpha: 0.35)),
              ),
              child: Text(
                block.text ?? '',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: (_fontSize - 1).clamp(12.0, 22.0),
                  fontWeight: FontWeight.w700,
                  color: AppColors.lemonGreen,
                ),
              ),
            ),
          ),
        );
      case NovelBlockType.divider:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Divider(
            height: 1,
            color: textColor.withValues(alpha: 0.16),
          ),
        );
      case NovelBlockType.image:
        final Widget imageWidget;
        if (block.imageBytes != null && block.imageBytes!.isNotEmpty) {
          imageWidget = Image.memory(
            block.imageBytes!,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
          );
        } else if (block.imageUrl != null && block.imageUrl!.isNotEmpty) {
          imageWidget = CachedNetworkImage(
            imageUrl: block.imageUrl!,
            httpHeaders: block.headers,
            fit: BoxFit.contain,
            placeholder: (_, _) => Container(
              height: 220,
              alignment: Alignment.center,
              child: const CircularProgressIndicator(
                strokeWidth: 2,
                color: AppColors.lemonGreen,
              ),
            ),
            errorWidget: (_, _, _) => const SizedBox.shrink(),
          );
        } else {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Center(
            child: GestureDetector(
              onTap: () => _showIllustrationZoom(block),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680, maxHeight: 580),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: imageWidget,
                ),
              ),
            ),
          ),
        );
      case NovelBlockType.text:
        return Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Text(
            block.text ?? '',
            style: TextStyle(
              fontSize: _fontSize,
              height: 1.72,
              color: textColor,
            ),
          ),
        );
    }
  }

  void _showIllustrationZoom(NovelContentBlock block) {
    final Widget fullImage = block.imageBytes != null && block.imageBytes!.isNotEmpty
        ? Image.memory(block.imageBytes!, fit: BoxFit.contain)
        : CachedNetworkImage(
            imageUrl: block.imageUrl!,
            httpHeaders: block.headers,
            fit: BoxFit.contain,
          );
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog.fullscreen(
        backgroundColor: Colors.black.withValues(alpha: 0.94),
        child: Stack(
          children: [
            Center(
              child: InteractiveViewer(
                minScale: 0.8,
                maxScale: 4.5,
                child: fullImage,
              ),
            ),
            Positioned(
              top: 16,
              right: 16,
              child: IconButton(
                style: IconButton.styleFrom(backgroundColor: Colors.black54),
                icon: const Icon(Icons.close, color: Colors.white),
                onPressed: () => Navigator.pop(ctx),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NovelJumpModalDialog extends StatefulWidget {
  final List<NovelVolume> volumes;
  final int activeVolIndex;
  final int activeChapIndex;
  final List<EpubChapterSection> activeEpubSections;
  final void Function(int volIndex, int chapIndex) onSelectVolumeChapter;

  const _NovelJumpModalDialog({
    required this.volumes,
    required this.activeVolIndex,
    required this.activeChapIndex,
    required this.activeEpubSections,
    required this.onSelectVolumeChapter,
  });

  @override
  State<_NovelJumpModalDialog> createState() => _NovelJumpModalDialogState();
}

class _NovelJumpModalDialogState extends State<_NovelJumpModalDialog> {
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _listController = ScrollController();
  late int _selectedVolIndex;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _selectedVolIndex = widget.activeVolIndex.clamp(0, (widget.volumes.length - 1).clamp(0, 9999));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToActive();
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    _listController.dispose();
    super.dispose();
  }

  void _scrollToActive() {
    if (!mounted || !_listController.hasClients) return;
    if (_selectedVolIndex != widget.activeVolIndex) return;
    const itemExtent = 58.0;
    final viewport = _listController.position.viewportDimension;
    final raw = (widget.activeChapIndex * itemExtent) - (viewport / 2) + (itemExtent / 2);
    _listController.jumpTo(raw.clamp(0.0, _listController.position.maxScrollExtent));
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final isMobile = size.width < 600;
    final dialogWidth = isMobile ? size.width * 0.92 : math.min(420.0, size.width * 0.92);
    final dialogMaxHeight = math.min(600.0, size.height * 0.82);

    final vol = widget.volumes[_selectedVolIndex];
    final List<({int chapIndex, String title})> rawItems;
    if (_selectedVolIndex == widget.activeVolIndex && vol.isEpubBacked) {
      rawItems = [
        for (int i = 0; i < widget.activeEpubSections.length; i++)
          (chapIndex: i, title: widget.activeEpubSections[i].title),
      ];
    } else if (!vol.isEpubBacked) {
      rawItems = [
        for (int i = 0; i < vol.chapters.length; i++)
          (chapIndex: i, title: vol.chapters[i].title),
      ];
    } else {
      rawItems = [
        (chapIndex: 0, title: 'Open ${vol.title} (Chapter 1)'),
      ];
    }

    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? rawItems
        : rawItems.where((e) => e.title.toLowerCase().contains(q) || '${e.chapIndex + 1}'.contains(q)).toList();

    return Center(
      child: Material(
        color: Colors.transparent,
        child: Container(
          key: const ValueKey('novel_jump_modal'),
          width: dialogWidth,
          constraints: BoxConstraints(maxHeight: dialogMaxHeight),
          decoration: BoxDecoration(
            color: const Color(0xFF14171F),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.55),
                blurRadius: 28,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 8, 8),
                child: Row(
                  children: [
                    const Text(
                      'Volumes & Chapters',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: 'Close',
                      icon: const Icon(Icons.close_rounded, color: Colors.white70, size: 20),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
              if (widget.volumes.length > 1)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<int>(
                        value: _selectedVolIndex,
                        isExpanded: true,
                        dropdownColor: const Color(0xFF1D202B),
                        iconEnabledColor: Colors.white70,
                        style: const TextStyle(color: Colors.white, fontSize: 13),
                        items: [
                          for (int i = 0; i < widget.volumes.length; i++)
                            DropdownMenuItem<int>(
                              value: i,
                              child: Text(
                                '${widget.volumes[i].title} (${widget.volumes[i].sourceBadge})',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (v) {
                          if (v == null) return;
                          setState(() => _selectedVolIndex = v);
                        },
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                child: SizedBox(
                  height: 38,
                  child: TextField(
                    controller: _searchController,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    decoration: InputDecoration(
                      hintText: 'Search chapter or section...',
                      hintStyle: const TextStyle(color: Colors.white38, fontSize: 12.5),
                      prefixIcon: const Icon(Icons.search_rounded, size: 17, color: Colors.white54),
                      filled: true,
                      fillColor: Colors.white.withValues(alpha: 0.06),
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.10)),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.10)),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: AppColors.lemonGreen),
                      ),
                    ),
                    onChanged: (v) => setState(() => _query = v),
                  ),
                ),
              ),
              Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
              Flexible(
                child: filtered.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.symmetric(vertical: 32),
                        child: Text(
                          'No matching sections.',
                          style: TextStyle(color: Colors.white54, fontSize: 13),
                        ),
                      )
                    : ListView.builder(
                        controller: _listController,
                        shrinkWrap: true,
                        itemExtent: 58,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        itemCount: filtered.length,
                        itemBuilder: (_, idx) {
                          final item = filtered[idx];
                          final isActive = _selectedVolIndex == widget.activeVolIndex &&
                              item.chapIndex == widget.activeChapIndex;
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Material(
                              color: isActive
                                  ? AppColors.lemonGreen.withValues(alpha: 0.14)
                                  : Colors.white.withValues(alpha: 0.03),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                                side: BorderSide(
                                  color: isActive
                                      ? AppColors.lemonGreen
                                      : Colors.white.withValues(alpha: 0.06),
                                ),
                              ),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(10),
                                onTap: () => widget.onSelectVolumeChapter(
                                  _selectedVolIndex,
                                  item.chapIndex,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 12),
                                  child: Row(
                                    children: [
                                      CircleAvatar(
                                        radius: 13,
                                        backgroundColor: isActive
                                            ? AppColors.lemonGreen
                                            : Colors.white.withValues(alpha: 0.12),
                                        child: Text(
                                          '${item.chapIndex + 1}',
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.bold,
                                            color: isActive ? Colors.black : Colors.white70,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          item.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: isActive ? AppColors.lemonGreen : Colors.white,
                                            fontSize: 13,
                                            fontWeight: isActive ? FontWeight.bold : FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
