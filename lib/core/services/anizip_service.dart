import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

class AniZipEpisodeMeta {
  final int episodeNumber;
  final String? title;
  final String? image;
  final String? airDate;
  final int? runtimeMinutes;
  final String? overview;

  const AniZipEpisodeMeta({
    required this.episodeNumber,
    this.title,
    this.image,
    this.airDate,
    this.runtimeMinutes,
    this.overview,
  });
}

class AniZipBundle {
  final int? malId;
  final Map<int, AniZipEpisodeMeta> episodes;

  const AniZipBundle({
    this.malId,
    required this.episodes,
  });
}

/// Fetches and caches per-episode TVDB thumbnails, English/Romaji titles, air dates, and runtimes from api.ani.zip.
class AniZipService extends ChangeNotifier {
  static final AniZipService instance = AniZipService();

  static final RegExp _japaneseChars = RegExp(r'[\u3040-\u30FF\u4E00-\u9FAF]');

  static bool isReadableEnglishTitle(String? title) {
    if (title == null || title.trim().isEmpty) return false;
    return !_japaneseChars.hasMatch(title);
  }

  final http.Client _client;
  final Map<int, AniZipBundle?> _cache = {};
  final Set<int> _inFlight = {};
  int _activeRequests = 0;
  static const int _maxConcurrent = 4;
  final List<Completer<void>> _queue = [];

  AniZipService({http.Client? client}) : _client = client ?? http.Client();

  String? getCachedEpisodeThumbnail(int anilistId, int episodeNumber) {
    return _cache[anilistId]?.episodes[episodeNumber]?.image;
  }

  AniZipEpisodeMeta? getCachedEpisodeMeta(int anilistId, int episodeNumber) {
    return _cache[anilistId]?.episodes[episodeNumber];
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

  Future<AniZipBundle?> fetchBundle(int anilistId) async {
    if (anilistId <= 0) return null;
    if (_cache.containsKey(anilistId)) return _cache[anilistId];
    if (_inFlight.contains(anilistId)) return null;

    _inFlight.add(anilistId);
    try {
      final bundle = await _withPermit(() async {
        final res = await _client
            .get(
              Uri.parse('https://api.ani.zip/mappings?anilist_id=$anilistId'),
              headers: const {'Accept': 'application/json'},
            )
            .timeout(const Duration(seconds: 7));
        if (res.statusCode != 200) return null;
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        return parseBundle(data);
      });
      _cache[anilistId] = bundle;
      notifyListeners();
      return bundle;
    } catch (_) {
      _cache[anilistId] = null;
      return null;
    } finally {
      _inFlight.remove(anilistId);
    }
  }

  static AniZipBundle parseBundle(Map<String, dynamic> data) {
    final mappings = data['mappings'] as Map<String, dynamic>?;
    final malId = mappings?['mal_id'] as int?;
    final rawEps = data['episodes'] as Map<String, dynamic>? ?? {};

    final parsed = <int, AniZipEpisodeMeta>{};
    for (final entry in rawEps.entries) {
      final epNum = int.tryParse(entry.key);
      if (epNum == null || entry.value is! Map<String, dynamic>) continue;
      final obj = entry.value as Map<String, dynamic>;

      final titleMap = obj['title'] as Map<String, dynamic>?;
      final enTitle = titleMap?['en'] as String?;
      final romajiTitle = titleMap?['x-jat'] as String?;
      String? epTitle;
      if (isReadableEnglishTitle(enTitle)) {
        epTitle = enTitle!.trim();
      } else if (isReadableEnglishTitle(romajiTitle)) {
        epTitle = romajiTitle!.trim();
      }

      final img = obj['image'] as String?;
      final airDate = obj['airdate'] as String? ?? obj['airDate'] as String?;
      final runtime = (obj['runtime'] as num?)?.toInt() ?? (obj['length'] as num?)?.toInt();
      final overview = obj['overview'] as String? ?? obj['summary'] as String?;

      parsed[epNum] = AniZipEpisodeMeta(
        episodeNumber: epNum,
        title: (epTitle != null && epTitle.isNotEmpty) ? epTitle : null,
        image: (img != null && img.trim().isNotEmpty) ? img.trim() : null,
        airDate: (airDate != null && airDate.trim().isNotEmpty) ? airDate.trim() : null,
        runtimeMinutes: runtime,
        overview: (overview != null && overview.trim().isNotEmpty) ? overview.trim() : null,
      );
    }

    return AniZipBundle(malId: malId, episodes: parsed);
  }
}
