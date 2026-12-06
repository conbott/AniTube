import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:html/parser.dart' as html_parser;
import 'package:encrypt/encrypt.dart' as enc;
import '../models/stream_source.dart';

class GogoScraper {
  static const String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

  // Known GogoCDN / Goload encryption keys
  final enc.Key _key1 = enc.Key.fromUtf8('37911490979715163134003223491201');
  final enc.Key _key2 = enc.Key.fromUtf8('54674138327930866480207815084989');
  final enc.IV _iv = enc.IV.fromUtf8('3134003223491201');

  final http.Client _client;

  GogoScraper({http.Client? client}) : _client = client ?? http.Client();

  /// Extract video stream from a GogoCDN / Gotaku / Vidstreaming embed URL
  Future<StreamSource?> extractGogoStream(
    String embedUrl, {
    String serverName = 'Gogo-1 (Direct HD)',
    String category = 'sub',
  }) async {
    try {
      final embedUri = Uri.parse(embedUrl);
      final id = embedUri.queryParameters['id'] ?? '';
      if (id.isEmpty) return null;

      final res = await _client.get(
        embedUri,
        headers: {
          'User-Agent': _userAgent,
          'Referer': '${embedUri.scheme}://${embedUri.host}/',
        },
      ).timeout(const Duration(seconds: 6));

      if (res.statusCode != 200) return null;

      final doc = html_parser.parse(res.body);
      final scriptEl = doc.querySelector('script[data-name="episode"]');
      final scriptValue = scriptEl?.attributes['data-value'];
      if (scriptValue == null || scriptValue.isEmpty) return null;

      final encrypter1 = enc.Encrypter(enc.AES(_key1, mode: enc.AESMode.cbc, padding: 'PKCS7'));
      final encrypter2 = enc.Encrypter(enc.AES(_key2, mode: enc.AESMode.cbc, padding: 'PKCS7'));

      // Decrypt token
      final decryptedToken = encrypter1.decrypt(enc.Encrypted.fromBase64(scriptValue), iv: _iv);
      final encryptedId = encrypter1.encrypt(id, iv: _iv).base64;

      final ajaxUrl =
          '${embedUri.scheme}://${embedUri.host}/encrypt-ajax.php?id=${Uri.encodeComponent(encryptedId)}&alias=${Uri.encodeComponent(id)}&$decryptedToken';

      final ajaxRes = await _client.get(
        Uri.parse(ajaxUrl),
        headers: {
          'User-Agent': _userAgent,
          'X-Requested-With': 'XMLHttpRequest',
          'Referer': embedUrl,
        },
      ).timeout(const Duration(seconds: 6));

      if (ajaxRes.statusCode != 200) return null;

      final ajaxData = jsonDecode(ajaxRes.body) as Map<String, dynamic>;
      final encData = ajaxData['data'] as String? ?? '';
      if (encData.isEmpty) return null;

      final decryptedPayload = encrypter2.decrypt(enc.Encrypted.fromBase64(encData), iv: _iv);
      final parsed = jsonDecode(decryptedPayload) as Map<String, dynamic>;

      final rawSources = parsed['source'] as List<dynamic>? ?? [];
      if (rawSources.isEmpty) return null;

      String masterM3u8 = '';
      for (final s in rawSources) {
        if (s is Map<String, dynamic>) {
          final file = s['file'] as String? ?? '';
          if (file.contains('.m3u8')) {
            masterM3u8 = file;
            break;
          }
        }
      }

      if (masterM3u8.isEmpty && rawSources.isNotEmpty) {
        final first = rawSources.first as Map<String, dynamic>;
        masterM3u8 = first['file'] as String? ?? '';
      }

      if (masterM3u8.isEmpty) return null;

      // Extract subtitles
      final subtitles = <SubtitleTrack>[];
      final trackObj = parsed['track'] as Map<String, dynamic>?;
      final rawTracks = (trackObj?['tracks'] as List<dynamic>?) ?? [];
      for (final t in rawTracks) {
        if (t is Map<String, dynamic>) {
          final file = t['file'] as String? ?? '';
          final kind = t['kind'] as String? ?? 'captions';
          final label = t['label'] as String? ?? (kind.isNotEmpty ? kind : 'English');
          if (file.isNotEmpty) {
            subtitles.add(SubtitleTrack(file: file, label: label, kind: kind));
          }
        }
      }

      final qualities = await _parseMasterM3u8(masterM3u8, '${embedUri.scheme}://${embedUri.host}/');

      return StreamSource(
        serverName: serverName,
        category: category,
        masterUrl: masterM3u8,
        qualities: qualities,
        subtitles: subtitles,
        headers: {
          'User-Agent': _userAgent,
          'Referer': '${embedUri.scheme}://${embedUri.host}/',
        },
      );
    } catch (_) {
      return null;
    }
  }

