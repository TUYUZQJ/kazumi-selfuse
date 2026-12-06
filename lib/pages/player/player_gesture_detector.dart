import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:kazumi/pages/player/player_gesture_policy.dart';

/// 播放器主画面的单击、双击与长按手势层。
///
/// 由单一 [GestureDetector] 统一承接 `onDoubleTapDown` 落点记录与 `onDoubleTap` 策略分发，
/// 避免多层双击识别器在手势竞技场相互抢占，并在取消或锁定时清理临时状态。
class PlayerTapGestureLayer extends StatefulWidget {
  const PlayerTapGestureLayer({
    super.key,
    required this.isDesktop,
    required this.isPip,
    required this.isPanelLocked,
    required this.doubleTapSeekEnabled,
    required this.doubleTapSeekSeconds,
    this.sideZoneRatio = doubleTapSeekSideZoneRatio,
    required this.onTap,
    required this.onDoubleTapAction,
    this.onLongPressStart,
    this.onLongPressEnd,
    this.shouldSuppressGesture,
  });

  final bool isDesktop;
  final bool isPip;
  final bool isPanelLocked;
  final bool doubleTapSeekEnabled;
  final int doubleTapSeekSeconds;
  final double sideZoneRatio;
  final void Function(PointerDeviceKind? pointerKind) onTap;
  final void Function(DoubleTapAction action) onDoubleTapAction;
  final GestureLongPressStartCallback? onLongPressStart;
  final GestureLongPressEndCallback? onLongPressEnd;
  final bool Function()? shouldSuppressGesture;

  @override
  State<PlayerTapGestureLayer> createState() => _PlayerTapGestureLayerState();
}

class _PlayerTapGestureLayerState extends State<PlayerTapGestureLayer> {
  PointerDeviceKind? _lastTapPointerKind;
  PointerDeviceKind? _lastDoubleTapPointerKind;
  Offset? _lastDoubleTapLocalPosition;

  void _clearDoubleTapState() {
    _lastDoubleTapPointerKind = null;
    _lastDoubleTapLocalPosition = null;
    _lastTapPointerKind = null;
  }

  @override
  void didUpdateWidget(covariant PlayerTapGestureLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPanelLocked && !oldWidget.isPanelLocked) {
      _clearDoubleTapState();
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => GestureDetector(
        onTapDown: (details) {
          _lastTapPointerKind = details.kind;
        },
        onTap: () {
          if (widget.shouldSuppressGesture?.call() ?? false) {
            _lastTapPointerKind = null;
            return;
          }
          final pointerKind = _lastTapPointerKind;
          _lastTapPointerKind = null;
          widget.onTap(pointerKind);
        },
        onTapCancel: () {
          _lastTapPointerKind = null;
        },
        onDoubleTapDown: widget.isPanelLocked
            ? null
            : (details) {
                _lastDoubleTapPointerKind = details.kind;
                _lastDoubleTapLocalPosition = details.localPosition;
              },
        onDoubleTapCancel: widget.isPanelLocked ? null : _clearDoubleTapState,
        onDoubleTap: widget.isPanelLocked
            ? null
            : () {
                if (widget.shouldSuppressGesture?.call() ?? false) {
                  _clearDoubleTapState();
                  return;
                }
                final pointerKind =
                    _lastDoubleTapPointerKind ?? _lastTapPointerKind;
                final localPosition = _lastDoubleTapLocalPosition;
                _clearDoubleTapState();
                final action = resolveDoubleTapAction(
                  isDesktop: widget.isDesktop,
                  isPip: widget.isPip,
                  isPanelLocked: widget.isPanelLocked,
                  pointerKind: pointerKind,
                  doubleTapSeekEnabled: widget.doubleTapSeekEnabled,
                  doubleTapSeekSeconds: widget.doubleTapSeekSeconds,
                  localDx: localPosition?.dx ?? (constraints.maxWidth / 2),
                  viewportWidth: constraints.maxWidth,
                  sideZoneRatio: widget.sideZoneRatio,
                );
                if (action.kind != DoubleTapActionKind.none) {
                  widget.onDoubleTapAction(action);
                }
              },
        onLongPressStart: widget.onLongPressStart == null
            ? null
            : (details) {
                if (widget.isPanelLocked ||
                    (widget.shouldSuppressGesture?.call() ?? false)) {
                  return;
                }
                widget.onLongPressStart!(details);
              },
        onLongPressEnd: widget.onLongPressEnd == null
            ? null
            : (details) {
                if (widget.isPanelLocked) {
                  return;
                }
                widget.onLongPressEnd!(details);
              },
        child: const SizedBox.expand(
          child: ColoredBox(color: Color(0x00000000)),
        ),
      ),
    );
  }
}

