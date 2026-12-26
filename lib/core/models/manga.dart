class ScanlationGroup {
  final int id;
  final String name;
  final String? slug;

  const ScanlationGroup({
    required this.id,
    required this.name,
    this.slug,
  });

  factory ScanlationGroup.fromJson(Map<String, dynamic> json) {
    return ScanlationGroup(
      id: json['id'] as int? ?? 0,
      name: (json['name'] as String?)?.trim().isNotEmpty == true
          ? (json['name'] as String).trim()
          : 'Unknown Group',
      slug: json['slug'] as String?,
    );
  }
}

class MangaChapter {
  final String id;
  final String title;
  final String url;
  final double chapterNumber;
  final int? volume;
  final String? uploadDate;
  final int? groupId;
  final String? groupName;
  final String language;
  final String? source;

  const MangaChapter({
    this.id = '',
    required this.title,
    required this.url,
    required this.chapterNumber,
    this.volume,
    this.uploadDate,
    this.groupId,
    this.groupName,
    this.language = 'en',
    this.source,
  });
}

class MangaPageItem {
  final String url;
  final int? width;
  final int? height;

  const MangaPageItem({
    required this.url,
    this.width,
    this.height,
  });

  double? get aspectRatio =>
      (width != null && height != null && width! > 0 && height! > 0)
          ? (width! / height!)
          : null;
}

class MangaSummary {
  final String id;
  final String title;
  final String url;
  final String coverImage;
  final String latestChapter;
  final String latestChapterUrl;
  final String status;
  final String source; // 'mangadex', 'mangakatana', 'mangaball', 'xcomic', 'mgeko', 'comix', etc.
  final List<String> altTitles;
  final List<String> authors;
  final String type; // 'manga', 'manhwa', 'manhua', 'other'
  final int? year;
  final double? rating;
  final int? anilistId;
  final int? malId;
  final double? malScore;
  final int? followsTotal;
  final String? updatedAt;
  final bool isNsfw;
  final Map<String, String> sourceIds;
  final Map<String, String> sourceUrls;

  const MangaSummary({
    required this.id,
    required this.title,
    required this.url,
    required this.coverImage,
    this.latestChapter = '',
    this.latestChapterUrl = '',
    this.status = 'Unknown',
    this.source = 'mangakatana',
    this.altTitles = const [],
    this.authors = const [],
    this.type = 'manga',
    this.year,
    this.rating,
    this.anilistId,
    this.malId,
    this.malScore,
    this.followsTotal,
    this.updatedAt,
    this.isNsfw = false,
    this.sourceIds = const {},
    this.sourceUrls = const {},
  });

  String get displayType => type.isEmpty ? 'Manga' : type[0].toUpperCase() + type.substring(1);

  Map<String, String> get effectiveSourceIds => {
        ...sourceIds,
        if (source.isNotEmpty && id.isNotEmpty) source: id,
      };

  Map<String, String> get effectiveSourceUrls => {
        ...sourceUrls,
        if (source.isNotEmpty && url.isNotEmpty) source: url,
      };

  MangaSummary copyWith({
    String? id,
    String? title,
    String? url,
    String? coverImage,
    String? latestChapter,
    String? latestChapterUrl,
    String? status,
    String? source,
    List<String>? altTitles,
    List<String>? authors,
    String? type,
    int? year,
    double? rating,
    int? anilistId,
    int? malId,
    double? malScore,
    int? followsTotal,
    String? updatedAt,
    bool? isNsfw,
    Map<String, String>? sourceIds,
    Map<String, String>? sourceUrls,
  }) {
    return MangaSummary(
      id: id ?? this.id,
      title: title ?? this.title,
      url: url ?? this.url,
      coverImage: coverImage ?? this.coverImage,
      latestChapter: latestChapter ?? this.latestChapter,
      latestChapterUrl: latestChapterUrl ?? this.latestChapterUrl,
      status: status ?? this.status,
      source: source ?? this.source,
      altTitles: altTitles ?? this.altTitles,
      authors: authors ?? this.authors,
      type: type ?? this.type,
      year: year ?? this.year,
      rating: rating ?? this.rating,
      anilistId: anilistId ?? this.anilistId,
      malId: malId ?? this.malId,
      malScore: malScore ?? this.malScore,
      followsTotal: followsTotal ?? this.followsTotal,
      updatedAt: updatedAt ?? this.updatedAt,
      isNsfw: isNsfw ?? this.isNsfw,
      sourceIds: sourceIds ?? this.sourceIds,
      sourceUrls: sourceUrls ?? this.sourceUrls,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'title': title,
      'url': url,
      'coverImage': coverImage,
      'latestChapter': latestChapter,
      'latestChapterUrl': latestChapterUrl,
      'status': status,
      'source': source,
      'altTitles': altTitles,
      'authors': authors,
      'type': type,
      'year': year,
      'rating': rating,
      if (anilistId != null) 'anilistId': anilistId,
      'malId': malId,
      'malScore': malScore,
      'followsTotal': followsTotal,
      'updatedAt': updatedAt,
      'isNsfw': isNsfw,
      if (sourceIds.isNotEmpty) 'sourceIds': sourceIds,
      if (sourceUrls.isNotEmpty) 'sourceUrls': sourceUrls,
    };
  }

