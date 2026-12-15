import 'dart:io';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/anime.dart';
import '../../core/models/manga.dart';
import '../../core/services/google_sync_service.dart';
import '../../core/services/novel_service.dart';
import '../../core/services/platform_window_service.dart';
import '../../core/services/update_check_service.dart';
import '../../providers/history_provider.dart';
import '../../providers/bookmark_provider.dart';
import '../../providers/settings_provider.dart';
import '../../providers/download_provider.dart';
import '../widgets/bookmark_import_dialog.dart';
import '../widgets/update_dialog.dart';
import '../helpers/media_navigation_helper.dart';
import 'novel_reader_screen.dart';
import 'player_screen.dart';
import 'settings_screen.dart';

class LibraryScreen extends StatefulWidget {
  final UpdateCheckService? updateCheckService;

  const LibraryScreen({
    super.key,
    this.updateCheckService,
  });

  static const List<IconData> _avatarIcons = [
    Icons.face,
    Icons.sentiment_very_satisfied,
    Icons.pets,
    Icons.cruelty_free,
    Icons.smart_toy,
    Icons.military_tech,
    Icons.bolt,
    Icons.star,
  ];

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  bool _isHistoryExpanded = false;
  bool _isReadHistoryExpanded = false;
  bool _isDownloadsExpanded = true;
  bool _isCheckingUpdates = false;
  String _installedVersion = '';

  UpdateCheckService get _updateService =>
      widget.updateCheckService ??
      UpdateCheckService.debugOverride ??
      UpdateCheckService();

  @override
  void initState() {
    super.initState();
    _loadInstalledVersion();
  }

  Future<void> _loadInstalledVersion() async {
    try {
      final v = await _updateService.getInstalledVersion();
      if (mounted && v.isNotEmpty) {
        setState(() => _installedVersion = v);
      }
    } catch (_) {}
  }

