import 'package:flutter/material.dart';
import '../core/models/anime.dart';
import '../core/models/manga.dart';
import '../core/services/google_sync_service.dart';
import '../core/services/mangaball_service.dart';
import '../core/services/mangadex_service.dart';
import '../core/services/mangakatana_service.dart';
import '../core/services/os_notification_service.dart';
import '../core/services/storage_service.dart';
import '../core/services/xcomic_service.dart';
import '../core/utils/text_encoding_helper.dart';
import 'history_provider.dart';

typedef MangaLatestChapterFetcher =
    Future<({String latestChapter, double chapterNumber, String? chapterDate})?>
        Function(MangaSummary manga);

class BookmarkProvider with ChangeNotifier {
  final StorageService _storage;
  late final GoogleSyncService _sync;
  List<Anime> _bookmarks = [];
  List<MangaSummary> _mangaBookmarks = [];
  Map<int, int> _seenEpisodes = {};
  Map<String, MangaUpdateState> _mangaUpdateStates = {};
  bool _isCheckingMangaUpdates = false;
  DateTime? _lastMangaCheckAt;

  BookmarkProvider(this._storage) {
    _sync = GoogleSyncService(_storage);
    _bookmarks = _storage.loadSubscriptions();
    _mangaBookmarks = _storage.loadMangaBookmarks();
    _seenEpisodes = _storage.loadSeenEpisodes();
    _mangaUpdateStates = _storage.loadMangaUpdateStates();
  }

  List<Anime> get bookmarks => List.unmodifiable(_bookmarks);
  List<MangaSummary> get mangaBookmarks => List.unmodifiable(_mangaBookmarks);
  Map<int, int> get seenEpisodes => Map.unmodifiable(_seenEpisodes);
  Map<String, MangaUpdateState> get mangaUpdateStates =>
      Map.unmodifiable(_mangaUpdateStates);
  bool get isCheckingMangaUpdates => _isCheckingMangaUpdates;

  static String _mangaKey(MangaSummary m) =>
      StorageService.mangaBookmarkKey(m.source, m.id, fallbackTitle: m.title);

  static Anime _cleanAnime(Anime a) {
    final t = repairMojibake(a.title);
    final e = repairMojibake(a.englishTitle);
    final n = repairMojibake(a.nativeTitle);
    if (t == a.title && e == a.englishTitle && n == a.nativeTitle) return a;
    return a.copyWith(title: t, englishTitle: e, nativeTitle: n);
  }

  static MangaSummary _cleanManga(MangaSummary m) {
    final t = repairMojibake(m.title);
    final lc = repairMojibake(m.latestChapter);
    if (t == m.title && lc == m.latestChapter) return m;
    return m.copyWith(title: t, latestChapter: lc);
  }

  bool isBookmarked(int animeId) {
    return _bookmarks.any((a) => a.id == animeId);
  }

  Future<void> toggleBookmark(Anime anime) async {
    final index = _bookmarks.indexWhere((a) => a.id == anime.id);
    final bool removed = index >= 0;
    if (removed) {
      _bookmarks.removeAt(index);
    } else {
      _bookmarks.insert(0, _cleanAnime(anime));
    }
    notifyListeners();
    await _storage.saveSubscriptions(_bookmarks);
    if (removed) {
      await _storage.markSubscriptionDeleted(anime.id);
    } else {
      await _storage.markSubscriptionAdded(anime.id);
    }
    _sync.scheduleAutoSync();
  }

  Future<void> removeBookmark(int animeId) async {
    _bookmarks.removeWhere((a) => a.id == animeId);
    notifyListeners();
    await _storage.saveSubscriptions(_bookmarks);
    await _storage.markSubscriptionDeleted(animeId);
    _sync.scheduleAutoSync();
  }

  Future<int> importAnimeBookmarks(List<Anime> incoming) async {
    final existingIds = _bookmarks.map((a) => a.id).toSet();
    final addedIds = <int>[];
    for (final a in incoming) {
      if (existingIds.add(a.id)) {
        _bookmarks.add(_cleanAnime(a));
        addedIds.add(a.id);
      }
    }
    if (addedIds.isNotEmpty) {
      notifyListeners();
      await _storage.saveSubscriptions(_bookmarks);
      for (final id in addedIds) {
        await _storage.markSubscriptionAdded(id);
      }
      _sync.scheduleAutoSync();
    }
    return addedIds.length;
  }

