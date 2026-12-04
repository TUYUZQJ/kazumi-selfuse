import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';

import 'package:kazumi/bean/dialog/adaptive_bottom_sheet.dart';
import 'package:kazumi/bean/dialog/material_bottom_sheet.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/bean/widget/connected_tabs.dart';
import 'package:kazumi/bean/widget/content_section.dart';
import 'package:kazumi/navigation.dart';
import 'package:kazumi/pages/settings/danmaku/danmaku_ch_convert_tile.dart';
import 'package:kazumi/pages/settings/danmaku/danmaku_shield_settings_sheet.dart';
import 'package:kazumi/pages/settings/danmaku/danmaku_time_offset_sheet.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/dandan_credentials.dart';
import 'package:kazumi/utils/danmaku_server.dart';

enum _DanmakuSettingsDestination {
  timeOffset,
  shield,
  credentials,
}

Future<void> showDanmakuSettingsSheet({
  required BuildContext context,
  required DanmakuController danmakuController,
  required VoidCallback onUpdateDanmakuSpeed,
  VoidCallback? onTimelineOffsetChanged,
  VoidCallback? onOpenCredentialsSettings,
}) async {
  final destination =
      await showAdaptiveBottomSheet<_DanmakuSettingsDestination>(
    context: context,
    builder: (context) {
      return _DanmakuSettingsSheet(
        danmakuController: danmakuController,
        onUpdateDanmakuSpeed: onUpdateDanmakuSpeed,
        onOpenCredentialsSettings: onOpenCredentialsSettings,
      );
    },
  );

  if (destination == null) return;
  if (destination == _DanmakuSettingsDestination.credentials) {
    try {
      final rootCtx = rootNavigatorKey.currentContext;
      final navCtx = (rootCtx != null && rootCtx.mounted)
          ? rootCtx
          : (context.mounted ? context : null);
      if (navCtx != null && navCtx.mounted) {
        navCtx.pushNamed('/settings/dandan-credentials');
      }
    } catch (e) {
      KazumiLogger().w(
        'DanmakuSettingsSheet: failed to open DanDanPlay credentials settings',
        error: e,
      );
    }
    return;
  }
  if (!context.mounted) return;
  await showAdaptiveBottomSheet<void>(
    context: context,
    builder: (context) => switch (destination) {
      _DanmakuSettingsDestination.shield => const DanmakuShieldSettingsSheet(),
      _DanmakuSettingsDestination.timeOffset => DanmakuTimeOffsetSheet(
          onTimelineOffsetChanged: onTimelineOffsetChanged,
        ),
      _DanmakuSettingsDestination.credentials => const SizedBox.shrink(),
    },
  );
}

class _DanmakuSettingsSheet extends StatefulWidget {
  final DanmakuController danmakuController;
  final VoidCallback onUpdateDanmakuSpeed;
  final VoidCallback? onOpenCredentialsSettings;

  const _DanmakuSettingsSheet({
    required this.danmakuController,
    required this.onUpdateDanmakuSpeed,
    this.onOpenCredentialsSettings,
  });

  @override
  State<_DanmakuSettingsSheet> createState() => _DanmakuSettingsSheetState();
}

class _DanmakuSettingsSheetState extends State<_DanmakuSettingsSheet> {
  // The slider uses stored duration, before playback speed scales it.
  late double _duration;

  DanmakuOption get _option => widget.danmakuController.option;

  @override
  void initState() {
    super.initState();
    _duration = GStorage.getSetting(SettingsKeys.danmakuDuration);
  }

  void _applyOption(DanmakuOption option) {
    setState(() => widget.danmakuController.updateOption(option));
  }

  void _handleOpenCredentialsSettings(BuildContext context) {
    final callback = widget.onOpenCredentialsSettings;
    if (callback != null) {
      Navigator.of(context).pop();
      callback();
      return;
    }
    Navigator.of(context).pop(_DanmakuSettingsDestination.credentials);
  }

