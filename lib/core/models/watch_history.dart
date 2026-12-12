class WatchHistoryItem {
  final int animeId;
  final int? malId;
  final String animeTitle;
  final String animeCover;
  final int episodeNumber;
  final String episodeId;
  final int totalEpisodes;
  final int positionMs;
  final int durationMs;
  final String category; // 'sub' or 'dub'
  final String? mediaSlug; // e.g. 'live_action::onetouchtv::one-piece'
  final String mediaFormat; // 'TV', 'MOVIE', 'LIVE ACTION'
  final DateTime updatedAt;

  WatchHistoryItem({
    required this.animeId,
    this.malId,
    required this.animeTitle,
    required this.animeCover,
    required this.episodeNumber,
    required this.episodeId,
    this.totalEpisodes = 1,
    required this.positionMs,
    required this.durationMs,
    this.category = 'sub',
    this.mediaSlug,
    this.mediaFormat = 'TV',
    required this.updatedAt,
  });

  double get progressPercentage {
    if (durationMs <= 0) return 0.0;
    final p = positionMs / durationMs;
    return p.clamp(0.0, 1.0);
  }

  bool get isCompleted => durationMs > 0 && (positionMs / durationMs) >= 0.94;

  String get formattedRemainingTime {
    final remainingSec = ((durationMs - positionMs) / 1000).round();
    if (remainingSec <= 0) return 'Finished';
    final m = remainingSec ~/ 60;
    return '${m}m left';
  }

  String get historyKey => animeId != 0
      ? '$animeId'
      : (mediaSlug != null && mediaSlug!.trim().isNotEmpty
          ? mediaSlug!.trim()
          : animeTitle.trim().toLowerCase());

  Map<String, dynamic> toJson() {
    return {
      'animeId': animeId,
      'malId': malId,
      'animeTitle': animeTitle,
      'animeCover': animeCover,
      'episodeNumber': episodeNumber,
      'episodeId': episodeId,
      'totalEpisodes': totalEpisodes,
      'positionMs': positionMs,
      'durationMs': durationMs,
      'category': category,
      'mediaSlug': mediaSlug,
      'mediaFormat': mediaFormat,
      'updatedAt': updatedAt.toUtc().toIso8601String(),
    };
  }

  factory WatchHistoryItem.fromJson(Map<String, dynamic> json) {
    return WatchHistoryItem(
      animeId: json['animeId'] as int,
      malId: json['malId'] as int?,
      animeTitle: json['animeTitle'] as String? ?? '',
      animeCover: json['animeCover'] as String? ?? '',
      episodeNumber: json['episodeNumber'] as int? ?? 1,
      episodeId: json['episodeId'] as String? ?? '',
      totalEpisodes: json['totalEpisodes'] as int? ?? 1,
      positionMs: json['positionMs'] as int? ?? 0,
      durationMs: json['durationMs'] as int? ?? 0,
      category: json['category'] as String? ?? 'sub',
      mediaSlug: json['mediaSlug'] as String?,
      mediaFormat: json['mediaFormat'] as String? ?? 'TV',
      updatedAt: (json['updatedAt'] != null
              ? DateTime.tryParse(json['updatedAt'].toString()) ?? DateTime.now()
              : DateTime.now())
          .toUtc(),
    );
  }
}
