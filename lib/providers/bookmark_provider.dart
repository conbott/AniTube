import 'package:flutter/material.dart';
import '../core/models/anime.dart';
import '../core/models/manga.dart';
import '../core/services/google_sync_service.dart';
import '../core/services/storage_service.dart';

class BookmarkProvider with ChangeNotifier {
  final StorageService _storage;
  late final GoogleSyncService _sync;
  List<Anime> _bookmarks = [];
  List<MangaSummary> _mangaBookmarks = [];
  Map<int, int> _seenEpisodes = {};

  BookmarkProvider(this._storage) {
    _sync = GoogleSyncService(_storage);
    _bookmarks = _storage.loadSubscriptions();
    _mangaBookmarks = _storage.loadMangaBookmarks();
    _seenEpisodes = _storage.loadSeenEpisodes();
  }

  List<Anime> get bookmarks => List.unmodifiable(_bookmarks);
  List<MangaSummary> get mangaBookmarks => List.unmodifiable(_mangaBookmarks);
  Map<int, int> get seenEpisodes => Map.unmodifiable(_seenEpisodes);

  bool isBookmarked(int animeId) {
    return _bookmarks.any((a) => a.id == animeId);
  }

  Future<void> toggleBookmark(Anime anime) async {
    final index = _bookmarks.indexWhere((a) => a.id == anime.id);
    final bool removed = index >= 0;
    if (removed) {
      _bookmarks.removeAt(index);
    } else {
      _bookmarks.insert(0, anime);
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
        _bookmarks.add(a);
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
      _mangaBookmarks.insert(0, manga);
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
      final key = StorageService.mangaBookmarkKey(m.source, m.id, fallbackTitle: m.title);
      if (existingKeys.add(key)) {
        _mangaBookmarks.add(m);
        addedItems.add(m);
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

  void reload() {
    _bookmarks = _storage.loadSubscriptions();
    _mangaBookmarks = _storage.loadMangaBookmarks();
    _seenEpisodes = _storage.loadSeenEpisodes();
    notifyListeners();
  }
}
