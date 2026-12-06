import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/settings/settings_dropdown_tile.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/modules/collect/collect_layout.dart';
import 'package:kazumi/pages/router.dart';
import 'package:kazumi/services/platform/android_caption_bar.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/device.dart';

class InterfaceSettingsPage extends StatefulWidget {
  const InterfaceSettingsPage({super.key});

  @override
  State<InterfaceSettingsPage> createState() => _InterfaceSettingsPageState();
}

class _InterfaceSettingsPageState extends State<InterfaceSettingsPage> {
  late bool showRating;
  late String defaultPage;
  late bool _navigationSwipe;
  late CollectLayout _defaultCollectLayout;
  late bool _featureNewHome;
  late bool _featureCapsuleAppBar;
  late bool _featureCompactHud;
  late bool _featureWavyProgress;
  late bool _featureImmersiveBars;
  bool _savingCollectLayout = false;
  static const _exitBehaviorTitles = ['退出 Kazumi', '最小化至托盘', '每次都询问'];
  int _exitBehavior = GStorage.getSetting(SettingsKeys.exitBehavior)
      .clamp(0, _exitBehaviorTitles.length - 1);

  static const Map<String, String> defaultPageMap = {
    '/tab/popular/': '推荐',
    '/tab/timeline/': '时间表',
    '/tab/collect/': '追番',
    '/tab/library/': '媒体库',
    '/tab/my/': '我的',
  };

  @override
  void initState() {
    super.initState();
    showRating = GStorage.getSetting(SettingsKeys.showRating);
    defaultPage = GStorage.getSetting(SettingsKeys.defaultStartupPage);
    _navigationSwipe = GStorage.getSetting(SettingsKeys.navigationSwipe);
    _defaultCollectLayout = CollectLayout.fromValue(
      GStorage.getSetting(SettingsKeys.defaultCollectLayout),
    );
    _featureNewHome = GStorage.getSetting(SettingsKeys.featureNewHome);
    _featureCapsuleAppBar =
        GStorage.getSetting(SettingsKeys.featureCapsuleAppBar);
    _featureCompactHud = GStorage.getSetting(SettingsKeys.featureCompactHud);
    _featureWavyProgress =
        GStorage.getSetting(SettingsKeys.featureWavyProgress);
    _featureImmersiveBars =
        GStorage.getSetting(SettingsKeys.featureImmersiveBars);
  }

  void updateDefaultPage(String page) {
    GStorage.putSetting(SettingsKeys.defaultStartupPage, page);
    setState(() {
      defaultPage = page;
    });
  }

