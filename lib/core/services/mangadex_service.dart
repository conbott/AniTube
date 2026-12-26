import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:http/http.dart' as http;
import '../models/manga.dart';
import '../utils/manga_deduplicator.dart';
import '../utils/network_error_helper.dart';
import '../utils/search_relevance.dart';
import '../utils/text_encoding_helper.dart';
import 'doh_http_client.dart';

/// Official MangaDex REST JSON v5 API client (`https://api.mangadex.org`).
///
/// Complies with MangaDex API guidelines:
/// - `User-Agent: AniTube/1.0` with no `Referer` or `Via` headers.
/// - Global throttling (<= ~3.8 req/s) and `/at-home/server` sliding window (< 40 req/min).
/// - HTTP 429 backoff honoring `X-RateLimit-Retry-After` and immediate abort on HTTP 403.
/// - Short-lived `< 10 min` cache for `/at-home/server` page URLs.
/// - Optional DNS-over-HTTPS (1.1.1.1) routing via [DohHttpClient].
class MangaDexService {
  static const String apiBase = 'https://api.mangadex.org';
  static const String uploadsBase = 'https://uploads.mangadex.org';
  static const String userAgent = 'AniTube/1.0';

  static const Map<String, String> apiHeaders = {
    'User-Agent': userAgent,
    'Accept': 'application/json',
  };

  static const Map<String, String> imageHeaders = {
    'User-Agent': userAgent,
    'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
  };

  /// Global request throttle: minimum 260 ms between requests (< 4 req/sec).
  static const Duration _minGlobalInterval = Duration(milliseconds: 260);
  static const Duration _atHomeWindow = Duration(minutes: 1);
  static const int _maxAtHomePerWindow = 35; // strictly under 40 req/min
  static const Duration _atHomeCacheTtl = Duration(minutes: 9, seconds: 30);

  static DateTime? _lastRequestAt;
  static Future<void> _throttleChain = Future.value();
  static final List<DateTime> _atHomeHistory = [];
  static final Map<String, ({List<MangaPageItem> pages, DateTime expiresAt})>
      _atHomeCache = {};

  final http.Client _client;
  final bool _enableThrottle;
  final DateTime Function() _now;
  String? lastError;
  bool lastErrorIsConnection = false;

  MangaDexService({
    http.Client? client,
    bool Function()? isDohEnabled,
    bool? enableThrottle,
    DateTime Function()? now,
  })  : _client = client ?? DohHttpClient(isDohEnabled: isDohEnabled),
        _enableThrottle = enableThrottle ??
            (kIsWeb || !Platform.environment.containsKey('FLUTTER_TEST')),
        _now = now ?? DateTime.now;

  static void clearAtHomeCache() {
    _atHomeCache.clear();
  }

  static String buildCoverUrl(
    String mangaId,
    String fileName, {
    bool smallThumbnail = false,
  }) {
    final cleanId = mangaId.trim();
    final cleanFile = fileName.trim();
    if (cleanId.isEmpty || cleanFile.isEmpty) return '';
    final suffix = smallThumbnail ? '.256.jpg' : '.512.jpg';
    return '$uploadsBase/covers/$cleanId/$cleanFile$suffix';
  }

  static String? smallCoverFallbackUrl(String url) {
    if (!url.contains('uploads.mangadex.org/covers/')) return null;
    if (url.endsWith('.512.jpg')) {
      return '${url.substring(0, url.length - 8)}.256.jpg';
    }
    if (url.endsWith('.256.jpg')) {
      return url.substring(0, url.length - 8);
    }
    return null;
  }

  Future<void> _acquireSlot({required bool isAtHome}) async {
    if (!_enableThrottle) return;
    final prev = _throttleChain;
    final gate = Completer<void>();
    _throttleChain = gate.future;
    await prev;
    try {
      final now = _now();
      if (_lastRequestAt != null) {
        final elapsed = now.difference(_lastRequestAt!);
        if (elapsed < _minGlobalInterval) {
          await Future.delayed(_minGlobalInterval - elapsed);
        }
      }
      if (isAtHome) {
        final checkNow = _now();
        _atHomeHistory.removeWhere((t) => checkNow.difference(t) >= _atHomeWindow);
        if (_atHomeHistory.length >= _maxAtHomePerWindow) {
          final oldest = _atHomeHistory.first;
          final wait = _atHomeWindow - checkNow.difference(oldest) + const Duration(milliseconds: 100);
          if (!wait.isNegative) {
            await Future.delayed(wait);
          }
          final afterWait = _now();
          _atHomeHistory.removeWhere((t) => afterWait.difference(t) >= _atHomeWindow);
        }
        _atHomeHistory.add(_now());
      }
      _lastRequestAt = _now();
    } finally {
      gate.complete();
    }
  }

