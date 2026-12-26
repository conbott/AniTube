import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import '../models/manga.dart';
import '../utils/search_relevance.dart';
import '../utils/text_encoding_helper.dart';

class ComixChapterPagesResult {
  final List<MangaPageItem> pages;
  final List<String> altHosts;

  const ComixChapterPagesResult({
    this.pages = const [],
    this.altHosts = const [],
  });

  List<String> get pageUrls => pages.map((p) => p.url).toList();
}

/// Comix.to API v1 client implementing request signing and encrypted payload decoding.
class ComixService {
  static const String baseUrl = 'https://comix.to';
  static const String apiPrefix = '/api/v1';
  static const String _kid = 'fdj';

  static const String _materialB64 =
      'qllej63jwuQW3+O5sSJUM1rgAUy3ErzEl+jsm+64FooKpV4fiR+r+1IdfPBSLBQ5h0RJ0r64niyFarJt75RRfUeEEpCV8F+piWBRSlweoRiKhzmbJ9ddcjQ3Or8ZbS4QVJS79LW4ec+3WXcjhfhm5FHrImN8vlMT0fZYf51YrcKryfgDjOpGR5X2TvzuDN7g0ZxgNJjAw23K7VzgMXZRjVzQV+JA3JKbf3GrMQljXL/Z+55mJHhf0Z5Sej22EaJKgzYDt0ERQe7i3jojVSgfrwYPPTEPLLJJ/R7cNI2WxH+vpQ6LBd+EsUpoguWIWeYCLAWHYdmZcZRLgfB2/4U3bEasa1K+/b+n1Yvc2f13dxuM7vkYBjY4bgr9p4xKwUGxBK2DXdl3N9CCZoLVIgcBjwSGZO7VZGWTC1aRlYLDF5+rQi8m893GZJ8fhFwOYtbbNAQIqxHPdpmmjt4YrVP22if7CFODZ2i979pCrhVLGjqyfVLmkpc3n8E2du8x9kD18riwJqhj5zPb8tb85GnGfgoem2k+Qzb4JOf46PG3orvxa3Zu+dnl6vd3CLk4zyNtRbi12S8ETsPGqOaGZ3Wy0WPRSAZGtP7ojRS54Mu+sD6jhcClGBa1Iq5ixyGEB2TushufWBFLQKK3JFuniqv+dGKo059bvzDe6Wgkjh9IMnMO5sqcMWfLAVgTB2asT2NJNKqXSnjgaT4BOU788UH3p9UxFvWY2gfBlbu40f74PI5NfUWSBc8ATeiwh7ycqlt1wqZnJnGwKJIGgubxF1kBlj7K6F4bQAMIB9dSf925rW8bMAJYJyTvLZZzwywAyk5rHm4DTwjWE/QBgzeR7jJWzRKZYq20nHyxY1hN1GpP0SG70ECLsWQbmnP/mvhxba0ygl2V80mMgJTGoUVIgYQpnAEYT8cjX7X0n9IYQRh+TO7W8xphOw5gfCY1/8m/3BgIPKfzqaeyNJV+hBN33jFYGS4MjzxaFX7+oH4xwnpM8AlTF6CrkN2rnMmsJblKSq8Jd3tqaecsWQrCCj145ahMxdyQX2CsuCkjBR9Afv7XC9fOkckytpYUGp6cezxiN0LvBFth1kR5TKeOKKcAN4s+GuN5unbieKd59LQkqVNHMxWkMmc3sVKLtmIrJ695biQLIYuLvkNCcrj9NYb0MoEJu3Mcz0SPmN3rgxRAQnohuB/rBwTAftklh7xa1iuLRK0b+uk1oiSZTQq0sNAnAXV4k9NbyIzLV/EtHcX1uSwjx2ozT11rCbCb5c6IhGhn3N+llhuqhvijcEluufiCUvPc9KqlKWMtvd/oyNCEvxOyyuo6JzxInWjcEKahEWPYOJZaYlz2Y4aJgAdKLW+SrBm2vFrdvbLWKY/unhS7lu3u7GNqRw4bafzq7KE784kFJMVQYRp+XXaUmYzgrUYZP17mpscETkPy26PDKtwubDKSkWU=';

