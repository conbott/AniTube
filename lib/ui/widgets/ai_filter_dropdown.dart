import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/anime.dart';
import '../../core/models/manga.dart';
import '../../core/services/anisearch_service.dart';
import '../../core/services/nsfw_sources_service.dart';
import '../../providers/settings_provider.dart';

/// Identifies AI-generated works (e.g. Stable Diffusion, NovelAI, Midjourney,
/// `[AI Generated]` tags/titles) and lets users show all works, hide AI works,
/// or isolate AI-generated works across every section.
class AiFilterHelper {
  AiFilterHelper._();

  static const String all = 'all';
  static const String noAi = 'no_ai';
  static const String aiOnly = 'ai_only';

  static final RegExp _aiTextRx = RegExp(
    r'(\[ai\]|\(ai\)|\bai[\s_-]*(generated|art|illust(?:ration)?|comic|work|manga|cg|image)\b|\b(stable[\s_-]*diffusion|novel[\s_-]*ai|midjourney|nijijourney|dall-?e)\b|#ai\b)',
    caseSensitive: false,
  );

  static const Set<String> _exactAiTags = {
    'ai',
    'ai art',
    'ai-art',
    'ai generated',
    'ai-generated',
    'ai_generated',
    'ai illustration',
    'novelai',
    'stable diffusion',
    'midjourney',
    'synthetic media',
  };

  static bool isAiGenerated({
    required String title,
    String description = '',
    List<String> tags = const [],
    List<String> genres = const [],
  }) {
    if (_aiTextRx.hasMatch(title)) return true;
    if (description.isNotEmpty && _aiTextRx.hasMatch(description)) return true;
    for (final t in tags) {
      final norm = t.toLowerCase().trim();
      if (_exactAiTags.contains(norm) || _aiTextRx.hasMatch(norm)) return true;
    }
    for (final g in genres) {
      final norm = g.toLowerCase().trim();
      if (_exactAiTags.contains(norm) || _aiTextRx.hasMatch(norm)) return true;
    }
    return false;
  }

  static bool matchesFields(
    String filterMode, {
    required String title,
    String description = '',
    List<String> tags = const [],
    List<String> genres = const [],
  }) {
    if (filterMode == all || filterMode.isEmpty) return true;
    final ai = isAiGenerated(
      title: title,
      description: description,
      tags: tags,
      genres: genres,
    );
    if (filterMode == noAi) return !ai;
    if (filterMode == aiOnly) return ai;
    return true;
  }

  static bool matchesAnime(String filterMode, Anime a) => matchesFields(
        filterMode,
        title: '${a.title} ${a.englishTitle} ${a.nativeTitle}',
        description: a.description,
        genres: a.genres,
        tags: a.studios,
      );

  static bool matchesManga(String filterMode, MangaSummary m) => matchesFields(
        filterMode,
        title: '${m.title} ${m.altTitles.join(" ")} ${m.latestChapter}',
        tags: m.authors,
      );

  static bool matchesLiveAction(String filterMode, LiveActionItem l) => matchesFields(
        filterMode,
        title: l.title,
        description: l.description,
      );

  static bool matchesNsfwVideo(String filterMode, NsfwVideoItem v) => matchesFields(
        filterMode,
        title: v.title,
      );
}

/// Compact dropdown allowing users to show All works, Hide AI, or isolate AI Only.
class AiFilterDropdown extends StatelessWidget {
  final bool compact;

  const AiFilterDropdown({
    super.key,
    this.compact = true,
  });

  static const List<({String id, String label, String shortLabel})> modes = [
    (id: AiFilterHelper.all, label: 'All (Human + AI)', shortLabel: 'All'),
    (id: AiFilterHelper.noAi, label: 'Human Works Only (Hide AI)', shortLabel: 'No AI'),
    (id: AiFilterHelper.aiOnly, label: 'AI-Generated Only', shortLabel: 'AI Only'),
  ];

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
    final current = modes.any((m) => m.id == settings!.aiFilter)
        ? settings.aiFilter
        : AiFilterHelper.all;
    final isActive = current != AiFilterHelper.all;

    return Container(
      height: compact ? 30 : 38,
      padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 12),
      decoration: BoxDecoration(
        color: isActive
            ? AppColors.lemonGreen.withValues(alpha: 0.16)
            : (isDark ? AppColors.darkCard : AppColors.lightCard),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isActive
              ? AppColors.lemonGreen
              : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
        ),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: current,
          isDense: true,
          isExpanded: expandInPortrait,
          dropdownColor: isDark ? AppColors.darkCard : AppColors.lightCard,
          icon: Icon(
            Icons.auto_awesome_outlined,
            size: 13,
            color: isActive ? AppColors.lemonGreen : Colors.grey,
          ),
          style: TextStyle(
            fontSize: compact ? 11 : 12.5,
            fontWeight: FontWeight.bold,
            color: isActive
                ? AppColors.lemonGreen
                : (isDark ? Colors.white : Colors.black),
          ),
          items: modes
              .map(
                (m) => DropdownMenuItem(
                  value: m.id,
                  child: Text(
                    compact ? m.shortLabel : m.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              )
              .toList(),
          onChanged: (val) {
            if (val != null) {
              settings!.setAiFilter(val);
            }
          },
        ),
      ),
    );
  }
}
