import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import '../models/manga.dart';
import 'anisearch_service.dart';
import 'doh_http_client.dart';

/// Single downloadable/playable file entry inside an Internet Archive item.
class ArchiveFileEntry {
  final String name;
  final String format;
  final String url;
  final int sizeBytes;
  final double? durationSeconds;
  final double? episodeNumber;
  final double? volumeNumber;

  const ArchiveFileEntry({
    required this.name,
    required this.format,
    required this.url,
    this.sizeBytes = 0,
    this.durationSeconds,
    this.episodeNumber,
    this.volumeNumber,
  });

  String get displayTitle {
    final base = name.split('/').last;
    final dot = base.lastIndexOf('.');
    return (dot > 0 ? base.substring(0, dot) : base)
        .replaceAll('_', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}

/// Public-domain book / light novel item returned from Internet Archive (`mediatype:texts`).
class ArchiveTextItem {
  final String identifier;
  final String title;
  final List<String> creators;
  final String description;
  final String coverUrl;
  final String date;
  final int downloads;
  final List<String> subjects;

  const ArchiveTextItem({
    required this.identifier,
    required this.title,
    this.creators = const [],
    this.description = '',
    required this.coverUrl,
    this.date = '',
    this.downloads = 0,
    this.subjects = const [],
  });

  MangaSummary toMangaSummary() {
    return MangaSummary(
      id: 'ia_$identifier',
      title: title,
      url: 'https://archive.org/details/$identifier',
      coverImage: coverUrl,
      latestChapter: 'Internet Archive • EPUB',
      status: 'Open Library / Archive',
      source: 'novel',
      authors: creators,
      type: 'novel',
      year: int.tryParse(RegExp(r'\b(19\d{2}|20\d{2})\b').firstMatch(date)?.group(1) ?? ''),
      updatedAt: date,
    );
  }
}

class ArchiveTextDetail {
  final ArchiveTextItem item;
  final List<ArchiveFileEntry> epubFiles;
  final List<ArchiveFileEntry> torrentFiles;

  const ArchiveTextDetail({
    required this.item,
    this.epubFiles = const [],
    this.torrentFiles = const [],
  });

  String? get primaryTorrentUrl =>
      torrentFiles.isNotEmpty ? torrentFiles.first.url : null;
}

/// Public-domain / open archival film, classic anime, or multi-episode upload (`mediatype:movies`).
class ArchiveVideoItem {
  final String identifier;
  final String title;
  final List<String> creators;
  final String description;
  final String coverUrl;
  final String date;
  final String year;
  final int downloads;
  final List<String> subjects;

  const ArchiveVideoItem({
    required this.identifier,
    required this.title,
    this.creators = const [],
    this.description = '',
    required this.coverUrl,
    this.date = '',
    this.year = '',
    this.downloads = 0,
    this.subjects = const [],
  });

  LiveActionItem toLiveActionItem() {
    return LiveActionItem(
      id: 'ia_$identifier',
      title: title,
      posterUrl: coverUrl,
      source: 'archive_org',
      year: year,
      releaseDate: date,
      status: 'ARCHIVE',
      description: description,
      detailSlug: identifier,
      isAnimated: subjects.any((s) =>
          s.toLowerCase().contains('anim') || s.toLowerCase().contains('cartoon')),
    );
  }
}

class ArchiveVideoDetail {
  final ArchiveVideoItem item;
  final List<ArchiveFileEntry> videoFiles;
  final List<ArchiveFileEntry> torrentFiles;

  const ArchiveVideoDetail({
    required this.item,
    this.videoFiles = const [],
    this.torrentFiles = const [],
  });

  String? get primaryTorrentUrl =>
      torrentFiles.isNotEmpty ? torrentFiles.first.url : null;

  LiveActionDetail toLiveActionDetail() {
    final eps = <LiveActionEpisode>[];
    for (int i = 0; i < videoFiles.length; i++) {
      final f = videoFiles[i];
      eps.add(LiveActionEpisode(
        id: f.url,
        number: i + 1,
        title: f.displayTitle.isNotEmpty ? f.displayTitle : 'Part ${i + 1}',
        isSub: true,
        embedMirrors: [
          (name: 'Internet Archive MP4', url: f.url),
        ],
      ));
    }
    return LiveActionDetail(
      item: item.toLiveActionItem(),
      description: item.description,
      genres: item.subjects.take(6).toList(),
      episodes: eps,
    );
  }
}

/// Shared client for public Internet Archive APIs (`advancedsearch.php`, `metadata`,
/// `download`, `services/img`), supporting open EPUB texts and archival MP4 videos.
class ArchiveOrgService {
  static const String _ua = 'AniTube/1.1 (https://github.com/conbott/AniTube)';
  static const Duration _defaultTimeout = Duration(seconds: 14);
  static const int _maxCacheEntries = 80;

  final http.Client _client;
  final Duration _retryDelay;
  final Duration _cacheTtl;
  final DateTime Function() _clock;
  final Map<String, ({Map<String, dynamic> data, DateTime expiresAt})> _cache = {};

  ArchiveOrgService({
    http.Client? client,
    Duration retryDelay = const Duration(milliseconds: 500),
    Duration cacheTtl = const Duration(minutes: 5),
    DateTime Function()? clock,
  })  : _client = client ?? DohHttpClient(),
        _retryDelay = retryDelay,
        _cacheTtl = cacheTtl,
        _clock = clock ?? DateTime.now;

  static String coverUrlFor(String identifier) =>
      'https://archive.org/services/img/${Uri.encodeComponent(identifier.trim())}';

  static String directFileUrl(String identifier, String fileName) {
    final cleanId = Uri.encodeComponent(identifier.trim());
    final cleanPath = fileName
        .split('/')
        .where((seg) => seg.isNotEmpty)
        .map(Uri.encodeComponent)
        .join('/');
    return 'https://archive.org/download/$cleanId/$cleanPath';
  }

  static bool isRestrictedItem(Map<String, dynamic> map) {
    final raw = map['access-restricted-item'];
    if (raw == true) return true;
    if (raw != null && raw.toString().trim().toLowerCase() == 'true') {
      return true;
    }
    return false;
  }

  static bool _isPrivateFile(Map<String, dynamic> file) {
    final raw = file['private'];
    if (raw == true) return true;
    if (raw != null && raw.toString().trim().toLowerCase() == 'true') {
      return true;
    }
    return false;
  }

  /// Builds a Lucene search expression scoped cleanly to `title`, `creator`, and `subject`.
  static String buildSearchQuery(String query, {required String mediatype}) {
    final cleaned = query
        .replaceAll(RegExp(r'["()\[\]{}:*?]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleaned.isEmpty) {
      if (mediatype == 'movies') {
        return '(subject:(anime) OR subject:(animation) OR subject:(classic)) AND mediatype:(movies)';
      }
      return '(subject:(light novel) OR subject:(fiction) OR subject:(epub)) AND mediatype:(texts)';
    }
    final terms = cleaned
        .split(' ')
        .where((t) => t.isNotEmpty)
        .map((t) => t)
        .join(' ');
    return '(title:($terms) OR creator:($terms) OR subject:($terms)) AND mediatype:($mediatype)';
  }

  /// Parses Archive.org `length` values (`"1420.5"`, `180`, `"04:59"`, `"01:12:30"`).
  static double? parseDurationSeconds(dynamic raw) {
    if (raw == null) return null;
    if (raw is num) return raw.toDouble();
    final s = raw.toString().trim();
    if (s.isEmpty) return null;
    final asNum = double.tryParse(s);
    if (asNum != null) return asNum;
    final parts = s.split(':');
    if (parts.length == 2) {
      final m = double.tryParse(parts[0].trim());
      final sec = double.tryParse(parts[1].trim());
      if (m != null && sec != null) return m * 60 + sec;
    } else if (parts.length == 3) {
      final h = double.tryParse(parts[0].trim());
      final m = double.tryParse(parts[1].trim());
      final sec = double.tryParse(parts[2].trim());
      if (h != null && m != null && sec != null) {
        return h * 3600 + m * 60 + sec;
      }
    }
    return null;
  }

  static double? extractVolumeNumber(String text) {
    final m = RegExp(
      r'(?:Volume|Vol\.?|v)\s*(\d+(?:\.\d+)?)',
      caseSensitive: false,
    ).firstMatch(text);
    if (m != null) return double.tryParse(m.group(1)!);
    return null;
  }

  static double? extractEpisodeNumber(String filename) {
    final base = filename.split('/').last;
    final patterns = [
      RegExp(r'(?:S\d+E|EP?|Episode\s*)[_.\-\s]*(\d+(?:\.\d+)?)',
          caseSensitive: false),
      RegExp(r'(?:^|[\s_\-\[(])(\d{1,3})(?:v\d+)?(?:[\s_\-\]).]|$)',
          caseSensitive: false),
    ];
    for (final p in patterns) {
      final m = p.firstMatch(base);
      if (m != null) {
        final v = double.tryParse(m.group(1)!);
        if (v != null && v > 0 && v < 1900) return v;
      }
    }
    return null;
  }

  static int compareNatural(String a, String b) {
    final re = RegExp(r'(\d+)|(\D+)');
    final ta = re.allMatches(a.toLowerCase()).toList();
    final tb = re.allMatches(b.toLowerCase()).toList();
    final len = ta.length < tb.length ? ta.length : tb.length;
    for (int i = 0; i < len; i++) {
      final sa = ta[i].group(0)!;
      final sb = tb[i].group(0)!;
      final na = int.tryParse(sa);
      final nb = int.tryParse(sb);
      if (na != null && nb != null) {
        final cmp = na.compareTo(nb);
        if (cmp != 0) return cmp;
      } else {
        final cmp = sa.compareTo(sb);
        if (cmp != 0) return cmp;
      }
    }
    return a.length.compareTo(b.length);
  }

  Future<Map<String, dynamic>?> _getJson(String url) async {
    if (_cacheTtl > Duration.zero) {
      final hit = _cache[url];
      if (hit != null) {
        if (_clock().isBefore(hit.expiresAt)) {
          return hit.data;
        }
        _cache.remove(url);
      }
    }

    const maxAttempts = 3;
    for (int attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        final res = await _client
            .get(
              Uri.parse(url),
              headers: const {
                'Accept': 'application/json',
                'User-Agent': _ua,
              },
            )
            .timeout(_defaultTimeout);

        if (res.statusCode == 429 ||
            res.statusCode == 502 ||
            res.statusCode == 503 ||
            res.statusCode == 504) {
          if (attempt + 1 < maxAttempts) {
            if (_retryDelay > Duration.zero) {
              await Future.delayed(_retryDelay * (attempt + 1));
            }
            continue;
          }
          return null;
        }
        if (res.statusCode != 200) return null;

        final decoded = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
        if (decoded is! Map<String, dynamic>) return null;

        if (_cacheTtl > Duration.zero) {
          _cache.remove(url);
          _cache[url] = (data: decoded, expiresAt: _clock().add(_cacheTtl));
          while (_cache.length > _maxCacheEntries) {
            _cache.remove(_cache.keys.first);
          }
        }
        return decoded;
      } catch (e) {
        if (attempt + 1 >= maxAttempts ||
            !DohHttpClient.isRecoverableNetworkError(e)) {
          debugPrint('[ArchiveOrgService] GET failed for $url: $e');
          return null;
        }
        if (_retryDelay > Duration.zero) {
          await Future.delayed(_retryDelay * (attempt + 1));
        }
      }
    }
    return null;
  }

  static List<String> _asStringList(dynamic raw) {
    if (raw == null) return const [];
    if (raw is List) {
      return raw
          .map((e) => e.toString().trim())
          .where((s) => s.isNotEmpty)
          .toList();
    }
    final s = raw.toString().trim();
    return s.isNotEmpty ? [s] : const [];
  }

  /// Strips HTML tags (`<div>`, `<br />`, `<p>`, etc.) and decodes entities into clean text.
  static String cleanDescriptionText(dynamic raw) {
    if (raw == null) return '';
    final joined = raw is List
        ? raw.map((e) => e.toString().trim()).where((s) => s.isNotEmpty).join('\n')
        : raw.toString().trim();
    if (joined.isEmpty) return '';

    final withBreaks = joined
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'</(p|div|li|h[1-6])>', caseSensitive: false), '\n');
    final parsed = html_parser.parse(withBreaks);
    final rawText = parsed.body?.text ?? parsed.documentElement?.text ?? withBreaks;

    final lines = rawText
        .split('\n')
        .map((line) => line.replaceAll(RegExp(r'[ \t\r]+'), ' ').trim())
        .where((line) => line.isNotEmpty)
        .toList();
    return lines.join('\n').trim();
  }

