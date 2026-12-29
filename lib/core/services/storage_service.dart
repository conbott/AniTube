import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/anime.dart';
import '../models/manga.dart';
import '../models/read_history.dart';
import '../models/watch_history.dart';
import '../models/user_profile.dart';
import '../models/downloaded_episode.dart';
import '../models/downloaded_epub.dart';
import '../utils/text_encoding_helper.dart';

class StorageService {
  static const String _keySubscriptions = 'anitube_subscriptions';
  static const String _keyMangaBookmarks = 'anitube_manga_bookmarks';
  static const String _keySeenEpisodes = 'anitube_seen_episodes';
  static const String _keyHistory = 'anitube_history';
  static const String _keyReadHistory = 'anitube_read_history';
  static const String _keyReadChaptersMap = 'anitube_read_chapters_map';
  static const String _keyProfile = 'anitube_profile';
  static const String _keyDownloads = 'anitube_downloads';
  static const String _keyDownloadedEpubs = 'anitube_downloaded_epubs';
  static const String _keyCustomEpubDownloadDir = 'anitube_custom_epub_download_dir';
  static const String _keyCachedDefaultMovies = 'anitube_cached_default_movies';
  static const String _keyTotalWatchSeconds = 'anitube_total_watch_seconds';
  static const String _keyDeletedHistory = 'anitube_deleted_history';
  static const String _keyHistoryClearedAt = 'anitube_history_cleared_at';
  static const String _keyDeletedReadHistory = 'anitube_deleted_read_history';
  static const String _keyReadHistoryClearedAt = 'anitube_read_history_cleared_at';
  static const String _keySubscriptionUpdatedAt = 'anitube_sub_updated_at';
  static const String _keyDeletedSubscriptions = 'anitube_deleted_subscriptions';
  static const String _keyMangaBookmarkUpdatedAt = 'anitube_manga_bookmark_updated_at';
  static const String _keyDeletedMangaBookmarks = 'anitube_deleted_manga_bookmarks';
  static const String _keyMangaUpdateStates = 'anitube_manga_update_states';
  static const String _keyLastSyncedCloudSignature = 'anitube_last_synced_cloud_sig';
  static const String _keyLastSyncedAccountId = 'anitube_last_synced_account_id';

  static final DateTime _epochUtc = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  static DateTime? _parseUtc(dynamic raw) {
    if (raw == null) return null;
    return DateTime.tryParse(raw.toString())?.toUtc();
  }

  static String mangaBookmarkKey(
    String source,
    String id, {
    String fallbackTitle = '',
  }) {
    final s = source.trim().toLowerCase();
    final cleanId = id.trim().isNotEmpty
        ? id.trim()
        : fallbackTitle.trim().toLowerCase();
    return '$s:$cleanId';
  }

  final SharedPreferences _prefs;

  StorageService(this._prefs);

  static Future<StorageService> init() async {
    final prefs = await SharedPreferences.getInstance();
    return StorageService(prefs);
  }

  // --- Subscriptions (Bookmarks) ---
  static Anime _repairAnimeTitles(Anime a) {
    final t = repairMojibake(a.title);
    final e = repairMojibake(a.englishTitle);
    final n = repairMojibake(a.nativeTitle);
    if (t == a.title && e == a.englishTitle && n == a.nativeTitle) return a;
    return a.copyWith(title: t, englishTitle: e, nativeTitle: n);
  }

  static MangaSummary _repairMangaSummaryTitles(MangaSummary m) {
    final t = repairMojibake(m.title);
    final lc = repairMojibake(m.latestChapter);
    final alts = m.altTitles.map(repairMojibake).toList();
    if (t == m.title && lc == m.latestChapter && _listsEqual(alts, m.altTitles)) {
      return m;
    }
    return m.copyWith(title: t, latestChapter: lc, altTitles: alts);
  }

  static bool _listsEqual(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  List<Anime> loadSubscriptions() {
    final raw = _prefs.getStringList(_keySubscriptions) ?? [];
    return raw
        .map((item) {
          try {
            return _repairAnimeTitles(
              Anime.fromJson(jsonDecode(item) as Map<String, dynamic>),
            );
          } catch (_) {
            return null;
          }
        })
        .whereType<Anime>()
        .toList();
  }

  Future<void> saveSubscriptions(List<Anime> list) async {
    final raw = list.map((a) => jsonEncode(_repairAnimeTitles(a).toJson())).toList();
    await _prefs.setStringList(_keySubscriptions, raw);
  }

  // --- Manga Bookmarks ---
  List<MangaSummary> loadMangaBookmarks() {
    final raw = _prefs.getStringList(_keyMangaBookmarks) ?? [];
    return raw
        .map((item) {
          try {
            return _repairMangaSummaryTitles(
              MangaSummary.fromJson(jsonDecode(item) as Map<String, dynamic>),
            );
          } catch (_) {
            return null;
          }
        })
        .whereType<MangaSummary>()
        .toList();
  }

  Future<void> saveMangaBookmarks(List<MangaSummary> list) async {
    final raw =
        list.map((m) => jsonEncode(_repairMangaSummaryTitles(m).toJson())).toList();
    await _prefs.setStringList(_keyMangaBookmarks, raw);
  }

  // --- Per-Followed-Manga Update Tracker ---
  Map<String, MangaUpdateState> loadMangaUpdateStates() {
    final raw = _prefs.getString(_keyMangaUpdateStates);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final out = <String, MangaUpdateState>{};
      decoded.forEach((k, v) {
        if (k.isNotEmpty && v is Map<String, dynamic>) {
          out[k] = MangaUpdateState.fromJson({...v, 'key': k});
        }
      });
      return out;
    } catch (_) {
      return {};
    }
  }

  Future<void> saveMangaUpdateStates(Map<String, MangaUpdateState> map) async {
    if (map.isEmpty) {
      await _prefs.remove(_keyMangaUpdateStates);
      return;
    }
    final encoded = <String, dynamic>{};
    map.forEach((k, v) {
      if (k.isNotEmpty) encoded[k] = v.toJson();
    });
    await _prefs.setString(_keyMangaUpdateStates, jsonEncode(encoded));
  }

