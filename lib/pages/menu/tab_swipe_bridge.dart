import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// 由 [ScaffoldMenu] 在启用「左右滑动切换导航」时向下提供的外层滑屏宿主。
///
/// 仅用于全屏内层分页容器（如时间表的 7 天 [TabBarView]、追番的分类 [TabBarView]）
/// 在首尾页边界处平滑把拖动手势交给外层底部导航 [PageView]。
/// 普通的横向列表（如发现页推荐横滑行、媒体库筛选芯片条）**不会**接入此宿主，
/// 从而严格保证内层横向滚动绝不误触外层 Tab 切换。
class TabSwipeHost extends InheritedWidget {
  const TabSwipeHost({
    super.key,
    required this.controller,
    required this.pageCount,
    this.enabled = true,
    required super.child,
  });

  final PageController controller;
  final int pageCount;
  final bool enabled;

  static TabSwipeHost? maybeOf(BuildContext context) {
    final host = context.dependOnInheritedWidgetOfExactType<TabSwipeHost>();
    if (host == null || !host.enabled) {
      return null;
    }
    return host;
  }

  bool get _hasValidPosition =>
      controller.positions.length == 1 &&
      controller.position.hasPixels &&
      controller.position.hasContentDimensions;

  /// 外层当前滚动像素偏移；尚未完成布局时返回 null。
  double? get currentPixels =>
      _hasValidPosition ? controller.position.pixels : null;

  /// 外层滚动轴方向（用于正确处理 LTR / RTL 坐标符号）。
  AxisDirection? get axisDirection =>
      _hasValidPosition ? controller.position.axisDirection : null;

  /// 外层是否还能继续向前一页滑动（未到达首 Tab 边界）。
  bool get canSwipePrevious =>
      _hasValidPosition &&
      controller.position.pixels > controller.position.minScrollExtent + 0.5;

  /// 外层是否还能继续向后一页滑动（未到达末 Tab 边界）。
  bool get canSwipeNext =>
      _hasValidPosition &&
      controller.position.pixels < controller.position.maxScrollExtent - 0.5;

  /// 将手势拖动交由外层 [PageView] 接管。
  Drag? startDrag(DragStartDetails details, VoidCallback onCancel) {
    if (!_hasValidPosition) {
      return null;
    }
    return controller.position.drag(details, onCancel);
  }

  @override
  bool updateShouldNotify(TabSwipeHost oldWidget) {
    return controller != oldWidget.controller ||
        pageCount != oldWidget.pageCount ||
        enabled != oldWidget.enabled;
  }
}

/// 为占满页面主体的内层水平 [TabBarView] 提供「内层优先、首尾边界平滑交接外层」能力。
///
/// 行为约定：
/// 1. 若外层未启用「左右滑动切换导航」（[TabSwipeHost.maybeOf] 为 null），
///    直接透传 `physics = null`，与原实现完全一致。
/// 2. 在内层中间页（或起手不在边界）拖动时，完全由内层 [TabBarView] 消费，
///    即使快速甩动撞到边界也不会越界切到外层 Tab。
/// 3. 当且仅当起手时内层已处于首页且继续向「上一页」拖动、或已处于末页且继续向
///    「下一页」拖动，且外层在该方向存在相邻 Tab 时，才会把本次拖动平滑转交给外层
///    [PageView] 跟手滑动。
class TabSwipeBoundaryBridge extends StatefulWidget {
  const TabSwipeBoundaryBridge({
    super.key,
    required this.builder,
  });

  final Widget Function(BuildContext context, ScrollPhysics? physics) builder;

  @override
  State<TabSwipeBoundaryBridge> createState() => _TabSwipeBoundaryBridgeState();
}

class _TabSwipeBoundaryBridgeState extends State<TabSwipeBoundaryBridge> {
  static const double _microJitterTolerance = 6.0;
  static const Duration _staleVelocityThreshold = Duration(milliseconds: 120);

  Drag? _outerDrag;
  VelocityTracker? _velocityTracker;
  bool _startedAtMin = false;
  bool _startedAtMax = false;
  int _handoffDirection = 0; // -1: previous, +1: next
  double? _outerStartPixels;
  bool _sawBallisticAfterHandoff = false;
  Duration? _lastDragTimeStamp;
  late final ScrollPhysics _innerPhysics = _BoundaryLockClampingScrollPhysics(
    shouldLock: () => _outerDrag != null,
  );

  void _clearHandoffState() {
    _outerDrag = null;
    _velocityTracker = null;
    _handoffDirection = 0;
    _outerStartPixels = null;
    _sawBallisticAfterHandoff = false;
    _lastDragTimeStamp = null;
  }

  void _onOuterDragCanceled() {
    _clearHandoffState();
    _resetBoundaryFlags();
  }

  void _cancelActiveOuterDrag() {
    final drag = _outerDrag;
    _clearHandoffState();
    _resetBoundaryFlags();
    drag?.cancel();
  }

