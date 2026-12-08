import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/roads/road_module.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/pages/history/history_controller.dart';
import 'package:kazumi/pages/player/player_controller.dart';
import 'package:kazumi/pages/player/player_gesture_detector.dart';
import 'package:kazumi/pages/player/player_gesture_policy.dart';
import 'package:kazumi/pages/player/player_item_panel.dart';
import 'package:kazumi/pages/player/player_panel_hold.dart';
import 'package:kazumi/pages/player/player_settings_sheet.dart';
import 'package:kazumi/pages/video/video_controller.dart';
import 'package:kazumi/pages/video/video_playback_args.dart';
import 'package:kazumi/plugins/plugins.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/repositories/danmaku_source_memory_repository.dart';
import 'package:kazumi/repositories/download_repository.dart';
import 'package:kazumi/repositories/history_repository.dart';
import 'package:kazumi/repositories/playback_memory_repository.dart';
import 'package:kazumi/services/download/download_manager.dart';
import 'package:kazumi/services/jellyfin/jellyfin_playback_reporter.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/player/audio_controller.dart';
import 'package:kazumi/services/shaders/shader_asset_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/audio_boost.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;

  @override
  Future<String?> getTemporaryPath() async => path;
}

class _TestControllers {
  _TestControllers({required bool localFileMode}) {
    final historyRepo = HistoryRepository();
    final historyController = HistoryController(historyRepo);
    final downloadRepo = DownloadRepository();
    final downloadManager = DownloadManager();
    final downloadController = DownloadController(
      downloadRepo,
      downloadManager,
      PluginsController(),
    );
    final jellyfinService = JellyfinService();
    final jellyfinReporter = JellyfinPlaybackReporter(jellyfinService);

    videoPageController = VideoPageController(
      historyController,
      downloadRepo,
      downloadManager,
      jellyfinService,
      jellyfinReporter,
    );
    if (localFileMode) {
      videoPageController.applyPlaybackArgs(
        const LocalFileVideoPlaybackArgs(
          uri: 'file:///tmp/demo.mp4',
          title: '测试本地视频',
          filePath: '/tmp/demo.mp4',
        ),
      );
    } else {
      videoPageController.applyPlaybackArgs(
        OnlineVideoPlaybackArgs(
          bangumiItem: BangumiItem(
            id: 42,
            type: 2,
            name: 'Test Anime',
            nameCn: '测试番剧',
            summary: '',
            airDate: '2026-01-01',
            airWeekday: 1,
            rank: 1,
            images: const {},
            tags: const [],
            alias: const [],
            ratingScore: 8.5,
            votes: 100,
            votesCount: const [],
            info: '',
          ),
          plugin: Plugin.fromTemplate(),
          title: '测试番剧',
          src: 'https://example.com/ep1',
          roads: [
            Road(
              name: '线路 1',
              data: const ['https://example.com/ep1'],
              identifier: const ['第 1 话'],
            ),
          ],
        ),
      );
    }

    playerController = PlayerController(
      ShaderAssetService(),
      downloadController,
      AudioController(),
      PlaybackMemoryRepository(),
      DanmakuSourceMemoryRepository(),
    );
    playerController.playback.volume = 75;
    playerController.playback.duration = const Duration(minutes: 24);
    playerController.playback.currentPosition = const Duration(minutes: 3);
    playerController.panel.showVideoController = true;
  }

  late final VideoPageController videoPageController;
  late final PlayerController playerController;

  void dispose() {
    playerController.dispose();
    videoPageController.dispose();
  }
}

class _PanelHarness extends StatefulWidget {
  const _PanelHarness({
    required this.playerController,
    required this.videoPageController,
    this.fillsWindow = true,
    this.onTrackSubtitleSheetOpened,
    this.onDanmakuSwitchOpened,
    this.onVideoInfoOpened,
    this.onSyncPlayOpened,
    this.onExternalSubtitlePicked,
    this.onSpeedSelected,
    this.onDecodeModeSelected,
  });

  final PlayerController playerController;
  final VideoPageController videoPageController;
  final bool fillsWindow;
  final VoidCallback? onTrackSubtitleSheetOpened;
  final VoidCallback? onDanmakuSwitchOpened;
  final VoidCallback? onVideoInfoOpened;
  final VoidCallback? onSyncPlayOpened;
  final VoidCallback? onExternalSubtitlePicked;
  final ValueChanged<double>? onSpeedSelected;
  final VoidCallback? onDecodeModeSelected;

