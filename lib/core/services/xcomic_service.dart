import 'package:flutter/foundation.dart' show debugPrint;
import 'package:html/dom.dart' as html_dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import '../models/manga.dart';
import '../utils/manga_deduplicator.dart';
import '../utils/network_error_helper.dart';
import '../utils/search_relevance.dart';
import 'doh_http_client.dart';

/// Scraper for xcomic.me (Qwik SSR catalog, search, details, and chapter images).
class XComicService {
  static const String baseUrl = 'https://xcomic.me';
  static const String _chromeUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36';

  final http.Client _client;
  String? lastError;
  bool lastErrorIsConnection = false;

  XComicService({http.Client? client}) : _client = client ?? http.Client();

  Map<String, String> get _headers => const {
        'User-Agent': _chromeUa,
        'Referer': '$baseUrl/',
        'Accept':
            'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      };

  static bool _looksNsfw(String title, Iterable<String> genreTags) {
    final tLower = ' ${title.toLowerCase()} ';
    if (RegExp(r'\bdj\b|\bdoujin|\bdoujinshi\b').hasMatch(tLower)) {
      return true;
    }
    for (final rawTag in genreTags) {
      final tag = rawTag.trim().toLowerCase();
      if (tag == 'hentai' ||
          tag == 'smut' ||
          tag == 'adult' ||
          tag == 'erotica' ||
          tag == '18+' ||
          tag == 'nsfw' ||
          tag == 'pornographic') {
        return true;
      }
    }
    return false;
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

  /// Splits camelCase author slugs (e.g. `CarmineInfantino` -> `Carmine Infantino`,
  /// `StanLee` -> `Stan Lee`) into readable display names.
  static String formatAuthorLabel(String raw) {
    final collapsed = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (collapsed.isEmpty) return '';
    return collapsed
        .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]} ${m[2]}')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static final RegExp _relativeTimeOrNoiseRx = RegExp(
    r'^(?:'
    r'\d[\d,]*(?:\.\d+)?\s*(?:s|sec|secs|m|min|mins|h|hr|hrs|d|day|days|w|wk|wks|mo|mon|mons|y|yr|yrs)\s+ago'
    r'|just now|yesterday|today'
    r'|\d[\d,]*(?:\.\d+)?[kKmM]?\s*(?:views?|comments?|follows?)?'
    r'|[|/•·\-–—]+'
    r')$',
    caseSensitive: false,
  );

  static bool _isNoiseMetaText(String raw) {
    final t = raw.trim();
    if (t.isEmpty) return true;
    return _relativeTimeOrNoiseRx.hasMatch(t);
  }

  static bool _hasChapterAncestor(html_dom.Element el) {
    html_dom.Element? cur = el;
    while (cur != null) {
      if (cur.localName == 'a' &&
          (cur.attributes['href'] ?? '').startsWith('/chapter/')) {
        return true;
      }
      cur = cur.parent;
    }
    return false;
  }

  Future<({http.Response response, Uri finalUri})> _getWithRedirects(
    Uri uri, {
    required Map<String, String> headers,
    Duration timeout = const Duration(seconds: 12),
    int maxHops = 5,
  }) async {
    var currentUri = uri;
    for (int hop = 0; hop <= maxHops; hop++) {
      final req = http.Request('GET', currentUri)
        ..headers.addAll(headers)
        ..followRedirects = false;
      final streamed = await _client.send(req).timeout(timeout);
      final res = await http.Response.fromStream(streamed);
      final effectiveUri = res.request?.url ?? currentUri;
      final isRedirect = res.statusCode == 301 ||
          res.statusCode == 302 ||
          res.statusCode == 303 ||
          res.statusCode == 307 ||
          res.statusCode == 308;
      if (!isRedirect || hop == maxHops) {
        return (response: res, finalUri: effectiveUri);
      }
      String? location;
      for (final entry in res.headers.entries) {
        if (entry.key.toLowerCase() == 'location') {
          location = entry.value.trim();
          break;
        }
      }
      if (location == null || location.isEmpty) {
        return (response: res, finalUri: effectiveUri);
      }
      currentUri = effectiveUri.resolve(location);
    }
    throw StateError('Unreachable redirect state');
  }

