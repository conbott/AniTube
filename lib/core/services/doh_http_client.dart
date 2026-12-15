import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// Shared DNS-over-HTTPS (1.1.1.1) HTTP client wrapper for Windows & Android.
///
/// When [useDnsOverHttps] (or the per-instance [isDohEnabled] override) is true,
/// hostnames are resolved via `https://1.1.1.1/dns-query` (with fallback to
/// `https://cloudflare-dns.com/dns-query`) and upgraded via [SecureSocket.secure]
/// while preserving TLS SNI and certificate verification for the target hostname.
///
/// Provides bidirectional per-request automatic fallback:
/// - When DoH is ON and DoH lookup, socket, TLS/handshake, timeout, or TLS-mismatch
///   400 occurs, invalidates the host cache and retries once via system DNS.
/// - When DoH is OFF and direct connection fails with a socket, connection-reset,
///   TLS handshake, timeout, or DNS lookup error, retries once via DoH.
class DohHttpClient extends http.BaseClient {
  /// Global flag synchronized with `SettingsProvider.useDnsOverHttps`.
  static bool useDnsOverHttps = false;
  static int _clientGeneration = 0;

  static final Map<String, ({String ip, DateTime expiresAt})> _dnsCache = {};
  static final Map<String, Future<String?>> _inFlightLookups = {};

  final bool Function()? _isDohEnabled;
  final http.Client _fallbackClient;
  final http.Client? _dohClientOverride;
  final http.Client? _directClientOverride;

  int _instanceGeneration = _clientGeneration;
  HttpClient? _dohHttpClient;
  IOClient? _dohIoClient;
  HttpClient? _directHttpClient;
  IOClient? _directIoClient;

  DohHttpClient({
    bool Function()? isDohEnabled,
    http.Client? dohLookupClient,
    http.Client? dohClientOverride,
    http.Client? directClientOverride,
  })  : _isDohEnabled = isDohEnabled,
        _fallbackClient = dohLookupClient ?? http.Client(),
        _dohClientOverride = dohClientOverride,
        _directClientOverride = directClientOverride;

  bool get dohEnabled => _isDohEnabled?.call() ?? useDnsOverHttps;

  static bool _isIpLiteral(String host) {
    return InternetAddress.tryParse(host) != null;
  }

  static void clearCache() {
    _dnsCache.clear();
    _inFlightLookups.clear();
  }

  /// Clears cached DNS entries and bumps the client generation so all active
  /// [DohHttpClient] instances gracefully close stale clients on next use.
  static void resetAll({bool clearDns = true}) {
    if (clearDns) {
      clearCache();
    }
    _clientGeneration++;
  }

  /// Updates [useDnsOverHttps] and resets cached DNS/sockets when toggled.
  static void setEnabled(bool enabled) {
    final changed = useDnsOverHttps != enabled;
    useDnsOverHttps = enabled;
    if (changed) {
      resetAll(clearDns: true);
    }
  }

  void _syncGeneration() {
    if (_instanceGeneration == _clientGeneration) return;
    _closeOwnedClients();
    _instanceGeneration = _clientGeneration;
  }

  void _closeOwnedClients() {
    _dohIoClient = null;
    _dohHttpClient?.close(force: false);
    _dohHttpClient = null;
    _directIoClient = null;
    _directHttpClient?.close(force: false);
    _directHttpClient = null;
  }