  @override
  State<_PanelHarness> createState() => _PanelHarnessState();
}

class _PanelHarnessState extends State<_PanelHarness>
    with SingleTickerProviderStateMixin {
  late final AnimationController _visibilityController = AnimationController(
    vsync: this,
    value: 1.0,
    duration: Duration.zero,
  );
  final FocusNode _keyboardFocus = FocusNode();

  @override
  void dispose() {
    _visibilityController.dispose();
    _keyboardFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: PlayerItemPanel(
        playerController: widget.playerController,
        videoPageController: widget.videoPageController,
        fillsWindow: widget.fillsWindow,
        onBackPressed: () {},
        setPlaybackSpeed: (speed) async {
          widget.playerController.playback.playerSpeed = speed;
          widget.onSpeedSelected?.call(speed);
        },
        showDanmakuSwitch: () => widget.onDanmakuSwitchOpened?.call(),
        handleFullscreen: () {},
        enterAndroidPictureInPicture: () async {},
        handleScreenShot: () {},
        showScreenshotCandidates: () {},
        onNextEpisode: () {},
        handleProgressBarDragStart: () {},
        handleProgressBarDragEnd: (_) {},
        handleSuperResolutionChange: (mode) async {
          widget.playerController.playback.superResolutionMode = mode;
        },
        handleDecodeModeChange: (_) async {
          widget.onDecodeModeSelected?.call();
        },
        handleJellyfinTranscodeQualityChange: (_) async {},
        panelVisibilityController: _visibilityController,
        keyboardFocus: _keyboardFocus,
        acquirePlayerPanelHold: () => PlayerPanelHold(onRelease: () {}),
        onMenuVisibilityChanged: (_) {},
        handleDanmaku: () {},
        skipOP: () {},
        showVideoInfo: () => widget.onVideoInfoOpened?.call(),
        showSyncPlayPanel: () => widget.onSyncPlayOpened?.call(),
        pauseForTimedShutdown: () {},
        showTrackSubtitleSheet: ({int initialTabIndex = 0}) {
          widget.onTrackSubtitleSheetOpened?.call();
        },
        pickExternalSubtitle: () async {
          widget.onExternalSubtitlePicked?.call();
        },
        disableAnimations: true,
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late PathProviderPlatform originalPaths;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('kazumi_player_ui_test_');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPathProvider(tempDir.path);
    Hive.init(tempDir.path);
    await GStorage.init();
  });

  Future<void> resetSettings() async {
    await GStorage.putSetting(SettingsKeys.audioBoostMode, 'off');
    await GStorage.putSetting(SettingsKeys.audioBoostDb, 6.0);
    await GStorage.putSetting(SettingsKeys.brightnessVolumeGesture, true);
    await GStorage.putSetting(SettingsKeys.doubleTapSeek, false);
    await GStorage.putSetting(SettingsKeys.doubleTapSeekSeconds, 10);
    await GStorage.putSetting(SettingsKeys.doubleTapSeekSideZoneRatio, 0.4);
    await GStorage.putSetting(SettingsKeys.twoFingerTapScreenshot, false);
    await GStorage.flushSettings();
  }

  /// 在真实异步区轮询等待 Hive 写盘与控件异步保存完成，彻底消除固定毫秒 sleep 导致的并发抖动。
  ///
  /// 注意：必须先 `pump()` 一次把 `setState(() => _saving = true)` 刷入 Widget 树，
  /// 再判定 `predicate()`，避免读到点击前的旧帧状态而提前放行。
  Future<void> waitUntilCondition(
    WidgetTester tester,
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 5),
    required String description,
  }) async {
    final stopwatch = Stopwatch()..start();
    await tester.pump();
    while (!predicate()) {
      if (stopwatch.elapsed >= timeout) {
        fail('Timed out after ${timeout.inMilliseconds}ms waiting for: $description');
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<void> flushSettingsOnRootZone(WidgetTester tester) async {
    var done = false;
    final op = Zone.root
        .run(() => GStorage.flushSettings())
        .whenComplete(() => done = true);
    await waitUntilCondition(
      tester,
      () => done,
      description: 'GStorage.flushSettings() on Zone.root',
    );
    await op;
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

  group('1. 播放页精简与收纳入口可达性', () {
    testWidgets('宽屏常驻区精简，音量/设置/字幕音轨全部在 2 次点击内可达', (tester) async {
      await tester.runAsync(resetSettings);
      tester.view.physicalSize = const Size(1000, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var trackSheetCount = 0;
      var videoInfoCount = 0;
      var decodeChangedCount = 0;

      final controllers = _TestControllers(localFileMode: true);
      addTearDown(controllers.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: _PanelHarness(
            playerController: controllers.playerController,
            videoPageController: controllers.videoPageController,
            onTrackSubtitleSheetOpened: () => trackSheetCount++,
            onVideoInfoOpened: () => videoInfoCount++,
            onDecodeModeSelected: () => decodeChangedCount++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 宽屏常驻区：音量、倍速、单一音轨与字幕、设置入口可见；不再常驻独立音轨/视频比例/解码按钮，也无独立音量增强开关。
      expect(find.byKey(const Key('player_volume_button')), findsOneWidget);
      expect(find.byKey(const Key('player_speed_button')), findsOneWidget);
      expect(
        find.byKey(const Key('player_track_subtitle_button')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('player_settings_button')), findsOneWidget);
      expect(find.byIcon(Icons.audiotrack_rounded), findsNothing);
      expect(find.byIcon(Icons.aspect_ratio_rounded), findsNothing);
      expect(find.text('音量增强'), findsNothing);

      // 1 次点击进入音轨与字幕。
      await tester.tap(find.byKey(const Key('player_track_subtitle_button')));
      await tester.pump();
      expect(trackSheetCount, 1);

      // 1 次点击打开播放设置面板 → 第 2 次点击触发解码切换与视频详情。
      await tester.tap(find.byKey(const Key('player_settings_button')));
      await tester.pumpAndSettle();

      expect(find.text('播放设置'), findsOneWidget);
      expect(find.text('播放控制'), findsOneWidget);
      expect(find.text('手势设置'), findsOneWidget);
      expect(find.byKey(const Key('player_settings_action_tracks')), findsOneWidget);
      expect(
        find.byKey(const Key('player_settings_action_external_subtitle')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('player_settings_action_volume')), findsOneWidget);

      final playbackScrollable = find.descendant(
        of: find.byKey(const PageStorageKey('player-settings-playback')),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.byKey(const Key('player_decode_mode_software')),
        200,
        scrollable: playbackScrollable,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('player_decode_mode_software')));
      await tester.pump();
      expect(decodeChangedCount, 1);

      await tester.scrollUntilVisible(
        find.byKey(const Key('player_settings_action_video_info')),
        -200,
        scrollable: playbackScrollable,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('player_settings_action_video_info')));
      await tester.pumpAndSettle();
      expect(videoInfoCount, 1);
    });

    testWidgets('紧凑竖屏常驻倍速与音量按钮，不拥挤且核心入口可达', (tester) async {
      await tester.runAsync(resetSettings);
      tester.view.physicalSize = const Size(380, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var trackSheetCount = 0;
      final controllers = _TestControllers(localFileMode: true);
      addTearDown(controllers.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: _PanelHarness(
            playerController: controllers.playerController,
            videoPageController: controllers.videoPageController,
            onTrackSubtitleSheetOpened: () => trackSheetCount++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 竖屏顶栏保留音量与设置入口，底栏保留倍速入口，无冗余字幕重复按钮。
      expect(find.byKey(const Key('player_volume_button')), findsOneWidget);
      expect(find.byKey(const Key('player_speed_button')), findsOneWidget);
      expect(find.byKey(const Key('player_settings_button')), findsOneWidget);
      expect(find.byIcon(Icons.subtitles_rounded), findsNothing);

      // 2 次点击从设置面板直达音轨与字幕。
      await tester.tap(find.byKey(const Key('player_settings_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('player_settings_action_tracks')));
      await tester.pumpAndSettle();
      expect(trackSheetCount, 1);
    });

    testWidgets('番剧上下文设置面板包含弹幕设置、弹幕切换、一起看与超分辨率入口', (tester) async {
      tester.view.physicalSize = const Size(960, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controllers = _TestControllers(localFileMode: false);
      addTearDown(controllers.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlayerSettingsSheet(
              playerController: controllers.playerController,
              videoPageController: controllers.videoPageController,
              setPlaybackSpeed: (_) async {},
              handleSuperResolutionChange: (_) async {},
              handleDecodeModeChange: (_) async {},
              handleJellyfinTranscodeQualityChange: (_) async {},
              pauseForTimedShutdown: () {},
              hasPipAction: true,
              hasCastAction: true,
              hasExternalPlayerAction: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('player_settings_action_danmaku_settings')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('player_settings_action_danmaku_switch')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('player_settings_action_syncplay')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('player_settings_action_pip')),
        findsOneWidget,
      );
      final playbackScrollable = find.descendant(
        of: find.byKey(const PageStorageKey('player-settings-playback')),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.byKey(const Key('player_super_resolution_efficiency')),
        200,
        scrollable: playbackScrollable,
      );
      expect(
        find.byKey(const Key('player_super_resolution_efficiency')),
        findsOneWidget,
      );
    });
  });

  group('2. 音量增强收纳到音量控件并持久化', () {
    testWidgets('点音量图标弹出音量与增强面板，选择档位持久化并显示状态角标', (tester) async {
      await tester.runAsync(resetSettings);
      tester.view.physicalSize = const Size(960, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controllers = _TestControllers(localFileMode: true);
      addTearDown(controllers.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: _PanelHarness(
            playerController: controllers.playerController,
            videoPageController: controllers.videoPageController,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 默认关闭时不显示增强角标。
      expect(find.byKey(const Key('player_volume_boost_badge')), findsNothing);

      // 点击音量图标打开音量面板。
      await tester.tap(find.byKey(const Key('player_volume_button')));
      await tester.pumpAndSettle();

      expect(find.text('音量与音量增强'), findsOneWidget);
      expect(find.byKey(const Key('player_volume_slider')), findsOneWidget);
      expect(find.byKey(const Key('player_audio_boost_light')), findsOneWidget);

      // 选择「轻度增强」并验证持久化（等待 Hive 写盘与 _saving 态解除，避免高负载下固定 sleep 竞态）。
      await tester.runAsync(() async {
        final chip = tester.widget<ChoiceChip>(
          find.byKey(const Key('player_audio_boost_light')),
        );
        expect(chip.onSelected, isNotNull);
        chip.onSelected!(true);
      });
      await waitUntilCondition(
        tester,
        () {
          if (resolveAudioBoostMode() != AudioBoostMode.light) return false;
          final customFinder = find.byKey(const Key('player_audio_boost_custom'));
          if (customFinder.evaluate().isEmpty) return false;
          return tester.widget<ChoiceChip>(customFinder).onSelected != null;
        },
        description: 'audioBoostMode persisted as light and saving completed',
      );
      expect(resolveAudioBoostMode(), AudioBoostMode.light);

      // 切换到「自定义增益」，出现 dB 滑块并持久化。
      await tester.runAsync(() async {
        final chip = tester.widget<ChoiceChip>(
          find.byKey(const Key('player_audio_boost_custom')),
        );
        expect(chip.onSelected, isNotNull);
        chip.onSelected!(true);
      });
      await waitUntilCondition(
        tester,
        () {
          if (resolveAudioBoostMode() != AudioBoostMode.custom) return false;
          final sliderFinder = find.byKey(const Key('player_audio_boost_db_slider'));
          if (sliderFinder.evaluate().isEmpty) return false;
          return tester.widget<Slider>(sliderFinder).onChanged != null;
        },
        description: 'audioBoostMode persisted as custom and db slider interactive',
      );
      expect(find.byKey(const Key('player_audio_boost_db_slider')), findsOneWidget);

      await tester.runAsync(() async {
        final slider = tester.widget<Slider>(
          find.byKey(const Key('player_audio_boost_db_slider')),
        );
        expect(slider.onChanged, isNotNull);
        slider.onChanged!(9.0);
        slider.onChangeEnd!(9.0);
      });
      await waitUntilCondition(
        tester,
        () {
          if (resolveAudioBoostMode() != AudioBoostMode.custom) return false;
          if ((resolveAudioBoostDb() - 9.0).abs() >= 0.01) return false;
          final sliderFinder = find.byKey(const Key('player_audio_boost_db_slider'));
          if (sliderFinder.evaluate().isEmpty) return false;
          return tester.widget<Slider>(sliderFinder).onChanged != null;
        },
        description: 'audioBoostDb persisted as 9.0 and saving completed',
      );
      await flushSettingsOnRootZone(tester);
      expect(resolveAudioBoostMode(), AudioBoostMode.custom);
      expect(resolveAudioBoostDb(), closeTo(9.0, 0.01));

      // 关闭面板后，播放栏音量图标显示增强激活角标。
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('player_volume_boost_badge')), findsOneWidget);
    });
  });

  group('3. 手势设置收纳到播放设置面板（含宽范围步长、侧区比例与重置）', () {
    testWidgets('从播放页进入手势设置修改步长/侧区/非法输入/恢复默认并持久化不丢失', (tester) async {
      await tester.runAsync(resetSettings);
      tester.view.physicalSize = const Size(960, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controllers = _TestControllers(localFileMode: true);
      addTearDown(controllers.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: _PanelHarness(
            playerController: controllers.playerController,
            videoPageController: controllers.videoPageController,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1 次点击打开播放设置，2 次点击切到「手势设置」。
      await tester.tap(find.byKey(const Key('player_settings_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('手势设置'));
      await tester.pumpAndSettle();

      // 开启「双击左右快进快退」。
      final doubleTapSwitch = tester.widget<Switch>(
        find.descendant(
          of: find.byKey(const Key('player_gesture_double_tap_seek_tile')),
          matching: find.byType(Switch),
        ),
      );
      expect(doubleTapSwitch.value, isFalse);
      await tester.runAsync(() async {
        doubleTapSwitch.onChanged!(true);
      });
      await waitUntilCondition(
        tester,
        () => GStorage.getSetting(SettingsKeys.doubleTapSeek) == true,
        description: 'doubleTapSeek persisted as true',
      );
      expect(GStorage.getSetting(SettingsKeys.doubleTapSeek), isTrue);

      // 滚动到范围调节区并测试边界值 2s 与 60s。
      await tester.scrollUntilVisible(
        find.byKey(const Key('double_tap_seek_reset_button')),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();

      Future<void> submitStepText(String text, int expectedSeconds) async {
        await tester.enterText(
          find.byKey(const Key('double_tap_seek_step_input')),
          text,
        );
        await tester.runAsync(() async {
          final field = tester.widget<TextField>(
            find.byKey(const Key('double_tap_seek_step_input')),
          );
          field.onSubmitted!(text);
        });
        await waitUntilCondition(
          tester,
          () =>
              GStorage.getSetting(SettingsKeys.doubleTapSeekSeconds) ==
              expectedSeconds,
          description: 'doubleTapSeekSeconds persisted as $expectedSeconds',
        );
      }

      // 输入边界值 2 秒。
      await submitStepText('2', 2);
      expect(GStorage.getSetting(SettingsKeys.doubleTapSeekSeconds), 2);
      expect(find.text('双击左侧 ← 2s / 双击右侧 → 2s'), findsOneWidget);

      // 输入边界值 60 秒。
      await submitStepText('60', 60);
      expect(GStorage.getSetting(SettingsKeys.doubleTapSeekSeconds), 60);
      expect(find.text('双击左侧 ← 60s / 双击右侧 → 60s'), findsOneWidget);

      // 非法输入（0 / 负数 / 超大值 / 空）均回退到默认 10 秒。
      for (final invalid in const ['0', '-5', '999', '']) {
        await submitStepText(invalid, 10);
        expect(GStorage.getSetting(SettingsKeys.doubleTapSeekSeconds), 10);
        expect(find.text('双击左侧 ← 10s / 双击右侧 → 10s'), findsOneWidget);
      }

      // 通过步长滑块设为 24 秒、侧区滑块设为 35%。
      await tester.runAsync(() async {
        final stepSlider = tester.widget<Slider>(
          find.byKey(const Key('double_tap_seek_step_slider')),
        );
        stepSlider.onChanged!(24.0);
        stepSlider.onChangeEnd!(24.0);
        final ratioSlider = tester.widget<Slider>(
          find.byKey(const Key('double_tap_seek_ratio_slider')),
        );
        ratioSlider.onChanged!(35.0);
        ratioSlider.onChangeEnd!(35.0);
      });
      await waitUntilCondition(
        tester,
        () =>
            GStorage.getSetting(SettingsKeys.doubleTapSeekSeconds) == 24 &&
            (GStorage.getSetting(SettingsKeys.doubleTapSeekSideZoneRatio) - 0.35)
                    .abs() <
                0.001,
        description: 'doubleTapSeek sliders persisted (24s, 35%)',
      );
      expect(GStorage.getSetting(SettingsKeys.doubleTapSeekSeconds), 24);
      expect(
        GStorage.getSetting(SettingsKeys.doubleTapSeekSideZoneRatio),
        closeTo(0.35, 0.001),
      );
      expect(find.text('双击左侧 ← 24s / 双击右侧 → 24s'), findsOneWidget);

      // 关闭并重新打开，验证设置不丢失。
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('player_settings_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('手势设置'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('double_tap_seek_reset_button')),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      expect(find.text('双击左侧 ← 24s / 双击右侧 → 24s'), findsOneWidget);
      expect(find.text('35%'), findsOneWidget);

      // 一键恢复默认 → 步长回到 10s，侧区回到 40%。
      await tester.runAsync(() async {
        final resetButton = tester.widget<TextButton>(
          find.byKey(const Key('double_tap_seek_reset_button')),
        );
        resetButton.onPressed!();
      });
      await waitUntilCondition(
        tester,
        () =>
            GStorage.getSetting(SettingsKeys.doubleTapSeekSeconds) == 10 &&
            (GStorage.getSetting(SettingsKeys.doubleTapSeekSideZoneRatio) - 0.40)
                    .abs() <
                0.001,
        description: 'doubleTapSeek reset to defaults (10s, 40%)',
      );
      await flushSettingsOnRootZone(tester);
      expect(GStorage.getSetting(SettingsKeys.doubleTapSeekSeconds), 10);
      expect(
        GStorage.getSetting(SettingsKeys.doubleTapSeekSideZoneRatio),
        closeTo(0.40, 0.001),
      );
      expect(find.text('双击左侧 ← 10s / 双击右侧 → 10s'), findsOneWidget);
    });
  });

  group('4. 自定义侧区与步长下的既有手势回归测试', () {
    testWidgets('PlayerTapGestureLayer 按自定义侧区比例与 2s/60s 步长分发，且不与锁屏/滑动冲突',
        (tester) async {
      final actions = <DoubleTapAction>[];
      var longPressCount = 0;
      var seekStartCount = 0;
      var nextPointer = 200;

      Future<void> pumpLayer({
        required int stepSeconds,
        required double sideZoneRatio,
        bool isPanelLocked = false,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 500,
                height: 300,
                child: Stack(
                  children: [
                    PlayerTapGestureLayer(
                      isDesktop: false,
                      isPip: false,
                      isPanelLocked: isPanelLocked,
                      doubleTapSeekEnabled: true,
                      doubleTapSeekSeconds: stepSeconds,
                      sideZoneRatio: sideZoneRatio,
                      onTap: (_) {},
                      onDoubleTapAction: actions.add,
                      onLongPressStart: (_) => longPressCount++,
                    ),
                    if (!isPanelLocked)
                      Positioned.fill(
                        left: 16,
                        top: 25,
                        right: 15,
                        bottom: 15,
                        child: PlayerGestureDetector(
                          onSeekStart: () => seekStartCount++,
                          onSeekUpdate: (_, _) {},
                          onSeekEnd: (_) {},
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      }

      Future<void> doubleTapAt(Offset pos) async {
        final g1 = await tester.startGesture(
          pos,
          pointer: nextPointer++,
          kind: PointerDeviceKind.touch,
        );
        await tester.pump(const Duration(milliseconds: 20));
        await g1.up();
        await tester.pump(const Duration(milliseconds: 50));

        final g2 = await tester.startGesture(
          pos,
          pointer: nextPointer++,
          kind: PointerDeviceKind.touch,
        );
        await tester.pump(const Duration(milliseconds: 20));
        await g2.up();
        await tester.pump(const Duration(milliseconds: 40));
      }

      // 侧区 30%（0..150 左，150..350 中，350..500 右），步长 60s。
      await pumpLayer(stepSeconds: 60, sideZoneRatio: 0.30);
      await doubleTapAt(const Offset(100, 150)); // 20% -> 左退 60s
      await doubleTapAt(const Offset(180, 150)); // 36% -> 中区播放/暂停
      await doubleTapAt(const Offset(420, 150)); // 84% -> 右进 60s
      expect(actions, [
        DoubleTapAction.seekBackward(60),
        DoubleTapAction.playOrPause,
        DoubleTapAction.seekForward(60),
      ]);

      // 侧区 45%（0..225 左），步长 2s。
      actions.clear();
      await pumpLayer(stepSeconds: 2, sideZoneRatio: 0.45);
      await doubleTapAt(const Offset(200, 150)); // 40% -> 左退 2s
      await doubleTapAt(const Offset(250, 150)); // 50% -> 中区播放/暂停
      expect(actions, [
        DoubleTapAction.seekBackward(2),
        DoubleTapAction.playOrPause,
      ]);

      // 横向拖拽仍正常。
      final drag = await tester.startGesture(
        const Offset(250, 150),
        pointer: nextPointer++,
      );
      await tester.pump(const Duration(milliseconds: 16));
      await drag.moveBy(const Offset(80, 0));
      await tester.pump(const Duration(milliseconds: 16));
      await drag.up();
      await tester.pump();
      expect(seekStartCount, 1);

      // 锁屏状态下拦截双击与长按。
      actions.clear();
      await pumpLayer(stepSeconds: 10, sideZoneRatio: 0.40, isPanelLocked: true);
      await doubleTapAt(const Offset(100, 150));
      expect(actions, isEmpty);
      expect(longPressCount, 0);
    });
  });

  group('5. 竖屏/横屏切换时面板状态正确（不残留、不错位）', () {
    testWidgets('打开设置弹层后切换竖屏与横屏不溢出、自适应尺寸且点外部正常关闭', (tester) async {
      await tester.runAsync(resetSettings);
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controllers = _TestControllers(localFileMode: true);
      addTearDown(controllers.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: _PanelHarness(
            playerController: controllers.playerController,
            videoPageController: controllers.videoPageController,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 竖屏打开播放设置面板。
      await tester.tap(find.byKey(const Key('player_settings_button')));
      await tester.pumpAndSettle();
      expect(find.text('播放设置'), findsOneWidget);

      // 旋转到横屏 900x420：面板动态重算宽度与高度，无溢出。
      tester.view.physicalSize = const Size(900, 420);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('播放设置'), findsOneWidget);
      final sheetRect = tester.getRect(find.byType(TabBarView));
      expect(sheetRect.width, lessThanOrEqualTo(640.0));
      expect(sheetRect.bottom, lessThanOrEqualTo(420.0));

      // 点击顶部外部遮罩区域关闭面板。
      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();
      expect(find.text('播放设置'), findsNothing);

      // 切回竖屏，控件状态完整且无残留。
      tester.view.physicalSize = const Size(400, 800);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('player_volume_button')), findsOneWidget);
      expect(find.byKey(const Key('player_speed_button')), findsOneWidget);
      expect(find.byKey(const Key('player_settings_button')), findsOneWidget);
    });

    testWidgets('360dp 窄竖屏长片(>=1h)+大字号不溢出，桌面画中画保留一键退出，禁用态重置按钮不可点',
        (tester) async {
      await tester.runAsync(() async {
        await resetSettings();
        await GStorage.putSetting(SettingsKeys.doubleTapSeek, false);
        await GStorage.putSetting(SettingsKeys.doubleTapSeekSeconds, 25);
        await GStorage.putSetting(SettingsKeys.doubleTapSeekSideZoneRatio, 0.35);
      });

      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controllers = _TestControllers(localFileMode: true);
      controllers.playerController.playback.duration =
          const Duration(hours: 2, minutes: 15, seconds: 30);
      controllers.playerController.playback.currentPosition =
          const Duration(hours: 1, minutes: 23, seconds: 45);
      controllers.videoPageController.isPip = true;
      addTearDown(controllers.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 720),
              textScaler: TextScaler.linear(1.5),
            ),
            child: _PanelHarness(
              playerController: controllers.playerController,
              videoPageController: controllers.videoPageController,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // 桌面测试环境下 PiP 状态应展示一键退出画中画按钮。
      expect(find.byKey(const Key('player_exit_pip_button')), findsOneWidget);

      // 打开播放设置 → 手势设置，双击快进关闭时「恢复默认」按钮应禁用。
      await tester.tap(find.byKey(const Key('player_settings_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('手势设置'));
      await tester.pumpAndSettle();
      final gestureScrollable = find
          .descendant(
            of: find.byKey(const PageStorageKey('player-settings-gestures')),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.byKey(const Key('double_tap_seek_reset_button')),
        200,
        scrollable: gestureScrollable,
      );
      await tester.pumpAndSettle();
      final resetBtn = tester.widget<TextButton>(
        find.byKey(const Key('double_tap_seek_reset_button')),
      );
      expect(resetBtn.onPressed, isNull);
    });

    testWidgets(
        '手势设置输入框未点完成直接切换Tab或关闭弹层不抛 locked-tree 异常且落盘保存；横屏软键盘弹起无溢出',
        (tester) async {
      await tester.runAsync(() async {
        await resetSettings();
        await GStorage.putSetting(SettingsKeys.doubleTapSeek, true);
        await GStorage.putSetting(SettingsKeys.doubleTapSeekSeconds, 10);
      });

      // 先在横屏手机尺寸（854x393）打开播放设置并定位步长输入框，再模拟软键盘弹起（bottom=240）。
      tester.view.physicalSize = const Size(854, 393);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controllers = _TestControllers(localFileMode: true);
      addTearDown(controllers.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: _PanelHarness(
            playerController: controllers.playerController,
            videoPageController: controllers.videoPageController,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('player_settings_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('手势设置'));
      await tester.pumpAndSettle();

      final gestureScrollable = find
          .descendant(
            of: find.byKey(const PageStorageKey('player-settings-gestures')),
            matching: find.byType(Scrollable),
          )
          .first;
      final inputFinder =
          find.byKey(const Key('double_tap_seek_step_input'));
      await tester.scrollUntilVisible(
        inputFinder,
        120,
        scrollable: gestureScrollable,
      );
      await tester.pumpAndSettle();

      // 弹起软键盘（854x393, bottom=240）：不得触发 RenderFlex 溢出，且输入框保持挂载可输入。
      tester.view.viewInsets = const FakeViewPadding(bottom: 240);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(inputFinder, findsOneWidget);

      await tester.enterText(inputFinder, '27');
      await tester.pump();

      // 收起键盘并直接关闭弹层（不点键盘完成），触发 DoubleTapSeekRangeControls.dispose()。
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      // 等待 post-frame 持久化完成，并把 Hive ReadWriteSync 锁重新绑定回 Zone.root。
      var rootDone = false;
      final rootOp = Zone.root
          .run(() => GStorage.flushSettings())
          .whenComplete(() => rootDone = true);
      final stopwatch = Stopwatch()..start();
      while (!rootDone && stopwatch.elapsed < const Duration(seconds: 5)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await rootOp;

      expect(tester.takeException(), isNull);
      expect(GStorage.getSetting(SettingsKeys.doubleTapSeekSeconds), 27);
    });

    test('audioBoost 键值纳入 SettingsKeys.all，NaN 增益安全回退，resolveDoubleTapAction 规范化非法侧区比例',
        () async {
      expect(SettingsKeys.all, contains(SettingsKeys.audioBoostMode));
      expect(SettingsKeys.all, contains(SettingsKeys.audioBoostDb));
      expect(audioBoostFilterFor(AudioBoostMode.custom, double.nan), '');

      await GStorage.putSetting(SettingsKeys.audioBoostDb, double.nan);
      expect(resolveAudioBoostDb(), 0.0);
      await GStorage.putSetting(SettingsKeys.audioBoostDb, 0.0);

      // 非法/NaN/越界 sideZoneRatio 统一回退默认 0.40。
      expect(
        resolveDoubleTapAction(
          isDesktop: false,
          isPip: false,
          isPanelLocked: false,
          pointerKind: PointerDeviceKind.touch,
          doubleTapSeekEnabled: true,
          doubleTapSeekSeconds: 10,
          localDx: 100,
          viewportWidth: 1000,
          sideZoneRatio: double.nan,
        ),
        DoubleTapAction.seekBackward(10),
      );
      expect(
        resolveDoubleTapAction(
          isDesktop: false,
          isPip: false,
          isPanelLocked: false,
          pointerKind: PointerDeviceKind.touch,
          doubleTapSeekEnabled: true,
          doubleTapSeekSeconds: 10,
          localDx: 480,
          viewportWidth: 1000,
          sideZoneRatio: 0.50,
        ),
        DoubleTapAction.playOrPause,
      );
      // 0.32 浮点边界：dx=680/1000 应准确落在 center 而非 right。
      expect(
        resolveDoubleTapSeekZone(
          localDx: 680,
          viewportWidth: 1000,
          sideZoneRatio: 0.32,
        ),
        DoubleTapSeekZone.center,
      );
    });
  });
}
