import 'dart:convert';
import 'dart:typed_data';
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import '../models/manga.dart';
import '../utils/text_encoding_helper.dart';
import 'archive_org_service.dart';
import 'doh_http_client.dart';
import 'download_service.dart';
import 'epub_reader_service.dart';

class NovelChapter {
  final String title;
  final String url;
  final String? volKeyword;
  final String? chKeyword;
  final String? seriesSlug;

  const NovelChapter({
    required this.title,
    required this.url,
    this.volKeyword,
    this.chKeyword,
    this.seriesSlug,
  });
}

class NovelVolume {
  final String id;
  final String title;
  final double? volumeNumber;
  final String? releaseDate;
  final String? coverImage;
  final String sourceName; // 'animeanyway' | 'bunkobon' | 'cyrisia' | 'sway' | 'archive_org'
  final String sourceBadge; // e.g. 'Bunkobon • Official', 'Fan Translation • Sway', 'Internet Archive • Open EPUB'
  final String readerType; // 'animeanyway' | 'bunkobon_epub' | 'cyrisia_epub' | 'sway_epub' | 'archive_epub' | 'cyrisia_txt' | 'external_link'
  final String? epubUrl;
  final String? externalUrl;
  final String? torrentUrl;
  final bool isPdfOnly;
  final String? downloadHostLabel;
  final Map<String, String> headers;
  final List<NovelChapter> chapters;

  const NovelVolume({
    required this.id,
    required this.title,
    this.volumeNumber,
    this.releaseDate,
    this.coverImage,
    required this.sourceName,
    required this.sourceBadge,
    required this.readerType,
    this.epubUrl,
    this.externalUrl,
    this.torrentUrl,
    this.isPdfOnly = false,
    this.downloadHostLabel,
    this.headers = const {},
    this.chapters = const [],
  });

  bool get isEpubBacked =>
      (readerType == 'bunkobon_epub' ||
          readerType == 'cyrisia_epub' ||
          readerType == 'sway_epub' ||
          readerType == 'archive_epub') &&
      epubUrl != null &&
      epubUrl!.isNotEmpty;

  bool get hasExternalFallback =>
      !isEpubBacked && externalUrl != null && externalUrl!.isNotEmpty;

  NovelVolume copyWith({
    String? id,
    String? title,
    double? volumeNumber,
    String? releaseDate,
    String? coverImage,
    String? sourceName,
    String? sourceBadge,
    String? readerType,
    String? epubUrl,
    String? externalUrl,
    String? torrentUrl,
    bool? isPdfOnly,
    String? downloadHostLabel,
    Map<String, String>? headers,
    List<NovelChapter>? chapters,
  }) {
    return NovelVolume(
      id: id ?? this.id,
      title: title ?? this.title,
      volumeNumber: volumeNumber ?? this.volumeNumber,
      releaseDate: releaseDate ?? this.releaseDate,
      coverImage: coverImage ?? this.coverImage,
      sourceName: sourceName ?? this.sourceName,
      sourceBadge: sourceBadge ?? this.sourceBadge,
      readerType: readerType ?? this.readerType,
      epubUrl: epubUrl ?? this.epubUrl,
      externalUrl: externalUrl ?? this.externalUrl,
      torrentUrl: torrentUrl ?? this.torrentUrl,
      isPdfOnly: isPdfOnly ?? this.isPdfOnly,
      downloadHostLabel: downloadHostLabel ?? this.downloadHostLabel,
      headers: headers ?? this.headers,
      chapters: chapters ?? this.chapters,
    );
  }
}

class NovelSeriesDetail {
  final MangaSummary summary;
  final List<String> authors;
  final String description;
  final List<String> genres;
  final List<NovelVolume> volumes;
  final List<String> sourcesUsed;

  const NovelSeriesDetail({
    required this.summary,
    this.authors = const [],
    this.description = '',
    this.genres = const [],
    this.volumes = const [],
    this.sourcesUsed = const [],
  });
}

class _SwaySeriesEntry {
  final String id;
  final String title;
  final String pageUrl;
  final String coverImage;
  final String contentHtml;
  final String date;

  const _SwaySeriesEntry({
    required this.id,
    required this.title,
    required this.pageUrl,
    this.coverImage = '',
    this.contentHtml = '',
    this.date = '',
  });
}

/// Multi-source Light Novel & Web Novel client unifying:
/// - **Bunkobon.moe** (official/unofficial EPUBs, MAL/AniList IDs, volume-separated)
/// - **AnimeAnyway.com** (newest fan-translations such as Classroom of the Elite Y3V5)
/// - **Cyrisia.com** (62k+ catalog of Light Novels `.epub` + Web Novels `.txt` grouped cleanly by volumes)
/// - **Sway Translations** (WordPress.com REST + HTML fan-translation EPUB / Google Drive mirror)
/// - **Internet Archive** (`ArchiveOrgService` open `.epub` books)
class UnifiedNovelService {
  static const String _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

  static const String _swayWpApiUrl =
      'https://public-api.wordpress.com/wp/v2/sites/swaytranslations.wordpress.com/pages?per_page=100';
  static const String _swaySiteUrl = 'https://swaytranslations.wordpress.com/';

  static const String _defaultAaSanityPrefix =
      'https://cdn.sanity.io/images/m1xj6lbt/production';

  final http.Client _client;
  final ArchiveOrgService _archiveOrg;
  List<dynamic>? _cyrisiaTitlesCache;
  List<NovelVolume>? _animeAnywayVolumesCache;
  List<_SwaySeriesEntry>? _swaySeriesCache;
  String _aaSanityImagePrefix = _defaultAaSanityPrefix;
  final Map<String, ({NovelVolume? volume, String seriesTitle})> _aaSeriesIndex = {};

  UnifiedNovelService({
    http.Client? client,
    ArchiveOrgService? archiveService,
  })  : _client = client ?? DohHttpClient(),
        _archiveOrg = archiveService ??
            ArchiveOrgService(
              client: client ?? DohHttpClient(),
              retryDelay: Duration.zero,
            );