  void _resetBoundaryFlags() {
    _startedAtMin = false;
    _startedAtMax = false;
  }

  @override
  void dispose() {
    _cancelActiveOuterDrag();
    super.dispose();
  }

  DragUpdateDetails _clampDragUpdateToStartBoundary(
    DragUpdateDetails details,
    TabSwipeHost host,
  ) {
    final startPixels = _outerStartPixels;
    final currentPixels = host.currentPixels;
    final primaryDelta = details.primaryDelta;
    if (startPixels == null ||
        currentPixels == null ||
        primaryDelta == null ||
        _handoffDirection == 0) {
      return details;
    }
    final isReversed = host.axisDirection == AxisDirection.left;
    // ScrollPositionWithSingleContext.applyUserOffset:
    // AxisDirection.right -> pixels -= primaryDelta; AxisDirection.left -> pixels += primaryDelta
    final pixelDelta = isReversed ? primaryDelta : -primaryDelta;
    final projectedPixels = currentPixels + pixelDelta;

    double? clampedTargetPixels;
    if (_handoffDirection < 0 && projectedPixels > startPixels) {
      clampedTargetPixels = startPixels;
    } else if (_handoffDirection > 0 && projectedPixels < startPixels) {
      clampedTargetPixels = startPixels;
    }
    if (clampedTargetPixels == null) {
      return details;
    }
    final allowedPixelDelta = clampedTargetPixels - currentPixels;
    final clampedPrimaryDelta =
        isReversed ? allowedPixelDelta : -allowedPixelDelta;
    return DragUpdateDetails(
      sourceTimeStamp: details.sourceTimeStamp,
      delta: Offset(clampedPrimaryDelta, 0),
      primaryDelta: clampedPrimaryDelta,
      globalPosition: details.globalPosition,
      localPosition: details.localPosition,
    );
  }

  DragEndDetails _clampEndVelocityToStartBoundary(
    DragEndDetails details,
    TabSwipeHost host,
  ) {
    final startPixels = _outerStartPixels;
    final currentPixels = host.currentPixels;
    if (startPixels == null ||
        currentPixels == null ||
        _handoffDirection == 0) {
      return details;
    }
    final primaryVelocity =
        details.primaryVelocity ?? details.velocity.pixelsPerSecond.dx;
    final isReversed = host.axisDirection == AxisDirection.left;
    final pixelVelocity = isReversed ? primaryVelocity : -primaryVelocity;
    // 回拉到起手边界后朝反方向甩动时清零速度，防止越界切到反方向的外层 Tab。
    final pushesPastOppositeBoundary =
        (_handoffDirection < 0 &&
            currentPixels >= startPixels - 0.5 &&
            pixelVelocity > 0) ||
        (_handoffDirection > 0 &&
            currentPixels <= startPixels + 0.5 &&
            pixelVelocity < 0);
    if (!pushesPastOppositeBoundary) {
      return details;
    }
    return DragEndDetails(
      velocity: Velocity.zero,
      primaryVelocity: 0.0,
      globalPosition: details.globalPosition,
      localPosition: details.localPosition,
    );
  }

  bool _handleScrollNotification(
    ScrollNotification notification,
    TabSwipeHost host,
  ) {
    // 只观察直接子级水平 TabBarView，不响应更深层的垂直/横向列表通知。
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.horizontal) {
      return false;
    }

    if (notification is ScrollStartNotification) {
      if (notification.dragDetails != null) {
        final metrics = notification.metrics;
        _startedAtMin = metrics.pixels <= metrics.minScrollExtent + 0.5;
        _startedAtMax = metrics.pixels >= metrics.maxScrollExtent - 0.5;
        _sawBallisticAfterHandoff = false;
      } else {
        _resetBoundaryFlags();
      }
      return false;
    }

    if (notification is ScrollUpdateNotification) {
      if (_outerDrag != null && notification.dragDetails == null) {
        _sawBallisticAfterHandoff = true;
        return false;
      }
      // 一旦内层 TabBarView 产生超过微抖动容差的有效位移，清除对应边界标记，
      // 避免同一次拖动先向内层滑动再回拉时越界切到外层 Tab。
      if (_outerDrag == null && (notification.scrollDelta?.abs() ?? 0) > 0) {
        final metrics = notification.metrics;
        if (_startedAtMin &&
            metrics.pixels > metrics.minScrollExtent + _microJitterTolerance) {
          _startedAtMin = false;
        }
        if (_startedAtMax &&
            metrics.pixels < metrics.maxScrollExtent - _microJitterTolerance) {
          _startedAtMax = false;
        }
      }
      return false;
    }

