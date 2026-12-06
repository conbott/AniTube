import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../providers/settings_provider.dart';

/// Compact Rating Source selector (`all` | `anilist` | `mal` | `kitsu`)
/// letting the user compare AL+MAL together or focus on a single database cleanly.
class RatingSourceDropdown extends StatelessWidget {
  final bool compact;

  const RatingSourceDropdown({
    super.key,
    this.compact = true,
  });

  static const List<({String id, String label, String shortLabel})> sources = [
    (id: 'all', label: 'All (AL + MAL)', shortLabel: 'AL+MAL'),
    (id: 'anilist', label: 'AniList Only', shortLabel: 'AniList'),
    (id: 'mal', label: 'MyAnimeList Only', shortLabel: 'MAL'),
    (id: 'kitsu', label: 'Kitsu Only', shortLabel: 'Kitsu'),
  ];

  static String formatBadgeText({
    required String ratingSource,
    double? alScore,
    double? malScore,
    double? kitsuScore,
    String alPrefix = '',
  }) {
    final alFmt = (alScore != null && alScore > 0) ? alScore.toStringAsFixed(1) : null;
    final malFmt = (malScore != null && malScore > 0) ? malScore.toStringAsFixed(1) : null;
    final ktFmt = (kitsuScore != null && kitsuScore > 0) ? kitsuScore.toStringAsFixed(1) : null;

    switch (ratingSource) {
      case 'anilist':
        return alFmt != null ? '${alPrefix.isNotEmpty ? "$alPrefix " : "AL "}$alFmt' : 'N/A';
      case 'mal':
        return malFmt != null ? 'MAL $malFmt' : 'N/A';
      case 'kitsu':
        return ktFmt != null ? 'KT $ktFmt' : 'N/A';
      case 'all':
      default:
        if (alFmt != null && malFmt != null) {
          return '$alFmt·M$malFmt';
        }
        if (alFmt != null) return alFmt;
        if (malFmt != null) return 'M $malFmt';
        return 'N/A';
    }
  }

  @override
  Widget build(BuildContext context) {
    SettingsProvider? settings;
    try {
      settings = Provider.of<SettingsProvider>(context);
    } catch (_) {
      settings = null;
    }
    if (settings == null) return const SizedBox.shrink();

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final expandInPortrait = !compact && MediaQuery.sizeOf(context).width < 600;
    final current = sources.any((s) => s.id == settings!.ratingSource)
        ? settings.ratingSource
        : 'all';

    return Container(
      height: compact ? 30 : 38,
      padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 12),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkCard : AppColors.lightCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
        ),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: current,
          isDense: true,
          isExpanded: expandInPortrait,
          dropdownColor: isDark ? AppColors.darkCard : AppColors.lightCard,
          icon: const Icon(Icons.star_rounded, size: 14, color: AppColors.scoreBadge),
          style: TextStyle(
            fontSize: compact ? 11 : 12.5,
            fontWeight: FontWeight.bold,
            color: isDark ? Colors.white : Colors.black,
          ),
          items: sources
              .map(
                (s) => DropdownMenuItem(
                  value: s.id,
                  child: Text(
                    compact ? s.shortLabel : s.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              )
              .toList(),
          onChanged: (val) {
            if (val != null) {
              settings!.setRatingSource(val);
            }
          },
        ),
      ),
    );
  }
}
