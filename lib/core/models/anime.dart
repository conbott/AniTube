class AiringEpisodeItem {
  final int id;
  final int episode;
  final int airingAt;
  final Anime anime;

  AiringEpisodeItem({
    required this.id,
    required this.episode,
    required this.airingAt,
    required this.anime,
  });

  String get relativeTime {
    if (airingAt <= 0) return 'Recent';
    final now = DateTime.now();
    final aired = DateTime.fromMillisecondsSinceEpoch(airingAt * 1000);
    final diff = now.difference(aired);
    if (diff.isNegative || diff.inMinutes < 5) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays == 1) return 'Yesterday';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    return '${(diff.inDays / 7).floor()}w ago';
  }
}

class AnimeRelation {
  final int id;
  final int? malId;
  final String title;
  final String relationType; // 'SEQUEL', 'PREQUEL', 'SIDE_STORY', 'ALTERNATIVE', 'MOVIE', etc.
  final String format;
  final String status;
  final int? episodes;
  final int? seasonYear;
  final String? coverImage;
  final double averageScore;

  AnimeRelation({
    required this.id,
    this.malId,
    required this.title,
    required this.relationType,
    required this.format,
    required this.status,
    this.episodes,
    this.seasonYear,
    this.coverImage,
    this.averageScore = 0.0,
  });

  String get scoreFormatted =>
      averageScore > 0 ? (averageScore / 10).toStringAsFixed(1) : 'N/A';

  bool get isTV {
    final f = format.toUpperCase();
    final r = relationType.toUpperCase();
    if (f.contains('MOVIE')) return false;
    return f.contains('TV') || (!f.contains('OVA') && !f.contains('SPECIAL') && !f.contains('ONA') && (r == 'SEQUEL' || r == 'PREQUEL'));
  }

  bool get isMovie => format.toUpperCase().contains('MOVIE');

  bool get isSpecial {
    final f = format.toUpperCase();
    return f.contains('OVA') || f.contains('SPECIAL') || f.contains('ONA');
  }

  bool get isValidAnime {
    final f = format.toUpperCase().replaceAll(' ', '_');
    final r = relationType.toUpperCase();
    if (f.contains('MANGA') || f.contains('NOVEL') || f.contains('ONE_SHOT') || f.contains('MUSIC')) {
      return false;
    }
    if (r == 'CHARACTER' || r == 'ADAPTATION' || r == 'SUMMARY') {
      return false;
    }
    return true;
  }

  factory AnimeRelation.fromJson(Map<String, dynamic> json) {
    final relType = json['relationType'] as String? ?? 'RELATED';
    final node = json['node'] as Map<String, dynamic>? ?? {};
    final titleObj = node['title'] as Map<String, dynamic>? ?? {};
    final title = titleObj['english'] as String? ??
        titleObj['userPreferred'] as String? ??
        titleObj['romaji'] as String? ??
        '';
    final coverObj = node['coverImage'] as Map<String, dynamic>? ?? {};
    final cover = coverObj['large'] as String? ?? coverObj['medium'] as String?;

    final rawScore = node['averageScore'] ?? node['meanScore'];
    double score = 0.0;
    if (rawScore is num) score = rawScore.toDouble();

    return AnimeRelation(
      id: node['id'] as int? ?? 0,
      malId: node['idMal'] as int?,
      title: title,
      relationType: relType,
      format: (node['format'] as String? ?? 'TV').replaceAll('_', ' '),
      status: (node['status'] as String? ?? 'UNKNOWN').replaceAll('_', ' '),
      episodes: node['episodes'] as int?,
      seasonYear: node['seasonYear'] as int?,
      coverImage: cover,
      averageScore: score,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'malId': malId,
      'title': title,
      'relationType': relationType,
      'format': format,
      'status': status,
      'episodes': episodes,
      'seasonYear': seasonYear,
      'coverImage': coverImage,
      'averageScore': averageScore,
    };
  }
}

class VoiceActor {
  final int id;
  final String name;
  final String? nativeName;
  final String language;
  final String? imageUrl;

  const VoiceActor({
    required this.id,
    required this.name,
    this.nativeName,
    required this.language,
    this.imageUrl,
  });

  bool get isJapanese {
    final l = language.toUpperCase();
    return l.startsWith('JAPANESE') || l == 'JP';
  }

  bool get isEnglish {
    final l = language.toUpperCase();
    return l.startsWith('ENGLISH') || l == 'EN';
  }

