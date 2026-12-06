import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:html/parser.dart' as html_parser;
import '../models/anime.dart';
import '../models/manga.dart';

/// Live Action / Drama / Movie discovery item sourced from AniSearch, AsiaFlix, or OneTouchTV.
class LiveActionItem {
  final String id;
  final String title;
  final String posterUrl;
  final String source; // 'onetouchtv', 'asiaflix', 'cinecat', 'anisearch'
  final String country;
  final String year;
  final String releaseDate; // Optional YYYY-MM-DD for theatrical/unreleased checks
  final String status;
  final double? rating;
  final String ratingSource; // e.g. 'IMDb', 'TMDB', 'TVMaze'
  final String description;
  final String detailSlug;
  final bool isAnimated;

  const LiveActionItem({
    required this.id,
    required this.title,
    required this.posterUrl,
    required this.source,
    this.country = '',
    this.year = '',
    this.releaseDate = '',
    this.status = '',
    this.rating,
    this.ratingSource = '',
    this.description = '',
    this.detailSlug = '',
    this.isAnimated = false,
  });

  LiveActionItem copyWith({
    String? id,
    String? title,
    String? posterUrl,
    String? source,
    String? country,
    String? year,
    String? releaseDate,
    String? status,
    double? rating,
    String? ratingSource,
    String? description,
    String? detailSlug,
    bool? isAnimated,
  }) {
    return LiveActionItem(
      id: id ?? this.id,
      title: title ?? this.title,
      posterUrl: posterUrl ?? this.posterUrl,
      source: source ?? this.source,
      country: country ?? this.country,
      year: year ?? this.year,
      releaseDate: releaseDate ?? this.releaseDate,
      status: status ?? this.status,
      rating: rating ?? this.rating,
      ratingSource: ratingSource ?? this.ratingSource,
      description: description ?? this.description,
      detailSlug: detailSlug ?? this.detailSlug,
      isAnimated: isAnimated ?? this.isAnimated,
    );
  }

  bool get isMovieItem =>
      status.toUpperCase().contains('MOVIE') || id.startsWith('cc_movie_');

  bool get isAnimeOrCartoon =>
      isAnimated ||
      status.toUpperCase().contains('ANIME') ||
      status.toUpperCase().contains('CARTOON') ||
      status.toUpperCase().contains('ANIMATION');
}

class LiveActionEpisode {
  final String id;
  final int number;
  final String title;
  final bool isSub;
  final List<({String name, String url})> embedMirrors;

  const LiveActionEpisode({
    required this.id,
    required this.number,
    required this.title,
    this.isSub = true,
    this.embedMirrors = const [],
  });
}

class LiveActionDetail {
  final LiveActionItem item;
  final String description;
  final List<String> genres;
  final List<LiveActionEpisode> episodes;
  final List<AnimeCharacter> characters;
  final List<AnimeRelation> relations;

  const LiveActionDetail({
    required this.item,
    this.description = '',
    this.genres = const [],
    this.episodes = const [],
    this.characters = const [],
    this.relations = const [],
  });

  LiveActionDetail copyWith({
    LiveActionItem? item,
    String? description,
    List<String>? genres,
    List<LiveActionEpisode>? episodes,
    List<AnimeCharacter>? characters,
    List<AnimeRelation>? relations,
  }) {
    return LiveActionDetail(
      item: item ?? this.item,
      description: description ?? this.description,
      genres: genres ?? this.genres,
      episodes: episodes ?? this.episodes,
      characters: characters ?? this.characters,
      relations: relations ?? this.relations,
    );
  }
}

