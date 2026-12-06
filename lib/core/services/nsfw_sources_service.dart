import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:html/parser.dart' as html_parser;
import '../models/anime.dart';
import '../models/manga.dart';
import '../models/stream_source.dart';

/// Represents a playable 18+ video post (only available when `showNsfw == true`).
class NsfwVideoItem {
  final String id;
  final String title;
  final String thumbnailUrl;
  final String pageUrl;
  final String source; // 'amateursubs' or 'hentaitv'
  final String? directVideoUrl;
  final String durationLabel;

  const NsfwVideoItem({
    required this.id,
    required this.title,
    required this.thumbnailUrl,
    required this.pageUrl,
    required this.source,
    this.directVideoUrl,
    this.durationLabel = '',
  });
}

/// Strictly gated 18+ / NSFW-only sources:
/// - Manga / Doujinshi: E-Hentai (`e-hentai.org`) + Hitomi metadata (`hitomi.la` over DoH)
/// - Video Hentai: AmateurSubs (`amateursubs.com` direct 1080p MP4) + Hentai.tv (`hentai.tv` + `nhplayer`)
///
/// Every method IMMEDIATELY returns empty when `includeNsfw == false`.
class NsfwSourcesService {
  static const String _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  final http.Client _client;

  NsfwSourcesService({http.Client? client}) : _client = client ?? http.Client();

  // ================= E-HENTAI MANGA / DOUJINSHI =================

