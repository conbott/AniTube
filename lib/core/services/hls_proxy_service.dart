import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../models/stream_source.dart';

/// Loopback HTTP relay proxy that makes non-standard CDN HLS playlists playable
/// on Windows (`fvp`/`libmdk`) and Android (`ExoPlayer`) by:
/// 1. Forwarding required upstream `Referer` / `Origin` / `Cookie` headers on
///    every nested sub-playlist and media segment fetch (e.g. `vidsrc.buzz`).
/// 2. Rewriting disguised image/query segment URLs (`.png`, `.jpg`, `.jpeg`,
///    `.webp`, `.gif`, `.bmp`, `.html`, `/_stream?...`) to `.ts` and serving them
///    with `Content-Type: video/mp2t` after stripping any fake image header prefix
///    before the MPEG-TS `0x47` sync byte.
class HlsProxyService {
  HlsProxyService._();
  static final HlsProxyService instance = HlsProxyService._();

  HttpServer? _server;
  StreamSubscription<HttpRequest>? _subscription;
  Future<int>? _starting;
  final http.Client _client = http.Client();
  @visibleForTesting
  int? debugFixedPort;
  final LinkedHashMap<String, Map<String, String>> _sessions =
      LinkedHashMap<String, Map<String, String>>();
  int _sessionCounter = 0;

  static const int _maxSessions = 24;
  static const List<String> _disguisedExts = [
    '.png',
    '.jpg',
    '.jpeg',
    '.webp',
    '.gif',
    '.bmp',
    '.ico',
    '.html',
  ];

  int? get port => _server?.port;

  Future<int> ensureStarted() async {
    if (debugFixedPort != null) return debugFixedPort!;
    if (_server != null) return _server!.port;
    if (_starting != null) return _starting!;
    _starting = _startServer();
    try {
      return await _starting!;
    } finally {
      _starting = null;
    }
  }

  Future<int> _startServer() async {
    final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    srv.idleTimeout = null;
    _server = srv;
    _subscription = srv.listen(_handleRequest, onError: (_) {});
    return srv.port;
  }

  Future<void> stop() async {
    final sub = _subscription;
    _subscription = null;
    await sub?.cancel();
    final srv = _server;
    _server = null;
    if (srv != null) {
      await srv.close(force: true);
    }
  }

  String _registerSession(Map<String, String> headers) {
    final cleanHeaders = Map<String, String>.from(headers)
      ..removeWhere((k, _) => k.toLowerCase() == 'host' || k.toLowerCase() == 'accept-encoding');
    final key = 's${++_sessionCounter}';
    _sessions[key] = cleanHeaders;
    while (_sessions.length > _maxSessions) {
      _sessions.remove(_sessions.keys.first);
    }
    return key;
  }

  /// Wraps a [StreamSource] (including `masterUrl` and matching `qualities`)
  /// through the local `.ts`-unmasking HLS proxy when the stream uses disguised
  /// image segment extensions (e.g. `.png` / `.jpg` on OneTouchTV / VidSrc),
  /// query playlist paths (`/_stream`), or custom auth headers (`Cookie`).
  Future<StreamSource> wrapStreamIfNeeded(StreamSource stream) async {
    if (!shouldProxyStream(stream)) return stream;
    try {
      final p = await ensureStarted();
      final key = _registerSession(stream.headers);
      final wrappedQualities = <String, String>{};
      for (final e in stream.qualities.entries) {
        wrappedQualities[e.key] = _needsUrlRewrite(e.value)
            ? buildPlaylistProxyUrl(p, e.value, key)
            : e.value;
      }
      final wrappedMaster = _needsUrlRewrite(stream.masterUrl)
          ? buildPlaylistProxyUrl(p, stream.masterUrl, key)
          : stream.masterUrl;

      return stream.copyWith(
        masterUrl: wrappedMaster,
        qualities: wrappedQualities,
      );
    } catch (e) {
      debugPrint('HlsProxyService start failed: $e');
      return stream;
    }
  }

  /// Public check used both at runtime and in unit tests to identify HLS streams
  /// requiring local relay/extension unmasking.
  static bool shouldProxyStream(StreamSource stream) {
    final url = stream.masterUrl.trim();
    if (!url.startsWith('http://') && !url.startsWith('https://')) return false;
    if (url.startsWith('http://127.0.0.1:')) return false;

    final lowerUrl = url.toLowerCase();
    final lowerServer = stream.serverName.toLowerCase();
    if (lowerUrl.contains('/_stream')) return true;
    if (lowerServer.contains('onetouchtv') ||
        lowerServer.contains('vidsrc') ||
        lowerServer.contains('beta cno') ||
        lowerServer.contains('arc018') ||
        lowerServer.contains('vidmoly') ||
        lowerUrl.contains('vmpx.online') ||
        lowerUrl.contains('premilkyway')) {
      return lowerUrl.contains('.m3u8') || lowerUrl.contains('/_stream');
    }
    final hasCookie = stream.headers.keys.any((k) => k.toLowerCase() == 'cookie');
    if (hasCookie && lowerUrl.contains('.m3u8')) return true;
    return false;
  }

