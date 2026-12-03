import 'dart:math' as math;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:kazumi/modules/neosekai/neosekai_models.dart';
import 'package:kazumi/pages/neosekai/widgets/neosekai_cover_image.dart';

/// Material 3 poster card for NeoSekai manga, novel, and ASMR works.
class NeoSekaiWorkCard extends StatelessWidget {
  const NeoSekaiWorkCard({
    super.key,
    required this.work,
    required this.onTap,
    this.coverCacheWidth,
    this.compact = false,
  });

  final NeoSekaiWork work;
  final VoidCallback onTap;
  final double? coverCacheWidth;
  final bool compact;

  static int? _toMemCachePx(double? logicalWidth, double dpr) {
    if (logicalWidth == null || !logicalWidth.isFinite || logicalWidth <= 0) {
      return null;
    }
    final scaled = (logicalWidth * dpr).round();
    return scaled < 1 ? 1 : scaled;
  }

  static IconData _fallbackIconFor(NeoSekaiContentType contentType) {
    switch (contentType) {
      case NeoSekaiContentType.manga:
        return Icons.menu_book_outlined;
      case NeoSekaiContentType.novel:
        return Icons.auto_stories_outlined;
      case NeoSekaiContentType.asmr:
        return Icons.headphones_outlined;
      case NeoSekaiContentType.unknown:
        return Icons.menu_book_outlined;
    }
  }