  String get shortLanguageCode {
    if (isJapanese) return 'JP';
    if (isEnglish) return 'EN';
    final trimmed = language.trim();
    if (trimmed.isEmpty) return '';
    return trimmed.length >= 2
        ? trimmed.substring(0, 2).toUpperCase()
        : trimmed.toUpperCase();
  }

  factory VoiceActor.fromJson(Map<String, dynamic> json) {
    final nameObj = json['name'] as Map<String, dynamic>? ?? const {};
    final imgObj = json['image'] as Map<String, dynamic>? ?? const {};
    return VoiceActor(
      id: json['id'] as int? ?? 0,
      name: (nameObj['full'] as String? ?? '').trim(),
      nativeName: (nameObj['native'] as String?)?.trim(),
      language: (json['languageV2'] as String? ??
              json['language'] as String? ??
              '')
          .trim(),
      imageUrl: (imgObj['medium'] as String? ?? imgObj['large'] as String?)
          ?.trim(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'nativeName': nativeName,
      'language': language,
      'imageUrl': imageUrl,
    };
  }
}

class AnimeCharacter {
  final int id;
  final String name;
  final String? nativeName;
  final String role;
  final String? imageUrl;
  final List<VoiceActor> voiceActors;

  const AnimeCharacter({
    required this.id,
    required this.name,
    this.nativeName,
    required this.role,
    this.imageUrl,
    this.voiceActors = const [],
  });

  VoiceActor? get japaneseVoiceActor {
    for (final va in voiceActors) {
      if (va.isJapanese) return va;
    }
    return null;
  }

  VoiceActor? get englishVoiceActor {
    for (final va in voiceActors) {
      if (va.isEnglish) return va;
    }
    return null;
  }

  VoiceActor? get primaryVoiceActor =>
      japaneseVoiceActor ?? englishVoiceActor ?? voiceActors.firstOrNull;

  factory AnimeCharacter.fromEdgeJson(Map<String, dynamic> edge) {
    final role = edge['role'] as String? ?? 'SUPPORTING';
    final node = edge['node'] as Map<String, dynamic>? ?? {};
    final nameObj = node['name'] as Map<String, dynamic>? ?? {};
    final imgObj = node['image'] as Map<String, dynamic>? ?? {};
    final rawVas = (edge['voiceActors'] as List<dynamic>?) ??
        (node['voiceActors'] as List<dynamic>?) ??
        const [];
    final parsedVas = rawVas
        .whereType<Map<String, dynamic>>()
        .map(VoiceActor.fromJson)
        .where((va) => va.name.isNotEmpty)
        .toList();

    return AnimeCharacter(
      id: node['id'] as int? ?? 0,
      name: nameObj['full'] as String? ?? '',
      nativeName: nameObj['native'] as String?,
      role: role,
      imageUrl: imgObj['large'] as String?,
      voiceActors: parsedVas,
    );
  }
}

class StreamingEpisodeThumb {
  final String title;
  final String thumbnail;

  const StreamingEpisodeThumb({required this.title, required this.thumbnail});

  factory StreamingEpisodeThumb.fromJson(Map<String, dynamic> json) {
    return StreamingEpisodeThumb(
      title: json['title'] as String? ?? '',
      thumbnail: json['thumbnail'] as String? ?? '',
    );
  }
}

class Anime {
  final int id;
  final int? malId;
  final String title;
  final String englishTitle;
  final String nativeTitle;
  final String coverImage;
  final String? bannerImage;
  final String description;
  final String format;
  final String status;
  final int? episodes;
  final int? duration;
  final int? seasonYear;
  final String? season;
  final String? countryOfOrigin;
  final int? startDateNum; // YYYYMMDD
  final int? nextAiringEpisode;
  final int? nextAiringAt;
  final double averageScore;
  final double? malScore;
  final String? externalScoreSource;
  final bool isAdult;
  final List<String> genres;
  final List<String> tags;
  final List<String> studios;
  final String? hianimeSlug;
  final List<AnimeRelation> relations;
  final List<AnimeCharacter> characters;
  final List<StreamingEpisodeThumb> streamingEpisodes;

