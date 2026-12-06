import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:html/parser.dart' as html_parser;
import '../models/stream_source.dart';

/// Direct MP4 scraper for AnimeGG (zero-Cloudflare fallback with strict SUB/DUB tabs).
class AnimeggScraper {
  static const String _baseUrl = 'https://www.animegg.org';
  static const String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

  final http.Client _client;

  AnimeggScraper({http.Client? client}) : _client = client ?? http.Client();

  Map<String, String> get _headers => const {
        'User-Agent': _userAgent,
        'Referer': '$_baseUrl/',
      };

  static const Set<String> _stopWords = {
    'the', 'a', 'an', 'no', 'to', 'of', 'in', 'and', 'for', 'with', 'or',
    'movie', 'film', 'tv', 'ova', 'ona', 'special', 'arc', 'season', 'part',
  };

  /// Search AnimeGG and return the episode page path + streams for requested category.
  Future<StreamSource?> getEpisodeStream({
    required String animeTitle,
    required int episodeNumber,
    String category = 'sub',
  }) async {
    final trimmed = animeTitle.trim();
    if (trimmed.isEmpty) return null;

    try {
      // 1. Search series slug cleanly
      final seriesPath = await searchSeriesPath(trimmed);
      if (seriesPath == null) return null;

      // 2. Fetch series page to find the exact episode link
      final seriesRes = await _client
          .get(Uri.parse('$_baseUrl$seriesPath'), headers: _headers)
          .timeout(const Duration(seconds: 6));
      if (seriesRes.statusCode != 200) return null;

      final epPath = _findEpisodePath(seriesRes.body, episodeNumber);
      if (epPath == null) return null;

      // 3. Fetch episode page & strictly match SUB (#subbed-Animegg) or DUB (#dubbed-Animegg)
      final epUrl = '$_baseUrl$epPath';
      final epRes = await _client
          .get(Uri.parse(epUrl), headers: _headers)
          .timeout(const Duration(seconds: 6));
      if (epRes.statusCode != 200) return null;

      final embedPath = extractCategoryEmbedPath(epRes.body, category);
      if (embedPath == null || embedPath.isEmpty) return null;

      // 4. Fetch embed page & extract `videoSources` MP4 map
      final embedUrl = embedPath.startsWith('http') ? embedPath : '$_baseUrl$embedPath';
      final embedRes = await _client.get(
        Uri.parse(embedUrl),
        headers: {
          'User-Agent': _userAgent,
          'Referer': epUrl,
        },
      ).timeout(const Duration(seconds: 6));
      if (embedRes.statusCode != 200) return null;

      final qualities = parseVideoSources(embedRes.body, baseUrl: _baseUrl);
      if (qualities.isEmpty) return null;

      final selectedRawUrl = qualities['720p'] ??
          qualities['480p'] ??
          qualities['1080p'] ??
          qualities['360p'] ??
          qualities.values.first;
      // Resolve /play/... 302 redirect using the required embed Referer and verify CDN reachability quickly
      final resolvedUrl = await _resolveAndVerifyCdnUrl(selectedRawUrl, embedUrl);
      if (resolvedUrl == null) return null;

      final updatedQualities = <String, String>{
        for (final e in qualities.entries) e.key: e.value,
        'auto': resolvedUrl,
      };
      for (final key in qualities.keys) {
        if (qualities[key] == selectedRawUrl) {
          updatedQualities[key] = resolvedUrl;
        }
      }

      return StreamSource(
        serverName: 'AnimeGG (Direct MP4)',
        category: category,
        masterUrl: resolvedUrl,
        qualities: updatedQualities,
        subtitles: const [], // Direct MP4 from AnimeGG has hardsubs (sub) or native dub audio
        headers: {
          'User-Agent': _userAgent,
          'Referer': embedUrl,
        },
      );
    } catch (_) {
      return null;
    }
  }

