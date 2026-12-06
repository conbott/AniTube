import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../models/manga.dart';
import '../utils/search_relevance.dart';

/// Scraper for mgeko.cc (HTML search, full chapter list, and reader images).
///
/// Serves complete chapter archives without Cloudflare challenges, making it
/// ideal both as a reader source and for filling gapped chapter lists.
class MGekoService {
  static const String baseUrl = 'https://www.mgeko.cc';
  static const String _chromeUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36';

  static HttpClient? _sharedClient;
  static HttpClient get _client =>
      _sharedClient ??= (HttpClient()..userAgent = _chromeUa);

  Future<String?> _getHtml(String url) async {
    try {
      final req = await _client.getUrl(Uri.parse(url));
      req.headers.set('User-Agent', _chromeUa);
      req.headers.set('Referer', '$baseUrl/');
      req.headers.set(
        'Accept',
        'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      );
      final res = await req.close().timeout(const Duration(seconds: 12));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        await res.drain();
        return null;
      }
      return await utf8.decodeStream(res);
    } catch (e) {
      debugPrint('[MGeko] HTTP error for $url: $e');
      return null;
    }
  }

  /// Searches MGeko for [query] and returns hits ranked by title relevance.
  Future<List<MangaSummary>> searchManga(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    final url = '$baseUrl/search/?search=${Uri.encodeQueryComponent(trimmed)}';
    final html = await _getHtml(url);
    var parsed = (html != null && html.isNotEmpty)
        ? parseSearchHtml(html)
        : <MangaSummary>[];
    if (parsed.isEmpty) {
      // MGeko search does literal phrase matching, so minor article diffs
      // (e.g. "of Immortal King" vs "of the Immortal King") miss exact queries.
      final words = trimmed
          .split(RegExp(r'\s+'))
          .where((w) =>
              w.length > 2 &&
              !const {'the', 'and', 'for', 'with'}.contains(w.toLowerCase()))
          .toList();
      final fallbackQueries = <String>[
        if (words.length >= 2) words.sublist(words.length - 2).join(' '),
        if (words.length >= 3) words.take(2).join(' '),
      ];
      for (final fq in fallbackQueries) {
        if (fq.toLowerCase() == trimmed.toLowerCase()) continue;
        final fHtml = await _getHtml(
          '$baseUrl/search/?search=${Uri.encodeQueryComponent(fq)}',
        );
        if (fHtml != null && fHtml.isNotEmpty) {
          parsed = parseSearchHtml(fHtml);
          if (parsed.isNotEmpty) break;
        }
      }
    }
    if (parsed.isEmpty) return const [];
    final scored = parsed
        .map((m) => (
              item: m,
              score: SearchRelevanceHelper.scoreCandidate(trimmed, [m.title]),
            ))
        .where((e) => e.score > 0)
        .toList()
      ..sort((a, b) => b.score.compareTo(a.score));
    return scored.isNotEmpty
        ? scored.map((e) => e.item).toList()
        : parsed;
  }

  /// Fetches full chapter list and optional metadata from MGeko for [summary].
  Future<MangaDetail?> getMangaDetail(MangaSummary summary) async {
    final slugUrl = summary.url.endsWith('/') ? summary.url : '${summary.url}/';
    final chaptersUrl = '${slugUrl}all-chapters/';
    final results = await Future.wait([
      _getHtml(chaptersUrl),
      _getHtml(slugUrl),
    ]);
    final chaptersHtml = results[0];
    final infoHtml = results[1];
    if (chaptersHtml == null || chaptersHtml.isEmpty) return null;

    final chapters = parseChaptersHtml(chaptersHtml);
    final info = infoHtml != null && infoHtml.isNotEmpty
        ? parseDetailMeta(infoHtml)
        : const <String, dynamic>{};

    return MangaDetail(
      summary: MangaSummary(
        id: summary.id,
        title: summary.title.isNotEmpty
            ? summary.title
            : (info['title'] as String? ?? ''),
        url: slugUrl,
        coverImage: summary.coverImage.isNotEmpty
            ? summary.coverImage
            : (info['cover'] as String? ?? ''),
        latestChapter: chapters.isNotEmpty ? chapters.first.title : '',
        status: (info['status'] as String?) ?? summary.status,
        source: 'mgeko',
      ),
      description: (info['description'] as String?) ?? '',
      authors: (info['authors'] as String?) ?? '',
      genres: (info['genres'] as List<String>?) ?? const [],
      chapters: chapters,
    );
  }