  @override
  Widget build(BuildContext context) {
    final missingCredentials = !isDanmakuServiceReady;
    return DefaultTabController(
      length: 2,
      child: Column(
        children: [
          MaterialBottomSheetHeader(
            title: '弹幕设置',
            onClose: () => Navigator.of(context).pop(),
          ),
          const ConnectedTabs(
              padding: materialBottomSheetTabsPadding, labels: ['外观', '播放']),
          if (missingCredentials)
            _MissingDandanCredentialsBanner(
              onConfigure: () => _handleOpenCredentialsSettings(context),
            ),
          Expanded(
              child: TabBarView(children: [
            ListView(
              key: const PageStorageKey('danmaku-appearance'),
              padding: materialBottomSheetContentPadding,
              children: [
                ContentSection.group(title: '显示效果', children: [
                  SettingsSliderTile(
                    title: Text('字体大小'),
                    value: _option.fontSize,
                    min: 10,
                    max: 48,
                    valueLabel: '${_option.fontSize.floor()}',
                    onChanged: (value) {
                      final fontSize = value.floorToDouble();
                      _applyOption(_option.copyWith(fontSize: fontSize));
                      GStorage.putSetting<double>(
                          SettingsKeys.danmakuFontSize, fontSize);
                    },
                  ),
                  SettingsSliderTile(
                    title: Text('不透明度'),
                    value: _option.opacity,
                    min: 0.1,
                    max: 1,
                    valueLabel: '${(_option.opacity * 100).round()}%',
                    onChanged: (value) {
                      _applyOption(_option.copyWith(opacity: value));
                      GStorage.putSetting<double>(SettingsKeys.danmakuOpacity,
                          double.parse(value.toStringAsFixed(2)));
                    },
                  ),
                  SettingsSliderTile(
                    title: Text('显示区域'),
                    value: _option.area,
                    min: 0,
                    max: 1,
                    divisions: 8,
                    valueLabel: '${(_option.area * 100).round()}%',
                    onChanged: (value) {
                      _applyOption(_option.copyWith(area: value));
                      GStorage.putSetting<double>(
                          SettingsKeys.danmakuArea, value);
                    },
                  ),
                  SettingsSliderTile(
                    title: Text('行间距'),
                    value: _option.lineHeight,
                    min: 0,
                    max: 3,
                    divisions: 30,
                    valueLabel: _option.lineHeight.toStringAsFixed(1),
                    onChanged: (value) {
                      final lineHeight = double.parse(value.toStringAsFixed(1));
                      _applyOption(_option.copyWith(lineHeight: lineHeight));
                      GStorage.putSetting<double>(
                          SettingsKeys.danmakuLineHeight, lineHeight);
                    },
                  ),
                ]),
                const SizedBox(height: 24),
                ContentSection(
                  title: '弹幕类型',
                  child: Wrap(spacing: 8, runSpacing: 8, children: [
                    _typeChip('滚动', !_option.hideScroll, (show) {
                      _applyOption(_option.copyWith(hideScroll: !show));
                      GStorage.putSetting<bool>(
                          SettingsKeys.danmakuScroll, show);
                    }),
                    _typeChip('顶部', !_option.hideTop, (show) {
                      _applyOption(_option.copyWith(hideTop: !show));
                      GStorage.putSetting<bool>(SettingsKeys.danmakuTop, show);
                    }),
                    _typeChip('底部', !_option.hideBottom, (show) {
                      _applyOption(_option.copyWith(hideBottom: !show));
                      GStorage.putSetting<bool>(
                          SettingsKeys.danmakuBottom, show);
                    }),
                  ]),
                ),
              ],
            ),
            ListView(
              key: const PageStorageKey('danmaku-playback'),
              padding: materialBottomSheetContentPadding,
              children: [
                ContentSection.group(title: '速度', children: [
                  SettingsSliderTile(
                    title: Text('停留时间'),
                    value: _duration,
                    min: 2,
                    max: 16,
                    divisions: 14,
                    valueLabel: '${_duration.round()} 秒',
                    onChanged: (value) {
                      final duration = value.roundToDouble();
                      setState(() => _duration = duration);
                      GStorage.putSetting<double>(
                          SettingsKeys.danmakuDuration, duration);
                      widget.onUpdateDanmakuSpeed();
                    },
                  ),
                  SettingsTile.switchTile(
                    onToggle: (value) {
                      bool followSpeed = value ??
                          !GStorage.getSetting<bool>(
                              SettingsKeys.danmakuFollowSpeed);
                      GStorage.putSetting<bool>(
                          SettingsKeys.danmakuFollowSpeed, followSpeed);
                      widget.onUpdateDanmakuSpeed();
                      setState(() {});
                    },
                    title: Text('跟随视频倍速'),
                    initialValue: GStorage.getSetting<bool>(
                        SettingsKeys.danmakuFollowSpeed),
                  ),
                ]),
                const SizedBox(height: 24),
                ContentSection.group(title: '校准与过滤', children: [
                  const DanmakuChConvertTile(),
                  SettingsTile(
                    leading: Icons.sync_rounded,
                    title: const Text('时间校准'),
                    description: Text(formatDanmakuTimeOffset(
                      normalizeDanmakuTimeOffset(GStorage.getSetting<double>(
                          SettingsKeys.danmakuTimeOffset)),
                    )),
                    onPressed: (context) => Navigator.of(context)
                        .pop(_DanmakuSettingsDestination.timeOffset),
                  ),
                  SettingsTile(
                    leading: Icons.filter_alt_outlined,
                    title: const Text('屏蔽规则'),
                    description: const Text('关键词与正则表达式'),
                    onPressed: (context) => Navigator.of(context)
                        .pop(_DanmakuSettingsDestination.shield),
                  ),
                ]),
              ],
            ),
          ])),
        ],
      ),
    );
  }

  Widget _typeChip(String label, bool selected, ValueChanged<bool> onSelected) {
    return FilterChip(
        label: Text(label), selected: selected, onSelected: onSelected);
  }
}

class _MissingDandanCredentialsBanner extends StatelessWidget {
  const _MissingDandanCredentialsBanner({
    required this.onConfigure,
  });

  final VoidCallback onConfigure;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
      child: Material(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(
                Icons.vpn_key_off_rounded,
                size: 18,
                color: colors.onErrorContainer,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  dandanCredentialsMissingMessage,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onErrorContainer,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: onConfigure,
                style: TextButton.styleFrom(
                  foregroundColor: colors.onErrorContainer,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                child: const Text('前往配置'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
