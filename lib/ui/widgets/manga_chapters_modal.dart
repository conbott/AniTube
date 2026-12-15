import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/manga.dart';
import '../../providers/history_provider.dart';

/// Utilities for resolving chapter sources, dates, formatting, and source-locked stepping.
class MangaChapterSourceUtils {
  MangaChapterSourceUtils._();

  static String displaySourceName(String raw) {
    final s = raw.trim().toLowerCase();
    return switch (s) {
      'mangadex' => 'MangaDex',
      'mangakatana' => 'MangaKatana',
      'mangaball' => 'MangaBall',
      'mgeko' => 'MGeko',
      'xcomic' => 'XComic',
      'comix' => 'Comix',
      'ehentai' => 'E-Hentai',
      'nhentai' => 'nHentai',
      'hitomi' => 'Hitomi',
      _ => raw.trim().isEmpty
          ? 'Unknown'
          : raw.trim()[0].toUpperCase() + raw.trim().substring(1),
    };
  }

  static String resolveSourceLabel(
    MangaChapter chapter, {
    String fallbackSource = '',
  }) {
    final explicit = chapter.source?.trim() ?? '';
    if (explicit.isNotEmpty) {
      return displaySourceName(explicit);
    }

    final url = chapter.url.toLowerCase();
    if (url.startsWith('ehpages::') || url.contains('e-hentai.org')) {
      return 'E-Hentai';
    }
    if (url.startsWith('nhpages::') || url.contains('nhentai.net')) {
      return 'nHentai';
    }
    if (url.startsWith('htpages::') || url.contains('hitomi.la')) {
      return 'Hitomi';
    }
    if (url.contains('mangadex.org')) return 'MangaDex';
    if (url.contains('mangakatana.com')) return 'MangaKatana';
    if (url.contains('mangaball.net') || url.contains('mangaball.com')) {
      return 'MangaBall';
    }
    if (url.contains('mgeko.cc')) return 'MGeko';
    if (url.contains('xcomic.me')) return 'XComic';
    if (url.contains('comix.to')) return 'Comix';

    if (fallbackSource.trim().isNotEmpty) {
      return displaySourceName(fallbackSource);
    }
    final grp = chapter.groupName?.trim() ?? '';
    if (grp.isNotEmpty) return grp;
    return 'Unknown';
  }

  static String formatChapterNumber(double num) {
    if (num <= 0) return '0';
    return num == num.roundToDouble() ? '${num.toInt()}' : '$num';
  }

  static DateTime parseUploadDate(String? raw, {DateTime? now}) {
    final epoch = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    if (raw == null) return epoch;
    final text = raw.trim();
    if (text.isEmpty) return epoch;

    final iso = DateTime.tryParse(text);
    if (iso != null) return iso.toUtc();

    final slashMatch = RegExp(r'^(\d{4})/(\d{1,2})/(\d{1,2})').firstMatch(text);
    if (slashMatch != null) {
      final y = int.tryParse(slashMatch.group(1)!);
      final m = int.tryParse(slashMatch.group(2)!);
      final d = int.tryParse(slashMatch.group(3)!);
      if (y != null && m != null && d != null) {
        return DateTime.utc(y, m, d);
      }
    }

    const months = {
      'jan': 1,
      'january': 1,
      'feb': 2,
      'february': 2,
      'mar': 3,
      'march': 3,
      'apr': 4,
      'april': 4,
      'may': 5,
      'jun': 6,
      'june': 6,
      'jul': 7,
      'july': 7,
      'aug': 8,
      'august': 8,
      'sep': 9,
      'sept': 9,
      'september': 9,
      'oct': 10,
      'october': 10,
      'nov': 11,
      'november': 11,
      'dec': 12,
      'december': 12,
    };

    final mdy = RegExp(r'^([A-Za-z]+)\s+(\d{1,2}),?\s+(\d{4})').firstMatch(text);
    if (mdy != null) {
      final mon = months[mdy.group(1)!.toLowerCase()];
      final day = int.tryParse(mdy.group(2)!);
      final yr = int.tryParse(mdy.group(3)!);
      if (mon != null && day != null && yr != null) {
        return DateTime.utc(yr, mon, day);
      }
    }

    final dmy = RegExp(r'^(\d{1,2})\s+([A-Za-z]+)\s+(\d{4})').firstMatch(text);
    if (dmy != null) {
      final day = int.tryParse(dmy.group(1)!);
      final mon = months[dmy.group(2)!.toLowerCase()];
      final yr = int.tryParse(dmy.group(3)!);
      if (mon != null && day != null && yr != null) {
        return DateTime.utc(yr, mon, day);
      }
    }

    final refNow = (now ?? DateTime.now()).toUtc();
    final lower = text.toLowerCase();
    if (lower == 'just now' || lower == 'today') {
      return refNow;
    }
    if (lower == 'yesterday') {
      return refNow.subtract(const Duration(days: 1));
    }

    final rel = RegExp(
      r'^(\d+)\s+(sec|second|min|minute|hour|day|week|month|year)s?\s+ago$',
    ).firstMatch(lower);
    if (rel != null) {
      final qty = int.tryParse(rel.group(1)!) ?? 0;
      final unit = rel.group(2)!;
      return switch (unit) {
        'sec' || 'second' => refNow.subtract(Duration(seconds: qty)),
        'min' || 'minute' => refNow.subtract(Duration(minutes: qty)),
        'hour' => refNow.subtract(Duration(hours: qty)),
        'day' => refNow.subtract(Duration(days: qty)),
        'week' => refNow.subtract(Duration(days: qty * 7)),
        'month' => refNow.subtract(Duration(days: qty * 30)),
        'year' => refNow.subtract(Duration(days: qty * 365)),
        _ => epoch,
      };
    }

    return epoch;
  }

