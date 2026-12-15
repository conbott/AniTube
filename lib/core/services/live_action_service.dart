import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:http/http.dart' as http;
import '../models/anime.dart';
import '../models/stream_source.dart';
import '../utils/search_relevance.dart';
import 'anisearch_service.dart';
import 'archive_org_service.dart';
import 'subtitle_service.dart';

/// Cached non-blocking rating enricher (IMDb primary via Cinemeta -> TMDB -> TVMaze)
/// for Live Action & Movie cards.
class LiveActionRatingCache extends ChangeNotifier {
  LiveActionRatingCache._();
  static final LiveActionRatingCache instance = LiveActionRatingCache._();

  final Map<String, ({double rating, String source})> _scores = {};
  final Set<String> _inFlight = {};

  double? getCached(String title) => _scores[_normKey(title)]?.rating;

  ({double rating, String source})? getCachedInfo(
    String title, {
    String year = '',
    bool isMovie = false,
  }) =>
      _scores[_itemKey(title, year: year, isMovie: isMovie)] ??
      _scores[_normKey(title)];

  static String _normKey(String t) =>
      t.toLowerCase().replaceAll(RegExp(r'\(\d{4}\)|[^a-z0-9]'), '');

  static String _itemKey(String title, {String year = '', bool isMovie = false}) =>
      '${_normKey(title)}|${year.trim()}|${isMovie ? 'm' : 't'}';

  Future<void> lookupIfNeeded(
    LiveActionItem item,
    LiveActionService service,
  ) async {
    if (item.rating != null && item.rating! > 0 && item.ratingSource == 'IMDb') {
      return;
    }
    final key = _itemKey(item.title, year: item.year, isMovie: item.isMovieItem);
    final norm = _normKey(item.title);
    if (norm.isEmpty || _scores.containsKey(key) || !_inFlight.add(key)) return;
    try {
      final rec = await service.fetchExternalRatingRecord(
        item.title,
        year: item.year,
        isMovie: item.isMovieItem,
      );
      if (rec != null && rec.rating > 0) {
        _scores[key] = rec;
        _scores.putIfAbsent(norm, () => rec);
        notifyListeners();
      }
    } finally {
      _inFlight.remove(key);
    }
  }
}

/// Unified Live Action / Asian Drama / Movie / Cartoons streaming service combining:
/// 1. Arc018 (`arc018.stream` SSR catalog + Vidmoly/kaembed HLS + qqqcdn VTT subtitles)
/// 2. Beta Cno (`beta.cno.to/screen-api` TMDB-enriched catalog, metadata & IMDb resolver)
/// 3. OneTouchTV (`api3.devcorp.me` AES-256-CBC decrypted JSON + direct `.m3u8` HLS)
/// 4. AsiaFlix (`asiaflix.net` SSR `ng-state` + Vidmoly/Mixdrop/Streamtape extractors)
/// 5. AniSearch (`anisearch.com/movie`) for metadata & fallback discovery
class LiveActionService {
  static const String _arc018Base = 'https://arc018.stream';
  static const String _betaCnoApiBase = 'https://beta.cno.to/screen-api';
  static const String _otvBase = 'https://api3.devcorp.me';
  static const String _afBase = 'https://asiaflix.net';
  static const String _vidSrcBuzzBase = 'https://vidsrc.buzz';
  static const String _otvKey = 'im72charPasswordofdInitVectorStm';
  static const String _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  final http.Client _client;
  final AniSearchService _aniSearch;
  final ArchiveOrgService _archiveOrg;

  LiveActionService({
    http.Client? client,
    AniSearchService? aniSearch,
    ArchiveOrgService? archiveOrg,
  })  : _client = client ?? http.Client(),
        _aniSearch = aniSearch ?? AniSearchService(),
        _archiveOrg = archiveOrg ?? ArchiveOrgService(client: client);

