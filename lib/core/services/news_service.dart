import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:html/parser.dart' as html_parser;
import '../models/news_item.dart';

/// Fetches anime & manga news from Anime News Network RSS + Interest RSS + DOM
/// combined with MyAnimeList RSS & Jikan Anime News for full multi-category coverage.
class NewsService {
  static const String _rssUrl = 'https://www.animenewsnetwork.com/all/rss.xml?ann-edition=us';
  static const String _interestRssUrl = 'https://www.animenewsnetwork.com/interest/rss.xml?ann-edition=us';
  static const String _malRssUrl = 'https://myanimelist.net/rss/news.xml';
  static const String _siteHomeUrl = 'https://www.animenewsnetwork.com/';
  static const String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  final http.Client _client;

  NewsService({http.Client? client}) : _client = client ?? http.Client();

  static const List<String> _nsfwNewsKeywords = [
    'hentai',
    'adult game',
    'eroge',
    '18+',
    'r-18',
    'nsfw',
    'porn',
    'erotic',
  ];

  static bool isNsfwArticle(NewsItem item) {
    final text = '${item.title} ${item.summary} ${item.category}'.toLowerCase();
    return _nsfwNewsKeywords.any((kw) => RegExp('\\b${RegExp.escape(kw)}\\b').hasMatch(text));
  }

  Future<List<NewsItem>> fetchLatestNews({bool includeNsfw = false}) async {
    try {
      final responses = await Future.wait([
        _client
            .get(Uri.parse(_rssUrl), headers: const {'User-Agent': _userAgent})
            .timeout(const Duration(seconds: 10))
            .catchError((_) => http.Response('', 504)),
        _client
            .get(Uri.parse(_siteHomeUrl), headers: const {'User-Agent': _userAgent})
            .timeout(const Duration(seconds: 10))
            .catchError((_) => http.Response('', 504)),
        _client
            .get(Uri.parse(_interestRssUrl), headers: const {'User-Agent': _userAgent})
            .timeout(const Duration(seconds: 9))
            .catchError((_) => http.Response('', 504)),
        _client
            .get(Uri.parse(_malRssUrl), headers: const {'User-Agent': _userAgent})
            .timeout(const Duration(seconds: 9))
            .catchError((_) => http.Response('', 504)),
      ]);

      final rssRes = responses[0];
      final homeRes = responses[1];
      final interestRes = responses[2];
      final malRes = responses[3];

      final thumbMap = homeRes.statusCode == 200
          ? parseThumbnailsById(homeRes.body)
          : <String, String>{};

      final merged = <NewsItem>[];
      final seen = <String>{};

      void addAllDeduped(List<NewsItem> batch) {
        for (final item in batch) {
          final normTitle = item.title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
          final key = normTitle.isNotEmpty ? normTitle : item.link;
          if (seen.add(item.id) && seen.add(key)) {
            merged.add(item);
          }
        }
      }

      if (rssRes.statusCode == 200 && rssRes.body.trim().isNotEmpty) {
        addAllDeduped(parseRssXml(rssRes.body, thumbById: thumbMap));
      }
      if (interestRes.statusCode == 200 && interestRes.body.trim().isNotEmpty) {
        addAllDeduped(
          parseRssXml(interestRes.body, thumbById: thumbMap, defaultCategory: 'Interest'),
        );
      }
      if (malRes.statusCode == 200 && malRes.body.trim().isNotEmpty) {
        addAllDeduped(parseRssXml(malRes.body));
      }

      // Enrich missing ANN thumbnails via og:image (top 10 entries missing thumbnails)
      final missingIndices = <int>[];
      for (int i = 0; i < merged.length && missingIndices.length < 10; i++) {
        if ((merged[i].thumbnailUrl == null || merged[i].thumbnailUrl!.isEmpty) &&
            merged[i].link.contains('animenewsnetwork.com')) {
          missingIndices.add(i);
        }
      }
      if (missingIndices.isNotEmpty) {
        final fetchedThumbs = await Future.wait(
          missingIndices.map((idx) => _fetchArticleThumbnail(merged[idx].link)),
        );
        for (int j = 0; j < missingIndices.length; j++) {
          final thumb = fetchedThumbs[j];
          if (thumb != null && thumb.isNotEmpty) {
            final orig = merged[missingIndices[j]];
            merged[missingIndices[j]] = NewsItem(
              id: orig.id,
              title: orig.title,
              link: orig.link,
              summary: orig.summary,
              category: orig.category,
              pubDate: orig.pubDate,
              thumbnailUrl: thumb,
            );
          }
        }
      }

      // Always supplement with Jikan top airing news if total < 30 articles so feed stays rich
      if (merged.length < 30) {
        final jikanItems = await _fetchJikanNews();
        addAllDeduped(jikanItems);
      }

      final filtered = includeNsfw
          ? merged
          : merged.where((i) => !isNsfwArticle(i)).toList();
      return filtered;
    } catch (_) {
      final fallback = await _fetchJikanNews();
      return includeNsfw
          ? fallback
          : fallback.where((i) => !isNsfwArticle(i)).toList();
    }
  }

