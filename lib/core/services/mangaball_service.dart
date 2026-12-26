import 'dart:convert';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;
import '../models/manga.dart';
import '../utils/manga_deduplicator.dart';
import '../utils/network_error_helper.dart';
import '../utils/search_relevance.dart';
import '../utils/text_encoding_helper.dart';
import 'doh_http_client.dart';

/// MangaBall.net scraper using its JSON `/api/v1` endpoints for catalog,
/// search, metadata, and chapter listings, plus SSR chapter HTML for pages.
class MangaBallService {
  static const String baseUrl = 'https://mangaball.net';
  static const String apiBase = '$baseUrl/api/v1';
  static const String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  static final Map<String, String> _resolvedCoverCache = {};

  final http.Client _client;
  String? lastError;
  bool lastErrorIsConnection = false;

  MangaBallService({http.Client? client}) : _client = client ?? http.Client();

  Map<String, String> get standardHeaders => const {
        'User-Agent': _userAgent,
        'Referer': '$baseUrl/',
      };

  Map<String, String> get _postHeaders => const {
        'User-Agent': _userAgent,
        'Referer': '$baseUrl/',
        'Origin': baseUrl,
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      };

  Future<http.Response> _postWithRedirects(
    Uri uri, {
    required Map<String, String> headers,
    required String body,
    Duration timeout = const Duration(seconds: 12),
    int maxHops = 3,
  }) async {
    var currentUri = uri;
    late http.Response res;
    for (int hop = 0; hop <= maxHops; hop++) {
      res = await _client
          .post(currentUri, headers: headers, body: body)
          .timeout(timeout);
      final isRedirect = res.statusCode == 301 ||
          res.statusCode == 302 ||
          res.statusCode == 307 ||
          res.statusCode == 308;
      if (!isRedirect || hop == maxHops) {
        return res;
      }
      String? location;
      for (final entry in res.headers.entries) {
        if (entry.key.toLowerCase() == 'location') {
          location = entry.value.trim();
          break;
        }
      }
      if (location == null || location.isEmpty) {
        return res;
      }
      currentUri = currentUri.resolve(location);
    }
    return res;
  }

