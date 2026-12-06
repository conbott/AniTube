import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/anime.dart';
import '../models/manga.dart';
import '../models/read_history.dart';
import '../models/watch_history.dart';
import '../models/user_profile.dart';
import '../models/downloaded_episode.dart';

class StorageService {
  static const String _keySubscriptions = 'anitube_subscriptions';
  static const String _keyMangaBookmarks = 'anitube_manga_bookmarks';
  static const String _keySeenEpisodes = 'anitube_seen_episodes';
  static const String _keyHistory = 'anitube_history';
  static const String _keyReadHistory = 'anitube_read_history';
  static const String _keyProfile = 'anitube_profile';
  static const String _keyDownloads = 'anitube_downloads';
  static const String _keyTotalWatchSeconds = 'anitube_total_watch_seconds';
  static const String _keyDeletedHistory = 'anitube_deleted_history';
  static const String _keyHistoryClearedAt = 'anitube_history_cleared_at';
  static const String _keyDeletedReadHistory = 'anitube_deleted_read_history';
  static const String _keyReadHistoryClearedAt = 'anitube_read_history_cleared_at';
  static const String _keyLastSyncedCloudSignature = 'anitube_last_synced_cloud_sig';

  final SharedPreferences _prefs;

  StorageService(this._prefs);

  static Future<StorageService> init() async {
    final prefs = await SharedPreferences.getInstance();
    return StorageService(prefs);
  }