  static String _asDescription(dynamic raw) => cleanDescriptionText(raw);

  static int _asInt(dynamic raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return int.tryParse(raw?.toString() ?? '') ?? 0;
  }

  Future<List<Map<String, dynamic>>> _advancedSearch({
    required String query,
    required String mediatype,
    int rows = 20,
    int page = 1,
  }) async {
    final lucene = buildSearchQuery(query, mediatype: mediatype);
    final uri = Uri.https('archive.org', '/advancedsearch.php', {
      'q': lucene,
      'fl[]': [
        'identifier',
        'title',
        'creator',
        'mediatype',
        'description',
        'date',
        'year',
        'downloads',
        'subject',
        'access-restricted-item',
      ],
      'sort[]': ['downloads desc'],
      'rows': '$rows',
      'page': '$page',
      'output': 'json',
    });

    final json = await _getJson(uri.toString());
    final docs = (json?['response']?['docs'] as List<dynamic>?) ?? const [];
    return docs.whereType<Map<String, dynamic>>().where((d) {
      final id = (d['identifier'] ?? '').toString().trim();
      return id.isNotEmpty && !isRestrictedItem(d);
    }).toList();
  }

  /// Search open books / light novels (`mediatype:texts`).
  Future<List<ArchiveTextItem>> searchTexts(
    String query, {
    int rows = 20,
    int page = 1,
  }) async {
    final docs = await _advancedSearch(
      query: query,
      mediatype: 'texts',
      rows: rows,
      page: page,
    );
    return docs.map((d) {
      final id = d['identifier'].toString().trim();
      final title = (d['title'] ?? id).toString().trim();
      return ArchiveTextItem(
        identifier: id,
        title: title,
        creators: _asStringList(d['creator']),
        description: _asDescription(d['description']),
        coverUrl: coverUrlFor(id),
        date: (d['date'] ?? d['year'] ?? '').toString().trim(),
        downloads: _asInt(d['downloads']),
        subjects: _asStringList(d['subject']),
      );
    }).toList();
  }

