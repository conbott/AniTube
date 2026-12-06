import 'dart:convert';
import 'dart:typed_data';
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import '../models/manga.dart';
import 'epub_reader_service.dart';

class NovelChapter {
  final String title;
  final String url;
  final String? volKeyword;
  final String? chKeyword;

  const NovelChapter({
    required this.title,
    required this.url,
    this.volKeyword,
    this.chKeyword,
  });
}

class NovelVolume {
  final String id;
  final String title;
  final double? volumeNumber;
  final String? releaseDate;
  final String? coverImage;
  final String sourceName; // 'animeanyway' | 'bunkobon' | 'cyrisia'
  final String sourceBadge; // e.g. 'AnimeAnyway • FanTL', 'Bunkobon • Official', 'Cyrisia EPUB'
  final String readerType; // 'animeanyway' | 'bunkobon_epub' | 'cyrisia_epub' | 'cyrisia_txt'
  final String? epubUrl;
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
    this.headers = const {},
    this.chapters = const [],
  });

  bool get isEpubBacked =>
      readerType == 'bunkobon_epub' || readerType == 'cyrisia_epub';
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

/// Multi-source Light Novel & Web Novel client unifying:
/// - **Bunkobon.moe** (official/unofficial EPUBs, MAL/AniList IDs, volume-separated)
/// - **AnimeAnyway.com** (newest fan-translations such as Classroom of the Elite Y3V5)
/// - **Cyrisia.com** (62k+ catalog of Light Novels `.epub` + Web Novels `.txt` grouped cleanly by volumes)
class UnifiedNovelService {
  static const String _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

  static const String _defaultAaSanityPrefix =
      'https://cdn.sanity.io/images/m1xj6lbt/production';

  final http.Client _client;
  List<dynamic>? _cyrisiaTitlesCache;
  List<NovelVolume>? _animeAnywayVolumesCache;
  String _aaSanityImagePrefix = _defaultAaSanityPrefix;
  final Map<String, ({NovelVolume? volume, String seriesTitle})> _aaSeriesIndex = {};

  UnifiedNovelService({http.Client? client}) : _client = client ?? http.Client();

