import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Controller for reading zoom state and programmatically zooming or resetting
/// a [MangaZoomableViewport].
class MangaZoomableViewportController extends ChangeNotifier {
  static const double _zoomedThreshold = 1.01;

  _MangaZoomableViewportState? _state;
  double _scale = 1.0;

  /// Current zoom scale factor (`1.0` when unzoomed).
  double get scale => _scale;

  /// Whether the viewport is currently zoomed in beyond 1x.
  bool get isZoomed => _scale > _zoomedThreshold;

  /// Resets the viewport transformation back to `1.0x`.
  void resetZoom({bool animate = true}) {
    _state?._resetZoom(animate: animate);
  }

  /// Multiplies the current zoom scale by [factor] around [focalPoint]
  /// (defaults to the viewport center).
  void zoomByFactor(
    double factor, {
    Offset? focalPoint,
    bool animate = true,
  }) {
    _state?._zoomByFactor(
      factor,
      focalPoint: focalPoint,
      animate: animate,
    );
  }

  void _attach(_MangaZoomableViewportState state) {
    _state = state;
    _updateScale(state._currentScale, notify: false);
  }

  void _detach(_MangaZoomableViewportState state) {
    if (identical(_state, state)) {
      _state = null;
      _scale = 1.0;
    }
  }

  void _updateScale(double newScale, {bool notify = true}) {
    final normalized = newScale.isFinite && newScale > 0 ? newScale : 1.0;
    if ((normalized - _scale).abs() < 1e-4) {
      return;
    }
    _scale = normalized;
    if (notify) {
      notifyListeners();
    }
  }
}

/// Reusable zoomable viewport for manga pages and spreads.
///
/// Gesture disambiguation:
/// - When unzoomed (`scale <= 1.01`), single-finger panning is disabled on
///   [InteractiveViewer] so horizontal drags pass cleanly to a parent
///   [PageView] and vertical drags pass cleanly to a parent [ListView].
/// - When zoomed (`scale > 1.01`), single-finger panning is enabled so the
///   user can pan smoothly across the magnified page.
/// - Double-tap zooms into the tapped region (clamped to viewport bounds so
///   corners never expose empty space) or smoothly resets back to `1.0x`.
/// - Desktop `Ctrl + Mouse Wheel` zooms around the cursor without scrolling
///   enclosing scrollables, while plain mouse wheel scrolling passes straight
///   through to enclosing scrollables.
class MangaZoomableViewport extends StatefulWidget {
  const MangaZoomableViewport({
    super.key,
    required this.child,
    this.controller,
    this.minScale = 1.0,
    this.maxScale = 4.0,
    this.doubleTapScale = 2.0,
    this.onSingleTap,
    this.onZoomChanged,
    this.enableCtrlWheelZoom = true,
  })  : assert(minScale > 0, 'minScale must be greater than zero.'),
        assert(maxScale >= minScale, 'maxScale must be >= minScale.'),
        assert(doubleTapScale > 0, 'doubleTapScale must be greater than zero.');

  final Widget child;
  final MangaZoomableViewportController? controller;
  final double minScale;
  final double maxScale;
  final double doubleTapScale;
  final VoidCallback? onSingleTap;
  final ValueChanged<bool>? onZoomChanged;
  final bool enableCtrlWheelZoom;

  @override
  State<MangaZoomableViewport> createState() => _MangaZoomableViewportState();
}