  /// Fetch open `.epub` & `.torrent` files for a text item (`mediatype:texts`),
  /// returning `null` if the item is access-restricted.
  Future<ArchiveTextDetail?> getTextItemFiles(String identifier) async {
    final cleanId = identifier.trim().replaceFirst(RegExp(r'^ia_'), '');
    if (cleanId.isEmpty) return null;
    final json = await _getJson(
        'https://archive.org/metadata/${Uri.encodeComponent(cleanId)}');
    if (json == null) return null;

    final meta = (json['metadata'] as Map<String, dynamic>?) ?? const {};
    if (isRestrictedItem(meta)) {
      return null;
    }

    final files = (json['files'] as List<dynamic>?) ?? const [];
    final epubs = <ArchiveFileEntry>[];
    final torrents = <ArchiveFileEntry>[];

    for (final raw in files.whereType<Map<String, dynamic>>()) {
      if (_isPrivateFile(raw)) continue;
      final name = (raw['name'] ?? '').toString().trim();
      if (name.isEmpty) continue;
      final lower = name.toLowerCase();
      final format = (raw['format'] ?? '').toString().trim();
      final lowerFmt = format.toLowerCase();
      final sizeBytes = _asInt(raw['size']);

      if (lowerFmt == 'epub' || lower.endsWith('.epub')) {
        epubs.add(ArchiveFileEntry(
          name: name,
          format: format.isNotEmpty ? format : 'EPUB',
          url: directFileUrl(cleanId, name),
          sizeBytes: sizeBytes,
          volumeNumber: extractVolumeNumber(name),
        ));
      } else if (lowerFmt.contains('torrent') || lower.endsWith('.torrent')) {
        torrents.add(ArchiveFileEntry(
          name: name,
          format: format.isNotEmpty ? format : 'BitTorrent',
          url: directFileUrl(cleanId, name),
          sizeBytes: sizeBytes,
        ));
      }
    }

    epubs.sort((a, b) {
      final va = a.volumeNumber;
      final vb = b.volumeNumber;
      if (va != null && vb != null && va != vb) return va.compareTo(vb);
      return compareNatural(a.name, b.name);
    });

    final title = (meta['title'] ?? cleanId).toString().trim();
    final date = (meta['date'] ?? meta['year'] ?? '').toString().trim();
    return ArchiveTextDetail(
      item: ArchiveTextItem(
        identifier: cleanId,
        title: title,
        creators: _asStringList(meta['creator']),
        description: _asDescription(meta['description']),
        coverUrl: coverUrlFor(cleanId),
        date: date,
        subjects: _asStringList(meta['subject']),
      ),
      epubFiles: epubs,
      torrentFiles: torrents,
    );
  }

