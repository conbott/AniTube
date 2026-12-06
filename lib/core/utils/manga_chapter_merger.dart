import '../models/manga.dart';

/// Utilities for detecting gapped/incomplete chapter lists (e.g. when a primary
/// source drops `cdn_1` chapters) and merging missing chapters cleanly across sources.
class MangaChapterMerger {
  MangaChapterMerger._();

  /// Fixed-point key at 0.01 chapter precision so `.1`, `.2`, `.5` extras stay distinct.
  static int chapterKey(double chapterNumber) => (chapterNumber * 100).round();

  /// Returns true when [chapters] appears truncated, missing early chapters, or
  /// contains large multi-chapter gaps that warrant a cross-source supplement.
  static bool isChapterListIncomplete(
    List<MangaChapter> chapters, {
    MangaSummary? summary,
  }) {
    if (chapters.isEmpty) return true;

    final nums = chapters
        .map((c) => c.chapterNumber)
        .where((n) => n >= 0)
        .toList()
      ..sort();
    if (nums.isEmpty) return false;

    final minCh = nums.first;
    final maxCh = nums.last;

    // Missing early chapters (e.g. starts at Ch. 10.5 or Ch. 59 instead of Ch. 1).
    if (minCh >= 3.0) return true;

    final uniqueInts = nums.map((n) => n.floor()).toSet().toList()..sort();

    // Noticeable internal gap (e.g. jumps from Ch. 61 directly to Ch. 142).
    for (int i = 1; i < uniqueInts.length; i++) {
      if (uniqueInts[i] - uniqueInts[i - 1] >= 5) {
        return true;
      }
    }

    // Sparse coverage relative to highest chapter number (e.g. 15 of 154 chapters).
    if (maxCh >= 6 && uniqueInts.length < (maxCh * 0.65).floor()) {
      return true;
    }

    // Summary advertises a noticeably higher latest chapter than what loaded.
    final latestHint = summary?.latestChapter ?? '';
    final hintMatch = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(latestHint);
    if (hintMatch != null) {
      final hintedMax = double.tryParse(hintMatch.group(1)!) ?? 0;
      if (hintedMax >= maxCh + 5) return true;
    }

    return false;
  }

  /// Merges [supplement] into [primary], keeping all [primary] chapters first
  /// and filling any missing chapter numbers from [supplement], sorted descending.
  static List<MangaChapter> mergeChapters(
    List<MangaChapter> primary,
    List<MangaChapter> supplement,
  ) {
    if (supplement.isEmpty) return primary;
    if (primary.isEmpty) return supplement;

    final seenKeys = <int>{};
    final merged = <MangaChapter>[];

    for (final ch in primary) {
      final key = chapterKey(ch.chapterNumber);
      if (seenKeys.add(key)) {
        merged.add(ch);
      }
    }

    for (final ch in supplement) {
      final key = chapterKey(ch.chapterNumber);
      if (seenKeys.add(key)) {
        merged.add(ch);
      }
    }

    merged.sort((a, b) => b.chapterNumber.compareTo(a.chapterNumber));
    return merged;
  }
}
