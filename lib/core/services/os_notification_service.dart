import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;
import '../models/anime.dart';
import '../utils/text_encoding_helper.dart';

/// Represents a newly detected chapter for a followed manga/novel.
class MangaUpdateAlert {
  final String seriesKey;
  final String title;
  final String chapterLabel;
  final double chapterNumber;
  final String? chapterDate;

  const MangaUpdateAlert({
    required this.seriesKey,
    required this.title,
    required this.chapterLabel,
    this.chapterNumber = 0.0,
    this.chapterDate,
  });

  String get shortChapterLabel {
    if (chapterNumber > 0) {
      final formatted = chapterNumber == chapterNumber.roundToDouble()
          ? chapterNumber.toInt().toString()
          : chapterNumber.toString();
      return 'Ch. $formatted';
    }
    return chapterLabel.trim().isNotEmpty ? chapterLabel.trim() : 'New Ch.';
  }

  String get dedupeKey {
    final chPart = chapterNumber > 0
        ? (chapterNumber == chapterNumber.roundToDouble()
            ? chapterNumber.toInt().toString()
            : chapterNumber.toString())
        : chapterLabel.trim().toLowerCase();
    return 'manga_${seriesKey}_ch_$chPart';
  }
}

/// Abstract backend wrapper so [OsNotificationService] can be unit tested
/// without touching platform channels.
abstract class OsNotificationBackend {
  Future<bool> initialize();
  Future<bool> requestPermission();
  Future<void> show({
    required int id,
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    String? channelDescription,
    String? payload,
  });
  Future<void> zonedSchedule({
    required int id,
    required String title,
    required String body,
    required tz.TZDateTime scheduledDate,
    required String channelId,
    required String channelName,
    String? channelDescription,
    String? payload,
  });
  Future<void> cancel({required int id});
}

class _FlutterLocalNotificationBackend implements OsNotificationBackend {
  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();

  static const String _windowsAppUserModelId = 'com.anitube.anitube';
  static const String _windowsGuid = 'c8f2b1e4-6a3d-4b89-9e7c-1a2b3c4d5e6f';

  @override
  Future<bool> initialize() async {
    const androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
    const windowsSettings = WindowsInitializationSettings(
      appName: 'AniTube',
      appUserModelId: _windowsAppUserModelId,
      guid: _windowsGuid,
    );
    const initSettings = InitializationSettings(
      android: androidSettings,
      windows: windowsSettings,
    );

    final ok = await _plugin.initialize(settings: initSettings) ?? false;

    if (!kIsWeb && Platform.isAndroid) {
      final androidImpl = _plugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      if (androidImpl != null) {
        await androidImpl.createNotificationChannel(
          const AndroidNotificationChannel(
            OsNotificationService.animeChannelId,
            OsNotificationService.animeChannelName,
            description: 'Alerts when followed anime release new episodes.',
            importance: Importance.high,
          ),
        );
        await androidImpl.createNotificationChannel(
          const AndroidNotificationChannel(
            OsNotificationService.mangaChannelId,
            OsNotificationService.mangaChannelName,
            description: 'Alerts when followed manga or novels release new chapters.',
            importance: Importance.high,
          ),
        );
      }
    }
    return ok;
  }

  @override
  Future<bool> requestPermission() async {
    if (!kIsWeb && Platform.isAndroid) {
      final androidImpl = _plugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      final granted = await androidImpl?.requestNotificationsPermission();
      return granted ?? false;
    }
    return true;
  }

