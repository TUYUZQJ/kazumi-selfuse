import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/services/perf/frame_timing_monitor.dart';
import 'package:kazumi/services/perf/mpv_playback_metrics.dart';

/// Live frame-timing and mpv playback counters, used to tell an UI-side stutter
/// apart from a decode/network-side one.
///
/// Flutter numbers are collected only while this page is mounted
/// ([FrameTimingMonitor.start] on init, [FrameTimingMonitor.stop] on dispose);
/// mpv properties are polled from the currently attached player and shown as
/// `N/A` when there is none.
class PlaybackDiagnosticsPage extends StatefulWidget {
  const PlaybackDiagnosticsPage({
    super.key,
    this.monitor,
    this.metricsReader,
    this.refreshInterval = const Duration(milliseconds: 500),
    this.mpvRefreshInterval = const Duration(seconds: 1),
  });

  /// Injectable for tests; defaults to a fresh monitor owned by this page.
  final FrameTimingMonitor? monitor;

  /// Injectable for tests; defaults to reading the active player.
  final MpvPlaybackMetricsReader? metricsReader;

  /// UI repaint cadence for the Flutter-side numbers.
  final Duration refreshInterval;

  /// mpv reads are native round trips, so they run slower than the repaint.
  final Duration mpvRefreshInterval;

  @override
  State<PlaybackDiagnosticsPage> createState() =>
      _PlaybackDiagnosticsPageState();
}

class _PlaybackDiagnosticsPageState extends State<PlaybackDiagnosticsPage> {
  late final FrameTimingMonitor _monitor;
  late final MpvPlaybackMetricsReader _reader;

  Timer? _refreshTimer;
  Timer? _mpvTimer;
  MpvPlaybackMetrics _mpv = MpvPlaybackMetrics.unknown;
  bool _readingMpv = false;

  @override
  void initState() {
    super.initState();
    _monitor = widget.monitor ?? FrameTimingMonitor();
    _reader = widget.metricsReader ?? const MpvPlaybackMetricsReader();
    _monitor.start();
    _refreshTimer = Timer.periodic(widget.refreshInterval, (_) => _repaint());
    _mpvTimer = Timer.periodic(widget.mpvRefreshInterval, (_) => _pollMpv());
    unawaited(_pollMpv());
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _mpvTimer?.cancel();
    _refreshTimer = null;
    _mpvTimer = null;
    // Stop collecting once nobody is looking; the counters stay readable.
    _monitor.stop();
    super.dispose();
  }

  void _repaint() {
    if (!mounted) {
      return;
    }
    setState(() {});
  }

  Future<void> _pollMpv() async {
    if (_readingMpv) {
      return;
    }
    _readingMpv = true;
    try {
      final metrics = await _reader.read();
      if (!mounted) {
        return;
      }
      setState(() => _mpv = metrics);
    } catch (_) {
      // The reader already guards each property; never surface a failure here.
      if (mounted) {
        setState(() => _mpv = MpvPlaybackMetrics.unknown);
      }
    } finally {
      _readingMpv = false;
    }
  }

  static String _intValue(int? value) =>
      value == null ? 'N/A' : value.toString();

  static String _durationValue(double? seconds) {
    if (seconds == null) {
      return 'N/A';
    }
    return '${seconds.toStringAsFixed(seconds >= 10 ? 0 : 2)} s';
  }

  static String _ms(double value) => '${value.toStringAsFixed(1)} ms';

  String get _mpvSource => _mpv.playerAttached
      ? (_mpv.hasValues ? '已连接当前播放器' : '播放器未就绪或属性不可用')
      : '当前没有播放器（未播放时正常）';

