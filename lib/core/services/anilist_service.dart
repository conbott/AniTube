import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:http/http.dart' as http;
import '../models/anime.dart';
import '../models/manga.dart';
import '../utils/manga_deduplicator.dart';
import '../utils/search_relevance.dart';
import '../utils/text_encoding_helper.dart';
import 'doh_http_client.dart';

class AniListHomeFeeds {
  final List<Anime> trending;
  final List<Anime> popularSeason;
  final List<Anime> topRated;
  final List<Anime> upcoming;
  final List<AiringEpisodeItem> recentEpisodes;
  final List<Anime> recentMovies;

  const AniListHomeFeeds({
    this.trending = const [],
    this.popularSeason = const [],
    this.topRated = const [],
    this.upcoming = const [],
    this.recentEpisodes = const [],
    this.recentMovies = const [],
  });
}

/// Result from AniList GraphQL `Staff(search: $name)` lookup containing
/// staff name aliases, `staffMedia(type: MANGA)` titles/synonyms, and works.
class AniListStaffLookup {
  final String? fullName;
  final String? nativeName;
  final List<String> alternativeNames;
  final List<String> mediaTitles;
  final List<MangaSummary> works;

  const AniListStaffLookup({
    this.fullName,
    this.nativeName,
    this.alternativeNames = const [],
    this.mediaTitles = const [],
    this.works = const [],
  });

  List<String> get allNameAliases {
    final seen = <String>{};
    final out = <String>[];
    void add(String? raw) {
      final clean = (raw ?? '').trim();
      if (clean.isNotEmpty && seen.add(clean.toLowerCase())) {
        out.add(clean);
      }
    }

    add(fullName);
    add(nativeName);
    for (final alt in alternativeNames) {
      add(alt);
    }
    return out;
  }
}

class AniListService {
  static const String _endpoint = 'https://graphql.anilist.co';

  static const String _mediaQuery = '''
    id
    idMal
    title {
      romaji
      english
      native
    }
    coverImage {
      extraLarge
      large
      medium
    }
    bannerImage
    description
    format
    status
    episodes
    nextAiringEpisode {
      episode
      airingAt
    }
    startDate {
      year
      month
      day
    }
    duration
    season
    seasonYear
    countryOfOrigin
    isAdult
    averageScore
    meanScore
    genres
    studios(isMain: true) {
      nodes {
        name
      }
    }
    relations {
      edges {
        relationType
        node {
          id
          idMal
          title {
            romaji
            english
            native
          }
          format
          status
          episodes
          seasonYear
          averageScore
          coverImage {
            large
            medium
          }
        }
      }
    }
  ''';

  final http.Client _client;
  final Duration _retryDelay;
  final Duration _cacheTtl;
  final Duration _pacingGap;
  final DateTime Function() _clock;
  final int _maxConcurrentRequests;
  final void Function(Duration)? _onBackoff;

  final LinkedHashMap<String, ({Map<String, dynamic> data, DateTime expiresAt})>
      _responseCache = LinkedHashMap();
  final Map<String, Future<Map<String, dynamic>>> _inFlightQueries = {};

  static DateTime? _sharedRateLimitedUntil;
  static DateTime? _sharedLastPostCompletedAt;
  static int _sharedActiveRequests = 0;
  static final List<Completer<void>> _sharedConcurrencyQueue = [];

  @visibleForTesting
  static void resetSharedThrottleState() {
    _sharedRateLimitedUntil = null;
    _sharedLastPostCompletedAt = null;
    _sharedActiveRequests = 0;
    while (_sharedConcurrencyQueue.isNotEmpty) {
      final next = _sharedConcurrencyQueue.removeAt(0);
      if (!next.isCompleted) next.complete();
    }
  }

  static const int _maxCacheEntries = 60;

  static bool get _isFlutterTest =>
      !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

  AniListService({
    http.Client? client,
    Duration retryDelay = const Duration(milliseconds: 200),
    Duration cacheTtl = const Duration(minutes: 3),
    Duration? pacingGap,
    DateTime Function()? clock,
    int maxConcurrentRequests = 1,
    void Function(Duration)? onBackoff,
  })  : _client = client ?? DohHttpClient(),
        _retryDelay = retryDelay,
        _cacheTtl = cacheTtl,
        _pacingGap = pacingGap ??
            (_isFlutterTest
                ? Duration.zero
                : const Duration(milliseconds: 300)),
        _clock = clock ?? DateTime.now,
        _maxConcurrentRequests = maxConcurrentRequests < 1 ? 1 : maxConcurrentRequests,
        _onBackoff = onBackoff;

  void clearCache() {
    _responseCache.clear();
  }

