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
    required super.child,
  });

  final PageController controller;
  final int pageCount;

  static TabSwipeHost? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<TabSwipeHost>();
  }

  /// 外层是否还能继续向前一页滑动（未到达首 Tab 边界）。
  bool get canSwipePrevious =>
      controller.positions.length == 1 &&
      controller.position.pixels > controller.position.minScrollExtent + 0.5;

  /// 外层是否还能继续向后一页滑动（未到达末 Tab 边界）。
  bool get canSwipeNext =>
      controller.positions.length == 1 &&
      controller.position.pixels < controller.position.maxScrollExtent - 0.5;

  /// 将手势拖动交由外层 [PageView] 接管。
  Drag? startDrag(DragStartDetails details, VoidCallback onCancel) {
    if (controller.positions.length != 1) {
      return null;
    }
    return controller.position.drag(details, onCancel);
  }

  @override
  bool updateShouldNotify(TabSwipeHost oldWidget) {
    return controller != oldWidget.controller ||
        pageCount != oldWidget.pageCount;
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
  Drag? _outerDrag;
  VelocityTracker? _velocityTracker;
  bool _startedAtMin = false;
  bool _startedAtMax = false;
  late final ScrollPhysics _innerPhysics = _BoundaryLockClampingScrollPhysics(
    shouldLock: () => _outerDrag != null,
  );

  void _onOuterDragCanceled() {
    _outerDrag = null;
    _velocityTracker = null;
  }

  void _resetBoundaryFlags() {
    _startedAtMin = false;
    _startedAtMax = false;
  }

  @override
  void dispose() {
    final drag = _outerDrag;
    _outerDrag = null;
    _velocityTracker = null;
    drag?.cancel();
    super.dispose();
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
      } else {
        _resetBoundaryFlags();
      }
      return false;
    }

    if (notification is ScrollUpdateNotification) {
      // 一旦内层 TabBarView 实际产生了位移，清除起手边界标记，避免同一次拖动
      // 先向内层滑动再回拉时越界切到外层 Tab。
      if (_outerDrag == null && (notification.scrollDelta?.abs() ?? 0) > 0) {
        _resetBoundaryFlags();
      }
      return false;
    }

    if (notification is OverscrollNotification) {
      final dragDetails = notification.dragDetails;
      if (dragDetails == null || dragDetails.primaryDelta == null) {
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
        _outerDrag = host.startDrag(
          DragStartDetails(
            globalPosition: dragDetails.globalPosition,
            localPosition: dragDetails.localPosition,
            sourceTimeStamp: dragDetails.sourceTimeStamp,
          ),
          _onOuterDragCanceled,
        );
        if (_outerDrag != null) {
          _velocityTracker = VelocityTracker.withKind(PointerDeviceKind.touch);
        }
      }

      final activeDrag = _outerDrag;
      if (activeDrag != null) {
        if (dragDetails.sourceTimeStamp != null) {
          _velocityTracker?.addPosition(
            dragDetails.sourceTimeStamp!,
            dragDetails.globalPosition,
          );
        }
        activeDrag.update(dragDetails);
        return true;
      }
      return false;
    }

    if (notification is ScrollEndNotification) {
      final activeDrag = _outerDrag;
      final tracker = _velocityTracker;
      _outerDrag = null;
      _velocityTracker = null;
      _resetBoundaryFlags();
      if (activeDrag != null) {
        final endDetails = notification.dragDetails ??
            _fallbackEndDetails(tracker);
        activeDrag.end(endDetails);
      }
      return false;
    }

    return false;
  }

  DragEndDetails _fallbackEndDetails(VelocityTracker? tracker) {
    final velocity = tracker?.getVelocity() ?? Velocity.zero;
    return DragEndDetails(
      velocity: velocity,
      primaryVelocity: velocity.pixelsPerSecond.dx,
    );
  }

  @override
  Widget build(BuildContext context) {
    final host = TabSwipeHost.maybeOf(context);
    if (host == null) {
      return widget.builder(context, null);
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) =>
          _handleScrollNotification(notification, host),
      child: widget.builder(context, _innerPhysics),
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
