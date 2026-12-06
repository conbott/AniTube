import 'dart:convert';
import 'package:html/parser.dart' as html_parser;
import '../models/anime.dart';
import '../models/manga.dart';
import 'anilist_service.dart';
import 'comix_scraper.dart';

class BookmarkImportResult {
  final List<Anime> animeList;
  final List<MangaSummary> mangaList;
  final int unmatchedCount;

  const BookmarkImportResult({
    this.animeList = const [],
    this.mangaList = const [],
    this.unmatchedCount = 0,
  });
}

class ParsedHtmlBookmark {
  final String title;
  final String url;
  final String? progressChapter;

  const ParsedHtmlBookmark({
    required this.title,
    required this.url,
    this.progressChapter,
  });
}

/// Imports Anime subscriptions and Manga follows from AniList usernames,
/// MangaKatana / Comix / generic HTML bookmark exports, MyAnimeList XML,
/// AniTube/Tachiyomi JSON, or plain-text title lists (always append-only).
class BookmarkImportService {
  final AniListService _aniList;
  final ComixService _comix;

  BookmarkImportService({
    AniListService? aniList,
    ComixService? comix,
  })  : _aniList = aniList ?? AniListService(),
        _comix = comix ?? ComixService();

  /// Live import all Anime & Manga entries from a public AniList username.
  Future<BookmarkImportResult> importFromAniListUsername(
    String username, {
    bool includeAnime = true,
    bool includeManga = true,
  }) async {
    final animeList = <Anime>[];
    final mangaList = <MangaSummary>[];

    if (includeAnime) {
      final rawAnime = await _aniList.fetchUserMediaList(username, type: 'ANIME');
      for (final m in rawAnime) {
        animeList.add(Anime.fromAniListJson(m));
      }
    }

    if (includeManga) {
      final rawManga = await _aniList.fetchUserMediaList(username, type: 'MANGA');
      for (final m in rawManga) {
        final tMap = m['title'] as Map<String, dynamic>? ?? const {};
        final title = (tMap['english'] as String?)?.trim().isNotEmpty == true
            ? (tMap['english'] as String).trim()
            : (tMap['romaji'] as String? ?? 'Unknown Manga').trim();
        final coverMap = m['coverImage'] as Map<String, dynamic>? ?? const {};
        final cover = (coverMap['large'] ?? coverMap['medium'] ?? '').toString();
        final id = m['id']?.toString() ?? title;
        final malId = m['idMal'] as int?;

        MangaSummary? resolved;
        if (rawManga.length <= 25) {
          try {
            final hits = await _comix.search(title, limit: 1);
            if (hits.isNotEmpty) resolved = hits.first;
          } catch (_) {}
        }

        mangaList.add(resolved ??
            MangaSummary(
              id: 'al_$id',
              title: title,
              url: '${ComixService.baseUrl}/browse?q=${Uri.encodeQueryComponent(title)}',
              coverImage: cover,
              status: (m['status'] as String?) ?? 'Unknown',
              source: 'comix',
              type: (m['format'] as String? ?? 'manga').toLowerCase(),
              malId: malId,
              rating: (m['averageScore'] as num?) != null
                  ? ((m['averageScore'] as num).toDouble() / 10.0)
                  : null,
            ));
      }
    }

    return BookmarkImportResult(animeList: animeList, mangaList: mangaList);
  }

  /// Parses HTML bookmarks such as MangaKatana exports:
  /// `<a href="https://mangakatana.com/manga/kindergarten-wars.26652">Kindergarten Wars</a> :|: Currently-reading: c111<br>`
  /// as well as Comix / generic Netscape / site HTML anchor exports.
  static List<ParsedHtmlBookmark> parseHtmlBookmarks(String rawHtml) {
    final results = <ParsedHtmlBookmark>[];
    final seenUrls = <String>{};

    // First handle line-by-line MangaKatana format (so trailing `:|: Currently-reading: c111` stays bound to its link)
    final anchorRegex = RegExp(
      r'''<a\s+[^>]*href\s*=\s*["']([^"']+)["'][^>]*>([\s\S]*?)</a>([^\n<]*)''',
      caseSensitive: false,
    );
    for (final m in anchorRegex.allMatches(rawHtml)) {
      final href = (m.group(1) ?? '').trim();
      final rawTitle = _unescapeXml((m.group(2) ?? '').replaceAll(RegExp(r'<[^>]*>'), '')).trim();
      final trailing = (m.group(3) ?? '').trim();
      if (rawTitle.isEmpty || href.isEmpty) continue;
      if (!seenUrls.add(href)) continue;

      String? chProgress;
      final progMatch = RegExp(
        r'Currently-reading:\s*([^\s<]+)',
        caseSensitive: false,
      ).firstMatch(trailing);
      if (progMatch != null) {
        final rawCh = progMatch.group(1)!.trim();
        final numMatch = RegExp(r'c([0-9]+(?:\.[0-9]+)?)', caseSensitive: false).firstMatch(rawCh);
        chProgress = numMatch != null ? 'Ch. ${numMatch.group(1)}' : rawCh;
      }

      results.add(ParsedHtmlBookmark(
        title: rawTitle,
        url: href,
        progressChapter: chProgress,
      ));
    }

    if (results.isEmpty && rawHtml.contains('<a')) {
      final doc = html_parser.parse(rawHtml);
      for (final a in doc.querySelectorAll('a[href]')) {
        final href = (a.attributes['href'] ?? '').trim();
        final title = a.text.trim();
        if (href.isNotEmpty && title.isNotEmpty && seenUrls.add(href)) {
          results.add(ParsedHtmlBookmark(title: title, url: href));
        }
      }
    }

    return results;
  }