  // --- Manga Bookmarks ---
  bool isMangaBookmarked(String mangaId, {String? source}) {
    return _mangaBookmarks.any((m) => m.id == mangaId && (source == null || m.source == source));
  }

  Future<void> toggleMangaBookmark(MangaSummary manga) async {
    final index = _mangaBookmarks.indexWhere((m) => m.id == manga.id && m.source == manga.source);
    final bool removed = index >= 0;
    if (removed) {
      _mangaBookmarks.removeAt(index);
    } else {
      _mangaBookmarks.insert(0, _cleanManga(manga));
    }
    notifyListeners();
    await _storage.saveMangaBookmarks(_mangaBookmarks);
    if (removed) {
      await _storage.markMangaBookmarkDeleted(
        manga.source,
        manga.id,
        fallbackTitle: manga.title,
      );
    } else {
      await _storage.markMangaBookmarkAdded(
        manga.source,
        manga.id,
        fallbackTitle: manga.title,
      );
    }
    _sync.scheduleAutoSync();
  }

  Future<int> importMangaBookmarks(List<MangaSummary> incoming) async {
    final existingKeys = _mangaBookmarks
        .map((m) => StorageService.mangaBookmarkKey(m.source, m.id, fallbackTitle: m.title))
        .toSet();
    final addedItems = <MangaSummary>[];
    for (final m in incoming) {
      final cleaned = _cleanManga(m);
      final key = StorageService.mangaBookmarkKey(
        cleaned.source,
        cleaned.id,
        fallbackTitle: cleaned.title,
      );
      if (existingKeys.add(key)) {
        _mangaBookmarks.add(cleaned);
        addedItems.add(cleaned);
      }
    }
    if (addedItems.isNotEmpty) {
      notifyListeners();
      await _storage.saveMangaBookmarks(_mangaBookmarks);
      for (final m in addedItems) {
        await _storage.markMangaBookmarkAdded(
          m.source,
          m.id,
          fallbackTitle: m.title,
        );
      }
      _sync.scheduleAutoSync();
    }
    return addedItems.length;
  }

  /// Batch-updates cover images for followed manga imported without artwork.
  Future<void> updateMangaBookmarkCovers(Map<String, String> resolvedCovers) async {
    if (resolvedCovers.isEmpty) return;
    final updatedItems = <MangaSummary>[];
    for (int i = 0; i < _mangaBookmarks.length; i++) {
      final m = _mangaBookmarks[i];
      if (m.coverImage.trim().isNotEmpty) continue;
      final nextCover = resolvedCovers['${m.source}:${m.id}'];
      if (nextCover == null || nextCover.trim().isEmpty) continue;
      _mangaBookmarks[i] = m.copyWith(coverImage: nextCover.trim());
      updatedItems.add(_mangaBookmarks[i]);
    }
    if (updatedItems.isNotEmpty) {
      notifyListeners();
      await _storage.saveMangaBookmarks(_mangaBookmarks);
      for (final m in updatedItems) {
        await _storage.markMangaBookmarkAdded(
          m.source,
          m.id,
          fallbackTitle: m.title,
        );
      }
      _sync.scheduleAutoSync();
    }
  }

  // --- Episode Notifications for Subscriptions ---
  bool isEpisodeUnseen(AiringEpisodeItem item) {
    if (!isBookmarked(item.anime.id)) return false;
    final lastSeen = _seenEpisodes[item.anime.id] ?? 0;
    return item.episode > lastSeen;
  }

  int countUnreadEpisodes(List<AiringEpisodeItem> recentEpisodes) {
    final subIds = _bookmarks.map((a) => a.id).toSet();
    return recentEpisodes.where((ep) => subIds.contains(ep.anime.id) && ep.episode > (_seenEpisodes[ep.anime.id] ?? 0)).length;
  }

