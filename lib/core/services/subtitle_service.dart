import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import '../models/stream_source.dart';

class SubtitleCue {
  final Duration start;
  final Duration end;
  final String text;

  SubtitleCue({
    required this.start,
    required this.end,
    required this.text,
  });

  bool isActiveAt(Duration position) {
    return position >= start && position <= end;
  }
}

class SubtitleService {
  final http.Client _client;

  SubtitleService({http.Client? client}) : _client = client ?? http.Client();

  /// Fetch and parse a WebVTT, SRT, `.gz` (OpenSubtitles REST), or `.zip` (YIFY/YTS) subtitle file.
  /// Always decodes raw bytes rather than `res.body` so malformed server Content-Type headers
  /// (e.g. trailing semicolon `text/vtt; charset=utf-8;` on OneTouchTV) never abort parsing.
  Future<List<SubtitleCue>> loadSubtitles(
    String url, {
    Map<String, String>? headers,
  }) async {
    if (url.isEmpty) return [];

    try {
      final effectiveHeaders = <String, String>{
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
        if (!url.contains('strem.io') &&
            !url.contains('opensubtitles') &&
            !url.contains('subsource.net') &&
            !url.contains('yts-subs') &&
            !url.contains('yifysubtitles') &&
            !url.contains('vidsrc') &&
            !url.contains('onetouchtv') &&
            !url.contains('gestdown.info') &&
            !url.contains('edatribe.com') &&
            !url.contains('beta.cno.to') &&
            !url.contains('qqqcdn.cloud') &&
            !url.contains('subdl.com'))
          'Referer': 'https://zokoanime.video/',
        if (url.contains('beta.cno.to')) 'Referer': 'https://beta.cno.to/',
        if (url.contains('edatribe.com')) 'Referer': 'https://cc.edatribe.com/',
        if (url.contains('qqqcdn.cloud')) 'Referer': 'https://kaembed.net/',
        ...?headers,
      };

      var downloadUrl = url;
      if (url.startsWith('https://api.subsource.net/v1/subtitle/') &&
          !url.contains('/download/')) {
        final detailRes = await _client
            .get(Uri.parse(url), headers: effectiveHeaders)
            .timeout(const Duration(seconds: 8));
        if (detailRes.statusCode != 200) return [];
        final detailJson = jsonDecode(utf8.decode(detailRes.bodyBytes, allowMalformed: true));
        final subObj = detailJson is Map ? detailJson['subtitle'] : null;
        final token = (subObj is Map ? subObj['download_token'] : null)?.toString().trim() ?? '';
        if (token.isEmpty) return [];
        downloadUrl = 'https://api.subsource.net/v1/subtitle/download/$token';
      }

      final res = await _client
          .get(Uri.parse(downloadUrl), headers: effectiveHeaders)
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200 || res.bodyBytes.isEmpty) return [];

      final text = _decodeSubtitlePayload(res.bodyBytes, downloadUrl);
      if (text.trim().isEmpty) return [];
      return parseWebVTT(text);
    } catch (_) {
      return [];
    }
  }

  static String _decodeSubtitlePayload(Uint8List bytes, String url) {
    try {
      final lowerUrl = url.toLowerCase();
      // Check ZIP signature PK\x03\x04
      if (bytes.length >= 4 &&
          bytes[0] == 0x50 &&
          bytes[1] == 0x4B &&
          bytes[2] == 0x03 &&
          bytes[3] == 0x04) {
        final archive = ZipDecoder().decodeBytes(bytes);
        for (final file in archive.files) {
          if (!file.isFile) continue;
          final name = file.name.toLowerCase();
          if (name.endsWith('.srt') || name.endsWith('.vtt') || archive.files.length == 1) {
            final content = file.content as List<int>;
            return utf8.decode(content, allowMalformed: true);
          }
        }
      }
      // Check GZIP magic bytes 0x1F 0x8B or `.gz` URL
      if ((bytes.length >= 2 && bytes[0] == 0x1F && bytes[1] == 0x8B) ||
          lowerUrl.endsWith('.gz')) {
        final unzipped = GZipDecoder().decodeBytes(bytes);
        return utf8.decode(unzipped, allowMalformed: true);
      }
    } catch (_) {}
    return utf8.decode(bytes, allowMalformed: true);
  }

  /// Parse WebVTT or SRT formatted text into a list of SubtitleCue
  List<SubtitleCue> parseWebVTT(String vttContent) {
    final normalized = vttContent.replaceFirst('\uFEFF', '');
    final cues = <SubtitleCue>[];
    final lines = const LineSplitter().convert(normalized);

    Duration? currentStart;
    Duration? currentEnd;
    final currentTextLines = <String>[];

    final timeRegex = RegExp(
      r'(?:(\d{1,2}):)?(\d{2}):(\d{2})[.,](\d{3})\s*-->\s*(?:(\d{1,2}):)?(\d{2}):(\d{2})[.,](\d{3})',
    );

    void flushCue() {
      if (currentStart != null && currentEnd != null && currentTextLines.isNotEmpty) {
        final cleanText = _cleanText(currentTextLines.join('\n'));
        if (cleanText.isNotEmpty) {
          cues.add(SubtitleCue(start: currentStart!, end: currentEnd!, text: cleanText));
        }
      }
      currentStart = null;
      currentEnd = null;
      currentTextLines.clear();
    }

    for (int i = 0; i < lines.length; i++) {
      final line = lines[i].trim();

      if (line.isEmpty ||
          line == 'WEBVTT' ||
          line.startsWith('NOTE') ||
          line.startsWith('STYLE') ||
          line.startsWith('REGION')) {
        flushCue();
        continue;
      }

      final match = timeRegex.firstMatch(line);
      if (match != null) {
        flushCue();
        final startH = int.tryParse(match.group(1) ?? '0') ?? 0;
        final startM = int.tryParse(match.group(2) ?? '0') ?? 0;
        final startS = int.tryParse(match.group(3) ?? '0') ?? 0;
        final startMs = int.tryParse(match.group(4) ?? '0') ?? 0;
        currentStart = Duration(
          hours: startH,
          minutes: startM,
          seconds: startS,
          milliseconds: startMs,
        );

        final endH = int.tryParse(match.group(5) ?? '0') ?? 0;
        final endM = int.tryParse(match.group(6) ?? '0') ?? 0;
        final endS = int.tryParse(match.group(7) ?? '0') ?? 0;
        final endMs = int.tryParse(match.group(8) ?? '0') ?? 0;
        currentEnd = Duration(
          hours: endH,
          minutes: endM,
          seconds: endS,
          milliseconds: endMs,
        );
        continue;
      }

      if (currentStart != null && currentEnd != null) {
        currentTextLines.add(line);
      }
    }

    flushCue();
    if (cues.isEmpty && normalized.contains('Dialogue:')) {
      return _parseAssSubtitles(lines);
    }
    return cues;
  }

  List<SubtitleCue> _parseAssSubtitles(List<String> lines) {
    final cues = <SubtitleCue>[];
    final assTimeRx = RegExp(r'^(\d+):(\d{2}):(\d{2})[.](\d{1,3})$');
    Duration? parseAssDur(String raw) {
      final m = assTimeRx.firstMatch(raw.trim());
      if (m == null) return null;
      final h = int.parse(m.group(1)!);
      final min = int.parse(m.group(2)!);
      final s = int.parse(m.group(3)!);
      final frac = m.group(4)!;
      final ms = frac.length == 2 ? int.parse(frac) * 10 : int.parse(frac.padRight(3, '0').substring(0, 3));
      return Duration(hours: h, minutes: min, seconds: s, milliseconds: ms);
    }

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (!line.startsWith('Dialogue:')) continue;
      final payload = line.substring('Dialogue:'.length);
      final parts = payload.split(',');
      if (parts.length < 10) continue;
      final start = parseAssDur(parts[1]);
      final end = parseAssDur(parts[2]);
      if (start == null || end == null) continue;
      final text = _cleanText(parts.sublist(9).join(','));
      if (text.isNotEmpty) {
        cues.add(SubtitleCue(start: start, end: end, text: text));
      }
    }
    return cues;
  }

  String _cleanText(String raw) {
    return raw
        .replaceAll(r'\N', '\n')
        .replaceAll(r'\n', '\n')
        .replaceAll(r'\h', ' ')
        .replaceAll(RegExp(r'\{\\[^}]*\}'), '') // Strip ASS override tags like {\an8}
        .replaceAll(RegExp(r'<[^>]*>'), '') // Strip HTML tags like <b>, <i>, <c>
        .replaceAll(RegExp(r'&nbsp;'), ' ')
        .replaceAll(RegExp(r'&amp;'), '&')
        .replaceAll(RegExp(r'&lt;'), '<')
        .replaceAll(RegExp(r'&gt;'), '>')
        .replaceAll(RegExp(r'&#39;|&apos;'), "'")
        .replaceAll(RegExp(r'&quot;'), '"')
        .trim();
  }

  static const Map<String, String> _langMap = {
    'eng': 'English',
    'en': 'English',
    'english': 'English',
    'ara': 'Arabic',
    'ar': 'Arabic',
    'arabic': 'Arabic',
    'ben': 'Bangla',
    'bn': 'Bangla',
    'bengali': 'Bangla',
    'bangla': 'Bangla',
    'chi': 'Chinese',
    'zho': 'Chinese',
    'zh': 'Chinese',
    'chs': 'Chinese',
    'cht': 'Chinese',
    'fil': 'Filipino',
    'tgl': 'Filipino',
    'tl': 'Filipino',
    'fre': 'French',
    'fra': 'French',
    'fr': 'French',
    'french': 'French',
    'hin': 'Hindi',
    'hi': 'Hindi',
    'hindi': 'Hindi',
    'ind': 'Indonesian',
    'id': 'Indonesian',
    'indonesian': 'Indonesian',
    'jpn': 'Japanese',
    'ja': 'Japanese',
    'kor': 'Korean',
    'ko': 'Korean',
    'por': 'Portuguese',
    'pob': 'Portuguese',
    'pt': 'Portuguese',
    'spa': 'Spanish',
    'es': 'Spanish',
    'spanish': 'Spanish',
    'ger': 'German',
    'deu': 'German',
    'de': 'German',
    'ita': 'Italian',
    'it': 'Italian',
    'rus': 'Russian',
    'ru': 'Russian',
    'tur': 'Turkish',
    'tr': 'Turkish',
    'vie': 'Vietnamese',
    'vi': 'Vietnamese',
    'tha': 'Thai',
    'th': 'Thai',
    'may': 'Malay',
    'msa': 'Malay',
    'ms': 'Malay',
    'pol': 'Polish',
    'pl': 'Polish',
    'dut': 'Dutch',
    'nld': 'Dutch',
    'nl': 'Dutch',
  };

  static const List<String> _preferredLangOrder = [
    'English',
    'Arabic',
    'Bangla',
    'Chinese',
    'Filipino',
    'French',
    'Hindi',
    'Indonesian',
    'Japanese',
    'Korean',
    'Portuguese',
    'Spanish',
  ];

  static String normalizeLanguageName(String codeOrLabel) {
    final trimmed = codeOrLabel.trim();
    if (trimmed.isEmpty) return 'Unknown';
    final lower = trimmed.toLowerCase();
    if (_langMap.containsKey(lower)) return _langMap[lower]!;
    if (lower.length > 3) {
      return '${trimmed[0].toUpperCase()}${trimmed.substring(1)}';
    }
    return trimmed.toUpperCase();
  }

  static List<SubtitleTrack> _sortAndLimitByLanguage(
    Map<String, List<({String url, String? detail})>> byLang, {
    required String provider,
  }) {
    final sortedLangs = byLang.keys.toList()
      ..sort((a, b) {
        final ia = _preferredLangOrder.indexOf(a);
        final ib = _preferredLangOrder.indexOf(b);
        if (ia != -1 && ib != -1) return ia.compareTo(ib);
        if (ia != -1) return -1;
        if (ib != -1) return 1;
        return a.compareTo(b);
      });

    final tracks = <SubtitleTrack>[];
    for (final lang in sortedLangs) {
      final entries = byLang[lang]!;
      for (int i = 0; i < entries.length; i++) {
        final e = entries[i];
        final tag = (e.detail ?? '').trim();
        final label = tag.isNotEmpty
            ? '$lang · $tag'
            : (i == 0 ? lang : '$lang (${i + 1})');
        tracks.add(SubtitleTrack(
          label: label,
          file: e.url,
          kind: 'captions',
          isDefault: lang == 'English' && i == 0,
          provider: provider,
        ));
      }
    }
    return tracks;
  }

  static String? _compactReleaseTag(String raw) {
    final cleaned = raw.trim();
    if (cleaned.isEmpty) return null;
    final tokens = <String>[];
    final lower = cleaned.toLowerCase();
    for (final marker in const ['2160p', '1080p', '720p', 'bluray', 'blu-ray', 'web-dl', 'webrip', 'hdtv', 'nf', 'amzn', 'sdh', 'hi']) {
      if (lower.contains(marker)) {
        tokens.add(marker.toUpperCase());
        if (tokens.length >= 2) break;
      }
    }
    if (tokens.isNotEmpty) return tokens.join(' ');
    return cleaned.length > 22 ? '${cleaned.substring(0, 19)}...' : cleaned;
  }

  /// Parses Stremio OpenSubtitles v3 response JSON (`provider: 'opensubtitles'`).
  static List<SubtitleTrack> parseOpenSubtitlesJson(String jsonBody) {
    try {
      final decoded = jsonDecode(jsonBody);
      if (decoded is! Map<String, dynamic>) return const [];
      final rawList = decoded['subtitles'];
      if (rawList is! List) return const [];

      final seenUrls = <String>{};
      final byLang = <String, List<({String url, String? detail})>>{};

      for (final item in rawList) {
        if (item is! Map<String, dynamic>) continue;
        final url = (item['url'] ?? '').toString().trim();
        if (url.isEmpty || !url.startsWith('http') || !seenUrls.add(url)) {
          continue;
        }
        final langRaw = (item['lang'] ?? item['SubLanguageID'] ?? 'eng').toString();
        final lang = normalizeLanguageName(langRaw);
        final fileName = (item['subtitleFileName'] ?? item['movieReleaseName'] ?? '').toString();
        final bucket = byLang.putIfAbsent(lang, () => []);
        if (bucket.length < 3) {
          bucket.add((url: url, detail: _compactReleaseTag(fileName)));
        }
      }

      return _sortAndLimitByLanguage(byLang, provider: 'opensubtitles');
    } catch (_) {
      return const [];
    }
  }

  /// Parses legacy key-free `rest.opensubtitles.org` JSON (`provider: 'opensubtitles_rest'`).
  static List<SubtitleTrack> parseOpenSubtitlesRestJson(String jsonBody) {
    try {
      final decoded = jsonDecode(jsonBody);
      if (decoded is! List) return const [];
      final seenUrls = <String>{};
      final byLang = <String, List<({String url, String? detail})>>{};

      for (final item in decoded.whereType<Map<String, dynamic>>()) {
        final url = (item['SubDownloadLink'] ?? '').toString().trim();
        if (url.isEmpty || !url.startsWith('http') || !seenUrls.add(url)) {
          continue;
        }
        final langRaw = (item['SubLanguageID'] ?? item['LanguageName'] ?? 'eng').toString();
        final lang = normalizeLanguageName(langRaw);
        final rel = (item['MovieReleaseName'] ?? item['SubFileName'] ?? '').toString();
        final bucket = byLang.putIfAbsent(lang, () => []);
        if (bucket.length < 2) {
          bucket.add((url: url, detail: _compactReleaseTag(rel)));
        }
      }

      return _sortAndLimitByLanguage(byLang, provider: 'opensubtitles_rest');
    } catch (_) {
      return const [];
    }
  }

  /// Parses `yts-subs.com/movie-imdb/tt...` HTML (`provider: 'yify'`).
  static List<SubtitleTrack> parseYtsSubsHtml(String html) {
    try {
      final seenUrls = <String>{};
      final byLang = <String, List<({String url, String? detail})>>{};

      final rx = RegExp(
        r'''href=['"](/subtitles/([a-z0-9-]+?)-([a-z-]+)-yify-(\d+))['"]''',
        caseSensitive: false,
      );
      for (final m in rx.allMatches(html)) {
        final slugPart = m.group(2) ?? '';
        final langSlug = m.group(3) ?? '';
        final subId = m.group(4) ?? '';
        if (slugPart.isEmpty || langSlug.isEmpty || subId.isEmpty) continue;
        final zipUrl = 'https://yts-subs.com/subtitle/$slugPart-$langSlug-yify-$subId.zip';
        if (!seenUrls.add(zipUrl)) continue;
        final lang = normalizeLanguageName(langSlug.split('-').first);
        final bucket = byLang.putIfAbsent(lang, () => []);
        if (bucket.length < 2) {
          bucket.add((url: zipUrl, detail: null));
        }
      }

      return _sortAndLimitByLanguage(byLang, provider: 'yify');
    } catch (_) {
      return const [];
    }
  }

  /// Resolves an IMDb ID (`tt...`) from Stremio's Cinemeta catalog, preferring matching [year].
  Future<String?> resolveImdbId({
    required String title,
    required bool isMovie,
    int? year,
  }) async {
    final extractedYear = year ??
        int.tryParse(RegExp(r'\((\d{4})\)').firstMatch(title)?.group(1) ?? '');
    final cleaned = title
        .replaceAll(RegExp(r'\(\d{4}\)$'), '')
        .replaceAll(RegExp(r'\b(?:season|series|part)\s*\d+\b', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleaned.isEmpty) return null;

    final typesToTry = isMovie ? ['movie', 'series'] : ['series', 'movie'];
    for (final kind in typesToTry) {
      try {
        final uri = Uri.parse(
          'https://v3-cinemeta.strem.io/catalog/$kind/top/search=${Uri.encodeComponent(cleaned)}.json',
        );
        final res = await _client.get(uri).timeout(const Duration(seconds: 7));
        if (res.statusCode != 200) continue;
        final data = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
        if (data is! Map<String, dynamic>) continue;
        final metas = (data['metas'] as List?)?.whereType<Map<String, dynamic>>().toList() ?? const [];
        if (metas.isEmpty) continue;

        if (extractedYear != null) {
          for (final m in metas) {
            final rel = (m['releaseInfo'] ?? m['year'] ?? '').toString();
            final imdb = (m['imdb_id'] ?? m['id'] ?? '').toString().trim();
            if (rel.contains('$extractedYear') && imdb.startsWith('tt')) {
              return imdb;
            }
          }
        }
        for (final m in metas) {
          final imdb = (m['imdb_id'] ?? m['id'] ?? '').toString().trim();
          if (imdb.startsWith('tt')) return imdb;
        }
      } catch (_) {}
    }
    return null;
  }

  /// Fetches multi-language `.srt` subtitles from OpenSubtitles v3 + Stremio Subtitles v2 fallback.
  Future<List<SubtitleTrack>> fetchOpenSubtitles({
    required String title,
    int? season,
    int? episode,
    bool isMovie = false,
    int? year,
    String? imdbId,
  }) async {
    try {
      final resolvedImdb =
          (imdbId != null && imdbId.startsWith('tt'))
              ? imdbId
              : await resolveImdbId(title: title, isMovie: isMovie, year: year);
      if (resolvedImdb == null) return const [];

      final subKey = isMovie
          ? 'movie/$resolvedImdb'
          : 'series/$resolvedImdb:${season ?? 1}:${episode ?? 1}';

      for (final host in const [
        'https://opensubtitles-v3.strem.io',
        'https://subtitles.strem.io',
      ]) {
        try {
          final uri = Uri.parse('$host/subtitles/$subKey.json');
          final res = await _client.get(uri).timeout(const Duration(seconds: 8));
          if (res.statusCode == 200) {
            final parsed = parseOpenSubtitlesJson(
              utf8.decode(res.bodyBytes, allowMalformed: true),
            );
            if (parsed.isNotEmpty) return parsed;
          }
        } catch (_) {}
      }
      return const [];
    } catch (_) {
      return const [];
    }
  }

  static const String _subdlApiKey = String.fromEnvironment('SUBDL_API_KEY');
  static const String _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  static final Map<String, List<String>> _ccDirCache = {};

  /// Fetches key-free multi-provider external subtitles from:
  /// 1. Beta.cno Screen Subs (`beta.cno.to/screen-api/subs/list`, OpenSubtitles + Addic7ed VTT)
  /// 2. Gestdown (`api.gestdown.info`, Addic7ed-backed TV subtitles from SubSearch)
  /// 3. CC.Edatribe (`cc.edatribe.com`, Closed Captions for Anime Dubs & Anime Movies)
  /// 4. SubSource (`api.subsource.net/v1`)
  /// 5. OpenSubtitles v3 (`opensubtitles-v3.strem.io` / `subtitles.strem.io`)
  /// 6. OpenSubtitles Archive REST (`rest.opensubtitles.org`)
  /// 7. YIFY / YTS Subtitles (`yts-subs.com`, for movies)
  /// 8. Optional SubDL API (`api.subdl.com/api/v1/subtitles`) when `SUBDL_API_KEY` is provided.
  Future<List<SubtitleTrack>> fetchMultiProviderSubtitles({
    required String title,
    int? season,
    int? episode,
    bool isMovie = false,
    int? year,
    String? imdbId,
    String? tmdbId,
  }) async {
    final resolvedImdb =
        (imdbId != null && imdbId.startsWith('tt'))
            ? imdbId
            : await resolveImdbId(title: title, isMovie: isMovie, year: year);

    final futures = <Future<List<SubtitleTrack>>>[
      _fetchBetaCnoSubtitles(
        title: title,
        season: season,
        episode: episode,
        isMovie: isMovie,
        year: year,
        tmdbId: tmdbId,
      ),
      if (!isMovie)
        _fetchGestdown(
          title: title,
          season: season ?? 1,
          episode: episode ?? 1,
        ),
      _fetchCcEdatribe(
        title: title,
        episode: episode ?? 1,
        isMovie: isMovie,
      ),
      _fetchSubSource(
        title: title,
        season: season,
        episode: episode,
        isMovie: isMovie,
        year: year,
      ),
      if (resolvedImdb != null)
        fetchOpenSubtitles(
          title: title,
          season: season,
          episode: episode,
          isMovie: isMovie,
          year: year,
          imdbId: resolvedImdb,
        ),
      if (resolvedImdb != null)
        _fetchOpenSubtitlesRest(
          imdbId: resolvedImdb,
          season: isMovie ? null : (season ?? 1),
          episode: isMovie ? null : (episode ?? 1),
        ),
      if (resolvedImdb != null && isMovie) _fetchYtsSubs(resolvedImdb),
      if (_subdlApiKey.isNotEmpty)
        _fetchSubDlIfConfigured(
          title: title,
          imdbId: resolvedImdb,
          season: season,
          episode: episode,
          isMovie: isMovie,
        ),
    ];

    final lists = await Future.wait(
      futures.map((f) => f.catchError((_) => const <SubtitleTrack>[])),
    );
    final seen = <String>{};
    final combined = <SubtitleTrack>[];
    for (final grp in lists) {
      for (final t in grp) {
        if (t.file.isNotEmpty && seen.add(t.file)) {
          combined.add(t);
        }
      }
    }
    return combined;
  }

  /// Interactive manual subtitle search (SubSearch workflow inside Player Settings / Subtitles UI).
  /// Queries Beta.cno (OS + Addic7ed), Gestdown, CC.Edatribe (Anime CC), SubSource,
  /// OpenSubtitles v3/Archive, and YIFY for the user-supplied [query].
  Future<List<SubtitleTrack>> searchSubtitlesManual({
    required String query,
    int? season,
    int? episode,
    bool isMovie = false,
    int? year,
    String? imdbId,
    String? tmdbId,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    return fetchMultiProviderSubtitles(
      title: trimmed,
      season: season,
      episode: episode,
      isMovie: isMovie,
      year: year,
      imdbId: imdbId,
      tmdbId: tmdbId,
    );
  }

  static String _stripTitleNoise(String raw) => raw
      .replaceAll(RegExp(r'\(\d{4}\)$'), '')
      .replaceAll(RegExp(r'\b(?:season|series|part)\s*\d+\b', caseSensitive: false), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  /// Resolves TMDB ID on `beta.cno.to/screen-api` if needed and fetches OpenSubtitles + Addic7ed WebVTT tracks.
  Future<List<SubtitleTrack>> _fetchBetaCnoSubtitles({
    required String title,
    int? season,
    int? episode,
    bool isMovie = false,
    int? year,
    String? tmdbId,
  }) async {
    try {
      String cleanTmdb = (tmdbId ?? '')
          .replaceFirst(RegExp(r'^cc_(?:movie|tv)_'), '')
          .trim();
      bool targetIsMovie = isMovie;

      if (cleanTmdb.isEmpty) {
        final cleanTitle = _stripTitleNoise(title);
        if (cleanTitle.isEmpty) return const [];
        final sRes = await _client
            .get(
              Uri.parse(
                'https://beta.cno.to/screen-api/search?q=${Uri.encodeQueryComponent(cleanTitle)}&type=all&page=1',
              ),
              headers: const {'User-Agent': _ua, 'Referer': 'https://beta.cno.to/'},
            )
            .timeout(const Duration(seconds: 7));
        if (sRes.statusCode != 200) return const [];
        final decoded = jsonDecode(utf8.decode(sRes.bodyBytes, allowMalformed: true));
        final results = (decoded is Map ? decoded['results'] : null) as List?;
        if (results == null || results.isEmpty) return const [];

        final qCompact = cleanTitle.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
        Map<String, dynamic>? best;
        int bestScore = -1;
        for (final r in results.whereType<Map<String, dynamic>>()) {
          final rTitle = (r['title'] ?? '').toString();
          final rCompact = rTitle.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
          final rType = (r['type'] ?? '').toString().toLowerCase();
          final rYear = (r['year'] as num?)?.toInt();
          int score = 0;
          if (rCompact == qCompact) {
            score += 100;
          } else if (rCompact.startsWith(qCompact) || qCompact.startsWith(rCompact)) {
            score += 60;
          } else if (rCompact.contains(qCompact)) {
            score += 30;
          }
          if (isMovie && rType == 'movie') score += 20;
          if (!isMovie && rType == 'tv') score += 20;
          if (year != null && rYear != null && (year - rYear).abs() <= 1) score += 25;
          if (score > bestScore) {
            bestScore = score;
            best = r;
          }
        }
        if (best == null || bestScore < 30) return const [];
        cleanTmdb = (best['id'] ?? '').toString().trim();
        targetIsMovie = (best['type'] ?? '').toString().toLowerCase() == 'movie';
      }

      if (cleanTmdb.isEmpty) return const [];
      final subRef = targetIsMovie
          ? 'movie/$cleanTmdb'
          : 'tv/$cleanTmdb/${season ?? 1}/${episode ?? 1}';
      final listRes = await _client
          .get(
            Uri.parse('https://beta.cno.to/screen-api/subs/list/$subRef'),
            headers: const {'User-Agent': _ua, 'Referer': 'https://beta.cno.to/'},
          )
          .timeout(const Duration(seconds: 7));
      if (listRes.statusCode != 200) return const [];
      return parseBetaCnoSubsJson(
        utf8.decode(listRes.bodyBytes, allowMalformed: true),
        subRef: subRef,
      );
    } catch (_) {
      return const [];
    }
  }

  /// Parses `beta.cno.to/screen-api/subs/list/...` JSON (`provider: 'cno'`).
  static List<SubtitleTrack> parseBetaCnoSubsJson(
    String jsonBody, {
    required String subRef,
  }) {
    try {
      final decoded = jsonDecode(jsonBody);
      if (decoded is! Map<String, dynamic>) return const [];
      final files = decoded['files'] as List?;
      if (files == null || files.isEmpty) return const [];

      final seenUrls = <String>{};
      final byLang = <String, List<({String url, String? detail})>>{};
      for (final f in files.whereType<Map<String, dynamic>>()) {
        final fileId = (f['id'] ?? '').toString().trim();
        final langCode = (f['lang'] ?? 'en').toString().trim();
        if (fileId.isEmpty || langCode.isEmpty) continue;
        final url =
            'https://beta.cno.to/screen/subs/$subRef/${Uri.encodeComponent(langCode)}.vtt?file=${Uri.encodeQueryComponent(fileId)}';
        if (!seenUrls.add(url)) continue;

        final langName = normalizeLanguageName(
          (f['label'] ?? '').toString().trim().isNotEmpty
              ? f['label'].toString()
              : langCode,
        );
        final src = (f['source'] ?? '').toString().trim();
        final rel = (f['release'] ?? '').toString().trim();
        final tag = _compactReleaseTag(rel.isNotEmpty ? rel : src);
        final detail = src.isNotEmpty && tag != null && !tag.contains(src.toUpperCase())
            ? '$src · $tag'
            : (tag ?? (src.isNotEmpty ? src : null));

        final bucket = byLang.putIfAbsent(langName, () => []);
        if (bucket.length < 3) {
          bucket.add((url: url, detail: detail));
        }
      }
      return _sortAndLimitByLanguage(byLang, provider: 'cno');
    } catch (_) {
      return const [];
    }
  }

  /// Gestdown (`api.gestdown.info`) Addic7ed-backed TV subtitle provider (from SubSearch).
  Future<List<SubtitleTrack>> _fetchGestdown({
    required String title,
    required int season,
    required int episode,
  }) async {
    try {
      final cleanTitle = _stripTitleNoise(title);
      if (cleanTitle.isEmpty) return const [];
      final searchRes = await _client
          .get(
            Uri.parse('https://api.gestdown.info/shows/search/${Uri.encodeComponent(cleanTitle)}'),
            headers: const {'User-Agent': _ua, 'Accept': 'application/json'},
          )
          .timeout(const Duration(seconds: 7));
      if (searchRes.statusCode != 200) return const [];
      final showId = pickGestdownShowId(
        utf8.decode(searchRes.bodyBytes, allowMalformed: true),
        title: cleanTitle,
      );
      if (showId == null || showId.isEmpty) return const [];

      final subRes = await _client
          .get(
            Uri.parse('https://api.gestdown.info/subtitles/get/$showId/$season/$episode/English'),
            headers: const {'User-Agent': _ua, 'Accept': 'application/json'},
          )
          .timeout(const Duration(seconds: 7));
      if (subRes.statusCode != 200) return const [];
      return parseGestdownListJson(utf8.decode(subRes.bodyBytes, allowMalformed: true));
    } catch (_) {
      return const [];
    }
  }

  static String? pickGestdownShowId(
    String searchJson, {
    required String title,
  }) {
    try {
      final decoded = jsonDecode(searchJson);
      final shows = (decoded is Map ? decoded['shows'] : null) as List?;
      if (shows == null || shows.isEmpty) return null;
      final qCompact = title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
      Map<String, dynamic>? best;
      int bestScore = -1;
      for (final s in shows.whereType<Map<String, dynamic>>()) {
        final name = (s['name'] ?? '').toString();
        final nCompact = name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
        int score = 0;
        if (nCompact == qCompact) {
          score = 100;
        } else if (nCompact.startsWith(qCompact) || qCompact.startsWith(nCompact)) {
          score = 60;
        } else if (nCompact.contains(qCompact)) {
          score = 30;
        }
        if (score > bestScore) {
          bestScore = score;
          best = s;
        }
      }
      if (best == null || bestScore < 30) return null;
      return (best['id'] ?? '').toString().trim();
    } catch (_) {
      return null;
    }
  }

  /// Parses `api.gestdown.info/subtitles/get/...` JSON (`provider: 'gestdown'`).
  static List<SubtitleTrack> parseGestdownListJson(String jsonBody) {
    try {
      final decoded = jsonDecode(jsonBody);
      if (decoded is! Map<String, dynamic>) return const [];
      final list = decoded['matchingSubtitles'] as List?;
      if (list == null || list.isEmpty) return const [];
      final seenUrls = <String>{};
      final byLang = <String, List<({String url, String? detail})>>{};
      for (final item in list.whereType<Map<String, dynamic>>()) {
        final dlUri = (item['downloadUri'] ?? '').toString().trim();
        if (dlUri.isEmpty) continue;
        final fullUrl = dlUri.startsWith('http') ? dlUri : 'https://api.gestdown.info$dlUri';
        if (!seenUrls.add(fullUrl)) continue;
        final lang = normalizeLanguageName((item['language'] ?? 'English').toString());
        final ver = (item['version'] ?? '').toString().trim();
        final hi = item['hearingImpaired'] == true;
        final tag = _compactReleaseTag(ver.isNotEmpty ? ver : (hi ? 'SDH' : ''));
        final bucket = byLang.putIfAbsent(lang, () => []);
        if (bucket.length < 4) {
          bucket.add((url: fullUrl, detail: tag));
        }
      }
      return _sortAndLimitByLanguage(byLang, provider: 'gestdown');
    } catch (_) {
      return const [];
    }
  }

  /// Closed Caption Browser (`cc.edatribe.com`) — curated English CC for Anime Dubs & Anime Movies.
  Future<List<SubtitleTrack>> _fetchCcEdatribe({
    required String title,
    required int episode,
    bool isMovie = false,
  }) async {
    try {
      final cleanTitle = _stripTitleNoise(title);
      if (cleanTitle.isEmpty) return const [];

      final dirsToCheck = isMovie
          ? const ['Movie']
          : const ['TV series', 'TV series(Incomplete)', 'Movie'];

      Future<List<String>> listDir(String dirName) async {
        final cached = _ccDirCache[dirName];
        if (cached != null) return cached;
        final res = await _client
            .get(
              Uri.parse('https://cc.edatribe.com/files/${Uri.encodeComponent(dirName)}/'),
              headers: const {'User-Agent': _ua, 'Referer': 'https://cc.edatribe.com/'},
            )
            .timeout(const Duration(seconds: 7));
        if (res.statusCode != 200) return const [];
        final decoded = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
        if (decoded is! List) return const [];
        final names = decoded
            .whereType<Map>()
            .where((e) => e['type'] == 'directory' || e['type'] == 'other')
            .map((e) => (e['name'] ?? '').toString().trim())
            .where((n) => n.isNotEmpty)
            .toList();
        _ccDirCache[dirName] = names;
        return names;
      }

      for (final dir in dirsToCheck) {
        final folders = await listDir(dir);
        final matchedFolder = pickCcFolder(folders, title: cleanTitle);
        if (matchedFolder == null) continue;
        final baseDirUrl =
            'https://cc.edatribe.com/files/${Uri.encodeComponent(dir)}/${Uri.encodeComponent(matchedFolder)}';
        final filesRes = await _client
            .get(
              Uri.parse('$baseDirUrl/'),
              headers: const {'User-Agent': _ua, 'Referer': 'https://cc.edatribe.com/'},
            )
            .timeout(const Duration(seconds: 7));
        if (filesRes.statusCode != 200) continue;
        final filesDecoded = jsonDecode(utf8.decode(filesRes.bodyBytes, allowMalformed: true));
        if (filesDecoded is! List) continue;
        final tracks = parseCcFilesJson(
          filesDecoded,
          baseDirUrl: baseDirUrl,
          episode: dir == 'Movie' ? null : episode,
        );
        if (tracks.isNotEmpty) return tracks;
      }
      return const [];
    } catch (_) {
      return const [];
    }
  }

  static String? pickCcFolder(
    List<dynamic> folderNames, {
    required String title,
  }) {
    final qCompact = title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    if (qCompact.isEmpty) return null;
    String? best;
    int bestScore = -1;
    for (final raw in folderNames) {
      final folder = raw is Map ? (raw['name'] ?? '').toString() : raw.toString();
      if (folder.isEmpty) continue;
      final stripped = folder.replaceFirst(RegExp(r'^\[[^\]]+\]\s*'), '').trim();
      final fCompact = stripped.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
      if (fCompact.isEmpty) continue;
      int score = -1;
      if (fCompact == qCompact) {
        score = 100;
      } else if (qCompact.length >= 4 &&
          (fCompact.startsWith(qCompact) || qCompact.startsWith(fCompact))) {
        score = 65 - (fCompact.length - qCompact.length).abs().clamp(0, 25);
      } else if (qCompact.length >= 5 && fCompact.contains(qCompact)) {
        score = 40;
      }
      if (score > bestScore) {
        bestScore = score;
        best = folder;
      }
    }
    return bestScore >= 40 ? best : null;
  }

  /// Parses `cc.edatribe.com/files/<dir>/<show>/` JSON directory entries (`provider: 'cc_edatribe'`).
  static List<SubtitleTrack> parseCcFilesJson(
    List<dynamic> filesJson, {
    required String baseDirUrl,
    int? episode,
  }) {
    final subFiles = filesJson
        .whereType<Map>()
        .map((e) => (e['name'] ?? '').toString().trim())
        .where((name) {
          final lower = name.toLowerCase();
          return lower.endsWith('.srt') ||
              lower.endsWith('.vtt') ||
              lower.endsWith('.ass') ||
              lower.endsWith('.ssa');
        })
        .toList();
    if (subFiles.isEmpty) return const [];

    List<String> selected = subFiles;
    if (episode != null && subFiles.length > 1) {
      final epPad2 = episode.toString().padLeft(2, '0');
      final epPad3 = episode.toString().padLeft(3, '0');
      final epRx = RegExp(
        '(?:^|[\\s_\\-.\\[eE])(?:0*$episode|$epPad2|$epPad3)(?:[\\s_\\-.\\]vV]|\\.srt|\\.vtt|\\.ass)',
      );
      final epMatches = subFiles.where((f) => epRx.hasMatch(f)).toList();
      if (epMatches.isNotEmpty) {
        selected = epMatches;
      } else {
        return const [];
      }
    }

    final normalizedBase = baseDirUrl.replaceFirst(RegExp(r'/$'), '');
    final out = <SubtitleTrack>[];
    for (int i = 0; i < selected.take(4).length; i++) {
      final fname = selected[i];
      final url = '$normalizedBase/${Uri.encodeComponent(fname)}';
      out.add(SubtitleTrack(
        file: url,
        label: 'English · Anime CC ($fname)',
        kind: 'captions',
        isDefault: i == 0,
        provider: 'cc_edatribe',
      ));
    }
    return out;
  }

  Future<List<SubtitleTrack>> _fetchSubDlIfConfigured({
    required String title,
    String? imdbId,
    int? season,
    int? episode,
    bool isMovie = false,
  }) async {
    if (_subdlApiKey.isEmpty) return const [];
    try {
      final params = <String, String>{
        'api_key': _subdlApiKey,
        'type': isMovie ? 'movie' : 'tv',
        'languages': 'en',
        if (imdbId != null && imdbId.startsWith('tt')) 'imdb_id': imdbId else 'film_name': _stripTitleNoise(title),
        if (!isMovie && season != null) 'season_number': '$season',
        if (!isMovie && episode != null) 'episode_number': '$episode',
      };
      final uri = Uri.https('api.subdl.com', '/api/v1/subtitles', params);
      final res = await _client
          .get(uri, headers: const {'User-Agent': _ua})
          .timeout(const Duration(seconds: 7));
      if (res.statusCode != 200) return const [];
      final decoded = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
      final subs = (decoded is Map ? decoded['subtitles'] : null) as List?;
      if (subs == null) return const [];
      final byLang = <String, List<({String url, String? detail})>>{};
      for (final s in subs.whereType<Map<String, dynamic>>()) {
        final rawUrl = (s['url'] ?? '').toString().trim();
        if (rawUrl.isEmpty) continue;
        final fullUrl = rawUrl.startsWith('http') ? rawUrl : 'https://dl.subdl.com$rawUrl';
        final lang = normalizeLanguageName((s['lang'] ?? s['language'] ?? 'en').toString());
        final tag = _compactReleaseTag((s['release_name'] ?? s['name'] ?? '').toString());
        final bucket = byLang.putIfAbsent(lang, () => []);
        if (bucket.length < 3) {
          bucket.add((url: fullUrl, detail: tag));
        }
      }
      return _sortAndLimitByLanguage(byLang, provider: 'subdl');
    } catch (_) {
      return const [];
    }
  }

  /// Resolves title on `api.subsource.net/v1` and returns multi-language tracks
  /// whose `file` URLs lazily resolve `download_token` on demand.
  Future<List<SubtitleTrack>> _fetchSubSource({
    required String title,
    int? season,
    int? episode,
    bool isMovie = false,
    int? year,
  }) async {
    try {
      final cleanTitle = title
          .replaceAll(RegExp(r'\(\d{4}\)$'), '')
          .replaceAll(RegExp(r'\b(?:season|series|part)\s*\d+\b', caseSensitive: false), '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (cleanTitle.isEmpty) return const [];

      final searchRes = await _client
          .post(
            Uri.parse('https://api.subsource.net/v1/movie/search'),
            headers: const {
              'Content-Type': 'application/json',
              'User-Agent':
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36',
            },
            body: jsonEncode({
              'query': cleanTitle,
              'includeSeasons': !isMovie,
              'limit': 8,
            }),
          )
          .timeout(const Duration(seconds: 7));
      if (searchRes.statusCode != 200) return const [];

      final slug = pickSubSourceSlug(
        utf8.decode(searchRes.bodyBytes, allowMalformed: true),
        title: cleanTitle,
        isMovie: isMovie,
        season: season,
        year: year,
      );
      if (slug == null || slug.isEmpty) return const [];

      final listRes = await _client
          .get(
            Uri.parse('https://api.subsource.net/v1/subtitles/$slug'),
            headers: const {
              'User-Agent':
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36',
            },
          )
          .timeout(const Duration(seconds: 7));
      if (listRes.statusCode != 200) return const [];

      return parseSubSourceListJson(
        utf8.decode(listRes.bodyBytes, allowMalformed: true),
        episode: isMovie ? null : episode,
      );
    } catch (_) {
      return const [];
    }
  }

  static String? pickSubSourceSlug(
    String searchJson, {
    required String title,
    bool isMovie = false,
    int? season,
    int? year,
  }) {
    try {
      final decoded = jsonDecode(searchJson);
      final rawResults = (decoded is Map ? decoded['results'] : null) as List?;
      if (rawResults == null || rawResults.isEmpty) return null;

      final qCompact = title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
      Map<String, dynamic>? best;
      int bestScore = -1;
      for (final r in rawResults.whereType<Map<String, dynamic>>()) {
        final rTitle = (r['title'] ?? '').toString();
        final rCompact = rTitle.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
        final rType = (r['type'] ?? '').toString().toLowerCase();
        final rYear = (r['releaseYear'] as num?)?.toInt();
        int s = 0;
        if (rCompact == qCompact) {
          s += 100;
        } else if (rCompact.startsWith(qCompact) || qCompact.startsWith(rCompact)) {
          s += 60;
        } else if (rCompact.contains(qCompact)) {
          s += 30;
        }
        if (isMovie && rType == 'movie') s += 20;
        if (!isMovie && rType.contains('tv')) s += 20;
        if (year != null && rYear != null && (year - rYear).abs() <= 1) s += 25;
        if (s > bestScore) {
          bestScore = s;
          best = r;
        }
      }
      if (best == null || bestScore < 30) return null;

      if (!isMovie && season != null && best['seasons'] is List) {
        for (final s in (best['seasons'] as List).whereType<Map>()) {
          if ((s['season'] as num?)?.toInt() == season) {
            final sLink = (s['link'] ?? '').toString().trim();
            if (sLink.isNotEmpty) {
              return sLink.replaceFirst(RegExp(r'^/subtitles/'), '');
            }
          }
        }
      }

      final mainLink = (best['link'] ?? '').toString().trim();
      if (mainLink.isEmpty) return null;
      return mainLink.replaceFirst(RegExp(r'^/subtitles/|^/(?:movie|series)/'), '');
    } catch (_) {
      return null;
    }
  }

  /// Parses `api.subsource.net/v1/subtitles/{slug}` JSON (`provider: 'subsource'`).
  static List<SubtitleTrack> parseSubSourceListJson(
    String jsonBody, {
    int? episode,
  }) {
    try {
      final decoded = jsonDecode(jsonBody);
      if (decoded is! Map<String, dynamic>) return const [];
      final rawSubs = decoded['subtitles'] as List?;
      if (rawSubs == null) return const [];

      final seenUrls = <String>{};
      final byLang = <String, List<({String url, String? detail})>>{};
      final epPadded = episode?.toString().padLeft(2, '0');
      final epPattern = episode != null
          ? RegExp('(?:e0*$episode\\b|episode\\s*$episode\\b|e$epPadded\\b)', caseSensitive: false)
          : null;

      for (final item in rawSubs.whereType<Map<String, dynamic>>()) {
        final link = (item['link'] ?? '').toString().trim();
        if (link.isEmpty) continue;
        final relInfo = (item['release_info'] ?? item['commentary'] ?? '').toString();
        final itemEp = (item['episode'] as num?)?.toInt();
        if (epPattern != null) {
          final matchesEpNum = itemEp == null || itemEp == episode;
          final matchesEpText = itemEp == episode || epPattern.hasMatch(relInfo);
          if (!matchesEpNum || (itemEp == null && relInfo.isNotEmpty && RegExp(r's\d+e\d+', caseSensitive: false).hasMatch(relInfo) && !matchesEpText)) {
            continue;
          }
        }

        final detailUrl = 'https://api.subsource.net/v1/subtitle/$link';
        if (!seenUrls.add(detailUrl)) continue;
        final lang = normalizeLanguageName((item['language'] ?? 'english').toString());
        final tag = _compactReleaseTag(
          relInfo.isNotEmpty ? relInfo : (item['release_type'] ?? '').toString(),
        );
        final bucket = byLang.putIfAbsent(lang, () => []);
        if (bucket.length < 3) {
          bucket.add((url: detailUrl, detail: tag));
        }
      }

      return _sortAndLimitByLanguage(byLang, provider: 'subsource');
    } catch (_) {
      return const [];
    }
  }

  Future<List<SubtitleTrack>> _fetchOpenSubtitlesRest({
    required String imdbId,
    int? season,
    int? episode,
  }) async {
    try {
      final numId = imdbId.replaceFirst(RegExp(r'^tt0*'), '');
      if (numId.isEmpty) return const [];
      final path = (season != null && episode != null)
          ? 'imdbid-$numId/season-$season/episode-$episode'
          : 'imdbid-$numId';
      final res = await _client
          .get(
            Uri.parse('https://rest.opensubtitles.org/search/$path'),
            headers: const {'X-User-Agent': 'TemporaryUserAgent'},
          )
          .timeout(const Duration(seconds: 7));
      if (res.statusCode != 200) return const [];
      return parseOpenSubtitlesRestJson(
        utf8.decode(res.bodyBytes, allowMalformed: true),
      );
    } catch (_) {
      return const [];
    }
  }

  Future<List<SubtitleTrack>> _fetchYtsSubs(String imdbId) async {
    try {
      final res = await _client
          .get(
            Uri.parse('https://yts-subs.com/movie-imdb/$imdbId'),
            headers: const {
              'User-Agent':
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36',
            },
          )
          .timeout(const Duration(seconds: 7));
      if (res.statusCode != 200) return const [];
      return parseYtsSubsHtml(utf8.decode(res.bodyBytes, allowMalformed: true));
    } catch (_) {
      return const [];
    }
  }
}