  static String _truncateBody(String body) {
    final clean = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    return clean.length > 240 ? '${clean.substring(0, 240)}...' : clean;
  }

  Future<http.Response?> _get(Uri uri, {bool isAtHome = false}) async {
    for (int attempt = 0; attempt < 2; attempt++) {
      await _acquireSlot(isAtHome: isAtHome);
      try {
        final res = await _client
            .get(uri, headers: apiHeaders)
            .timeout(const Duration(seconds: 15));

        if (res.statusCode == 403) {
          // Immediately abort retries on HTTP 403 so we never escalate an IP cooldown.
          lastErrorIsConnection = false;
          lastError = 'MangaDex access was denied (HTTP 403). Please try again later.';
          debugPrint('[MangaDex] HTTP 403 for $uri: ${_truncateBody(res.body)}');
          return null;
        }

        if (res.statusCode == 429) {
          debugPrint('[MangaDex] HTTP 429 for $uri: ${_truncateBody(res.body)}');
          if (attempt >= 1) {
            lastErrorIsConnection = false;
            lastError = 'MangaDex is rate-limiting requests (HTTP 429). Please retry shortly.';
            return null;
          }
          final wait = _parseRetryAfter(res.headers);
          if (wait == null || wait.inSeconds > 45) {
            lastErrorIsConnection = false;
            lastError = 'MangaDex is rate-limiting requests (HTTP 429). Please retry shortly.';
            return null;
          }
          await Future.delayed(wait);
          continue;
        }

        if (res.statusCode != 200) {
          lastErrorIsConnection = false;
          lastError = 'MangaDex returned HTTP ${res.statusCode}. Please try again.';
          debugPrint(
            '[MangaDex] HTTP ${res.statusCode} for $uri: ${_truncateBody(res.body)}',
          );
        }

        return res;
      } catch (e) {
        debugPrint('[MangaDex] Request error for $uri (attempt ${attempt + 1}): $e');
        if (attempt >= 1) {
          final isConn = NetworkErrorHelper.isConnectionError(e);
          lastErrorIsConnection = isConn;
          lastError = NetworkErrorHelper.sanitizeErrorMessage(
            sourceName: 'MangaDex',
            isConnectionError: isConn,
            isDohEnabled: DohHttpClient.useDnsOverHttps,
          );
          return null;
        }
      }
    }
    return null;
  }