  factory MangaSummary.fromJson(Map<String, dynamic> json) {
    return MangaSummary(
      id: json['id'] as String? ?? '',
      title: json['title'] as String? ?? '',
      url: json['url'] as String? ?? '',
      coverImage: json['coverImage'] as String? ?? '',
      latestChapter: json['latestChapter'] as String? ?? '',
      latestChapterUrl: json['latestChapterUrl'] as String? ?? '',
      status: json['status'] as String? ?? 'Unknown',
      source: json['source'] as String? ?? 'mangakatana',
      altTitles: (json['altTitles'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? const [],
      authors: (json['authors'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? const [],
      type: json['type'] as String? ?? 'manga',
      year: json['year'] as int?,
      rating: (json['rating'] as num?)?.toDouble(),
      anilistId: (json['anilistId'] as num?)?.toInt(),
      malId: json['malId'] as int?,
      malScore: (json['malScore'] as num?)?.toDouble(),
      followsTotal: json['followsTotal'] as int?,
      updatedAt: json['updatedAt'] as String?,
      isNsfw: json['isNsfw'] as bool? ?? false,
      sourceIds: (json['sourceIds'] as Map?)?.map(
            (k, v) => MapEntry(k.toString(), v.toString()),
          ) ??
          const {},
      sourceUrls: (json['sourceUrls'] as Map?)?.map(
            (k, v) => MapEntry(k.toString(), v.toString()),
          ) ??
          const {},
    );
  }
}

class MangaDetail {
  final MangaSummary summary;
  final String authors;
  final List<String> artists;
  final String description;
  final List<String> genres;
  final List<String> demographics;
  final List<String> tags;
  final List<String> altNames;
  final List<ScanlationGroup> groups;
  final List<MangaChapter> chapters;
  final double? ratedScore;
  final int? followsTotal;
  final String? anilistUrl;
  final String? malUrl;
  final Map<String, String> authorUrls;

  const MangaDetail({
    required this.summary,
    this.authors = '',
    this.artists = const [],
    this.description = '',
    this.genres = const [],
    this.demographics = const [],
    this.tags = const [],
    this.altNames = const [],
    this.groups = const [],
    this.chapters = const [],
    this.ratedScore,
    this.followsTotal,
    this.anilistUrl,
    this.malUrl,
    this.authorUrls = const {},
  });
}

/// Per-followed-manga chapter update tracking state persisted in `StorageService`.
class MangaUpdateState {
  final String key; // `source:id`
  final String latestChapter;
  final double latestChapterNumber;
  final String? latestChapterDate;
  final double lastReadChapter;
  final double lastNotifiedChapter;
  final String? lastCheckedAt;

  const MangaUpdateState({
    required this.key,
    this.latestChapter = '',
    this.latestChapterNumber = 0.0,
    this.latestChapterDate,
    this.lastReadChapter = 0.0,
    this.lastNotifiedChapter = 0.0,
    this.lastCheckedAt,
  });

  bool get hasNewChapter =>
      latestChapterNumber > 0 && latestChapterNumber > lastReadChapter;

  int get unreadCountEstimate {
    if (!hasNewChapter) return 0;
    final diff = latestChapterNumber - lastReadChapter;
    return diff.ceil().clamp(1, 999);
  }

  static String formatChapterNumber(double num) {
    if (num <= 0) return '';
    return num == num.roundToDouble() ? num.toInt().toString() : num.toString();
  }

  static double parseChapterNumber(String? raw) {
    if (raw == null) return 0.0;
    final text = raw.trim();
    if (text.isEmpty) return 0.0;
    // Prefer explicit chapter markers (`Ch. 151`, `Chapter 151.5`, `#151`).
    final explicit = RegExp(
      r'(?:ch(?:apter)?\.?|#)\s*(\d+(?:\.\d+)?)',
      caseSensitive: false,
    ).firstMatch(text);
    if (explicit != null) {
      return double.tryParse(explicit.group(1)!) ?? 0.0;
    }
    // Avoid picking volume number when text is purely "Vol. 3" without chapter.
    if (RegExp(r'\bvol(?:ume)?\.?\s*\d+', caseSensitive: false).hasMatch(text) &&
        !RegExp(r'\bch(?:apter)?\.?', caseSensitive: false).hasMatch(text)) {
      return 0.0;
    }
    final fallback = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(text);
    return fallback != null ? (double.tryParse(fallback.group(1)!) ?? 0.0) : 0.0;
  }

  MangaUpdateState copyWith({
    String? key,
    String? latestChapter,
    double? latestChapterNumber,
    String? latestChapterDate,
    double? lastReadChapter,
    double? lastNotifiedChapter,
    String? lastCheckedAt,
  }) {
    return MangaUpdateState(
      key: key ?? this.key,
      latestChapter: latestChapter ?? this.latestChapter,
      latestChapterNumber: latestChapterNumber ?? this.latestChapterNumber,
      latestChapterDate: latestChapterDate ?? this.latestChapterDate,
      lastReadChapter: lastReadChapter ?? this.lastReadChapter,
      lastNotifiedChapter: lastNotifiedChapter ?? this.lastNotifiedChapter,
      lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'key': key,
      'latestChapter': latestChapter,
      'latestChapterNumber': latestChapterNumber,
      if (latestChapterDate != null) 'latestChapterDate': latestChapterDate,
      'lastReadChapter': lastReadChapter,
      'lastNotifiedChapter': lastNotifiedChapter,
      if (lastCheckedAt != null) 'lastCheckedAt': lastCheckedAt,
    };
  }

  factory MangaUpdateState.fromJson(Map<String, dynamic> json) {
    return MangaUpdateState(
      key: json['key'] as String? ?? '',
      latestChapter: json['latestChapter'] as String? ?? '',
      latestChapterNumber:
          (json['latestChapterNumber'] as num? ?? 0.0).toDouble(),
      latestChapterDate: json['latestChapterDate'] as String?,
      lastReadChapter: (json['lastReadChapter'] as num? ?? 0.0).toDouble(),
      lastNotifiedChapter:
          (json['lastNotifiedChapter'] as num? ?? 0.0).toDouble(),
      lastCheckedAt: json['lastCheckedAt'] as String?,
    );
  }
}
