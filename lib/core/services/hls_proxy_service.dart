import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' hide BytesBuilder;
import 'dart:math';
import 'dart:typed_data' show BytesBuilder, Uint8List;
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
  @visibleForTesting
  Future<List<InternetAddress>> Function(String host)? debugDnsLookup;
  @visibleForTesting
  bool debugAllowLoopbackUpstream = false;

  final LinkedHashMap<String, Map<String, String>> _sessions =
      LinkedHashMap<String, Map<String, String>>();
  int _activeRequests = 0;

  static final Random _secureRandom = Random.secure();
  static const int _maxSessions = 24;
  static const int _maxConcurrentRequests = 32;
  static const int _maxPlaylistBytes = 5 * 1024 * 1024;
  static const int _maxRedirects = 5;
  static const Set<int> _redirectStatusCodes = {301, 302, 303, 307, 308};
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

  static String _generateSessionKey() {
    final bytes = Uint8List.fromList(
      List<int>.generate(16, (_) => _secureRandom.nextInt(256)),
    );
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  /// Returns `true` when [addr] targets a loopback, private, link-local,
  /// unspecified, carrier-grade NAT, multicast, reserved, or IPv4-mapped IPv6
  /// address matching any blocked IPv4 range.
  static bool isBlockedAddress(InternetAddress addr) {
    final b = addr.rawAddress;
    if (addr.type == InternetAddressType.IPv4) {
      return _isBlockedIpv4Bytes(b);
    }
    if (addr.type == InternetAddressType.IPv6 && b.length == 16) {
      // Unspecified (::)
      bool allZero = true;
      for (int i = 0; i < 16; i++) {
        if (b[i] != 0) {
          allZero = false;
          break;
        }
      }
      if (allZero) return true;

      // Loopback (::1)
      bool isLoopbackV6 = b[15] == 1;
      for (int i = 0; i < 15 && isLoopbackV6; i++) {
        if (b[i] != 0) isLoopbackV6 = false;
      }
      if (isLoopbackV6) return true;

      // Unique local (fc00::/7)
      if ((b[0] & 0xFE) == 0xFC) return true;

      // Link-local (fe80::/10)
      if (b[0] == 0xFE && (b[1] & 0xC0) == 0x80) return true;

      // Multicast (ff00::/8)
      if (b[0] == 0xFF) return true;

      // IPv4-mapped IPv6 (::ffff:x.x.x.x)
      bool isV4Mapped = b[10] == 0xFF && b[11] == 0xFF;
      for (int i = 0; i < 10 && isV4Mapped; i++) {
        if (b[i] != 0) isV4Mapped = false;
      }
      if (isV4Mapped) {
        return _isBlockedIpv4Bytes(Uint8List.sublistView(b, 12, 16));
      }
      return false;
    }
    return true;
  }

  static bool _isBlockedIpv4Bytes(List<int> b) {
    if (b.length != 4) return true;
    final b0 = b[0];
    final b1 = b[1];
    if (b0 == 0) return true; // 0.0.0.0/8 unspecified
    if (b0 == 10) return true; // 10.0.0.0/8 private
    if (b0 == 100 && b1 >= 64 && b1 <= 127) return true; // 100.64.0.0/10 CGNAT
    if (b0 == 127) return true; // 127.0.0.0/8 loopback
    if (b0 == 169 && b1 == 254) return true; // 169.254.0.0/16 link-local
    if (b0 == 172 && b1 >= 16 && b1 <= 31) return true; // 172.16.0.0/12 private
    if (b0 == 192 && b1 == 168) return true; // 192.168.0.0/16 private
    if (b0 >= 224) return true; // multicast & reserved
    return false;
  }

  static bool _isExactLoopbackAddress(InternetAddress addr) {
    final b = addr.rawAddress;
    if (addr.type == InternetAddressType.IPv4) {
      return b.length == 4 && b[0] == 127;
    }
    if (addr.type == InternetAddressType.IPv6 && b.length == 16) {
      if (b[15] != 1) return false;
      for (int i = 0; i < 15; i++) {
        if (b[i] != 0) return false;
      }
      return true;
    }
    return false;
  }

  static bool _isHttpOrHttps(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    return (scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty;
  }

  Future<bool> _isAllowedUpstreamUri(Uri uri) async {
    var host = uri.host.trim();
    if (host.startsWith('[') && host.endsWith(']')) {
      host = host.substring(1, host.length - 1);
    }
    if (host.isEmpty) return false;

    final literal = InternetAddress.tryParse(host);
    final List<InternetAddress> addresses;
    if (literal != null) {
      addresses = [literal];
    } else {
      final lookup = debugDnsLookup ?? InternetAddress.lookup;
      addresses = await lookup(host).timeout(const Duration(seconds: 5));
      if (addresses.isEmpty) return false;
    }

    for (final addr in addresses) {
      if (isBlockedAddress(addr)) {
        if (debugAllowLoopbackUpstream && _isExactLoopbackAddress(addr)) {
          continue;
        }
        return false;
      }
    }
    return true;
  }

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
    String key = _generateSessionKey();
    while (_sessions.containsKey(key)) {
      key = _generateSessionKey();
    }
    _sessions[key] = cleanHeaders;
    while (_sessions.length > _maxSessions) {
      _sessions.remove(_sessions.keys.first);
    }
    return key;
  }

  @visibleForTesting
  String registerSessionForTest(Map<String, String> headers) =>
      _registerSession(headers);

  @visibleForTesting
  void clearSessionsForTest() => _sessions.clear();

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
  /// Non-`http`/`https` references are dropped so unsafe schemes are never proxied.
  static String rewriteM3u8Playlist(
    String content,
    Uri upstreamUri,
    int port,
    String sessionKey,
  ) {
    final lines = const LineSplitter().convert(content);
    final out = StringBuffer();
    final tagUriRegex = RegExp(r'URI="([^"]+)"');

    String? mapTargetUrl(String rawRef, {required bool forcePlaylist}) {
      final Uri resolvedUri;
      try {
        resolvedUri = upstreamUri.resolve(rawRef.trim());
      } catch (_) {
        return null;
      }
      if (!_isHttpOrHttps(resolvedUri)) return null;
      final resolved = resolvedUri.toString();
      final lowerPath = resolvedUri.path.toLowerCase();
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
          bool invalidUriFound = false;
          final replaced = trimmed.replaceAllMapped(tagUriRegex, (m) {
            final uriVal = m.group(1) ?? '';
            if (uriVal.isEmpty) return m.group(0)!;
            final mapped = mapTargetUrl(uriVal, forcePlaylist: isPlaylistTag);
            if (mapped == null) {
              invalidUriFound = true;
              return '';
            }
            return 'URI="$mapped"';
          });
          if (!invalidUriFound) {
            out.writeln(replaced);
          }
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
      final mapped = mapTargetUrl(trimmed, forcePlaylist: isVariantUri);
      if (mapped != null) {
        out.writeln(mapped);
      }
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

  Future<Uint8List?> _readCappedStream(
    Stream<List<int>> stream, {
    int? declaredLength,
  }) async {
    if (declaredLength != null && declaredLength > _maxPlaylistBytes) {
      return null;
    }
    final out = BytesBuilder(copy: false);
    await for (final chunk in stream.timeout(const Duration(seconds: 15))) {
      if (out.length + chunk.length > _maxPlaylistBytes) {
        return null;
      }
      out.add(chunk);
    }
    return out.takeBytes();
  }

  Future<Uint8List?> _readCappedIterator(
    StreamIterator<List<int>> iter,
    Uint8List headBytes,
  ) async {
    if (headBytes.length > _maxPlaylistBytes) {
      return null;
    }
    final out = BytesBuilder(copy: false)..add(headBytes);
    while (await iter.moveNext().timeout(const Duration(seconds: 15))) {
      final chunk = iter.current;
      if (out.length + chunk.length > _maxPlaylistBytes) {
        return null;
      }
      out.add(chunk);
    }
    return out.takeBytes();
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final res = req.response;
    if (_activeRequests >= _maxConcurrentRequests) {
      try {
        res.statusCode = HttpStatus.serviceUnavailable;
        await res.close();
      } catch (_) {}
      return;
    }
    _activeRequests++;
    try {
      final activePort = _server?.port;
      if (activePort == null) {
        res.statusCode = HttpStatus.serviceUnavailable;
        await res.close();
        return;
      }

      // 1. Browser & DNS-rebinding protection
      final hostValues = req.headers[HttpHeaders.hostHeader];
      final expectedHost = '127.0.0.1:$activePort';
      if (hostValues == null ||
          hostValues.length != 1 ||
          hostValues.first.trim().toLowerCase() != expectedHost) {
        res.statusCode = HttpStatus.forbidden;
        await res.close();
        return;
      }
      final origin = req.headers.value('origin');
      if (origin != null && origin.trim().isNotEmpty) {
        res.statusCode = HttpStatus.forbidden;
        await res.close();
        return;
      }

      // 2. Session token verification (never fall back to empty headers)
      final path = req.uri.path;
      final encodedUrl = req.uri.queryParameters['u'] ?? '';
      final key = req.uri.queryParameters['k'] ?? '';
      if (key.isEmpty || !_sessions.containsKey(key)) {
        res.statusCode = HttpStatus.forbidden;
        await res.close();
        return;
      }
      if (encodedUrl.isEmpty) {
        res.statusCode = HttpStatus.badRequest;
        await res.close();
        return;
      }

      // 3. Decode & validate upstream URI scheme
      final String upstreamUrl;
      try {
        upstreamUrl = utf8.decode(base64Url.decode(encodedUrl));
      } catch (_) {
        res.statusCode = HttpStatus.badRequest;
        await res.close();
        return;
      }
      final initialUri = Uri.tryParse(upstreamUrl);
      if (initialUri == null || !_isHttpOrHttps(initialUri)) {
        res.statusCode = HttpStatus.badRequest;
        await res.close();
        return;
      }
      var currentUri = initialUri;

      final baseHeaders = _sessions[key]!;
      final currentHeaders = <String, String>{
        'User-Agent': baseHeaders['User-Agent'] ??
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
        ...baseHeaders,
      };

      // 4. Validate upstream IP and follow up to 5 redirects manually
      http.StreamedResponse? streamedRes;
      for (int hop = 0; hop <= _maxRedirects; hop++) {
        if (!await _isAllowedUpstreamUri(currentUri)) {
          res.statusCode = HttpStatus.forbidden;
          await res.close();
          return;
        }

        final upstreamReq = http.Request('GET', currentUri)
          ..followRedirects = false
          ..headers.addAll(currentHeaders);
        final candidateRes = await _client
            .send(upstreamReq)
            .timeout(const Duration(seconds: 15));

        if (_redirectStatusCodes.contains(candidateRes.statusCode)) {
          await candidateRes.stream.drain<void>();
          if (hop == _maxRedirects) {
            res.statusCode = HttpStatus.badGateway;
            await res.close();
            return;
          }
          final location = candidateRes.headers['location']?.trim() ?? '';
          if (location.isEmpty) {
            res.statusCode = HttpStatus.badGateway;
            await res.close();
            return;
          }
          final Uri nextUri;
          try {
            nextUri = currentUri.resolve(location);
          } catch (_) {
            res.statusCode = HttpStatus.badRequest;
            await res.close();
            return;
          }
          if (!_isHttpOrHttps(nextUri)) {
            res.statusCode = HttpStatus.badRequest;
            await res.close();
            return;
          }
          if (nextUri.host.toLowerCase() != currentUri.host.toLowerCase()) {
            currentHeaders.removeWhere((k, _) {
              final lk = k.toLowerCase();
              return lk == 'cookie' || lk == 'authorization';
            });
          }
          currentUri = nextUri;
          continue;
        }

        streamedRes = candidateRes;
        break;
      }

      if (streamedRes == null) {
        res.statusCode = HttpStatus.badGateway;
        await res.close();
        return;
      }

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
        final bodyBytes = await _readCappedStream(
          streamedRes.stream,
          declaredLength: streamedRes.contentLength,
        );
        if (bodyBytes == null) {
          res.statusCode = HttpStatus.badGateway;
          await res.close();
          return;
        }
        final rawText = utf8.decode(bodyBytes, allowMalformed: true);
        final rewritten = rewriteM3u8Playlist(rawText, currentUri, activePort, key);
        final outBytes = utf8.encode(rewritten);
        res.statusCode = HttpStatus.ok;
        res.headers.set('Content-Type', 'application/vnd.apple.mpegurl; charset=utf-8');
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
        res.headers.contentLength = 0;
        await res.close();
        return;
      }

      final headBytes = buffer.takeBytes();
      if (headBytes.length >= 7 &&
          utf8.decode(headBytes.sublist(0, 7), allowMalformed: true) == '#EXTM3U') {
        final fullBytes = await _readCappedIterator(iter, headBytes);
        if (fullBytes == null) {
          res.statusCode = HttpStatus.badGateway;
          await res.close();
          return;
        }
        final rawText = utf8.decode(fullBytes, allowMalformed: true);
        final rewritten = rewriteM3u8Playlist(rawText, currentUri, activePort, key);
        final outBytes = utf8.encode(rewritten);
        res.statusCode = HttpStatus.ok;
        res.headers.set('Content-Type', 'application/vnd.apple.mpegurl; charset=utf-8');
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
    } finally {
      _activeRequests--;
    }
  }
}
