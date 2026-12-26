class UserProfile {
  final String username;
  final int avatarIndex;
  final String? customAvatarPath;
  final String themeMode; // 'dark', 'light', 'system'
  final double fontSizeScale; // 0.85 to 1.3
  final bool autoPlayNext;
  final String defaultCategory; // 'sub' or 'dub'
  final String defaultQuality; // 'auto', '1080p', '720p'
  final String defaultProvider; // Anime provider: 'MegaPlay (Mirror HD)', 'AnimeGG (Direct MP4)', etc.
  final String defaultLiveActionProvider; // 'all', 'arc018', 'beta_cno', 'onetouchtv', 'asiaflix'
  final String defaultSubtitleProvider; // 'all', 'builtin', 'cno', 'gestdown', 'cc_edatribe', 'subsource', 'opensubtitles', 'opensubtitles_rest', 'yify'
  final String defaultMangaProvider; // 'all', 'mangadex', 'mangaball', 'mangakatana', 'xcomic', 'novel'
  final String ratingSource; // 'all', 'anilist', 'mal', 'kitsu'
  final String aiFilter; // 'all', 'no_ai', 'ai_only'
  final bool useDnsOverHttps;
  final bool showNsfw;
  final bool notifyAnimeEpisodes;
  final bool notifyMangaChapters;
  final String? googleEmail;
  final String? googleName;
  final String? googleRefreshToken;
  final String? googleClientId;
  final String? appwriteProjectId;
  final String? appwriteEndpoint;
  final String? anilistUsername;
  final String? anilistAccessToken;
  final String? malUsername;
  final String? malAccessToken;
  final String? malRefreshToken;
  final String? lastCloudSyncIso;
  final String? customSyncDir;

  UserProfile({
    this.username = 'Anime Fan',
    this.avatarIndex = 0,
    this.customAvatarPath,
    this.themeMode = 'dark',
    this.fontSizeScale = 1.0,
    this.autoPlayNext = true,
    this.defaultCategory = 'sub',
    this.defaultQuality = 'auto',
    this.defaultProvider = 'MegaPlay (Mirror HD)',
    this.defaultLiveActionProvider = 'all',
    this.defaultSubtitleProvider = 'all',
    this.defaultMangaProvider = 'all',
    this.ratingSource = 'all',
    this.aiFilter = 'all',
    this.useDnsOverHttps = false,
    this.showNsfw = false,
    this.notifyAnimeEpisodes = true,
    this.notifyMangaChapters = true,
    this.googleEmail,
    this.googleName,
    this.googleRefreshToken,
    this.googleClientId,
    this.appwriteProjectId,
    this.appwriteEndpoint,
    this.anilistUsername,
    this.anilistAccessToken,
    this.malUsername,
    this.malAccessToken,
    this.malRefreshToken,
    this.lastCloudSyncIso,
    this.customSyncDir,
  });

  bool get isGoogleSignedIn =>
      (googleEmail != null && googleEmail!.isNotEmpty) &&
      (googleRefreshToken != null && googleRefreshToken!.isNotEmpty);

  bool get isAniListConnected =>
      (anilistUsername != null && anilistUsername!.isNotEmpty);

  bool get isMalConnected =>
      (malUsername != null && malUsername!.isNotEmpty);

  UserProfile copyWith({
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
    String? appwriteProjectId,
    String? appwriteEndpoint,
    String? anilistUsername,
    String? anilistAccessToken,
    String? malUsername,
    String? malAccessToken,
    String? malRefreshToken,
    String? lastCloudSyncIso,
    String? customSyncDir,
    bool clearCustomSyncDir = false,
    bool clearGoogleAccount = false,
    bool clearAniList = false,
    bool clearMal = false,
  }) {
    return UserProfile(
      username: username ?? this.username,
      avatarIndex: avatarIndex ?? this.avatarIndex,
      customAvatarPath:
          clearCustomAvatar ? null : (customAvatarPath ?? this.customAvatarPath),
      themeMode: themeMode ?? this.themeMode,
      fontSizeScale: fontSizeScale ?? this.fontSizeScale,
      autoPlayNext: autoPlayNext ?? this.autoPlayNext,
      defaultCategory: defaultCategory ?? this.defaultCategory,
      defaultQuality: defaultQuality ?? this.defaultQuality,
      defaultProvider: defaultProvider ?? this.defaultProvider,
      defaultLiveActionProvider:
          defaultLiveActionProvider ?? this.defaultLiveActionProvider,
      defaultSubtitleProvider:
          defaultSubtitleProvider ?? this.defaultSubtitleProvider,
      defaultMangaProvider: defaultMangaProvider ?? this.defaultMangaProvider,
      ratingSource: ratingSource ?? this.ratingSource,
      aiFilter: aiFilter ?? this.aiFilter,
      useDnsOverHttps: useDnsOverHttps ?? this.useDnsOverHttps,
      showNsfw: showNsfw ?? this.showNsfw,
      notifyAnimeEpisodes: notifyAnimeEpisodes ?? this.notifyAnimeEpisodes,
      notifyMangaChapters: notifyMangaChapters ?? this.notifyMangaChapters,
      googleEmail: clearGoogleAccount ? null : (googleEmail ?? this.googleEmail),
      googleName: clearGoogleAccount ? null : (googleName ?? this.googleName),
      googleRefreshToken:
          clearGoogleAccount ? null : (googleRefreshToken ?? this.googleRefreshToken),
      googleClientId: googleClientId ?? this.googleClientId,
      appwriteProjectId: appwriteProjectId ?? this.appwriteProjectId,
      appwriteEndpoint: appwriteEndpoint ?? this.appwriteEndpoint,
      anilistUsername:
          clearAniList ? null : (anilistUsername ?? this.anilistUsername),
      anilistAccessToken:
          clearAniList ? null : (anilistAccessToken ?? this.anilistAccessToken),
      malUsername: clearMal ? null : (malUsername ?? this.malUsername),
      malAccessToken: clearMal ? null : (malAccessToken ?? this.malAccessToken),
      malRefreshToken: clearMal ? null : (malRefreshToken ?? this.malRefreshToken),
      lastCloudSyncIso:
          clearGoogleAccount ? null : (lastCloudSyncIso ?? this.lastCloudSyncIso),
      customSyncDir:
          clearCustomSyncDir ? null : (customSyncDir ?? this.customSyncDir),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'username': username,
      'avatarIndex': avatarIndex,
      'customAvatarPath': customAvatarPath,
      'themeMode': themeMode,
      'fontSizeScale': fontSizeScale,
      'autoPlayNext': autoPlayNext,
      'defaultCategory': defaultCategory,
      'defaultQuality': defaultQuality,
      'defaultProvider': defaultProvider,
      'defaultLiveActionProvider': defaultLiveActionProvider,
      'defaultSubtitleProvider': defaultSubtitleProvider,
      'defaultMangaProvider': defaultMangaProvider,
      'ratingSource': ratingSource,
      'aiFilter': aiFilter,
      'useDnsOverHttps': useDnsOverHttps,
      'showNsfw': showNsfw,
      'notifyAnimeEpisodes': notifyAnimeEpisodes,
      'notifyMangaChapters': notifyMangaChapters,
      'googleEmail': googleEmail,
      'googleName': googleName,
      'googleRefreshToken': googleRefreshToken,
      'googleClientId': googleClientId,
      'appwriteProjectId': appwriteProjectId,
      'appwriteEndpoint': appwriteEndpoint,
      'anilistUsername': anilistUsername,
      'anilistAccessToken': anilistAccessToken,
      'malUsername': malUsername,
      'malAccessToken': malAccessToken,
      'malRefreshToken': malRefreshToken,
      'lastCloudSyncIso': lastCloudSyncIso,
      'customSyncDir': customSyncDir,
    };
  }

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    return UserProfile(
      username: json['username'] as String? ?? 'Anime Fan',
      avatarIndex: json['avatarIndex'] as int? ?? 0,
      customAvatarPath: json['customAvatarPath'] as String?,
      themeMode: json['themeMode'] as String? ?? 'dark',
      fontSizeScale: (json['fontSizeScale'] as num? ?? 1.0).toDouble(),
      autoPlayNext: json['autoPlayNext'] as bool? ?? true,
      defaultCategory: json['defaultCategory'] as String? ?? 'sub',
      defaultQuality: json['defaultQuality'] as String? ?? 'auto',
      defaultProvider: json['defaultProvider'] as String? ?? 'MegaPlay (Mirror HD)',
      defaultLiveActionProvider:
          json['defaultLiveActionProvider'] as String? ?? 'all',
      defaultSubtitleProvider:
          json['defaultSubtitleProvider'] as String? ?? 'all',
      defaultMangaProvider: json['defaultMangaProvider'] as String? ?? 'all',
      ratingSource: json['ratingSource'] as String? ?? 'all',
      aiFilter: json['aiFilter'] as String? ?? 'all',
      useDnsOverHttps: json['useDnsOverHttps'] as bool? ?? false,
      showNsfw: json['showNsfw'] as bool? ?? false,
      notifyAnimeEpisodes: json['notifyAnimeEpisodes'] as bool? ?? true,
      notifyMangaChapters: json['notifyMangaChapters'] as bool? ?? true,
      googleEmail: json['googleEmail'] as String?,
      googleName: json['googleName'] as String?,
      googleRefreshToken: json['googleRefreshToken'] as String?,
      googleClientId: json['googleClientId'] as String?,
      appwriteProjectId: json['appwriteProjectId'] as String?,
      appwriteEndpoint: json['appwriteEndpoint'] as String?,
      anilistUsername: json['anilistUsername'] as String?,
      anilistAccessToken: json['anilistAccessToken'] as String?,
      malUsername: json['malUsername'] as String?,
      malAccessToken: json['malAccessToken'] as String?,
      malRefreshToken: json['malRefreshToken'] as String?,
      lastCloudSyncIso: json['lastCloudSyncIso'] as String?,
      customSyncDir: json['customSyncDir'] as String?,
    );
  }
}