  /// Resolve and extract episode stream for anime by title or MAL ID
  Future<StreamSource?> getEpisodeStream({
    required String animeTitle,
    required int episodeNumber,
    String category = 'sub',
    int? malId,
  }) async {
    // 1. Try resolving via GogoAnime episode page mirrors in parallel (fast 3s cap)
    final slug = _toSlug(animeTitle);
    final epSlug = category == 'dub' ? '$slug-dub' : slug;

    final candidateDomains = ['gogoanimes.cv', 'anitaku.pe', 'gotaku.to', 'anitaku.so'];
    // Race mirrors: return the first non-null stream immediately instead of waiting for dead domains to timeout
    final futures = candidateDomains.map((domain) async {
      try {
        final epUrl = 'https://$domain/$epSlug-episode-$episodeNumber';
        final res = await _client.get(
          Uri.parse(epUrl),
          headers: {'User-Agent': _userAgent},
        ).timeout(const Duration(seconds: 3));

        if (res.statusCode == 200) {
          final doc = html_parser.parse(res.body);
          final iframe = doc.querySelector('iframe');
          final src = iframe?.attributes['src'] ?? '';
          if (src.isNotEmpty && src.contains('streaming.php')) {
            final embedUrl = src.startsWith('//') ? 'https:$src' : src;
            final stream = await extractGogoStream(embedUrl, category: category);
            if (stream != null && stream.masterUrl.isNotEmpty) {
              return stream;
            }
          }

          // Newer mirrors (e.g. gogoanimes.cv) put an iframe HTML string inside data-video
          for (final mirrorEl in doc.querySelectorAll('[data-video]')) {
            final raw = mirrorEl.attributes['data-video'] ?? '';
            final match = RegExp(r'src="([^"]+)"').firstMatch(raw);
            final candidateSrc = match?.group(1) ?? raw;
            if (candidateSrc.contains('streaming.php') && !candidateSrc.contains('gogoanime.com.by')) {
              final embedUrl = candidateSrc.startsWith('//') ? 'https:$candidateSrc' : candidateSrc;
              final stream = await extractGogoStream(embedUrl, category: category);
              if (stream != null && stream.masterUrl.isNotEmpty) {
                return stream;
              }
            }
          }
        }
      } catch (_) {}
      return null;
    }).toList();

    for (final f in futures) {
      final res = await f;
      if (res != null) return res;
    }

    // 2. High-reliability fallback: Direct stream mirror if malId is present
    if (malId != null) {
      try {
        final directUrl = 'https://zokoanime.video/stream/mal/$malId/$episodeNumber/$category';
        final res = await _client.get(
          Uri.parse(directUrl),
          headers: {
            'User-Agent': _userAgent,
            'Referer': 'https://zokoanime.video/',
          },
        ).timeout(const Duration(seconds: 4));

        if (res.statusCode == 200) {
          final blobMatch = RegExp(r'window\.__P="([^"]*)"').firstMatch(res.body);
          if (blobMatch != null) {
            final b64Blob = blobMatch.group(1) ?? '';
            final decryptedJson = _deobfuscateZokoBlob(b64Blob);
            final parsed = jsonDecode(decryptedJson) as Map<String, dynamic>;
            final masterM3u8 = parsed['src'] as String? ?? '';
            if (masterM3u8.isNotEmpty) {
              final rawSubs = parsed['subtitles'] as List<dynamic>? ?? [];
              final subtitles = <SubtitleTrack>[];
              for (final s in rawSubs) {
                if (s is Map<String, dynamic>) {
                  subtitles.add(SubtitleTrack.fromJson(s));
                }
              }
              final qualities = await _parseMasterM3u8(masterM3u8, 'https://zokoanime.video/');
              return StreamSource(
                serverName: 'Gogo-1 (Direct HD)',
                category: category,
                masterUrl: masterM3u8,
                qualities: qualities,
                subtitles: subtitles,
                headers: {
                  'User-Agent': _userAgent,
                  'Referer': 'https://zokoanime.video/',
                },
              );
            }
          }
        }
      } catch (_) {}
    }

    return null;
  }

  static String _deobfuscateZokoBlob(String b64Str, {String key = 'otaku-embed-v1'}) {
    final rawBytes = base64Decode(b64Str);
    final keyBytes = utf8.encode(key);
    final out = List<int>.filled(rawBytes.length, 0);
    for (int i = 0; i < rawBytes.length; i++) {
      out[i] = rawBytes[i] ^ keyBytes[i % keyBytes.length];
    }
    return utf8.decode(out, allowMalformed: true);
  }

  String _toSlug(String text) {
    return text
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
  }

  Future<Map<String, String>> _parseMasterM3u8(String masterUrl, String referer) async {
    final qualities = <String, String>{};
    qualities['auto'] = masterUrl;

    try {
      final res = await _client.get(
        Uri.parse(masterUrl),
        headers: {
          'User-Agent': _userAgent,
          'Referer': referer,
        },
      ).timeout(const Duration(seconds: 4));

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
          } else if (line.contains('1280x720') || line.contains('RESOLUTION=1280')) {
            qualities['720p'] = streamUri;
          } else if (line.contains('854x480') || line.contains('RESOLUTION=854')) {
            qualities['480p'] = streamUri;
          } else if (line.contains('640x360') || line.contains('RESOLUTION=640')) {
            qualities['360p'] = streamUri;
          }
        }
      }
    } catch (_) {}

    return qualities;
  }
}
