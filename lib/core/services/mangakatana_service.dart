import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;
import 'package:html/dom.dart' as html_dom;
import 'package:html/parser.dart' as html_parser;
import '../models/manga.dart';
import '../utils/manga_deduplicator.dart';
import '../utils/network_error_helper.dart';
import '../utils/search_relevance.dart';
import '../utils/text_encoding_helper.dart';
import 'doh_http_client.dart';

/// MangaKatana scraper providing trending/latest manga, search, chapters, and reader pages.
class MangaKatanaService {
  static const String _baseUrl = 'https://mangakatana.com';
  static const String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36';

  final http.Client _client;
  String? lastError;
  bool lastErrorIsConnection = false;

  MangaKatanaService({http.Client? client}) : _client = client ?? http.Client();

  Map<String, String> get standardHeaders => const {
        'User-Agent': _userAgent,
        'Referer': '$_baseUrl/',
      };

  Future<List<MangaSummary>> getLatestUpdates({
    int page = 1,
    bool includeNsfw = false,
  }) async {
    final url = page <= 1 ? '$_baseUrl/' : '$_baseUrl/latest/page/$page';
    final items = await _fetchListPage(url);
    return includeNsfw ? items : items.where((m) => !m.isNsfw).toList();
  }

  Future<List<MangaSummary>> getPopularManga({
    int page = 1,
    bool includeNsfw = false,
  }) async {
    final url = page <= 1 ? '$_baseUrl/manga' : '$_baseUrl/manga/page/$page';
    final items = await _fetchListPage(url);
    return includeNsfw ? items : items.where((m) => !m.isNsfw).toList();
  }

