import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
// ignore: depend_on_referenced_packages
import 'package:path_provider/path_provider.dart' as path_provider;
import 'novel_service.dart';

typedef AndroidDownloadSaveFn = Future<Map<dynamic, dynamic>?> Function({
  required String fileName,
  required String mimeType,
  required String tempFilePath,
});

class DownloadService {
  static const MethodChannel _deviceDownloadsChannel =
      MethodChannel('com.anitube/device_downloads');

  final http.Client _client;
  final Future<Directory> Function()? _epubDirOverride;
  final Future<Directory> Function()? _downloadsDirOverride;
  final AndroidDownloadSaveFn? _androidSaveOverride;

  DownloadService({
    http.Client? client,
    @visibleForTesting Future<Directory> Function()? epubDirOverride,
    @visibleForTesting Future<Directory> Function()? downloadsDirOverride,
    @visibleForTesting AndroidDownloadSaveFn? androidSaveOverride,
  })  : _client = client ?? http.Client(),
        _epubDirOverride = epubDirOverride,
        _downloadsDirOverride = downloadsDirOverride,
        _androidSaveOverride = androidSaveOverride;

  /// Sanitizes a human-readable `.epub` filename (e.g., `Zaregoto - 1. The Kubikiri Cycle.epub`),
  /// stripping forbidden filesystem characters `<>:"/\|?*` and control chars.
  static String buildCleanEpubFilename({
    required String seriesTitle,
    required String volumeTitle,
    double? volumeNumber,
  }) {
    String cleanPart(String raw) => raw
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    final sClean = cleanPart(seriesTitle);
    var vClean = cleanPart(volumeTitle)
        .replaceAll(RegExp(r'\.epub$', caseSensitive: false), '')
        .trim();

    String base;
    if (vClean.isEmpty) {
      base = sClean.isNotEmpty
          ? (volumeNumber != null ? '$sClean - Volume ${volumeNumber.round()}' : sClean)
          : 'Light Novel Volume';
    } else if (sClean.isEmpty ||
        vClean.toLowerCase().startsWith(sClean.toLowerCase())) {
      base = vClean;
    } else {
      base = '$sClean - $vClean';
    }

    base = base.replaceAll(RegExp(r'[. ]+$'), '').trim();
    if (base.isEmpty) base = 'Light Novel Volume';
    if (base.length > 140) base = base.substring(0, 140).trim();
    return '$base.epub';
  }

  /// Resolves collisions cleanly by appending ` (2)`, ` (3)`, etc. before `.epub`.
  static File resolveUniqueDestinationFile(Directory dir, String cleanFileName) {
    final safeName = cleanFileName.endsWith('.epub')
        ? cleanFileName
        : '$cleanFileName.epub';
    var candidate = File('${dir.path}${Platform.pathSeparator}$safeName');
    if (!candidate.existsSync()) return candidate;

    final stem = safeName.substring(0, safeName.length - 5);
    for (int idx = 2; idx < 1000; idx++) {
      candidate = File('${dir.path}${Platform.pathSeparator}$stem ($idx).epub');
      if (!candidate.existsSync()) return candidate;
    }
    return File(
      '${dir.path}${Platform.pathSeparator}$stem (${DateTime.now().millisecondsSinceEpoch}).epub',
    );
  }

  /// Resolves `<User Downloads>/AniTube` on Desktop, honoring [customDir] when set.
  Future<Directory> getEpubDownloadsDirectory({String? customDir}) async {
    if (_epubDirOverride != null) {
      final overrideDir = await _epubDirOverride();
      if (!await overrideDir.exists()) {
        await overrideDir.create(recursive: true);
      }
      return overrideDir;
    }

    final custom = customDir?.trim() ?? '';
    if (custom.isNotEmpty) {
      final dir = Directory(custom);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir;
    }

    Directory? baseDownloads;
    try {
      baseDownloads = await path_provider.getDownloadsDirectory();
    } catch (_) {
      baseDownloads = null;
    }

    final String resolvedBase;
    if (baseDownloads != null) {
      resolvedBase = baseDownloads.path;
    } else if (Platform.isWindows) {
      final home = Platform.environment['USERPROFILE'] ??
          Platform.environment['LOCALAPPDATA'] ??
          Directory.systemTemp.path;
      resolvedBase = '$home${Platform.pathSeparator}Downloads';
    } else if (Platform.isLinux || Platform.isMacOS) {
      final home = Platform.environment['HOME'] ?? Directory.systemTemp.path;
      resolvedBase = '$home${Platform.pathSeparator}Downloads';
    } else {
      resolvedBase = Directory.systemTemp.path;
    }

    final epubDir = Directory('$resolvedBase${Platform.pathSeparator}AniTube');
    if (!await epubDir.exists()) {
      await epubDir.create(recursive: true);
    }
    return epubDir;
  }