  http.Client get _dohClient {
    if (_dohClientOverride != null) return _dohClientOverride;
    if (_dohIoClient != null) return _dohIoClient!;
    final hc = HttpClient()
      ..userAgent = null
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      hc.connectionFactory = _dohConnectionFactory;
    } catch (_) {}
    _dohHttpClient = hc;
    _dohIoClient = IOClient(hc);
    return _dohIoClient!;
  }

  http.Client get _directClient {
    if (_directClientOverride != null) return _directClientOverride;
    if (_directIoClient != null) return _directIoClient!;
    final hc = HttpClient()
      ..userAgent = null
      ..connectionTimeout = const Duration(seconds: 10);
    _directHttpClient = hc;
    _directIoClient = IOClient(hc);
    return _directIoClient!;
  }

  @visibleForTesting
  Future<ConnectionTask<Socket>> dohConnectionFactoryForTest(
    Uri uri, {
    String? proxyHost,
    int? proxyPort,
  }) =>
      _dohConnectionFactory(uri, proxyHost, proxyPort);

  Future<ConnectionTask<Socket>> _dohConnectionFactory(
    Uri uri,
    String? proxyHost,
    int? proxyPort,
  ) async {
    final port = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
    if (proxyHost != null && proxyHost.isNotEmpty) {
      return Socket.startConnect(proxyHost, proxyPort ?? port);
    }

    dynamic target = uri.host;
    if (uri.host.isNotEmpty &&
        uri.host != '1.1.1.1' &&
        uri.host != 'cloudflare-dns.com' &&
        !_isIpLiteral(uri.host)) {
      final resolvedIp = await resolveHost(uri.host);
      if (resolvedIp == null || resolvedIp.isEmpty) {
        throw SocketException('DoH resolution returned no address for ${uri.host}');
      }
      final addr = InternetAddress.tryParse(resolvedIp);
      if (addr == null) {
        _dnsCache.remove(uri.host.toLowerCase());
        throw SocketException('DoH returned invalid IP "$resolvedIp" for ${uri.host}');
      }
      target = addr;
    }

    final ConnectionTask<Socket> rawTask;
    try {
      rawTask = await Socket.startConnect(target, port);
    } catch (e) {
      if (target is InternetAddress) {
        debugPrint('[DoH] Socket connect via ${target.address} failed for ${uri.host}: $e');
        _dnsCache.remove(uri.host.toLowerCase());
      }
      rethrow;
    }

    if (uri.scheme.toLowerCase() != 'https') {
      return rawTask;
    }

    final Future<Socket> secureFuture = rawTask.socket.then((rawSocket) async {
      try {
        return await SecureSocket.secure(
          rawSocket,
          host: uri.host,
        );
      } catch (e) {
        rawSocket.destroy();
        rethrow;
      }
    });
    return ConnectionTask.fromSocket(secureFuture, rawTask.cancel);
  }

  /// Resolves an IPv4 A record for [host] using Cloudflare 1.1.1.1 DoH.
  Future<String?> resolveHost(String host) async {
    final clean = host.trim().toLowerCase();
    if (clean.isEmpty || _isIpLiteral(clean)) return clean;

    final now = DateTime.now();
    final cached = _dnsCache[clean];
    if (cached != null && now.isBefore(cached.expiresAt)) {
      return cached.ip;
    }

    final existing = _inFlightLookups[clean];
    if (existing != null) return existing;

    final future = _queryDoh(clean);
    _inFlightLookups[clean] = future;
    try {
      return await future;
    } finally {
      _inFlightLookups.remove(clean);
    }
  }

  Future<String?> _queryDoh(String host) async {
    final endpoints = [
      'https://1.1.1.1/dns-query?name=${Uri.encodeQueryComponent(host)}&type=A',
      'https://cloudflare-dns.com/dns-query?name=${Uri.encodeQueryComponent(host)}&type=A',
    ];
    for (final ep in endpoints) {
      try {
        final res = await _fallbackClient
            .get(
              Uri.parse(ep),
              headers: const {'Accept': 'application/dns-json'},
            )
            .timeout(const Duration(seconds: 5));
        if (res.statusCode != 200) continue;
        final decoded = jsonDecode(res.body);
        if (decoded is! Map<String, dynamic>) continue;
        final answers = decoded['Answer'] as List<dynamic>? ?? const [];
        for (final ans in answers.whereType<Map>()) {
          final type = ans['type'];
          final data = ans['data']?.toString().trim() ?? '';
          if ((type == 1 || type == null) && InternetAddress.tryParse(data) != null) {
            final ttlSec = (ans['TTL'] as num?)?.toInt() ?? 300;
            final clampedTtl = ttlSec.clamp(60, 600);
            _dnsCache[host] = (
              ip: data,
              expiresAt: DateTime.now().add(Duration(seconds: clampedTtl)),
            );
            return data;
          }
        }
      } catch (_) {}
    }
    return null;
  }

  static bool isRecoverableNetworkError(Object error) {
    if (error is SocketException ||
        error is HandshakeException ||
        error is TlsException ||
        error is TimeoutException ||
        error is HttpException ||
        error is http.ClientException) {
      return true;
    }
    final msg = error.toString().toLowerCase();
    return msg.contains('socket') ||
        msg.contains('handshake') ||
        msg.contains('connection reset') ||
        msg.contains('connection closed') ||
        msg.contains('connection refused') ||
        msg.contains('failed host lookup') ||
        msg.contains('timed out') ||
        msg.contains('timeout') ||
        msg.contains('broken pipe') ||
        msg.contains('tls') ||
        msg.contains('certificate');
  }

  static bool _isTlsMismatchBody(String body) {
    final lower = body.toLowerCase();
    return lower.contains('plain http request was sent to https port') ||
        lower.contains('http request was sent to https port') ||
        lower.contains('tls/protocol mismatch') ||
        (lower.contains('tls') && lower.contains('mismatch')) ||
        (lower.contains('ssl') && lower.contains('plain http'));
  }

  static http.BaseRequest? _cloneRequest(http.BaseRequest request) {
    if (request is http.Request) {
      final copy = http.Request(request.method, request.url)
        ..followRedirects = request.followRedirects
        ..maxRedirects = request.maxRedirects
        ..persistentConnection = request.persistentConnection
        ..headers.addAll(request.headers);
      if (request.bodyBytes.isNotEmpty) {
        copy.bodyBytes = request.bodyBytes;
      }
      return copy;
    }
    return null;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    _syncGeneration();
    final primaryIsDoh = dohEnabled;
    final retrySnapshot = _cloneRequest(request);
    try {
      final response = await (primaryIsDoh ? _dohClient : _directClient).send(request);
      if (primaryIsDoh &&
          response.statusCode == 400 &&
          request.url.scheme.toLowerCase() == 'https') {
        final bytes = await response.stream.toBytes();
        final bodyText = utf8.decode(bytes, allowMalformed: true);
        if (_isTlsMismatchBody(bodyText) && retrySnapshot != null) {
          final host = request.url.host.toLowerCase();
          debugPrint('[DoH] HTTP 400 TLS/protocol mismatch for $host, falling back to system DNS.');
          _dnsCache.remove(host);
          return _directClient.send(retrySnapshot);
        }
        return http.StreamedResponse(
          Stream.value(bytes),
          response.statusCode,
          contentLength: bytes.length,
          request: response.request,
          headers: response.headers,
          isRedirect: response.isRedirect,
          persistentConnection: response.persistentConnection,
          reasonPhrase: response.reasonPhrase,
        );
      }
      return response;
    } catch (e) {
      if (!isRecoverableNetworkError(e) || retrySnapshot == null) rethrow;

      final host = request.url.host.toLowerCase();
      if (primaryIsDoh) {
        debugPrint('[DoH] Falling back to system DNS for $host: $e');
        _dnsCache.remove(host);
        return _directClient.send(retrySnapshot);
      } else {
        debugPrint('[Direct] Falling back to DoH (1.1.1.1) for $host: $e');
        return _dohClient.send(retrySnapshot);
      }
    }
  }

  @override
  void close() {
    _closeOwnedClients();
    _dohClientOverride?.close();
    _directClientOverride?.close();
    _fallbackClient.close();
  }
}
