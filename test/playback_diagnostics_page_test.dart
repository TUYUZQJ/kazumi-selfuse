import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/pages/settings/playback_diagnostics_page.dart';
import 'package:kazumi/services/perf/frame_timing_monitor.dart';
import 'package:kazumi/services/perf/mpv_playback_metrics.dart';

FrameTiming _frame(double totalMs) {
  final totalUs = (totalMs * 1000).round();
  const rasterUs = 1000;
  final rasterStart = totalUs - rasterUs;
  const buildUs = 1500;
  final buildFinish = rasterStart - 100;
  return FrameTiming(
    vsyncStart: 0,
    buildStart: buildFinish - buildUs,
    buildFinish: buildFinish,
    rasterStart: rasterStart,
    rasterFinish: totalUs,
    rasterFinishWallTime: totalUs,
  );
}

// The page renders inside the settings pane in the app; the scope keeps
// SysAppBar (which needs Hive-backed settings) out of the widget test.
Widget _app(Widget child) => MaterialApp(
      home: SettingsPaneScope(
        embedded: true,
        showBackButton: false,
        onBack: () {},
        child: child,
      ),
    );

void main() {
  testWidgets('shows Flutter frame numbers and N/A when no player is active', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(480, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final monitor = FrameTimingMonitor()
      ..addTimings([_frame(20), _frame(5), _frame(30)]);

    await tester.pumpWidget(
      _app(
        PlaybackDiagnosticsPage(
          monitor: monitor,
          metricsReader: MpvPlaybackMetricsReader(playerResolver: () => null),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('播放诊断'), findsWidgets);
    expect(find.text('Flutter 帧耗时'), findsOneWidget);
    expect(find.text('3 帧'), findsWidgets);
    expect(find.text('2 帧'), findsOneWidget);
    expect(find.textContaining('占比 66.67%'), findsOneWidget);
    // No player attached: every mpv row renders N/A.
    expect(find.text('N/A'), findsWidgets);

    // Dispose cancels the polling timers.
    await tester.pumpWidget(_app(const SizedBox.shrink()));
  });

  testWidgets('renders mpv counters when a property source answers', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(480, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final reader = MpvPlaybackMetricsReader(
      propertyFetcher: (name) async {
        switch (name) {
          case MpvPlaybackMetricsReader.frameDropCountProperty:
            return '123';
          case MpvPlaybackMetricsReader.decoderFrameDropCountProperty:
            return '0';
          case MpvPlaybackMetricsReader.mistimedFrameCountProperty:
            return '4';
          case MpvPlaybackMetricsReader.demuxerCacheDurationProperty:
            return '1.5';
          default:
            return null;
        }
      },
    );

    await tester.pumpWidget(
      _app(
        PlaybackDiagnosticsPage(
          monitor: FrameTimingMonitor(),
          metricsReader: reader,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('123'), findsOneWidget);
    expect(find.text('1.50 s'), findsOneWidget);
    expect(find.text('已连接'), findsOneWidget);

    await tester.pumpWidget(_app(const SizedBox.shrink()));
  });
}
