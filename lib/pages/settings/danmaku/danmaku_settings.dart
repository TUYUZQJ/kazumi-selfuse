import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/pages/settings/danmaku/danmaku_ch_convert_tile.dart';
import 'package:kazumi/pages/settings/danmaku/dandan_credentials_settings_page.dart';
import 'package:kazumi/pages/player/controller/jellyfin_danmaku_matcher.dart';
import 'package:kazumi/pages/settings/danmaku/danmaku_server_settings_page.dart';
import 'package:kazumi/repositories/danmaku_source_memory_repository.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/dandan_credentials.dart';

class DanmakuSettingsPage extends StatefulWidget {
  const DanmakuSettingsPage({super.key});

  @override
  State<DanmakuSettingsPage> createState() => _DanmakuSettingsPageState();
}

class _DanmakuSettingsPageState extends State<DanmakuSettingsPage> {
  late double defaultDanmakuArea;
  late double defaultDanmakuOpacity;
  late double defaultDanmakuFontSize;
  late int defaultDanmakuFontWeight;
  late double defaultDanmakuDuration;
  late double defaultDanmakuLineHeight;
  late double defaultdanmakuBorderSize;
  late bool danmakuBorder;
  late bool danmakuTop;
  late bool danmakuBottom;
  late bool danmakuScroll;
  late bool danmakuColor;
  late bool danmakuMassive;
  late bool danmakuDeduplication;
  late bool pauseOnDanmakuEdit;
  final DanmakuSourceMemoryRepository _sourceMemoryRepository =
      DanmakuSourceMemoryRepository();
  final JellyfinDanmakuMemoryStore _jellyfinMemoryStore =
      JellyfinDanmakuMemoryStore();