  Anime({
    required this.id,
    this.malId,
    required this.title,
    required this.englishTitle,
    required this.nativeTitle,
    required this.coverImage,
    this.bannerImage,
    required this.description,
    required this.format,
    required this.status,
    this.episodes,
    this.duration,
    this.seasonYear,
    this.season,
    this.countryOfOrigin,
    this.startDateNum,
    this.nextAiringEpisode,
    this.nextAiringAt,
    required this.averageScore,
    this.malScore,
    this.externalScoreSource,
    this.isAdult = false,
    required this.genres,
    this.tags = const [],
    required this.studios,
    this.hianimeSlug,
    this.relations = const [],
    this.characters = const [],
    this.streamingEpisodes = const [],
  });

  bool get isNsfwContent =>
      isAdult || genres.any((g) => g.toLowerCase() == 'hentai');

  String get displayTitle =>
      englishTitle.isNotEmpty ? englishTitle : title;

  bool get isUpcoming {
    final s = status.toUpperCase();
    if (s.contains('NOT YET') || s.contains('NOT_YET')) return true;
    final now = DateTime.now();
    if (startDateNum != null && startDateNum! > 0) {
      final todayNum = now.year * 10000 + now.month * 100 + now.day;
      if (startDateNum! > todayNum) return true;
    } else if (seasonYear != null && seasonYear! > now.year) {
      return true;
    }
    return false;
  }

  /// True for theatrical anime movies that premiered recently (< 150 days ago)
  /// before home-video / Blu-ray / digital streaming typically becomes available.
  bool get isInTheatricalWindow {
    if (!format.toUpperCase().contains('MOVIE')) return false;
    if (isUpcoming) return false;
    if (startDateNum == null || startDateNum! <= 0) return false;
    final y = startDateNum! ~/ 10000;
    final m = ((startDateNum! % 10000) ~/ 100).clamp(1, 12);
    final d = (startDateNum! % 100).clamp(1, 28);
    final releaseDate = DateTime(y, m, d);
    final daysSinceRelease = DateTime.now().difference(releaseDate).inDays;
    return daysSinceRelease >= 0 && daysSinceRelease < 150;
  }

  bool isEpisodeUnreleased(int epNumber) {
    if (isUpcoming) return true;
    if (nextAiringEpisode != null && epNumber >= nextAiringEpisode!) {
      return true;
    }
    return false;
  }

  String? get releaseDateLabel {
    if (startDateNum != null && startDateNum! > 0) {
      final y = startDateNum! ~/ 10000;
      final m = (startDateNum! % 10000) ~/ 100;
      final d = startDateNum! % 100;
      if (m > 0 && d > 0) return '$y-${m.toString().padLeft(2, '0')}-${d.toString().padLeft(2, '0')}';
      if (m > 0) return '$y-${m.toString().padLeft(2, '0')}';
      return '$y';
    }
    return seasonYear?.toString();
  }

  bool get hasValidCover =>
      coverImage.isNotEmpty &&
      !coverImage.contains('default.jpg') &&
      !coverImage.contains('default.png');

  String get scoreFormatted {
    if (isUpcoming) return 'UPCOMING';
    return averageScore > 0 ? (averageScore / 10).toStringAsFixed(1) : 'N/A';
  }

  List<AnimeRelation> get cleanRelations =>
      relations.where((r) => r.isValidAnime).toList();

  List<AnimeRelation> get tvSeasons {
    final list = cleanRelations.where((r) => r.isTV).toList();
    list.sort((a, b) {
      final yA = a.seasonYear ?? 9999;
      final yB = b.seasonYear ?? 9999;
      if (yA != yB) return yA.compareTo(yB);
      return a.id.compareTo(b.id);
    });
    return list;
  }

  List<AnimeRelation> get movieRelations {
    final list = cleanRelations.where((r) => r.isMovie).toList();
    list.sort((a, b) {
      final yA = a.seasonYear ?? 9999;
      final yB = b.seasonYear ?? 9999;
      if (yA != yB) return yA.compareTo(yB);
      return a.id.compareTo(b.id);
    });
    return list;
  }

  List<AnimeRelation> get specialRelations {
    final list = cleanRelations.where((r) => r.isSpecial).toList();
    list.sort((a, b) {
      final yA = a.seasonYear ?? 9999;
      final yB = b.seasonYear ?? 9999;
      if (yA != yB) return yA.compareTo(yB);
      return a.id.compareTo(b.id);
    });
    return list;
  }

