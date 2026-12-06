class Episode {
  final String id;
  final int number;
  final String title;
  final bool isFiller;
  final bool hasSub;
  final bool hasDub;
  final String? thumbnail;
  final String? airDate;
  final int? runtimeMinutes;
  final String? overview;

  Episode({
    required this.id,
    required this.number,
    required this.title,
    this.isFiller = false,
    this.hasSub = true,
    this.hasDub = false,
    this.thumbnail,
    this.airDate,
    this.runtimeMinutes,
    this.overview,
  });

  Episode copyWith({
    String? id,
    int? number,
    String? title,
    bool? isFiller,
    bool? hasSub,
    bool? hasDub,
    String? thumbnail,
    String? airDate,
    int? runtimeMinutes,
    String? overview,
  }) {
    return Episode(
      id: id ?? this.id,
      number: number ?? this.number,
      title: title ?? this.title,
      isFiller: isFiller ?? this.isFiller,
      hasSub: hasSub ?? this.hasSub,
      hasDub: hasDub ?? this.hasDub,
      thumbnail: thumbnail ?? this.thumbnail,
      airDate: airDate ?? this.airDate,
      runtimeMinutes: runtimeMinutes ?? this.runtimeMinutes,
      overview: overview ?? this.overview,
    );
  }

  factory Episode.fromJson(Map<String, dynamic> json) {
    return Episode(
      id: json['id']?.toString() ?? '',
      number: json['number'] is int
          ? json['number'] as int
          : int.tryParse(json['number']?.toString() ?? '1') ?? 1,
      title: json['title'] as String? ?? 'Episode ${json['number'] ?? 1}',
      isFiller: json['isFiller'] as bool? ?? false,
      hasSub: json['hasSub'] as bool? ?? true,
      hasDub: json['hasDub'] as bool? ?? false,
      thumbnail: json['thumbnail'] as String?,
      airDate: json['airDate'] as String?,
      runtimeMinutes: json['runtimeMinutes'] as int?,
      overview: json['overview'] as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'number': number,
      'title': title,
      'isFiller': isFiller,
      'hasSub': hasSub,
      'hasDub': hasDub,
      'thumbnail': thumbnail,
      'airDate': airDate,
      'runtimeMinutes': runtimeMinutes,
      'overview': overview,
    };
  }
}