  static String decryptOtvPayload(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.startsWith('{') || trimmed.startsWith('[')) {
      return trimmed;
    }
    final b64 = trimmed.replaceAll('@', '+').replaceAll('-_.', '/');
    final key = enc.Key.fromUtf8(_otvKey);
    final iv = enc.IV.fromUtf8(_otvKey.substring(0, 16));
    return enc.Encrypter(enc.AES(key, mode: enc.AESMode.cbc)).decrypt64(b64, iv: iv);
  }

  Future<Map<String, dynamic>?> _getOtvJson(String path) async {
    try {
      final res = await _client
          .get(Uri.parse('$_otvBase/$path'), headers: {'User-Agent': _ua})
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) return null;
      final plain = decryptOtvPayload(res.body);
      final decoded = jsonDecode(plain);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  Future<List<LiveActionItem>> browse({
    String category = 'popular', // 'popular', 'latest', 'movies', 'top', 'upcoming'
    String source = 'all', // 'all', 'arc018', 'beta_cno', 'onetouchtv', 'asiaflix', ('cinecat' alias)
    String mediaTypeFilter = 'all', // 'all', 'live_action', 'movies', 'anime'
    String query = '',
    int page = 1,
  }) async {
    final q = query.trim();
    final effectiveCategory = mediaTypeFilter == 'movies' && category != 'upcoming'
        ? 'movies'
        : category;

    List<LiveActionItem> raw;
    List<LiveActionItem> extraHints = const [];
    if (source == 'arc018') {
      if (q.isNotEmpty &&
          (mediaTypeFilter == 'live_action' || mediaTypeFilter == 'anime')) {
        final pair = await Future.wait([
          browseArc018(
            category: effectiveCategory,
            mediaTypeFilter: mediaTypeFilter,
            query: q,
            page: page,
          ).catchError((_) => const <LiveActionItem>[]),
          browseBetaCno(
            category: effectiveCategory,
            mediaTypeFilter: mediaTypeFilter,
            query: q,
            page: 1,
          ).catchError((_) => const <LiveActionItem>[]),
        ]);
        raw = pair[0];
        extraHints = pair[1];
      } else {
        raw = await browseArc018(
          category: effectiveCategory,
          mediaTypeFilter: mediaTypeFilter,
          query: q,
          page: page,
        );
      }
    } else if (source == 'beta_cno' || source == 'cinecat') {
      raw = await browseBetaCno(
        category: effectiveCategory,
        mediaTypeFilter: mediaTypeFilter,
        query: q,
        page: page,
      );
    } else if (source == 'anisearch') {
      raw = await _aniSearch.browseLiveAction(page: page, query: q);
    } else if (source == 'onetouchtv') {
      raw = await _browseOtv(category: effectiveCategory, query: q, page: page);
    } else if (source == 'archive_org') {
      final vids = await _archiveOrg.searchVideos(q, page: page);
      raw = vids.map((v) => v.toLiveActionItem()).toList();
    } else if (source == 'asiaflix') {
      raw = await _browseAsiaFlix(category: effectiveCategory, query: q, page: page);
    } else {
      // Default ('all') routes strictly through Arc018 + Beta Cno, only falling
      // back to OneTouchTV / AsiaFlix if both primary catalogs return empty.
      final primary = await Future.wait([
        browseArc018(
          category: effectiveCategory,
          mediaTypeFilter: mediaTypeFilter,
          query: q,
          page: page,
        ).catchError((_) => const <LiveActionItem>[]),
        browseBetaCno(
          category: effectiveCategory,
          mediaTypeFilter: mediaTypeFilter,
          query: q,
          page: page,
        ).catchError((_) => const <LiveActionItem>[]),
      ]);
      raw = mergeAndDedupe(primary[0], primary[1]);
      var rankingQuery = q;
      if (raw.isEmpty && q.isNotEmpty) {
        final stripped = stripSeasonFromTitle(q);
        if (stripped.season != null &&
            stripped.baseTitle.isNotEmpty &&
            stripped.baseTitle.toLowerCase() != q.toLowerCase()) {
          final basePrimary = await Future.wait([
            browseArc018(
              category: effectiveCategory,
              mediaTypeFilter: mediaTypeFilter,
              query: stripped.baseTitle,
              page: page,
            ).catchError((_) => const <LiveActionItem>[]),
            browseBetaCno(
              category: effectiveCategory,
              mediaTypeFilter: mediaTypeFilter,
              query: stripped.baseTitle,
              page: page,
            ).catchError((_) => const <LiveActionItem>[]),
          ]);
          raw = mergeAndDedupe(basePrimary[0], basePrimary[1]);
          if (raw.isNotEmpty) rankingQuery = stripped.baseTitle;
        }
      }
      if (raw.isEmpty) {
        final fallback = await Future.wait([
          _browseOtv(category: effectiveCategory, query: q, page: page)
              .catchError((_) => const <LiveActionItem>[]),
          _browseAsiaFlix(category: effectiveCategory, query: q, page: page)
              .catchError((_) => const <LiveActionItem>[]),
        ]);
        raw = mergeAndDedupe(fallback[0], fallback[1]);
      }

      if (q.isNotEmpty &&
          (mediaTypeFilter == 'live_action' || mediaTypeFilter == 'anime')) {
        raw = await _enrichSearchAnimationFlags(raw, extraHints: extraHints);
      }

      var filtered = applyMediaTypeFilter(raw, mediaTypeFilter);
      if (rankingQuery.isNotEmpty) {
        filtered = SearchRelevanceHelper.filterAndRank<LiveActionItem>(
          filtered,
          rankingQuery,
          (item) => [
            item.title,
            if (item.year.isNotEmpty) '${item.title} ${item.year}',
          ],
          extraBoost: (item) {
            int boost = item.source == 'arc018' ? 6 : 0;
            if (mediaTypeFilter == 'live_action' && !item.isAnimeOrCartoon) boost += 8;
            if (mediaTypeFilter == 'anime' && item.isAnimeOrCartoon) boost += 8;
            return boost;
          },
        );
      }
      return filtered;
    }

    if (q.isNotEmpty &&
        (mediaTypeFilter == 'live_action' || mediaTypeFilter == 'anime')) {
      raw = await _enrichSearchAnimationFlags(raw, extraHints: extraHints);
    }

    var filtered = applyMediaTypeFilter(raw, mediaTypeFilter);
    if (q.isNotEmpty) {
      filtered = SearchRelevanceHelper.filterAndRank<LiveActionItem>(
        filtered,
        q,
        (item) => [
          item.title,
          if (item.year.isNotEmpty) '${item.title} ${item.year}',
        ],
        extraBoost: (item) {
          int boost = item.source == 'arc018' ? 6 : 0;
          if (mediaTypeFilter == 'live_action' && !item.isAnimeOrCartoon) boost += 8;
          if (mediaTypeFilter == 'anime' && item.isAnimeOrCartoon) boost += 8;
          return boost;
        },
      );
    }
    return filtered;
  }

  /// Extracts a parent series title and explicit season number when a title or query
  /// appends `"Season 2: Subtitle"` (used to route split OneTouchTV/AsiaFlix entries
  /// back to Arc018/Beta Cno's multi-season catalog).
  /// Strips trailing season/part labels (e.g. "Season 2", "2nd Season", "S2") from titles.
  static ({String baseTitle, int? season}) stripSeasonFromTitle(String title) {
    final cleaned = title
        .replaceAll(RegExp(r'\(\d{4}\)'), '')
        .replaceAll(RegExp(r'\s*[\[(](?:tv|sub|dub|official|uncensored|raw)[\])]', caseSensitive: false), '')
        .trim();
    final ordinal = RegExp(
      r'\s*[:\-–—]?\s*\b(\d+)(?:st|nd|rd|th)\s+season\b.*$',
      caseSensitive: false,
    ).firstMatch(cleaned);
    if (ordinal != null) {
      final seasonNum = int.tryParse(ordinal.group(1) ?? '');
      final base = cleaned.substring(0, ordinal.start).trim();
      return (baseTitle: base.isNotEmpty ? base : cleaned, season: seasonNum);
    }
    final m = RegExp(
      r'\s*[:\-–—]?\s*\b(?:season|series|s)\s*(\d+)\b.*$',
      caseSensitive: false,
    ).firstMatch(cleaned);
    if (m == null) return (baseTitle: cleaned, season: null);
    final seasonNum = int.tryParse(m.group(1) ?? '');
    final base = cleaned.substring(0, m.start).trim();
    return (baseTitle: base.isNotEmpty ? base : cleaned, season: seasonNum);
  }

  /// Filters Live Action results by content-type dropdown:
  /// `all`, `live_action` (excludes animation unless no distinction), `movies`, `anime` (anime & cartoons).
  static List<LiveActionItem> applyMediaTypeFilter(
    List<LiveActionItem> items,
    String mediaTypeFilter,
  ) {
    return switch (mediaTypeFilter) {
      'movies' => items.where((it) => it.isMovieItem).toList(),
      'anime' => items.where((it) => it.isAnimeOrCartoon).toList(),
      'live_action' =>
        items.where((it) => !it.isMovieItem && !it.isAnimeOrCartoon).toList(),
      _ => items,
    };
  }

  /// Returns true if normalized titles represent the same show/movie (never cross-matching unrelated works,
  /// different seasons/parts, or remakes decades apart when years are available).
  static bool titlesStrictlyMatch(
    String a,
    String b, {
    String? yearA,
    String? yearB,
  }) {
    final ya = int.tryParse((yearA ?? '').trim());
    final yb = int.tryParse((yearB ?? '').trim());
    if (ya != null && yb != null && ya > 1900 && yb > 1900 && (ya - yb).abs() > 2) {
      return false;
    }

    int extractSeason(String s) {
      final m = RegExp(
        r'\b(?:season|series|s)\s*(\d+)\b|\bpart\s*(\d+)\b',
        caseSensitive: false,
      ).firstMatch(s);
      if (m != null) {
        return int.tryParse(m.group(1) ?? m.group(2) ?? '1') ?? 1;
      }
      return 1;
    }

    if (extractSeason(a) != extractSeason(b)) {
      return false;
    }

    String cleanStr(String s) => s
        .toLowerCase()
        .replaceAll(RegExp(r'\(\d{4}\)'), '')
        .replaceAll(RegExp(r'season\s*\d+|part\s*\d+'), '')
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    final ca = cleanStr(a);
    final cb = cleanStr(b);
    if (ca.isEmpty || cb.isEmpty) return false;
    final compactA = ca.replaceAll(' ', '');
    final compactB = cb.replaceAll(' ', '');
    if (compactA == compactB) return true;

    const stopWords = {'the', 'a', 'an', 'of', 'in', 'on', 'to', 'and', 'you', 'i', 'is'};
    final wordsA = ca.split(' ').where((w) => w.isNotEmpty).toList();
    final wordsB = cb.split(' ').where((w) => w.isNotEmpty).toList();
    final sigA = wordsA.where((w) => !stopWords.contains(w)).toSet();
    final sigB = wordsB.where((w) => !stopWords.contains(w)).toSet();
    final setA = sigA.isNotEmpty ? sigA : wordsA.toSet();
    final setB = sigB.isNotEmpty ? sigB : wordsB.toSet();

    final inter = setA.intersection(setB).length;
    final union = setA.union(setB).length;
    if (union == 0 || inter == 0) return false;
    // Require strong overlap so unrelated shows sharing common words never match
    return (inter / union) >= 0.72 && (setA.length - setB.length).abs() <= 1;
  }

  /// Returns true when a title is unreleased (future releaseDate/year) or within
  /// a recent theatrical pre-digital window so active feeds stay playable.
  static bool isUnreleasedOrTheatrical(LiveActionItem item, {DateTime? now}) {
    final today = now ?? DateTime.now();
    if (item.status.toLowerCase().contains('upcoming')) return true;

    final relDt = DateTime.tryParse(item.releaseDate.trim());
    if (relDt != null) {
      if (relDt.isAfter(today)) return true;
      final ageDays = today.difference(relDt).inDays;
      final isMovie = item.status.toUpperCase().contains('MOVIE') ||
          item.id.startsWith('cc_movie_');
      if (isMovie && ageDays < 40) return true;
      if ((item.rating == null || item.rating == 0.0) && ageDays < 60) {
        return true;
      }
      return false;
    }

    final yr = int.tryParse(item.year.trim());
    if (yr != null && yr > today.year) return true;
    return false;
  }

  /// Fetches catalog discovery & metadata from `arc018.stream` SSR HTML.
  Future<List<LiveActionItem>> browseArc018({
    String category = 'popular',
    String mediaTypeFilter = 'all',
    String query = '',
    int page = 1,
  }) async {
    final q = query.trim();
    if (q.isNotEmpty) {
      if (page > 1) return const [];
      Future<List<LiveActionItem>> fetchSearch(String kw) async {
        final url = '$_arc018Base/search?keyword=${Uri.encodeQueryComponent(kw)}';
        try {
          final res = await _client
              .get(Uri.parse(url), headers: {'User-Agent': _ua, 'Referer': '$_arc018Base/'})
              .timeout(const Duration(seconds: 12));
          if (res.statusCode != 200) return const [];
          return parseArc018ListHtml(utf8.decode(res.bodyBytes, allowMalformed: true));
        } catch (_) {
          return const [];
        }
      }

      var hits = await fetchSearch(q);
      if (hits.isEmpty) {
        final candidates = <String>[];
        final colonIdx = q.indexOf(':');
        if (colonIdx > 0 && colonIdx + 1 < q.length) {
          final tail = q.substring(colonIdx + 1).trim();
          if (tail.length >= 4) candidates.add(tail);
        }
        final noPunct = q
            .replaceAll(RegExp(r'[:\-–—]'), ' ')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        if (noPunct.isNotEmpty && noPunct != q) candidates.add(noPunct);
        final words = noPunct.split(' ').where((w) => w.isNotEmpty).toList();
        if (words.length >= 3) {
          candidates.add(words.sublist(words.length - 3).join(' '));
        }
        for (final alt in candidates.toSet()) {
          hits = await fetchSearch(alt);
          if (hits.isNotEmpty) break;
        }
      }
      return hits;
    }

    if (category == 'upcoming') {
      return const [];
    }

    final pageSeg = page > 1 ? 'page/$page/' : '';
    final String url;
    final bool isAnimationFeed;
    if (mediaTypeFilter == 'anime') {
      url = '$_arc018Base/genre/animation/$pageSeg';
      isAnimationFeed = true;
    } else if (category == 'movies' || mediaTypeFilter == 'movies') {
      url = '$_arc018Base/watch-movies-online/$pageSeg';
      isAnimationFeed = false;
    } else if (category == 'top') {
      url = '$_arc018Base/top-imdb/$pageSeg';
      isAnimationFeed = false;
    } else {
      url = '$_arc018Base/watch-series-online/$pageSeg';
      isAnimationFeed = false;
    }

    try {
      final res = await _client
          .get(Uri.parse(url), headers: {'User-Agent': _ua, 'Referer': '$_arc018Base/'})
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) return const [];
      return parseArc018ListHtml(
        utf8.decode(res.bodyBytes, allowMalformed: true),
        forceAnimated: isAnimationFeed,
      );
    } catch (_) {
      return const [];
    }
  }

  static String _decodeHtmlEntities(String input) => input
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#039;', "'")
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .trim();

  /// Parses `arc018.stream` SSR HTML `<a class="block" href=".../watch-(movie|series)/...">` cards.
  static List<LiveActionItem> parseArc018ListHtml(
    String html, {
    bool forceAnimated = false,
  }) {
    final cardRx = RegExp(
      r'''<a[^>]+href=["'](https://arc018\.stream/(watch-(movie|series)/([^/"']+))/?)["'][^>]*>([\s\S]*?)</a>''',
      caseSensitive: false,
    );
    final out = <LiveActionItem>[];
    final seen = <String>{};

    for (final m in cardRx.allMatches(html)) {
      final fullUrl = m.group(1) ?? '';
      final relPath = m.group(2) ?? '';
      final kind = (m.group(3) ?? '').toLowerCase();
      final slug = m.group(4) ?? '';
      final block = m.group(5) ?? '';
      if (relPath.isEmpty || slug.isEmpty || !seen.add(relPath)) continue;

      final h3Match = RegExp(r'<h3[^>]*>([\s\S]*?)</h3>', caseSensitive: false).firstMatch(block);
      final altMatch = RegExp(r'''alt=["']([^"']+)["']''', caseSensitive: false).firstMatch(block);
      var title = _decodeHtmlEntities(
        (h3Match?.group(1) ?? altMatch?.group(1) ?? '')
            .replaceAll(RegExp(r'<[^>]+>'), '')
            .replaceAll(RegExp(r'\s+'), ' '),
      );
      if (title.isEmpty) continue;
      title = title.replaceFirst(RegExp(r'\s+Online\s+with\s+English\s+Subtitels?$', caseSensitive: false), '').trim();

      final imgMatch = RegExp(
        r'''<(?:img|source)[^>]+(?:src|data-src)=["']([^"']+)["']''',
        caseSensitive: false,
      ).firstMatch(block);
      var posterUrl = (imgMatch?.group(1) ?? '').trim();
      if (posterUrl.startsWith('//')) posterUrl = 'https:$posterUrl';

      final yearMatch = RegExp(r'<span>(\d{4})</span>', caseSensitive: false).firstMatch(block) ??
          RegExp(r'-(\d{4})-(?:watch-online|online-subtitrat)').firstMatch(slug);
      final year = yearMatch?.group(1) ?? '';

      final isMovie = kind == 'movie';
      final pillMatches = RegExp(r'<span[^>]*>([^<]+)</span>', caseSensitive: false)
          .allMatches(block)
          .map((pm) => pm.group(1)!.trim())
          .where((s) => s.isNotEmpty && s.toLowerCase() != 'play' && s.toLowerCase() != 'n/a' && s != year)
          .toList();
      final pill = pillMatches.isNotEmpty ? pillMatches.first : '';

      final isAnimated = forceAnimated ||
          pill.toLowerCase().contains('anim') ||
          title.toLowerCase().contains('anime');
      final status = isMovie
          ? 'MOVIE'
          : (isAnimated ? 'ANIME / CARTOON' : (pill.isNotEmpty ? pill : 'TV'));

      out.add(LiveActionItem(
        id: relPath,
        title: title,
        posterUrl: posterUrl,
        source: 'arc018',
        year: year,
        status: status,
        detailSlug: fullUrl.endsWith('/') ? fullUrl : '$fullUrl/',
        isAnimated: isAnimated,
      ));
    }
    return out;
  }

  /// Fetches Live Action / Movie / Cartoon discovery & metadata from `beta.cno.to/screen-api`
  /// (clean replacement for the discontinued `cinecat.eu/m/3` TMDB gateway).
  Future<List<LiveActionItem>> browseBetaCno({
    String category = 'popular',
    String mediaTypeFilter = 'all',
    String query = '',
    int page = 1,
  }) async {
    final q = query.trim();
    final preferLiveAction = mediaTypeFilter == 'live_action';
    if (q.isNotEmpty) {
      final url =
          '$_betaCnoApiBase/search?q=${Uri.encodeQueryComponent(q)}&type=all&page=$page';
      try {
        final res = await _client
            .get(Uri.parse(url), headers: {'User-Agent': _ua, 'Referer': 'https://beta.cno.to/'})
            .timeout(const Duration(seconds: 10));
        if (res.statusCode != 200) return const [];
        final decoded = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
        if (decoded is! Map<String, dynamic>) return const [];
        return parseBetaCnoJson(
          decoded,
          excludeUnreleased: false,
          preferLiveAction: preferLiveAction,
        );
      } catch (_) {
        return const [];
      }
    }

    if (mediaTypeFilter == 'anime') {
      try {
        final tvUrl = '$_betaCnoApiBase/browse?type=tv&genre=16&page=$page';
        final movieUrl = '$_betaCnoApiBase/browse?type=movie&genre=16&page=$page';
        final responses = await Future.wait([
          _client
              .get(Uri.parse(tvUrl), headers: {'User-Agent': _ua, 'Referer': 'https://beta.cno.to/'})
              .timeout(const Duration(seconds: 10)),
          _client
              .get(Uri.parse(movieUrl), headers: {'User-Agent': _ua, 'Referer': 'https://beta.cno.to/'})
              .timeout(const Duration(seconds: 10)),
        ]);
        final tvItems = responses[0].statusCode == 200
            ? parseBetaCnoJson(
                jsonDecode(utf8.decode(responses[0].bodyBytes, allowMalformed: true))
                    as Map<String, dynamic>,
                excludeUnreleased: false,
              )
            : const <LiveActionItem>[];
        final movieItems = responses[1].statusCode == 200
            ? parseBetaCnoJson(
                jsonDecode(utf8.decode(responses[1].bodyBytes, allowMalformed: true))
                    as Map<String, dynamic>,
                excludeUnreleased: false,
              )
            : const <LiveActionItem>[];
        return _mergeAndDedupe(tvItems, movieItems);
      } catch (_) {
        return const [];
      }
    }

    if (category == 'upcoming') {
      try {
        final res = await _client
            .get(
              Uri.parse('$_betaCnoApiBase/browse?type=movie&sort=latest&page=$page'),
              headers: {'User-Agent': _ua, 'Referer': 'https://beta.cno.to/'},
            )
            .timeout(const Duration(seconds: 10));
        if (res.statusCode != 200) return const [];
        final decoded = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
        if (decoded is! Map<String, dynamic>) return const [];
        final all = parseBetaCnoJson(decoded, excludeUnreleased: false);
        return all.where((it) => isUnreleasedOrTheatrical(it)).toList();
      } catch (_) {
        return const [];
      }
    }

    final url = switch (category) {
      'movies' => '$_betaCnoApiBase/browse?type=movie&page=$page',
      'top' => '$_betaCnoApiBase/browse?type=tv&sort=rating&page=$page',
      'latest' => '$_betaCnoApiBase/browse?type=tv&sort=latest&page=$page',
      _ => '$_betaCnoApiBase/browse?type=tv&page=$page',
    };
    try {
      final res = await _client
          .get(Uri.parse(url), headers: {'User-Agent': _ua, 'Referer': 'https://beta.cno.to/'})
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return const [];
      final decoded = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
      if (decoded is! Map<String, dynamic>) return const [];
      return parseBetaCnoJson(decoded, excludeUnreleased: true);
    } catch (_) {
      return const [];
    }
  }

  /// Backwards-compatible alias kept for callers/tests referencing Cinecat discovery.
  Future<List<LiveActionItem>> browseCinecat({
    String category = 'popular',
    String mediaTypeFilter = 'all',
    String query = '',
    int page = 1,
  }) =>
      browseBetaCno(
        category: category,
        mediaTypeFilter: mediaTypeFilter,
        query: query,
        page: page,
      );

  /// Parses both `beta.cno.to/screen-api` responses and legacy TMDB gateway JSON.
  static List<LiveActionItem> parseBetaCnoJson(
    Map<String, dynamic> json, {
    bool excludeUnreleased = true,
    bool preferLiveAction = false,
  }) {
    final rawList = (json['results'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>();
    final out = <LiveActionItem>[];
    final animatedFallback = <LiveActionItem>[];
    final seen = <String>{};
    for (final m in rawList) {
      final mediaType = (m['type'] ?? m['media_type'] ?? '').toString().toLowerCase();
      if (mediaType == 'person') continue;
      final id = (m['id'] ?? '').toString();
      final title = (m['title'] ?? m['name'] ?? '').toString().trim();
      if (id.isEmpty || title.isEmpty || !seen.add('${mediaType}_$id')) continue;
      final posterPath = (m['poster'] ?? m['poster_path'] ?? '').toString().trim();
      final posterUrl = posterPath.isEmpty
          ? ''
          : (posterPath.startsWith('http')
              ? posterPath
              : 'https://image.tmdb.org/t/p/w500$posterPath');
      final date = (m['date'] ?? m['release_date'] ?? m['first_air_date'] ?? '').toString().trim();
      final yearRaw = (m['year'] ?? '').toString().trim();
      final year = yearRaw.isNotEmpty
          ? yearRaw
          : (RegExp(r'^\d{4}').firstMatch(date)?.group(0) ?? '');
      final vote = (m['rating'] as num?)?.toDouble() ?? (m['vote_average'] as num?)?.toDouble();
      final lang = (m['originalLanguage'] ?? m['original_language'] ?? '').toString().toUpperCase();
      final isMovie = mediaType == 'movie' || (mediaType != 'tv' && m.containsKey('title') && !m.containsKey('type'));
      final genreIds = (m['genre_ids'] as List<dynamic>? ?? const [])
          .map((g) => (g as num?)?.toInt() ?? -1)
          .toSet();
      final genreNames = (m['genres'] as List<dynamic>? ?? const [])
          .map((g) => g.toString().toLowerCase())
          .toList();
      final isAnimated = genreIds.contains(16) ||
          mediaType == 'anime' ||
          genreNames.any((g) => g.contains('anim'));

      final candidate = LiveActionItem(
        id: 'cc_${isMovie ? 'movie' : 'tv'}_$id',
        title: title,
        posterUrl: posterUrl,
        source: 'beta_cno',
        country: lang,
        year: year,
        releaseDate: date,
        status: isMovie ? 'MOVIE' : (isAnimated ? 'ANIME / CARTOON' : 'TV'),
        rating: (vote != null && vote > 0) ? double.parse(vote.toStringAsFixed(1)) : null,
        ratingSource: (vote != null && vote > 0) ? 'TMDB' : '',
        description: (m['overview'] ?? '').toString(),
        detailSlug: id,
        isAnimated: isAnimated,
      );
      if (excludeUnreleased && isUnreleasedOrTheatrical(candidate)) {
        continue;
      }
      if (preferLiveAction && isAnimated) {
        animatedFallback.add(candidate);
      } else {
        out.add(candidate);
      }
    }
    if (preferLiveAction && animatedFallback.isNotEmpty) {
      out.addAll(animatedFallback);
    }
    return out;
  }

  static List<LiveActionItem> parseCinecatTmdbJson(
    Map<String, dynamic> json, {
    bool excludeUnreleased = true,
    bool preferLiveAction = false,
  }) =>
      parseBetaCnoJson(
        json,
        excludeUnreleased: excludeUnreleased,
        preferLiveAction: preferLiveAction,
      );

  static List<LiveActionItem> _mergeAndDedupe(
    List<LiveActionItem> a,
    List<LiveActionItem> b,
  ) =>
      mergeAndDedupe(a, b);

  static List<LiveActionItem> mergeAndDedupe(
    List<LiveActionItem> a,
    List<LiveActionItem> b,
  ) {
    final out = <LiveActionItem>[];
    final keyToIdx = <String, int>{};

    String normTitle(String t) =>
        t.toLowerCase().replaceAll(RegExp(r'\(\d{4}\)|[^a-z0-9]'), '');

    String normKey(LiveActionItem it) {
      final base = normTitle(it.title);
      if (base.isEmpty) return '';
      final kind = it.isMovieItem ? 'mov' : 'tv';
      final yr = it.year.trim();
      return '$base|$yr|$kind';
    }

    int? findCompatibleIndex(LiveActionItem candidate) {
      final exact = normKey(candidate);
      if (exact.isEmpty) return null;
      if (keyToIdx.containsKey(exact)) return keyToIdx[exact];

      // When one source lacks a year (e.g. an Arc018 card missing year) and the
      // other has one, still merge on matching title + movie/tv kind, without
      // merging distinct release years (e.g. One Piece 1999 vs 2023).
      final base = normTitle(candidate.title);
      final kind = candidate.isMovieItem ? 'mov' : 'tv';
      final candYr = candidate.year.trim();
      for (int idx = 0; idx < out.length; idx++) {
        final existing = out[idx];
        if (normTitle(existing.title) != base) continue;
        if ((existing.isMovieItem ? 'mov' : 'tv') != kind) continue;
        final exYr = existing.year.trim();
        if (candYr.isEmpty || exYr.isEmpty || candYr == exYr) {
          return idx;
        }
      }
      return null;
    }

    void addOrMerge(LiveActionItem candidate) {
      final existingIdx = findCompatibleIndex(candidate);
      if (existingIdx == null) {
        final k = normKey(candidate);
        if (k.isNotEmpty) keyToIdx[k] = out.length;
        out.add(candidate);
        return;
      }
      final existing = out[existingIdx];
      final mergedAnim = existing.isAnimated || candidate.isAnimated;
      final mergedStatus = existing.isMovieItem
          ? existing.status
          : (mergedAnim && !existing.isAnimeOrCartoon
              ? 'ANIME / CARTOON'
              : existing.status);
      out[existingIdx] = existing.copyWith(
        isAnimated: mergedAnim,
        status: mergedStatus,
        year: existing.year.isNotEmpty ? existing.year : candidate.year,
        posterUrl:
            existing.posterUrl.isNotEmpty ? existing.posterUrl : candidate.posterUrl,
        rating: existing.rating ?? candidate.rating,
        releaseDate:
            existing.releaseDate.isNotEmpty ? existing.releaseDate : candidate.releaseDate,
        description:
            existing.description.isNotEmpty ? existing.description : candidate.description,
      );
    }

    final maxLen = a.length > b.length ? a.length : b.length;
    for (int i = 0; i < maxLen; i++) {
      if (i < a.length) addOrMerge(a[i]);
      if (i < b.length) addOrMerge(b[i]);
    }
    return out;
  }

  static const Set<String> _exactAnimTokens = {
    'anime',
    'animation',
    'animated',
    'cartoon',
    'stop motion',
    'adult animation',
    'cgi animation',
  };

  Future<List<LiveActionItem>> _enrichSearchAnimationFlags(
    List<LiveActionItem> items, {
    List<LiveActionItem> extraHints = const [],
  }) async {
    if (items.isEmpty) return items;

    final animatedHints = [
      ...items.where((it) => it.isAnimeOrCartoon),
      ...extraHints.where((it) => it.isAnimeOrCartoon),
    ];

    LiveActionItem markAnimated(LiveActionItem it) => it.copyWith(
          isAnimated: true,
          status: it.isMovieItem ? it.status : 'ANIME / CARTOON',
        );

    final updated = items.map((it) {
      if (it.isAnimeOrCartoon) return it;
      final itYear = it.year.trim();
      final matched = animatedHints.any((h) {
        if (h.isMovieItem != it.isMovieItem) return false;
        final hYear = h.year.trim();
        // Never let a yearless announcement (e.g. "THE ONE PIECE") or a different
        // year remake (1999 vs 2023) taint a dated live-action entry.
        if (itYear.isNotEmpty && hYear != itYear) return false;
        return titlesStrictlyMatch(it.title, h.title, yearA: itYear, yearB: hYear);
      });
      return matched ? markAnimated(it) : it;
    }).toList();

    final ambiguousIndices = <int>[];
    for (int i = 0; i < updated.length && ambiguousIndices.length < 8; i++) {
      final it = updated[i];
      if (it.isAnimeOrCartoon) continue;
      if (it.source == 'beta_cno' ||
          it.source == 'cinecat' ||
          it.source == 'arc018') {
        ambiguousIndices.add(i);
      }
    }
    if (ambiguousIndices.isEmpty) return updated;

    final flags = await Future.wait(
      ambiguousIndices.map((idx) => _probeIsAnimated(updated[idx])),
    );
    for (int j = 0; j < ambiguousIndices.length; j++) {
      if (flags[j]) {
        updated[ambiguousIndices[j]] = markAnimated(updated[ambiguousIndices[j]]);
      }
    }
    return updated;
  }

  Future<bool> _probeIsAnimated(LiveActionItem item) async {
    try {
      if (item.source == 'beta_cno' || item.source == 'cinecat') {
        final slug = item.detailSlug
            .replaceFirst(RegExp(r'^cc_(?:movie|tv)_'), '')
            .trim();
        if (slug.isEmpty) return false;
        final kind = item.isMovieItem ? 'movie' : 'tv';
        final res = await _client
            .get(
              Uri.parse('$_betaCnoApiBase/$kind/$slug'),
              headers: {'User-Agent': _ua, 'Referer': 'https://beta.cno.to/'},
            )
            .timeout(const Duration(seconds: 5));
        if (res.statusCode != 200) return false;
        final decoded =
            jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
        if (decoded is! Map<String, dynamic>) return false;
        final genres = (decoded['genres'] as List<dynamic>? ?? const [])
            .map((g) => (g is Map ? g['name'] : g)?.toString().toLowerCase().trim() ?? '')
            .toList();
        if (genres.any((g) => g.contains('anim') || g == 'cartoon')) {
          return true;
        }
        final keywords = (decoded['keywords'] as List<dynamic>? ?? const [])
            .map((k) => (k is Map ? k['name'] : k)?.toString().toLowerCase().trim() ?? '')
            .toList();
        return keywords.any(_exactAnimTokens.contains);
      }

      if (item.source == 'arc018') {
        final rawSlug = item.detailSlug.isNotEmpty ? item.detailSlug : item.id;
        final pageUrl = rawSlug.startsWith('http')
            ? (rawSlug.endsWith('/') ? rawSlug : '$rawSlug/')
            : '$_arc018Base/${rawSlug.replaceFirst(RegExp(r'^/+'), '').replaceFirst(RegExp(r'/$'), '')}/';
        final res = await _client
            .get(
              Uri.parse(pageUrl),
              headers: {'User-Agent': _ua, 'Referer': '$_arc018Base/'},
            )
            .timeout(const Duration(seconds: 5));
        if (res.statusCode != 200) return false;
        final html = utf8.decode(res.bodyBytes, allowMalformed: true);
        if (html.contains('/genre/animation')) return true;
        for (final m in RegExp(r'"genre"\s*:\s*\[([^\]]*)\]', caseSensitive: false)
            .allMatches(html)) {
          final lower = (m.group(1) ?? '').toLowerCase();
          if (lower.contains('"animation"') ||
              lower.contains('"anime"') ||
              lower.contains('"cartoon"')) {
            return true;
          }
        }
      }
    } catch (_) {}
    return false;
  }

  Future<List<LiveActionItem>> _browseOtv({
    required String category,
    required String query,
    required int page,
  }) async {
    if (query.isNotEmpty) {
      final path = 'vod/search?page=$page&keyword=${Uri.encodeQueryComponent(query)}';
      final data = await _getOtvJson(path);
      return _parseOtvList(data?['result'], excludeUpcoming: false);
    }

    if (category == 'latest' && page == 1) {
      final home = await _getOtvJson('vod/home');
      final res = home?['result'];
      if (res is Map<String, dynamic>) {
        final slides = (res['randomSlideShow'] as List<dynamic>?) ?? const [];
        final recent = (res['recent'] as List<dynamic>?) ??
            (res['latest'] as List<dynamic>?) ??
            const [];
        final parsed = [
          ..._parseOtvList(recent, excludeUpcoming: true),
          ..._parseOtvList(slides, excludeUpcoming: true),
        ];
        if (parsed.isNotEmpty) return parsed;
      }
    }

    final endpoint = switch (category) {
      'movies' => 'vod/movie?page=$page',
      'top' => page == 1 ? 'vod/top' : 'vod/popular?page=$page',
      _ => 'vod/popular?page=$page',
    };
    final data = await _getOtvJson(endpoint);
    final parsed = _parseOtvList(data?['result'], excludeUpcoming: category != 'upcoming');
    if (category == 'upcoming') {
      return parsed.where((it) => isUnreleasedOrTheatrical(it)).toList();
    }
    return parsed;
  }

  static List<LiveActionItem> _parseOtvList(
    dynamic rawList, {
    bool excludeUpcoming = true,
  }) {
    if (rawList is! List) return const [];
    final out = <LiveActionItem>[];
    for (final item in rawList.whereType<Map<String, dynamic>>()) {
      final id = (item['id'] ?? item['_id'] ?? '').toString().trim();
      final title = (item['title'] ?? item['name'] ?? '').toString().trim();
      if (id.isEmpty || title.isEmpty) continue;
      final statusStr = (item['status'] ?? item['type'] ?? '').toString().trim();
      // Exclude unuploaded `upcoming` placeholders (0 episodes, 404 on episode endpoint) from active feeds
      if (excludeUpcoming && statusStr.toLowerCase() == 'upcoming') {
        continue;
      }
      out.add(LiveActionItem(
        id: id,
        title: title,
        posterUrl: (item['image'] ?? item['poster'] ?? '').toString().trim(),
        source: 'onetouchtv',
        country: (item['country'] ?? '').toString(),
        year: (item['year'] ?? '').toString(),
        status: statusStr,
        description: (item['description'] ?? '').toString(),
        detailSlug: id,
      ));
    }
    return out;
  }

  Future<List<LiveActionItem>> _browseAsiaFlix({
    required String category,
    required String query,
    required int page,
  }) async {
    final url = query.isNotEmpty
        ? '$_afBase/search?q=${Uri.encodeQueryComponent(query)}&page=$page'
        : (category == 'all' || page > 1
            ? '$_afBase/shows?page=$page'
            : '$_afBase/home');
    try {
      final res = await _client
          .get(Uri.parse(url), headers: {'User-Agent': _ua})
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) return const [];
      return parseAsiaFlixListHtml(res.body, category: category, query: query);
    } catch (_) {
      return const [];
    }
  }

  static List<LiveActionItem> parseAsiaFlixListHtml(
    String html, {
    String category = 'popular',
    String query = '',
  }) {
    final m = RegExp(r'<script id="ng-state"[^>]*>([\s\S]*?)</script>').firstMatch(html);
    if (m == null) return const [];
    dynamic decoded;
    try {
      decoded = jsonDecode(m.group(1)!);
    } catch (_) {
      return const [];
    }
    if (decoded is! Map<String, dynamic>) return const [];

    final items = <LiveActionItem>[];
    final seen = <String>{};

    void addRaw(Map<String, dynamic> d) {
      final slug = (d['slug'] ?? d['_id'] ?? '').toString().trim();
      final title = (d['name'] ?? d['title'] ?? '').toString().trim();
      if (slug.isEmpty || title.isEmpty || !seen.add(slug)) return;
      final img = (d['image'] ?? d['img'] ?? d['coverImage'] ?? '').toString().trim();
      final ratingRaw = double.tryParse((d['rating'] ?? d['score'] ?? '').toString());
      final rating = (ratingRaw != null && ratingRaw > 0)
          ? double.parse((ratingRaw > 10 ? ratingRaw / 10 : ratingRaw).toStringAsFixed(1))
          : null;
      items.add(LiveActionItem(
        id: slug,
        title: title,
        posterUrl: img,
        source: 'asiaflix',
        year: (d['releaseYear'] ?? '').toString(),
        status: (d['status'] ?? d['type'] ?? '').toString(),
        rating: rating,
        detailSlug: slug,
      ));
    }

    for (final v in decoded.values) {
      if (v is! Map<String, dynamic>) continue;
      final urlTag = (v['u'] ?? '').toString();
      if (urlTag.contains('category/all')) continue;
      final b = v['b'];
      if (b is Map<String, dynamic> && b['body'] is List) {
        for (final entry in (b['body'] as List).whereType<Map<String, dynamic>>()) {
          addRaw(entry);
        }
      } else if (b is List) {
        // `/home` sections list: Home Carousel, Latest Updates, Top 10 Trending Shows
        final sections = b.whereType<Map<String, dynamic>>().toList();
        sections.sort((a, bSec) {
          final tA = (a['type'] ?? '').toString();
          final tB = (bSec['type'] ?? '').toString();
          final prefer = category == 'latest' ? 'recents' : 'trending';
          if (tA == prefer && tB != prefer) return -1;
          if (tB == prefer && tA != prefer) return 1;
          return 0;
        });
        for (final sec in sections) {
          final data = sec['data'];
          if (data is List) {
            for (final entry in data.whereType<Map<String, dynamic>>()) {
              addRaw(entry);
            }
          }
        }
      }
    }
    return items;
  }

  Future<LiveActionDetail> getDetail(LiveActionItem item) async {
    if (item.source == 'archive_org') {
      final ident = item.detailSlug.isNotEmpty
          ? item.detailSlug
          : item.id.replaceFirst(RegExp(r'^ia_'), '');
      final det = await _archiveOrg.getVideoDetail(
        ident,
        baseItem: ArchiveVideoItem(
          identifier: ident,
          title: item.title,
          description: item.description,
          coverUrl: item.posterUrl,
          date: item.releaseDate,
          year: item.year,
        ),
      );
      if (det != null) {
        return det.toLiveActionDetail();
      }
      return LiveActionDetail(
        item: item,
        description: item.description,
        episodes: const [],
      );
    }

    if (item.source == 'arc018') {
      final rawSlug = item.detailSlug.isNotEmpty ? item.detailSlug : item.id;
      final pageUrl = rawSlug.startsWith('http')
          ? (rawSlug.endsWith('/') ? rawSlug : '$rawSlug/')
          : '$_arc018Base/${rawSlug.replaceFirst(RegExp(r'^/+'), '').replaceFirst(RegExp(r'/$'), '')}/';
      try {
        final pair = await Future.wait([
          _client
              .get(Uri.parse(pageUrl), headers: {'User-Agent': _ua, 'Referer': '$_arc018Base/'})
              .timeout(const Duration(seconds: 12))
              .catchError((_) => http.Response('', 500)),
          _fetchTmdbCastAndSeasons(item)
              .catchError((_) => (
                characters: const <AnimeCharacter>[],
                relations: const <AnimeRelation>[],
                genres: const <String>[],
                rating: null as double?,
                ratingSource: '',
              )),
        ]);
        final res = pair[0] as http.Response;
        final tmdbExtra = pair[1] as ({
          List<AnimeCharacter> characters,
          List<AnimeRelation> relations,
          List<String> genres,
          double? rating,
          String ratingSource,
        });
        if (res.statusCode == 200) {
          final parsed = parseArc018DetailHtml(
            item,
            utf8.decode(res.bodyBytes, allowMalformed: true),
            pageUrl,
          );
          final mergedGenres = parsed.genres.isNotEmpty ? parsed.genres : tmdbExtra.genres;
          final enrichedItem = (tmdbExtra.rating != null && tmdbExtra.rating! > 0)
              ? parsed.item.copyWith(
                  rating: tmdbExtra.rating,
                  ratingSource: tmdbExtra.ratingSource,
                )
              : parsed.item;
          return parsed.copyWith(
            item: enrichedItem,
            genres: mergedGenres,
            characters: tmdbExtra.characters,
            relations: tmdbExtra.relations,
          );
        }
      } catch (_) {}
    }

    if (item.source == 'onetouchtv') {
      final data = await _getOtvJson('web/vod/${item.id}/detail');
      final res = data?['result'];
      if (res is Map<String, dynamic>) {
        final desc = (res['description'] ?? item.description).toString();
        final genres = (res['genres'] as List<dynamic>? ?? const [])
            .map((g) => g.toString())
            .toList();
        final rawEps = (res['episodes'] as List<dynamic>? ??
                res['episode'] as List<dynamic>? ??
                const [])
            .whereType<Map<String, dynamic>>()
            .toList();
        final totalCount = (res['totalEpisode'] as int?) ??
            (rawEps.isNotEmpty ? rawEps.length : 1);
        final eps = <LiveActionEpisode>[];
        if (rawEps.isNotEmpty) {
          for (int i = 0; i < rawEps.length; i++) {
            final epMap = rawEps[i];
            final numVal = (epMap['episode'] ?? epMap['number'] ?? (i + 1));
            final epNum = int.tryParse(numVal.toString()) ?? (i + 1);
            eps.add(LiveActionEpisode(
              id: (epMap['id'] ?? epNum).toString(),
              number: epNum,
              title: (epMap['title'] ?? 'Episode $epNum').toString(),
              isSub: epMap['isSub'] != false,
            ));
          }
          eps.sort((a, b) => a.number.compareTo(b.number));
          return LiveActionDetail(
            item: item,
            description: desc,
            genres: genres,
            episodes: eps,
          );
        }

        // OneTouchTV entry has empty `episodes` (e.g. Black Night Parade) — fall back to AsiaFlix if available
        final afMatch = await _findAsiaFlixMatch(item.title);
        if (afMatch != null) {
          final afDetail = await getDetail(afMatch);
          if (afDetail.episodes.isNotEmpty) {
            return LiveActionDetail(
              item: item,
              description: afDetail.description.isNotEmpty ? afDetail.description : desc,
              genres: afDetail.genres.isNotEmpty ? afDetail.genres : genres,
              episodes: afDetail.episodes,
            );
          }
        }

        for (int i = 1; i <= totalCount.clamp(1, 200); i++) {
          eps.add(LiveActionEpisode(
            id: '$i',
            number: i,
            title: 'Episode $i',
          ));
        }
        return LiveActionDetail(
          item: item,
          description: desc,
          genres: genres,
          episodes: eps,
        );
      }
    }

    if (item.source == 'asiaflix') {
      final slug = item.detailSlug.isNotEmpty ? item.detailSlug : item.id;
      final res = await _client
          .get(Uri.parse('$_afBase/drama/$slug/episode-1'), headers: {'User-Agent': _ua})
          .timeout(const Duration(seconds: 12));
      if (res.statusCode == 200) {
        return parseAsiaFlixDetailHtml(item, res.body);
      }
    }

    // For Beta Cno / legacy Cinecat items (especially resumed from Continue Watching / History),
    // hydrate TMDB metadata, year, and season list from beta.cno.to/screen-api first.
    var effectiveItem = item;
    LiveActionDetail? cinecatTmdbDetail;
    if (item.source == 'beta_cno' || item.source == 'cinecat') {
      final cleanTmdbId = item.detailSlug
          .replaceFirst(RegExp(r'^cc_(?:movie|tv)_'), '')
          .trim();
      final isMovie = item.id.startsWith('cc_movie_') ||
          item.status.toUpperCase().contains('MOVIE');
      if (cleanTmdbId.isNotEmpty) {
        try {
          final endpoint = isMovie
              ? '$_betaCnoApiBase/movie/$cleanTmdbId'
              : '$_betaCnoApiBase/tv/$cleanTmdbId';
          final tmdbRes = await _client
              .get(
                Uri.parse(endpoint),
                headers: {'User-Agent': _ua, 'Referer': 'https://beta.cno.to/'},
              )
              .timeout(const Duration(seconds: 7));
          if (tmdbRes.statusCode == 200) {
            final tmdbJson = jsonDecode(utf8.decode(tmdbRes.bodyBytes, allowMalformed: true));
            if (tmdbJson is Map<String, dynamic>) {
              final rawDate = (tmdbJson['date'] ?? tmdbJson['release_date'] ?? tmdbJson['first_air_date'] ?? '')
                  .toString()
                  .trim();
              final yearRaw = (tmdbJson['year'] ?? '').toString().trim();
              final parsedYear = yearRaw.isNotEmpty
                  ? yearRaw
                  : (RegExp(r'^\d{4}').firstMatch(rawDate)?.group(0) ?? item.year);
              final genreNames = (tmdbJson['genres'] as List<dynamic>? ?? const [])
                  .map((g) => g is Map ? (g['name'] ?? '').toString() : g.toString())
                  .where((g) => g.isNotEmpty)
                  .toList();
              final isAnim = item.isAnimated ||
                  genreNames.any((g) => g.toLowerCase().contains('anim'));
              final tmdbImdbId = (tmdbJson['imdbId'] ?? tmdbJson['imdb_id'] ?? '').toString().trim();
              final tmdbVote = (tmdbJson['rating'] as num?)?.toDouble();
              final imdbScore = tmdbImdbId.startsWith('tt')
                  ? await _fetchCinemetaImdbRating(tmdbImdbId, isMovie: isMovie)
                  : null;
              final primaryScore = imdbScore ??
                  ((tmdbVote != null && tmdbVote > 0)
                      ? double.parse(tmdbVote.toStringAsFixed(1))
                      : item.rating);
              final primarySource = imdbScore != null
                  ? 'IMDb'
                  : ((tmdbVote != null && tmdbVote > 0)
                      ? 'TMDB'
                      : item.ratingSource);
              effectiveItem = LiveActionItem(
                id: item.id,
                title: item.title,
                posterUrl: item.posterUrl,
                source: item.source,
                country: item.country,
                year: parsedYear,
                releaseDate: rawDate.isNotEmpty ? rawDate : item.releaseDate,
                status: isMovie ? 'MOVIE' : (isAnim ? 'ANIME / CARTOON' : 'TV'),
                rating: primaryScore,
                ratingSource: primarySource,
                description: (tmdbJson['overview'] ?? item.description).toString(),
                detailSlug: cleanTmdbId,
                isAnimated: isAnim,
              );
              final parsedCastAndSeasons = extractTmdbCastAndSeasons(
                tmdbJson,
                posterFallback: effectiveItem.posterUrl,
                isMovie: isMovie,
              );
              if (isMovie) {
                cinecatTmdbDetail = LiveActionDetail(
                  item: effectiveItem,
                  description: effectiveItem.description,
                  genres: genreNames,
                  episodes: const [
                    LiveActionEpisode(id: 'movie_1', number: 1, title: 'Full Movie'),
                  ],
                  characters: parsedCastAndSeasons.characters,
                  relations: parsedCastAndSeasons.relations,
                );
              } else {
                final eps = <LiveActionEpisode>[];
                final rawSeasons = tmdbJson['seasonList'] ??
                    (tmdbJson['seasons'] is List ? tmdbJson['seasons'] : null);
                final seasonSpecs = <({int number, int count})>[];
                if (rawSeasons is List) {
                  for (final s in rawSeasons.whereType<Map<String, dynamic>>()) {
                    final rawNum = s['number'] ?? s['season'] ?? s['season_number'];
                    final sNum = rawNum is num ? rawNum.toInt() : -1;
                    if (sNum <= 0) continue;
                    final rawCnt = s['episodes'] ?? s['episodeCount'] ?? s['episode_count'] ?? 0;
                    final cnt = (rawCnt is num ? rawCnt.toInt() : 0).clamp(0, 200);
                    if (cnt > 0) {
                      seasonSpecs.add((number: sNum, count: cnt));
                    }
                  }
                  seasonSpecs.sort((a, b) => a.number.compareTo(b.number));
                }
                if (seasonSpecs.isEmpty) {
                  final epCount = ((tmdbJson['episodeCount'] ??
                          tmdbJson['last_episode_to_air']?['episode_number'] ??
                          tmdbJson['number_of_episodes'] ??
                          1) as num)
                      .toInt()
                      .clamp(1, 200);
                  for (int i = 0; i < epCount; i++) {
                    eps.add(LiveActionEpisode(
                      id: 's1_e${i + 1}',
                      number: i + 1,
                      title: 'Episode ${i + 1}',
                    ));
                  }
                } else {
                  final multiSeason = seasonSpecs.length > 1;
                  int globalNum = 1;
                  for (final sp in seasonSpecs) {
                    for (int e = 1; e <= sp.count; e++) {
                      final label = multiSeason
                          ? 'S${sp.number.toString().padLeft(2, '0')}E${e.toString().padLeft(2, '0')} · Episode $e'
                          : 'Episode $e';
                      eps.add(LiveActionEpisode(
                        id: 's${sp.number}_e$e',
                        number: globalNum++,
                        title: label,
                      ));
                    }
                  }
                }
                cinecatTmdbDetail = LiveActionDetail(
                  item: effectiveItem,
                  description: effectiveItem.description,
                  genres: genreNames,
                  episodes: eps,
                  characters: parsedCastAndSeasons.characters,
                  relations: parsedCastAndSeasons.relations,
                );
              }
            }
          }
        } catch (_) {}
      }
    }

    // Beta Cno / AniSearch resolution: prefer Arc018 first (most reliable catalog),
    // otherwise keep Beta Cno's clean TMDB multi-season episode list for VidSrc, and
    // only fall back to OneTouchTV / AsiaFlix if both Arc018 and TMDB are empty.
    final cleanTitle = effectiveItem.title.replaceAll(RegExp(r'\(\d{4}\)'), '').trim();
    final arcHits = await browseArc018(query: cleanTitle, page: 1)
        .catchError((_) => const <LiveActionItem>[]);
    final arcMatches = arcHits
        .where((m) => titlesStrictlyMatch(
              effectiveItem.title,
              m.title,
              yearA: effectiveItem.year,
              yearB: m.year,
            ))
        .toList();
    if (arcMatches.isNotEmpty) {
      final resolvedDet = await getDetail(arcMatches.first);
      if (resolvedDet.episodes.isNotEmpty) {
        return LiveActionDetail(
          item: effectiveItem,
          description: effectiveItem.description.isNotEmpty
              ? effectiveItem.description
              : resolvedDet.description,
          genres: resolvedDet.genres.isNotEmpty
              ? resolvedDet.genres
              : (cinecatTmdbDetail?.genres ?? const []),
          episodes: resolvedDet.episodes,
          characters: (cinecatTmdbDetail?.characters.isNotEmpty ?? false)
              ? cinecatTmdbDetail!.characters
              : resolvedDet.characters,
          relations: (cinecatTmdbDetail?.relations.isNotEmpty ?? false)
              ? cinecatTmdbDetail!.relations
              : resolvedDet.relations,
        );
      }
    }

    if (cinecatTmdbDetail != null) {
      return cinecatTmdbDetail;
    }

    final legacyMatches = await Future.wait([
      _browseOtv(category: 'popular', query: cleanTitle, page: 1)
          .catchError((_) => const <LiveActionItem>[]),
      _browseAsiaFlix(category: 'popular', query: cleanTitle, page: 1)
          .catchError((_) => const <LiveActionItem>[]),
    ]);
    final combinedLegacy = [...legacyMatches[0], ...legacyMatches[1]]
        .where((m) => titlesStrictlyMatch(
              effectiveItem.title,
              m.title,
              yearA: effectiveItem.year,
              yearB: m.year,
            ))
        .toList();
    if (combinedLegacy.isNotEmpty) {
      final resolvedDet = await getDetail(combinedLegacy.first);
      if (resolvedDet.episodes.isNotEmpty) {
        return LiveActionDetail(
          item: effectiveItem,
          description: effectiveItem.description.isNotEmpty
              ? effectiveItem.description
              : resolvedDet.description,
          genres: resolvedDet.genres,
          episodes: resolvedDet.episodes,
        );
      }
    }

    if ((effectiveItem.source == 'beta_cno' || effectiveItem.source == 'cinecat') &&
        (effectiveItem.id.startsWith('cc_movie_') ||
            effectiveItem.status.toUpperCase().contains('MOVIE'))) {
      return LiveActionDetail(
        item: effectiveItem,
        description: effectiveItem.description,
        episodes: const [
          LiveActionEpisode(id: 'movie_1', number: 1, title: 'Full Movie'),
        ],
      );
    }

    return LiveActionDetail(item: effectiveItem, description: effectiveItem.description);
  }

  /// Parses an `arc018.stream` series or movie detail page (`application/ld+json` + episode links).
  static LiveActionDetail parseArc018DetailHtml(
    LiveActionItem item,
    String html,
    String pageUrl,
  ) {
    var desc = item.description;
    var rating = item.rating;
    final genres = <String>[];
    String posterUrl = item.posterUrl;

    for (final m in RegExp(
      r'''<script[^>]+type=["']application/ld\+json["'][^>]*>([\s\S]*?)</script>''',
      caseSensitive: false,
    ).allMatches(html)) {
      try {
        final decoded = jsonDecode(m.group(1)!.trim());
        if (decoded is! Map<String, dynamic>) continue;
        final d = (decoded['description'] ?? '').toString().trim();
        if (d.isNotEmpty && desc.isEmpty) desc = _decodeHtmlEntities(d);
        final img = (decoded['image'] ?? '').toString().trim();
        if (img.startsWith('http') && posterUrl.isEmpty) posterUrl = img;
        final agg = decoded['aggregateRating'];
        if (agg is Map && rating == null) {
          final rVal = double.tryParse((agg['ratingValue'] ?? '').toString());
          if (rVal != null && rVal > 0) {
            rating = double.parse(rVal.toStringAsFixed(1));
          }
        }
        final g = decoded['genre'];
        if (g is List) {
          for (final x in g) {
            final gs = x.toString().trim();
            if (gs.isNotEmpty && !genres.contains(gs)) genres.add(gs);
          }
        } else if (g is String && g.trim().isNotEmpty && !genres.contains(g.trim())) {
          genres.add(g.trim());
        }
      } catch (_) {}
    }

    if (desc.isEmpty) {
      final pMatch = RegExp(
        r'<meta[^>]+name=["\x27]description["\x27][^>]+content=["\x27]([^"\x27]+)["\x27]',
        caseSensitive: false,
      ).firstMatch(html);
      if (pMatch != null) desc = _decodeHtmlEntities(pMatch.group(1)!);
    }

    final isMovie = pageUrl.contains('/watch-movie/') || item.id.startsWith('watch-movie/');
    final isAnim = item.isAnimated ||
        genres.any((g) => g.toLowerCase().contains('anim'));
    final updatedItem = LiveActionItem(
      id: item.id,
      title: item.title,
      posterUrl: posterUrl,
      source: item.source,
      country: item.country,
      year: item.year,
      releaseDate: item.releaseDate,
      status: isMovie ? 'MOVIE' : (isAnim ? 'ANIME / CARTOON' : item.status),
      rating: rating,
      description: desc,
      detailSlug: pageUrl,
      isAnimated: isAnim,
    );

    if (isMovie) {
      return LiveActionDetail(
        item: updatedItem,
        description: desc,
        genres: genres,
        episodes: [
          LiveActionEpisode(
            id: 'movie_1',
            number: 1,
            title: 'Full Movie',
            embedMirrors: [(name: 'arc018_page', url: pageUrl)],
          ),
        ],
      );
    }

    final epRx = RegExp(
      r'''href=["'](https://arc018\.stream/episode/[^/"']+/s0*(\d+)-e0*(\d+)/?)["']''',
      caseSensitive: false,
    );
    final rawEps = <({int season, int ep, String url})>[];
    final seenUrls = <String>{};
    for (final m in epRx.allMatches(html)) {
      final epUrl = m.group(1)!;
      final sNum = int.tryParse(m.group(2) ?? '1') ?? 1;
      final eNum = int.tryParse(m.group(3) ?? '1') ?? 1;
      if (seenUrls.add('$sNum:$eNum')) {
        rawEps.add((season: sNum, ep: eNum, url: epUrl));
      }
    }
    rawEps.sort((a, b) {
      final sc = a.season.compareTo(b.season);
      return sc != 0 ? sc : a.ep.compareTo(b.ep);
    });

    final hasMultiSeason = rawEps.any((e) => e.season > 1);
    final eps = <LiveActionEpisode>[];
    for (int i = 0; i < rawEps.length; i++) {
      final r = rawEps[i];
      final label = hasMultiSeason
          ? 'S${r.season.toString().padLeft(2, '0')}E${r.ep.toString().padLeft(2, '0')} · Episode ${r.ep}'
          : 'Episode ${r.ep}';
      eps.add(LiveActionEpisode(
        id: 's${r.season}_e${r.ep}',
        number: i + 1,
        title: label,
        embedMirrors: [(name: 'arc018_page', url: r.url)],
      ));
    }

    return LiveActionDetail(
      item: updatedItem,
      description: desc,
      genres: genres,
      episodes: eps,
    );
  }

  static LiveActionDetail parseAsiaFlixDetailHtml(LiveActionItem item, String html) {
    final m = RegExp(r'<script id="ng-state"[^>]*>([\s\S]*?)</script>').firstMatch(html);
    if (m == null) return LiveActionDetail(item: item);
    try {
      final decoded = jsonDecode(m.group(1)!) as Map<String, dynamic>;
      for (final v in decoded.values) {
        if (v is! Map<String, dynamic>) continue;
        final u = (v['u'] ?? '').toString();
        if (!u.contains('drama/detail')) continue;
        final b = v['b'] as Map<String, dynamic>?;
        if (b == null) continue;
        final desc = (b['description'] ?? item.description).toString();
        final genres = (b['genres'] as List<dynamic>? ?? const [])
            .map((g) => g.toString())
            .toList();
        final rawEps = (b['episodes'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()
            .toList();
        final eps = <LiveActionEpisode>[];
        for (int i = 0; i < rawEps.length; i++) {
          final e = rawEps[i];
          final epNum = (e['number'] as num?)?.toInt() ?? (i + 1);
          final mirrors = <({String name, String url})>[];
          for (final s in (e['streamUrls'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>()) {
            final srcName = (s['source'] ?? 'Mirror').toString();
            final url = (s['url'] ?? '').toString().trim();
            if (url.startsWith('http')) {
              mirrors.add((name: srcName, url: url));
            }
          }
          eps.add(LiveActionEpisode(
            id: '$epNum',
            number: epNum,
            title: (e['title'] as String?)?.trim().isNotEmpty == true
                ? (e['title'] as String).trim()
                : 'Episode $epNum',
            isSub: (e['type'] ?? 'SUB').toString().toUpperCase() != 'DUB',
            embedMirrors: mirrors,
          ));
        }
        eps.sort((a, b) => a.number.compareTo(b.number));
        return LiveActionDetail(
          item: item,
          description: desc,
          genres: genres,
          episodes: eps,
        );
      }
    } catch (_) {}
    return LiveActionDetail(item: item);
  }

  Future<LiveActionItem?> _findAsiaFlixMatch(String title, {String? year}) async {
    final clean = title.replaceAll(RegExp(r'\(\d{4}\)'), '').trim();
    if (clean.isEmpty) return null;
    final hits = await _browseAsiaFlix(category: 'popular', query: clean, page: 1);
    for (final h in hits) {
      if (titlesStrictlyMatch(title, h.title, yearA: year, yearB: h.year)) {
        return h;
      }
    }
    return null;
  }

  /// Fetches authoritative IMDb rating from Stremio Cinemeta (`v3-cinemeta.strem.io`)
  /// using the show or movie's IMDb ID (`tt...`).
  Future<double?> _fetchCinemetaImdbRating(
    String imdbId, {
    required bool isMovie,
  }) async {
    final cleanId = imdbId.trim();
    if (!cleanId.startsWith('tt')) return null;
    try {
      final kind = isMovie ? 'movie' : 'series';
      final res = await _client
          .get(
            Uri.parse('https://v3-cinemeta.strem.io/meta/$kind/$cleanId.json'),
            headers: {'User-Agent': _ua},
          )
          .timeout(const Duration(seconds: 5));
      if (res.statusCode != 200) return null;
      final decoded = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
      final meta = decoded is Map<String, dynamic> ? decoded['meta'] : null;
      if (meta is Map<String, dynamic>) {
        final r = double.tryParse((meta['imdbRating'] ?? '').toString().trim());
        if (r != null && r > 0) {
          return double.parse(r.toStringAsFixed(1));
        }
      }
    } catch (_) {}
    return null;
  }

  /// Resolves the primary Live Action rating (`IMDb` first via Cinemeta, then
  /// `TMDB` via Beta Cno, then `TVMaze` for series, then AniSearch fallback).
  Future<({double rating, String source})?> fetchExternalRatingRecord(
    String title, {
    String year = '',
    bool isMovie = false,
  }) async {
    final clean = title.replaceAll(RegExp(r'\(\d{4}\)'), '').trim();
    if (clean.isEmpty) return null;

    // 1. Primary: Beta Cno (TMDB ID -> IMDb ID) -> Cinemeta IMDb Rating -> TMDB Rating
    try {
      final ccHits = await browseBetaCno(query: clean, page: 1)
          .timeout(const Duration(seconds: 5));
      final matched = ccHits.where((h) => titlesStrictlyMatch(
            title,
            h.title,
            yearA: year,
            yearB: h.year,
          )).firstOrNull ??
          ccHits.firstOrNull;
      if (matched != null) {
        final matchedIsMovie = isMovie || matched.isMovieItem;
        final tmdbId = matched.detailSlug
            .replaceFirst(RegExp(r'^cc_(?:movie|tv)_'), '')
            .trim();
        double? tmdbFallback = matched.rating;
        if (tmdbId.isNotEmpty) {
          final detRes = await _client
              .get(
                Uri.parse('$_betaCnoApiBase/${matchedIsMovie ? 'movie' : 'tv'}/$tmdbId'),
                headers: const {'User-Agent': _ua, 'Referer': 'https://beta.cno.to/'},
              )
              .timeout(const Duration(seconds: 5));
          if (detRes.statusCode == 200) {
            final detJson = jsonDecode(utf8.decode(detRes.bodyBytes, allowMalformed: true));
            if (detJson is Map<String, dynamic>) {
              final r = (detJson['rating'] as num?)?.toDouble();
              if (r != null && r > 0) {
                tmdbFallback = double.parse(r.toStringAsFixed(1));
              }
              final imdbId = (detJson['imdbId'] ?? detJson['imdb_id'] ?? '').toString().trim();
              if (imdbId.startsWith('tt')) {
                final imdbScore = await _fetchCinemetaImdbRating(
                  imdbId,
                  isMovie: matchedIsMovie,
                );
                if (imdbScore != null && imdbScore > 0) {
                  return (rating: imdbScore, source: 'IMDb');
                }
              }
            }
          }
        }
        if (tmdbFallback != null && tmdbFallback > 0) {
          return (rating: tmdbFallback, source: 'TMDB');
        }
      }
    } catch (_) {}

    // 2. Fallback for TV series: TVMaze
    if (!isMovie) {
      try {
        final res = await _client
            .get(
              Uri.parse('https://api.tvmaze.com/singlesearch/shows?q=${Uri.encodeQueryComponent(clean)}'),
              headers: {'User-Agent': _ua},
            )
            .timeout(const Duration(seconds: 5));
        if (res.statusCode == 200) {
          final decoded = jsonDecode(res.body);
          if (decoded is Map<String, dynamic>) {
            final avg = (decoded['rating'] as Map<String, dynamic>?)?['average'];
            if (avg is num && avg > 0) {
              return (
                rating: double.parse(avg.toDouble().toStringAsFixed(1)),
                source: 'TVMaze',
              );
            }
          }
        }
      } catch (_) {}
    }

    // 3. Final fallback: AniSearch
    try {
      final asHits = await _aniSearch.browseLiveAction(page: 1, query: clean);
      for (final h in asHits) {
        if (h.rating != null && h.rating! > 0) {
          return (rating: h.rating!, source: 'AniSearch');
        }
      }
    } catch (_) {}
    return null;
  }

  /// Convenience wrapper returning only the numeric primary rating.
  Future<double?> fetchExternalRating(String title) async {
    final rec = await fetchExternalRatingRecord(title);
    return rec?.rating;
  }

  /// Unpacks Dean Edwards `eval(function(p,a,c,k,e,d)...)` packed JavaScript payloads.
  static String? unpackPackedJs(String html) {
    final m = RegExp(
      r'''eval\(function\(p,a,c,k,e,d\)\{[\s\S]*?\}\(\s*(['"])([\s\S]*?)\1\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*(['"])([\s\S]*?)\5\.split\(['"]\|['"]\)''',
    ).firstMatch(html);
    if (m == null) return null;

    var payload = m.group(2)!;
    final radix = int.tryParse(m.group(3)!) ?? 36;
    final symTab = m.group(6)!.split('|');

    int decodeBase(String token) {
      if (radix <= 36) {
        return int.tryParse(token, radix: radix) ?? -1;
      }
      int val = 0;
      for (final ch in token.codeUnits) {
        int digit;
        if (ch >= 48 && ch <= 57) {
          digit = ch - 48;
        } else if (ch >= 97 && ch <= 122) {
          digit = ch - 87;
        } else if (ch >= 65 && ch <= 90) {
          digit = ch - 29;
        } else {
          return -1;
        }
        val = val * radix + digit;
      }
      return val;
    }

    payload = payload.replaceAllMapped(RegExp(r'\b([0-9a-zA-Z]+)\b'), (match) {
      final tok = match.group(1)!;
      final idx = decodeBase(tok);
      if (idx >= 0 && idx < symTab.length && symTab[idx].isNotEmpty) {
        return symTab[idx];
      }
      return tok;
    });
    return payload;
  }

  static StreamSource? _otvSourceToStream(
    Map<String, dynamic> s,
    LiveActionEpisode episode,
    List<SubtitleTrack> tracks,
  ) {
    final u = (s['url'] ?? '').toString().trim();
    if (!u.startsWith('http')) return null;
    final rawName = (s['name'] ?? 'HLS').toString().trim();
    final isPeertube = rawName.toLowerCase().contains('peertube');
    final displayName = isPeertube
        ? 'OneTouchTV (PeerTube Trailer)'
        : 'OneTouchTV ($rawName)';
    final q = (s['quality'] ?? 'auto').toString();
    return StreamSource(
      serverName: displayName,
      category: episode.isSub ? 'sub' : 'dub',
      masterUrl: u,
      qualities: {q: u},
      subtitles: tracks,
      headers: const {'User-Agent': _ua, 'Referer': 'https://onetouchtv.xyz/'},
    );
  }

  /// Resolves direct playable HLS/MP4 URLs + subtitle tracks for a Live Action episode.
  Future<({List<StreamSource> sources, List<SubtitleTrack> tracks})>
      resolveEpisodeStream(
    LiveActionItem item,
    LiveActionEpisode episode,
  ) async {
    final sources = <StreamSource>[];
    final tracks = <SubtitleTrack>[];

    if (item.source == 'archive_org') {
      var directMirrors =
          List<({String name, String url})>.from(episode.embedMirrors);
      if (directMirrors.isEmpty) {
        final det = await getDetail(item);
        final match =
            det.episodes.where((e) => e.number == episode.number).firstOrNull ??
                det.episodes.firstOrNull;
        if (match != null) {
          directMirrors = match.embedMirrors;
        }
      }
      for (final m in directMirrors) {
        if (m.url.isEmpty) continue;
        sources.add(StreamSource(
          serverName: m.name.isNotEmpty ? m.name : 'Internet Archive MP4',
          category: episode.isSub ? 'sub' : 'dub',
          masterUrl: m.url,
          qualities: {'Archive MP4': m.url},
          subtitles: tracks,
          headers: const {'User-Agent': _ua},
        ));
      }
      return (sources: sources, tracks: tracks);
    }

    if (item.source == 'onetouchtv') {
      final data = await _getOtvJson('web/vod/${item.id}/episode/${episode.number}');
      final res = data?['result'];
      if (res is Map<String, dynamic>) {
        tracks.addAll(parseOtvTracks(res['track'] ?? res['tracks']));
        for (final s in (res['sources'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()) {
          final st = _otvSourceToStream(s, episode, tracks);
          if (st != null) sources.add(st);
        }
      }
    }

    var mirrors = List<({String name, String url})>.from(episode.embedMirrors);

    // If resumed directly without hydrated mirrors on an Arc018 item, attach the movie page or resolve detail
    if (item.source == 'arc018' && mirrors.every((m) => m.name != 'arc018_page')) {
      final rawSlug = item.detailSlug.isNotEmpty ? item.detailSlug : item.id;
      final basePage = rawSlug.startsWith('http')
          ? (rawSlug.endsWith('/') ? rawSlug : '$rawSlug/')
          : '$_arc018Base/${rawSlug.replaceFirst(RegExp(r'^/+'), '').replaceFirst(RegExp(r'/$'), '')}/';
      if (basePage.contains('/watch-movie/')) {
        mirrors.add((name: 'arc018_page', url: basePage));
      } else {
        try {
          final det = await getDetail(item);
          final matchingEp = det.episodes.where((e) => e.number == episode.number).firstOrNull ??
              det.episodes.firstOrNull;
          if (matchingEp != null) {
            mirrors.addAll(matchingEp.embedMirrors);
          }
        } catch (_) {}
      }
    }

    Future<void> resolveSingleMirror(String mirrorUrl, {String? mirrorName}) async {
      final lower = mirrorUrl.toLowerCase();
      if (mirrorName == 'arc018_page') {
        final res = await _resolveArc018Page(
          mirrorUrl,
          category: episode.isSub ? 'sub' : 'dub',
          sharedTracks: tracks,
        );
        tracks.addAll(res.tracks);
        sources.addAll(res.sources);
        return;
      }
      if (lower.contains('vidbasic.')) {
        final subMirrors = await _extractVidBasicMirrors(mirrorUrl);
        await Future.wait(subMirrors.map((u) => resolveSingleMirror(u)));
        return;
      }
      if (lower.contains('vidmoly') || lower.contains('kaembed')) {
        final isKaembed = lower.contains('kaembed');
        final resolved = await _resolveVidmolyM3u8(
          mirrorUrl,
          referer: isKaembed ? '$_arc018Base/' : '$_afBase/',
        );
        if (resolved != null) {
          sources.add(StreamSource(
            serverName: isKaembed ? 'Arc018 (Vidmoly)' : 'AsiaFlix (Vidmoly)',
            category: episode.isSub ? 'sub' : 'dub',
            masterUrl: resolved,
            qualities: {'auto': resolved},
            subtitles: tracks,
            headers: {
              'User-Agent': _ua,
              'Referer': isKaembed ? 'https://kaembed.net/' : 'https://vidmoly.biz/',
            },
          ));
        }
      } else if (lower.contains('mixdrop') || lower.contains('mxcontent')) {
        final resolved = await _resolveMixdropMp4(mirrorUrl);
        if (resolved != null) {
          sources.add(StreamSource(
            serverName: 'AsiaFlix (Mixdrop MP4)',
            category: episode.isSub ? 'sub' : 'dub',
            masterUrl: resolved,
            qualities: {'720p': resolved},
            subtitles: tracks,
            headers: const {'User-Agent': _ua, 'Referer': 'https://mixdrop.top/'},
          ));
        }
      } else if (lower.contains('streamtape') ||
          lower.contains('strcloud') ||
          lower.contains('watchadsontape')) {
        final resolved = await _resolveStreamtapeMp4(mirrorUrl);
        if (resolved != null) {
          sources.add(StreamSource(
            serverName: 'AsiaFlix (Streamtape MP4)',
            category: episode.isSub ? 'sub' : 'dub',
            masterUrl: resolved,
            qualities: {'720p': resolved},
            subtitles: tracks,
            headers: const {'User-Agent': _ua, 'Referer': 'https://streamtape.com/'},
          ));
        }
      } else if (lower.contains('hglink') ||
          lower.contains('streamwish') ||
          lower.contains('minochinos') ||
          lower.contains('vidhide')) {
        final resolved = await _resolveVidmolyM3u8(mirrorUrl);
        if (resolved != null) {
          sources.add(StreamSource(
            serverName: 'AsiaFlix (HLS Mirror)',
            category: episode.isSub ? 'sub' : 'dub',
            masterUrl: resolved,
            qualities: {'auto': resolved},
            subtitles: tracks,
            headers: {'User-Agent': _ua, 'Referer': '${Uri.parse(mirrorUrl).origin}/'},
          ));
        }
      }
    }

    // Probe AsiaFlix mirrors concurrently in parallel so slow mirrors never block Arc018/OTV/VidSrc
    Future<void> collectAsiaFlix() async {
      if (item.source == 'asiaflix') return;
      try {
        final afMatch = await _findAsiaFlixMatch(item.title, year: item.year);
        if (afMatch != null) {
          final afDetail = await getDetail(afMatch);
          final matchingEp = afDetail.episodes.where((e) => e.number == episode.number).firstOrNull ??
              afDetail.episodes.firstOrNull;
          if (matchingEp != null && matchingEp.embedMirrors.isNotEmpty) {
            final seenMirrors = mirrors.map((m) => m.url).toSet();
            final extraMirrors = matchingEp.embedMirrors
                .where((m) => seenMirrors.add(m.url))
                .toList();
            if (extraMirrors.isNotEmpty) {
              await Future.wait(
                extraMirrors.map((m) => resolveSingleMirror(m.url, mirrorName: m.name)),
              );
            }
          }
        }
      } catch (_) {}
    }

    // Run Arc018 + AsiaFlix mirrors + OneTouchTV + VidSrc.buzz in parallel so every working server appears
    Future<void> collectArc018() async {
      if (mirrors.any((m) => m.name == 'arc018_page')) return;
      final cleanTitle = item.title.replaceAll(RegExp(r'\(\d{4}\)'), '').trim();
      if (cleanTitle.isEmpty) return;
      final upperStatus = item.status.toUpperCase();
      final explicitMovie = upperStatus.contains('MOVIE') ||
          item.id.startsWith('cc_movie_') ||
          item.id.startsWith('watch-movie/');
      final explicitTv = item.id.startsWith('cc_tv_') ||
          item.id.startsWith('watch-series/') ||
          item.id.startsWith('watch-tv/') ||
          upperStatus == 'TV' ||
          upperStatus.contains('SERIES') ||
          upperStatus.contains('DRAMA');
      var hits = (await browseArc018(query: cleanTitle, page: 1))
          .where((hit) {
            final hitIsMovie = hit.isMovieItem;
            if (explicitMovie && !hitIsMovie) return false;
            if (explicitTv && !explicitMovie && hitIsMovie) return false;
            return titlesStrictlyMatch(
              item.title,
              hit.title,
              yearA: item.year,
              yearB: hit.year,
            );
          })
          .toList();

      int? overrideSeason;
      if (hits.isEmpty && !explicitMovie) {
        final stripped = stripSeasonFromTitle(item.title);
        if (stripped.season != null &&
            stripped.season! > 1 &&
            stripped.baseTitle.isNotEmpty &&
            stripped.baseTitle.toLowerCase() != cleanTitle.toLowerCase()) {
          final baseHits = (await browseArc018(query: stripped.baseTitle, page: 1))
              .where((hit) =>
                  !hit.isMovieItem &&
                  titlesStrictlyMatch(stripped.baseTitle, hit.title))
              .toList();
          if (baseHits.isNotEmpty) {
            if (!item.isAnimeOrCartoon) {
              final nonAnim = <LiveActionItem>[];
              for (final h in baseHits.take(4)) {
                if (!(await _probeIsAnimated(h))) nonAnim.add(h);
              }
              if (nonAnim.isNotEmpty) {
                hits = nonAnim;
              } else {
                hits = baseHits;
              }
            } else {
              hits = baseHits;
            }
            overrideSeason = stripped.season;
          }
        }
      }
      if (hits.isEmpty) return;
      final det = await getDetail(hits.first);
      if (det.episodes.isEmpty) return;

      final sMatch = RegExp(r'^s0*(\d+)_e0*(\d+)$').firstMatch(episode.id);
      LiveActionEpisode? targetEp;
      if (sMatch != null) {
        final sNum = int.parse(sMatch.group(1)!);
        final eNum = int.parse(sMatch.group(2)!);
        targetEp = det.episodes
            .where((e) => e.id == 's${sNum}_e$eNum')
            .firstOrNull;
      } else if (overrideSeason != null) {
        targetEp = det.episodes
            .where((e) => e.id == 's${overrideSeason}_e${episode.number}')
            .firstOrNull;
      }
      targetEp ??= det.episodes.where((e) => e.number == episode.number).firstOrNull ??
          det.episodes.first;

      for (final m in targetEp.embedMirrors) {
        if (m.name == 'arc018_page') {
          final res = await _resolveArc018Page(
            m.url,
            category: episode.isSub ? 'sub' : 'dub',
            sharedTracks: tracks,
          );
          tracks.addAll(res.tracks);
          sources.addAll(res.sources);
        }
      }
    }

    Future<void> collectOtv() async {
      if (item.source == 'onetouchtv') return;
      final cleanTitle = item.title.replaceAll(RegExp(r'\(\d{4}\)'), '').trim();
      final otvHits = (await _browseOtv(category: 'popular', query: cleanTitle, page: 1))
          .where((hit) => titlesStrictlyMatch(
                item.title,
                hit.title,
                yearA: item.year,
                yearB: hit.year,
              ))
          .toList();
      for (final hit in otvHits.take(2)) {
        final data = await _getOtvJson('web/vod/${hit.id}/episode/${episode.number}');
        final res = data?['result'];
        if (res is Map<String, dynamic>) {
          tracks.addAll(parseOtvTracks(res['track'] ?? res['tracks']));
          for (final s in (res['sources'] as List<dynamic>? ?? const [])
              .whereType<Map<String, dynamic>>()) {
            final st = _otvSourceToStream(s, episode, tracks);
            if (st != null) sources.add(st);
          }
          if (sources.isNotEmpty) break;
        }
      }
    }

    Future<void> collectVidSrc() async {
      String tmdbId = '';
      bool isMovie = item.status.toUpperCase().contains('MOVIE') ||
          item.id.startsWith('cc_movie_') ||
          item.id.startsWith('watch-movie/');
      if (item.id.startsWith('cc_movie_')) {
        tmdbId = item.id.substring('cc_movie_'.length);
        isMovie = true;
      } else if (item.id.startsWith('cc_tv_')) {
        tmdbId = item.id.substring('cc_tv_'.length);
        isMovie = false;
      } else if (item.source == 'beta_cno' || item.source == 'cinecat') {
        final cleanSlug = item.detailSlug.replaceFirst(RegExp(r'^cc_(?:movie|tv)_'), '').trim();
        tmdbId = cleanSlug.isNotEmpty
            ? cleanSlug
            : item.id.replaceFirst(RegExp(r'^cc_(?:movie|tv)_'), '').trim();
      } else {
        final cleanTitle = item.title.replaceAll(RegExp(r'\(\d{4}\)'), '').trim();
        final ccHits = await browseBetaCno(query: cleanTitle, page: 1);
        var matched = ccHits.where((h) => titlesStrictlyMatch(
              item.title,
              h.title,
              yearA: item.year,
              yearB: h.year,
            )).firstOrNull;
        if (matched == null && !isMovie) {
          final stripped = stripSeasonFromTitle(item.title);
          if (stripped.season != null &&
              stripped.season! > 1 &&
              stripped.baseTitle.isNotEmpty) {
            final baseCcHits = await browseBetaCno(query: stripped.baseTitle, page: 1);
            matched = baseCcHits
                .where((h) =>
                    !h.isMovieItem &&
                    (!item.isAnimeOrCartoon ? !h.isAnimeOrCartoon : true) &&
                    titlesStrictlyMatch(stripped.baseTitle, h.title))
                .firstOrNull;
          }
        }
        if (matched != null) {
          tmdbId = matched.detailSlug;
          isMovie = matched.id.startsWith('cc_movie_') ||
              matched.status.toUpperCase().contains('MOVIE');
        }
      }

      if (tmdbId.isNotEmpty) {
        final seasonFromEp = RegExp(r'^s0*(\d+)_e0*(\d+)$').firstMatch(episode.id);
        final seasonFromTitle = RegExp(
          r'\b(?:season|series|s)\s*(\d+)\b',
          caseSensitive: false,
        ).firstMatch(item.title);
        final seasonNum = int.tryParse(
              seasonFromEp?.group(1) ?? seasonFromTitle?.group(1) ?? '',
            ) ??
            1;
        final epNum = int.tryParse(seasonFromEp?.group(2) ?? '') ?? episode.number;
        final resolvedStreams = await _resolveVidSrcBuzz(
          tmdbId: tmdbId,
          isMovie: isMovie,
          season: seasonNum,
          episode: epNum,
          category: episode.isSub ? 'sub' : 'dub',
          tracks: tracks,
        );
        sources.addAll(resolvedStreams);
      }
    }

    await Future.wait([
      Future.wait(mirrors.map((mirror) => resolveSingleMirror(mirror.url, mirrorName: mirror.name)))
          .catchError((_) => const <void>[]),
      collectAsiaFlix().catchError((_) {}),
      collectArc018().catchError((_) {}),
      collectOtv().catchError((_) {}),
      collectVidSrc().catchError((_) {}),
    ]);

    // Ensure every resolved source exposes the merged subtitle list
    final dedupedTracks = <SubtitleTrack>[];
    final seenSubUrls = <String>{};
    for (final t in tracks) {
      if (t.file.isNotEmpty && seenSubUrls.add(t.file)) {
        dedupedTracks.add(t);
      }
    }

    bool isTrailerSource(StreamSource s) {
      final n = s.serverName.toLowerCase();
      return n.contains('peertube') || n.contains('trailer');
    }

    // Never auto-play a PeerTube trailer when any real full-length stream exists.
    if (sources.any((s) => !isTrailerSource(s))) {
      sources.removeWhere(isTrailerSource);
    }

    // Rank reliable fast full streams first; PeerTube trailers strictly last.
    sources.sort((a, b) {
      int rank(StreamSource s) {
        if (isTrailerSource(s)) return 9;
        final n = s.serverName.toLowerCase();
        if (n.contains('arc018')) return 0;
        if (n.contains('onetouchtv')) return 1;
        if (s.masterUrl.contains('.mp4') || n.contains('mixdrop') || n.contains('streamtape')) return 2;
        if (n.contains('vidsrc')) return 3;
        if (n.contains('hls mirror')) return 4;
        if (n.contains('vidmoly')) return 5;
        return 6;
      }
      return rank(a).compareTo(rank(b));
    });

    final finalSources = sources
        .map((s) => dedupedTracks.isNotEmpty ? s.copyWith(subtitles: dedupedTracks) : s)
        .toList();

    return (sources: finalSources, tracks: dedupedTracks);
  }

  /// Resolves servers and `qqqcdn.cloud` subtitles from an `arc018.stream` episode or movie page.
  Future<({List<StreamSource> sources, List<SubtitleTrack> tracks})> _resolveArc018Page(
    String pageUrl, {
    String category = 'sub',
    List<SubtitleTrack> sharedTracks = const [],
  }) async {
    final sources = <StreamSource>[];
    final tracks = <SubtitleTrack>[];
    try {
      final pageRes = await _client
          .get(Uri.parse(pageUrl), headers: {'User-Agent': _ua, 'Referer': '$_arc018Base/'})
          .timeout(const Duration(seconds: 10));
      if (pageRes.statusCode != 200) return (sources: sources, tracks: tracks);
      final html = utf8.decode(pageRes.bodyBytes, allowMalformed: true);
      final tokMatch = RegExp(r'''data-token=["']([^"']+)["']''').firstMatch(html);
      final token = tokMatch?.group(1)?.trim() ?? '';
      if (token.isEmpty) return (sources: sources, tracks: tracks);

      final isSeriesEp = pageUrl.contains('/episode/') || html.contains('"players_show"');
      final paramName = isSeriesEp ? 'players_show' : 'players';
      final ajaxRes = await _client
          .post(
            Uri.parse('$_arc018Base/ajax/ajax.php'),
            headers: {
              'User-Agent': _ua,
              'Referer': pageUrl,
              'Origin': _arc018Base,
              'Content-Type': 'application/x-www-form-urlencoded',
            },
            body: '$paramName=${Uri.encodeQueryComponent(token)}',
          )
          .timeout(const Duration(seconds: 10));
      if (ajaxRes.statusCode != 200) return (sources: sources, tracks: tracks);
      final decoded = jsonDecode(utf8.decode(ajaxRes.bodyBytes, allowMalformed: true));
      final serverList = decoded is List ? decoded : [decoded];

      String? subJsonUrl;
      final vidmolyLinks = <String>[];
      for (final entry in serverList.whereType<Map>()) {
        final link = (entry['link'] ?? '').toString().trim();
        if (!link.startsWith('http')) continue;
        final uri = Uri.tryParse(link);
        if (uri != null && subJsonUrl == null) {
          final rawSub = uri.queryParameters['sub.info'] ?? uri.queryParameters['subget'];
          if (rawSub != null && rawSub.startsWith('http')) {
            subJsonUrl = rawSub;
          }
        }
        if (link.contains('kaembed') || link.contains('vidmoly')) {
          vidmolyLinks.add(link);
        }
      }

      final subsFuture = subJsonUrl != null
          ? _fetchQqqCdnSubtitles(subJsonUrl)
          : Future.value(const <SubtitleTrack>[]);

      final streamFutures = vidmolyLinks.map((link) async {
        final m3u8 = await _resolveVidmolyM3u8(link, referer: '$_arc018Base/');
        if (m3u8 == null || m3u8.isEmpty) return null;
        return StreamSource(
          serverName: 'Arc018 (Vidmoly HD)',
          category: category,
          masterUrl: m3u8,
          qualities: {'auto': m3u8},
          subtitles: sharedTracks,
          headers: const {'User-Agent': _ua, 'Referer': 'https://kaembed.net/'},
        );
      }).toList();

      final fetchedSubs = await subsFuture;
      tracks.addAll(fetchedSubs);
      final resolvedStreams = await Future.wait(streamFutures);
      for (final s in resolvedStreams) {
        if (s != null) sources.add(s);
      }
    } catch (_) {}
    return (sources: sources, tracks: tracks);
  }

  Future<List<SubtitleTrack>> _fetchQqqCdnSubtitles(String jsonUrl) async {
    try {
      final res = await _client
          .get(Uri.parse(jsonUrl), headers: const {'User-Agent': _ua, 'Referer': 'https://kaembed.net/'})
          .timeout(const Duration(seconds: 7));
      if (res.statusCode != 200) return const [];
      final decoded = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
      if (decoded is! List) return const [];
      final seen = <String>{};
      final out = <SubtitleTrack>[];
      for (final item in decoded.whereType<Map>()) {
        final file = (item['file'] ?? '').toString().trim();
        final label = (item['label'] ?? 'Subtitles').toString().trim();
        if (!file.startsWith('http') || !seen.add(file)) continue;
        out.add(SubtitleTrack(
          file: file,
          label: label,
          kind: (item['kind'] ?? 'captions').toString(),
          isDefault: item['default'] == true,
          provider: 'builtin',
        ));
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// Resolves clean raw MPEG-TS HLS playlists from VidSrc.buzz (`/embed/...` -> `/pl/api.php?a=play`)
  /// preserving the required PHP session cookie & Referer in `StreamSource.headers`.
  Future<List<StreamSource>> _resolveVidSrcBuzz({
    required String tmdbId,
    required bool isMovie,
    int season = 1,
    int episode = 1,
    String category = 'sub',
    List<SubtitleTrack> tracks = const [],
  }) async {
    final embedUrl = isMovie
        ? '$_vidSrcBuzzBase/embed/movie/$tmdbId'
        : '$_vidSrcBuzzBase/embed/tv/$tmdbId/$season/$episode';
    try {
      http.Response embedRes = await _client
          .get(
            Uri.parse(embedUrl),
            headers: const {
              'User-Agent': _ua,
              'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
              'Accept-Language': 'en-US,en;q=0.9',
              'Referer': 'https://www.2embed.cc/',
            },
          )
          .timeout(const Duration(seconds: 9));
      if (embedRes.statusCode != 200) {
        embedRes = await _client
            .get(
              Uri.parse(embedUrl),
              headers: const {
                'User-Agent': _ua,
                'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
                'Accept-Language': 'en-US,en;q=0.9',
                'Referer': 'https://vidsrc.buzz/',
              },
            )
            .timeout(const Duration(seconds: 9));
      }
      if (embedRes.statusCode != 200 || embedRes.body.isEmpty) return const [];

      final setCookie = embedRes.headers['set-cookie'] ?? '';
      final cookiePairs = <String>[];
      for (final m in RegExp(r'(?:^|,\s*)([^=;,\s]+=[^;,\s]+)').allMatches(setCookie)) {
        final kv = m.group(1)?.trim() ?? '';
        if (kv.isNotEmpty &&
            !kv.toLowerCase().startsWith('path=') &&
            !kv.toLowerCase().startsWith('expires=') &&
            !kv.toLowerCase().startsWith('max-age=')) {
          cookiePairs.add(kv);
        }
      }
      final cookieHeader = cookiePairs.join('; ');

      // Parse server candidates from embedded list JSON, honoring SUB/DUB audio preference when labeled.
      final candidates = <({String ref, String name, String lang, bool isRegional})>[];
      final seenRefs = <String>{};
      final listMatch = RegExp(r'"list"\s*:\s*\[(.*?)\]', dotAll: true).firstMatch(embedRes.body);
      if (listMatch != null) {
        try {
          final parsedList = jsonDecode('[${listMatch.group(1)!}]');
          if (parsedList is List) {
            for (final item in parsedList.whereType<Map>()) {
              final ref = (item['ref'] ?? '').toString().trim();
              final name = (item['name'] ?? 'HD').toString().trim();
              final lang = (item['lang'] ?? '').toString().trim();
              if (ref.isNotEmpty && seenRefs.add(ref)) {
                candidates.add((
                  ref: ref,
                  name: name,
                  lang: lang.toLowerCase(),
                  isRegional: lang.isNotEmpty,
                ));
              }
            }
          }
        } catch (_) {}
      }
      if (candidates.isEmpty) {
        for (final m in RegExp(r'"ref"\s*:\s*"([^"]+)"').allMatches(embedRes.body)) {
          final ref = m.group(1)!.trim();
          if (seenRefs.add(ref)) {
            candidates.add((ref: ref, name: 'HD', lang: '', isRegional: false));
          }
        }
      }
      final wantDub = category.toLowerCase() == 'dub';
      int candidateRank(({String ref, String name, String lang, bool isRegional}) c) {
        final lowerName = c.name.toLowerCase();
        final isExplicitDub = lowerName.contains('dub') ||
            c.lang == 'en' ||
            c.lang == 'eng' ||
            c.lang == 'english' ||
            c.lang == 'dub';
        if (wantDub) {
          if (isExplicitDub) return 0;
          if (!c.isRegional) return 1;
          return 2;
        }
        if (!c.isRegional && !lowerName.contains('dub')) return 0;
        if (!c.isRegional) return 1;
        return 2;
      }
      candidates.sort((a, b) => candidateRank(a).compareTo(candidateRank(b)));

      final playHeaders = <String, String>{
        'User-Agent': _ua,
        'Referer': embedUrl,
        'Origin': _vidSrcBuzzBase,
        if (cookieHeader.isNotEmpty) 'Cookie': cookieHeader,
      };
      final streamHeaders = <String, String>{
        'User-Agent': _ua,
        'Referer': embedUrl,
        if (cookieHeader.isNotEmpty) 'Cookie': cookieHeader,
      };

      final resolvedSources = <StreamSource>[];
      for (final c in candidates.take(4)) {
        try {
          final playUri = Uri.parse(
            '$_vidSrcBuzzBase/pl/api.php?a=play&ref=${Uri.encodeQueryComponent(c.ref)}',
          );
          final playRes = await _client
              .get(playUri, headers: playHeaders)
              .timeout(const Duration(seconds: 7));
          if (playRes.statusCode != 200) continue;
          final decoded = jsonDecode(playRes.body);
          if (decoded is! Map<String, dynamic>) continue;
          final rawPath = (decoded['url'] ?? '').toString().trim();
          if (rawPath.isEmpty) continue;
          final masterUrl = Uri.parse(embedUrl).resolve(rawPath).toString();
          final kind = (decoded['type'] ?? 'hls').toString().toLowerCase();

          resolvedSources.add(StreamSource(
            serverName: 'VidSrc (${c.name})',
            category: category,
            masterUrl: masterUrl,
            qualities: {kind == 'mp4' ? '720p' : 'auto': masterUrl},
            subtitles: tracks,
            headers: streamHeaders,
          ));
          if (resolvedSources.length >= 2) break;
        } catch (_) {}
      }
      return resolvedSources;
    } catch (_) {
      return const [];
    }
  }

  /// Resolves IMDb ID (`tt...`) from `beta.cno.to/screen-api` metadata when a Beta Cno / Cinecat item is active.
  Future<String?> fetchImdbIdForTmdb(
    String tmdbId, {
    required bool isMovie,
  }) async {
    final cleanId = tmdbId.replaceFirst(RegExp(r'^cc_(?:movie|tv)_'), '').trim();
    if (cleanId.isEmpty) return null;
    try {
      final res = await _client
          .get(
            Uri.parse('$_betaCnoApiBase/${isMovie ? 'movie' : 'tv'}/$cleanId'),
            headers: const {'User-Agent': _ua, 'Referer': 'https://beta.cno.to/'},
          )
          .timeout(const Duration(seconds: 5));
      if (res.statusCode != 200) return null;
      final json = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
      if (json is Map<String, dynamic>) {
        final imdb = (json['imdbId'] ?? json['imdb_id'] ?? '').toString().trim();
        if (imdb.startsWith('tt')) return imdb;
      }
    } catch (_) {}
    return null;
  }

  Future<List<String>> _extractVidBasicMirrors(String url) async {
    try {
      final res = await _client
          .get(Uri.parse(url), headers: {'User-Agent': _ua, 'Referer': '$_afBase/'})
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return const [];
      return RegExp(r'''data-video=['"](https?://[^'"]+)['"]''')
          .allMatches(res.body)
          .map((m) => m.group(1)!)
          .toSet()
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<String?> _resolveVidmolyM3u8(
    String embedUrl, {
    String referer = '$_afBase/',
  }) async {
    try {
      final res = await _client.get(
        Uri.parse(embedUrl),
        headers: {'User-Agent': _ua, 'Referer': referer},
      ).timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return null;
      final body = utf8.decode(res.bodyBytes, allowMalformed: true);
      final rawMatch = RegExp(r'''file:\s*['"](https?://[^'"]+\.m3u8[^'"]*)['"]''').firstMatch(body) ??
          RegExp(r'''(https?://[^\s"'<>]+\.m3u8[^\s"'<>]*)''').firstMatch(body);
      if (rawMatch != null) return rawMatch.group(1);
      final unpacked = unpackPackedJs(body);
      if (unpacked != null) {
        final m = RegExp(r'''file:\s*['"](https?://[^'"]+\.m3u8[^'"]*)['"]''').firstMatch(unpacked) ??
            RegExp(r'''(https?://[^\s"'<>]+\.m3u8[^\s"'<>]*)''').firstMatch(unpacked);
        return m?.group(1);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _resolveMixdropMp4(String embedUrl) async {
    final normalized = embedUrl.replaceFirst(
      RegExp(r'https?://mixdrop\.[a-z]+/'),
      'https://mixdrop.top/',
    );
    for (final candidate in [normalized, if (normalized != embedUrl) embedUrl]) {
      try {
        final res = await _client.get(
          Uri.parse(candidate),
          headers: {'User-Agent': _ua, 'Referer': '$_afBase/'},
        ).timeout(const Duration(seconds: 10));
        if (res.statusCode != 200) continue;
        final unpacked = unpackPackedJs(res.body) ?? res.body;
        final m = RegExp(r'''MDCore\.(?:wurl|furl)\s*=\s*['"]((?:https?:)?//[^'"]+)['"]''')
            .firstMatch(unpacked);
        if (m != null) {
          final raw = m.group(1)!;
          return raw.startsWith('//') ? 'https:$raw' : raw;
        }
      } catch (_) {}
    }
    return null;
  }

  Future<String?> _resolveStreamtapeMp4(String embedUrl) async {
    try {
      final res = await _client.get(
        Uri.parse(embedUrl),
        headers: {'User-Agent': _ua, 'Referer': '$_afBase/'},
      ).timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return null;
      final m = RegExp(
        r'''id=['"]robotlink['"][^>]*>([^<]+)<|innerHTML\s*=\s*(['"])([^'"]+get_video\?[^'"]+)\2''',
      ).firstMatch(res.body);
      final fragment = (m?.group(1) ?? m?.group(3) ?? '').trim();
      if (fragment.isEmpty) return null;
      return fragment.startsWith('http')
          ? fragment
          : (fragment.startsWith('//') ? 'https:$fragment' : 'https:/$fragment');
    } catch (_) {
      return null;
    }
  }

  /// Parses OneTouchTV track metadata (`name`, `code`, `label`, `srclang`, `lang`)
  /// into deduplicated human-readable `SubtitleTrack` entries so distinct languages
  /// and versions are never collapsed into identical `"English"` labels.
  static List<SubtitleTrack> parseOtvTracks(dynamic rawTracks) {
    if (rawTracks is! List) return const [];
    final seenUrls = <String>{};
    final langCounts = <String, int>{};
    final out = <SubtitleTrack>[];
    for (final t in rawTracks.whereType<Map<String, dynamic>>()) {
      final file = (t['file'] ?? t['url'] ?? '').toString().trim();
      if (!file.startsWith('http') || !seenUrls.add(file)) continue;

      final rawCode = (t['code'] ?? t['srclang'] ?? t['lang'] ?? t['language'] ?? '')
          .toString()
          .trim();
      final rawName = (t['name'] ?? t['label'] ?? '').toString().trim();
      final langSource = rawCode.isNotEmpty
          ? rawCode
          : (rawName.isNotEmpty && rawName.toLowerCase() != 'captions'
              ? rawName
              : 'en');
      final baseLang = SubtitleService.normalizeLanguageName(langSource);
      final idx = (langCounts[baseLang] ?? 0) + 1;
      langCounts[baseLang] = idx;
      final label = idx == 1 ? baseLang : '$baseLang ($idx)';

      out.add(SubtitleTrack(
        file: file,
        label: label,
        provider: 'builtin',
      ));
    }
    return out;
  }

  /// Extracts actor/character cast cards and TMDB season relations from a
  /// `beta.cno.to/screen-api` detail payload.
  static ({
    List<AnimeCharacter> characters,
    List<AnimeRelation> relations,
  }) extractTmdbCastAndSeasons(
    Map<String, dynamic> tmdbJson, {
    String posterFallback = '',
    bool isMovie = false,
  }) {
    final characters = <AnimeCharacter>[];
    final seenActors = <String>{};
    final rawCast = (tmdbJson['cast'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>();
    for (final c in rawCast) {
      final name = (c['name'] ?? '').toString().trim();
      if (name.isEmpty || !seenActors.add(name.toLowerCase())) continue;
      final role = (c['role'] ?? c['character'] ?? '').toString().trim();
      final photoPath = (c['photo'] ?? c['profile_path'] ?? '').toString().trim();
      final photoUrl = photoPath.isEmpty
          ? null
          : (photoPath.startsWith('http')
              ? photoPath
              : 'https://image.tmdb.org/t/p/w185$photoPath');
      characters.add(AnimeCharacter(
        id: (c['id'] as num?)?.toInt() ?? name.hashCode.abs(),
        name: name,
        role: role.isNotEmpty ? role : 'Cast',
        imageUrl: photoUrl,
      ));
      if (characters.length >= 25) break;
    }

    final relations = <AnimeRelation>[];
    if (!isMovie) {
      final rawSeasons = (tmdbJson['seasonList'] as List<dynamic>? ??
              (tmdbJson['seasons'] is List ? tmdbJson['seasons'] as List : const []))
          .whereType<Map<String, dynamic>>()
          .toList();
      final seasonRows = <Map<String, dynamic>>[];
      for (final s in rawSeasons) {
        final rawNum = s['number'] ?? s['season'] ?? s['season_number'];
        final sNum = rawNum is num ? rawNum.toInt() : -1;
        if (sNum <= 0) continue;
        seasonRows.add({...s, '_sNum': sNum});
      }
      seasonRows.sort((a, b) => (a['_sNum'] as int).compareTo(b['_sNum'] as int));
      for (final s in seasonRows) {
        final sNum = s['_sNum'] as int;
        final epCnt = (s['episodes'] ?? s['episodeCount'] ?? s['episode_count'] as num?) is num
            ? ((s['episodes'] ?? s['episodeCount'] ?? s['episode_count']) as num).toInt()
            : null;
        final posterPath = (s['poster'] ?? s['poster_path'] ?? '').toString().trim();
        final cover = posterPath.isNotEmpty
            ? (posterPath.startsWith('http')
                ? posterPath
                : 'https://image.tmdb.org/t/p/w500$posterPath')
            : (posterFallback.isNotEmpty ? posterFallback : null);
        final yr = (s['year'] as num?)?.toInt() ??
            int.tryParse((s['air_date'] ?? '').toString().split('-').first);
        final rawName = (s['name'] ?? '').toString().trim();
        relations.add(AnimeRelation(
          id: sNum,
          title: rawName.isNotEmpty ? rawName : 'Season $sNum',
          relationType: 'SEASON $sNum',
          format: 'TV',
          status: 'RELEASED',
          episodes: epCnt != null && epCnt > 0 ? epCnt : null,
          seasonYear: yr,
          coverImage: cover,
        ));
      }
    }
    return (characters: characters, relations: relations);
  }

  Future<({
    List<AnimeCharacter> characters,
    List<AnimeRelation> relations,
    List<String> genres,
    double? rating,
    String ratingSource,
  })> _fetchTmdbCastAndSeasons(LiveActionItem item) async {
    const empty = (
      characters: <AnimeCharacter>[],
      relations: <AnimeRelation>[],
      genres: <String>[],
      rating: null as double?,
      ratingSource: '',
    );
    try {
      final cleanTitle = item.title.replaceAll(RegExp(r'\(\d{4}\)'), '').trim();
      if (cleanTitle.isEmpty) return empty;
      final ccHits = await browseBetaCno(query: cleanTitle, page: 1)
          .timeout(const Duration(seconds: 4));
      final matched = ccHits.where((h) => titlesStrictlyMatch(
            item.title,
            h.title,
            yearA: item.year,
            yearB: h.year,
          )).firstOrNull;
      if (matched == null) return empty;
      final isMovie = matched.isMovieItem;
      final tmdbId = matched.detailSlug
          .replaceFirst(RegExp(r'^cc_(?:movie|tv)_'), '')
          .trim();
      if (tmdbId.isEmpty) return empty;
      final res = await _client
          .get(
            Uri.parse('$_betaCnoApiBase/${isMovie ? 'movie' : 'tv'}/$tmdbId'),
            headers: const {'User-Agent': _ua, 'Referer': 'https://beta.cno.to/'},
          )
          .timeout(const Duration(seconds: 4));
      if (res.statusCode != 200) return empty;
      final decoded = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
      if (decoded is! Map<String, dynamic>) return empty;
      final genres = (decoded['genres'] as List<dynamic>? ?? const [])
          .map((g) => g is Map ? (g['name'] ?? '').toString().trim() : g.toString().trim())
          .where((g) => g.isNotEmpty)
          .toList();
      final parsed = extractTmdbCastAndSeasons(
        decoded,
        posterFallback: item.posterUrl.isNotEmpty ? item.posterUrl : matched.posterUrl,
        isMovie: isMovie,
      );
      final imdbId = (decoded['imdbId'] ?? decoded['imdb_id'] ?? '').toString().trim();
      final tmdbVote = (decoded['rating'] as num?)?.toDouble();
      final imdbScore = imdbId.startsWith('tt')
          ? await _fetchCinemetaImdbRating(imdbId, isMovie: isMovie)
          : null;
      final primaryScore = imdbScore ??
          ((tmdbVote != null && tmdbVote > 0)
              ? double.parse(tmdbVote.toStringAsFixed(1))
              : null);
      final primarySource = imdbScore != null
          ? 'IMDb'
          : ((tmdbVote != null && tmdbVote > 0) ? 'TMDB' : '');
      return (
        characters: parsed.characters,
        relations: parsed.relations,
        genres: genres,
        rating: primaryScore,
        ratingSource: primarySource,
      );
    } catch (_) {
      return empty;
    }
  }

  /// Synthesizes fallback [AnimeRelation] season cards directly from parsed
  /// `s{N}_e{E}` episode IDs when TMDB `seasonList` is unavailable.
  static List<AnimeRelation> synthesizeSeasonsFromEpisodes(
    LiveActionItem item,
    List<LiveActionEpisode> episodes,
  ) {
    final counts = <int, int>{};
    for (final ep in episodes) {
      final m = RegExp(r'^s0*(\d+)_e\d+$').firstMatch(ep.id);
      if (m == null) continue;
      final sNum = int.tryParse(m.group(1) ?? '');
      if (sNum != null && sNum > 0) {
        counts[sNum] = (counts[sNum] ?? 0) + 1;
      }
    }
    if (counts.isEmpty) return const [];
    final keys = counts.keys.toList()..sort();
    final yr = int.tryParse(item.year);
    return keys
        .map((sNum) => AnimeRelation(
              id: sNum,
              title: 'Season $sNum',
              relationType: 'SEASON $sNum',
              format: 'TV',
              status: 'RELEASED',
              episodes: counts[sNum],
              seasonYear: yr,
              coverImage: item.posterUrl.isNotEmpty ? item.posterUrl : null,
            ))
        .toList();
  }

  /// Resolves an Anime episode stream via `Beta Cno` TMDB search + VidSrc HLS extraction
  /// as an automatic/manual fallback when primary Anime servers are unavailable.
  Future<StreamSource?> resolveBetaCnoAnimeFallback({
    required Anime anime,
    required int episodeNumber,
    String category = 'sub',
  }) async {
    final isMovie = anime.format.toUpperCase().contains('MOVIE');
    final rawCandidates = <String>[
      anime.displayTitle,
      if (anime.title.isNotEmpty) anime.title,
      if (anime.englishTitle.isNotEmpty) anime.englishTitle,
    ];

    final seenQueries = <String>{};
    final queries = <({String query, int season})>[];

    void addCandidate(String raw) {
      final parsed = stripSeasonFromTitle(raw);
      final q = parsed.baseTitle
          .replaceAll(RegExp(r'\s*[\[(][^\]\)]*[\])]\s*'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      final season = parsed.season ?? 1;
      final key = '${q.toLowerCase()}|$season';
      if (q.isNotEmpty && seenQueries.add(key)) {
        queries.add((query: q, season: season));
      }
      if (q.contains(':')) {
        final head = q.split(':').first.trim();
        final headKey = '${head.toLowerCase()}|$season';
        if (head.isNotEmpty && seenQueries.add(headKey)) {
          queries.add((query: head, season: season));
        }
      }
    }

    for (final raw in rawCandidates) {
      addCandidate(raw);
    }

    for (final entry in queries) {
      try {
        final hits = await browseBetaCno(
          query: entry.query,
          mediaTypeFilter: 'all',
          page: 1,
        );
        if (hits.isEmpty) continue;

        final yearHint = entry.season == 1 ? anime.seasonYear?.toString() : null;
        final candidates = <({LiveActionItem item, int score})>[];
        for (final h in hits) {
          final strict = titlesStrictlyMatch(
            entry.query,
            h.title,
            yearA: yearHint,
            yearB: h.year,
          );
          final loose = !strict &&
              titlesStrictlyMatch(entry.query, h.title);
          if (!strict && !loose) continue;

          int score = strict ? 50 : 10;
          if (h.isAnimated) score += 100;
          if (h.isMovieItem == isMovie) score += 40;
          if (anime.seasonYear != null && h.year == anime.seasonYear.toString()) {
            score += 20;
          }
          candidates.add((item: h, score: score));
        }
        if (candidates.isEmpty) continue;
        candidates.sort((a, b) => b.score.compareTo(a.score));
        final best = candidates.first.item;

        final tmdbId = best.detailSlug
            .replaceFirst(RegExp(r'^cc_(?:movie|tv)_'), '')
            .trim();
        if (tmdbId.isEmpty) continue;

        final streams = await _resolveVidSrcBuzz(
          tmdbId: tmdbId,
          isMovie: best.isMovieItem,
          season: best.isMovieItem ? 1 : entry.season,
          episode: episodeNumber,
          category: category,
        );
        final firstValid = streams.where((s) => s.masterUrl.isNotEmpty).firstOrNull;
        if (firstValid != null) {
          return StreamSource(
            serverName: 'Beta Cno (Fallback)',
            category: category,
            masterUrl: firstValid.masterUrl,
            qualities: firstValid.qualities,
            subtitles: firstValid.subtitles,
            headers: firstValid.headers,
            skipIntervals: firstValid.skipIntervals,
          );
        }
      } catch (_) {}
    }
    return null;
  }

  /// Wraps a [LiveActionItem] into an [Anime] container for `PlayerScreen` compatibility.
  static Anime toPlayableAnime(LiveActionItem item, LiveActionDetail detail) {
    final effective = detail.item;
    final hashId = -(effective.id.hashCode.abs() % 900000000 + 1000000);
    final relations = detail.relations.isNotEmpty
        ? detail.relations
        : synthesizeSeasonsFromEpisodes(effective, detail.episodes);
    final resolvedRating = (effective.rating != null && effective.rating! > 0)
        ? effective.rating
        : item.rating;
    final resolvedScoreSrc = effective.ratingSource.isNotEmpty
        ? effective.ratingSource
        : (item.ratingSource.isNotEmpty
            ? item.ratingSource
            : ((resolvedRating != null && resolvedRating > 0) ? 'IMDb' : null));
    return Anime(
      id: hashId,
      title: effective.title,
      englishTitle: effective.title,
      nativeTitle: '',
      coverImage: effective.posterUrl.isNotEmpty ? effective.posterUrl : item.posterUrl,
      description: detail.description,
      format: effective.status.toUpperCase().contains('MOVIE') ? 'MOVIE' : 'LIVE ACTION',
      status: effective.status.isNotEmpty ? effective.status : 'COMPLETED',
      episodes: detail.episodes.length,
      seasonYear: int.tryParse(effective.year),
      countryOfOrigin: effective.country,
      averageScore: (resolvedRating ?? 0.0) * 10,
      externalScoreSource: resolvedScoreSrc,
      genres: detail.genres,
      studios: [effective.source.toUpperCase()],
      relations: relations,
      characters: detail.characters,
      hianimeSlug: effective.year.trim().isNotEmpty
          ? 'live_action::${effective.source}::${effective.id}::yr=${effective.year.trim()}'
          : 'live_action::${effective.source}::${effective.id}',
    );
  }
}