  static bool _needsUrlRewrite(String url) {
    final lower = url.trim().toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) return false;
    if (lower.startsWith('http://127.0.0.1:')) return false;
    if (lower.endsWith('.mp4') || lower.contains('.mp4?')) return false;
    return true;
  }

  static String buildPlaylistProxyUrl(int port, String upstreamUrl, String key) {
    final encoded = base64Url.encode(utf8.encode(upstreamUrl));
    return 'http://127.0.0.1:$port/playlist.m3u8?u=$encoded&k=$key';
  }

  static String buildSegmentProxyUrl(int port, String upstreamUrl, String key) {
    final encoded = base64Url.encode(utf8.encode(upstreamUrl));
    return 'http://127.0.0.1:$port/seg.ts?u=$encoded&k=$key';
  }

  /// Rewrites every URI reference in an M3U8 playlist (`EXT-X-KEY`, `EXT-X-MAP`,
  /// `EXT-X-MEDIA`, sub-playlists, and media segments) through the local proxy so
  /// `.png`/`.jpg` disguised MPEG-TS segments become `.ts` URLs with valid MIME.
  static String rewriteM3u8Playlist(
    String content,
    Uri upstreamUri,
    int port,
    String sessionKey,
  ) {
    final lines = const LineSplitter().convert(content);
    final out = StringBuffer();
    final tagUriRegex = RegExp(r'URI="([^"]+)"');

    String mapTargetUrl(String rawRef, {required bool forcePlaylist}) {
      final resolved = upstreamUri.resolve(rawRef.trim()).toString();
      final lowerPath = Uri.tryParse(resolved)?.path.toLowerCase() ?? '';
      final isPlaylist = forcePlaylist ||
          lowerPath.endsWith('.m3u8') ||
          lowerPath.endsWith('/_stream') ||
          (resolved.contains('/_stream') &&
              !_disguisedExts.any((ext) => lowerPath.endsWith(ext)));
      return isPlaylist
          ? buildPlaylistProxyUrl(port, resolved, sessionKey)
          : buildSegmentProxyUrl(port, resolved, sessionKey);
    }

    for (int i = 0; i < lines.length; i++) {
      final raw = lines[i];
      final trimmed = raw.trim();
      if (trimmed.isEmpty) {
        out.writeln();
        continue;
      }
      if (trimmed.startsWith('#')) {
        // Strip trick-play I-frame playlists so FFmpeg/fvp connects immediately to main playback variants
        if (trimmed.startsWith('#EXT-X-I-FRAME-STREAM-INF:')) {
          continue;
        }
        final isMediaOrKey = trimmed.startsWith('#EXT-X-KEY:') ||
            trimmed.startsWith('#EXT-X-MAP:') ||
            trimmed.startsWith('#EXT-X-MEDIA:');
        if (isMediaOrKey && trimmed.contains('URI="')) {
          final isPlaylistTag = trimmed.startsWith('#EXT-X-MEDIA:');
          final replaced = trimmed.replaceAllMapped(tagUriRegex, (m) {
            final uriVal = m.group(1) ?? '';
            if (uriVal.isEmpty) return m.group(0)!;
            return 'URI="${mapTargetUrl(uriVal, forcePlaylist: isPlaylistTag)}"';
          });
          out.writeln(replaced);
        } else {
          out.writeln(raw);
        }
        continue;
      }

      // Check preceding non-empty tag line to tell master variants vs segments apart.
      bool isVariantUri = false;
      for (int p = i - 1; p >= 0; p--) {
        final prev = lines[p].trim();
        if (prev.isEmpty) continue;
        if (prev.startsWith('#EXT-X-STREAM-INF:')) {
          isVariantUri = true;
        }
        break;
      }
      out.writeln(mapTargetUrl(trimmed, forcePlaylist: isVariantUri));
    }
    return out.toString();
  }

  /// Strips fake image header bytes if a disguised `.png`/`.jpg` segment does not
  /// start directly at MPEG-TS sync byte `0x47`, by locating two consecutive
  /// 188-byte aligned `0x47` sync bytes in the leading header window.
  static Uint8List unmaskMpegTsBytes(Uint8List bytes) {
    if (bytes.isEmpty || bytes[0] == 0x47) return bytes;
    final limit = bytes.length > 512 ? 512 : bytes.length;
    for (int i = 0; i < limit; i++) {
      if (bytes[i] == 0x47 &&
          i + 188 < bytes.length &&
          bytes[i + 188] == 0x47) {
        return Uint8List.sublistView(bytes, i);
      }
    }
    return bytes;
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final res = req.response;
    try {
      final path = req.uri.path;
      final encodedUrl = req.uri.queryParameters['u'] ?? '';
      final key = req.uri.queryParameters['k'] ?? '';
      if (encodedUrl.isEmpty) {
        res.statusCode = HttpStatus.badRequest;
        await res.close();
        return;
      }

      final upstreamUrl = utf8.decode(base64Url.decode(encodedUrl));
      final upstreamUri = Uri.parse(upstreamUrl);
      final baseHeaders = _sessions[key] ?? const <String, String>{};
      final upstreamHeaders = <String, String>{
        'User-Agent': baseHeaders['User-Agent'] ??
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
        ...?baseHeaders.isNotEmpty ? baseHeaders : null,
      };

      final upstreamReq = http.Request('GET', upstreamUri)
        ..headers.addAll(upstreamHeaders);
      final streamedRes = await _client
          .send(upstreamReq)
          .timeout(const Duration(seconds: 15));

      if (streamedRes.statusCode >= 400) {
        await streamedRes.stream.drain<void>();
        res.statusCode = streamedRes.statusCode;
        await res.close();
        return;
      }

      final isPlaylistPath = path == '/playlist.m3u8';
      final contentType = (streamedRes.headers['content-type'] ?? '').toLowerCase();
      final isPlaylistCt = contentType.contains('mpegurl') || contentType.contains('x-mpegurl');

      if (isPlaylistPath || isPlaylistCt) {
        final bodyBytes = await streamedRes.stream.toBytes().timeout(const Duration(seconds: 15));
        final rawText = utf8.decode(bodyBytes, allowMalformed: true);
        final rewritten = rewriteM3u8Playlist(rawText, upstreamUri, _server!.port, key);
        final outBytes = utf8.encode(rewritten);
        res.statusCode = HttpStatus.ok;
        res.headers.set('Content-Type', 'application/vnd.apple.mpegurl; charset=utf-8');
        res.headers.set('Access-Control-Allow-Origin', '*');
        res.headers.contentLength = outBytes.length;
        res.add(outBytes);
        await res.close();
        return;
      }

      // Stream media segments incrementally after checking/unmasking only the first chunk prefix
      final iter = StreamIterator(streamedRes.stream);
      final buffer = BytesBuilder(copy: false);
      bool hasFirst = false;
      while (await iter.moveNext().timeout(const Duration(seconds: 15))) {
        final chunk = iter.current;
        if (chunk.isEmpty) continue;
        buffer.add(chunk);
        hasFirst = true;
        if (buffer.length >= 512) break;
      }

      if (!hasFirst) {
        res.statusCode = HttpStatus.ok;
        res.headers.set('Content-Type', 'video/mp2t');
        res.headers.set('Access-Control-Allow-Origin', '*');
        res.headers.contentLength = 0;
        await res.close();
        return;
      }

      final headBytes = buffer.takeBytes();
      if (headBytes.length >= 7 &&
          utf8.decode(headBytes.sublist(0, 7), allowMalformed: true) == '#EXTM3U') {
        final rest = BytesBuilder(copy: false)..add(headBytes);
        while (await iter.moveNext().timeout(const Duration(seconds: 15))) {
          rest.add(iter.current);
        }
        final rawText = utf8.decode(rest.takeBytes(), allowMalformed: true);
        final rewritten = rewriteM3u8Playlist(rawText, upstreamUri, _server!.port, key);
        final outBytes = utf8.encode(rewritten);
        res.statusCode = HttpStatus.ok;
        res.headers.set('Content-Type', 'application/vnd.apple.mpegurl; charset=utf-8');
        res.headers.set('Access-Control-Allow-Origin', '*');
        res.headers.contentLength = outBytes.length;
        res.add(outBytes);
        await res.close();
        return;
      }

      final cleanedHead = unmaskMpegTsBytes(headBytes);
      final strippedBytes = headBytes.length - cleanedHead.length;
      final upstreamLen = streamedRes.contentLength;
      res.statusCode = HttpStatus.ok;
      res.headers.set('Content-Type', 'video/mp2t');
      res.headers.set('Access-Control-Allow-Origin', '*');
      if (upstreamLen != null && upstreamLen > strippedBytes) {
        res.headers.contentLength = upstreamLen - strippedBytes;
      }
      res.add(cleanedHead);
      while (await iter.moveNext().timeout(const Duration(seconds: 20))) {
        res.add(iter.current);
      }
      await res.close();
    } catch (_) {
      try {
        res.statusCode = HttpStatus.badGateway;
        await res.close();
      } catch (_) {}
    }
  }
}
