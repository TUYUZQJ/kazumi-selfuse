import 'dart:io';

import 'package:flutter/material.dart';
import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/services/manga/manga_archive_service.dart';
import 'package:kazumi/services/manga/manga_image_provider.dart';

/// Displays a local manga cover (image file or CBZ/ZIP archive entry) inside a
/// `2:3` poster container with downsampled memory decoding matching Kazumi's
/// Material 3 poster card language.
class MangaCoverImage extends StatelessWidget {
  const MangaCoverImage({
    super.key,
    this.coverPage,
    required this.archiveService,
    this.fallbackTitle = '',
    this.cacheWidth = 220,
    this.borderRadius,
    this.clipBehavior = Clip.none,
    this.compactFallback = false,
    this.fit = BoxFit.cover,
  });

  final MangaPageSource? coverPage;
  final MangaArchiveService archiveService;
  final String fallbackTitle;
  final double cacheWidth;
  final BorderRadius? borderRadius;
  final Clip clipBehavior;
  final bool compactFallback;
  final BoxFit fit;

  ImageProvider<Object>? _resolveImageProvider(BuildContext context) {
    final page = coverPage;
    if (page == null) return null;

    final ImageProvider<Object> baseProvider;
    if (page.isArchiveEntry) {
      baseProvider = MangaArchiveImageProvider(
        archivePath: page.archivePath!,
        entryName: page.archiveEntryName!,
        archiveService: archiveService,
      );
    } else {
      final path = page.filePath;
      if (path == null || path.isEmpty) return null;
      baseProvider = FileImage(File(path));
    }

    final memCacheWidth = MangaImageCacheScope.computeCacheWidth(
      logicalWidth: cacheWidth,
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
      maxWidth: 900,
    );
    return ResizeImage.resizeIfNeeded(memCacheWidth, null, baseProvider);
  }

  @override
  Widget build(BuildContext context) {
    final provider = _resolveImageProvider(context);
    final Widget imageContent;
    if (provider == null) {
      imageContent = _buildFallback(context);
    } else {
      imageContent = Image(
        image: provider,
        fit: fit,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
        frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
          if (wasSynchronouslyLoaded || frame != null) {
            return child;
          }
          return _buildFallback(context);
        },
        errorBuilder: (context, _, _) => _buildFallback(context),
      );
    }

    final Widget clipped =
        borderRadius != null && clipBehavior != Clip.none
            ? ClipRRect(
                borderRadius: borderRadius!,
                clipBehavior: clipBehavior,
                child: imageContent,
              )
            : imageContent;

    return AspectRatio(aspectRatio: 2 / 3, child: clipped);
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
                Icons.menu_book_rounded,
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