  Future<void> markEpisodeSeen(int animeId, int episode) async {
    final current = _seenEpisodes[animeId] ?? 0;
    if (episode > current) {
      _seenEpisodes[animeId] = episode;
      notifyListeners();
      await _storage.saveSeenEpisodes(_seenEpisodes);
    }
  }

  Future<void> markAllEpisodesSeen(List<AiringEpisodeItem> recentEpisodes) async {
    final subIds = _bookmarks.map((a) => a.id).toSet();
    bool changed = false;
    for (final ep in recentEpisodes) {
      if (subIds.contains(ep.anime.id) && ep.episode > (_seenEpisodes[ep.anime.id] ?? 0)) {
        _seenEpisodes[ep.anime.id] = ep.episode;
        changed = true;
      }
    }
    if (changed) {
      notifyListeners();
      await _storage.saveSeenEpisodes(_seenEpisodes);
    }
  }

  // --- Manga New-Chapter Tracker & Notifications ---
  MangaUpdateState? getMangaUpdateState(MangaSummary manga) {
    return _mangaUpdateStates[_mangaKey(manga)];
  }

  bool hasNewMangaChapter(MangaSummary manga) {
    return _mangaUpdateStates[_mangaKey(manga)]?.hasNewChapter ?? false;
  }

  int get unreadMangaCount {
    int count = 0;
    for (final m in _mangaBookmarks) {
      if (_mangaUpdateStates[_mangaKey(m)]?.hasNewChapter == true) {
        count++;
      }
    }
    return count;
  }

  List<MangaSummary> get updatedFollowedManga {
    final list = _mangaBookmarks
        .where((m) => _mangaUpdateStates[_mangaKey(m)]?.hasNewChapter == true)
        .toList();
    list.sort((a, b) {
      final sa = _mangaUpdateStates[_mangaKey(a)];
      final sb = _mangaUpdateStates[_mangaKey(b)];
      final da = sa?.latestChapterDate ?? a.updatedAt ?? '';
      final db = sb?.latestChapterDate ?? b.updatedAt ?? '';
      if (da.isNotEmpty && db.isNotEmpty && da != db) {
        return db.compareTo(da);
      }
      if (da.isNotEmpty != db.isNotEmpty) {
        return da.isNotEmpty ? -1 : 1;
      }
      return a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });
    return list;
  }

  /// Records the latest available chapter for a followed manga (reusing data
  /// already loaded by MangaDetailScreen or background checks).
  Future<bool> recordMangaLatestChapter(
    MangaSummary manga, {
    required String latestChapter,
    double? chapterNumber,
    String? chapterDate,
    double? lastReadChapter,
    bool notify = false,
    OsNotificationService? notifications,
    bool notificationsEnabled = true,
  }) async {
    final key = _mangaKey(manga);
    final parsedNum = (chapterNumber != null && chapterNumber > 0)
        ? chapterNumber
        : MangaUpdateState.parseChapterNumber(latestChapter);
    if (parsedNum <= 0) return false;

    final prev = _mangaUpdateStates[key] ?? MangaUpdateState(key: key);
    final effectiveLatestNum =
        parsedNum >= prev.latestChapterNumber ? parsedNum : prev.latestChapterNumber;
    final effectiveLatestLabel = parsedNum >= prev.latestChapterNumber
        ? (latestChapter.trim().isNotEmpty
            ? latestChapter.trim()
            : 'Ch. ${MangaUpdateState.formatChapterNumber(parsedNum)}')
        : prev.latestChapter;
    final effectiveRead = (lastReadChapter != null && lastReadChapter > prev.lastReadChapter)
        ? lastReadChapter
        : prev.lastReadChapter;
    final effectiveDate = (chapterDate != null && chapterDate.trim().isNotEmpty)
        ? chapterDate.trim()
        : prev.latestChapterDate;

    final shouldNotify = notify &&
        effectiveLatestNum > effectiveRead &&
        effectiveLatestNum > prev.lastNotifiedChapter;

    var nextState = prev.copyWith(
      key: key,
      latestChapter: effectiveLatestLabel,
      latestChapterNumber: effectiveLatestNum,
      latestChapterDate: effectiveDate,
      lastReadChapter: effectiveRead,
      lastCheckedAt: DateTime.now().toUtc().toIso8601String(),
    );

    if (shouldNotify && notifications != null && notificationsEnabled) {
      await notifications.notifyNewMangaChapters(
        [
          MangaUpdateAlert(
            seriesKey: key,
            title: manga.title,
            chapterLabel: effectiveLatestLabel,
            chapterNumber: effectiveLatestNum,
            chapterDate: effectiveDate,
          ),
        ],
        enabled: notificationsEnabled,
      );
      nextState = nextState.copyWith(lastNotifiedChapter: effectiveLatestNum);
    }

    _mangaUpdateStates[key] = nextState;

    // Keep card summary label fresh when a newer chapter is discovered.
    final idx = _mangaBookmarks.indexWhere((m) => _mangaKey(m) == key);
    if (idx >= 0 && parsedNum >= prev.latestChapterNumber) {
      final cur = _mangaBookmarks[idx];
      if (cur.latestChapter != effectiveLatestLabel ||
          (effectiveDate != null && cur.updatedAt != effectiveDate)) {
        _mangaBookmarks[idx] = cur.copyWith(
          latestChapter: effectiveLatestLabel,
          updatedAt: effectiveDate ?? cur.updatedAt,
        );
        await _storage.saveMangaBookmarks(_mangaBookmarks);
      }
    }

    notifyListeners();
    await _storage.saveMangaUpdateStates(_mangaUpdateStates);
    return nextState.hasNewChapter;
  }