  /// Finds the previous (`delta = -1`) or next (`delta = +1`) chapter index in [chapters].
  /// When [lockToCurrentSource] is true, skips chapters from other sources.
  static int? findAdjacentChapterIndex({
    required List<MangaChapter> chapters,
    required int currentIndex,
    required int delta,
    required bool lockToCurrentSource,
    required String fallbackSource,
  }) {
    if (chapters.isEmpty || currentIndex < 0 || currentIndex >= chapters.length) {
      return null;
    }
    if (delta == 0) return currentIndex;
    if (!lockToCurrentSource) {
      final next = currentIndex + delta;
      return (next >= 0 && next < chapters.length) ? next : null;
    }
    final activeSource = resolveSourceLabel(
      chapters[currentIndex],
      fallbackSource: fallbackSource,
    );
    for (int i = currentIndex + delta; i >= 0 && i < chapters.length; i += delta) {
      if (resolveSourceLabel(chapters[i], fallbackSource: fallbackSource) == activeSource) {
        return i;
      }
    }
    return null;
  }

  /// Computes 1-based position and total count, respecting [lockToCurrentSource].
  static ({int position, int total}) scopedPosition({
    required List<MangaChapter> chapters,
    required int currentIndex,
    required bool lockToCurrentSource,
    required String fallbackSource,
  }) {
    if (chapters.isEmpty || currentIndex < 0 || currentIndex >= chapters.length) {
      return (position: 0, total: 0);
    }
    if (!lockToCurrentSource) {
      return (position: currentIndex + 1, total: chapters.length);
    }
    final activeSource = resolveSourceLabel(
      chapters[currentIndex],
      fallbackSource: fallbackSource,
    );
    int pos = 0;
    int total = 0;
    for (int i = 0; i < chapters.length; i++) {
      if (resolveSourceLabel(chapters[i], fallbackSource: fallbackSource) == activeSource) {
        total++;
        if (i == currentIndex) pos = total;
      }
    }
    return (position: pos, total: total);
  }
}

enum MangaChapterSortField { chapter, date }

