import 'dart:io' show Platform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../core/constants/app_colors.dart';

enum MagnetHandoffAction { cancelled, copied, opened, copiedFallback }

const String kQbittorrentUrl = 'https://www.qbittorrent.org/';
const String kLibreTorrentGitHubUrl =
    'https://github.com/proninyaroslav/libretorrent';
const String kLibreTorrentFdroidUrl =
    'https://f-droid.org/packages/org.proninyaroslav.libretorrent/';
const String kLibreTorrentPlayUrl =
    'https://play.google.com/store/apps/details?id=org.proninyaroslav.libretorrent';

/// Beginner-friendly guide explaining torrents, magnet links, recommended free
/// open-source apps (qBittorrent / LibreTorrent), and custom RSS 2.0 feeds.
Future<void> showTorrentHowItWorksDialog(
  BuildContext context, {
  Future<bool> Function(Uri target)? launcherOverride,
}) async {
  Future<void> openOfficialLink(String rawUrl) async {
    final parsed = Uri.parse(rawUrl);
    if (launcherOverride != null) {
      await launcherOverride(parsed);
      return;
    }
    try {
      await launchUrl(parsed, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      key: const ValueKey('torrent_how_it_works_dialog'),
      title: const Row(
        children: [
          Icon(Icons.help_outline_rounded, color: AppColors.lemonGreen),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'How Torrents & Magnet Links Work',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '1. What is a magnet or .torrent link?',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
            ),
            const SizedBox(height: 4),
            const Text(
              'A torrent lets an external downloader pause, resume, and verify large files reliably. Because peer-to-peer transfers share your IP address with other peers and use upload data, AniTube always asks before handing off a link.',
              style: TextStyle(fontSize: 12.5, height: 1.35),
            ),
            const SizedBox(height: 12),
            const Text(
              '2. Recommended Free, Ad-Free Open-Source Apps',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: () => openOfficialLink(kQbittorrentUrl),
                  icon: const Icon(Icons.desktop_windows_rounded, size: 16),
                  label: const Text('qBittorrent (Windows / Desktop)'),
                ),
                OutlinedButton.icon(
                  onPressed: () => openOfficialLink(kLibreTorrentGitHubUrl),
                  icon: const Icon(Icons.phone_android_rounded, size: 16),
                  label: const Text('LibreTorrent (Android GitHub)'),
                ),
                OutlinedButton.icon(
                  onPressed: () => openOfficialLink(kLibreTorrentFdroidUrl),
                  icon: const Icon(Icons.open_in_new_rounded, size: 15),
                  label: const Text('LibreTorrent (F-Droid)'),
                ),
                OutlinedButton.icon(
                  onPressed: () => openOfficialLink(kLibreTorrentPlayUrl),
                  icon: const Icon(Icons.shop_outlined, size: 15),
                  label: const Text('LibreTorrent (Google Play)'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Text(
              '3. Using Your Own RSS 2.0 Feeds & Archive.org',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
            ),
            const SizedBox(height: 4),
            const Text(
              'Paste any standard RSS 2.0 feed URL (such as .xml or ?page=rss links you own or subscribe to) using "+ Add Feed". Public Internet Archive books and films with .torrent files also work out of the box.',
              style: TextStyle(fontSize: 12.5, height: 1.35),
            ),
          ],
        ),
      ),
      actions: [
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.lemonGreen,
            foregroundColor: Colors.black,
          ),
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Got It', style: TextStyle(fontWeight: FontWeight.bold)),
        ),
      ],
    ),
  );
}

