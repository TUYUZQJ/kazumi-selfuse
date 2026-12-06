import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FilteringTextInputFormatter;
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/dialog/adaptive_bottom_sheet.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/dialog/material_bottom_sheet.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/settings/settings_dropdown_tile.dart';
import 'package:kazumi/bean/widget/split_list_row.dart';
import 'package:kazumi/pages/player/controller/player_aspect_ratio.dart';
import 'package:kazumi/pages/player/controller/player_audio_preference.dart';
import 'package:kazumi/pages/player/controller/player_subtitle_style.dart';
import 'package:kazumi/pages/player/player_gesture_controls.dart';
import 'package:kazumi/pages/player/player_gesture_policy.dart';
import 'package:kazumi/pages/settings/low_memory_mode_settings.dart';
import 'package:kazumi/utils/constants.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/player/pip_utils.dart';
import 'package:kazumi/services/player/prebuffer_gate.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/utils/device.dart';

class PlayerSettingsPage extends StatefulWidget {
  const PlayerSettingsPage({super.key});

  @override
  State<PlayerSettingsPage> createState() => _PlayerSettingsPageState();
}

class _PlayerSettingsPageState extends State<PlayerSettingsPage> {
  static const double _minPlayerControllerLayerDisappearSeconds = 1;
  static const double _maxPlayerControllerLayerDisappearSeconds = 10;
  static const int _playerControllerLayerDisappearDivisions = 18;

  late double defaultPlaySpeed;
  late double defaultShortcutForwardPlaySpeed;
  late PlayerAspectRatio defaultAspectRatioMode;
  late bool hAenable;
  late bool androidEnableOpenSLES;
  late bool androidAutoEnterPIP;
  late bool playResume;
  late bool showPlayerError;
  late bool privateMode;
  late bool playerDebugMode;
  late bool playerDisableAnimations;
  late bool forceAdBlocker;
  late bool autoPlayNext;
  late bool backgroundPlayback;
  late bool prebufferEnabled;
  late int prebufferSeconds;
  late bool brightnessVolumeGesture;
  late bool doubleTapSeek;
  late int doubleTapSeekSeconds;
  late double doubleTapSeekSideZoneRatio;
  late bool twoFingerTapScreenshot;
  late int playerButtonSkipTime;
  late int playerArrowKeySkipTime;
  late int playerLogLevel;
  late int playerControllerLayerDisappearTime;
  late bool subtitleUseLibass;
  late double subtitleFontScale;
  late double subtitleBottomMarginPortrait;
  late double subtitleBottomMarginLandscape;
  late double subtitleOutlineWidth;
  late bool subtitleShadowEnabled;
  late double subtitleBackgroundOpacity;
  late bool subtitleBold;
  late int subtitleColor;
  late String audioLanguageSummary;

  @override
  void initState() {
    super.initState();
    _loadSettingsFromStorage();
  }

