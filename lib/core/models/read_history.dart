import 'manga.dart';

/// Persisted reading progress entry for Manga, Manhwa, Manhua, and Light Novels.
class ReadHistoryItem {
  final String seriesId;
  final String source; // 'comix', 'mangakatana', 'mangaball', 'novel', etc.
  final String type; // 'manga', 'manhwa', 'manhua', 'novel'
  final String title;
  final String coverImage;
  final String seriesUrl;
  final String chapterId;
  final String chapterTitle;
  final double chapterNumber;
  final int chapterIndex;
  final int volumeIndex;
  final String volumeTitle;
  final int pageIndex;
  final int totalPages;
  final DateTime updatedAt;

  const ReadHistoryItem({
    required this.seriesId,
    required this.source,
    this.type = 'manga',
    required this.title,
    required this.coverImage,
    this.seriesUrl = '',
    this.chapterId = '',
    required this.chapterTitle,
    this.chapterNumber = 0.0,
    this.chapterIndex = 0,
    this.volumeIndex = 0,
    this.volumeTitle = '',
    this.pageIndex = 0,
    this.totalPages = 0,
    required this.updatedAt,
  });

  String get historyKey => makeKey(source, seriesId, fallbackTitle: title);

  static String makeKey(
    String source,
    String seriesId, {
    String fallbackTitle = '',
  }) {
    final s = source.trim().toLowerCase();
    final id = seriesId.trim().isNotEmpty ? seriesId.trim() : fallbackTitle.trim().toLowerCase();
    return '$s:$id';
  }

  bool get isNovel => type.toLowerCase() == 'novel' || source.toLowerCase() == 'novel';

  double get progressPercentage {
    if (totalPages <= 0) return 0.0;
    return ((pageIndex + 1) / totalPages).clamp(0.0, 1.0);
  }

  String get progressLabel {
    if (isNovel) {
      final parts = <String>[];
      if (volumeTitle.trim().isNotEmpty) parts.add(volumeTitle.trim());
      if (chapterTitle.trim().isNotEmpty) parts.add(chapterTitle.trim());
      if (totalPages > 0 && pageIndex >= 0) {
        parts.add('p. ${pageIndex + 1}/$totalPages');
      }
      return parts.isNotEmpty ? parts.join(' • ') : 'Last Read';
    }
    final chLabel = chapterNumber > 0
        ? 'Ch. ${chapterNumber == chapterNumber.roundToDouble() ? chapterNumber.toInt() : chapterNumber}'
        : (chapterTitle.trim().isNotEmpty ? chapterTitle.trim() : 'Chapter ${chapterIndex + 1}');
    if (totalPages > 0) {
      return '$chLabel • p. ${pageIndex + 1}/$totalPages';
    }
    return chLabel;
  }

  MangaSummary toSummary() {
    return MangaSummary(
      id: seriesId,
      title: title,
      url: seriesUrl,
      coverImage: coverImage,
      latestChapter: chapterTitle,
      source: source,
      type: type,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'seriesId': seriesId,
      'source': source,
      'type': type,
      'title': title,
      'coverImage': coverImage,
      'seriesUrl': seriesUrl,
      'chapterId': chapterId,
      'chapterTitle': chapterTitle,
      'chapterNumber': chapterNumber,
      'chapterIndex': chapterIndex,
      'volumeIndex': volumeIndex,
      'volumeTitle': volumeTitle,
      'pageIndex': pageIndex,
      'totalPages': totalPages,
      'updatedAt': updatedAt.toUtc().toIso8601String(),
    };
  }

  factory ReadHistoryItem.fromJson(Map<String, dynamic> json) {
    return ReadHistoryItem(
      seriesId: json['seriesId'] as String? ?? '',
      source: json['source'] as String? ?? 'mangakatana',
      type: json['type'] as String? ?? 'manga',
      title: json['title'] as String? ?? '',
      coverImage: json['coverImage'] as String? ?? '',
      seriesUrl: json['seriesUrl'] as String? ?? '',
      chapterId: json['chapterId'] as String? ?? '',
      chapterTitle: json['chapterTitle'] as String? ?? '',
      chapterNumber: (json['chapterNumber'] as num? ?? 0.0).toDouble(),
      chapterIndex: json['chapterIndex'] as int? ?? 0,
      volumeIndex: json['volumeIndex'] as int? ?? 0,
      volumeTitle: json['volumeTitle'] as String? ?? '',
      pageIndex: json['pageIndex'] as int? ?? 0,
      totalPages: json['totalPages'] as int? ?? 0,
      updatedAt: (json['updatedAt'] != null
              ? DateTime.tryParse(json['updatedAt'].toString()) ?? DateTime.now()
              : DateTime.now())
          .toUtc(),
    );
  }
}