class PlayerGestureDetector extends StatefulWidget {
  const PlayerGestureDetector({
    super.key,
    required this.onSeekStart,
    required this.onSeekUpdate,
    required this.onSeekEnd,
    this.onVerticalDragUpdate,
    this.onVerticalDragEnd,
    this.onVerticalDragCancel,
    this.twoFingerTapEnabled = false,
    this.onTwoFingerTap,
  });

  final VoidCallback onSeekStart;
  final void Function(double delta, bool cancelPending) onSeekUpdate;
  final void Function(bool cancelled) onSeekEnd;
  final GestureDragUpdateCallback? onVerticalDragUpdate;
  final GestureDragEndCallback? onVerticalDragEnd;
  final GestureDragCancelCallback? onVerticalDragCancel;
  final bool twoFingerTapEnabled;
  final VoidCallback? onTwoFingerTap;

  @override
  State<PlayerGestureDetector> createState() => _PlayerGestureDetectorState();
}

class _PlayerGestureDetectorState extends State<PlayerGestureDetector> {
  bool? _cancelPending;
  bool _verticalDragActive = false;
  bool _multiTouchBlocked = false;
  final Set<int> _activePointers = <int>{};
  final TwoFingerTapTracker _twoFingerTapTracker = TwoFingerTapTracker();

  void _endSeek({bool cancelled = false}) {
    final cancelPending = _cancelPending;
    if (cancelPending == null) return;
    _cancelPending = null;
    widget.onSeekEnd(cancelled || cancelPending);
  }

  void _cancelVerticalDrag() {
    if (!_verticalDragActive) return;
    _verticalDragActive = false;
    widget.onVerticalDragCancel?.call();
  }

  void _forwardTwoFingerEvent(PointerEvent event) {
    final onTwoFingerTap = widget.onTwoFingerTap;
    if (onTwoFingerTap == null) return;
    if (_twoFingerTapTracker.handlePointerEvent(
      event,
      enabled: widget.twoFingerTapEnabled,
    )) {
      onTwoFingerTap();
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        bool isAtEdge(Offset position) =>
            position.dx <= 0 ||
            position.dy <= 0 ||
            position.dx >= constraints.maxWidth ||
            position.dy >= constraints.maxHeight;

        final hasVerticalDrag = widget.onVerticalDragUpdate != null ||
            widget.onVerticalDragEnd != null ||
            widget.onVerticalDragCancel != null;

        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (event) {
            if (_activePointers.isEmpty) {
              _multiTouchBlocked = false;
            }
            _activePointers.add(event.pointer);
            if (_activePointers.length >= 2) {
              _multiTouchBlocked = true;
              _endSeek(cancelled: true);
              _cancelVerticalDrag();
            }
            _forwardTwoFingerEvent(event);
          },
          onPointerMove: _forwardTwoFingerEvent,
          onPointerUp: (event) {
            _activePointers.remove(event.pointer);
            _forwardTwoFingerEvent(event);
          },
          // Flutter reports pointer cancellation as onEnd for accepted drags.
          onPointerCancel: (event) {
            _activePointers.remove(event.pointer);
            _endSeek(cancelled: true);
            _cancelVerticalDrag();
            _forwardTwoFingerEvent(event);
          },
          child: GestureDetector(
            onHorizontalDragStart: (details) {
              if (_multiTouchBlocked || _activePointers.length >= 2) return;
              _cancelPending = isAtEdge(details.localPosition);
              widget.onSeekStart();
            },
            onHorizontalDragUpdate: (details) {
              if (_multiTouchBlocked || _activePointers.length >= 2) {
                _endSeek(cancelled: true);
                return;
              }
              final wasCancelPending = _cancelPending;
              if (wasCancelPending == null) return;
              final cancelPending = isAtEdge(details.localPosition);
              final delta =
                  cancelPending || wasCancelPending ? 0.0 : details.delta.dx;
              _cancelPending = cancelPending;
              widget.onSeekUpdate(delta, cancelPending);
            },
            onHorizontalDragEnd: (_) => _endSeek(),
            onVerticalDragUpdate: hasVerticalDrag
                ? (details) {
                    if (_multiTouchBlocked || _activePointers.length >= 2) {
                      _cancelVerticalDrag();
                      return;
                    }
                    _verticalDragActive = true;
                    widget.onVerticalDragUpdate?.call(details);
                  }
                : null,
            onVerticalDragEnd: hasVerticalDrag
                ? (details) {
                    if (!_verticalDragActive) return;
                    _verticalDragActive = false;
                    widget.onVerticalDragEnd?.call(details);
                  }
                : null,
            onVerticalDragCancel: hasVerticalDrag ? _cancelVerticalDrag : null,
          ),
        );
      },
    );
  }
}
