import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/services/manga/manga_image_provider.dart';

/// Displays a single decoded manga page from a local file or CBZ/ZIP archive.
///
/// Uses [MangaImageCacheScope.providerFor] to keep decoded bitmaps downsampled
/// and tracked for session eviction, renders a calm dark placeholder while
/// decoding, and offers an inline retry card on decode failure.
class MangaPageImage extends StatefulWidget {
  const MangaPageImage({
    super.key,
    required this.page,
    required this.cacheScope,
    required this.cacheWidth,
    required this.pageIndex,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.center,
    this.fallbackAspectRatio,
    this.onAspectRatioResolved,
  });

  final MangaPageSource page;
  final MangaImageCacheScope cacheScope;
  final int cacheWidth;
  final int pageIndex;
  final BoxFit fit;
  final AlignmentGeometry alignment;
  final double? fallbackAspectRatio;
  final ValueChanged<double>? onAspectRatioResolved;

  @override
  State<MangaPageImage> createState() => _MangaPageImageState();
}

class _MangaPageImageState extends State<MangaPageImage> {
  static const Color _surfaceColor = Color(0xFF141418);
  static const Color _errorCardColor = Color(0xFF1F2026);

  late ImageProvider<Object> _provider;
  int _retryGeneration = 0;

  ImageStream? _imageStream;
  ImageStreamListener? _streamListener;
  double? _reportedAspectRatio;
  bool _hasDependencies = false;

  @override
  void initState() {
    super.initState();
    _provider = _resolveProvider();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _hasDependencies = true;
    _syncImageStream();
  }

  @override
  void didUpdateWidget(covariant MangaPageImage oldWidget) {
    super.didUpdateWidget(oldWidget);

    final pageChanged = oldWidget.page != widget.page;
    final providerInputsChanged =
        pageChanged ||
        !identical(oldWidget.cacheScope, widget.cacheScope) ||
        oldWidget.cacheWidth != widget.cacheWidth ||
        oldWidget.pageIndex != widget.pageIndex;

    if (providerInputsChanged) {
      if (pageChanged) {
        _retryGeneration = 0;
        _reportedAspectRatio = null;
      }
      _detachImageStream();
      _provider = _resolveProvider();
    }

    if (_hasDependencies &&
        (providerInputsChanged ||
            (oldWidget.onAspectRatioResolved == null) !=
                (widget.onAspectRatioResolved == null))) {
      _syncImageStream();
    }
  }

  @override
  void dispose() {
    _detachImageStream();
    super.dispose();
  }

  ImageProvider<Object> _resolveProvider() {
    return widget.cacheScope.providerFor(
      widget.page,
      cacheWidth: widget.cacheWidth,
      pageIndex: widget.pageIndex,
    );
  }

  void _detachImageStream() {
    final stream = _imageStream;
    final listener = _streamListener;
    if (stream != null && listener != null) {
      stream.removeListener(listener);
    }
    _imageStream = null;
    _streamListener = null;
  }

  void _syncImageStream() {
    if (widget.onAspectRatioResolved == null) {
      _detachImageStream();
      return;
    }

    final nextStream = _provider.resolve(createLocalImageConfiguration(context));
    if (_imageStream?.key == nextStream.key && _streamListener != null) {
      return;
    }

    _detachImageStream();
    final listener = ImageStreamListener(
      _handleImageFrame,
      onError: (Object _, StackTrace? _) {},
    );
    _imageStream = nextStream;
    _streamListener = listener;
    nextStream.addListener(listener);
  }

  void _handleImageFrame(ImageInfo info, bool synchronousCall) {
    final width = info.image.width;
    final height = info.image.height;
    if (width <= 0 || height <= 0) {
      return;
    }
    final ratio = width / height;
    if (!ratio.isFinite || ratio <= 0) {
      return;
    }
    if (_reportedAspectRatio != null &&
        (_reportedAspectRatio! - ratio).abs() < 1e-3) {
      return;
    }
    _reportedAspectRatio = ratio;

    void notifyParent() {
      if (!mounted) {
        return;
      }
      widget.onAspectRatioResolved?.call(ratio);
    }

    if (synchronousCall ||
        SchedulerBinding.instance.schedulerPhase != SchedulerPhase.idle) {
      WidgetsBinding.instance.addPostFrameCallback((_) => notifyParent());
    } else {
      notifyParent();
    }
  }

  Future<void> _handleRetry() async {
    _detachImageStream();
    final current = _provider;
    try {
      await current.evict();
      if (current is ResizeImage) {
        await current.imageProvider.evict();
      }
    } catch (_) {
      // Eviction failures should not block a retry rebuild.
    }

    if (!mounted) {
      return;
    }

    setState(() {
      _retryGeneration++;
      _reportedAspectRatio = null;
      _provider = _resolveProvider();
    });
    if (_hasDependencies) {
      _syncImageStream();
    }
  }

  Widget _wrapFallbackAspectRatio(Widget child) {
    final ratio = widget.fallbackAspectRatio;
    if (ratio != null && ratio.isFinite && ratio > 0) {
      return AspectRatio(aspectRatio: ratio, child: child);
    }
    return child;
  }

  Widget _buildLoadingPlaceholder(BuildContext context) {
    final theme = Theme.of(context);
    return _wrapFallbackAspectRatio(
      ColoredBox(
        color: _surfaceColor,
        child: Center(
          child: Text(
            'P.${widget.pageIndex + 1}',
            style: theme.textTheme.titleMedium?.copyWith(
              color: Colors.white.withValues(alpha: 0.36),
              fontWeight: FontWeight.w600,
              letterSpacing: 0.8,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildErrorPlaceholder(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return _wrapFallbackAspectRatio(
      ColoredBox(
        color: _surfaceColor,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: _errorCardColor,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.08),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 18,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.broken_image_outlined,
                          size: 38,
                          color: colorScheme.error.withValues(alpha: 0.88),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          widget.page.displayName,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: Colors.white.withValues(alpha: 0.92),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '图片加载失败或格式暂不支持',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: Colors.white.withValues(alpha: 0.65),
                          ),
                        ),
                        const SizedBox(height: 14),
                        FilledButton.tonalIcon(
                          onPressed: _handleRetry,
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('重试'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Image(
      key: ValueKey<String>(
        '${widget.page.id}@${widget.cacheWidth}#$_retryGeneration',
      ),
      image: _provider,
      fit: widget.fit,
      alignment: widget.alignment,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      frameBuilder:
          (
            BuildContext context,
            Widget child,
            int? frame,
            bool wasSynchronouslyLoaded,
          ) {
            if (wasSynchronouslyLoaded || frame != null) {
              return child;
            }
            return _buildLoadingPlaceholder(context);
          },
      errorBuilder:
          (BuildContext context, Object error, StackTrace? stackTrace) {
            return _buildErrorPlaceholder(context);
          },
    );
  }
}