  @override
  Future<void> show({
    required int id,
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    String? channelDescription,
    String? payload,
  }) async {
    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        channelId,
        channelName,
        channelDescription: channelDescription,
        importance: Importance.high,
        priority: Priority.high,
      ),
      windows: const WindowsNotificationDetails(),
    );
    await _plugin.show(
      id: id,
      title: title,
      body: body,
      notificationDetails: details,
      payload: payload,
    );
  }

  @override
  Future<void> zonedSchedule({
    required int id,
    required String title,
    required String body,
    required tz.TZDateTime scheduledDate,
    required String channelId,
    required String channelName,
    String? channelDescription,
    String? payload,
  }) async {
    if (!kIsWeb && Platform.isWindows) {
      // Windows 3.1.1 supports zonedSchedule; catch gracefully if OS rejects it.
      try {
        await _plugin.zonedSchedule(
          id: id,
          title: title,
          body: body,
          scheduledDate: scheduledDate,
          notificationDetails: const NotificationDetails(
            windows: WindowsNotificationDetails(),
          ),
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          payload: payload,
        );
      } catch (e) {
        debugPrint('[OsNotificationService] Windows zonedSchedule skipped: $e');
      }
      return;
    }

    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        channelId,
        channelName,
        channelDescription: channelDescription,
        importance: Importance.high,
        priority: Priority.high,
      ),
    );
    await _plugin.zonedSchedule(
      id: id,
      title: title,
      body: body,
      scheduledDate: scheduledDate,
      notificationDetails: details,
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      payload: payload,
    );
  }

  @override
  Future<void> cancel({required int id}) async {
    await _plugin.cancel(id: id);
  }
}

/// Cross-platform native OS notification manager for Android and Windows.
///
/// - Safe no-op in `FLUTTER_TEST` or unsupported platforms unless a mock
///   [OsNotificationBackend] is injected.
/// - Deduplicates notified episode/chapter keys in `SharedPreferences` across
///   app restarts.
/// - Groups 3+ simultaneous drops into a single clean summary notification.
class OsNotificationService {
  static const String animeChannelId = 'anitube_anime_releases';
  static const String animeChannelName = 'New Anime Episodes';
  static const String mangaChannelId = 'anitube_manga_releases';
  static const String mangaChannelName = 'New Manga Chapters';

  static const String keyNotifiedEpisodes = 'anitube_os_notified_episodes';
  static const String keyNotifiedManga = 'anitube_os_notified_manga';
  static const String keyScheduledEpisodeIds = 'anitube_os_scheduled_episode_ids';
  static const int _maxStoredKeys = 500;
  static bool _timeZonesInitialized = false;

  static final OsNotificationService instance = OsNotificationService();

  SharedPreferences? _prefs;
  final OsNotificationBackend? _injectedBackend;
  OsNotificationBackend? _backend;
  bool _initialized = false;
  int _nextId = 1000;

  final Set<String> _notifiedEpisodes = <String>{};
  final Set<String> _notifiedManga = <String>{};
  final Set<int> _scheduledEpisodeIds = <int>{};

  OsNotificationService({
    SharedPreferences? prefs,
    OsNotificationBackend? backend,
  })  : _prefs = prefs,
        _injectedBackend = backend {
    _loadPersistedKeys();
  }

  /// Ensures the `timezone` database is initialized safely (idempotent).
  static void ensureTimeZonesInitialized() {
    if (_timeZonesInitialized) return;
    try {
      tz_data.initializeTimeZones();
      _timeZonesInitialized = true;
    } catch (e) {
      debugPrint('[OsNotificationService] timezone init error: $e');
    }
  }

  /// Deterministic notification ID for a scheduled `(animeId, episode)` alert.
  static int scheduledEpisodeNotificationId(int animeId, int episode) {
    final raw = (animeId * 1000 + episode).abs();
    return 2000000 + (raw % 7000000);
  }

  static bool get _isFlutterTest =>
      !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

  static bool get _isSupportedPlatform =>
      !kIsWeb && (Platform.isAndroid || Platform.isWindows);

  bool get _canDeliver =>
      _injectedBackend != null || (!_isFlutterTest && _isSupportedPlatform);

  void _loadPersistedKeys() {
    final p = _prefs;
    if (p == null) return;
    _notifiedEpisodes
      ..clear()
      ..addAll(p.getStringList(keyNotifiedEpisodes) ?? const []);
    _notifiedManga
      ..clear()
      ..addAll(p.getStringList(keyNotifiedManga) ?? const []);
    _scheduledEpisodeIds
      ..clear()
      ..addAll(
        (p.getStringList(keyScheduledEpisodeIds) ?? const [])
            .map(int.tryParse)
            .whereType<int>(),
      );
  }

