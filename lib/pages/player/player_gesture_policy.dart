import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:kazumi/pages/player/player_pointer_interaction.dart';

/// 双击快进/快退快捷步长预设（秒）。
const List<int> doubleTapSeekStepOptions = <int>[5, 10, 15, 30];

/// 双击快进/快退允许的最小步长（秒）。
const int kMinDoubleTapSeekSeconds = 2;

/// 双击快进/快退允许的最大步长（秒）。
const int kMaxDoubleTapSeekSeconds = 60;

/// Default double-tap seek step in seconds.
const int defaultDoubleTapSeekSeconds = 10;

/// 触屏双击快进/快退时左右侧区各占视口宽度的默认比例（左侧 40% 快退，中间 20% 播放/暂停，右侧 40% 快进）。
const double doubleTapSeekSideZoneRatio = 0.4;

/// 默认双击侧区占比别名，避免与 State 成员字段同名遮蔽。
const double defaultDoubleTapSeekSideZoneRatio = doubleTapSeekSideZoneRatio;

/// 左右侧区触发范围允许的最小占比（30%，中间区 40%）。
const double kMinDoubleTapSeekSideZoneRatio = 0.30;

/// 左右侧区触发范围允许的最大占比（45%，中间区 10%）。
const double kMaxDoubleTapSeekSideZoneRatio = 0.45;

/// 规范化双击快进步长：有效范围为 [kMinDoubleTapSeekSeconds, kMaxDoubleTapSeekSeconds]（2~60 秒），
/// 非法值（0、负数、超出范围等）一律回退到默认 [defaultDoubleTapSeekSeconds]（10 秒）。
int normalizeDoubleTapSeekSeconds(int seconds) {
  if (seconds >= kMinDoubleTapSeekSeconds &&
      seconds <= kMaxDoubleTapSeekSeconds) {
    return seconds;
  }
  return defaultDoubleTapSeekSeconds;
}

/// 解析用户输入的双击快进步长文本；空串、非数字或超出 2~60 秒范围均回退到默认 10 秒。
int parseDoubleTapSeekSeconds(String? raw) {
  final trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty) {
    return defaultDoubleTapSeekSeconds;
  }
  final parsed = int.tryParse(trimmed);
  if (parsed == null) {
    return defaultDoubleTapSeekSeconds;
  }
  return normalizeDoubleTapSeekSeconds(parsed);
}

/// 规范化双击侧区占比：有效范围为 [0.30, 0.45]（步进 1%），非法或越界值回退到默认 0.40。
double normalizeDoubleTapSeekSideZoneRatio(double ratio) {
  if (!ratio.isFinite) {
    return doubleTapSeekSideZoneRatio;
  }
  final percent = (ratio * 100).round();
  final minPercent = (kMinDoubleTapSeekSideZoneRatio * 100).round();
  final maxPercent = (kMaxDoubleTapSeekSideZoneRatio * 100).round();
  if (percent < minPercent || percent > maxPercent) {
    return doubleTapSeekSideZoneRatio;
  }
  return percent / 100.0;
}

/// 生成双击快进设置的即时预览文案，例如「双击左侧 ← 10s / 双击右侧 → 10s」。
String formatDoubleTapSeekPreview(int stepSeconds) {
  final step = normalizeDoubleTapSeekSeconds(stepSeconds);
  return '双击左侧 ← ${step}s / 双击右侧 → ${step}s';
}

/// 生成三区占比摘要文案，例如「左 40% · 中 20% · 右 40%」。
String formatDoubleTapZoneSummary(double sideZoneRatio) {
  final ratio = normalizeDoubleTapSeekSideZoneRatio(sideZoneRatio);
  final sidePercent = (ratio * 100).round();
  final centerPercent = 100 - sidePercent * 2;
  return '左 $sidePercent% · 中 $centerPercent% · 右 $sidePercent%';
}

/// Horizontal zones for touch double-tap seek.
enum DoubleTapSeekZone {
  left,
  center,
  right,
}

/// Resolves which horizontal zone a double-tap fell into.
///
/// With the default [sideZoneRatio] of `0.4`, `[0, 0.4)` maps to
/// [DoubleTapSeekZone.left], `[0.4, 0.6]` maps to [DoubleTapSeekZone.center],
/// and `(0.6, 1.0]` maps to [DoubleTapSeekZone.right].
DoubleTapSeekZone resolveDoubleTapSeekZone({
  required double localDx,
  required double viewportWidth,
  double sideZoneRatio = doubleTapSeekSideZoneRatio,
}) {
  if (!viewportWidth.isFinite || viewportWidth <= 0 || !localDx.isFinite) {
    return DoubleTapSeekZone.center;
  }
  final effectiveRatio =
      sideZoneRatio.isFinite ? sideZoneRatio : doubleTapSeekSideZoneRatio;
  final clampedRatio = effectiveRatio.clamp(0.0, 0.5).toDouble();
  final rightBoundary = (10000 - (clampedRatio * 10000).round()) / 10000.0;
  final normalizedX = localDx / viewportWidth;
  if (normalizedX < clampedRatio) {
    return DoubleTapSeekZone.left;
  }
  if (normalizedX > rightBoundary) {
    return DoubleTapSeekZone.right;
  }
  return DoubleTapSeekZone.center;
}