  static final Uint8List _material = Uint8List.fromList(base64Decode(_materialB64));
  static const List<int> _shaK = [
    1116352408, 1899447441, 3049323471, 3921009573, 961987163, 1508970993, 2453635748, 2870763221,
    3624381080, 310598401, 607225278, 1426881987, 1925078388, 2162078206, 2614888103, 3248222580,
    3835390401, 4022224774, 264347078, 604807628, 770255983, 1249150122, 1555081692, 1996064986,
    2554220882, 2821834349, 2952996808, 3210313671, 3336571891, 3584528711, 113926993, 338241895,
    666307205, 773529912, 1294757372, 1396182291, 1695183700, 1986661051, 2177026350, 2456956037,
    2730485921, 2820302411, 3259730800, 3345764771, 3516065817, 3600352804, 4094571909, 275423344,
    430227734, 506948616, 659060556, 883997877, 958139571, 1322822218, 1537002063, 1747873779,
    1955562222, 2024104815, 2227730452, 2361852424, 2428436474, 2756734187, 3204031479, 3329325298,
  ];

  static const Map<String, String> apiHeaders = {
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36',
    'Accept': 'application/json',
    'X-Requested-With': 'XMLHttpRequest',
    'Referer': 'https://comix.to/',
  };

  final http.Client _client;

  ComixService({http.Client? client}) : _client = client ?? http.Client();

  static int _rotr32(int x, int n) {
    final u = x & 0xffffffff;
    return ((u >>> n) | ((u << (32 - n)) & 0xffffffff)) & 0xffffffff;
  }

