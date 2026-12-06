import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Fetches and caches MyAnimeList (MAL) community ratings for Anime & Manga
/// directly from myanimelist.net so users can compare AniList vs MAL scores.
class MalScoreService extends ChangeNotifier {
  MalScoreService._();
  static final MalScoreService instance = MalScoreService._();

  static const String _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

  final http.Client _client = http.Client();
  final Map<String, double?> _cache = {};
  final Set<String> _inFlight = {};
  int _activeRequests = 0;
  static const int _maxConcurrent = 3;
  final List<Completer<void>> _queue = [];

  static String _key(String kind, int malId) => '$kind:$malId';

  double? getCachedAnimeScore(int? malId) {
    if (malId == null || malId <= 0) return null;
    return _cache[_key('anime', malId)];
  }

  double? getCachedMangaScore(int? malId) {
    if (malId == null || malId <= 0) return null;
    return _cache[_key('manga', malId)];
  }

  /// Parses MAL score from MAL anime/manga HTML page.
  static double? parseScoreFromHtml(String html) {
    final m = RegExp(
      r'class="score-label[^"]*"[^>]*>\s*([0-9]+(?:\.[0-9]+)?)\s*<',
      caseSensitive: false,
    ).firstMatch(html);
    if (m != null) {
      return double.tryParse(m.group(1)!);
    }
    final schemaMatch = RegExp(
      r'"ratingValue"\s*:\s*"?([0-9]+(?:\.[0-9]+)?)"?',
    ).firstMatch(html);
    if (schemaMatch != null) {
      return double.tryParse(schemaMatch.group(1)!);
    }
    return null;
  }

  Future<T> _withPermit<T>(Future<T> Function() fn) async {
    if (_activeRequests >= _maxConcurrent) {
      final c = Completer<void>();
      _queue.add(c);
      await c.future;
    }
    _activeRequests++;
    try {
      return await fn();
    } finally {
      _activeRequests--;
      if (_queue.isNotEmpty) {
        _queue.removeAt(0).complete();
      }
    }
  }

  /// Fetch MAL score (cached) for `kind` = `'anime'` or `'manga'` by MAL ID.
  Future<double?> fetchScore({
    required String kind,
    required int malId,
    http.Client? client,
  }) async {
    if (malId <= 0) return null;
    final k = _key(kind, malId);
    if (_cache.containsKey(k)) return _cache[k];
    if (_inFlight.contains(k)) return null;

    _inFlight.add(k);
    try {
      final score = await _withPermit(() async {
        final httpClient = client ?? _client;
        final res = await httpClient
            .get(
              Uri.parse('https://myanimelist.net/$kind/$malId'),
              headers: const {'User-Agent': _ua},
            )
            .timeout(const Duration(seconds: 7));
        if (res.statusCode == 200) {
          return parseScoreFromHtml(res.body);
        }
        return null;
      });
      _cache[k] = score;
      if (score != null) notifyListeners();
      return score;
    } catch (_) {
      _cache[k] = null;
      return null;
    } finally {
      _inFlight.remove(k);
    }
  }

  /// Resolve MAL ID by title via MAL prefix JSON and return MAL score if needed.
  Future<({int? malId, double? score})> lookupByTitle({
    required String kind,
    required String title,
    http.Client? client,
  }) async {
    final trimmed = title.trim();
    if (trimmed.isEmpty) return (malId: null, score: null);
    final cacheKey = 'search:$kind:${trimmed.toLowerCase()}';
    if (_cache.containsKey(cacheKey)) {
      return (malId: null, score: _cache[cacheKey]);
    }
    try {
      final httpClient = client ?? _client;
      final url =
          'https://myanimelist.net/search/prefix.json?type=$kind&keyword=${Uri.encodeQueryComponent(trimmed)}&v=1';
      final res = await httpClient
          .get(Uri.parse(url), headers: const {'User-Agent': _ua})
          .timeout(const Duration(seconds: 6));
      if (res.statusCode == 200) {
        final json = jsonDecode(res.body) as Map<String, dynamic>;
        final cats = json['categories'] as List<dynamic>? ?? const [];
        for (final cat in cats.whereType<Map<String, dynamic>>()) {
          final items = cat['items'] as List<dynamic>? ?? const [];
          if (items.isNotEmpty && items.first is Map<String, dynamic>) {
            final first = items.first as Map<String, dynamic>;
            final id = first['id'] as int?;
            final payload = first['payload'] as Map<String, dynamic>?;
            final payloadScore = double.tryParse(payload?['score']?.toString() ?? '');
            if (payloadScore != null && payloadScore > 0) {
              _cache[cacheKey] = payloadScore;
              if (id != null) _cache[_key(kind, id)] = payloadScore;
              notifyListeners();
              return (malId: id, score: payloadScore);
            }
            if (id != null) {
              final s = await fetchScore(kind: kind, malId: id, client: httpClient);
              _cache[cacheKey] = s;
              return (malId: id, score: s);
            }
          }
        }
      }
    } catch (_) {}
    _cache[cacheKey] = null;
    return (malId: null, score: null);
  }

  double? getCachedKitsuScore(String kind, String title) {
    final trimmed = title.trim().toLowerCase();
    if (trimmed.isEmpty) return null;
    return _cache['kitsu:$kind:$trimmed'];
  }

  /// Parses Kitsu API JSON (`data[0].attributes.averageRating` 0-100 -> 0-10 scale).
  static double? parseKitsuRating(Map<String, dynamic> json) {
    final list = json['data'] as List<dynamic>? ?? const [];
    if (list.isEmpty || list.first is! Map<String, dynamic>) return null;
    final attrs = (list.first as Map<String, dynamic>)['attributes'] as Map<String, dynamic>?;
    final raw = attrs?['averageRating']?.toString();
    final pct = raw != null ? double.tryParse(raw) : null;
    if (pct == null || pct <= 0) return null;
    return (pct / 10.0);
  }

  /// Fetch and cache Kitsu community rating (`0-10` scale) for `kind` = `'anime'` or `'manga'`.
  Future<double?> fetchKitsuScore({
    required String kind,
    required String title,
    http.Client? client,
  }) async {
    final trimmed = title.trim();
    if (trimmed.isEmpty) return null;
    final k = 'kitsu:$kind:${trimmed.toLowerCase()}';
    if (_cache.containsKey(k)) return _cache[k];
    if (_inFlight.contains(k)) return null;

    _inFlight.add(k);
    try {
      final score = await _withPermit(() async {
        final httpClient = client ?? _client;
        final uri = Uri.parse(
          'https://kitsu.io/api/edge/$kind?filter[text]=${Uri.encodeQueryComponent(trimmed)}&page[limit]=1',
        );
        final res = await httpClient
            .get(uri, headers: const {'User-Agent': _ua, 'Accept': 'application/vnd.api+json'})
            .timeout(const Duration(seconds: 7));
        if (res.statusCode == 200) {
          return parseKitsuRating(jsonDecode(res.body) as Map<String, dynamic>);
        }
        return null;
      });
      _cache[k] = score;
      if (score != null) notifyListeners();
      return score;
    } catch (_) {
      _cache[k] = null;
      return null;
    } finally {
      _inFlight.remove(k);
    }
  }
}