  late bool danmakuBiliBiliSource;
  late bool danmakuGamerSource;
  late bool danmakuDanDanSource;
  late bool danmakuRememberSource;
  late bool danmakuFollowSpeed;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _loadSettingsFromStorage();
  }

  void _loadSettingsFromStorage() {
    final settingContext = SettingContext(
      compactLayout: MediaQuery.sizeOf(context).shortestSide < 600,
    );
    defaultDanmakuArea = GStorage.getSetting(SettingsKeys.danmakuArea);
    defaultDanmakuOpacity = GStorage.getSetting(SettingsKeys.danmakuOpacity);
    defaultDanmakuFontSize = GStorage.getSetting<double>(
        SettingsKeys.danmakuFontSize,
        context: settingContext);
    defaultDanmakuFontWeight =
        GStorage.getSetting(SettingsKeys.danmakuFontWeight);
    defaultDanmakuDuration = GStorage.getSetting(SettingsKeys.danmakuDuration);
    defaultDanmakuLineHeight =
        GStorage.getSetting(SettingsKeys.danmakuLineHeight);
    danmakuBorder = GStorage.getSetting(SettingsKeys.danmakuBorder);
    defaultdanmakuBorderSize =
        GStorage.getSetting(SettingsKeys.danmakuBorderSize);
    danmakuTop = GStorage.getSetting(SettingsKeys.danmakuTop);
    danmakuBottom = GStorage.getSetting(SettingsKeys.danmakuBottom);
    danmakuScroll = GStorage.getSetting(SettingsKeys.danmakuScroll);
    danmakuColor = GStorage.getSetting(SettingsKeys.danmakuColor);
    danmakuMassive = GStorage.getSetting(SettingsKeys.danmakuMassive);
    danmakuDeduplication =
        GStorage.getSetting<bool>(SettingsKeys.danmakuDeduplication);
    pauseOnDanmakuEdit =
        GStorage.getSetting<bool>(SettingsKeys.pauseOnDanmakuEdit);
    danmakuBiliBiliSource =
        GStorage.getSetting<bool>(SettingsKeys.danmakuBiliBiliSource);
    danmakuGamerSource =
        GStorage.getSetting<bool>(SettingsKeys.danmakuGamerSource);
    danmakuDanDanSource =
        GStorage.getSetting<bool>(SettingsKeys.danmakuDanDanSource);
    danmakuRememberSource =
        GStorage.getSetting<bool>(SettingsKeys.danmakuRememberSource);
    danmakuFollowSpeed =
        GStorage.getSetting<bool>(SettingsKeys.danmakuFollowSpeed);
  }

  Future<void> _showRememberedDanmakuSourcesDialog() async {
    var entries = _sourceMemoryRepository.listAll();
    await KazumiDialog.show<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            final mediaSize = MediaQuery.sizeOf(dialogContext);
            final dialogWidth =
                math.min(420.0, math.max(240.0, mediaSize.width - 80.0));
            final maxDialogHeight =
                (mediaSize.height * 0.55).clamp(160.0, 380.0);
            final listHeight = entries.isEmpty
                ? 96.0
                : (entries.length * 64.0).clamp(96.0, maxDialogHeight);

            return AlertDialog(
              title: const Text('已记忆的弹幕源'),
              content: SizedBox(
                width: dialogWidth,
                height: listHeight,
                child: entries.isEmpty
                    ? Center(
                        child: Text(
                          '暂无已记忆的番剧弹幕源',
                          style: Theme.of(dialogContext)
                              .textTheme
                              .bodyMedium
                              ?.copyWith(
                                color: Theme.of(dialogContext)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                        ),
                      )
                    : ListView.builder(
                        itemCount: entries.length,
                        itemExtent: 64,
                        itemBuilder: (_, index) {
                          final entry = entries[index];
                          final title = entry.seriesTitle.isNotEmpty
                              ? entry.seriesTitle
                              : entry.seriesKey;
                          final subtitle = entry.animeTitle.isNotEmpty
                              ? entry.animeTitle
                              : 'ID: ${entry.animeId}';
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: IconButton(
                              tooltip: '清除记忆',
                              icon: const Icon(Icons.delete_outline_rounded),
                              onPressed: () async {
                                await _sourceMemoryRepository
                                    .clear(entry.seriesKey);
                                entries = _sourceMemoryRepository.listAll();
                                if (dialogContext.mounted) {
                                  setDialogState(() {});
                                }
                                if (mounted) {
                                  setState(() {});
                                  KazumiDialog.showToast(
                                    context: context,
                                    message: '已清除该番的弹幕源记忆',
                                  );
                                }
                              },
                            ),
                          );
                        },
                      ),
              ),
              actions: [
                if (entries.isNotEmpty)
                  TextButton(
                    onPressed: () async {
                      await _sourceMemoryRepository.clearAll();
                      entries = const [];
                      if (dialogContext.mounted) {
                        setDialogState(() {});
                      }
                      if (mounted) {
                        setState(() {});
                        KazumiDialog.showToast(
                          context: context,
                          message: '已清除全部弹幕源记忆',
                        );
                      }
                    },
                    child: const Text('全部清除'),
                  ),
                TextButton(
                  onPressed: () =>
                      KazumiDialog.dismiss(context: dialogContext),
                  child: const Text('关闭'),
                ),
              ],
            );
          },
        );
      },
    );
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _clearJellyfinDanmakuMatchMemory() async {
    final count = _jellyfinMemoryStore.count();
    if (count == 0) {
      KazumiDialog.showToast(
        context: context,
        message: '暂无可清除的弹幕匹配记忆',
      );
      return;
    }
    final confirmed = await KazumiDialog.show<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('清除弹幕匹配记忆'),
            content: Text('确定清除全部 $count 条 Jellyfin 媒体库弹幕匹配记忆吗？清除后下次播放将重新自动匹配或手动选择。'),
            actions: [
              TextButton(
                onPressed: () =>
                    KazumiDialog.dismiss(context: dialogContext, popWith: false),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () =>
                    KazumiDialog.dismiss(context: dialogContext, popWith: true),
                child: const Text('清除'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed) return;
    await _jellyfinMemoryStore.clearAll();
    if (!mounted) return;
    setState(() {});
    KazumiDialog.showToast(
      context: context,
      message: '已清除弹幕匹配记忆',
    );
  }

  Future<void> resetDanmakuSettings() async {
    final bool shouldReset = await KazumiDialog.show<bool>(
          builder: (context) => AlertDialog(
            title: const Text('恢复默认弹幕设置'),
            content: const Text('弹幕来源、显示和样式设置将恢复为默认值，关键词屏蔽列表与已记忆的弹幕源不会被清空。'),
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

    await GStorage.resetDanmakuSettings();
    if (!mounted) return;
    setState(_loadSettingsFromStorage);
    KazumiDialog.showToast(message: '已恢复默认弹幕设置');
  }

  void updateDanmakuArea(double i) async {
    await GStorage.putSetting<double>(SettingsKeys.danmakuArea, i);
    setState(() {
      defaultDanmakuArea = i;
    });
  }

  void updateDanmakuOpacity(double i) async {
    await GStorage.putSetting<double>(SettingsKeys.danmakuOpacity, i);
    setState(() {
      defaultDanmakuOpacity = i;
    });
  }

  void updateDanmakuFontSize(double i) async {
    await GStorage.putSetting<double>(SettingsKeys.danmakuFontSize, i);
    setState(() {
      defaultDanmakuFontSize = i;
    });
  }

  void updateDanmakuDuration(double i) async {
    await GStorage.putSetting<double>(SettingsKeys.danmakuDuration, i);
    setState(() {
      defaultDanmakuDuration = i;
    });
  }

  void updateDanmakuLineHeight(double i) async {
    await GStorage.putSetting<double>(SettingsKeys.danmakuLineHeight, i);
    setState(() {
      defaultDanmakuLineHeight = i;
    });
  }

  void updateDanmakuFontWeight(int i) async {
    await GStorage.putSetting<int>(SettingsKeys.danmakuFontWeight, i);
    setState(() {
      defaultDanmakuFontWeight = i;
    });
  }

  void updateDanmakuBorderSize(double i) async {
    await GStorage.putSetting<double>(SettingsKeys.danmakuBorderSize, i);
    setState(() {
      defaultdanmakuBorderSize = i;
    });
  }

  @override
  Widget build(BuildContext context) {
    final rememberedCount = _sourceMemoryRepository.count();
    final jellyfinMemoryCount = _jellyfinMemoryStore.count();
    final dandanCredentialsStatus = switch (resolveDandanCredentials().source) {
      DandanCredentialsSource.runtime => '已配置（运行时）',
      DandanCredentialsSource.compileTime => '已配置（编译期内置）',
      DandanCredentialsSource.none => '未配置，弹幕不可用，点击填写',
    };
    return SettingsDetailScaffold(
      title: const Text('弹幕设置'),
      body: SettingsList(
        sections: [
          SettingsSection(
            title: Text('弹幕来源'),
            tiles: [
              SettingsTile.switchTile(
                leading: Icons.live_tv_rounded,
                onToggle: (value) async {
                  danmakuBiliBiliSource = value ?? !danmakuBiliBiliSource;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.danmakuBiliBiliSource,
                      danmakuBiliBiliSource);
                  setState(() {});
                },
                title: Text('BiliBili'),
                initialValue: danmakuBiliBiliSource,
              ),
              SettingsTile.switchTile(
                leading: Icons.sports_esports_rounded,
                onToggle: (value) async {
                  danmakuGamerSource = value ?? !danmakuGamerSource;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.danmakuGamerSource, danmakuGamerSource);
                  setState(() {});
                },
                title: Text('Gamer'),
                initialValue: danmakuGamerSource,
              ),
              SettingsTile.switchTile(
                leading: Icons.forum_rounded,
                onToggle: (value) async {
                  danmakuDanDanSource = value ?? !danmakuDanDanSource;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.danmakuDanDanSource, danmakuDanDanSource);
                  setState(() {});
                },
                title: Text('弹弹play'),
                initialValue: danmakuDanDanSource,
              ),
              SettingsTile(
                leading: Icons.vpn_key_rounded,
                title: const Text('弹幕服务凭据'),
                description: Text(dandanCredentialsStatus),
                trailing: const Icon(Icons.chevron_right_rounded),
                onPressed: (_) async {
                  await context.pushNamed(
                    DandanCredentialsSettingsPage.routePath,
                  );
                  if (mounted) {
                    setState(() {});
                  }
                },
              ),
              SettingsTile(
                leading: Icons.dns_rounded,
                title: const Text('弹幕服务地址'),
                description: const Text('官方弹弹play 需要凭据；自建 danmu_api 无需凭据'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onPressed: (_) async {
                  await context.pushNamed(DanmakuServerSettingsPage.routePath);
                  if (mounted) {
                    setState(() {});
                  }
                },
              ),              SettingsTile.switchTile(
                leading: Icons.bookmark_added_rounded,
                onToggle: (value) async {
                  danmakuRememberSource = value ?? !danmakuRememberSource;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.danmakuRememberSource,
                      danmakuRememberSource);
                  setState(() {});
                },
                title: const Text('自动沿用手动弹幕源'),
                description: const Text('切换同一部番的下一集时自动沿用上次手动选定的弹幕源'),
                initialValue: danmakuRememberSource,
              ),
              SettingsTile(
                leading: Icons.bookmarks_rounded,
                title: const Text('已记忆的弹幕源'),
                description: Text(
                  rememberedCount == 0
                      ? '暂无已记忆的番剧弹幕源'
                      : '已记忆 $rememberedCount 部番剧，可单独或全部清除',
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onPressed: (_) => _showRememberedDanmakuSourcesDialog(),
              ),
              SettingsTile(
                key: const Key('clear_jellyfin_danmaku_memory_tile'),
                leading: Icons.delete_sweep_rounded,
                title: const Text('清除弹幕匹配记忆'),
                description: Text(
                  jellyfinMemoryCount == 0
                      ? '暂无 Jellyfin 媒体库弹幕匹配记忆'
                      : '已记忆 $jellyfinMemoryCount 条 Jellyfin 弹幕匹配，点击清除',
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onPressed: (_) => _clearJellyfinDanmakuMatchMemory(),
              ),
            ],
          ),
          SettingsSection(
            title: Text('弹幕屏蔽'),
            tiles: [
              SettingsTile(
                leading: Icons.block_rounded,
                onPressed: (_) {
                  context.pushNamed('/settings/danmaku/shield');
                },
                title: Text('关键词屏蔽'),
              ),
            ],
          ),
          SettingsSection(
            title: Text('弹幕显示'),
            tiles: [
              const DanmakuChConvertTile(),
              SettingsSliderTile(
                leading: Icons.crop_free_rounded,
                title: Text('弹幕区域'),
                value: defaultDanmakuArea,
                min: 0,
                max: 1,
                divisions: 8,
                valueLabel: '${(defaultDanmakuArea * 100).round()}%',
                onChanged: updateDanmakuArea,
              ),
              SettingsSliderTile(
                leading: Icons.timer_rounded,
                title: Text('弹幕持续时间'),
                value: defaultDanmakuDuration,
                min: 2,
                max: 16,
                divisions: 14,
                valueLabel: '${defaultDanmakuDuration.round()} 秒',
                onChanged: (value) =>
                    updateDanmakuDuration(value.roundToDouble()),
              ),
              SettingsSliderTile(
                leading: Icons.format_line_spacing_rounded,
                title: Text('弹幕行高'),
                value: defaultDanmakuLineHeight,
                min: 0,
                max: 3,
                divisions: 30,
                valueLabel: defaultDanmakuLineHeight.toStringAsFixed(1),
                onChanged: (value) => updateDanmakuLineHeight(
                    double.parse(value.toStringAsFixed(1))),
              ),
              SettingsTile.switchTile(
                leading: Icons.speed_rounded,
                onToggle: (value) async {
                  danmakuFollowSpeed = value ?? !danmakuFollowSpeed;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.danmakuFollowSpeed, danmakuFollowSpeed);
                  setState(() {});
                },
                title: Text('弹幕跟随视频倍速'),
                description: Text('开启后弹幕速度会随视频倍速而改变'),
                initialValue: danmakuFollowSpeed,
              ),
              SettingsTile.switchTile(
                leading: Icons.vertical_align_top_rounded,
                onToggle: (value) async {
                  danmakuTop = value ?? !danmakuTop;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.danmakuTop, danmakuTop);
                  setState(() {});
                },
                title: Text('顶部弹幕'),
                initialValue: danmakuTop,
              ),
              SettingsTile.switchTile(
                leading: Icons.vertical_align_bottom_rounded,
                onToggle: (value) async {
                  danmakuBottom = value ?? !danmakuBottom;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.danmakuBottom, danmakuBottom);
                  setState(() {});
                },
                title: Text('底部弹幕'),
                initialValue: danmakuBottom,
              ),
              SettingsTile.switchTile(
                leading: Icons.swap_horiz_rounded,
                onToggle: (value) async {
                  danmakuScroll = value ?? !danmakuScroll;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.danmakuScroll, danmakuScroll);
                  setState(() {});
                },
                title: Text('滚动弹幕'),
                initialValue: danmakuScroll,
              ),
              SettingsTile.switchTile(
                leading: Icons.layers_rounded,
                onToggle: (value) async {
                  danmakuMassive = value ?? !danmakuMassive;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.danmakuMassive, danmakuMassive);
                  setState(() {});
                },
                title: Text('海量弹幕'),
                description: Text('弹幕过多时进行叠加绘制'),
                initialValue: danmakuMassive,
              ),
              SettingsTile.switchTile(
                leading: Icons.filter_alt_rounded,
                onToggle: (value) async {
                  danmakuDeduplication = value ?? !danmakuDeduplication;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.danmakuDeduplication, danmakuDeduplication);
                  setState(() {});
                },
                title: Text('弹幕去重'),
                description: Text('相同内容弹幕过多时合并为一条弹幕'),
                initialValue: danmakuDeduplication,
              ),
              SettingsTile.switchTile(
                leading: Icons.pause_circle_outline_rounded,
                onToggle: (value) async {
                  pauseOnDanmakuEdit = value ?? !pauseOnDanmakuEdit;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.pauseOnDanmakuEdit, pauseOnDanmakuEdit);
                  setState(() {});
                },
                title: Text('编辑弹幕时暂停播放'),
                description: Text('聚焦弹幕输入框时暂停，输入结束后继续；一起看房间内不生效'),
                initialValue: pauseOnDanmakuEdit,
              ),
            ],
          ),
          SettingsSection(
            title: Text('弹幕样式'),
            tiles: [
              SettingsTile.switchTile(
                leading: Icons.border_color_rounded,
                onToggle: (value) async {
                  danmakuBorder = value ?? !danmakuBorder;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.danmakuBorder, danmakuBorder);
                  setState(() {});
                },
                title: Text('弹幕描边'),
                initialValue: danmakuBorder,
              ),
              SettingsSliderTile(
                leading: Icons.line_weight_rounded,
                title: Text('弹幕描边粗细'),
                value: defaultdanmakuBorderSize,
                min: 0.1,
                max: 3,
                divisions: 29,
                valueLabel: defaultdanmakuBorderSize.toStringAsFixed(1),
                onChanged: (value) => updateDanmakuBorderSize(
                    double.parse(value.toStringAsFixed(1))),
              ),
              SettingsTile.switchTile(
                leading: Icons.palette_rounded,
                onToggle: (value) async {
                  danmakuColor = value ?? !danmakuColor;
                  await GStorage.putSetting<bool>(
                      SettingsKeys.danmakuColor, danmakuColor);
                  setState(() {});
                },
                title: Text('弹幕颜色'),
                initialValue: danmakuColor,
              ),
              SettingsSliderTile(
                leading: Icons.format_size_rounded,
                title: Text('字体大小'),
                value: defaultDanmakuFontSize,
                min: 10,
                max: 48,
                valueLabel: '${defaultDanmakuFontSize.floor()}',
                onChanged: (value) =>
                    updateDanmakuFontSize(value.floorToDouble()),
              ),
              SettingsSliderTile(
                leading: Icons.format_bold_rounded,
                title: Text('字体字重'),
                value: defaultDanmakuFontWeight.toDouble(),
                min: 1,
                max: 9,
                divisions: 8,
                valueLabel: '$defaultDanmakuFontWeight',
                onChanged: (value) => updateDanmakuFontWeight(value.toInt()),
              ),
              SettingsSliderTile(
                leading: Icons.opacity_rounded,
                title: Text('弹幕不透明度'),
                value: defaultDanmakuOpacity,
                min: 0.1,
                max: 1,
                valueLabel: '${(defaultDanmakuOpacity * 100).round()}%',
                onChanged: (value) => updateDanmakuOpacity(
                    double.parse(value.toStringAsFixed(2))),
              ),
            ],
          ),
          SettingsSection(
            tiles: [
              SettingsTile(
                leading: Icons.settings_backup_restore_rounded,
                onPressed: (_) => resetDanmakuSettings(),
                title: Text('恢复默认设置'),
                description: Text('将弹幕相关设置恢复为默认值'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