  static void _sha256Compress(Uint32List state, Uint8List block, int offset) {
    final w = Uint32List(64);
    for (int i = 0; i < 16; i++) {
      final b = offset + 4 * i;
      w[i] = ((block[b] << 24) | (block[b + 1] << 16) | (block[b + 2] << 8) | block[b + 3]) &
          0xffffffff;
    }
    for (int t = 16; t < 64; t++) {
      final s0 = _rotr32(w[t - 15], 7) ^ _rotr32(w[t - 15], 18) ^ (w[t - 15] >>> 3);
      final s1 = _rotr32(w[t - 2], 17) ^ _rotr32(w[t - 2], 19) ^ (w[t - 2] >>> 10);
      w[t] = (w[t - 16] + s0 + w[t - 7] + s1) & 0xffffffff;
    }

    int a = state[0], b = state[1], c = state[2], d = state[3];
    int e = state[4], f = state[5], g = state[6], h = state[7];

    for (int p = 0; p < 64; p++) {
      final s1 = _rotr32(e, 6) ^ _rotr32(e, 11) ^ _rotr32(e, 25);
      final ch = (e & f) ^ ((~e & 0xffffffff) & g);
      final t1 = (h + s1 + ch + _shaK[p] + w[p]) & 0xffffffff;
      final s0 = _rotr32(a, 2) ^ _rotr32(a, 13) ^ _rotr32(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final t2 = (s0 + maj) & 0xffffffff;
      h = g;
      g = f;
      f = e;
      e = (d + t1) & 0xffffffff;
      d = c;
      c = b;
      b = a;
      a = (t1 + t2) & 0xffffffff;
    }

    state[0] = (state[0] + a) & 0xffffffff;
    state[1] = (state[1] + b) & 0xffffffff;
    state[2] = (state[2] + c) & 0xffffffff;
    state[3] = (state[3] + d) & 0xffffffff;
    state[4] = (state[4] + e) & 0xffffffff;
    state[5] = (state[5] + f) & 0xffffffff;
    state[6] = (state[6] + g) & 0xffffffff;
    state[7] = (state[7] + h) & 0xffffffff;
  }

  static Uint8List _sha256WithState(Uint32List initState, Uint8List data, int priorBytes) {
    final state = Uint32List.fromList(initState);
    final totalBytes = priorBytes + data.length;
    int paddedLen = data.length + 1;
    while (paddedLen % 64 != 56) {
      paddedLen++;
    }
    final padded = Uint8List(paddedLen + 8);
    padded.setAll(0, data);
    padded[data.length] = 0x80;

    final bitLen = totalBytes * 8;
    final hi = (bitLen ~/ 4294967296) & 0xffffffff;
    final lo = bitLen & 0xffffffff;
    final lenOffset = padded.length - 8;
    padded[lenOffset] = (hi >>> 24) & 0xff;
    padded[lenOffset + 1] = (hi >>> 16) & 0xff;
    padded[lenOffset + 2] = (hi >>> 8) & 0xff;
    padded[lenOffset + 3] = hi & 0xff;
    padded[lenOffset + 4] = (lo >>> 24) & 0xff;
    padded[lenOffset + 5] = (lo >>> 16) & 0xff;
    padded[lenOffset + 6] = (lo >>> 8) & 0xff;
    padded[lenOffset + 7] = lo & 0xff;

    for (int off = 0; off < padded.length; off += 64) {
      _sha256Compress(state, padded, off);
    }

    final out = Uint8List(32);
    for (int i = 0; i < 8; i++) {
      out[4 * i] = (state[i] >>> 24) & 0xff;
      out[4 * i + 1] = (state[i] >>> 16) & 0xff;
      out[4 * i + 2] = (state[i] >>> 8) & 0xff;
      out[4 * i + 3] = state[i] & 0xff;
    }
    return out;
  }

  static Uint32List _readState(int byteOffset) {
    final s = Uint32List(8);
    for (int i = 0; i < 8; i++) {
      final f = byteOffset + 4 * i;
      s[i] = ((_material[f] << 24) |
              (_material[f + 1] << 16) |
              (_material[f + 2] << 8) |
              _material[f + 3]) &
          0xffffffff;
    }
    return s;
  }

  /// Generates the `fdj.<token>` signature required by Comix.to `/api/v1` endpoints.
  static String signPathAndQuery(String pathWithSortedQuery) {
    final inner = _sha256WithState(_readState(0), Uint8List.fromList(utf8.encode(pathWithSortedQuery)), 64);
    final outer = _sha256WithState(_readState(32), inner, 64);
    final b64 = base64UrlEncode(outer).replaceAll('=', '');
    return '$_kid.${b64.substring(0, 16)}';
  }

  /// Decrypts `x-enc: 2` payloads returned by chapter and chapter-list endpoints.
  static dynamic decryptEnc2(String encoded) {
    var normalized = encoded.replaceAll('-', '+').replaceAll('_', '/');
    while (normalized.length % 4 != 0) {
      normalized += '=';
    }
    final raw = base64Decode(normalized);
    if (raw.length < 3) {
      throw const FormatException('Protected Comix payload too short');
    }
    final rot = ((raw[0] << 8) | raw[1]) % 1024;
    final keyLen = 1024;
    final plain = Uint8List(raw.length - 2);
    for (int i = 2; i < raw.length; i++) {
      final keyByte = _material[64 + ((i - 2 + rot) % keyLen)];
      plain[i - 2] = raw[i] ^ keyByte;
    }
    final text = utf8.decode(plain);
    final decoded = jsonDecode(text);
    if (decoded is Map<String, dynamic> && decoded['status'] == 'ok' && decoded.containsKey('result')) {
      return decoded['result'];
    }
    return decoded;
  }

  static String serializeQuery(Map<String, dynamic> params) {
    final out = <String>[];

    void walk(String prefix, dynamic value) {
      if (value == null) return;
      if (value is List) {
        for (int i = 0; i < value.length; i++) {
          walk('$prefix[$i]', value[i]);
        }
      } else if (value is Map) {
        final keys = value.keys.map((k) => k.toString()).toList()..sort();
        for (final k in keys) {
          walk(prefix.isEmpty ? k : '$prefix[$k]', value[k]);
        }
      } else {
        out.add('$prefix=$value');
      }
    }

    final topKeys = params.keys.where((k) => k != '_').toList()..sort();
    for (final k in topKeys) {
      walk(k, params[k]);
    }
    return out.join('&');
  }

  Future<dynamic> _getJson(String path, [Map<String, dynamic> params = const {}]) async {
    final qs = serializeQuery(params);
    final signTarget = qs.isNotEmpty ? '$path?$qs' : path;
    final token = signPathAndQuery(signTarget);
    final fullUrl = qs.isNotEmpty
        ? '$baseUrl$apiPrefix$path?$qs&_=${Uri.encodeQueryComponent(token)}'
        : '$baseUrl$apiPrefix$path?_=${Uri.encodeQueryComponent(token)}';

    final res = await _client
        .get(Uri.parse(fullUrl), headers: apiHeaders)
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw Exception('Comix HTTP ${res.statusCode} on $path');
    }

    final decoded = jsonDecode(decodeHttpBody(res));
    if (res.headers['x-enc'] == '2' && decoded is Map<String, dynamic> && decoded['e'] is String) {
      return decryptEnc2(decoded['e'] as String);
    }
    if (decoded is Map<String, dynamic> && decoded['status'] == 'ok' && decoded.containsKey('result')) {
      return decoded['result'];
    }
    return decoded;
  }

