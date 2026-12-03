import 'package:flutter/widgets.dart';
import 'package:kazumi/pages/player/player_gesture_policy.dart';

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
