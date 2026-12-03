import 'dart:async';

import 'package:media_kit/media_kit.dart';
import 'package:mobx/mobx.dart';

/// Reason why [PrebufferGate] exited the prebuffering state.
enum PrebufferReleaseReason {
  targetReached,
  reachedEnd,
  stalledWithBuffer,
  hardTimeout,
  skipped,
  externalPlay,
  cancelled,
}

/// Point-in-time media buffer and playback state read by [PrebufferGate].
class PrebufferSnapshot {
  const PrebufferSnapshot({
    required this.buffer,
    required this.position,
    required this.duration,
    required this.playing,
    required this.completed,
    this.bytesPerSecond,
  });

  final Duration buffer;
  final Duration position;
  final Duration duration;
  final bool playing;
  final bool completed;
  final double? bytesPerSecond;
}

/// Abstraction over the underlying media player so [PrebufferGate] can be
/// tested deterministically without native libmpv dependencies.
abstract interface class PrebufferMediaAdapter {
  Stream<bool> get playingStream;
  Stream<Duration> get bufferStream;
  Future<PrebufferSnapshot?> readSnapshot();
  Future<void> play();
}

/// [PrebufferMediaAdapter] backed by a `media_kit` [Player].
class MediaKitPrebufferAdapter implements PrebufferMediaAdapter {
  MediaKitPrebufferAdapter(this._player);

  final Player _player;

  @override
  Stream<bool> get playingStream => _player.stream.playing;

  @override
  Stream<Duration> get bufferStream => _player.stream.buffer;

