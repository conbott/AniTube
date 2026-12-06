class DownloadedEpisode {
  final int animeId;
  final int? malId;
  final String animeTitle;
  final String animeCover;
  final int episodeNumber;
  final String episodeTitle;
  final String quality;
  final String localPath;
  final int fileSizeBytes;
  final DateTime downloadedAt;

  DownloadedEpisode({
    required this.animeId,
    this.malId,
    required this.animeTitle,
    required this.animeCover,
    required this.episodeNumber,
    required this.episodeTitle,
    required this.quality,
    required this.localPath,
    required this.fileSizeBytes,
    required this.downloadedAt,
  });

  String get key => '${animeId}_$episodeNumber';

  String get formattedSize {
    if (fileSizeBytes < 1024 * 1024) {
      return '${(fileSizeBytes / 1024).toStringAsFixed(0)} KB';
    }
    return '${(fileSizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Map<String, dynamic> toJson() {
    return {
      'animeId': animeId,
      'malId': malId,
      'animeTitle': animeTitle,
      'animeCover': animeCover,
      'episodeNumber': episodeNumber,
      'episodeTitle': episodeTitle,
      'quality': quality,
      'localPath': localPath,
      'fileSizeBytes': fileSizeBytes,
      'downloadedAt': downloadedAt.toIso8601String(),
    };
  }

  factory DownloadedEpisode.fromJson(Map<String, dynamic> json) {
    return DownloadedEpisode(
      animeId: json['animeId'] as int? ?? 0,
      malId: json['malId'] as int?,
      animeTitle: json['animeTitle'] as String? ?? '',
      animeCover: json['animeCover'] as String? ?? '',
      episodeNumber: json['episodeNumber'] as int? ?? 1,
      episodeTitle: json['episodeTitle'] as String? ?? 'Episode 1',
      quality: json['quality'] as String? ?? 'HD',
      localPath: json['localPath'] as String? ?? '',
      fileSizeBytes: json['fileSizeBytes'] as int? ?? 0,
      downloadedAt: DateTime.tryParse(json['downloadedAt'] as String? ?? '') ??
          DateTime.now(),
    );
  }
}