  static String _absUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    if (trimmed.startsWith('//')) return 'https:$trimmed';
    return '$_baseUrl${trimmed.startsWith('/') ? '' : '/'}$trimmed';
  }

  Future<List<MangaSummary>> fetchAuthorWorksByUrl(
    String authorUrl, {
    String? authorName,
    List<String> aliasQueries = const [],
    bool includeNsfw = false,
  }) async {
    final resolved = _absUrl(authorUrl);
    if (resolved.isEmpty) return [];
    final isVerifiedAuthorUrl = resolved.toLowerCase().contains('/author/');
    final items = await _fetchListPage(
      resolved,
      authorFilter: authorName,
      aliasQueries: aliasQueries,
      allowAuthorlessFromHeading: true,
      isVerifiedAuthorUrl: isVerifiedAuthorUrl,
    );
    return includeNsfw ? items : items.where((m) => !m.isNsfw).toList();
  }

  Future<List<MangaSummary>> searchManga(
    String query, {
    int page = 1,
    bool byAuthor = false,
    bool includeNsfw = false,
    List<String> aliasQueries = const [],
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return [];
    final searchBy = byAuthor ? 'author' : 'book_name';
    final url =
        '$_baseUrl/?search=${Uri.encodeComponent(trimmed)}&search_by=$searchBy${page > 1 ? "&page=$page" : ""}';
    final items = await _fetchListPage(
      url,
      authorFilter: byAuthor ? trimmed : null,
      aliasQueries: byAuthor ? aliasQueries : const [],
      allowAuthorlessFromHeading: false,
    );
    final safe = includeNsfw ? items : items.where((m) => !m.isNsfw).toList();
    if (byAuthor) return safe;
    return SearchRelevanceHelper.filterAndRank<MangaSummary>(
      safe,
      trimmed,
      (m) => [m.title, ...m.altTitles],
      extraQueries: aliasQueries,
    );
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

  Future<List<MangaSummary>> _fetchListPage(
    String url, {
    String? authorFilter,
    List<String> aliasQueries = const [],
    bool allowAuthorlessFromHeading = false,
    bool isVerifiedAuthorUrl = false,
  }) async {
    lastError = null;
    lastErrorIsConnection = false;
    try {
      final fetched = await _getWithRedirects(
        Uri.parse(url),
        headers: standardHeaders,
      );
      final res = fetched.response;
      if (res.statusCode != 200) {
        lastError = 'MangaKatana returned HTTP ${res.statusCode}. Please try again.';
        debugPrint('[MangaKatana] HTTP ${res.statusCode} for $url');
        return [];
      }
      return parseListHtml(
        decodeHttpBody(res),
        authorFilter: authorFilter,
        aliasQueries: aliasQueries,
        allowAuthorlessFromHeading: allowAuthorlessFromHeading,
        isVerifiedAuthorUrl: isVerifiedAuthorUrl,
        responseUri: fetched.finalUri,
      );
    } catch (e) {
      debugPrint('[MangaKatana] Request error for $url: $e');
      final isConn = NetworkErrorHelper.isConnectionError(e);
      lastErrorIsConnection = isConn;
      lastError = NetworkErrorHelper.sanitizeErrorMessage(
        sourceName: 'MangaKatana',
        isConnectionError: isConn,
        isDohEnabled: DohHttpClient.useDnsOverHttps,
      );
      return [];
    }
  }

  static String _extractImgUrl(html_dom.Element? imgEl) {
    if (imgEl == null) return '';
    for (final attr in const ['data-lazy-src', 'data-src', 'data-original', 'src']) {
      final raw = (imgEl.attributes[attr] ?? '').trim();
      if (raw.isEmpty) continue;
      if (raw.startsWith('data:image')) continue;
      if (raw.toLowerCase().contains('blank.gif')) continue;
      return raw.startsWith('//') ? 'https:$raw' : raw;
    }
    return '';
  }

  static bool _isDirectoryPath(Uri? uri) {
    if (uri == null) return false;
    final p = uri.path.toLowerCase();
    return p.isEmpty ||
        p == '/' ||
        p == '/latest' ||
        p == '/latest/' ||
        p == '/manga' ||
        p == '/manga/' ||
        p == '/new-manga' ||
        p == '/new-manga/' ||
        p == '/hot-manga' ||
        p == '/hot-manga/';
  }

  static bool _looksLikeDirectoryLabel(String text) {
    final lower = text.toLowerCase();
    return lower.contains('latest updates') ||
        lower.contains('hot manga') ||
        lower.contains('manga directory') ||
        lower.contains('new manga');
  }

  static List<MangaSummary> parseListHtml(
    String html, {
    String? authorFilter,
    List<String> aliasQueries = const [],
    bool allowAuthorlessFromHeading = false,
    bool isVerifiedAuthorUrl = false,
    Uri? responseUri,
  }) {
    final doc = html_parser.parse(html);
    final authorAliases = <String>[
      if (authorFilter != null && authorFilter.trim().isNotEmpty) authorFilter.trim(),
      for (final a in aliasQueries)
        if (a.trim().isNotEmpty) a.trim(),
    ];

    // Direct redirect to single manga page on exact-title/single-work search:
    // detect before scanning `.item[data-id]` so sidebar "More from Author"
    // cards never masquerade as search hits.
    if (doc.querySelector('#book_list') == null) {
      final heading = doc.querySelector('div.info h1.heading, h1.heading')?.text.trim();
      final canonical = doc.querySelector('link[rel="canonical"]')?.attributes['href'] ??
          doc.querySelector('meta[property="og:url"]')?.attributes['content'] ??
          '';
      if (heading != null && heading.isNotEmpty && canonical.contains('/manga/')) {
        final authors = doc
            .querySelectorAll('div.info .authors a, div.info .author a, .meta .authors a, .authors a')
            .map((e) => e.text.trim())
            .where((s) => s.isNotEmpty)
            .toList();
        if (authorAliases.isNotEmpty &&
            !MangaDeduplicator.authorMatchesAnyAlias(authorAliases, authors)) {
          return const [];
        }
        final cover = _extractImgUrl(doc.querySelector('.cover img'));
        final altRaw = doc.querySelector('.alt_name')?.text.trim() ?? '';
        final altTitles = altRaw
            .split(';')
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList();
        final genreText = doc
            .querySelectorAll('div.info .genres a, .meta_val .genres a, .meta .genres a')
            .map((e) => e.text.trim().toLowerCase())
            .toList();
        final hasNsfw = genreText.any((g) =>
            g == 'hentai' || g == 'smut' || g == 'adult' || g == 'ecchi');
        final status = doc.querySelector('.d-cell-small .value.status, .status')?.text.trim() ?? '';
        return [
          MangaSummary(
            id: RegExp(r'\.(\d+)$').firstMatch(canonical)?.group(1) ?? canonical,
            title: heading,
            url: canonical,
            coverImage: cover,
            altTitles: altTitles,
            authors: authors,
            status: status.isNotEmpty ? status : 'Unknown',
            source: 'mangakatana',
            isNsfw: hasNsfw,
          ),
        ];
      }
    }

    bool dedicatedAuthorHeadingMatch = false;
    bool verifiedAuthorEndpoint = isVerifiedAuthorUrl;
    if (authorAliases.isNotEmpty || isVerifiedAuthorUrl) {
      if (_isDirectoryPath(responseUri) &&
          (responseUri?.queryParameters['search'] ?? '').isEmpty) {
        return const [];
      }
      if (isVerifiedAuthorUrl &&
          responseUri != null &&
          !responseUri.path.toLowerCase().contains('/author/')) {
        return const [];
      }
      final canonicalUrl = doc.querySelector('link[rel="canonical"]')?.attributes['href'] ??
          doc.querySelector('meta[property="og:url"]')?.attributes['content'] ??
          '';
      if (canonicalUrl.isNotEmpty) {
        final canUri = Uri.tryParse(canonicalUrl);
        if (_isDirectoryPath(canUri) &&
            (canUri?.queryParameters['search'] ?? '').isEmpty) {
          return const [];
        }
        final canPath = canUri?.path.toLowerCase() ?? '';
        if (isVerifiedAuthorUrl && !canPath.contains('/author/')) {
          return const [];
        }
        if (canPath.contains('/author/')) {
          verifiedAuthorEndpoint = true;
        }
      }
      if ((responseUri?.path.toLowerCase() ?? '').contains('/author/')) {
        verifiedAuthorEndpoint = true;
      }

      // Dedicated author heading elements only — never match <title> or <input value="...">.
      final dedicatedHeadings = doc
          .querySelectorAll('#book_list .heading, div.info h1.heading, .author-title, .author_name, h1, h2.heading')
          .map((e) => e.text.replaceAll(RegExp(r'\s+'), ' ').trim())
          .where((t) => t.isNotEmpty)
          .toList();
      if (dedicatedHeadings.any(_looksLikeDirectoryLabel)) {
        return const [];
      }
      final titleText = doc.querySelector('title')?.text.trim() ?? '';
      if (_looksLikeDirectoryLabel(titleText) && dedicatedHeadings.isEmpty) {
        return const [];
      }
      if (allowAuthorlessFromHeading && authorAliases.isNotEmpty) {
        dedicatedAuthorHeadingMatch = dedicatedHeadings.any((h) {
          if (_looksLikeDirectoryLabel(h)) return false;
          final stripped = h
              .replaceFirst(
                RegExp(
                  r'^(?:author|writer|artist|mangaka|works\s+by|manga\s+by|by)\s*[:\-]?\s*',
                  caseSensitive: false,
                ),
                '',
              )
              .trim();
          return MangaDeduplicator.authorMatchesAnyAlias(
            authorAliases,
            [if (stripped.isNotEmpty) stripped, h],
          );
        });
      }
    }

    // Scope strictly to direct `.item` children inside `#book_list` so
    // `#hot_book`, `#hot_update`, and sidebar containers can never leak in.
    final bookList = doc.querySelector('#book_list');
    final items = bookList == null
        ? const <html_dom.Element>[]
        : bookList.children
            .where((el) => el.classes.contains('item'))
            .toList();
    final results = <MangaSummary>[];
    final seenUrls = <String>{};

    for (final item in items) {
      final titleLink = item.querySelector('h3.title a, .title a');
      final href = titleLink?.attributes['href'] ??
          item.querySelector('.wrap_img a')?.attributes['href'] ??
          '';
      if (href.isEmpty || !href.contains('/manga/')) continue;
      if (!seenUrls.add(href)) continue;

      final title = titleLink?.text.trim() ?? '';
      if (title.isEmpty) continue;

      var authors = item
          .querySelectorAll('.author a, .authors a, .author')
          .map((e) => e.text.trim())
          .where((s) => s.isNotEmpty)
          .toSet()
          .toList();

      if (authorAliases.isNotEmpty) {
        if (authors.isNotEmpty) {
          if (!MangaDeduplicator.authorMatchesAnyAlias(authorAliases, authors)) {
            continue;
          }
        } else if (!dedicatedAuthorHeadingMatch && !verifiedAuthorEndpoint) {
          // Fail-closed: never accept cards missing author metadata on generic directory/search HTML.
          continue;
        } else {
          authors = [authorAliases.first];
        }
      }

      final imgEl = item.querySelector('.wrap_img img');
      final cover = _extractImgUrl(imgEl);

      final altRaw = item.querySelector('.alt_name')?.text.trim() ?? '';
      final altTitles = altRaw
          .split(';')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();

      final chEl = item.querySelector('.chapter a, .chapters .chapter a');
      final latestCh = chEl?.text.trim() ?? '';
      final latestChUrl = chEl?.attributes['href'];

      final statusEl = item.querySelector('.status');
      final status = statusEl?.text.trim() ?? '';

      final id = item.attributes['data-id'] ??
          RegExp(r'\.(\d+)$').firstMatch(href)?.group(1) ??
          href;
      final genreText = item.querySelectorAll('.genres a, .genre').map((e) => e.text.toLowerCase()).join(' ');
      final hasNsfw = genreText.contains('hentai') ||
          genreText.contains('smut') ||
          genreText.contains('adult');

      results.add(MangaSummary(
        id: id,
        title: title,
        url: href.startsWith('http') ? href : '$_baseUrl$href',
        coverImage: cover,
        latestChapter: latestCh,
        latestChapterUrl: latestChUrl ?? '',
        status: status.isNotEmpty ? status : 'Unknown',
        source: 'mangakatana',
        altTitles: altTitles,
        authors: authors,
        isNsfw: hasNsfw,
      ));
    }

    return results;
  }

  Future<MangaDetail?> getMangaDetail(MangaSummary summary) async {
    lastError = null;
    lastErrorIsConnection = false;
    try {
      final res = await _client
          .get(Uri.parse(summary.url), headers: standardHeaders)
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) {
        lastError = 'MangaKatana returned HTTP ${res.statusCode}. Please try again.';
        debugPrint('[MangaKatana] Detail HTTP ${res.statusCode} for ${summary.url}');
        return null;
      }
      return parseDetailHtml(decodeHttpBody(res), summary);
    } catch (e) {
      debugPrint('[MangaKatana] Detail error for ${summary.url}: $e');
      final isConn = NetworkErrorHelper.isConnectionError(e);
      lastErrorIsConnection = isConn;
      lastError = NetworkErrorHelper.sanitizeErrorMessage(
        sourceName: 'MangaKatana',
        isConnectionError: isConn,
        isDohEnabled: DohHttpClient.useDnsOverHttps,
      );
      return null;
    }
  }

  static MangaDetail parseDetailHtml(String html, MangaSummary summary) {
    final doc = html_parser.parse(html);
    final infoTitle = doc.querySelector('div.info h1.heading')?.text.trim();
    final extractedCover = _extractImgUrl(doc.querySelector('.cover img'));
    final cover = extractedCover.isNotEmpty ? extractedCover : summary.coverImage;
    final authorList = <String>[];
    final seenAuthors = <String>{};
    final authorUrls = <String, String>{};
    for (final a in doc.querySelectorAll(
      'div.info .authors a, div.info .author a, .meta .authors a, .authors a, .author a',
    )) {
      final name = a.text.trim();
      if (name.isEmpty) continue;
      final norm = MangaDeduplicator.normalizeAuthor(name);
      final href = (a.attributes['href'] ?? '').trim();
      if (norm.isNotEmpty && href.isNotEmpty) {
        authorUrls.putIfAbsent(norm, () => _absUrl(href));
      }
      if (seenAuthors.add(name.toLowerCase())) {
        authorList.add(name);
      }
    }
    final authors = authorList.join(', ');
    final altRaw = doc.querySelector('.alt_name')?.text.trim() ?? '';
    final altNames = altRaw
        .split(';')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    final status = doc.querySelector('.d-cell-small .value.status, .status')?.text.trim() ??
        summary.status;
    final genres = doc
        .querySelectorAll('div.info .genres a, .meta_val .genres a, .meta .genres a')
        .map((e) => e.text.trim())
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList();
    final desc = doc.querySelector('.summary p')?.text.trim() ?? '';

    final chapters = <MangaChapter>[];
    final seenCh = <String>{};
    final rows = doc.querySelectorAll('.chapters table tr, .chapters .chapter');
    for (final row in rows) {
      final link = row.querySelector('a');
      final chUrl = link?.attributes['href'] ?? '';
      final chTitle = link?.text.trim() ?? '';
      if (chUrl.isEmpty || chTitle.isEmpty) continue;
      if (!seenCh.add(chUrl)) continue;

      final dateText = row.querySelector('.update_time')?.text.trim();
      final numMatch = RegExp(r'(?:c|ch(?:apter)?[\s:]*)([0-9]+(?:\.[0-9]+)?)', caseSensitive: false)
          .firstMatch('$chUrl $chTitle');
      final chNum = double.tryParse(numMatch?.group(1) ?? '') ?? (chapters.length + 1).toDouble();

      chapters.add(MangaChapter(
        title: chTitle,
        url: chUrl.startsWith('http') ? chUrl : '$_baseUrl$chUrl',
        chapterNumber: chNum,
        uploadDate: dateText,
      ));
    }

    return MangaDetail(
      summary: MangaSummary(
        id: summary.id,
        title: (infoTitle != null && infoTitle.isNotEmpty) ? infoTitle : summary.title,
        url: summary.url,
        coverImage: cover,
        latestChapter: summary.latestChapter,
        latestChapterUrl: summary.latestChapterUrl,
        status: status.isNotEmpty ? status : 'Unknown',
        source: summary.source,
      ),
      authors: authors,
      description: desc,
      genres: genres,
      altNames: altNames,
      chapters: chapters,
      authorUrls: authorUrls,
    );
  }

  Future<String?> fetchCoverForUrl(String mangaUrl) async {
    if (!mangaUrl.startsWith('http')) return null;
    try {
      final res = await _client
          .get(Uri.parse(mangaUrl), headers: standardHeaders)
          .timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) return null;
      final doc = html_parser.parse(decodeHttpBody(res));
      final coverEl = doc.querySelector('.cover img, #single_book .cover img');
      final extracted = _extractImgUrl(coverEl);
      final cover = extracted.isNotEmpty
          ? extracted
          : (doc.querySelector('meta[property="og:image"]')?.attributes['content'] ?? '');
      if (cover.trim().isEmpty) return null;
      return cover.startsWith('http') ? cover : '$_baseUrl$cover';
    } catch (_) {
      return null;
    }
  }

  Future<List<String>> getChapterPages(String chapterUrl) async {
    try {
      final res = await _client
          .get(Uri.parse(chapterUrl), headers: standardHeaders)
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return [];
      return parseChapterPagesHtml(decodeHttpBody(res));
    } catch (_) {
      return [];
    }
  }

  static List<String> parseChapterPagesHtml(String html) {
    // MangaKatana embeds page image arrays as `var thzq=[...]` (primary) or `var ytaw=[...]`
    final primary = RegExp(r'var\s+thzq\s*=\s*\[([^\]]+)\]').firstMatch(html);
    final secondary = primary ?? RegExp(r'var\s+ytaw\s*=\s*\[([^\]]+)\]').firstMatch(html);
    if (secondary == null) return [];

    final arrayContent = secondary.group(1) ?? '';
    final urls = <String>[];
    for (final m in RegExp(r'''['"](https?://[^'"]+)['"]''').allMatches(arrayContent)) {
      final u = m.group(1);
      if (u != null && u.isNotEmpty && !urls.contains(u)) {
        urls.add(u);
      }
    }
    return urls;
  }
}