  /// Browses XComic titles via `/search?page=N`.
  Future<List<MangaSummary>> browse({
    int page = 1,
    bool includeNsfw = false,
  }) async {
    lastError = null;
    lastErrorIsConnection = false;
    final url = '$baseUrl/search${page > 1 ? '?page=$page' : ''}';
    try {
      final res = await _client
          .get(Uri.parse(url), headers: _headers)
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) {
        lastError = 'XComic returned HTTP ${res.statusCode}. Please try again.';
        debugPrint('[XComic] browse HTTP ${res.statusCode} for $url');
        return const [];
      }
      final items = parseListHtml(res.body);
      return includeNsfw ? items : items.where((m) => !m.isNsfw).toList();
    } catch (e) {
      debugPrint('[XComic] browse error for $url: $e');
      final isConn = NetworkErrorHelper.isConnectionError(e);
      lastErrorIsConnection = isConn;
      lastError = NetworkErrorHelper.sanitizeErrorMessage(
        sourceName: 'XComic',
        isConnectionError: isConn,
        isDohEnabled: DohHttpClient.useDnsOverHttps,
      );
      return const [];
    }
  }

  /// Searches XComic via `/search?word=<query>` and ranks matching titles
  /// (or verifies author metadata / verified bibliography strictly when [byAuthor] is true).
  Future<List<MangaSummary>> searchManga(
    String query, {
    int page = 1,
    bool byAuthor = false,
    bool includeNsfw = false,
    List<String> aliasQueries = const [],
    Set<String> verifiedTitleKeys = const {},
  }) async {
    lastError = null;
    lastErrorIsConnection = false;
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    final allAliases = <String>{
      trimmed,
      for (final a in aliasQueries)
        if (a.trim().isNotEmpty) a.trim(),
    }.toList();
    final queries = byAuthor
        ? <String>{
            trimmed,
            trimmed.replaceAll(RegExp(r'\s+'), ''),
            for (final a in aliasQueries.take(3)) a.trim(),
          }.where((s) => s.isNotEmpty).toList()
        : <String>[trimmed];

    for (final q in queries) {
      final url =
          '$baseUrl/search?word=${Uri.encodeQueryComponent(q)}${page > 1 ? '&page=$page' : ''}';
      try {
        final fetched = await _getWithRedirects(
          Uri.parse(url),
          headers: _headers,
        );
        final res = fetched.response;
        if (res.statusCode != 200) {
          lastError = 'XComic returned HTTP ${res.statusCode}. Please try again.';
          debugPrint('[XComic] search HTTP ${res.statusCode} for $url');
          return const [];
        }
        if (byAuthor &&
            _isFallbackDirectoryRedirect(
              res,
              finalUri: fetched.finalUri,
              expectedAuthor: q,
            )) {
          continue;
        }
        final items = parseListHtml(res.body);
        final safe = includeNsfw ? items : items.where((m) => !m.isNsfw).toList();
        if (byAuthor) {
          // Strict fail-closed author verification on generic search: reject cards
          // with mismatched authors, and reject cards missing author metadata unless
          // their normalized title matches a verified bibliography entry (e.g. AniList Staff media).
          final matched = safe.where((m) {
            if (m.authors.isNotEmpty) {
              return MangaDeduplicator.authorMatchesAnyAlias(allAliases, m.authors);
            }
            if (verifiedTitleKeys.isNotEmpty &&
                MangaDeduplicator.aliasKeysFor(m)
                    .any((k) => k.length >= 4 && verifiedTitleKeys.contains(k))) {
              return true;
            }
            return false;
          }).toList();
          if (matched.isNotEmpty) return matched;
          continue;
        }
        return SearchRelevanceHelper.filterAndRank<MangaSummary>(
          safe,
          trimmed,
          (m) => [m.title, ...m.altTitles],
          extraQueries: aliasQueries,
        );
      } catch (e) {
        debugPrint('[XComic] search error for $url: $e');
        final isConn = NetworkErrorHelper.isConnectionError(e);
        lastErrorIsConnection = isConn;
        lastError = NetworkErrorHelper.sanitizeErrorMessage(
          sourceName: 'XComic',
          isConnectionError: isConn,
          isDohEnabled: DohHttpClient.useDnsOverHttps,
        );
        return const [];
      }
    }
    return const [];
  }

  static bool _isFallbackDirectoryRedirect(
    http.Response res, {
    Uri? finalUri,
    String? expectedAuthor,
  }) {
    final resolvedUri = finalUri ?? res.request?.url;
    if (resolvedUri != null) {
      final path = resolvedUri.path.toLowerCase();
      final wordParam = (resolvedUri.queryParameters['word'] ?? '').trim();
      final isExplicitAuthorRoute = path.contains('/author/') ||
          path.contains('/writer/') ||
          (path.startsWith('/search') && wordParam.isNotEmpty);
      if (!isExplicitAuthorRoute) {
        return true;
      }
    }

    final doc = html_parser.parse(res.body);
    final canonical = doc.querySelector('link[rel="canonical"]')?.attributes['href'] ??
        doc.querySelector('meta[property="og:url"]')?.attributes['content'] ??
        '';
    if (canonical.isNotEmpty) {
      final canUri = Uri.tryParse(canonical);
      if (canUri != null) {
        final cPath = canUri.path.toLowerCase();
        if (cPath == '/' || cPath == '/latest' || cPath == '/latest/') {
          return true;
        }
      }
    }

    final headingText = doc
        .querySelectorAll('h1, h2, .heading')
        .map((e) => e.text.toLowerCase())
        .join(' ');
    if (headingText.contains('latest updates') ||
        headingText.contains('popular comics') ||
        headingText.contains('hot manga')) {
      final authorOk = expectedAuthor != null &&
          MangaDeduplicator.authorMatchesQuery(expectedAuthor, [headingText]);
      if (!authorOk) return true;
    }
    return false;
  }

  /// Fetches comics directly from a verified XComic author `<a href>` URL
  /// scraped from a comic's detail page (e.g. `https://xcomic.me/search?word=CarmineInfantino`).
  ///
  /// Confirms the response is a genuine author listing rather than a homepage/latest
  /// redirect, and preserves grid cards even when individual cards omit author labels.
  Future<List<MangaSummary>> fetchAuthorWorksByUrl(
    String authorUrl, {
    String? authorName,
    List<String> aliasQueries = const [],
    bool includeNsfw = false,
  }) async {
    lastError = null;
    lastErrorIsConnection = false;
    final targetUrl = _absUrl(authorUrl);
    if (targetUrl.isEmpty) return const [];
    final targetUri = Uri.tryParse(targetUrl);
    if (targetUri == null) return const [];

    try {
      final fetched = await _getWithRedirects(
        targetUri,
        headers: _headers,
      );
      final res = fetched.response;
      if (res.statusCode != 200) {
        lastError = 'XComic returned HTTP ${res.statusCode}. Please try again.';
        debugPrint('[XComic] authorUrl HTTP ${res.statusCode} for $targetUrl');
        return const [];
      }
      final queryWord = targetUri.queryParameters['word']?.trim();
      final effectiveAuthor = (authorName != null && authorName.trim().isNotEmpty)
          ? authorName.trim()
          : (queryWord ?? '');
      final allAliases = <String>[
        if (effectiveAuthor.isNotEmpty) effectiveAuthor,
        for (final a in aliasQueries)
          if (a.trim().isNotEmpty) a.trim(),
      ];
      if (_isFallbackDirectoryRedirect(
        res,
        finalUri: fetched.finalUri,
        expectedAuthor: effectiveAuthor,
      )) {
        return const [];
      }

      final items = parseListHtml(res.body);
      final safe = includeNsfw ? items : items.where((m) => !m.isNsfw).toList();
      final displayAuthor = effectiveAuthor.isNotEmpty
          ? formatAuthorLabel(effectiveAuthor)
          : '';

      return safe
          .where((m) =>
              m.authors.isEmpty ||
              allAliases.isEmpty ||
              MangaDeduplicator.authorMatchesAnyAlias(allAliases, m.authors))
          .map((m) => (m.authors.isEmpty && displayAuthor.isNotEmpty)
              ? m.copyWith(authors: [displayAuthor])
              : m)
          .toList();
    } catch (e) {
      debugPrint('[XComic] authorUrl error for $targetUrl: $e');
      final isConn = NetworkErrorHelper.isConnectionError(e);
      lastErrorIsConnection = isConn;
      lastError = NetworkErrorHelper.sanitizeErrorMessage(
        sourceName: 'XComic',
        isConnectionError: isConn,
        isDohEnabled: DohHttpClient.useDnsOverHttps,
      );
      return const [];
    }
  }

  /// Fetches metadata and deduplicated chapters from an XComic `/title/<id>` page.
  Future<MangaDetail?> getMangaDetail(MangaSummary summary) async {
    lastError = null;
    lastErrorIsConnection = false;
    final targetUrl = summary.url.startsWith('http')
        ? summary.url
        : '$baseUrl/title/${summary.id}';
    try {
      final res = await _client
          .get(Uri.parse(targetUrl), headers: _headers)
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) {
        lastError = 'XComic returned HTTP ${res.statusCode}. Please try again.';
        debugPrint('[XComic] detail HTTP ${res.statusCode} for $targetUrl');
        return null;
      }
      return parseDetailHtml(res.body, summary);
    } catch (e) {
      debugPrint('[XComic] detail error for $targetUrl: $e');
      final isConn = NetworkErrorHelper.isConnectionError(e);
      lastErrorIsConnection = isConn;
      lastError = NetworkErrorHelper.sanitizeErrorMessage(
        sourceName: 'XComic',
        isConnectionError: isConn,
        isDohEnabled: DohHttpClient.useDnsOverHttps,
      );
      return null;
    }
  }

  /// Extracts ordered chapter image URLs from an XComic `/chapter/<id>` page.
  Future<List<MangaPageItem>> getChapterPages(String chapterUrl) async {
    final targetUrl = _absUrl(chapterUrl);
    if (targetUrl.isEmpty) return const [];
    try {
      final res = await _client
          .get(Uri.parse(targetUrl), headers: _headers)
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) return const [];
      return parseChapterPagesHtml(res.body);
    } catch (_) {
      return const [];
    }
  }

  static String _extractImgUrl(html_dom.Element? imgEl) {
    if (imgEl == null) return '';
    for (final attr in const ['data-lazy-src', 'data-src', 'data-original', 'src']) {
      final raw = (imgEl.attributes[attr] ?? '').trim();
      if (raw.isEmpty || raw.startsWith('data:image')) continue;
      return _absUrl(raw);
    }
    return '';
  }

  /// Parses XComic search/browse HTML cards cleanly.
  static List<MangaSummary> parseListHtml(String html) {
    final doc = html_parser.parse(html);
    final results = <MangaSummary>[];
    final seenIds = <String>{};

    final cards = doc.querySelectorAll('div.flex.border-b');
    for (final card in cards) {
      final titleAnchor = card.querySelector('a.link-pri[href^="/title/"]') ??
          card.querySelectorAll('a[href^="/title/"]').where((a) => a.text.trim().isNotEmpty).firstOrNull;
      final coverAnchor = card.querySelector('a[href^="/title/"]');
      final href = titleAnchor?.attributes['href'] ??
          coverAnchor?.attributes['href'] ??
          '';
      final idMatch = RegExp(r'^/title/([^/?#]+)').firstMatch(href);
      if (idMatch == null) continue;
      final id = idMatch.group(1)!;
      if (!seenIds.add(id)) continue;

      final imgEl = card.querySelector('img');
      final titleText = titleAnchor?.text.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
      final imgAlt = imgEl?.attributes['alt']?.trim() ?? '';
      final title = titleText.isNotEmpty ? titleText : imgAlt;
      if (title.isEmpty) continue;

      final cover = _extractImgUrl(imgEl);

      final altRaw = card.querySelector('.text-xs.opacity-60')?.text.trim() ?? '';
      final altTitles = altRaw
          .split('/')
          .map((s) => s.trim())
          .where((s) =>
              !_isNoiseMetaText(s) && s.toLowerCase() != title.toLowerCase())
          .toList();

      final authorsRaw = card.querySelector('.text-sm.opacity-75')?.text.trim() ?? '';
      final authors = authorsRaw
          .split(RegExp(r'[,/]'))
          .map(formatAuthorLabel)
          .where((s) => s.isNotEmpty)
          .toList();

      double? rating;
      final ratingEl = card.querySelector('.text-yellow-500')?.parent;
      final ratingMatch = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(ratingEl?.text ?? '');
      if (ratingMatch != null) {
        rating = double.tryParse(ratingMatch.group(1)!);
      }

      final chAnchor = card.querySelector('a[href^="/chapter/"]');
      final latestCh = chAnchor?.text.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
      final latestChUrl = chAnchor != null ? _absUrl(chAnchor.attributes['href'] ?? '') : '';

      final tagTexts = card
          .querySelectorAll('a[href^="/tag/"], a[href^="/latest/"], span')
          .map((e) => e.text.trim())
          .where((t) => t.length <= 24)
          .toList();
      final isNsfw = _looksNsfw(title, tagTexts);

      results.add(MangaSummary(
        id: id,
        title: title,
        url: '$baseUrl/title/$id',
        coverImage: cover,
        latestChapter: latestCh,
        latestChapterUrl: latestChUrl,
        source: 'xcomic',
        altTitles: altTitles,
        authors: authors,
        type: 'Comic',
        rating: rating,
        isNsfw: isNsfw,
      ));
    }

    return results;
  }

  /// Parses metadata and deduplicated chapters from XComic `/title/<id>` HTML.
  static MangaDetail parseDetailHtml(String html, MangaSummary summary) {
    final doc = html_parser.parse(html);

    final heading = doc
            .querySelector('h1 a[href^="/title/"], h1')
            ?.text
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim() ??
        '';
    final title = heading.isNotEmpty ? heading : summary.title;

    final extractedCover = _extractImgUrl(doc.querySelector('img[src*="/_f/"], img[data-src*="/_f/"]'));
    final cover = extractedCover.isNotEmpty ? extractedCover : summary.coverImage;

    final desc = doc
            .querySelector('meta[name="description"]')
            ?.attributes['content']
            ?.trim() ??
        '';

    final altNames = <String>{
      for (final el in doc.querySelectorAll('.opacity-60 span'))
        if (el.children.isEmpty &&
            !_hasChapterAncestor(el) &&
            !_isNoiseMetaText(el.text) &&
            el.text.trim().toLowerCase() != title.toLowerCase())
          el.text.trim(),
    }.toList();

    final displayAuthors = <String>[];
    final seenAuthorKeys = <String>{};
    final authorUrls = <String, String>{};
    for (final a in doc.querySelectorAll(
      'a[href^="/search?word="], a[href*="/author/"], a[href*="/writer/"]',
    )) {
      final rawText = a.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      final href = (a.attributes['href'] ?? '').trim();
      if (rawText.isEmpty || href.isEmpty) continue;
      final label = formatAuthorLabel(rawText);
      final normKey = MangaDeduplicator.normalizeAuthor(label);
      if (normKey.isEmpty) continue;
      final resolved = _absUrl(href);
      if (resolved.isNotEmpty) {
        authorUrls.putIfAbsent(normKey, () => resolved);
      }
      if (seenAuthorKeys.add(normKey)) {
        displayAuthors.add(label);
      }
    }
    final formattedSummaryAuthors =
        summary.authors.map(formatAuthorLabel).where((s) => s.isNotEmpty).toList();
    final authors = displayAuthors.isNotEmpty
        ? displayAuthors.join(', ')
        : formattedSummaryAuthors.join(', ');

    final genres = doc
        .querySelectorAll('a[href^="/tag/"], a[href^="/latest/"]')
        .map((e) => e.text.trim())
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList();

    // Parse & deduplicate chapter uploads by chapterNumber cleanly, preferring descriptive titles.
    final byNumber = <int, MangaChapter>{};
    final seenUrls = <String>{};
    int fallbackSeq = 1;

    for (final a in doc.querySelectorAll('a[href^="/chapter/"]')) {
      final href = a.attributes['href'] ?? '';
      final fullUrl = _absUrl(href);
      if (href.isEmpty || !seenUrls.add(fullUrl)) continue;

      final rawTitle = a.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (rawTitle.isEmpty) continue;

      final chNum = parseChapterNumber(rawTitle) ?? fallbackSeq.toDouble();
      fallbackSeq++;
      final key = (chNum * 100).round();

      final candidate = MangaChapter(
        id: href.replaceFirst('/chapter/', ''),
        title: rawTitle,
        url: fullUrl,
        chapterNumber: chNum,
        groupName: 'XComic',
      );

      final existing = byNumber[key];
      if (existing == null || rawTitle.length > existing.title.length) {
        byNumber[key] = candidate;
      }
    }

    final chapters = byNumber.values.toList()
      ..sort((a, b) => b.chapterNumber.compareTo(a.chapterNumber));

    return MangaDetail(
      summary: summary.copyWith(
        title: title,
        coverImage: cover,
        type: (summary.type.isEmpty || summary.type.toLowerCase() == 'manga')
            ? 'Comic'
            : summary.type,
        authors: displayAuthors.isNotEmpty
            ? displayAuthors
            : (formattedSummaryAuthors.isNotEmpty ? formattedSummaryAuthors : summary.authors),
        altTitles: altNames.isNotEmpty ? altNames : summary.altTitles,
        latestChapter: chapters.isNotEmpty ? chapters.first.title : summary.latestChapter,
      ),
      authors: authors,
      description: desc,
      genres: genres,
      altNames: altNames,
      chapters: chapters,
      authorUrls: authorUrls,
    );
  }

  /// Extracts a numeric chapter index from XComic labels (`Chapter 16: ...`, `Ch.016`, `Prologue`).
  static double? parseChapterNumber(String rawTitle) {
    final lower = rawTitle.toLowerCase();
    if (lower.contains('prologue')) return 0.0;
    final m = RegExp(
      r'(?:chapter|ch\.?)\s*(\d+(?:\.\d+)?)',
      caseSensitive: false,
    ).firstMatch(rawTitle);
    if (m != null) return double.tryParse(m.group(1)!);
    final numOnly = RegExp(r'^\s*(\d+(?:\.\d+)?)\s*$').firstMatch(rawTitle);
    if (numOnly != null) return double.tryParse(numOnly.group(1)!);
    return null;
  }

  /// Extracts ordered chapter page images from XComic Qwik SSR HTML (`imageUrls`).
  static List<MangaPageItem> parseChapterPagesHtml(String html) {
    final seen = <String>{};
    final pages = <MangaPageItem>[];

    final arrayMatch = RegExp(
      r'"imageUrls"\s*,\s*\d+\s*,\s*\[([^\]]+)\]',
    ).firstMatch(html);
    if (arrayMatch != null) {
      final urlRx = RegExp(
        r'"(https?://[^"]+\.(?:webp|jpg|jpeg|png)(?:\?[^"]*)?)"',
        caseSensitive: false,
      );
      for (final m in urlRx.allMatches(arrayMatch.group(1)!)) {
        final u = m.group(1)!.trim();
        if (seen.add(u)) {
          pages.add(MangaPageItem(url: u));
        }
      }
    }

    if (pages.isNotEmpty) return pages;

    // Fallback: explicit <img> tags or CDN image URLs outside scripts/metadata
    final doc = html_parser.parse(html);
    for (final img in doc.querySelectorAll('img')) {
      final u = (img.attributes['src'] ?? img.attributes['data-src'] ?? '').trim();
      if (!u.startsWith('http')) continue;
      if (u.contains('/_f/') || u.contains('/static/') || u.contains('logo')) continue;
      if (seen.add(u)) {
        pages.add(MangaPageItem(url: u));
      }
    }
    return pages;
  }
}