  Anime copyWith({
    int? id,
    int? malId,
    String? title,
    String? englishTitle,
    String? nativeTitle,
    String? coverImage,
    String? bannerImage,
    String? description,
    String? format,
    String? status,
    int? episodes,
    int? duration,
    int? seasonYear,
    String? season,
    String? countryOfOrigin,
    int? startDateNum,
    int? nextAiringEpisode,
    int? nextAiringAt,
    double? averageScore,
    double? malScore,
    String? externalScoreSource,
    bool? isAdult,
    List<String>? genres,
    List<String>? tags,
    List<String>? studios,
    String? hianimeSlug,
    List<AnimeRelation>? relations,
    List<AnimeCharacter>? characters,
    List<StreamingEpisodeThumb>? streamingEpisodes,
  }) {
    return Anime(
      id: id ?? this.id,
      malId: malId ?? this.malId,
      title: title ?? this.title,
      englishTitle: englishTitle ?? this.englishTitle,
      nativeTitle: nativeTitle ?? this.nativeTitle,
      coverImage: coverImage ?? this.coverImage,
      bannerImage: bannerImage ?? this.bannerImage,
      description: description ?? this.description,
      format: format ?? this.format,
      status: status ?? this.status,
      episodes: episodes ?? this.episodes,
      duration: duration ?? this.duration,
      seasonYear: seasonYear ?? this.seasonYear,
      season: season ?? this.season,
      countryOfOrigin: countryOfOrigin ?? this.countryOfOrigin,
      startDateNum: startDateNum ?? this.startDateNum,
      nextAiringEpisode: nextAiringEpisode ?? this.nextAiringEpisode,
      nextAiringAt: nextAiringAt ?? this.nextAiringAt,
      averageScore: averageScore ?? this.averageScore,
      malScore: malScore ?? this.malScore,
      externalScoreSource: externalScoreSource ?? this.externalScoreSource,
      isAdult: isAdult ?? this.isAdult,
      genres: genres ?? this.genres,
      tags: tags ?? this.tags,
      studios: studios ?? this.studios,
      hianimeSlug: hianimeSlug ?? this.hianimeSlug,
      relations: relations ?? this.relations,
      characters: characters ?? this.characters,
      streamingEpisodes: streamingEpisodes ?? this.streamingEpisodes,
    );
  }

