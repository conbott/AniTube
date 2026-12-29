import 'dart:io' show File, FileMode, Platform;
import 'dart:async';
import 'dart:ui' show PointerDeviceKind;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show DeviceOrientation, SystemChrome;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fvp/fvp.dart' as fvp;
import 'core/services/storage_service.dart';
import 'core/services/anilist_service.dart';
import 'core/services/appwrite_sync_service.dart';
import 'core/services/background_notification_worker.dart';
import 'core/services/doh_http_client.dart';
import 'core/services/google_sync_service.dart';
import 'core/services/hianime_scraper.dart';
import 'core/services/gogo_scraper.dart';
import 'core/services/animegg_scraper.dart';
import 'core/services/download_service.dart';
import 'core/services/os_notification_service.dart';
import 'core/theme/app_theme.dart';
import 'providers/settings_provider.dart';
import 'providers/bookmark_provider.dart';
import 'providers/history_provider.dart';
import 'providers/anime_provider.dart';
import 'providers/player_provider.dart';
import 'providers/download_provider.dart';
import 'ui/screens/main_nav_screen.dart';

void _logError(String msg) {
  try {
    File('startup_error.log').writeAsStringSync('$msg\n', mode: FileMode.append);
  } catch (_) {}
}

Future<void> _restoreAppwriteSessionAsync(
  SettingsProvider settingsProvider, {
  String? customEndpoint,
  String? customProjectId,
}) async {
  try {
    await AppwriteSyncService.instance.initialize(
      customEndpoint: customEndpoint,
      customProjectId: customProjectId,
    );
    final activeAw = await AppwriteSyncService.instance.getCurrentUser();
    if (activeAw != null) {
      await settingsProvider.handleAppwriteSession(
        activeAw.email,
        activeAw.displayName,
        triggerSync: false,
      );
    }
  } catch (e) {
    _logError('Async Appwrite session restore skipped: $e');
  }
}

