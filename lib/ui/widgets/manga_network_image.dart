import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import '../../core/constants/app_colors.dart';
import '../../core/services/doh_http_client.dart';
import '../../core/services/mangadex_service.dart';

/// Pooled, header-aware image fetcher and bounded LRU memory cache tailored for
/// MangaKatana covers/chapter pages, MangaDex, and Comix.to CDN/alt-mirror hosts.
class MangaImageLoader {
  MangaImageLoader._();

  static final http.Client _client = http.Client();
  static final DohHttpClient _dohClient = DohHttpClient();
  @visibleForTesting
  static http.Client? debugHttpClient;
  static final LinkedHashMap<String, Uint8List> _cache = LinkedHashMap();
  static final LinkedHashMap<String, double> _aspectRatioCache = LinkedHashMap();
  static final Map<String, Future<Uint8List?>> _inFlight = {};
  static const int _maxCacheEntries = 180;
  static const int _maxAspectEntries = 2500;

  static double? getCachedAspectRatio(String url) => _aspectRatioCache[url];

  static void setCachedAspectRatio(String url, double? ratio) {
    if (url.isEmpty || ratio == null || ratio <= 0.05 || ratio > 10.0) return;
    _aspectRatioCache.remove(url);
    _aspectRatioCache[url] = ratio;
    while (_aspectRatioCache.length > _maxAspectEntries) {
      _aspectRatioCache.remove(_aspectRatioCache.keys.first);
    }
  }

  static const String _chromeUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

  // Semaphore limiting concurrent downloads so throttled CDNs don't stall all requests
  static int _activeDownloads = 0;
  static const int _maxConcurrent = 4;
  static final List<Completer<void>> _waitQueue = [];

  static Future<T> _withPermit<T>(Future<T> Function() fn) async {
    if (_activeDownloads >= _maxConcurrent) {
      final c = Completer<void>();
      _waitQueue.add(c);
      await c.future;
    }
    _activeDownloads++;
    try {
      return await fn();
    } finally {
      _activeDownloads--;
      if (_waitQueue.isNotEmpty) {
        _waitQueue.removeAt(0).complete();
      }
    }
  }

  static bool isMangaDexImageUrl(String url) {
    final lower = url.toLowerCase();
    return lower.contains('mangadex.org') || lower.contains('mangadex.network');
  }

  static Map<String, String> headersForUrl(String url) {
    final lower = url.toLowerCase();
    if (isMangaDexImageUrl(lower)) {
      return MangaDexService.imageHeaders;
    }
    if (lower.contains('mangakatana.com')) {
      return const {
        'User-Agent': _chromeUa,
        'Referer': 'https://mangakatana.com/',
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
      };
    }
    if (lower.contains('mangaball.net') ||
        lower.contains('mangaball.com') ||
        lower.contains('red-and-blue.net') ||
        lower.contains('poke-black-and-white.net') ||
        lower.contains('mbrtz.org')) {
      return const {
        'User-Agent': _chromeUa,
        'Referer': 'https://mangaball.net/',
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
      };
    }
    if (lower.contains('e-hentai.org') || lower.contains('ehgt.org') || lower.contains('hath.network')) {
      return const {
        'User-Agent': _chromeUa,
        'Referer': 'https://e-hentai.org/',
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
      };
    }
    if (lower.contains('nhentai.net')) {
      return const {
        'User-Agent': _chromeUa,
        'Referer': 'https://nhentai.net/',
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
      };
    }
    if (lower.contains('gold-usergeneratedcontent.net') || lower.contains('hitomi.la')) {
      return const {
        'User-Agent': _chromeUa,
        'Referer': 'https://hitomi.la/',
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
      };
    }
    if (lower.contains('comix.to')) {
      return const {
        'User-Agent': _chromeUa,
        'Referer': 'https://comix.to/',
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
      };
    }
    if (lower.contains('mgeko.cc') || lower.contains('imgsrv')) {
      return const {
        'User-Agent': _chromeUa,
        'Referer': 'https://www.mgeko.cc/',
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
      };
    }
    if (lower.contains('xcomic.me') ||
        lower.contains('img00.org') ||
        lower.contains('img01.org') ||
        lower.contains('img02.org')) {
      return const {
        'User-Agent': _chromeUa,
        'Referer': 'https://xcomic.me/',
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
      };
    }
    // Comix chapter image CDNs (e.g. lov.everydayessentialsco.site) block requests
    // that include a third-party Referer, so omit Referer here.
    return const {
      'User-Agent': _chromeUa,
      'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
    };
  }

  static Uint8List? getCached(String url) {
    final existing = _cache.remove(url);
    if (existing != null) {
      _cache[url] = existing;
    }
    return existing;
  }

