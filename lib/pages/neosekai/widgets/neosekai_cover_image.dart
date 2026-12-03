import 'package:cached_network_image/cached_network_image.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:kazumi/modules/neosekai/neosekai_models.dart';
import 'package:kazumi/services/network/proxy_aware_image_cache_manager.dart';

/// Cover and thumbnail image widget for NeoSekai media with sequential mirror
/// fallback, `expires_at`-aware caching bypass, and Material 3 placeholder tint.
class NeoSekaiCoverImage extends StatefulWidget {
  const NeoSekaiCoverImage({
    super.key,
    this.image,
    this.preferredStyle = NeoSekaiImageStyle.thumb,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.memCacheWidth,
    this.memCacheHeight,
    this.borderRadius,
    this.fallbackIcon = Icons.menu_book_outlined,
  });

  final NeoSekaiImageMedia? image;
  final NeoSekaiImageStyle preferredStyle;
  final BoxFit fit;
  final double? width;
  final double? height;
  final int? memCacheWidth;
  final int? memCacheHeight;
  final BorderRadius? borderRadius;
  final IconData fallbackIcon;

  @override
  State<NeoSekaiCoverImage> createState() => _NeoSekaiCoverImageState();
}

class _NeoSekaiCoverImageState extends State<NeoSekaiCoverImage> {
  int _attemptIndex = 0;
  int? _scheduledRetryAttempt;

  @override
  void didUpdateWidget(covariant NeoSekaiCoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldFile = oldWidget.image?.selectFile(oldWidget.preferredStyle);
    final newFile = widget.image?.selectFile(widget.preferredStyle);
    if (oldWidget.image?.uid != widget.image?.uid ||
        oldWidget.preferredStyle != widget.preferredStyle ||
        oldFile != newFile) {
      _attemptIndex = 0;
      _scheduledRetryAttempt = null;
    }
  }

  void _scheduleFallbackAttempt(int failedAttempt, int candidateCount) {
    if (failedAttempt + 1 >= candidateCount) {
      return;
    }
    if (_scheduledRetryAttempt == failedAttempt) {
      return;
    }
    _scheduledRetryAttempt = failedAttempt;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      if (_attemptIndex != failedAttempt) {
        return;
      }
      setState(() {
        _attemptIndex = failedAttempt + 1;
        _scheduledRetryAttempt = null;
      });
    });
  }

  static Color? _parseHexColor(String? raw) {
    if (raw == null) {
      return null;
    }
    var hex = raw.trim();
    if (hex.isEmpty) {
      return null;
    }
    if (hex.startsWith('#')) {
      hex = hex.substring(1);
    } else if (hex.startsWith('0x') || hex.startsWith('0X')) {
      hex = hex.substring(2);
    }
    if (hex.length == 3) {
      hex = '${hex[0]}${hex[0]}${hex[1]}${hex[1]}${hex[2]}${hex[2]}';
    } else if (hex.length == 4) {
      hex =
          '${hex[0]}${hex[0]}${hex[1]}${hex[1]}${hex[2]}${hex[2]}${hex[3]}${hex[3]}';
    }
    if (hex.length == 6) {
      final rgb = int.tryParse(hex, radix: 16);
      if (rgb == null) {
        return null;
      }
      return Color(0xFF000000 | rgb);
    }
    if (hex.length == 8) {
      final argb = int.tryParse(hex, radix: 16);
      if (argb == null) {
        return null;
      }
      return Color(argb);
    }
    return null;
  }

  Color _resolvePlaceholderColor(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final parsed = _parseHexColor(widget.image?.placeholder?.color);
    if (parsed == null) {
      return colors.surfaceContainerHighest;
    }
    final tintAlpha = theme.brightness == Brightness.dark ? 0.35 : 0.45;
    return Color.alphaBlend(
      parsed.withValues(alpha: tintAlpha),
      colors.surfaceContainerHighest,
    );
  }

  double _resolveFallbackIconSize() {
    final w = widget.width;
    final h = widget.height;
    double? minDim;
    if (w != null && w.isFinite && w > 0) {
      minDim = w;
    }
    if (h != null && h.isFinite && h > 0) {
      minDim = minDim == null ? h : (h < minDim ? h : minDim);
    }
    if (minDim != null && minDim < 56) {
      return (minDim * 0.46).clamp(14.0, 26.0);
    }
    return 32.0;
  }

  Widget _buildPlaceholder(BuildContext context) {
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: ColoredBox(color: _resolvePlaceholderColor(context)),
    );
  }

  Widget _buildFallback(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: ColoredBox(
        color: _resolvePlaceholderColor(context),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Icon(
              widget.fallbackIcon,
              size: _resolveFallbackIconSize(),
              color: colors.onSurfaceVariant.withValues(alpha: 0.65),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final file = widget.image?.selectFile(widget.preferredStyle);
    final candidateUrls = file?.candidateUrls ?? const <String>[];
    final sanitizedMemCacheWidth =
        widget.memCacheWidth != null && widget.memCacheWidth! > 0
            ? widget.memCacheWidth
            : null;
    final sanitizedMemCacheHeight =
        widget.memCacheHeight != null && widget.memCacheHeight! > 0
            ? widget.memCacheHeight
            : null;

    final Widget content;
    if (candidateUrls.isEmpty || _attemptIndex >= candidateUrls.length) {
      content = _buildFallback(context);
    } else {
      final attemptIndex = _attemptIndex;
      final currentUrl = candidateUrls[attemptIndex];
      final hasMoreCandidates = attemptIndex + 1 < candidateUrls.length;

      if (file?.expiresAt == null) {
        content = CachedNetworkImage(
          key: ValueKey<String>('neosekai_cached_${attemptIndex}_$currentUrl'),
          imageUrl: currentUrl,
          cacheManager: ProxyAwareImageCacheManager.instance,
          fit: widget.fit,
          width: widget.width,
          height: widget.height,
          memCacheWidth: sanitizedMemCacheWidth,
          memCacheHeight: sanitizedMemCacheHeight,
          fadeInDuration: const Duration(milliseconds: 120),
          fadeOutDuration: Duration.zero,
          placeholder: (context, _) => _buildPlaceholder(context),
          errorWidget: (context, _, _) {
            if (hasMoreCandidates) {
              _scheduleFallbackAttempt(attemptIndex, candidateUrls.length);
              return _buildPlaceholder(context);
            }
            return _buildFallback(context);
          },
        );
      } else {
        content = Image.network(
          currentUrl,
          key: ValueKey<String>('neosekai_signed_${attemptIndex}_$currentUrl'),
          fit: widget.fit,
          width: widget.width,
          height: widget.height,
          cacheWidth: sanitizedMemCacheWidth,
          cacheHeight: sanitizedMemCacheHeight,
          frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
            if (wasSynchronouslyLoaded || frame != null) {
              return child;
            }
            return _buildPlaceholder(context);
          },
          errorBuilder: (context, _, _) {
            if (hasMoreCandidates) {
              _scheduleFallbackAttempt(attemptIndex, candidateUrls.length);
              return _buildPlaceholder(context);
            }
            return _buildFallback(context);
          },
        );
      }
    }

    final radius = widget.borderRadius;
    if (radius != null) {
      return ClipRRect(
        borderRadius: radius,
        child: content,
      );
    }
    return content;
  }
}