void main() async {
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    _logError('WidgetsFlutterBinding initialized');

    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
      ]);
    }

    FlutterError.onError = (FlutterErrorDetails details) {
      _logError('FlutterError: ${details.exceptionAsString()}\n${details.stack}');
    };

    // Enable video playback with native HLS (.m3u8) & multi-platform support
    try {
      final isAndroid = !kIsWeb && Platform.isAndroid;
      fvp.registerWith(options: {
        'platforms': ['windows', 'android', 'linux', 'macos'],
        'video.decoders': isAndroid
            ? ['AMediaCodec:copy=1', 'FFmpeg']
            : ['D3D11', 'DXVA', 'NVDEC', 'FFmpeg'],
        'lowLatency': 0,
        'player': {
          'avio.reconnect': '1',
          'avio.reconnect_streamed': '1',
          'avio.reconnect_delay_max': '3',
          'avio.rw_timeout': '8000000',
          'buffer': '2000+60000',
          'demux.buffer.ranges': '8',
        },
      });
      _logError('FVP (MDK) registered successfully');
    } catch (e, st) {
      _logError('FVP registration error: $e\n$st');
    }

    // Initialize Local Storage & restore durable local backup snapshot if needed
    _logError('Initializing StorageService...');
    final storage = await StorageService.init();
    final prefs = await SharedPreferences.getInstance();
    await OsNotificationService.instance.init(prefs);
    await initializeAndroidBackgroundWorker();
    final settingsProvider = SettingsProvider(storage);
    await syncAndroidBackgroundWorkerSchedule(
      notifyAnime: settingsProvider.notifyAnimeEpisodes,
      notifyManga: settingsProvider.notifyMangaChapters,
    );
    final bookmarkProvider = BookmarkProvider(storage);
    final historyProvider = HistoryProvider(storage);
    settingsProvider.attachSyncProviders(
      bookmarks: bookmarkProvider,
      history: historyProvider,
    );

    // Capture Appwrite config for non-blocking post-runApp session restore
    final initProf = storage.loadProfile();

    try {
      await GoogleSyncService(storage).mergeFromLocalSnapshot();
      settingsProvider.reload();
      bookmarkProvider.reload();
      historyProvider.reload();
    } catch (_) {}
    DohHttpClient.setEnabled(settingsProvider.useDnsOverHttps);
    final initialNsfw = settingsProvider.showNsfw;
    if (settingsProvider.isGoogleSignedIn) {
      final lastSig = storage.loadLastSyncedCloudSignature();
      GoogleSyncService.pendingChangesNotifier.value =
          lastSig != null && lastSig != storage.computeSyncStateSignature();
    }
    _logError('StorageService initialized');

    // Initialize Network & Scraper Services
    final aniListService = AniListService(client: DohHttpClient());
    final hianimeScraper = HiAnimeScraper();
    final gogoScraper = GogoScraper();
    final animeggScraper = AnimeggScraper();
    final downloadService = DownloadService();
    final animeProvider = AnimeProvider(aniListService, storage: storage)
      ..attachNotificationHooks(
        bookmarks: bookmarkProvider,
        settings: settingsProvider,
        notifications: OsNotificationService.instance,
        onPeriodicRefresh: () {
          unawaited(
            bookmarkProvider.checkFollowedMangaForUpdates(
              historyProvider: historyProvider,
              notifications: OsNotificationService.instance,
              notificationsEnabled: settingsProvider.notifyMangaChapters,
            ),
          );
        },
      )
      ..setIncludeNsfw(initialNsfw, reload: false)
      ..startAutoRefreshTimer(interval: const Duration(minutes: 30))
      ..fetchHomeData();

    runApp(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settingsProvider),
          ChangeNotifierProvider.value(value: bookmarkProvider),
          ChangeNotifierProvider.value(value: historyProvider),
          ChangeNotifierProvider(create: (_) => DownloadProvider(storage, downloadService)),
          ChangeNotifierProvider.value(value: animeProvider),
          ChangeNotifierProvider(
            create: (_) => PlayerProvider(
              hianimeScraper,
              aniListService: aniListService,
              gogoScraper: gogoScraper,
              animeggScraper: animeggScraper,
            ),
          ),
        ],
        child: const AniTubeApp(),
      ),
    );
    _logError('runApp called successfully');

    unawaited(
      _restoreAppwriteSessionAsync(
        settingsProvider,
        customEndpoint: initProf.appwriteEndpoint,
        customProjectId: initProf.appwriteProjectId,
      ),
    );
  }, (error, stack) {
    _logError('Uncaught zone error: $error\n$stack');
  });
}

class AppScrollBehavior extends MaterialScrollBehavior {
  const AppScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
        PointerDeviceKind.unknown,
      };
}

class AniTubeApp extends StatelessWidget {
  const AniTubeApp({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = Provider.of<SettingsProvider>(context);

    return MaterialApp(
      title: 'AniTube',
      debugShowCheckedModeBanner: false,
      scrollBehavior: const AppScrollBehavior(),
      theme: AppTheme.lightTheme(fontScale: settings.fontScale),
      darkTheme: AppTheme.darkTheme(fontScale: settings.fontScale),
      themeMode: settings.themeMode,
      home: const _LifecycleSyncGate(child: MainNavScreen()),
    );
  }
}

/// Flushes pending cloud sync changes automatically on app background/exit
/// when unsynced local changes exist since the last 5-minute sync batch.
class _LifecycleSyncGate extends StatefulWidget {
  final Widget child;
  const _LifecycleSyncGate({required this.child});

  @override
  State<_LifecycleSyncGate> createState() => _LifecycleSyncGateState();
}

class _LifecycleSyncGateState extends State<_LifecycleSyncGate> {
  AppLifecycleListener? _listener;

  @override
  void initState() {
    super.initState();
    _listener = AppLifecycleListener(
      onPause: _flushIfPending,
      onDetach: _flushIfPending,
    );
  }

  void _flushIfPending() {
    if (!GoogleSyncService.pendingChangesNotifier.value) return;
    try {
      final settings = Provider.of<SettingsProvider>(context, listen: false);
      if (settings.isGoogleSignedIn && !settings.isSyncing) {
        unawaited(settings.syncCloudNow());
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _listener?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