  Future<List<NewsItem>> _fetchJikanNews() async {
    final results = <NewsItem>[];
    final seen = <String>{};
    try {
      final topRes = await _client
          .get(Uri.parse('https://api.jikan.moe/v4/top/anime?filter=airing&limit=4'))
          .timeout(const Duration(seconds: 8));
      if (topRes.statusCode != 200) return results;
      final topJson = jsonDecode(topRes.body) as Map<String, dynamic>;
      final topData = (topJson['data'] as List<dynamic>?) ?? const [];
      for (final a in topData.whereType<Map<String, dynamic>>()) {
        final malId = a['mal_id'];
        if (malId == null) continue;
        final newsRes = await _client
            .get(Uri.parse('https://api.jikan.moe/v4/anime/$malId/news'))
            .timeout(const Duration(seconds: 7))
            .catchError((_) => http.Response('', 504));
        if (newsRes.statusCode != 200) continue;
        final nj = jsonDecode(newsRes.body) as Map<String, dynamic>;
        for (final n in (nj['data'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>()) {
          final id = 'jikan_${n['mal_id'] ?? n['url']}';
          final rawTitle = (n['title'] ?? '').toString().trim();
          final title = _decodeHtmlEntities(rawTitle);
          final url = (n['url'] ?? '').toString().trim();
          if (title.isEmpty || url.isEmpty || !seen.add(id)) continue;
          final img = (n['images']?['jpg']?['image_url'] ?? '').toString().trim();
          results.add(NewsItem(
            id: id,
            title: title,
            link: url,
            summary: _decodeHtmlEntities((n['excerpt'] ?? '').toString().trim()),
            category: inferCategory(title, defaultCategory: 'Anime'),
            pubDate: (n['date'] ?? '').toString(),
            thumbnailUrl: img.isNotEmpty ? img : null,
          ));
        }
      }
    } catch (_) {}
    return results;
  }

  static String inferCategory(String title, {String defaultCategory = 'Anime'}) {
    final lower = title.toLowerCase();
    if (lower.contains('manga') ||
        lower.contains('light novel') ||
        lower.contains('novel') ||
        lower.contains('webtoon') ||
        lower.contains('one-shot')) {
      return 'Manga & Novels';
    }
    if (lower.contains('live-action') || lower.contains('live action') || lower.contains('stage play')) {
      return 'Live-Action';
    }
    if (lower.contains('game') || lower.contains('switch') || lower.contains('playstation')) {
      return 'Games';
    }
    return defaultCategory;
  }

  static String _decodeHtmlEntities(String input) {
    if (input.isEmpty) return '';
    // Two passes handle double-escaped XML strings like `&amp;#039;` -> `&#039;` -> `'`
    var s = input.replaceAll(RegExp(r'<[^>]*>'), '');
    for (int pass = 0; pass < 2; pass++) {
      s = s
          .replaceAll('&amp;', '&')
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>')
          .replaceAll('&quot;', '"')
          .replaceAll('&apos;', "'")
          .replaceAll('&#039;', "'")
          .replaceAll('&#39;', "'")
          .replaceAll('&rsquo;', "'")
          .replaceAll('&lsquo;', "'")
          .replaceAll('&rdquo;', '"')
          .replaceAll('&ldquo;', '"')
          .replaceAll('&mdash;', '—')
          .replaceAll('&ndash;', '–')
          .replaceAll('&nbsp;', ' ');
      s = s.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
        final code = int.tryParse(m.group(1) ?? '');
        return (code != null && code > 0 && code < 0x10FFFF)
            ? String.fromCharCode(code)
            : m.group(0)!;
      });
      s = s.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
        final code = int.tryParse(m.group(1) ?? '', radix: 16);
        return (code != null && code > 0 && code < 0x10FFFF)
            ? String.fromCharCode(code)
            : m.group(0)!;
      });
    }
    return s.trim();
  }

  Future<String?> _fetchArticleThumbnail(String articleUrl) async {
    try {
      final res = await _client
          .get(Uri.parse(articleUrl), headers: const {'User-Agent': _userAgent})
          .timeout(const Duration(seconds: 4));
      if (res.statusCode != 200) return null;
      return parseArticleOgImage(res.body);
    } catch (_) {
      return null;
    }
  }

  static String? normalizeAnnUrl(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    if (trimmed.startsWith('//')) {
      return 'https:$trimmed';
    }
    if (trimmed.startsWith('/')) {
      return 'https://www.animenewsnetwork.com$trimmed';
    }
    return trimmed;
  }

  static String? parseArticleOgImage(String html) {
    final og = RegExp(
      r'''(?:property=["']og:image["'][^>]+content=["']([^"']+)["']|content=["']([^"']+)["'][^>]+property=["']og:image["'])''',
      caseSensitive: false,
    ).firstMatch(html);
    final url = og?.group(1) ?? og?.group(2);
    if (url != null && url.isNotEmpty) {
      return normalizeAnnUrl(url);
    }
    final cms = RegExp(
      r'''(?:src|data-src)=["']((?:https?:)?//[^"']+/thumbnails/[^"']+|/(?:thumbnails|images/cms)/[^"']+)["']''',
    ).firstMatch(html);
    return normalizeAnnUrl(cms?.group(1));
  }

  /// Parses ANN homepage/feed HTML DOM blocks (`.herald`) so thumbnails match article IDs
  /// even when the image uses a YouTube ID or reused CMS image folder.
  static Map<String, String> parseThumbnailsById(String html) {
    final map = <String, String>{};
    final doc = html_parser.parse(html);

    // Primary: pair article ID link inside .herald container with sibling .thumbnail image
    for (final card in doc.querySelectorAll('.herald, article, .mainfeed-day > div')) {
      final linkEl = card.querySelector('h3 a[href*="/."], a[href*="/."], a[href*="/news/"], a[href*="/interest/"]');
      final href = linkEl?.attributes['href'] ?? '';
      final idMatch = RegExp(r'\.(\d{5,7})(?:\b|$)').firstMatch(href);
      if (idMatch == null) continue;
      final id = idMatch.group(1)!;
      if (map.containsKey(id)) continue;

      final thumbEl = card.querySelector('.thumbnail');
      String? imgUrl = thumbEl?.attributes['data-src'] ??
          thumbEl?.attributes['src'] ??
          card.querySelector('img')?.attributes['data-src'] ??
          card.querySelector('img')?.attributes['src'];

      if ((imgUrl == null || imgUrl.isEmpty) && thumbEl != null) {
        final style = thumbEl.attributes['style'] ?? '';
        final bgMatch = RegExp(r'''url\(['"]?([^'")]+)['"]?\)''').firstMatch(style);
        imgUrl = bgMatch?.group(1);
      }

      final normalized = normalizeAnnUrl(imgUrl);
      if (normalized != null && !normalized.contains('spacer.gif')) {
        map[id] = normalized;
      }
    }

    // Secondary regex fallback for IDs embedded directly in thumbnail paths
    final regex = RegExp(
      r'''(?:data-src|src)=["']((?:https?:)?(?://cdn\.animenewsnetwork\.com)?/(?:thumbnails|images)/[^"']+/(\d{5,7})/[^"']+)["']''',
    );
    for (final m in regex.allMatches(html)) {
      final normalized = normalizeAnnUrl(m.group(1));
      final id = m.group(2);
      if (normalized != null && id != null && !map.containsKey(id)) {
        map[id] = normalized;
      }
    }
    return map;
  }

  static List<NewsItem> parseRssXml(
    String xml, {
    Map<String, String> thumbById = const {},
    String defaultCategory = 'Anime',
  }) {
    final items = <NewsItem>[];
    final itemMatches = RegExp(r'<item>([\s\S]*?)</item>').allMatches(xml);

    String extractTag(String block, String tag) {
      final m = RegExp('<$tag[^>]*>([\\s\\S]*?)</$tag>').firstMatch(block);
      final raw = m?.group(1) ?? '';
      return _decodeHtmlEntities(raw.replaceAll('<![CDATA[', '').replaceAll(']]>', ''));
    }

    for (final match in itemMatches) {
      final block = match.group(1) ?? '';
      final title = extractTag(block, 'title');
      final link = extractTag(block, 'link');
      final description = extractTag(block, 'description');
      final pubDate = extractTag(block, 'pubDate');
      final category = extractTag(block, 'category');
      final guid = extractTag(block, 'guid');

      if (title.isEmpty || link.isEmpty) continue;

      final idMatch = RegExp(r'\.(\d{5,7})(?:\b|$)').firstMatch('$link $guid');
      final articleId = idMatch?.group(1) ?? link;

      String? thumb = thumbById[articleId];
      if (thumb == null) {
        final mediaThumb = RegExp(
          r'''<media:thumbnail[^>]*url=["']([^"']+)["']|<media:thumbnail[^>]*>\s*(https?://[^<\s]+)\s*</media:thumbnail>''',
          caseSensitive: false,
        ).firstMatch(block);
        final rawThumb = mediaThumb?.group(1) ?? mediaThumb?.group(2);
        if (rawThumb != null && rawThumb.isNotEmpty) {
          thumb = normalizeAnnUrl(rawThumb);
        }
      }
      if (thumb == null) {
        final doc = html_parser.parse(block);
        final img = doc.querySelector('img')?.attributes['src'];
        thumb = normalizeAnnUrl(img);
      }

      items.add(NewsItem(
        id: articleId,
        title: title,
        link: link,
        summary: description,
        category: category.isNotEmpty ? category : inferCategory(title, defaultCategory: defaultCategory),
        pubDate: pubDate,
        thumbnailUrl: thumb,
      ));
    }

    return items;
  }
}
