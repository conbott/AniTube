import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../core/constants/app_colors.dart';
import '../../core/services/update_check_service.dart';

/// Displays the in-app update prompt with `current -> latest` badge,
/// scrollable release notes, and Update Now / Later / Skip This Version actions.
Future<void> showUpdateAvailableDialog(
  BuildContext context, {
  required ReleaseUpdateInfo update,
  required UpdateCheckService service,
  Future<bool> Function(Uri uri)? urlLauncher,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => _UpdateAvailableDialog(
      update: update,
      service: service,
      urlLauncher: urlLauncher,
    ),
  );
}

class _UpdateAvailableDialog extends StatelessWidget {
  final ReleaseUpdateInfo update;
  final UpdateCheckService service;
  final Future<bool> Function(Uri uri)? urlLauncher;

  const _UpdateAvailableDialog({
    required this.update,
    required this.service,
    this.urlLauncher,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final notesText = update.releaseNotes.trim().isNotEmpty
        ? update.releaseNotes.trim()
        : 'A new AniTube release is available on GitHub.';

    return AlertDialog(
      key: const ValueKey('update_available_dialog'),
      title: Row(
        children: [
          const Icon(Icons.system_update_rounded, color: AppColors.lemonGreen),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              'Update Available',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: AppColors.lemonGreen.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: AppColors.lemonGreen.withValues(alpha: 0.45),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'v${update.currentVersion}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: isDark ? Colors.white70 : Colors.black87,
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 6),
                    child: Icon(
                      Icons.arrow_forward_rounded,
                      size: 14,
                      color: AppColors.lemonGreen,
                    ),
                  ),
                  Text(
                    'v${update.version}',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.bold,
                      color: AppColors.lemonGreen,
                    ),
                  ),
                ],
              ),
            ),
            if (update.releaseName != null &&
                update.releaseName!.trim().isNotEmpty &&
                update.releaseName!.trim() != update.tagName) ...[
              const SizedBox(height: 10),
              Text(
                update.releaseName!.trim(),
                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
              ),
            ],
            const SizedBox(height: 12),
            Text(
              'Release Notes',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
              ),
            ),
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: isDark
                      ? Colors.black.withValues(alpha: 0.25)
                      : Colors.grey.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                  ),
                ),
                child: SingleChildScrollView(
                  child: Text(
                    notesText,
                    style: const TextStyle(fontSize: 12.5, height: 1.45),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('update_skip_button'),
          onPressed: () async {
            await service.skipVersion(update.tagName);
            if (context.mounted) Navigator.of(context).pop();
          },
          child: const Text('Skip This Version'),
        ),
        TextButton(
          key: const ValueKey('update_later_button'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Later'),
        ),
        ElevatedButton(
          key: const ValueKey('update_now_button'),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.lemonGreen,
            foregroundColor: Colors.black,
          ),
          onPressed: () async {
            final uri = Uri.tryParse(update.htmlUrl);
            if (uri != null) {
              if (urlLauncher != null) {
                await urlLauncher!(uri);
              } else {
                await launchUrl(uri, mode: LaunchMode.externalApplication);
              }
            }
            if (context.mounted) Navigator.of(context).pop();
          },
          child: const Text(
            'Update Now',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );
  }
}
