import 'package:flutter/material.dart';
import '../core/models/user_profile.dart';
import '../core/services/appwrite_sync_service.dart';
import '../core/services/background_notification_worker.dart';
import '../core/services/doh_http_client.dart';
import '../core/services/google_sync_service.dart';
import '../core/services/os_notification_service.dart';
import '../core/services/storage_service.dart';
import '../core/services/tracker_sync_service.dart';
import 'bookmark_provider.dart';
import 'history_provider.dart';

enum AccountSwitchChoice {
  keepAndMerge,
  clearLocalAndLoadCloud,
  cancel,
}

typedef AccountSwitchPrompt = Future<AccountSwitchChoice> Function(
  String? previousAccountId,
  String newAccountId,
);

class SettingsProvider with ChangeNotifier {
  final StorageService _storage;
  late final GoogleSyncService _syncService;
  late UserProfile _profile;
  bool _isSyncing = false;
  bool _signInCancelled = false;
  BookmarkProvider? _bookmarkProvider;
  HistoryProvider? _historyProvider;
  TrackerSyncService? _activeTracker;

  SettingsProvider(this._storage, {GoogleSyncService? syncService}) {
    _profile = _storage.loadProfile();
    DohHttpClient.setEnabled(_profile.useDnsOverHttps);
    _syncService = syncService ?? GoogleSyncService(_storage);
  }

  /// Cancels any active desktop OAuth sign-in flow immediately and clears the
  /// loading state cleanly without throwing.
  Future<void> cancelPendingSignIn() async {
    _signInCancelled = true;
    final awCancel = AppwriteSyncService.instance.cancelPendingOAuth();
    final gCancel = _syncService.cancelPendingOAuth();
    final tCancel = _activeTracker?.cancelPendingOAuth();
    _isSyncing = false;
    notifyListeners();
    await Future.wait([
      awCancel,
      gCancel,
      ?tCancel,
    ]);
  }

  /// Returns `true` when signing into [newAccountId] would risk merging local
  /// user data left behind by a different previously synced account.
  bool needsAccountSwitchConfirmation(String newAccountId) {
    final prev = _storage.loadLastSyncedAccountId();
    final next = newAccountId.trim().toLowerCase();
    if (prev == null || prev.isEmpty || next.isEmpty) return false;
    if (prev == next) return false;
    return _storage.hasLocalUserData();
  }

  Future<bool> _resolveAccountSwitchIfNeeded({
    required String newAccountId,
    required bool isAppwrite,
    AccountSwitchPrompt? onAccountSwitch,
    AppwriteSyncService? appwriteService,
  }) async {
    final normalized = newAccountId.trim().toLowerCase();
    if (!needsAccountSwitchConfirmation(normalized)) {
      return true;
    }
    final prev = _storage.loadLastSyncedAccountId();
    if (onAccountSwitch == null) {
      if (isAppwrite) await (appwriteService ?? AppwriteSyncService.instance).signOut();
      return false;
    }
    final choice = await onAccountSwitch(prev, normalized);
    if (choice == AccountSwitchChoice.cancel) {
      if (isAppwrite) await (appwriteService ?? AppwriteSyncService.instance).signOut();
      return false;
    }
    if (choice == AccountSwitchChoice.clearLocalAndLoadCloud) {
      await _storage.clearLocalAccountData();
      _bookmarkProvider?.reload();
      _historyProvider?.reload();
    }
    return true;
  }

  void reload() {
    _profile = _storage.loadProfile();
    DohHttpClient.setEnabled(_profile.useDnsOverHttps);
    notifyListeners();
  }

  void attachSyncProviders({
    BookmarkProvider? bookmarks,
    HistoryProvider? history,
  }) {
    if (bookmarks != null) _bookmarkProvider = bookmarks;
    if (history != null) _historyProvider = history;
    GoogleSyncService.attachProviders(bookmarks: bookmarks, history: history);
  }

  UserProfile get profile => _profile;
  GoogleSyncService get syncService => _syncService;
  bool get isSyncing => _isSyncing;
  ThemeMode get themeMode {
    switch (_profile.themeMode) {
      case 'light':
        return ThemeMode.light;
      case 'system':
        return ThemeMode.system;
      case 'dark':
      default:
        return ThemeMode.dark;
    }
  }