  factory Anime.fromAniListJson(Map<String, dynamic> json) {
    final titleObj = json['title'] as Map<String, dynamic>? ?? {};
    final title = titleObj['romaji'] as String? ?? '';
    final english = titleObj['english'] as String? ?? title;
    final native = titleObj['native'] as String? ?? '';

    final coverObj = json['coverImage'] as Map<String, dynamic>? ?? {};
    final cover = coverObj['extraLarge'] as String? ??
        coverObj['large'] as String? ??
        coverObj['medium'] as String? ??
        '';

    final banner = json['bannerImage'] as String?;

    String desc = (json['description'] as String? ?? '')
        .replaceAll(RegExp(r'<[^>]*>|&[^;]+;'), '')
        .trim();

    final genresList = (json['genres'] as List<dynamic>? ?? [])
        .map((e) => e.toString())
        .toList();

    final tagsList = <String>[];
    final rawTags = json['tags'] as List<dynamic>? ?? [];
    for (final t in rawTags) {
      if (t is Map<String, dynamic>) {
        final isSpoiler = t['isMediaSpoiler'] as bool? ?? false;
        final name = t['name'] as String? ?? '';
        if (!isSpoiler && name.isNotEmpty) {
          tagsList.add(name);
        }
      }
    }

    final charactersList = <AnimeCharacter>[];
    final charEdges = json['characters']?['edges'] as List<dynamic>? ?? [];
    for (final ce in charEdges) {
      if (ce is Map<String, dynamic>) {
        final c = AnimeCharacter.fromEdgeJson(ce);
        if (c.name.isNotEmpty) charactersList.add(c);
      }
    }

    final streamingThumbs = <StreamingEpisodeThumb>[];
    final rawStreamEps = json['streamingEpisodes'] as List<dynamic>? ?? [];
    for (final se in rawStreamEps) {
      if (se is Map<String, dynamic>) {
        final item = StreamingEpisodeThumb.fromJson(se);
        if (item.thumbnail.isNotEmpty) streamingThumbs.add(item);
      }
    }

    List<String> studioNames = [];
    if (json['studios'] != null && json['studios']['nodes'] != null) {
      final nodes = json['studios']['nodes'] as List<dynamic>;
      studioNames = nodes
          .map((n) => n['name']?.toString() ?? '')
          .where((s) => s.isNotEmpty)
          .toList();
    }

    final rawScore = json['averageScore'] ?? json['meanScore'];
    double score = 0.0;
    if (rawScore is num) {
      score = rawScore.toDouble();
    }

    // Parse startDate into YYYYMMDD integer for upcoming detection
    int? startDateInt;
    final sd = json['startDate'] as Map<String, dynamic>?;
    if (sd != null && sd['year'] is int) {
      final y = sd['year'] as int;
      final m = sd['month'] as int? ?? 12;
      final d = sd['day'] as int? ?? 28;
      startDateInt = y * 10000 + m * 100 + d;
    }

    final nextAiring = json['nextAiringEpisode'] as Map<String, dynamic>?;
    final int? nextAirEp = nextAiring?['episode'] as int?;
    final int? nextAirAt = nextAiring?['airingAt'] as int?;

    // Resolve accurate episode count for ongoing anime (e.g. One Piece, Detective Conan)
    int? epCount = json['episodes'] as int?;
    if (epCount == null || epCount == 0) {
      if (nextAirEp != null && nextAirEp > 1) {
        epCount = nextAirEp - 1;
      } else if ((json['status'] as String? ?? '').toUpperCase().contains('RELEASING')) {
        epCount = 1180;
      }
    }

    final relationsList = <AnimeRelation>[];
    if (json['relations'] != null && json['relations']['edges'] != null) {
      final edges = json['relations']['edges'] as List<dynamic>;
      for (final e in edges) {
        if (e is Map<String, dynamic>) {
          relationsList.add(AnimeRelation.fromJson(e));
        }
      }
    }

    return Anime(
      id: json['id'] as int? ?? 0,
      malId: json['idMal'] as int?,
      title: title.isNotEmpty ? title : english,
      englishTitle: english,
      nativeTitle: native,
      coverImage: cover,
      bannerImage: banner,
      description: desc,
      format: (json['format'] as String? ?? 'TV').replaceAll('_', ' '),
      status: (json['status'] as String? ?? 'UNKNOWN').replaceAll('_', ' '),
      episodes: epCount,
      duration: json['duration'] as int?,
      seasonYear: json['seasonYear'] as int? ?? (sd?['year'] as int?),
      season: json['season'] as String?,
      countryOfOrigin: json['countryOfOrigin'] as String?,
      startDateNum: startDateInt,
      nextAiringEpisode: nextAirEp,
      nextAiringAt: nextAirAt,
      averageScore: score,
      isAdult: (json['isAdult'] as bool?) ?? false,
      genres: genresList,
      tags: tagsList,
      studios: studioNames,
      relations: relationsList,
      characters: charactersList,
      streamingEpisodes: streamingThumbs,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'malId': malId,
      'title': title,
      'englishTitle': englishTitle,
      'nativeTitle': nativeTitle,
      'coverImage': coverImage,
      'bannerImage': bannerImage,
      'description': description,
      'format': format,
      'status': status,
      'episodes': episodes,
      'duration': duration,
      'seasonYear': seasonYear,
      'season': season,
      'startDateNum': startDateNum,
      'nextAiringEpisode': nextAiringEpisode,
      'nextAiringAt': nextAiringAt,
      'averageScore': averageScore,
      'malScore': malScore,
      if (externalScoreSource != null) 'externalScoreSource': externalScoreSource,
      'isAdult': isAdult,
      'genres': genres,
      'studios': studios,
      'hianimeSlug': hianimeSlug,
      'relations': relations.map((r) => r.toJson()).toList(),
    };
  }