  Future<void> _handleManualUpdateCheck() async {
    if (_isCheckingUpdates) return;
    setState(() => _isCheckingUpdates = true);
    try {
      final result = await _updateService.checkForUpdates(force: true);
      if (!mounted) return;
      if (_installedVersion.isEmpty && result.currentVersion.isNotEmpty) {
        _installedVersion = result.currentVersion;
      }
      setState(() => _isCheckingUpdates = false);
      if (result.status == UpdateCheckStatus.updateAvailable &&
          result.update != null) {
        await showUpdateAvailableDialog(
          context,
          update: result.update!,
          service: _updateService,
        );
      } else if (result.status == UpdateCheckStatus.upToDate) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(content: Text("You're on the latest version")),
          );
      } else {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(content: Text('Could not check for updates right now')),
          );
      }
    } catch (_) {
      if (mounted) {
        setState(() => _isCheckingUpdates = false);
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(content: Text('Could not check for updates right now')),
          );
      }
    } finally {
      if (mounted && _isCheckingUpdates) {
        setState(() => _isCheckingUpdates = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = Provider.of<SettingsProvider>(context);
    final historyProv = Provider.of<HistoryProvider>(context);
    final bookmarks = Provider.of<BookmarkProvider>(context);
    final downloadProv = Provider.of<DownloadProvider>(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final customAvatar = settings.customAvatarPath;
    final hasCustomAvatar =
        customAvatar != null && customAvatar.isNotEmpty && File(customAvatar).existsSync();

    final historyList = historyProv.history;
    final readHistoryList = historyProv.readHistory;

    return Scaffold(
      appBar: AppBar(
        title: const Text('You'),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const SettingsScreen()),
              );
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        children: [
          // User Profile & Animo Fanz Stats Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      InkWell(
                        onTap: () => _showAvatarPicker(context, settings),
                        borderRadius: BorderRadius.circular(34),
                        child: Stack(
                          children: [
                            CircleAvatar(
                              radius: 30,
                              backgroundColor: AppColors.lemonGreen,
                              backgroundImage: hasCustomAvatar
                                  ? FileImage(File(customAvatar))
                                  : null,
                              child: hasCustomAvatar
                                  ? null
                                  : Icon(
                                      LibraryScreen._avatarIcons[settings.avatarIndex
                                          .clamp(0, LibraryScreen._avatarIcons.length - 1)],
                                      size: 32,
                                      color: Colors.black,
                                    ),
                            ),
                            Positioned(
                              bottom: 0,
                              right: 0,
                              child: Container(
                                padding: const EdgeInsets.all(3),
                                decoration: const BoxDecoration(
                                  color: Colors.black,
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(
                                  Icons.camera_alt_rounded,
                                  size: 12,
                                  color: AppColors.lemonGreen,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    settings.username,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.edit, size: 16),
                                  onPressed: () => _showEditNameDialog(context, settings),
                                ),
                              ],
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: isDark ? AppColors.darkBackground : AppColors.lightBackground,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    settings.isGoogleSignedIn
                                        ? Icons.cloud_done_rounded
                                        : Icons.lock_outline_rounded,
                                    size: 12,
                                    color: settings.isGoogleSignedIn
                                        ? AppColors.lemonGreen
                                        : Colors.grey,
                                  ),
                                  const SizedBox(width: 5),
                                  Flexible(
                                    child: Text(
                                      settings.isGoogleSignedIn
                                          ? 'Google Sync • ${settings.googleEmail ?? "Connected"}'
                                          : 'Local Account • 100% Free & Private',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 11, color: Colors.grey),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  if (settings.isGoogleSignedIn)
                    ValueListenableBuilder<bool>(
                      valueListenable: GoogleSyncService.pendingChangesNotifier,
                      builder: (context, hasPending, _) {
                        if (!hasPending) return const SizedBox.shrink();
                        return Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(
                            color: Colors.amber.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: Colors.amberAccent.withValues(alpha: 0.45),
                            ),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.cloud_upload_outlined, size: 17, color: Colors.amberAccent),
                              const SizedBox(width: 8),
                              const Expanded(
                                child: Text(
                                  'Unsynced changes • Auto-syncs every 5 min — tap Sync before closing',
                                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500),
                                ),
                              ),
                              const SizedBox(width: 8),
                              TextButton(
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
                                              ok ? 'Synced to cloud!' : 'Cloud sync failed.',
                                            ),
                                          ),
                                        );
                                      },
                                child: Text(
                                  settings.isSyncing ? 'Syncing...' : 'Sync Now',
                                  style: const TextStyle(
                                    color: AppColors.lemonGreen,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  // Watch Stats Bar (Hours / Mins / Secs watched like Animo Fanz)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: isDark ? AppColors.darkBackground : AppColors.lightBackground,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                      ),
                    ),
                    child: Wrap(
                      spacing: 16,
                      runSpacing: 8,
                      children: [
                        _buildStatChip(
                          Icons.timer_outlined,
                          'Total Watched',
                          historyProv.formattedTotalWatched,
                        ),
                        _buildStatChip(
                          Icons.history_rounded,
                          'Watched',
                          '${historyList.length}',
                        ),
                        _buildStatChip(
                          Icons.auto_stories_outlined,
                          'Read',
                          '${readHistoryList.length}',
                        ),
                        _buildStatChip(
                          Icons.subscriptions_outlined,
                          'Subscribed',
                          '${bookmarks.bookmarks.length}',
                        ),
                        _buildStatChip(
                          Icons.download_done_rounded,
                          'Offline',
                          '${downloadProv.downloads.length}',
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Collapsible Watch History Section
          InkWell(
            onTap: () => setState(() => _isHistoryExpanded = !_isHistoryExpanded),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Icon(
                    _isHistoryExpanded
                        ? Icons.keyboard_arrow_down_rounded
                        : Icons.keyboard_arrow_right_rounded,
                    color: AppColors.lemonGreen,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      'History (${historyList.length})',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                  ),
                  const Spacer(),
                  if (historyList.isNotEmpty) ...[
                    Text(
                      _isHistoryExpanded ? 'Collapse' : 'Expand',
                      style: const TextStyle(
                        color: AppColors.lemonGreen,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 10),
                    TextButton(
                      onPressed: () => _confirmClearHistory(context, historyProv),
                      child: const Text(
                        'Clear all',
                        style: TextStyle(color: Colors.redAccent, fontSize: 13),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),

          if (historyList.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Center(
                child: Text(
                  'No watch history yet.',
                  style: TextStyle(
                    color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
                  ),
                ),
              ),
            )
          else if (!_isHistoryExpanded)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: const Icon(Icons.history_rounded, color: AppColors.lemonGreen),
                title: Text(
                  '${historyList.length} watched ${historyList.length == 1 ? "title" : "titles"} hidden',
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  'Latest: ${historyList.first.animeTitle} • Ep ${historyList.first.episodeNumber}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
                  ),
                ),
                trailing: const Icon(Icons.expand_more, color: AppColors.lemonGreen),
                onTap: () => setState(() => _isHistoryExpanded = true),
              ),
            )
          else ...[
            ...historyList.map((item) {
              return Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  contentPadding: const EdgeInsets.all(8),
                  leading: Stack(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: SizedBox(
                          width: 80,
                          height: 50,
                          child: CachedNetworkImage(
                            imageUrl: item.animeCover,
                            fit: BoxFit.cover,
                            memCacheWidth: 280,
                          ),
                        ),
                      ),
                      Positioned(
                        bottom: 0,
                        left: 0,
                        right: 0,
                        child: LinearProgressIndicator(
                          value: item.progressPercentage,
                          backgroundColor: Colors.black54,
                          color: AppColors.lemonGreen,
                          minHeight: 3,
                        ),
                      ),
                    ],
                  ),
                  title: Text(
                    item.animeTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    'Episode ${item.episodeNumber} • ${item.formattedRemainingTime}',
                    style: TextStyle(
                      fontSize: 12,
                      color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
                    ),
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => historyProv.removeHistoryItem(item.animeId),
                  ),
                  onTap: () {
                    MediaNavigationHelper.openFromHistory(context, item);
                  },
                ),
              );
            }),
          ],

          const SizedBox(height: 16),

          // Collapsible Manga & Novel Last Read History Section
          InkWell(
            onTap: () => setState(() => _isReadHistoryExpanded = !_isReadHistoryExpanded),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Icon(
                    _isReadHistoryExpanded
                        ? Icons.keyboard_arrow_down_rounded
                        : Icons.keyboard_arrow_right_rounded,
                    color: AppColors.lemonGreen,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      'Last Read (${readHistoryList.length})',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                  ),
                  const Spacer(),
                  if (readHistoryList.isNotEmpty) ...[
                    Text(
                      _isReadHistoryExpanded ? 'Collapse' : 'Expand',
                      style: const TextStyle(
                        color: AppColors.lemonGreen,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 10),
                    TextButton(
                      onPressed: () => _confirmClearReadHistory(context, historyProv),
                      child: const Text(
                        'Clear all',
                        style: TextStyle(color: Colors.redAccent, fontSize: 13),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),

          if (readHistoryList.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: Text(
                  'No manga or novel reading history yet.',
                  style: TextStyle(
                    color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
                  ),
                ),
              ),
            )
          else if (!_isReadHistoryExpanded)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: const Icon(Icons.menu_book_rounded, color: AppColors.lemonGreen),
                title: Text(
                  '${readHistoryList.length} read ${readHistoryList.length == 1 ? "title" : "titles"} hidden',
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  'Latest: ${readHistoryList.first.title} • ${readHistoryList.first.progressLabel}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
                  ),
                ),
                trailing: const Icon(Icons.expand_more, color: AppColors.lemonGreen),
                onTap: () => setState(() => _isReadHistoryExpanded = true),
              ),
            )
          else ...[
            ...readHistoryList.map((item) {
              return Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  contentPadding: const EdgeInsets.all(8),
                  leading: Stack(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: SizedBox(
                          width: 48,
                          height: 64,
                          child: item.coverImage.isNotEmpty
                              ? CachedNetworkImage(
                                  imageUrl: item.coverImage,
                                  fit: BoxFit.cover,
                                  memCacheWidth: 200,
                                  errorWidget: (_, _, _) => Container(
                                    color: AppColors.darkCard,
                                    child: const Icon(Icons.menu_book_rounded, color: Colors.grey),
                                  ),
                                )
                              : Container(
                                  color: AppColors.darkCard,
                                  child: const Icon(Icons.menu_book_rounded, color: Colors.grey),
                                ),
                        ),
                      ),
                      if (item.totalPages > 0)
                        Positioned(
                          bottom: 0,
                          left: 0,
                          right: 0,
                          child: LinearProgressIndicator(
                            value: item.progressPercentage,
                            backgroundColor: Colors.black54,
                            color: AppColors.lemonGreen,
                            minHeight: 3,
                          ),
                        ),
                    ],
                  ),
                  title: Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    '${item.isNovel ? 'Novel' : 'Manga'} • ${item.progressLabel}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
                    ),
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => historyProv.removeReadHistoryItem(
                      item.source,
                      item.seriesId,
                      fallbackTitle: item.title,
                    ),
                  ),
                  onTap: () {
                    MediaNavigationHelper.openFromReadHistory(context, item);
                  },
                ),
              );
            }),
          ],

          const SizedBox(height: 16),

          // Collapsible Offline Downloads Section
          InkWell(
            onTap: () => setState(() => _isDownloadsExpanded = !_isDownloadsExpanded),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Icon(
                    _isDownloadsExpanded
                        ? Icons.keyboard_arrow_down_rounded
                        : Icons.keyboard_arrow_right_rounded,
                    color: AppColors.lemonGreen,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      'Offline Downloads (${downloadProv.downloads.length + downloadProv.epubDownloads.length})',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                  ),
                  const Spacer(),
                  if (downloadProv.downloads.isNotEmpty ||
                      downloadProv.epubDownloads.isNotEmpty)
                    const Text(
                      'Readable & playable offline',
                      style: TextStyle(color: AppColors.lemonGreen, fontSize: 12),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),

          if (_isDownloadsExpanded) ...[
            if (downloadProv.downloads.isEmpty && downloadProv.epubDownloads.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Center(
                  child: Text(
                    'No offline downloads yet. Tap Download on any episode or EPUB volume.',
                    style: TextStyle(
                      fontSize: 13,
                      color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
                    ),
                  ),
                ),
              )
            else ...[
              ...downloadProv.epubDownloads.map((epub) {
                return Card(
                  margin: const EdgeInsets.only(bottom: 10),
                  child: ListTile(
                    contentPadding: const EdgeInsets.all(8),
                    leading: ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: SizedBox(
                        width: 48,
                        height: 64,
                        child: epub.coverImage.isNotEmpty
                            ? CachedNetworkImage(
                                imageUrl: epub.coverImage,
                                fit: BoxFit.cover,
                                memCacheWidth: 200,
                                errorWidget: (_, _, _) => Container(
                                  color: Colors.black45,
                                  child: const Icon(Icons.menu_book_rounded, color: AppColors.lemonGreen),
                                ),
                              )
                            : Container(
                                color: Colors.black45,
                                child: const Icon(Icons.menu_book_rounded, color: AppColors.lemonGreen),
                              ),
                      ),
                    ),
                    title: Text(
                      '${epub.seriesTitle} — ${epub.volumeTitle}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      'EPUB • ${epub.sourceBadge} • ${epub.formattedSize}\n${epub.displayPath}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
                      ),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (Platform.isWindows || Platform.isLinux || Platform.isMacOS)
                          IconButton(
                            key: ValueKey('open_folder_epub_${epub.volumeId}'),
                            icon: const Icon(Icons.folder_open_rounded, size: 19, color: AppColors.lemonGreen),
                            tooltip: 'Open Folder',
                            onPressed: () async {
                              try {
                                final cleanPath = epub.localPath.replaceAll('"', '');
                                if (Platform.isWindows) {
                                  await Process.start(
                                    'explorer.exe /select,"$cleanPath"',
                                    const [],
                                    runInShell: true,
                                    mode: ProcessStartMode.detached,
                                  );
                                } else if (Platform.isMacOS) {
                                  await Process.start(
                                    'open',
                                    ['-R', epub.localPath],
                                    mode: ProcessStartMode.detached,
                                  );
                                } else if (Platform.isLinux) {
                                  await Process.start(
                                    'xdg-open',
                                    [File(epub.localPath).parent.path],
                                    mode: ProcessStartMode.detached,
                                  );
                                }
                              } catch (_) {}
                            },
                          ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline, size: 19, color: Colors.redAccent),
                          tooltip: 'Delete offline EPUB',
                          onPressed: () => downloadProv.deleteEpubDownload(epub.volumeId),
                        ),
                      ],
                    ),
                    onTap: () {
                      final vol = NovelVolume(
                        id: epub.volumeId,
                        title: epub.volumeTitle,
                        volumeNumber: epub.volumeNumber,
                        coverImage: epub.coverImage,
                        sourceName: 'offline',
                        sourceBadge: epub.sourceBadge,
                        readerType: 'sway_epub',
                        epubUrl: epub.localPath,
                      );
                      final summary = MangaSummary(
                        id: epub.seriesId,
                        title: epub.seriesTitle,
                        url: '',
                        coverImage: epub.coverImage,
                        source: 'novel',
                        type: 'novel',
                      );
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => NovelReaderScreen(
                            seriesTitle: epub.seriesTitle,
                            volumes: [vol],
                            initialVolumeIndex: 0,
                            seriesSummary: summary,
                            offlineEpubPaths: {epub.volumeId: epub.localPath},
                          ),
                        ),
                      );
                    },
                  ),
                );
              }),
              ...downloadProv.downloads.map((item) {
                final sizeMb = (item.fileSizeBytes / (1024 * 1024)).toStringAsFixed(1);
                return Card(
                  margin: const EdgeInsets.only(bottom: 10),
                  child: ListTile(
                    contentPadding: const EdgeInsets.all(8),
                    leading: ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: SizedBox(
                        width: 64,
                        height: 50,
                        child: item.animeCover.isNotEmpty
                            ? CachedNetworkImage(
                                imageUrl: item.animeCover,
                                fit: BoxFit.cover,
                                memCacheWidth: 240,
                              )
                            : Container(
                                color: Colors.black45,
                                child: const Icon(Icons.download_done_rounded, color: AppColors.lemonGreen),
                              ),
                      ),
                    ),
                    title: Text(
                      item.animeTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      'Episode ${item.episodeNumber} • ${item.quality} • $sizeMb MB',
                      style: TextStyle(
                        fontSize: 12,
                        color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
                      ),
                    ),
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline, size: 19, color: Colors.redAccent),
                      tooltip: 'Delete offline copy',
                      onPressed: () => downloadProv.deleteDownload(item.animeId, item.episodeNumber),
                    ),
                    onTap: () {
                      final offlineAnime = Anime(
                        id: item.animeId,
                        malId: item.malId,
                        title: item.animeTitle,
                        englishTitle: item.animeTitle,
                        nativeTitle: '',
                        coverImage: item.animeCover,
                        description: '',
                        format: 'TV',
                        status: '',
                        averageScore: 0,
                        genres: [],
                        studios: [],
                      );
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => PlayerScreen(
                            anime: offlineAnime,
                            initialEpisodeNumber: item.episodeNumber,
                            offlineFilePath: item.localPath,
                          ),
                        ),
                      );
                    },
                  ),
                );
              }),
            ],
          ],

          const SizedBox(height: 16),

          // Library Summary Shortcuts
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.subscriptions_outlined),
                  title: const Text('Subscriptions'),
                  trailing: Text(
                    '${bookmarks.bookmarks.length}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.menu_book_outlined),
                  title: const Text('Followed Manga'),
                  trailing: Text(
                    '${bookmarks.mangaBookmarks.length}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.download_for_offline_outlined, color: AppColors.lemonGreen),
                  title: const Text('Import Bookmarks (MangaKatana HTML / AniList / MAL)'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () {
                    showDialog(
                      context: context,
                      builder: (_) => const BookmarkImportDialog(),
                    );
                  },
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.tune_outlined),
                  title: const Text('Settings & Preferences'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const SettingsScreen()),
                    );
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // App Version & Manual Update Checker Card
          Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final versionTitle = _installedVersion.isNotEmpty
                      ? 'AniTube v$_installedVersion'
                      : 'AniTube';
                  final updateButton = OutlinedButton.icon(
                    key: const ValueKey('check_for_updates_button'),
                    onPressed: _isCheckingUpdates ? null : _handleManualUpdateCheck,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.lemonGreen,
                      side: BorderSide(
                        color: AppColors.lemonGreen.withValues(alpha: 0.55),
                      ),
                    ),
                    icon: _isCheckingUpdates
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: AppColors.lemonGreen,
                            ),
                          )
                        : const Icon(Icons.system_update_rounded, size: 17),
                    label: Text(
                      _isCheckingUpdates ? 'Checking...' : 'Check for Updates',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  );

                  final infoRow = Row(
                    children: [
                      const Icon(Icons.info_outline_rounded, color: AppColors.lemonGreen),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              versionTitle,
                              key: const ValueKey('you_app_version_text'),
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _isCheckingUpdates
                                  ? 'Checking GitHub Releases...'
                                  : '100% Free • Open Source',
                              style: TextStyle(
                                fontSize: 12,
                                color: isDark
                                    ? AppColors.darkTextSecondary
                                    : AppColors.lightTextSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (constraints.maxWidth >= 430) ...[
                        const SizedBox(width: 12),
                        updateButton,
                      ],
                    ],
                  );

                  if (constraints.maxWidth >= 430) {
                    return infoRow;
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      infoRow,
                      const SizedBox(height: 12),
                      SizedBox(width: double.infinity, child: updateButton),
                    ],
                  );
                },
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }

  Widget _buildStatChip(IconData icon, String label, String value) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 16, color: AppColors.lemonGreen),
        const SizedBox(width: 6),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              value,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
            ),
            Text(
              label,
              style: const TextStyle(fontSize: 10.5, color: Colors.grey),
            ),
          ],
        ),
      ],
    );
  }

  void _showAvatarPicker(BuildContext context, SettingsProvider settings) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).cardTheme.color,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        final maxH = MediaQuery.of(ctx).size.height * 0.8;
        final hasCustom = settings.customAvatarPath != null &&
            settings.customAvatarPath!.isNotEmpty &&
            File(settings.customAvatarPath!).existsSync();

        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxH),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Choose Profile Avatar',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: () async {
                        final pickedPath = await PlatformWindowService.pickImageFile();
                        if (pickedPath != null && pickedPath.isNotEmpty) {
                          await settings.updateProfile(customAvatarPath: pickedPath);
                          if (ctx.mounted) Navigator.pop(ctx);
                        }
                      },
                      icon: const Icon(Icons.upload_file_rounded, color: Colors.black, size: 18),
                      label: const Text(
                        'Upload Custom Profile Picture...',
                        style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.lemonGreen,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                    ),
                  ),
                  if (hasCustom) ...[
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton(
                        onPressed: () async {
                          await settings.updateProfile(clearCustomAvatar: true);
                          if (ctx.mounted) Navigator.pop(ctx);
                        },
                        child: const Text('Reset to Built-in Avatar'),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  const Text(
                    'Built-in Icons',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 16,
                    runSpacing: 16,
                    children: List.generate(LibraryScreen._avatarIcons.length, (i) {
                      final isSelected = !hasCustom && settings.avatarIndex == i;
                      return InkWell(
                        onTap: () {
                          settings.updateProfile(avatarIndex: i, clearCustomAvatar: true);
                          Navigator.pop(ctx);
                        },
                        borderRadius: BorderRadius.circular(30),
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? AppColors.lemonGreen
                                : Colors.grey.withValues(alpha: 0.2),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            LibraryScreen._avatarIcons[i],
                            size: 28,
                            color: isSelected ? Colors.black : Colors.white,
                          ),
                        ),
                      );
                    }),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _showEditNameDialog(BuildContext context, SettingsProvider settings) {
    final controller = TextEditingController(text: settings.username);
    showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: const Text('Change Username'),
          content: TextField(
            controller: controller,
            autofocus: true,
            decoration: const InputDecoration(hintText: 'Enter your name'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: AppColors.lemonGreen),
              onPressed: () {
                if (controller.text.trim().isNotEmpty) {
                  settings.updateProfile(username: controller.text.trim());
                }
                Navigator.pop(ctx);
              },
              child: const Text('Save', style: TextStyle(color: Colors.black)),
            ),
          ],
        );
      },
    );
  }

  void _confirmClearHistory(BuildContext context, HistoryProvider historyProv) {
    showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: const Text('Clear Watch History?'),
          content: const Text(
            'This will permanently delete all your episode progress and resume timestamps.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
              onPressed: () {
                historyProv.clearHistory();
                Navigator.pop(ctx);
              },
              child: const Text('Clear', style: TextStyle(color: Colors.white)),
            ),
          ],
        );
      },
    );
  }

  void _confirmClearReadHistory(BuildContext context, HistoryProvider historyProv) {
    showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: const Text('Clear Last Read History?'),
          content: const Text(
            'This will remove all tracked manga and light novel reading progress.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
              onPressed: () {
                historyProv.clearReadHistory();
                Navigator.pop(ctx);
              },
              child: const Text('Clear', style: TextStyle(color: Colors.white)),
            ),
          ],
        );
      },
    );
  }
}
