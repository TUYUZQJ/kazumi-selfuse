import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/pages/player/player_adjustment_hud.dart';
import 'package:kazumi/pages/player/player_gesture_detector.dart';
import 'package:kazumi/pages/player/player_gesture_policy.dart';
import 'package:kazumi/pages/settings/player_settings.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('1. Setting keys & defaults', () {
    test('new gesture keys belong to SettingGroup.player and default safely',
        () {
      expect(SettingsKeys.doubleTapSeek.defaultValue, isFalse);
      expect(SettingsKeys.doubleTapSeek.group, SettingGroup.player);
      expect(SettingsKeys.doubleTapSeekSeconds.defaultValue, 10);
      expect(SettingsKeys.doubleTapSeekSeconds.group, SettingGroup.player);
      expect(SettingsKeys.doubleTapSeekSideZoneRatio.defaultValue, 0.4);
      expect(
        SettingsKeys.doubleTapSeekSideZoneRatio.group,
        SettingGroup.player,
      );
      expect(SettingsKeys.twoFingerTapScreenshot.defaultValue, isFalse);
      expect(SettingsKeys.twoFingerTapScreenshot.group, SettingGroup.player);

      expect(SettingsKeys.all, contains(SettingsKeys.doubleTapSeek));
      expect(SettingsKeys.all, contains(SettingsKeys.doubleTapSeekSeconds));
      expect(
        SettingsKeys.all,
        contains(SettingsKeys.doubleTapSeekSideZoneRatio),
      );
      expect(SettingsKeys.all, contains(SettingsKeys.twoFingerTapScreenshot));
      expect(doubleTapSeekStepOptions, const [5, 10, 15, 30]);
      expect(kMinDoubleTapSeekSeconds, 2);
      expect(kMaxDoubleTapSeekSeconds, 60);
      expect(kMinDoubleTapSeekSideZoneRatio, 0.30);
      expect(kMaxDoubleTapSeekSideZoneRatio, 0.45);
    });
  });

  group('2. Double-tap seek zone & action resolution', () {
    test('classifies left 40%, center 20%, and right 40% zones accurately', () {
      const width = 1000.0;
      expect(
        resolveDoubleTapSeekZone(localDx: 0, viewportWidth: width),
        DoubleTapSeekZone.left,
      );
      expect(
        resolveDoubleTapSeekZone(localDx: 399.9, viewportWidth: width),
        DoubleTapSeekZone.left,
      );
      expect(
        resolveDoubleTapSeekZone(localDx: 400.0, viewportWidth: width),
        DoubleTapSeekZone.center,
      );
      expect(
        resolveDoubleTapSeekZone(localDx: 500.0, viewportWidth: width),
        DoubleTapSeekZone.center,
      );
      expect(
        resolveDoubleTapSeekZone(localDx: 600.0, viewportWidth: width),
        DoubleTapSeekZone.center,
      );
      expect(
        resolveDoubleTapSeekZone(localDx: 600.1, viewportWidth: width),
        DoubleTapSeekZone.right,
      );
      expect(
        resolveDoubleTapSeekZone(localDx: 1000.0, viewportWidth: width),
        DoubleTapSeekZone.right,
      );
      expect(
        resolveDoubleTapSeekZone(localDx: 100.0, viewportWidth: 0),
        DoubleTapSeekZone.center,
      );
      expect(
        resolveDoubleTapSeekZone(localDx: double.nan, viewportWidth: width),
        DoubleTapSeekZone.center,
      );
    });

    test('switch OFF never triggers seek and preserves original behavior', () {
      for (final dx in const [100.0, 500.0, 900.0]) {
        final mobileTouch = resolveDoubleTapAction(
          isDesktop: false,
          isPip: false,
          isPanelLocked: false,
          pointerKind: PointerDeviceKind.touch,
          doubleTapSeekEnabled: false,
          doubleTapSeekSeconds: 10,
          localDx: dx,
          viewportWidth: 1000,
        );
        expect(mobileTouch, DoubleTapAction.playOrPause);
      }

      final desktopMouse = resolveDoubleTapAction(
        isDesktop: true,
        isPip: false,
        isPanelLocked: false,
        pointerKind: PointerDeviceKind.mouse,
        doubleTapSeekEnabled: false,
        doubleTapSeekSeconds: 10,
        localDx: 100,
        viewportWidth: 1000,
      );
      expect(desktopMouse, DoubleTapAction.toggleFullscreen);
    });

    test(
        'switch ON seeks by configured step on left/right and toggles play/pause on center',
        () {
      for (final step in doubleTapSeekStepOptions) {
        final left = resolveDoubleTapAction(
          isDesktop: false,
          isPip: false,
          isPanelLocked: false,
          pointerKind: PointerDeviceKind.touch,
          doubleTapSeekEnabled: true,
          doubleTapSeekSeconds: step,
          localDx: 120,
          viewportWidth: 1000,
        );
        expect(left, DoubleTapAction.seekBackward(step));
        expect(left.seekSeconds, -step);

        final right = resolveDoubleTapAction(
          isDesktop: false,
          isPip: false,
          isPanelLocked: false,
          pointerKind: PointerDeviceKind.touch,
          doubleTapSeekEnabled: true,
          doubleTapSeekSeconds: step,
          localDx: 880,
          viewportWidth: 1000,
        );
        expect(right, DoubleTapAction.seekForward(step));
        expect(right.seekSeconds, step);

        final center = resolveDoubleTapAction(
          isDesktop: false,
          isPip: false,
          isPanelLocked: false,
          pointerKind: PointerDeviceKind.touch,
          doubleTapSeekEnabled: true,
          doubleTapSeekSeconds: step,
          localDx: 500,
          viewportWidth: 1000,
        );
        expect(center, DoubleTapAction.playOrPause);
      }

      // Invalid step value falls back to default 10s.
      final fallback = resolveDoubleTapAction(
        isDesktop: false,
        isPip: false,
        isPanelLocked: false,
        pointerKind: PointerDeviceKind.touch,
        doubleTapSeekEnabled: true,
        doubleTapSeekSeconds: 99,
        localDx: 900,
        viewportWidth: 1000,
      );
      expect(fallback, DoubleTapAction.seekForward(10));
    });

    test(
        'supports continuous 2~60s custom steps, boundary values, and safe fallback on invalid inputs',
        () {
      for (final step in const [2, 3, 12, 27, 45, 60]) {
        expect(normalizeDoubleTapSeekSeconds(step), step);
        expect(parseDoubleTapSeekSeconds('$step'), step);

        final left = resolveDoubleTapAction(
          isDesktop: false,
          isPip: false,
          isPanelLocked: false,
          pointerKind: PointerDeviceKind.touch,
          doubleTapSeekEnabled: true,
          doubleTapSeekSeconds: step,
          localDx: 100,
          viewportWidth: 1000,
        );
        final right = resolveDoubleTapAction(
          isDesktop: false,
          isPip: false,
          isPanelLocked: false,
          pointerKind: PointerDeviceKind.touch,
          doubleTapSeekEnabled: true,
          doubleTapSeekSeconds: step,
          localDx: 900,
          viewportWidth: 1000,
        );
        expect(left, DoubleTapAction.seekBackward(step));
        expect(left.seekSeconds, -step);
        expect(right, DoubleTapAction.seekForward(step));
        expect(right.seekSeconds, step);
      }

      // Out-of-range numeric values fall back to default 10s.
      for (final invalid in const [0, -1, -30, 1, 61, 999]) {
        expect(normalizeDoubleTapSeekSeconds(invalid), 10);
        final action = resolveDoubleTapAction(
          isDesktop: false,
          isPip: false,
          isPanelLocked: false,
          pointerKind: PointerDeviceKind.touch,
          doubleTapSeekEnabled: true,
          doubleTapSeekSeconds: invalid,
          localDx: 900,
          viewportWidth: 1000,
        );
        expect(action, DoubleTapAction.seekForward(10));
      }

      // Empty / whitespace / non-numeric / out-of-range text falls back to 10s.
      for (final raw in const [null, '', '   ', '0', '-5', '1', '61', '9999', 'abc']) {
        expect(parseDoubleTapSeekSeconds(raw), 10);
      }
      expect(formatDoubleTapSeekPreview(2), '双击左侧 ← 2s / 双击右侧 → 2s');
      expect(formatDoubleTapSeekPreview(60), '双击左侧 ← 60s / 双击右侧 → 60s');
      expect(formatDoubleTapSeekPreview(0), '双击左侧 ← 10s / 双击右侧 → 10s');
    });

    test('supports adjustable 30%~45% side-zone ratio with safe fallback', () {
      expect(normalizeDoubleTapSeekSideZoneRatio(0.30), closeTo(0.30, 0.0001));
      expect(normalizeDoubleTapSeekSideZoneRatio(0.35), closeTo(0.35, 0.0001));
      expect(normalizeDoubleTapSeekSideZoneRatio(0.45), closeTo(0.45, 0.0001));
      for (final invalid in const [0.0, -0.2, 0.29, 0.46, 0.8, double.nan, double.infinity]) {
        expect(
          normalizeDoubleTapSeekSideZoneRatio(invalid),
          closeTo(0.40, 0.0001),
        );
      }
      expect(formatDoubleTapZoneSummary(0.30), '左 30% · 中 40% · 右 30%');
      expect(formatDoubleTapZoneSummary(0.45), '左 45% · 中 10% · 右 45%');

      // With 30% side ratio, dx=350 on width=1000 is center (play/pause), not left seek.
      expect(
        resolveDoubleTapAction(
          isDesktop: false,
          isPip: false,
          isPanelLocked: false,
          pointerKind: PointerDeviceKind.touch,
          doubleTapSeekEnabled: true,
          doubleTapSeekSeconds: 12,
          localDx: 350,
          viewportWidth: 1000,
          sideZoneRatio: 0.30,
        ),
        DoubleTapAction.playOrPause,
      );
      // With 45% side ratio, dx=440 on width=1000 is left seek, dx=500 is still center.
      expect(
        resolveDoubleTapAction(
          isDesktop: false,
          isPip: false,
          isPanelLocked: false,
          pointerKind: PointerDeviceKind.touch,
          doubleTapSeekEnabled: true,
          doubleTapSeekSeconds: 12,
          localDx: 440,
          viewportWidth: 1000,
          sideZoneRatio: 0.45,
        ),
        DoubleTapAction.seekBackward(12),
      );
      expect(
        resolveDoubleTapAction(
          isDesktop: false,
          isPip: false,
          isPanelLocked: false,
          pointerKind: PointerDeviceKind.touch,
          doubleTapSeekEnabled: true,
          doubleTapSeekSeconds: 12,
          localDx: 500,
          viewportWidth: 1000,
          sideZoneRatio: 0.45,
        ),
        DoubleTapAction.playOrPause,
      );
    });

    test('preserves desktop mouse fullscreen, PiP, and locked panel semantics',
        () {
      // Desktop mouse double-tap still toggles fullscreen even when switch is ON.
      for (final dx in const [100.0, 500.0, 900.0]) {
        final desktopMouse = resolveDoubleTapAction(
          isDesktop: true,
          isPip: false,
          isPanelLocked: false,
          pointerKind: PointerDeviceKind.mouse,
          doubleTapSeekEnabled: true,
          doubleTapSeekSeconds: 15,
          localDx: dx,
          viewportWidth: 1000,
        );
        expect(desktopMouse, DoubleTapAction.toggleFullscreen);
      }

      // Desktop touchscreen double-tap uses touch seek on sides and play/pause on center.
      final desktopTouchLeft = resolveDoubleTapAction(
        isDesktop: true,
        isPip: false,
        isPanelLocked: false,
        pointerKind: PointerDeviceKind.touch,
        doubleTapSeekEnabled: true,
        doubleTapSeekSeconds: 15,
        localDx: 100,
        viewportWidth: 1000,
      );
      expect(desktopTouchLeft, DoubleTapAction.seekBackward(15));

      final desktopTouchCenter = resolveDoubleTapAction(
        isDesktop: true,
        isPip: false,
        isPanelLocked: false,
        pointerKind: PointerDeviceKind.touch,
        doubleTapSeekEnabled: true,
        doubleTapSeekSeconds: 15,
        localDx: 500,
        viewportWidth: 1000,
      );
      expect(desktopTouchCenter, DoubleTapAction.playOrPause);

      // PiP disables side seek and desktop fullscreen, falling back to play/pause.
      final pipTouchLeft = resolveDoubleTapAction(
        isDesktop: false,
        isPip: true,
        isPanelLocked: false,
        pointerKind: PointerDeviceKind.touch,
        doubleTapSeekEnabled: true,
        doubleTapSeekSeconds: 15,
        localDx: 100,
        viewportWidth: 1000,
      );
      expect(pipTouchLeft, DoubleTapAction.playOrPause);

      final pipDesktopMouse = resolveDoubleTapAction(
        isDesktop: true,
        isPip: true,
        isPanelLocked: false,
        pointerKind: PointerDeviceKind.mouse,
        doubleTapSeekEnabled: true,
        doubleTapSeekSeconds: 15,
        localDx: 500,
        viewportWidth: 1000,
      );
      expect(pipDesktopMouse, DoubleTapAction.playOrPause);

      // Locked panel blocks seek, play/pause, and fullscreen.
      for (final dx in const [100.0, 500.0, 900.0]) {
        final locked = resolveDoubleTapAction(
          isDesktop: false,
          isPip: false,
          isPanelLocked: true,
          pointerKind: PointerDeviceKind.touch,
          doubleTapSeekEnabled: true,
          doubleTapSeekSeconds: 10,
          localDx: dx,
          viewportWidth: 1000,
        );
        expect(locked, DoubleTapAction.none);
      }
    });

    test('DoubleTapSeekFeedback formats labels, accumulates, and clamps', () {
      final first = DoubleTapSeekFeedback.next(
        deltaSeconds: 10,
        currentPosition: const Duration(seconds: 30),
        duration: const Duration(minutes: 5),
      );
      expect(first.offsetLabel, '+10s');
      expect(first.direction, 1);
      expect(first.targetPosition, const Duration(seconds: 40));

      final second = DoubleTapSeekFeedback.next(
        previous: first,
        deltaSeconds: 10,
        currentPosition: const Duration(seconds: 40),
        duration: const Duration(minutes: 5),
      );
      expect(second.offsetLabel, '+20s');
      expect(second.targetPosition, const Duration(seconds: 50));

      final reversed = DoubleTapSeekFeedback.next(
        previous: second,
        deltaSeconds: -15,
        currentPosition: const Duration(seconds: 10),
        duration: const Duration(minutes: 5),
      );
      expect(reversed.offsetLabel, '-15s');
      expect(reversed.direction, -1);
      expect(reversed.targetPosition, Duration.zero);
    });
  });

  group('3. Two-finger tap tracker thresholds & conflicts', () {
    test('triggers on simultaneous 2-finger tap within <300ms and <20dp', () {
      final tracker = TwoFingerTapTracker();
      expect(
        tracker.handlePointerEvent(
          const PointerDownEvent(
            pointer: 1,
            position: Offset(100, 100),
            timeStamp: Duration(milliseconds: 1000),
          ),
          enabled: true,
        ),
        isFalse,
      );
      expect(
        tracker.handlePointerEvent(
          const PointerDownEvent(
            pointer: 2,
            position: Offset(260, 140),
            timeStamp: Duration(milliseconds: 1030),
          ),
          enabled: true,
        ),
        isFalse,
      );
      expect(tracker.hadMultiTouchInSession, isTrue);
      expect(
        tracker.handlePointerEvent(
          const PointerMoveEvent(
            pointer: 1,
            position: Offset(110, 105), // ~11.2dp < 20dp
            timeStamp: Duration(milliseconds: 1120),
          ),
          enabled: true,
        ),
        isFalse,
      );
      expect(
        tracker.handlePointerEvent(
          const PointerUpEvent(
            pointer: 1,
            position: Offset(110, 105),
            timeStamp: Duration(milliseconds: 1200),
          ),
          enabled: true,
        ),
        isFalse,
      );
      expect(
        tracker.handlePointerEvent(
          const PointerUpEvent(
            pointer: 2,
            position: Offset(265, 142),
            timeStamp: Duration(milliseconds: 1299), // 299ms < 300ms
          ),
          enabled: true,
        ),
        isTrue,
      );
      expect(tracker.hadMultiTouchInSession, isTrue);
    });

    test('does not trigger when switch is OFF', () {
      final tracker = TwoFingerTapTracker();
      tracker.handlePointerEvent(
        const PointerDownEvent(
          pointer: 1,
          position: Offset(100, 100),
          timeStamp: Duration(milliseconds: 100),
        ),
        enabled: false,
      );
      tracker.handlePointerEvent(
        const PointerDownEvent(
          pointer: 2,
          position: Offset(220, 120),
          timeStamp: Duration(milliseconds: 120),
        ),
        enabled: false,
      );
      tracker.handlePointerEvent(
        const PointerUpEvent(
          pointer: 1,
          position: Offset(100, 100),
          timeStamp: Duration(milliseconds: 180),
        ),
        enabled: false,
      );
      final fired = tracker.handlePointerEvent(
        const PointerUpEvent(
          pointer: 2,
          position: Offset(220, 120),
          timeStamp: Duration(milliseconds: 190),
        ),
        enabled: false,
      );
      expect(fired, isFalse);
    });

    test('rejects taps >= 300ms, movement >= 20dp, 3 fingers, and sequential',
        () {
      // Duration >= 300ms
      final slow = TwoFingerTapTracker();
      slow.handlePointerEvent(
        const PointerDownEvent(
          pointer: 1,
          position: Offset(50, 50),
          timeStamp: Duration(milliseconds: 1000),
        ),
        enabled: true,
      );
      slow.handlePointerEvent(
        const PointerDownEvent(
          pointer: 2,
          position: Offset(150, 50),
          timeStamp: Duration(milliseconds: 1010),
        ),
        enabled: true,
      );
      slow.handlePointerEvent(
        const PointerUpEvent(
          pointer: 1,
          position: Offset(50, 50),
          timeStamp: Duration(milliseconds: 1250),
        ),
        enabled: true,
      );
      expect(
        slow.handlePointerEvent(
          const PointerUpEvent(
            pointer: 2,
            position: Offset(150, 50),
            timeStamp: Duration(milliseconds: 1300), // exactly 300ms -> reject
          ),
          enabled: true,
        ),
        isFalse,
      );

      // Movement >= 20dp (even if pointer moves back near origin before lift)
      final moved = TwoFingerTapTracker();
      moved.handlePointerEvent(
        const PointerDownEvent(
          pointer: 1,
          position: Offset(100, 100),
          timeStamp: Duration(milliseconds: 100),
        ),
        enabled: true,
      );
      moved.handlePointerEvent(
        const PointerDownEvent(
          pointer: 2,
          position: Offset(200, 100),
          timeStamp: Duration(milliseconds: 110),
        ),
        enabled: true,
      );
      moved.handlePointerEvent(
        const PointerMoveEvent(
          pointer: 1,
          position: Offset(120, 100), // exactly 20dp -> reject
          timeStamp: Duration(milliseconds: 140),
        ),
        enabled: true,
      );
      moved.handlePointerEvent(
        const PointerUpEvent(
          pointer: 1,
          position: Offset(101, 100),
          timeStamp: Duration(milliseconds: 180),
        ),
        enabled: true,
      );
      expect(
        moved.handlePointerEvent(
          const PointerUpEvent(
            pointer: 2,
            position: Offset(200, 100),
            timeStamp: Duration(milliseconds: 190),
          ),
          enabled: true,
        ),
        isFalse,
      );

      // 3 fingers (reserved for system gestures)
      final threeFingers = TwoFingerTapTracker();
      threeFingers.handlePointerEvent(
        const PointerDownEvent(
          pointer: 1,
          position: Offset(50, 50),
          timeStamp: Duration(milliseconds: 100),
        ),
        enabled: true,
      );
      threeFingers.handlePointerEvent(
        const PointerDownEvent(
          pointer: 2,
          position: Offset(150, 50),
          timeStamp: Duration(milliseconds: 110),
        ),
        enabled: true,
      );
      threeFingers.handlePointerEvent(
        const PointerDownEvent(
          pointer: 3,
          position: Offset(250, 50),
          timeStamp: Duration(milliseconds: 120),
        ),
        enabled: true,
      );
      threeFingers.handlePointerEvent(
        const PointerUpEvent(
          pointer: 1,
          position: Offset(50, 50),
          timeStamp: Duration(milliseconds: 160),
        ),
        enabled: true,
      );
      threeFingers.handlePointerEvent(
        const PointerUpEvent(
          pointer: 2,
          position: Offset(150, 50),
          timeStamp: Duration(milliseconds: 170),
        ),
        enabled: true,
      );
      expect(
        threeFingers.handlePointerEvent(
          const PointerUpEvent(
            pointer: 3,
            position: Offset(250, 50),
            timeStamp: Duration(milliseconds: 180),
          ),
          enabled: true,
        ),
        isFalse,
      );

      // Two sequential single taps (not simultaneous)
      final seq = TwoFingerTapTracker();
      seq.handlePointerEvent(
        const PointerDownEvent(
          pointer: 1,
          position: Offset(50, 50),
          timeStamp: Duration(milliseconds: 100),
        ),
        enabled: true,
      );
      expect(
        seq.handlePointerEvent(
          const PointerUpEvent(
            pointer: 1,
            position: Offset(50, 50),
            timeStamp: Duration(milliseconds: 140),
          ),
          enabled: true,
        ),
        isFalse,
      );
      seq.handlePointerEvent(
        const PointerDownEvent(
          pointer: 2,
          position: Offset(150, 50),
          timeStamp: Duration(milliseconds: 160),
        ),
        enabled: true,
      );
      expect(
        seq.handlePointerEvent(
          const PointerUpEvent(
            pointer: 2,
            position: Offset(150, 50),
            timeStamp: Duration(milliseconds: 200),
          ),
          enabled: true,
        ),
        isFalse,
      );
    });
  });

  group('4. Widget integration (PlayerSeekHud & PlayerGestureDetector)', () {
    testWidgets('PlayerSeekHud displays +10s / -15s feedback override cleanly',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: PlayerSeekHud(
                visible: true,
                currentPosition: Duration(seconds: 70),
                playerPosition: Duration.zero,
                duration: Duration(minutes: 5),
                direction: 1,
                offsetTextOverride: '+10s',
                disableAnimations: true,
              ),
            ),
          ),
        ),
      );
      expect(find.text('+10s'), findsOneWidget);
      expect(find.byIcon(Icons.fast_forward_rounded), findsOneWidget);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: PlayerSeekHud(
                visible: true,
                currentPosition: Duration(seconds: 45),
                playerPosition: Duration.zero,
                duration: Duration(minutes: 5),
                direction: -1,
                offsetTextOverride: '-15s',
                disableAnimations: true,
              ),
            ),
          ),
        ),
      );
      expect(find.text('-15s'), findsOneWidget);
      expect(find.byIcon(Icons.fast_rewind_rounded), findsOneWidget);
    });

    testWidgets(
        'PlayerGestureDetector blocks single-finger drag on 2-finger gesture and keeps isAtEdge cancel',
        (tester) async {
      var seekStartCount = 0;
      var seekUpdateCount = 0;
      var lastCancelled = false;
      var sawCancelPending = false;
      var verticalDragCount = 0;
      var twoFingerTapCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 300,
              child: PlayerGestureDetector(
                onSeekStart: () => seekStartCount++,
                onSeekUpdate: (delta, cancelPending) {
                  seekUpdateCount++;
                  if (cancelPending) sawCancelPending = true;
                },
                onSeekEnd: (cancelled) => lastCancelled = cancelled,
                onVerticalDragUpdate: (_) => verticalDragCount++,
                twoFingerTapEnabled: true,
                onTwoFingerTap: () => twoFingerTapCount++,
              ),
            ),
          ),
        ),
      );

      // 1. Two-finger simultaneous tap triggers screenshot callback and never
      // starts horizontal/vertical single-finger drag.
      final g1 = await tester.startGesture(const Offset(120, 150), pointer: 10);
      await tester.pump(const Duration(milliseconds: 20));
      final g2 = await tester.startGesture(const Offset(260, 150), pointer: 11);
      await tester.pump(const Duration(milliseconds: 40));
      await g1.moveBy(const Offset(6, 0));
      await g2.moveBy(const Offset(-6, 0));
      await tester.pump(const Duration(milliseconds: 40));
      await g1.up();
      await tester.pump(const Duration(milliseconds: 10));
      await g2.up();
      await tester.pump();

      expect(twoFingerTapCount, 1);
      expect(seekStartCount, 0);
      expect(seekUpdateCount, 0);
      expect(verticalDragCount, 0);

      // 2. Two-finger drag (>20dp) neither triggers two-finger tap nor
      // single-finger horizontal/vertical drag.
      final d1 = await tester.startGesture(const Offset(120, 150), pointer: 20);
      final d2 = await tester.startGesture(const Offset(240, 150), pointer: 21);
      await tester.pump(const Duration(milliseconds: 20));
      await d1.moveBy(const Offset(60, 0));
      await d2.moveBy(const Offset(60, 0));
      await tester.pump(const Duration(milliseconds: 40));
      await d1.up();
      await d2.up();
      await tester.pump();

      expect(twoFingerTapCount, 1);
      expect(seekStartCount, 0);
      expect(verticalDragCount, 0);

      // 3. Subsequent single-finger horizontal drag to edge still works and
      // preserves isAtEdge cancelPending/cancelled semantics.
      final drag =
          await tester.startGesture(const Offset(200, 150), pointer: 30);
      await tester.pump(const Duration(milliseconds: 16));
      await drag.moveBy(const Offset(50, 0));
      await tester.pump(const Duration(milliseconds: 16));
      await drag.moveTo(const Offset(405, 150)); // past right edge (400)
      await tester.pump(const Duration(milliseconds: 16));
      await drag.up();
      await tester.pump();

      expect(seekStartCount, 1);
      expect(seekUpdateCount, greaterThan(0));
      expect(sawCancelPending, isTrue);
      expect(lastCancelled, isTrue);

      // 4. Three-finger tap triggers neither two-finger screenshot nor drag.
      final f1 = await tester.startGesture(const Offset(80, 150), pointer: 40);
      final f2 = await tester.startGesture(const Offset(180, 150), pointer: 41);
      final f3 = await tester.startGesture(const Offset(280, 150), pointer: 42);
      await tester.pump(const Duration(milliseconds: 40));
      await f1.up();
      await f2.up();
      await f3.up();
      await tester.pump();
      expect(twoFingerTapCount, 1);
      expect(seekStartCount, 1);
      expect(verticalDragCount, 0);
    });

    testWidgets(
        'PlayerGestureDetector does not trigger onTwoFingerTap when disabled',
        (tester) async {
      var twoFingerTapCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 300,
              child: PlayerGestureDetector(
                onSeekStart: () {},
                onSeekUpdate: (_, _) {},
                onSeekEnd: (_) {},
                twoFingerTapEnabled: false,
                onTwoFingerTap: () => twoFingerTapCount++,
              ),
            ),
          ),
        ),
      );

      final g1 = await tester.startGesture(const Offset(120, 150), pointer: 50);
      final g2 = await tester.startGesture(const Offset(260, 150), pointer: 51);
      await tester.pump(const Duration(milliseconds: 50));
      await g1.up();
      await g2.up();
      await tester.pump();

      expect(twoFingerTapCount, 0);
    });

    testWidgets(
        'PlayerTapGestureLayer stacked under PlayerGestureDetector dispatches center play/pause and side seek',
        (tester) async {
      final actions = <DoubleTapAction>[];
      var seekDragStartCount = 0;
      final twoFingerTracker = TwoFingerTapTracker();
      var nextPointer = 100;

      Future<void> pumpPlayerGestureStack({
        bool isDesktop = false,
        bool isPip = false,
        bool isPanelLocked = false,
        bool doubleTapSeekEnabled = true,
        int doubleTapSeekSeconds = 15,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 500,
                height: 300,
                child: Listener(
                  onPointerDown: (e) =>
                      twoFingerTracker.handlePointerEvent(e, enabled: true),
                  onPointerMove: (e) =>
                      twoFingerTracker.handlePointerEvent(e, enabled: true),
                  onPointerUp: (e) =>
                      twoFingerTracker.handlePointerEvent(e, enabled: true),
                  onPointerCancel: (e) =>
                      twoFingerTracker.handlePointerEvent(e, enabled: true),
                  child: Stack(
                    children: [
                      PlayerTapGestureLayer(
                        isDesktop: isDesktop,
                        isPip: isPip,
                        isPanelLocked: isPanelLocked,
                        doubleTapSeekEnabled: doubleTapSeekEnabled,
                        doubleTapSeekSeconds: doubleTapSeekSeconds,
                        shouldSuppressGesture: () =>
                            twoFingerTracker.hadMultiTouchInSession,
                        onTap: (_) {},
                        onDoubleTapAction: actions.add,
                      ),
                      Positioned.fill(
                        left: 16,
                        top: 25,
                        right: 15,
                        bottom: 15,
                        child: (isDesktop || isPanelLocked)
                            ? const SizedBox.shrink()
                            : PlayerGestureDetector(
                                onSeekStart: () => seekDragStartCount++,
                                onSeekUpdate: (_, _) {},
                                onSeekEnd: (_) {},
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      }

      Future<void> performDoubleTap(
        Offset position, {
        PointerDeviceKind kind = PointerDeviceKind.touch,
      }) async {
        final first = await tester.startGesture(
          position,
          pointer: nextPointer++,
          kind: kind,
        );
        await tester.pump(const Duration(milliseconds: 20));
        await first.up();
        await tester.pump(const Duration(milliseconds: 60));

        final second = await tester.startGesture(
          position,
          pointer: nextPointer++,
          kind: kind,
        );
        await tester.pump(const Duration(milliseconds: 20));
        await second.up();
        await tester.pump(const Duration(milliseconds: 40));
      }

      // 1. 开启 doubleTapSeek 时：中间双击播放/暂停，左右双击按配置秒数快退/快进。
      await pumpPlayerGestureStack(
        doubleTapSeekEnabled: true,
        doubleTapSeekSeconds: 15,
      );
      await performDoubleTap(const Offset(250, 150)); // 50% 中间区
      await performDoubleTap(const Offset(100, 150)); // 20% 左侧区
      await performDoubleTap(const Offset(400, 150)); // 80% 右侧区
      expect(actions, [
        DoubleTapAction.playOrPause,
        DoubleTapAction.seekBackward(15),
        DoubleTapAction.seekForward(15),
      ]);

      // 同层拖拽手势仍正常工作，不与双击层冲突。
      final drag = await tester.startGesture(
        const Offset(250, 150),
        pointer: nextPointer++,
      );
      await tester.pump(const Duration(milliseconds: 16));
      await drag.moveBy(const Offset(60, 0));
      await tester.pump(const Duration(milliseconds: 16));
      await drag.up();
      await tester.pump();
      expect(seekDragStartCount, 1);

      // 2. 关闭 doubleTapSeek 时：左/中/右任意区域双击均退回播放/暂停。
      actions.clear();
      await pumpPlayerGestureStack(
        doubleTapSeekEnabled: false,
        doubleTapSeekSeconds: 15,
      );
      await performDoubleTap(const Offset(100, 150));
      await performDoubleTap(const Offset(250, 150));
      await performDoubleTap(const Offset(400, 150));
      expect(actions, [
        DoubleTapAction.playOrPause,
        DoubleTapAction.playOrPause,
        DoubleTapAction.playOrPause,
      ]);

      // 3. 面板锁定时不触发任何双击动作。
      actions.clear();
      await pumpPlayerGestureStack(
        isPanelLocked: true,
        doubleTapSeekEnabled: true,
      );
      await performDoubleTap(const Offset(250, 150));
      await performDoubleTap(const Offset(100, 150));
      expect(actions, isEmpty);

      // 4. 画中画模式下触屏左右双击不触发快进快退，退回播放/暂停。
      actions.clear();
      await pumpPlayerGestureStack(
        isPip: true,
        doubleTapSeekEnabled: true,
        doubleTapSeekSeconds: 15,
      );
      await performDoubleTap(const Offset(100, 150));
      await performDoubleTap(const Offset(400, 150));
      expect(actions, [
        DoubleTapAction.playOrPause,
        DoubleTapAction.playOrPause,
      ]);

      // 5. 桌面鼠标分支双击始终切换全屏，不误触快进或播放/暂停。
      actions.clear();
      await pumpPlayerGestureStack(
        isDesktop: true,
        doubleTapSeekEnabled: true,
        doubleTapSeekSeconds: 15,
      );
      await performDoubleTap(
        const Offset(100, 150),
        kind: PointerDeviceKind.mouse,
      );
      await performDoubleTap(
        const Offset(250, 150),
        kind: PointerDeviceKind.mouse,
      );
      expect(actions, [
        DoubleTapAction.toggleFullscreen,
        DoubleTapAction.toggleFullscreen,
      ]);
    });
  });

  group('5. PlayerSettingsPage gesture settings persistence', () {
    late Directory tempDir;
    late PathProviderPlatform originalPaths;

    setUpAll(() async {
      tempDir = await Directory.systemTemp.createTemp('kazumi_gestures_test_');
      originalPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _TestPathProvider(tempDir.path);
      Hive.init(tempDir.path);
      await GStorage.init();
    });

    Future<void> invokeRealIoAndWait(
      WidgetTester tester,
      void Function() action, {
      required bool Function() isDone,
      Duration timeout = const Duration(seconds: 5),
    }) async {
      await tester.runAsync(() async {
        action();
      });
      final deadline = DateTime.now().add(timeout);
      while (true) {
        await tester.pump();
        if (isDone()) {
          break;
        }
        if (DateTime.now().isAfter(deadline)) {
          fail('Timed out after $timeout waiting for real Hive IO to complete');
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.pumpAndSettle();
    }

    tearDownAll(() async {
      await Hive.close();
      PathProviderPlatform.instance = originalPaths;
      for (var attempt = 0; attempt < 5; attempt++) {
        if (!await tempDir.exists()) break;
        try {
          await tempDir.delete(recursive: true);
          break;
        } on FileSystemException {
          if (attempt == 4) rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    });

    testWidgets(
        'renders gesture toggles OFF by default, step 10s, and persists changes',
        (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(const MaterialApp(home: PlayerSettingsPage()));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('双指点击截图'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('双击左右快进快退'), findsOneWidget);
      expect(find.text('双击快进步长'), findsOneWidget);
      expect(find.text('双指点击截图'), findsOneWidget);

      // Step tile starts disabled at 10 秒 while doubleTapSeek is OFF.
      final stepTileFinder = find.ancestor(
        of: find.text('双击快进步长'),
        matching: find.byType(SettingsTile<dynamic>),
      );
      expect(
        find.descendant(of: stepTileFinder, matching: find.text('10 秒')),
        findsOneWidget,
      );
      final stepTileBefore =
          tester.widget<SettingsTile<dynamic>>(stepTileFinder);
      expect(stepTileBefore.enabled, isFalse);

      // Enable doubleTapSeek switch.
      final doubleTapTile = find.ancestor(
        of: find.text('双击左右快进快退'),
        matching: find.byType(SettingsTile<dynamic>),
      );
      final doubleTapSwitch = tester.widget<Switch>(
        find.descendant(of: doubleTapTile, matching: find.byType(Switch)),
      );
      expect(doubleTapSwitch.value, isFalse);

      await invokeRealIoAndWait(
        tester,
        () => doubleTapSwitch.onChanged!(true),
        isDone: () {
          final currentTile = tester.widget<SettingsTile<dynamic>>(
            find.ancestor(
              of: find.text('双击快进步长'),
              matching: find.byType(SettingsTile<dynamic>),
            ),
          );
          return GStorage.getSetting(SettingsKeys.doubleTapSeek) == true &&
              currentTile.enabled;
        },
      );
      expect(GStorage.getSetting(SettingsKeys.doubleTapSeek), isTrue);

      // Open the range sheet from the enabled tile and select 15 秒 preset.
      await tester.ensureVisible(find.text('双击快进步长'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('双击快进步长'));
      await tester.pumpAndSettle();
      expect(find.text('双击快进步长与区域'), findsOneWidget);

      await invokeRealIoAndWait(
        tester,
        () {
          final chip = tester.widget<ChoiceChip>(
            find.byKey(const Key('double_tap_seek_preset_15')),
          );
          chip.onSelected!(true);
        },
        isDone: () =>
            GStorage.getSetting(SettingsKeys.doubleTapSeekSeconds) == 15,
      );
      expect(GStorage.getSetting(SettingsKeys.doubleTapSeekSeconds), 15);
      expect(find.text('双击左侧 ← 15s / 双击右侧 → 15s'), findsOneWidget);

      // Close sheet and verify summary reflects 15 秒.
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: stepTileFinder, matching: find.text('15 秒')),
        findsOneWidget,
      );

      // Toggle twoFingerTapScreenshot ON then back OFF.
      final twoFingerTile = find.ancestor(
        of: find.text('双指点击截图'),
        matching: find.byType(SettingsTile<dynamic>),
      );
      final twoFingerSwitch = tester.widget<Switch>(
        find.descendant(of: twoFingerTile, matching: find.byType(Switch)),
      );
      expect(twoFingerSwitch.value, isFalse);
      await invokeRealIoAndWait(
        tester,
        () => twoFingerSwitch.onChanged!(true),
        isDone: () {
          final currentSwitch = tester.widget<Switch>(
            find.descendant(of: twoFingerTile, matching: find.byType(Switch)),
          );
          return GStorage.getSetting(SettingsKeys.twoFingerTapScreenshot) ==
                  true &&
              currentSwitch.value;
        },
      );
      expect(GStorage.getSetting(SettingsKeys.twoFingerTapScreenshot), isTrue);
    });
  });
}
