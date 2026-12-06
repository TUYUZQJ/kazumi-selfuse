import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/pages/player/prebuffer_overlay.dart';
import 'package:kazumi/services/player/prebuffer_gate.dart';

class _FakePrebufferMediaAdapter implements PrebufferMediaAdapter {
  _FakePrebufferMediaAdapter({PrebufferSnapshot? initialSnapshot})
      : snapshot = initialSnapshot ??
            const PrebufferSnapshot(
              buffer: Duration.zero,
              position: Duration.zero,
              duration: Duration(minutes: 24),
              playing: false,
              completed: false,
            );

  final StreamController<bool> _playingController =
      StreamController<bool>.broadcast();
  final StreamController<Duration> _bufferController =
      StreamController<Duration>.broadcast();

  PrebufferSnapshot? snapshot;
  int playCallCount = 0;
  int snapshotReadCount = 0;

  @override
  Stream<bool> get playingStream => _playingController.stream;

  @override
  Stream<Duration> get bufferStream => _bufferController.stream;

  @override
  Future<PrebufferSnapshot?> readSnapshot() async {
    snapshotReadCount++;
    return snapshot;
  }

  @override
  Future<void> play() async {
    playCallCount++;
    final current = snapshot;
    if (current != null) {
      snapshot = PrebufferSnapshot(
        buffer: current.buffer,
        position: current.position,
        duration: current.duration,
        playing: true,
        completed: current.completed,
        bytesPerSecond: current.bytesPerSecond,
      );
    }
    if (!_playingController.isClosed) {
      _playingController.add(true);
    }
  }

  void updateSnapshot({
    Duration? buffer,
    Duration? position,
    Duration? duration,
    bool? playing,
    bool? completed,
    double? bytesPerSecond,
    bool clearSpeed = false,
    bool emitBufferEvent = true,
  }) {
    final current = snapshot ??
        const PrebufferSnapshot(
          buffer: Duration.zero,
          position: Duration.zero,
          duration: Duration(minutes: 24),
          playing: false,
          completed: false,
        );
    final next = PrebufferSnapshot(
      buffer: buffer ?? current.buffer,
      position: position ?? current.position,
      duration: duration ?? current.duration,
      playing: playing ?? current.playing,
      completed: completed ?? current.completed,
      bytesPerSecond:
          clearSpeed ? null : (bytesPerSecond ?? current.bytesPerSecond),
    );
    snapshot = next;
    if (emitBufferEvent && !_bufferController.isClosed) {
      _bufferController.add(next.buffer);
    }
  }

  void emitExternalPlay() {
    updateSnapshot(playing: true, emitBufferEvent: false);
    if (!_playingController.isClosed) {
      _playingController.add(true);
    }
  }

  Future<void> dispose() async {
    await _playingController.close();
    await _bufferController.close();
  }
}

Future<void> _flushMicrotasks() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

