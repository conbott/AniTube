import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/anime.dart';
import '../../core/services/mal_score_service.dart';
import '../../providers/settings_provider.dart';
import 'rating_source_selector.dart';

class AnimeCard extends StatelessWidget {
  final Anime anime;
  final VoidCallback onTap;
  final double width;
  final double? height;
  final bool isHorizontal;

  const AnimeCard({
    super.key,
    required this.anime,
    required this.onTap,
    this.width = 135,
    this.height = 195,
    this.isHorizontal = false,
  });

  Widget _buildPosterPlaceholder(bool isDark) {
    return Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF181818) : const Color(0xFFE8E8E8),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: isDark
              ? [const Color(0xFF262626), const Color(0xFF121212)]
              : [const Color(0xFFF5F5F5), const Color(0xFFE0E0E0)],
        ),
      ),
      padding: const EdgeInsets.all(8),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.movie_creation_outlined,
              size: 30,
              color: AppColors.lemonGreen.withValues(alpha: 0.8),
            ),
            const SizedBox(height: 6),
            Text(
              anime.displayTitle,
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w600,
                color: isDark ? Colors.white70 : Colors.black87,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    if (isHorizontal) {
      // Horizontal row style (like YouTube video tile)
      return InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 120,
                  height: 75,
                  child: anime.hasValidCover
                      ? CachedNetworkImage(
                          imageUrl: anime.bannerImage ?? anime.coverImage,
                          fit: BoxFit.cover,
                          memCacheWidth: 360,
                          placeholder: (context, url) => Container(
                            color: isDark ? AppColors.darkCard : AppColors.lightCard,
                            child: const Center(
                              child: SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              ),
                            ),
                          ),
                          errorWidget: (context, url, error) => _buildPosterPlaceholder(isDark),
                        )
                      : _buildPosterPlaceholder(isDark),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      anime.displayTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                          decoration: BoxDecoration(
                            color: AppColors.lemonGreen.withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            anime.format,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              color: isDark ? AppColors.lemonGreen : const Color(0xFF557700),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (anime.episodes != null)
                          Text(
                            '${anime.episodes} eps',
                            style: TextStyle(
                              fontSize: 12,
                              color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
                            ),
                          ),
                        const Spacer(),
                        if (anime.isUpcoming) ...[
                          const Icon(Icons.calendar_today, size: 10, color: Colors.amberAccent),
                          const SizedBox(width: 2),
                          const Text(
                            'SOON',
                            style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.amberAccent),
                          ),
                        ] else ...[
                          if (anime.averageScore > 0)
                            const Icon(Icons.star, size: 14, color: AppColors.scoreBadge),
                          const SizedBox(width: 2),
                          ListenableBuilder(
                            listenable: MalScoreService.instance,
                            builder: (_, _) {
                              String ratingSource = 'all';
                              try {
                                ratingSource = Provider.of<SettingsProvider>(context).ratingSource;
                              } catch (_) {}
                              if ((ratingSource == 'all' || ratingSource == 'mal') &&
                                  anime.malId != null &&
                                  anime.malId! > 0 &&
                                  anime.malScore == null &&
                                  MalScoreService.instance.getCachedAnimeScore(anime.malId) == null) {
                                MalScoreService.instance.fetchScore(kind: 'anime', malId: anime.malId!);
                              } else if (ratingSource == 'kitsu' &&
                                  MalScoreService.instance.getCachedKitsuScore('anime', anime.displayTitle) == null) {
                                MalScoreService.instance.fetchKitsuScore(kind: 'anime', title: anime.displayTitle);
                              }
                              final mal = anime.malScore ??
                                  MalScoreService.instance.getCachedAnimeScore(anime.malId);
                              final al = anime.averageScore > 0 ? anime.averageScore / 10.0 : null;
                              final kt = MalScoreService.instance.getCachedKitsuScore('anime', anime.displayTitle);
                              final label = RatingSourceDropdown.formatBadgeText(
                                ratingSource: ratingSource,
                                alScore: al,
                                malScore: mal,
                                kitsuScore: kt,
                                alPrefix: 'AL',
                              );
                              return Text(
                                label,
                                style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
                              );
                            },
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    // Vertical card style (Posters in carousels & grids)
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Stack(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: height != null
                      ? SizedBox(
                          width: width,
                          height: height,
                          child: anime.hasValidCover
                              ? CachedNetworkImage(
                                  imageUrl: anime.coverImage,
                                  fit: BoxFit.cover,
                                  memCacheWidth: 360,
                                  placeholder: (context, url) => Container(
                                    color: isDark ? AppColors.darkCard : AppColors.lightCard,
                                    child: const Center(
                                      child: SizedBox(
                                        width: 20,
                                        height: 20,
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      ),
                                    ),
                                  ),
                                  errorWidget: (context, url, error) => _buildPosterPlaceholder(isDark),
                                )
                              : _buildPosterPlaceholder(isDark),
                        )
                      : AspectRatio(
                          aspectRatio: 0.7,
                          child: anime.hasValidCover
                              ? CachedNetworkImage(
                                  imageUrl: anime.coverImage,
                                  fit: BoxFit.cover,
                                  memCacheWidth: 360,
                                  placeholder: (context, url) => Container(
                                    color: isDark ? AppColors.darkCard : AppColors.lightCard,
                                    child: const Center(
                                      child: SizedBox(
                                        width: 20,
                                        height: 20,
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      ),
                                    ),
                                  ),
                                  errorWidget: (context, url, error) => _buildPosterPlaceholder(isDark),
                                )
                              : _buildPosterPlaceholder(isDark),
                        ),
                ),
                // Score or Upcoming badge in top right
                Positioned(
                  top: 6,
                  right: 6,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: anime.isUpcoming
                            ? Colors.amber.withValues(alpha: 0.4)
                            : Colors.white.withValues(alpha: 0.1),
                        width: 0.5,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (anime.isUpcoming) ...[
                          const Icon(Icons.calendar_today, size: 9, color: Colors.amberAccent),
                          const SizedBox(width: 3),
                          const Text(
                            'UPCOMING',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              color: Colors.amberAccent,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ] else ...[
                          if (anime.averageScore > 0) ...[
                            const Icon(Icons.star, size: 11, color: AppColors.scoreBadge),
                            const SizedBox(width: 3),
                          ],
                          ListenableBuilder(
                            listenable: MalScoreService.instance,
                            builder: (_, _) {
                              String ratingSource = 'all';
                              try {
                                ratingSource = Provider.of<SettingsProvider>(context).ratingSource;
                              } catch (_) {}
                              if ((ratingSource == 'all' || ratingSource == 'mal') &&
                                  anime.malId != null &&
                                  anime.malId! > 0 &&
                                  anime.malScore == null &&
                                  MalScoreService.instance.getCachedAnimeScore(anime.malId) == null) {
                                MalScoreService.instance.fetchScore(kind: 'anime', malId: anime.malId!);
                              } else if (ratingSource == 'kitsu' &&
                                  MalScoreService.instance.getCachedKitsuScore('anime', anime.displayTitle) == null) {
                                MalScoreService.instance.fetchKitsuScore(kind: 'anime', title: anime.displayTitle);
                              }
                              final mal = anime.malScore ??
                                  MalScoreService.instance.getCachedAnimeScore(anime.malId);
                              final al = anime.averageScore > 0 ? anime.averageScore / 10.0 : null;
                              final kt = MalScoreService.instance.getCachedKitsuScore('anime', anime.displayTitle);
                              final text = RatingSourceDropdown.formatBadgeText(
                                ratingSource: ratingSource,
                                alScore: al,
                                malScore: mal,
                                kitsuScore: kt,
                              );
                              return Text(
                                text,
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              );
                            },
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                // Format badge in bottom left
                Positioned(
                  bottom: 6,
                  left: 6,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: AppColors.lemonGreen,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      anime.format,
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        color: Colors.black,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              anime.displayTitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 13,
                height: 1.2,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