  String _resolveCountBadgeLabel() {
    switch (work.contentType) {
      case NeoSekaiContentType.manga:
        final pages = work.itemCounts['page'] ?? work.itemCount;
        if (pages > 0) {
          return '$pages 页';
        }
        if (work.unitCount > 0) {
          return '${work.unitCount} 话';
        }
        return '';
      case NeoSekaiContentType.novel:
        final chapters = work.itemCounts['chapter'] ?? work.itemCount;
        if (chapters > 0) {
          return '$chapters 章';
        }
        if (work.unitCount > 0) {
          return '${work.unitCount} 卷';
        }
        final words = work.wordCount;
        if (words != null && words > 0) {
          return words >= 10000
              ? '${(words / 10000).toStringAsFixed(1)} 万字'
              : '$words 字';
        }
        return '';
      case NeoSekaiContentType.asmr:
        final tracks = work.itemCounts['track'] ?? work.itemCount;
        final duration = work.formattedDuration;
        if (tracks > 0 && duration.isNotEmpty) {
          return compact ? '$tracks 轨' : '$tracks 轨 · $duration';
        }
        if (tracks > 0) {
          return '$tracks 轨';
        }
        if (duration.isNotEmpty) {
          return duration;
        }
        if (work.unitCount > 0) {
          return '${work.unitCount} 组';
        }
        return '';
      case NeoSekaiContentType.unknown:
        if (work.itemCount > 0) {
          return '${work.itemCount} 项';
        }
        if (work.unitCount > 0) {
          return '${work.unitCount} 单元';
        }
        return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final displayTags = work.tagHighlights
        .map((tag) => tag.name.trim())
        .where((name) => name.isNotEmpty)
        .take(2)
        .toList(growable: false);
    final subtitle = work.primarySubtitle.trim();

    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final hasBoundedWidth =
                constraints.hasBoundedWidth && constraints.maxWidth.isFinite;
            final hasBoundedHeight =
                constraints.hasBoundedHeight && constraints.maxHeight.isFinite;
            final cardWidth = hasBoundedWidth ? constraints.maxWidth : null;
            final horizontalPad =
                compact || (cardWidth != null && cardWidth < 110) ? 6.0 : 8.0;
            final verticalPadTop = compact ? 5.0 : 6.0;
            final verticalPadBottom = compact ? 6.0 : 7.0;
            final infoMaxWidth = cardWidth != null
                ? math.max(0.0, cardWidth - horizontalPad * 2)
                : null;

            final dpr = MediaQuery.devicePixelRatioOf(context);
            final memCacheWidth = _toMemCachePx(
              coverCacheWidth ?? cardWidth,
              dpr,
            );

            final coverStack = _buildCoverStack(
              context,
              memCacheWidth: memCacheWidth,
            );

            if (!hasBoundedHeight) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  AspectRatio(
                    aspectRatio: 2 / 3,
                    child: coverStack,
                  ),
                  _buildInfoContent(
                    context,
                    displayTags: displayTags,
                    subtitle: subtitle,
                    horizontalPad: horizontalPad,
                    verticalPadTop: verticalPadTop,
                    verticalPadBottom: verticalPadBottom,
                    infoMaxWidth: infoMaxWidth,
                    expandVertically: false,
                  ),
                ],
              );
            }

            if (!hasBoundedWidth) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: AspectRatio(
                      aspectRatio: 2 / 3,
                      child: coverStack,
                    ),
                  ),
                  _buildInfoContent(
                    context,
                    displayTags: displayTags,
                    subtitle: subtitle,
                    horizontalPad: horizontalPad,
                    verticalPadTop: verticalPadTop,
                    verticalPadBottom: verticalPadBottom,
                    infoMaxWidth: infoMaxWidth,
                    expandVertically: false,
                  ),
                ],
              );
            }

            final textScaler = MediaQuery.textScalerOf(context);
            final hasBottomLine = displayTags.isNotEmpty || subtitle.isNotEmpty;
            final minInfoHeight = verticalPadTop +
                verticalPadBottom +
                textScaler.scale(compact ? 32.0 : 34.0) +
                (hasBottomLine
                    ? 4.0 + textScaler.scale(compact ? 17.0 : 19.0)
                    : 0.0);

            final idealCoverHeight = constraints.maxWidth * 1.5;
            final Widget coverWidget;
            if (constraints.maxHeight - idealCoverHeight >= minInfoHeight) {
              coverWidget = AspectRatio(
                aspectRatio: 2 / 3,
                child: coverStack,
              );
            } else {
              final cappedCoverHeight = math.max(
                constraints.maxHeight * 0.45,
                constraints.maxHeight - minInfoHeight,
              );
              coverWidget = SizedBox(
                height: math.min(cappedCoverHeight, idealCoverHeight),
                child: coverStack,
              );
            }

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                coverWidget,
                Expanded(
                  child: _buildInfoContent(
                    context,
                    displayTags: displayTags,
                    subtitle: subtitle,
                    horizontalPad: horizontalPad,
                    verticalPadTop: verticalPadTop,
                    verticalPadBottom: verticalPadBottom,
                    infoMaxWidth: infoMaxWidth,
                    expandVertically: true,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildCoverStack(
    BuildContext context, {
    required int? memCacheWidth,
  }) {
    final colors = Theme.of(context).colorScheme;
    final badgeInset = compact ? 5.0 : 6.0;
    final typeLabel = work.contentType.label;
    final languageLabel = work.languageLabel.trim();
    final isR18 = work.rating?.trim().toLowerCase() == 'r18';
    final hasTopRight = isR18 || languageLabel.isNotEmpty;
    final countBadge = _resolveCountBadgeLabel();

    return Stack(
      fit: StackFit.expand,
      children: [
        NeoSekaiCoverImage(
          image: work.cover,
          preferredStyle: NeoSekaiImageStyle.thumb,
          memCacheWidth: memCacheWidth,
          fallbackIcon: _fallbackIconFor(work.contentType),
        ),
        if (typeLabel.isNotEmpty || hasTopRight)
          Positioned(
            top: badgeInset,
            left: badgeInset,
            right: badgeInset,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (typeLabel.isNotEmpty)
                  _CoverBadge(
                    label: typeLabel,
                    compact: compact,
                  ),
                if (hasTopRight) ...[
                  if (typeLabel.isNotEmpty) const SizedBox(width: 4),
                  Expanded(
                    child: Align(
                      alignment: Alignment.topRight,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (isR18)
                            _CoverBadge(
                              label: 'R18',
                              compact: compact,
                              backgroundColor: Color.alphaBlend(
                                colors.error.withValues(alpha: 0.68),
                                Colors.black.withValues(alpha: 0.65),
                              ),
                            ),
                          if (isR18 && languageLabel.isNotEmpty)
                            const SizedBox(width: 4),
                          if (languageLabel.isNotEmpty)
                            Flexible(
                              child: _CoverBadge(
                                label: languageLabel,
                                compact: compact,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        if (countBadge.isNotEmpty)
          Positioned(
            left: badgeInset,
            right: badgeInset,
            bottom: badgeInset,
            child: Align(
              alignment: Alignment.bottomRight,
              child: _CoverBadge(
                label: countBadge,
                compact: compact,
                tabularFigures: true,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildInfoContent(
    BuildContext context, {
    required List<String> displayTags,
    required String subtitle,
    required double horizontalPad,
    required double verticalPadTop,
    required double verticalPadBottom,
    required double? infoMaxWidth,
    required bool expandVertically,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final trimmedTitle = work.title.trim();
    final titleText = Text(
      trimmedTitle.isEmpty ? '未命名作品' : trimmedTitle,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.titleSmall?.copyWith(
        fontSize: compact ? 12 : 12.5,
        fontWeight: FontWeight.w600,
        height: 1.25,
        color: colors.onSurface,
      ),
    );

    final Widget? bottomRow;
    if (displayTags.isNotEmpty) {
      bottomRow = _buildTagHighlightsRow(
        displayTags,
        infoMaxWidth: infoMaxWidth,
      );
    } else if (subtitle.isNotEmpty) {
      bottomRow = Text(
        subtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        softWrap: false,
        style: theme.textTheme.labelSmall?.copyWith(
          fontSize: compact ? 10 : 10.5,
          height: 1.2,
          color: colors.onSurfaceVariant,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );
    } else {
      bottomRow = null;
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(
        horizontalPad,
        verticalPadTop,
        horizontalPad,
        verticalPadBottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: expandVertically
            ? MainAxisAlignment.spaceBetween
            : MainAxisAlignment.start,
        mainAxisSize: expandVertically ? MainAxisSize.max : MainAxisSize.min,
        children: [
          if (expandVertically) Flexible(child: titleText) else titleText,
          if (bottomRow != null) ...[
            SizedBox(height: compact ? 3 : 4),
            bottomRow,
          ],
        ],
      ),
    );
  }

  Widget _buildTagHighlightsRow(
    List<String> tags, {
    required double? infoMaxWidth,
  }) {
    if (tags.length == 1) {
      return Align(
        alignment: Alignment.centerLeft,
        child: _TagHighlightPill(
          label: tags[0],
          compact: compact,
        ),
      );
    }

    final gap = infoMaxWidth == null || infoMaxWidth > 16 ? 4.0 : 0.0;
    if (infoMaxWidth != null && infoMaxWidth > 0) {
      final firstMaxWidth = math.max(0.0, (infoMaxWidth - gap) * 0.58);
      return Row(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: firstMaxWidth),
            child: _TagHighlightPill(
              label: tags[0],
              compact: compact,
            ),
          ),
          if (gap > 0) SizedBox(width: gap),
          Flexible(
            child: _TagHighlightPill(
              label: tags[1],
              compact: compact,
            ),
          ),
        ],
      );
    }

    return Row(
      children: [
        Flexible(
          child: _TagHighlightPill(
            label: tags[0],
            compact: compact,
          ),
        ),
        const SizedBox(width: 4),
        Flexible(
          child: _TagHighlightPill(
            label: tags[1],
            compact: compact,
          ),
        ),
      ],
    );
  }
}

class _CoverBadge extends StatelessWidget {
  const _CoverBadge({
    required this.label,
    required this.compact,
    this.backgroundColor,
    this.tabularFigures = false,
  });

  final String label;
  final bool compact;
  final Color? backgroundColor;
  final bool tabularFigures;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 5 : 6,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: backgroundColor ?? Colors.black.withValues(alpha: 0.62),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        softWrap: false,
        style: theme.textTheme.labelSmall?.copyWith(
          color: Colors.white,
          fontWeight: FontWeight.w600,
          fontSize: compact ? 9.5 : 10,
          height: 1.15,
          fontFeatures:
              tabularFigures ? const [FontFeature.tabularFigures()] : null,
        ),
      ),
    );
  }
}

class _TagHighlightPill extends StatelessWidget {
  const _TagHighlightPill({
    required this.label,
    required this.compact,
  });

  final String label;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 5 : 6,
        vertical: compact ? 1.5 : 2,
      ),
      decoration: BoxDecoration(
        color: colors.secondaryContainer,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        softWrap: false,
        style: theme.textTheme.labelSmall?.copyWith(
          fontSize: compact ? 10 : 10.5,
          fontWeight: FontWeight.w500,
          height: 1.2,
          color: colors.onSecondaryContainer,
        ),
      ),
    );
  }
}
