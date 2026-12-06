import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/manga.dart';
import '../../core/services/epub_reader_service.dart';
import '../../core/services/novel_service.dart';
import '../../providers/history_provider.dart';

/// Volume-aware Light Novel & Web Novel Reader supporting EPUB volumes
/// (Bunkobon & Cyrisia) as well as streamed web chapters (AnimeAnyway & Cyrisia).
class NovelReaderScreen extends StatefulWidget {
  final String seriesTitle;
  final List<NovelVolume> volumes;
  final int initialVolumeIndex;
  final int initialChapterIndex;
  final MangaSummary? seriesSummary;
  final UnifiedNovelService? novelService;

  const NovelReaderScreen({
    super.key,
    required this.seriesTitle,
    required this.volumes,
    this.initialVolumeIndex = 0,
    this.initialChapterIndex = 0,
    this.seriesSummary,
    this.novelService,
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
  bool _isLoading = true;
  String? _error;

  // For EPUB-backed volumes, all chapters in the volume are parsed once cleanly.
  List<EpubChapterSection> _epubSections = const [];
  // For chapter-URL volumes (AnimeAnyway / Cyrisia txt), currently loaded chapter content:
  EpubChapterSection? _webSection;

  double _fontSize = 17.5;
  int _paperTheme = 0; // 0 = OLED Dark, 1 = Warm Sepia, 2 = Light Paper

  @override
  void initState() {
    super.initState();
    _service = widget.novelService ?? UnifiedNovelService();
    _volIndex = widget.initialVolumeIndex.clamp(0, (widget.volumes.length - 1).clamp(0, 9999));
    _chapIndex = widget.initialChapterIndex.clamp(0, 9999);
    _loadVolumeAndChapter();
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
    _recordReadProgress();
    _scrollController.dispose();
    _focusNode.dispose();
    super.dispose();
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
      if (vol.isEpubBacked) {
        if (reloadVolume || _epubSections.isEmpty) {
          final parsed = await _service.loadVolumeChapters(vol);
          if (!mounted) return;
          _epubSections = parsed;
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
    if (idx < 0) {
      if (_volIndex + 1 < widget.volumes.length) {
        // Note: volumes are ordered newest-first, so previous older volume is +1 if sorted desc,
        // OR let user jump via TOC/buttons cleanly.
      }
      return;
    }
    if (idx >= _chapterCount) return;
    setState(() => _chapIndex = idx);
    _loadVolumeAndChapter(reloadVolume: false);
  }

  void _openVolume(int nextVolIdx) {
    if (nextVolIdx < 0 || nextVolIdx >= widget.volumes.length) return;
    setState(() {
      _volIndex = nextVolIdx;
      _chapIndex = 0;
      _epubSections = const [];
      _webSection = null;
    });
    _loadVolumeAndChapter(reloadVolume: true);
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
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

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKey,
      child: Scaffold(
        backgroundColor: bgColor,
        appBar: AppBar(
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.seriesTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
              ),
              Text(
                '${_currentVolume.title} • ${_currentVolume.sourceBadge}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11, color: AppColors.lemonGreen),
              ),
            ],
          ),
          actions: [
            IconButton(
              tooltip: 'Decrease font',
              icon: const Icon(Icons.text_decrease_rounded, size: 20),
              onPressed: () => setState(() => _fontSize = (_fontSize - 1.5).clamp(13.0, 26.0)),
            ),
            IconButton(
              tooltip: 'Increase font',
              icon: const Icon(Icons.text_increase_rounded, size: 20),
              onPressed: () => setState(() => _fontSize = (_fontSize + 1.5).clamp(13.0, 26.0)),
            ),
            PopupMenuButton<int>(
              tooltip: 'Paper theme',
              icon: const Icon(Icons.palette_outlined, size: 20),
              initialValue: _paperTheme,
              onSelected: (v) => setState(() => _paperTheme = v),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 0, child: Text('Dark (OLED)')),
                PopupMenuItem(value: 1, child: Text('Warm Sepia')),
                PopupMenuItem(value: 2, child: Text('Light Paper')),
              ],
            ),
            if (_chapterCount > 0)
              IconButton(
                tooltip: 'Volume Chapters ($_chapterCount)',
                icon: const Icon(Icons.list_alt_rounded),
                onPressed: () => _showTocSheet(context),
              ),
          ],
        ),
        body: _isLoading
            ? Center(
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
            : _error != null
                ? Center(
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
                : activeSection == null
                    ? Center(child: Text('Empty section', style: TextStyle(color: textColor)))
                    : SelectionArea(
                        child: ListView(
                          controller: _scrollController,
                          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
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
                                      'Section ${_chapIndex + 1} of $_chapterCount • ${_currentVolume.title}',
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
    );
  }

  void _showTocSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => ListView.builder(
        itemCount: _chapterCount,
        itemBuilder: (c, idx) {
          final title = _currentVolume.isEpubBacked
              ? _epubSections[idx].title
              : _currentVolume.chapters[idx].title;
          final isSel = idx == _chapIndex;
          return ListTile(
            leading: CircleAvatar(
              radius: 13,
              backgroundColor: isSel ? AppColors.lemonGreen : Colors.grey.withValues(alpha: 0.2),
              child: Text(
                '${idx + 1}',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: isSel ? Colors.black : null,
                ),
              ),
            ),
            title: Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: isSel ? FontWeight.bold : FontWeight.normal,
                color: isSel ? AppColors.lemonGreen : null,
              ),
            ),
            onTap: () {
              Navigator.pop(ctx);
              _goToChapter(idx);
            },
          );
        },
      ),
    );
  }

  void _showVolumeSwitcher(BuildContext context) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => ListView.builder(
        itemCount: widget.volumes.length,
        itemBuilder: (c, idx) {
          final v = widget.volumes[idx];
          final isSel = idx == _volIndex;
          return ListTile(
            title: Text(
              v.title,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: isSel ? AppColors.lemonGreen : null,
              ),
            ),
            subtitle: Text(v.sourceBadge, style: const TextStyle(fontSize: 11.5)),
            trailing: isSel ? const Icon(Icons.check, color: AppColors.lemonGreen) : null,
            onTap: () {
              Navigator.pop(ctx);
              _openVolume(idx);
            },
          );
        },
      ),
    );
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