  @override
  Future<PrebufferSnapshot?> readSnapshot() async {
    double? bytesPerSecond;
    try {
      final platform = _player.platform;
      if (platform is NativePlayer) {
        final raw = await platform.getProperty('cache-speed');
        final parsed = double.tryParse(raw.trim());
        if (parsed != null && parsed.isFinite && parsed >= 0) {
          bytesPerSecond = parsed;
        }
      }
    } catch (_) {}

    try {
      final state = _player.state;
      return PrebufferSnapshot(
        buffer: state.buffer,
        position: state.position,
        duration: state.duration,
        playing: state.playing,
        completed: state.completed,
        bytesPerSecond: bytesPerSecond,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> play() => _player.play();
}

/// Formats a prebuffer duration preset in seconds for settings display.
String formatPrebufferSeconds(int seconds) => '$seconds 秒';

/// Coordinates startup prebuffering before automatically starting playback.
///
/// Uses manual MobX [Observable] atoms (no codegen needed) so widgets such as
/// `PrebufferOverlay` can react directly inside an `Observer`.
class PrebufferGate {
  PrebufferGate({
    DateTime Function()? now,
    Duration tickInterval = const Duration(milliseconds: 250),
  })  : _now = now ?? DateTime.now,
        _tickInterval = tickInterval;

  static const int defaultSeconds = 5;
  static const List<int> presets = [3, 5, 8, 15, 30];

  /// 16 MiB — skip startup prebuffering in 2 MiB low memory mode so cellular
  /// playback neither stalls nor wastes data.
  static const int minCacheBytes = 16 * 1024 * 1024;

  static const Duration stallTimeout = Duration(seconds: 4);
  static const Duration minStallAhead = Duration(milliseconds: 1500);

  static Duration computeHardTimeout(Duration target) {
    if (target <= const Duration(seconds: 5)) {
      return const Duration(seconds: 8);
    }
    if (target <= const Duration(seconds: 15)) {
      return target + const Duration(seconds: 5);
    }
    const maxTimeout = Duration(seconds: 45);
    final computed = target + const Duration(seconds: 10);
    return computed > maxTimeout ? maxTimeout : computed;
  }

  static bool shouldGate({
    required bool enabled,
    required int targetSeconds,
    required bool isLocalPlayback,
    required bool autoPlay,
    required int cacheBufferSizeBytes,
    required bool syncPlayActive,
  }) {
    return enabled &&
        targetSeconds > 0 &&
        !isLocalPlayback &&
        autoPlay &&
        cacheBufferSizeBytes >= minCacheBytes &&
        !syncPlayActive;
  }

  final DateTime Function() _now;
  final Duration _tickInterval;

  final Observable<bool> _active = Observable<bool>(false);
  final Observable<Duration> _target = Observable<Duration>(Duration.zero);
  final Observable<Duration> _ahead = Observable<Duration>(Duration.zero);
  final Observable<double?> _bytesPerSecond = Observable<double?>(null);
  final Observable<PrebufferReleaseReason?> _lastReleaseReason =
      Observable<PrebufferReleaseReason?>(null);

  bool get active => _active.value;
  Duration get target => _target.value;
  Duration get ahead => _ahead.value;
  double? get bytesPerSecond => _bytesPerSecond.value;
  PrebufferReleaseReason? get lastReleaseReason => _lastReleaseReason.value;

  double get progress {
    final currentTarget = target;
    if (currentTarget <= Duration.zero) {
      return 1.0;
    }
    return (ahead.inMilliseconds / currentTarget.inMilliseconds)
        .clamp(0.0, 1.0);
  }

  PrebufferMediaAdapter? _adapter;
  void Function(PrebufferReleaseReason reason)? _onReleased;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<Duration>? _bufferSub;
  Timer? _timer;

  int _sessionId = 0;
  bool _evaluating = false;
  bool _pendingEvaluation = false;
  bool _releasing = false;

  DateTime _startedAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastGrowth = DateTime.fromMillisecondsSinceEpoch(0);
  Duration _lastBuffer = Duration.zero;
  Duration _startAnchor = Duration.zero;
  Duration _effectiveMaxWait = Duration.zero;
  Duration _effectiveStallTimeout = stallTimeout;

  void start(
    PrebufferMediaAdapter adapter, {
    required Duration target,
    required Duration start,
    Duration? maxWait,
    Duration? stallTimeoutOverride,
    void Function(PrebufferReleaseReason reason)? onReleased,
  }) {
    cancel();

    final gen = ++_sessionId;
    final now = _now();

    _adapter = adapter;
    _onReleased = onReleased;
    _startedAt = now;
    _lastGrowth = now;
    _lastBuffer = Duration.zero;
    _startAnchor = start < Duration.zero ? Duration.zero : start;
    _effectiveMaxWait = maxWait ?? computeHardTimeout(target);
    _effectiveStallTimeout = stallTimeoutOverride ?? stallTimeout;
    _evaluating = false;
    _pendingEvaluation = false;
    _releasing = false;

    runInAction(() {
      _active.value = true;
      _target.value = target;
      _ahead.value = Duration.zero;
      _bytesPerSecond.value = null;
      _lastReleaseReason.value = null;
    });

    _playingSub = adapter.playingStream.listen(
      (isPlaying) {
        if (_sessionId == gen && isPlaying && active && !_releasing) {
          _release(PrebufferReleaseReason.externalPlay, shouldPlay: false);
        }
      },
      onError: (_) {},
    );

    _bufferSub = adapter.bufferStream.listen(
      (_) {
        if (_sessionId == gen && active && !_releasing) {
          unawaited(_evaluate(gen));
        }
      },
      onError: (_) {},
    );

    _timer = Timer.periodic(_tickInterval, (_) {
      if (_sessionId == gen && active && !_releasing) {
        unawaited(_evaluate(gen));
      }
    });

    unawaited(_evaluate(gen));
  }

  /// Releases the gate immediately and starts playback.
  void skip() {
    if (!active || _releasing) {
      return;
    }
    _release(PrebufferReleaseReason.skipped, shouldPlay: true);
  }

  /// Stops the active prebuffer session without starting playback.
  void cancel() {
    final wasActive = active;
    final onReleased = _onReleased;
    _teardown();
    if (wasActive) {
      runInAction(() {
        _active.value = false;
        _ahead.value = Duration.zero;
        _bytesPerSecond.value = null;
        _lastReleaseReason.value = PrebufferReleaseReason.cancelled;
      });
      onReleased?.call(PrebufferReleaseReason.cancelled);
    }
  }

  void dispose() => cancel();

  Future<void> _evaluate(int gen) async {
    if (_sessionId != gen || !active || _releasing) {
      return;
    }
    if (_evaluating) {
      _pendingEvaluation = true;
      return;
    }
    final adapter = _adapter;
    if (adapter == null) {
      return;
    }

    _evaluating = true;
    try {
      final snapshot = await adapter.readSnapshot();
      if (_sessionId != gen || !active || _releasing) {
        return;
      }

      final now = _now();
      if (snapshot == null) {
        if (now.difference(_startedAt) >= _effectiveMaxWait) {
          _release(PrebufferReleaseReason.hardTimeout, shouldPlay: true);
        }
        return;
      }

      if (snapshot.playing) {
        _release(PrebufferReleaseReason.externalPlay, shouldPlay: false);
        return;
      }

      final duration = snapshot.duration;
      final position = snapshot.position;
      final buffer = snapshot.buffer;

      final effectiveStart =
          (duration > Duration.zero && _startAnchor >= duration)
              ? Duration.zero
              : _startAnchor;
      final anchor = position > effectiveStart ? position : effectiveStart;
      final ahead = buffer > anchor ? buffer - anchor : Duration.zero;

      if (buffer > _lastBuffer) {
        _lastBuffer = buffer;
        _lastGrowth = now;
      }

      runInAction(() {
        _ahead.value = ahead;
        _bytesPerSecond.value = snapshot.bytesPerSecond;
      });

      if (ahead >= target) {
        _release(PrebufferReleaseReason.targetReached, shouldPlay: true);
        return;
      }
      if ((duration > Duration.zero &&
              buffer >= duration - const Duration(seconds: 1)) ||
          snapshot.completed) {
        _release(PrebufferReleaseReason.reachedEnd, shouldPlay: true);
        return;
      }
      if (now.difference(_lastGrowth) >= _effectiveStallTimeout &&
          ahead >= minStallAhead) {
        _release(PrebufferReleaseReason.stalledWithBuffer, shouldPlay: true);
        return;
      }
      if (now.difference(_startedAt) >= _effectiveMaxWait) {
        _release(PrebufferReleaseReason.hardTimeout, shouldPlay: true);
        return;
      }
    } finally {
      _evaluating = false;
      if (_pendingEvaluation && _sessionId == gen && active && !_releasing) {
        _pendingEvaluation = false;
        unawaited(_evaluate(gen));
      } else {
        _pendingEvaluation = false;
      }
    }
  }

  void _release(PrebufferReleaseReason reason, {required bool shouldPlay}) {
    if (!active || _releasing) {
      return;
    }
    _releasing = true;
    final adapter = _adapter;
    final onReleased = _onReleased;
    _teardown();
    runInAction(() {
      _active.value = false;
      _bytesPerSecond.value = null;
      _lastReleaseReason.value = reason;
    });
    if (shouldPlay && adapter != null) {
      try {
        unawaited(adapter.play().catchError((Object _, StackTrace _) {}));
      } catch (_) {}
    }
    onReleased?.call(reason);
  }

  void _teardown() {
    _sessionId++;
    _timer?.cancel();
    _timer = null;
    final playingSub = _playingSub;
    final bufferSub = _bufferSub;
    _playingSub = null;
    _bufferSub = null;
    if (playingSub != null) {
      unawaited(playingSub.cancel());
    }
    if (bufferSub != null) {
      unawaited(bufferSub.cancel());
    }
    _adapter = null;
    _onReleased = null;
    _evaluating = false;
    _pendingEvaluation = false;
    _releasing = false;
  }
}
