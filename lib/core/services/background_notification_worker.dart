import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter/widgets.dart' show WidgetsFlutterBinding;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';
import '../models/anime.dart';
import '../../providers/bookmark_provider.dart';
import '../../providers/history_provider.dart';
import 'anilist_service.dart';
import 'doh_http_client.dart';
import 'mangadex_service.dart';
import 'os_notification_service.dart';
import 'storage_service.dart';

const String kPeriodicReleaseCheckUniqueName = 'anitube_periodic_release_check';
const String kPeriodicReleaseCheckTaskName = 'anitube_release_check_task';

bool get _isFlutterTest =>
    !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

bool get _isAndroidRuntime =>
    !kIsWeb && Platform.isAndroid && !_isFlutterTest;

/// Top-level entry point invoked by Android WorkManager in a background isolate.
@pragma('vm:entry-point')
void anitubeBackgroundCallbackDispatcher() {
  Workmanager().executeTask((String taskName, Map<String, dynamic>? inputData) async {
    try {
      WidgetsFlutterBinding.ensureInitialized();
      final prefs = await SharedPreferences.getInstance();
      final storage = StorageService(prefs);
      final profile = storage.loadProfile();
      DohHttpClient.setEnabled(profile.useDnsOverHttps);

      await OsNotificationService.instance.init(prefs);
      await runBackgroundReleaseCheck(
        prefs: prefs,
        notifications: OsNotificationService.instance,
      );
    } catch (e) {
      debugPrint('[BackgroundReleaseWorker] error: $e');
    }
    // Always return true so transient network errors do not cause retry thrashing.
    return true;
  });
}

/// Executes one polite, time-boxed background check for newly aired anime
/// episodes and newly released manga chapters using shared `SharedPreferences`
/// deduplication keys.
Future<({int animeNotified, int mangaNotified, int animeScheduled})>
    runBackgroundReleaseCheck({
  SharedPreferences? prefs,
  AniListService? aniListService,
  MangaDexService? mangaDexService,
  OsNotificationService? notifications,
  MangaLatestChapterFetcher? customMangaFetcher,
  Duration mangaCheckTimeout = const Duration(seconds: 20),
  DateTime? now,
}) async {
  final effectivePrefs = prefs ?? await SharedPreferences.getInstance();
  final storage = StorageService(effectivePrefs);
  final profile = storage.loadProfile();
  final notifier = notifications ?? OsNotificationService.instance;
  await notifier.init(effectivePrefs);

  int animeNotified = 0;
  int animeScheduled = 0;
  int mangaNotified = 0;

  // 1. Anime check (1 lightweight AniList query for subscribed IDs).
  if (profile.notifyAnimeEpisodes) {
    final subs = storage.loadSubscriptions();
    final subIds = subs.map((a) => a.id).where((id) => id > 0).toSet().toList()..sort();
    if (subIds.isNotEmpty) {
      try {
        final al = aniListService ?? AniListService(client: DohHttpClient());
        final seen = storage.loadSeenEpisodes();
        final episodes = await al
            .getSubscribedEpisodes(
              subIds,
              page: 1,
              perPage: 30,
              includeNsfw: profile.showNsfw,
            )
            .timeout(const Duration(seconds: 15));

        animeNotified = await notifier.notifyNewEpisodes(
          episodes,
          subscribedAnimeIds: subIds.toSet(),
          seenEpisodes: seen,
          enabled: true,
        );

        // Merge fresh nextAiringEpisode metadata returned inside the single query.
        final byId = <int, Anime>{for (final a in subs) a.id: a};
        for (final ep in episodes) {
          if (subIds.contains(ep.anime.id) && ep.anime.nextAiringAt != null) {
            byId[ep.anime.id] = ep.anime;
          }
        }
        animeScheduled = await notifier.scheduleUpcomingEpisodes(
          subscribedAnime: byId.values.toList(),
          subscribedAnimeIds: subIds.toSet(),
          enabled: true,
          now: now,
        );
      } catch (e) {
        debugPrint('[BackgroundReleaseWorker] anime check skipped: $e');
      }
    }
  } else {
    await notifier.cancelScheduledEpisodeAlerts();
  }

  // 2. Manga check (polite, time-boxed <= 20s, batches MangaDex IDs).
  if (profile.notifyMangaChapters) {
    final mangaBookmarks = storage.loadMangaBookmarks();
    if (mangaBookmarks.isNotEmpty) {
      try {
        final bookmarks = BookmarkProvider(storage);
        final history = HistoryProvider(storage);
        mangaNotified = await bookmarks
            .checkFollowedMangaForUpdates(
              mangaDexService: mangaDexService,
              historyProvider: history,
              notifications: notifier,
              notificationsEnabled: true,
              force: true,
              maxConcurrency: 2,
              customFetcher: customMangaFetcher,
            )
            .timeout(mangaCheckTimeout);
      } catch (e) {
        debugPrint('[BackgroundReleaseWorker] manga check skipped/timed out: $e');
      }
    }
  }

  return (
    animeNotified: animeNotified,
    mangaNotified: mangaNotified,
    animeScheduled: animeScheduled,
  );
}

/// Initializes Android WorkManager once on startup. Safe no-op on Windows,
/// other platforms, and in `FLUTTER_TEST`.
Future<void> initializeAndroidBackgroundWorker() async {
  if (!_isAndroidRuntime) return;
  try {
    await Workmanager().initialize(anitubeBackgroundCallbackDispatcher);
  } catch (e) {
    debugPrint('[BackgroundReleaseWorker] initialize error: $e');
  }
}

/// Registers the hourly periodic Android WorkManager task when either alert
/// toggle is enabled, or cancels it cleanly when both toggles are disabled.
/// Safe no-op on Windows, other platforms, and in `FLUTTER_TEST`.
Future<void> syncAndroidBackgroundWorkerSchedule({
  required bool notifyAnime,
  required bool notifyManga,
}) async {
  if (!_isAndroidRuntime) return;
  try {
    if (notifyAnime || notifyManga) {
      await Workmanager().registerPeriodicTask(
        kPeriodicReleaseCheckUniqueName,
        kPeriodicReleaseCheckTaskName,
        frequency: const Duration(hours: 1),
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      );
    } else {
      await Workmanager().cancelByUniqueName(kPeriodicReleaseCheckUniqueName);
    }
  } catch (e) {
    debugPrint('[BackgroundReleaseWorker] schedule sync error: $e');
  }
}