  double get fontScale => _profile.fontSizeScale;
  String get username => _profile.username;
  int get avatarIndex => _profile.avatarIndex;
  String? get customAvatarPath => _profile.customAvatarPath;
  bool get autoPlayNext => _profile.autoPlayNext;
  String get defaultCategory => _profile.defaultCategory;
  String get defaultQuality => _profile.defaultQuality;
  String get defaultProvider => _profile.defaultProvider;
  String get defaultLiveActionProvider => _profile.defaultLiveActionProvider;
  String get defaultSubtitleProvider => _profile.defaultSubtitleProvider;
  String get defaultMangaProvider => _profile.defaultMangaProvider;
  String get ratingSource => _profile.ratingSource;
  String get aiFilter => _profile.aiFilter;
  bool get useDnsOverHttps => _profile.useDnsOverHttps;
  bool get showNsfw => _profile.showNsfw;
  bool get notifyAnimeEpisodes => _profile.notifyAnimeEpisodes;
  bool get notifyMangaChapters => _profile.notifyMangaChapters;
  bool get isGoogleSignedIn => _profile.isGoogleSignedIn;
  String? get googleEmail => _profile.googleEmail;
  String? get googleName => _profile.googleName;
  String? get appwriteProjectId => _profile.appwriteProjectId;
  String? get appwriteEndpoint => _profile.appwriteEndpoint;
  bool get isAniListConnected => _profile.isAniListConnected;
  String? get anilistUsername => _profile.anilistUsername;
  bool get isMalConnected => _profile.isMalConnected;
  String? get malUsername => _profile.malUsername;
  String? get lastCloudSyncIso => _profile.lastCloudSyncIso;
  String? get customSyncDir => _profile.customSyncDir;

  Future<void> updateProfile({
    String? username,
    int? avatarIndex,
    String? customAvatarPath,
    bool clearCustomAvatar = false,
    String? themeMode,
    double? fontSizeScale,
    bool? autoPlayNext,
    String? defaultCategory,
    String? defaultQuality,
    String? defaultProvider,
    String? defaultLiveActionProvider,
    String? defaultSubtitleProvider,
    String? defaultMangaProvider,
    String? ratingSource,
    String? aiFilter,
    bool? useDnsOverHttps,
    bool? showNsfw,
    bool? notifyAnimeEpisodes,
    bool? notifyMangaChapters,
    String? googleEmail,
    String? googleName,
    String? googleRefreshToken,
    String? googleClientId,
    String? lastCloudSyncIso,
    String? customSyncDir,
    bool clearCustomSyncDir = false,
    bool clearGoogleAccount = false,
  }) async {
    _profile = _profile.copyWith(
      username: username,
      avatarIndex: avatarIndex,
      customAvatarPath: customAvatarPath,
      clearCustomAvatar: clearCustomAvatar,
      themeMode: themeMode,
      fontSizeScale: fontSizeScale,
      autoPlayNext: autoPlayNext,
      defaultCategory: defaultCategory,
      defaultQuality: defaultQuality,
      defaultProvider: defaultProvider,
      defaultLiveActionProvider: defaultLiveActionProvider,
      defaultSubtitleProvider: defaultSubtitleProvider,
      defaultMangaProvider: defaultMangaProvider,
      ratingSource: ratingSource,
      aiFilter: aiFilter,
      useDnsOverHttps: useDnsOverHttps,
      showNsfw: showNsfw,
      notifyAnimeEpisodes: notifyAnimeEpisodes,
      notifyMangaChapters: notifyMangaChapters,
      googleEmail: googleEmail,
      googleName: googleName,
      googleRefreshToken: googleRefreshToken,
      googleClientId: googleClientId,
      lastCloudSyncIso: lastCloudSyncIso,
      customSyncDir: customSyncDir,
      clearCustomSyncDir: clearCustomSyncDir,
      clearGoogleAccount: clearGoogleAccount,
    );
    DohHttpClient.setEnabled(_profile.useDnsOverHttps);
    if (useDnsOverHttps != null) {
      DohHttpClient.resetAll(clearDns: true);
    }
    notifyListeners();
    await _storage.saveProfile(_profile);
    _syncService.scheduleAutoSync();
  }

  Future<void> toggleShowNsfw(bool value) async {
    await updateProfile(showNsfw: value);
  }

  Future<void> toggleNotifyAnimeEpisodes(bool value) async {
    await updateProfile(notifyAnimeEpisodes: value);
    if (!value) {
      await OsNotificationService.instance.cancelScheduledEpisodeAlerts();
    }
    await syncAndroidBackgroundWorkerSchedule(
      notifyAnime: value,
      notifyManga: _profile.notifyMangaChapters,
    );
  }