  Duration? _parseRetryAfter(Map<String, String> headers) {
    String? raw;
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == 'x-ratelimit-retry-after' ||
          entry.key.toLowerCase() == 'retry-after') {
        raw = entry.value.trim();
        break;
      }
    }
    if (raw == null || raw.isEmpty) {
      return const Duration(seconds: 2);
    }
    final numVal = double.tryParse(raw);
    if (numVal == null) return const Duration(seconds: 2);

    int seconds;
    if (numVal > 1000000000) {
      // Unix timestamp (seconds)
      final nowSec = _now().millisecondsSinceEpoch / 1000.0;
      seconds = (numVal - nowSec).ceil();
    } else {
      seconds = numVal.ceil();
    }
    if (seconds < 1) seconds = 1;
    if (seconds > 45) return Duration(seconds: seconds);
    return Duration(seconds: seconds);
  }

  static List<String> _contentRatings(bool includeNsfw) => includeNsfw
      ? const ['safe', 'suggestive', 'erotica', 'pornographic']
      : const ['safe', 'suggestive'];

  static Uri _buildApiUri(String path, Map<String, dynamic> queryParams) {
    final cleanParams = <String, dynamic>{};
    for (final e in queryParams.entries) {
      cleanParams[e.key] = e.value;
    }
    return Uri.https('api.mangadex.org', path, cleanParams);
  }

  Future<List<MangaSummary>> browse({
    String category = 'latest', // 'latest', 'popular', 'trending', 'follows', 'recent', 'complete'
    int page = 1,
    String? typeFilter,
    bool includeNsfw = false,
    int limit = 24,
  }) async {
    lastError = null;
    lastErrorIsConnection = false;
    final normCategory = category.trim().toLowerCase();
    final normType = typeFilter?.trim().toLowerCase();
    final offset = ((page - 1) * limit).clamp(0, 9000);
    final params = <String, dynamic>{
      'limit': '$limit',
      'offset': '$offset',
      'includes[]': const ['cover_art', 'author'],
      'contentRating[]': _contentRatings(includeNsfw),
      'availableTranslatedLanguage[]': const ['en'],
      'hasAvailableChapters': 'true',
    };

    switch (normCategory) {
      case 'popular':
      case 'trending':
      case 'follows':
        params['order[followedCount]'] = 'desc';
        break;
      case 'recent':
        params['order[createdAt]'] = 'desc';
        break;
      case 'complete':
        params['status[]'] = const ['completed'];
        params['order[followedCount]'] = 'desc';
        break;
      default:
        params['order[latestUploadedChapter]'] = 'desc';
        break;
    }

    if (normType != null && normType.isNotEmpty && normType != 'all') {
      final langs = switch (normType) {
        'manhwa' => const ['ko'],
        'manhua' => const ['zh', 'zh-hk'],
        'manga' => const ['ja'],
        _ => const <String>[],
      };
      if (langs.isNotEmpty) {
        params['originalLanguage[]'] = langs;
      }
    }

    final res = await _get(_buildApiUri('/manga', params));
    if (res == null || res.statusCode != 200) return const [];
    try {
      final decoded = jsonDecode(decodeHttpBody(res));
      if (decoded is! Map<String, dynamic>) {
        lastError = 'MangaDex returned unexpected JSON structure.';
        return const [];
      }
      return parseMangaListJson(decoded, includeNsfw: includeNsfw);
    } catch (e) {
      lastErrorIsConnection = false;
      lastError = 'MangaDex returned unexpected data. Please try again.';
      debugPrint('[MangaDex] browse parse error: $e');
      return const [];
    }
  }

  Future<List<MangaSummary>> searchManga(
    String query, {
    int page = 1,
    String? typeFilter,
    bool includeNsfw = false,
    List<String> aliasQueries = const [],
    int limit = 24,
  }) async {
    lastError = null;
    lastErrorIsConnection = false;
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    final normType = typeFilter?.trim().toLowerCase();
    final offset = ((page - 1) * limit).clamp(0, 9000);
    final params = <String, dynamic>{
      'title': trimmed,
      'limit': '$limit',
      'offset': '$offset',
      'includes[]': const ['cover_art', 'author'],
      'contentRating[]': _contentRatings(includeNsfw),
      'order[relevance]': 'desc',
    };

    if (normType != null && normType.isNotEmpty && normType != 'all') {
      final langs = switch (normType) {
        'manhwa' => const ['ko'],
        'manhua' => const ['zh', 'zh-hk'],
        'manga' => const ['ja'],
        _ => const <String>[],
      };
      if (langs.isNotEmpty) {
        params['originalLanguage[]'] = langs;
      }
    }

    final res = await _get(_buildApiUri('/manga', params));
    if (res == null || res.statusCode != 200) return const [];
    try {
      final decoded = jsonDecode(decodeHttpBody(res));
      if (decoded is! Map<String, dynamic>) {
        lastError = 'MangaDex returned unexpected JSON structure.';
        return const [];
      }
      final items = parseMangaListJson(decoded, includeNsfw: includeNsfw);
      return SearchRelevanceHelper.filterAndRank<MangaSummary>(
        items,
        trimmed,
        (m) => [m.title, ...m.altTitles],
        extraQueries: aliasQueries,
      );
    } catch (e) {
      lastErrorIsConnection = false;
      lastError = 'MangaDex returned unexpected data. Please try again.';
      debugPrint('[MangaDex] searchManga parse error: $e');
      return const [];
    }
  }

  /// Resolves author UUIDs across top alias variants via `/author?name=...`,
  /// then fetches paginated `/manga` works (`limit=100`) covering both `authors[]`
  /// and `artists[]` credits with `includes[]=cover_art&includes[]=author&includes[]=artist`.
  Future<List<MangaSummary>> searchMangaByAuthor(
    String authorQuery, {
    bool includeNsfw = false,
    int limit = 100,
    List<String> aliasVariants = const [],
  }) async {
    lastError = null;
    lastErrorIsConnection = false;
    final trimmed = authorQuery.trim();
    if (trimmed.isEmpty) return const [];

    final allAliases = <String>{
      trimmed,
      for (final a in aliasVariants)
        if (a.trim().isNotEmpty) a.trim(),
    }.toList();

    final queryVariants = _buildAuthorQueryVariants(trimmed, extraAliases: aliasVariants);
    final matchedAuthorIds = <String>{};

    for (final variant in queryVariants.take(6)) {
      final uri = _buildApiUri('/author', {
        'name': variant,
        'limit': '10',
      });
      final res = await _get(uri);
      if (res == null || res.statusCode != 200) continue;
      try {
        final decoded = jsonDecode(res.body);
        if (decoded is! Map<String, dynamic>) continue;
        final ids = parseMatchingAuthorIdsForAliases(decoded, allAliases);
        matchedAuthorIds.addAll(ids);
      } catch (e) {
        debugPrint('[MangaDex] author lookup parse error: $e');
      }
    }

    if (matchedAuthorIds.isEmpty) return const [];

    final targetIds = matchedAuthorIds.take(10).toList();
    final pageLimit = limit.clamp(1, 100);

    Future<List<MangaSummary>> fetchByRoleField(String roleField) async {
      if (targetIds.isEmpty) return const [];
      final collected = <MangaSummary>[];
      int offset = 0;
      const int maxPages = 5;
      for (int page = 0; page < maxPages; page++) {
        final mangaUri = _buildApiUri('/manga', {
          roleField: targetIds,
          'limit': '$pageLimit',
          'offset': '$offset',
          'includes[]': const ['cover_art', 'author', 'artist'],
          'contentRating[]': _contentRatings(includeNsfw),
          'order[followedCount]': 'desc',
        });
        final mangaRes = await _get(mangaUri);
        if (mangaRes == null || mangaRes.statusCode != 200) break;
        try {
          final decoded = jsonDecode(mangaRes.body);
          if (decoded is! Map<String, dynamic>) break;
          final pageItems = parseMangaListJson(decoded, includeNsfw: includeNsfw);
          for (final item in pageItems) {
            if (item.authors.isNotEmpty &&
                !MangaDeduplicator.authorMatchesAnyAlias(allAliases, item.authors)) {
              continue;
            }
            collected.add(item);
          }

          final rawData = decoded['data'] as List<dynamic>? ?? const [];
          final total = (decoded['total'] as num?)?.toInt() ?? rawData.length;
          offset += rawData.length;
          if (rawData.length < pageLimit || offset >= total) break;
        } catch (e) {
          lastError = 'MangaDex author works parse error: $e';
          debugPrint('[MangaDex] author works parse error: $e');
          break;
        }
      }
      return collected;
    }

    final byAuthor = await fetchByRoleField('authors[]');
    final byArtist = await fetchByRoleField('artists[]');

    final seenIds = <String>{};
    final combined = <MangaSummary>[];
    for (final item in [...byAuthor, ...byArtist]) {
      if (seenIds.add(item.id)) {
        combined.add(item);
      }
    }
    return combined;
  }

  static List<String> _buildAuthorQueryVariants(
    String raw, {
    List<String> extraAliases = const [],
  }) {
    final seenLower = <String>{};
    final variants = <String>[];

    void addCandidate(String s) {
      final clean = s.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (clean.isEmpty) return;
      if (seenLower.add(clean.toLowerCase())) {
        variants.add(clean);
      }
    }

    String spacedFor(String input) => input
        .trim()
        .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]} ${m[2]}')
        .replaceAll(RegExp(r'[,/]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    // 1. Prioritize direct query + explicit aliases first so .take(6) covers all top aliases.
    final primarySpaced = spacedFor(raw);
    addCandidate(primarySpaced);
    addCandidate(raw);
    for (final alias in extraAliases) {
      addCandidate(alias);
    }

    // 2. Add folded, reversed, and collapsed expansions.
    for (final input in [raw, ...extraAliases]) {
      final spaced = spacedFor(input);
      if (spaced.isEmpty) continue;
      final tokens = spaced.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
      final reversed = tokens.length == 2 ? '${tokens[1]} ${tokens[0]}' : '';
      final folded = MangaDeduplicator.foldAuthorRomanization(spaced)
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      final collapsed = spaced.replaceAll(RegExp(r'\s+'), '');

      if (folded.isNotEmpty) addCandidate(folded);
      if (reversed.isNotEmpty) addCandidate(reversed);
      if (collapsed.isNotEmpty) addCandidate(collapsed);
    }
    return variants;
  }

  static bool authorNameMatches(String query, String candidate) =>
      MangaDeduplicator.authorMatchesQuery(query, [candidate]);

  static Map<String, dynamic> _asMap(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    return const {};
  }

  static List<dynamic> _asList(dynamic value) {
    return value is List ? value : const [];
  }

  static List<String> parseMatchingAuthorIds(
    Map<String, dynamic> authorResponse,
    String query,
  ) =>
      parseMatchingAuthorIdsForAliases(authorResponse, [query]);

  static List<String> parseMatchingAuthorIdsForAliases(
    Map<String, dynamic> authorResponse,
    Iterable<String> aliases,
  ) {
    final data = _asList(authorResponse['data']);
    final out = <String>[];
    for (final rawItem in data) {
      final item = _asMap(rawItem);
      final id = (item['id'] ?? '').toString().trim();
      final attrs = _asMap(item['attributes']);
      final name = (attrs['name'] ?? '').toString().trim();
      if (id.isNotEmpty &&
          name.isNotEmpty &&
          MangaDeduplicator.authorMatchesAnyAlias(aliases, [name])) {
        out.add(id);
      }
    }
    return out;
  }

  /// Parses `/manga` (or `/manga/{id}`) JSON payload into [MangaSummary] objects.
  static List<MangaSummary> parseMangaListJson(
    Map<String, dynamic> json, {
    bool includeNsfw = false,
  }) {
    final raw = json['data'];
    final list = raw is List ? raw : (raw is Map ? [raw] : const []);
    final out = <MangaSummary>[];

    for (final rawItem in list) {
      if (rawItem is! Map) continue;
      try {
        final item = rawItem is Map<String, dynamic>
            ? rawItem
            : Map<String, dynamic>.from(rawItem);
        final summary = parseMangaItemJson(item, includeNsfw: includeNsfw);
        if (summary != null) out.add(summary);
      } catch (e) {
        debugPrint('[MangaDex] Skipping malformed manga item: $e');
      }
    }
    return out;
  }

  static String _pickLocalizedText(dynamic mapOrStr) {
    if (mapOrStr is String) return mapOrStr.trim();
    if (mapOrStr is! Map) return '';
    for (final key in const ['en', 'ja-ro', 'ja', 'ko', 'zh-ro', 'zh']) {
      final val = mapOrStr[key]?.toString().trim() ?? '';
      if (val.isNotEmpty) return val;
    }
    for (final val in mapOrStr.values) {
      final s = val?.toString().trim() ?? '';
      if (s.isNotEmpty) return s;
    }
    return '';
  }

  static MangaSummary? parseMangaItemJson(
    Map<String, dynamic> item, {
    bool includeNsfw = false,
  }) {
    final id = (item['id'] ?? '').toString().trim();
    if (id.isEmpty) return null;

    final attrs = _asMap(item['attributes']);
    final contentRating = (attrs['contentRating'] ?? 'safe').toString().toLowerCase();
    final isNsfw = contentRating == 'erotica' || contentRating == 'pornographic';
    if (!includeNsfw && isNsfw) return null;

    final titleRaw = attrs['title'];
    final primaryTitle = _pickLocalizedText(titleRaw);
    if (primaryTitle.isEmpty) return null;

    final altSet = <String>{};
    if (titleRaw is Map) {
      for (final v in titleRaw.values) {
        final s = v?.toString().trim() ?? '';
        if (s.isNotEmpty && s != primaryTitle) altSet.add(s);
      }
    }
    for (final altEntry in _asList(attrs['altTitles'])) {
      if (altEntry is Map) {
        for (final v in altEntry.values) {
          final s = v?.toString().trim() ?? '';
          if (s.isNotEmpty && s != primaryTitle) altSet.add(s);
        }
      }
    }

    String coverFile = '';
    final authors = <String>[];
    final seenAuthors = <String>{};
    for (final rawRel in _asList(item['relationships'])) {
      if (rawRel is! Map) continue;
      final rel = _asMap(rawRel);
      final type = (rel['type'] ?? '').toString();
      final rAttrs = _asMap(rel['attributes']);
      if (type == 'cover_art' && coverFile.isEmpty) {
        coverFile = (rAttrs['fileName'] ?? '').toString().trim();
      } else if ((type == 'author' || type == 'artist') && rAttrs.isNotEmpty) {
        final name = (rAttrs['name'] ?? '').toString().trim();
        if (name.isNotEmpty && seenAuthors.add(name.toLowerCase())) {
          authors.add(name);
        }
      }
    }

    final coverUrl = buildCoverUrl(id, coverFile);
    final origLang = (attrs['originalLanguage'] ?? '').toString().toLowerCase();
    final type = switch (origLang) {
      'ko' => 'manhwa',
      'zh' || 'zh-hk' => 'manhua',
      _ => 'manga',
    };

    final rawStatus = (attrs['status'] ?? '').toString().trim();
    final status = rawStatus.isNotEmpty
        ? '${rawStatus[0].toUpperCase()}${rawStatus.substring(1)}'
        : 'Unknown';

    final lastChapter = (attrs['lastChapter'] ?? '').toString().trim();
    final latestLabel = lastChapter.isNotEmpty ? 'Ch. $lastChapter' : '';

    // MangaDex returns `links: []` or `null` instead of `{}` when absent.
    final links = _asMap(attrs['links']);
    final alId = int.tryParse((links['al'] ?? '').toString().trim());
    final malId = int.tryParse((links['mal'] ?? '').toString().trim());

    return MangaSummary(
      id: id,
      title: primaryTitle,
      url: 'https://mangadex.org/title/$id',
      coverImage: coverUrl,
      latestChapter: latestLabel,
      status: status,
      source: 'mangadex',
      altTitles: altSet.toList(),
      authors: authors,
      type: type,
      year: (attrs['year'] as num?)?.toInt(),
      anilistId: alId,
      malId: malId,
      updatedAt: attrs['updatedAt']?.toString(),
      isNsfw: isNsfw,
      sourceIds: {'mangadex': id},
      sourceUrls: {'mangadex': 'https://mangadex.org/title/$id'},
    );
  }

  Future<MangaDetail?> getMangaDetail(MangaSummary summary) async {
    lastError = null;
    lastErrorIsConnection = false;
    final mangaId = summary.effectiveSourceIds['mangadex'] ?? summary.id;
    if (mangaId.isEmpty) return null;

    try {
      final detailUri = _buildApiUri('/manga/$mangaId', {
        'includes[]': const ['cover_art', 'author', 'artist'],
      });
      final detailRes = await _get(detailUri);
      Map<String, dynamic>? mangaData;
      if (detailRes != null && detailRes.statusCode == 200) {
        final decoded = jsonDecode(decodeHttpBody(detailRes));
        if (decoded is Map<String, dynamic> && decoded['data'] is Map<String, dynamic>) {
          mangaData = decoded['data'] as Map<String, dynamic>;
        }
      }

      final allChapters = <MangaChapter>[];
      int offset = 0;
      const int pageLimit = 100;
      for (int pageIdx = 0; pageIdx < 6; pageIdx++) {
        final feedUri = _buildApiUri('/manga/$mangaId/feed', {
          'translatedLanguage[]': const ['en'],
          'includes[]': const ['scanlation_group'],
          'contentRating[]': const ['safe', 'suggestive', 'erotica', 'pornographic'],
          'order[chapter]': 'desc',
          'limit': '$pageLimit',
          'offset': '$offset',
        });
        final feedRes = await _get(feedUri);
        if (feedRes == null || feedRes.statusCode != 200) break;
        final decoded = jsonDecode(decodeHttpBody(feedRes));
        if (decoded is! Map<String, dynamic>) break;
        final pageChapters = parseFeedChaptersJson(decoded);
        allChapters.addAll(pageChapters);

        final rawData = decoded['data'] as List<dynamic>? ?? const [];
        final total = (decoded['total'] as num?)?.toInt() ?? rawData.length;
        offset += rawData.length;
        if (rawData.length < pageLimit || offset >= total) break;
      }

      if (mangaData == null && allChapters.isEmpty) return null;

      return parseDetailJson(
        summary,
        mangaData: mangaData,
        chapters: allChapters,
      );
    } catch (e) {
      debugPrint('[MangaDex] getMangaDetail error for $mangaId: $e');
      final isConn = NetworkErrorHelper.isConnectionError(e);
      lastErrorIsConnection = isConn;
      lastError = NetworkErrorHelper.sanitizeErrorMessage(
        sourceName: 'MangaDex',
        isConnectionError: isConn,
        isDohEnabled: DohHttpClient.useDnsOverHttps,
      );
      return null;
    }
  }

  static MangaDetail parseDetailJson(
    MangaSummary summary, {
    Map<String, dynamic>? mangaData,
    List<MangaChapter> chapters = const [],
  }) {
    final parsedSummary = mangaData != null
        ? (parseMangaItemJson(mangaData, includeNsfw: true) ?? summary)
        : summary;

    final attrs = _asMap(mangaData?['attributes']);
    final desc = _pickLocalizedText(attrs['description']);

    final genres = <String>[];
    final seenTags = <String>{};
    for (final rawTag in _asList(attrs['tags'])) {
      final tag = _asMap(rawTag);
      final tagAttrs = _asMap(tag['attributes']);
      final tName = _pickLocalizedText(tagAttrs['name']);
      if (tName.isNotEmpty && seenTags.add(tName)) {
        genres.add(tName);
      }
    }

    final artists = <String>[];
    final seenArtists = <String>{};
    for (final rawRel in _asList(mangaData?['relationships'])) {
      final rel = _asMap(rawRel);
      if (rel['type'] == 'artist') {
        final rAttrs = _asMap(rel['attributes']);
        final name = (rAttrs['name'] ?? '').toString().trim();
        if (name.isNotEmpty && seenArtists.add(name.toLowerCase())) {
          artists.add(name);
        }
      }
    }

    final mergedSummary = parsedSummary.copyWith(
      coverImage: parsedSummary.coverImage.isNotEmpty
          ? parsedSummary.coverImage
          : summary.coverImage,
      altTitles: {
        ...summary.altTitles,
        ...parsedSummary.altTitles,
      }.toList(),
      authors: parsedSummary.authors.isNotEmpty
          ? parsedSummary.authors
          : summary.authors,
      anilistId: parsedSummary.anilistId ?? summary.anilistId,
      malId: parsedSummary.malId ?? summary.malId,
      sourceIds: {
        ...summary.effectiveSourceIds,
        ...parsedSummary.effectiveSourceIds,
      },
      sourceUrls: {
        ...summary.effectiveSourceUrls,
        ...parsedSummary.effectiveSourceUrls,
      },
    );

    final sorted = List<MangaChapter>.from(chapters)
      ..sort((a, b) => b.chapterNumber.compareTo(a.chapterNumber));

    return MangaDetail(
      summary: mergedSummary,
      authors: mergedSummary.authors.join(', '),
      artists: artists,
      description: desc,
      genres: genres,
      altNames: mergedSummary.altTitles,
      chapters: sorted,
      anilistUrl: mergedSummary.anilistId != null
          ? 'https://anilist.co/manga/${mergedSummary.anilistId}'
          : null,
      malUrl: mergedSummary.malId != null
          ? 'https://myanimelist.net/manga/${mergedSummary.malId}'
          : null,
    );
  }

  /// Parses `/manga/{id}/feed` JSON, skipping chapters with `externalUrl != null`
  /// or `pages == 0`, and attaching `scanlation_group` credit.
  /// Batch-fetches latest chapter metadata for up to 50 MangaDex IDs per request.
  /// Falls back to a single-item `/feed?limit=1&order[chapter]=desc` call only
  /// when `attributes.lastChapter` is empty (common for ongoing series).
  Future<Map<String, ({String latestChapter, double chapterNumber, String? updatedAt})>>
      fetchBatchLatestChapters(List<String> mangaIds) async {
    final cleanIds =
        mangaIds.map((id) => id.trim()).where((id) => id.isNotEmpty).toSet().toList();
    if (cleanIds.isEmpty) return const {};

    final result =
        <String, ({String latestChapter, double chapterNumber, String? updatedAt})>{};
    final missingFeedIds = <String>[];

    for (int start = 0; start < cleanIds.length; start += 50) {
      final chunk = cleanIds.sublist(start, (start + 50).clamp(0, cleanIds.length));
      final uri = _buildApiUri('/manga', {
        'ids[]': chunk,
        'limit': '${chunk.length}',
        'contentRating[]': const ['safe', 'suggestive', 'erotica', 'pornographic'],
      });
      final res = await _get(uri);
      if (res == null || res.statusCode != 200) continue;
      final decoded = jsonDecode(decodeHttpBody(res));
      if (decoded is! Map<String, dynamic>) continue;
      final list = (decoded['data'] as List<dynamic>?) ?? const [];
      for (final raw in list.whereType<Map<String, dynamic>>()) {
        final id = (raw['id'] ?? '').toString().trim();
        if (id.isEmpty) continue;
        final attrs = _asMap(raw['attributes']);
        final lastChStr = (attrs['lastChapter'] ?? '').toString().trim();
        final updatedAt = attrs['updatedAt']?.toString();
        final chNum = MangaUpdateState.parseChapterNumber(lastChStr);
        if (chNum > 0) {
          result[id] = (
            latestChapter: 'Ch. ${MangaUpdateState.formatChapterNumber(chNum)}',
            chapterNumber: chNum,
            updatedAt: updatedAt,
          );
        } else {
          missingFeedIds.add(id);
        }
      }
    }

    // Politely check `/feed?limit=1` (concurrency cap 2) only for ongoing titles without `lastChapter`.
    for (int start = 0; start < missingFeedIds.length; start += 2) {
      final pair =
          missingFeedIds.sublist(start, (start + 2).clamp(0, missingFeedIds.length));
      await Future.wait(pair.map((id) async {
        final feedUri = _buildApiUri('/manga/$id/feed', {
          'translatedLanguage[]': const ['en'],
          'contentRating[]': const ['safe', 'suggestive', 'erotica', 'pornographic'],
          'order[chapter]': 'desc',
          'limit': '1',
        });
        final feedRes = await _get(feedUri);
        if (feedRes == null || feedRes.statusCode != 200) return;
        final decoded = jsonDecode(decodeHttpBody(feedRes));
        if (decoded is! Map<String, dynamic>) return;
        final chapters = parseFeedChaptersJson(decoded);
        if (chapters.isEmpty) return;
        final latest = chapters.first;
        final chNum = latest.chapterNumber > 0
            ? latest.chapterNumber
            : MangaUpdateState.parseChapterNumber(latest.title);
        if (chNum > 0) {
          result[id] = (
            latestChapter: 'Ch. ${MangaUpdateState.formatChapterNumber(chNum)}',
            chapterNumber: chNum,
            updatedAt: latest.uploadDate,
          );
        }
      }));
    }

    return result;
  }

  static List<MangaChapter> parseFeedChaptersJson(Map<String, dynamic> feedJson) {
    final rawList = _asList(feedJson['data']);
    final chapters = <MangaChapter>[];

    for (final rawItem in rawList) {
      if (rawItem is! Map) continue;
      final item = _asMap(rawItem);
      final chId = (item['id'] ?? '').toString().trim();
      if (chId.isEmpty) continue;

      final attrs = _asMap(item['attributes']);
      if (attrs['externalUrl'] != null) continue;
      final pages = (attrs['pages'] as num?)?.toInt() ?? 0;
      if (pages == 0) continue;

      final chNumStr = (attrs['chapter'] ?? '').toString().trim();
      final chNum = double.tryParse(chNumStr) ?? 0.0;
      final vol = int.tryParse((attrs['volume'] ?? '').toString().trim());
      final rawTitle = (attrs['title'] ?? '').toString().trim();

      final formattedNum = chNumStr.isNotEmpty
          ? chNumStr
          : chNum.toStringAsFixed(chNum % 1 == 0 ? 0 : 1);
      final title = rawTitle.isNotEmpty
          ? 'Ch. $formattedNum — $rawTitle'
          : (chNumStr.isNotEmpty ? 'Chapter $formattedNum' : 'Oneshot');

      final groupNames = <String>[];
      for (final rawRel in _asList(item['relationships'])) {
        final rel = _asMap(rawRel);
        if (rel['type'] == 'scanlation_group') {
          final rAttrs = _asMap(rel['attributes']);
          final gName = (rAttrs['name'] ?? '').toString().trim();
          if (gName.isNotEmpty && !groupNames.contains(gName)) {
            groupNames.add(gName);
          }
        }
      }

      final publishAt = (attrs['publishAt'] ?? attrs['readableAt'] ?? attrs['updatedAt'])
          ?.toString()
          .split('T')
          .first;

      chapters.add(MangaChapter(
        id: chId,
        title: title,
        url: 'https://mangadex.org/chapter/$chId',
        chapterNumber: chNum,
        volume: (vol != null && vol > 0) ? vol : null,
        uploadDate: publishAt,
        groupName: groupNames.isNotEmpty ? groupNames.join(', ') : null,
        language: (attrs['translatedLanguage'] ?? 'en').toString(),
      ));
    }
    return chapters;
  }

  /// Resolves page image URLs via `/at-home/server/{chapterId}`, caching for < 10 minutes.
  Future<List<MangaPageItem>> getChapterPages(String chapterIdOrUrl) async {
    final chapterId = extractChapterId(chapterIdOrUrl);
    if (chapterId.isEmpty) return const [];

    final now = _now();
    _atHomeCache.removeWhere((_, v) => !now.isBefore(v.expiresAt));
    final cached = _atHomeCache[chapterId];
    if (cached != null && now.isBefore(cached.expiresAt)) {
      return cached.pages;
    }

    final uri = Uri.parse('$apiBase/at-home/server/$chapterId');
    final res = await _get(uri, isAtHome: true);
    if (res == null || res.statusCode != 200) return const [];

    try {
      final decoded = jsonDecode(decodeHttpBody(res));
      if (decoded is! Map<String, dynamic>) return const [];
      final pages = parseAtHomeJson(decoded);
      if (pages.isNotEmpty) {
        _atHomeCache[chapterId] = (
          pages: pages,
          expiresAt: _now().add(_atHomeCacheTtl),
        );
      }
      return pages;
    } catch (_) {
      return const [];
    }
  }

  static String extractChapterId(String chapterIdOrUrl) {
    final trimmed = chapterIdOrUrl.trim();
    if (trimmed.isEmpty) return '';
    final m = RegExp(r'/chapter/([0-9a-fA-F-]+)').firstMatch(trimmed);
    if (m != null) return m.group(1)!;
    return trimmed;
  }

  static List<MangaPageItem> parseAtHomeJson(Map<String, dynamic> json) {
    final baseUrl = (json['baseUrl'] ?? '').toString().trim().replaceAll(RegExp(r'/+$'), '');
    final chapter = _asMap(json['chapter']);
    final hash = (chapter['hash'] ?? '').toString().trim();
    if (baseUrl.isEmpty || hash.isEmpty) return const [];

    final dataFiles = _asList(chapter['data'])
        .map((e) => e.toString().trim())
        .where((s) => s.isNotEmpty)
        .toList();
    final dataSaverFiles = _asList(chapter['dataSaver'])
        .map((e) => e.toString().trim())
        .where((s) => s.isNotEmpty)
        .toList();

    final useFiles = dataFiles.isNotEmpty ? dataFiles : dataSaverFiles;
    final qualityPath = dataFiles.isNotEmpty ? 'data' : 'data-saver';

    return useFiles
        .map((file) => MangaPageItem(url: '$baseUrl/$qualityPath/$hash/$file'))
        .toList();
  }
}
