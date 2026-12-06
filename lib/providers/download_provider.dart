import 'dart:io';
import 'package:flutter/material.dart';
import '../core/models/anime.dart';
import '../core/models/downloaded_episode.dart';
import '../core/services/download_service.dart';
import '../core/services/storage_service.dart';

class DownloadProvider with ChangeNotifier {
  final StorageService _storage;
  final DownloadService _downloadService;

  List<DownloadedEpisode> _downloads = [];
  final Map<String, double> _activeProgress = {};
  final Set<String> _cancelledKeys = {};
  String? _lastError;

  DownloadProvider(this._storage, this._downloadService) {
    _loadExisting();
  }

  List<DownloadedEpisode> get downloads => List.unmodifiable(_downloads);
  String? get lastError => _lastError;

  String _key(int animeId, int episodeNumber) => '${animeId}_$episodeNumber';

  void _loadExisting() {
    final saved = _storage.loadDownloads();
    // Keep entries whose files still exist on disk
    _downloads = saved.where((d) => File(d.localPath).existsSync()).toList();
    if (_downloads.length != saved.length) {
      _storage.saveDownloads(_downloads);
    }
  }

  bool isDownloading(int animeId, int episodeNumber) {
    return _activeProgress.containsKey(_key(animeId, episodeNumber));
  }

  double? progressFor(int animeId, int episodeNumber) {
    return _activeProgress[_key(animeId, episodeNumber)];
  }

  DownloadedEpisode? getDownloaded(int animeId, int episodeNumber) {
    for (final d in _downloads) {
      if (d.animeId == animeId && d.episodeNumber == episodeNumber) {
        if (File(d.localPath).existsSync()) {
          return d;
        }
      }
    }
    return null;
  }

  Future<bool> downloadEpisode({
    required Anime anime,
    required int episodeNumber,
    required String streamUrl,
    required Map<String, String> headers,
    String episodeTitle = '',
    String quality = 'HD',
    String category = 'sub',
  }) async {
    final key = _key(anime.id, episodeNumber);
    if (_activeProgress.containsKey(key)) return false;

    _lastError = null;
    _cancelledKeys.remove(key);
    _activeProgress[key] = 0.0;
    notifyListeners();

    try {
      final file = await _downloadService.downloadEpisodeStream(
        streamUrl: streamUrl,
        headers: headers,
        fileBaseName: 'anitube_${anime.id}_ep$episodeNumber',
        onProgress: (p) {
          _activeProgress[key] = p.clamp(0.0, 1.0);
          notifyListeners();
        },
        isCancelled: () => _cancelledKeys.contains(key),
      );

      final size = await file.length();
      final item = DownloadedEpisode(
        animeId: anime.id,
        malId: anime.malId,
        animeTitle: anime.displayTitle,
        animeCover: anime.coverImage,
        episodeNumber: episodeNumber,
        episodeTitle: episodeTitle.isNotEmpty ? episodeTitle : 'Episode $episodeNumber',
        quality: '${category.toUpperCase()} • $quality',
        localPath: file.path,
        fileSizeBytes: size,
        downloadedAt: DateTime.now(),
      );

      _downloads.removeWhere((d) => d.animeId == anime.id && d.episodeNumber == episodeNumber);
      _downloads.insert(0, item);
      await _storage.saveDownloads(_downloads);
      _activeProgress.remove(key);
      notifyListeners();
      return true;
    } catch (e) {
      _activeProgress.remove(key);
      _lastError = e.toString();
      notifyListeners();
      return false;
    }
  }

  void cancelDownload(int animeId, int episodeNumber) {
    final key = _key(animeId, episodeNumber);
    _cancelledKeys.add(key);
    _activeProgress.remove(key);
    notifyListeners();
  }

  Future<void> deleteDownload(int animeId, int episodeNumber) async {
    final existing = getDownloaded(animeId, episodeNumber);
    if (existing != null) {
      try {
        final f = File(existing.localPath);
        if (await f.exists()) {
          await f.delete();
        }
      } catch (_) {}
    }
    _downloads.removeWhere((d) => d.animeId == animeId && d.episodeNumber == episodeNumber);
    await _storage.saveDownloads(_downloads);
    notifyListeners();
  }
}
