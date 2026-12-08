import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/pages/jellyfin/jellyfin_poster_image.dart';
import 'package:kazumi/pages/video/video_playback_args.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/utils/format.dart';

/// 点击「继续观看」中的分集或电影条目，直接进入播放器并从该条目断点续播。
///
/// 对剧集分集，会尽力先拉取同剧集完整分集列表以支持播放器内切集与自动连播；
/// 若拉取失败则安全回退为单集播放，保证点击立即可播。
Future<void> openJellyfinResumeItem(
  BuildContext context, {
  required JellyfinService jellyfinService,
  required JellyfinMediaItem item,
}) async {
  if (item.isEpisode) {
    final seriesId = item.seriesId?.trim() ?? '';
    final seriesTitle =
        (item.seriesName != null && item.seriesName!.trim().isNotEmpty)
        ? item.seriesName!.trim()
        : item.name;
    final seriesCoverUrl =
        seriesId.isNotEmpty && item.hasSeriesPrimaryImage
        ? jellyfinService.buildItemPrimaryImageUrlById(
            seriesId,
            item.seriesPrimaryImageTag,
            maxHeight: 600,
          )
        : null;

    List<JellyfinPlayableItem>? allPlayable;
    var initialIndex = 0;

    if (seriesId.isNotEmpty) {
      try {
        final episodes = await jellyfinService.fetchSeriesEpisodes(seriesId);
        final matchedIndex = episodes.indexWhere((ep) => ep.id == item.id);
        if (matchedIndex >= 0) {
          allPlayable = episodes
              .map((ep) {
                final coverUrl =
                    jellyfinService.buildPrimaryImageUrl(
                      ep,
                      maxWidth: 480,
                      maxHeight: null,
                    ) ??
                    seriesCoverUrl;
                return JellyfinPlayableItem.fromMediaItem(
                  ep,
                  coverUrl: coverUrl,
                );
              })
              .toList(growable: false);
          initialIndex = matchedIndex;
        }
      } catch (_) {
        // 拉取完整分集失败时回退单集播放，不阻断续播入口。
      }
    }

    if (!context.mounted) return;
    final episodesArg =
        allPlayable ??
        <JellyfinPlayableItem>[
          JellyfinPlayableItem.fromMediaItem(
            item,
            coverUrl:
                jellyfinService.buildPrimaryImageUrl(
                  item,
                  maxWidth: 480,
                  maxHeight: null,
                ) ??
                seriesCoverUrl,
          ),
        ];

    await context.pushNamed(
      '/video/',
      arguments: JellyfinVideoPlaybackArgs(
        seriesTitle: seriesTitle,
        seriesId: seriesId.isNotEmpty ? seriesId : null,
        episodes: episodesArg,
        initialEpisodeIndex: initialIndex,
      ),
    );
    return;
  }

  final coverUrl = jellyfinService.buildPrimaryImageUrl(
    item,
    maxHeight: 600,
  );
  final playable = JellyfinPlayableItem.fromMediaItem(
    item,
    coverUrl: coverUrl,
  );
  await context.pushNamed(
    '/video/',
    arguments: JellyfinVideoPlaybackArgs(
      seriesTitle: item.name,
      episodes: <JellyfinPlayableItem>[playable],
      initialEpisodeIndex: 0,
    ),
  );
}

/// Jellyfin 媒体库顶部的「继续观看」横向卡片栏（以服务端 `/Items/Resume` 顺序为准）。
class JellyfinContinueWatchingSection extends StatelessWidget {
  const JellyfinContinueWatchingSection({
    super.key,
    required this.items,
    required this.jellyfinService,
    required this.authHeaders,
    required this.horizontalInset,
    required this.isCompact,
    required this.onTapItem,
    this.config,
    this.baseUrl,
  });

  final List<JellyfinMediaItem> items;
  final JellyfinService jellyfinService;
  final Map<String, String> authHeaders;
  final double horizontalInset;
  final bool isCompact;
  final ValueChanged<JellyfinMediaItem> onTapItem;
  final JellyfinConfig? config;
  final String? baseUrl;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return const SizedBox.shrink();
    }

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final textScaler = MediaQuery.textScalerOf(context);
    final cardWidth = isCompact ? 188.0 : 216.0;
    final thumbHeight = cardWidth * 9 / 16;
    // Padding (top 7 + bottom 8 + gap 4 = 19dp) + 1-line 12.5sp title + 1-line 11sp subtitle
    final cardHeight = thumbHeight + 19.0 + textScaler.scale(42.0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            horizontalInset,
            8,
            horizontalInset,
            8,
          ),
          child: Row(
            children: [
              Icon(
                Icons.play_circle_outline_rounded,
                size: 18,
                color: colors.primary,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Semantics(
                  header: true,
                  child: Text(
                    '继续观看',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '${items.length} 项',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          height: cardHeight,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: horizontalInset),
            itemCount: items.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (context, index) => _buildCard(
              context,
              items[index],
              cardWidth: cardWidth,
              thumbHeight: thumbHeight,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildCard(
    BuildContext context,
    JellyfinMediaItem item, {
    required double cardWidth,
    required double thumbHeight,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final thumbUrl = jellyfinService.buildPrimaryImageUrl(
      item,
      maxWidth: 480,
      maxHeight: null,
      config: config,
      baseUrl: baseUrl,
    );
    final isEpisode = item.isEpisode;
    final primaryTitle =
        isEpisode &&
            item.seriesName != null &&
            item.seriesName!.trim().isNotEmpty
        ? item.seriesName!.trim()
        : item.name;
    final code = item.episodeCode;
    final progressText = item.playbackPositionTicks > 0
        ? '看到 ${durationToString(item.resumePosition)}'
        : '';
    final subtitleParts = <String>[
      if (isEpisode && item.displayEpisodeTitle.isNotEmpty)
        item.displayEpisodeTitle,
      if (progressText.isNotEmpty) progressText,
    ];
    final subtitle = subtitleParts.join(' · ');
    final hasProgress =
        item.playbackPositionTicks > 0 && item.runTimeTicks > 0;

    return SizedBox(
      width: cardWidth,
      child: Material(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => onTapItem(item),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: thumbHeight,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    JellyfinPosterImage(
                      imageUrl: thumbUrl,
                      headers: authHeaders,
                      fallbackTitle: primaryTitle,
                      fallbackIcon: isEpisode
                          ? Icons.tv_rounded
                          : Icons.movie_rounded,
                      compactFallback: true,
                      cacheWidth: cardWidth,
                      cacheHeight: thumbHeight,
                      clipBehavior: Clip.none,
                    ),
                    if (isEpisode && code.isNotEmpty)
                      Positioned(
                        top: 6,
                        left: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.66),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            code,
                            maxLines: 1,
                            softWrap: false,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              fontSize: 10.5,
                              height: 1.15,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ),
                    Positioned(
                      right: 6,
                      bottom: hasProgress ? 7 : 6,
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.62),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.play_arrow_rounded,
                          size: 16,
                          color: Colors.white,
                        ),
                      ),
                    ),
                    if (hasProgress)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: LinearProgressIndicator(
                          value: item.progressRatio,
                          minHeight: 3,
                          backgroundColor: Colors.black.withValues(alpha: 0.45),
                          color: colors.primary,
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(9, 7, 9, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        primaryTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          height: 1.2,
                        ),
                      ),
                      if (subtitle.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 11,
                            color: colors.onSurfaceVariant,
                            height: 1.2,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