  @override
  Widget build(BuildContext context) {
    final snapshot = _monitor.snapshot();
    return SettingsDetailScaffold(
      title: const Text('播放诊断'),
      body: SettingsList(
        sections: [
          SettingsSection(
            title: const Text('Flutter 帧耗时'),
            tiles: [
              SettingsTile(
                leading: Icons.monitor_heart_outlined,
                title: const Text('采集状态'),
                description: Text(_monitor.isRunning ? '仅在本页打开时采集' : '已停止采集'),
                value: Text('${snapshot.totalFrames} 帧'),
              ),
              SettingsTile(
                leading: Icons.speed_rounded,
                title: const Text('超过 16.7 ms 的帧'),
                description: Text(
                  snapshot.hasSamples
                      ? '占比 ${snapshot.slowFramePercent.toStringAsFixed(2)}%（目标 < 2%）'
                      : '还没有采到帧',
                ),
                value: Text('${snapshot.slowFrames} 帧'),
              ),
              SettingsTile(
                leading: Icons.memory_rounded,
                title: const Text('最大 build / raster'),
                description: const Text(
                  'build 慢 = Dart 侧构图或逻辑重；raster 慢 = 绘制/图层重',
                ),
                value: Text(
                  '${_ms(snapshot.maxBuildMs)} / ${_ms(snapshot.maxRasterMs)}',
                ),
              ),
              SettingsTile(
                leading: Icons.timeline_rounded,
                title: Text('最近 ${snapshot.windowFrames} 帧滑动平均'),
                description: const Text(
                  '60 Hz 设备单帧预算约 16.7 ms，120 Hz 约 8.3 ms',
                ),
                value: Text(_ms(snapshot.windowAverageMs)),
              ),
              SettingsTile(
                leading: Icons.restart_alt_rounded,
                title: const Text('重置统计'),
                description: const Text('清零累计值与滑动窗口，继续采集'),
                trailing: const Icon(Icons.refresh_rounded),
                onPressed: (_) {
                  _monitor.reset();
                  setState(() {});
                },
              ),
            ],
          ),
          SettingsSection(
            title: const Text('播放器（mpv）'),
            tiles: [
              SettingsTile(
                leading: Icons.videocam_outlined,
                title: const Text('数据来源'),
                description: Text(_mpvSource),
                value: Text(_mpv.playerAttached ? '已连接' : 'N/A'),
              ),
              SettingsTile(
                leading: Icons.layers_clear_rounded,
                title: const Text('frame-drop-count'),
                description: const Text('解码完成后被丢弃的帧（渲染/输出跟不上）'),
                value: Text(_intValue(_mpv.frameDropCount)),
              ),
              SettingsTile(
                leading: Icons.memory_outlined,
                title: const Text('decoder-frame-drop-count'),
                description: const Text('解码器来不及解码而丢的帧'),
                value: Text(_intValue(_mpv.decoderFrameDropCount)),
              ),
              SettingsTile(
                leading: Icons.timer_outlined,
                title: const Text('mistimed-frame-count'),
                description: const Text('比预定时间早/晚显示的帧'),
                value: Text(_intValue(_mpv.mistimedFrameCount)),
              ),
              SettingsTile(
                leading: Icons.download_for_offline_outlined,
                title: const Text('demuxer-cache-duration'),
                description: const Text('demuxer 已缓冲到播放头之后多久的媒体'),
                value: Text(_durationValue(_mpv.demuxerCacheDuration)),
              ),
            ],
          ),
          SettingsSection(
            title: const Text('怎么判断'),
            tiles: const [
              SettingsTile(
                leading: Icons.help_outline_rounded,
                title: Text('三句话判读'),
                description: Text(
                  '① Flutter 超帧占比高、且最大 raster 明显大于最大 build → 绘制/图层问题（弹幕层、封面网格、模糊效果）。\n'
                  '② decoder-frame-drop-count 持续增长 → 解码瓶颈（切软/硬解、降分辨率）；'
                  'frame-drop-count 增长而解码丢弃为 0 → 渲染输出跟不上。\n'
                  '③ demuxer-cache-duration 反复掉到 0 附近并伴随 mistimed-frame-count 增长 → 网络/带宽不足；'
                  '两组数字都不涨却仍觉得卡 → 是重建次数或输入延迟，不是帧丢弃。',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