  Future<List<MangaSummary>> browse({
    String category = 'latest', // 'latest', 'popular', 'trending', 'recent', 'follows'
    int page = 1,
    String? typeFilter,
    bool includeNsfw = false,
  }) async {
    final sort = switch (category) {
      'popular' || 'trending' || 'follows' => 'views',
      'recent' => 'created_at',
      _ => 'updated_at',
    };
    final uri = Uri.parse('$apiBase/title/search-advanced').replace(
      queryParameters: {
        'sort': sort,
        'page': '$page',
        'limit': '28',
      },
    );
    lastError = null;
    lastErrorIsConnection = false;
    try {
      final res = await _client
          .get(uri, headers: standardHeaders)
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) {
        lastError = 'MangaBall returned HTTP ${res.statusCode}. Please try again.';
        debugPrint('[MangaBall] browse HTTP ${res.statusCode} for $uri');
        return [];
      }
      final decoded = jsonDecode(decodeHttpBody(res));
      if (decoded is! Map<String, dynamic>) return [];
      final rawList = (decoded['data'] as List<dynamic>?) ?? const [];
      final parsed = parseTitleJsonList(
        rawList,
        typeFilter: typeFilter,
        includeNsfw: includeNsfw,
      );
      return _enrichCovers(parsed, includeNsfw: includeNsfw);
    } catch (e) {
      debugPrint('[MangaBall] browse error for $uri: $e');
      final isConn = NetworkErrorHelper.isConnectionError(e);
      lastErrorIsConnection = isConn;
      lastError = NetworkErrorHelper.sanitizeErrorMessage(
        sourceName: 'MangaBall',
        isConnectionError: isConn,
        isDohEnabled: DohHttpClient.useDnsOverHttps,
      );
      return [];
    }
  }

  Future<List<MangaSummary>> searchManga(
    String query, {
    int page = 1,
    String? typeFilter,
    bool byAuthor = false,
    bool includeNsfw = false,
    List<String> aliasQueries = const [],
    Set<String> verifiedTitleKeys = const {},
  }) async {
    lastError = null;
    lastErrorIsConnection = false;
    final trimmed = query.trim();
    if (trimmed.isEmpty) return [];
    try {
      final res = await _postWithRedirects(
        Uri.parse('$apiBase/title/search'),
        headers: _postHeaders,
        body: jsonEncode({
          'keyword': trimmed,
          'page': page,
          'limit': 28,
        }),
      );
      if (res.statusCode != 200) {
        lastError = 'MangaBall returned HTTP ${res.statusCode}. Please try again.';
        debugPrint('[MangaBall] search HTTP ${res.statusCode}');
        return [];
      }
      final decoded = jsonDecode(decodeHttpBody(res));
      if (decoded is! Map<String, dynamic>) return [];
      final rawList = (decoded['data'] as List<dynamic>?) ?? const [];
      final parsed = parseTitleJsonList(
        rawList,
        typeFilter: typeFilter,
        includeNsfw: includeNsfw,
      );
      if (byAuthor) {
        final allAliases = <String>[
          trimmed,
          for (final a in aliasQueries)
            if (a.trim().isNotEmpty) a.trim(),
        ];
        final authorMatched = parsed.where((m) {
          if (m.authors.isNotEmpty) {
            return MangaDeduplicator.authorMatchesAnyAlias(allAliases, m.authors);
          }
          return verifiedTitleKeys.isNotEmpty &&
              MangaDeduplicator.aliasKeysFor(m)
                  .any((k) => k.length >= 4 && verifiedTitleKeys.contains(k));
        }).toList();
        return _enrichCovers(authorMatched, includeNsfw: includeNsfw);
      }
      final ranked = SearchRelevanceHelper.filterAndRank<MangaSummary>(
        parsed,
        trimmed,
        (m) => [m.title, ...m.altTitles],
        extraQueries: aliasQueries,
      );
      return _enrichCovers(ranked, includeNsfw: includeNsfw);
    } catch (e) {
      debugPrint('[MangaBall] search error: $e');
      final isConn = NetworkErrorHelper.isConnectionError(e);
      lastErrorIsConnection = isConn;
      lastError = NetworkErrorHelper.sanitizeErrorMessage(
        sourceName: 'MangaBall',
        isConnectionError: isConn,
        isDohEnabled: DohHttpClient.useDnsOverHttps,
      );
      return [];
    }
  }

  static bool isBlockedCoverHost(String url) {
    final lower = url.toLowerCase();
    // `uploads.mangadex.org` serves JS/HTML challenge pages; `bulbasaur` returns CF 403;
    // `cdn.mangaupdates.com` inside MangaBall raw JSON frequently points to deleted 404 files;
    // `n*.mb*.org` mirrors fail TLS handshake in Dart HttpClient.
    return lower.contains('uploads.mangadex.org') ||
        lower.contains('bulbasaur.poke-black-and-white.net') ||
        lower.contains('cdn.mangaupdates.com') ||
        RegExp(r'://[a-z0-9-]+\.mb[a-z0-9]+\.org(?:/|$)', caseSensitive: false).hasMatch(lower);
  }

  static String _cleanCoverSearchTitle(String title) {
    return title
        .replaceAll(RegExp(r'\s*\([^)]*\)\s*$'), '')
        .replaceAll(RegExp(r'\s*\[[^\]]*\]\s*$'), '')
        .trim();
  }

  /// Extracts a direct, Dart-readable cover URL from a MangaBall item's `image` / `cover`
  /// map, returning empty string when only challenge-gated CDNs are present so callers
  /// can batch-resolve working covers via AniList / MangaUpdates.
  static String extractCoverUrl(Map<String, dynamic> raw) {
    final media = (raw['image'] ?? raw['cover']);
    if (media is Map<String, dynamic>) {
      for (final key in const ['file', 'cdn_mangadex', 'cdn_mangaupdate']) {
        final v = (media[key] as String? ?? '').trim();
        if (v.startsWith('http') && !isBlockedCoverHost(v)) {
          return v;
        }
      }
    } else if (media is String) {
      final trimmed = media.trim();
      if (trimmed.startsWith('http') && !isBlockedCoverHost(trimmed)) {
        return trimmed;
      }
    }
    return '';
  }

  Future<List<MangaSummary>> _enrichCovers(
    List<MangaSummary> items, {
    bool includeNsfw = false,
  }) async {
    if (items.isEmpty) return items;
    final out = List<MangaSummary>.from(items);
    final missingIdx = <int>[];

    for (int i = 0; i < out.length; i++) {
      final cur = out[i];
      if (cur.coverImage.isNotEmpty) continue;
      final cached = _resolvedCoverCache[cur.id];
      if (cached != null && cached.isNotEmpty) {
        out[i] = cur.copyWith(coverImage: cached);
      } else {
        missingIdx.add(i);
      }
    }
    if (missingIdx.isEmpty) return out;

    // 1. Single batched AniList GraphQL query for up to 28 missing titles (~300ms)
    try {
      final batch = missingIdx.take(28).toList();
      final vars = <String, dynamic>{};
      final fields = <String>[];
      for (int b = 0; b < batch.length; b++) {
        final cleaned = _cleanCoverSearchTitle(out[batch[b]].title);
        vars['q$b'] = cleaned.isNotEmpty ? cleaned : out[batch[b]].title;
        fields.add(
          'm$b: Media(search: \$q$b, type: MANGA${includeNsfw ? '' : ', isAdult: false'}) '
          '{ title { romaji english } coverImage { large } }',
        );
      }
      final varDecl = List.generate(batch.length, (i) => '\$q$i: String').join(', ');
      final alRes = await _client
          .post(
            Uri.parse('https://graphql.anilist.co'),
            headers: const {'Content-Type': 'application/json', 'Accept': 'application/json'},
            body: jsonEncode({
              'query': 'query ($varDecl) { ${fields.join(' ')} }',
              'variables': vars,
            }),
          )
          .timeout(const Duration(seconds: 7));
      // GraphQL returns HTTP 404 when any aliased Media search is not found, alongside partial `data`.
      if (alRes.statusCode == 200 || alRes.statusCode == 404) {
        final decoded = jsonDecode(decodeHttpBody(alRes));
        final data = (decoded is Map ? decoded['data'] : null) as Map<String, dynamic>?;
        if (data != null) {
          for (int b = 0; b < batch.length; b++) {
            final idx = batch[b];
            final m = data['m$b'];
            if (m is! Map) continue;
            final cover = m['coverImage']?['large']?.toString().trim() ?? '';
            if (!cover.startsWith('http')) continue;
            final tObj = m['title'] as Map?;
            final candidates = [
              tObj?['romaji']?.toString() ?? '',
              tObj?['english']?.toString() ?? '',
            ];
            final item = out[idx];
            final cleanedTitle = _cleanCoverSearchTitle(item.title);
            final matched = SearchRelevanceHelper.scoreCandidate(
                      cleanedTitle.isNotEmpty ? cleanedTitle : item.title,
                      candidates,
                    ) >=
                    45 ||
                item.altTitles.any(
                  (alt) => SearchRelevanceHelper.scoreCandidate(alt, candidates) >= 65,
                );
            if (matched) {
              _resolvedCoverCache[item.id] = cover;
              out[idx] = item.copyWith(coverImage: cover);
            }
          }
        }
      }
    } catch (_) {}

    // 2. Live MangaUpdates fallback for non-AniList webtoons/manhwa in clean batches of 6
    final stillMissing = missingIdx.where((idx) => out[idx].coverImage.isEmpty).toList();
    for (int start = 0; start < stillMissing.length; start += 6) {
      final chunk = stillMissing.sublist(start, (start + 6).clamp(0, stillMissing.length));
      await Future.wait(chunk.map((idx) async {
        final item = out[idx];
        final queryTitle = _cleanCoverSearchTitle(item.title);
        final searchTitle = queryTitle.isNotEmpty ? queryTitle : item.title;
        try {
          final muRes = await _client
              .post(
                Uri.parse('https://api.mangaupdates.com/v1/series/search'),
                headers: const {'Content-Type': 'application/json', 'User-Agent': _userAgent},
                body: jsonEncode({'search': searchTitle, 'perpage': 3}),
              )
              .timeout(const Duration(seconds: 5));
          if (muRes.statusCode != 200) return;
          final results = (jsonDecode(muRes.body)['results'] as List<dynamic>?) ?? const [];
          for (final r in results.whereType<Map<String, dynamic>>()) {
            final rec = r['record'];
            if (rec is! Map<String, dynamic>) continue;
            final recTitle = rec['title']?.toString() ?? '';
            final imgUrl = rec['image']?['url']?['original']?.toString().trim() ??
                rec['image']?['url']?['thumb']?.toString().trim() ??
                '';
            if (!imgUrl.startsWith('http')) continue;
            if (SearchRelevanceHelper.scoreCandidate(searchTitle, [recTitle]) >= 45 ||
                item.altTitles.any(
                  (alt) => SearchRelevanceHelper.scoreCandidate(alt, [recTitle]) >= 65,
                )) {
              _resolvedCoverCache[item.id] = imgUrl;
              out[idx] = item.copyWith(coverImage: imgUrl);
              break;
            }
          }
        } catch (_) {}
      }));
    }

    return out;
  }

  static Map<String, String> extractAuthorUrls(Map<String, dynamic> raw) {
    final out = <String, String>{};
    for (final field in const ['authors', 'author']) {
      final val = raw[field];
      if (val is List) {
        for (final entry in val.whereType<Map>()) {
          final name = (entry['name'] ?? entry['title'] ?? '').toString().trim();
          final rawUrl = (entry['url'] ?? '').toString().trim();
          final slug = (entry['slug'] ?? '').toString().trim();
          final resolved = rawUrl.isNotEmpty
              ? (rawUrl.startsWith('http') ? rawUrl : '$baseUrl${rawUrl.startsWith('/') ? '' : '/'}$rawUrl')
              : (slug.isNotEmpty ? '$baseUrl/author/$slug' : '');
          final norm = MangaDeduplicator.normalizeAuthor(name);
          if (norm.isNotEmpty && resolved.isNotEmpty) {
            out.putIfAbsent(norm, () => resolved);
          }
        }
      }
    }
    return out;
  }

  static List<String> extractAuthors(Map<String, dynamic> raw) {
    final seen = <String>{};
    final out = <String>[];
    for (final field in const ['authors', 'author']) {
      final val = raw[field];
      if (val is List) {
        for (final entry in val) {
          final name = entry is Map
              ? (entry['name'] ?? entry['title'] ?? '').toString().trim()
              : entry.toString().trim();
          if (name.isNotEmpty && seen.add(name)) {
            out.add(name);
          }
        }
      } else if (val is String) {
        final name = val.trim();
        if (name.isNotEmpty && seen.add(name)) {
          out.add(name);
        }
      }
    }
    return out;
  }

  static List<MangaSummary> parseTitleJsonList(
    List<dynamic> rawList, {
    String? typeFilter,
    bool includeNsfw = false,
  }) {
    final out = <MangaSummary>[];
    for (final raw in rawList.whereType<Map<String, dynamic>>()) {
      final id = (raw['id'] ?? raw['_id'] ?? '').toString().trim();
      final title = (raw['name'] as String? ?? '').trim();
      if (id.isEmpty || title.isEmpty) continue;

      final isAdult = raw['is18plus'] == true ||
          (raw['tags'] as List<dynamic>? ?? const []).any((t) {
            final name = (t is Map ? t['name'] : t).toString().toLowerCase();
            return name == 'hentai' || name == 'smut' || name == 'erotica';
          });
      if (!includeNsfw && isAdult) continue;

      final lang = (raw['originalLanguage'] as String? ?? '').toLowerCase();
      final type = switch (lang) {
        'ko' => 'manhwa',
        'zh' || 'zh-hk' || 'cn' => 'manhua',
        _ => 'manga',
      };
      if (typeFilter != null &&
          typeFilter.isNotEmpty &&
          typeFilter != 'all' &&
          type != typeFilter) {
        continue;
      }

      final slug = (raw['slug'] as String? ?? '').trim();
      final detailUrl = slug.isNotEmpty
          ? '$baseUrl/title-detail/$id-$slug'
          : '$baseUrl/title-detail/$id';

      final alts = <String>[
        for (final a in (raw['alternateName'] as List<dynamic>? ?? const []))
          if (a.toString().trim().isNotEmpty) a.toString().trim(),
      ];

      String latestLabel = '';
      final recentChs = (raw['recent_chapters'] as List<dynamic>?) ?? const [];
      if (recentChs.isNotEmpty && recentChs.first is Map) {
        final numVal = recentChs.first['number'] ?? recentChs.first['chapter_number'];
        if (numVal != null) latestLabel = 'Ch. $numVal';
      } else if (raw['stats'] is Map && raw['stats']['chapters'] != null) {
        latestLabel = '${raw['stats']['chapters']} Chs';
      }

      double? avg;
      final ratings = raw['ratings'];
      if (ratings is Map && ratings['rating_average'] is num) {
        avg = (ratings['rating_average'] as num).toDouble();
      }

      final rawStatus = (raw['status'] as String? ?? '').trim();
      final status = rawStatus.isNotEmpty
          ? '${rawStatus[0].toUpperCase()}${rawStatus.substring(1)}'
          : 'Unknown';

      out.add(MangaSummary(
        id: id,
        title: title,
        url: detailUrl,
        coverImage: extractCoverUrl(raw),
        latestChapter: latestLabel,
        status: status,
        source: 'mangaball',
        type: type,
        altTitles: alts,
        authors: extractAuthors(raw),
        rating: avg,
        isNsfw: isAdult,
      ));
    }
    return out;
  }

  Future<MangaDetail?> getMangaDetail(MangaSummary summary) async {
    lastError = null;
    lastErrorIsConnection = false;
    try {
      final results = await Future.wait([
        _client
            .get(Uri.parse('$apiBase/title/${summary.id}'), headers: standardHeaders)
            .timeout(const Duration(seconds: 12)),
        _postWithRedirects(
          Uri.parse('$apiBase/chapter/chapter-listing-by-title-id'),
          headers: _postHeaders,
          body: jsonEncode({'title_id': summary.id, 'lang': 'en'}),
          timeout: const Duration(seconds: 20),
        ),
      ]);

      Map<String, dynamic>? detailMap;
      if (results[0].statusCode == 200) {
        final decoded = jsonDecode(decodeHttpBody(results[0]));
        if (decoded is Map<String, dynamic> && decoded['data'] is Map<String, dynamic>) {
          detailMap = decoded['data'] as Map<String, dynamic>;
        }
      }

      List<dynamic> rawChapters = const [];
      if (results[1].statusCode == 200) {
        final decoded = jsonDecode(decodeHttpBody(results[1]));
        if (decoded is Map<String, dynamic> && decoded['data'] is List<dynamic>) {
          rawChapters = decoded['data'] as List<dynamic>;
        }
      }

      if (detailMap == null && rawChapters.isEmpty) return null;
      var parsed = parseDetailJson(
        summary,
        titleJson: detailMap,
        chapterListJson: rawChapters,
      );
      if (parsed.summary.coverImage.isEmpty) {
        final enriched = await _enrichCovers(
          [parsed.summary],
          includeNsfw: parsed.summary.isNsfw,
        );
        if (enriched.isNotEmpty && enriched.first.coverImage.isNotEmpty) {
          parsed = MangaDetail(
            summary: enriched.first,
            authors: parsed.authors,
            artists: parsed.artists,
            description: parsed.description,
            genres: parsed.genres,
            demographics: parsed.demographics,
            tags: parsed.tags,
            altNames: parsed.altNames,
            groups: parsed.groups,
            chapters: parsed.chapters,
            authorUrls: parsed.authorUrls,
          );
        }
      }
      return parsed;
    } catch (e) {
      debugPrint('[MangaBall] getMangaDetail error for ${summary.id}: $e');
      final isConn = NetworkErrorHelper.isConnectionError(e);
      lastErrorIsConnection = isConn;
      lastError = NetworkErrorHelper.sanitizeErrorMessage(
        sourceName: 'MangaBall',
        isConnectionError: isConn,
        isDohEnabled: DohHttpClient.useDnsOverHttps,
      );
      return null;
    }
  }

  static String _extractDescription(dynamic raw) {
    String clean(String s) => s.replaceAll(RegExp(r'<[^>]+>'), '').trim();
    if (raw is String) return clean(raw);
    if (raw is List) {
      return raw
          .map((e) => clean(e.toString()))
          .where((s) => s.isNotEmpty)
          .join('\n\n');
    }
    if (raw is Map) {
      final preferred = raw['en'] ?? raw['eng'] ?? (raw.values.isNotEmpty ? raw.values.first : '');
      return clean(preferred?.toString() ?? '');
    }
    return '';
  }

  /// Parses MangaBall `/api/v1/title/<id>` + `/chapter-listing-by-title-id` JSON,
  /// keeping readable English chapters hosted on `cdn_2` (`chikorita.red-and-blue.net`)
  /// and excluding `cdn_1` chapters that gate image CDNs behind Cloudflare.
  static MangaDetail parseDetailJson(
    MangaSummary summary, {
    Map<String, dynamic>? titleJson,
    List<dynamic> chapterListJson = const [],
  }) {
    final desc = _extractDescription(titleJson?['description']);

    final parsedAuthors = titleJson != null ? extractAuthors(titleJson) : summary.authors;
    final parsedAuthorUrls =
        titleJson != null ? extractAuthorUrls(titleJson) : const <String, String>{};
    final genres = <String>{
      for (final t in (titleJson?['tags'] as List<dynamic>? ?? const []))
        if (t is Map && (t['name']?.toString().trim().isNotEmpty ?? false))
          t['name'].toString().trim(),
    }.toList();

    final alts = <String>{
      ...summary.altTitles,
      for (final a in (titleJson?['alternateName'] as List<dynamic>? ?? const []))
        if (a.toString().trim().isNotEmpty) a.toString().trim(),
    }.toList();

    final cover = titleJson != null
        ? (extractCoverUrl(titleJson).isNotEmpty
            ? extractCoverUrl(titleJson)
            : summary.coverImage)
        : summary.coverImage;

    double? avg = summary.rating;
    if (titleJson?['ratings'] is Map && titleJson!['ratings']['rating_average'] is num) {
      avg = (titleJson['ratings']['rating_average'] as num).toDouble();
    }

    // Filter readable English chapters (prefer cdn_2 / skip Cloudflare-gated cdn_1)
    final allEnglish = chapterListJson.whereType<Map<String, dynamic>>().where((c) {
      final lang = (c['lang']?.toString() ?? 'en').toLowerCase();
      return lang == 'en' || lang.startsWith('en-');
    }).toList();
    final pool = allEnglish.isNotEmpty
        ? allEnglish
        : chapterListJson.whereType<Map<String, dynamic>>().toList();

    final chapters = <MangaChapter>[];
    final seenChapterNumbers = <double>{};
    for (final c in pool) {
      final storage = (c['storage']?.toString() ?? '').toLowerCase();
      // Skip `cdn_1` (`bulbasaur.poke-black-and-white.net`, Cloudflare 403 in Dart),
      // while allowing `cdn_2` (`chikorita.red-and-blue.net`) and any non-cdn_1 storages.
      if (storage == 'cdn_1') continue;
      final chId = (c['id'] ?? c['_id'] ?? '').toString().trim();
      if (chId.isEmpty) continue;

      final rawNum = c['number'] ?? c['chapter_number'];
      final chNum = (rawNum is num) ? rawNum.toDouble() : (double.tryParse('$rawNum') ?? 0.0);
      // Keep first readable release per chapter number to avoid duplicate scanlator spam
      if (!seenChapterNumbers.add(chNum)) continue;

      final chName = (c['name']?.toString() ?? '').trim();
      final formattedNum = chNum.toStringAsFixed(chNum % 1 == 0 ? 0 : 1);
      final title = chName.isNotEmpty &&
              chName.toLowerCase() != 'official translation'
          ? (RegExp(r'\b(ch|chapter|\d+)\b', caseSensitive: false).hasMatch(chName)
              ? chName
              : 'Ch. $formattedNum — $chName')
          : 'Chapter $formattedNum';

      final vol = (c['volume'] is num && (c['volume'] as num) > 0)
          ? (c['volume'] as num).toInt()
          : null;
      final groupObj = c['group'];
      final groupName = groupObj is Map
          ? groupObj['name']?.toString()
          : c['group_name']?.toString();
      final updatedAt = (c['updated_at'] ?? c['created_at'])?.toString().split('T').first;

      chapters.add(MangaChapter(
        id: chId,
        title: title,
        url: '$baseUrl/chapter-detail/$chId',
        chapterNumber: chNum,
        volume: vol,
        groupName: groupName,
        uploadDate: updatedAt,
      ));
    }

    chapters.sort((a, b) => b.chapterNumber.compareTo(a.chapterNumber));

    return MangaDetail(
      summary: summary.copyWith(
        coverImage: cover,
        altTitles: alts,
        authors: parsedAuthors,
        rating: avg,
      ),
      authors: parsedAuthors.join(', '),
      description: desc,
      genres: genres,
      chapters: chapters,
      authorUrls: parsedAuthorUrls,
    );
  }

  Future<List<MangaPageItem>> getChapterPages(String chapterUrl) async {
    try {
      final url = chapterUrl.startsWith('http') ? chapterUrl : '$baseUrl$chapterUrl';
      final res = await _client
          .get(Uri.parse(url), headers: standardHeaders)
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) return const [];
      return parseChapterPagesHtml(decodeHttpBody(res));
    } catch (_) {
      return const [];
    }
  }

  static List<MangaPageItem> parseChapterPagesHtml(String html) {
    final urls = <String>[];
    final seen = <String>{};
    final rx = RegExp(
      r'''https?://[^"'\s\\<>]+?/storage/[^"'\s\\<>]+?\.(?:webp|jpg|jpeg|png)''',
      caseSensitive: false,
    );
    for (final m in rx.allMatches(html)) {
      final raw = m.group(0) ?? '';
      if (raw.isEmpty) continue;
      final lower = raw.toLowerCase();
      if (lower.contains('avatar') ||
          lower.contains('logo') ||
          lower.contains('/flags/') ||
          lower.contains('/groups/') ||
          lower.contains('mangaball.net/storage/') ||
          lower.contains('mangaball.com/storage/') ||
          lower.contains('bulbasaur.poke-black-and-white.net')) {
        continue;
      }
      if (seen.add(raw)) {
        urls.add(raw);
      }
    }

    int extractPageNum(String u) {
      final seg = Uri.tryParse(u)?.pathSegments.lastOrNull ?? '';
      final m = RegExp(r'-(\d+)\.(?:webp|jpg|jpeg|png)$', caseSensitive: false).firstMatch(seg) ??
          RegExp(r'(\d+)\.(?:webp|jpg|jpeg|png)$', caseSensitive: false).firstMatch(seg);
      return int.tryParse(m?.group(1) ?? '') ?? 999999;
    }

    urls.sort((a, b) => extractPageNum(a).compareTo(extractPageNum(b)));
    return urls.map((u) => MangaPageItem(url: u)).toList();
  }
}