/// Opens the floating dark-glass `Chapters` modal dialog and returns the selected
/// chapter index in [chapters], or `null` if dismissed.
Future<int?> showMangaChaptersModal({
  required BuildContext context,
  required List<MangaChapter> chapters,
  required int currentIndex,
  required String fallbackSource,
  required String seriesId,
  required String seriesTitle,
  required bool lockToCurrentSource,
  required ValueChanged<bool> onLockToSourceChanged,
  HistoryProvider? historyProvider,
}) {
  return showGeneralDialog<int>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Chapters',
    barrierColor: Colors.black.withValues(alpha: 0.65),
    transitionDuration: const Duration(milliseconds: 200),
    pageBuilder: (dialogCtx, _, _) {
      return MangaChaptersModalDialog(
        chapters: chapters,
        currentIndex: currentIndex,
        fallbackSource: fallbackSource,
        seriesId: seriesId,
        seriesTitle: seriesTitle,
        initialLockToCurrentSource: lockToCurrentSource,
        onLockToSourceChanged: onLockToSourceChanged,
        historyProvider: historyProvider,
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

class MangaChaptersModalDialog extends StatefulWidget {
  final List<MangaChapter> chapters;
  final int currentIndex;
  final String fallbackSource;
  final String seriesId;
  final String seriesTitle;
  final bool initialLockToCurrentSource;
  final ValueChanged<bool> onLockToSourceChanged;
  final HistoryProvider? historyProvider;

  const MangaChaptersModalDialog({
    super.key,
    required this.chapters,
    required this.currentIndex,
    required this.fallbackSource,
    required this.seriesId,
    required this.seriesTitle,
    required this.initialLockToCurrentSource,
    required this.onLockToSourceChanged,
    this.historyProvider,
  });

  @override
  State<MangaChaptersModalDialog> createState() => _MangaChaptersModalDialogState();
}

class _MangaChaptersModalDialogState extends State<MangaChaptersModalDialog> {
  static const String _allSourcesValue = '__all__';
  static const double _itemExtent = 66.0;

  final TextEditingController _searchController = TextEditingController();
  final ScrollController _listController = ScrollController();

  String _searchQuery = '';
  String _selectedSource = _allSourcesValue;
  MangaChapterSortField _sortField = MangaChapterSortField.chapter;
  bool _sortDescending = true;
  late bool _lockToSource;
  late List<String> _availableSources;

  @override
  void initState() {
    super.initState();
    _lockToSource = widget.initialLockToCurrentSource;
    final sourcesSet = <String>{};
    for (final ch in widget.chapters) {
      sourcesSet.add(
        MangaChapterSourceUtils.resolveSourceLabel(
          ch,
          fallbackSource: widget.fallbackSource,
        ),
      );
    }
    _availableSources = sourcesSet.toList()..sort();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToActiveChapter();
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    _listController.dispose();
    super.dispose();
  }

  List<({int originalIndex, MangaChapter chapter, String sourceLabel})> _buildVisibleItems() {
    final q = _searchQuery.trim().toLowerCase();
    final items = <({int originalIndex, MangaChapter chapter, String sourceLabel})>[];

    for (int i = 0; i < widget.chapters.length; i++) {
      final ch = widget.chapters[i];
      final src = MangaChapterSourceUtils.resolveSourceLabel(
        ch,
        fallbackSource: widget.fallbackSource,
      );
      if (_selectedSource != _allSourcesValue && src != _selectedSource) {
        continue;
      }
      if (q.isNotEmpty) {
        final numStr = MangaChapterSourceUtils.formatChapterNumber(ch.chapterNumber);
        final matches = ch.title.toLowerCase().contains(q) ||
            numStr.toLowerCase().contains(q) ||
            ch.chapterNumber.toString().contains(q) ||
            src.toLowerCase().contains(q);
        if (!matches) continue;
      }
      items.add((originalIndex: i, chapter: ch, sourceLabel: src));
    }

    items.sort((a, b) {
      int cmp;
      if (_sortField == MangaChapterSortField.date) {
        final da = MangaChapterSourceUtils.parseUploadDate(a.chapter.uploadDate);
        final db = MangaChapterSourceUtils.parseUploadDate(b.chapter.uploadDate);
        cmp = da.compareTo(db);
        if (cmp == 0) {
          cmp = a.chapter.chapterNumber.compareTo(b.chapter.chapterNumber);
        }
      } else {
        cmp = a.chapter.chapterNumber.compareTo(b.chapter.chapterNumber);
        if (cmp == 0) {
          cmp = a.originalIndex.compareTo(b.originalIndex);
        }
      }
      return _sortDescending ? -cmp : cmp;
    });

    return items;
  }

  void _scrollToActiveChapter() {
    if (!mounted || !_listController.hasClients) return;
    final items = _buildVisibleItems();
    final activeRowIdx = items.indexWhere((e) => e.originalIndex == widget.currentIndex);
    if (activeRowIdx < 0) return;

    final viewportHeight = _listController.position.viewportDimension;
    final rawOffset = (activeRowIdx * _itemExtent) - (viewportHeight / 2) + (_itemExtent / 2);
    final clamped = rawOffset.clamp(0.0, _listController.position.maxScrollExtent);
    _listController.jumpTo(clamped);
  }

  bool _isChapterRead(MangaChapter ch) {
    final hist = widget.historyProvider;
    if (hist == null) return false;
    return hist.isChapterRead(
      source: widget.fallbackSource,
      seriesId: widget.seriesId,
      fallbackTitle: widget.seriesTitle,
      chapterId: ch.id,
      chapterUrl: ch.url,
      chapterNumber: ch.chapterNumber,
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final isMobile = size.width < 600;
    final dialogWidth = isMobile
        ? size.width * 0.92
        : math.min(420.0, size.width * 0.92);
    final dialogMaxHeight = math.min(620.0, size.height * 0.84);
    final items = _buildVisibleItems();

    return Center(
      child: Material(
        color: Colors.transparent,
        child: Container(
          key: const ValueKey('manga_chapters_modal'),
          width: dialogWidth,
          constraints: BoxConstraints(maxHeight: dialogMaxHeight),
          decoration: BoxDecoration(
            color: const Color(0xFF14171F),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.12),
              width: 1,
            ),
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
              // Header: "Chapters" + Close (X)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 8, 8),
                child: Row(
                  children: [
                    const Text(
                      'Chapters',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: AppColors.lemonGreen.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        '${items.length}',
                        style: const TextStyle(
                          color: AppColors.lemonGreen,
                          fontSize: 11.5,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      key: const ValueKey('chapters_modal_close'),
                      tooltip: 'Close',
                      icon: const Icon(Icons.close_rounded, color: Colors.white70, size: 20),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),

              // Filter Row: Search Input + Source Dropdown
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 38,
                        child: TextField(
                          key: const ValueKey('chapters_modal_search'),
                          controller: _searchController,
                          style: const TextStyle(color: Colors.white, fontSize: 13),
                          decoration: InputDecoration(
                            hintText: 'Search chapter...',
                            hintStyle: const TextStyle(color: Colors.white38, fontSize: 12.5),
                            prefixIcon: const Icon(Icons.search_rounded, size: 17, color: Colors.white54),
                            suffixIcon: _searchQuery.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.clear_rounded, size: 16, color: Colors.white54),
                                    onPressed: () {
                                      _searchController.clear();
                                      setState(() => _searchQuery = '');
                                    },
                                  )
                                : null,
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
                          onChanged: (v) => setState(() => _searchQuery = v),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      height: 38,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.06),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          key: const ValueKey('chapters_modal_source_dropdown'),
                          value: _availableSources.contains(_selectedSource)
                              ? _selectedSource
                              : _allSourcesValue,
                          dropdownColor: const Color(0xFF1D202B),
                          iconEnabledColor: Colors.white70,
                          style: const TextStyle(color: Colors.white, fontSize: 12.5),
                          items: [
                            const DropdownMenuItem<String>(
                              value: _allSourcesValue,
                              child: Text('All sources'),
                            ),
                            ..._availableSources.map(
                              (src) => DropdownMenuItem<String>(
                                value: src,
                                child: Text(src),
                              ),
                            ),
                          ],
                          onChanged: (val) {
                            if (val == null) return;
                            setState(() => _selectedSource = val);
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // Sort Segmented Bar: Chapter (desc/asc) & Date
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: _SortSegmentButton(
                        key: const ValueKey('chapters_sort_chapter'),
                        label: 'Chapter',
                        isSelected: _sortField == MangaChapterSortField.chapter,
                        isDescending: _sortDescending,
                        onTap: () {
                          setState(() {
                            if (_sortField == MangaChapterSortField.chapter) {
                              _sortDescending = !_sortDescending;
                            } else {
                              _sortField = MangaChapterSortField.chapter;
                              _sortDescending = true;
                            }
                          });
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _SortSegmentButton(
                        key: const ValueKey('chapters_sort_date'),
                        label: 'Date',
                        isSelected: _sortField == MangaChapterSortField.date,
                        isDescending: _sortDescending,
                        onTap: () {
                          setState(() {
                            if (_sortField == MangaChapterSortField.date) {
                              _sortDescending = !_sortDescending;
                            } else {
                              _sortField = MangaChapterSortField.date;
                              _sortDescending = true;
                            }
                          });
                        },
                      ),
                    ),
                  ],
                ),
              ),

              // Checkbox: Lock to this source when prev, next chap
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: InkWell(
                  key: const ValueKey('chapters_lock_source_row'),
                  borderRadius: BorderRadius.circular(8),
                  onTap: () {
                    final next = !_lockToSource;
                    setState(() => _lockToSource = next);
                    widget.onLockToSourceChanged(next);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 22,
                          height: 22,
                          child: Checkbox(
                            key: const ValueKey('chapters_lock_source_checkbox'),
                            value: _lockToSource,
                            activeColor: AppColors.lemonGreen,
                            checkColor: Colors.black,
                            side: const BorderSide(color: Colors.white54, width: 1.5),
                            onChanged: (val) {
                              final next = val ?? false;
                              setState(() => _lockToSource = next);
                              widget.onLockToSourceChanged(next);
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Lock to this source when prev, next chap',
                            style: TextStyle(color: Colors.white70, fontSize: 12.5),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),

              // Virtualized Chapter ListView.builder
              Flexible(
                child: items.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.symmetric(vertical: 36, horizontal: 16),
                        child: Center(
                          child: Text(
                            'No matching chapters found.',
                            style: TextStyle(color: Colors.white54, fontSize: 13),
                          ),
                        ),
                      )
                    : ListView.builder(
                        key: const ValueKey('chapters_modal_list'),
                        controller: _listController,
                        shrinkWrap: true,
                        itemExtent: _itemExtent,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        itemCount: items.length,
                        itemBuilder: (ctx, idx) {
                          final entry = items[idx];
                          final ch = entry.chapter;
                          final isActive = entry.originalIndex == widget.currentIndex;
                          final isRead = !isActive && _isChapterRead(ch);

                          final chLabel = ch.title.trim().isNotEmpty
                              ? ch.title.trim()
                              : 'Ch. ${MangaChapterSourceUtils.formatChapterNumber(ch.chapterNumber)}';
                          final subParts = <String>[
                            entry.sourceLabel,
                            if (ch.groupName != null &&
                                ch.groupName!.trim().isNotEmpty &&
                                ch.groupName!.trim().toLowerCase() !=
                                    entry.sourceLabel.toLowerCase())
                              ch.groupName!.trim(),
                            if (ch.uploadDate != null && ch.uploadDate!.trim().isNotEmpty)
                              ch.uploadDate!.trim(),
                          ];

                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Opacity(
                              opacity: isRead ? 0.48 : 1.0,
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
                                    width: isActive ? 1.2 : 0.8,
                                  ),
                                ),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(10),
                                  onTap: () => Navigator.of(context).pop(entry.originalIndex),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Column(
                                            mainAxisAlignment: MainAxisAlignment.center,
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                chLabel,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  color: isActive
                                                      ? AppColors.lemonGreen
                                                      : Colors.white,
                                                  fontSize: 13.5,
                                                  fontWeight: isActive
                                                      ? FontWeight.bold
                                                      : FontWeight.w600,
                                                ),
                                              ),
                                              const SizedBox(height: 2),
                                              Text(
                                                subParts.join(' • '),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  color: isActive
                                                      ? AppColors.lemonGreen.withValues(alpha: 0.85)
                                                      : Colors.white54,
                                                  fontSize: 11.5,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        if (isActive)
                                          const Icon(
                                            Icons.play_arrow_rounded,
                                            color: AppColors.lemonGreen,
                                            size: 18,
                                          )
                                        else if (isRead)
                                          const Icon(
                                            Icons.check_circle_outline_rounded,
                                            color: Colors.white54,
                                            size: 16,
                                          )
                                        else
                                          const Icon(
                                            Icons.chevron_right_rounded,
                                            color: Colors.white38,
                                            size: 18,
                                          ),
                                      ],
                                    ),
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

class _SortSegmentButton extends StatelessWidget {
  final String label;
  final bool isSelected;
  final bool isDescending;
  final VoidCallback onTap;

  const _SortSegmentButton({
    super.key,
    required this.label,
    required this.isSelected,
    required this.isDescending,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: isSelected
          ? AppColors.lemonGreen.withValues(alpha: 0.16)
          : Colors.white.withValues(alpha: 0.05),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(9),
        side: BorderSide(
          color: isSelected
              ? AppColors.lemonGreen.withValues(alpha: 0.7)
              : Colors.white.withValues(alpha: 0.10),
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: isSelected ? AppColors.lemonGreen : Colors.white70,
                  fontSize: 12.5,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                ),
              ),
              if (isSelected) ...[
                const SizedBox(width: 4),
                Icon(
                  isDescending
                      ? Icons.arrow_downward_rounded
                      : Icons.arrow_upward_rounded,
                  size: 14,
                  color: AppColors.lemonGreen,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
