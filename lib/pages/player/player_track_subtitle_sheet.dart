import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;

import 'package:kazumi/bean/dialog/adaptive_bottom_sheet.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/dialog/material_bottom_sheet.dart';
import 'package:kazumi/bean/settings/settings_dropdown_tile.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/bean/widget/connected_tabs.dart';
import 'package:kazumi/bean/widget/content_section.dart';
import 'package:kazumi/pages/player/controller/player_audio_preference.dart';
import 'package:kazumi/pages/player/controller/player_subtitle_style.dart';
import 'package:kazumi/pages/player/controller/player_track_controller.dart';
import 'package:kazumi/pages/player/player_controller.dart';
import 'package:kazumi/services/logging/logger.dart';

Future<void> showPlayerTrackSubtitleSheet({
  required BuildContext context,
  required PlayerController playerController,
  required Future<void> Function() onPickExternalSubtitle,
  int initialTabIndex = 0,
}) async {
  await showAdaptiveBottomSheet<void>(
    context: context,
    builder: (context) => _PlayerTrackSubtitleSheet(
      playerController: playerController,
      onPickExternalSubtitle: onPickExternalSubtitle,
      initialTabIndex: initialTabIndex.clamp(0, 2),
    ),
  );
}

class _PlayerTrackSubtitleSheet extends StatefulWidget {
  const _PlayerTrackSubtitleSheet({
    required this.playerController,
    required this.onPickExternalSubtitle,
    required this.initialTabIndex,
  });

  final PlayerController playerController;
  final Future<void> Function() onPickExternalSubtitle;
  final int initialTabIndex;

  @override
  State<_PlayerTrackSubtitleSheet> createState() =>
      _PlayerTrackSubtitleSheetState();
}

class _PlayerTrackSubtitleSheetState extends State<_PlayerTrackSubtitleSheet> {
  bool _pickingExternalSubtitle = false;

