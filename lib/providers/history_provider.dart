import 'package:flutter/material.dart';
import '../core/models/read_history.dart';
import '../core/models/watch_history.dart';
import '../core/services/google_sync_service.dart';
import '../core/services/storage_service.dart';

class HistoryProvider with ChangeNotifier {
  final StorageService _storage;
  late final GoogleSyncService _sync;
  List<WatchHistoryItem> _history = [];
  List<ReadHistoryItem> _readHistory = [];
  Map<String, Set<String>> _readChaptersMap = {};
  int _totalWatchedSeconds = 0;

  HistoryProvider(this._storage) {
    _sync = GoogleSyncService(_storage);
    _history = _storage.loadHistory();
    _readHistory = _storage.loadReadHistory();
    _readChaptersMap = _storage.loadReadChaptersMap();
    _totalWatchedSeconds = _storage.loadTotalWatchedSeconds();
    if (_totalWatchedSeconds == 0 && _history.isNotEmpty) {
      final seed = _history.fold<int>(0, (sum, h) => sum + (h.positionMs ~/ 1000));
      if (seed > 0) {
        _totalWatchedSeconds = seed;
        _storage.saveTotalWatchedSeconds(seed);
      }
    }
  }

  List<WatchHistoryItem> get history => List.unmodifiable(_history);
  List<ReadHistoryItem> get readHistory => List.unmodifiable(_readHistory);
  int get totalWatchedSeconds => _totalWatchedSeconds;

  String get formattedTotalWatched {
    final hours = _totalWatchedSeconds ~/ 3600;
    final mins = (_totalWatchedSeconds % 3600) ~/ 60;
    final secs = _totalWatchedSeconds % 60;
    return '${hours}h ${mins}m ${secs}s';
  }

  Future<void> addWatchTime(int deltaSeconds) async {
    if (deltaSeconds <= 0 || deltaSeconds > 120) return;
    _totalWatchedSeconds += deltaSeconds;
    notifyListeners();
    await _storage.saveTotalWatchedSeconds(_totalWatchedSeconds);
  }

  WatchHistoryItem? getHistoryForAnime(int animeId) {
    try {
      return _history.firstWhere((h) => h.animeId == animeId);
    } catch (_) {
      return null;
    }
  }

  Future<void> updateProgress({
    required int animeId,
    int? malId,
    required String animeTitle,
    required String animeCover,
    required int episodeNumber,
    required String episodeId,
    int totalEpisodes = 1,
    required int positionMs,
    required int durationMs,
    String category = 'sub',
    String? mediaSlug,
    String mediaFormat = 'TV',
  }) async {
    // Preserve prior mediaSlug if caller didn't supply one
    final prev = getHistoryForAnime(animeId);
    final item = WatchHistoryItem(
      animeId: animeId,
      malId: malId,
      animeTitle: animeTitle,
      animeCover: animeCover,
      episodeNumber: episodeNumber,
      episodeId: episodeId,
      totalEpisodes: totalEpisodes,
      positionMs: positionMs,
      durationMs: durationMs,
      category: category,
      mediaSlug: mediaSlug ?? prev?.mediaSlug,
      mediaFormat: mediaFormat.isNotEmpty ? mediaFormat : (prev?.mediaFormat ?? 'TV'),
      updatedAt: DateTime.now().toUtc(),
    );

    _history.removeWhere((h) => h.animeId == animeId);
    _history.insert(0, item);
    notifyListeners();
    await _storage.saveHistory(_history);
    _sync.scheduleAutoSync();
  }

  Future<void> removeHistoryItem(int animeId) async {
    _history.removeWhere((h) => h.animeId == animeId);
    notifyListeners();
    await _storage.saveHistory(_history);
    await _storage.markHistoryDeleted(animeId);
    _sync.scheduleAutoSync();
  }

  Future<void> clearHistory() async {
    _history.clear();
    notifyListeners();
    await _storage.saveHistory(_history);
    await _storage.markHistoryCleared();
    _sync.scheduleAutoSync();
  }

  // --- Manga & Novel Read History ---
  ReadHistoryItem? getLastReadForSeries(
    String source,
    String seriesId, {
    String fallbackTitle = '',
  }) {
    final key = ReadHistoryItem.makeKey(source, seriesId, fallbackTitle: fallbackTitle);
    for (final h in _readHistory) {
      if (h.historyKey == key) return h;
    }
    if (fallbackTitle.trim().isNotEmpty) {
      final normTitle = fallbackTitle.trim().toLowerCase();
      for (final h in _readHistory) {
        if (h.title.trim().toLowerCase() == normTitle) return h;
      }
    }
    return null;
  }

