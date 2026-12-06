import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_mobx/flutter_mobx.dart';

import 'package:kazumi/bean/dialog/adaptive_bottom_sheet.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/dialog/material_bottom_sheet.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/bean/widget/connected_tabs.dart';
import 'package:kazumi/bean/widget/content_section.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/pages/player/controller/player_aspect_ratio.dart';
import 'package:kazumi/pages/player/controller/player_decode_mode.dart';
import 'package:kazumi/pages/player/controller/player_super_resolution.dart';
import 'package:kazumi/pages/player/player_controller.dart';
import 'package:kazumi/pages/player/player_gesture_controls.dart';
import 'package:kazumi/pages/player/player_gesture_policy.dart';
import 'package:kazumi/pages/video/video_controller.dart';
import 'package:kazumi/services/player/timed_shutdown_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/audio_boost.dart';
import 'package:kazumi/utils/constants.dart';
import 'package:kazumi/utils/device.dart';

/// 播放页二级设置面板关闭后的后续动作，避免双层弹窗叠加。
enum _PlayerSettingsAction {
  trackSubtitle,
  externalSubtitle,
  volumeSheet,
  danmakuSettings,
  danmakuSwitch,
  syncPlay,
  videoInfo,
  pip,
  castVideo,
  externalPlayer,
  customTimer,
}

/// 打开播放页统一「播放设置」二级面板（包含「播放控制」与「手势设置」两页）。
///
/// 将视频比例、超分辨率、解码方式、转码档位、定时关闭、常用工具与全部手势设置
/// 集中收纳于此面板，确保播放页常驻区清爽且任意功能在最多两次点击内直达。
Future<void> showPlayerSettingsSheet({
  required BuildContext context,
  required PlayerController playerController,
  required VideoPageController videoPageController,
  required Future<void> Function(double) setPlaybackSpeed,
  required Future<void> Function(SuperResolutionMode)
      handleSuperResolutionChange,
  required Future<void> Function(PlayerDecodeMode) handleDecodeModeChange,
  required Future<void> Function(JellyfinTranscodeQuality)
      handleJellyfinTranscodeQualityChange,
  required VoidCallback showTrackSubtitleSheet,
  required Future<void> Function() pickExternalSubtitle,
  required VoidCallback showDanmakuSettings,
  required VoidCallback showDanmakuSwitch,
  required VoidCallback showVideoInfo,
  required VoidCallback showSyncPlayPanel,
  required VoidCallback openVolumeSheet,
  required VoidCallback pauseForTimedShutdown,
  VoidCallback? onEnterPip,
  VoidCallback? onCastVideo,
  VoidCallback? onLaunchExternalPlayer,
  int initialTabIndex = 0,
}) async {
  final action = await showAdaptiveBottomSheet<_PlayerSettingsAction>(
    context: context,
    builder: (context) => PlayerSettingsSheet(
      playerController: playerController,
      videoPageController: videoPageController,
      setPlaybackSpeed: setPlaybackSpeed,
      handleSuperResolutionChange: handleSuperResolutionChange,
      handleDecodeModeChange: handleDecodeModeChange,
      handleJellyfinTranscodeQualityChange:
          handleJellyfinTranscodeQualityChange,
      pauseForTimedShutdown: pauseForTimedShutdown,
      hasPipAction: onEnterPip != null,
      hasCastAction: onCastVideo != null,
      hasExternalPlayerAction: onLaunchExternalPlayer != null,
      initialTabIndex: initialTabIndex.clamp(0, 1),
    ),
  );
  if (action == null || !context.mounted) {
    return;
  }
  switch (action) {
    case _PlayerSettingsAction.trackSubtitle:
      showTrackSubtitleSheet();
      break;
    case _PlayerSettingsAction.externalSubtitle:
      unawaited(pickExternalSubtitle());
      break;
    case _PlayerSettingsAction.volumeSheet:
      openVolumeSheet();
      break;
    case _PlayerSettingsAction.danmakuSettings:
      showDanmakuSettings();
      break;
    case _PlayerSettingsAction.danmakuSwitch:
      showDanmakuSwitch();
      break;
    case _PlayerSettingsAction.syncPlay:
      showSyncPlayPanel();
      break;
    case _PlayerSettingsAction.videoInfo:
      showVideoInfo();
      break;
    case _PlayerSettingsAction.pip:
      onEnterPip?.call();
      break;
    case _PlayerSettingsAction.castVideo:
      onCastVideo?.call();
      break;
    case _PlayerSettingsAction.externalPlayer:
      onLaunchExternalPlayer?.call();
      break;
    case _PlayerSettingsAction.customTimer:
      TimedShutdownService.showCustomTimerDialog(
        onExpired: pauseForTimedShutdown,
      );
      break;
  }
}