  /// Extracts Anime/Manga titles from MyAnimeList XML, HTML bookmarks, JSON, or newline plain text.
  static ({List<String> animeTitles, List<String> mangaTitles, List<ParsedHtmlBookmark> htmlBookmarks})
      extractTitlesFromRawInput(
    String rawText, {
    String defaultKind = 'anime',
  }) {
    final trimmed = rawText.replaceFirst('\uFEFF', '').trim();
    if (trimmed.isEmpty) {
      return (animeTitles: const [], mangaTitles: const [], htmlBookmarks: const []);
    }

    final animeTitles = <String>{};
    final mangaTitles = <String>{};

    // 1. MyAnimeList XML detection (<series_title> or <manga_title>)
    if (trimmed.contains('<myanimelist>') ||
        trimmed.contains('<series_title>') ||
        trimmed.contains('<manga_title>')) {
      for (final m in RegExp(r'<series_title>(?:<!\[CDATA\[)?(.*?)(?:\]\]>)?</series_title>', dotAll: true)
          .allMatches(trimmed)) {
        final t = _unescapeXml(m.group(1) ?? '').trim();
        if (t.isNotEmpty) animeTitles.add(t);
      }
      for (final m in RegExp(r'<manga_title>(?:<!\[CDATA\[)?(.*?)(?:\]\]>)?</manga_title>', dotAll: true)
          .allMatches(trimmed)) {
        final t = _unescapeXml(m.group(1) ?? '').trim();
        if (t.isNotEmpty) mangaTitles.add(t);
      }
      return (
        animeTitles: animeTitles.toList(),
        mangaTitles: mangaTitles.toList(),
        htmlBookmarks: const [],
      );
    }

    // 2. HTML Bookmarks (MangaKatana `<a href="https://mangakatana.com/manga/...">Title</a> :|: Currently-reading: c111<br>`, Comix, HiAnime, Netscape bookmarks)
    if (RegExp(r'<a\s+[^>]*href\s*=', caseSensitive: false).hasMatch(trimmed)) {
      final links = parseHtmlBookmarks(trimmed);
      if (links.isNotEmpty) {
        return (
          animeTitles: const [],
          mangaTitles: const [],
          htmlBookmarks: links,
        );
      }
    }

    // 3. JSON list or object (AniTube backup / Tachiyomi / generic JSON export)
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      try {
        final decoded = jsonDecode(trimmed);
        void collectList(dynamic items, List<String> sink) {
          if (items is! List) return;
          for (final item in items) {
            if (item is String && item.trim().isNotEmpty) {
              sink.add(item.trim());
            } else if (item is Map) {
              final title = (item['title'] ??
                      item['englishTitle'] ??
                      item['name'] ??
                      item['animeTitle'] ??
                      '')
                  .toString()
                  .trim();
              if (title.isNotEmpty) sink.add(title);
            }
          }
        }

        final aTmp = <String>[];
        final mTmp = <String>[];
        if (decoded is Map) {
          collectList(decoded['subscriptions'] ?? decoded['anime'], aTmp);
          collectList(
            decoded['mangaBookmarks'] ?? decoded['manga'] ?? decoded['follows'] ?? decoded['backupManga'],
            mTmp,
          );
          if (aTmp.isEmpty && mTmp.isEmpty && decoded['items'] is List) {
            collectList(decoded['items'], defaultKind == 'manga' ? mTmp : aTmp);
          }
        } else if (decoded is List) {
          collectList(decoded, defaultKind == 'manga' ? mTmp : aTmp);
        }
        animeTitles.addAll(aTmp);
        mangaTitles.addAll(mTmp);
        if (animeTitles.isNotEmpty || mangaTitles.isNotEmpty) {
          return (
            animeTitles: animeTitles.toList(),
            mangaTitles: mangaTitles.toList(),
            htmlBookmarks: const [],
          );
        }
      } catch (_) {}
    }