  static String normTitle(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

  static String _stripNovelEditionSuffix(String s) {
    return s
        .replaceAll(
          RegExp(r'\s*\((?:light\s*novel|web\s*novel|ln|wn|novel)\)\s*',
              caseSensitive: false),
          ' ',
        )
        .replaceAll(
          RegExp(r'\s*[:\-–—]\s*(?:year|y|arc|part|season)\s*\d+\b.*$',
              caseSensitive: false),
          '',
        )
        .replaceAll(
          RegExp(r'\s+(?:year|y)\s*\d+\s*$', caseSensitive: false),
          '',
        )
        .trim();
  }

  /// Extracts an arc/year/part/season/side-story scope and local volume number
  /// so multi-year/arc series (e.g. Classroom of the Elite Year 1/2/3) never
  /// collide during deduplication or mis-sort.
  static ({String scopeKey, int scopeRank, double? localNumber})
      extractVolumeScopeAndNumber(String text) {
    final cleaned = text.trim();
    if (cleaned.isEmpty) {
      return (scopeKey: 'main', scopeRank: 1, localNumber: null);
    }

    String scopeKey = 'main';
    int scopeRank = 1;
    double? localNum;

    // 1. Compact shorthand like `y3v5`, `y2v12.5`, `y3_v2`, `y3-v2`.
    final compact = RegExp(
      r'\by(\d+)[\s_-]*v(?:ol(?:ume)?)?\.?\s*(\d+(?:\.\d+)?)\b',
      caseSensitive: false,
    ).firstMatch(cleaned);
    if (compact != null) {
      final y = int.tryParse(compact.group(1)!) ?? 1;
      scopeKey = 'y$y';
      scopeRank = y;
      localNum = double.tryParse(compact.group(2)!);
      return (scopeKey: scopeKey, scopeRank: scopeRank, localNumber: localNum);
    }

    // 2. Explicit Year / Arc / Part / Season qualifiers.
    final yearMatch = RegExp(r'\byear\s*(\d+)\b', caseSensitive: false).firstMatch(cleaned);
    final arcMatch = RegExp(r'\barc\s*(\d+)\b', caseSensitive: false).firstMatch(cleaned);
    final partMatch = RegExp(r'\bpart\s*(\d+)\b', caseSensitive: false).firstMatch(cleaned);
    final seasonMatch = RegExp(r'\bseason\s*(\d+)\b', caseSensitive: false).firstMatch(cleaned);
    final afterMatch = RegExp(r'\bafter\s*stor(?:y|ies)\b', caseSensitive: false).hasMatch(cleaned);
    final shortMatch = RegExp(r'\bshort\s*stor(?:y|ies)\b', caseSensitive: false).hasMatch(cleaned);
    final sideMatch = RegExp(r'\bside\s*stor(?:y|ies)\b', caseSensitive: false).hasMatch(cleaned);

    if (yearMatch != null) {
      final y = int.tryParse(yearMatch.group(1)!) ?? 1;
      scopeKey = 'y$y';
      scopeRank = y;
    } else if (arcMatch != null) {
      final n = int.tryParse(arcMatch.group(1)!) ?? 1;
      scopeKey = 'arc$n';
      scopeRank = n;
    } else if (partMatch != null) {
      final n = int.tryParse(partMatch.group(1)!) ?? 1;
      scopeKey = 'part$n';
      scopeRank = n;
    } else if (seasonMatch != null) {
      final n = int.tryParse(seasonMatch.group(1)!) ?? 1;
      scopeKey = 's$n';
      scopeRank = n;
    } else if (afterMatch) {
      scopeKey = 'afterstory';
      scopeRank = 100;
    } else if (shortMatch) {
      scopeKey = 'shortstories';
      scopeRank = 0;
    } else if (sideMatch) {
      scopeKey = 'sidestory';
      scopeRank = 0;
    }

    // 3. Extract the local volume number (preferring explicit Volume/Vol./v markers).
    final volMatch = RegExp(
      r'\b(?:volume|vol\.?|v)\s*(\d+(?:\.\d+)?)\b',
      caseSensitive: false,
    ).firstMatch(cleaned);
    if (volMatch != null) {
      localNum = double.tryParse(volMatch.group(1)!);
    }

    return (scopeKey: scopeKey, scopeRank: scopeRank, localNumber: localNum);
  }

  /// Computes a canonical deduplication key including year/arc/part/side-story
  /// qualifiers (e.g., `y3:vol:5`, `y2:vol:12.5`, `main:vol:5`).
  static String canonicalVolumeKey(NovelVolume volume) {
    final chapterVolHint = volume.chapters
        .map((c) => c.volKeyword ?? '')
        .firstWhere((k) => k.trim().isNotEmpty, orElse: () => '');
    // Prefer title + chapter volKeyword (avoid random digits in opaque IDs).
    final hint = '$chapterVolHint ${volume.title}'.trim();
    final parsed = extractVolumeScopeAndNumber(hint);
    final num = parsed.localNumber ?? volume.volumeNumber;
    if (num != null) {
      // If `volume.volumeNumber` was previously encoded as `y * 100 + v` (e.g. 305)
      // while parsed.localNumber is null, keep it safely separated.
      return '${parsed.scopeKey}:vol:${_formatCanonicalVol(num)}';
    }
    if (parsed.scopeKey != 'main') {
      return '${parsed.scopeKey}:title:${normTitle(volume.title)}';
    }
    return 'title:${normTitle(volume.title)}';
  }

  /// Sorts volumes by year/arc rank, local volume number, release date, and title.
  /// - `ascending == false` (default): newest/highest Year/Arc first
  ///   (e.g., `Year 3 Vol. 5` > `Year 3 Vol. 2` > `Year 2 Vol. 12.5` > `Vol. 11.5`).
  /// - `ascending == true`: lowest Year/Arc and volume first.
  static int compareVolumes(
    NovelVolume a,
    NovelVolume b, {
    bool ascending = false,
  }) {
    final hintA =
        '${a.chapters.isNotEmpty ? (a.chapters.first.volKeyword ?? '') : ''} ${a.title}';
    final hintB =
        '${b.chapters.isNotEmpty ? (b.chapters.first.volKeyword ?? '') : ''} ${b.title}';
    final sa = extractVolumeScopeAndNumber(hintA);
    final sb = extractVolumeScopeAndNumber(hintB);

    if (sa.scopeRank != sb.scopeRank) {
      return ascending
          ? sa.scopeRank.compareTo(sb.scopeRank)
          : sb.scopeRank.compareTo(sa.scopeRank);
    }

    final na = sa.localNumber ?? a.volumeNumber ?? -1;
    final nb = sb.localNumber ?? b.volumeNumber ?? -1;
    if (na != nb) {
      return ascending ? na.compareTo(nb) : nb.compareTo(na);
    }

    final ad = a.releaseDate ?? '';
    final bd = b.releaseDate ?? '';
    if (ad.isNotEmpty && bd.isNotEmpty && ad != bd) {
      return ascending ? ad.compareTo(bd) : bd.compareTo(ad);
    }

    return ascending
        ? a.title.compareTo(b.title)
        : b.title.compareTo(a.title);
  }

  static double? extractVolumeNumber(String text) {
    final parsed = extractVolumeScopeAndNumber(text);
    final local = parsed.localNumber;
    if (local == null) return null;
    if (parsed.scopeKey.startsWith('y')) {
      final y = int.tryParse(parsed.scopeKey.substring(1)) ?? 0;
      if (y > 0) return y * 100 + local;
    }
    return local;
  }

  /// Browse / Search Light Novels across AnimeAnyway, Bunkobon (Official + Unofficial),
  /// Cyrisia, Sway Translations, and Internet Archive.
  Future<List<MangaSummary>> browseNovels({
    String query = '',
    int page = 1,
    int limit = 24,
    String sourceFilter = 'all', // 'all' | 'bunkobon' | 'cyrisia' | 'animeanyway' | 'sway' | 'archive_org'
    bool includeNsfw = false,
  }) async {
    final q = query.trim();
    final results = <MangaSummary>[];
    final seenNorm = <String>{};

    void addUnique(MangaSummary item) {
      if (!includeNsfw && item.isNsfw) return;
      final key = normTitle(item.title);
      if (key.isEmpty) return;
      if (seenNorm.add(key)) {
        results.add(item);
      }
    }

    // 1. AnimeAnyway (prioritized when matching latest COTE / fan translations)
    List<MangaSummary> aaHits = const [];
    List<MangaSummary> bkHits = const [];
    List<MangaSummary> cyHits = const [];
    List<MangaSummary> swHits = const [];
    List<MangaSummary> iaHits = const [];

    final futures = <Future<void>>[];

    if ((sourceFilter == 'all' || sourceFilter == 'animeanyway') && page == 1) {
      futures.add(() async {
        try {
          aaHits = await _browseAnimeAnyway(query: q);
        } catch (_) {}
      }());
    }
    if (sourceFilter == 'all' || sourceFilter == 'bunkobon') {
      futures.add(() async {
        try {
          bkHits = await _browseBunkobon(
            query: q,
            page: page,
            limit: limit,
            includeNsfw: includeNsfw,
          );
        } catch (_) {}
      }());
    }
    if (sourceFilter == 'all' || sourceFilter == 'cyrisia') {
      futures.add(() async {
        try {
          cyHits = q.isNotEmpty
              ? await _searchCyrisia(q, limit: limit, includeNsfw: includeNsfw)
              : await _browseCyrisia(page: page, includeNsfw: includeNsfw);
        } catch (_) {}
      }());
    }
    if ((sourceFilter == 'sway' || (sourceFilter == 'all' && q.isNotEmpty)) &&
        page == 1) {
      futures.add(() async {
        try {
          swHits = await _browseSwaySeries(query: q);
        } catch (_) {}
      }());
    }
    if (sourceFilter == 'archive_org' ||
        (sourceFilter == 'all' && q.isNotEmpty && page == 1)) {
      futures.add(() async {
        try {
          final items = await _archiveOrg.searchTexts(q, rows: limit, page: page);
          iaHits = items.map((e) => e.toMangaSummary()).toList();
        } catch (_) {}
      }());
    }

    await Future.wait(futures);

    // When searching, prioritize direct AnimeAnyway hits, then Bunkobon, Cyrisia, Sway, Archive.
    // Otherwise interleave Bunkobon + Cyrisia + AnimeAnyway evenly.
    if (q.isNotEmpty || sourceFilter == 'sway' || sourceFilter == 'archive_org') {
      for (final item in [...aaHits, ...bkHits, ...cyHits, ...swHits, ...iaHits]) {
        addUnique(item);
      }
    } else {
      for (final item in aaHits) {
        addUnique(item);
      }
      final maxLen = bkHits.length > cyHits.length ? bkHits.length : cyHits.length;
      for (int i = 0; i < maxLen; i++) {
        if (i < bkHits.length) addUnique(bkHits[i]);
        if (i < cyHits.length) addUnique(cyHits[i]);
      }
    }

    return results;
  }

  Future<List<MangaSummary>> _browseBunkobon({
    required String query,
    required int page,
    required int limit,
    required bool includeNsfw,
  }) async {
    final offset = (page - 1) * (limit ~/ 2).clamp(6, 20);
    final perCat = (limit ~/ 2).clamp(8, 20);
    final qParam = query.isNotEmpty ? '&q=${Uri.encodeQueryComponent(query)}' : '';
    final enUrl =
        'https://bunkobon.moe/api/catalog?cat=en&sort=newest&limit=$perCat&offset=$offset$qParam';
    final utUrl =
        'https://bunkobon.moe/api/catalog?cat=ut&sort=newest&limit=$perCat&offset=$offset$qParam';

    final responses = await Future.wait([
      _client.get(Uri.parse(enUrl), headers: const {'User-Agent': _ua}).timeout(const Duration(seconds: 12)),
      _client.get(Uri.parse(utUrl), headers: const {'User-Agent': _ua}).timeout(const Duration(seconds: 12)),
    ]);

    final items = <MangaSummary>[];
    final seenId = <int>{};
    for (final res in responses) {
      if (res.statusCode != 200) continue;
      final data = jsonDecode(decodeHttpBody(res)) as Map<String, dynamic>;
      final rawItems = (data['items'] as List<dynamic>?) ?? const [];
      for (final raw in rawItems.whereType<Map<String, dynamic>>()) {
        final rid = raw['ranobedbId'] as int? ?? 0;
        final title = (raw['title'] as String? ?? '').trim();
        if (title.isEmpty || (rid > 0 && !seenId.add(rid))) continue;

        final tags = (raw['tags'] as List<dynamic>?)
                ?.map((e) => e.toString().toLowerCase())
                .toList() ??
            const [];
        final genres = (raw['genres'] as List<dynamic>?)
                ?.map((e) => e.toString().toLowerCase())
                .toList() ??
            const [];
        final isNsfw = tags.contains('erotica') ||
            tags.contains('hentai') ||
            tags.contains('adult') ||
            genres.contains('hentai') ||
            genres.contains('erotica');
        if (!includeNsfw && isNsfw) continue;

        final lang = (raw['cat'] as String? ?? raw['lang'] as String? ?? 'en').trim();
        final catLabel = lang == 'ut' ? 'FanTL' : 'Official';
        final date = (raw['date'] as String?) ?? '';

        items.add(MangaSummary(
          id: 'bk_${rid}_$lang',
          title: title,
          url: rid > 0
              ? 'https://bunkobon.moe/series/$rid/$lang'
              : 'https://bunkobon.moe/${raw['path'] ?? ''}',
          coverImage: rid > 0
              ? 'https://bunkobon.moe/data/official/covers/$rid.webp'
              : '',
          latestChapter: date.isNotEmpty ? '$catLabel • $date' : catLabel,
          status: catLabel,
          source: 'novel',
          type: 'novel',
          year: int.tryParse(date.split('-').first),
          updatedAt: date,
          isNsfw: isNsfw,
        ));
      }
    }
    return items;
  }

  Future<List<MangaSummary>> _browseAnimeAnyway({String query = ''}) async {
    final vols = await _fetchAnimeAnywayVolumes();
    final grouped = <String, List<NovelVolume>>{};
    for (final v in vols) {
      final entry = _aaSeriesIndex[v.id];
      final seriesTitle = entry?.seriesTitle ?? v.title;
      grouped.putIfAbsent(seriesTitle, () => []).add(v);
    }

    final qNorm = normTitle(query);
    final out = <MangaSummary>[];
    grouped.forEach((seriesTitle, sVols) {
      if (qNorm.isNotEmpty &&
          !normTitle(seriesTitle).contains(qNorm) &&
          !qNorm.contains(normTitle(seriesTitle))) {
        if (!seriesTitle.toLowerCase().contains(query.toLowerCase())) return;
      }
      final latest = sVols.first;
      out.add(MangaSummary(
        id: 'aa_${normTitle(seriesTitle)}',
        title: seriesTitle,
        url: 'https://animeanyway.com/volumes',
        coverImage: latest.coverImage ?? '',
        latestChapter: '${latest.title} (${latest.chapters.length} ch)',
        status: 'Ongoing',
        source: 'novel',
        type: 'novel',
        updatedAt: latest.releaseDate,
      ));
    });
    return out;
  }

  /// Builds the live AnimeAnyway chapter URL from a volume entry's routing flags.
  /// - Root-path series (`seriesUsesRootPath == true || hasNoSeries == true || series.isEmpty`):
  ///   `https://animeanyway.com/$volKey/$chKey`
  /// - Namespaced series:
  ///   `https://animeanyway.com/$series/$volKey/$chKey`
  static String buildAnimeAnywayChapterUrl({
    required String volKey,
    required String chKey,
    String? seriesSlug,
    bool seriesUsesRootPath = false,
    bool hasNoSeries = false,
  }) {
    final cleanVol = volKey.trim();
    final cleanCh = chKey.trim();
    final cleanSeries = (seriesSlug ?? '').trim();
    if (seriesUsesRootPath || hasNoSeries || cleanSeries.isEmpty) {
      return 'https://animeanyway.com/$cleanVol/$cleanCh';
    }
    return 'https://animeanyway.com/$cleanSeries/$cleanVol/$cleanCh';
  }

  /// Returns the alternate AnimeAnyway route (`/$seriesSlug/$volKey/$chKey` <-> `/$volKey/$chKey`)
  /// for automatic 404 fallback, or `null` if no alternate route can be formed.
  static String? alternateAnimeAnywayUrl(NovelChapter chapter) {
    final uri = Uri.tryParse(chapter.url.trim());
    if (uri == null) return null;
    final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    final cleanVol = (chapter.volKeyword ?? '').trim();
    final cleanCh = (chapter.chKeyword ?? '').trim();
    final cleanSeries = (chapter.seriesSlug ?? '').trim();

    if (segs.length == 3) {
      // Currently /$series/$vol/$ch -> alternate /$vol/$ch
      final vol = cleanVol.isNotEmpty ? cleanVol : segs[1];
      final ch = cleanCh.isNotEmpty ? cleanCh : segs[2];
      if (vol.isEmpty || ch.isEmpty) return null;
      return 'https://animeanyway.com/$vol/$ch';
    }
    if (segs.length == 2 && cleanSeries.isNotEmpty) {
      // Currently /$vol/$ch -> alternate /$series/$vol/$ch
      final vol = cleanVol.isNotEmpty ? cleanVol : segs[0];
      final ch = cleanCh.isNotEmpty ? cleanCh : segs[1];
      if (vol.isEmpty || ch.isEmpty) return null;
      return 'https://animeanyway.com/$cleanSeries/$vol/$ch';
    }
    return null;
  }

  /// Clears the cached AnimeAnyway `/volumes` index so the next lookup refreshes slugs.
  void invalidateAnimeAnywayCache() {
    _animeAnywayVolumesCache = null;
  }

  Future<List<NovelVolume>> _fetchAnimeAnywayVolumes({bool forceRefresh = false}) async {
    if (!forceRefresh &&
        _animeAnywayVolumesCache != null &&
        _animeAnywayVolumesCache!.isNotEmpty) {
      return _animeAnywayVolumesCache!;
    }
    final res = await _client
        .get(Uri.parse('https://animeanyway.com/volumes'), headers: const {'User-Agent': _ua})
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) return const [];
    final body = decodeHttpBody(res);
    final m = RegExp(r'__NEXT_DATA__[^>]*>(.*?)</script>', dotAll: true).firstMatch(body);
    if (m == null) return const [];
    final json = jsonDecode(m.group(1)!) as Map<String, dynamic>;
    final rawVols =
        (json['props']?['pageProps']?['vols'] as List<dynamic>?) ?? const [];

    final parsed = <NovelVolume>[];
    for (final rv in rawVols.whereType<Map<String, dynamic>>()) {
      final seriesTitle = (rv['seriesTitle'] as String? ?? 'Light Novel').trim();
      final seriesSlug = (rv['series'] as String? ?? '').trim();
      final seriesUsesRootPath = rv['seriesUsesRootPath'] == true;
      final hasNoSeries = rv['hasNoSeries'] == true;
      final volTitle = (rv['title'] as String? ?? rv['displayTitle'] as String? ?? 'Volume').trim();
      final volKey = (rv['volkeyword'] as String? ?? '').trim();
      final releaseDate = (rv['releaseDate'] as String?)?.trim();
      final img = (rv['mainImage']?['asset']?['url'] as String?)?.trim();
      if (img != null && img.contains('cdn.sanity.io/images/')) {
        final slash = img.lastIndexOf('/');
        if (slash > 0) _aaSanityImagePrefix = img.substring(0, slash);
      }
      final rawChs = (rv['chapters'] as List<dynamic>?) ?? const [];
      final chapters = <NovelChapter>[];
      for (final rc in rawChs.whereType<Map<String, dynamic>>()) {
        final ck = (rc['chkeyword'] as String? ?? '').trim();
        final cTitle = (rc['title'] as String? ?? ck).trim();
        if (ck.isEmpty) continue;
        final chUrl = buildAnimeAnywayChapterUrl(
          volKey: volKey,
          chKey: ck,
          seriesSlug: seriesSlug,
          seriesUsesRootPath: seriesUsesRootPath,
          hasNoSeries: hasNoSeries,
        );
        chapters.add(NovelChapter(
          title: cTitle,
          url: chUrl,
          volKeyword: volKey,
          chKeyword: ck,
          seriesSlug: seriesSlug.isNotEmpty ? seriesSlug : null,
        ));
      }
      final fullVolTitle = volTitle;
      final vol = NovelVolume(
        id: 'aa_${volKey}_${rv['_id'] ?? parsed.length}',
        title: fullVolTitle,
        volumeNumber: extractVolumeNumber('$volKey $volTitle'),
        releaseDate: releaseDate,
        coverImage: img,
        sourceName: 'animeanyway',
        sourceBadge: 'AnimeAnyway${releaseDate != null ? " • $releaseDate" : ""}',
        readerType: 'animeanyway',
        chapters: chapters,
      );
      parsed.add(vol);
      _aaSeriesIndex[vol.id] = (volume: vol, seriesTitle: seriesTitle);
    }
    _animeAnywayVolumesCache = parsed;
    return parsed;
  }