  static String resolveCover(dynamic posterObj) {
    if (posterObj is String && posterObj.isNotEmpty) {
      return posterObj.startsWith('http') ? posterObj : '$baseUrl$posterObj';
    }
    if (posterObj is Map) {
      final med = (posterObj['medium'] as String?) ?? '';
      final large = (posterObj['large'] as String?) ?? '';
      final pick = large.isNotEmpty ? large : med;
      if (pick.isEmpty) return '';
      return pick.startsWith('http') ? pick : '$baseUrl$pick';
    }
    return '';
  }

  static MangaSummary parseMangaItem(Map<String, dynamic> item) {
    final hid = (item['hid'] as String?) ?? item['id']?.toString() ?? '';
    final urlPath = (item['url'] as String?) ?? '/title/$hid';
    final fullUrl = urlPath.startsWith('http') ? urlPath : '$baseUrl$urlPath';
    final latestCh = item['latestChapter'];
    final chStr = latestCh != null && latestCh.toString() != '0'
        ? 'Ch. $latestCh'
        : '';

    final altTitles = (item['altTitles'] as List<dynamic>?)
            ?.map((e) => e.toString())
            .where((s) => s.trim().isNotEmpty)
            .toList() ??
        const [];

    final authorsList = <String>[
      ...(item['authors'] as List<dynamic>? ?? const [])
          .map((a) => a is Map ? (a['title'] ?? a['name'] ?? '').toString() : a.toString()),
      ...(item['artists'] as List<dynamic>? ?? const [])
          .map((a) => a is Map ? (a['title'] ?? a['name'] ?? '').toString() : a.toString()),
    ].where((s) => s.trim().isNotEmpty).toSet().toList();

    final links = item['links'] as Map<String, dynamic>?;
    final malUrl = links?['mal'] as String?;
    final malIdMatch = malUrl != null ? RegExp(r'/manga/(\d+)').firstMatch(malUrl) : null;
    final malId = malIdMatch != null ? int.tryParse(malIdMatch.group(1)!) : null;
    final ratingTier = (item['contentRating'] as String? ?? 'safe').toLowerCase();
    final isNsfw = ratingTier == 'erotica' || ratingTier == 'pornographic' || ratingTier == 'nsfw';

    return MangaSummary(
      id: hid,
      title: (item['title'] as String?)?.trim() ?? 'Unknown',
      url: fullUrl,
      coverImage: resolveCover(item['poster']),
      latestChapter: chStr,
      latestChapterUrl: (item['latestChapterUrl'] as String?) ?? '',
      status: _formatStatus(item['status'] as String?),
      source: 'comix',
      altTitles: altTitles,
      authors: authorsList,
      type: (item['type'] as String?) ?? 'manga',
      year: item['year'] as int?,
      rating: (item['ratedAvg'] as num?)?.toDouble() ?? (item['ratedScore'] as num?)?.toDouble(),
      malId: malId,
      followsTotal: item['followsTotal'] as int?,
      updatedAt: item['chapterUpdatedAtFormatted'] as String?,
      isNsfw: isNsfw,
    );
  }