  Future<void> toggleNotifyMangaChapters(bool value) async {
    await updateProfile(notifyMangaChapters: value);
    await syncAndroidBackgroundWorkerSchedule(
      notifyAnime: _profile.notifyAnimeEpisodes,
      notifyManga: value,
    );
  }

  /// Default 1-click Google Sign-In via Appwrite Cloud, OR uses custom Google OAuth
  /// client credentials when manually configured in Settings / `google_oauth.json`.
  Future<bool> signInWithGoogle({
    String? clientId,
    String? clientSecret,
    AccountSwitchPrompt? onAccountSwitch,
    AppwriteSyncService? appwriteService,
    Future<({String userId, String email, String? displayName})?> Function()?
        appwriteSignInOverride,
  }) async {
    _signInCancelled = false;
    _isSyncing = true;
    notifyListeners();
    try {
      if (clientId != null && clientId.trim().isNotEmpty) {
        final result = await _syncService.signInWithLoopback(
          clientId: clientId,
          clientSecret: clientSecret,
        );
        if (_signInCancelled || result == null || result.email.trim().isEmpty) {
          return false;
        }
        final accountId = result.email.trim().toLowerCase();
        final proceed = await _resolveAccountSwitchIfNeeded(
          newAccountId: accountId,
          isAppwrite: false,
          onAccountSwitch: onAccountSwitch,
        );
        if (!proceed || _signInCancelled) return false;

        _profile = _profile.copyWith(
          googleClientId: clientId.trim(),
          googleEmail: result.email.trim(),
          googleName: result.displayName,
          googleRefreshToken: result.refreshToken,
        );
        await _storage.saveProfile(_profile);
        await _storage.saveLastSyncedAccountId(accountId);
        await _syncService.syncBidirectional(
          force: true,
          bookmarkProvider: _bookmarkProvider,
          historyProvider: _historyProvider,
        );
        _profile = _storage.loadProfile();
        DohHttpClient.setEnabled(_profile.useDnsOverHttps);
        return true;
      }

      final aw = appwriteService ?? AppwriteSyncService.instance;
      final awRes = appwriteSignInOverride != null
          ? await appwriteSignInOverride()
          : await aw.signInWithGoogle(
              customEndpoint: _profile.appwriteEndpoint,
              customProjectId: _profile.appwriteProjectId,
            );
      if (_signInCancelled || awRes == null || awRes.email.trim().isEmpty) {
        return false;
      }
      final accountId = awRes.email.trim().toLowerCase();
      final proceed = await _resolveAccountSwitchIfNeeded(
        newAccountId: accountId,
        isAppwrite: true,
        onAccountSwitch: onAccountSwitch,
        appwriteService: aw,
      );
      if (!proceed || _signInCancelled) return false;

      _profile = _profile.copyWith(
        googleEmail: awRes.email.trim(),
        googleName: awRes.displayName,
        googleRefreshToken: 'appwrite',
      );
      await _storage.saveProfile(_profile);
      await _storage.saveLastSyncedAccountId(accountId);
      await _syncService.syncBidirectional(
        force: true,
        bookmarkProvider: _bookmarkProvider,
        historyProvider: _historyProvider,
      );
      _profile = _storage.loadProfile();
      DohHttpClient.setEnabled(_profile.useDnsOverHttps);
      return true;
    } finally {
      _isSyncing = false;
      notifyListeners();
    }
  }

  /// Signs in (or registers on first use) using Appwrite Email & Password and immediately syncs.
  Future<bool> signInWithAppwriteEmail({
    required String email,
    required String password,
    AccountSwitchPrompt? onAccountSwitch,
  }) async {
    if (_isSyncing) return false;
    _signInCancelled = false;
    _isSyncing = true;
    notifyListeners();
    try {
      final awRes = await AppwriteSyncService.instance.signInWithEmailPassword(
        email: email,
        password: password,
        customEndpoint: _profile.appwriteEndpoint,
        customProjectId: _profile.appwriteProjectId,
      );
      if (_signInCancelled || awRes == null || awRes.email.trim().isEmpty) {
        return false;
      }
      final accountId = awRes.email.trim().toLowerCase();
      final proceed = await _resolveAccountSwitchIfNeeded(
        newAccountId: accountId,
        isAppwrite: true,
        onAccountSwitch: onAccountSwitch,
      );
      if (!proceed || _signInCancelled) return false;

      _profile = _profile.copyWith(
        googleEmail: awRes.email.trim(),
        googleName: awRes.displayName,
        googleRefreshToken: 'appwrite',
      );
      await _storage.saveProfile(_profile);
      await _storage.saveLastSyncedAccountId(accountId);
      await _syncService.syncBidirectional(
        force: true,
        bookmarkProvider: _bookmarkProvider,
        historyProvider: _historyProvider,
      );
      _profile = _storage.loadProfile();
      DohHttpClient.setEnabled(_profile.useDnsOverHttps);
      return true;
    } finally {
      _isSyncing = false;
      notifyListeners();
    }
  }