  factory Anime.fromJson(Map<String, dynamic> json) {
    final rawRels = json['relations'] as List<dynamic>? ?? [];
    return Anime(
      id: json['id'] as int,
      malId: json['malId'] as int?,
      title: json['title'] as String? ?? '',
      englishTitle: json['englishTitle'] as String? ?? '',
      nativeTitle: json['nativeTitle'] as String? ?? '',
      coverImage: json['coverImage'] as String? ?? '',
      bannerImage: json['bannerImage'] as String?,
      description: json['description'] as String? ?? '',
      format: json['format'] as String? ?? 'TV',
      status: json['status'] as String? ?? 'UNKNOWN',
      episodes: json['episodes'] as int?,
      duration: json['duration'] as int?,
      seasonYear: json['seasonYear'] as int?,
      season: json['season'] as String?,
      startDateNum: json['startDateNum'] as int?,
      nextAiringEpisode: json['nextAiringEpisode'] as int?,
      nextAiringAt: json['nextAiringAt'] as int?,
      averageScore: (json['averageScore'] as num? ?? 0.0).toDouble(),
      malScore: (json['malScore'] as num?)?.toDouble(),
      externalScoreSource: json['externalScoreSource'] as String?,
      isAdult: json['isAdult'] as bool? ?? false,
      genres: (json['genres'] as List<dynamic>? ?? []).cast<String>(),
      studios: (json['studios'] as List<dynamic>? ?? []).cast<String>(),
      hianimeSlug: json['hianimeSlug'] as String?,
      relations: rawRels.map((r) => AnimeRelation(
        id: r['id'] as int? ?? 0,
        malId: r['malId'] as int?,
        title: r['title'] as String? ?? '',
        relationType: r['relationType'] as String? ?? 'RELATED',
        format: r['format'] as String? ?? 'TV',
        status: r['status'] as String? ?? 'UNKNOWN',
        episodes: r['episodes'] as int?,
        seasonYear: r['seasonYear'] as int?,
        coverImage: r['coverImage'] as String?,
      )).toList(),
    );
  }

  /// Maps a Jikan v4 `/v4/anime` JSON entry into an [Anime] model cleanly.
  factory Anime.fromJikanJson(Map<String, dynamic> json) {
    final malId = json['mal_id'] as int? ?? 0;
    final title = (json['title'] as String? ?? '').trim();
    final english = (json['title_english'] as String? ?? '').trim();
    final japanese = (json['title_japanese'] as String? ?? '').trim();

    final images = json['images'] as Map<String, dynamic>? ?? const {};
    final jpg = images['jpg'] as Map<String, dynamic>? ?? const {};
    final webp = images['webp'] as Map<String, dynamic>? ?? const {};
    final cover = (jpg['large_image_url'] ??
            webp['large_image_url'] ??
            jpg['image_url'] ??
            webp['image_url'] ??
            '')
        .toString()
        .trim();

    final rawStatus = (json['status'] as String? ?? '').toLowerCase();
    final status = rawStatus.contains('not yet')
        ? 'NOT YET RELEASED'
        : (rawStatus.contains('currently')
            ? 'RELEASING'
            : (rawStatus.contains('finished') ? 'FINISHED' : 'FINISHED'));

    final rawScore = (json['score'] as num?)?.toDouble();
    final genres = ((json['genres'] as List<dynamic>?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map((g) => (g['name'] as String? ?? '').trim())
        .where((n) => n.isNotEmpty)
        .toList();
    final studios = ((json['studios'] as List<dynamic>?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map((s) => (s['name'] as String? ?? '').trim())
        .where((n) => n.isNotEmpty)
        .toList();

    final rating = (json['rating'] as String? ?? '').toLowerCase();
    final isAdult = rating.contains('rx') ||
        rating.contains('hentai') ||
        genres.any((g) => g.toLowerCase() == 'hentai');

    int? startDateInt;
    final fromIso = (json['aired']?['from'] as String? ?? '').trim();
    final dateDigits = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(fromIso);
    if (dateDigits != null) {
      startDateInt = int.tryParse(
        '${dateDigits.group(1)}${dateDigits.group(2)}${dateDigits.group(3)}',
      );
    }

    return Anime(
      id: malId > 0 ? malId : title.hashCode.abs(),
      malId: malId > 0 ? malId : null,
      title: title.isNotEmpty ? title : english,
      englishTitle: english.isNotEmpty ? english : title,
      nativeTitle: japanese,
      coverImage: cover,
      description: (json['synopsis'] as String? ?? '').trim(),
      format: (json['type'] as String? ?? 'MOVIE').toUpperCase(),
      status: status,
      episodes: json['episodes'] as int?,
      seasonYear: (json['year'] as int?) ??
          (startDateInt != null ? startDateInt ~/ 10000 : null),
      averageScore: rawScore != null && rawScore > 0 ? rawScore * 10.0 : 0.0,
      malScore: rawScore,
      externalScoreSource: rawScore != null && rawScore > 0 ? 'MAL' : null,
      isAdult: isAdult,
      genres: genres,
      studios: studios,
    );
  }
}