/// Confirmation modal shown before opening any external `magnet:` or `.torrent` link.
/// Warns clearly about IP visibility and upload data usage, copies the URI to clipboard
/// when no external torrent app handles the link, and offers a direct link to a free
/// open-source torrent client (qBittorrent on Desktop, LibreTorrent on Android).
Future<MagnetHandoffAction> confirmAndLaunchTorrentHandoff(
  BuildContext context, {
  required String title,
  required String uri,
  String? sizeLabel,
  int? seeders,
  Future<bool> Function(Uri target)? launcherOverride,
  bool? isAndroidOverride,
}) async {
  final decision = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.link_rounded, color: AppColors.lemonGreen),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'External Torrent Hand-Off',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            if ((sizeLabel != null && sizeLabel.isNotEmpty) ||
                seeders != null) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (sizeLabel != null && sizeLabel.isNotEmpty)
                    Chip(
                      visualDensity: VisualDensity.compact,
                      label: Text('Size: $sizeLabel',
                          style: const TextStyle(fontSize: 11.5)),
                    ),
                  if (seeders != null)
                    Chip(
                      visualDensity: VisualDensity.compact,
                      label: Text('Seeders: $seeders',
                          style: const TextStyle(fontSize: 11.5)),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: Colors.amber.withValues(alpha: 0.4),
                ),
              ),
              child: const Text(
                'Opening a torrent/magnet link in an external app. Peer-to-peer downloads share your IP address with peers and use upload data.',
                style: TextStyle(fontSize: 12.5, height: 1.35),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, 'cancel'),
          child: const Text('Cancel'),
        ),
        OutlinedButton.icon(
          onPressed: () => Navigator.pop(ctx, 'copy'),
          icon: const Icon(Icons.copy_rounded, size: 16),
          label: const Text('Copy Magnet Link'),
        ),
        ElevatedButton.icon(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.lemonGreen,
            foregroundColor: Colors.black,
          ),
          onPressed: () => Navigator.pop(ctx, 'open'),
          icon: const Icon(Icons.open_in_new_rounded, size: 16),
          label: const Text(
            'Open in Torrent App',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
      ],
    ),
  );

  if (decision == null || decision == 'cancel') {
    return MagnetHandoffAction.cancelled;
  }

  if (decision == 'copy') {
    await Clipboard.setData(ClipboardData(text: uri));
    if (context.mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('Magnet / torrent link copied')),
        );
    }
    return MagnetHandoffAction.copied;
  }

  bool launched = false;
  try {
    final parsed = Uri.parse(uri.trim());
    if (launcherOverride != null) {
      launched = await launcherOverride(parsed);
    } else {
      launched = await launchUrl(parsed, mode: LaunchMode.externalApplication);
    }
  } on PlatformException {
    launched = false;
  } catch (_) {
    launched = false;
  }

  if (launched) {
    return MagnetHandoffAction.opened;
  }

  await Clipboard.setData(ClipboardData(text: uri));
  if (context.mounted) {
    final isAndroid = isAndroidOverride ?? Platform.isAndroid;
    final appName = isAndroid ? 'LibreTorrent' : 'qBittorrent';
    final appUrl = isAndroid ? kLibreTorrentGitHubUrl : kQbittorrentUrl;

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('No torrent app found — magnet link copied'),
        ),
      );

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('no_torrent_app_fallback_dialog'),
        title: const Row(
          children: [
            Icon(Icons.info_outline_rounded, color: AppColors.lemonGreen),
            SizedBox(width: 8),
            Expanded(child: Text('No Torrent App Found')),
          ],
        ),
        content: Text(
          'No torrent app was found on this device, so the link has been copied to your clipboard.\n\nInstall a free open-source torrent app like $appName to open magnet or .torrent downloads.',
          style: const TextStyle(fontSize: 13, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.lemonGreen,
              foregroundColor: Colors.black,
            ),
            onPressed: () async {
              Navigator.pop(ctx);
              final target = Uri.parse(appUrl);
              if (launcherOverride != null) {
                await launcherOverride(target);
              } else {
                try {
                  await launchUrl(target, mode: LaunchMode.externalApplication);
                } catch (_) {}
              }
            },
            icon: const Icon(Icons.download_rounded, size: 16),
            label: Text(
              'Get Free Torrent App ($appName)',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }
  return MagnetHandoffAction.copiedFallback;
}
