import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_mobx/flutter_mobx.dart';

import 'package:kazumi/bean/dialog/adaptive_bottom_sheet.dart';
import 'package:kazumi/bean/dialog/material_bottom_sheet.dart';
import 'package:kazumi/bean/widget/content_section.dart';
import 'package:kazumi/pages/player/player_controller.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/audio_boost.dart';

/// 打开播放页「音量与音量增强」二级面板。
///
/// 将音量调节、静音切换与音量增强四档（含自定义 dB 增益）统一收纳在音量入口下，
/// 避免在播放界面平铺零散开关；移动端点击、桌面端鼠标点击均可直接使用。
Future<void> showPlayerVolumeSheet({
  required BuildContext context,
  required PlayerController playerController,
}) async {
  await showAdaptiveBottomSheet<void>(
    context: context,
    builder: (context) => PlayerVolumeSheet(
      playerController: playerController,
    ),
  );
}

class PlayerVolumeSheet extends StatefulWidget {
  const PlayerVolumeSheet({
    super.key,
    required this.playerController,
  });

  final PlayerController playerController;

  @override
  State<PlayerVolumeSheet> createState() => _PlayerVolumeSheetState();
}

class _PlayerVolumeSheetState extends State<PlayerVolumeSheet> {
  late AudioBoostMode _mode;
  late double _customDb;
  bool _saving = false;
  bool? _appliedLive;
  bool _draggingVolume = false;

  @override
  void initState() {
    super.initState();
    _mode = resolveAudioBoostMode();
    _customDb = resolveAudioBoostDb();
  }

  @override
  void dispose() {
    if (_draggingVolume) {
      _draggingVolume = false;
      widget.playerController.panel.volumeSeeking = false;
      unawaited(widget.playerController.finishVolumeGesture());
    }
    super.dispose();
  }

  Future<void> _persistAndApply({
    AudioBoostMode? mode,
    double? customDb,
  }) async {
    final nextMode = mode ?? _mode;
    final nextDb = (customDb ?? _customDb)
        .clamp(kAudioBoostDbMin, kAudioBoostDbMax)
        .toDouble();
    setState(() {
      _mode = nextMode;
      _customDb = nextDb;
      _saving = true;
    });
    bool? appliedLive;
    try {
      if (GStorage.isSettingReady) {
        await GStorage.putSetting(SettingsKeys.audioBoostMode, nextMode.value);
        await GStorage.putSetting(SettingsKeys.audioBoostDb, nextDb);
        await GStorage.flushSettings();
      }
      appliedLive = await widget.playerController.applyAudioBoost(
        mode: nextMode,
        customDb: nextDb,
      );
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
          if (appliedLive != null) {
            _appliedLive = appliedLive;
          }
        });
      }
    }
  }

  IconData _volumeIcon(double volume) {
    if (volume <= 0) {
      return Icons.volume_off_rounded;
    }
    if (volume < 45) {
      return Icons.volume_down_rounded;
    }
    return Icons.volume_up_rounded;
  }

  String _describeMode(AudioBoostMode mode) {
    switch (mode) {
      case AudioBoostMode.off:
        return '保持原样，不施加音频滤镜';
      case AudioBoostMode.light:
        return '动态归一化（dynaudnorm）：抬升对白、压低爆音';
      case AudioBoostMode.strong:
        return '响度标准化（loudnorm）：整体提亮音量并防削波';
      case AudioBoostMode.custom:
        return '固定增益 +${_customDb.toStringAsFixed(0)} dB';
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final compact = MediaQuery.sizeOf(context).height < 600;
    final statusHint = switch (_appliedLive) {
      true => '已实时应用到当前播放并保存',
      false => '已保存，将在下次开始播放时生效',
      null => '调整后自动保存，当前播放支持时将实时生效',
    };

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        MaterialBottomSheetHeader(
          title: '音量与音量增强',
          compact: compact,
          onClose: () => Navigator.of(context).pop(),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: materialBottomSheetContentPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                ContentSection(
                  title: '播放音量',
                  child: Observer(
                    builder: (context) {
                      final volume = widget.playerController.playback.volume
                          .clamp(0.0, 100.0)
                          .toDouble();
                      final isMuted =
                          widget.playerController.muted || volume <= 0;
                      return Row(
                        children: [
                          IconButton(
                            key: const Key('player_volume_mute_button'),
                            tooltip: isMuted ? '取消静音' : '静音',
                            onPressed: () =>
                                unawaited(widget.playerController.toggleMute()),
                            icon: Icon(_volumeIcon(volume)),
                          ),
                          Expanded(
                            child: Slider(
                              key: const Key('player_volume_slider'),
                              value: volume,
                              min: 0,
                              max: 100,
                              divisions: 100,
                              label: '${volume.round()}%',
                              onChangeStart: (_) {
                                _draggingVolume = true;
                                widget.playerController.panel.volumeSeeking =
                                    true;
                                widget.playerController.playback
                                    .invalidatePreciseVolume();
                              },
                              onChanged: (value) {
                                widget.playerController
                                    .setVolumeDuringGesture(value);
                              },
                              onChangeEnd: (_) {
                                _draggingVolume = false;
                                widget.playerController.panel.volumeSeeking =
                                    false;
                                unawaited(
                                  widget.playerController.finishVolumeGesture(),
                                );
                              },
                            ),
                          ),
                          ConstrainedBox(
                            constraints: const BoxConstraints(minWidth: 44),
                            child: Text(
                              '${volume.round()}%',
                              textAlign: TextAlign.end,
                              style: theme.textTheme.labelLarge?.copyWith(
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
                const SizedBox(height: 16),
                ContentSection(
                  title: '音量增强',
                  description: statusHint,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final mode in AudioBoostMode.values)
                            ChoiceChip(
                              key: Key('player_audio_boost_${mode.value}'),
                              label: Text(mode.label),
                              selected: _mode == mode,
                              onSelected: _saving
                                  ? null
                                  : (selected) {
                                      if (!selected || _mode == mode) {
                                        return;
                                      }
                                      unawaited(_persistAndApply(mode: mode));
                                    },
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Text(
                        _describeMode(_mode),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      if (_mode == AudioBoostMode.custom) ...[
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Text(
                              '自定义增益',
                              style: theme.textTheme.bodyMedium,
                            ),
                            const Spacer(),
                            Text(
                              '+${_customDb.toStringAsFixed(0)} dB',
                              style: theme.textTheme.labelLarge?.copyWith(
                                color: colors.primary,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                        Slider(
                          key: const Key('player_audio_boost_db_slider'),
                          value: _customDb
                              .clamp(kAudioBoostDbMin, kAudioBoostDbMax)
                              .toDouble(),
                          min: kAudioBoostDbMin,
                          max: kAudioBoostDbMax,
                          divisions:
                              (kAudioBoostDbMax - kAudioBoostDbMin).round(),
                          label: '+${_customDb.toStringAsFixed(0)} dB',
                          onChanged: _saving
                              ? null
                              : (value) {
                                  setState(() => _customDb = value);
                                },
                          onChangeEnd: (value) {
                            unawaited(_persistAndApply(customDb: value));
                          },
                        ),
                        Text(
                          '建议 3–6 dB；超过 9 dB 容易削波失真',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
