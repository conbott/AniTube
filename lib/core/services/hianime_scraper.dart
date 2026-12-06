import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:html/parser.dart' as html_parser;
import 'package:encrypt/encrypt.dart' as enc;
import '../models/episode.dart';
import '../models/stream_source.dart';

class HiAnimeServer {
  final String serverName;
  final String category; // 'sub' or 'dub'
  final String embedUrl;

  HiAnimeServer({
    required this.serverName,
    required this.category,
    required this.embedUrl,
  });
}

class HiAnimeScraper {
  static const String _baseUrl = 'https://hianime.fm';
  static const String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

  final http.Client _client;

  HiAnimeScraper({http.Client? client}) : _client = client ?? http.Client();

  Map<String, String> get _standardHeaders => {
        'User-Agent': _userAgent,
        'Referer': '$_baseUrl/',
        'Accept': '*/*',
      };

  /// Decrypt obfuscated window.__P blob from ZokoAnime embed
  static String deobfuscateZokoBlob(String b64Str,
      {String key = 'otaku-embed-v1'}) {
    final rawBytes = base64Decode(b64Str);
    final keyBytes = utf8.encode(key);
    final out = Uint8List(rawBytes.length);
    for (int i = 0; i < rawBytes.length; i++) {
      out[i] = rawBytes[i] ^ keyBytes[i % keyBytes.length];
    }
    return utf8.decode(out, allowMalformed: true);
  }

  /// Normalize standard or URL-safe Base64 string with '=' padding
  static String _normalizeBase64(String input) {
    final clean = input.trim().replaceAll('-', '+').replaceAll('_', '/');
    final mod = clean.length % 4;
    if (mod == 0) return clean;
    return clean + ('=' * (4 - mod));
  }

  static const Set<String> _stopWords = {
    'the', 'a', 'an', 'no', 'to', 'of', 'in', 'and', 'for', 'with', 'or',
    'movie', 'film', 'tv', 'ova', 'ona', 'special', 'arc', 'season', 'part',
  };

