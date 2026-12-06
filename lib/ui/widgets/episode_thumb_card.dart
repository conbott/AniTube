import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/anime.dart';
import '../../core/services/anizip_service.dart';

/// YouTube-style 16:9 landscape episode thumbnail card backed by AniZip per-episode
/// frame stills (with automatic banner -> cover fallback and clean English titles).
class EpisodeThumbCard extends StatelessWidget {
  final AiringEpisodeItem item;
  final VoidCallback onTap;
  final double? width;
  final bool isNew;

  const EpisodeThumbCard({
    super.key,
    required this.item,
    required this.onTap,
    this.width,
    this.isNew = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    if (item.anime.id > 0 &&
        AniZipService.instance.getCachedEpisodeMeta(item.anime.id, item.episode) == null) {
      AniZipService.instance.fetchBundle(item.anime.id);
    }

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: SizedBox(
        width: width,
        child: ListenableBuilder(
          listenable: AniZipService.instance,
          builder: (_, _) {
            final meta = AniZipService.instance.getCachedEpisodeMeta(
              item.anime.id,
              item.episode,
            );
            final thumb = (meta?.image != null && meta!.image!.isNotEmpty)
                ? meta.image!
                : ((item.anime.bannerImage != null && item.anime.bannerImage!.isNotEmpty)
                    ? item.anime.bannerImage!
                    : item.anime.coverImage);
            final epTitle = (meta?.title != null &&
                    AniZipService.isReadableEnglishTitle(meta!.title))
                ? meta.title!
                : null;
            final runtimeLabel = (meta?.runtimeMinutes != null && meta!.runtimeMinutes! > 0)
                ? '${meta.runtimeMinutes}m'
                : (item.anime.duration != null && item.anime.duration! > 0
                    ? '${item.anime.duration}m'
                    : null);

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                AspectRatio(
                  aspectRatio: 16 / 9,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (thumb.isNotEmpty)
                          CachedNetworkImage(
                            imageUrl: thumb,
                            fit: BoxFit.cover,
                            memCacheWidth: 480,
                            placeholder: (_, _) => Container(color: AppColors.darkCard),
                            errorWidget: (_, _, _) => item.anime.coverImage.isNotEmpty &&
                                    thumb != item.anime.coverImage
                                ? CachedNetworkImage(
                                    imageUrl: item.anime.coverImage,
                                    fit: BoxFit.cover,
                                    memCacheWidth: 480,
                                    errorWidget: (_, _, _) => Container(color: AppColors.darkCard),
                                  )
                                : Container(color: AppColors.darkCard),
                          )
                        else
                          Container(color: AppColors.darkCard),
                        Positioned.fill(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.transparent,
                                  Colors.black.withValues(alpha: 0.72),
                                ],
                                stops: const [0.55, 1.0],
                              ),
                            ),
                          ),
                        ),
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
                              'EP ${item.episode}',
                              style: const TextStyle(
                                color: Colors.black,
                                fontSize: 10,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ),
                        if (isNew)
                          Positioned(
                            top: 6,
                            right: 6,
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.redAccent,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: const Text(
                                'NEW',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 9,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                        Positioned(
                          bottom: 6,
                          right: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.8),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              runtimeLabel != null
                                  ? '$runtimeLabel • ${item.relativeTime}'
                                  : item.relativeTime,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 9.5,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  epTitle ?? item.anime.displayTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    height: 1.18,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  epTitle != null ? item.anime.displayTitle : 'Episode ${item.episode} • ${item.anime.format}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