  /// Extracts ordered page images from an MGeko reader chapter URL.
  Future<List<MangaPageItem>> getChapterPages(String chapterUrl) async {
    final html = await _getHtml(chapterUrl);
    if (html == null || html.isEmpty) return const [];
    return parsePageImagesHtml(html);
  }

  /// Parses `<li class="novel-item">` entries from MGeko search results HTML.
  static List<MangaSummary> parseSearchHtml(String html) {
    final results = <MangaSummary>[];
    final seenIds = <String>{};

    final itemRx = RegExp(
      r'<li[^>]*class="[^"]*novel-item[^"]*"[^>]*>([\s\S]*?)</li>',
      caseSensitive: false,
    );
    for (final m in itemRx.allMatches(html)) {
      final block = m.group(1) ?? '';
      final hrefMatch = RegExp(
        r'''<a[^>]*href=['"]([^'"]*?/manga/([^/'"]+)/?)['"][^>]*>''',
        caseSensitive: false,
      ).firstMatch(block);
      if (hrefMatch == null) continue;
      final rawHref = hrefMatch.group(1) ?? '';
      final slug = hrefMatch.group(2) ?? '';
      if (slug.isEmpty || !seenIds.add(slug)) continue;

      final titleAttr = RegExp(r'''title=['"]([^'"]+)['"]''')
          .firstMatch(hrefMatch.group(0) ?? '')
          ?.group(1);
      final h4Title = RegExp(
        r'<h4[^>]*class="[^"]*novel-title[^"]*"[^>]*>([\s\S]*?)</h4>',
        caseSensitive: false,
      ).firstMatch(block)?.group(1);
      final title = _cleanText(
        (h4Title != null && h4Title.trim().isNotEmpty)
            ? h4Title
            : (titleAttr ?? slug.replaceAll('-', ' ')),
      );

      final imgRaw = RegExp(
        r'''data-lazy-src=['"]([^'"]+)['"]|data-src=['"]([^'"]+)['"]|src=['"]([^'"]+/media/[^'"]+)['"]''',
        caseSensitive: false,
      ).firstMatch(block);
      final coverRel = imgRaw?.group(1) ?? imgRaw?.group(2) ?? imgRaw?.group(3) ?? '';
      final coverUrl = _absUrl(coverRel);
      final fullUrl = _absUrl(rawHref);

      results.add(MangaSummary(
        id: slug,
        title: title,
        url: fullUrl.endsWith('/') ? fullUrl : '$fullUrl/',
        coverImage: coverUrl,
        source: 'mgeko',
      ));
    }
    return results;
  }

  /// Parses chapter entries from MGeko `/all-chapters/` HTML.
  static List<MangaChapter> parseChaptersHtml(String html) {
    final chapters = <MangaChapter>[];
    final seenUrls = <String>{};
    final seenNumbers = <int>{};

    final rowRx = RegExp(
      r'''<a[^>]*href=['"]([^'"]*?/reader/[^'"]+)['"][^>]*>([\s\S]*?)</a>''',
      caseSensitive: false,
    );

    for (final m in rowRx.allMatches(html)) {
      final rawHref = m.group(1) ?? '';
      final inner = m.group(2) ?? '';
      final fullUrl = _absUrl(rawHref);
      if (fullUrl.isEmpty || !seenUrls.add(fullUrl)) continue;

      final strongTitle = RegExp(
        r'<strong[^>]*class="[^"]*chapter-title[^"]*"[^>]*>([\s\S]*?)</strong>',
        caseSensitive: false,
      ).firstMatch(inner)?.group(1);

      final rawTitle = _cleanText(strongTitle ?? inner);
      final chNum = parseChapterNumber(rawTitle, href: rawHref);
      if (chNum == null) continue;
      final fixedKey = (chNum * 100).round();
      if (!seenNumbers.add(fixedKey)) continue;

      final dateAttr = RegExp(r'''datetime=['"]([^'"]+)['"]''')
          .firstMatch(inner)
          ?.group(1);

      final formattedNum = (chNum % 1 == 0)
          ? chNum.toInt().toString()
          : chNum.toString();

      chapters.add(MangaChapter(
        id: rawHref,
        title: 'Ch. $formattedNum',
        url: fullUrl,
        chapterNumber: chNum,
        uploadDate: dateAttr?.trim(),
        groupName: 'MGeko',
      ));
    }

    chapters.sort((a, b) => b.chapterNumber.compareTo(a.chapterNumber));
    return chapters;
  }