/// AniSearch multi-category metadata & discovery service covering
/// Anime, Manga, and Live-Action / Asian Movie & Drama catalogs.
class AniSearchService {
  static const String baseUrl = 'https://www.anisearch.com';
  static const Map<String, String> _headers = {
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,image/webp,*/*;q=0.8',
    'Referer': '$baseUrl/',
    'Accept-Language': 'en-US,en;q=0.9',
  };

  final http.Client _client;

  AniSearchService({http.Client? client}) : _client = client ?? http.Client();

  Future<List<Anime>> browseAnime({
    String category = 'trending', // 'trending', 'popular'
    int page = 1,
    String query = '',
  }) async {
    final trimmed = query.trim();
    final url = trimmed.isNotEmpty
        ? '$baseUrl/anime/index?text=${Uri.encodeQueryComponent(trimmed)}${page > 1 ? "&page=$page" : ""}'
        : (page > 1
            ? '$baseUrl/anime/index?page=$page'
            : '$baseUrl/anime/${category == 'popular' ? 'popular' : 'trending'}');
    try {
      final res = await _client
          .get(Uri.parse(url), headers: _headers)
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return [];
      return parseAnimeCards(res.body);
    } catch (_) {
      return [];
    }
  }

  Future<List<MangaSummary>> browseManga({
    int page = 1,
    String query = '',
    bool includeNsfw = false,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isNotEmpty) {
      final url = '$baseUrl/manga/index?text=${Uri.encodeQueryComponent(trimmed)}${page > 1 ? "&page=$page" : ""}';
      try {
        final res = await _client
            .get(Uri.parse(url), headers: _headers)
            .timeout(const Duration(seconds: 10));
        if (res.statusCode != 200) return [];
        return parseMangaCards(res.body, includeNsfw: includeNsfw);
      } catch (_) {
        return [];
      }
    }

    // `manga/popular` only lists top-10 on AniSearch; enrich page 1 with `manga/index` & use `manga/index?page=$page` for page 2+.
    try {
      if (page <= 1) {
        final responses = await Future.wait([
          _client.get(Uri.parse('$baseUrl/manga/popular'), headers: _headers).timeout(const Duration(seconds: 10)),
          _client.get(Uri.parse('$baseUrl/manga/index'), headers: _headers).timeout(const Duration(seconds: 10)),
        ]);
        final out = <MangaSummary>[];
        final seen = <String>{};
        for (final res in responses) {
          if (res.statusCode != 200) continue;
          for (final m in parseMangaCards(res.body, includeNsfw: includeNsfw)) {
            if (seen.add(m.id)) out.add(m);
          }
        }
        return out;
      }

      final res = await _client
          .get(Uri.parse('$baseUrl/manga/index?page=$page'), headers: _headers)
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return [];
      return parseMangaCards(res.body, includeNsfw: includeNsfw);
    } catch (_) {
      return [];
    }
  }

  Future<List<LiveActionItem>> browseLiveAction({
    int page = 1,
    String query = '',
    bool includeNsfw = false,
  }) async {
    final trimmed = query.trim();
    final url = trimmed.isNotEmpty
        ? '$baseUrl/movie/index?text=${Uri.encodeQueryComponent(trimmed)}${page > 1 ? "&page=$page" : ""}'
        : (page > 1 ? '$baseUrl/movie/index?page=$page' : '$baseUrl/movie/popular');
    try {
      final res = await _client
          .get(Uri.parse(url), headers: _headers)
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return [];
      return parseMovieCards(res.body, includeNsfw: includeNsfw);
    } catch (_) {
      return [];
    }
  }

  /// Parse `<ul class="covers fullsizeA"><li>...` HTML grid on AniSearch.
  static List<Anime> parseAnimeCards(String html) {
    final doc = html_parser.parse(html);
    final items = doc.querySelectorAll('ul.covers li');
    final out = <Anime>[];
    final seen = <int>{};
    for (final li in items) {
      final a = li.querySelector('a[href*="anime/"]');
      final href = a?.attributes['href'] ?? '';
      final idMatch = RegExp(r'anime/(\d+)').firstMatch(href);
      if (idMatch == null) continue;
      final id = int.tryParse(idMatch.group(1)!) ?? 0;
      if (id == 0 || !seen.add(id)) continue;

      final title = li.querySelector('span.title')?.text.trim() ?? '';
      if (title.isEmpty) continue;
      final img = _normalizeUrl(li.querySelector('img')?.attributes['src'] ?? '');
      final dateText = li.querySelector('span.date')?.text.trim() ?? '';
      final studio = li.querySelector('span.company')?.text.trim() ?? '';
      final year = int.tryParse(RegExp(r'(19|20)\d{2}').firstMatch(dateText)?.group(0) ?? '');
      final ratingTitle = li.querySelector('.rating div[title]')?.attributes['title'] ?? '';
      final star5 = double.tryParse(RegExp(r'^([0-9.]+)').firstMatch(ratingTitle)?.group(1) ?? '');
      final score100 = star5 != null ? (star5 * 20.0).clamp(0.0, 100.0) : 0.0;

      out.add(Anime(
        id: 900000000 + id,
        title: title,
        englishTitle: title,
        nativeTitle: '',
        coverImage: img,
        description: studio.isNotEmpty ? 'Studio: $studio • $dateText' : dateText,
        format: dateText.toUpperCase().contains('MOVIE') ? 'MOVIE' : 'TV',
        status: 'RELEASING',
        seasonYear: year,
        averageScore: score100,
        genres: const [],
        studios: studio.isNotEmpty ? [studio] : const [],
      ));
    }
    return out;
  }

  static List<MangaSummary> parseMangaCards(
    String html, {
    bool includeNsfw = false,
  }) {
    final doc = html_parser.parse(html);
    final items = doc.querySelectorAll('ul.covers li');
    final out = <MangaSummary>[];
    final seen = <String>{};
    for (final li in items) {
      final a = li.querySelector('a[href*="manga/"]');
      final href = a?.attributes['href'] ?? '';
      final idMatch = RegExp(r'manga/(\d+)').firstMatch(href);
      if (idMatch == null) continue;
      final id = idMatch.group(1)!;
      if (!seen.add(id)) continue;

      final title = li.querySelector('span.title')?.text.trim() ?? '';
      if (title.isEmpty) continue;
      final img = _normalizeUrl(li.querySelector('img')?.attributes['src'] ?? '');
      final dateText = li.querySelector('span.date')?.text.trim() ?? '';
      final lower = dateText.toLowerCase();
      final isNsfw = lower.contains('hentai') || lower.contains('18+');
      if (!includeNsfw && isNsfw) continue;

      final ratingTitle = li.querySelector('.rating div[title]')?.attributes['title'] ?? '';
      final star5 = double.tryParse(RegExp(r'^([0-9.]+)').firstMatch(ratingTitle)?.group(1) ?? '');
      final score10 = star5 != null ? double.parse((star5 * 2.0).toStringAsFixed(1)) : null;

      final mangaType = lower.contains('manhwa') || lower.contains('korean')
          ? 'manhwa'
          : (lower.contains('manhua') || lower.contains('chinese')
              ? 'manhua'
              : (lower.contains('novel') ? 'novel' : 'manga'));

      out.add(MangaSummary(
        id: id,
        title: title,
        url: href.startsWith('http') ? href : '$baseUrl/$href',
        coverImage: img,
        latestChapter: dateText,
        status: 'Unknown',
        source: 'anisearch',
        type: mangaType,
        rating: score10,
        isNsfw: isNsfw,
      ));
    }
    return out;
  }

  static List<LiveActionItem> parseMovieCards(
    String html, {
    bool includeNsfw = false,
  }) {
    final doc = html_parser.parse(html);
    final items = doc.querySelectorAll('ul.covers li');
    final out = <LiveActionItem>[];
    final seen = <String>{};
    for (final li in items) {
      final a = li.querySelector('a[href*="movie/"]');
      final href = a?.attributes['href'] ?? '';
      final idMatch = RegExp(r'movie/(\d+)').firstMatch(href);
      if (idMatch == null) continue;
      final id = idMatch.group(1)!;
      if (!seen.add(id)) continue;

      final title = li.querySelector('span.title')?.text.trim() ?? '';
      if (title.isEmpty) continue;
      final img = _normalizeUrl(li.querySelector('img')?.attributes['src'] ?? '');
      final dateText = li.querySelector('span.date')?.text.trim() ?? '';
      final lowerDate = dateText.toLowerCase();
      if (!includeNsfw && (lowerDate.contains('hentai') || lowerDate.contains('18+'))) {
        continue;
      }
      final year = RegExp(r'(19|20)\d{2}').firstMatch(dateText)?.group(0) ?? '';
      final ratingTitle = li.querySelector('.rating div[title]')?.attributes['title'] ?? '';
      final star5 = double.tryParse(RegExp(r'^([0-9.]+)').firstMatch(ratingTitle)?.group(1) ?? '');
      final score10 = star5 != null ? double.parse((star5 * 2.0).toStringAsFixed(1)) : null;

      out.add(LiveActionItem(
        id: id,
        title: title,
        posterUrl: img,
        source: 'anisearch',
        year: year,
        status: dateText,
        rating: score10,
        detailSlug: href,
      ));
    }
    return out;
  }

  static String _normalizeUrl(String src) {
    final t = src.trim();
    if (t.isEmpty) return '';
    if (t.startsWith('//')) return 'https:$t';
    if (t.startsWith('/')) return '$baseUrl$t';
    return t;
  }

  // Keep unused convert import avoidance clean if helpers expand JSON later
  static Map<String, dynamic>? tryDecodeJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }
}