  /// Search HiAnime by keyword and return best matching anime ID.
  /// Strictly rejects unrelated entries / wrong sequels or older movies.
  Future<String?> searchAnimeSlug(
    String keyword, {
    bool isMovie = false,
    int? expectedEpisodes,
  }) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) return null;

    try {
      final uri =
          Uri.parse('$_baseUrl/search?keyword=${Uri.encodeComponent(trimmed)}');
      final res = await _client
          .get(uri, headers: _standardHeaders)
          .timeout(const Duration(seconds: 7));
      if (res.statusCode != 200) return null;

      final doc = html_parser.parse(res.body);
      final items = doc.querySelectorAll('.film_list-wrap .flw-item, .flw-item');
      if (items.isEmpty) return null;

      String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
      List<String> tokenize(String s) => s
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
          .split(RegExp(r'\s+'))
          .where((w) => w.isNotEmpty && !_stopWords.contains(w))
          .toList();

      final targetNorm = norm(trimmed);
      final targetTokens = tokenize(trimmed).toSet();
      final targetNumbers = RegExp(r'\b[0-9]+\b')
          .allMatches(trimmed)
          .map((m) => m.group(0)!)
          .toSet();

      String? bestId;
      int bestScore = -1;

      for (final item in items) {
        final linkEl = item.querySelector('.film-name a');
        final href = linkEl?.attributes['href'] ?? '';
        final titleText = linkEl?.text.trim() ?? '';
        final match = RegExp(r'-([0-9]+)(?:\?|$)').firstMatch(href);
        if (match == null) continue;
        final id = match.group(1)!;

        final candNorm = norm(titleText);
        if (candNorm.isEmpty) continue;

        final candTokens = tokenize(titleText).toSet();
        final candNumbers = RegExp(r'\b[0-9]+\b')
            .allMatches(titleText)
            .map((m) => m.group(0)!)
            .toSet();

        // Reject if explicit season/part/year numbers conflict
        if (targetNumbers.isNotEmpty &&
            candNumbers.isNotEmpty &&
            !targetNumbers.every(candNumbers.contains)) {
          continue;
        }

        final metaText = item.querySelector('.fd-infor')?.text.toLowerCase() ?? '';
        final cardIsMovie = metaText.contains('movie');
        final epTickText = item.querySelector('.tick-sub, .tick-eps')?.text.trim() ?? '';
        final cardEps = int.tryParse(epTickText);

        // If searching strictly for a single-part movie, reject clear multi-episode TV series
        if (isMovie && (expectedEpisodes ?? 1) <= 3 && cardEps != null && cardEps > 4 && !cardIsMovie) {
          continue;
        }

        int score = 0;
        if (candNorm == targetNorm) {
          score = 100;
        } else {
          final shorter = candNorm.length < targetNorm.length ? candNorm.length : targetNorm.length;
          final longer = candNorm.length > targetNorm.length ? candNorm.length : targetNorm.length;
          if ((candNorm.contains(targetNorm) || targetNorm.contains(candNorm)) &&
              longer > 0 &&
              (shorter / longer) >= 0.72) {
            score = 85;
          } else if (targetTokens.isNotEmpty && candTokens.isNotEmpty) {
            final overlap = targetTokens.intersection(candTokens).length;
            final targetCoverage = overlap / targetTokens.length;
            final candCoverage = overlap / candTokens.length;
            if (targetCoverage >= 0.65 && candCoverage >= 0.55) {
              score = (50 + ((targetCoverage + candCoverage) * 20)).round();
            }
          }
        }

        if (score > 0 && isMovie) {
          if (cardIsMovie) {
            score += 12;
          } else if (metaText.contains('tv')) {
            score -= 15;
          }
        }

        if (score > bestScore) {
          bestScore = score;
          bestId = id;
        }
        if (score >= 112) break;
      }

      return bestScore >= 65 ? bestId : null;
    } catch (_) {
      return null;
    }
  }

  /// Fetch list of episodes for a given HiAnime ID (e.g. 481)
  Future<List<Episode>> getEpisodes(String hianimeId) async {
    try {
      final uri = Uri.parse('$_baseUrl/api/theme/episode/list/$hianimeId');
      final res = await _client.get(uri, headers: {
        ..._standardHeaders,
        'Referer': '$_baseUrl/anime-$hianimeId',
      }).timeout(const Duration(seconds: 7));

      if (res.statusCode != 200) return [];
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final html = data['html'] as String? ?? '';
      if (html.isEmpty) return [];

      final doc = html_parser.parse(html);
      final epEls = doc.querySelectorAll('a[data-id], .ep-item');

      final episodes = <Episode>[];
      for (final el in epEls) {
        final epId = el.attributes['data-id'] ?? '';
        final epNumStr = el.attributes['data-number'] ?? '1';
        final rawTitle = el.attributes['title']?.trim() ?? '';
        final title = rawTitle.isNotEmpty ? rawTitle : 'Episode $epNumStr';
        final epNum = int.tryParse(epNumStr) ?? (episodes.length + 1);
        final isFiller = el.classes.contains('ssl-item-filler') ||
            (el.attributes['class']?.contains('filler') ?? false);
        if (epId.isNotEmpty) {
          episodes.add(Episode(
            id: epId,
            number: epNum,
            title: title,
            isFiller: isFiller,
          ));
        }
      }
      return episodes;
    } catch (_) {
      return [];
    }
  }

  /// Fetch servers for an episode ID
  Future<List<HiAnimeServer>> getEpisodeServers(String episodeId) async {
    try {
      final uri =
          Uri.parse('$_baseUrl/api/theme/episode/servers?episodeId=$episodeId');
      final res = await _client
          .get(uri, headers: _standardHeaders)
          .timeout(const Duration(seconds: 7));
      if (res.statusCode != 200) return [];

      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final html = data['html'] as String? ?? '';
      if (html.isEmpty) return [];

      final doc = html_parser.parse(html);
      final serverEls = doc.querySelectorAll('.server-item');

      final servers = <HiAnimeServer>[];
      for (final el in serverEls) {
        final category = el.attributes['data-type'] ?? 'sub';
        final name = el.attributes['data-server-name'] ?? 'Unknown';
        final b64Hash = el.attributes['data-hash'] ?? '';
        if (b64Hash.isEmpty) continue;
        try {
          final decodedUrl = utf8.decode(base64Decode(_normalizeBase64(b64Hash)));
          servers.add(HiAnimeServer(
            serverName: name,
            category: category,
            embedUrl: decodedUrl,
          ));
        } catch (_) {}
      }
      return servers;
    } catch (_) {
      return [];
    }
  }

  /// Extract video stream from an embed URL (e.g. ZokoAnime or MegaPlay)
  Future<StreamSource?> extractStream(
      String embedUrl, String serverName, String category) async {
    if (embedUrl.contains('megaplay') || embedUrl.contains('buzz')) {
      return extractMegaPlayStream(embedUrl, serverName, category);
    }

    try {
      final res = await _client.get(
        Uri.parse(embedUrl),
        headers: {
          'User-Agent': _userAgent,
          'Referer': 'https://zokoanime.video/',
        },
      ).timeout(const Duration(seconds: 5));

      if (res.statusCode != 200) return null;

      final blobMatch = RegExp(r'window\.__P="([^"]*)"').firstMatch(res.body);
      if (blobMatch == null) return null;

      final b64Blob = blobMatch.group(1) ?? '';
      final decryptedJson = deobfuscateZokoBlob(b64Blob);
      final parsed = jsonDecode(decryptedJson) as Map<String, dynamic>;

      final masterM3u8 = parsed['src'] as String? ?? '';
      if (masterM3u8.isEmpty) return null;

      // Extract subtitles
      final rawSubs = parsed['subtitles'] as List<dynamic>? ?? [];
      final subtitles = <SubtitleTrack>[];
      for (final s in rawSubs) {
        if (s is Map<String, dynamic>) {
          subtitles.add(SubtitleTrack.fromJson(s));
        }
      }

      // Fetch qualities from master m3u8
      final qualities = await parseMasterM3u8(masterM3u8, 'https://zokoanime.video/');

      return StreamSource(
        serverName: serverName,
        category: category,
        masterUrl: masterM3u8,
        qualities: qualities,
        subtitles: subtitles,
        headers: {
          'User-Agent': _userAgent,
          'Referer': 'https://zokoanime.video/',
        },
      );
    } catch (_) {
      return null;
    }
  }

  /// Extract video stream from MegaPlay embed URL using AES-256-CBC
  Future<StreamSource?> extractMegaPlayStream(
      String embedUrl, String serverName, String category) async {
    try {
      final uri = Uri.parse(embedUrl);
      final segments = uri.pathSegments;
      // path looks like /stream/s-2/107257/sub or /stream/107257
      String? sourceId;
      for (final seg in segments) {
        if (RegExp(r'^[0-9]+$').hasMatch(seg)) {
          sourceId = seg;
          break;
        }
      }
      if (sourceId == null || sourceId.isEmpty) return null;

      final sParam = uri.queryParameters['s'] ?? 'tcdn';
      final apiUrl = 'https://megaplay.buzz/videojs/stream/getSources?id=$sourceId&s=$sParam';

      final res = await _client.get(
        Uri.parse(apiUrl),
        headers: {
          'User-Agent': _userAgent,
          'Referer': embedUrl,
          'X-Requested-With': 'XMLHttpRequest',
        },
      ).timeout(const Duration(seconds: 6));

      if (res.statusCode != 200) return null;

      final data = jsonDecode(res.body) as Map<String, dynamic>;

      // Extract subtitles from tracks
      final rawTracks = data['tracks'] as List<dynamic>? ?? [];
      final subtitles = <SubtitleTrack>[];
      for (final t in rawTracks) {
        if (t is Map<String, dynamic>) {
          subtitles.add(SubtitleTrack.fromJson(t));
        }
      }

      String? masterM3u8;

      // Handle encrypted payload (supports URL-safe Base64 '-'/'_' without padding)
      final encStr = data['enc'] as String? ?? '';
      if (encStr.isNotEmpty) {
        final key = enc.Key.fromBase16('693f4c4d5441783051362c3a7d35305500000000000000000000000000000000');
        final iv = enc.IV.fromBase16('57303b3237546f6155706c5f50252763');
        final encrypter = enc.Encrypter(enc.AES(key, mode: enc.AESMode.cbc));
        final normB64 = _normalizeBase64(encStr);
        final decJsonStr = encrypter.decrypt(enc.Encrypted.fromBase64(normB64), iv: iv);
        final decData = jsonDecode(decJsonStr) as Map<String, dynamic>;
        masterM3u8 = decData['file'] as String?;
      } else if (data['sources'] is List && (data['sources'] as List).isNotEmpty) {
        final firstSrc = (data['sources'] as List).first as Map<String, dynamic>;
        masterM3u8 = firstSrc['file'] as String?;
      }

      if (masterM3u8 == null || masterM3u8.isEmpty) return null;

      // Extract intro / outro skip intervals if provided by MegaPlay
      final skipIntervals = <SkipInterval>[];
      for (final entry in [('intro', 'op'), ('outro', 'ed')]) {
        final obj = data[entry.$1];
        if (obj is Map<String, dynamic>) {
          final start = (obj['start'] as num?)?.toDouble() ?? 0.0;
          final end = (obj['end'] as num?)?.toDouble() ?? 0.0;
          if (end > start) {
            skipIntervals.add(SkipInterval(
              startSec: start,
              endSec: end,
              type: entry.$2,
            ));
          }
        }
      }

      final qualities = await parseMasterM3u8(masterM3u8, 'https://megaplay.buzz/');

      return StreamSource(
        serverName: serverName.isNotEmpty ? serverName : 'MegaPlay (HD)',
        category: category,
        masterUrl: masterM3u8,
        qualities: qualities,
        subtitles: subtitles,
        skipIntervals: skipIntervals,
        headers: {
          'User-Agent': _userAgent,
          'Referer': 'https://megaplay.buzz/',
        },
      );
    } catch (_) {
      return null;
    }
  }

  /// Helper to get stream directly via MyAnimeList ID if available
  Future<StreamSource?> getDirectZokoStream({
    required int malId,
    required int episodeNumber,
    String category = 'sub',
  }) async {
    final embedUrl =
        'https://zokoanime.video/stream/mal/$malId/$episodeNumber/$category';
    return extractStream(embedUrl, 'ZokoAnime', category);
  }

  /// Parse master.m3u8 and return map of quality -> stream url
  Future<Map<String, String>> parseMasterM3u8(
      String masterUrl, String referer) async {
    final qualities = <String, String>{};
    qualities['auto'] = masterUrl;

    try {
      final res = await _client.get(
        Uri.parse(masterUrl),
        headers: {
          'User-Agent': _userAgent,
          'Referer': referer,
        },
      ).timeout(const Duration(seconds: 3));

      if (res.statusCode != 200) return qualities;

      final lines = const LineSplitter().convert(res.body);
      final baseUri = Uri.parse(masterUrl);

      for (int i = 0; i < lines.length; i++) {
        final line = lines[i].trim();
        if (line.startsWith('#EXT-X-STREAM-INF') && i + 1 < lines.length) {
          final streamUrlLine = lines[i + 1].trim();
          final streamUri = baseUri.resolve(streamUrlLine).toString();

          if (line.contains('1920x1080') || line.contains('RESOLUTION=1920')) {
            qualities['1080p'] = streamUri;
          } else if (line.contains('1280x720') ||
              line.contains('RESOLUTION=1280')) {
            qualities['720p'] = streamUri;
          } else if (line.contains('854x480') ||
              line.contains('RESOLUTION=854')) {
            qualities['480p'] = streamUri;
          } else if (line.contains('640x360') ||
              line.contains('RESOLUTION=640')) {
            qualities['360p'] = streamUri;
          }
        }
      }
    } catch (_) {}

    return qualities;
  }
}