class _MangaZoomableViewportState extends State<MangaZoomableViewport>
    with SingleTickerProviderStateMixin {
  static const double _doubleTapResetThreshold = 1.05;
  static const double _identitySnapThreshold = 1.001;
  static const Duration _zoomAnimationDuration = Duration(milliseconds: 180);

  late final TransformationController _transformationController =
      TransformationController();
  late final AnimationController _animationController = AnimationController(
    vsync: this,
    duration: _zoomAnimationDuration,
  );

  Animation<Matrix4>? _matrixAnimation;
  Offset? _doubleTapLocalPosition;
  bool _isZoomed = false;

  // Intercepts InteractiveViewer's unconditional mouse-wheel scaling so normal
  // wheel scrolling passes through to ListView/PageView and Ctrl+wheel is
  // handled once around the cursor.
  PointerEvent? _pendingScrollOrigin;
  Matrix4? _matrixBeforeScroll;
  bool _suppressTransformationListener = false;

  double get _currentScale =>
      _transformationController.value.getMaxScaleOnAxis();

  @override
  void initState() {
    super.initState();
    _transformationController.addListener(_handleTransformationChanged);
    _animationController.addListener(_handleAnimationTick);
    widget.controller?._attach(this);
  }

  @override
  void didUpdateWidget(covariant MangaZoomableViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach(this);
      widget.controller?._attach(this);
    }
  }

  @override
  void dispose() {
    widget.controller?._detach(this);
    _pendingScrollOrigin = null;
    _matrixBeforeScroll = null;
    _transformationController.removeListener(_handleTransformationChanged);
    _transformationController.dispose();
    _animationController.removeListener(_handleAnimationTick);
    _animationController.dispose();
    super.dispose();
  }

  Size? _viewportSize() {
    final renderObject = context.findRenderObject();
    if (renderObject is RenderBox && renderObject.hasSize) {
      final size = renderObject.size;
      if (!size.isEmpty) {
        return size;
      }
    }
    return null;
  }

  void _stopAnimation() {
    if (_animationController.isAnimating) {
      _animationController.stop();
    }
    _matrixAnimation = null;
  }

  void _handleAnimationTick() {
    final animation = _matrixAnimation;
    if (animation == null) {
      return;
    }
    _transformationController.value = animation.value;
  }

  void _animateToMatrix(Matrix4 target, {bool animate = true}) {
    _stopAnimation();
    final shouldAnimate = animate && !MediaQuery.disableAnimationsOf(context);
    if (!shouldAnimate) {
      _transformationController.value = target;
      return;
    }

    _matrixAnimation = Matrix4Tween(
      begin: _transformationController.value.clone(),
      end: target,
    ).animate(
      CurvedAnimation(
        parent: _animationController,
        curve: Curves.easeOutCubic,
      ),
    );
    _animationController
      ..reset()
      ..forward();
  }

  Matrix4 _buildClampedMatrix({
    required double targetScale,
    required double rawTx,
    required double rawTy,
    required Size viewportSize,
  }) {
    final clampedScale = targetScale.clamp(widget.minScale, widget.maxScale);
    if (clampedScale <= _identitySnapThreshold && widget.minScale >= 1.0) {
      return Matrix4.identity();
    }

    final double tx;
    final double ty;
    if (clampedScale > 1.0) {
      final minTx = -(viewportSize.width * (clampedScale - 1.0));
      final minTy = -(viewportSize.height * (clampedScale - 1.0));
      tx = rawTx.clamp(minTx, 0.0);
      ty = rawTy.clamp(minTy, 0.0);
    } else {
      tx = (viewportSize.width * (1.0 - clampedScale)) / 2.0;
      ty = (viewportSize.height * (1.0 - clampedScale)) / 2.0;
    }

    return Matrix4.identity()
      ..translateByDouble(tx, ty, 0.0, 1.0)
      ..scaleByDouble(clampedScale, clampedScale, 1.0, 1.0);
  }

  void _resetZoom({bool animate = true}) {
    if (!mounted) {
      return;
    }
    _animateToMatrix(Matrix4.identity(), animate: animate);
  }

  void _zoomByFactor(
    double factor, {
    Offset? focalPoint,
    bool animate = true,
  }) {
    if (!mounted || !factor.isFinite || factor <= 0) {
      return;
    }
    final size = _viewportSize();
    if (size == null) {
      return;
    }

    final currentScale = _currentScale;
    final targetScale =
        (currentScale * factor).clamp(widget.minScale, widget.maxScale);
    if ((targetScale - currentScale).abs() < 1e-4) {
      return;
    }

    final anchor = focalPoint ?? Offset(size.width / 2.0, size.height / 2.0);
    final scenePoint = _transformationController.toScene(anchor);
    final target = _buildClampedMatrix(
      targetScale: targetScale,
      rawTx: anchor.dx - scenePoint.dx * targetScale,
      rawTy: anchor.dy - scenePoint.dy * targetScale,
      viewportSize: size,
    );
    _animateToMatrix(target, animate: animate);
  }

  void _handleDoubleTapDown(TapDownDetails details) {
    _doubleTapLocalPosition = details.localPosition;
  }

  void _handleDoubleTap() {
    if (!mounted) {
      return;
    }
    if (_currentScale > _doubleTapResetThreshold) {
      _resetZoom(animate: true);
      return;
    }

    final size = _viewportSize();
    if (size == null) {
      return;
    }

    final tapPosition =
        _doubleTapLocalPosition ?? Offset(size.width / 2.0, size.height / 2.0);
    final targetScale =
        widget.doubleTapScale.clamp(widget.minScale, widget.maxScale);
    final scenePoint = _transformationController.toScene(tapPosition);
    final target = _buildClampedMatrix(
      targetScale: targetScale,
      rawTx: (size.width / 2.0) - scenePoint.dx * targetScale,
      rawTy: (size.height / 2.0) - scenePoint.dy * targetScale,
      viewportSize: size,
    );
    _animateToMatrix(target, animate: true);
  }

  void _handleTransformationChanged() {
    if (_suppressTransformationListener) {
      return;
    }
    final scale = _currentScale;
    final zoomed = scale > MangaZoomableViewportController._zoomedThreshold;
    widget.controller?._updateScale(scale);
    if (zoomed != _isZoomed) {
      _isZoomed = zoomed;
      widget.onZoomChanged?.call(zoomed);
      if (mounted) {
        setState(() {});
      }
    }
  }

  void _handleInteractionStart(ScaleStartDetails details) {
    if (_suppressTransformationListener) {
      return;
    }
    _stopAnimation();
  }

  void _handleInteractionEnd(ScaleEndDetails details) {
    if (_suppressTransformationListener) {
      return;
    }
    if (widget.minScale >= 1.0 && _currentScale <= _identitySnapThreshold) {
      final matrix = _transformationController.value;
      if (!matrix.isIdentity()) {
        _transformationController.value = Matrix4.identity();
      }
    }
  }

  bool _shouldInterceptScrollEvent(PointerScrollEvent event) {
    if (event.kind == PointerDeviceKind.mouse) {
      return true;
    }
    return widget.enableCtrlWheelZoom &&
        HardwareKeyboard.instance.isControlPressed;
  }

  void _handleInnerPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent && _shouldInterceptScrollEvent(event)) {
      _pendingScrollOrigin = event.original ?? event;
      _matrixBeforeScroll = _transformationController.value.clone();
      _suppressTransformationListener = true;
    }
  }

  void _handleOuterPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) {
      return;
    }

    final eventOrigin = event.original ?? event;
    if (identical(_pendingScrollOrigin, eventOrigin)) {
      final savedMatrix = _matrixBeforeScroll;
      _pendingScrollOrigin = null;
      _matrixBeforeScroll = null;
      if (savedMatrix != null) {
        _transformationController.value = savedMatrix;
      }
      _suppressTransformationListener = false;
    }

    if (!widget.enableCtrlWheelZoom ||
        !HardwareKeyboard.instance.isControlPressed ||
        event.scrollDelta.dy == 0.0) {
      return;
    }

    GestureBinding.instance.pointerSignalResolver.register(
      event,
      _resolveCtrlWheelZoom,
    );
  }

  void _resolveCtrlWheelZoom(PointerSignalEvent event) {
    if (!mounted || event is! PointerScrollEvent) {
      return;
    }
    final factor = math.exp(-event.scrollDelta.dy / 360.0).clamp(0.65, 1.5);
    _zoomByFactor(
      factor,
      focalPoint: event.localPosition,
      animate: false,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerSignal: _handleOuterPointerSignal,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: widget.onSingleTap,
        onDoubleTapDown: _handleDoubleTapDown,
        onDoubleTap: _handleDoubleTap,
        child: InteractiveViewer(
          transformationController: _transformationController,
          panEnabled: _isZoomed,
          scaleEnabled: true,
          minScale: widget.minScale,
          maxScale: widget.maxScale,
          onInteractionStart: _handleInteractionStart,
          onInteractionEnd: _handleInteractionEnd,
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerSignal: _handleInnerPointerSignal,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
