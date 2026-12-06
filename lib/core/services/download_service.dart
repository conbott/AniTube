import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:http/http.dart' as http;

class DownloadService {
  final http.Client _client;

  DownloadService({http.Client? client}) : _client = client ?? http.Client();

  Future<Directory> getDownloadsDirectory() async {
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

    // Direct MP4 fallback
    if (!streamUrl.contains('.m3u8')) {
      final outFile = File('${dir.path}${Platform.pathSeparator}$fileBaseName.mp4');
      final req = http.Request('GET', Uri.parse(streamUrl));
      req.headers.addAll(headers);
      final streamed = await _client.send(req).timeout(const Duration(seconds: 20));
      if (streamed.statusCode != 200) {
        throw Exception('HTTP ${streamed.statusCode}');
      }
      final total = streamed.contentLength ?? 0;
      int received = 0;
      final sink = outFile.openWrite();
      try {
        await for (final chunk in streamed.stream) {
          if (isCancelled?.call() == true) {
            await sink.close();
            if (await outFile.exists()) await outFile.delete();
            throw Exception('Cancelled');
          }
          sink.add(chunk);
          received += chunk.length;
          if (total > 0) onProgress((received / total).clamp(0.0, 0.99));
        }
        await sink.flush();
      } finally {
        await sink.close();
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
    } catch (e) {
      await sink.close();
      if (await tempFile.exists()) await tempFile.delete();
      rethrow;
    }

    await sink.close();
    if (await outFile.exists()) await outFile.delete();
    await tempFile.rename(outFile.path);
    onProgress(1.0);
    return outFile;
  }
}