  static String _formatStatus(String? raw) {
    switch (raw?.toLowerCase()) {
      case 'releasing':
        return 'Ongoing';
      case 'finished':
        return 'Completed';
      case 'on_hiatus':
        return 'On Hiatus';
      case 'discontinued':
        return 'Discontinued';
      default:
        return (raw != null && raw.isNotEmpty) ? raw : 'Unknown';
    }
  }

  /// Fetch paginated Manga catalog by Comix section:
  /// 'trending' (Most Recent Popular), 'follows' (Most Follows), 'latest' (Latest Updates),
  /// 'recent' (Recently Added), 'complete' (Complete Series)
  Future<List<MangaSummary>> browse({
    String category = 'latest',
    int page = 1,
    int limit = 30,
    String? typeFilter,
    bool includeNsfw = false,
  }) async {
    final ratings = includeNsfw
        ? ['safe', 'suggestive', 'erotica', 'pornographic']
        : ['safe'];

    if (category == 'trending' && page == 1) {
      try {
        final res = await _getJson('/manga/top', {
          'type': 'trending',
          'days': 7,
          'limit': limit,
          'content_rating': ratings,
        });
        if (res is List) {
          return res
              .whereType<Map<String, dynamic>>()
              .map(parseMangaItem)
              .where((m) => includeNsfw || !m.isNsfw)
              .toList();
        }
      } catch (_) {}
    }

    if (category == 'follows' && page == 1) {
      try {
        final res = await _getJson('/manga/top', {
          'type': 'follows',
          'days': 7,
          'limit': limit,
          'content_rating': ratings,
        });
        if (res is List) {
          return res
              .whereType<Map<String, dynamic>>()
              .map(parseMangaItem)
              .where((m) => includeNsfw || !m.isNsfw)
              .toList();
        }
      } catch (_) {}
    }

    final params = <String, dynamic>{
      'page': page,
      'limit': limit,
      'content_rating': ratings,
    };

    if (typeFilter != null && typeFilter.isNotEmpty && typeFilter != 'all') {
      params['types'] = [typeFilter];
    }

    switch (category) {
      case 'trending':
        params['order'] = {'views_7d': 'desc'};
        break;
      case 'follows':
        params['order'] = {'follows_total': 'desc'};
        break;
      case 'recent':
        params['order'] = {'created_at': 'desc'};
        break;
      case 'complete':
        params['statuses'] = ['finished'];
        params['order'] = {'chapter_updated_at': 'desc'};
        break;
      case 'latest':
      default:
        params['order'] = {'chapter_updated_at': 'desc'};
        break;
    }

    final res = await _getJson('/manga', params);
    final items = (res is Map ? res['items'] : res) as List<dynamic>? ?? const [];
    return items
        .whereType<Map<String, dynamic>>()
        .map(parseMangaItem)
        .where((m) => includeNsfw || !m.isNsfw)
        .toList();
  }

  /// Search Comix by title or by author/artist name.
  Future<List<MangaSummary>> search(
    String query, {
    int page = 1,
    int limit = 30,
    bool byAuthor = false,
    bool includeNsfw = false,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return browse(category: 'trending', page: page, limit: limit, includeNsfw: includeNsfw);
    }

    final ratings = includeNsfw
        ? ['safe', 'suggestive', 'erotica', 'pornographic']
        : ['safe'];

    if (byAuthor) {
      final results = <MangaSummary>[];
      final seenIds = <String>{};

      Future<void> queryRole(String roleType, String paramName) async {
        try {
          final terms = await _getJson('/tags/search', {
            'type': roleType,
            'q': trimmed,
            'limit': 5,
          });
          if (terms is! List) return;
          final ids = terms
              .whereType<Map<String, dynamic>>()
              .map((t) => t['id'])
              .where((id) => id != null)
              .take(3)
              .toList();
          if (ids.isEmpty) return;
          final listRes = await _getJson('/manga', {
            paramName: ids,
            'page': page,
            'limit': limit,
            'order': {'follows_total': 'desc'},
            'content_rating': ratings,
          });
          final items = (listRes is Map ? listRes['items'] : listRes) as List<dynamic>? ?? const [];
          for (final item in items.whereType<Map<String, dynamic>>()) {
            final parsed = parseMangaItem(item);
            if (!includeNsfw && parsed.isNsfw) continue;
            if (seenIds.add(parsed.id)) {
              results.add(parsed);
            }
          }
        } catch (_) {}
      }

      await Future.wait([
        queryRole('author', 'authors'),
        queryRole('artist', 'artists'),
      ]);

      if (results.isNotEmpty) return results;
    }

    final res = await _getJson('/manga', {
      'keyword': trimmed,
      'page': page,
      'limit': limit,
      'content_rating': ratings,
    });
    final items = (res is Map ? res['items'] : res) as List<dynamic>? ?? const [];
    final parsed = items
        .whereType<Map<String, dynamic>>()
        .map(parseMangaItem)
        .where((m) => includeNsfw || !m.isNsfw)
        .toList();
    if (byAuthor) return parsed;
    return SearchRelevanceHelper.filterAndRank<MangaSummary>(
      parsed,
      trimmed,
      (m) => [m.title],
    );
  }