enum DoubleTapActionKind {
  none,
  toggleFullscreen,
  playOrPause,
  seekBackward,
  seekForward,
}

class DoubleTapAction {
  const DoubleTapAction._(this.kind, {this.seekSeconds = 0});

  static const DoubleTapAction none =
      DoubleTapAction._(DoubleTapActionKind.none);
  static const DoubleTapAction toggleFullscreen =
      DoubleTapAction._(DoubleTapActionKind.toggleFullscreen);
  static const DoubleTapAction playOrPause =
      DoubleTapAction._(DoubleTapActionKind.playOrPause);

  factory DoubleTapAction.seekBackward(int seconds) =>
      DoubleTapAction._(DoubleTapActionKind.seekBackward,
          seekSeconds: -seconds.abs());

  factory DoubleTapAction.seekForward(int seconds) =>
      DoubleTapAction._(DoubleTapActionKind.seekForward,
          seekSeconds: seconds.abs());

  final DoubleTapActionKind kind;
  final int seekSeconds;

  bool get isSeek =>
      kind == DoubleTapActionKind.seekBackward ||
      kind == DoubleTapActionKind.seekForward;

  @override
  bool operator ==(Object other) {
    return other is DoubleTapAction &&
        other.kind == kind &&
        other.seekSeconds == seekSeconds;
  }

  @override
  int get hashCode => Object.hash(kind, seekSeconds);

  @override
  String toString() =>
      'DoubleTapAction(kind: $kind, seekSeconds: $seekSeconds)';
}

/// 解析播放器双击动作，同时保持面板锁定、画中画及桌面鼠标全屏语义。
///
/// - 面板锁定时不响应任何双击动作。
/// - 桌面非画中画且为鼠标等非触控指针时，保持双击切换全屏。
/// - 开启 `doubleTapSeekEnabled` 且非画中画的触屏双击：左侧快退、右侧快进、中间播放/暂停。
/// - 关闭 `doubleTapSeekEnabled` 或处于画中画时：双击任意区域回到上游默认的播放/暂停。
DoubleTapAction resolveDoubleTapAction({
  required bool isDesktop,
  required bool isPip,
  required bool isPanelLocked,
  required PointerDeviceKind? pointerKind,
  required bool doubleTapSeekEnabled,
  required int doubleTapSeekSeconds,
  required double localDx,
  required double viewportWidth,
  double sideZoneRatio = doubleTapSeekSideZoneRatio,
}) {
  if (isPanelLocked) {
    return DoubleTapAction.none;
  }
  if (shouldToggleFullscreenOnDoubleTap(
    isDesktop: isDesktop,
    isPip: isPip,
    pointerKind: pointerKind,
  )) {
    return DoubleTapAction.toggleFullscreen;
  }
  if (doubleTapSeekEnabled && !isPip && isTouchLikePointer(pointerKind)) {
    final step = normalizeDoubleTapSeekSeconds(doubleTapSeekSeconds);
    final normalizedSideRatio =
        normalizeDoubleTapSeekSideZoneRatio(sideZoneRatio);
    final zone = resolveDoubleTapSeekZone(
      localDx: localDx,
      viewportWidth: viewportWidth,
      sideZoneRatio: normalizedSideRatio,
    );
    return switch (zone) {
      DoubleTapSeekZone.left => DoubleTapAction.seekBackward(step),
      DoubleTapSeekZone.right => DoubleTapAction.seekForward(step),
      DoubleTapSeekZone.center => DoubleTapAction.playOrPause,
    };
  }
  return DoubleTapAction.playOrPause;
}

/// Transient feedback state rendered via `PlayerSeekHud` on double-tap seek.
class DoubleTapSeekFeedback {
  const DoubleTapSeekFeedback({
    required this.accumulatedSeconds,
    required this.targetPosition,
    required this.duration,
  });

  final int accumulatedSeconds;
  final Duration targetPosition;
  final Duration duration;

  int get direction => accumulatedSeconds >= 0 ? 1 : -1;

  String get offsetLabel =>
      accumulatedSeconds >= 0 ? '+${accumulatedSeconds}s' : '${accumulatedSeconds}s';

  static DoubleTapSeekFeedback next({
    DoubleTapSeekFeedback? previous,
    required int deltaSeconds,
    required Duration currentPosition,
    required Duration duration,
  }) {
    final sameDirection = previous != null &&
        previous.accumulatedSeconds != 0 &&
        (previous.accumulatedSeconds > 0) == (deltaSeconds > 0);
    final accumulated =
        sameDirection ? previous.accumulatedSeconds + deltaSeconds : deltaSeconds;
    final rawTarget = currentPosition + Duration(seconds: deltaSeconds);
    Duration clampedTarget;
    if (rawTarget < Duration.zero) {
      clampedTarget = Duration.zero;
    } else if (duration > Duration.zero && rawTarget > duration) {
      clampedTarget = duration;
    } else {
      clampedTarget = rawTarget;
    }
    return DoubleTapSeekFeedback(
      accumulatedSeconds: accumulated,
      targetPosition: clampedTarget,
      duration: duration,
    );
  }
}