  void _loadSettingsFromStorage() {
    defaultPlaySpeed =
        GStorage.getSetting<double>(SettingsKeys.defaultPlaySpeed);
    defaultShortcutForwardPlaySpeed = GStorage.getSetting<double>(
        SettingsKeys.defaultShortcutForwardPlaySpeed);
    defaultAspectRatioMode = PlayerAspectRatio.fromStorageValue(
      GStorage.getSetting<int>(SettingsKeys.defaultAspectRatioType),
    );
    hAenable = GStorage.getSetting<bool>(SettingsKeys.hAenable);
    androidEnableOpenSLES =
        GStorage.getSetting<bool>(SettingsKeys.androidEnableOpenSLES);
    androidAutoEnterPIP =
        GStorage.getSetting<bool>(SettingsKeys.androidAutoEnterPIP);
    playResume = GStorage.getSetting<bool>(SettingsKeys.playResume);
    privateMode = GStorage.getSetting<bool>(SettingsKeys.privateMode);
    showPlayerError = GStorage.getSetting<bool>(SettingsKeys.showPlayerError);
    playerDebugMode = GStorage.getSetting<bool>(SettingsKeys.playerDebugMode);
    autoPlayNext = GStorage.getSetting<bool>(SettingsKeys.autoPlayNext);
    backgroundPlayback =
        GStorage.getSetting<bool>(SettingsKeys.backgroundPlayback);
    prebufferEnabled =
        GStorage.getSetting<bool>(SettingsKeys.prebufferEnabled);
    prebufferSeconds = GStorage.getSetting<int>(SettingsKeys.prebufferSeconds);
    playerDisableAnimations =
        GStorage.getSetting<bool>(SettingsKeys.playerDisableAnimations);
    forceAdBlocker = GStorage.getSetting<bool>(SettingsKeys.forceAdBlocker);
    playerLogLevel = GStorage.getSetting<int>(SettingsKeys.playerLogLevel);

    brightnessVolumeGesture =
        GStorage.getSetting<bool>(SettingsKeys.brightnessVolumeGesture);
    doubleTapSeek = GStorage.getSetting<bool>(SettingsKeys.doubleTapSeek);
    doubleTapSeekSeconds = normalizeDoubleTapSeekSeconds(
      GStorage.getSetting<int>(SettingsKeys.doubleTapSeekSeconds),
    );
    doubleTapSeekSideZoneRatio = normalizeDoubleTapSeekSideZoneRatio(
      GStorage.getSetting<double>(SettingsKeys.doubleTapSeekSideZoneRatio),
    );
    twoFingerTapScreenshot =
        GStorage.getSetting<bool>(SettingsKeys.twoFingerTapScreenshot);

    playerButtonSkipTime =
        GStorage.getSetting<int>(SettingsKeys.buttonSkipTime);
    playerArrowKeySkipTime =
        GStorage.getSetting<int>(SettingsKeys.arrowKeySkipTime);

    playerControllerLayerDisappearTime = GStorage.getSetting<int>(
        SettingsKeys.playerControllerLayerDisappearTime);

    subtitleUseLibass =
        GStorage.getSetting<bool>(SettingsKeys.subtitleUseLibass);
    subtitleFontScale =
        GStorage.getSetting<double>(SettingsKeys.subtitleFontScale)
            .clamp(
              PlayerSubtitleStyle.minFontScale,
              PlayerSubtitleStyle.maxFontScale,
            )
            .toDouble();
    subtitleBottomMarginPortrait =
        GStorage.getSetting<double>(SettingsKeys.subtitleBottomMarginPortrait)
            .clamp(
              PlayerSubtitleStyle.minBottomMargin,
              PlayerSubtitleStyle.maxBottomMargin,
            )
            .toDouble();
    subtitleBottomMarginLandscape =
        GStorage.getSetting<double>(SettingsKeys.subtitleBottomMarginLandscape)
            .clamp(
              PlayerSubtitleStyle.minBottomMargin,
              PlayerSubtitleStyle.maxBottomMargin,
            )
            .toDouble();
    subtitleOutlineWidth =
        GStorage.getSetting<double>(SettingsKeys.subtitleOutlineWidth)
            .clamp(
              PlayerSubtitleStyle.minOutlineWidth,
              PlayerSubtitleStyle.maxOutlineWidth,
            )
            .toDouble();
    subtitleShadowEnabled =
        GStorage.getSetting<bool>(SettingsKeys.subtitleShadowEnabled);
    subtitleBackgroundOpacity =
        GStorage.getSetting<double>(SettingsKeys.subtitleBackgroundOpacity)
            .clamp(
              PlayerSubtitleStyle.minBackgroundOpacity,
              PlayerSubtitleStyle.maxBackgroundOpacity,
            )
            .toDouble();
    subtitleBold = GStorage.getSetting<bool>(SettingsKeys.subtitleBold);
    subtitleColor = GStorage.getSetting<int>(SettingsKeys.subtitleColor);
    audioLanguageSummary = summarizeAudioSelectionStrategy();
  }

  Future<void> resetPlayerSettings() async {
    final bool shouldReset = await KazumiDialog.show<bool>(
          builder: (context) => AlertDialog(
            title: const Text('恢复默认播放设置'),
            content: const Text('播放设置、硬件解码器、视频渲染器和超分辨率设置将恢复为默认值。'),
            actions: [
              TextButton(
                onPressed: () => KazumiDialog.dismiss(popWith: false),
                child: Text('取消'),
              ),
              TextButton(
                onPressed: () => KazumiDialog.dismiss(popWith: true),
                child: Text('恢复默认'),
              ),
            ],
          ),
        ) ??
        false;
    if (!shouldReset) return;

    await GStorage.resetPlayerSettings();
    if (Platform.isAndroid) {
      await PipUtils.setAndroidAutoEnterPIPEnabled(false);
    }
    if (!mounted) return;
    setState(_loadSettingsFromStorage);
    KazumiDialog.showToast(message: '已恢复默认播放设置');
  }

  void updateDefaultPlaySpeed(double speed) {
    GStorage.putSetting<double>(SettingsKeys.defaultPlaySpeed, speed);
    setState(() {
      defaultPlaySpeed = speed;
    });
  }