  Future<List<MangaSummary>> _browseCyrisia({
    int page = 1,
    bool includeNsfw = false,
  }) async {
    final res = await _client
        .get(Uri.parse('https://cyrisia.com/api/bookshelf?page=$page'), headers: const {'User-Agent': _ua})
        .timeout(const Duration(seconds: 14));
    if (res.statusCode != 200) return const [];
    final rawList = jsonDecode(decodeHttpBody(res)) as List<dynamic>;
    final start = ((page - 1) * 24).clamp(0, rawList.length);
    final slice = rawList.skip(start).take(36);
    final items = <MangaSummary>[];
    for (final raw in slice.whereType<Map<String, dynamic>>()) {
      final kind = (raw['kind'] as String? ?? '').toLowerCase();
      if (kind == 'comic' || kind == 'manga' || kind == 'manhwa') continue;
      final name = (raw['name'] as String? ?? '').trim();
      if (name.isEmpty) continue;
      final mature = raw['mature'] == true || raw['mature'] == 1;
      if (!includeNsfw && mature) continue;
      final count = raw['count'] as int? ?? 0;
      final epubs = (raw['epubs'] as List<dynamic>?) ?? const [];
      final firstFile = epubs.isNotEmpty ? epubs.first.toString() : '';
      final cover = firstFile.isNotEmpty
          ? 'https://cyrisia.com/api/cover?series=${Uri.encodeQueryComponent(name)}&v=${Uri.encodeQueryComponent(firstFile)}'
          : '';
      items.add(MangaSummary(
        id: 'cy_${Uri.encodeComponent(name)}',
        title: name,
        url: 'https://cyrisia.com/series/${Uri.encodeComponent(name)}',
        coverImage: cover,
        latestChapter: kind == 'webnovel' ? '$count ch' : '$count vols',
        status: kind.isNotEmpty ? kind : 'Light Novel',
        source: 'novel',
        type: 'novel',
        isNsfw: mature,
      ));
    }
    return items;
  }