  Future<void> _saveScheduledIds() async {
    final p = _prefs;
    if (p == null) return;
    await p.setStringList(
      keyScheduledEpisodeIds,
      _scheduledEpisodeIds.map((id) => '$id').toList(),
    );
  }

  Future<void> _saveKeys(String prefKey, Set<String> keys) async {
    final p = _prefs;
    if (p == null) return;
    final list = keys.toList();
    final trimmed = list.length > _maxStoredKeys
        ? list.sublist(list.length - _maxStoredKeys)
        : list;
    await p.setStringList(prefKey, trimmed);
  }

  Future<bool> init([SharedPreferences? prefs]) async {
    if (prefs != null) {
      _prefs = prefs;
      _loadPersistedKeys();
    } else if (_prefs == null && !_isFlutterTest) {
      try {
        _prefs = await SharedPreferences.getInstance();
        _loadPersistedKeys();
      } catch (_) {}
    }

    ensureTimeZonesInitialized();
    if (!_canDeliver) return false;
    if (_initialized) return true;

    try {
      _backend = _injectedBackend ?? _FlutterLocalNotificationBackend();
      final ok = await _backend!.initialize();
      _initialized = ok;
      return ok;
    } catch (e) {
      debugPrint('[OsNotificationService] init error: $e');
      return false;
    }
  }

  Future<bool> requestPermission() async {
    if (!_canDeliver) return false;
    if (!_initialized) {
      final ok = await init();
      if (!ok) return false;
    }
    try {
      return await _backend!.requestPermission();
    } catch (e) {
      debugPrint('[OsNotificationService] requestPermission error: $e');
      return false;
    }
  }

  /// Sends OS notifications for newly aired episodes of subscribed anime.
  ///
  /// - Skips already-notified `(animeId, episode)` keys (persisted across restarts).
  /// - Sends 1–2 individual notifications when 1–2 episodes are new.
  /// - Sends 1 grouped summary notification when 3+ episodes drop at once.
  Future<int> notifyNewEpisodes(
    List<AiringEpisodeItem> episodes, {
    Set<int>? subscribedAnimeIds,
    Map<int, int>? seenEpisodes,
    bool enabled = true,
  }) async {
    if (!enabled || episodes.isEmpty) return 0;

    final seenBatchKeys = <String>{};
    final fresh = <AiringEpisodeItem>[];

    for (final ep in episodes) {
      if (subscribedAnimeIds != null && !subscribedAnimeIds.contains(ep.anime.id)) {
        continue;
      }
      if (seenEpisodes != null && ep.episode <= (seenEpisodes[ep.anime.id] ?? 0)) {
        continue;
      }
      final key = 'anime_${ep.anime.id}_ep_${ep.episode}';
      if (_notifiedEpisodes.contains(key) || !seenBatchKeys.add(key)) {
        continue;
      }
      fresh.add(ep);
    }

    if (fresh.isEmpty) return 0;

    for (final ep in fresh) {
      _notifiedEpisodes.add('anime_${ep.anime.id}_ep_${ep.episode}');
    }
    await _saveKeys(keyNotifiedEpisodes, _notifiedEpisodes);

    if (!_canDeliver) return fresh.length;
    if (!_initialized) {
      final ok = await init();
      if (!ok) return fresh.length;
    }

    try {
      if (fresh.length <= 2) {
        for (final ep in fresh) {
          final title = repairMojibake(ep.anime.displayTitle);
          await _backend!.show(
            id: _allocateId(ep.anime.id * 1000 + ep.episode),
            title: title,
            body: 'Episode ${ep.episode} is now available',
            channelId: animeChannelId,
            channelName: animeChannelName,
            channelDescription: 'Alerts when followed anime release new episodes.',
            payload: 'anime:${ep.anime.id}:${ep.episode}',
          );
        }
      } else {
        final preview = fresh.take(2).map((ep) {
          final t = repairMojibake(ep.anime.displayTitle);
          return '$t Ep. ${ep.episode}';
        }).join(', ');
        final remaining = fresh.length - 2;
        await _backend!.show(
          id: _allocateId(900001),
          title: '${fresh.length} Followed Anime Updated',
          body: '$preview, +$remaining more',
          channelId: animeChannelId,
          channelName: animeChannelName,
          channelDescription: 'Alerts when followed anime release new episodes.',
          payload: 'anime_batch:${fresh.length}',
        );
      }
    } catch (e) {
      debugPrint('[OsNotificationService] notifyNewEpisodes error: $e');
    }
    return fresh.length;
  }