void main() {
  group('PrebufferGate static helpers', () {
    test('shouldGate enables only eligible online / Jellyfin sessions', () {
      const fullCache = 1500 * 1024 * 1024;
      const lowMemoryCache = 2 * 1024 * 1024;

      // Online playback -> true
      expect(
        PrebufferGate.shouldGate(
          enabled: true,
          targetSeconds: 5,
          isLocalPlayback: false,
          autoPlay: true,
          cacheBufferSizeBytes: fullCache,
          syncPlayActive: false,
        ),
        isTrue,
      );

      // Jellyfin (remote stream, minCacheBytes boundary) -> true
      expect(
        PrebufferGate.shouldGate(
          enabled: true,
          targetSeconds: 8,
          isLocalPlayback: false,
          autoPlay: true,
          cacheBufferSizeBytes: PrebufferGate.minCacheBytes,
          syncPlayActive: false,
        ),
        isTrue,
      );

      // Local file / offline playback -> false
      expect(
        PrebufferGate.shouldGate(
          enabled: true,
          targetSeconds: 5,
          isLocalPlayback: true,
          autoPlay: true,
          cacheBufferSizeBytes: fullCache,
          syncPlayActive: false,
        ),
        isFalse,
      );

      // Disabled -> false
      expect(
        PrebufferGate.shouldGate(
          enabled: false,
          targetSeconds: 5,
          isLocalPlayback: false,
          autoPlay: true,
          cacheBufferSizeBytes: fullCache,
          syncPlayActive: false,
        ),
        isFalse,
      );

      // Zero or negative target seconds -> false
      expect(
        PrebufferGate.shouldGate(
          enabled: true,
          targetSeconds: 0,
          isLocalPlayback: false,
          autoPlay: true,
          cacheBufferSizeBytes: fullCache,
          syncPlayActive: false,
        ),
        isFalse,
      );
      expect(
        PrebufferGate.shouldGate(
          enabled: true,
          targetSeconds: -3,
          isLocalPlayback: false,
          autoPlay: true,
          cacheBufferSizeBytes: fullCache,
          syncPlayActive: false,
        ),
        isFalse,
      );

      // Low memory mode (2 MiB) -> false
      expect(
        PrebufferGate.shouldGate(
          enabled: true,
          targetSeconds: 5,
          isLocalPlayback: false,
          autoPlay: true,
          cacheBufferSizeBytes: lowMemoryCache,
          syncPlayActive: false,
        ),
        isFalse,
      );
      expect(
        PrebufferGate.shouldGate(
          enabled: true,
          targetSeconds: 5,
          isLocalPlayback: false,
          autoPlay: true,
          cacheBufferSizeBytes: PrebufferGate.minCacheBytes - 1,
          syncPlayActive: false,
        ),
        isFalse,
      );

      // autoPlay disabled -> false
      expect(
        PrebufferGate.shouldGate(
          enabled: true,
          targetSeconds: 5,
          isLocalPlayback: false,
          autoPlay: false,
          cacheBufferSizeBytes: fullCache,
          syncPlayActive: false,
        ),
        isFalse,
      );

      // SyncPlay active -> false
      expect(
        PrebufferGate.shouldGate(
          enabled: true,
          targetSeconds: 5,
          isLocalPlayback: false,
          autoPlay: true,
          cacheBufferSizeBytes: fullCache,
          syncPlayActive: true,
        ),
        isFalse,
      );
    });

    test('computeHardTimeout follows preset tiers and 45s cap', () {
      expect(
        PrebufferGate.computeHardTimeout(const Duration(seconds: 3)),
        const Duration(seconds: 8),
      );
      expect(
        PrebufferGate.computeHardTimeout(const Duration(seconds: 5)),
        const Duration(seconds: 8),
      );
      expect(
        PrebufferGate.computeHardTimeout(const Duration(seconds: 8)),
        const Duration(seconds: 13),
      );
      expect(
        PrebufferGate.computeHardTimeout(const Duration(seconds: 15)),
        const Duration(seconds: 20),
      );
      expect(
        PrebufferGate.computeHardTimeout(const Duration(seconds: 30)),
        const Duration(seconds: 40),
      );
      expect(
        PrebufferGate.computeHardTimeout(const Duration(seconds: 40)),
        const Duration(seconds: 45),
      );
    });

    test('formatPrebufferSeconds formats presets cleanly', () {
      expect(formatPrebufferSeconds(3), '3 秒');
      expect(formatPrebufferSeconds(5), '5 秒');
      expect(formatPrebufferSeconds(15), '15 秒');
      expect(formatPrebufferSeconds(30), '30 秒');
    });
  });

  group('PrebufferGate state machine', () {
    late DateTime fakeNow;
    late _FakePrebufferMediaAdapter adapter;
    late PrebufferGate gate;

    setUp(() {
      fakeNow = DateTime(2026, 1, 1, 12, 0, 0);
      adapter = _FakePrebufferMediaAdapter();
      gate = PrebufferGate(
        now: () => fakeNow,
        tickInterval: const Duration(milliseconds: 10),
      );
    });

    tearDown(() async {
      gate.dispose();
      await adapter.dispose();
    });

    test('happy path: reaches 5s target, plays once, updates state', () async {
      final released = <PrebufferReleaseReason>[];
      gate.start(
        adapter,
        target: const Duration(seconds: 5),
        start: Duration.zero,
        onReleased: released.add,
      );

      expect(gate.active, isTrue);
      expect(gate.progress, 0.0);

      fakeNow = fakeNow.add(const Duration(milliseconds: 500));
      adapter.updateSnapshot(
        buffer: const Duration(milliseconds: 2500),
        bytesPerSecond: 1024 * 1024,
      );
      await _flushMicrotasks();

      expect(gate.active, isTrue);
      expect(gate.ahead, const Duration(milliseconds: 2500));
      expect(gate.progress, closeTo(0.5, 0.001));
      expect(gate.bytesPerSecond, 1024 * 1024);
      expect(adapter.playCallCount, 0);

      fakeNow = fakeNow.add(const Duration(milliseconds: 500));
      adapter.updateSnapshot(buffer: const Duration(seconds: 5));
      await _flushMicrotasks();

      expect(gate.active, isFalse);
      expect(gate.progress, 1.0);
      expect(gate.lastReleaseReason, PrebufferReleaseReason.targetReached);
      expect(released, [PrebufferReleaseReason.targetReached]);
      expect(adapter.playCallCount, 1);
    });

    test('resume offset: computes ahead relative to start=300s', () async {
      final released = <PrebufferReleaseReason>[];
      gate.start(
        adapter,
        target: const Duration(seconds: 5),
        start: const Duration(seconds: 300),
        onReleased: released.add,
      );
      await _flushMicrotasks();

      // Buffer below start offset produces 0 ahead.
      adapter.updateSnapshot(
        buffer: const Duration(seconds: 120),
        position: Duration.zero,
      );
      await _flushMicrotasks();
      expect(gate.active, isTrue);
      expect(gate.ahead, Duration.zero);

      // Buffer at 303s -> ahead = 3s.
      fakeNow = fakeNow.add(const Duration(seconds: 1));
      adapter.updateSnapshot(
        buffer: const Duration(seconds: 303),
        position: const Duration(seconds: 300),
      );
      await _flushMicrotasks();
      expect(gate.active, isTrue);
      expect(gate.ahead, const Duration(seconds: 3));
      expect(adapter.playCallCount, 0);

      // Buffer at 305s -> ahead = 5s -> targetReached.
      fakeNow = fakeNow.add(const Duration(seconds: 1));
      adapter.updateSnapshot(
        buffer: const Duration(seconds: 305),
        position: const Duration(seconds: 300),
      );
      await _flushMicrotasks();
      expect(gate.active, isFalse);
      expect(gate.lastReleaseReason, PrebufferReleaseReason.targetReached);
      expect(released, [PrebufferReleaseReason.targetReached]);
      expect(adapter.playCallCount, 1);
    });

    test('resume offset edge case: start >= duration falls back to zero',
        () async {
      adapter.snapshot = const PrebufferSnapshot(
        buffer: Duration.zero,
        position: Duration.zero,
        duration: Duration(seconds: 1440),
        playing: false,
        completed: false,
      );

      gate.start(
        adapter,
        target: const Duration(seconds: 5),
        start: const Duration(seconds: 1500),
      );
      await _flushMicrotasks();

      adapter.updateSnapshot(
        buffer: const Duration(seconds: 3),
        position: Duration.zero,
      );
      await _flushMicrotasks();
      expect(gate.active, isTrue);
      expect(gate.ahead, const Duration(seconds: 3));

      adapter.updateSnapshot(
        buffer: const Duration(seconds: 5),
        position: Duration.zero,
      );
      await _flushMicrotasks();
      expect(gate.active, isFalse);
      expect(gate.lastReleaseReason, PrebufferReleaseReason.targetReached);
      expect(adapter.playCallCount, 1);
    });

    test('short video: duration=3s releases with reachedEnd at buffer=2s',
        () async {
      final released = <PrebufferReleaseReason>[];
      adapter.snapshot = const PrebufferSnapshot(
        buffer: Duration.zero,
        position: Duration.zero,
        duration: Duration(seconds: 3),
        playing: false,
        completed: false,
      );

      gate.start(
        adapter,
        target: const Duration(seconds: 5),
        start: Duration.zero,
        onReleased: released.add,
      );
      await _flushMicrotasks();
      expect(gate.active, isTrue);

      adapter.updateSnapshot(buffer: const Duration(seconds: 2));
      await _flushMicrotasks();

      expect(gate.active, isFalse);
      expect(gate.lastReleaseReason, PrebufferReleaseReason.reachedEnd);
      expect(released, [PrebufferReleaseReason.reachedEnd]);
      expect(adapter.playCallCount, 1);
    });

    test('weak network stall fallback: 2s buffer stalled for 4s releases',
        () async {
      final released = <PrebufferReleaseReason>[];
      gate.start(
        adapter,
        target: const Duration(seconds: 5),
        start: Duration.zero,
        onReleased: released.add,
      );
      await _flushMicrotasks();

      // Grow buffer to 2s at t=1s.
      fakeNow = fakeNow.add(const Duration(seconds: 1));
      adapter.updateSnapshot(buffer: const Duration(seconds: 2));
      await _flushMicrotasks();
      expect(gate.active, isTrue);

      // 3.5s later without growth -> still waiting.
      fakeNow = fakeNow.add(const Duration(milliseconds: 3500));
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(gate.active, isTrue);
      expect(adapter.playCallCount, 0);

      // Reach 4.0s since last growth with ahead=2s >= 1.5s -> periodic timer releases.
      fakeNow = fakeNow.add(const Duration(milliseconds: 500));
      final stallDeadline = DateTime.now().add(const Duration(seconds: 2));
      while (gate.active && DateTime.now().isBefore(stallDeadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(gate.active, isFalse);
      expect(gate.lastReleaseReason, PrebufferReleaseReason.stalledWithBuffer);
      expect(released, [PrebufferReleaseReason.stalledWithBuffer]);
      expect(adapter.playCallCount, 1);
    });

    test('hard timeout fallback: stuck at 0s releases at maxWait', () async {
      final released = <PrebufferReleaseReason>[];
      gate.start(
        adapter,
        target: const Duration(seconds: 5),
        start: Duration.zero,
        onReleased: released.add,
      );
      await _flushMicrotasks();

      // Advance 7s (below 8s hard timeout): stall trigger must not fire with 0 ahead.
      fakeNow = fakeNow.add(const Duration(seconds: 7));
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(gate.active, isTrue);
      expect(adapter.playCallCount, 0);

      // Advance to 8s (computeHardTimeout(5s) == 8s).
      fakeNow = fakeNow.add(const Duration(seconds: 1));
      final timeoutDeadline = DateTime.now().add(const Duration(seconds: 2));
      while (gate.active && DateTime.now().isBefore(timeoutDeadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(gate.active, isFalse);
      expect(gate.lastReleaseReason, PrebufferReleaseReason.hardTimeout);
      expect(released, [PrebufferReleaseReason.hardTimeout]);
      expect(adapter.playCallCount, 1);
    });

    test('hard timeout fallback: slow crawl at 0.1s/s still hits hardTimeout',
        () async {
      final released = <PrebufferReleaseReason>[];
      gate.start(
        adapter,
        target: const Duration(seconds: 5),
        start: Duration.zero,
        onReleased: released.add,
      );
      await _flushMicrotasks();

      for (var sec = 1; sec <= 7; sec++) {
        fakeNow = fakeNow.add(const Duration(seconds: 1));
        adapter.updateSnapshot(buffer: Duration(milliseconds: sec * 100));
        await _flushMicrotasks();
        expect(gate.active, isTrue);
      }

      fakeNow = fakeNow.add(const Duration(seconds: 1));
      adapter.updateSnapshot(buffer: const Duration(milliseconds: 800));
      await _flushMicrotasks();

      expect(gate.active, isFalse);
      expect(gate.lastReleaseReason, PrebufferReleaseReason.hardTimeout);
      expect(released, [PrebufferReleaseReason.hardTimeout]);
      expect(adapter.playCallCount, 1);
    });

    test('manual skip immediately calls play once and releases with skipped',
        () async {
      final released = <PrebufferReleaseReason>[];
      gate.start(
        adapter,
        target: const Duration(seconds: 5),
        start: Duration.zero,
        onReleased: released.add,
      );
      await _flushMicrotasks();
      expect(gate.active, isTrue);

      gate.skip();
      gate.skip(); // Idempotent second call must not double-play.
      await _flushMicrotasks();

      expect(gate.active, isFalse);
      expect(gate.lastReleaseReason, PrebufferReleaseReason.skipped);
      expect(released, [PrebufferReleaseReason.skipped]);
      expect(adapter.playCallCount, 1);
    });

    test('external play releases with externalPlay without calling play',
        () async {
      final released = <PrebufferReleaseReason>[];
      gate.start(
        adapter,
        target: const Duration(seconds: 5),
        start: Duration.zero,
        onReleased: released.add,
      );
      await _flushMicrotasks();
      expect(gate.active, isTrue);

      adapter.emitExternalPlay();
      await _flushMicrotasks();

      expect(gate.active, isFalse);
      expect(gate.lastReleaseReason, PrebufferReleaseReason.externalPlay);
      expect(released, [PrebufferReleaseReason.externalPlay]);
      expect(adapter.playCallCount, 0);
    });

    test('cancel stops timer & subscriptions without calling play', () async {
      final released = <PrebufferReleaseReason>[];
      gate.start(
        adapter,
        target: const Duration(seconds: 5),
        start: Duration.zero,
        onReleased: released.add,
      );
      await _flushMicrotasks();
      expect(gate.active, isTrue);

      gate.cancel();

      expect(gate.active, isFalse);
      expect(gate.lastReleaseReason, PrebufferReleaseReason.cancelled);
      expect(released, [PrebufferReleaseReason.cancelled]);
      expect(adapter.playCallCount, 0);

      final readsAfterCancel = adapter.snapshotReadCount;
      fakeNow = fakeNow.add(const Duration(seconds: 60));
      adapter.updateSnapshot(buffer: const Duration(seconds: 10));
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(adapter.snapshotReadCount, readsAfterCancel);
      expect(adapter.playCallCount, 0);
    });

    test('restarting gate cancels prior session cleanly', () async {
      final firstReleased = <PrebufferReleaseReason>[];
      final secondReleased = <PrebufferReleaseReason>[];
      final secondAdapter = _FakePrebufferMediaAdapter();
      addTearDown(secondAdapter.dispose);

      gate.start(
        adapter,
        target: const Duration(seconds: 5),
        start: Duration.zero,
        onReleased: firstReleased.add,
      );
      await _flushMicrotasks();

      gate.start(
        secondAdapter,
        target: const Duration(seconds: 3),
        start: Duration.zero,
        onReleased: secondReleased.add,
      );
      await _flushMicrotasks();

      expect(firstReleased, [PrebufferReleaseReason.cancelled]);
      expect(adapter.playCallCount, 0);
      expect(gate.active, isTrue);
      expect(gate.target, const Duration(seconds: 3));

      secondAdapter.updateSnapshot(buffer: const Duration(seconds: 3));
      await _flushMicrotasks();

      expect(secondReleased, [PrebufferReleaseReason.targetReached]);
      expect(secondAdapter.playCallCount, 1);
      expect(adapter.playCallCount, 0);
    });
  });

  group('PrebufferOverlay widget', () {
    testWidgets('hidden when inactive, displays progress & speed when active, '
        'and tapping 立即播放 skips and hides overlay', (tester) async {
      final adapter = _FakePrebufferMediaAdapter(
        initialSnapshot: const PrebufferSnapshot(
          buffer: Duration(milliseconds: 2500),
          position: Duration.zero,
          duration: Duration(minutes: 24),
          playing: false,
          completed: false,
          bytesPerSecond: 1572864, // 1.50 MB/s
        ),
      );
      final gate = PrebufferGate(
        now: () => DateTime(2026, 1, 1, 12, 0, 0),
      );
      addTearDown(() async {
        gate.dispose();
        await adapter.dispose();
      });

      var backgroundTapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => backgroundTapped = true,
                    child: const SizedBox.expand(),
                  ),
                ),
                PrebufferOverlay(gate: gate),
              ],
            ),
          ),
        ),
      );

      // Inactive -> hidden (SizedBox.shrink)
      expect(find.text('立即播放'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(BackdropFilter), findsNothing);

      // Start prebuffering -> overlay appears with progress, label, speed, skip button
      gate.start(
        adapter,
        target: const Duration(seconds: 5),
        start: Duration.zero,
      );
      await tester.pump();
      await tester.pump();

      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.text('50%'), findsOneWidget);
      expect(find.text('起播缓冲中 2.5s / 5s'), findsOneWidget);
      expect(find.text('1.50 MB/s'), findsOneWidget);
      expect(find.text('立即播放'), findsOneWidget);

      final indicator = tester.widget<CircularProgressIndicator>(
        find.byType(CircularProgressIndicator),
      );
      expect(indicator.value, closeTo(0.5, 0.001));

      // Tapping outside the centered card still reaches underlying player gestures.
      await tester.tapAt(const Offset(12, 12));
      await tester.pump();
      expect(backgroundTapped, isTrue);

      // Tapping 立即播放 triggers gate.skip() and hides the overlay.
      await tester.tap(find.text('立即播放'));
      await tester.pump();

      expect(gate.active, isFalse);
      expect(gate.lastReleaseReason, PrebufferReleaseReason.skipped);
      expect(adapter.playCallCount, 1);
      expect(find.text('立即播放'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('hides speed line when bytesPerSecond is null or zero',
        (tester) async {
      final adapter = _FakePrebufferMediaAdapter(
        initialSnapshot: const PrebufferSnapshot(
          buffer: Duration(seconds: 1),
          position: Duration.zero,
          duration: Duration(minutes: 24),
          playing: false,
          completed: false,
          bytesPerSecond: 0,
        ),
      );
      final gate = PrebufferGate(
        now: () => DateTime(2026, 1, 1, 12, 0, 0),
      );
      addTearDown(() async {
        gate.dispose();
        await adapter.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PrebufferOverlay(gate: gate),
          ),
        ),
      );

      gate.start(
        adapter,
        target: const Duration(seconds: 5),
        start: Duration.zero,
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('起播缓冲中 1s / 5s'), findsOneWidget);
      expect(find.textContaining('/s'), findsNothing);

      gate.cancel();
      await tester.pump();
    });
  });
}