class PlayerSettingsSheet extends StatefulWidget {
  const PlayerSettingsSheet({
    super.key,
    required this.playerController,
    required this.videoPageController,
    required this.setPlaybackSpeed,
    required this.handleSuperResolutionChange,
    required this.handleDecodeModeChange,
    required this.handleJellyfinTranscodeQualityChange,
    required this.pauseForTimedShutdown,
    this.hasPipAction = false,
    this.hasCastAction = false,
    this.hasExternalPlayerAction = false,
    this.initialTabIndex = 0,
  });

  final PlayerController playerController;
  final VideoPageController videoPageController;
  final Future<void> Function(double) setPlaybackSpeed;
  final Future<void> Function(SuperResolutionMode) handleSuperResolutionChange;
  final Future<void> Function(PlayerDecodeMode) handleDecodeModeChange;
  final Future<void> Function(JellyfinTranscodeQuality)
      handleJellyfinTranscodeQualityChange;
  final VoidCallback pauseForTimedShutdown;
  final bool hasPipAction;
  final bool hasCastAction;
  final bool hasExternalPlayerAction;
  final int initialTabIndex;

  @override
  State<PlayerSettingsSheet> createState() => _PlayerSettingsSheetState();
}

class _PlayerSettingsSheetState extends State<PlayerSettingsSheet> {
  late bool _brightnessVolumeGesture;
  late bool _doubleTapSeek;
  late int _doubleTapSeekSeconds;
  late double _doubleTapSeekSideZoneRatio;
  late bool _twoFingerTapScreenshot;

  @override
  void initState() {
    super.initState();
    _loadGestureSettings();
  }

  void _loadGestureSettings() {
    _brightnessVolumeGesture =
        GStorage.tryGetSetting(SettingsKeys.brightnessVolumeGesture);
    _doubleTapSeek = GStorage.tryGetSetting(SettingsKeys.doubleTapSeek);
    _doubleTapSeekSeconds = normalizeDoubleTapSeekSeconds(
      GStorage.tryGetSetting(SettingsKeys.doubleTapSeekSeconds),
    );
    _doubleTapSeekSideZoneRatio = normalizeDoubleTapSeekSideZoneRatio(
      GStorage.tryGetSetting(SettingsKeys.doubleTapSeekSideZoneRatio),
    );
    _twoFingerTapScreenshot =
        GStorage.tryGetSetting(SettingsKeys.twoFingerTapScreenshot);
  }

  Future<void> _putSetting<T>(SettingKey<T> key, T value) async {
    if (!GStorage.isSettingReady) {
      return;
    }
    await GStorage.putSetting<T>(key, value);
  }

  Future<void> _resetDoubleTapSeekParams() async {
    setState(() {
      _doubleTapSeekSeconds = defaultDoubleTapSeekSeconds;
      _doubleTapSeekSideZoneRatio = defaultDoubleTapSeekSideZoneRatio;
    });
    await Future.wait([
      _putSetting<int>(
        SettingsKeys.doubleTapSeekSeconds,
        defaultDoubleTapSeekSeconds,
      ),
      _putSetting<double>(
        SettingsKeys.doubleTapSeekSideZoneRatio,
        defaultDoubleTapSeekSideZoneRatio,
      ),
    ]);
    KazumiDialog.showToast(
      message:
          '已恢复默认（步长 $defaultDoubleTapSeekSeconds 秒，侧区 ${(defaultDoubleTapSeekSideZoneRatio * 100).round()}%）',
    );
  }

