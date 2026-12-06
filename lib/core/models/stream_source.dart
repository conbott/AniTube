class SubtitleTrack {
  final String label;
  final String file;
  final String kind;
  final bool isDefault;
  final String provider;

  SubtitleTrack({
    required this.label,
    required this.file,
    this.kind = 'captions',
    this.isDefault = false,
    this.provider = 'builtin',
  });

  factory SubtitleTrack.fromJson(Map<String, dynamic> json) {
    return SubtitleTrack(
      label: json['label'] as String? ?? json['lang'] as String? ?? 'English',
      file: json['file'] as String? ??
          json['src'] as String? ??
          json['url'] as String? ??
          '',
      kind: json['kind'] as String? ?? 'captions',
      isDefault: json['default'] as bool? ?? false,
      provider: json['provider'] as String? ?? 'builtin',
    );
  }
}

class SkipInterval {
  final double startSec;
  final double endSec;
  final String type; // 'op' or 'ed'

  const SkipInterval({
    required this.startSec,
    required this.endSec,
    required this.type,
  });

  String get buttonLabel => type == 'ed' ? 'Skip Outro' : 'Skip Intro';

  bool contains(Duration position) {
    final sec = position.inMilliseconds / 1000.0;
    return endSec > startSec && sec >= startSec && sec < endSec - 0.5;
  }
}

class StreamSource {
  final String serverName;
  final String category; // 'sub' or 'dub'
  final String masterUrl;
  final Map<String, String> qualities; // '1080p' -> url, '720p' -> url, etc.
  final List<SubtitleTrack> subtitles;
  final Map<String, String> headers;
  final List<SkipInterval> skipIntervals;

  StreamSource({
    required this.serverName,
    required this.category,
    required this.masterUrl,
    required this.qualities,
    required this.subtitles,
    this.headers = const {},
    this.skipIntervals = const [],
  });

  StreamSource copyWith({
    String? masterUrl,
    Map<String, String>? qualities,
    List<SubtitleTrack>? subtitles,
    Map<String, String>? headers,
    List<SkipInterval>? skipIntervals,
  }) {
    return StreamSource(
      serverName: serverName,
      category: category,
      masterUrl: masterUrl ?? this.masterUrl,
      qualities: qualities ?? this.qualities,
      subtitles: subtitles ?? this.subtitles,
      headers: headers ?? this.headers,
      skipIntervals: skipIntervals ?? this.skipIntervals,
    );
  }

  String get defaultStreamUrl {
    // Prefer masterUrl (auto adaptive HLS) for immediate buffering & smooth bitrate adaptation
    if (qualities.containsKey('auto')) return qualities['auto']!;
    if (masterUrl.isNotEmpty) return masterUrl;
    if (qualities.containsKey('720p')) return qualities['720p']!;
    if (qualities.containsKey('1080p')) return qualities['1080p']!;
    if (qualities.isNotEmpty) return qualities.values.first;
    return masterUrl;
  }
}
