import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:kazumi/services/manga_server/manga_server_network_utils.dart';

/// Authenticated cover/thumbnail widget for Komga and Kavita series & chapters,
/// honoring per-server `allowInsecureTls` and LAN proxy bypass with a Material 3
/// gradient fallback on missing/failed covers.
class MangaServerCoverImage extends StatelessWidget {
  const MangaServerCoverImage({
    super.key,
    this.imageUrl,
    this.headers = const <String, String>{},
    this.allowInsecureTls = false,
    this.fallbackTitle = '',
    this.fallbackIcon = Icons.menu_book_rounded,
    this.fit = BoxFit.cover,
    this.borderRadius,
    this.compactFallback = false,
    this.cacheWidth,
    this.cacheHeight,
    this.clipBehavior = Clip.antiAlias,
  });

  final String? imageUrl;
  final Map<String, String> headers;
  final bool allowInsecureTls;
  final String fallbackTitle;
  final IconData fallbackIcon;
  final BoxFit fit;
  final BorderRadius? borderRadius;
  final bool compactFallback;
  final double? cacheWidth;
  final double? cacheHeight;
  final Clip clipBehavior;

  static int? _toMemCachePx(double? logicalSize, double dpr) {
    if (logicalSize == null || !logicalSize.isFinite || logicalSize <= 0) {
      return null;
    }
    final scaled = (logicalSize * dpr).round();
    return scaled < 1 ? 1 : scaled;
  }

  (int?, int?) _resolveMemCacheSize(BuildContext context) {
    if (cacheWidth == null && cacheHeight == null) return (null, null);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final w = _toMemCachePx(cacheWidth, dpr);
    final h = _toMemCachePx(cacheHeight, dpr);
    if (w == null || h == null) return (w, h);
    switch (fit) {
      case BoxFit.none:
      case BoxFit.scaleDown:
        return (null, null);
      case BoxFit.fill:
        return (w, h);
      case BoxFit.fitWidth:
        return (w, null);
      case BoxFit.fitHeight:
        return (null, h);
      case BoxFit.contain:
        return cacheWidth! > cacheHeight! ? (w, null) : (null, h);
      case BoxFit.cover:
        if (cacheWidth! > cacheHeight!) return (null, h);
        if (cacheWidth! < cacheHeight!) return (w, null);
        return (w, h);
    }
  }

  @override
  Widget build(BuildContext context) {
    final resolvedUrl = imageUrl?.trim();
    final Widget content;
    if (resolvedUrl == null || resolvedUrl.isEmpty) {
      content = _buildFallback(context);
    } else {
      final (memCacheWidth, memCacheHeight) = _resolveMemCacheSize(context);
      content = CachedNetworkImage(
        imageUrl: resolvedUrl,
        cacheManager: MangaServerImageCacheManager.forTls(
          allowInsecureTls: allowInsecureTls,
        ),
        httpHeaders: headers,
        fit: fit,
        memCacheWidth: memCacheWidth,
        memCacheHeight: memCacheHeight,
        fadeInDuration: const Duration(milliseconds: 120),
        fadeOutDuration: Duration.zero,
        placeholder: (context, _) => _buildFallback(context),
        errorWidget: (context, _, _) => _buildFallback(context),
      );
    }

    if (borderRadius != null && clipBehavior != Clip.none) {
      return ClipRRect(
        borderRadius: borderRadius!,
        clipBehavior: clipBehavior,
        child: content,
      );
    }
    return content;
  }

  Widget _buildFallback(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final trimmedTitle = fallbackTitle.trim();
    final showTitle = !compactFallback && trimmedTitle.isNotEmpty;

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            colors.surfaceContainerHigh,
            Color.alphaBlend(
              colors.secondaryContainer.withValues(alpha: 0.65),
              colors.surfaceContainerHigh,
            ),
          ],
        ),
      ),
      child: Center(
        child: Padding(
          padding: EdgeInsets.all(compactFallback ? 8 : 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                fallbackIcon,
                size: compactFallback ? 26 : 34,
                color: colors.onSecondaryContainer.withValues(alpha: 0.72),
              ),
              if (showTitle) ...[
                const SizedBox(height: 8),
                Flexible(
                  child: Text(
                    trimmedTitle,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                      height: 1.25,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