  /// Applies active Appwrite session user into profile state.
  Future<void> handleAppwriteSession(
    String? email,
    String? displayName, {
    bool triggerSync = true,
  }) async {
    if (email == null || email.trim().isEmpty) return;
    final cleanEmail = email.trim();
    if (_storage.loadLastSyncedAccountId() == null) {
      await _storage.saveLastSyncedAccountId(cleanEmail);
    }
    if (_profile.googleEmail == cleanEmail && _profile.googleRefreshToken == 'appwrite') {
      return;
    }
    _profile = _profile.copyWith(
      googleEmail: cleanEmail,
      googleName: displayName,
      googleRefreshToken: 'appwrite',
    );
    notifyListeners();
    await _storage.saveProfile(_profile);
    if (triggerSync) {
      await _syncService.syncBidirectional(
        force: true,
        bookmarkProvider: _bookmarkProvider,
        historyProvider: _historyProvider,
      );
      _profile = _storage.loadProfile();
      notifyListeners();
    }
  }

  Future<void> saveAppwriteConfig({
    required String projectId,
    String endpoint = 'https://cloud.appwrite.io/v1',
  }) async {
    final cleanPid = projectId.trim();
    final cleanEp = endpoint.trim().isNotEmpty ? endpoint.trim() : 'https://cloud.appwrite.io/v1';
    _profile = _profile.copyWith(
      appwriteProjectId: cleanPid,
      appwriteEndpoint: cleanEp,
    );
    notifyListeners();
    await _storage.saveProfile(_profile);
    await AppwriteSyncService.instance.initialize(
      customEndpoint: cleanEp,
      customProjectId: cleanPid,
    );
  }

  Future<void> signOutGoogle() async {
    await AppwriteSyncService.instance.signOut();
    GoogleSyncService.resetSessionSyncState();
    _profile = _profile.copyWith(clearGoogleAccount: true);
    notifyListeners();
    await _storage.saveProfile(_profile);
  }

  /// Connects AniList via OAuth2 token/Client ID OR public username read-only sync.
  Future<int> connectAniList({
    String? username,
    String? clientId,
    String? accessToken,
    TrackerSyncService? trackerService,
  }) async {
    _signInCancelled = false;
    _isSyncing = true;
    notifyListeners();
    final tracker = trackerService ?? TrackerSyncService();
    _activeTracker = tracker;
    try {
      String finalUser = (username ?? '').trim();
      String? finalToken = accessToken?.trim();

      if ((finalToken != null && finalToken.isNotEmpty) ||
          (clientId != null && clientId.trim().isNotEmpty)) {
        final authRes = await tracker.signInAniList(
          clientId: clientId,
          directToken: finalToken,
        );
        if (_signInCancelled) return 0;
        if (authRes != null) {
          finalUser = authRes.username;
          finalToken = authRes.accessToken;
        }
      }
      if (finalUser.isEmpty) {
        if (_signInCancelled) return 0;
        throw StateError('AniList username, token, or Client ID is required.');
      }
      _profile = _profile.copyWith(
        anilistUsername: finalUser,
        anilistAccessToken: finalToken,
      );
      await _storage.saveProfile(_profile);
      final count = await tracker.syncAniListAccount(
        _storage,
        username: finalUser,
        accessToken: finalToken,
      );
      _syncService.scheduleAutoSync();
      return count;
    } finally {
      if (identical(_activeTracker, tracker)) _activeTracker = null;
      _isSyncing = false;
      notifyListeners();
    }
  }

  Future<void> signOutAniList() async {
    _profile = _profile.copyWith(clearAniList: true);
    notifyListeners();
    await _storage.saveProfile(_profile);
  }