  Future<void> _updateDefaultCollectLayout(CollectLayout layout) async {
    if (_savingCollectLayout || layout == _defaultCollectLayout) return;
    setState(() => _savingCollectLayout = true);
    try {
      await GStorage.putSetting(SettingsKeys.defaultCollectLayout, layout.name);
      if (mounted) setState(() => _defaultCollectLayout = layout);
    } catch (_) {
      if (mounted) KazumiDialog.showToast(message: '追番默认布局保存失败，请重试');
    } finally {
      if (mounted) setState(() => _savingCollectLayout = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeMenu = resolveActiveMenuRoute();
    final startupTile = SettingsDropdownTile<String>(
      leading: Icons.home_rounded,
      title: const Text('启动界面设置'),
      description: const Text('设置应用开启时的默认页面'),
      value: defaultPage,
      options: defaultPageMap,
      fallbackLabel: '推荐',
      onChanged: updateDefaultPage,
    );
    final navigationTile = SettingsTile(
      leading: Icons.view_carousel_outlined,
      title: const Text('导航栏'),
      description: const Text('自定义导航栏标签顺序与显隐'),
      value: Text('${activeMenu.menuList.length}/${menu.menuList.length}'),
      trailing: const Icon(Icons.chevron_right_rounded, size: 20),
      onPressed: (_) async {
        await context.pushNamed('/settings/interface/navigation');
        if (mounted) setState(() {});
      },
    );
    final navigationSwipeTile = SettingsTile.switchTile(
      leading: Icons.swipe_rounded,
      onToggle: (value) async {
        final next = value ?? !_navigationSwipe;
        setState(() => _navigationSwipe = next);
        await GStorage.putSetting(SettingsKeys.navigationSwipe, next);
      },
      title: const Text('左右滑动切换导航'),
      description: const Text('在页面内容区域左右滑动切换相邻导航标签（内层横向列表优先）'),
      initialValue: _navigationSwipe,
    );
    final displayTiles = [
      SettingsDropdownTile<CollectLayout>(
        leading: Icons.view_agenda_rounded,
        title: const Text('追番默认布局'),
        description: const Text('下次打开追番页时使用，页面内切换不会改变此设置'),
        enabled: !_savingCollectLayout,
        value: _defaultCollectLayout,
        options: {
          for (final layout in CollectLayout.values) layout: layout.label,
        },
        onChanged: _updateDefaultCollectLayout,
      ),
      SettingsTile.switchTile(
        leading: Icons.star_rounded,
        onToggle: (value) async {
          showRating = value ?? !showRating;
          await GStorage.putSetting(SettingsKeys.showRating, showRating);
          setState(() {});
        },
        title: Text('显示评分'),
        description: Text('关闭后隐藏概览和番剧列表中的评分信息'),
        initialValue: showRating,
      ),
    ];
    final featureEnhancementSection = SettingsSection(
      title: const Text('界面增强'),
      tiles: [
        SettingsTile.switchTile(
          leading: Icons.explore_outlined,
          onToggle: (value) async {
            final next = value ?? !_featureNewHome;
            setState(() => _featureNewHome = next);
            await GStorage.putSetting(SettingsKeys.featureNewHome, next);
          },
          title: const Text('新发现页'),
          description: const Text('推荐页采用深夜蓝发现页布局；关闭时使用经典番剧网格'),
          initialValue: _featureNewHome,
        ),
        SettingsTile.switchTile(
          leading: Icons.rounded_corner_rounded,
          onToggle: (value) async {
            final next = value ?? !_featureCapsuleAppBar;
            setState(() => _featureCapsuleAppBar = next);
            await GStorage.putSetting(SettingsKeys.featureCapsuleAppBar, next);
          },
          title: const Text('胶囊样式'),
          description: const Text('顶栏与导航栏采用浮动胶囊样式；关闭时使用经典样式'),
          initialValue: _featureCapsuleAppBar,
        ),
        SettingsTile.switchTile(
          leading: Icons.tune_rounded,
          onToggle: (value) async {
            final next = value ?? !_featureCompactHud;
            setState(() => _featureCompactHud = next);
            await GStorage.putSetting(SettingsKeys.featureCompactHud, next);
          },
          title: const Text('精简播放提示'),
          description: const Text('播放器亮度、音量与倍速提示采用精简轻量样式'),
          initialValue: _featureCompactHud,
        ),
        SettingsTile.switchTile(
          leading: Icons.waves_rounded,
          onToggle: (value) async {
            final next = value ?? !_featureWavyProgress;
            setState(() => _featureWavyProgress = next);
            await GStorage.putSetting(SettingsKeys.featureWavyProgress, next);
          },
          title: const Text('波浪进度条'),
          description: const Text('下载、追番同步、插件测试与推荐页加载使用波浪进度指示器'),
          initialValue: _featureWavyProgress,
        ),
        SettingsTile.switchTile(
          leading: Icons.fit_screen_rounded,
          onToggle: (value) async {
            final next = value ?? !_featureImmersiveBars;
            setState(() => _featureImmersiveBars = next);
            await GStorage.putSetting(SettingsKeys.featureImmersiveBars, next);
            await AndroidCaptionBar.setEnabled(next);
          },
          title: const Text('沉浸式标题栏（Android 16）'),
          description:
              const Text('适配 Android 15/16 融合式透明标题栏与全屏顶部留白；关闭时保持默认行为'),
          initialValue: _featureImmersiveBars,
        ),
      ],
    );
    final desktop = isDesktop();
    return SettingsDetailScaffold(
      title: Text('界面设置'),
      body: SettingsList(
        sections: [
          if (!desktop) ...[
            SettingsSection(
              title: const Text('界面与展示'),
              tiles: [
                startupTile,
                navigationTile,
                navigationSwipeTile,
                ...displayTiles,
              ],
            ),
            featureEnhancementSection,
          ] else ...[
            SettingsSection(title: const Text('启动'), tiles: [startupTile]),
            SettingsSection(
              title: const Text('展示信息'),
              tiles: [navigationTile, navigationSwipeTile, ...displayTiles],
            ),
            featureEnhancementSection,
            SettingsSection(
              title: const Text('窗口行为'),
              tiles: [
                SettingsDropdownTile<int>(
                  leading: Icons.exit_to_app_rounded,
                  title: const Text('关闭窗口时'),
                  description: const Text('设置点击窗口关闭按钮后的行为'),
                  value: _exitBehavior,
                  options: {
                    for (var i = 0; i < _exitBehaviorTitles.length; i++)
                      i: _exitBehaviorTitles[i],
                  },
                  onChanged: (value) {
                    setState(() => _exitBehavior = value);
                    GStorage.putSetting(SettingsKeys.exitBehavior, value);
                  },
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