  /// Reads an offline `.epub` from either a filesystem path or Android `content://` URI.
  static Future<Uint8List> readOfflineEpubBytes(String filePath) async {
    if (filePath.startsWith('content://')) {
      final bytes = await _deviceDownloadsChannel.invokeMethod<Uint8List>(
        'readContentUri',
        {'uri': filePath},
      );
      if (bytes == null || bytes.isEmpty) {
        throw Exception('Could not read saved EPUB from Android Downloads.');
      }
      return bytes;
    }
    final file = File(filePath);
    if (!await file.exists()) {
      throw Exception('Offline EPUB file not found at $filePath');
    }
    return file.readAsBytes();
  }

  /// Deletes an offline `.epub` from either a filesystem path or Android `content://` URI.
  static Future<void> deleteOfflineEpub(String filePath) async {
    if (filePath.isEmpty) return;
    if (filePath.startsWith('content://')) {
      try {
        await _deviceDownloadsChannel.invokeMethod<bool>(
          'deleteContentUri',
          {'uri': filePath},
        );
      } catch (_) {}
      return;
    }
    try {
      final f = File(filePath);
      if (await f.exists()) {
        await f.delete();
      }
    } catch (_) {}
  }

  /// Downloads a native `.epub` volume directly over HTTPS (zero upload bandwidth),
  /// handling Google Drive share & virus-scan confirmation pages, and saves it to
  /// user-accessible device storage (`Downloads/AniTube`).
  Future<({String filePath, String displayPath, int fileSizeBytes})>
      downloadEpubToDevice({
    required String epubUrl,
    required String cleanFileName,
    String? customDir,
    Map<String, String> headers = const {},
    required void Function(double progress) onProgress,
    bool Function()? isCancelled,
  }) async {
    final resolvedUrl =
        UnifiedNovelService.resolveGoogleDriveDirectUrl(epubUrl) ?? epubUrl;

    Future<List<int>?> fetchConfirmedIfHtml(http.StreamedResponse streamed) async {
      final bytesBuilder = BytesBuilder(copy: false);
      final total = streamed.contentLength ?? 0;
      int received = 0;
      await for (final chunk in streamed.stream) {
        if (isCancelled?.call() == true) {
          throw Exception('Cancelled');
        }
        bytesBuilder.add(chunk);
        received += chunk.length;
        if (total > 0) {
          onProgress((received / total).clamp(0.0, 0.95));
        }
      }
      final collected = bytesBuilder.takeBytes();
      if (collected.length >= 4 &&
          collected[0] == 0x50 &&
          collected[1] == 0x4B) {
        return collected;
      }
      final ct = (streamed.headers['content-type'] ?? '').toLowerCase();
      final body = utf8.decode(collected, allowMalformed: true);
      if (ct.contains('text/html') || body.trimLeft().startsWith('<')) {
        final confirmUrl =
            UnifiedNovelService.parseGoogleDriveConfirmUrl(body, resolvedUrl);
        if (confirmUrl != null) {
          final followHeaders = Map<String, String>.from(headers);
          final rawCookie = streamed.headers['set-cookie'];
          if (rawCookie != null && rawCookie.isNotEmpty) {
            final pairs = rawCookie
                .split(RegExp(r',(?=[^ ;]+=)'))
                .map((c) => c.split(';').first.trim())
                .where((c) => c.isNotEmpty)
                .join('; ');
            if (pairs.isNotEmpty) followHeaders['Cookie'] = pairs;
          }
          final cReq = http.Request('GET', Uri.parse(confirmUrl));
          cReq.headers.addAll(followHeaders);
          final cRes =
              await _client.send(cReq).timeout(const Duration(seconds: 40));
          if (cRes.statusCode != 200) {
            throw Exception('HTTP ${cRes.statusCode}');
          }
          final cTotal = cRes.contentLength ?? 0;
          int cRecv = 0;
          final cBuf = BytesBuilder(copy: false);
          await for (final chunk in cRes.stream) {
            if (isCancelled?.call() == true) throw Exception('Cancelled');
            cBuf.add(chunk);
            cRecv += chunk.length;
            if (cTotal > 0) onProgress((cRecv / cTotal).clamp(0.0, 0.98));
          }
          final cBytes = cBuf.takeBytes();
          if (cBytes.length >= 4 && cBytes[0] == 0x50 && cBytes[1] == 0x4B) {
            return cBytes;
          }
        }
        throw Exception('Response was an HTML page rather than a valid EPUB.');
      }
      if (collected.isEmpty) {
        throw Exception('Downloaded EPUB file was empty.');
      }
      return collected;
    }

    final req = http.Request('GET', Uri.parse(resolvedUrl));
    if (headers.isNotEmpty) req.headers.addAll(headers);
    final streamed =
        await _client.send(req).timeout(const Duration(seconds: 40));
    if (streamed.statusCode != 200) {
      throw Exception('HTTP ${streamed.statusCode}');
    }

    final bytes = await fetchConfirmedIfHtml(streamed);
    if (bytes == null || bytes.isEmpty) {
      throw Exception('Empty EPUB download');
    }

    final useAndroidMediaStore =
        _androidSaveOverride != null || (Platform.isAndroid && _epubDirOverride == null);
    if (useAndroidMediaStore) {
      final tempDir = await Directory.systemTemp.createTemp('anitube_epub_stage_');
      final stageFile = File(
        '${tempDir.path}${Platform.pathSeparator}${DateTime.now().microsecondsSinceEpoch}.epub',
      );
      try {
        await stageFile.writeAsBytes(bytes, flush: true);
        final res = _androidSaveOverride != null
            ? await _androidSaveOverride(
                fileName: cleanFileName,
                mimeType: 'application/epub+zip',
                tempFilePath: stageFile.path,
              )
            : await _deviceDownloadsChannel.invokeMapMethod<dynamic, dynamic>(
                'saveToPublicDownloads',
                {
                  'fileName': cleanFileName,
                  'mimeType': 'application/epub+zip',
                  'tempFilePath': stageFile.path,
                },
              );
        final uri = res?['uri']?.toString() ?? '';
        final displayPath =
            res?['displayPath']?.toString() ?? 'Downloads/AniTube/$cleanFileName';
        if (uri.isEmpty) {
          throw Exception('Android Downloads save returned empty URI');
        }
        onProgress(1.0);
        return (
          filePath: uri,
          displayPath: displayPath,
          fileSizeBytes: bytes.length,
        );
      } finally {
        try {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    }

    final dir = await getEpubDownloadsDirectory(customDir: customDir);
    final outFile = resolveUniqueDestinationFile(dir, cleanFileName);
    final tempFile = File('${outFile.path}.part');
    if (await tempFile.exists()) await tempFile.delete();
    await tempFile.writeAsBytes(bytes, flush: true);
    await tempFile.rename(outFile.path);
    onProgress(1.0);
    return (
      filePath: outFile.path,
      displayPath: outFile.path,
      fileSizeBytes: bytes.length,
    );
  }

  /// Legacy wrapper saving into resolved directory and returning the local [File].
  Future<File> downloadEpubFile({
    required String epubUrl,
    required String fileBaseName,
    String? customDir,
    Map<String, String> headers = const {},
    required void Function(double progress) onProgress,
    bool Function()? isCancelled,
  }) async {
    final cleanName = fileBaseName.toLowerCase().endsWith('.epub')
        ? fileBaseName
        : '${fileBaseName.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')}.epub';
    final res = await downloadEpubToDevice(
      epubUrl: epubUrl,
      cleanFileName: cleanName,
      customDir: customDir,
      headers: headers,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
    return File(res.filePath);
  }

  Future<Directory> getDownloadsDirectory() async {
    if (_downloadsDirOverride != null) {
      final overrideDir = await _downloadsDirOverride();
      if (!await overrideDir.exists()) {
        await overrideDir.create(recursive: true);
      }
      return overrideDir;
    }
    final String baseDir;
    if (Platform.isWindows) {
      baseDir = Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
    } else if (Platform.isLinux || Platform.isMacOS) {
      baseDir = Platform.environment['HOME'] ?? Directory.systemTemp.path;
    } else {
      baseDir = Directory.systemTemp.path;
    }
    final dir = Directory('$baseDir${Platform.pathSeparator}AniTube${Platform.pathSeparator}downloads');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// Resolves an HLS master/media playlist (or direct MP4) and downloads segments
  /// sequentially into a local playable `.ts` (or `.mp4`) file.
  Future<File> downloadEpisodeStream({
    required String streamUrl,
    required Map<String, String> headers,
    required String fileBaseName,
    required void Function(double progress) onProgress,
    bool Function()? isCancelled,
  }) async {
    final dir = await getDownloadsDirectory();

    // Direct MP4 fallback (atomic .part -> rename)
    if (!streamUrl.contains('.m3u8')) {
      final outFile = File('${dir.path}${Platform.pathSeparator}$fileBaseName.mp4');
      final tempFile = File('${outFile.path}.part');
      final req = http.Request('GET', Uri.parse(streamUrl));
      req.headers.addAll(headers);
      final streamed = await _client.send(req).timeout(const Duration(seconds: 20));
      if (streamed.statusCode != 200) {
        await streamed.stream.drain<void>();
        throw Exception('HTTP ${streamed.statusCode}');
      }
      if (await tempFile.exists()) await tempFile.delete();
      final total = streamed.contentLength ?? 0;
      int received = 0;
      final sink = tempFile.openWrite();
      bool sinkClosed = false;
      try {
        await for (final chunk in streamed.stream) {
          if (isCancelled?.call() == true) {
            throw Exception('Cancelled');
          }
          sink.add(chunk);
          received += chunk.length;
          if (total > 0) onProgress((received / total).clamp(0.0, 0.99));
        }
        await sink.flush();
        await sink.close();
        sinkClosed = true;
        await tempFile.rename(outFile.path);
      } catch (_) {
        if (!sinkClosed) {
          try {
            await sink.close();
          } catch (_) {}
        }
        try {
          if (await tempFile.exists()) await tempFile.delete();
        } catch (_) {}
        rethrow;
      }
      onProgress(1.0);
      return outFile;
    }

    // 1. Fetch playlist
    var mediaUrl = streamUrl;
    var playlistRes = await _client
        .get(Uri.parse(mediaUrl), headers: headers)
        .timeout(const Duration(seconds: 12));
    if (playlistRes.statusCode != 200) {
      throw Exception('Failed to fetch playlist (HTTP ${playlistRes.statusCode})');
    }

    var lines = const LineSplitter().convert(playlistRes.body);
    // If master playlist, resolve highest/first variant media playlist
    String? variantUrl;
    for (int i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.startsWith('#EXT-X-STREAM-INF') && i + 1 < lines.length) {
        final next = lines[i + 1].trim();
        if (next.isNotEmpty && !next.startsWith('#')) {
          variantUrl = Uri.parse(mediaUrl).resolve(next).toString();
          if (line.contains('1280x720') || line.contains('1920x1080')) {
            break;
          }
        }
      }
    }

    if (variantUrl != null) {
      mediaUrl = variantUrl;
      playlistRes = await _client
          .get(Uri.parse(mediaUrl), headers: headers)
          .timeout(const Duration(seconds: 12));
      if (playlistRes.statusCode != 200) {
        throw Exception('Failed to fetch variant playlist (HTTP ${playlistRes.statusCode})');
      }
      lines = const LineSplitter().convert(playlistRes.body);
    }

    final baseUri = Uri.parse(mediaUrl);
    final segmentUrls = <String>[];
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      segmentUrls.add(baseUri.resolve(line).toString());
    }

    if (segmentUrls.isEmpty) {
      throw Exception('No media segments found in HLS playlist');
    }

    final outFile = File('${dir.path}${Platform.pathSeparator}$fileBaseName.ts');
    final tempFile = File('${outFile.path}.part');
    if (await tempFile.exists()) await tempFile.delete();

    final sink = tempFile.openWrite();
    bool sinkClosed = false;
    try {
      const batchSize = 4;
      int completed = 0;

      for (int i = 0; i < segmentUrls.length; i += batchSize) {
        if (isCancelled?.call() == true) {
          throw Exception('Cancelled');
        }
        final end = (i + batchSize < segmentUrls.length) ? i + batchSize : segmentUrls.length;
        final batch = segmentUrls.sublist(i, end);

        final chunks = await Future.wait<Uint8List>(batch.map((segUrl) async {
          for (int attempt = 0; attempt < 2; attempt++) {
            try {
              final r = await _client
                  .get(Uri.parse(segUrl), headers: headers)
                  .timeout(const Duration(seconds: 15));
              if (r.statusCode == 200 && r.bodyBytes.isNotEmpty) {
                return r.bodyBytes;
              }
            } catch (_) {
              if (attempt == 1) rethrow;
            }
          }
          throw Exception('Failed to download segment $segUrl');
        }));

        for (final bytes in chunks) {
          sink.add(bytes);
          completed++;
          onProgress((completed / segmentUrls.length).clamp(0.0, 0.99));
        }
      }
      await sink.flush();
      await sink.close();
      sinkClosed = true;
      await tempFile.rename(outFile.path);
    } catch (_) {
      if (!sinkClosed) {
        try {
          await sink.close();
        } catch (_) {}
      }
      try {
        if (await tempFile.exists()) await tempFile.delete();
      } catch (_) {}
      rethrow;
    }

    onProgress(1.0);
    return outFile;
  }
}
