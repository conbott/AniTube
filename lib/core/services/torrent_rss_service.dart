import 'dart:convert';
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'doh_http_client.dart';

class CustomTorrentRssFeed {
  final String name;
  final String url;

  const CustomTorrentRssFeed({
    required this.name,
    required this.url,
  });

  Map<String, dynamic> toJson() => {
        'name': name,
        'url': url,
      };

  factory CustomTorrentRssFeed.fromJson(Map<String, dynamic> json) {
    return CustomTorrentRssFeed(
      name: (json['name'] as String? ?? '').trim(),
      url: (json['url'] as String? ?? '').trim(),
    );
  }
}

class TorrentRssItem {
  final String title;
  final String launchUri;
  final String? linkUrl;
  final String? sizeLabel;
  final int? sizeBytes;
  final int? seeders;
  final String? pubDate;
  final String? feedName;

  const TorrentRssItem({
    required this.title,
    required this.launchUri,
    this.linkUrl,
    this.sizeLabel,
    this.sizeBytes,
    this.seeders,
    this.pubDate,
    this.feedName,
  });

  bool get isMagnet => launchUri.trim().toLowerCase().startsWith('magnet:');
}

/// Neutral RSS 2.0 feed parser & user-configured feed storage.
/// Ships with zero hardcoded third-party torrent indexers.
class TorrentRssService {
  static const String prefsKeyFeeds = 'anitube_custom_torrent_rss_feeds';
  static const String _ua = 'AniTube/1.1 (RSS Reader)';

  final http.Client _client;

  TorrentRssService({http.Client? client})
      : _client = client ?? DohHttpClient();

  static List<CustomTorrentRssFeed> loadSavedFeeds(SharedPreferences prefs) {
    final raw = prefs.getStringList(prefsKeyFeeds) ?? const [];
    final out = <CustomTorrentRssFeed>[];
    for (final s in raw) {
      try {
        final map = jsonDecode(s) as Map<String, dynamic>;
        final feed = CustomTorrentRssFeed.fromJson(map);
        if (feed.url.isNotEmpty) {
          out.add(feed);
        }
      } catch (_) {}
    }
    return out;
  }

  static Future<void> saveFeeds(
    SharedPreferences prefs,
    List<CustomTorrentRssFeed> feeds,
  ) async {
    final clean = feeds
        .where((f) => f.url.trim().isNotEmpty)
        .map((f) => jsonEncode(f.toJson()))
        .toList();
    await prefs.setStringList(prefsKeyFeeds, clean);
  }