  Future<List<ScanlationGroup>> getMangaGroups(String hid) async {
    try {
      final res = await _getJson('/manga/$hid/groups');
      final items = (res is Map ? res['items'] : res) as List<dynamic>? ?? const [];
      final groups = items
          .whereType<Map<String, dynamic>>()
          .map(ScanlationGroup.fromJson)
          .toList();
      return groups;
    } catch (_) {
      return const [];
    }
  }

  Future<List<MangaChapter>> getChapters(
    String hid, {
    int page = 1,
    int limit = 60,
    int? groupId,
    String sortField = 'number', // 'number' or 'volume'
    String order = 'desc',
  }) async {
    final params = <String, dynamic>{
      'page': page,
      'limit': limit,
      'order': {sortField: order},
    };
    if (groupId != null && groupId >= 0) {
      params['group_id'] = groupId;
    }
    final res = await _getJson('/manga/$hid/chapters', params);
    final items = (res is Map ? res['items'] : res) as List<dynamic>? ?? const [];
    return items.whereType<Map<String, dynamic>>().map((ch) {
      final chId = ch['id']?.toString() ?? '';
      final numVal = (ch['number'] as num?)?.toDouble() ?? 0;
      final volVal = (ch['volume'] as num?)?.toInt();
      final name = (ch['name'] as String?)?.trim() ?? '';
      final numStr = numVal % 1 == 0 ? numVal.toInt().toString() : numVal.toString();
      final displayTitle = name.isNotEmpty ? 'Ch. $numStr — $name' : 'Chapter $numStr';
      final gMap = ch['group'] as Map<String, dynamic>?;
      final gName = (gMap?['name'] as String?)?.trim();
      final rawUrl = (ch['url'] as String?) ?? '/title/$hid/$chId-chapter-$numStr';

      return MangaChapter(
        id: chId,
        title: displayTitle,
        url: rawUrl.startsWith('http') ? rawUrl : '$baseUrl$rawUrl',
        chapterNumber: numVal,
        volume: (volVal != null && volVal > 0) ? volVal : null,
        uploadDate: ch['createdAtFormatted'] as String?,
        groupId: ch['groupId'] as int? ?? gMap?['id'] as int?,
        groupName: (gName != null && gName.isNotEmpty) ? gName : null,
        language: (ch['language'] as String?) ?? 'en',
      );
    }).toList();
  }