  /// Sends OS notifications for newly detected chapters of followed manga/novels.
  ///
  /// - Skips already-notified `(seriesKey, chapter)` keys (persisted across restarts).
  /// - Sends 1–2 individual notifications when 1–2 titles update.
  /// - Sends 1 grouped summary notification when 3+ titles drop at once.
  Future<int> notifyNewMangaChapters(
    List<MangaUpdateAlert> updates, {
    bool enabled = true,
  }) async {
    if (!enabled || updates.isEmpty) return 0;

    final seenBatchKeys = <String>{};
    final fresh = <MangaUpdateAlert>[];
    for (final u in updates) {
      if (_notifiedManga.contains(u.dedupeKey) || !seenBatchKeys.add(u.dedupeKey)) {
        continue;
      }
      fresh.add(u);
    }

    if (fresh.isEmpty) return 0;

    for (final u in fresh) {
      _notifiedManga.add(u.dedupeKey);
    }
    await _saveKeys(keyNotifiedManga, _notifiedManga);

    if (!_canDeliver) return fresh.length;
    if (!_initialized) {
      final ok = await init();
      if (!ok) return fresh.length;
    }

    try {
      if (fresh.length <= 2) {
        for (final u in fresh) {
          final title = repairMojibake(u.title);
          final chText = u.chapterLabel.trim().isNotEmpty
              ? u.chapterLabel.trim()
              : u.shortChapterLabel;
          await _backend!.show(
            id: _allocateId(u.seriesKey.hashCode),
            title: title,
            body: 'New chapter: $chText',
            channelId: mangaChannelId,
            channelName: mangaChannelName,
            channelDescription: 'Alerts when followed manga or novels release new chapters.',
            payload: 'manga:${u.seriesKey}',
          );
        }
      } else {
        final preview = fresh.take(2).map((u) {
          final t = repairMojibake(u.title);
          return '$t ${u.shortChapterLabel}';
        }).join(', ');
        final remaining = fresh.length - 2;
        await _backend!.show(
          id: _allocateId(900002),
          title: '${fresh.length} Followed Manga Updated',
          body: '$preview, +$remaining more',
          channelId: mangaChannelId,
          channelName: mangaChannelName,
          channelDescription: 'Alerts when followed manga or novels release new chapters.',
          payload: 'manga_batch:${fresh.length}',
        );
      }
    } catch (e) {
      debugPrint('[OsNotificationService] notifyNewMangaChapters error: $e');
    }
    return fresh.length;
  }