  static Future<List<CustomTorrentRssFeed>> addFeed(
    SharedPreferences prefs, {
    required String url,
    String name = '',
  }) async {
    final trimmed = url.trim();
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null ||
        !(parsed.isScheme('http') || parsed.isScheme('https')) ||
        parsed.host.isEmpty) {
      throw const FormatException('Enter a valid http:// or https:// RSS feed URL.');
    }
    final existing = loadSavedFeeds(prefs);
    if (existing.any((f) => f.url.toLowerCase() == trimmed.toLowerCase())) {
      return existing;
    }
    final effectiveName =
        name.trim().isNotEmpty ? name.trim() : parsed.host;
    final updated = [
      ...existing,
      CustomTorrentRssFeed(name: effectiveName, url: trimmed),
    ];
    await saveFeeds(prefs, updated);
    return updated;
  }

  static Future<List<CustomTorrentRssFeed>> removeFeed(
    SharedPreferences prefs,
    String url,
  ) async {
    final existing = loadSavedFeeds(prefs);
    final updated = existing
        .where((f) => f.url.toLowerCase() != url.trim().toLowerCase())
        .toList();
    await saveFeeds(prefs, updated);
    return updated;
  }

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(0)} KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  static String _decodeXmlText(String raw) {
    var s = raw.trim();
    final cdata = RegExp(r'^<!\[CDATA\[([\s\S]*?)\]\]>$').firstMatch(s);
    if (cdata != null) {
      s = cdata.group(1)!.trim();
    } else {
      s = s.replaceAll(RegExp(r'^<!\[CDATA\[|\]\]>$'), '').trim();
    }
    if (s.contains('&')) {
      s = html_parser.parseFragment(s).text ?? s;
    }
    return s.trim();
  }

  static String? _extractFirstTag(String xml, List<String> tagNames) {
    for (final tag in tagNames) {
      final escaped = RegExp.escape(tag);
      final m = RegExp(
        '<$escaped(?:\\s[^>]*)?>([\\s\\S]*?)</$escaped>',
        caseSensitive: false,
      ).firstMatch(xml);
      if (m != null) {
        final val = _decodeXmlText(m.group(1)!);
        if (val.isNotEmpty) return val;
      }
    }
    return null;
  }

  static String? _attr(String attrs, String name) {
    final m = RegExp(
      '$name\\s*=\\s*["\']([^"\']*)["\']',
      caseSensitive: false,
    ).firstMatch(attrs);
    return m != null ? _decodeXmlText(m.group(1)!) : null;
  }

  /// Parses an RSS 2.0 XML payload into structured [TorrentRssItem] entries,
  /// extracting `<title>`, `<link>`, `<enclosure>`, `magnet:` URIs, `infohash`,
  /// size, and seeders when present.
  static List<TorrentRssItem> parseRssFeed(
    String xml, {
    String? feedTitleOverride,
  }) {
    if (xml.trim().isEmpty) return const [];

    String channelTitle = feedTitleOverride?.trim() ?? '';
    if (channelTitle.isEmpty) {
      final preItem = xml.split(RegExp(r'<item[\s>]', caseSensitive: false)).first;
      channelTitle = _extractFirstTag(preItem, const ['title']) ?? 'RSS Feed';
    }

    final itemMatches = RegExp(
      r'<item\b[^>]*>([\s\S]*?)</item>',
      caseSensitive: false,
    ).allMatches(xml);

    final items = <TorrentRssItem>[];
    for (final m in itemMatches) {
      final block = m.group(1)!;
      final title = _extractFirstTag(block, const ['title']) ?? 'Untitled';
      final link = _extractFirstTag(block, const ['link']);
      final pubDate = _extractFirstTag(block, const ['pubDate']);
      final desc = _extractFirstTag(block, const ['description']) ?? '';

      String? magnetUri;
      String? enclosureUrl;
      int? enclosureLength;
      int? seeders;
      String? sizeLabel;

      // 1. Check direct magnet tags
      final directMagnetTag = _extractFirstTag(block, const [
        'magnetURI',
        'torrent:magnetURI',
        'nyaa:magnet',
      ]);
      if (directMagnetTag != null &&
          directMagnetTag.toLowerCase().startsWith('magnet:')) {
        magnetUri = directMagnetTag;
      }

      // 2. Check <enclosure .../>
      for (final encMatch in RegExp(
        r'<enclosure\s+([^>]+)/?>',
        caseSensitive: false,
      ).allMatches(block)) {
        final attrs = encMatch.group(1)!;
        final url = _attr(attrs, 'url');
        final lenStr = _attr(attrs, 'length');
        if (lenStr != null) {
          final parsedLen = int.tryParse(lenStr);
          if (parsedLen != null && parsedLen > 0) {
            enclosureLength ??= parsedLen;
          }
        }
        if (url != null && url.isNotEmpty) {
          if (url.toLowerCase().startsWith('magnet:')) {
            magnetUri ??= url;
          } else {
            enclosureUrl ??= url;
          }
        }
      }

      // 3. Check torznab:attr tags
      for (final tMatch in RegExp(
        r'<torznab:attr\s+([^>]+)/?>',
        caseSensitive: false,
      ).allMatches(block)) {
        final attrs = tMatch.group(1)!;
        final name = (_attr(attrs, 'name') ?? '').toLowerCase();
        final value = _attr(attrs, 'value') ?? '';
        if (value.isEmpty) continue;
        if (name == 'magneturl' && value.toLowerCase().startsWith('magnet:')) {
          magnetUri ??= value;
        } else if (name == 'size') {
          final parsedSize = int.tryParse(value);
          if (parsedSize != null && parsedSize > 0) {
            enclosureLength ??= parsedSize;
          }
        } else if (name == 'seeders') {
          seeders ??= int.tryParse(value);
        } else if (name == 'infohash' && magnetUri == null) {
          magnetUri =
              'magnet:?xt=urn:btih:${value.trim()}&dn=${Uri.encodeComponent(title)}';
        }
      }

      // 4. Check common torrent/nyaa namespace tags
      seeders ??= int.tryParse(
        _extractFirstTag(block, const ['nyaa:seeders', 'torrent:seeds', 'seeders']) ?? '',
      );
      final rawSizeTag = _extractFirstTag(block, const [
        'nyaa:size',
        'torrent:contentLength',
        'size',
      ]);
      if (rawSizeTag != null && rawSizeTag.isNotEmpty) {
        final asBytes = int.tryParse(rawSizeTag);
        if (asBytes != null && asBytes > 0) {
          enclosureLength ??= asBytes;
        } else {
          sizeLabel = rawSizeTag;
        }
      }

      if (enclosureLength != null && (sizeLabel == null || sizeLabel.isEmpty)) {
        sizeLabel = formatBytes(enclosureLength);
      }

      // 5. Look inside link or description or infoHash
      if (magnetUri == null &&
          link != null &&
          link.toLowerCase().startsWith('magnet:')) {
        magnetUri = link;
      }
      if (magnetUri == null) {
        final inlineMag = RegExp(
          r'''magnet:\?xt=urn:btih:[A-Za-z0-9]+[^\s"'<>]*''',
          caseSensitive: false,
        ).firstMatch(block);
        if (inlineMag != null) {
          magnetUri = _decodeXmlText(inlineMag.group(0)!);
        }
      }
      if (magnetUri == null) {
        final infoHash = _extractFirstTag(block, const [
          'nyaa:infoHash',
          'torrent:infoHash',
          'infoHash',
          'infohash',
        ]);
        if (infoHash != null && RegExp(r'^[A-Za-z0-9]{32,64}$').hasMatch(infoHash)) {
          magnetUri =
              'magnet:?xt=urn:btih:$infoHash&dn=${Uri.encodeComponent(title)}';
        }
      }

      if (sizeLabel == null && desc.isNotEmpty) {
        final sizeInDesc = RegExp(r'\b\d+(?:\.\d+)?\s*(?:GiB|MiB|KiB|GB|MB|KB)\b')
            .firstMatch(desc);
        if (sizeInDesc != null) sizeLabel = sizeInDesc.group(0);
      }

      final launchUri = magnetUri ?? enclosureUrl ?? link ?? '';
      if (launchUri.isEmpty) continue;

      items.add(TorrentRssItem(
        title: title,
        launchUri: launchUri,
        linkUrl: link,
        sizeLabel: sizeLabel,
        sizeBytes: enclosureLength,
        seeders: seeders,
        pubDate: pubDate,
        feedName: channelTitle,
      ));
    }

    return items;
  }

  Future<List<TorrentRssItem>> fetchFeed(
    String feedUrl, {
    String? feedName,
  }) async {
    final res = await _client
        .get(
          Uri.parse(feedUrl.trim()),
          headers: const {
            'Accept': 'application/rss+xml, application/xml, text/xml;q=0.9, */*;q=0.8',
            'User-Agent': _ua,
          },
        )
        .timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      throw Exception('Feed returned HTTP ${res.statusCode}');
    }
    final xml = utf8.decode(res.bodyBytes, allowMalformed: true);
    return parseRssFeed(xml, feedTitleOverride: feedName);
  }
}
