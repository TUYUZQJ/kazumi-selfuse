import 'dart:collection';

import 'package:flutter/scheduler.dart';
import 'package:kazumi/services/logging/logger.dart';

/// Immutable summary of the frames measured since the last [reset].
///
/// All durations are milliseconds. [slowFrames] counts frames whose
/// `totalSpan` exceeded the configured threshold (16.7 ms by default, the
/// budget of one 60 Hz frame); [windowAverageMs] averages only the most recent
/// frames so a long session does not hide a recent regression.
class FrameTimingSnapshot {
  const FrameTimingSnapshot({
    required this.totalFrames,
    required this.slowFrames,
    required this.maxBuildMs,
    required this.maxRasterMs,
    required this.maxTotalMs,
    required this.windowAverageMs,
    required this.windowFrames,
    required this.thresholdMs,
  });

  static const FrameTimingSnapshot empty = FrameTimingSnapshot(
    totalFrames: 0,
    slowFrames: 0,
    maxBuildMs: 0,
    maxRasterMs: 0,
    maxTotalMs: 0,
    windowAverageMs: 0,
    windowFrames: 0,
    thresholdMs: FrameTimingMonitor.defaultSlowFrameThresholdMs,
  );

  final int totalFrames;
  final int slowFrames;
  final double maxBuildMs;
  final double maxRasterMs;
  final double maxTotalMs;
  final double windowAverageMs;
  final int windowFrames;
  final double thresholdMs;

  /// 0..1.
  double get slowFrameRatio => totalFrames == 0 ? 0 : slowFrames / totalFrames;

  /// 0..100.
  double get slowFramePercent => slowFrameRatio * 100;

  bool get hasSamples => totalFrames > 0;

  @override
  String toString() =>
      'FrameTimingSnapshot(frames: $totalFrames, slow: $slowFrames, '
      'ratio: ${slowFramePercent.toStringAsFixed(2)}%, build: '
      '${maxBuildMs.toStringAsFixed(1)}ms, raster: '
      '${maxRasterMs.toStringAsFixed(1)}ms, avg($windowFrames): '
      '${windowAverageMs.toStringAsFixed(1)}ms)';
}

/// Collects `SchedulerBinding.addTimingsCallback` samples and turns them into
/// a [FrameTimingSnapshot].
///
/// Start it only while a diagnostics surface is visible: the callback fires
/// once per reported frame group and keeps a small rolling window in memory.
class FrameTimingMonitor {
  FrameTimingMonitor({
    this.slowFrameThresholdMs = defaultSlowFrameThresholdMs,
    this.windowSize = defaultWindowSize,
    this.onSample,
  }) : assert(windowSize > 0);

  /// One frame at 60 Hz. Frames above this value are counted as dropped.
  static const double defaultSlowFrameThresholdMs = 16.7;

  /// Rolling window used by [FrameTimingSnapshot.windowAverageMs].
  static const int defaultWindowSize = 60;

  final double slowFrameThresholdMs;

  /// Number of most recent frames averaged in the snapshot.
  final int windowSize;

  /// Called after each reported batch, e.g. to push numbers to a widget.
  final void Function(FrameTimingSnapshot snapshot)? onSample;

  final Queue<int> _recentTotalsUs = ListQueue<int>();

  bool _running = false;
  int _totalFrames = 0;
  int _slowFrames = 0;
  int _maxBuildUs = 0;
  int _maxRasterUs = 0;
  int _maxTotalUs = 0;
  int _windowSumUs = 0;

  bool get isRunning => _running;

  /// Attaches the timings callback. Safe to call twice.
  void start() {
    if (_running) {
      return;
    }
    try {
      SchedulerBinding.instance.addTimingsCallback(_onTimings);
      _running = true;
    } catch (e, stackTrace) {
      KazumiLogger().w(
        'FrameTimingMonitor: failed to attach addTimingsCallback',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  /// Detaches the timings callback and keeps the collected numbers.
  void stop() {
    if (!_running) {
      return;
    }
    _running = false;
    try {
      SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    } catch (e, stackTrace) {
      KazumiLogger().w(
        'FrameTimingMonitor: failed to detach addTimingsCallback',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  FrameTimingSnapshot snapshot() {
    return FrameTimingSnapshot(
      totalFrames: _totalFrames,
      slowFrames: _slowFrames,
      maxBuildMs: _maxBuildUs / 1000,
      maxRasterMs: _maxRasterUs / 1000,
      maxTotalMs: _maxTotalUs / 1000,
      windowAverageMs: _recentTotalsUs.isEmpty
          ? 0
          : (_windowSumUs / _recentTotalsUs.length) / 1000,
      windowFrames: _recentTotalsUs.length,
      thresholdMs: slowFrameThresholdMs,
    );
  }

  /// Clears counters and the rolling window; the callback stays attached.
  void reset() {
    _totalFrames = 0;
    _slowFrames = 0;
    _maxBuildUs = 0;
    _maxRasterUs = 0;
    _maxTotalUs = 0;
    _windowSumUs = 0;
    _recentTotalsUs.clear();
  }

  /// Aggregates a batch of frames. Public so unit tests can feed a known
  /// sequence without a live engine.
  void addTimings(List<FrameTiming> timings) {
    if (timings.isEmpty) {
      return;
    }
    final thresholdUs = (slowFrameThresholdMs * 1000).round();
    for (final timing in timings) {
      final buildUs = timing.buildDuration.inMicroseconds;
      final rasterUs = timing.rasterDuration.inMicroseconds;
      final totalUs = timing.totalSpan.inMicroseconds;
      _totalFrames++;
      if (totalUs > thresholdUs) {
        _slowFrames++;
      }
      if (buildUs > _maxBuildUs) {
        _maxBuildUs = buildUs;
      }
      if (rasterUs > _maxRasterUs) {
        _maxRasterUs = rasterUs;
      }
      if (totalUs > _maxTotalUs) {
        _maxTotalUs = totalUs;
      }
      _recentTotalsUs.addLast(totalUs);
      _windowSumUs += totalUs;
      while (_recentTotalsUs.length > windowSize) {
        _windowSumUs -= _recentTotalsUs.removeFirst();
      }
    }
    onSample?.call(snapshot());
  }

  void _onTimings(List<FrameTiming> timings) {
    try {
      addTimings(timings);
    } catch (e, stackTrace) {
      KazumiLogger().w(
        'FrameTimingMonitor: failed to aggregate frame timings',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }
}