  Map<int, DateTime> _loadIntDateMap(String key) {
    final raw = _prefs.getString(key);
    if (raw == null || raw.isEmpty) return {};
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final out = <int, DateTime>{};
      map.forEach((k, v) {
        final id = int.tryParse(k);
        final dt = _parseUtc(v);
        if (id != null && dt != null) out[id] = dt;
      });
      return out;
    } catch (_) {
      return {};
    }
  }

  Future<void> _saveIntDateMap(String key, Map<int, DateTime> map) async {
    if (map.isEmpty) {
      await _prefs.remove(key);
    } else {
      await _prefs.setString(
        key,
        jsonEncode(map.map((k, v) => MapEntry('$k', v.toUtc().toIso8601String()))),
      );
    }
  }

  Map<String, DateTime> _loadStringDateMap(String key) {
    final raw = _prefs.getString(key);
    if (raw == null || raw.isEmpty) return {};
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final out = <String, DateTime>{};
      map.forEach((k, v) {
        final dt = _parseUtc(v);
        if (k.isNotEmpty && dt != null) out[k] = dt;
      });
      return out;
    } catch (_) {
      return {};
    }
  }

  Future<void> _saveStringDateMap(String key, Map<String, DateTime> map) async {
    if (map.isEmpty) {
      await _prefs.remove(key);
    } else {
      await _prefs.setString(
        key,
        jsonEncode(map.map((k, v) => MapEntry(k, v.toUtc().toIso8601String()))),
      );
    }
  }

  Map<int, DateTime> loadSubscriptionUpdatedAt() =>
      _loadIntDateMap(_keySubscriptionUpdatedAt);

  Future<void> saveSubscriptionUpdatedAt(Map<int, DateTime> map) =>
      _saveIntDateMap(_keySubscriptionUpdatedAt, map);

  Map<int, DateTime> loadDeletedSubscriptions() =>
      _loadIntDateMap(_keyDeletedSubscriptions);

  Future<void> saveDeletedSubscriptions(Map<int, DateTime> map) =>
      _saveIntDateMap(_keyDeletedSubscriptions, map);

  Future<void> markSubscriptionAdded(int animeId, {DateTime? at}) async {
    final ts = (at ?? DateTime.now()).toUtc();
    final updated = loadSubscriptionUpdatedAt();
    updated[animeId] = ts;
    await saveSubscriptionUpdatedAt(updated);
    final deleted = loadDeletedSubscriptions();
    final prevDel = deleted[animeId];
    if (prevDel != null && !prevDel.isAfter(ts)) {
      deleted.remove(animeId);
      await saveDeletedSubscriptions(deleted);
    }
  }

  Future<void> markSubscriptionDeleted(int animeId, {DateTime? at}) async {
    final ts = (at ?? DateTime.now()).toUtc();
    final deleted = loadDeletedSubscriptions();
    deleted[animeId] = ts;
    await saveDeletedSubscriptions(deleted);
    final updated = loadSubscriptionUpdatedAt();
    final prevUpd = updated[animeId];
    if (prevUpd != null && !prevUpd.isAfter(ts)) {
      updated.remove(animeId);
      await saveSubscriptionUpdatedAt(updated);
    }
  }

  Map<String, DateTime> loadMangaBookmarkUpdatedAt() =>
      _loadStringDateMap(_keyMangaBookmarkUpdatedAt);

  Future<void> saveMangaBookmarkUpdatedAt(Map<String, DateTime> map) =>
      _saveStringDateMap(_keyMangaBookmarkUpdatedAt, map);

  Map<String, DateTime> loadDeletedMangaBookmarks() =>
      _loadStringDateMap(_keyDeletedMangaBookmarks);

  Future<void> saveDeletedMangaBookmarks(Map<String, DateTime> map) =>
      _saveStringDateMap(_keyDeletedMangaBookmarks, map);

  Future<void> markMangaBookmarkAdded(
    String source,
    String id, {
    String fallbackTitle = '',
    DateTime? at,
  }) async {
    final key = mangaBookmarkKey(source, id, fallbackTitle: fallbackTitle);
    if (key == ':') return;
    final ts = (at ?? DateTime.now()).toUtc();
    final updated = loadMangaBookmarkUpdatedAt();
    updated[key] = ts;
    await saveMangaBookmarkUpdatedAt(updated);
    final deleted = loadDeletedMangaBookmarks();
    final prevDel = deleted[key];
    if (prevDel != null && !prevDel.isAfter(ts)) {
      deleted.remove(key);
      await saveDeletedMangaBookmarks(deleted);
    }
  }

  Future<void> markMangaBookmarkDeleted(
    String source,
    String id, {
    String fallbackTitle = '',
    DateTime? at,
  }) async {
    final key = mangaBookmarkKey(source, id, fallbackTitle: fallbackTitle);
    if (key == ':') return;
    final ts = (at ?? DateTime.now()).toUtc();
    final deleted = loadDeletedMangaBookmarks();
    deleted[key] = ts;
    await saveDeletedMangaBookmarks(deleted);
    final updated = loadMangaBookmarkUpdatedAt();
    final prevUpd = updated[key];
    if (prevUpd != null && !prevUpd.isAfter(ts)) {
      updated.remove(key);
      await saveMangaBookmarkUpdatedAt(updated);
    }
  }

  // --- Seen Episodes Notification Tracker ---
  Map<int, int> loadSeenEpisodes() {
    final raw = _prefs.getString(_keySeenEpisodes);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final map = <int, int>{};
      decoded.forEach((k, v) {
        final id = int.tryParse(k);
        if (id != null && v is int) {
          map[id] = v;
        }
      });
      return map;
    } catch (_) {
      return {};
    }
  }

  Future<void> saveSeenEpisodes(Map<int, int> map) async {
    final encoded = <String, int>{};
    map.forEach((k, v) => encoded['$k'] = v);
    await _prefs.setString(_keySeenEpisodes, jsonEncode(encoded));
  }

  // --- Watch History ---
  List<WatchHistoryItem> loadHistory() {
    final raw = _prefs.getStringList(_keyHistory) ?? [];
    return raw
        .map((item) {
          try {
            final parsed = WatchHistoryItem.fromJson(
                jsonDecode(item) as Map<String, dynamic>);
            final repaired = repairMojibake(parsed.animeTitle);
            if (repaired == parsed.animeTitle) return parsed;
            return WatchHistoryItem(
              animeId: parsed.animeId,
              malId: parsed.malId,
              animeTitle: repaired,
              animeCover: parsed.animeCover,
              episodeNumber: parsed.episodeNumber,
              episodeId: parsed.episodeId,
              totalEpisodes: parsed.totalEpisodes,
              positionMs: parsed.positionMs,
              durationMs: parsed.durationMs,
              category: parsed.category,
              mediaSlug: parsed.mediaSlug,
              mediaFormat: parsed.mediaFormat,
              updatedAt: parsed.updatedAt,
            );
          } catch (_) {
            return null;
          }
        })
        .whereType<WatchHistoryItem>()
        .toList();
  }

  Future<void> saveHistory(List<WatchHistoryItem> list) async {
    // Keep up to 100 recent entries
    final trimmed = list.take(100).toList();
    final raw = trimmed.map((h) => jsonEncode(h.toJson())).toList();
    await _prefs.setStringList(_keyHistory, raw);
  }

  // --- User Profile & Settings ---
  UserProfile loadProfile() {
    final raw = _prefs.getString(_keyProfile);
    if (raw == null || raw.isEmpty) {
      return UserProfile();
    }
    try {
      return UserProfile.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return UserProfile();
    }
  }

  Future<void> saveProfile(UserProfile profile) async {
    await _prefs.setString(_keyProfile, jsonEncode(profile.toJson()));
  }

  // --- Offline Downloads Metadata ---
  List<DownloadedEpisode> loadDownloads() {
    final raw = _prefs.getStringList(_keyDownloads) ?? [];
    return raw
        .map((item) {
          try {
            return DownloadedEpisode.fromJson(
                jsonDecode(item) as Map<String, dynamic>);
          } catch (_) {
            return null;
          }
        })
        .whereType<DownloadedEpisode>()
        .toList();
  }

  Future<void> saveDownloads(List<DownloadedEpisode> list) async {
    final raw = list.map((d) => jsonEncode(d.toJson())).toList();
    await _prefs.setStringList(_keyDownloads, raw);
  }

  List<DownloadedEpub> loadDownloadedEpubs() {
    final raw = _prefs.getStringList(_keyDownloadedEpubs) ?? [];
    return raw
        .map((item) {
          try {
            return DownloadedEpub.fromJson(
                jsonDecode(item) as Map<String, dynamic>);
          } catch (_) {
            return null;
          }
        })
        .whereType<DownloadedEpub>()
        .toList();
  }

  Future<void> saveDownloadedEpubs(List<DownloadedEpub> list) async {
    final raw = list.map((d) => jsonEncode(d.toJson())).toList();
    await _prefs.setStringList(_keyDownloadedEpubs, raw);
  }

  String? loadCustomEpubDownloadDir() {
    final v = _prefs.getString(_keyCustomEpubDownloadDir)?.trim();
    return (v == null || v.isEmpty) ? null : v;
  }

  Future<void> saveCustomEpubDownloadDir(String? dirPath) async {
    final trimmed = dirPath?.trim() ?? '';
    if (trimmed.isEmpty) {
      await _prefs.remove(_keyCustomEpubDownloadDir);
    } else {
      await _prefs.setString(_keyCustomEpubDownloadDir, trimmed);
    }
  }

  List<Anime> loadCachedDefaultMovies() {
    final raw = _prefs.getStringList(_keyCachedDefaultMovies) ?? const [];
    return raw
        .map((item) {
          try {
            return Anime.fromJson(jsonDecode(item) as Map<String, dynamic>);
          } catch (_) {
            return null;
          }
        })
        .whereType<Anime>()
        .toList();
  }

  Future<void> saveCachedDefaultMovies(List<Anime> movies) async {
    final raw = movies.take(25).map((a) => jsonEncode(a.toJson())).toList();
    await _prefs.setStringList(_keyCachedDefaultMovies, raw);
  }

  // --- Total Watch Time ---
  int loadTotalWatchedSeconds() {
    return _prefs.getInt(_keyTotalWatchSeconds) ?? 0;
  }

  Future<void> saveTotalWatchedSeconds(int seconds) async {
    await _prefs.setInt(_keyTotalWatchSeconds, seconds < 0 ? 0 : seconds);
  }

  Map<int, DateTime> loadDeletedHistory() => _loadIntDateMap(_keyDeletedHistory);

  Future<void> markHistoryDeleted(int animeId, {DateTime? at}) async {
    final deleted = loadDeletedHistory();
    deleted[animeId] = (at ?? DateTime.now()).toUtc();
    await _saveIntDateMap(_keyDeletedHistory, deleted);
  }

  DateTime? loadHistoryClearedAt() => _parseUtc(_prefs.getString(_keyHistoryClearedAt));

  Future<void> markHistoryCleared({DateTime? at}) async {
    await _prefs.setString(
      _keyHistoryClearedAt,
      (at ?? DateTime.now()).toUtc().toIso8601String(),
    );
    await _prefs.remove(_keyDeletedHistory);
  }

  // --- Manga & Novel Read History ---
  List<ReadHistoryItem> loadReadHistory() {
    final raw = _prefs.getStringList(_keyReadHistory) ?? [];
    return raw
        .map((item) {
          try {
            final parsed = ReadHistoryItem.fromJson(
                jsonDecode(item) as Map<String, dynamic>);
            final repaired = repairMojibake(parsed.title);
            if (repaired == parsed.title) return parsed;
            return ReadHistoryItem(
              seriesId: parsed.seriesId,
              source: parsed.source,
              type: parsed.type,
              title: repaired,
              coverImage: parsed.coverImage,
              seriesUrl: parsed.seriesUrl,
              chapterId: parsed.chapterId,
              chapterTitle: repairMojibake(parsed.chapterTitle),
              chapterNumber: parsed.chapterNumber,
              chapterIndex: parsed.chapterIndex,
              volumeIndex: parsed.volumeIndex,
              volumeTitle: parsed.volumeTitle,
              pageIndex: parsed.pageIndex,
              totalPages: parsed.totalPages,
              updatedAt: parsed.updatedAt,
            );
          } catch (_) {
            return null;
          }
        })
        .whereType<ReadHistoryItem>()
        .toList();
  }

  Future<void> saveReadHistory(List<ReadHistoryItem> list) async {
    final trimmed = list.take(100).toList();
    final raw = trimmed.map((h) => jsonEncode(h.toJson())).toList();
    await _prefs.setStringList(_keyReadHistory, raw);
  }

  Map<String, DateTime> loadDeletedReadHistory() =>
      _loadStringDateMap(_keyDeletedReadHistory);

  Future<void> markReadHistoryDeleted(String historyKey, {DateTime? at}) async {
    if (historyKey.isEmpty) return;
    final deleted = loadDeletedReadHistory();
    deleted[historyKey] = (at ?? DateTime.now()).toUtc();
    await _saveStringDateMap(_keyDeletedReadHistory, deleted);
  }

  DateTime? loadReadHistoryClearedAt() =>
      _parseUtc(_prefs.getString(_keyReadHistoryClearedAt));

  Future<void> markReadHistoryCleared({DateTime? at}) async {
    await _prefs.setString(
      _keyReadHistoryClearedAt,
      (at ?? DateTime.now()).toUtc().toIso8601String(),
    );
    await _prefs.remove(_keyDeletedReadHistory);
    await _prefs.remove(_keyReadChaptersMap);
  }

  Map<String, Set<String>> loadReadChaptersMap() {
    final raw = _prefs.getString(_keyReadChaptersMap);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final out = <String, Set<String>>{};
      decoded.forEach((k, v) {
        if (k.isNotEmpty && v is List) {
          out[k] = v.map((e) => e.toString()).where((s) => s.isNotEmpty).toSet();
        }
      });
      return out;
    } catch (_) {
      return {};
    }
  }

  Future<void> saveReadChaptersMap(Map<String, Set<String>> map) async {
    if (map.isEmpty) {
      await _prefs.remove(_keyReadChaptersMap);
      return;
    }
    final encoded = <String, List<String>>{};
    map.forEach((k, v) {
      if (k.isNotEmpty && v.isNotEmpty) {
        // Keep bounded to last 500 chapter markers per series
        final list = v.toList();
        encoded[k] = list.length > 500 ? list.sublist(list.length - 500) : list;
      }
    });
    await _prefs.setString(_keyReadChaptersMap, jsonEncode(encoded));
  }

  String? loadLastSyncedCloudSignature() => _prefs.getString(_keyLastSyncedCloudSignature);

  Future<void> saveLastSyncedCloudSignature(String? signature) async {
    if (signature == null || signature.isEmpty) {
      await _prefs.remove(_keyLastSyncedCloudSignature);
    } else {
      await _prefs.setString(_keyLastSyncedCloudSignature, signature);
    }
  }

  /// Normalized lowercase account identifier (email or userId) whose local
  /// synced data currently resides on disk. Intentionally retained across
  /// regular sign-out and cleared only by [clearLocalAccountData].
  String? loadLastSyncedAccountId() {
    final v = _prefs.getString(_keyLastSyncedAccountId)?.trim().toLowerCase();
    return (v == null || v.isEmpty) ? null : v;
  }

  Future<void> saveLastSyncedAccountId(String? accountId) async {
    final normalized = accountId?.trim().toLowerCase() ?? '';
    if (normalized.isEmpty) {
      await _prefs.remove(_keyLastSyncedAccountId);
    } else {
      await _prefs.setString(_keyLastSyncedAccountId, normalized);
    }
  }

  /// Returns `true` when any local synced user data or deletion tombstones exist.
  bool hasLocalUserData() {
    return loadSubscriptions().isNotEmpty ||
        loadMangaBookmarks().isNotEmpty ||
        loadHistory().isNotEmpty ||
        loadReadHistory().isNotEmpty ||
        loadDeletedSubscriptions().isNotEmpty ||
        loadDeletedMangaBookmarks().isNotEmpty ||
        loadDeletedHistory().isNotEmpty ||
        loadDeletedReadHistory().isNotEmpty;
  }

  /// Clears local account-scoped synced data and tombstones without deleting
  /// downloaded video/EPUB files on disk or UI preferences (theme, DoH, etc.).
  Future<void> clearLocalAccountData() async {
    await _prefs.remove(_keySubscriptions);
    await _prefs.remove(_keySubscriptionUpdatedAt);
    await _prefs.remove(_keyDeletedSubscriptions);
    await _prefs.remove(_keyMangaBookmarks);
    await _prefs.remove(_keyMangaBookmarkUpdatedAt);
    await _prefs.remove(_keyDeletedMangaBookmarks);
    await _prefs.remove(_keyMangaUpdateStates);
    await _prefs.remove(_keyHistory);
    await _prefs.remove(_keyDeletedHistory);
    await _prefs.remove(_keyHistoryClearedAt);
    await _prefs.remove(_keyReadHistory);
    await _prefs.remove(_keyDeletedReadHistory);
    await _prefs.remove(_keyReadHistoryClearedAt);
    await _prefs.remove(_keyReadChaptersMap);
    await _prefs.remove(_keySeenEpisodes);
    await _prefs.remove(_keyTotalWatchSeconds);
    await _prefs.remove(_keyLastSyncedCloudSignature);
    await _prefs.remove(_keyLastSyncedAccountId);
  }

  static Map<String, dynamic> _compactAnimeJson(Anime a) => {
        'id': a.id,
        'malId': a.malId,
        'title': a.title,
        'englishTitle': a.englishTitle,
        'nativeTitle': a.nativeTitle,
        'coverImage': a.coverImage,
        if (a.bannerImage != null) 'bannerImage': a.bannerImage,
        'format': a.format,
        'status': a.status,
        'episodes': a.episodes,
        'duration': a.duration,
        'seasonYear': a.seasonYear,
        'season': a.season,
        'averageScore': a.averageScore,
        if (a.malScore != null) 'malScore': a.malScore,
        if (a.externalScoreSource != null) 'externalScoreSource': a.externalScoreSource,
        'isAdult': a.isAdult,
        'genres': a.genres,
        'studios': a.studios,
        if (a.hianimeSlug != null) 'hianimeSlug': a.hianimeSlug,
      };

  static Map<String, dynamic> _canonicalSignaturePayload(Map<String, dynamic> raw) {
    final prof = (raw['profile'] is Map)
        ? Map<String, dynamic>.from(raw['profile'] as Map)
        : const <String, dynamic>{};
    final subs = (raw['subscriptions'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((a) => '${a['id']}:${a['title']}:${a['episodes'] ?? 0}')
        .toList()
      ..sort();
    final manga = (raw['mangaBookmarks'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((m) => '${m['source']}:${m['id']}:${m['title']}')
        .toList()
      ..sort();
    final seen = (raw['seenEpisodes'] is Map)
        ? Map<String, dynamic>.from(raw['seenEpisodes'] as Map)
        : const <String, dynamic>{};
    final seenKeys = seen.keys.toList()..sort();
    final seenNorm = {for (final k in seenKeys) k: seen[k]};

    final watchHist = (raw['history'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((h) {
          final pos = (h['positionMs'] as num? ?? 0).toInt();
          final dur = (h['durationMs'] as num? ?? 0).toInt();
          final completed = dur > 0 && (pos / dur) >= 0.94;
          return '${h['animeId']}:${h['episodeNumber']}:${h['episodeId']}:${pos ~/ 60000}:${completed ? 1 : 0}';
        })
        .toList()
      ..sort();

    final readHist = (raw['readHistory'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((r) => '${r['source']}:${r['seriesId']}:${r['volumeIndex'] ?? 0}:${r['chapterIndex'] ?? 0}:${r['chapterId'] ?? ''}')
        .toList()
      ..sort();

    final deletedH = raw['deletedHistory'] is Map
        ? (raw['deletedHistory'] as Map).keys.map((k) => k.toString()).toList()
        : <String>[];
    deletedH.sort();
    final deletedR = raw['deletedReadHistory'] is Map
        ? (raw['deletedReadHistory'] as Map).keys.map((k) => k.toString()).toList()
        : <String>[];
    deletedR.sort();
    final deletedSubs = raw['deletedSubscriptions'] is Map
        ? (raw['deletedSubscriptions'] as Map).keys.map((k) => k.toString()).toList()
        : <String>[];
    deletedSubs.sort();
    final deletedManga = raw['deletedMangaBookmarks'] is Map
        ? (raw['deletedMangaBookmarks'] as Map).keys.map((k) => k.toString()).toList()
        : <String>[];
    deletedManga.sort();

    return {
      'profile': {
        'username': prof['username'],
        'avatarIndex': prof['avatarIndex'],
        'themeMode': prof['themeMode'],
        'fontSizeScale': prof['fontSizeScale'],
        'autoPlayNext': prof['autoPlayNext'],
        'defaultCategory': prof['defaultCategory'],
        'defaultQuality': prof['defaultQuality'],
        'defaultProvider': prof['defaultProvider'],
        'defaultLiveActionProvider': prof['defaultLiveActionProvider'],
        'defaultSubtitleProvider': prof['defaultSubtitleProvider'],
        'defaultMangaProvider': prof['defaultMangaProvider'],
        'ratingSource': prof['ratingSource'],
        'aiFilter': prof['aiFilter'],
        'useDnsOverHttps': prof['useDnsOverHttps'],
        'showNsfw': prof['showNsfw'],
      },
      'watchBucket': ((raw['totalWatchedSeconds'] as num? ?? 0).toInt()) ~/ 300,
      'subs': subs,
      'deletedSubs': deletedSubs,
      'manga': manga,
      'deletedManga': deletedManga,
      'seen': seenNorm,
      'watchHist': watchHist,
      'readHist': readHist,
      'deletedH': deletedH,
      'clearedH': raw['historyClearedAt'] ?? '',
      'deletedR': deletedR,
      'clearedR': raw['readHistoryClearedAt'] ?? '',
    };
  }

  static String _normUtcIso(dynamic raw) {
    final dt = _parseUtc(raw);
    return dt != null ? dt.toIso8601String() : '';
  }

  static Map<String, dynamic> _exactSignaturePayload(Map<String, dynamic> raw) {
    final prof = (raw['profile'] is Map)
        ? Map<String, dynamic>.from(raw['profile'] as Map)
        : const <String, dynamic>{};

    final subUpdRaw = (raw['subscriptionUpdatedAt'] is Map)
        ? Map<String, dynamic>.from(raw['subscriptionUpdatedAt'] as Map)
        : const <String, dynamic>{};
    final subs = (raw['subscriptions'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((a) {
          final id = '${a['id']}';
          final ts = _normUtcIso(a['updatedAt'] ?? subUpdRaw[id]);
          return '$id:${a['title']}:${a['episodes'] ?? 0}:$ts';
        })
        .toList()
      ..sort();

    final mangaUpdRaw = (raw['mangaBookmarkUpdatedAt'] is Map)
        ? Map<String, dynamic>.from(raw['mangaBookmarkUpdatedAt'] as Map)
        : const <String, dynamic>{};
    final manga = (raw['mangaBookmarks'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((m) {
          final key = mangaBookmarkKey(
            (m['source'] ?? '').toString(),
            (m['id'] ?? '').toString(),
            fallbackTitle: (m['title'] ?? '').toString(),
          );
          final ts = _normUtcIso(m['updatedAt'] ?? mangaUpdRaw[key]);
          return '$key:${m['title']}:${m['coverImage'] ?? ''}:$ts';
        })
        .toList()
      ..sort();

    final seen = (raw['seenEpisodes'] is Map)
        ? Map<String, dynamic>.from(raw['seenEpisodes'] as Map)
        : const <String, dynamic>{};
    final seenKeys = seen.keys.toList()..sort();
    final seenNorm = {for (final k in seenKeys) k: seen[k]};

    final watchHist = (raw['history'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((h) {
          final aid = (h['animeId'] as num? ?? 0).toInt();
          final slug = (h['mediaSlug'] ?? '').toString().trim();
          final key = aid != 0 ? '$aid' : slug;
          final ts = _normUtcIso(h['updatedAt']);
          return '$key:${h['episodeNumber']}:${h['episodeId']}:${h['positionMs'] ?? 0}:${h['durationMs'] ?? 0}:$ts';
        })
        .toList()
      ..sort();

    final readHist = (raw['readHistory'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((r) {
          final key = ReadHistoryItem.makeKey(
            (r['source'] ?? '').toString(),
            (r['seriesId'] ?? '').toString(),
            fallbackTitle: (r['title'] ?? '').toString(),
          );
          final ts = _normUtcIso(r['updatedAt']);
          return '$key:${r['volumeIndex'] ?? 0}:${r['chapterNumber'] ?? 0}:${r['chapterIndex'] ?? 0}:${r['chapterId'] ?? ''}:${r['pageIndex'] ?? 0}:$ts';
        })
        .toList()
      ..sort();

    List<String> normTombstoneMap(dynamic m) {
      if (m is! Map) return const <String>[];
      final list = m.entries
          .map((e) => '${e.key}:${_normUtcIso(e.value)}')
          .toList()
        ..sort();
      return list;
    }

    return {
      'profile': {
        'username': prof['username'],
        'avatarIndex': prof['avatarIndex'],
        'themeMode': prof['themeMode'],
        'fontSizeScale': prof['fontSizeScale'],
        'autoPlayNext': prof['autoPlayNext'],
        'defaultCategory': prof['defaultCategory'],
        'defaultQuality': prof['defaultQuality'],
        'defaultProvider': prof['defaultProvider'],
        'defaultLiveActionProvider': prof['defaultLiveActionProvider'],
        'defaultSubtitleProvider': prof['defaultSubtitleProvider'],
        'defaultMangaProvider': prof['defaultMangaProvider'],
        'ratingSource': prof['ratingSource'],
        'aiFilter': prof['aiFilter'],
        'useDnsOverHttps': prof['useDnsOverHttps'],
        'showNsfw': prof['showNsfw'],
      },
      'totalWatchedSeconds': (raw['totalWatchedSeconds'] as num? ?? 0).toInt(),
      'subs': subs,
      'deletedSubs': normTombstoneMap(raw['deletedSubscriptions']),
      'manga': manga,
      'deletedManga': normTombstoneMap(raw['deletedMangaBookmarks']),
      'seen': seenNorm,
      'watchHist': watchHist,
      'readHist': readHist,
      'deletedH': normTombstoneMap(raw['deletedHistory']),
      'clearedH': _normUtcIso(raw['historyClearedAt']),
      'deletedR': normTombstoneMap(raw['deletedReadHistory']),
      'clearedR': _normUtcIso(raw['readHistoryClearedAt']),
    };
  }

  Map<String, dynamic> _localSignatureInputMap() {
    return {
      'profile': loadProfile().toJson(),
      'totalWatchedSeconds': loadTotalWatchedSeconds(),
      'subscriptions': loadSubscriptions()
          .map((a) => {'id': a.id, 'title': a.title, 'episodes': a.episodes})
          .toList(),
      'subscriptionUpdatedAt': loadSubscriptionUpdatedAt()
          .map((k, v) => MapEntry('$k', v.toUtc().toIso8601String())),
      'deletedSubscriptions': loadDeletedSubscriptions()
          .map((k, v) => MapEntry('$k', v.toUtc().toIso8601String())),
      'mangaBookmarks': loadMangaBookmarks()
          .map((m) => {
                'id': m.id,
                'source': m.source,
                'title': m.title,
                'coverImage': m.coverImage,
              })
          .toList(),
      'mangaBookmarkUpdatedAt': loadMangaBookmarkUpdatedAt()
          .map((k, v) => MapEntry(k, v.toUtc().toIso8601String())),
      'deletedMangaBookmarks': loadDeletedMangaBookmarks()
          .map((k, v) => MapEntry(k, v.toUtc().toIso8601String())),
      'seenEpisodes': loadSeenEpisodes().map((k, v) => MapEntry('$k', v)),
      'history': loadHistory().map((h) => h.toJson()).toList(),
      'readHistory': loadReadHistory().map((h) => h.toJson()).toList(),
      'deletedHistory': loadDeletedHistory()
          .map((k, v) => MapEntry('$k', v.toUtc().toIso8601String())),
      'historyClearedAt': loadHistoryClearedAt()?.toUtc().toIso8601String() ?? '',
      'deletedReadHistory': loadDeletedReadHistory()
          .map((k, v) => MapEntry(k, v.toUtc().toIso8601String())),
      'readHistoryClearedAt': loadReadHistoryClearedAt()?.toUtc().toIso8601String() ?? '',
    };
  }

  /// Computes a deterministic content signature of local syncable data, ignoring
  /// volatile timestamps and fine-grained 5s playback / page-scroll jitter.
  String computeSyncStateSignature() {
    final canonical = _canonicalSignaturePayload(_localSignatureInputMap());
    return sha256.convert(utf8.encode(jsonEncode(canonical))).toString();
  }

  /// Computes the same deterministic content signature from a downloaded cloud JSON string.
  static String? computeSyncStateSignatureForJson(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return null;
      return sha256
          .convert(utf8.encode(jsonEncode(_canonicalSignaturePayload(decoded))))
          .toString();
    } catch (_) {
      return null;
    }
  }

  /// Computes an exact content signature of local syncable data including exact
  /// playback positions, page indices, UTC timestamps, and bookmark tombstones.
  String computeExactSyncStateSignature() {
    final exact = _exactSignaturePayload(_localSignatureInputMap());
    return sha256.convert(utf8.encode(jsonEncode(exact))).toString();
  }

  /// Computes the exact content signature from a downloaded cloud JSON string.
  static String? computeExactSyncStateSignatureForJson(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return null;
      return sha256
          .convert(utf8.encode(jsonEncode(_exactSignaturePayload(decoded))))
          .toString();
    } catch (_) {
      return null;
    }
  }

  /// Compact backup JSON for Appwrite / Google Drive cloud sync (~80% smaller than
  /// full export by stripping bulky anime descriptions, nested relations & local downloads).
  String exportCloudBackupJson() {
    final clearedAt = loadHistoryClearedAt();
    final deleted = loadDeletedHistory();
    final readClearedAt = loadReadHistoryClearedAt();
    final readDeleted = loadDeletedReadHistory();
    final subUpdated = loadSubscriptionUpdatedAt();
    final subDeleted = loadDeletedSubscriptions();
    final mangaUpdated = loadMangaBookmarkUpdatedAt();
    final mangaDeleted = loadDeletedMangaBookmarks();
    final profJson = loadProfile().toJson()
      ..remove('customAvatarPath')
      ..remove('customSyncDir')
      ..remove('lastCloudSyncIso');
    return jsonEncode({
      'version': 2,
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'profile': profJson,
      'totalWatchedSeconds': loadTotalWatchedSeconds(),
      'subscriptions': loadSubscriptions().map(_compactAnimeJson).toList(),
      if (subUpdated.isNotEmpty)
        'subscriptionUpdatedAt': subUpdated.map((k, v) => MapEntry('$k', v.toUtc().toIso8601String())),
      if (subDeleted.isNotEmpty)
        'deletedSubscriptions': subDeleted.map((k, v) => MapEntry('$k', v.toUtc().toIso8601String())),
      'mangaBookmarks': loadMangaBookmarks().map((m) => m.toJson()).toList(),
      if (mangaUpdated.isNotEmpty)
        'mangaBookmarkUpdatedAt': mangaUpdated.map((k, v) => MapEntry(k, v.toUtc().toIso8601String())),
      if (mangaDeleted.isNotEmpty)
        'deletedMangaBookmarks': mangaDeleted.map((k, v) => MapEntry(k, v.toUtc().toIso8601String())),
      'seenEpisodes': loadSeenEpisodes().map((k, v) => MapEntry('$k', v)),
      'history': loadHistory().map((h) => h.toJson()).toList(),
      if (clearedAt != null) 'historyClearedAt': clearedAt.toUtc().toIso8601String(),
      if (deleted.isNotEmpty)
        'deletedHistory': deleted.map((k, v) => MapEntry('$k', v.toUtc().toIso8601String())),
      'readHistory': loadReadHistory().map((h) => h.toJson()).toList(),
      if (readClearedAt != null) 'readHistoryClearedAt': readClearedAt.toUtc().toIso8601String(),
      if (readDeleted.isNotEmpty)
        'deletedReadHistory': readDeleted.map((k, v) => MapEntry(k, v.toUtc().toIso8601String())),
    });
  }

  // --- Backup Export, Append-Merge & Import ---
  String exportBackupJson() {
    final clearedAt = loadHistoryClearedAt();
    final deleted = loadDeletedHistory();
    final readClearedAt = loadReadHistoryClearedAt();
    final readDeleted = loadDeletedReadHistory();
    final subUpdated = loadSubscriptionUpdatedAt();
    final subDeleted = loadDeletedSubscriptions();
    final mangaUpdated = loadMangaBookmarkUpdatedAt();
    final mangaDeleted = loadDeletedMangaBookmarks();
    return jsonEncode({
      'version': 2,
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'profile': loadProfile().toJson(),
      'totalWatchedSeconds': loadTotalWatchedSeconds(),
      'subscriptions': loadSubscriptions().map((a) => a.toJson()).toList(),
      if (subUpdated.isNotEmpty)
        'subscriptionUpdatedAt': subUpdated.map((k, v) => MapEntry('$k', v.toUtc().toIso8601String())),
      if (subDeleted.isNotEmpty)
        'deletedSubscriptions': subDeleted.map((k, v) => MapEntry('$k', v.toUtc().toIso8601String())),
      'mangaBookmarks': loadMangaBookmarks().map((m) => m.toJson()).toList(),
      if (mangaUpdated.isNotEmpty)
        'mangaBookmarkUpdatedAt': mangaUpdated.map((k, v) => MapEntry(k, v.toUtc().toIso8601String())),
      if (mangaDeleted.isNotEmpty)
        'deletedMangaBookmarks': mangaDeleted.map((k, v) => MapEntry(k, v.toUtc().toIso8601String())),
      'seenEpisodes': loadSeenEpisodes().map((k, v) => MapEntry('$k', v)),
      'history': loadHistory().map((h) => h.toJson()).toList(),
      if (clearedAt != null) 'historyClearedAt': clearedAt.toUtc().toIso8601String(),
      if (deleted.isNotEmpty)
        'deletedHistory': deleted.map((k, v) => MapEntry('$k', v.toIso8601String())),
      'readHistory': loadReadHistory().map((h) => h.toJson()).toList(),
      if (readClearedAt != null) 'readHistoryClearedAt': readClearedAt.toUtc().toIso8601String(),
      if (readDeleted.isNotEmpty)
        'deletedReadHistory': readDeleted.map((k, v) => MapEntry(k, v.toUtc().toIso8601String())),
      'downloads': loadDownloads().map((d) => d.toJson()).toList(),
    });
  }

  static int _compareWatchProgress(WatchHistoryItem a, WatchHistoryItem b) {
    if (a.episodeNumber != b.episodeNumber) {
      return a.episodeNumber.compareTo(b.episodeNumber);
    }
    return a.positionMs.compareTo(b.positionMs);
  }

  static int _compareReadProgress(ReadHistoryItem a, ReadHistoryItem b) {
    if (a.volumeIndex != b.volumeIndex) {
      return a.volumeIndex.compareTo(b.volumeIndex);
    }
    if (a.chapterNumber != b.chapterNumber) {
      return a.chapterNumber.compareTo(b.chapterNumber);
    }
    if (a.chapterIndex != b.chapterIndex) {
      return a.chapterIndex.compareTo(b.chapterIndex);
    }
    return a.pageIndex.compareTo(b.pageIndex);
  }

  /// Bidirectional per-item Last-Write-Wins merge using UTC timestamps and
  /// `deletedAt` tombstones for bookmarks, watch history, and read history.
  Future<bool> mergeBackupJson(String rawJson) async {
    try {
      final map = jsonDecode(rawJson) as Map<String, dynamic>;

      if (map['totalWatchedSeconds'] is int) {
        final remoteSec = map['totalWatchedSeconds'] as int;
        final localSec = loadTotalWatchedSeconds();
        if (remoteSec > localSec) {
          await saveTotalWatchedSeconds(remoteSec);
        }
      }

      // --- Anime Subscriptions (Bookmarks) with updatedAt & deletedAt tombstones ---
      final localSubUpdated = loadSubscriptionUpdatedAt();
      final mergedSubUpdated = Map<int, DateTime>.from(localSubUpdated);
      if (map['subscriptionUpdatedAt'] is Map) {
        (map['subscriptionUpdatedAt'] as Map).forEach((k, v) {
          final id = int.tryParse(k.toString());
          final dt = _parseUtc(v);
          if (id != null && dt != null) {
            final prev = mergedSubUpdated[id];
            if (prev == null || dt.isAfter(prev)) mergedSubUpdated[id] = dt;
          }
        });
      }

      final mergedSubDeleted = loadDeletedSubscriptions();
      if (map['deletedSubscriptions'] is Map) {
        (map['deletedSubscriptions'] as Map).forEach((k, v) {
          final id = int.tryParse(k.toString());
          final dt = _parseUtc(v);
          if (id != null && dt != null) {
            final prev = mergedSubDeleted[id];
            if (prev == null || dt.isAfter(prev)) mergedSubDeleted[id] = dt;
          }
        });
      }

      final subMap = <int, Anime>{};
      final subTimeMap = <int, DateTime>{};
      for (final localItem in loadSubscriptions()) {
        subMap[localItem.id] = localItem;
        if (localSubUpdated.containsKey(localItem.id)) {
          subTimeMap[localItem.id] = localSubUpdated[localItem.id]!;
        }
      }

      if (map['subscriptions'] is List<dynamic>) {
        final remoteSubUpdatedMap = <int, DateTime>{};
        if (map['subscriptionUpdatedAt'] is Map) {
          (map['subscriptionUpdatedAt'] as Map).forEach((k, v) {
            final id = int.tryParse(k.toString());
            final dt = _parseUtc(v);
            if (id != null && dt != null) remoteSubUpdatedMap[id] = dt;
          });
        }
        for (final raw in (map['subscriptions'] as List<dynamic>).whereType<Map<String, dynamic>>()) {
          final item = Anime.fromJson(raw);
          final itemDelAt = _parseUtc(raw['deletedAt']);
          if (itemDelAt != null) {
            final prevDel = mergedSubDeleted[item.id];
            if (prevDel == null || itemDelAt.isAfter(prevDel)) {
              mergedSubDeleted[item.id] = itemDelAt;
            }
          }
          final itemUpdAt = _parseUtc(raw['updatedAt']) ?? remoteSubUpdatedMap[item.id];
          final existing = subMap[item.id];
          if (existing == null) {
            subMap[item.id] = item;
            if (itemUpdAt != null) subTimeMap[item.id] = itemUpdAt;
          } else {
            final localTs = subTimeMap[item.id] ?? _epochUtc;
            final remoteTs = itemUpdAt ?? _epochUtc;
            if (remoteTs.isAfter(localTs)) {
              subMap[item.id] = item;
              subTimeMap[item.id] = remoteTs;
            }
          }
        }
      }

      final keptSubs = <Anime>[];
      final finalSubUpdated = <int, DateTime>{};
      subMap.forEach((id, anime) {
        final ts = subTimeMap[id];
        final effectiveTs = ts ?? _epochUtc;
        final delAt = mergedSubDeleted[id];
        if (delAt != null && !effectiveTs.isAfter(delAt)) {
          return;
        }
        if (delAt != null && effectiveTs.isAfter(delAt)) {
          mergedSubDeleted.remove(id);
        }
        keptSubs.add(anime);
        if (ts != null) finalSubUpdated[id] = ts;
      });
      await saveSubscriptions(keptSubs);
      await saveSubscriptionUpdatedAt(finalSubUpdated);
      await saveDeletedSubscriptions(mergedSubDeleted);

      // --- Manga Bookmarks with updatedAt & deletedAt tombstones ---
      final localMangaUpdated = loadMangaBookmarkUpdatedAt();
      final mergedMangaDeleted = loadDeletedMangaBookmarks();
      if (map['deletedMangaBookmarks'] is Map) {
        (map['deletedMangaBookmarks'] as Map).forEach((k, v) {
          final key = k.toString();
          final dt = _parseUtc(v);
          if (key.isNotEmpty && dt != null) {
            final prev = mergedMangaDeleted[key];
            if (prev == null || dt.isAfter(prev)) mergedMangaDeleted[key] = dt;
          }
        });
      }

      final mangaMap = <String, MangaSummary>{};
      final mangaTimeMap = <String, DateTime>{};
      for (final localItem in loadMangaBookmarks()) {
        final key = mangaBookmarkKey(
          localItem.source,
          localItem.id,
          fallbackTitle: localItem.title,
        );
        mangaMap[key] = localItem;
        if (localMangaUpdated.containsKey(key)) {
          mangaTimeMap[key] = localMangaUpdated[key]!;
        }
      }

      if (map['mangaBookmarks'] is List<dynamic>) {
        final remoteMangaUpdMap = <String, DateTime>{};
        if (map['mangaBookmarkUpdatedAt'] is Map) {
          (map['mangaBookmarkUpdatedAt'] as Map).forEach((k, v) {
            final key = k.toString();
            final dt = _parseUtc(v);
            if (key.isNotEmpty && dt != null) remoteMangaUpdMap[key] = dt;
          });
        }
        for (final raw in (map['mangaBookmarks'] as List<dynamic>).whereType<Map<String, dynamic>>()) {
          final item = MangaSummary.fromJson(raw);
          final key = mangaBookmarkKey(
            item.source,
            item.id,
            fallbackTitle: item.title,
          );
          final itemDelAt = _parseUtc(raw['deletedAt']);
          if (itemDelAt != null) {
            final prevDel = mergedMangaDeleted[key];
            if (prevDel == null || itemDelAt.isAfter(prevDel)) {
              mergedMangaDeleted[key] = itemDelAt;
            }
          }
          final itemUpdAt = _parseUtc(raw['updatedAt']) ?? remoteMangaUpdMap[key];
          final existing = mangaMap[key];
          if (existing == null) {
            mangaMap[key] = item;
            if (itemUpdAt != null) mangaTimeMap[key] = itemUpdAt;
          } else {
            final localTs = mangaTimeMap[key] ?? _epochUtc;
            final remoteTs = itemUpdAt ?? _epochUtc;
            if (remoteTs.isAfter(localTs)) {
              mangaMap[key] = item;
              mangaTimeMap[key] = remoteTs;
            }
          }
        }
      }

      final keptManga = <MangaSummary>[];
      final finalMangaUpdated = <String, DateTime>{};
      mangaMap.forEach((key, summary) {
        final ts = mangaTimeMap[key];
        final effectiveTs = ts ?? _epochUtc;
        final delAt = mergedMangaDeleted[key];
        if (delAt != null && !effectiveTs.isAfter(delAt)) {
          return;
        }
        if (delAt != null && effectiveTs.isAfter(delAt)) {
          mergedMangaDeleted.remove(key);
        }
        keptManga.add(summary);
        if (ts != null) finalMangaUpdated[key] = ts;
      });
      await saveMangaBookmarks(keptManga);
      await saveMangaBookmarkUpdatedAt(finalMangaUpdated);
      await saveDeletedMangaBookmarks(mergedMangaDeleted);

      if (map['seenEpisodes'] is Map<String, dynamic>) {
        final seen = loadSeenEpisodes();
        (map['seenEpisodes'] as Map<String, dynamic>).forEach((k, v) {
          final id = int.tryParse(k);
          if (id != null && v is int && v > (seen[id] ?? 0)) {
            seen[id] = v;
          }
        });
        await saveSeenEpisodes(seen);
      }

      // --- Watch History (UTC LWW + tie-break by episode/position) ---
      final mergedDeleted = loadDeletedHistory();
      if (map['deletedHistory'] is Map<String, dynamic>) {
        (map['deletedHistory'] as Map<String, dynamic>).forEach((k, v) {
          final id = int.tryParse(k);
          final dt = _parseUtc(v);
          if (id != null && dt != null) {
            final prev = mergedDeleted[id];
            if (prev == null || dt.isAfter(prev)) mergedDeleted[id] = dt;
          }
        });
      }
      var effectiveCleared = loadHistoryClearedAt();
      final remoteCleared = _parseUtc(map['historyClearedAt']);
      if (remoteCleared != null &&
          (effectiveCleared == null || remoteCleared.isAfter(effectiveCleared))) {
        effectiveCleared = remoteCleared;
      }
      if (effectiveCleared != null) {
        await _prefs.setString(_keyHistoryClearedAt, effectiveCleared.toUtc().toIso8601String());
      }
      if (mergedDeleted.isNotEmpty) {
        await _saveIntDateMap(_keyDeletedHistory, mergedDeleted);
      }

      bool isSuppressedByDeletion(WatchHistoryItem item) {
        final itemUtc = item.updatedAt.toUtc();
        if (effectiveCleared != null && !itemUtc.isAfter(effectiveCleared.toUtc())) {
          return true;
        }
        final delAt = mergedDeleted[item.animeId];
        if (delAt != null && !itemUtc.isAfter(delAt.toUtc())) {
          return true;
        }
        return false;
      }

      final mergedMap = <String, WatchHistoryItem>{
        for (final h in loadHistory())
          if (!isSuppressedByDeletion(h)) h.historyKey: h,
      };
      if (map['history'] is List<dynamic>) {
        for (final raw in (map['history'] as List<dynamic>).whereType<Map<String, dynamic>>()) {
          final item = WatchHistoryItem.fromJson(raw);
          if (isSuppressedByDeletion(item)) continue;
          final key = item.historyKey;
          final existing = mergedMap[key];
          if (existing == null) {
            mergedMap[key] = item;
          } else {
            final itemUtc = item.updatedAt.toUtc();
            final existingUtc = existing.updatedAt.toUtc();
            if (itemUtc.isAfter(existingUtc) ||
                (itemUtc.isAtSameMomentAs(existingUtc) &&
                    _compareWatchProgress(item, existing) > 0)) {
              mergedMap[key] = item;
            }
          }
        }
      }
      final mergedList = mergedMap.values.toList()
        ..sort((a, b) => b.updatedAt.toUtc().compareTo(a.updatedAt.toUtc()));
      await saveHistory(mergedList);

      // --- Read History (UTC LWW + tie-break by volume/chapter/page) ---
      final mergedDeletedRead = loadDeletedReadHistory();
      if (map['deletedReadHistory'] is Map<String, dynamic>) {
        (map['deletedReadHistory'] as Map<String, dynamic>).forEach((k, v) {
          final dt = _parseUtc(v);
          if (k.isNotEmpty && dt != null) {
            final prev = mergedDeletedRead[k];
            if (prev == null || dt.isAfter(prev)) mergedDeletedRead[k] = dt;
          }
        });
      }
      var effectiveReadCleared = loadReadHistoryClearedAt();
      final remoteReadCleared = _parseUtc(map['readHistoryClearedAt']);
      if (remoteReadCleared != null &&
          (effectiveReadCleared == null || remoteReadCleared.isAfter(effectiveReadCleared))) {
        effectiveReadCleared = remoteReadCleared;
      }
      if (effectiveReadCleared != null) {
        await _prefs.setString(
          _keyReadHistoryClearedAt,
          effectiveReadCleared.toUtc().toIso8601String(),
        );
      }
      if (mergedDeletedRead.isNotEmpty) {
        await _saveStringDateMap(_keyDeletedReadHistory, mergedDeletedRead);
      }

      bool isReadSuppressed(ReadHistoryItem item) {
        final itemUtc = item.updatedAt.toUtc();
        if (effectiveReadCleared != null && !itemUtc.isAfter(effectiveReadCleared.toUtc())) {
          return true;
        }
        final delAt = mergedDeletedRead[item.historyKey];
        if (delAt != null && !itemUtc.isAfter(delAt.toUtc())) {
          return true;
        }
        return false;
      }

      final mergedReadMap = <String, ReadHistoryItem>{
        for (final h in loadReadHistory())
          if (!isReadSuppressed(h)) h.historyKey: h,
      };
      if (map['readHistory'] is List<dynamic>) {
        for (final raw in (map['readHistory'] as List<dynamic>).whereType<Map<String, dynamic>>()) {
          final item = ReadHistoryItem.fromJson(raw);
          if (isReadSuppressed(item)) continue;
          final existing = mergedReadMap[item.historyKey];
          if (existing == null) {
            mergedReadMap[item.historyKey] = item;
          } else {
            final itemUtc = item.updatedAt.toUtc();
            final existingUtc = existing.updatedAt.toUtc();
            if (itemUtc.isAfter(existingUtc) ||
                (itemUtc.isAtSameMomentAs(existingUtc) &&
                    _compareReadProgress(item, existing) > 0)) {
              mergedReadMap[item.historyKey] = item;
            }
          }
        }
      }
      final mergedReadList = mergedReadMap.values.toList()
        ..sort((a, b) => b.updatedAt.toUtc().compareTo(a.updatedAt.toUtc()));
      await saveReadHistory(mergedReadList);

      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> importBackupJson(String rawJson) async {
    try {
      final map = jsonDecode(rawJson) as Map<String, dynamic>;
      if (map['profile'] is Map<String, dynamic>) {
        await saveProfile(UserProfile.fromJson(map['profile'] as Map<String, dynamic>));
      }
      if (map['totalWatchedSeconds'] is int) {
        await saveTotalWatchedSeconds(map['totalWatchedSeconds'] as int);
      }
      if (map['subscriptions'] is List<dynamic>) {
        final subs = (map['subscriptions'] as List<dynamic>)
            .whereType<Map<String, dynamic>>()
            .map(Anime.fromJson)
            .toList();
        await saveSubscriptions(subs);
      }
      if (map['mangaBookmarks'] is List<dynamic>) {
        final m = (map['mangaBookmarks'] as List<dynamic>)
            .whereType<Map<String, dynamic>>()
            .map(MangaSummary.fromJson)
            .toList();
        await saveMangaBookmarks(m);
      }
      if (map['history'] is List<dynamic>) {
        final hist = (map['history'] as List<dynamic>)
            .whereType<Map<String, dynamic>>()
            .map(WatchHistoryItem.fromJson)
            .toList();
        await saveHistory(hist);
      }
      if (map['readHistory'] is List<dynamic>) {
        final rh = (map['readHistory'] as List<dynamic>)
            .whereType<Map<String, dynamic>>()
            .map(ReadHistoryItem.fromJson)
            .toList();
        await saveReadHistory(rh);
      }
      if (map['downloads'] is List<dynamic>) {
        final dl = (map['downloads'] as List<dynamic>)
            .whereType<Map<String, dynamic>>()
            .map(DownloadedEpisode.fromJson)
            .toList();
        await saveDownloads(dl);
      }
      return true;
    } catch (_) {
      return false;
    }
  }
}
