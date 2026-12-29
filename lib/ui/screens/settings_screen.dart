import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/constants/app_colors.dart';
import '../../core/services/appwrite_sync_service.dart';
import '../../core/services/download_service.dart';
import '../../core/services/google_oauth_helper.dart';
import '../../core/services/google_sync_service.dart';
import '../../core/services/os_notification_service.dart';
import '../../core/services/storage_service.dart';
import '../../core/services/torrent_rss_service.dart';
import '../../core/services/update_check_service.dart';
import '../../providers/anime_provider.dart';
import '../../providers/download_provider.dart';
import '../../providers/settings_provider.dart';
import '../../providers/bookmark_provider.dart';
import '../../providers/history_provider.dart';
import '../widgets/ai_filter_dropdown.dart';
import '../widgets/magnet_handoff_dialog.dart';
import '../widgets/rating_source_selector.dart';

class SettingsScreen extends StatelessWidget {
  final TorrentRssService? torrentRssService;

  const SettingsScreen({super.key, this.torrentRssService});

  @override
  Widget build(BuildContext context) {
    final settings = Provider.of<SettingsProvider>(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isPortrait = MediaQuery.sizeOf(context).width < 600;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        children: [
          // Section: Appearance
          _buildSectionHeader('Appearance', isDark),
          Card(
            child: Column(
              children: [
                _buildResponsiveSettingTile(
                  context: context,
                  icon: Icons.palette_outlined,
                  title: 'Theme Mode',
                  subtitle: settings.profile.themeMode == 'dark'
                      ? 'OLED Dark (Default)'
                      : settings.profile.themeMode == 'light'
                          ? 'Light Mode'
                          : 'System Default',
                  control: DropdownButton<String>(
                    value: settings.profile.themeMode,
                    isExpanded: isPortrait,
                    dropdownColor: isDark ? AppColors.darkCard : AppColors.lightCard,
                    underline: const SizedBox(),
                    items: const [
                      DropdownMenuItem(
                        value: 'dark',
                        child: Text('OLED Dark', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'light',
                        child: Text('Light', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'system',
                        child: Text('System', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                    ],
                    onChanged: (val) {
                      if (val != null) settings.setThemeMode(val);
                    },
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Section: Accessibility & Typography
          _buildSectionHeader('Accessibility & Font Size', isDark),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Expanded(
                        child: Text(
                          'Font Size Scaling',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${(settings.fontScale * 100).round()}%',
                        style: const TextStyle(
                          color: AppColors.lemonGreen,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      activeTrackColor: AppColors.lemonGreen,
                      thumbColor: AppColors.lemonGreen,
                    ),
                    child: Slider(
                      value: settings.fontScale,
                      min: 0.85,
                      max: 1.30,
                      divisions: 3,
                      onChanged: (val) => settings.setFontScale(val),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: isDark ? AppColors.darkBackground : AppColors.lightBackground,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Preview: The quick brown fox jumps over the lazy dog. AniTube font scaling is responsive.',
                      style: TextStyle(
                        fontSize: 13 * settings.fontScale,
                        color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Section: Playback & Streaming
          _buildSectionHeader('Playback & Streaming', isDark),
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.skip_next_outlined),
                  title: const Text('Auto-Play Next Episode'),
                  subtitle: const Text('Automatically start next episode on finish'),
                  value: settings.autoPlayNext,
                  activeTrackColor: AppColors.lemonGreen,
                  activeThumbColor: Colors.black,
                  onChanged: (val) => settings.toggleAutoPlayNext(val),
                ),
                const Divider(height: 1),
                _buildResponsiveSettingTile(
                  context: context,
                  icon: Icons.subtitles_outlined,
                  title: 'Preferred Audio Track',
                  subtitle: settings.defaultCategory.toUpperCase(),
                  control: SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'sub', label: Text('SUB')),
                      ButtonSegment(value: 'dub', label: Text('DUB')),
                    ],
                    selected: {settings.defaultCategory},
                    onSelectionChanged: (val) {
                      settings.setDefaultCategory(val.first);
                    },
                  ),
                ),
                const Divider(height: 1),
                _buildResponsiveSettingTile(
                  context: context,
                  icon: Icons.hd_outlined,
                  title: 'Default Quality',
                  subtitle: settings.defaultQuality.toUpperCase(),
                  control: DropdownButton<String>(
                    value: const ['auto', '1080p', '720p'].contains(settings.defaultQuality)
                        ? settings.defaultQuality
                        : 'auto',
                    isExpanded: isPortrait,
                    dropdownColor: isDark ? AppColors.darkCard : AppColors.lightCard,
                    underline: const SizedBox(),
                    items: const [
                      DropdownMenuItem(
                        value: 'auto',
                        child: Text('Auto (Recommended)', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: '1080p',
                        child: Text('1080p (FHD)', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: '720p',
                        child: Text('720p (HD)', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                    ],
                    onChanged: (val) {
                      if (val != null) {
                        settings.updateProfile(defaultQuality: val);
                      }
                    },
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Section: Separated Service Providers (By Media Type & Subtitles)
          _buildSectionHeader('Service Providers (Separated by Section)', isDark),
          Card(
            child: Column(
              children: [
                _buildResponsiveSettingTile(
                  context: context,
                  icon: Icons.live_tv_rounded,
                  title: 'Anime Streaming Server',
                  subtitle: settings.defaultProvider,
                  control: DropdownButton<String>(
                    value: const [
                      'MegaPlay (Mirror HD)',
                      'AnimeGG (Direct MP4)',
                      'Vidstream-1 (Fast HD)',
                      'Gogo-1 (Direct HD)',
                      'Vidstream-2 (Backup)',
                      'Beta Cno (Fallback)',
                    ].contains(settings.defaultProvider)
                        ? settings.defaultProvider
                        : 'MegaPlay (Mirror HD)',
                    isExpanded: isPortrait,
                    dropdownColor: isDark ? AppColors.darkCard : AppColors.lightCard,
                    underline: const SizedBox(),
                    items: const [
                      DropdownMenuItem(
                        value: 'MegaPlay (Mirror HD)',
                        child: Text('MegaPlay (Mirror HD)', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'Vidstream-1 (Fast HD)',
                        child: Text('Vidstream-1 (Fast HD)', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'AnimeGG (Direct MP4)',
                        child: Text('AnimeGG (Direct MP4)', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'Gogo-1 (Direct HD)',
                        child: Text('Gogo-1 (Direct HD)', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'Vidstream-2 (Backup)',
                        child: Text('Vidstream-2 (Backup)', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'Beta Cno (Fallback)',
                        child: Text('Beta Cno (Fallback)', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                    ],
                    onChanged: (val) {
                      if (val != null) settings.setDefaultProvider(val);
                    },
                  ),
                ),
                const Divider(height: 1),
                _buildResponsiveSettingTile(
                  context: context,
                  icon: Icons.movie_filter_outlined,
                  title: 'Live Action Source',
                  subtitle: switch (settings.defaultLiveActionProvider) {
                    'arc018' => 'Arc018 (Movies, Series & Cartoons)',
                    'beta_cno' || 'cinecat' => 'Beta Cno (TMDB Discovery)',
                    'onetouchtv' => 'OneTouchTV (Loklok HLS)',
                    'asiaflix' => 'AsiaFlix (Multi-Mirror)',
                    _ => 'All (Arc018 + Beta Cno Default)',
                  },
                  control: DropdownButton<String>(
                    value: const ['all', 'arc018', 'beta_cno', 'onetouchtv', 'asiaflix']
                            .contains(settings.defaultLiveActionProvider)
                        ? settings.defaultLiveActionProvider
                        : (settings.defaultLiveActionProvider == 'cinecat'
                            ? 'beta_cno'
                            : 'all'),
                    isExpanded: isPortrait,
                    dropdownColor: isDark ? AppColors.darkCard : AppColors.lightCard,
                    underline: const SizedBox(),
                    items: const [
                      DropdownMenuItem(
                        value: 'all',
                        child: Text('All (Arc018 + Beta Cno)', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'arc018',
                        child: Text('Arc018', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'beta_cno',
                        child: Text('Beta Cno', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'onetouchtv',
                        child: Text('OneTouchTV', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'asiaflix',
                        child: Text('AsiaFlix', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                    ],
                    onChanged: (val) {
                      if (val != null) settings.setDefaultLiveActionProvider(val);
                    },
                  ),
                ),
                const Divider(height: 1),
                _buildResponsiveSettingTile(
                  context: context,
                  icon: Icons.closed_caption_outlined,
                  title: 'Subtitle Provider',
                  subtitle: switch (settings.defaultSubtitleProvider) {
                    'builtin' => 'Built-in Server Tracks',
                    'cno' => 'Beta.cno (OS + Addic7ed)',
                    'gestdown' => 'Gestdown (TV Subtitles)',
                    'cc_edatribe' => 'Anime CC (Edatribe)',
                    'subsource' => 'SubSource',
                    'opensubtitles' => 'OpenSubtitles v3',
                    'opensubtitles_rest' => 'OpenSubtitles Archive',
                    'yify' => 'YIFY / YTS Subtitles',
                    _ => 'All Subtitle Providers',
                  },
                  control: DropdownButton<String>(
                    value: const [
                      'all',
                      'builtin',
                      'cno',
                      'gestdown',
                      'cc_edatribe',
                      'subsource',
                      'opensubtitles',
                      'opensubtitles_rest',
                      'yify',
                    ].contains(settings.defaultSubtitleProvider)
                        ? settings.defaultSubtitleProvider
                        : 'all',
                    isExpanded: isPortrait,
                    dropdownColor: isDark ? AppColors.darkCard : AppColors.lightCard,
                    underline: const SizedBox(),
                    items: const [
                      DropdownMenuItem(
                        value: 'all',
                        child: Text('All Sources', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'builtin',
                        child: Text('Built-in Server', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'cno',
                        child: Text('Beta.cno', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'gestdown',
                        child: Text('Gestdown', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'cc_edatribe',
                        child: Text('Anime CC', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'subsource',
                        child: Text('SubSource', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'opensubtitles',
                        child: Text('OpenSubtitles v3', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'opensubtitles_rest',
                        child: Text('OpenSubtitles Archive', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'yify',
                        child: Text('YIFY / YTS', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                    ],
                    onChanged: (val) {
                      if (val != null) settings.setDefaultSubtitleProvider(val);
                    },
                  ),
                ),
                const Divider(height: 1),
                _buildResponsiveSettingTile(
                  context: context,
                  icon: Icons.menu_book_outlined,
                  title: 'Manga & Novels Source',
                  subtitle: switch (settings.defaultMangaProvider) {
                    'mangadex' => 'MangaDex',
                    'mangaball' => 'MangaBall',
                    'mangakatana' => 'MangaKatana',
                    'xcomic' => 'XComic',
                    'novel' => 'Novels (Light Novels)',
                    _ => 'All Manga & Novel Sources',
                  },
                  control: DropdownButton<String>(
                    value: const [
                      'all',
                      'mangadex',
                      'mangaball',
                      'mangakatana',
                      'xcomic',
                      'novel',
                    ].contains(settings.defaultMangaProvider)
                        ? settings.defaultMangaProvider
                        : 'all',
                    isExpanded: isPortrait,
                    dropdownColor: isDark ? AppColors.darkCard : AppColors.lightCard,
                    underline: const SizedBox(),
                    items: const [
                      DropdownMenuItem(
                        value: 'all',
                        child: Text('All Sources', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'mangadex',
                        child: Text('MangaDex', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'mangaball',
                        child: Text('MangaBall', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'mangakatana',
                        child: Text('MangaKatana', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'xcomic',
                        child: Text('XComic', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'novel',
                        child: Text('Novels', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                    ],
                    onChanged: (val) {
                      if (val != null) settings.setDefaultMangaProvider(val);
                    },
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Section: Network & Privacy
          _buildSectionHeader('Network, Content & Privacy', isDark),
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.security_outlined),
                  title: const Text('DNS over HTTPS (1.1.1.1)'),
                  subtitle: const Text('Bypass ISP DNS blocks on streaming servers'),
                  value: settings.useDnsOverHttps,
                  activeTrackColor: AppColors.lemonGreen,
                  activeThumbColor: Colors.black,
                  onChanged: (val) => settings.toggleDnsOverHttps(val),
                ),
                const Divider(height: 1),
                SwitchListTile(
                  secondary: const Icon(Icons.visibility_off_outlined),
                  title: const Text('Include NSFW (18+) Content'),
                  subtitle: const Text(
                    'Show mature / Hentai titles across Home, Movies, Search, Manga & News (Default: Off)',
                  ),
                  value: settings.showNsfw,
                  activeTrackColor: AppColors.lemonGreen,
                  activeThumbColor: Colors.black,
                  onChanged: (val) async {
                    await settings.toggleShowNsfw(val);
                    if (context.mounted) {
                      Provider.of<AnimeProvider>(context, listen: false).setIncludeNsfw(val);
                    }
                  },
                ),
                const Divider(height: 1),
                _buildResponsiveSettingTile(
                  context: context,
                  icon: Icons.star_outline_rounded,
                  title: 'Rating Database Source',
                  subtitle: 'Choose All (AL + MAL), AniList only, MAL only, or Kitsu',
                  control: const RatingSourceDropdown(compact: false),
                ),
                const Divider(height: 1),
                _buildResponsiveSettingTile(
                  context: context,
                  icon: Icons.auto_awesome_outlined,
                  title: 'AI-Generated Works Filter',
                  subtitle: 'Show All, Hide AI-generated works, or isolate AI Only across tabs',
                  control: const AiFilterDropdown(compact: false),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Section: Notifications
          _buildSectionHeader('Notifications', isDark),
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.notifications_active_outlined),
                  title: const Text('New Anime Episode Alerts'),
                  subtitle: const Text('Notify when followed anime release new episodes'),
                  value: settings.notifyAnimeEpisodes,
                  activeTrackColor: AppColors.lemonGreen,
                  activeThumbColor: Colors.black,
                  onChanged: (val) => settings.toggleNotifyAnimeEpisodes(val),
                ),
                const Divider(height: 1),
                SwitchListTile(
                  secondary: const Icon(Icons.menu_book_outlined),
                  title: const Text('New Manga Chapter Alerts'),
                  subtitle: const Text('Notify when followed manga release new chapters'),
                  value: settings.notifyMangaChapters,
                  activeTrackColor: AppColors.lemonGreen,
                  activeThumbColor: Colors.black,
                  onChanged: (val) => settings.toggleNotifyMangaChapters(val),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.send_outlined),
                  title: const Text('Send Test Notification'),
                  subtitle: const Text('Verify Android notification bar / Windows Action Center'),
                  trailing: ElevatedButton(
                    onPressed: () async {
                      final sent = await OsNotificationService.instance.sendTestNotification();
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            sent
                                ? 'Test notification sent!'
                                : 'Notifications are unavailable on this platform or permission was denied.',
                          ),
                        ),
                      );
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.lemonGreen,
                      foregroundColor: Colors.black,
                    ),
                    child: const Text(
                      'Test',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.info_outline_rounded,
                        size: 16,
                        color: isDark
                            ? AppColors.darkTextSecondary
                            : AppColors.lightTextSecondary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          (!kIsWeb && Platform.isAndroid)
                              ? 'Checks in the background about every hour even when AniTube is closed, plus scheduled airing alerts.'
                              : 'Checks while AniTube is open and on launch.',
                          style: TextStyle(
                            fontSize: 12,
                            color: isDark
                                ? AppColors.darkTextSecondary
                                : AppColors.lightTextSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Section: Downloads, Torrents & Magnet Hand-Off
          _buildSectionHeader('Downloads, Torrents & Magnet Hand-Off', isDark),
          Card(
            child: Column(
              children: [
                const _OfflineDownloadFolderTile(),
                const Divider(height: 1),
                _CustomTorrentRssCard(
                  rssService: torrentRssService,
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Section: Appwrite Cloud & Google Account Sync
          _buildSectionHeader('Appwrite Cloud & Google Account Sync', isDark),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        settings.isGoogleSignedIn
                            ? Icons.cloud_done_rounded
                            : Icons.cloud_off_rounded,
                        color: settings.isGoogleSignedIn ? AppColors.lemonGreen : Colors.grey,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              settings.isGoogleSignedIn
                                  ? (settings.googleName?.isNotEmpty == true
                                      ? settings.googleName!
                                      : (settings.googleEmail ?? 'Connected Google Account'))
                                  : 'Local-Only Storage (Default)',
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                            ),
                            Text(
                              settings.isGoogleSignedIn
                                  ? '${settings.googleEmail ?? "Synced"} • ${settings.profile.googleRefreshToken == "appwrite" ? "Appwrite Cloud" : "Google Drive"}'
                                      '${settings.lastCloudSyncIso != null ? " • Last sync: ${settings.lastCloudSyncIso!.split("T").first}" : ""}'
                                  : 'Sign in with Google via Appwrite Cloud (or custom OAuth override) to sync history, subs, Live Action & watch time.',
                              style: TextStyle(
                                fontSize: 12,
                                color: isDark
                                    ? AppColors.darkTextSecondary
                                    : AppColors.lightTextSecondary,
                              ),
                            ),
                            if (settings.isGoogleSignedIn)
                              ValueListenableBuilder<bool>(
                                valueListenable: GoogleSyncService.pendingChangesNotifier,
                                builder: (_, hasPending, _) {
                                  return Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Text(
                                      hasPending
                                          ? 'Unsynced changes pending — tap Sync Now before switching off (or wait for the 5-min auto-sync).'
                                          : 'Up to date • Syncs every 5 min when data changes, or tap Sync Now anytime.',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: hasPending ? FontWeight.w600 : FontWeight.normal,
                                        color: hasPending
                                            ? Colors.amberAccent
                                            : (isDark
                                                ? AppColors.darkTextMuted
                                                : AppColors.lightTextMuted),
                                      ),
                                    ),
                                  );
                                },
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (!settings.isGoogleSignedIn) ...[
                        ElevatedButton.icon(
                          onPressed: settings.isSyncing
                              ? () => settings.cancelPendingSignIn()
                              : () => _handleGoogleSignIn(context, settings),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: settings.isSyncing
                                ? const Color(0xFF2B2B2B)
                                : Colors.white,
                            foregroundColor: settings.isSyncing
                                ? Colors.white
                                : const Color(0xFF1F1F1F),
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                          ),
                          icon: settings.isSyncing
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: AppColors.lemonGreen,
                                  ),
                                )
                              : const Icon(Icons.g_mobiledata_rounded, size: 22, color: Color(0xFF4285F4)),
                          label: Text(
                            settings.isSyncing ? 'Cancel Sign-In' : 'Sign in with Google',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: settings.isSyncing
                              ? null
                              : () => _showAppwriteEmailDialog(context, settings),
                          icon: const Icon(Icons.alternate_email_rounded, size: 15),
                          label: const Text('Email Sign-In'),
                        ),
                        OutlinedButton.icon(
                          onPressed: settings.isSyncing
                              ? null
                              : () => _showAppwriteConfigDialog(context, settings),
                          icon: const Icon(Icons.cloud_outlined, size: 15),
                          label: const Text('Appwrite Project Setup'),
                        ),
                        TextButton.icon(
                          onPressed: settings.isSyncing
                              ? null
                              : () => _showGoogleSignInSetupDialog(context, settings),
                          icon: const Icon(Icons.tune_rounded, size: 15),
                          label: const Text('Custom OAuth (Advanced)'),
                        ),
                      ] else ...[
                        ElevatedButton.icon(
                          onPressed: settings.isSyncing
                              ? null
                              : () async {
                                  final ok = await settings.syncCloudNow();
                                  if (!context.mounted) return;
                                  Provider.of<BookmarkProvider>(context, listen: false).reload();
                                  Provider.of<HistoryProvider>(context, listen: false).reload();
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        ok
                                            ? 'Synced successfully!'
                                            : 'Cloud sync failed (check Appwrite database/network).',
                                      ),
                                    ),
                                  );
                                },
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.lemonGreen,
                            foregroundColor: Colors.black,
                          ),
                          icon: const Icon(Icons.sync_rounded, size: 17),
                          label: Text(
                            settings.isSyncing ? 'Syncing...' : 'Sync Now',
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: settings.isSyncing
                              ? null
                              : () => _handleGoogleSignIn(context, settings, forcePrompt: true),
                          icon: const Icon(Icons.switch_account_outlined, size: 17),
                          label: const Text('Switch Account'),
                        ),
                        OutlinedButton.icon(
                          onPressed: settings.isSyncing
                              ? null
                              : () => settings.signOutGoogle(),
                          icon: const Icon(Icons.logout_rounded, size: 17),
                          label: const Text('Disconnect'),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Section: Direct AniList & MyAnimeList Account Sync
          _buildSectionHeader('AniList & MyAnimeList Sync (No Third-Party DB)', isDark),
          Card(
            child: Column(
              children: [
                _buildResponsiveSettingTile(
                  context: context,
                  icon: Icons.auto_stories_rounded,
                  iconColor: settings.isAniListConnected ? AppColors.lemonGreen : Colors.grey,
                  title: settings.isAniListConnected
                      ? 'AniList: ${settings.anilistUsername}'
                      : 'AniList Account',
                  subtitle: settings.isAniListConnected
                      ? 'Connected • Sync bookmarks & watched episodes'
                      : 'Sign in with AniList token/OAuth or username to sync Anime & Manga lists',
                  control: settings.isAniListConnected
                      ? Wrap(
                          spacing: 6,
                          children: [
                            TextButton(
                              onPressed: settings.isSyncing
                                  ? null
                                  : () async {
                                      final n = await settings.syncTrackersNow();
                                      if (!context.mounted) return;
                                      Provider.of<BookmarkProvider>(context, listen: false).reload();
                                      Provider.of<HistoryProvider>(context, listen: false).reload();
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(content: Text('AniList synced ($n new items)')),
                                      );
                                    },
                              child: const Text('Sync'),
                            ),
                            TextButton(
                              onPressed: () => settings.signOutAniList(),
                              child: const Text('Disconnect'),
                            ),
                          ],
                        )
                      : ElevatedButton(
                          onPressed: () => _showAniListConnectDialog(context, settings),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.lemonGreen,
                            foregroundColor: Colors.black,
                          ),
                          child: const Text('Connect', style: TextStyle(fontWeight: FontWeight.bold)),
                        ),
                ),
                const Divider(height: 1),
                _buildResponsiveSettingTile(
                  context: context,
                  icon: Icons.list_alt_rounded,
                  iconColor: settings.isMalConnected ? AppColors.lemonGreen : Colors.grey,
                  title: settings.isMalConnected
                      ? 'MyAnimeList: ${settings.malUsername}'
                      : 'MyAnimeList (MAL) Account',
                  subtitle: settings.isMalConnected
                      ? 'Connected • Two-way MAL v2 OAuth sync active'
                      : 'Sign in via MyAnimeList OAuth2 PKCE to sync your MAL list directly',
                  control: settings.isMalConnected
                      ? Wrap(
                          spacing: 6,
                          children: [
                            TextButton(
                              onPressed: settings.isSyncing
                                  ? null
                                  : () async {
                                      final n = await settings.syncTrackersNow();
                                      if (!context.mounted) return;
                                      Provider.of<BookmarkProvider>(context, listen: false).reload();
                                      Provider.of<HistoryProvider>(context, listen: false).reload();
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(content: Text('MAL synced ($n new items)')),
                                      );
                                    },
                              child: const Text('Sync'),
                            ),
                            TextButton(
                              onPressed: () => settings.signOutMal(),
                              child: const Text('Disconnect'),
                            ),
                          ],
                        )
                      : OutlinedButton(
                          onPressed: () => _showMalConnectDialog(context, settings),
                          child: const Text('Connect'),
                        ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Section: Backup, Restore & Zero-Setup Cloud Folder Sync
          _buildSectionHeader('Easy Cloud Folder Auto-Sync & Backup', isDark),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: Icon(
                    settings.customSyncDir != null ? Icons.folder_copy_rounded : Icons.create_new_folder_outlined,
                    color: AppColors.lemonGreen,
                  ),
                  title: const Text('Cloud Folder Auto-Sync (Zero Login)'),
                  subtitle: Text(
                    settings.customSyncDir != null
                        ? 'Auto-syncing to: ${settings.customSyncDir}'
                        : 'One-click sync via OneDrive, Google Drive Desktop, Dropbox, or any folder — no OAuth setup needed',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: settings.customSyncDir != null
                      ? IconButton(
                          icon: const Icon(Icons.clear, size: 18),
                          tooltip: 'Disable folder sync',
                          onPressed: () => settings.setCustomSyncFolder(null),
                        )
                      : const Icon(Icons.chevron_right),
                  onTap: () => _showFolderSyncDialog(context, settings),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.upload_file_rounded, color: AppColors.lemonGreen),
                  title: const Text('Export Backup to Clipboard'),
                  subtitle: const Text('Copy Subscriptions, Watch History & Profile as JSON'),
                  trailing: const Icon(Icons.copy_rounded, size: 18),
                  onTap: () async {
                    final json = settings.exportBackupJson();
                    await Clipboard.setData(ClipboardData(text: json));
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Backup JSON copied to clipboard!')),
                      );
                    }
                  },
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.download_for_offline_rounded, color: AppColors.lemonGreen),
                  title: const Text('Import Backup from JSON'),
                  subtitle: const Text('Restore Subscriptions, Watch History & Profile'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _showImportBackupDialog(context, settings),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // About Section
          Card(
            child: FutureBuilder<String>(
              future: (UpdateCheckService.debugOverride ?? UpdateCheckService())
                  .getInstalledVersion(),
              builder: (context, snapshot) {
                final v = snapshot.data;
                final titleText =
                    (v != null && v.isNotEmpty) ? 'AniTube v$v' : 'AniTube';
                return ListTile(
                  leading: const Icon(Icons.info_outline, color: AppColors.lemonGreen),
                  title: Text(titleText),
                  subtitle: const Text('100% Free • Zero Server Cost • Open Source'),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResponsiveSettingTile({
    required BuildContext context,
    required IconData icon,
    Color? iconColor,
    required String title,
    required String subtitle,
    required Widget control,
  }) {
    final isPortrait = MediaQuery.sizeOf(context).width < 600;
    if (!isPortrait) {
      return ListTile(
        leading: Icon(icon, color: iconColor),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: control,
      );
    }

    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(icon, color: iconColor),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: theme.textTheme.bodyLarge?.copyWith(fontSize: 16),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.textTheme.bodySmall?.color,
                        fontSize: 13.5,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.only(left: 40),
            child: Align(
              alignment: Alignment.centerLeft,
              child: control,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(String title, bool isDark) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.bold,
          color: isDark ? AppColors.lemonGreen : const Color(0xFF6B9400),
          letterSpacing: 0.5,
        ),
      ),
    );
  }

  void _showImportBackupDialog(BuildContext context, SettingsProvider settings) {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Import Backup JSON'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: controller,
              maxLines: 6,
              decoration: const InputDecoration(
                hintText: 'Paste exported AniTube JSON backup here...',
                border: OutlineInputBorder(),
              ),
              style: const TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: () async {
                final data = await Clipboard.getData(Clipboard.kTextPlain);
                if (data?.text != null) {
                  controller.text = data!.text!;
                }
              },
              icon: const Icon(Icons.paste_rounded, size: 16),
              label: const Text('Paste from Clipboard'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.lemonGreen,
              foregroundColor: Colors.black,
            ),
            onPressed: () async {
              final ok = await settings.importBackupJson(controller.text.trim());
              if (!ctx.mounted || !context.mounted) return;
              if (ok) {
                Provider.of<BookmarkProvider>(context, listen: false).reload();
                Provider.of<HistoryProvider>(context, listen: false).reload();
                Navigator.pop(ctx);
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Backup restored successfully!')),
                );
              } else {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Invalid backup JSON format.')),
                );
              }
            },
            child: const Text('Restore'),
          ),
        ],
      ),
    );
  }

  Future<AccountSwitchChoice> _promptAccountSwitch(
    BuildContext context,
    String? previousAccountId,
    String newAccountId,
  ) async {
    if (!context.mounted) return AccountSwitchChoice.cancel;
    final choice = await showDialog<AccountSwitchChoice>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Switch Synced Account?'),
        content: Text(
          'This device still has local data from "${previousAccountId ?? "another account"}".\n\n'
          'You are signing in as "$newAccountId". How would you like to handle the existing local data?',
          style: const TextStyle(fontSize: 13, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, AccountSwitchChoice.cancel),
            child: const Text('Cancel Sign-In'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, AccountSwitchChoice.clearLocalAndLoadCloud),
            child: const Text('Clear Local & Load Cloud'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.lemonGreen,
              foregroundColor: Colors.black,
            ),
            onPressed: () => Navigator.pop(ctx, AccountSwitchChoice.keepAndMerge),
            child: const Text(
              'Keep & Merge Local Data',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
    return choice ?? AccountSwitchChoice.cancel;
  }

  Future<void> _handleGoogleSignIn(
    BuildContext context,
    SettingsProvider settings, {
    bool forcePrompt = false,
  }) async {
    // 1. Advanced Override: if user manually configured a custom OAuth Client ID / google_oauth.json, use that flow.
    final creds = GoogleOAuthConfigHelper.discover(
      savedClientId: settings.profile.googleClientId,
    );
    if (creds != null) {
      await _launchGoogleBrowserPicker(
        context,
        settings,
        clientId: creds.clientId,
        clientSecret: creds.clientSecret,
      );
      return;
    }

    // 2. Default: 1-click Google OAuth via Appwrite Cloud
    if (!AppwriteConfig.isConfiguredProject(settings.appwriteProjectId)) {
      if (!context.mounted) return;
      _showAppwriteConfigDialog(context, settings);
      return;
    }

    try {
      final ok = await settings.signInWithGoogle(
        onAccountSwitch: (prev, next) => _promptAccountSwitch(context, prev, next),
      );
      if (!context.mounted) return;
      if (ok) {
        Provider.of<BookmarkProvider>(context, listen: false).reload();
        Provider.of<HistoryProvider>(context, listen: false).reload();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Signed in & synced with Appwrite Cloud!')),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Google sign-in was cancelled.')),
        );
      }
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Appwrite sign-in failed: $e')),
      );
    }
  }

  void _showAppwriteConfigDialog(BuildContext context, SettingsProvider settings) {
    final pidCtrl = TextEditingController(text: settings.appwriteProjectId ?? '');
    final epCtrl = TextEditingController(
      text: settings.appwriteEndpoint ?? AppwriteConfig.endpoint,
    );
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Appwrite Cloud Setup'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '1. Go to cloud.appwrite.io -> Create Project\n'
                '2. Overview -> Platforms -> Add Web Platform ("127.0.0.1" & "localhost")\n'
                '3. Auth -> Settings -> Enable Google OAuth2 (needed for Sign in with Google, or use Email Sign-In right away without OAuth)\n'
                '4. Databases -> Create "anitube_sync" -> collection "user_backups" -> String attributes "backupJson" (size 1000000) & "updatedAt" (size 64)\n'
                '5. Copy your Project ID & regional Endpoint below (e.g. https://sgp.cloud.appwrite.io/v1):',
                style: TextStyle(fontSize: 11.5, color: Colors.grey, height: 1.4),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: pidCtrl,
                decoration: const InputDecoration(
                  labelText: 'Appwrite Project ID',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: epCtrl,
                decoration: const InputDecoration(
                  labelText: 'Appwrite Endpoint',
                  hintText: 'https://cloud.appwrite.io/v1',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.lemonGreen,
              foregroundColor: Colors.black,
            ),
            onPressed: () async {
              final pid = pidCtrl.text.trim();
              if (pid.isEmpty) return;
              await settings.saveAppwriteConfig(
                projectId: pid,
                endpoint: epCtrl.text.trim(),
              );
              if (!ctx.mounted) return;
              Navigator.pop(ctx);
              await _handleGoogleSignIn(context, settings);
            },
            child: const Text('Save & Sign In', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  void _showAppwriteEmailDialog(BuildContext context, SettingsProvider settings) {
    if (!AppwriteConfig.isConfiguredProject(settings.appwriteProjectId)) {
      _showAppwriteConfigDialog(context, settings);
      return;
    }
    final emailCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Appwrite Email Sign-In'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Works immediately without Google OAuth Console credentials. New emails automatically register an account on your Appwrite project.',
              style: TextStyle(fontSize: 11.5, color: Colors.grey, height: 1.35),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: emailCtrl,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(
                labelText: 'Email',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: passCtrl,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Password (min 8 chars)',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.lemonGreen,
              foregroundColor: Colors.black,
            ),
            onPressed: () async {
              final email = emailCtrl.text.trim();
              final pass = passCtrl.text;
              if (email.isEmpty || pass.length < 8) return;
              Navigator.pop(ctx);
              try {
                final ok = await settings.signInWithAppwriteEmail(
                  email: email,
                  password: pass,
                  onAccountSwitch: (prev, next) =>
                      _promptAccountSwitch(context, prev, next),
                );
                if (!context.mounted) return;
                if (ok) {
                  Provider.of<BookmarkProvider>(context, listen: false).reload();
                  Provider.of<HistoryProvider>(context, listen: false).reload();
                }
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      ok
                          ? 'Signed in & synced with Appwrite Cloud!'
                          : 'Appwrite email sign-in cancelled.',
                    ),
                  ),
                );
              } catch (e) {
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Appwrite sign-in failed: $e')),
                );
              }
            },
            child: const Text('Sign In / Register', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  void _showAniListConnectDialog(BuildContext context, SettingsProvider settings) {
    final userCtrl = TextEditingController(text: settings.anilistUsername ?? '');
    final tokenCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Connect AniList Account'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Enter your AniList username for instant watchlist sync, or paste an AniList OAuth token for full two-way progress updates.',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: userCtrl,
              decoration: const InputDecoration(
                labelText: 'AniList Username',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: tokenCtrl,
              decoration: const InputDecoration(
                labelText: 'OAuth Token (Optional for write-back)',
                border: OutlineInputBorder(),
              ),
              obscureText: true,
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.lemonGreen,
              foregroundColor: Colors.black,
            ),
            onPressed: () async {
              try {
                final count = await settings.connectAniList(
                  username: userCtrl.text.trim(),
                  accessToken: tokenCtrl.text.trim(),
                );
                if (!ctx.mounted || !context.mounted) return;
                Provider.of<BookmarkProvider>(context, listen: false).reload();
                Provider.of<HistoryProvider>(context, listen: false).reload();
                Navigator.pop(ctx);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('AniList connected! Imported $count titles.')),
                );
              } catch (e) {
                if (!ctx.mounted) return;
                ScaffoldMessenger.of(ctx).showSnackBar(
                  SnackBar(content: Text('AniList failed: $e')),
                );
              }
            },
            child: const Text('Connect & Sync', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  void _showMalConnectDialog(BuildContext context, SettingsProvider settings) {
    final cidCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Connect MyAnimeList (PKCE OAuth2)'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Enter your MyAnimeList API Client ID (from myanimelist.net/apiconfig, Redirect URI: http://127.0.0.1).',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: cidCtrl,
              decoration: const InputDecoration(
                labelText: 'MAL Client ID',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.lemonGreen,
              foregroundColor: Colors.black,
            ),
            onPressed: () async {
              try {
                final count = await settings.connectMal(clientId: cidCtrl.text.trim());
                if (!ctx.mounted || !context.mounted) return;
                Provider.of<BookmarkProvider>(context, listen: false).reload();
                Provider.of<HistoryProvider>(context, listen: false).reload();
                Navigator.pop(ctx);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('MAL connected! Synced $count titles.')),
                );
              } catch (e) {
                if (!ctx.mounted) return;
                ScaffoldMessenger.of(ctx).showSnackBar(
                  SnackBar(content: Text('MAL connect failed: $e')),
                );
              }
            },
            child: const Text('Sign In with MAL', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Future<void> _launchGoogleBrowserPicker(
    BuildContext context,
    SettingsProvider settings, {
    String? clientId,
    String? clientSecret,
  }) async {
    try {
      final ok = await settings.signInWithGoogle(
        clientId: clientId,
        clientSecret: clientSecret,
        onAccountSwitch: (prev, next) => _promptAccountSwitch(context, prev, next),
      );
      if (!context.mounted) return;
      if (ok) {
        Provider.of<BookmarkProvider>(context, listen: false).reload();
        Provider.of<HistoryProvider>(context, listen: false).reload();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Signed in & synced with Google Drive!')),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Google sign-in was cancelled.')),
        );
      }
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Google sign-in failed: $e')),
      );
    }
  }

  void _showGoogleSignInSetupDialog(BuildContext context, SettingsProvider settings) {
    final clientCtrl = TextEditingController(
      text: settings.profile.googleClientId ?? '',
    );
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.g_mobiledata_rounded, color: Color(0xFF4285F4), size: 28),
            SizedBox(width: 6),
            Expanded(child: Text('Sign in with Google')),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Opens Google\'s standard "Choose an account" browser screen (supports multiple Google accounts & password recovery).',
              style: TextStyle(fontSize: 12.5),
            ),
            const SizedBox(height: 8),
            const Text(
              'Hosted sites (like Reddit) bundle their own OAuth key. As a local open-source app with zero backend server, Google requires a 1-time Desktop OAuth Client ID:',
              style: TextStyle(fontSize: 11.5, color: Colors.grey),
            ),
            const SizedBox(height: 6),
            const Text(
              '1. Click the button below to open Google Cloud Console\n'
              '2. Create/select a project & enable "Google Drive API"\n'
              '3. Configure OAuth consent screen (External -> add your Gmail under Test Users)\n'
              '4. Credentials -> Create Credentials -> OAuth client ID -> "Desktop app"\n'
              '5. Copy the Client ID (or download JSON) and paste below:',
              style: TextStyle(fontSize: 11, color: Colors.grey, height: 1.35),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () {
                const url = 'https://console.cloud.google.com/apis/credentials';
                if (Platform.isWindows) {
                  Process.run('rundll32', ['url.dll,FileProtocolHandler', url]);
                } else if (Platform.isMacOS) {
                  Process.run('open', [url]);
                } else {
                  Process.run('xdg-open', [url]);
                }
              },
              icon: const Icon(Icons.open_in_new_rounded, size: 15, color: Color(0xFF4285F4)),
              label: const Text('Open Google Cloud Credentials Setup'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: clientCtrl,
              decoration: const InputDecoration(
                labelText: 'OAuth Client ID, JSON, or path to google_oauth.json',
                hintText: 'xxxx.apps.googleusercontent.com or C:\\path\\google_oauth.json',
                border: OutlineInputBorder(),
              ),
              style: const TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 6),
            TextButton.icon(
              onPressed: () async {
                final data = await Clipboard.getData(Clipboard.kTextPlain);
                if (data?.text != null && data!.text!.trim().isNotEmpty) {
                  clientCtrl.text = data.text!.trim();
                }
              },
              icon: const Icon(Icons.paste_rounded, size: 15),
              label: const Text('Paste Client ID / JSON / File Path'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: const Color(0xFF1F1F1F),
            ),
            icon: const Icon(Icons.open_in_browser_rounded, size: 17, color: Color(0xFF4285F4)),
            onPressed: () async {
              final raw = clientCtrl.text.trim().replaceAll('"', '');
              ({String clientId, String? clientSecret})? creds =
                  GoogleOAuthConfigHelper.parseCredentialsJson(raw);
              if (creds == null && File(raw).existsSync()) {
                creds = GoogleOAuthConfigHelper.parseCredentialsFile(raw);
              }
              final cid = creds?.clientId ?? raw;
              if (cid.isEmpty) {
                ScaffoldMessenger.of(ctx).showSnackBar(
                  const SnackBar(content: Text('Paste your OAuth Client ID, Google JSON, or file path.')),
                );
                return;
              }
              Navigator.pop(ctx);
              await _launchGoogleBrowserPicker(
                context,
                settings,
                clientId: cid,
                clientSecret: creds?.clientSecret,
              );
            },
            label: const Text('Choose Google Account'),
          ),
        ],
      ),
    );
  }

  void _showFolderSyncDialog(BuildContext context, SettingsProvider settings) {
    final discovered = GoogleSyncService.discoverSyncedFolders();
    final ctrl = TextEditingController(
      text: settings.customSyncDir ?? (discovered.isNotEmpty ? discovered.first : ''),
    );
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Easy Cloud Folder Sync'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Pick a folder synced by OneDrive, Google Drive for Desktop, or Dropbox. Your watch history, subscriptions, and watch time auto-merge cleanly across reinstalls with zero logins.',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
            if (discovered.isNotEmpty) ...[
              const SizedBox(height: 10),
              const Text('Detected Sync Folders:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: discovered
                    .map((p) => ActionChip(
                          label: Text(
                            p.split(Platform.pathSeparator).reversed.skip(1).first,
                            style: const TextStyle(fontSize: 11),
                          ),
                          onPressed: () => ctrl.text = p,
                        ))
                    .toList(),
              ),
            ],
            const SizedBox(height: 10),
            TextField(
              controller: ctrl,
              decoration: const InputDecoration(
                labelText: 'Sync Folder Path',
                border: OutlineInputBorder(),
              ),
              style: const TextStyle(fontSize: 12),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.lemonGreen,
              foregroundColor: Colors.black,
            ),
            onPressed: () async {
              final path = ctrl.text.trim();
              if (path.isEmpty) return;
              Navigator.pop(ctx);
              final ok = await settings.setCustomSyncFolder(path);
              if (!context.mounted) return;
              Provider.of<BookmarkProvider>(context, listen: false).reload();
              Provider.of<HistoryProvider>(context, listen: false).reload();
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    ok ? 'Folder sync enabled & merged!' : 'Could not write to "$path".',
                  ),
                ),
              );
            },
            child: const Text('Enable & Sync Now'),
          ),
        ],
      ),
    );
  }
}

class _OfflineDownloadFolderTile extends StatefulWidget {
  const _OfflineDownloadFolderTile();

  @override
  State<_OfflineDownloadFolderTile> createState() =>
      _OfflineDownloadFolderTileState();
}

class _OfflineDownloadFolderTileState
    extends State<_OfflineDownloadFolderTile> {
  String _folderDisplay = 'Downloads/AniTube';
  String? _customPath;

  @override
  void initState() {
    super.initState();
    _loadFolder();
  }

  Future<void> _loadFolder() async {
    try {
      DownloadProvider? dlProv;
      try {
        dlProv = Provider.of<DownloadProvider>(context, listen: false);
      } catch (_) {
        dlProv = null;
      }
      if (dlProv != null) {
        final display = await dlProv.getEffectiveDownloadFolderDisplay();
        if (!mounted) return;
        setState(() {
          _customPath = dlProv!.customEpubDownloadDir;
          _folderDisplay = display;
        });
        return;
      }
      if (Platform.isAndroid) {
        if (mounted) {
          setState(() => _folderDisplay = 'Downloads/AniTube (Public Downloads)');
        }
        return;
      }
      final prefs = await SharedPreferences.getInstance();
      final storage = StorageService(prefs);
      final custom = storage.loadCustomEpubDownloadDir();
      final dir = await DownloadService().getEpubDownloadsDirectory(
        customDir: custom,
      );
      if (!mounted) return;
      setState(() {
        _customPath = custom;
        _folderDisplay = dir.path;
      });
    } catch (_) {}
  }

  Future<void> _editFolderDialog() async {
    if (Platform.isAndroid) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Android saves offline EPUBs to public Downloads/AniTube automatically via Scoped Storage.',
          ),
        ),
      );
      return;
    }

    final ctrl = TextEditingController(text: _customPath ?? _folderDisplay);
    final result = await showDialog<String?>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Offline Download Folder'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Choose where AniTube saves offline EPUB volumes. Default is your system Downloads\\AniTube folder.',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: ctrl,
              decoration: const InputDecoration(
                labelText: 'Download Folder Path',
                border: OutlineInputBorder(),
              ),
              style: const TextStyle(fontSize: 12),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, '__reset__'),
            child: const Text('Reset to Default'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.lemonGreen,
              foregroundColor: Colors.black,
            ),
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Save', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (result == null || !mounted) return;
    final nextCustom = result == '__reset__' || result.isEmpty ? null : result;
    try {
      DownloadProvider? dlProv;
      try {
        dlProv = Provider.of<DownloadProvider>(context, listen: false);
      } catch (_) {
        dlProv = null;
      }
      if (dlProv != null) {
        await dlProv.setCustomEpubDownloadDir(nextCustom);
      } else {
        final prefs = await SharedPreferences.getInstance();
        await StorageService(prefs).saveCustomEpubDownloadDir(nextCustom);
      }
      await _loadFolder();
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.folder_outlined, color: AppColors.lemonGreen),
      title: const Text('Offline Download Folder'),
      subtitle: Text(
        _folderDisplay,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Platform.isAndroid
          ? const Chip(
              label: Text('Public Downloads', style: TextStyle(fontSize: 11)),
              visualDensity: VisualDensity.compact,
            )
          : OutlinedButton(
              key: const ValueKey('change_download_folder_button'),
              onPressed: _editFolderDialog,
              child: const Text('Change'),
            ),
      onTap: _editFolderDialog,
    );
  }
}

class _CustomTorrentRssCard extends StatefulWidget {
  final TorrentRssService? rssService;

  const _CustomTorrentRssCard({this.rssService});

  @override
  State<_CustomTorrentRssCard> createState() => _CustomTorrentRssCardState();
}

class _CustomTorrentRssCardState extends State<_CustomTorrentRssCard> {
  late final TorrentRssService _service;
  List<CustomTorrentRssFeed> _feeds = const [];
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _service = widget.rssService ?? TorrentRssService();
    _loadFeeds();
  }

  Future<void> _loadFeeds() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = TorrentRssService.loadSavedFeeds(prefs);
      if (!mounted) return;
      setState(() {
        _feeds = list;
        _loaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  Future<void> _showAddFeedDialog() async {
    final nameCtrl = TextEditingController();
    final urlCtrl = TextEditingController();
    final added = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add Custom RSS 2.0 Feed'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Enter an RSS 2.0 feed URL you own or subscribe to. Magnet / .torrent links open in your external torrent app after confirmation.',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: nameCtrl,
              decoration: const InputDecoration(
                labelText: 'Feed Label (optional)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: urlCtrl,
              decoration: const InputDecoration(
                labelText: 'RSS 2.0 Feed URL (https://...)',
                hintText: 'https://example.org/rss.xml',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.lemonGreen,
              foregroundColor: Colors.black,
            ),
            onPressed: () async {
              try {
                final prefs = await SharedPreferences.getInstance();
                final next = await TorrentRssService.addFeed(
                  prefs,
                  url: urlCtrl.text,
                  name: nameCtrl.text,
                );
                if (mounted) setState(() => _feeds = next);
                if (ctx.mounted) Navigator.pop(ctx, true);
              } on FormatException catch (e) {
                if (ctx.mounted) {
                  ScaffoldMessenger.of(ctx).showSnackBar(
                    SnackBar(content: Text(e.message)),
                  );
                }
              }
            },
            child: const Text('Save Feed', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (added == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Custom RSS feed added.')),
      );
    }
  }

  Future<void> _removeFeed(CustomTorrentRssFeed feed) async {
    final prefs = await SharedPreferences.getInstance();
    final next = await TorrentRssService.removeFeed(prefs, feed.url);
    if (mounted) setState(() => _feeds = next);
  }

  Future<void> _browseFeed(CustomTorrentRssFeed feed) async {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(
        child: CircularProgressIndicator(color: AppColors.lemonGreen),
      ),
    );
    List<TorrentRssItem> items = const [];
    String? err;
    try {
      items = await _service.fetchFeed(feed.url, feedName: feed.name);
    } catch (e) {
      err = e.toString();
    }
    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pop();

    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not load feed: $err')),
      );
      return;
    }

    await showDialog(
      context: context,
      builder: (ctx) {
        String filter = '';
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            final visible = filter.trim().isEmpty
                ? items
                : items
                    .where((it) =>
                        it.title.toLowerCase().contains(filter.trim().toLowerCase()))
                    .toList();
            return AlertDialog(
              title: Text(feed.name.isNotEmpty ? feed.name : feed.url),
              content: SizedBox(
                width: 460,
                height: 380,
                child: Column(
                  children: [
                    TextField(
                      decoration: const InputDecoration(
                        hintText: 'Filter RSS items...',
                        prefixIcon: Icon(Icons.search, size: 18),
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (v) => setModalState(() => filter = v),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: visible.isEmpty
                          ? const Center(child: Text('No items in feed.'))
                          : ListView.separated(
                              itemCount: visible.length,
                              separatorBuilder: (_, _) => const Divider(height: 1),
                              itemBuilder: (_, idx) {
                                final item = visible[idx];
                                final meta = [
                                  if (item.sizeLabel != null &&
                                      item.sizeLabel!.isNotEmpty)
                                    item.sizeLabel!,
                                  if (item.seeders != null)
                                    '${item.seeders} seeders',
                                ].join(' • ');
                                return ListTile(
                                  dense: true,
                                  title: Text(
                                    item.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: meta.isNotEmpty ? Text(meta) : null,
                                  trailing: const Icon(
                                    Icons.open_in_new_rounded,
                                    size: 18,
                                    color: AppColors.lemonGreen,
                                  ),
                                  onTap: () {
                                    confirmAndLaunchTorrentHandoff(
                                      ctx,
                                      title: item.title,
                                      uri: item.launchUri,
                                      sizeLabel: item.sizeLabel,
                                      seeders: item.seeders,
                                    );
                                  },
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Close'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 2),
                    child: Icon(Icons.rss_feed_rounded, color: AppColors.lemonGreen),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Torrents & Magnet Links (Optional)',
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Download via a free external torrent app or browse your own RSS 2.0 feeds',
                          style: TextStyle(
                            fontSize: 13,
                            color: Theme.of(context).textTheme.bodySmall?.color,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.only(left: 40),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      key: const ValueKey('torrent_how_it_works_button'),
                      onPressed: () => showTorrentHowItWorksDialog(context),
                      icon: const Icon(Icons.help_outline_rounded, size: 16),
                      label: const Text('How It Works'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('add_custom_rss_feed_button'),
                      onPressed: _showAddFeedDialog,
                      icon: const Icon(Icons.add, size: 16),
                      label: const Text('Add Feed'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (_loaded && _feeds.isNotEmpty) ...[
          const Divider(height: 1),
          ..._feeds.map((feed) => ListTile(
                dense: true,
                leading: const Icon(Icons.link_rounded, size: 18),
                title: Text(
                  feed.name.isNotEmpty ? feed.name : feed.url,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  feed.url,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11.5),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextButton(
                      onPressed: () => _browseFeed(feed),
                      child: const Text('Browse'),
                    ),
                    IconButton(
                      icon: const Icon(Icons.delete_outline,
                          size: 18, color: Colors.redAccent),
                      tooltip: 'Remove RSS feed',
                      onPressed: () => _removeFeed(feed),
                    ),
                  ],
                ),
              )),
        ],
      ],
    );
  }
}