  Future<List<MangaSummary>> _searchCyrisia(
    String query, {
    int limit = 20,
    bool includeNsfw = false,
  }) async {
    if (_cyrisiaTitlesCache == null) {
      final res = await _client
          .get(Uri.parse('https://cyrisia.com/api/titles'), headers: const {'User-Agent': _ua})
          .timeout(const Duration(seconds: 15));
      if (res.statusCode == 200) {
        _cyrisiaTitlesCache = jsonDecode(decodeHttpBody(res)) as List<dynamic>;
      }
    }
    final list = _cyrisiaTitlesCache ?? const [];
    final qNorm = normTitle(query);
    if (qNorm.isEmpty) return const [];

    final prefixMatches = <String>[];
    final containsMatches = <String>[];

    for (final entry in list) {
      if (entry is! List || entry.isEmpty) continue;
      final name = entry[0].toString();
      final mature = entry.length > 1 && (entry[1] == 1 || entry[1] == true);
      if (!includeNsfw && mature) continue;
      // Filter pure manga/comic duplicates when novel match exists
      final lower = name.toLowerCase();
      if (lower.endsWith('(comic)') || lower.endsWith('(manga)')) continue;

      final folded = normTitle(name);
      if (folded.startsWith(qNorm)) {
        prefixMatches.add(name);
      } else if (folded.contains(qNorm)) {
        containsMatches.add(name);
      }
      if (prefixMatches.length + containsMatches.length >= limit) break;
    }

    final combined = [...prefixMatches, ...containsMatches].take(limit);
    return combined.map((name) {
      return MangaSummary(
        id: 'cy_${Uri.encodeComponent(name)}',
        title: name,
        url: 'https://cyrisia.com/series/${Uri.encodeComponent(name)}',
        coverImage: 'https://cyrisia.com/api/cover?series=${Uri.encodeQueryComponent(name)}',
        latestChapter: 'Cyrisia',
        status: 'Light Novel',
        source: 'novel',
        type: 'novel',
      );
    }).toList();
  }

  /// Rewrites Google Drive share URLs (`/file/d/{id}/view`, `?id={id}`)
  /// into direct export download URLs. Returns `null` if not a Drive link.
  static String? resolveGoogleDriveDirectUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return null;
    final host = uri.host.toLowerCase();
    if (!host.contains('drive.google.com') &&
        !host.contains('docs.google.com') &&
        !host.contains('drive.usercontent.google.com')) {
      return null;
    }

