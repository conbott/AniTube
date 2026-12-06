import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// Shared DNS-over-HTTPS (1.1.1.1) HTTP client wrapper for Windows & Android.
///
/// When [useDnsOverHttps] (or the per-instance [isDohEnabled] override) is true,
/// hostnames are resolved via `https://1.1.1.1/dns-query` (with fallback to
/// `https://cloudflare-dns.com/dns-query`) while preserving TLS SNI and
/// certificate verification for the target hostname.
class DohHttpClient extends http.BaseClient {
  /// Global flag synchronized with `SettingsProvider.useDnsOverHttps`.
  static bool useDnsOverHttps = false;

  static final Map<String, ({String ip, DateTime expiresAt})> _dnsCache = {};
  static final Map<String, Future<String?>> _inFlightLookups = {};

  final bool Function()? _isDohEnabled;
  final http.Client _fallbackClient;
  HttpClient? _ioHttpClient;
  IOClient? _ioClient;
  HttpClient? _directHttpClient;
  IOClient? _directIoClient;

  DohHttpClient({
    bool Function()? isDohEnabled,
    http.Client? dohLookupClient,
  })  : _isDohEnabled = isDohEnabled,
        _fallbackClient = dohLookupClient ?? http.Client();

  IOClient get _client {
    if (_ioClient != null) return _ioClient!;
    final hc = HttpClient()..userAgent = null;
    try {
      hc.connectionFactory = _connectionFactory;
    } catch (_) {}
    _ioHttpClient = hc;
    _ioClient = IOClient(hc);
    return _ioClient!;
  }

  IOClient get _directClient {
    if (_directIoClient != null) return _directIoClient!;
    final hc = HttpClient()..userAgent = null;
    _directHttpClient = hc;
    _directIoClient = IOClient(hc);
    return _directIoClient!;
  }

  bool get dohEnabled => _isDohEnabled?.call() ?? useDnsOverHttps;

  static bool _isIpLiteral(String host) {
    return InternetAddress.tryParse(host) != null;
  }

  static void clearCache() {
    _dnsCache.clear();
  }

  Future<ConnectionTask<Socket>> _connectionFactory(
    Uri uri,
    String? proxyHost,
    int? proxyPort,
  ) async {
    final port = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
    if (proxyHost != null && proxyHost.isNotEmpty) {
      return Socket.startConnect(proxyHost, proxyPort ?? port);
    }

    if (dohEnabled &&
        uri.host.isNotEmpty &&
        uri.host != '1.1.1.1' &&
        uri.host != 'cloudflare-dns.com' &&
        !_isIpLiteral(uri.host)) {
      final resolvedIp = await resolveHost(uri.host);
      if (resolvedIp != null && resolvedIp.isNotEmpty) {
        final addr = InternetAddress.tryParse(resolvedIp);
        if (addr != null) {
          try {
            return await Socket.startConnect(addr, port);
          } catch (e) {
            debugPrint('[DoH] Socket connect via $resolvedIp failed for ${uri.host}: $e');
            _dnsCache.remove(uri.host.toLowerCase());
          }
        }
      }
    }
    return Socket.startConnect(uri.host, port);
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

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    try {
      return await _client.send(request);
    } catch (e) {
      if (dohEnabled &&
          (request.method == 'GET' || request.method == 'HEAD') &&
          request is http.Request) {
        debugPrint('[DoH] Falling back to system DNS for ${request.url.host}: $e');
        _dnsCache.remove(request.url.host.toLowerCase());
        final retry = http.Request(request.method, request.url)
          ..followRedirects = request.followRedirects
          ..maxRedirects = request.maxRedirects
          ..persistentConnection = request.persistentConnection
          ..headers.addAll(request.headers);
        return _directClient.send(retry);
      }
      rethrow;
    }
  }

  @override
  void close() {
    _ioClient?.close();
    _ioHttpClient?.close(force: true);
    _directIoClient?.close();
    _directHttpClient?.close(force: true);
    _fallbackClient.close();
  }
}