  static Duration compute429Backoff(Map<String, String> headers, int attempt) {
    String? retryAfter;
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == 'retry-after') {
        retryAfter = entry.value.trim();
        break;
      }
    }
    final parsedSec = retryAfter != null ? int.tryParse(retryAfter) : null;
    if (parsedSec != null && parsedSec > 0) {
      return Duration(seconds: parsedSec.clamp(1, 3));
    }
    return Duration(milliseconds: 600 * (attempt + 1));
  }

  static String _buildCacheKey(String query, Map<String, dynamic> variables) {
    final normQuery = query.replaceAll(RegExp(r'\s+'), ' ').trim();
    final sortedKeys = variables.keys.toList()..sort();
    final canonicalVars = {for (final k in sortedKeys) k: variables[k]};
    return '$normQuery|${jsonEncode(canonicalVars)}';
  }

  Future<void> _acquireConcurrencySlot() async {
    if (_sharedActiveRequests < _maxConcurrentRequests) {
      _sharedActiveRequests++;
      return;
    }
    final c = Completer<void>();
    _sharedConcurrencyQueue.add(c);
    await c.future;
  }

  void _releaseConcurrencySlot() {
    if (_sharedConcurrencyQueue.isNotEmpty) {
      _sharedConcurrencyQueue.removeAt(0).complete();
      return;
    }
    if (_sharedActiveRequests > 0) {
      _sharedActiveRequests--;
    }
  }

  void _putCache(String key, Map<String, dynamic> data) {
    if (_cacheTtl <= Duration.zero) return;
    _responseCache.remove(key);
    _responseCache[key] = (data: data, expiresAt: _clock().add(_cacheTtl));
    while (_responseCache.length > _maxCacheEntries) {
      _responseCache.remove(_responseCache.keys.first);
    }
  }

  Future<Map<String, dynamic>> _postQuery(
    String query,
    Map<String, dynamic> variables, {
    bool forceRefresh = false,
  }) async {
    final key = _buildCacheKey(query, variables);
    if (!forceRefresh && _cacheTtl > Duration.zero) {
      final cached = _responseCache[key];
      if (cached != null) {
        if (_clock().isBefore(cached.expiresAt)) {
          return cached.data;
        }
        _responseCache.remove(key);
      }
    }

    if (!forceRefresh) {
      final existing = _inFlightQueries[key];
      if (existing != null) {
        return existing;
      }
    }

    final future = _executePostWithConcurrencyAndCooldown(query, variables, key);
    if (!forceRefresh) {
      _inFlightQueries[key] = future;
    }
    try {
      return await future;
    } finally {
      if (!forceRefresh && identical(_inFlightQueries[key], future)) {
        _inFlightQueries.remove(key);
      }
    }
  }

  Future<Map<String, dynamic>> _executePostWithConcurrencyAndCooldown(
    String query,
    Map<String, dynamic> variables,
    String cacheKey,
  ) async {
    await _acquireConcurrencySlot();
    try {
      const maxAttempts = 2;
      DateTime? localWaitedUntil;
      for (int attempt = 0; attempt < maxAttempts; attempt++) {
        final limitedUntil = _sharedRateLimitedUntil;
        if (limitedUntil != null &&
            (localWaitedUntil == null ||
                limitedUntil.isAfter(localWaitedUntil))) {
          var remaining = limitedUntil.difference(_clock());
          if (remaining > Duration.zero) {
            if (remaining > const Duration(seconds: 3)) {
              remaining = const Duration(seconds: 3);
            }
            _onBackoff?.call(remaining);
            if (_retryDelay > Duration.zero) {
              await Future.delayed(remaining);
            }
            localWaitedUntil = limitedUntil;
          }
        }

        try {
          if (attempt == 0 &&
              _retryDelay > Duration.zero &&
              _pacingGap > Duration.zero &&
              _sharedLastPostCompletedAt != null) {
            final elapsed = _clock().difference(_sharedLastPostCompletedAt!);
            if (elapsed >= Duration.zero && elapsed < _pacingGap) {
              await Future.delayed(_pacingGap - elapsed);
            }
          }

          final response = await _client.post(
            Uri.parse(_endpoint),
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'User-Agent':
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
            },
            body: jsonEncode({
              'query': query,
              'variables': variables,
            }),
          );
          _sharedLastPostCompletedAt = _clock();

          if (response.statusCode == 429) {
            final plannedWait = compute429Backoff(response.headers, attempt);
            final targetUntil = _clock().add(plannedWait);
            if (_sharedRateLimitedUntil == null ||
                targetUntil.isAfter(_sharedRateLimitedUntil!)) {
              _sharedRateLimitedUntil = targetUntil;
            }
            if (attempt + 1 < maxAttempts) {
              _onBackoff?.call(plannedWait);
              if (_retryDelay > Duration.zero && plannedWait > Duration.zero) {
                await Future.delayed(plannedWait);
              }
              localWaitedUntil = _sharedRateLimitedUntil;
              continue;
            }
          }

          final isTransient5xx = response.statusCode == 502 ||
              response.statusCode == 503 ||
              response.statusCode == 504;
          if (isTransient5xx && attempt + 1 < maxAttempts) {
            final plannedWait = _retryDelay * (attempt + 1);
            _onBackoff?.call(plannedWait);
            if (_retryDelay > Duration.zero && plannedWait > Duration.zero) {
              await Future.delayed(plannedWait);
            }
            continue;
          }

          if (response.statusCode != 200) {
            throw Exception(
                'AniList GraphQL error: ${response.statusCode} - ${decodeHttpBody(response)}');
          }

          final data = jsonDecode(decodeHttpBody(response)) as Map<String, dynamic>;
          if (data.containsKey('errors')) {
            final errors = data['errors'] as List<dynamic>;
            throw Exception('AniList error: ${errors.first['message']}');
          }
          final parsed = data['data'] as Map<String, dynamic>;
          _putCache(cacheKey, parsed);
          return parsed;
        } catch (e) {
          final canRetry = attempt + 1 < maxAttempts &&
              DohHttpClient.isRecoverableNetworkError(e);
          if (!canRetry) rethrow;
          final plannedWait = _retryDelay * (attempt + 1);
          _onBackoff?.call(plannedWait);
          if (_retryDelay > Duration.zero && plannedWait > Duration.zero) {
            await Future.delayed(plannedWait);
          }
        }
      }
      throw Exception('AniList request failed after retries.');
    } finally {
      _releaseConcurrencySlot();
    }
  }

  /// Fetches all 5 Home feeds in ONE single aliased GraphQL POST request
  /// to avoid cold-start burst 429 rate-limiting on AniList.
  Future<AniListHomeFeeds> getHomeFeeds({
    int perPage = 20,
    bool includeNsfw = false,
    DateTime? now,
    bool forceRefresh = false,
  }) async {
    final sy = currentSeasonAndYear(now: now);
    final refNow = now ?? DateTime.now();
    final theatricalStart = refNow.subtract(const Duration(days: 150));
    final theatricalCut = theatricalStart.year * 10000 +
        theatricalStart.month * 100 +
        theatricalStart.day;
    final adultFilter = includeNsfw ? '' : 'isAdult: false, ';

    final query = '''
      query (\$perPage: Int, \$season: MediaSeason, \$seasonYear: Int) {
        trending: Page(page: 1, perPage: \$perPage) {
          media(type: ANIME, ${adultFilter}sort: [TRENDING_DESC, POPULARITY_DESC]) {
            $_mediaQuery
          }
        }
        popularSeason: Page(page: 1, perPage: \$perPage) {
          media(type: ANIME, season: \$season, seasonYear: \$seasonYear, status_in: [RELEASING, FINISHED], ${adultFilter}sort: [POPULARITY_DESC]) {
            $_mediaQuery
          }
        }
        popularReleasing: Page(page: 1, perPage: \$perPage) {
          media(type: ANIME, status: RELEASING, ${adultFilter}sort: [TRENDING_DESC, POPULARITY_DESC]) {
            $_mediaQuery
          }
        }
        topRated: Page(page: 1, perPage: \$perPage) {
          media(type: ANIME, ${adultFilter}sort: [SCORE_DESC]) {
            $_mediaQuery
          }
        }
        upcomingNotReleased: Page(page: 1, perPage: \$perPage) {
          media(type: ANIME, status: NOT_YET_RELEASED, ${adultFilter}sort: [POPULARITY_DESC, START_DATE]) {
            $_mediaQuery
          }
        }
        upcomingTheatrical: Page(page: 1, perPage: 10) {
          media(type: ANIME, format: MOVIE, status_in: [FINISHED, RELEASING], startDate_greater: $theatricalCut, ${adultFilter}sort: [POPULARITY_DESC]) {
            $_mediaQuery
          }
        }
        recentSchedules1: Page(page: 1, perPage: 30) {
          airingSchedules(notYetAired: false, sort: [TIME_DESC]) {
            id
            episode
            airingAt
            media {
              $_mediaQuery
            }
          }
        }
        recentSchedules2: Page(page: 2, perPage: 30) {
          airingSchedules(notYetAired: false, sort: [TIME_DESC]) {
            id
            episode
            airingAt
            media {
              $_mediaQuery
            }
          }
        }
        recentMovies: Page(page: 1, perPage: 25) {
          media(type: ANIME, format: MOVIE, status_in: [FINISHED, RELEASING], startDate_greater: 20120101, startDate_lesser: $theatricalCut, ${adultFilter}sort: [START_DATE_DESC, POPULARITY_DESC]) {
            $_mediaQuery
          }
        }
      }
    ''';

    final data = await _postQuery(
      query,
      {
        'perPage': perPage,
        'season': sy.season,
        'seasonYear': sy.year,
      },
      forceRefresh: forceRefresh,
    );

    final fallbackPage = data['Page'] as Map<String, dynamic>?;
    List<Anime> parseStandardMedia(dynamic rawList) {
      final list = rawList as List<dynamic>? ?? const [];
      return list
          .whereType<Map<String, dynamic>>()
          .map(Anime.fromAniListJson)
          .where((a) =>
              (includeNsfw || !a.isNsfwContent) &&
              !a.isUpcoming &&
              !a.isInTheatricalWindow)
          .toList();
    }

    final trending = parseStandardMedia(
      (data['trending'] as Map<String, dynamic>?)?['media'] ?? fallbackPage?['media'],
    );
    final seasonList = parseStandardMedia(
      (data['popularSeason'] as Map<String, dynamic>?)?['media'] ?? fallbackPage?['media'],
    );
    final releasingList = parseStandardMedia(
      (data['popularReleasing'] as Map<String, dynamic>?)?['media'],
    );
    final seenPop = <int>{};
    final popularSeason = <Anime>[];
    for (final a in [...seasonList, ...releasingList]) {
      if (seenPop.add(a.id)) {
        popularSeason.add(a);
      }
    }

    final topRated = parseStandardMedia(
      (data['topRated'] as Map<String, dynamic>?)?['media'] ?? fallbackPage?['media'],
    );

    final upcomingPage = data['upcomingNotReleased'] as Map<String, dynamic>?;
    final upcomingRaw = (upcomingPage != null
            ? upcomingPage['media']
            : fallbackPage?['media']) as List<dynamic>? ??
        const [];
    final upcoming = upcomingRaw
        .whereType<Map<String, dynamic>>()
        .map(Anime.fromAniListJson)
        .where((a) =>
            (includeNsfw || !a.isNsfwContent) &&
            (upcomingPage != null || a.isUpcoming))
        .toList();
    final theatricalRaw =
        (data['upcomingTheatrical'] as Map<String, dynamic>?)?['media'] as List<dynamic>? ??
            const [];
    final seenUpcoming = upcoming.map((a) => a.id).toSet();
    for (final raw in theatricalRaw.whereType<Map<String, dynamic>>()) {
      final a = Anime.fromAniListJson(raw);
      if (!includeNsfw && a.isNsfwContent) continue;
      if ((a.isUpcoming || a.isInTheatricalWindow) && seenUpcoming.add(a.id)) {
        upcoming.add(a);
      }
    }

    final recentRaw = [
      ...(((data['recentSchedules1'] as Map<String, dynamic>?)?['airingSchedules'] ??
              fallbackPage?['airingSchedules']) as List<dynamic>? ??
          const []),
      ...((data['recentSchedules2'] as Map<String, dynamic>?)?['airingSchedules']
              as List<dynamic>? ??
          const []),
    ];
    final recentEpisodes = <AiringEpisodeItem>[];
    final seenRecentKeys = <String>{};
    for (final item in recentRaw.whereType<Map<String, dynamic>>()) {
      final mediaMap = item['media'] as Map<String, dynamic>?;
      if (mediaMap == null) continue;
      final anime = Anime.fromAniListJson(mediaMap);
      if (!includeNsfw && anime.isNsfwContent) continue;
      if (anime.isUpcoming || anime.isInTheatricalWindow) continue;
      final ep = item['episode'] as int? ?? 1;
      if (seenRecentKeys.add('${anime.id}_$ep')) {
        recentEpisodes.add(AiringEpisodeItem(
          id: item['id'] as int? ?? 0,
          episode: ep,
          airingAt: item['airingAt'] as int? ?? 0,
          anime: anime,
        ));
      }
    }

    final recentMoviesPage = data['recentMovies'] as Map<String, dynamic>?;
    final recentMoviesRaw =
        recentMoviesPage?['media'] as List<dynamic>? ?? const [];
    final recentMovies = recentMoviesRaw
        .whereType<Map<String, dynamic>>()
        .map(Anime.fromAniListJson)
        .where((a) {
          if (!includeNsfw && a.isNsfwContent) return false;
          if (a.displayTitle.isEmpty ||
              a.displayTitle.contains('(Title to be Announced)') ||
              a.title.contains('(Title to be Announced)')) {
            return false;
          }
          if (a.isUpcoming || a.isInTheatricalWindow) return false;
          return true;
        })
        .toList();

    return AniListHomeFeeds(
      trending: trending,
      popularSeason: popularSeason.take(perPage).toList(),
      topRated: topRated,
      upcoming: upcoming,
      recentEpisodes: recentEpisodes,
      recentMovies: recentMovies,
    );
  }

  Future<List<Anime>> getTrending({
    int page = 1,
    int perPage = 20,
    bool includeNsfw = false,
  }) async {
    final adultFilter = includeNsfw ? '' : 'isAdult: false, ';
    final query = '''
      query (\$page: Int, \$perPage: Int) {
        Page(page: \$page, perPage: \$perPage) {
          media(type: ANIME, ${adultFilter}sort: [TRENDING_DESC, POPULARITY_DESC]) {
            $_mediaQuery
          }
        }
      }
    ''';

    final data = await _postQuery(query, {'page': page, 'perPage': perPage});
    final list = data['Page']['media'] as List<dynamic>;
    return list
        .map((json) => Anime.fromAniListJson(json as Map<String, dynamic>))
        .where((a) =>
            (includeNsfw || !a.isNsfwContent) &&
            !a.isUpcoming &&
            !a.isInTheatricalWindow)
        .toList();
  }

  static ({String season, int year}) currentSeasonAndYear({DateTime? now}) {
    final dt = now ?? DateTime.now();
    final m = dt.month;
    final season = m <= 3
        ? 'WINTER'
        : m <= 6
            ? 'SPRING'
            : m <= 9
                ? 'SUMMER'
                : 'FALL';
    return (season: season, year: dt.year);
  }

  Future<List<Anime>> getPopularThisSeason({
    int page = 1,
    int perPage = 20,
    DateTime? now,
    bool includeNsfw = false,
  }) async {
    final sy = currentSeasonAndYear(now: now);
    final adultFilter = includeNsfw ? '' : 'isAdult: false, ';
    final seasonQuery = '''
      query (\$page: Int, \$perPage: Int, \$season: MediaSeason, \$seasonYear: Int) {
        Page(page: \$page, perPage: \$perPage) {
          media(type: ANIME, season: \$season, seasonYear: \$seasonYear, status_in: [RELEASING, FINISHED], ${adultFilter}sort: [POPULARITY_DESC]) {
            $_mediaQuery
          }
        }
      }
    ''';

    if (page > 1) {
      final data = await _postQuery(seasonQuery, {
        'page': page,
        'perPage': perPage,
        'season': sy.season,
        'seasonYear': sy.year,
      });
      final list = data['Page']['media'] as List<dynamic>;
      return list
          .map((json) => Anime.fromAniListJson(json as Map<String, dynamic>))
          .where((a) =>
              (includeNsfw || !a.isNsfwContent) &&
              !a.isUpcoming &&
              !a.isInTheatricalWindow)
          .toList();
    }

    final releasingQuery = '''
      query (\$perPage: Int) {
        Page(page: 1, perPage: \$perPage) {
          media(type: ANIME, status: RELEASING, ${adultFilter}sort: [TRENDING_DESC, POPULARITY_DESC]) {
            $_mediaQuery
          }
        }
      }
    ''';

    final results = await Future.wait([
      _postQuery(seasonQuery, {
        'page': 1,
        'perPage': perPage,
        'season': sy.season,
        'seasonYear': sy.year,
      }),
      _postQuery(releasingQuery, {'perPage': perPage}),
    ]);

    final seasonList = (results[0]['Page']['media'] as List<dynamic>)
        .map((j) => Anime.fromAniListJson(j as Map<String, dynamic>))
        .where((a) =>
            (includeNsfw || !a.isNsfwContent) &&
            !a.isUpcoming &&
            !a.isInTheatricalWindow)
        .toList();
    final releasingList = (results[1]['Page']['media'] as List<dynamic>)
        .map((j) => Anime.fromAniListJson(j as Map<String, dynamic>))
        .where((a) =>
            (includeNsfw || !a.isNsfwContent) &&
            !a.isUpcoming &&
            !a.isInTheatricalWindow)
        .toList();

    final seen = <int>{};
    final merged = <Anime>[];
    for (final a in [...seasonList, ...releasingList]) {
      if (seen.add(a.id)) {
        merged.add(a);
      }
    }
    return merged.take(perPage).toList();
  }

  Future<List<Anime>> getUpcoming({
    int page = 1,
    int perPage = 25,
    bool includeNsfw = false,
  }) async {
    final adultFilter = includeNsfw ? '' : 'isAdult: false, ';
    final now = DateTime.now();
    final theatricalStart = now.subtract(const Duration(days: 150));
    final theatricalCut = theatricalStart.year * 10000 +
        theatricalStart.month * 100 +
        theatricalStart.day;
    final query = '''
      query (\$page: Int, \$perPage: Int) {
        Page(page: \$page, perPage: \$perPage) {
          media(type: ANIME, status: NOT_YET_RELEASED, ${adultFilter}sort: [POPULARITY_DESC, START_DATE]) {
            $_mediaQuery
          }
        }
      }
    ''';
    final theatricalQuery = '''
      query (\$perPage: Int) {
        Page(page: 1, perPage: \$perPage) {
          media(type: ANIME, format: MOVIE, status_in: [FINISHED, RELEASING], startDate_greater: $theatricalCut, ${adultFilter}sort: [POPULARITY_DESC]) {
            $_mediaQuery
          }
        }
      }
    ''';
    final data = await _postQuery(query, {'page': page, 'perPage': perPage});
    final list = (data['Page']['media'] as List<dynamic>)
        .map((json) => Anime.fromAniListJson(json as Map<String, dynamic>))
        .where((a) => includeNsfw || !a.isNsfwContent)
        .toList();

    if (page == 1) {
      try {
        final tData = await _postQuery(theatricalQuery, {'perPage': 10});
        final tList = (tData['Page']['media'] as List<dynamic>)
            .map((j) => Anime.fromAniListJson(j as Map<String, dynamic>))
            .where((a) =>
                (includeNsfw || !a.isNsfwContent) &&
                (a.isUpcoming || a.isInTheatricalWindow))
            .toList();
        final seen = list.map((a) => a.id).toSet();
        for (final m in tList) {
          if (seen.add(m.id)) {
            list.add(m);
          }
        }
      } catch (_) {}
    }
    return list;
  }

  Future<List<Anime>> getTopRated({
    int page = 1,
    int perPage = 20,
    bool includeNsfw = false,
  }) async {
    final adultFilter = includeNsfw ? '' : 'isAdult: false, ';
    final query = '''
      query (\$page: Int, \$perPage: Int) {
        Page(page: \$page, perPage: \$perPage) {
          media(type: ANIME, ${adultFilter}sort: [SCORE_DESC]) {
            $_mediaQuery
          }
        }
      }
    ''';

    final data = await _postQuery(query, {'page': page, 'perPage': perPage});
    final list = data['Page']['media'] as List<dynamic>;
    return list
        .map((json) => Anime.fromAniListJson(json as Map<String, dynamic>))
        .where((a) =>
            (includeNsfw || !a.isNsfwContent) &&
            !a.isUpcoming &&
            !a.isInTheatricalWindow)
        .toList();
  }

  static const Set<String> _knownGenres = {
    'action', 'adventure', 'fantasy', 'comedy', 'romance',
    'sci-fi', 'supernatural', 'mystery', 'sports', 'drama',
    'horror', 'slice of life', 'thriller', 'psychological',
  };

  static const List<String> _compoundTokens = [
    'chan', 'kun', 'san', 'sama', 'piece', 'ball', 'note', 'slayer', 'punch',
    'man', 'clover', 'kaisen', 'tail', 'moon', 'gate', 'hero', 'academia',
    'land', 'saga', 'lock', 'metal', 'titan', 'ghoul', 'basket', 'soul',
    'force', 'world', 'zero', 'life', 'girl', 'boy', 'king', 'queen',
    'blade', 'sword', 'witch', 'hunter', 'knight', 'heart', 'star', 'love',
    'game', 'days', 'time', 'house', 'school', 'high', 'online', 'geass',
    'stone', 'trigger', 'train', 'castle', 'final', 'shippuden', 'boruto',
  ];

  String? _splitCompoundQuery(String input) {
    final lower = input.toLowerCase();
    for (final tok in _compoundTokens) {
      final idx = lower.indexOf(tok);
      if (idx > 1 && idx + tok.length == lower.length) {
        return '${input.substring(0, idx)} ${input.substring(idx)}';
      }
      if (lower.startsWith(tok) && lower.length > tok.length + 1) {
        return '${input.substring(0, tok.length)} ${input.substring(tok.length)}';
      }
    }
    return null;
  }

  Future<List<Anime>> search(
    String keyword, {
    int page = 1,
    int perPage = 25,
    bool includeNsfw = false,
  }) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) return [];

    final adultFilter = includeNsfw ? '' : 'isAdult: false, ';
    final query = '''
      query (\$search: String, \$page: Int, \$perPage: Int) {
        Page(page: \$page, perPage: \$perPage) {
          media(type: ANIME, ${adultFilter}search: \$search, sort: [SEARCH_MATCH, POPULARITY_DESC]) {
            $_mediaQuery
          }
        }
      }
    ''';

    Future<List<Anime>> runQuery(String q) async {
      final data = await _postQuery(
          query, {'search': q, 'page': page, 'perPage': perPage});
      final list = data['Page']['media'] as List<dynamic>;
      return list
          .map((json) => Anime.fromAniListJson(json as Map<String, dynamic>))
          .where((a) => includeNsfw || !a.isNsfwContent)
          .toList();
    }

    var results = await runQuery(trimmed);

    // If user typed a merged word without spaces (e.g. "shinchan", "onepiece") and AniList returned few matches,
    // also query a split variant (e.g. "shin chan", "one piece") so main TV series are included.
    if (page == 1 &&
        !trimmed.contains(' ') &&
        trimmed.length >= 6 &&
        results.length < 6 &&
        !_knownGenres.contains(trimmed.toLowerCase())) {
      final split = _splitCompoundQuery(trimmed);
      if (split != null && split.toLowerCase() != trimmed.toLowerCase()) {
        try {
          final extra = await runQuery(split);
          final seenIds = results.map((a) => a.id).toSet();
          for (final item in extra) {
            if (seenIds.add(item.id)) {
              results.add(item);
            }
          }
        } catch (_) {}
      }
    }

    // If it's a genre search chip, return all non-adult matches directly
    if (_knownGenres.contains(trimmed.toLowerCase())) {
      return results;
    }

    // Filter out non-related fuzzy/description-only matches while keeping
    // main TV series and all genuine title matches ranked at the top.
    final filtered = SearchRelevanceHelper.filterAndRank<Anime>(
      results,
      trimmed,
      (a) => [a.englishTitle, a.title, a.nativeTitle],
      extraBoost: (a) => a.format.toUpperCase() == 'TV' ? 5 : 0,
    );
    return filtered;
  }

  Future<List<AiringEpisodeItem>> getRecentlyReleasedEpisodes({
    int page = 1,
    int perPage = 30,
    bool fetchMultiplePages = true,
    bool includeNsfw = false,
  }) async {
    const query = '''
      query (\$page: Int, \$perPage: Int) {
        Page(page: \$page, perPage: \$perPage) {
          airingSchedules(notYetAired: false, sort: [TIME_DESC]) {
            id
            episode
            airingAt
            media {
              $_mediaQuery
            }
          }
        }
      }
    ''';

    try {
      final pageFutures = (page == 1 && fetchMultiplePages)
          ? [
              _postQuery(query, {'page': 1, 'perPage': perPage}),
              _postQuery(query, {'page': 2, 'perPage': perPage}),
            ]
          : [_postQuery(query, {'page': page, 'perPage': perPage})];

      final pagesData = await Future.wait(pageFutures);
      final result = <AiringEpisodeItem>[];
      final seenKeys = <String>{};
      for (final data in pagesData) {
        final list = (data['Page']?['airingSchedules'] as List<dynamic>?) ?? [];
        for (final item in list) {
          if (item is! Map<String, dynamic>) continue;
          final mediaMap = item['media'] as Map<String, dynamic>?;
          if (mediaMap == null) continue;
          final anime = Anime.fromAniListJson(mediaMap);
          if (!includeNsfw && anime.isNsfwContent) continue;
          // Exclude unreleased and newly premiered theatrical-only movies from Latest feed;
          // they belong in Upcoming / Not Released until streaming/digital release.
          if (anime.isUpcoming || anime.isInTheatricalWindow) continue;
          final ep = item['episode'] as int? ?? 1;
          if (seenKeys.add('${anime.id}_$ep')) {
            result.add(AiringEpisodeItem(
              id: item['id'] as int? ?? 0,
              episode: ep,
              airingAt: item['airingAt'] as int? ?? 0,
              anime: anime,
            ));
          }
        }
      }
      return result;
    } catch (_) {
      return [];
    }
  }

  /// Fetch chronological aired episodes across ALL subscribed anime (`mediaId_in`),
  /// supporting infinite scroll pagination across weeks/months/years.
  Future<List<AiringEpisodeItem>> getSubscribedEpisodes(
    List<int> mediaIds, {
    int page = 1,
    int perPage = 30,
    bool descending = true,
    bool includeNsfw = false,
  }) async {
    if (mediaIds.isEmpty) return const [];
    final sortOrder = descending ? 'TIME_DESC' : 'TIME_ASC';
    final query = '''
      query (\$page: Int, \$perPage: Int, \$ids: [Int]) {
        Page(page: \$page, perPage: \$perPage) {
          airingSchedules(mediaId_in: \$ids, notYetAired: false, sort: [$sortOrder]) {
            id
            episode
            airingAt
            media {
              $_mediaQuery
            }
          }
        }
      }
    ''';

    try {
      final data = await _postQuery(query, {
        'page': page,
        'perPage': perPage,
        'ids': mediaIds,
      });
      final list = (data['Page']?['airingSchedules'] as List<dynamic>?) ?? [];
      final result = <AiringEpisodeItem>[];
      final seenKeys = <String>{};
      for (final item in list.whereType<Map<String, dynamic>>()) {
        final mediaMap = item['media'] as Map<String, dynamic>?;
        if (mediaMap == null) continue;
        final anime = Anime.fromAniListJson(mediaMap);
        if (!includeNsfw && anime.isNsfwContent) continue;
        final ep = item['episode'] as int? ?? 1;
        if (seenKeys.add('${anime.id}_$ep')) {
          result.add(AiringEpisodeItem(
            id: item['id'] as int? ?? 0,
            episode: ep,
            airingAt: item['airingAt'] as int? ?? 0,
            anime: anime,
          ));
        }
      }
      return result;
    } catch (_) {
      return [];
    }
  }

  /// Public Jikan v4 fallback for Anime Movies when AniList rate-limits (HTTP 429).
  Future<List<Anime>> getMoviesFromJikan({
    int page = 1,
    int perPage = 25,
    String? search,
    String category = 'recent',
    bool includeNsfw = false,
  }) async {
    final trimmed = search?.trim() ?? '';
    final params = <String, String>{
      'type': 'movie',
      'page': '$page',
      'limit': '${perPage.clamp(1, 25)}',
      if (!includeNsfw) 'sfw': 'true',
    };
    if (trimmed.isNotEmpty) {
      params['q'] = trimmed;
    } else if (category == 'popular') {
      params['order_by'] = 'popularity';
    } else if (category == 'upcoming') {
      params['status'] = 'upcoming';
    } else {
      params['order_by'] = 'start_date';
      params['sort'] = 'desc';
    }

    final uri = Uri.https('api.jikan.moe', '/v4/anime', params);
    final res = await _client
        .get(uri, headers: const {'Accept': 'application/json'})
        .timeout(const Duration(seconds: 4));
    if (res.statusCode != 200) {
      throw Exception('Jikan v4 HTTP ${res.statusCode}');
    }
    final decoded = jsonDecode(decodeHttpBody(res)) as Map<String, dynamic>;
    final rawList = (decoded['data'] as List<dynamic>?) ?? const [];
    final out = rawList
        .whereType<Map<String, dynamic>>()
        .map(Anime.fromJikanJson)
        .where((a) {
          if (!includeNsfw && a.isNsfwContent) return false;
          if (a.displayTitle.isEmpty) return false;
          if (trimmed.isEmpty && category != 'upcoming' && a.isUpcoming) {
            return false;
          }
          return true;
        })
        .toList();
    if (trimmed.isNotEmpty) {
      return SearchRelevanceHelper.filterAndRank<Anime>(
        out,
        trimmed,
        (a) => [a.englishTitle, a.title, a.nativeTitle],
      );
    }
    return out;
  }

  /// Fetch Anime Movies with tab categories ('recent', 'popular', 'upcoming') and search filter
  Future<List<Anime>> getMovies({
    int page = 1,
    int perPage = 25,
    String? search,
    String category = 'recent',
    bool includeNsfw = false,
    bool forceRefresh = false,
  }) async {
    final hasSearch = search != null && search.trim().isNotEmpty;
    final now = DateTime.now();
    final digitalReadyCutoff = now.subtract(const Duration(days: 150));
    final cutoffDateNum = digitalReadyCutoff.year * 10000 +
        digitalReadyCutoff.month * 100 +
        digitalReadyCutoff.day;
    final adultFilter = includeNsfw ? '' : 'isAdult: false, ';

    String filterParams;
    if (hasSearch) {
      filterParams = 'type: ANIME, format: MOVIE, ${adultFilter}search: \$search, sort: [SEARCH_MATCH, POPULARITY_DESC]';
    } else if (category == 'popular') {
      filterParams = 'type: ANIME, format: MOVIE, status_in: [FINISHED, RELEASING], startDate_lesser: $cutoffDateNum, ${adultFilter}sort: [POPULARITY_DESC]';
    } else if (category == 'upcoming') {
      filterParams = 'type: ANIME, format: MOVIE, status: NOT_YET_RELEASED, ${adultFilter}sort: [POPULARITY_DESC, START_DATE]';
    } else {
      filterParams = 'type: ANIME, format: MOVIE, status_in: [FINISHED, RELEASING], startDate_greater: 20120101, startDate_lesser: $cutoffDateNum, ${adultFilter}sort: [START_DATE_DESC, POPULARITY_DESC]';
    }

    final query = '''
      query (\$page: Int, \$perPage: Int${hasSearch ? ', \$search: String' : ''}) {
        Page(page: \$page, perPage: \$perPage) {
          media($filterParams) {
            $_mediaQuery
          }
        }
      }
    ''';

    final variables = <String, dynamic>{'page': page, 'perPage': perPage};
    if (hasSearch) {
      variables['search'] = search.trim();
    }

    final Map<String, dynamic> data;
    try {
      data = await _postQuery(query, variables, forceRefresh: forceRefresh);
    } catch (e) {
      final msg = e.toString().toLowerCase();
      final isRateLimited =
          msg.contains('429') || msg.contains('too many requests');
      if (isRateLimited) {
        try {
          return await getMoviesFromJikan(
            page: page,
            perPage: perPage,
            search: search,
            category: category,
            includeNsfw: includeNsfw,
          );
        } catch (_) {
          // If Jikan also fails, rethrow the original AniList 429 error cleanly.
        }
      }
      rethrow;
    }
    final list = (data['Page']?['media'] as List<dynamic>?) ?? [];
    final movies = list
        .map((json) => Anime.fromAniListJson(json as Map<String, dynamic>))
        .where((a) {
          if (!includeNsfw && a.isNsfwContent) return false;
          if (a.displayTitle.isEmpty ||
              a.displayTitle.contains('(Title to be Announced)') ||
              a.title.contains('(Title to be Announced)')) {
            return false;
          }
          if (!hasSearch && category != 'upcoming') {
            if (a.isUpcoming || a.isInTheatricalWindow) return false;
          }
          return true;
        })
        .toList();

    // Include newly-premiered theatrical-window movies in Movies -> Upcoming cleanly
    if (!hasSearch && category == 'upcoming' && page == 1) {
      try {
        final theatricalQuery = '''
          query (\$perPage: Int) {
            Page(page: 1, perPage: \$perPage) {
              media(type: ANIME, format: MOVIE, status_in: [FINISHED, RELEASING], startDate_greater: $cutoffDateNum, ${adultFilter}sort: [START_DATE_DESC, POPULARITY_DESC]) {
                $_mediaQuery
              }
            }
          }
        ''';
        final tData = await _postQuery(theatricalQuery, {'perPage': 12});
        final tList = (tData['Page']?['media'] as List<dynamic>?) ?? const [];
        final seenIds = movies.map((m) => m.id).toSet();
        for (final raw in tList.whereType<Map<String, dynamic>>()) {
          final m = Anime.fromAniListJson(raw);
          if (!includeNsfw && m.isNsfwContent) continue;
          if ((m.isUpcoming || m.isInTheatricalWindow) && seenIds.add(m.id)) {
            movies.add(m);
          }
        }
      } catch (_) {}
    }
    if (hasSearch) {
      return SearchRelevanceHelper.filterAndRank<Anime>(
        movies,
        search.trim(),
        (a) => [a.englishTitle, a.title, a.nativeTitle],
      );
    }
    return movies;
  }

  static const String _detailExtraFields = '''
    tags {
      name
      isMediaSpoiler
    }
    streamingEpisodes {
      title
      thumbnail
    }
    characters(sort: [ROLE, RELEVANCE], perPage: 12) {
      edges {
        role
        voiceActors(sort: [RELEVANCE, ID]) {
          id
          name {
            full
            native
          }
          languageV2
          image {
            medium
          }
        }
        node {
          id
          name {
            full
            native
          }
          image {
            large
          }
        }
      }
    }
  ''';

  Future<Anime?> getDetails(int id, {bool expandFranchise = true}) async {
    const query = '''
      query (\$id: Int) {
        Media(id: \$id, type: ANIME) {
          $_mediaQuery
          $_detailExtraFields
        }
      }
    ''';

    try {
      final data = await _postQuery(query, {'id': id});
      if (data['Media'] == null) return null;
      final baseAnime = Anime.fromAniListJson(data['Media'] as Map<String, dynamic>);

      if (expandFranchise) {
        final franchiseRelations = await fetchFullFranchise(baseAnime);
        if (franchiseRelations.isNotEmpty) {
          return baseAnime.copyWith(relations: franchiseRelations);
        }
      }
      return baseAnime;
    } catch (_) {
      return null;
    }
  }

  /// Recursively walks the PREQUEL and SEQUEL graph to fetch the entire franchise timeline
  Future<List<AnimeRelation>> fetchFullFranchise(Anime baseAnime) async {
    final visited = <int>{baseAnime.id};
    final discoveredRelations = <int, AnimeRelation>{};

    for (final rel in baseAnime.relations) {
      if (rel.isValidAnime) {
        discoveredRelations[rel.id] = rel;
      }
    }

    final queue = <int>[];
    for (final rel in baseAnime.relations) {
      final r = rel.relationType.toUpperCase();
      if ((r == 'PREQUEL' ||
              r == 'SEQUEL' ||
              r == 'PARENT' ||
              r == 'SIDE_STORY' ||
              r == 'ALTERNATIVE') &&
          rel.isValidAnime) {
        queue.add(rel.id);
        visited.add(rel.id);
      }
    }

    int steps = 0;
    while (queue.isNotEmpty && steps < 16) {
      steps++;
      final currentId = queue.removeAt(0);

      const compactQuery = '''
        query (\$id: Int) {
          Media(id: \$id, type: ANIME) {
            relations {
              edges {
                relationType
                node {
                  id
                  idMal
                  title {
                    romaji
                    english
                    native
                  }
                  format
                  status
                  episodes
                  seasonYear
                  averageScore
                  coverImage {
                    large
                    medium
                  }
                }
              }
            }
          }
        }
      ''';

      try {
        final data = await _postQuery(compactQuery, {'id': currentId});
        final media = data['Media'] as Map<String, dynamic>?;
        if (media == null) continue;
        final edges = (media['relations']?['edges'] as List<dynamic>?) ?? [];

        for (final edge in edges) {
          final edgeMap = edge as Map<String, dynamic>;
          final relType = edgeMap['relationType'] as String? ?? '';
          final node = edgeMap['node'] as Map<String, dynamic>?;
          if (node == null) continue;
          final nodeId = node['id'] as int? ?? 0;
          if (nodeId == 0) continue;

          final relation = AnimeRelation.fromJson(edgeMap);
          if (!relation.isValidAnime) continue;

          if (!discoveredRelations.containsKey(nodeId) && nodeId != baseAnime.id) {
            discoveredRelations[nodeId] = relation;
          }

          final r = relType.toUpperCase();
          if ((r == 'PREQUEL' || r == 'SEQUEL' || r == 'PARENT') && !visited.contains(nodeId)) {
            visited.add(nodeId);
            queue.add(nodeId);
          }
        }
      } catch (_) {}
    }

    return discoveredRelations.values.toList();
  }

  static List<String> _buildAuthorVariants(String raw) {
    final trimmed = raw.trim();
    final spaced = trimmed
        .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]} ${m[2]}')
        .replaceAll(RegExp(r'[,/]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final tokens = spaced
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    final reversed = tokens.length == 2 ? '${tokens[1]} ${tokens[0]}' : '';
    final folded = MangaDeduplicator.foldAuthorRomanization(spaced)
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final collapsed = spaced.replaceAll(RegExp(r'\s+'), '');

    final out = <String>{
      if (spaced.isNotEmpty) spaced,
      if (trimmed.isNotEmpty) trimmed,
      if (reversed.isNotEmpty) reversed,
      if (folded.isNotEmpty && folded.toLowerCase() != spaced.toLowerCase()) folded,
      if (collapsed.isNotEmpty) collapsed,
    };
    return out.toList();
  }

  /// Public AniList GraphQL `Staff(search: $name)` lookup returning
  /// `name { full, native, alternative }`, `staffMedia(type: MANGA)` titles/synonyms,
  /// and parsed [MangaSummary] works.
  Future<AniListStaffLookup?> fetchStaffByName(
    String name, {
    bool includeNsfw = false,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return null;
    const staffQuery = '''
      query (\$search: String) {
        Staff(search: \$search) {
          name { full native alternative }
          staffMedia(type: MANGA, sort: [POPULARITY_DESC], perPage: 50) {
            nodes {
              id
              idMal
              isAdult
              format
              status
              chapters
              countryOfOrigin
              startDate { year }
              averageScore
              title { romaji english native }
              synonyms
              coverImage { large medium }
            }
          }
        }
      }
    ''';

    final variants = _buildAuthorVariants(trimmed);
    for (final variant in variants) {
      try {
        final data = await _postQuery(staffQuery, {'search': variant});
        final staff = data['Staff'] as Map<String, dynamic>?;
        if (staff == null) continue;
        final nameObj = staff['name'] as Map<String, dynamic>? ?? const {};
        final staffName = (nameObj['full'] ?? '').toString().trim();
        final nativeName = (nameObj['native'] ?? '').toString().trim();
        final altNames = <String>[
          for (final alt in (nameObj['alternative'] as List<dynamic>? ?? const []))
            if (alt.toString().trim().isNotEmpty) alt.toString().trim(),
        ];
        final candidateNames = <String>[
          if (staffName.isNotEmpty) staffName,
          if (nativeName.isNotEmpty) nativeName,
          ...altNames,
        ];
        if (!MangaDeduplicator.authorMatchesAnyAlias(variants, candidateNames)) {
          continue;
        }
        final resolvedAuthorName = staffName.isNotEmpty ? staffName : trimmed;
        final nodes = (staff['staffMedia']?['nodes'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>();
        final out = <MangaSummary>[];
        final mediaTitles = <String>{};
        final seen = <String>{};
        for (final node in nodes) {
          final isAdult = node['isAdult'] == true;
          if (!includeNsfw && isAdult) continue;
          final tObj = node['title'] as Map<String, dynamic>? ?? const {};
          final eng = (tObj['english'] ?? '').toString().trim();
          final rom = (tObj['romaji'] ?? '').toString().trim();
          final nat = (tObj['native'] ?? '').toString().trim();
          if (eng.isNotEmpty) mediaTitles.add(eng);
          if (rom.isNotEmpty) mediaTitles.add(rom);
          if (nat.isNotEmpty) mediaTitles.add(nat);
          final synonyms = <String>[
            for (final syn in (node['synonyms'] as List<dynamic>? ?? const []))
              if (syn.toString().trim().isNotEmpty) syn.toString().trim(),
          ];
          mediaTitles.addAll(synonyms);

          final title = eng.isNotEmpty ? eng : (rom.isNotEmpty ? rom : nat);
          if (title.isEmpty || !seen.add('${node['id']}')) continue;

          final fmt = (node['format'] ?? '').toString().toUpperCase();
          final country = (node['countryOfOrigin'] ?? '').toString().toUpperCase();
          final mangaType = fmt.contains('NOVEL')
              ? 'novel'
              : (country == 'KR' ? 'manhwa' : (country == 'CN' ? 'manhua' : 'manga'));
          final cov = (node['coverImage']?['large'] ?? node['coverImage']?['medium'] ?? '')
              .toString()
              .trim();
          final score = (node['averageScore'] as num?)?.toDouble();
          final chCount = (node['chapters'] as num?)?.toInt();
          final alId = (node['id'] as num?)?.toInt();

          out.add(MangaSummary(
            id: 'al_${node['id']}',
            title: title,
            url: 'https://anilist.co/manga/${node['id']}',
            coverImage: cov,
            latestChapter: chCount != null ? '$chCount Chapters' : (node['status'] ?? '').toString(),
            status: (node['status'] ?? 'Unknown').toString(),
            source: 'anilist_author',
            altTitles: [
              if (rom.isNotEmpty && rom != title) rom,
              if (nat.isNotEmpty && nat != title) nat,
              for (final syn in synonyms)
                if (syn != title) syn,
            ],
            authors: [resolvedAuthorName],
            type: mangaType,
            year: (node['startDate']?['year'] as num?)?.toInt(),
            rating: score != null && score > 0 ? double.parse((score / 10).toStringAsFixed(1)) : null,
            anilistId: alId,
            malId: (node['idMal'] as num?)?.toInt(),
            isNsfw: isAdult,
          ));
        }
        return AniListStaffLookup(
          fullName: staffName.isNotEmpty ? staffName : null,
          nativeName: nativeName.isNotEmpty ? nativeName : null,
          alternativeNames: altNames,
          mediaTitles: mediaTitles.toList(),
          works: out,
        );
      } catch (_) {}
    }
    return null;
  }

  /// Resolve alternate titles, romaji/english forms, and author works for manga search fallback.
  Future<List<String>> searchMangaAliases(String query, {bool byAuthor = false}) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    final titles = <String>{};

    try {
      if (byAuthor) {
        final staff = await fetchStaffByName(trimmed);
        if (staff != null) {
          return staff.mediaTitles;
        }
        return const [];
      }

      const mangaQuery = '''
        query (\$search: String) {
          Page(page: 1, perPage: 6) {
            media(type: MANGA, isAdult: false, search: \$search, sort: [SEARCH_MATCH, POPULARITY_DESC]) {
              title { romaji english }
              synonyms
            }
          }
        }
      ''';
      final data = await _postQuery(mangaQuery, {'search': trimmed});
      final media = (data['Page']?['media'] as List<dynamic>?) ?? const [];
      for (final m in media.whereType<Map<String, dynamic>>()) {
        final t = m['title'] as Map<String, dynamic>?;
        final r = t?['romaji'] as String?;
        final e = t?['english'] as String?;
        if (r != null && r.isNotEmpty) titles.add(r);
        if (e != null && e.isNotEmpty) titles.add(e);
        for (final syn in (m['synonyms'] as List<dynamic>? ?? const [])) {
          final s = syn.toString().trim();
          if (s.isNotEmpty && s.runes.every((c) => c < 256)) {
            titles.add(s);
          }
        }
      }
    } catch (_) {}
    return titles.toList();
  }

  /// Returns ALL works (up to 50) by a mangaka / light novel author from AniList Staff.
  Future<List<MangaSummary>> searchMangaByAuthorWorks(
    String authorQuery, {
    bool includeNsfw = false,
  }) async {
    final staff = await fetchStaffByName(authorQuery, includeNsfw: includeNsfw);
    return staff?.works ?? const [];
  }

  /// Fetch public AniList user list entries (`ANIME` or `MANGA`) for bookmark migration.
  Future<List<Map<String, dynamic>>> fetchUserMediaList(
    String username, {
    required String type,
  }) async {
    final trimmed = username.trim();
    if (trimmed.isEmpty) return const [];

    final mediaFields = type == 'ANIME'
        ? _mediaQuery
        : '''
            id
            idMal
            title { romaji english native }
            synonyms
            format
            status
            chapters
            averageScore
            coverImage { extraLarge large medium }
            startDate { year }
          ''';

    final query = '''
      query (\$userName: String, \$type: MediaType) {
        MediaListCollection(userName: \$userName, type: \$type) {
          lists {
            name
            entries {
              status
              media {
                $mediaFields
              }
            }
          }
        }
      }
    ''';

    final data = await _postQuery(query, {'userName': trimmed, 'type': type});
    final lists = (data['MediaListCollection']?['lists'] as List<dynamic>?) ?? const [];
    final out = <Map<String, dynamic>>[];
    final seenIds = <int>{};
    for (final grp in lists.whereType<Map<String, dynamic>>()) {
      for (final entry in (grp['entries'] as List<dynamic>? ?? const [])) {
        if (entry is! Map<String, dynamic>) continue;
        final media = entry['media'] as Map<String, dynamic>?;
        if (media == null) continue;
        final id = media['id'] as int? ?? 0;
        if (id != 0 && seenIds.add(id)) {
          out.add(media);
        }
      }
    }
    return out;
  }

  /// Resolves a high-res Manga/Novel cover artwork URL from AniList by title.
  Future<String?> fetchMangaCover(String title) async {
    final trimmed = title.trim();
    if (trimmed.isEmpty) return null;
    const query = '''
      query (\$search: String) {
        Media(type: MANGA, search: \$search, sort: [SEARCH_MATCH, POPULARITY_DESC]) {
          coverImage { extraLarge large medium }
        }
      }
    ''';
    try {
      final data = await _postQuery(query, {'search': trimmed});
      final c = data['Media']?['coverImage'] as Map<String, dynamic>?;
      final url = (c?['extraLarge'] ?? c?['large'] ?? c?['medium'] ?? '').toString().trim();
      return url.isNotEmpty ? url : null;
    } catch (_) {
      return null;
    }
  }

  /// Resolves Manga/Novel author/creator names from AniList Staff by title.
  Future<List<String>> fetchMangaAuthors(String title) async {
    final trimmed = title.trim();
    if (trimmed.isEmpty) return const [];
    const query = '''
      query (\$search: String) {
        Media(type: MANGA, search: \$search, sort: [SEARCH_MATCH, POPULARITY_DESC]) {
          staff(perPage: 6) {
            edges {
              role
              node { name { full } }
            }
          }
        }
      }
    ''';
    try {
      final data = await _postQuery(query, {'search': trimmed});
      final edges = (data['Media']?['staff']?['edges'] as List<dynamic>?) ?? const [];
      final out = <String>[];
      final seen = <String>{};
      for (final edge in edges.whereType<Map<String, dynamic>>()) {
        final role = (edge['role'] ?? '').toString().toLowerCase();
        if (role.isNotEmpty &&
            !role.contains('story') &&
            !role.contains('art') &&
            !role.contains('original') &&
            !role.contains('author')) {
          continue;
        }
        final name = (edge['node']?['name']?['full'] ?? '').toString().trim();
        if (name.isNotEmpty && seen.add(name.toLowerCase())) {
          out.add(name);
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }
}