  Future<void> updateReadProgress({
    required String seriesId,
    required String source,
    String type = 'manga',
    required String title,
    String coverImage = '',
    String seriesUrl = '',
    String chapterId = '',
    required String chapterTitle,
    double chapterNumber = 0.0,
    int chapterIndex = 0,
    int volumeIndex = 0,
    String volumeTitle = '',
    int pageIndex = 0,
    int totalPages = 0,
  }) async {
    if (title.trim().isEmpty) return;
    final key = ReadHistoryItem.makeKey(source, seriesId, fallbackTitle: title);
    ReadHistoryItem? prev;
    for (final h in _readHistory) {
      if (h.historyKey == key) {
        prev = h;
        break;
      }
    }

    final item = ReadHistoryItem(
      seriesId: seriesId.isNotEmpty ? seriesId : (prev?.seriesId ?? title.toLowerCase()),
      source: source,
      type: type.isNotEmpty ? type : (prev?.type ?? 'manga'),
      title: title,
      coverImage: coverImage.isNotEmpty ? coverImage : (prev?.coverImage ?? ''),
      seriesUrl: seriesUrl.isNotEmpty ? seriesUrl : (prev?.seriesUrl ?? ''),
      chapterId: chapterId,
      chapterTitle: chapterTitle,
      chapterNumber: chapterNumber,
      chapterIndex: chapterIndex,
      volumeIndex: volumeIndex,
      volumeTitle: volumeTitle,
      pageIndex: pageIndex,
      totalPages: totalPages,
      updatedAt: DateTime.now().toUtc(),
    );

    final chapterChanged = prev == null ||
        prev.chapterId != chapterId ||
        prev.chapterIndex != chapterIndex ||
        prev.volumeIndex != volumeIndex;

    _readHistory.removeWhere((h) => h.historyKey == key);
    _readHistory.insert(0, item);

    final chapterMarkers = _readChaptersMap.putIfAbsent(key, () => <String>{});
    var markersChanged = false;
    if (chapterId.trim().isNotEmpty && chapterMarkers.add(chapterId.trim())) {
      markersChanged = true;
    }
    if (chapterNumber > 0) {
      final numKey = 'num:${(chapterNumber * 100).round()}';
      if (chapterMarkers.add(numKey)) {
        markersChanged = true;
      }
    }

    notifyListeners();
    await _storage.saveReadHistory(_readHistory);
    if (markersChanged) {
      await _storage.saveReadChaptersMap(_readChaptersMap);
    }
    if (chapterChanged) {
      _sync.scheduleAutoSync();
    }
  }

  /// Returns true if a specific chapter has been opened/read for the given series.
  bool isChapterRead({
    required String source,
    required String seriesId,
    String fallbackTitle = '',
    String chapterId = '',
    String chapterUrl = '',
    double chapterNumber = 0.0,
  }) {
    final key = ReadHistoryItem.makeKey(source, seriesId, fallbackTitle: fallbackTitle);
    final markers = <String>{
      ...?_readChaptersMap[key],
    };
    if (fallbackTitle.trim().isNotEmpty) {
      final normTitle = fallbackTitle.trim().toLowerCase();
      for (final h in _readHistory) {
        if (h.title.trim().toLowerCase() == normTitle) {
          markers.addAll(_readChaptersMap[h.historyKey] ?? const <String>{});
        }
      }
    }
    if (chapterId.trim().isNotEmpty && markers.contains(chapterId.trim())) {
      return true;
    }
    if (chapterUrl.trim().isNotEmpty && markers.contains(chapterUrl.trim())) {
      return true;
    }
    if (chapterNumber > 0 && markers.contains('num:${(chapterNumber * 100).round()}')) {
      return true;
    }
    final lastRead = getLastReadForSeries(source, seriesId, fallbackTitle: fallbackTitle);
    if (lastRead != null) {
      if (lastRead.chapterId.isNotEmpty &&
          (lastRead.chapterId == chapterId || lastRead.chapterId == chapterUrl)) {
        return true;
      }
      if (lastRead.chapterNumber > 0 &&
          chapterNumber > 0 &&
          (lastRead.chapterNumber * 100).round() == (chapterNumber * 100).round()) {
        return true;
      }
    }
    return false;
  }

  Future<void> removeReadHistoryItem(
    String source,
    String seriesId, {
    String fallbackTitle = '',
  }) async {
    final key = ReadHistoryItem.makeKey(source, seriesId, fallbackTitle: fallbackTitle);
    _readHistory.removeWhere((h) => h.historyKey == key);
    _readChaptersMap.remove(key);
    notifyListeners();
    await _storage.saveReadHistory(_readHistory);
    await _storage.saveReadChaptersMap(_readChaptersMap);
    await _storage.markReadHistoryDeleted(key);
    _sync.scheduleAutoSync();
  }

  Future<void> clearReadHistory() async {
    _readHistory.clear();
    _readChaptersMap.clear();
    notifyListeners();
    await _storage.saveReadHistory(_readHistory);
    await _storage.markReadHistoryCleared();
    _sync.scheduleAutoSync();
  }

  void reload() {
    _history = _storage.loadHistory();
    _readHistory = _storage.loadReadHistory();
    _readChaptersMap = _storage.loadReadChaptersMap();
    _totalWatchedSeconds = _storage.loadTotalWatchedSeconds();
    notifyListeners();
  }
}