  /// Syncs a followed manga's `lastReadChapter` when the user reads a chapter.
  Future<void> recordMangaLastReadChapter(
    MangaSummary manga,
    double chapterNumber,
  ) async {
    if (chapterNumber <= 0) return;
    final key = _mangaKey(manga);
    final prev = _mangaUpdateStates[key] ?? MangaUpdateState(key: key);
    if (chapterNumber <= prev.lastReadChapter) return;
    _mangaUpdateStates[key] = prev.copyWith(lastReadChapter: chapterNumber);
    notifyListeners();
    await _storage.saveMangaUpdateStates(_mangaUpdateStates);
  }

  Future<void> markMangaCaughtUp(MangaSummary manga) async {
    final key = _mangaKey(manga);
    final prev = _mangaUpdateStates[key];
    if (prev == null || !prev.hasNewChapter) return;
    _mangaUpdateStates[key] = prev.copyWith(
      lastReadChapter: prev.latestChapterNumber,
      lastNotifiedChapter: prev.latestChapterNumber > prev.lastNotifiedChapter
          ? prev.latestChapterNumber
          : prev.lastNotifiedChapter,
    );
    notifyListeners();
    await _storage.saveMangaUpdateStates(_mangaUpdateStates);
  }

  Future<void> markAllMangaRead() async {
    bool changed = false;
    for (final m in _mangaBookmarks) {
      final key = _mangaKey(m);
      final prev = _mangaUpdateStates[key];
      if (prev != null && prev.hasNewChapter) {
        _mangaUpdateStates[key] = prev.copyWith(
          lastReadChapter: prev.latestChapterNumber,
          lastNotifiedChapter: prev.latestChapterNumber > prev.lastNotifiedChapter
              ? prev.latestChapterNumber
              : prev.lastNotifiedChapter,
        );
        changed = true;
      }
    }
    if (changed) {
      notifyListeners();
      await _storage.saveMangaUpdateStates(_mangaUpdateStates);
    }
  }