  Future<void> _handlePickExternalSubtitle() async {
    if (_pickingExternalSubtitle) {
      return;
    }
    setState(() => _pickingExternalSubtitle = true);
    try {
      await widget.onPickExternalSubtitle();
    } catch (e, st) {
      KazumiLogger().w(
        'PlayerTrackSubtitleSheet: failed to pick external subtitle',
        error: e,
        stackTrace: st,
      );
    } finally {
      if (mounted) {
        setState(() => _pickingExternalSubtitle = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).height < 600;
    return DefaultTabController(
      length: 3,
      initialIndex: widget.initialTabIndex,
      child: Column(
        children: [
          MaterialBottomSheetHeader(
            title: '音轨与字幕',
            compact: compact,
            onClose: () => Navigator.of(context).pop(),
          ),
          ConnectedTabs(
            padding: compact
                ? const EdgeInsets.fromLTRB(24, 0, 24, 8)
                : materialBottomSheetTabsPadding,
            labels: const ['字幕', '音轨', '字幕设置'],
          ),
          Expanded(
            child: ListenableBuilder(
              listenable: widget.playerController.tracks,
              builder: (context, _) {
                final tracks = widget.playerController.tracks;
                return TabBarView(
                  children: [
                    _buildSubtitleTab(context, tracks),
                    _buildAudioTab(context, tracks),
                    _buildSubtitleSettingsTab(context, tracks),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSubtitleTab(BuildContext context, PlayerTrackController tracks) {
    final colors = Theme.of(context).colorScheme;
    final activeExternalSubtitlePath = tracks.activeExternalSubtitlePath;
    final hasActiveExternalSubtitle = activeExternalSubtitlePath != null &&
        activeExternalSubtitlePath.isNotEmpty;

    var realIndex = 0;
    final subtitleTiles = <Widget>[];
    for (final SubtitleTrack track in tracks.subtitleTracks) {
      final isReal = track.id != 'auto' && track.id != 'no';
      final trackIndex = isReal ? ++realIndex : null;
      final label = PlayerTrackController.formatSubtitleTrackLabel(
        track,
        index: trackIndex,
      );
      final selected = track == tracks.currentSubtitleTrack;
      subtitleTiles.add(
        SettingsTile(
          title: Text(
            label,
            style: selected
                ? TextStyle(
                    color: colors.primary,
                    fontWeight: FontWeight.bold,
                  )
                : null,
          ),
          trailing: selected
              ? Icon(
                  Icons.check_rounded,
                  color: colors.primary,
                )
              : null,
          onPressed: (_) => unawaited(tracks.selectSubtitleTrack(track)),
        ),
      );
    }

    return ListView(
      key: const PageStorageKey('player-subtitle-tracks'),
      padding: materialBottomSheetContentPadding,
      children: [
        ContentSection.group(
          title: '外挂字幕',
          children: [
            SettingsTile(
              leading: Icons.file_open_rounded,
              title: const Text('选择外挂字幕文件 (.ass / .srt)'),
              description: hasActiveExternalSubtitle
                  ? Text(
                      '当前：${tracks.activeExternalSubtitleLabel ?? p.basename(activeExternalSubtitlePath)}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    )
                  : const Text('支持 .ass、.srt、.ssa、.vtt 等格式，选择后按视频自动记住'),
              trailing: const Icon(Icons.chevron_right_rounded, size: 20),
              enabled: !_pickingExternalSubtitle,
              onPressed: (_) => unawaited(_handlePickExternalSubtitle()),
            ),
          ],
        ),
        const SizedBox(height: 24),
        ContentSection.group(
          title: '可用字幕轨（手动选择自动记住）',
          children: subtitleTiles,
        ),
      ],
    );
  }

  Widget _buildAudioTab(BuildContext context, PlayerTrackController tracks) {
    final colors = Theme.of(context).colorScheme;
    final strategySummary = summarizeAudioSelectionStrategy();
    final rememberManual = loadRememberManualAudioSelection();
    final sourceLabel = switch (tracks.audioSelectionSource) {
      AudioSelectionSource.videoMemory => '当前音轨已恢复本视频记忆',
      AudioSelectionSource.seriesMemory => '当前音轨已沿用同系列记忆',
      AudioSelectionSource.originalFirst => '当前音轨已按原声优先自动匹配',
      AudioSelectionSource.languagePreference => '当前音轨已按指定语言优先自动匹配',
      null => rememberManual
          ? '手动切换后将按视频与系列自动记住'
          : '已关闭记住手动选择，每次打开按全局策略选轨',
    };

    var realIndex = 0;
    final audioTiles = <Widget>[];
    for (final AudioTrack track in tracks.audioTracks) {
      final isReal = track.id != 'auto' && track.id != 'no';
      final trackIndex = isReal ? ++realIndex : null;
      final label = tracks.displayAudioTrackLabel(
        track,
        index: trackIndex,
      );
      final selected = track == tracks.currentAudioTrack;
      audioTiles.add(
        SettingsTile(
          title: Text(
            label,
            style: selected
                ? TextStyle(
                    color: colors.primary,
                    fontWeight: FontWeight.bold,
                  )
                : null,
          ),
          trailing: selected
              ? Icon(
                  Icons.check_rounded,
                  color: colors.primary,
                )
              : null,
          onPressed: (_) => unawaited(tracks.selectAudioTrack(track)),
        ),
      );
    }

    return ListView(
      key: const PageStorageKey('player-audio-tracks'),
      padding: materialBottomSheetContentPadding,
      children: [
        ContentSection.group(
          title: '自动选择策略',
          children: [
            SettingsTile(
              leading: Icons.translate_rounded,
              title: Text(sourceLabel),
              description: Text('全局策略：$strategySummary（可在播放设置中调整）'),
            ),
          ],
        ),
        const SizedBox(height: 24),
        ContentSection.group(
          title: '可用音轨',
          children: audioTiles,
        ),
      ],
    );
  }

  Widget _buildSubtitleSettingsTab(
    BuildContext context,
    PlayerTrackController tracks,
  ) {
    final style = tracks.subtitleStyle;
    final isLandscape = tracks.viewportMetrics.isLandscape;
    final fontScale = style.fontScale
        .clamp(
          PlayerSubtitleStyle.minFontScale,
          PlayerSubtitleStyle.maxFontScale,
        )
        .toDouble();
    final bottomMargin = style.bottomMarginForOrientation(
      isLandscape: isLandscape,
    );
    final outlineWidth = style.outlineWidth
        .clamp(
          PlayerSubtitleStyle.minOutlineWidth,
          PlayerSubtitleStyle.maxOutlineWidth,
        )
        .toDouble();
    final backgroundOpacity = style.backgroundOpacity
        .clamp(
          PlayerSubtitleStyle.minBackgroundOpacity,
          PlayerSubtitleStyle.maxBackgroundOpacity,
        )
        .toDouble();
    final rawDelay = tracks.subtitleDelaySeconds.clamp(-10.0, 10.0).toDouble();
    final delay = rawDelay == 0 ? 0.0 : rawDelay;

    return ListView(
      key: const PageStorageKey('player-subtitle-settings'),
      padding: materialBottomSheetContentPadding,
      children: [
        ContentSection.group(
          title: '外观与位置',
          children: [
            SettingsTile.switchTile(
              title: const Text('原生 ASS/SRT 字幕渲染 (libass)'),
              description: Text(
                tracks.effectiveLibass
                    ? '当前已启用原生 libass 渲染'
                    : '当前使用文字叠加渲染；切换引擎需重新打开视频生效',
              ),
              initialValue: style.useLibass,
              onToggle: (value) {
                final newValue = value ?? !style.useLibass;
                unawaited(
                  tracks.updateSubtitleStyle(
                    style.copyWith(useLibass: newValue),
                  ),
                );
                KazumiDialog.showToast(
                  message: '字幕渲染引擎切换将在重新打开视频后生效',
                );
              },
            ),
            SettingsSliderTile(
              title: const Text('字号倍率'),
              description: Text(
                tracks.hasFontScaleOverride
                    ? '已按本视频/系列记住（竖屏基准 22sp，横屏按画面高度自适应）'
                    : '竖屏等效 22sp，横屏按画面高度自适应；调整后将按内容记住',
              ),
              value: fontScale,
              min: PlayerSubtitleStyle.minFontScale,
              max: PlayerSubtitleStyle.maxFontScale,
              divisions: 15,
              valueLabel: '${fontScale.toStringAsFixed(1)}x',
              onChanged: (value) {
                final nextScale = double.parse(value.toStringAsFixed(1));
                unawaited(tracks.updateVideoFontScale(nextScale));
              },
            ),
            if (tracks.hasFontScaleOverride) ...[
              SettingsTile(
                leading: Icons.bookmark_added_outlined,
                title: const Text('将当前字号倍率保存为全局默认'),
                onPressed: (_) {
                  unawaited(tracks.saveCurrentStyleAsGlobalDefault());
                  KazumiDialog.showToast(message: '已更新全局默认字幕字号');
                },
              ),
              SettingsTile(
                leading: Icons.restore_rounded,
                title: const Text('恢复全局默认字号'),
                onPressed: (_) =>
                    unawaited(tracks.resetFontScaleOverrideToGlobal()),
              ),
            ],
            SettingsSliderTile(
              title: Text(isLandscape ? '底部边距（横屏）' : '底部边距（竖屏）'),
              description: const Text('默认自动贴底于安全区上方，实时生效'),
              value: bottomMargin,
              min: PlayerSubtitleStyle.minBottomMargin,
              max: PlayerSubtitleStyle.maxBottomMargin,
              divisions: 30,
              valueLabel: '${bottomMargin.round()} dp',
              onChanged: (value) {
                final next = value.roundToDouble();
                unawaited(
                  tracks.updateSubtitleStyle(
                    isLandscape
                        ? style.copyWith(bottomMarginLandscape: next)
                        : style.copyWith(bottomMarginPortrait: next),
                  ),
                );
              },
            ),
            SettingsSliderTile(
              title: const Text('字幕描边'),
              value: outlineWidth,
              min: PlayerSubtitleStyle.minOutlineWidth,
              max: PlayerSubtitleStyle.maxOutlineWidth,
              divisions: 8,
              valueLabel:
                  outlineWidth <= 0.01 ? '关闭' : outlineWidth.toStringAsFixed(1),
              onChanged: (value) {
                final next = double.parse(value.toStringAsFixed(1));
                unawaited(
                  tracks.updateSubtitleStyle(
                    style.copyWith(outlineWidth: next),
                  ),
                );
              },
            ),
            SettingsTile.switchTile(
              title: const Text('字幕阴影'),
              initialValue: style.shadowEnabled,
              onToggle: (value) {
                final newValue = value ?? !style.shadowEnabled;
                unawaited(
                  tracks.updateSubtitleStyle(
                    style.copyWith(shadowEnabled: newValue),
                  ),
                );
              },
            ),
            SettingsSliderTile(
              title: const Text('背景底条透明度'),
              value: backgroundOpacity,
              min: PlayerSubtitleStyle.minBackgroundOpacity,
              max: PlayerSubtitleStyle.maxBackgroundOpacity,
              divisions: 17,
              valueLabel: backgroundOpacity <= 0.005
                  ? '关闭'
                  : '${(backgroundOpacity * 100).round()}%',
              onChanged: (value) {
                final next = double.parse(value.toStringAsFixed(2));
                unawaited(
                  tracks.updateSubtitleStyle(
                    style.copyWith(backgroundOpacity: next),
                  ),
                );
              },
            ),
            SettingsTile.switchTile(
              title: const Text('字幕加粗'),
              initialValue: style.bold,
              onToggle: (value) {
                final newValue = value ?? !style.bold;
                unawaited(
                  tracks.updateSubtitleStyle(
                    style.copyWith(bold: newValue),
                  ),
                );
              },
            ),
            SettingsDropdownTile<int>(
              title: const Text('字幕颜色'),
              value: style.colorValue,
              fallbackLabel: '自定义',
              options: {
                for (final preset in PlayerSubtitleStyle.colorPresets)
                  preset.value: preset.label,
              },
              onChanged: (colorValue) {
                unawaited(
                  tracks.updateSubtitleStyle(
                    style.copyWith(colorValue: colorValue),
                  ),
                );
              },
            ),
          ],
        ),
        const SizedBox(height: 24),
        ContentSection.group(
          title: '时间同步（按视频记住）',
          children: [
            SettingsSliderTile(
              title: const Text('字幕时间偏移'),
              value: delay,
              min: -10.0,
              max: 10.0,
              divisions: 40,
              valueLabel: '${delay >= 0 ? '+' : ''}${delay.toStringAsFixed(1)} 秒',
              onChanged: (value) {
                final rounded = double.parse(value.toStringAsFixed(1));
                final normalized = rounded == 0 ? 0.0 : rounded;
                unawaited(tracks.setSubtitleDelay(normalized));
              },
            ),
            if (tracks.subtitleDelaySeconds != 0)
              SettingsTile(
                leading: Icons.restore_rounded,
                title: const Text('重置时间偏移'),
                onPressed: (_) => unawaited(tracks.setSubtitleDelay(0.0)),
              ),
          ],
        ),
      ],
    );
  }
}