  /// Search public-domain films, classic anime, and multi-episode uploads (`mediatype:movies`).
  Future<List<ArchiveVideoItem>> searchVideos(
    String query, {
    int rows = 24,
    int page = 1,
  }) async {
    final docs = await _advancedSearch(
      query: query,
      mediatype: 'movies',
      rows: rows,
      page: page,
    );
    return docs.map((d) {
      final id = d['identifier'].toString().trim();
      final title = (d['title'] ?? id).toString().trim();
      final date = (d['date'] ?? '').toString().trim();
      final rawYear = (d['year'] ?? '').toString().trim();
      final year = rawYear.isNotEmpty
          ? rawYear
          : (RegExp(r'\b(19\d{2}|20\d{2})\b').firstMatch(date)?.group(1) ?? '');
      return ArchiveVideoItem(
        identifier: id,
        title: title,
        creators: _asStringList(d['creator']),
        description: _asDescription(d['description']),
        coverUrl: coverUrlFor(id),
        date: date,
        year: year,
        downloads: _asInt(d['downloads']),
        subjects: _asStringList(d['subject']),
      );
    }).toList();
  }

  /// Fetch playable `.mp4` derivatives for a video item, skipping thumbnails,
  /// samples/trailers, private files, and short clips (< 300s when `length` is present),
  /// sorted naturally for single-film or multi-episode playback.
  Future<ArchiveVideoDetail?> getVideoDetail(
    String identifier, {
    ArchiveVideoItem? baseItem,
  }) async {
    final cleanId = identifier.trim().replaceFirst(RegExp(r'^ia_'), '');
    if (cleanId.isEmpty) return null;
    final json = await _getJson(
        'https://archive.org/metadata/${Uri.encodeComponent(cleanId)}');
    if (json == null) return null;

    final meta = (json['metadata'] as Map<String, dynamic>?) ?? const {};
    if (isRestrictedItem(meta)) {
      return null;
    }

    final files = (json['files'] as List<dynamic>?) ?? const [];
    final candidates = <({ArchiveFileEntry entry, int qualityRank, String stemKey})>[];
    final torrents = <ArchiveFileEntry>[];

    for (final raw in files.whereType<Map<String, dynamic>>()) {
      if (_isPrivateFile(raw)) continue;
      final name = (raw['name'] ?? '').toString().trim();
      if (name.isEmpty) continue;
      final lower = name.toLowerCase();
      final format = (raw['format'] ?? '').toString().trim();
      final lowerFmt = format.toLowerCase();
      final sizeBytes = _asInt(raw['size']);

      if (lowerFmt.contains('torrent') || lower.endsWith('.torrent')) {
        torrents.add(ArchiveFileEntry(
          name: name,
          format: format.isNotEmpty ? format : 'BitTorrent',
          url: directFileUrl(cleanId, name),
          sizeBytes: sizeBytes,
        ));
        continue;
      }

      if (lower.contains('_thumb') ||
          lower.contains('.thumbs/') ||
          lower.contains('sample') ||
          lower.contains('trailer')) {
        continue;
      }

      final hasExcludedExt = lower.endsWith('.ogv') ||
          lower.endsWith('.avi') ||
          lower.endsWith('.mkv') ||
          lower.endsWith('.webm') ||
          lower.endsWith('.mov') ||
          lower.endsWith('.mpg') ||
          lower.endsWith('.mpeg') ||
          lower.endsWith('.iso') ||
          lower.endsWith('.jpg') ||
          lower.endsWith('.png') ||
          lower.endsWith('.gif') ||
          lower.endsWith('.xml') ||
          lower.endsWith('.txt') ||
          lower.endsWith('.srt') ||
          lower.endsWith('.vtt') ||
          lower.endsWith('.sqlite');
      if (hasExcludedExt) continue;

      final isPlayableMp4 = lower.endsWith('.mp4') ||
          (!lower.split('/').last.contains('.') &&
              (lowerFmt == 'mpeg4' || lowerFmt == 'h.264' || lowerFmt.contains('mpeg4')));
      if (!isPlayableMp4) continue;

      final durationSec = parseDurationSeconds(raw['length']);
      if (durationSec != null && durationSec < 300.0) {
        continue;
      }

      final qualityRank = lowerFmt == 'h.264'
          ? 3
          : (lowerFmt == 'mpeg4' && !lower.contains('_512kb') ? 2 : 1);
      final epNum = extractEpisodeNumber(name);
      final stemKey = epNum != null
          ? 'ep:${epNum.toString()}'
          : name
              .toLowerCase()
              .replaceAll(RegExp(r'(_512kb)?\.mp4$'), '')
              .replaceAll(RegExp(r'\s+'), ' ');

      candidates.add((
        entry: ArchiveFileEntry(
          name: name,
          format: format.isNotEmpty ? format : 'MPEG4',
          url: directFileUrl(cleanId, name),
          sizeBytes: sizeBytes,
          durationSeconds: durationSec,
          episodeNumber: epNum,
        ),
        qualityRank: qualityRank,
        stemKey: stemKey,
      ));
    }

    // Deduplicate derivative qualities per episode/file stem while keeping highest rank
    final bestByStem = <String, ({ArchiveFileEntry entry, int qualityRank})>{};
    for (final c in candidates) {
      final prev = bestByStem[c.stemKey];
      if (prev == null || c.qualityRank > prev.qualityRank) {
        bestByStem[c.stemKey] = (entry: c.entry, qualityRank: c.qualityRank);
      }
    }

    final videos = bestByStem.values.map((e) => e.entry).toList();
    videos.sort((a, b) {
      final ea = a.episodeNumber;
      final eb = b.episodeNumber;
      if (ea != null && eb != null && ea != eb) return ea.compareTo(eb);
      return compareNatural(a.name, b.name);
    });

    final title = (meta['title'] ?? baseItem?.title ?? cleanId).toString().trim();
    final date = (meta['date'] ?? baseItem?.date ?? '').toString().trim();
    final rawYear = (meta['year'] ?? baseItem?.year ?? '').toString().trim();
    final year = rawYear.isNotEmpty
        ? rawYear
        : (RegExp(r'\b(19\d{2}|20\d{2})\b').firstMatch(date)?.group(1) ?? '');

    return ArchiveVideoDetail(
      item: ArchiveVideoItem(
        identifier: cleanId,
        title: title,
        creators: baseItem?.creators.isNotEmpty == true
            ? baseItem!.creators
            : _asStringList(meta['creator']),
        description: _asDescription(meta['description']).isNotEmpty
            ? _asDescription(meta['description'])
            : (baseItem?.description ?? ''),
        coverUrl: coverUrlFor(cleanId),
        date: date,
        year: year,
        downloads: baseItem?.downloads ?? 0,
        subjects: baseItem?.subjects.isNotEmpty == true
            ? baseItem!.subjects
            : _asStringList(meta['subject']),
      ),
      videoFiles: videos,
      torrentFiles: torrents,
    );
  }
}