  Future<List<MangaSummary>> browseEHentai({
    int page = 1,
    String query = '',
    required bool includeNsfw,
  }) async {
    if (!includeNsfw) return const [];
    final pIdx = (page - 1).clamp(0, 500);
    final q = query.trim();
    final url = q.isNotEmpty
        ? 'https://e-hentai.org/?inline_set=dm_t&f_search=${Uri.encodeQueryComponent(q)}&page=$pIdx'
        : 'https://e-hentai.org/?inline_set=dm_t&page=$pIdx';
    try {
      final res = await _client
          .get(Uri.parse(url), headers: {'User-Agent': _ua, 'Cookie': 'nw=1'})
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) return const [];
      return parseEHentaiListHtml(res.body);
    } catch (_) {
      return const [];
    }
  }

  static List<MangaSummary> parseEHentaiListHtml(String html) {
    final doc = html_parser.parse(html);
    final rows = doc.querySelectorAll('table.itg tr, .gl1t, .gl3t');
    final out = <MangaSummary>[];
    final seen = <String>{};

    for (final row in rows) {
      final linkEl = row.querySelector('a[href*="/g/"]');
      final href = linkEl?.attributes['href'] ?? '';
      final gm = RegExp(r'/g/(\d+)/([a-f0-9]+)/?').firstMatch(href);
      if (gm == null) continue;
      final gid = gm.group(1)!;
      final token = gm.group(2)!;
      final id = '$gid/$token';
      if (!seen.add(id)) continue;

      final imgEl = row.querySelector('img');
      final title = (row.querySelector('.glink')?.text ??
              imgEl?.attributes['title'] ??
              imgEl?.attributes['alt'] ??
              linkEl?.text ??
              '')
          .trim();
      if (title.isEmpty) continue;
      final cover = (imgEl?.attributes['data-src'] ?? imgEl?.attributes['src'] ?? '').trim();
      final pageText = row.querySelector('.gl4t, .gl4c')?.text.trim() ?? '';
      final pageMatch = RegExp(r'(\d+)\s*pages', caseSensitive: false).firstMatch(row.text);
      final latestLabel = pageMatch != null
          ? '${pageMatch.group(1)} pages'
          : (pageText.isNotEmpty ? pageText : 'Gallery');

      out.add(MangaSummary(
        id: id,
        title: title,
        url: 'https://e-hentai.org/g/$gid/$token/',
        coverImage: cover,
        latestChapter: latestLabel,
        status: 'Doujinshi',
        source: 'ehentai',
        type: 'manga',
        isNsfw: true,
      ));
    }
    return out;
  }

  Future<MangaDetail?> getEHentaiDetail(
    MangaSummary summary, {
    required bool includeNsfw,
  }) async {
    if (!includeNsfw) return null;
    try {
      final url = summary.url.startsWith('http')
          ? summary.url
          : 'https://e-hentai.org/g/${summary.id}/';
      final res = await _client
          .get(Uri.parse(url), headers: {'User-Agent': _ua, 'Cookie': 'nw=1'})
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) return null;
      return parseEHentaiDetailHtml(summary, res.body);
    } catch (_) {
      return null;
    }
  }

  static MangaDetail parseEHentaiDetailHtml(MangaSummary summary, String html) {
    final doc = html_parser.parse(html);
    final coverStyle = doc.querySelector('#gd1 div')?.attributes['style'] ?? '';
    final coverMatch = RegExp(r'url\(([^)]+)\)').firstMatch(coverStyle);
    final cover = (coverMatch?.group(1)?.replaceAll('"', '').replaceAll("'", '').trim() ?? '')
            .isNotEmpty
        ? coverMatch!.group(1)!.replaceAll('"', '').replaceAll("'", '').trim()
        : summary.coverImage;
    final tags = doc.querySelectorAll('#taglist a').map((a) => a.text.trim()).where((s) => s.isNotEmpty).toList();

    final readerLinks = <String>[];
    final seen = <String>{};
    for (final a in doc.querySelectorAll('a[href*="/s/"]')) {
      final href = a.attributes['href'] ?? '';
      if (href.contains('/s/') && seen.add(href)) {
        readerLinks.add(href);
      }
    }

    // Group gallery into clean virtual 20-page reader parts or single gallery chapter
    final encodedPages = readerLinks.join('|');
    final chapters = <MangaChapter>[
      MangaChapter(
        id: summary.id,
        title: 'Full Gallery (${readerLinks.length} pages${readerLinks.length >= 40 ? '+' : ''})',
        url: encodedPages.isNotEmpty ? 'ehpages::$encodedPages' : summary.url,
        chapterNumber: 1,
      ),
    ];

    return MangaDetail(
      summary: summary.copyWith(coverImage: cover, isNsfw: true),
      description: 'E-Hentai Gallery',
      genres: tags.take(10).toList(),
      chapters: chapters,
    );
  }

  /// Resolves E-Hentai `ehpages::url1|url2...` links to actual `hath.network` / CDN image URLs.
  Future<List<String>> resolveEHentaiPages(
    String chapterUrl, {
    required bool includeNsfw,
    int maxPages = 45,
  }) async {
    if (!includeNsfw) return const [];
    List<String> readerLinks;
    if (chapterUrl.startsWith('ehpages::')) {
      readerLinks = chapterUrl.substring('ehpages::'.length).split('|').where((u) => u.startsWith('http')).toList();
    } else {
      final res = await _client
          .get(Uri.parse(chapterUrl), headers: {'User-Agent': _ua, 'Cookie': 'nw=1'})
          .timeout(const Duration(seconds: 12));
      readerLinks = RegExp(r'https://e-hentai\.org/s/[a-f0-9]+/\d+-\d+')
          .allMatches(res.body)
          .map((m) => m.group(0)!)
          .toSet()
          .toList();
    }

    final limited = readerLinks.take(maxPages).toList();
    final images = <String>[];
    // Batch resolve 4 reader pages at a time cleanly
    for (int i = 0; i < limited.length; i += 4) {
      final chunk = limited.sublist(i, (i + 4).clamp(0, limited.length));
      final batch = await Future.wait(chunk.map((pageUrl) async {
        try {
          final r = await _client
              .get(Uri.parse(pageUrl), headers: {'User-Agent': _ua, 'Cookie': 'nw=1'})
              .timeout(const Duration(seconds: 10));
          if (r.statusCode != 200) return null;
          final doc = html_parser.parse(r.body);
          return doc.querySelector('img#img')?.attributes['src'];
        } catch (_) {
          return null;
        }
      }));
      for (final img in batch) {
        if (img != null && img.isNotEmpty) images.add(img);
      }
    }
    return images;
  }

  // ================= NHENTAI API V2 (18+ ONLY) =================

  Future<List<MangaSummary>> browseNHentai({
    int page = 1,
    String query = '',
    required bool includeNsfw,
  }) async {
    if (!includeNsfw) return const [];
    final q = query.trim();
    final url = q.isNotEmpty
        ? 'https://nhentai.net/api/v2/search?query=${Uri.encodeQueryComponent(q)}&page=$page'
        : 'https://nhentai.net/api/v2/galleries?page=$page';
    try {
      final res = await _client
          .get(Uri.parse(url), headers: {'User-Agent': _ua, 'Referer': 'https://nhentai.net/'})
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) return const [];
      final decoded = jsonDecode(res.body);
      if (decoded is! Map<String, dynamic>) return const [];
      return parseNHentaiListJson(decoded);
    } catch (_) {
      return const [];
    }
  }

  static List<MangaSummary> parseNHentaiListJson(Map<String, dynamic> json) {
    final result = (json['result'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>();
    final out = <MangaSummary>[];
    for (final item in result) {
      final id = (item['id'] ?? '').toString().trim();
      if (id.isEmpty) continue;

      String title = '';
      if (item['english_title'] is String && (item['english_title'] as String).trim().isNotEmpty) {
        title = (item['english_title'] as String).trim();
      } else if (item['title'] is Map<String, dynamic>) {
        final t = item['title'] as Map<String, dynamic>;
        title = (t['pretty'] ?? t['english'] ?? t['japanese'] ?? '').toString().trim();
      } else if (item['japanese_title'] is String) {
        title = (item['japanese_title'] as String).trim();
      }
      if (title.isEmpty) continue;

      String thumbPath = '';
      final rawThumb = item['thumbnail'];
      if (rawThumb is String) {
        thumbPath = rawThumb.trim();
      } else if (rawThumb is Map<String, dynamic>) {
        thumbPath = (rawThumb['path'] ?? '').toString().trim();
      }
      final coverUrl = thumbPath.isNotEmpty
          ? (thumbPath.startsWith('http') ? thumbPath : 'https://t3.nhentai.net/$thumbPath')
          : '';
      final numPages = (item['num_pages'] as num?)?.toInt() ?? 0;

      out.add(MangaSummary(
        id: id,
        title: title,
        url: 'https://nhentai.net/g/$id/',
        coverImage: coverUrl,
        latestChapter: numPages > 0 ? '$numPages pages' : 'Gallery',
        status: 'Doujinshi',
        source: 'nhentai',
        type: 'manga',
        isNsfw: true,
      ));
    }
    return out;
  }

  Future<MangaDetail?> getNHentaiDetail(
    MangaSummary summary, {
    required bool includeNsfw,
  }) async {
    if (!includeNsfw) return null;
    try {
      final res = await _client
          .get(
            Uri.parse('https://nhentai.net/api/v2/galleries/${summary.id}'),
            headers: {'User-Agent': _ua, 'Referer': 'https://nhentai.net/'},
          )
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) return null;
      final decoded = jsonDecode(res.body);
      if (decoded is! Map<String, dynamic>) return null;
      return parseNHentaiDetailJson(summary, decoded);
    } catch (_) {
      return null;
    }
  }

  static MangaDetail parseNHentaiDetailJson(
    MangaSummary summary,
    Map<String, dynamic> json,
  ) {
    final tObj = json['title'] as Map<String, dynamic>? ?? const {};
    final eng = (tObj['english'] ?? '').toString().trim();
    final jp = (tObj['japanese'] ?? '').toString().trim();
    final rawThumb = json['thumbnail'];
    final thumbPath = rawThumb is Map<String, dynamic>
        ? (rawThumb['path'] ?? '').toString().trim()
        : (rawThumb is String ? rawThumb.trim() : '');
    final coverUrl = thumbPath.isNotEmpty
        ? (thumbPath.startsWith('http') ? thumbPath : 'https://t3.nhentai.net/$thumbPath')
        : summary.coverImage;

    final tags = <String>[];
    final artists = <String>[];
    for (final tag in (json['tags'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>()) {
      final type = (tag['type'] ?? '').toString();
      final name = (tag['name'] ?? '').toString().trim();
      if (name.isEmpty) continue;
      if (type == 'artist') {
        artists.add(name);
      } else if (type == 'tag' || type == 'parody') {
        tags.add(name);
      }
    }

    final pageUrls = <String>[];
    for (final p in (json['pages'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>()) {
      final path = (p['path'] ?? '').toString().trim();
      if (path.isNotEmpty) {
        pageUrls.add(path.startsWith('http') ? path : 'https://i3.nhentai.net/$path');
      }
    }

    final chapters = <MangaChapter>[
      MangaChapter(
        id: summary.id,
        title: 'Full Gallery (${pageUrls.length} pages)',
        url: pageUrls.isNotEmpty ? 'nhpages::${pageUrls.join('|')}' : summary.id,
        chapterNumber: 1,
      ),
    ];

    return MangaDetail(
      summary: summary.copyWith(
        title: eng.isNotEmpty ? eng : summary.title,
        coverImage: coverUrl,
        altTitles: jp.isNotEmpty ? [jp] : summary.altTitles,
        authors: artists,
        isNsfw: true,
      ),
      authors: artists.join(', '),
      artists: artists,
      description: 'nHentai Gallery #${summary.id}',
      genres: tags.take(12).toList(),
      tags: tags,
      chapters: chapters,
    );
  }

  Future<List<String>> resolveNHentaiPages(
    String chapterUrl, {
    required bool includeNsfw,
  }) async {
    if (!includeNsfw) return const [];
    if (chapterUrl.startsWith('nhpages::')) {
      return chapterUrl
          .substring('nhpages::'.length)
          .split('|')
          .where((u) => u.startsWith('http'))
          .toList();
    }
    try {
      final id = chapterUrl.replaceAll(RegExp(r'\D'), '');
      if (id.isEmpty) return const [];
      final detail = await getNHentaiDetail(
        MangaSummary(id: id, title: id, url: '', coverImage: '', source: 'nhentai', isNsfw: true),
        includeNsfw: true,
      );
      if (detail == null || detail.chapters.isEmpty) return const [];
      final chUrl = detail.chapters.first.url;
      if (chUrl.startsWith('nhpages::')) {
        return chUrl
            .substring('nhpages::'.length)
            .split('|')
            .where((u) => u.startsWith('http'))
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  // ================= HITOMI.LA METADATA (DOH-ASSISTED + CHUNKED DECODE) =================

  Future<String?> _resolveHitomiIp() async {
    try {
      final dohRes = await _client
          .get(
            Uri.parse('https://cloudflare-dns.com/dns-query?name=ltn.gold-usergeneratedcontent.net&type=A'),
            headers: {'Accept': 'application/dns-json'},
          )
          .timeout(const Duration(seconds: 6));
      if (dohRes.statusCode != 200) return null;
      final dohJson = jsonDecode(dohRes.body) as Map<String, dynamic>;
      return ((dohJson['Answer'] as List<dynamic>?)?.firstOrNull as Map?)?['data']?.toString();
    } catch (_) {
      return null;
    }
  }

  Future<List<MangaSummary>> browseHitomi({
    int page = 1,
    String query = '',
    required bool includeNsfw,
  }) async {
    if (!includeNsfw) return const [];
    try {
      final ip = await _resolveHitomiIp();
      if (ip == null || ip.isEmpty) return const [];

      final qRaw = query.trim().toLowerCase();
      final qSlug = Uri.encodeComponent(qRaw.replaceAll(RegExp(r'\s+'), ' '));
      final offset = ((page - 1) * 48).clamp(0, 8000);

      // Try artist/tag nozomi index first when searching so artist queries find actual Hitomi galleries
      final nozomiPaths = qRaw.isNotEmpty
          ? [
              '/artist/$qSlug-all.nozomi',
              '/tag/$qSlug-all.nozomi',
              '/index-all.nozomi',
            ]
          : ['/index-all.nozomi'];

      List<int> ids = [];
      for (final nozPath in nozomiPaths) {
        final sock = await SecureSocket.connect(ip, 443, onBadCertificate: (_) => true)
            .timeout(const Duration(seconds: 4));
        try {
          sock.write(
            'GET $nozPath HTTP/1.1\r\n'
            'Host: ltn.gold-usergeneratedcontent.net\r\n'
            'Range: bytes=$offset-${offset + 47}\r\n'
            'User-Agent: $_ua\r\nConnection: close\r\n\r\n',
          );
          await sock.flush();
          final raw = await sock.fold<List<int>>([], (a, b) => a..addAll(b));
          final hdrEnd = _findHeaderSplit(raw);
          if (hdrEnd > 0) {
            final status = ascii.decode(raw.sublist(0, hdrEnd), allowInvalid: true);
            if (!status.contains(' 200 ') && !status.contains(' 206 ')) continue;
          }
          final payload = _extractHttpPayloadBytes(raw);
          for (int i = 0; i + 3 < payload.length; i += 4) {
            final id = (payload[i] << 24) | (payload[i + 1] << 16) | (payload[i + 2] << 8) | payload[i + 3];
            if (id > 0) ids.add(id);
          }
          if (ids.isNotEmpty) break;
        } finally {
          await sock.close();
        }
      }
      if (ids.isEmpty) return const [];

      final isSpecificIndex = qRaw.isNotEmpty && !nozomiPaths.first.contains('index-all');
      final metas = await Future.wait(ids.take(10).map((id) => _fetchHitomiGalleryMeta(ip, id)));
      final out = <MangaSummary>[];
      for (int i = 0; i < metas.length; i++) {
        final id = ids[i];
        final meta = metas[i];
        if (meta == null) continue;
        final title = (meta['title'] ?? '').toString().trim();
        if (title.isEmpty) continue;
        final artists = ((meta['artists'] as List<dynamic>?) ?? const [])
            .whereType<Map>()
            .map((a) => (a['artist'] ?? '').toString().trim())
            .where((s) => s.isNotEmpty)
            .toList();
        if (qRaw.isNotEmpty &&
            !isSpecificIndex &&
            !title.toLowerCase().contains(qRaw) &&
            !artists.any((a) => a.toLowerCase().contains(qRaw))) {
          continue;
        }
        final files = (meta['files'] as List<dynamic>?) ?? const [];
        out.add(MangaSummary(
          id: '$id',
          title: title,
          url: 'https://hitomi.la/galleries/$id.html',
          coverImage: '',
          authors: artists,
          latestChapter: files.isNotEmpty ? '${files.length} pages' : 'Gallery',
          status: 'Hitomi Gallery',
          source: 'hitomi',
          type: 'manga',
          isNsfw: true,
        ));
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<MangaDetail?> getHitomiDetail(
    MangaSummary summary, {
    required bool includeNsfw,
  }) async {
    if (!includeNsfw) return null;
    final id = int.tryParse(summary.id) ?? 0;
    if (id <= 0) return null;
    final ip = await _resolveHitomiIp();
    if (ip == null) return null;
    final meta = await _fetchHitomiGalleryMeta(ip, id);
    if (meta == null) return null;

    final tags = ((meta['tags'] as List<dynamic>?) ?? const [])
        .whereType<Map>()
        .map((t) => (t['tag'] ?? '').toString().trim())
        .where((s) => s.isNotEmpty)
        .toList();
    final files = ((meta['files'] as List<dynamic>?) ?? const [])
        .whereType<Map>()
        .map((f) => (f['hash'] ?? '').toString().trim())
        .where((h) => h.length >= 3)
        .toList();
    final artists = ((meta['artists'] as List<dynamic>?) ?? const [])
        .whereType<Map>()
        .map((a) => (a['artist'] ?? '').toString().trim())
        .where((s) => s.isNotEmpty)
        .toList();

    final urls = files.map((h) {
      final s1 = h.substring(h.length - 1);
      final s2 = h.substring(h.length - 3, h.length - 1);
      final sub = (int.tryParse(s2, radix: 16) ?? 0) % 2 == 0 ? 'w1' : 'w2';
      return 'https://$sub.gold-usergeneratedcontent.net/$s1/$s2/$h.webp';
    }).toList();

    return MangaDetail(
      summary: summary.copyWith(authors: artists, isNsfw: true),
      authors: artists.join(', '),
      artists: artists,
      description: 'Hitomi Gallery #$id',
      genres: tags.take(12).toList(),
      tags: tags,
      chapters: [
        MangaChapter(
          id: '$id',
          title: 'Full Gallery (${files.length} pages)',
          url: urls.isNotEmpty ? 'htpages::${urls.join('|')}' : summary.url,
          chapterNumber: 1,
        ),
      ],
    );
  }

  Future<List<String>> resolveHitomiPages(
    String chapterUrl, {
    required bool includeNsfw,
  }) async {
    if (!includeNsfw) return const [];
    if (chapterUrl.startsWith('htpages::')) {
      return chapterUrl
          .substring('htpages::'.length)
          .split('|')
          .where((u) => u.startsWith('http'))
          .toList();
    }
    return const [];
  }

  Future<Map<String, dynamic>?> _fetchHitomiGalleryMeta(String ip, int id) async {
    try {
      final sock = await SecureSocket.connect(ip, 443, onBadCertificate: (_) => true)
          .timeout(const Duration(seconds: 6));
      try {
        sock.write(
          'GET /galleries/$id.js HTTP/1.1\r\n'
          'Host: ltn.gold-usergeneratedcontent.net\r\n'
          'User-Agent: $_ua\r\nConnection: close\r\n\r\n',
        );
        await sock.flush();
        final raw = await sock.fold<List<int>>([], (a, b) => a..addAll(b));
        return parseHitomiGalleryHttpBytes(raw);
      } finally {
        await sock.close();
      }
    } catch (_) {
      return null;
    }
  }

  /// Decodes raw HTTP/1.1 response (including `Transfer-Encoding: chunked`) into Hitomi gallery JSON.
  static Map<String, dynamic>? parseHitomiGalleryHttpBytes(List<int> raw) {
    final payload = _extractHttpPayloadBytes(raw);
    final text = utf8.decode(payload, allowMalformed: true);
    final idx = text.indexOf('var galleryinfo = ');
    if (idx == -1) return null;
    var jsonStr = text.substring(idx + 'var galleryinfo = '.length).trim();
    if (jsonStr.endsWith(';')) {
      jsonStr = jsonStr.substring(0, jsonStr.length - 1).trim();
    }
    final decoded = jsonDecode(jsonStr);
    return decoded is Map<String, dynamic> ? decoded : null;
  }

  static List<int> _extractHttpPayloadBytes(List<int> raw) {
    final split = _findHeaderSplit(raw);
    if (split <= 0) return raw;
    final headerText = ascii.decode(raw.sublist(0, split), allowInvalid: true).toLowerCase();
    final body = raw.sublist(split);
    if (!headerText.contains('transfer-encoding: chunked')) {
      return body;
    }
    return dechunkHttpBytes(body);
  }

  static List<int> dechunkHttpBytes(List<int> body) {
    final out = <int>[];
    int i = 0;
    while (i < body.length) {
      int lineEnd = -1;
      for (int j = i; j < body.length - 1; j++) {
        if (body[j] == 13 && body[j + 1] == 10) {
          lineEnd = j;
          break;
        }
      }
      if (lineEnd == -1) break;
      final sizeLine = ascii
          .decode(body.sublist(i, lineEnd), allowInvalid: true)
          .split(';')
          .first
          .trim();
      final chunkSize = int.tryParse(sizeLine, radix: 16);
      if (chunkSize == null || chunkSize == 0) break;
      final dataStart = lineEnd + 2;
      final dataEnd = (dataStart + chunkSize).clamp(0, body.length);
      out.addAll(body.sublist(dataStart, dataEnd));
      i = dataEnd + 2; // skip trailing \r\n
    }
    return out.isNotEmpty ? out : body;
  }

  static int _findHeaderSplit(List<int> bytes) {
    for (int i = 0; i < bytes.length - 3; i++) {
      if (bytes[i] == 13 && bytes[i + 1] == 10 && bytes[i + 2] == 13 && bytes[i + 3] == 10) {
        return i + 4;
      }
    }
    return -1;
  }

  // ================= 18+ HENTAI VIDEO (AMATEURSUBS + HENTAI.TV) =================

  Future<List<NsfwVideoItem>> browseNsfwVideos({
    String source = 'all', // 'all', 'amateursubs', 'hentaitv'
    String query = '',
    int page = 1,
    required bool includeNsfw,
  }) async {
    if (!includeNsfw) return const [];
    if (source == 'amateursubs') {
      return _browseAmateurSubs(query: query, page: page);
    }
    if (source == 'hentaitv') {
      return _browseHentaiTv(query: query, page: page);
    }

    final results = await Future.wait([
      _browseAmateurSubs(query: query, page: page).catchError((_) => const <NsfwVideoItem>[]),
      _browseHentaiTv(query: query, page: page).catchError((_) => const <NsfwVideoItem>[]),
    ]);
    final out = <NsfwVideoItem>[];
    final a = results[0];
    final b = results[1];
    final maxLen = a.length > b.length ? a.length : b.length;
    for (int i = 0; i < maxLen; i++) {
      if (i < a.length) out.add(a[i]);
      if (i < b.length) out.add(b[i]);
    }
    return out;
  }

  Future<List<NsfwVideoItem>> _browseAmateurSubs({
    required String query,
    required int page,
  }) async {
    final uri = Uri.parse('https://amateursubs.com/wp-json/wp/v2/posts').replace(
      queryParameters: {
        'per_page': '20',
        'page': '$page',
        '_embed': '1',
        if (query.trim().isNotEmpty) 'search': query.trim(),
      },
    );
    try {
      final res = await _client
          .get(uri, headers: {'User-Agent': _ua})
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) return const [];
      final decoded = jsonDecode(res.body);
      if (decoded is! List) return const [];
      return parseAmateurSubsJson(decoded);
    } catch (_) {
      return const [];
    }
  }

  static List<NsfwVideoItem> parseAmateurSubsJson(List<dynamic> list) {
    final out = <NsfwVideoItem>[];
    for (final post in list.whereType<Map<String, dynamic>>()) {
      final id = post['id']?.toString() ?? '';
      final rawTitle = (post['title']?['rendered'] ?? '').toString();
      final title = html_parser.parseFragment(rawTitle).text?.trim() ?? rawTitle;
      if (id.isEmpty || title.isEmpty) continue;
      final pageUrl = (post['link'] ?? '').toString();
      final contentHtml = (post['content']?['rendered'] ?? '').toString();
      final mp4Match = RegExp(
        r'''(https?://[^\s"'<>\\]+\.(?:mp4|m3u8))''',
        caseSensitive: false,
      ).firstMatch(contentHtml);
      String thumb = '';
      final embeddedMedia = post['_embedded']?['wp:featuredmedia'];
      if (embeddedMedia is List && embeddedMedia.isNotEmpty) {
        thumb = (embeddedMedia.first['source_url'] ?? '').toString();
      }
      if (thumb.isEmpty) {
        thumb = RegExp(r'<img[^>]+src="([^"]+)"').firstMatch(contentHtml)?.group(1) ?? '';
      }

      out.add(NsfwVideoItem(
        id: 'ama_$id',
        title: title,
        thumbnailUrl: thumb,
        pageUrl: pageUrl,
        source: 'amateursubs',
        directVideoUrl: mp4Match?.group(1),
      ));
    }
    return out;
  }

  Future<List<NsfwVideoItem>> _browseHentaiTv({
    required String query,
    int page = 1,
  }) async {
    final q = query.trim();
    if (q.isNotEmpty) {
      if (page > 1) return const [];
      try {
        final res = await _client
            .get(
              Uri.parse('https://hentai.tv/api/search?q=${Uri.encodeQueryComponent(q)}&limit=40'),
              headers: {'User-Agent': _ua, 'Referer': 'https://hentai.tv/'},
            )
            .timeout(const Duration(seconds: 10));
        if (res.statusCode == 200) {
          final decoded = jsonDecode(res.body);
          if (decoded is Map<String, dynamic>) {
            final parsed = parseHentaiTvSearchJson(decoded);
            if (parsed.isNotEmpty) return parsed;
          }
        }
      } catch (_) {}
    }

    final url = page <= 1 ? 'https://hentai.tv/' : 'https://hentai.tv/browse?page=$page';
    try {
      final res = await _client
          .get(Uri.parse(url), headers: {'User-Agent': _ua})
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return const [];
      return parseHentaiTvHtml(res.body, query: q);
    } catch (_) {
      return const [];
    }
  }

  static List<NsfwVideoItem> parseHentaiTvSearchJson(Map<String, dynamic> json) {
    final list = (json['videos'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>();
    final out = <NsfwVideoItem>[];
    final seen = <String>{};
    for (final v in list) {
      final id = (v['id'] ?? '').toString().trim();
      final slug = (v['slug'] ?? '').toString().trim();
      final title = (v['title'] ?? '').toString().trim();
      if (slug.isEmpty || title.isEmpty || !seen.add(slug)) continue;
      final ep = v['ep']?.toString();
      final rawImg = (v['cover'] ?? v['thumb'] ?? '').toString().trim();
      final thumbUrl = rawImg.startsWith('http')
          ? rawImg
          : (rawImg.startsWith('/') ? 'https://hentai.tv$rawImg' : '');
      out.add(NsfwVideoItem(
        id: 'htv_${id.isNotEmpty ? id : slug}',
        title: ep != null && ep.isNotEmpty ? '$title (Ep $ep)' : title,
        thumbnailUrl: thumbUrl,
        pageUrl: 'https://hentai.tv/hentai/$slug',
        source: 'hentaitv',
        durationLabel: (v['duration'] ?? '').toString(),
      ));
    }
    return out;
  }

  static List<NsfwVideoItem> parseHentaiTvHtml(String html, {String query = ''}) {
    final out = <NsfwVideoItem>[];
    final seen = <String>{};
    final qLower = query.trim().toLowerCase();
    // Matches escaped or unescaped Next.js RSC items containing slug/title/ep
    final rx = RegExp(
      r'''\\?"id\\?":\\?"([^"\\]+)\\?",\\?"slug\\?":\\?"([^"\\]+-episode-\d+)\\?",\\?"title\\?":\\?"([^"\\]+)\\?"''',
    );
    for (final m in rx.allMatches(html)) {
      final id = m.group(1)!;
      final slug = m.group(2)!;
      final title = m.group(3)!;
      if (!seen.add(slug)) continue;
      if (qLower.isNotEmpty && !title.toLowerCase().contains(qLower)) continue;

      // Match poster artwork near slug or title
      final sliceStart = (m.start - 500).clamp(0, html.length);
      final sliceEnd = (m.end + 500).clamp(0, html.length);
      final window = html.substring(sliceStart, sliceEnd);
      final imgRel = RegExp(r'/uploads/media/[^"\\\s]+\.(?:jpg|jpeg|png|webp)').firstMatch(window)?.group(0) ?? '';
      final epNum = RegExp(r'episode-(\d+)').firstMatch(slug)?.group(1);

      out.add(NsfwVideoItem(
        id: 'htv_$id',
        title: epNum != null ? '$title (Ep $epNum)' : title,
        thumbnailUrl: imgRel.isNotEmpty ? 'https://hentai.tv$imgRel' : '',
        pageUrl: 'https://hentai.tv/hentai/$slug',
        source: 'hentaitv',
      ));
    }
    return out;
  }

  /// Resolves an `NsfwVideoItem` into a direct playable MP4 / M3U8 `StreamSource`.
  Future<List<StreamSource>> resolveNsfwVideoStreams(
    NsfwVideoItem item, {
    required bool includeNsfw,
  }) async {
    if (!includeNsfw) return const [];
    if (item.directVideoUrl != null && item.directVideoUrl!.isNotEmpty) {
      final url = item.directVideoUrl!;
      return [
        StreamSource(
          serverName: 'AmateurSubs Direct MP4',
          category: 'sub',
          masterUrl: url,
          qualities: {'1080p': url},
          subtitles: const [],
          headers: const {'User-Agent': _ua, 'Referer': 'https://amateursubs.com/'},
        ),
      ];
    }

    if (item.source == 'hentaitv') {
      try {
        final pageRes = await _client
            .get(Uri.parse(item.pageUrl), headers: {'User-Agent': _ua})
            .timeout(const Duration(seconds: 12));
        if (pageRes.statusCode != 200) return const [];
        final iframeUrl = RegExp(r'https://nhplayer\.com/v/[^"<\s]+').firstMatch(pageRes.body)?.group(0);
        if (iframeUrl == null) return const [];

        final embRes = await _client.get(
          Uri.parse(iframeUrl),
          headers: {'User-Agent': _ua, 'Referer': 'https://hentai.tv/'},
        ).timeout(const Duration(seconds: 12));
        if (embRes.statusCode != 200) return const [];
        final vidParam = RegExp(r'vid=([A-Za-z0-9+/=_-]+)').firstMatch(embRes.body)?.group(1);
        if (vidParam == null) return const [];

        final decoded = utf8.decode(base64Decode(Uri.decodeComponent(vidParam)));
        final mp4Url = decoded.split('|').first.trim();
        if (mp4Url.startsWith('http')) {
          return [
            StreamSource(
              serverName: 'Hentai.tv Direct MP4',
              category: 'sub',
              masterUrl: mp4Url,
              qualities: {'720p': mp4Url},
              subtitles: const [],
              headers: const {'User-Agent': _ua, 'Referer': 'https://nhplayer.com/'},
            ),
          ];
        }
      } catch (_) {}
    }

    return const [];
  }

  static Anime toPlayableAnime(NsfwVideoItem item) {
    final hashId = -(item.id.hashCode.abs() % 800000000 + 10000000);
    return Anime(
      id: hashId,
      title: item.title,
      englishTitle: item.title,
      nativeTitle: '',
      coverImage: item.thumbnailUrl,
      description: '18+ Adult release from ${item.source}',
      format: 'OVA',
      status: 'FINISHED',
      episodes: 1,
      averageScore: 0,
      isAdult: true,
      genres: const ['Hentai'],
      studios: [item.source.toUpperCase()],
      hianimeSlug: 'nsfw_video::${item.source}::${item.id}',
    );
  }
}