  static void _putCache(String url, Uint8List bytes) {
    _cache.remove(url);
    _cache[url] = bytes;
    while (_cache.length > _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  static Future<Uint8List?> fetch(
    String url, {
    List<String> altHosts = const [],
    bool forceRefresh = false,
  }) async {
    if (url.isEmpty) return null;
    if (!forceRefresh) {
      final cached = getCached(url);
      if (cached != null) return cached;
      final existing = _inFlight[url];
      if (existing != null) return existing;
    }

    final future = _fetchInternal(url, altHosts);
    _inFlight[url] = future;
    try {
      return await future;
    } finally {
      _inFlight.remove(url);
    }
  }

  static Future<Uint8List?> _fetchInternal(String url, List<String> altHosts) async {
    final candidates = <String>[url];
    final mdFallback = MangaDexService.smallCoverFallbackUrl(url);
    if (mdFallback != null && !candidates.contains(mdFallback)) {
      candidates.add(mdFallback);
    }
    final uri = Uri.tryParse(url);
    if (uri != null && altHosts.isNotEmpty) {
      final parts = uri.host.split('.');
      final prefix = parts.length >= 3 ? '${parts.first}.' : '';
      for (final altHost in altHosts.take(2)) {
        final targetHost = altHost.contains('.') ? altHost : altHost;
        final altUri = uri.replace(host: targetHost.startsWith(prefix) ? targetHost : '$prefix$targetHost');
        final altStr = altUri.toString();
        if (!candidates.contains(altStr)) {
          candidates.add(altStr);
        }
      }
    }

    for (final candidate in candidates) {
      final useDoh = isMangaDexImageUrl(candidate) && DohHttpClient.useDnsOverHttps;
      final activeClient = debugHttpClient ?? (useDoh ? _dohClient : _client);
      for (int attempt = 0; attempt < 2; attempt++) {
        try {
          final bytes = await _withPermit(() async {
            final res = await activeClient
                .get(Uri.parse(candidate), headers: headersForUrl(candidate))
                .timeout(const Duration(seconds: 28));
            if (res.statusCode == 200 && res.bodyBytes.isNotEmpty) {
              return res.bodyBytes;
            }
            return null;
          });
          if (bytes != null) {
            _putCache(url, bytes);
            return bytes;
          }
        } catch (_) {
          // Retry or try next mirror host
        }
      }
    }
    return null;
  }

  /// Fire-and-forget prefetch for upcoming reader pages or covers.
  static void prefetchUrls(List<String> urls, {List<String> altHosts = const []}) {
    for (final u in urls) {
      if (u.isEmpty || _cache.containsKey(u) || _inFlight.containsKey(u)) continue;
      unawaited(fetch(u, altHosts: altHosts));
    }
  }
}

/// Fast, reliable manga cover & reader page image widget using [MangaImageLoader].
class MangaNetworkImage extends StatefulWidget {
  final String imageUrl;
  final List<String> altHosts;
  final BoxFit fit;
  final double? width;
  final double? height;
  final int? cacheWidth;
  final Widget? placeholder;
  final Widget? errorWidget;
  final void Function(double aspectRatio)? onAspectRatioResolved;

  const MangaNetworkImage({
    super.key,
    required this.imageUrl,
    this.altHosts = const [],
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.cacheWidth,
    this.placeholder,
    this.errorWidget,
    this.onAspectRatioResolved,
  });

  @override
  State<MangaNetworkImage> createState() => _MangaNetworkImageState();
}

class _MangaNetworkImageState extends State<MangaNetworkImage> {
  Uint8List? _bytes;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant MangaNetworkImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl != widget.imageUrl) {
      _load();
    }
  }

  Future<void> _probeAspectRatio(Uint8List bytes, String url) async {
    if (MangaImageLoader.getCachedAspectRatio(url) != null) return;
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final w = frame.image.width.toDouble();
      final h = frame.image.height.toDouble();
      frame.image.dispose();
      codec.dispose();
      if (w > 0 && h > 0) {
        final ratio = w / h;
        MangaImageLoader.setCachedAspectRatio(url, ratio);
        if (mounted && widget.imageUrl == url) {
          widget.onAspectRatioResolved?.call(ratio);
        }
      }
    } catch (_) {
      // Ignore header probe failure
    }
  }

  Future<void> _load({bool force = false}) async {
    if (widget.imageUrl.isEmpty) {
      if (mounted) setState(() => _loading = false);
      return;
    }

    if (!force) {
      final cached = MangaImageLoader.getCached(widget.imageUrl);
      if (cached != null) {
        if (mounted) {
          setState(() {
            _bytes = cached;
            _loading = false;
          });
        }
        unawaited(_probeAspectRatio(cached, widget.imageUrl));
        return;
      }
    }

    if (mounted) {
      setState(() => _loading = true);
    }

    final data = await MangaImageLoader.fetch(
      widget.imageUrl,
      altHosts: widget.altHosts,
      forceRefresh: force,
    );
    if (!mounted) return;
    setState(() {
      _bytes = data;
      _loading = false;
    });
    if (data != null) {
      unawaited(_probeAspectRatio(data, widget.imageUrl));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_bytes != null) {
      return Image.memory(
        _bytes!,
        fit: widget.fit,
        width: widget.width,
        height: widget.height,
        cacheWidth: widget.cacheWidth,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _buildError(),
      );
    }
    if (_loading) {
      return widget.placeholder ??
          Container(
            width: widget.width,
            height: widget.height,
            color: AppColors.darkCard,
            child: const Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: AppColors.lemonGreen,
                ),
              ),
            ),
          );
    }
    return _buildError();
  }

  Widget _buildError() {
    return widget.errorWidget ??
        Container(
          width: widget.width,
          height: widget.height,
          color: AppColors.darkCard,
          child: InkWell(
            onTap: () => _load(force: true),
            child: LayoutBuilder(
              builder: (_, constraints) {
                final compact = constraints.maxHeight < 90 || constraints.maxWidth < 80;
                if (compact) {
                  return const Center(
                    child: Icon(Icons.menu_book_rounded, color: AppColors.lemonGreen, size: 18),
                  );
                }
                return const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.refresh_rounded, color: AppColors.lemonGreen, size: 22),
                      SizedBox(height: 4),
                      Text('Retry image', style: TextStyle(fontSize: 10, color: Colors.white60)),
                    ],
                  ),
                );
              },
            ),
          ),
        );
  }
}