/// Stateful recognizer for a simultaneous two-finger touch tap.
///
/// A gesture triggers only when:
/// - [enabled] is `true`
/// - Exactly two touch-like pointers are pressed simultaneously (`maxSimultaneous == 2`)
/// - No 3rd pointer touches down in the same touch sequence (reserved for system gestures)
/// - Every pointer stays within [maxMoveDistance] (strictly `< 20dp`) of its down position
/// - All pointers lift before [maxDuration] (strictly `< 300ms`) from the first down event
/// - No pointer is cancelled
class TwoFingerTapTracker {
  TwoFingerTapTracker({
    this.maxDuration = defaultMaxDuration,
    this.maxMoveDistance = defaultMaxMoveDistance,
  });

  static const Duration defaultMaxDuration = Duration(milliseconds: 300);
  static const double defaultMaxMoveDistance = 20.0;

  final Duration maxDuration;
  final double maxMoveDistance;

  final Set<int> _activePointers = <int>{};
  final Map<int, Offset> _downPositions = <int, Offset>{};
  Duration? _firstDownTimeStamp;
  int _maxSimultaneousPointers = 0;
  bool _invalidated = false;
  bool _hadMultiTouchInSession = false;

  /// Number of currently pressed touch-like pointers.
  int get activePointerCount => _activePointers.length;

  /// Whether the most recent (or active) touch sequence involved 2+ pointers.
  ///
  /// Persists after all pointers lift until a new single-finger session starts,
  /// allowing single-tap/double-tap/long-press handlers to ignore delayed
  /// recognizers spawned by the first finger of a multi-touch gesture.
  bool get hadMultiTouchInSession => _hadMultiTouchInSession;

  void reset() {
    _activePointers.clear();
    _downPositions.clear();
    _firstDownTimeStamp = null;
    _maxSimultaneousPointers = 0;
    _invalidated = false;
    _hadMultiTouchInSession = false;
  }

  /// Processes a raw [PointerEvent] and returns `true` on the final
  /// [PointerUpEvent] if a valid two-finger tap was completed while [enabled].
  bool handlePointerEvent(PointerEvent event, {required bool enabled}) {
    if (!isTouchLikePointer(event.kind)) {
      if (event is PointerDownEvent && _activePointers.isEmpty) {
        _hadMultiTouchInSession = false;
      }
      return false;
    }

    if (event is PointerDownEvent) {
      if (_activePointers.isEmpty) {
        _downPositions.clear();
        _firstDownTimeStamp = event.timeStamp;
        _maxSimultaneousPointers = 0;
        _invalidated = false;
        _hadMultiTouchInSession = false;
      }
      _activePointers.add(event.pointer);
      _downPositions.putIfAbsent(event.pointer, () => event.position);
      _maxSimultaneousPointers =
          math.max(_maxSimultaneousPointers, _activePointers.length);
      if (_activePointers.length >= 2) {
        _hadMultiTouchInSession = true;
      }
      if (_activePointers.length > 2 || _downPositions.length > 2) {
        _invalidated = true;
      }
      return false;
    }

    if (event is PointerMoveEvent) {
      final downPos = _downPositions[event.pointer];
      if (downPos != null) {
        if ((event.position - downPos).distance >= maxMoveDistance) {
          _invalidated = true;
        }
        final firstDown = _firstDownTimeStamp;
        if (firstDown != null && (event.timeStamp - firstDown) >= maxDuration) {
          _invalidated = true;
        }
      }
      return false;
    }

    if (event is PointerCancelEvent) {
      _invalidated = true;
      _activePointers.remove(event.pointer);
      if (_activePointers.isEmpty) {
        _clearActiveSessionPreservingMultiTouchFlag();
      }
      return false;
    }

    if (event is PointerUpEvent) {
      final downPos = _downPositions[event.pointer];
      if (downPos != null &&
          (event.position - downPos).distance >= maxMoveDistance) {
        _invalidated = true;
      }
      _activePointers.remove(event.pointer);
      if (_activePointers.isEmpty) {
        final firstDown = _firstDownTimeStamp;
        final elapsed = firstDown == null
            ? maxDuration
            : event.timeStamp - firstDown;
        final triggered = enabled &&
            !_invalidated &&
            _maxSimultaneousPointers == 2 &&
            _downPositions.length == 2 &&
            elapsed >= Duration.zero &&
            elapsed < maxDuration;
        _clearActiveSessionPreservingMultiTouchFlag();
        return triggered;
      }
      return false;
    }

    return false;
  }

  void _clearActiveSessionPreservingMultiTouchFlag() {
    _downPositions.clear();
    _firstDownTimeStamp = null;
    _maxSimultaneousPointers = 0;
    _invalidated = false;
  }
}