  Future<MangaDetail> getMangaDetail(
    MangaSummary summary, {
    int? groupId,
    String sortField = 'number',
    String order = 'desc',
  }) async {
    final hid = summary.id;
    try {
      final results = await Future.wait([
        _getJson('/manga/$hid'),
        getMangaGroups(hid),
        getChapters(hid, limit: 100, groupId: groupId, sortField: sortField, order: order),
      ]);

      final raw = results[0] as Map<String, dynamic>? ?? {};
      final groups = results[1] as List<ScanlationGroup>;
      final chapters = results[2] as List<MangaChapter>;

      final authorsList = (raw['authors'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map((e) => (e['title'] ?? e['name'] ?? '').toString())
          .where((s) => s.isNotEmpty)
          .toList();
      final artistsList = (raw['artists'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map((e) => (e['title'] ?? e['name'] ?? '').toString())
          .where((s) => s.isNotEmpty)
          .toList();
      final genresList = (raw['genres'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map((e) => (e['title'] ?? '').toString())
          .where((s) => s.isNotEmpty)
          .toList();
      final demoList = (raw['demographics'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map((e) => (e['title'] ?? '').toString())
          .where((s) => s.isNotEmpty)
          .toList();
      final tagList = (raw['tags'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map((e) => (e['title'] ?? '').toString())
          .where((s) => s.isNotEmpty)
          .toList();
      final altList = (raw['altTitles'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .where((s) => s.trim().isNotEmpty)
          .toList();
      final links = raw['links'] as Map<String, dynamic>? ?? const {};

      final malUrl = links['mal'] as String?;
      final malIdMatch = malUrl != null ? RegExp(r'/manga/(\d+)').firstMatch(malUrl) : null;
      final malId = malIdMatch != null ? int.tryParse(malIdMatch.group(1)!) : summary.malId;

      final updatedSummary = MangaSummary(
        id: hid,
        title: (raw['title'] as String?) ?? summary.title,
        url: summary.url,
        coverImage: resolveCover(raw['poster']).isNotEmpty
            ? resolveCover(raw['poster'])
            : summary.coverImage,
        latestChapter: summary.latestChapter,
        latestChapterUrl: (raw['latestChapterUrl'] as String?) ?? summary.latestChapterUrl,
        status: _formatStatus(raw['status'] as String?),
        source: 'comix',
        altTitles: altList,
        authors: authorsList,
        type: (raw['type'] as String?) ?? summary.type,
        year: raw['year'] as int? ?? summary.year,
        rating: (raw['ratedAvg'] as num?)?.toDouble() ?? summary.rating,
        malId: malId,
        followsTotal: raw['followsTotal'] as int? ?? summary.followsTotal,
        updatedAt: raw['chapterUpdatedAtFormatted'] as String? ?? summary.updatedAt,
        isNsfw: summary.isNsfw,
      );

      return MangaDetail(
        summary: updatedSummary,
        authors: authorsList.join(', '),
        artists: artistsList,
        description: (raw['synopsis'] as String?)?.trim() ?? '',
        genres: genresList,
        demographics: demoList,
        tags: tagList,
        altNames: altList,
        groups: groups,
        chapters: chapters,
        ratedScore: (raw['ratedScore'] as num?)?.toDouble(),
        followsTotal: raw['followsTotal'] as int?,
        anilistUrl: links['al'] as String?,
        malUrl: links['mal'] as String?,
      );
    } catch (_) {
      return MangaDetail(summary: summary);
    }
  }

  /// Extract chapter page image URLs + fallback mirror hosts for fast loading.
  Future<ComixChapterPagesResult> getChapterPages(MangaChapter chapter) async {
    var chId = chapter.id;
    if (chId.isEmpty) {
      final m = RegExp(r'/(\d+)-chapter').firstMatch(chapter.url);
      chId = m?.group(1) ?? '';
    }
    if (chId.isEmpty) return const ComixChapterPagesResult();

    try {
      final res = await _getJson('/chapters/$chId');
      if (res is! Map<String, dynamic>) return const ComixChapterPagesResult();
      final pagesObj = res['pages'];
      if (pagesObj is! Map<String, dynamic>) return const ComixChapterPagesResult();

      final baseImg = (pagesObj['baseUrl'] as String?) ?? '';
      final alts = (pagesObj['alt'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .where((s) => s.isNotEmpty)
              .toList() ??
          const [];
      final items = pagesObj['items'] as List<dynamic>? ?? const [];
      final pages = <MangaPageItem>[];
      for (final item in items) {
        if (item is Map<String, dynamic>) {
          final u = (item['url'] as String?) ?? '';
          if (u.isNotEmpty) {
            pages.add(MangaPageItem(
              url: u.startsWith('http') ? u : '$baseImg$u',
              width: (item['width'] as num?)?.toInt(),
              height: (item['height'] as num?)?.toInt(),
            ));
          }
        }
      }
      return ComixChapterPagesResult(pages: pages, altHosts: alts);
    } catch (_) {
      return const ComixChapterPagesResult();
    }
  }
}