  Future<String?> _resolveAndVerifyCdnUrl(String rawUrl, String referer) async {
    try {
      final req = http.Request('GET', Uri.parse(rawUrl))
        ..followRedirects = false
        ..headers.addAll({
          'User-Agent': _userAgent,
          'Referer': referer,
        });
      final res = await _client.send(req).timeout(const Duration(seconds: 4));
      final location = res.headers['location'];
      await res.stream.drain<void>().catchError((_) {});
      final candidate = (location != null && location.isNotEmpty)
          ? Uri.parse(rawUrl).resolve(location).toString()
          : rawUrl;

      // In unit tests (MockClient) skip live CDN range check if caller mocked 200 on rawUrl directly
      if (candidate == rawUrl && res.statusCode == 200) {
        return candidate;
      }

      // Quick 2.5s byte-range check so firewalled ports (like :8161) fail fast instead of hanging libmdk
      final probeReq = http.Request('GET', Uri.parse(candidate))
        ..headers.addAll({
          'User-Agent': _userAgent,
          'Referer': referer,
          'Range': 'bytes=0-1',
        });
      final probeRes = await _client.send(probeReq).timeout(const Duration(milliseconds: 1800));
      await probeRes.stream.drain<void>().catchError((_) {});
      if (probeRes.statusCode >= 200 && probeRes.statusCode < 400) {
        return candidate;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<String?> searchSeriesPath(String keyword) async {
    try {
      // Query with primary keyword; if it fails to match, also retry with first meaningful phrase before ':'
      final candidates = <String>[keyword];
      if (keyword.contains(':')) {
        final head = keyword.split(':').first.trim();
        if (head.length >= 4) candidates.add(head);
      }

      for (final q in candidates) {
        final res = await _client
            .get(
              Uri.parse('$_baseUrl/search/?q=${Uri.encodeComponent(q)}'),
              headers: _headers,
            )
            .timeout(const Duration(seconds: 6));
        if (res.statusCode != 200) continue;

        final doc = html_parser.parse(res.body);
        final links = doc.querySelectorAll('a[href^="/series/"]');
        if (links.isEmpty) continue;

        String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
        List<String> tokenize(String s) => s
            .toLowerCase()
            .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
            .split(RegExp(r'\s+'))
            .where((w) => w.isNotEmpty && !_stopWords.contains(w))
            .toList();

        final targetNorm = norm(q);
        final targetTokens = tokenize(q).toSet();
        final targetNums = RegExp(r'\b[0-9]+\b').allMatches(q).map((m) => m.group(0)!).toSet();

        String? bestHref;
        int bestScore = -1;

        for (final el in links) {
          final href = el.attributes['href'] ?? '';
          if (!href.startsWith('/series/')) continue;
          final h2Text = el.querySelector('h2')?.text.trim() ?? '';
          final cardText = el.text.trim();
          final slugName = href.replaceFirst('/series/', '').replaceAll('-', ' ');
          final title = h2Text.isNotEmpty ? h2Text : (cardText.isNotEmpty ? cardText : slugName);

          final candNums = RegExp(r'\b[0-9]+\b').allMatches(title).map((m) => m.group(0)!).toSet();
          if (targetNums.isNotEmpty && candNums.isNotEmpty && !targetNums.every(candNums.contains)) {
            continue;
          }

          final candNorm = norm(title);
          final fullCardNorm = norm(cardText);
          if (candNorm.isEmpty) continue;

          int score = 0;
          if (candNorm == targetNorm || fullCardNorm.contains(targetNorm)) {
            score = candNorm == targetNorm ? 100 : 88;
          } else {
            final shorter = candNorm.length < targetNorm.length ? candNorm.length : targetNorm.length;
            final longer = candNorm.length > targetNorm.length ? candNorm.length : targetNorm.length;
            if ((candNorm.contains(targetNorm) || targetNorm.contains(candNorm)) &&
                longer > 0 &&
                (shorter / longer) >= 0.70) {
              score = 85;
            } else if (targetTokens.isNotEmpty) {
              final candTokens = tokenize(cardText.isNotEmpty ? cardText : title).toSet();
              if (candTokens.isNotEmpty) {
                final overlap = targetTokens.intersection(candTokens).length;
                final covT = overlap / targetTokens.length;
                final covC = overlap / tokenize(title).length.clamp(1, 999);
                if (covT >= 0.65 && covC >= 0.55) {
                  score = (50 + (covT + covC) * 20).round();
                } else if (targetTokens.length == 1 && covT == 1.0 && !href.contains('season-')) {
                  // Single distinctive keyword like "Frieren" -> matching main series over season-2
                  score = 72;
                }
              }
            }
          }

          if (score > bestScore) {
            bestScore = score;
            bestHref = href;
          }
          if (score == 100) break;
        }

        if (bestScore >= 65 && bestHref != null) {
          return bestHref;
        }
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  String? _findEpisodePath(String seriesHtml, int episodeNumber) {
    final doc = html_parser.parse(seriesHtml);
    final anchors = doc.querySelectorAll('a[href*="-episode-$episodeNumber"]');
    for (final a in anchors) {
      final rawHref = a.attributes['href'] ?? '';
      final cleanHref = rawHref.split('#').first;
      if (RegExp('-episode-$episodeNumber(?:\$|/)').hasMatch(cleanHref)) {
        return cleanHref;
      }
    }
    return null;
  }

  /// Extracts ONLY the requested tab's iframe embed (`/embed/<id>`), never cross-substituting SUB <-> DUB.
  static String? extractCategoryEmbedPath(String episodeHtml, String category) {
    final doc = html_parser.parse(episodeHtml);
    final containerId = category.toLowerCase() == 'dub' ? 'dubbed-Animegg' : 'subbed-Animegg';
    final tab = doc.getElementById(containerId);
    if (tab != null) {
      final src = tab.querySelector('iframe')?.attributes['src'];
      if (src != null && src.isNotEmpty) return src;
    }
    return null;
  }

  /// Parses `videoSources = [{file: "/play/...", label: "1080p", ...}]` into quality -> URL map.
  static Map<String, String> parseVideoSources(
    String embedHtml, {
    String baseUrl = _baseUrl,
  }) {
    final result = <String, String>{};
    final arrayMatch = RegExp(r'videoSources\s*=\s*(\[[^\]]*\])').firstMatch(embedHtml);
    if (arrayMatch == null) return result;

    final rawArray = arrayMatch.group(1) ?? '';
    final itemMatches = RegExp(
      r'''file:\s*["']([^"']+)["'][^}]*?label:\s*["']([^"']+)["']''',
    ).allMatches(rawArray);

    for (final m in itemMatches) {
      final file = m.group(1) ?? '';
      final label = (m.group(2) ?? '720p').toLowerCase();
      if (file.isEmpty) continue;
      final absUrl = file.startsWith('http')
          ? file
          : Uri.parse(baseUrl).resolve(file).toString();
      result[label] = absUrl;
    }

    // Fallback JSON attempt if keys appeared in standard order
    if (result.isEmpty) {
      try {
        final quoted = rawArray.replaceAllMapped(
          RegExp(r'(\w+):'),
          (m) => '"${m.group(1)}":',
        );
        final list = jsonDecode(quoted) as List<dynamic>;
        for (final item in list) {
          if (item is Map<String, dynamic>) {
            final file = item['file'] as String? ?? '';
            final label = (item['label'] as String? ?? '720p').toLowerCase();
            if (file.isNotEmpty) {
              result[label] = Uri.parse(baseUrl).resolve(file).toString();
            }
          }
        }
      } catch (_) {}
    }

    return result;
  }
}