  // --- Subscriptions (Bookmarks) ---
  List<Anime> loadSubscriptions() {
    final raw = _prefs.getStringList(_keySubscriptions) ?? [];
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

  Future<void> saveSubscriptions(List<Anime> list) async {
    final raw = list.map((a) => jsonEncode(a.toJson())).toList();
    await _prefs.setStringList(_keySubscriptions, raw);
  }

  // --- Manga Bookmarks ---
  List<MangaSummary> loadMangaBookmarks() {
    final raw = _prefs.getStringList(_keyMangaBookmarks) ?? [];
    return raw
        .map((item) {
          try {
            return MangaSummary.fromJson(jsonDecode(item) as Map<String, dynamic>);
          } catch (_) {
            return null;
          }
        })
        .whereType<MangaSummary>()
        .toList();
  }

  Future<void> saveMangaBookmarks(List<MangaSummary> list) async {
    final raw = list.map((m) => jsonEncode(m.toJson())).toList();
    await _prefs.setStringList(_keyMangaBookmarks, raw);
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
            return WatchHistoryItem.fromJson(
                jsonDecode(item) as Map<String, dynamic>);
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

  // --- Total Watch Time ---
  int loadTotalWatchedSeconds() {
    return _prefs.getInt(_keyTotalWatchSeconds) ?? 0;
  }

  Future<void> saveTotalWatchedSeconds(int seconds) async {
    await _prefs.setInt(_keyTotalWatchSeconds, seconds < 0 ? 0 : seconds);
  }

  Map<int, DateTime> loadDeletedHistory() {
    final raw = _prefs.getString(_keyDeletedHistory);
    if (raw == null || raw.isEmpty) return {};
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final out = <int, DateTime>{};
      map.forEach((k, v) {
        final id = int.tryParse(k);
        final dt = DateTime.tryParse(v.toString());
        if (id != null && dt != null) out[id] = dt;
      });
      return out;
    } catch (_) {
      return {};
    }
  }

  Future<void> markHistoryDeleted(int animeId) async {
    final deleted = loadDeletedHistory();
    deleted[animeId] = DateTime.now();
    await _prefs.setString(
      _keyDeletedHistory,
      jsonEncode(deleted.map((k, v) => MapEntry('$k', v.toIso8601String()))),
    );
  }

  DateTime? loadHistoryClearedAt() {
    final raw = _prefs.getString(_keyHistoryClearedAt);
    return raw != null ? DateTime.tryParse(raw) : null;
  }

  Future<void> markHistoryCleared() async {
    await _prefs.setString(_keyHistoryClearedAt, DateTime.now().toIso8601String());
    await _prefs.remove(_keyDeletedHistory);
  }

  // --- Manga & Novel Read History ---
  List<ReadHistoryItem> loadReadHistory() {
    final raw = _prefs.getStringList(_keyReadHistory) ?? [];
    return raw
        .map((item) {
          try {
            return ReadHistoryItem.fromJson(
                jsonDecode(item) as Map<String, dynamic>);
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

  Map<String, DateTime> loadDeletedReadHistory() {
    final raw = _prefs.getString(_keyDeletedReadHistory);
    if (raw == null || raw.isEmpty) return {};
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final out = <String, DateTime>{};
      map.forEach((k, v) {
        final dt = DateTime.tryParse(v.toString());
        if (k.isNotEmpty && dt != null) out[k] = dt;
      });
      return out;
    } catch (_) {
      return {};
    }
  }

  Future<void> markReadHistoryDeleted(String historyKey) async {
    if (historyKey.isEmpty) return;
    final deleted = loadDeletedReadHistory();
    deleted[historyKey] = DateTime.now();
    await _prefs.setString(
      _keyDeletedReadHistory,
      jsonEncode(deleted.map((k, v) => MapEntry(k, v.toIso8601String()))),
    );
  }

  DateTime? loadReadHistoryClearedAt() {
    final raw = _prefs.getString(_keyReadHistoryClearedAt);
    return raw != null ? DateTime.tryParse(raw) : null;
  }

  Future<void> markReadHistoryCleared() async {
    await _prefs.setString(_keyReadHistoryClearedAt, DateTime.now().toIso8601String());
    await _prefs.remove(_keyDeletedReadHistory);
  }

  String? loadLastSyncedCloudSignature() => _prefs.getString(_keyLastSyncedCloudSignature);

  Future<void> saveLastSyncedCloudSignature(String? signature) async {
    if (signature == null || signature.isEmpty) {
      await _prefs.remove(_keyLastSyncedCloudSignature);
    } else {
      await _prefs.setString(_keyLastSyncedCloudSignature, signature);
    }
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
    final prof = (raw['profile'] is Map<String, dynamic>)
        ? (raw['profile'] as Map<String, dynamic>)
        : const <String, dynamic>{};
    final subs = (raw['subscriptions'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map((a) => '${a['id']}:${a['title']}:${a['episodes'] ?? 0}')
        .toList()
      ..sort();
    final manga = (raw['mangaBookmarks'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map((m) => '${m['source']}:${m['id']}:${m['title']}')
        .toList()
      ..sort();
    final seen = (raw['seenEpisodes'] is Map<String, dynamic>)
        ? (raw['seenEpisodes'] as Map<String, dynamic>)
        : const <String, dynamic>{};
    final seenKeys = seen.keys.toList()..sort();
    final seenNorm = {for (final k in seenKeys) k: seen[k]};

    final watchHist = (raw['history'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map((h) {
          final pos = (h['positionMs'] as num? ?? 0).toInt();
          final dur = (h['durationMs'] as num? ?? 0).toInt();
          final completed = dur > 0 && (pos / dur) >= 0.94;
          return '${h['animeId']}:${h['episodeNumber']}:${h['episodeId']}:${pos ~/ 60000}:${completed ? 1 : 0}';
        })
        .toList()
      ..sort();

    final readHist = (raw['readHistory'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map((r) => '${r['source']}:${r['seriesId']}:${r['volumeIndex'] ?? 0}:${r['chapterIndex'] ?? 0}:${r['chapterId'] ?? ''}')
        .toList()
      ..sort();

    final deletedH = raw['deletedHistory'] is Map<String, dynamic>
        ? (raw['deletedHistory'] as Map<String, dynamic>).keys.toList()
        : <String>[];
    deletedH.sort();
    final deletedR = raw['deletedReadHistory'] is Map<String, dynamic>
        ? (raw['deletedReadHistory'] as Map<String, dynamic>).keys.toList()
        : <String>[];
    deletedR.sort();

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
      'manga': manga,
      'seen': seenNorm,
      'watchHist': watchHist,
      'readHist': readHist,
      'deletedH': deletedH,
      'clearedH': raw['historyClearedAt'] ?? '',
      'deletedR': deletedR,
      'clearedR': raw['readHistoryClearedAt'] ?? '',
    };
  }

  /// Computes a deterministic content signature of local syncable data, ignoring
  /// volatile timestamps and fine-grained 5s playback / page-scroll jitter.
  String computeSyncStateSignature() {
    final canonical = _canonicalSignaturePayload({
      'profile': loadProfile().toJson(),
      'totalWatchedSeconds': loadTotalWatchedSeconds(),
      'subscriptions': loadSubscriptions().map((a) => {'id': a.id, 'title': a.title, 'episodes': a.episodes}).toList(),
      'mangaBookmarks': loadMangaBookmarks().map((m) => {'id': m.id, 'source': m.source, 'title': m.title}).toList(),
      'seenEpisodes': loadSeenEpisodes().map((k, v) => MapEntry('$k', v)),
      'history': loadHistory().map((h) => h.toJson()).toList(),
      'readHistory': loadReadHistory().map((h) => h.toJson()).toList(),
      'deletedHistory': loadDeletedHistory().map((k, v) => MapEntry('$k', v.toIso8601String())),
      'historyClearedAt': loadHistoryClearedAt()?.toIso8601String() ?? '',
      'deletedReadHistory': loadDeletedReadHistory().map((k, v) => MapEntry(k, v.toIso8601String())),
      'readHistoryClearedAt': loadReadHistoryClearedAt()?.toIso8601String() ?? '',
    });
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

  /// Compact backup JSON for Appwrite / Google Drive cloud sync (~80% smaller than
  /// full export by stripping bulky anime descriptions, nested relations & local downloads).
  String exportCloudBackupJson() {
    final clearedAt = loadHistoryClearedAt();
    final deleted = loadDeletedHistory();
    final readClearedAt = loadReadHistoryClearedAt();
    final readDeleted = loadDeletedReadHistory();
    final profJson = loadProfile().toJson()
      ..remove('customAvatarPath')
      ..remove('customSyncDir')
      ..remove('lastCloudSyncIso');
    return jsonEncode({
      'version': 2,
      'exportedAt': DateTime.now().toIso8601String(),
      'profile': profJson,
      'totalWatchedSeconds': loadTotalWatchedSeconds(),
      'subscriptions': loadSubscriptions().map(_compactAnimeJson).toList(),
      'mangaBookmarks': loadMangaBookmarks().map((m) => m.toJson()).toList(),
      'seenEpisodes': loadSeenEpisodes().map((k, v) => MapEntry('$k', v)),
      'history': loadHistory().map((h) => h.toJson()).toList(),
      if (clearedAt != null) 'historyClearedAt': clearedAt.toIso8601String(),
      if (deleted.isNotEmpty)
        'deletedHistory': deleted.map((k, v) => MapEntry('$k', v.toIso8601String())),
      'readHistory': loadReadHistory().map((h) => h.toJson()).toList(),
      if (readClearedAt != null) 'readHistoryClearedAt': readClearedAt.toIso8601String(),
      if (readDeleted.isNotEmpty)
        'deletedReadHistory': readDeleted.map((k, v) => MapEntry(k, v.toIso8601String())),
    });
  }

  // --- Backup Export, Append-Merge & Import ---
  String exportBackupJson() {
    final clearedAt = loadHistoryClearedAt();
    final deleted = loadDeletedHistory();
    final readClearedAt = loadReadHistoryClearedAt();
    final readDeleted = loadDeletedReadHistory();
    return jsonEncode({
      'version': 2,
      'exportedAt': DateTime.now().toIso8601String(),
      'profile': loadProfile().toJson(),
      'totalWatchedSeconds': loadTotalWatchedSeconds(),
      'subscriptions': loadSubscriptions().map((a) => a.toJson()).toList(),
      'mangaBookmarks': loadMangaBookmarks().map((m) => m.toJson()).toList(),
      'seenEpisodes': loadSeenEpisodes().map((k, v) => MapEntry('$k', v)),
      'history': loadHistory().map((h) => h.toJson()).toList(),
      if (clearedAt != null) 'historyClearedAt': clearedAt.toIso8601String(),
      if (deleted.isNotEmpty)
        'deletedHistory': deleted.map((k, v) => MapEntry('$k', v.toIso8601String())),
      'readHistory': loadReadHistory().map((h) => h.toJson()).toList(),
      if (readClearedAt != null) 'readHistoryClearedAt': readClearedAt.toIso8601String(),
      if (readDeleted.isNotEmpty)
        'deletedReadHistory': readDeleted.map((k, v) => MapEntry(k, v.toIso8601String())),
      'downloads': loadDownloads().map((d) => d.toJson()).toList(),
    });
  }

  /// Non-destructive append/merge import: appends missing Anime subscriptions,
  /// Manga bookmarks, Watch History entries (keeping the newer timestamp per anime),
  /// and Seen Episodes without overwriting existing user data.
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

      if (map['subscriptions'] is List<dynamic>) {
        final current = loadSubscriptions();
        final seenIds = current.map((a) => a.id).toSet();
        for (final raw in (map['subscriptions'] as List<dynamic>).whereType<Map<String, dynamic>>()) {
          final item = Anime.fromJson(raw);
          if (seenIds.add(item.id)) current.add(item);
        }
        await saveSubscriptions(current);
      }

      if (map['mangaBookmarks'] is List<dynamic>) {
        final current = loadMangaBookmarks();
        final seenKeys = current.map((m) => '${m.source}:${m.id}').toSet();
        for (final raw in (map['mangaBookmarks'] as List<dynamic>).whereType<Map<String, dynamic>>()) {
          final item = MangaSummary.fromJson(raw);
          if (seenKeys.add('${item.source}:${item.id}')) current.add(item);
        }
        await saveMangaBookmarks(current);
      }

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

      final mergedDeleted = loadDeletedHistory();
      if (map['deletedHistory'] is Map<String, dynamic>) {
        (map['deletedHistory'] as Map<String, dynamic>).forEach((k, v) {
          final id = int.tryParse(k);
          final dt = DateTime.tryParse(v.toString());
          if (id != null && dt != null) {
            final prev = mergedDeleted[id];
            if (prev == null || dt.isAfter(prev)) mergedDeleted[id] = dt;
          }
        });
      }
      var effectiveCleared = loadHistoryClearedAt();
      final remoteCleared = map['historyClearedAt'] is String
          ? DateTime.tryParse(map['historyClearedAt'] as String)
          : null;
      if (remoteCleared != null &&
          (effectiveCleared == null || remoteCleared.isAfter(effectiveCleared))) {
        effectiveCleared = remoteCleared;
      }
      if (effectiveCleared != null) {
        await _prefs.setString(_keyHistoryClearedAt, effectiveCleared.toIso8601String());
      }
      if (mergedDeleted.isNotEmpty) {
        await _prefs.setString(
          _keyDeletedHistory,
          jsonEncode(mergedDeleted.map((k, v) => MapEntry('$k', v.toIso8601String()))),
        );
      }

      bool isSuppressedByDeletion(WatchHistoryItem item) {
        if (effectiveCleared != null && !item.updatedAt.isAfter(effectiveCleared)) {
          return true;
        }
        final delAt = mergedDeleted[item.animeId];
        if (delAt != null && !item.updatedAt.isAfter(delAt)) {
          return true;
        }
        return false;
      }

      if (map['history'] is List<dynamic>) {
        final mergedMap = <int, WatchHistoryItem>{
          for (final h in loadHistory())
            if (!isSuppressedByDeletion(h)) h.animeId: h,
        };
        for (final raw in (map['history'] as List<dynamic>).whereType<Map<String, dynamic>>()) {
          final item = WatchHistoryItem.fromJson(raw);
          if (isSuppressedByDeletion(item)) continue;
          final existing = mergedMap[item.animeId];
          if (existing == null || item.updatedAt.isAfter(existing.updatedAt)) {
            mergedMap[item.animeId] = item;
          }
        }
        final mergedList = mergedMap.values.toList()
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        await saveHistory(mergedList);
      }

      final mergedDeletedRead = loadDeletedReadHistory();
      if (map['deletedReadHistory'] is Map<String, dynamic>) {
        (map['deletedReadHistory'] as Map<String, dynamic>).forEach((k, v) {
          final dt = DateTime.tryParse(v.toString());
          if (k.isNotEmpty && dt != null) {
            final prev = mergedDeletedRead[k];
            if (prev == null || dt.isAfter(prev)) mergedDeletedRead[k] = dt;
          }
        });
      }
      var effectiveReadCleared = loadReadHistoryClearedAt();
      final remoteReadCleared = map['readHistoryClearedAt'] is String
          ? DateTime.tryParse(map['readHistoryClearedAt'] as String)
          : null;
      if (remoteReadCleared != null &&
          (effectiveReadCleared == null || remoteReadCleared.isAfter(effectiveReadCleared))) {
        effectiveReadCleared = remoteReadCleared;
      }
      if (effectiveReadCleared != null) {
        await _prefs.setString(_keyReadHistoryClearedAt, effectiveReadCleared.toIso8601String());
      }
      if (mergedDeletedRead.isNotEmpty) {
        await _prefs.setString(
          _keyDeletedReadHistory,
          jsonEncode(mergedDeletedRead.map((k, v) => MapEntry(k, v.toIso8601String()))),
        );
      }

      bool isReadSuppressed(ReadHistoryItem item) {
        if (effectiveReadCleared != null && !item.updatedAt.isAfter(effectiveReadCleared)) {
          return true;
        }
        final delAt = mergedDeletedRead[item.historyKey];
        if (delAt != null && !item.updatedAt.isAfter(delAt)) {
          return true;
        }
        return false;
      }

      if (map['readHistory'] is List<dynamic>) {
        final mergedReadMap = <String, ReadHistoryItem>{
          for (final h in loadReadHistory())
            if (!isReadSuppressed(h)) h.historyKey: h,
        };
        for (final raw in (map['readHistory'] as List<dynamic>).whereType<Map<String, dynamic>>()) {
          final item = ReadHistoryItem.fromJson(raw);
          if (isReadSuppressed(item)) continue;
          final existing = mergedReadMap[item.historyKey];
          if (existing == null || item.updatedAt.isAfter(existing.updatedAt)) {
            mergedReadMap[item.historyKey] = item;
          }
        }
        final mergedReadList = mergedReadMap.values.toList()
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        await saveReadHistory(mergedReadList);
      }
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