  void _closeWithAction(_PlayerSettingsAction action) {
    Navigator.of(context).pop(action);
  }

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).height < 600;
    return DefaultTabController(
      length: 2,
      initialIndex: widget.initialTabIndex,
      child: LayoutBuilder(
        builder: (context, constraints) {
          const minSheetHeight = 260.0;
          final viewportHeight = constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : minSheetHeight;
          final needsOuterScroll = viewportHeight < minSheetHeight;
          // 保持子树结构恒定，避免横屏弹起软键盘时重挂载 TabBarView 导致输入框失焦。
          return SingleChildScrollView(
            physics: needsOuterScroll
                ? const ClampingScrollPhysics()
                : const NeverScrollableScrollPhysics(),
            child: SizedBox(
              height: needsOuterScroll ? minSheetHeight : viewportHeight,
              child: Column(
                children: [
                  MaterialBottomSheetHeader(
                    title: '播放设置',
                    compact: compact,
                    onClose: () => Navigator.of(context).pop(),
                  ),
                  ConnectedTabs(
                    padding: compact
                        ? const EdgeInsets.fromLTRB(24, 0, 24, 8)
                        : materialBottomSheetTabsPadding,
                    labels: const ['播放控制', '手势设置'],
                  ),
                  Expanded(
                    child: TabBarView(
                      children: [
                        _buildPlaybackControlTab(context),
                        _buildGestureSettingsTab(context),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildPlaybackControlTab(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final hasBangumi = widget.videoPageController.hasBangumiContext;
    final supportsDanmaku = widget.videoPageController.supportsDanmaku;
    final boostMode = resolveAudioBoostMode();
    final volumeBoostSummary = boostMode == AudioBoostMode.off
        ? '音量与增强'
        : '音量 · ${boostMode.label}';

    return ListView(
      key: const PageStorageKey('player-settings-playback'),
      padding: materialBottomSheetContentPadding,
      children: [
        ContentSection(
          title: '快捷工具',
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ActionChip(
                key: const Key('player_settings_action_tracks'),
                avatar: const Icon(Icons.subtitles_rounded, size: 18),
                label: const Text('音轨与字幕'),
                onPressed: () =>
                    _closeWithAction(_PlayerSettingsAction.trackSubtitle),
              ),
              ActionChip(
                key: const Key('player_settings_action_external_subtitle'),
                avatar: const Icon(Icons.file_open_rounded, size: 18),
                label: const Text('加载外挂字幕'),
                onPressed: () =>
                    _closeWithAction(_PlayerSettingsAction.externalSubtitle),
              ),
              ActionChip(
                key: const Key('player_settings_action_volume'),
                avatar: const Icon(Icons.volume_up_rounded, size: 18),
                label: Text(volumeBoostSummary),
                onPressed: () =>
                    _closeWithAction(_PlayerSettingsAction.volumeSheet),
              ),
              if (widget.hasPipAction)
                ActionChip(
                  key: const Key('player_settings_action_pip'),
                  avatar:
                      const Icon(Icons.picture_in_picture_alt_rounded, size: 18),
                  label: Text(
                    widget.videoPageController.isPip ? '退出画中画' : '画中画',
                  ),
                  onPressed: () => _closeWithAction(_PlayerSettingsAction.pip),
                ),
              if (supportsDanmaku) ...[
                ActionChip(
                  key: const Key('player_settings_action_danmaku_settings'),
                  avatar: const Icon(Icons.tune_rounded, size: 18),
                  label: const Text('弹幕设置'),
                  onPressed: () =>
                      _closeWithAction(_PlayerSettingsAction.danmakuSettings),
                ),
                ActionChip(
                  key: const Key('player_settings_action_danmaku_switch'),
                  avatar: const Icon(Icons.subtitles_outlined, size: 18),
                  label: const Text('弹幕切换'),
                  onPressed: () =>
                      _closeWithAction(_PlayerSettingsAction.danmakuSwitch),
                ),
              ],
              if (hasBangumi)
                ActionChip(
                  key: const Key('player_settings_action_syncplay'),
                  avatar: const Icon(Icons.groups_rounded, size: 18),
                  label: const Text('一起看'),
                  onPressed: () =>
                      _closeWithAction(_PlayerSettingsAction.syncPlay),
                ),
              if (widget.hasCastAction)
                ActionChip(
                  key: const Key('player_settings_action_cast'),
                  avatar: const Icon(Icons.cast_rounded, size: 18),
                  label: const Text('远程投屏'),
                  onPressed: () =>
                      _closeWithAction(_PlayerSettingsAction.castVideo),
                ),
              if (widget.hasExternalPlayerAction)
                ActionChip(
                  key: const Key('player_settings_action_external_player'),
                  avatar: const Icon(Icons.open_in_new_rounded, size: 18),
                  label: const Text('外部播放'),
                  onPressed: () =>
                      _closeWithAction(_PlayerSettingsAction.externalPlayer),
                ),
              ActionChip(
                key: const Key('player_settings_action_video_info'),
                avatar: const Icon(Icons.info_outline_rounded, size: 18),
                label: const Text('视频详情'),
                onPressed: () =>
                    _closeWithAction(_PlayerSettingsAction.videoInfo),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        ContentSection(
          title: '倍速与画面',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('倍速', style: theme.textTheme.labelLarge),
              const SizedBox(height: 8),
              Observer(
                builder: (context) {
                  final currentSpeed =
                      widget.playerController.playback.playerSpeed;
                  return Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final speed in defaultPlaySpeedList)
                        ChoiceChip(
                          label: Text('${speed}x'),
                          selected: currentSpeed == speed,
                          onSelected: (selected) {
                            if (selected) {
                              unawaited(widget.setPlaybackSpeed(speed));
                            }
                          },
                        ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 14),
              Text('视频比例', style: theme.textTheme.labelLarge),
              const SizedBox(height: 8),
              Observer(
                builder: (context) {
                  final currentRatio =
                      widget.playerController.panel.aspectRatioMode;
                  return Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final mode in PlayerAspectRatio.values)
                        ChoiceChip(
                          key: Key('player_aspect_ratio_${mode.name}'),
                          label: Text(mode.label),
                          selected: currentRatio == mode,
                          onSelected: (selected) {
                            if (selected) {
                              widget.playerController.panel.aspectRatioMode =
                                  mode;
                            }
                          },
                        ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 14),
              if (hasBangumi) ...[
                Text('超分辨率', style: theme.textTheme.labelLarge),
                const SizedBox(height: 8),
                Observer(
                  builder: (context) {
                    final currentSr =
                        widget.playerController.playback.superResolutionMode;
                    return Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        for (final mode in SuperResolutionMode.values)
                          ChoiceChip(
                            key: Key('player_super_resolution_${mode.name}'),
                            label: Text(mode.label),
                            selected: currentSr == mode,
                            onSelected: (selected) {
                              if (selected) {
                                unawaited(
                                  widget.handleSuperResolutionChange(mode),
                                );
                              }
                            },
                          ),
                      ],
                    );
                  },
                ),
              ] else ...[
                ValueListenableBuilder<JellyfinTranscodeState>(
                  valueListenable:
                      widget.videoPageController.jellyfinTranscodeState,
                  builder: (context, transcodeState, _) {
                    final showTranscode =
                        widget.videoPageController.isJellyfinMode &&
                            transcodeState.isTranscoding;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (showTranscode) ...[
                          Text(
                            transcodeState.switching
                                ? '转码档位（切换中…）'
                                : '转码档位',
                            style: theme.textTheme.labelLarge,
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              for (final tier
                                  in JellyfinTranscodeQuality.values)
                                ChoiceChip(
                                  label: Text(tier.label),
                                  selected: tier == transcodeState.quality,
                                  onSelected: transcodeState.switching
                                      ? null
                                      : (selected) {
                                          if (selected) {
                                            unawaited(
                                              widget
                                                  .handleJellyfinTranscodeQualityChange(
                                                tier,
                                              ),
                                            );
                                          }
                                        },
                                ),
                            ],
                          ),
                          const SizedBox(height: 14),
                        ],
                        ValueListenableBuilder<PlayerDecodeState>(
                          valueListenable:
                              widget.playerController.playback.decodeState,
                          builder: (context, decodeState, _) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  decodeState.switching ? '解码方式（切换中…）' : '解码方式',
                                  style: theme.textTheme.labelLarge,
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: [
                                    for (final mode in PlayerDecodeMode.values)
                                      ChoiceChip(
                                        key: Key(
                                          'player_decode_mode_${mode.name}',
                                        ),
                                        label: Text(mode.label),
                                        selected: mode == decodeState.mode,
                                        onSelected: decodeState.switching
                                            ? null
                                            : (selected) {
                                                if (selected) {
                                                  unawaited(
                                                    widget
                                                        .handleDecodeModeChange(
                                                      mode,
                                                    ),
                                                  );
                                                }
                                              },
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  '当前解码器：${decodeState.actualDecoderLabel}',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      ],
                    );
                  },
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        ValueListenableBuilder<int>(
          valueListenable: TimedShutdownService().remainingSecondsNotifier,
          builder: (context, remainingSeconds, _) {
            final isActive = TimedShutdownService().isActive;
            final setMinutes = TimedShutdownService().setMinutes;
            return ContentSection(
              title: '定时关闭',
              description: remainingSeconds > 0
                  ? '剩余 ${TimedShutdownService().formatRemainingTime()}'
                  : '到期后自动暂停播放',
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    label: const Text('不开启'),
                    selected: !isActive,
                    onSelected: (selected) {
                      if (selected) {
                        TimedShutdownService().cancel();
                      }
                    },
                  ),
                  for (final minutes in const [15, 30, 60])
                    ChoiceChip(
                      label: Text('$minutes 分钟'),
                      selected: setMinutes == minutes,
                      onSelected: (selected) {
                        if (selected) {
                          TimedShutdownService().start(
                            minutes,
                            onExpired: widget.pauseForTimedShutdown,
                          );
                          KazumiDialog.showToast(
                            message:
                                '已设置 ${TimedShutdownService().formatMinutesToDisplay(minutes)} 后定时关闭',
                          );
                        }
                      },
                    ),
                  ActionChip(
                    label: const Text('自定义'),
                    onPressed: () =>
                        _closeWithAction(_PlayerSettingsAction.customTimer),
                  ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildGestureSettingsTab(BuildContext context) {
    return ListView(
      key: const PageStorageKey('player-settings-gestures'),
      padding: materialBottomSheetContentPadding,
      children: [
        ContentSection.group(
          title: '触控手势开关',
          children: [
            if (!isDesktop())
              SettingsTile.switchTile(
                key: const Key('player_gesture_brightness_volume_tile'),
                leading: Icons.swipe_vertical_rounded,
                title: const Text('滑动手势'),
                description: const Text('触屏竖向滑动左侧调亮度、右侧调音量'),
                initialValue: _brightnessVolumeGesture,
                onToggle: (value) async {
                  final next = value ?? !_brightnessVolumeGesture;
                  setState(() => _brightnessVolumeGesture = next);
                  await _putSetting<bool>(
                    SettingsKeys.brightnessVolumeGesture,
                    next,
                  );
                },
              ),
            SettingsTile.switchTile(
              key: const Key('player_gesture_double_tap_seek_tile'),
              leading: Icons.fast_forward_rounded,
              title: const Text('双击左右快进快退'),
              description: const Text('触屏双击左/右区快退或快进，中间区保持播放/暂停'),
              initialValue: _doubleTapSeek,
              onToggle: (value) async {
                final next = value ?? !_doubleTapSeek;
                setState(() => _doubleTapSeek = next);
                await _putSetting<bool>(SettingsKeys.doubleTapSeek, next);
              },
            ),
            SettingsTile.switchTile(
              key: const Key('player_gesture_two_finger_screenshot_tile'),
              leading: Icons.screenshot_rounded,
              title: const Text('双指点击截图'),
              description: const Text('两指同时轻点画面快速截图（面板锁定时仍生效）'),
              initialValue: _twoFingerTapScreenshot,
              onToggle: (value) async {
                final next = value ?? !_twoFingerTapScreenshot;
                setState(() => _twoFingerTapScreenshot = next);
                await _putSetting<bool>(
                  SettingsKeys.twoFingerTapScreenshot,
                  next,
                );
              },
            ),
          ],
        ),
        const SizedBox(height: 16),
        ContentSection(
          title: '双击快进范围与步长',
          child: DoubleTapSeekRangeControls(
            enabled: _doubleTapSeek,
            stepSeconds: _doubleTapSeekSeconds,
            sideZoneRatio: _doubleTapSeekSideZoneRatio,
            onStepChanged: (seconds) {
              unawaited(
                _putSetting<int>(SettingsKeys.doubleTapSeekSeconds, seconds),
              );
              if (mounted) {
                setState(() => _doubleTapSeekSeconds = seconds);
              }
            },
            onSideZoneRatioChanged: (ratio) {
              unawaited(
                _putSetting<double>(
                  SettingsKeys.doubleTapSeekSideZoneRatio,
                  ratio,
                ),
              );
              if (mounted) {
                setState(() => _doubleTapSeekSideZoneRatio = ratio);
              }
            },
            onReset: () => unawaited(_resetDoubleTapSeekParams()),
          ),
        ),
      ],
    );
  }
}