  /// Polite, throttled check of all followed manga for new chapters.
  ///
  /// - Batches MangaDex IDs via `MangaDexService.fetchBatchLatestChapters`.
  /// - Caps non-MangaDex external checks at [maxConcurrency] (default 3).
  /// - Syncs `lastReadChapter` from [historyProvider] so already-read chapters
  ///   do not trigger false unread badges or alerts.
  /// - Dispatches OS notifications for chapters newer than both
  ///   `lastReadChapter` and `lastNotifiedChapter`.
  Future<int> checkFollowedMangaForUpdates({
    MangaDexService? mangaDexService,
    MangaKatanaService? mangaKatanaService,
    MangaBallService? mangaBallService,
    XComicService? xcomicService,
    HistoryProvider? historyProvider,
    OsNotificationService? notifications,
    bool notificationsEnabled = true,
    bool force = false,
    int maxConcurrency = 3,
    MangaLatestChapterFetcher? customFetcher,
  }) async {
    if (_isCheckingMangaUpdates || _mangaBookmarks.isEmpty) return 0;
    if (!force &&
        _lastMangaCheckAt != null &&
        DateTime.now().difference(_lastMangaCheckAt!) < const Duration(minutes: 10)) {
      return unreadMangaCount;
    }

    _isCheckingMangaUpdates = true;
    notifyListeners();

    final alerts = <MangaUpdateAlert>[];
    final alertKeys = <String, double>{};
    bool stateChanged = false;
    bool bookmarksChanged = false;
    final nowIso = DateTime.now().toUtc().toIso8601String();

    void applyUpdate(
      MangaSummary manga, {
      required String latestLabel,
      required double latestNum,
      String? latestDate,
    }) {
      if (latestNum <= 0) return;
      final key = _mangaKey(manga);
      final prev = _mangaUpdateStates[key] ?? MangaUpdateState(key: key);

      double readNum = prev.lastReadChapter;
      final rh = historyProvider?.getLastReadForSeries(
        manga.source,
        manga.id,
        fallbackTitle: manga.title,
      );
      if (rh != null && rh.chapterNumber > readNum) {
        readNum = rh.chapterNumber;
      }

      final effectiveNum =
          latestNum >= prev.latestChapterNumber ? latestNum : prev.latestChapterNumber;
      final effectiveLabel = latestNum >= prev.latestChapterNumber
          ? (latestLabel.trim().isNotEmpty
              ? latestLabel.trim()
              : 'Ch. ${MangaUpdateState.formatChapterNumber(latestNum)}')
          : prev.latestChapter;
      final effectiveDate = (latestDate != null && latestDate.trim().isNotEmpty)
          ? latestDate.trim()
          : prev.latestChapterDate;

      final nextState = prev.copyWith(
        key: key,
        latestChapter: effectiveLabel,
        latestChapterNumber: effectiveNum,
        latestChapterDate: effectiveDate,
        lastReadChapter: readNum,
        lastCheckedAt: nowIso,
      );
      _mangaUpdateStates[key] = nextState;
      stateChanged = true;

      if (effectiveNum > readNum && effectiveNum > prev.lastNotifiedChapter) {
        alerts.add(MangaUpdateAlert(
          seriesKey: key,
          title: manga.title,
          chapterLabel: effectiveLabel,
          chapterNumber: effectiveNum,
          chapterDate: effectiveDate,
        ));
        alertKeys[key] = effectiveNum;
      }

      final idx = _mangaBookmarks.indexWhere((m) => _mangaKey(m) == key);
      if (idx >= 0 && latestNum >= prev.latestChapterNumber) {
        final cur = _mangaBookmarks[idx];
        if (cur.latestChapter != effectiveLabel ||
            (effectiveDate != null && cur.updatedAt != effectiveDate)) {
          _mangaBookmarks[idx] = cur.copyWith(
            latestChapter: effectiveLabel,
            updatedAt: effectiveDate ?? cur.updatedAt,
          );
          bookmarksChanged = true;
        }
      }
    }

    try {
      final targets = List<MangaSummary>.from(_mangaBookmarks);

      if (customFetcher != null) {
        final cap = maxConcurrency.clamp(1, 3);
        for (int i = 0; i < targets.length; i += cap) {
          final chunk = targets.sublist(i, (i + cap).clamp(0, targets.length));
          await Future.wait(chunk.map((m) async {
            try {
              final res = await customFetcher(m);
              if (res != null && res.chapterNumber > 0) {
                applyUpdate(
                  m,
                  latestLabel: res.latestChapter,
                  latestNum: res.chapterNumber,
                  latestDate: res.chapterDate,
                );
              }
            } catch (_) {}
          }));
        }
      } else {
        final mdSvc = mangaDexService ?? MangaDexService();
        final mkSvc = mangaKatanaService ?? MangaKatanaService();
        final mbSvc = mangaBallService ?? MangaBallService();
        final xcSvc = xcomicService ?? XComicService();

        // 1. Batch MangaDex bookmarks in a single grouped `/manga?ids[]=...` lookup.
        final mdTargets = <MangaSummary>[];
        final otherTargets = <MangaSummary>[];
        for (final m in targets) {
          if (m.source == 'mangadex' || m.effectiveSourceIds.containsKey('mangadex')) {
            mdTargets.add(m);
          } else if (m.source == 'mangakatana' ||
              m.source == 'mangaball' ||
              m.source == 'xcomic') {
            otherTargets.add(m);
          }
        }

        if (mdTargets.isNotEmpty) {
          final idToManga = <String, List<MangaSummary>>{};
          for (final m in mdTargets) {
            final mdId = (m.effectiveSourceIds['mangadex'] ?? m.id).trim();
            if (mdId.isNotEmpty) {
              idToManga.putIfAbsent(mdId, () => []).add(m);
            }
          }
          try {
            final batch = await mdSvc.fetchBatchLatestChapters(idToManga.keys.toList());
            batch.forEach((mdId, info) {
              for (final m in idToManga[mdId] ?? const <MangaSummary>[]) {
                applyUpdate(
                  m,
                  latestLabel: info.latestChapter,
                  latestNum: info.chapterNumber,
                  latestDate: info.updatedAt,
                );
              }
            });
          } catch (_) {}
        }

        // 2. Politely check non-MangaDex sources with concurrency cap (2–3).
        final cap = maxConcurrency.clamp(1, 3);
        for (int i = 0; i < otherTargets.length; i += cap) {
          final chunk = otherTargets.sublist(i, (i + cap).clamp(0, otherTargets.length));
          await Future.wait(chunk.map((m) async {
            try {
              final detail = switch (m.source) {
                'mangakatana' => await mkSvc.getMangaDetail(m),
                'mangaball' => await mbSvc.getMangaDetail(m),
                'xcomic' => await xcSvc.getMangaDetail(m),
                _ => null,
              };
              if (detail == null || detail.chapters.isEmpty) return;
              final best = detail.chapters.reduce((a, b) {
                final na = a.chapterNumber > 0
                    ? a.chapterNumber
                    : MangaUpdateState.parseChapterNumber(a.title);
                final nb = b.chapterNumber > 0
                    ? b.chapterNumber
                    : MangaUpdateState.parseChapterNumber(b.title);
                return nb > na ? b : a;
              });
              final chNum = best.chapterNumber > 0
                  ? best.chapterNumber
                  : MangaUpdateState.parseChapterNumber(best.title);
              if (chNum > 0) {
                applyUpdate(
                  m,
                  latestLabel: 'Ch. ${MangaUpdateState.formatChapterNumber(chNum)}',
                  latestNum: chNum,
                  latestDate: best.uploadDate,
                );
              }
            } catch (_) {}
          }));
        }
      }

      if (alerts.isNotEmpty && notifications != null && notificationsEnabled) {
        await notifications.notifyNewMangaChapters(
          alerts,
          enabled: notificationsEnabled,
        );
        alertKeys.forEach((key, chNum) {
          final prev = _mangaUpdateStates[key];
          if (prev != null && chNum > prev.lastNotifiedChapter) {
            _mangaUpdateStates[key] = prev.copyWith(lastNotifiedChapter: chNum);
            stateChanged = true;
          }
        });
      }

      if (stateChanged) {
        await _storage.saveMangaUpdateStates(_mangaUpdateStates);
      }
      if (bookmarksChanged) {
        await _storage.saveMangaBookmarks(_mangaBookmarks);
      }
      _lastMangaCheckAt = DateTime.now();
    } finally {
      _isCheckingMangaUpdates = false;
      notifyListeners();
    }

    return alerts.length;
  }

  void reload() {
    _bookmarks = _storage.loadSubscriptions();
    _mangaBookmarks = _storage.loadMangaBookmarks();
    _seenEpisodes = _storage.loadSeenEpisodes();
    _mangaUpdateStates = _storage.loadMangaUpdateStates();
    notifyListeners();
  }
}