  /// Connects MyAnimeList via OAuth2 PKCE (`code_challenge_method=plain`).
  Future<int> connectMal({
    required String clientId,
    TrackerSyncService? trackerService,
  }) async {
    _signInCancelled = false;
    _isSyncing = true;
    notifyListeners();
    final tracker = trackerService ?? TrackerSyncService();
    _activeTracker = tracker;
    try {
      final res = await tracker.signInMal(clientId: clientId);
      if (_signInCancelled || res == null) return 0;
      _profile = _profile.copyWith(
        malUsername: res.username,
        malAccessToken: res.accessToken,
        malRefreshToken: res.refreshToken,
      );
      await _storage.saveProfile(_profile);
      final count = await tracker.syncMalAccount(
        _storage,
        accessToken: res.accessToken,
      );
      _syncService.scheduleAutoSync();
      return count;
    } finally {
      if (identical(_activeTracker, tracker)) _activeTracker = null;
      _isSyncing = false;
      notifyListeners();
    }
  }

  Future<void> signOutMal() async {
    _profile = _profile.copyWith(clearMal: true);
    notifyListeners();
    await _storage.saveProfile(_profile);
  }

  /// Syncs connected AniList and/or MyAnimeList accounts manually.
  Future<int> syncTrackersNow({TrackerSyncService? trackerService}) async {
    _isSyncing = true;
    notifyListeners();
    final tracker = trackerService ?? TrackerSyncService();
    int total = 0;
    try {
      if (_profile.isAniListConnected) {
        total += await tracker.syncAniListAccount(
          _storage,
          username: _profile.anilistUsername!,
          accessToken: _profile.anilistAccessToken,
        );
      }
      if (_profile.isMalConnected && (_profile.malAccessToken ?? '').isNotEmpty) {
        total += await tracker.syncMalAccount(
          _storage,
          accessToken: _profile.malAccessToken!,
        );
      }
      return total;
    } finally {
      _isSyncing = false;
      notifyListeners();
    }
  }

  void setDefaultLiveActionProvider(String provider) {
    updateProfile(defaultLiveActionProvider: provider);
  }

  void setDefaultSubtitleProvider(String provider) {
    updateProfile(defaultSubtitleProvider: provider);
  }

  void setDefaultMangaProvider(String provider) {
    updateProfile(defaultMangaProvider: provider);
  }

  Future<bool> syncCloudBidirectional({
    bool force = false,
    BookmarkProvider? bookmarkProvider,
    HistoryProvider? historyProvider,
  }) async {
    if (_isSyncing) return false;
    _isSyncing = true;
    notifyListeners();
    try {
      final ok = await _syncService.syncBidirectional(
        force: force,
        bookmarkProvider: bookmarkProvider ?? _bookmarkProvider,
        historyProvider: historyProvider ?? _historyProvider,
      );
      _profile = _storage.loadProfile();
      DohHttpClient.setEnabled(_profile.useDnsOverHttps);
      return ok;
    } finally {
      _isSyncing = false;
      notifyListeners();
    }
  }

  Future<bool> syncCloudNow() => syncCloudBidirectional(force: true);

  void setDefaultProvider(String provider) {
    updateProfile(defaultProvider: provider);
  }

  void setRatingSource(String source) {
    updateProfile(ratingSource: source);
  }

  void setAiFilter(String filter) {
    updateProfile(aiFilter: filter);
  }

  Future<bool> setCustomSyncFolder(String? dirPath) async {
    if (dirPath == null || dirPath.trim().isEmpty) {
      await updateProfile(clearCustomSyncDir: true);
      return true;
    }
    final clean = dirPath.trim();
    await updateProfile(customSyncDir: clean);
    final ok = await _syncService.syncCustomFolderNow();
    _profile = _storage.loadProfile();
    DohHttpClient.setEnabled(_profile.useDnsOverHttps);
    notifyListeners();
    return ok;
  }

  void setThemeMode(String mode) {
    updateProfile(themeMode: mode);
  }

  void setFontScale(double scale) {
    updateProfile(fontSizeScale: scale);
  }

  void toggleAutoPlayNext(bool value) {
    updateProfile(autoPlayNext: value);
  }

  void setDefaultCategory(String category) {
    updateProfile(defaultCategory: category);
  }

  void toggleDnsOverHttps(bool value) {
    updateProfile(useDnsOverHttps: value);
  }

  String exportBackupJson() {
    return _storage.exportBackupJson();
  }

  Future<bool> importBackupJson(String rawJson) async {
    final ok = await _storage.importBackupJson(rawJson);
    if (ok) {
      _profile = _storage.loadProfile();
      DohHttpClient.setEnabled(_profile.useDnsOverHttps);
      DohHttpClient.resetAll(clearDns: true);
      notifyListeners();
    }
    return ok;
  }
}