    // 4. Plain-text lines (one title per line, strips bullet markers / numbering)
    for (final line in trimmed.split(RegExp(r'[\r\n]+'))) {
      final clean = line
          .replaceFirst(RegExp(r'^\s*(?:[-*•]+|\d+[.)])\s*'), '')
          .trim();
      if (clean.isEmpty) continue;
      if (defaultKind == 'manga') {
        mangaTitles.add(clean);
      } else {
        animeTitles.add(clean);
      }
    }

    return (
      animeTitles: animeTitles.toList(),
      mangaTitles: mangaTitles.toList(),
      htmlBookmarks: const [],
    );
  }

  static String _unescapeXml(String s) {
    return s
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&#x27;', "'");
  }

  /// Resolves pasted HTML bookmarks / MAL XML / JSON / plain-text lists into
  /// matchable Anime & Manga objects without overwriting existing bookmarks.
  Future<BookmarkImportResult> importFromRawText(
    String rawText, {
    String defaultKind = 'anime',
  }) async {
    final extracted = extractTitlesFromRawInput(rawText, defaultKind: defaultKind);
    final animeList = <Anime>[];
    final mangaList = <MangaSummary>[];
    int unmatched = 0;

    // Directly preserve HTML site bookmarks (e.g. all 157+ MangaKatana / Comix links cleanly & fast!)
    for (final b in extracted.htmlBookmarks) {
      final lowerUrl = b.url.toLowerCase();
      if (lowerUrl.contains('mangakatana.com/manga/')) {
        final idMatch = RegExp(r'\.(\d+)(?:$|[/?#])').firstMatch(b.url);
        final id = idMatch?.group(1) ?? b.url;
        mangaList.add(MangaSummary(
          id: id,
          title: b.title,
          url: b.url,
          coverImage: '',
          latestChapter: b.progressChapter ?? '',
          source: 'mangakatana',
        ));
      } else if (lowerUrl.contains('comix.to/title/')) {
        final hidMatch = RegExp(r'/title/([a-z0-9]+)', caseSensitive: false).firstMatch(b.url);
        final hid = hidMatch?.group(1) ?? b.url;
        mangaList.add(MangaSummary(
          id: hid,
          title: b.title,
          url: b.url,
          coverImage: '',
          latestChapter: b.progressChapter ?? '',
          source: 'comix',
        ));
      } else if (lowerUrl.contains('anilist.co/anime/') ||
          lowerUrl.contains('myanimelist.net/anime/') ||
          lowerUrl.contains('hianime') ||
          defaultKind == 'anime') {
        try {
          final hits = await _aniList.search(b.title, perPage: 2);
          if (hits.isNotEmpty) {
            animeList.add(hits.first);
          } else {
            unmatched++;
          }
        } catch (_) {
          unmatched++;
        }
      } else {
        try {
          final hits = await _comix.search(b.title, limit: 1);
          if (hits.isNotEmpty) {
            mangaList.add(hits.first);
          } else {
            mangaList.add(MangaSummary(
              id: 'html_${b.title.hashCode}',
              title: b.title,
              url: b.url,
              coverImage: '',
              latestChapter: b.progressChapter ?? '',
              source: 'comix',
            ));
          }
        } catch (_) {
          unmatched++;
        }
      }
    }

    for (final title in extracted.animeTitles.take(50)) {
      try {
        final hits = await _aniList.search(title, perPage: 3);
        if (hits.isNotEmpty) {
          animeList.add(hits.first);
        } else {
          unmatched++;
        }
      } catch (_) {
        unmatched++;
      }
    }

    for (final title in extracted.mangaTitles.take(50)) {
      try {
        final hits = await _comix.search(title, limit: 2);
        if (hits.isNotEmpty) {
          mangaList.add(hits.first);
        } else {
          unmatched++;
        }
      } catch (_) {
        unmatched++;
      }
    }

    return BookmarkImportResult(
      animeList: animeList,
      mangaList: mangaList,
      unmatchedCount: unmatched,
    );
  }
}
