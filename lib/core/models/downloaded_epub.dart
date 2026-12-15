class DownloadedEpub {
  final String volumeId;
  final String seriesId;
  final String seriesTitle;
  final String volumeTitle;
  final String coverImage;
  final String sourceBadge;
  final double? volumeNumber;
  final String localPath;
  final String displayPath;
  final int fileSizeBytes;
  final DateTime downloadedAt;

  DownloadedEpub({
    required this.volumeId,
    required this.seriesId,
    required this.seriesTitle,
    required this.volumeTitle,
    required this.coverImage,
    required this.sourceBadge,
    this.volumeNumber,
    required this.localPath,
    String? displayPath,
    required this.fileSizeBytes,
    required this.downloadedAt,
  }) : displayPath =
            (displayPath != null && displayPath.isNotEmpty) ? displayPath : localPath;

  String get filePath => localPath;

  String get formattedSize {
    if (fileSizeBytes < 1024 * 1024) {
      return '${(fileSizeBytes / 1024).clamp(1, 9999).toStringAsFixed(0)} KB';
    }
    return '${(fileSizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Map<String, dynamic> toJson() {
    return {
      'volumeId': volumeId,
      'seriesId': seriesId,
      'seriesTitle': seriesTitle,
      'volumeTitle': volumeTitle,
      'coverImage': coverImage,
      'sourceBadge': sourceBadge,
      'volumeNumber': volumeNumber,
      'localPath': localPath,
      'filePath': localPath,
      'displayPath': displayPath,
      'fileSizeBytes': fileSizeBytes,
      'downloadedAt': downloadedAt.toIso8601String(),
    };
  }

  factory DownloadedEpub.fromJson(Map<String, dynamic> json) {
    final path = (json['filePath'] as String? ?? json['localPath'] as String? ?? '');
    final disp = json['displayPath'] as String?;
    return DownloadedEpub(
      volumeId: json['volumeId'] as String? ?? '',
      seriesId: json['seriesId'] as String? ?? '',
      seriesTitle: json['seriesTitle'] as String? ?? '',
      volumeTitle: json['volumeTitle'] as String? ?? '',
      coverImage: json['coverImage'] as String? ?? '',
      sourceBadge: json['sourceBadge'] as String? ?? 'Offline EPUB',
      volumeNumber: (json['volumeNumber'] as num?)?.toDouble(),
      localPath: path,
      displayPath: (disp != null && disp.isNotEmpty) ? disp : path,
      fileSizeBytes: json['fileSizeBytes'] as int? ?? 0,
      downloadedAt: DateTime.tryParse(json['downloadedAt'] as String? ?? '') ??
          DateTime.now(),
    );
  }
}