    final fileDMatch = RegExp(r'/file/d/([a-zA-Z0-9_-]+)').firstMatch(uri.path);
    final id = fileDMatch?.group(1) ?? uri.queryParameters['id']?.trim();
    if (id == null || id.isEmpty) return null;
    return 'https://drive.google.com/uc?export=download&id=$id';
  }

  /// Classifies a volume link from Sway Translations into either a native EPUB
  /// download (`sway_epub`) or an external fallback (`MEGA`, `MediaFire`, `PDF`, etc.).
  static ({String? epubUrl, String? externalUrl, bool isPdfOnly, String? hostLabel})
      classifySwayLink(String url, String linkText) {
    final trimmed = url.trim();
    final lowerUrl = trimmed.toLowerCase();
    final pathNoQuery = lowerUrl.split('?').first.split('#').first;
    final lowerText = linkText.toLowerCase();

    final driveDirect = resolveGoogleDriveDirectUrl(trimmed);
    if (driveDirect != null) {
      final isExplicitPdf =
          RegExp(r'\bpdf\b').hasMatch(lowerText) && !lowerText.contains('epub');
      if (isExplicitPdf) {
        return (
          epubUrl: null,
          externalUrl: trimmed,
          isPdfOnly: true,
          hostLabel: 'PDF',
        );
      }
      return (
        epubUrl: driveDirect,
        externalUrl: null,
        isPdfOnly: false,
        hostLabel: 'Google Drive EPUB',
      );
    }

    if (pathNoQuery.endsWith('.epub')) {
      return (
        epubUrl: trimmed,
        externalUrl: null,
        isPdfOnly: false,
        hostLabel: 'Direct EPUB',
      );
    }

    if (pathNoQuery.endsWith('.pdf')) {
      return (
        epubUrl: null,
        externalUrl: trimmed,
        isPdfOnly: true,
        hostLabel: 'PDF',
      );
    }

    String hostLabel = 'External Link';
    if (lowerUrl.contains('mega.nz') || lowerUrl.contains('mega.co.nz')) {
      hostLabel = 'MEGA';
    } else if (lowerUrl.contains('mediafire.com')) {
      hostLabel = 'MediaFire';
    } else if (lowerUrl.contains('1fichier.com')) {
      hostLabel = '1Fichier';
    } else if (lowerUrl.contains('workupload.com')) {
      hostLabel = 'Workupload';
    } else if (RegExp(r'\bpdf\b').hasMatch(lowerText) &&
        !lowerText.contains('epub')) {
      hostLabel = 'PDF';
    }
    return (
      epubUrl: null,
      externalUrl: trimmed,
      isPdfOnly: hostLabel == 'PDF',
      hostLabel: hostLabel,
    );
  }

  static bool _isLikelyNonVolumeNavLink(String url, String label) {
    final lower = url.toLowerCase();
    if (lower.isEmpty ||
        lower.startsWith('#') ||
        lower.startsWith('mailto:') ||
        lower.startsWith('javascript:')) {
      return true;
    }
    if (lower.contains('wordpress.com') ||
        lower.contains('swaytranslations.wordpress.com') ||
        lower.contains('ko-fi.com') ||
        lower.contains('patreon.com') ||
        lower.contains('discord.gg') ||
        lower.contains('discord.com') ||
        lower.contains('twitter.com') ||
        lower.contains('x.com/')) {
      if (!lower.endsWith('.epub') && !lower.endsWith('.pdf')) {
        return true;
      }
    }
    final cleanLabel = label.trim().toLowerCase();
    if (cleanLabel == 'home' ||
        cleanLabel == 'about' ||
        cleanLabel == 'donate' ||
        cleanLabel == 'discord' ||
        cleanLabel == 'skip to content') {
      return true;
    }
    return false;
  }

  /// Parses a Sway Translations WordPress page HTML into volume entries,
  /// labeling them `Fan Translation • Sway` and resolving Google Drive / EPUB / external links.
  static List<NovelVolume> parseSwayPageHtml({
    required String html,
    required String seriesTitle,
    String? pageUrl,
    String? coverImage,
    String? releaseDate,
  }) {
    if (html.trim().isEmpty) return const [];
    final doc = html_parser.parse(html);
    final root = doc.querySelector('.entry-content, article, main') ?? doc.body ?? doc.documentElement;
    if (root == null) return const [];

    String? resolvedCover = coverImage;
    if (resolvedCover == null || resolvedCover.isEmpty) {
      for (final img in root.querySelectorAll('img')) {
        final src = (img.attributes['src'] ?? img.attributes['data-src'] ?? '').trim();
        if (src.startsWith('http') &&
            !src.contains('gravatar') &&
            !src.contains('emoji')) {
          resolvedCover = src;
          break;
        }
      }
    }

    final collected = <NovelVolume>[];
    final anchors = root.querySelectorAll('a[href]');
    String lastHeading = '';

    // Track preceding heading for links when possible
    final allElements = root.querySelectorAll('h1, h2, h3, h4, p, li, a');
    final elementHeading = <Object, String>{};
    for (final el in allElements) {
      final tag = (el.localName ?? '').toLowerCase();
      if (tag == 'h1' || tag == 'h2' || tag == 'h3' || tag == 'h4') {
        final t = el.text.replaceAll(RegExp(r'\s+'), ' ').trim();
        if (t.isNotEmpty) lastHeading = t;
      } else if (tag == 'a') {
        elementHeading[el] = lastHeading;
      }
    }

    for (final a in anchors) {
      final rawHref = (a.attributes['href'] ?? '').trim();
      if (_isLikelyNonVolumeNavLink(rawHref, a.text)) continue;

      final anchorText = a.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      final parentText =
          a.parent?.text.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
      final heading = elementHeading[a] ?? '';

      String combinedLabel = anchorText;
      if (extractVolumeNumber(combinedLabel) == null &&
          extractVolumeNumber(parentText) != null &&
          parentText.length <= 120) {
        combinedLabel = parentText;
      } else if (extractVolumeNumber(combinedLabel) == null &&
          extractVolumeNumber(heading) != null) {
        combinedLabel = heading;
      }

      final lowerHref = rawHref.toLowerCase();
      final lowerCombo = '$anchorText $parentText'.toLowerCase();
      final isRelevantDownload = lowerHref.contains('drive.google.com') ||
          lowerHref.contains('docs.google.com') ||
          lowerHref.contains('.epub') ||
          lowerHref.contains('.pdf') ||
          lowerHref.contains('mega.nz') ||
          lowerHref.contains('mega.co.nz') ||
          lowerHref.contains('mediafire.com') ||
          lowerHref.contains('1fichier.com') ||
          lowerHref.contains('workupload.com') ||
          lowerCombo.contains('epub') ||
          lowerCombo.contains('download') ||
          extractVolumeNumber(combinedLabel) != null;
      if (!isRelevantDownload) continue;

      final classified = classifySwayLink(rawHref, '$anchorText $parentText');
      final volNum = extractVolumeNumber('$combinedLabel $rawHref');
      var cleanTitle = combinedLabel
          .replaceAll(RegExp(r'\b(download|mirror|link)\b', caseSensitive: false), '')
          .replaceAll(RegExp(r'\s*[:\-–|]+\s*$'), '')
          .trim();
      if (cleanTitle.isEmpty ||
          cleanTitle.toLowerCase() == 'epub' ||
          cleanTitle.toLowerCase() == 'pdf' ||
          cleanTitle.toLowerCase() == 'google drive' ||
          cleanTitle.toLowerCase() == 'mega') {
        cleanTitle = volNum != null
            ? 'Volume ${_formatCanonicalVol(volNum)}'
            : '$seriesTitle EPUB';
      }

      collected.add(NovelVolume(
        id: 'sway_${normTitle(seriesTitle)}_${volNum != null ? _formatCanonicalVol(volNum) : rawHref.hashCode}',
        title: cleanTitle,
        volumeNumber: volNum,
        releaseDate: releaseDate,
        coverImage: resolvedCover,
        sourceName: 'sway',
        sourceBadge: 'Fan Translation • Sway',
        readerType: classified.epubUrl != null ? 'sway_epub' : 'external_link',
        epubUrl: classified.epubUrl,
        externalUrl: classified.externalUrl,
        isPdfOnly: classified.isPdfOnly,
        downloadHostLabel: classified.hostLabel,
        headers: const {'User-Agent': _ua},
      ));
    }

    // If a single volume row had both Drive/EPUB and MEGA/PDF links, keep native EPUB per volume
    final byVol = <String, NovelVolume>{};
    for (final v in collected) {
      final key = v.volumeNumber != null
          ? 'vol:${_formatCanonicalVol(v.volumeNumber!)}'
          : 'title:${normTitle(v.title)}';
      final prev = byVol[key];
      if (prev == null || (!prev.isEpubBacked && v.isEpubBacked)) {
        byVol[key] = v;
      }
    }
    return byVol.values.toList();
  }

  static String _formatCanonicalVol(double v) {
    if ((v - v.roundToDouble()).abs() < 0.0001) {
      return v.round().toString();
    }
    return v.toString();
  }

  static int _volumeSourcePriority(NovelVolume v) {
    if (v.hasExternalFallback) return 0;
    if (v.sourceName == 'archive_org') return 1;
    if (v.sourceName == 'sway') return 2;
    if (v.sourceName == 'cyrisia') return v.isEpubBacked ? 3 : 2;
    if (v.sourceName == 'bunkobon' && v.sourceBadge.contains('FanTL')) return 3;
    if (v.sourceName == 'animeanyway') return 4;
    if (v.sourceName == 'bunkobon') return 5; // Official
    return 2;
  }

  /// Merges and deduplicates volumes across Official, AnimeAnyway, Cyrisia, Sway,
  /// and Internet Archive by canonical scoped volume key (preserving Year/Arc/Part
  /// qualifiers such as `y3:vol:5` vs `y2:vol:5` vs `main:vol:5`), keeping
  /// higher-priority Official / readable editions when overlap occurs.
  static List<NovelVolume> mergeAndDeduplicateVolumes(List<NovelVolume> all) {
    final merged = <String, NovelVolume>{};
    for (final v in all) {
      final key = canonicalVolumeKey(v);
      final prev = merged[key];
      if (prev == null) {
        merged[key] = v;
        continue;
      }
      final pPrev = _volumeSourcePriority(prev);
      final pCurr = _volumeSourcePriority(v);
      if (pCurr > pPrev) {
        merged[key] = v.copyWith(
          torrentUrl: v.torrentUrl ?? prev.torrentUrl,
          coverImage: (v.coverImage != null && v.coverImage!.isNotEmpty)
              ? v.coverImage
              : prev.coverImage,
          releaseDate: v.releaseDate ?? prev.releaseDate,
        );
      } else {
        merged[key] = prev.copyWith(
          torrentUrl: prev.torrentUrl ?? v.torrentUrl,
          coverImage: (prev.coverImage != null && prev.coverImage!.isNotEmpty)
              ? prev.coverImage
              : v.coverImage,
          releaseDate: prev.releaseDate ?? v.releaseDate,
        );
      }
    }
    return merged.values.toList();
  }

  Future<List<_SwaySeriesEntry>> _fetchSwaySeriesIndex() async {
    if (_swaySeriesCache != null) {
      return _swaySeriesCache!;
    }

    final entries = <_SwaySeriesEntry>[];
    // 1. Primary: Unauthenticated WordPress.com REST API
    try {
      final res = await _client
          .get(Uri.parse(_swayWpApiUrl), headers: const {'User-Agent': _ua})
          .timeout(const Duration(seconds: 12));
      if (res.statusCode == 200) {
        final decoded = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
        if (decoded is List) {
          for (final raw in decoded.whereType<Map<String, dynamic>>()) {
            final rawTitle = (raw['title']?['rendered'] ?? '').toString();
            final title = html_parser.parseFragment(rawTitle).text?.trim() ?? '';
            final contentHtml = (raw['content']?['rendered'] ?? '').toString();
            final pageUrl = (raw['link'] ?? '').toString().trim();
            final id = (raw['id'] ?? title.hashCode).toString();
            final date = (raw['modified'] ?? raw['date'] ?? '')
                .toString()
                .split('T')
                .first
                .trim();
            final lowerTitle = title.toLowerCase();
            if (title.isEmpty ||
                contentHtml.trim().isEmpty ||
                lowerTitle == 'about' ||
                lowerTitle == 'home' ||
                lowerTitle == 'contact' ||
                lowerTitle == 'faq') {
              continue;
            }
            String cover = '';
            final jetpackImg = (raw['jetpack_featured_media_url'] ?? '').toString().trim();
            if (jetpackImg.startsWith('http')) {
              cover = jetpackImg;
            } else {
              final imgMatch = RegExp(
                r'<img[^>]+src=["\x27](https?://[^"\x27]+)["\x27]',
                caseSensitive: false,
              ).firstMatch(contentHtml);
              if (imgMatch != null) cover = imgMatch.group(1)!;
            }
            entries.add(_SwaySeriesEntry(
              id: id,
              title: title,
              pageUrl: pageUrl.isNotEmpty ? pageUrl : _swaySiteUrl,
              coverImage: cover,
              contentHtml: contentHtml,
              date: date,
            ));
          }
          if (entries.isNotEmpty) {
            _swaySeriesCache = entries;
            return entries;
          }
        }
      }
    } catch (_) {}

    // 2. Fallback: Direct HTML fetch from Sway Translations site
    try {
      final homeRes = await _client
          .get(Uri.parse(_swaySiteUrl), headers: const {'User-Agent': _ua})
          .timeout(const Duration(seconds: 12));
      if (homeRes.statusCode == 200) {
        final doc = html_parser.parse(utf8.decode(homeRes.bodyBytes, allowMalformed: true));
        final seenUrls = <String>{};
        final pageCandidates = <({String title, String url})>[];
        for (final a in doc.querySelectorAll('a[href*="swaytranslations.wordpress.com"]')) {
          final href = (a.attributes['href'] ?? '').trim();
          final text = a.text.replaceAll(RegExp(r'\s+'), ' ').trim();
          if (href.isEmpty || text.length < 3) continue;
          final lower = text.toLowerCase();
          if (lower == 'home' || lower == 'about' || lower == 'sway translations') {
            continue;
          }
          final uri = Uri.tryParse(href);
          if (uri == null || uri.pathSegments.where((s) => s.isNotEmpty).isEmpty) {
            continue;
          }
          if (seenUrls.add(href)) {
            pageCandidates.add((title: text, url: href));
          }
        }

        final fetchedPages = await Future.wait(
          pageCandidates.take(15).map((cand) async {
            try {
              final pRes = await _client
                  .get(Uri.parse(cand.url), headers: const {'User-Agent': _ua})
                  .timeout(const Duration(seconds: 10));
              if (pRes.statusCode != 200) return null;
              return _SwaySeriesEntry(
                id: cand.url.hashCode.toString(),
                title: cand.title,
                pageUrl: cand.url,
                contentHtml: utf8.decode(pRes.bodyBytes, allowMalformed: true),
              );
            } catch (_) {
              return null;
            }
          }),
        );
        for (final p in fetchedPages.whereType<_SwaySeriesEntry>()) {
          entries.add(p);
        }
        _swaySeriesCache = entries;
      }
    } catch (_) {}

    return entries;
  }

  Future<List<MangaSummary>> _browseSwaySeries({String query = ''}) async {
    final entries = await _fetchSwaySeriesIndex();
    final qNorm = normTitle(query);
    final out = <MangaSummary>[];
    for (final e in entries) {
      final tNorm = normTitle(e.title);
      if (qNorm.isNotEmpty &&
          !tNorm.contains(qNorm) &&
          !qNorm.contains(tNorm) &&
          !e.title.toLowerCase().contains(query.toLowerCase())) {
        continue;
      }
      out.add(MangaSummary(
        id: 'sway_${e.id}',
        title: e.title,
        url: e.pageUrl,
        coverImage: e.coverImage,
        latestChapter: 'Fan Translation • Sway',
        status: 'Fan Translation',
        source: 'novel',
        type: 'novel',
        updatedAt: e.date,
      ));
    }
    return out;
  }

  /// Fetches full Light Novel details & cleanly **volume-grouped** entries
  /// merging Official Bunkobon, AnimeAnyway, Cyrisia, Sway Translations, and Internet Archive.
  Future<NovelSeriesDetail> getNovelDetail(MangaSummary summary) async {
    final targetNorm = normTitle(summary.title);
    final volumes = <NovelVolume>[];
    final sourcesUsed = <String>[];
    String primaryDescription = '';
    String archiveDescription = '';
    final mergedAuthors = <String>[];
    final seenAuthorKeys = <String>{};
    void addAuthors(Iterable<String> list) {
      for (final a in list) {
        final clean = a.trim();
        if (clean.isEmpty) continue;
        if (seenAuthorKeys.add(clean.toLowerCase())) {
          mergedAuthors.add(clean);
        }
      }
    }

    addAuthors(summary.authors);
    List<String> genres = const [];
    int? malId = summary.malId;
    String coverImage = summary.coverImage;

    final tasks = <Future<void>>[];

    // 1. Check AnimeAnyway matching volumes (latest translations like COTE Y3V5)
    final candidateNorms = <String>{
      targetNorm,
      normTitle(_stripNovelEditionSuffix(summary.title)),
      for (final alt in summary.altTitles) ...[
        normTitle(alt),
        normTitle(_stripNovelEditionSuffix(alt)),
      ],
    }..removeWhere((n) => n.isEmpty);
    if (candidateNorms.any((n) => n.contains('youkosojitsuryoku'))) {
      candidateNorms.add('classroomoftheelite');
    }

    tasks.add(() async {
      try {
        final aaVols = await _fetchAnimeAnywayVolumes();
        for (final v in aaVols) {
          final st = _aaSeriesIndex[v.id]?.seriesTitle ?? '';
          final stNorm = normTitle(st);
          final stBaseNorm = normTitle(_stripNovelEditionSuffix(st));
          final matches = candidateNorms.any((cn) =>
              stNorm == cn ||
              stBaseNorm == cn ||
              (cn.length >= 6 &&
                  (stNorm.contains(cn) || cn.contains(stNorm) ||
                      stBaseNorm.contains(cn) || cn.contains(stBaseNorm))));
          if (matches) {
            volumes.add(v);
          }
        }
      } catch (_) {}
    }());

    // 2. Check Bunkobon series ID (either from bk_<id>_<lang> or catalog search)
    tasks.add(() async {
      try {
        int? rid;
        final idMatch = RegExp(r'^bk_(\d+)').firstMatch(summary.id);
        if (idMatch != null) {
          rid = int.tryParse(idMatch.group(1)!);
        } else {
          final hits = await _browseBunkobon(
            query: summary.title,
            page: 1,
            limit: 6,
            includeNsfw: true,
          );
          for (final h in hits) {
            if (normTitle(h.title) == targetNorm || normTitle(h.title).contains(targetNorm)) {
              rid = int.tryParse(RegExp(r'^bk_(\d+)').firstMatch(h.id)?.group(1) ?? '');
              break;
            }
          }
        }

        if (rid != null && rid > 0) {
          final resPair = await Future.wait([
            _client.get(Uri.parse('https://bunkobon.moe/api/series?id=$rid&lang=en'), headers: const {'User-Agent': _ua}),
            _client.get(Uri.parse('https://bunkobon.moe/api/series?id=$rid&lang=ut'), headers: const {'User-Agent': _ua}),
          ]);

          final seenBookIds = <int>{};
          for (int idx = 0; idx < resPair.length; idx++) {
            final res = resPair[idx];
            if (res.statusCode != 200) continue;
            final lang = idx == 0 ? 'en' : 'ut';
            final data = jsonDecode(decodeHttpBody(res)) as Map<String, dynamic>;
            if (malId == null && data['mal_id'] is int) malId = data['mal_id'] as int;
            if (primaryDescription.isEmpty) {
              final rawDesc = (data['book_description']?['description'] ?? data['description'] ?? '').toString();
              if (rawDesc.trim().isNotEmpty) {
                primaryDescription = rawDesc.replaceAll(RegExp(r'\[From [^\]]+\]\([^)]+\)'), '').trim();
              }
            }
            if (data['staff'] is List) {
              addAuthors(
                (data['staff'] as List)
                    .whereType<Map<String, dynamic>>()
                    .map((s) => (s['name'] ?? s['name_en'] ?? '').toString()),
              );
            }
            if (coverImage.isEmpty) {
              coverImage = 'https://bunkobon.moe/data/official/covers/$rid.webp';
            }
            final books = (data['books'] as List<dynamic>?) ?? const [];
            for (final b in books.whereType<Map<String, dynamic>>()) {
              final bid = b['id'] as int? ?? 0;
              if (bid <= 0 || !seenBookIds.add(bid)) continue;
              final bTitle = (b['title'] ?? b['romaji'] ?? 'Volume').toString().trim();
              final cDate = (b['c_release_date'] ?? b['release_date'] ?? '').toString();
              final bImg = b['image'] != null
                  ? 'https://bunkobon.moe/data/official/books/covers/$bid.webp'
                  : coverImage;
              volumes.add(NovelVolume(
                id: 'bk_book_${bid}_$lang',
                title: bTitle,
                volumeNumber: extractVolumeNumber(bTitle),
                releaseDate: cDate.length == 8
                    ? '${cDate.substring(0, 4)}-${cDate.substring(4, 6)}-${cDate.substring(6, 8)}'
                    : (cDate.isNotEmpty ? cDate : null),
                coverImage: bImg,
                sourceName: 'bunkobon',
                sourceBadge: lang == 'en' ? 'Bunkobon • Official' : 'Bunkobon • FanTL',
                readerType: 'bunkobon_epub',
                epubUrl: 'https://bunkobon.moe/api/reader-epub?id=$bid&lang=$lang',
                headers: const {'User-Agent': _ua},
              ));
            }
            if (books.isNotEmpty && !sourcesUsed.contains('Bunkobon')) {
              sourcesUsed.add('Bunkobon');
            }
          }
        }
      } catch (_) {}
    }());

    // 3. Check Cyrisia series page (for additional/latest volumes or WebNovels)
    tasks.add(() async {
      try {
        final seriesUrl = summary.id.startsWith('cy_')
            ? summary.url
            : 'https://cyrisia.com/series/${Uri.encodeComponent(summary.title)}';
        final res = await _client
            .get(Uri.parse(seriesUrl), headers: const {'User-Agent': _ua})
            .timeout(const Duration(seconds: 12));
        if (res.statusCode == 200) {
          final cyVols = _parseCyrisiaSeriesPage(decodeHttpBody(res), summary.title);
          if (cyVols.isNotEmpty) {
            volumes.addAll(cyVols);
            if (!sourcesUsed.contains('Cyrisia')) sourcesUsed.add('Cyrisia');
          }
        }
      } catch (_) {}
    }());

    // 4. Check Sway Translations WP REST + HTML fan translations
    tasks.add(() async {
      try {
        final swayIndex = await _fetchSwaySeriesIndex();
        for (final entry in swayIndex) {
          final eNorm = normTitle(entry.title);
          final matches = summary.id == 'sway_${entry.id}' ||
              eNorm == targetNorm ||
              (targetNorm.length >= 6 &&
                  (eNorm.contains(targetNorm) || targetNorm.contains(eNorm)));
          if (!matches) continue;
          final parsedVols = parseSwayPageHtml(
            html: entry.contentHtml,
            seriesTitle: entry.title,
            pageUrl: entry.pageUrl,
            coverImage: entry.coverImage.isNotEmpty ? entry.coverImage : coverImage,
          );
          if (parsedVols.isNotEmpty) {
            volumes.addAll(parsedVols);
            if (!sourcesUsed.contains('Sway Translations')) {
              sourcesUsed.add('Sway Translations');
            }
          }
        }
      } catch (_) {}
    }());

    // 5. Check Internet Archive open EPUB books (`mediatype:texts`)
    tasks.add(() async {
      try {
        ArchiveTextDetail? detail;
        if (summary.id.startsWith('ia_')) {
          detail = await _archiveOrg.getTextItemFiles(summary.id);
        } else if (summary.title.trim().length >= 3) {
          final hits = await _archiveOrg.searchTexts(summary.title, rows: 3, page: 1);
          for (final h in hits) {
            final hNorm = normTitle(h.title);
            if (hNorm == targetNorm ||
                (targetNorm.length >= 6 &&
                    (hNorm.contains(targetNorm) || targetNorm.contains(hNorm)))) {
              detail = await _archiveOrg.getTextItemFiles(h.identifier);
              if (detail != null && detail.epubFiles.isNotEmpty) break;
            }
          }
        }
        if (detail != null && detail.epubFiles.isNotEmpty) {
          if (archiveDescription.isEmpty && detail.item.description.isNotEmpty) {
            archiveDescription = detail.item.description;
          }
          addAuthors(detail.item.creators);
          if (coverImage.isEmpty) {
            coverImage = detail.item.coverUrl;
          }
          final torrent = detail.primaryTorrentUrl;
          for (final epub in detail.epubFiles) {
            final volTitle = epub.displayTitle.isNotEmpty
                ? epub.displayTitle
                : detail.item.title;
            volumes.add(NovelVolume(
              id: 'ia_epub_${detail.item.identifier}_${epub.name.hashCode}',
              title: volTitle,
              volumeNumber: epub.volumeNumber ?? extractVolumeNumber(volTitle),
              releaseDate: detail.item.date.isNotEmpty ? detail.item.date : null,
              coverImage: detail.item.coverUrl,
              sourceName: 'archive_org',
              sourceBadge: 'Internet Archive • Open EPUB',
              readerType: 'archive_epub',
              epubUrl: epub.url,
              torrentUrl: torrent,
              headers: const {'User-Agent': _ua},
            ));
          }
          if (!sourcesUsed.contains('Internet Archive')) {
            sourcesUsed.add('Internet Archive');
          }
        }
      } catch (_) {}
    }());

    await Future.wait(tasks);

    final merged = mergeAndDeduplicateVolumes(volumes);

    // Sort volumes with highest Year/Arc & volume number first cleanly.
    merged.sort((a, b) => compareVolumes(a, b, ascending: false));

    // Derive sourcesUsed strictly from the final merged volume list so filter
    // chips always match the sources actually present.
    final finalSourcesUsed = <String>[];
    for (final v in merged) {
      final label = switch (v.sourceName) {
        'animeanyway' => 'AnimeAnyway',
        'bunkobon' => 'Bunkobon',
        'cyrisia' => 'Cyrisia',
        'sway' => 'Sway Translations',
        'archive_org' => 'Internet Archive',
        _ => v.sourceName,
      };
      if (label.isNotEmpty && !finalSourcesUsed.contains(label)) {
        finalSourcesUsed.add(label);
      }
    }

    final finalDescription = primaryDescription.isNotEmpty
        ? primaryDescription
        : archiveDescription;

    return NovelSeriesDetail(
      summary: summary.copyWith(
        malId: malId,
        coverImage: coverImage,
        authors: mergedAuthors.isNotEmpty ? mergedAuthors : summary.authors,
      ),
      authors: mergedAuthors,
      description: finalDescription,
      genres: genres,
      volumes: merged,
      sourcesUsed: finalSourcesUsed,
    );
  }

  List<NovelVolume> _parseCyrisiaSeriesPage(String html, String seriesTitle) {
    final doc = html_parser.parse(html);
    final epubLinks = <String, String>{}; // href -> text
    final txtChapters = <NovelChapter>[];

    for (final a in doc.querySelectorAll('a[href^="/read/"]')) {
      final href = (a.attributes['href'] ?? '').trim();
      final text = a.text.trim();
      if (href.isEmpty) continue;
      if (href.toLowerCase().contains('.epub')) {
        // Prefer clean v2 if both v1 and v2 exist
        epubLinks.putIfAbsent(href, () => text);
      } else if (href.toLowerCase().endsWith('.txt')) {
        txtChapters.add(NovelChapter(
          title: text.isNotEmpty ? text : href.split('/').last,
          url: 'https://cyrisia.com$href',
        ));
      }
    }

    final vols = <NovelVolume>[];
    epubLinks.forEach((href, label) {
      final rawFile = href.split('/').last;
      final decodedFile = Uri.decodeComponent(rawFile);
      final cleanTitle = (label.isNotEmpty ? label : decodedFile)
          .replaceAll(RegExp(r'\.epub$', caseSensitive: false), '')
          .replaceAll(RegExp(r'\s*\[[^\]]+\]\s*'), ' ')
          .replaceAll(RegExp(r'\s*\{[^}]+\}\s*'), ' ')
          .trim();
      final epubPath = href.replaceFirst('/read/', '/bibi-bookshelf/');
      vols.add(NovelVolume(
        id: 'cy_epub_${href.hashCode}',
        title: cleanTitle.isNotEmpty ? cleanTitle : decodedFile,
        volumeNumber: extractVolumeNumber(decodedFile),
        coverImage:
            'https://cyrisia.com/api/cover?series=${Uri.encodeQueryComponent(seriesTitle)}&v=${Uri.encodeQueryComponent(decodedFile)}',
        sourceName: 'cyrisia',
        sourceBadge: 'Cyrisia • EPUB',
        readerType: 'cyrisia_epub',
        epubUrl: 'https://cyrisia.com$epubPath',
        headers: {
          'User-Agent': _ua,
          'Referer': 'https://cyrisia.com$href',
        },
      ));
    });

    // If webnovel `.txt` chapters exist without EPUBs, group cleanly into 50-chapter Volumes/Arcs
    if (txtChapters.isNotEmpty) {
      const groupSize = 50;
      for (int start = 0; start < txtChapters.length; start += groupSize) {
        final end = (start + groupSize).clamp(0, txtChapters.length);
        final volIndex = (start ~/ groupSize) + 1;
        vols.add(NovelVolume(
          id: 'cy_web_${seriesTitle.hashCode}_$volIndex',
          title: 'Volume / Arc $volIndex (Ch. ${start + 1}–$end)',
          volumeNumber: volIndex.toDouble(),
          sourceName: 'cyrisia',
          sourceBadge: 'Cyrisia • WebNovel',
          readerType: 'cyrisia_txt',
          chapters: txtChapters.sublist(start, end),
        ));
      }
    }

    return vols;
  }

  static bool _isZipMagic(List<int> bytes) =>
      bytes.length >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4B;

  /// Parses Google Drive's virus-scan HTML warning page and returns the confirmed
  /// direct download URL (carrying `confirm`/`uuid`/`id`), or `null` if not found.
  static String? parseGoogleDriveConfirmUrl(String html, String originalUrl) {
    final doc = html_parser.parse(html);
    final form = doc.querySelector('form#download-form, form[action*="drive"]');
    if (form != null) {
      final action = (form.attributes['action'] ?? '').trim();
      final base = action.isNotEmpty
          ? Uri.parse(originalUrl).resolve(action)
          : Uri.parse('https://drive.usercontent.google.com/download');
      final params = Map<String, String>.from(base.queryParameters);
      for (final input in form.querySelectorAll('input')) {
        final name = (input.attributes['name'] ?? '').trim();
        final value = (input.attributes['value'] ?? '').trim();
        if (name.isNotEmpty) {
          params[name] = value;
        }
      }
      if (params.isNotEmpty) {
        return base.replace(queryParameters: params).toString();
      }
    }

    final confirmMatch = RegExp(
      r'href=["\x27]([^"\x27]*confirm=[^"\x27]+)["\x27]',
      caseSensitive: false,
    ).firstMatch(html);
    if (confirmMatch != null) {
      final rawHref = html_parser.parseFragment(confirmMatch.group(1)!).text ?? '';
      if (rawHref.isNotEmpty) {
        return Uri.parse(originalUrl).resolve(rawHref).toString();
      }
    }

    final tokenMatch = RegExp(r'confirm=([0-9A-Za-z_-]+)').firstMatch(html);
    final uuidMatch = RegExp(r'uuid=([0-9A-Za-z_-]+)').firstMatch(html);
    if (tokenMatch != null) {
      final orig = Uri.tryParse(originalUrl);
      final id = orig?.queryParameters['id'];
      if (id != null && id.isNotEmpty) {
        return Uri.https('drive.usercontent.google.com', '/download', {
          'id': id,
          'export': 'download',
          'confirm': tokenMatch.group(1)!,
          if (uuidMatch != null) 'uuid': uuidMatch.group(1)!,
        }).toString();
      }
    }
    return null;
  }

  /// Downloads EPUB bytes from [rawUrl], handling Google Drive share links and
  /// virus-scan HTML confirmation pages automatically.
  Future<Uint8List> downloadEpubBytes(
    String rawUrl, {
    Map<String, String> headers = const {},
  }) async {
    final targetUrl = resolveGoogleDriveDirectUrl(rawUrl) ?? rawUrl;
    final baseHeaders = Map<String, String>.from(
      headers.isNotEmpty ? headers : const {'User-Agent': _ua},
    );

    final res = await _client
        .get(Uri.parse(targetUrl), headers: baseHeaders)
        .timeout(const Duration(seconds: 40));
    if (res.statusCode != 200 || res.bodyBytes.isEmpty) {
      throw Exception('Failed to download volume EPUB (HTTP ${res.statusCode})');
    }

    if (_isZipMagic(res.bodyBytes)) {
      return Uint8List.fromList(res.bodyBytes);
    }

    final contentType = (res.headers['content-type'] ?? '').toLowerCase();
    final bodyPreview = utf8.decode(res.bodyBytes, allowMalformed: true);
    if (contentType.contains('text/html') ||
        bodyPreview.trimLeft().startsWith('<')) {
      final confirmUrl = parseGoogleDriveConfirmUrl(bodyPreview, targetUrl);
      if (confirmUrl != null) {
        final followHeaders = Map<String, String>.from(baseHeaders);
        final rawCookie = res.headers['set-cookie'];
        if (rawCookie != null && rawCookie.isNotEmpty) {
          final cookiePairs = rawCookie
              .split(RegExp(r',(?=[^ ;]+=)'))
              .map((c) => c.split(';').first.trim())
              .where((c) => c.isNotEmpty)
              .join('; ');
          if (cookiePairs.isNotEmpty) {
            followHeaders['Cookie'] = cookiePairs;
          }
        }
        final confirmRes = await _client
            .get(Uri.parse(confirmUrl), headers: followHeaders)
            .timeout(const Duration(seconds: 40));
        if (confirmRes.statusCode == 200 &&
            confirmRes.bodyBytes.isNotEmpty &&
            _isZipMagic(confirmRes.bodyBytes)) {
          return Uint8List.fromList(confirmRes.bodyBytes);
        }
      }
      throw Exception('Downloaded response was an HTML page instead of an EPUB.');
    }

    return Uint8List.fromList(res.bodyBytes);
  }

  /// Parses & loads all chapters inside a volume (either from a local offline `.epub`
  /// file or Android `content://` URI when [localFilePath] is supplied, or over HTTPS).
  Future<List<EpubChapterSection>> loadVolumeChapters(
    NovelVolume volume, {
    String? localFilePath,
  }) async {
    if (localFilePath != null && localFilePath.isNotEmpty) {
      if (localFilePath.startsWith('content://') ||
          await DownloadService.readOfflineEpubBytes(localFilePath)
              .then((b) => b.isNotEmpty)
              .catchError((_) => false)) {
        final bytes = await DownloadService.readOfflineEpubBytes(localFilePath);
        return EpubReaderService.parseEpubBytes(bytes);
      }
    }

    if (volume.isEpubBacked && volume.epubUrl != null) {
      final bytes = await downloadEpubBytes(
        volume.epubUrl!,
        headers: volume.headers,
      );
      return EpubReaderService.parseEpubBytes(bytes);
    }

    // Chapter-list volume (AnimeAnyway or Cyrisia txt)
    return volume.chapters
        .map((c) => EpubChapterSection(title: c.title, paragraphs: const []))
        .toList();
  }

  /// Resolves a Sanity asset reference like
  /// `image-<hash>-<width>x<height>-<ext>` to its `cdn.sanity.io` image URL.
  static String? resolveSanityImageRef(
    String? rawRef, {
    String sanityImagePrefix = _defaultAaSanityPrefix,
  }) {
    final trimmed = rawRef?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    var body = trimmed.startsWith('image-') ? trimmed.substring(6) : trimmed;
    final lastDash = body.lastIndexOf('-');
    if (lastDash <= 0 || lastDash >= body.length - 1) return null;
    body = '${body.substring(0, lastDash)}.${body.substring(lastDash + 1)}';
    final prefix = sanityImagePrefix.endsWith('/')
        ? sanityImagePrefix.substring(0, sanityImagePrefix.length - 1)
        : sanityImagePrefix;
    return '$prefix/$body';
  }

  /// Parses an AnimeAnyway `__NEXT_DATA__` payload into ordered text, heading,
  /// divider, and illustration blocks.
  static EpubChapterSection parseAnimeAnywayNextData(
    String chapterTitle,
    Map<String, dynamic> data, {
    String sanityImagePrefix = _defaultAaSanityPrefix,
  }) {
    final ch = data['props']?['pageProps']?['chapter'] as Map<String, dynamic>?;
    final payloadTitle = (ch?['title'] as String? ?? '').trim();
    final effectiveTitle = chapterTitle.trim().isNotEmpty
        ? chapterTitle.trim()
        : payloadTitle;
    final content = (ch?['content'] as List<dynamic>?) ?? const [];
    final paragraphs = <String>[];
    final blocks = <NovelContentBlock>[];

    for (final block in content.whereType<Map<String, dynamic>>()) {
      final type = (block['_type'] as String? ?? '').trim();
      if (type == 'block') {
        final children = (block['children'] as List<dynamic>?) ?? const [];
        final buf = StringBuffer();
        for (final span in children.whereType<Map<String, dynamic>>()) {
          buf.write(span['text'] ?? '');
        }
        final line = buf.toString().trim();
        if (line.isEmpty) continue;
        paragraphs.add(line);
        final style = (block['style'] as String? ?? 'normal').toLowerCase();
        final isHeading = style == 'h1' || style == 'h2' || style == 'h3' || style == 'h4';
        blocks.add(isHeading ? NovelContentBlock.heading(line) : NovelContentBlock.text(line));
      } else if (type == 'image') {
        final asset = block['asset'] as Map<String, dynamic>?;
        final directUrl = asset?['url']?.toString().trim();
        final resolvedUrl = (directUrl != null && directUrl.startsWith('http'))
            ? directUrl
            : resolveSanityImageRef(
                asset?['_ref']?.toString(),
                sanityImagePrefix: sanityImagePrefix,
              );
        if (resolvedUrl != null && resolvedUrl.isNotEmpty) {
          blocks.add(NovelContentBlock.image(
            imageUrl: resolvedUrl,
            headers: const {
              'User-Agent': _ua,
              'Referer': 'https://animeanyway.com/',
            },
          ));
        }
      } else if (type == 'readerSection') {
        final label = (block['label'] as String? ?? '').trim();
        if (label.isNotEmpty) {
          blocks.add(NovelContentBlock.heading(label));
        }
      } else if (type == 'horizontalLine') {
        if (blocks.isNotEmpty && blocks.last.type != NovelBlockType.divider) {
          blocks.add(const NovelContentBlock.divider());
        }
      }
    }

    return EpubChapterSection(
      title: effectiveTitle,
      paragraphs: paragraphs,
      blocks: blocks,
    );
  }

  Future<http.Response> _fetchAnimeAnywayChapterWithRecovery(
    NovelChapter chapter,
  ) async {
    final triedUrls = <String>{};
    Future<http.Response> attemptGet(String url) {
      triedUrls.add(url);
      return _client
          .get(Uri.parse(url), headers: const {'User-Agent': _ua})
          .timeout(const Duration(seconds: 15));
    }

    var res = await attemptGet(chapter.url);
    if (res.statusCode != 404) return res;

    // Step 1: try alternate route (/$seriesSlug/$volKey/$ck <-> /$volKey/$ck) once.
    final altUrl = alternateAnimeAnywayUrl(chapter);
    if (altUrl != null && !triedUrls.contains(altUrl)) {
      res = await attemptGet(altUrl);
      if (res.statusCode != 404) return res;
    }

    // Step 2: invalidate cached /volumes index, re-fetch once to pick up updated slug.
    invalidateAnimeAnywayCache();
    final refreshedVols = await _fetchAnimeAnywayVolumes(forceRefresh: true);
    NovelChapter? refreshedMatch;
    final targetVol = (chapter.volKeyword ?? '').trim().toLowerCase();
    final targetCh = (chapter.chKeyword ?? '').trim().toLowerCase();
    for (final v in refreshedVols) {
      for (final c in v.chapters) {
        final cVol = (c.volKeyword ?? '').trim().toLowerCase();
        final cCh = (c.chKeyword ?? '').trim().toLowerCase();
        if (targetVol.isNotEmpty &&
            targetCh.isNotEmpty &&
            cVol == targetVol &&
            cCh == targetCh) {
          refreshedMatch = c;
          break;
        }
      }
      if (refreshedMatch != null) break;
    }
    if (refreshedMatch != null && !triedUrls.contains(refreshedMatch.url)) {
      res = await attemptGet(refreshedMatch.url);
      if (res.statusCode != 404) return res;
    }

    return res;
  }

  Future<EpubChapterSection> loadSingleWebChapter(
    NovelVolume volume,
    NovelChapter chapter,
  ) async {
    final res = volume.readerType == 'animeanyway'
        ? await _fetchAnimeAnywayChapterWithRecovery(chapter)
        : await _client
            .get(Uri.parse(chapter.url), headers: const {'User-Agent': _ua})
            .timeout(const Duration(seconds: 15));
    if (res.statusCode == 404 && volume.readerType == 'animeanyway') {
      throw Exception('Chapter unavailable or site under maintenance');
    }
    if (res.statusCode != 200) {
      throw Exception('HTTP ${res.statusCode}');
    }

    final body = decodeHttpBody(res);
    if (volume.readerType == 'animeanyway') {
      final m = RegExp(r'__NEXT_DATA__[^>]*>(.*?)</script>', dotAll: true).firstMatch(body);
      if (m != null) {
        final data = jsonDecode(m.group(1)!) as Map<String, dynamic>;
        return parseAnimeAnywayNextData(
          chapter.title,
          data,
          sanityImagePrefix: _aaSanityImagePrefix,
        );
      }
    }

    // Cyrisia `.txt` chapter page (`<article id="ch-text">`)
    final doc = html_parser.parse(body);
    final article = doc.querySelector('#ch-text') ?? doc.querySelector('article');
    if (article != null) {
      final parsed = EpubReaderService.extractContentFromHtml(
        article.innerHtml,
        baseUrl: chapter.url,
        imageHeaders: {
          'User-Agent': _ua,
          'Referer': chapter.url,
        },
      );
      return EpubChapterSection(
        title: chapter.title,
        paragraphs: parsed.paragraphs,
        blocks: parsed.blocks,
      );
    }
    final fallback = EpubReaderService.extractContentFromHtml(
      body,
      baseUrl: chapter.url,
      imageHeaders: {
        'User-Agent': _ua,
        'Referer': chapter.url,
      },
    );
    return EpubChapterSection(
      title: chapter.title,
      paragraphs: fallback.paragraphs,
      blocks: fallback.blocks,
    );
  }
}