  /// Schedules OS-level airing alerts for subscribed anime with upcoming
  /// `airingAt` timestamps in the next 7 days.
  ///
  /// Uses deterministic IDs per `(mediaId, episode)` so re-syncing updates
  /// cleanly without creating duplicates. Skips past or already-notified
  /// episodes, and cancels all scheduled alerts when [enabled] is false.
  Future<int> scheduleUpcomingEpisodes({
    List<Anime> subscribedAnime = const [],
    List<AiringEpisodeItem> upcomingEpisodes = const [],
    Set<int>? subscribedAnimeIds,
    bool enabled = true,
    DateTime? now,
  }) async {
    if (!enabled) {
      await cancelScheduledEpisodeAlerts();
      return 0;
    }

    ensureTimeZonesInitialized();
    final refNow = (now ?? DateTime.now()).toUtc();
    final horizon = refNow.add(const Duration(days: 7));

    final candidates = <int, ({int animeId, int episode, int airingAt, String title})>{};

    void addCandidate({
      required int animeId,
      required int episode,
      required int airingAt,
      required String title,
    }) {
      if (animeId <= 0 || episode <= 0 || airingAt <= 0) return;
      if (subscribedAnimeIds != null && !subscribedAnimeIds.contains(animeId)) {
        return;
      }
      final key = 'anime_${animeId}_ep_$episode';
      if (_notifiedEpisodes.contains(key)) return;
      final airTime = DateTime.fromMillisecondsSinceEpoch(airingAt * 1000, isUtc: true);
      if (!airTime.isAfter(refNow) || airTime.isAfter(horizon)) return;
      final id = scheduledEpisodeNotificationId(animeId, episode);
      candidates[id] = (
        animeId: animeId,
        episode: episode,
        airingAt: airingAt,
        title: repairMojibake(title),
      );
    }

    for (final a in subscribedAnime) {
      final ep = a.nextAiringEpisode;
      final at = a.nextAiringAt;
      if (ep != null && at != null) {
        addCandidate(
          animeId: a.id,
          episode: ep,
          airingAt: at,
          title: a.displayTitle,
        );
      }
    }

    for (final item in upcomingEpisodes) {
      addCandidate(
        animeId: item.anime.id,
        episode: item.episode,
        airingAt: item.airingAt,
        title: item.anime.displayTitle,
      );
    }

    if (!_canDeliver) return candidates.length;
    if (!_initialized) {
      final ok = await init();
      if (!ok) return 0;
    }

    // Cancel stale previously scheduled episode IDs no longer in the 7-day set.
    final staleIds = _scheduledEpisodeIds.difference(candidates.keys.toSet()).toList();
    for (final staleId in staleIds) {
      try {
        await _backend!.cancel(id: staleId);
      } catch (_) {}
      _scheduledEpisodeIds.remove(staleId);
    }

    int scheduledCount = 0;
    for (final entry in candidates.entries) {
      final id = entry.key;
      final c = entry.value;
      final tzDate = tz.TZDateTime.fromMillisecondsSinceEpoch(
        tz.UTC,
        c.airingAt * 1000,
      );
      try {
        await _backend!.zonedSchedule(
          id: id,
          title: c.title,
          body: 'Episode ${c.episode} is scheduled to air now',
          scheduledDate: tzDate,
          channelId: animeChannelId,
          channelName: animeChannelName,
          channelDescription: 'Scheduled alerts when followed anime episodes air.',
          payload: 'anime_scheduled:${c.animeId}:${c.episode}',
        );
        _scheduledEpisodeIds.add(id);
        scheduledCount++;
      } catch (e) {
        debugPrint('[OsNotificationService] scheduleUpcomingEpisodes error: $e');
      }
    }

    await _saveScheduledIds();
    return scheduledCount;
  }

  /// Cancels all OS-scheduled upcoming anime episode airing notifications.
  Future<void> cancelScheduledEpisodeAlerts() async {
    final ids = _scheduledEpisodeIds.toList();
    _scheduledEpisodeIds.clear();
    await _saveScheduledIds();
    if (!_canDeliver || ids.isEmpty) return;
    if (!_initialized) {
      final ok = await init();
      if (!ok) return;
    }
    for (final id in ids) {
      try {
        await _backend!.cancel(id: id);
      } catch (e) {
        debugPrint('[OsNotificationService] cancelScheduledEpisodeAlerts error: $e');
      }
    }
  }

  /// Requests permission (Android 13+) and fires an immediate test OS notification.
  Future<bool> sendTestNotification() async {
    if (!_canDeliver) return false;
    final ok = await init();
    if (!ok) return false;
    await requestPermission();
    try {
      await _backend!.show(
        id: _allocateId(999001),
        title: 'AniTube Notifications Active',
        body: 'You will be alerted when followed anime & manga release new updates.',
        channelId: animeChannelId,
        channelName: animeChannelName,
        channelDescription: 'Test notification from AniTube settings.',
        payload: 'test',
      );
      return true;
    } catch (e) {
      debugPrint('[OsNotificationService] sendTestNotification error: $e');
      return false;
    }
  }

  int _allocateId(int seed) {
    final normalized = (seed & 0x7FFFFFFF) % 10000000;
    if (normalized > 0) return normalized;
    return _nextId++;
  }
}
