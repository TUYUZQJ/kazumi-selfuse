import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/services/perf/frame_timing_monitor.dart';

/// Builds a [FrameTiming] whose `totalSpan` is [totalMs] and whose build /
/// raster phases are [buildMs] / [rasterMs].
FrameTiming _frame({
  required double totalMs,
  double buildMs = 1,
  double rasterMs = 1,
}) {
  final totalUs = (totalMs * 1000).round();
  final buildUs = (buildMs * 1000).round();
  final rasterUs = (rasterMs * 1000).round();
  final rasterFinish = totalUs;
  final rasterStart = rasterFinish - rasterUs;
  final buildFinish = rasterStart - 100;
  final buildStart = buildFinish - buildUs;
  return FrameTiming(
    vsyncStart: 0,
    buildStart: buildStart,
    buildFinish: buildFinish,
    rasterStart: rasterStart,
    rasterFinish: rasterFinish,
    rasterFinishWallTime: rasterFinish,
  );
}

void main() {
  test('empty sequence yields an empty snapshot', () {
    final monitor = FrameTimingMonitor();
    final snapshot = monitor.snapshot();
    expect(snapshot.totalFrames, 0);
    expect(snapshot.slowFrames, 0);
    expect(snapshot.slowFrameRatio, 0);
    expect(snapshot.slowFramePercent, 0);
    expect(snapshot.maxBuildMs, 0);
    expect(snapshot.maxRasterMs, 0);
    expect(snapshot.windowAverageMs, 0);
    expect(snapshot.hasSamples, isFalse);
  });

  test('counts and ratio of frames above 16.7ms', () {
    final monitor = FrameTimingMonitor();
    monitor.addTimings([
      _frame(totalMs: 8),
      _frame(totalMs: 12),
      _frame(totalMs: 20),
      _frame(totalMs: 30),
      _frame(totalMs: 16.5),
    ]);
    final snapshot = monitor.snapshot();
    expect(snapshot.totalFrames, 5);
    expect(snapshot.slowFrames, 2);
    expect(snapshot.slowFrameRatio, closeTo(0.4, 1e-9));
    expect(snapshot.slowFramePercent, closeTo(40, 1e-9));
    expect(snapshot.maxTotalMs, closeTo(30, 1e-6));
  });

  test('slow-frame threshold is exclusive at 16.7ms', () {
    final monitor = FrameTimingMonitor();
    monitor.addTimings([_frame(totalMs: 16.7), _frame(totalMs: 16.71)]);
    expect(monitor.snapshot().slowFrames, 1);
  });

  test('tracks maximum build and raster durations', () {
    final monitor = FrameTimingMonitor();
    monitor.addTimings([
      _frame(totalMs: 40, buildMs: 25, rasterMs: 5),
      _frame(totalMs: 30, buildMs: 3, rasterMs: 12),
      _frame(totalMs: 10, buildMs: 6, rasterMs: 2),
    ]);
    final snapshot = monitor.snapshot();
    expect(snapshot.maxBuildMs, closeTo(25, 1e-6));
    expect(snapshot.maxRasterMs, closeTo(12, 1e-6));
    expect(snapshot.maxTotalMs, closeTo(40, 1e-6));
  });

  test('rolling average only covers the most recent window', () {
    final monitor = FrameTimingMonitor(windowSize: 3);
    monitor.addTimings([
      _frame(totalMs: 10),
      _frame(totalMs: 20),
      _frame(totalMs: 30),
      _frame(totalMs: 40),
      _frame(totalMs: 50),
    ]);
    final snapshot = monitor.snapshot();
    expect(snapshot.windowFrames, 3);
    expect(snapshot.windowAverageMs, closeTo(40, 1e-6));
    // Legacy frames stay in the totals.
    expect(snapshot.totalFrames, 5);
    expect(snapshot.maxTotalMs, closeTo(50, 1e-6));
  });

  test('batches accumulate and reset clears counters only', () {
    final monitor = FrameTimingMonitor(windowSize: 2);
    monitor.addTimings([_frame(totalMs: 30), _frame(totalMs: 30)]);
    monitor.addTimings([_frame(totalMs: 10)]);
    expect(monitor.snapshot().totalFrames, 3);
    expect(monitor.snapshot().slowFrames, 2);
    expect(monitor.snapshot().windowAverageMs, closeTo(20, 1e-6));

    monitor.reset();
    final snapshot = monitor.snapshot();
    expect(snapshot.totalFrames, 0);
    expect(snapshot.slowFrames, 0);
    expect(snapshot.maxTotalMs, 0);
    expect(snapshot.windowFrames, 0);
    expect(snapshot.windowAverageMs, 0);
  });

  test('onSample fires once per batch with the current snapshot', () {
    final samples = <FrameTimingSnapshot>[];
    final monitor = FrameTimingMonitor(onSample: samples.add);
    monitor.addTimings([_frame(totalMs: 5)]);
    monitor.addTimings([]);
    monitor.addTimings([_frame(totalMs: 25), _frame(totalMs: 25)]);
    expect(samples, hasLength(2));
    expect(samples.first.totalFrames, 1);
    expect(samples.last.totalFrames, 3);
    expect(samples.last.slowFrames, 2);
  });

  test('custom threshold and window size are honoured', () {
    final monitor = FrameTimingMonitor(slowFrameThresholdMs: 8, windowSize: 1);
    monitor.addTimings([_frame(totalMs: 10), _frame(totalMs: 4)]);
    final snapshot = monitor.snapshot();
    expect(snapshot.thresholdMs, 8);
    expect(snapshot.slowFrames, 1);
    expect(snapshot.windowFrames, 1);
    expect(snapshot.windowAverageMs, closeTo(4, 1e-6));
  });

  test('start/stop are idempotent and toggle isRunning', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    final monitor = FrameTimingMonitor();
    expect(monitor.isRunning, isFalse);
    monitor.start();
    expect(monitor.isRunning, isTrue);
    monitor.start();
    expect(monitor.isRunning, isTrue);
    monitor.stop();
    expect(monitor.isRunning, isFalse);
    monitor.stop();
    expect(monitor.isRunning, isFalse);
  });
}