    if (notification is OverscrollNotification) {
      final dragDetails = notification.dragDetails;
      if (dragDetails == null || dragDetails.primaryDelta == null) {
        if (_outerDrag != null) {
          _sawBallisticAfterHandoff = true;
        }
        return false;
      }

      if (_outerDrag == null) {
        final goingPrevious = notification.overscroll < 0;
        final goingNext = notification.overscroll > 0;
        final allowHandoff =
            (goingPrevious && _startedAtMin && host.canSwipePrevious) ||
            (goingNext && _startedAtMax && host.canSwipeNext);
        if (!allowHandoff) {
          return false;
        }
        final startPixels = host.currentPixels;
        _outerDrag = host.startDrag(
          DragStartDetails(
            globalPosition: dragDetails.globalPosition,
            localPosition: dragDetails.localPosition,
            sourceTimeStamp: dragDetails.sourceTimeStamp,
          ),
          _onOuterDragCanceled,
        );
        if (_outerDrag != null) {
          _handoffDirection = goingPrevious ? -1 : 1;
          _outerStartPixels = startPixels;
          _sawBallisticAfterHandoff = false;
          _velocityTracker = VelocityTracker.withKind(PointerDeviceKind.touch);
        }
      }

      final activeDrag = _outerDrag;
      if (activeDrag != null) {
        final effectiveDetails =
            _clampDragUpdateToStartBoundary(dragDetails, host);
        if (effectiveDetails.sourceTimeStamp != null) {
          _lastDragTimeStamp = effectiveDetails.sourceTimeStamp;
          _velocityTracker?.addPosition(
            effectiveDetails.sourceTimeStamp!,
            effectiveDetails.globalPosition,
          );
        }
        activeDrag.update(effectiveDetails);
        return true;
      }
      return false;
    }

    if (notification is ScrollEndNotification) {
      final activeDrag = _outerDrag;
      final tracker = _velocityTracker;
      final sawBallistic = _sawBallisticAfterHandoff;
      final lastTs = _lastDragTimeStamp;
      final endDragDetails = notification.dragDetails;
      if (activeDrag != null) {
        if (endDragDetails != null) {
          final clampedEnd = _clampEndVelocityToStartBoundary(
            endDragDetails,
            host,
          );
          _clearHandoffState();
          _resetBoundaryFlags();
          activeDrag.end(clampedEnd);
        } else if (sawBallistic) {
          final fallbackEnd = _clampEndVelocityToStartBoundary(
            _fallbackEndDetails(tracker, lastTs),
            host,
          );
          _clearHandoffState();
          _resetBoundaryFlags();
          activeDrag.end(fallbackEnd);
        } else {
          // dragDetails == null 且未进入 ballistic 说明系统/多指取消了拖动，
          // 必须 cancel 而非把历史速度当成甩动切页。
          _clearHandoffState();
          _resetBoundaryFlags();
          activeDrag.cancel();
        }
      } else {
        _clearHandoffState();
        _resetBoundaryFlags();
      }
      return false;
    }

    return false;
  }

  DragEndDetails _fallbackEndDetails(
    VelocityTracker? tracker,
    Duration? lastTimeStamp,
  ) {
    if (tracker == null || lastTimeStamp == null) {
      return DragEndDetails(velocity: Velocity.zero, primaryVelocity: 0.0);
    }
    final estimate = tracker.getVelocityEstimate();
    if (estimate == null ||
        estimate.duration > _staleVelocityThreshold * 4 ||
        estimate.confidence < 0.5) {
      return DragEndDetails(velocity: Velocity.zero, primaryVelocity: 0.0);
    }
    final velocity = tracker.getVelocity();
    return DragEndDetails(
      velocity: velocity,
      primaryVelocity: velocity.pixelsPerSecond.dx,
    );
  }

  @override
  Widget build(BuildContext context) {
    final host = TabSwipeHost.maybeOf(context);
    if (host == null) {
      if (_outerDrag != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _cancelActiveOuterDrag();
          }
        });
      }
      return widget.builder(context, null);
    }
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerCancel: (_) {
        if (_outerDrag != null) {
          _cancelActiveOuterDrag();
        }
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) =>
            _handleScrollNotification(notification, host),
        child: widget.builder(context, _innerPhysics),
      ),
    );
  }
}

/// 当本次拖动已交接给外层 [PageView] 时，锁定内层位置并将后续偏移（含中途回拉）
/// 统一作为 overscroll 转发给外层，直至松手结束。
class _BoundaryLockClampingScrollPhysics extends ClampingScrollPhysics {
  const _BoundaryLockClampingScrollPhysics({
    required this.shouldLock,
    super.parent,
  });

  final bool Function() shouldLock;

  @override
  _BoundaryLockClampingScrollPhysics applyTo(ScrollPhysics? ancestor) {
    return _BoundaryLockClampingScrollPhysics(
      shouldLock: shouldLock,
      parent: buildParent(ancestor),
    );
  }

  @override
  double applyBoundaryConditions(ScrollMetrics position, double value) {
    if (shouldLock()) {
      return value - position.pixels;
    }
    return super.applyBoundaryConditions(position, value);
  }
}