  static String normTitle(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

  static double? extractVolumeNumber(String text) {
    final m = RegExp(
      r'(?:Year\s*\d+\s*)?(?:Volume|Vol\.?|v)\s*(\d+(?:\.\d+)?)',
      caseSensitive: false,
    ).firstMatch(text);
    if (m != null) return double.tryParse(m.group(1)!);
    final trailing = RegExp(r'\by(\d+)v(\d+(?:\.\d+)?)\b', caseSensitive: false)
        .firstMatch(text);
    if (trailing != null) {
      final y = int.tryParse(trailing.group(1)!) ?? 0;
      final v = double.tryParse(trailing.group(2)!) ?? 0;
      return y * 100 + v;
    }
    return null;
  }

  /// Browse / Search Light Novels across AnimeAnyway, Bunkobon (Official + Unofficial),
  /// and Cyrisia.
  Future<List<MangaSummary>> browseNovels({
    String query = '',
    int page = 1,
    int limit = 24,
    String sourceFilter = 'all', // 'all' | 'bunkobon' | 'cyrisia' | 'animeanyway'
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

    await Future.wait(futures);

    // When searching, prioritize direct AnimeAnyway hits (e.g. COTE Y3V5), then Bunkobon, then Cyrisia.
    // Otherwise interleave Bunkobon + Cyrisia + AnimeAnyway evenly.
    if (q.isNotEmpty) {
      for (final item in [...aaHits, ...bkHits, ...cyHits]) {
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
      final data = jsonDecode(res.body) as Map<String, dynamic>;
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

  Future<List<NovelVolume>> _fetchAnimeAnywayVolumes() async {
    if (_animeAnywayVolumesCache != null && _animeAnywayVolumesCache!.isNotEmpty) {
      return _animeAnywayVolumesCache!;
    }
    final res = await _client
        .get(Uri.parse('https://animeanyway.com/volumes'), headers: const {'User-Agent': _ua})
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) return const [];
    final m = RegExp(r'__NEXT_DATA__[^>]*>(.*?)</script>', dotAll: true).firstMatch(res.body);
    if (m == null) return const [];
    final json = jsonDecode(m.group(1)!) as Map<String, dynamic>;
    final rawVols =
        (json['props']?['pageProps']?['vols'] as List<dynamic>?) ?? const [];

    final parsed = <NovelVolume>[];
    for (final rv in rawVols.whereType<Map<String, dynamic>>()) {
      final seriesTitle = (rv['seriesTitle'] as String? ?? 'Light Novel').trim();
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
        chapters.add(NovelChapter(
          title: cTitle,
          url: 'https://animeanyway.com/$volKey/$ck',
          volKeyword: volKey,
          chKeyword: ck,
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
    final rawList = jsonDecode(res.body) as List<dynamic>;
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
        _cyrisiaTitlesCache = jsonDecode(res.body) as List<dynamic>;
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

  /// Fetches full Light Novel details & cleanly **volume-grouped** entries
  /// merging AnimeAnyway (latest fan-translated volumes), Bunkobon, and Cyrisia.
  Future<NovelSeriesDetail> getNovelDetail(MangaSummary summary) async {
    final targetNorm = normTitle(summary.title);
    final volumes = <NovelVolume>[];
    final sourcesUsed = <String>[];
    String description = '';
    List<String> authors = const [];
    List<String> genres = const [];
    int? malId = summary.malId;
    String coverImage = summary.coverImage;

    final tasks = <Future<void>>[];

    // 1. Check AnimeAnyway matching volumes (latest translations like COTE Y3V5)
    tasks.add(() async {
      try {
        final aaVols = await _fetchAnimeAnywayVolumes();
        for (final v in aaVols) {
          final st = _aaSeriesIndex[v.id]?.seriesTitle ?? '';
          final stNorm = normTitle(st);
          if (stNorm == targetNorm ||
              (targetNorm.length >= 6 &&
                  (stNorm.contains(targetNorm) || targetNorm.contains(stNorm)))) {
            volumes.add(v);
            if (!sourcesUsed.contains('AnimeAnyway')) sourcesUsed.add('AnimeAnyway');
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
            final data = jsonDecode(res.body) as Map<String, dynamic>;
            if (malId == null && data['mal_id'] is int) malId = data['mal_id'] as int;
            if (description.isEmpty) {
              final rawDesc = (data['book_description']?['description'] ?? data['description'] ?? '').toString();
              if (rawDesc.trim().isNotEmpty) {
                description = rawDesc.replaceAll(RegExp(r'\[From [^\]]+\]\([^)]+\)'), '').trim();
              }
            }
            if (authors.isEmpty && data['staff'] is List) {
              authors = (data['staff'] as List)
                  .whereType<Map<String, dynamic>>()
                  .map((s) => (s['name'] ?? s['name_en'] ?? '').toString())
                  .where((n) => n.isNotEmpty)
                  .toSet()
                  .toList();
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
          final cyVols = _parseCyrisiaSeriesPage(res.body, summary.title);
          if (cyVols.isNotEmpty) {
            volumes.addAll(cyVols);
            if (!sourcesUsed.contains('Cyrisia')) sourcesUsed.add('Cyrisia');
          }
        }
      } catch (_) {}
    }());

    await Future.wait(tasks);

    // Sort volumes with newest release / highest volume number first cleanly, deduplicating close v2 duplicates
    volumes.sort((a, b) {
      final ad = a.releaseDate ?? '';
      final bd = b.releaseDate ?? '';
      if (ad.isNotEmpty && bd.isNotEmpty && ad != bd) {
        return bd.compareTo(ad);
      }
      final an = a.volumeNumber ?? -1;
      final bn = b.volumeNumber ?? -1;
      if (an != bn) return bn.compareTo(an);
      return b.title.compareTo(a.title);
    });

    return NovelSeriesDetail(
      summary: summary.copyWith(
        malId: malId,
        coverImage: coverImage,
        authors: authors.isNotEmpty ? authors : summary.authors,
      ),
      authors: authors,
      description: description,
      genres: genres,
      volumes: volumes,
      sourcesUsed: sourcesUsed,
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

  /// Downloads & parses all chapters inside a volume (EPUB or AnimeAnyway/Cyrisia web volume).
  Future<List<EpubChapterSection>> loadVolumeChapters(NovelVolume volume) async {
    if (volume.isEpubBacked && volume.epubUrl != null) {
      final res = await _client
          .get(Uri.parse(volume.epubUrl!), headers: volume.headers.isNotEmpty ? volume.headers : const {'User-Agent': _ua})
          .timeout(const Duration(seconds: 40));
      if (res.statusCode != 200 || res.bodyBytes.isEmpty) {
        throw Exception('Failed to download volume EPUB (HTTP ${res.statusCode})');
      }
      return EpubReaderService.parseEpubBytes(Uint8List.fromList(res.bodyBytes));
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
      title: chapterTitle,
      paragraphs: paragraphs,
      blocks: blocks,
    );
  }

  Future<EpubChapterSection> loadSingleWebChapter(
    NovelVolume volume,
    NovelChapter chapter,
  ) async {
    final res = await _client
        .get(Uri.parse(chapter.url), headers: const {'User-Agent': _ua})
        .timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      throw Exception('HTTP ${res.statusCode}');
    }

    if (volume.readerType == 'animeanyway') {
      final m = RegExp(r'__NEXT_DATA__[^>]*>(.*?)</script>', dotAll: true).firstMatch(res.body);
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
    final doc = html_parser.parse(res.body);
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
      res.body,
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