  /// Parses MGeko chapter title or slug (e.g. `'19-2-eng-li'`, `'162-eng-li'`).
  static double? parseChapterNumber(String rawTitle, {String href = ''}) {
    String cleanCandidate(String input) {
      return input
          .trim()
          .toLowerCase()
          .replaceAll(RegExp(r'(?:-(?:eng|li|en|raw|fix|v\d+))+$'), '')
          .trim();
    }

    final t = cleanCandidate(rawTitle);
    final leadingMatch =
        RegExp(r'^(?:ch(?:apter)?[\s._-]*)?(\d+(?:[.-]\d+)?)$').firstMatch(t);
    if (leadingMatch != null) {
      final norm = leadingMatch.group(1)!.replaceAll('-', '.');
      final parsed = double.tryParse(norm);
      if (parsed != null) return parsed;
    }

    final hrefClean = cleanCandidate(href.split('/').where((s) => s.isNotEmpty).lastOrNull ?? '');
    final hrefMatch = RegExp(r'chapter-(\d+(?:-\d+)?)').firstMatch(hrefClean);
    if (hrefMatch != null) {
      final norm = hrefMatch.group(1)!.replaceAll('-', '.');
      return double.tryParse(norm);
    }

    final anyNum = RegExp(r'(\d+(?:[.-]\d+)?)').firstMatch(t);
    if (anyNum != null) {
      return double.tryParse(anyNum.group(1)!.replaceAll('-', '.'));
    }
    return null;
  }

  /// Parses ordered page image URLs from MGeko reader HTML (`#chapter-reader`).
  static List<MangaPageItem> parsePageImagesHtml(String html) {
    final readerStart = html.indexOf('id="chapter-reader"');
    final slice = readerStart >= 0
        ? html.substring(
            readerStart,
            (readerStart + 120000).clamp(0, html.length),
          )
        : html;

    final seen = <String>{};
    final pages = <MangaPageItem>[];
    final imgRx = RegExp(
      r'''<img[^>]+class=['"][^'"]*mgr-page[^'"]*['"][^>]*(?:src|data-src)=['"](https?://[^'"]+)['"]|<img[^>]+(?:src|data-src)=['"](https?://[^'"]+)['"][^>]*id=['"]image-\d+['"]''',
      caseSensitive: false,
    );

    for (final m in imgRx.allMatches(slice)) {
      final url = (m.group(1) ?? m.group(2) ?? '').trim();
      if (url.isEmpty ||
          url.contains('loading.gif') ||
          !seen.add(url)) {
        continue;
      }
      pages.add(MangaPageItem(url: url));
    }

    if (pages.isNotEmpty) return pages;

    // Secondary fallback inside chapter-reader container only.
    if (readerStart >= 0) {
      final endSection = slice.indexOf('</section>');
      final readerBlock =
          endSection > 0 ? slice.substring(0, endSection) : slice;
      final genericRx = RegExp(
        r'''(?:src|data-src)=['"](https?://[^'"]+\.(?:jpg|jpeg|png|webp)[^'"]*)['"]''',
        caseSensitive: false,
      );
      for (final m in genericRx.allMatches(readerBlock)) {
        final url = (m.group(1) ?? '').trim();
        if (url.isEmpty ||
            url.contains('logo') ||
            url.contains('avatar') ||
            url.contains('icon') ||
            url.contains('loading.gif') ||
            !seen.add(url)) {
          continue;
        }
        pages.add(MangaPageItem(url: url));
      }
    }
    return pages;
  }

  static Map<String, dynamic> parseDetailMeta(String html) {
    final desc = RegExp(
      r'<p[^>]*class="[^"]*description[^"]*"[^>]*>([\s\S]*?)</p>',
      caseSensitive: false,
    ).firstMatch(html)?.group(1);

    final status = RegExp(
      r'<strong>Status\s*:?\s*</strong>\s*<[^>]*>([^<]+)<|class="[^"]*ongoing|completed[^"]*"[^>]*>([^<]+)<',
      caseSensitive: false,
    ).firstMatch(html);

    final genres = RegExp(
      r'''href=['"]/genre/[^'"]+['"][^>]*>([^<]+)<''',
      caseSensitive: false,
    )
        .allMatches(html)
        .map((m) => _cleanText(m.group(1) ?? ''))
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList();

    return {
      'description': desc != null ? _cleanText(desc) : '',
      'status': _cleanText(status?.group(1) ?? status?.group(2) ?? ''),
      'genres': genres,
    };
  }

  static String _absUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    if (trimmed.startsWith('//')) return 'https:$trimmed';
    return '$baseUrl${trimmed.startsWith('/') ? '' : '/'}$trimmed';
  }

  static String _cleanText(String raw) {
    return raw
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&nbsp;', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}