  void updateDefaultShortcutForwardPlaySpeed(double speed) {
    GStorage.putSetting<double>(
        SettingsKeys.defaultShortcutForwardPlaySpeed, speed);
    setState(() {
      defaultShortcutForwardPlaySpeed = speed;
    });
  }

  void updatePlayerLogLevel(int level) {
    GStorage.putSetting<int>(SettingsKeys.playerLogLevel, level);
    setState(() {
      playerLogLevel = level;
    });
  }

  void updateDefaultAspectRatioMode(PlayerAspectRatio mode) {
    GStorage.putSetting<int>(
      SettingsKeys.defaultAspectRatioType,
      mode.storageValue,
    );
    setState(() {
      defaultAspectRatioMode = mode;
    });
  }

  Future<void> _selectPrebufferSeconds() async {
    final int? selected = await KazumiDialog.show<int>(
      builder: (context) {
        final colors = Theme.of(context).colorScheme;
        final textTheme = Theme.of(context).textTheme;
        return AlertDialog(
          title: const Text('起播预缓冲时长'),
          scrollable: true,
          content: SizedBox(
            width: 400,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                RadioGroup<int>(
                  groupValue: prebufferSeconds,
                  onChanged: (value) {
                    if (value != null) {
                      KazumiDialog.dismiss(context: context, popWith: value);
                    }
                  },
                  child: SplitListGroup(
                    children: [
                      for (final seconds in PrebufferGate.presets)
                        SettingsTile<int>.radioTile(
                          title: Text(
                            seconds == PrebufferGate.defaultSeconds
                                ? '${formatPrebufferSeconds(seconds)}（推荐）'
                                : formatPrebufferSeconds(seconds),
                          ),
                          radioValue: seconds,
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  '在线及 Jellyfin 视频开播前先缓冲至目标时长再播放，减少开播卡顿；本地视频和低内存模式下自动跳过。',
                  style: textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => KazumiDialog.dismiss(context: context),
              child: const Text('取消'),
            ),
          ],
        );
      },
    );
    if (selected != null && selected != prebufferSeconds) {
      await GStorage.putSetting<int>(SettingsKeys.prebufferSeconds, selected);
      if (!mounted) return;
      setState(() {
        prebufferSeconds = selected;
      });
    }
  }

  Future<void> _openDoubleTapSeekRangeSheet() async {
    await showAdaptiveBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            final compact = MediaQuery.sizeOf(sheetContext).height < 600;
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                MaterialBottomSheetHeader(
                  title: '双击快进步长与区域',
                  compact: compact,
                  onClose: () => Navigator.of(sheetContext).pop(),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    padding: materialBottomSheetContentPadding,
                    child: DoubleTapSeekRangeControls(
                      enabled: doubleTapSeek,
                      stepSeconds: doubleTapSeekSeconds,
                      sideZoneRatio: doubleTapSeekSideZoneRatio,
                      onStepChanged: (seconds) async {
                        final normalized =
                            normalizeDoubleTapSeekSeconds(seconds);
                        final putFuture = GStorage.putSetting<int>(
                          SettingsKeys.doubleTapSeekSeconds,
                          normalized,
                        );
                        if (mounted) {
                          setState(() => doubleTapSeekSeconds = normalized);
                        }
                        if (sheetContext.mounted) {
                          setSheetState(() {});
                        }
                        await putFuture;
                      },
                      onSideZoneRatioChanged: (ratio) async {
                        final normalized =
                            normalizeDoubleTapSeekSideZoneRatio(ratio);
                        final putFuture = GStorage.putSetting<double>(
                          SettingsKeys.doubleTapSeekSideZoneRatio,
                          normalized,
                        );
                        if (mounted) {
                          setState(
                            () => doubleTapSeekSideZoneRatio = normalized,
                          );
                        }
                        if (sheetContext.mounted) {
                          setSheetState(() {});
                        }
                        await putFuture;
                      },
                      onReset: () async {
                        if (mounted) {
                          setState(() {
                            doubleTapSeekSeconds = defaultDoubleTapSeekSeconds;
                            doubleTapSeekSideZoneRatio =
                                defaultDoubleTapSeekSideZoneRatio;
                          });
                        }
                        if (sheetContext.mounted) {
                          setSheetState(() {});
                        }
                        await Future.wait([
                          GStorage.putSetting<int>(
                            SettingsKeys.doubleTapSeekSeconds,
                            defaultDoubleTapSeekSeconds,
                          ),
                          GStorage.putSetting<double>(
                            SettingsKeys.doubleTapSeekSideZoneRatio,
                            defaultDoubleTapSeekSideZoneRatio,
                          ),
                        ]);
                        KazumiDialog.showToast(
                          message:
                              '已恢复默认（步长 $defaultDoubleTapSeekSeconds 秒，侧区 ${(defaultDoubleTapSeekSideZoneRatio * 100).round()}%）',
                        );
                      },
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> updateButtonSkipTime() async {
    final int? newButtonSkipTime = await _showSkipTimeChangeDialog(
        title: '顶部按钮快进时长', initialValue: playerButtonSkipTime.toString());

    if (newButtonSkipTime != null &&
        newButtonSkipTime != playerButtonSkipTime) {
      GStorage.putSetting<int>(SettingsKeys.buttonSkipTime, newButtonSkipTime);
      setState(() {
        playerButtonSkipTime = newButtonSkipTime;
      });
    }
  }

  Future<int?> _showSkipTimeChangeDialog(
      {required String title, required String initialValue}) async {
    return KazumiDialog.show<int>(builder: (context) {
      String input = "";
      return AlertDialog(
        title: Text(title),
        content: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
          return TextField(
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
            ],
            decoration: InputDecoration(
              floatingLabelBehavior: FloatingLabelBehavior.never,
              labelText: initialValue,
            ),
            onChanged: (value) {
              input = value;
            },
          );
        }),
        actions: <Widget>[
          TextButton(
            onPressed: () => KazumiDialog.dismiss(),
            child: Text(
              '取消',
              style: TextStyle(color: Theme.of(context).colorScheme.outline),
            ),
          ),
          TextButton(
            onPressed: () async {
              final int? newValue = int.tryParse(input);

              if (newValue == null) {
                KazumiDialog.showToast(message: '请输入数字');
                return;
              }

              if (newValue <= 0) {
                KazumiDialog.showToast(message: '请输入大于0的数字');
                return;
              }
              KazumiDialog.dismiss(popWith: newValue);
            },
            child: const Text('确定'),
          ),
        ],
      );
    });
  }

  double get playerControllerLayerDisappearSeconds =>
      (playerControllerLayerDisappearTime / Duration.millisecondsPerSecond)
          .clamp(_minPlayerControllerLayerDisappearSeconds,
              _maxPlayerControllerLayerDisappearSeconds)
          .toDouble();

  String formatPlayerControllerLayerDisappearSeconds(double seconds) {
    if (seconds == seconds.roundToDouble()) {
      return '${seconds.toInt()} 秒';
    }
    return '${seconds.toStringAsFixed(1)} 秒';
  }

  void updatePlayerControllerLayerDisappearSeconds(double seconds) {
    final int newDisappearTime =
        (seconds * Duration.millisecondsPerSecond).round();
    if (newDisappearTime == playerControllerLayerDisappearTime) {
      return;
    }
    GStorage.putSetting<int>(
        SettingsKeys.playerControllerLayerDisappearTime, newDisappearTime);
    setState(() {
      playerControllerLayerDisappearTime = newDisappearTime;
    });
  }

  void updateSubtitleFontScale(double scale) {
    if (scale == subtitleFontScale) return;
    GStorage.putSetting<double>(SettingsKeys.subtitleFontScale, scale);
    setState(() {
      subtitleFontScale = scale;
    });
  }

  void updateSubtitleBottomMarginPortrait(double margin) {
    if (margin == subtitleBottomMarginPortrait) return;
    GStorage.putSetting<double>(
        SettingsKeys.subtitleBottomMarginPortrait, margin);
    setState(() {
      subtitleBottomMarginPortrait = margin;
    });
  }

  void updateSubtitleBottomMarginLandscape(double margin) {
    if (margin == subtitleBottomMarginLandscape) return;
    GStorage.putSetting<double>(
        SettingsKeys.subtitleBottomMarginLandscape, margin);
    setState(() {
      subtitleBottomMarginLandscape = margin;
    });
  }

  void updateSubtitleOutlineWidth(double width) {
    if (width == subtitleOutlineWidth) return;
    GStorage.putSetting<double>(SettingsKeys.subtitleOutlineWidth, width);
    setState(() {
      subtitleOutlineWidth = width;
    });
  }

  void updateSubtitleBackgroundOpacity(double opacity) {
    if (opacity == subtitleBackgroundOpacity) return;
    GStorage.putSetting<double>(
        SettingsKeys.subtitleBackgroundOpacity, opacity);
    setState(() {
      subtitleBackgroundOpacity = opacity;
    });
  }

  void updateSubtitleColor(int color) {
    if (color == subtitleColor) return;
    GStorage.putSetting<int>(SettingsKeys.subtitleColor, color);
    setState(() {
      subtitleColor = color;
    });
  }

  @override
  Widget build(BuildContext context) {
    return SettingsDetailScaffold(
      title: const Text('播放设置'),
      body: SettingsList(
        sections: [
          SettingsSection(
            title: Text('解码与渲染'),
            tiles: [
              SettingsTile(
                leading: Icons.volume_up_rounded,
                onPressed: (_) async {
                  await context.pushNamed('/settings/player/audio-boost');
                },
                title: Text('音量增强'),
                description: Text('动态归一化 / 响度标准化，解决对白太小、音效太响'),
              ),
              SettingsTile.switchTile(
                leading: Icons.memory_rounded,
                onToggle: (value) async {
                  hAenable = value ?? !hAenable;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.hAenable, hAenable);
                  setState(() {});
                },
                title: Text('硬件解码'),
                initialValue: hAenable,
              ),
              SettingsTile(
                leading: Icons.developer_board_rounded,
                onPressed: (_) async {
                  await context.pushNamed('/settings/player/decoder');
                },
                title: Text('硬件解码器'),
                description: Text('仅在硬件解码启用时生效'),
              ),
              if (Platform.isAndroid) ...[
                SettingsTile(
                  leading: Icons.tv_rounded,
                  onPressed: (_) async {
                    await context.pushNamed('/settings/player/renderer');
                  },
                  title: Text('视频渲染器'),
                  description: Text('选择视频输出方式'),
                ),
              ],
              const LowMemoryModeSettingsTile(),
              if (Platform.isAndroid) ...[
                SettingsTile.switchTile(
                  leading: Icons.graphic_eq_rounded,
                  onToggle: (value) async {
                    androidEnableOpenSLES = value ?? !androidEnableOpenSLES;
                    await GStorage.putSetting<bool>(
                        SettingsKeys.androidEnableOpenSLES,
                        androidEnableOpenSLES);
                    setState(() {});
                  },
                  title: Text('低延迟音频'),
                  description: Text('启用OpenSLES音频输出以降低延时'),
                  initialValue: androidEnableOpenSLES,
                ),
              ],
              SettingsTile(
                leading: Icons.auto_awesome_rounded,
                onPressed: (_) async {
                  context.pushNamed('/settings/player/super');
                },
                title: Text('超分辨率'),
              ),
            ],
          ),
          SettingsSection(
            title: Text('播放行为'),
            tiles: [
              SettingsTile.switchTile(
                leading: Icons.headphones_rounded,
                onToggle: (value) async {
                  backgroundPlayback = value ?? !backgroundPlayback;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.backgroundPlayback, backgroundPlayback);
                  setState(() {});
                },
                title: Text('后台播放'),
                description: Text('应用退到后台或熄屏时继续播放音频'),
                initialValue: backgroundPlayback,
              ),
              SettingsTile.switchTile(
                leading: Icons.history_rounded,
                onToggle: (value) async {
                  playResume = value ?? !playResume;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.playResume, playResume);
                  setState(() {});
                },
                title: Text('自动跳转'),
                description: Text('跳转到上次播放位置'),
                initialValue: playResume,
              ),
              SettingsTile.switchTile(
                leading: Icons.playlist_play_rounded,
                onToggle: (value) async {
                  autoPlayNext = value ?? !autoPlayNext;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.autoPlayNext, autoPlayNext);
                  setState(() {});
                },
                title: Text('自动连播'),
                description: Text('当前视频播放完毕后自动播放下一集'),
                initialValue: autoPlayNext,
              ),
              SettingsTile.switchTile(
                leading: Icons.hourglass_top_rounded,
                onToggle: (value) async {
                  prebufferEnabled = value ?? !prebufferEnabled;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.prebufferEnabled, prebufferEnabled);
                  setState(() {});
                },
                title: const Text('起播预缓冲'),
                description: const Text('在线及 Jellyfin 视频开播前先缓冲，减少开播卡顿'),
                initialValue: prebufferEnabled,
              ),
              SettingsTile(
                leading: Icons.timelapse_rounded,
                enabled: prebufferEnabled,
                onPressed: (_) async {
                  await _selectPrebufferSeconds();
                },
                title: const Text('起播预缓冲时长'),
                description: const Text('达到目标时长后自动开始播放，也可随时点击立即播放'),
                value: Text(formatPrebufferSeconds(prebufferSeconds)),
                trailing: const Icon(Icons.chevron_right_rounded),
              ),
              if (Platform.isAndroid)
                SettingsTile.switchTile(
                  leading: Icons.picture_in_picture_alt_rounded,
                  onToggle: (value) async {
                    androidAutoEnterPIP = value ?? !androidAutoEnterPIP;
                    await GStorage.putSetting<bool>(
                        SettingsKeys.androidAutoEnterPIP, androidAutoEnterPIP);
                    await PipUtils.setAndroidAutoEnterPIPEnabled(
                        androidAutoEnterPIP);
                    setState(() {});
                  },
                  title: Text('自动进入画中画'),
                  description: Text('切到后台时，自动进入画中画'),
                  initialValue: androidAutoEnterPIP,
                ),
              SettingsTile.switchTile(
                leading: Icons.block_rounded,
                onToggle: (value) async {
                  forceAdBlocker = value ?? !forceAdBlocker;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.forceAdBlocker, forceAdBlocker);
                  setState(() {});
                },
                title: Text('广告过滤'),
                description: Text('强制启用HLS广告过滤，忽略规则设置'),
                initialValue: forceAdBlocker,
              ),
              SettingsTile.switchTile(
                leading: Icons.animation_rounded,
                onToggle: (value) async {
                  playerDisableAnimations = value ?? !playerDisableAnimations;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.playerDisableAnimations,
                      playerDisableAnimations);
                  setState(() {});
                },
                title: Text('禁用动画'),
                description: Text('禁用播放器内的过渡动画'),
                initialValue: playerDisableAnimations,
              ),
              if (!isDesktop())
                SettingsTile.switchTile(
                  leading: Icons.swipe_vertical_rounded,
                  onToggle: (value) async {
                    brightnessVolumeGesture = value ?? !brightnessVolumeGesture;
                    await GStorage.putSetting<bool>(
                        SettingsKeys.brightnessVolumeGesture,
                        brightnessVolumeGesture);
                    setState(() {});
                  },
                  title: Text('滑动手势'),
                  description: Text('竖向滑动调节音量和亮度'),
                  initialValue: brightnessVolumeGesture,
                ),
              SettingsTile.switchTile(
                leading: Icons.fast_forward_rounded,
                onToggle: (value) async {
                  doubleTapSeek = value ?? !doubleTapSeek;
                  await GStorage.putSetting<bool>(
                    SettingsKeys.doubleTapSeek,
                    doubleTapSeek,
                  );
                  setState(() {});
                },
                title: const Text('双击左右快进快退'),
                description: const Text('触屏双击画面左/右区域快退或快进（中间区域保持播放/暂停）'),
                initialValue: doubleTapSeek,
              ),
              SettingsTile(
                leading: Icons.forward_10_rounded,
                title: const Text('双击快进步长'),
                description: Text(
                  '${formatDoubleTapSeekPreview(doubleTapSeekSeconds)} · ${formatDoubleTapZoneSummary(doubleTapSeekSideZoneRatio)}',
                ),
                enabled: doubleTapSeek,
                value: Text('$doubleTapSeekSeconds 秒'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onPressed: (_) async {
                  await _openDoubleTapSeekRangeSheet();
                },
              ),
              SettingsTile.switchTile(
                leading: Icons.screenshot_rounded,
                onToggle: (value) async {
                  twoFingerTapScreenshot = value ?? !twoFingerTapScreenshot;
                  await GStorage.putSetting<bool>(
                    SettingsKeys.twoFingerTapScreenshot,
                    twoFingerTapScreenshot,
                  );
                  setState(() {});
                },
                title: const Text('双指点击截图'),
                description: const Text('两指同时轻点画面快速截图（面板锁定时仍生效）'),
                initialValue: twoFingerTapScreenshot,
              ),
              SettingsTile.switchTile(
                leading: Icons.visibility_off_rounded,
                onToggle: (value) async {
                  privateMode = value ?? !privateMode;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.privateMode, privateMode);
                  setState(() {});
                },
                title: Text('隐身模式'),
                description: Text('不保留观看记录'),
                initialValue: privateMode,
              ),
            ],
          ),
          SettingsSection(
            title: Text('播放参数'),
            tiles: [
              SettingsSliderTile(
                leading: Icons.speed_rounded,
                title: Text('默认倍速'),
                value: defaultPlaySpeed,
                min: 0.25,
                max: 3,
                divisions: 11,
                valueLabel: '${defaultPlaySpeed}x',
                onChanged: (value) => updateDefaultPlaySpeed(
                    double.parse(value.toStringAsFixed(2))),
              ),
              SettingsSliderTile(
                leading: Icons.fast_forward_rounded,
                title: Text('长按倍速'),
                description: Text('长按屏幕或按住方向键时的倍速'),
                value: defaultShortcutForwardPlaySpeed,
                min: 1.25,
                max: 3,
                divisions: 7,
                valueLabel: '${defaultShortcutForwardPlaySpeed}x',
                onChanged: (value) => updateDefaultShortcutForwardPlaySpeed(
                    double.parse(value.toStringAsFixed(2))),
              ),
              if (isDesktop())
                SettingsSliderTile(
                  leading: Icons.swap_horiz_rounded,
                  title: Text('方向键跳转'),
                  description: Text('左右方向键的快进/快退秒数'),
                  value: playerArrowKeySkipTime.toDouble(),
                  min: 0,
                  max: 15,
                  divisions: 15,
                  valueLabel: '$playerArrowKeySkipTime 秒',
                  onChanged: (value) {
                    final newArrowKeySkipTime = value.toInt();
                    if (newArrowKeySkipTime == playerArrowKeySkipTime) {
                      return;
                    }
                    GStorage.putSetting<int>(
                        SettingsKeys.arrowKeySkipTime, newArrowKeySkipTime);
                    setState(() {
                      playerArrowKeySkipTime = newArrowKeySkipTime;
                    });
                  },
                ),
              SettingsTile(
                leading: Icons.skip_next_rounded,
                onPressed: (_) async {
                  await updateButtonSkipTime();
                },
                title: Text('跳过时长'),
                description: Text('顶栏跳过按钮的秒数'),
                value: Text('$playerButtonSkipTime 秒'),
              ),
              SettingsSliderTile(
                leading: Icons.timer_rounded,
                title: Text('控制栏消失时间'),
                description: Text('播放控制器自动隐藏前的停留时长'),
                value: playerControllerLayerDisappearSeconds,
                min: _minPlayerControllerLayerDisappearSeconds,
                max: _maxPlayerControllerLayerDisappearSeconds,
                divisions: _playerControllerLayerDisappearDivisions,
                valueLabel: formatPlayerControllerLayerDisappearSeconds(
                    playerControllerLayerDisappearSeconds),
                onChanged: updatePlayerControllerLayerDisappearSeconds,
              ),
              SettingsDropdownTile<PlayerAspectRatio>(
                leading: Icons.aspect_ratio_rounded,
                title: const Text('默认视频比例'),
                value: defaultAspectRatioMode,
                options: {
                  for (final mode in PlayerAspectRatio.values) mode: mode.label,
                },
                onChanged: updateDefaultAspectRatioMode,
              ),
            ],
          ),
          SettingsSection(
            title: const Text('音轨设置'),
            tiles: [
              SettingsTile(
                leading: Icons.audiotrack_rounded,
                title: const Text('首选音轨语言'),
                description: Text(audioLanguageSummary),
                onPressed: (_) async {
                  await context.pushNamed('/settings/player/audio-language');
                  if (!mounted) return;
                  setState(() {
                    audioLanguageSummary = summarizeAudioSelectionStrategy();
                  });
                },
              ),
            ],
          ),
          SettingsSection(
            title: const Text('字幕外观（全局默认）'),
            tiles: [
              SettingsTile.switchTile(
                leading: Icons.subtitles_rounded,
                onToggle: (value) async {
                  subtitleUseLibass = value ?? !subtitleUseLibass;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.subtitleUseLibass, subtitleUseLibass);
                  setState(() {});
                },
                title: const Text('原生 ASS/SRT 字幕渲染 (libass)'),
                description: const Text('保留 ASS 特效与排版；MediaCodec 直出模式下自动回退'),
                initialValue: subtitleUseLibass,
              ),
              SettingsSliderTile(
                leading: Icons.format_size_rounded,
                title: const Text('字号倍率'),
                description: const Text('竖屏等效 22sp，横屏按画面高度自适应'),
                value: subtitleFontScale,
                min: PlayerSubtitleStyle.minFontScale,
                max: PlayerSubtitleStyle.maxFontScale,
                divisions: 15,
                valueLabel: '${subtitleFontScale.toStringAsFixed(1)}x',
                onChanged: (value) => updateSubtitleFontScale(
                  double.parse(value.toStringAsFixed(1)),
                ),
              ),
              SettingsSliderTile(
                leading: Icons.stay_current_portrait_rounded,
                title: const Text('竖屏底部边距'),
                description: const Text('贴底安全区上方默认 32dp'),
                value: subtitleBottomMarginPortrait,
                min: PlayerSubtitleStyle.minBottomMargin,
                max: PlayerSubtitleStyle.maxBottomMargin,
                divisions: 30,
                valueLabel: '${subtitleBottomMarginPortrait.round()} dp',
                onChanged: (value) =>
                    updateSubtitleBottomMarginPortrait(value.roundToDouble()),
              ),
              SettingsSliderTile(
                leading: Icons.stay_current_landscape_rounded,
                title: const Text('横屏底部边距'),
                description: const Text('贴底安全区上方默认 48dp'),
                value: subtitleBottomMarginLandscape,
                min: PlayerSubtitleStyle.minBottomMargin,
                max: PlayerSubtitleStyle.maxBottomMargin,
                divisions: 30,
                valueLabel: '${subtitleBottomMarginLandscape.round()} dp',
                onChanged: (value) =>
                    updateSubtitleBottomMarginLandscape(value.roundToDouble()),
              ),
              SettingsSliderTile(
                leading: Icons.border_color_rounded,
                title: const Text('字幕描边'),
                value: subtitleOutlineWidth,
                min: PlayerSubtitleStyle.minOutlineWidth,
                max: PlayerSubtitleStyle.maxOutlineWidth,
                divisions: 8,
                valueLabel: subtitleOutlineWidth <= 0.01
                    ? '关闭'
                    : subtitleOutlineWidth.toStringAsFixed(1),
                onChanged: (value) => updateSubtitleOutlineWidth(
                  double.parse(value.toStringAsFixed(1)),
                ),
              ),
              SettingsTile.switchTile(
                leading: Icons.layers_outlined,
                onToggle: (value) async {
                  subtitleShadowEnabled = value ?? !subtitleShadowEnabled;
                  await GStorage.putSetting<bool>(
                    SettingsKeys.subtitleShadowEnabled,
                    subtitleShadowEnabled,
                  );
                  setState(() {});
                },
                title: const Text('字幕阴影'),
                initialValue: subtitleShadowEnabled,
              ),
              SettingsSliderTile(
                leading: Icons.opacity_rounded,
                title: const Text('背景底条透明度'),
                value: subtitleBackgroundOpacity,
                min: PlayerSubtitleStyle.minBackgroundOpacity,
                max: PlayerSubtitleStyle.maxBackgroundOpacity,
                divisions: 17,
                valueLabel: subtitleBackgroundOpacity <= 0.005
                    ? '关闭'
                    : '${(subtitleBackgroundOpacity * 100).round()}%',
                onChanged: (value) => updateSubtitleBackgroundOpacity(
                  double.parse(value.toStringAsFixed(2)),
                ),
              ),
              SettingsTile.switchTile(
                leading: Icons.format_bold_rounded,
                onToggle: (value) async {
                  subtitleBold = value ?? !subtitleBold;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.subtitleBold, subtitleBold);
                  setState(() {});
                },
                title: const Text('字幕加粗'),
                initialValue: subtitleBold,
              ),
              SettingsDropdownTile<int>(
                leading: Icons.palette_rounded,
                title: const Text('字幕颜色'),
                value: subtitleColor,
                options: {
                  for (final preset in PlayerSubtitleStyle.colorPresets)
                    preset.value: preset.label,
                },
                fallbackLabel: '自定义',
                onChanged: updateSubtitleColor,
              ),
            ],
          ),
          SettingsSection(
            title: Text('诊断'),
            tiles: [
              SettingsTile(
                leading: Icons.monitor_heart_rounded,
                onPressed: (_) async {
                  await context.pushNamed('/settings/player/diagnostics');
                },
                title: Text('播放诊断'),
                description: Text('实时掉帧统计与 mpv 指标，判断卡顿出在哪一侧'),
                trailing: const Icon(Icons.chevron_right_rounded),
              ),
              SettingsTile.switchTile(
                leading: Icons.error_outline_rounded,
                onToggle: (value) async {
                  showPlayerError = value ?? !showPlayerError;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.showPlayerError, showPlayerError);
                  setState(() {});
                },
                title: Text('错误提示'),
                description: Text('显示播放器内部错误提示'),
                initialValue: showPlayerError,
              ),
              SettingsTile.switchTile(
                leading: Icons.bug_report_rounded,
                onToggle: (value) async {
                  playerDebugMode = value ?? !playerDebugMode;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.playerDebugMode, playerDebugMode);
                  setState(() {});
                },
                title: Text('调试模式'),
                description: Text('记录播放器内部日志'),
                initialValue: playerDebugMode,
              ),
              SettingsDropdownTile<int>(
                leading: Icons.receipt_long_rounded,
                title: const Text('日志等级'),
                description: const Text('播放器内部日志等级'),
                value: playerLogLevel,
                options: playerLogLevelMap,
                fallbackLabel: '???',
                onChanged: updatePlayerLogLevel,
              ),
            ],
          ),
          SettingsSection(
            tiles: [
              SettingsTile(
                leading: Icons.settings_backup_restore_rounded,
                onPressed: (_) => resetPlayerSettings(),
                title: Text('恢复默认设置'),
                description: Text('将播放相关设置恢复为默认值'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
