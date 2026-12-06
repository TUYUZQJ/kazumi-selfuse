import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/pages/menu/menu.dart';
import 'package:kazumi/pages/menu/route_visibility.dart';
import 'package:kazumi/pages/menu/tab_swipe_bridge.dart';
import 'package:kazumi/pages/router.dart';
import 'package:kazumi/pages/settings/interface_settings.dart';
import 'package:kazumi/pages/settings/settings_search_index.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

Future<void> _setSetting<T>(
  WidgetTester tester,
  SettingKey<T> key,
  T value,
) async {
  await tester.runAsync(() async {
    await GStorage.putSetting(key, value);
    await Future<void>.delayed(const Duration(milliseconds: 20));
  });
}

Future<void> _resetNavSettings(WidgetTester tester) async {
  await tester.runAsync(() async {
    await resetNavigationTabPreferences();
    await GStorage.putSetting(SettingsKeys.navigationSwipe, true);
    await GStorage.putSetting(SettingsKeys.featureCapsuleAppBar, false);
    await GStorage.putSetting(SettingsKeys.featureNewHome, false);
    await Future<void>.delayed(const Duration(milliseconds: 20));
  });
}

/// 可观测生命周期、滚动位置与 [RouteVisibility] 状态的测试 Tab 页面。
class _StatefulScrollTab extends StatefulWidget {
  const _StatefulScrollTab({
    required this.id,
    required this.controller,
    required this.onInit,
    required this.onCoveredChanged,
  });

  final String id;
  final ScrollController controller;
  final VoidCallback onInit;
  final ValueChanged<bool> onCoveredChanged;

  @override
  State<_StatefulScrollTab> createState() => _StatefulScrollTabState();
}

class _StatefulScrollTabState extends State<_StatefulScrollTab> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  Widget build(BuildContext context) {
    final covered = RouteVisibility.isCoveredOf(context);
    widget.onCoveredChanged(covered);
    return ListView.builder(
      key: ValueKey('vertical-list-${widget.id}'),
      controller: widget.controller,
      itemCount: 40,
      itemExtent: 80,
      itemBuilder: (context, index) => ListTile(
        title: Text('${widget.id}-item-$index'),
      ),
    );
  }
}

/// 模拟发现页横滑推荐行 + 可滑动空白内容区的测试页面。
class _HorizontalRailTab extends StatelessWidget {
  const _HorizontalRailTab({
    required this.railController,
    required this.chipController,
  });

  final ScrollController railController;
  final ScrollController chipController;

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        const SizedBox(
          height: 120,
          child: Center(child: Text('tab-body-area')),
        ),
        SizedBox(
          height: 52,
          child: SingleChildScrollView(
            key: const ValueKey('inner-chip-bar'),
            controller: chipController,
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < 12; i++)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Chip(label: Text('芯片$i')),
                  ),
              ],
            ),
          ),
        ),
        SizedBox(
          height: 220,
          child: ListView.separated(
            key: const ValueKey('inner-horizontal-rail'),
            controller: railController,
            scrollDirection: Axis.horizontal,
            itemCount: 15,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (context, index) => Container(
              width: 140,
              color: Colors.blueGrey.shade200,
              alignment: Alignment.center,
              child: Text('横滑卡片-$index'),
            ),
          ),
        ),
      ],
    );
  }
}

/// 模拟本地文件页带 Dismissible 左滑删除行的测试页面。
class _DismissibleTab extends StatelessWidget {
  const _DismissibleTab({required this.onDismissAttempt});

  final VoidCallback onDismissAttempt;

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        const SizedBox(
          height: 120,
          child: Center(child: Text('dismissible-header')),
        ),
        Dismissible(
          key: const ValueKey('local-row-1'),
          direction: DismissDirection.endToStart,
          confirmDismiss: (_) async {
            onDismissAttempt();
            return false;
          },
          child: const SizedBox(
            height: 88,
            child: ColoredBox(
              color: Colors.black12,
              child: Center(child: Text('本地视频记录-1')),
            ),
          ),
        ),
      ],
    );
  }
}

/// 模拟时间表 / 追番的全屏内层 TabBarView（接入 TabSwipeBoundaryBridge）。
class _NestedTabBarViewTab extends StatefulWidget {
  const _NestedTabBarViewTab({
    required this.initialInnerIndex,
    required this.onInnerIndexChanged,
  });

  final int initialInnerIndex;
  final ValueChanged<int> onInnerIndexChanged;

  @override
  State<_NestedTabBarViewTab> createState() => _NestedTabBarViewTabState();
}

class _NestedTabBarViewTabState extends State<_NestedTabBarViewTab>
    with SingleTickerProviderStateMixin {
  late final TabController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TabController(
      length: 3,
      initialIndex: widget.initialInnerIndex,
      vsync: this,
    )..addListener(_handleChange);
  }

  void _handleChange() {
    if (!_controller.indexIsChanging) {
      widget.onInnerIndexChanged(_controller.index);
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_handleChange);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TabSwipeBoundaryBridge(
      builder: (context, physics) => TabBarView(
        controller: _controller,
        physics: physics,
        children: const [
          Center(child: Text('inner-tab-0')),
          Center(child: Text('inner-tab-1')),
          Center(child: Text('inner-tab-2')),
        ],
      ),
    );
  }
}

Module _buildShellTestModule({
  required TabPageBuilder tabPageBuilder,
}) {
  return createModule(
    register: (c) {
      c.route(
        '/tab',
        child: (context, state) => ScaffoldMenu(
          location: state.uri.path,
          tabPageBuilder: tabPageBuilder,
        ),
        children: (sub) {
          for (final item in menu.menuList) {
            sub.route(
              '${item.path}/',
              child: (context, state) =>
                  Center(child: Text('router-outlet:${item.id}')),
            );
          }
        },
      );
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late PathProviderPlatform originalPathProvider;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('kazumi_nav_swipe_test_');
    originalPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPathProvider(tempDir.path);
    Hive.init(tempDir.path);
    await GStorage.init();
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPathProvider;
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

  group('SettingsKeys.navigationSwipe & search index', () {
    test('navigationSwipe key is registered in SettingsKeys.all with default true',
        () {
      expect(SettingsKeys.all, contains(SettingsKeys.navigationSwipe));
      expect(
        SettingsKeys.byGroup(SettingGroup.interface),
        contains(SettingsKeys.navigationSwipe),
      );
      expect(SettingsKeys.navigationSwipe.name, 'navigationSwipe');
      expect(SettingsKeys.navigationSwipe.group, SettingGroup.interface);
      expect(SettingsKeys.navigationSwipe.defaultValue, isTrue);
    });

    test('settings search index finds 左右滑动切换导航 via Chinese, English, and pinyin',
        () {
      for (final query in ['左右滑动', '滑动切换', 'swipe', 'zyhd', 'hdqh']) {
        final hits = searchSettings(query);
        expect(
          hits.any((r) => r.entry.id == 'interface.navigation_swipe'),
          isTrue,
          reason: 'query "$query" should match interface.navigation_swipe',
        );
      }
    });

    testWidgets('InterfaceSettingsPage toggles 左右滑动切换导航 and persists value', (
      tester,
    ) async {
      await _resetNavSettings(tester);
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        const MaterialApp(home: InterfaceSettingsPage()),
      );
      await tester.pumpAndSettle();

      final titleFinder = find.text('左右滑动切换导航');
      expect(titleFinder, findsOneWidget);
      final tileFinder = find.ancestor(
        of: titleFinder,
        matching: find.byType(SettingsTile<dynamic>),
      );
      final initialSwitch = tester.widget<Switch>(
        find.descendant(of: tileFinder, matching: find.byType(Switch)),
      );
      expect(initialSwitch.value, isTrue);

      Future<void> toggleNavigationSwipeAndWait(
        Switch widget,
        bool expected,
      ) async {
        await tester.runAsync(() async {
          widget.onChanged!(expected);
        });
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (true) {
          await tester.pump();
          final currentSwitch = tester.widget<Switch>(
            find.descendant(of: tileFinder, matching: find.byType(Switch)),
          );
          if (GStorage.getSetting(SettingsKeys.navigationSwipe) == expected &&
              currentSwitch.value == expected) {
            break;
          }
          if (DateTime.now().isAfter(deadline)) {
            fail('Timed out waiting for navigationSwipe to become $expected');
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        await tester.pumpAndSettle();
      }

      await toggleNavigationSwipeAndWait(initialSwitch, false);
      expect(GStorage.getSetting(SettingsKeys.navigationSwipe), isFalse);

      final offSwitch = tester.widget<Switch>(
        find.descendant(of: tileFinder, matching: find.byType(Switch)),
      );
      expect(offSwitch.value, isFalse);

      await toggleNavigationSwipeAndWait(offSwitch, true);
      expect(GStorage.getSetting(SettingsKeys.navigationSwipe), isTrue);
    });
  });

  group('ScaffoldMenu swipe navigation behavior', () {
    testWidgets(
      '1. swiping horizontally switches adjacent tabs with interactive drag feedback and syncs bottom bar',
      (tester) async {
        await _resetNavSettings(tester);
        tester.view.physicalSize = const Size(400, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final module = _buildShellTestModule(
          tabPageBuilder: (context, item) => ColoredBox(
            color: Colors.white,
            child: Center(child: Text('swipe-page:${item.id}')),
          ),
        );

        await tester.pumpWidget(
          ModularApp(
            module: module,
            initialRoute: '/tab/popular/',
            child: Builder(
              builder: (context) => MaterialApp.router(
                routerConfig: ModularApp.routerConfigOf(context),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(PageView), findsOneWidget);
        expect(find.text('swipe-page:popular'), findsOneWidget);
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          0,
        );

        // 验证拖动中途有实时跟手位移（并非松手才突变）。
        final pageView = tester.widget<PageView>(find.byType(PageView));
        final controller = pageView.controller!;
        final gesture = await tester.startGesture(const Offset(320, 400));
        await gesture.moveBy(const Offset(-120, 0));
        await tester.pump();
        expect(controller.page, greaterThan(0.1));
        expect(controller.page, lessThan(0.9));
        // 继续拖过半屏后松手，切到时间表（index 1）。
        await gesture.moveBy(const Offset(-160, 0));
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();

        expect(find.text('swipe-page:timeline'), findsOneWidget);
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          1,
        );

        // 向右滑回推荐（index 0）。
        await tester.drag(find.byType(PageView), const Offset(300, 0));
        await tester.pumpAndSettle();
        expect(find.text('swipe-page:popular'), findsOneWidget);
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          0,
        );
      },
    );

    testWidgets('2. first and last tabs do not wrap around or throw on boundary swipes', (
      tester,
    ) async {
      await _resetNavSettings(tester);
      tester.view.physicalSize = const Size(400, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final module = _buildShellTestModule(
        tabPageBuilder: (context, item) =>
            Center(child: Text('swipe-page:${item.id}')),
      );

      await tester.pumpWidget(
        ModularApp(
          module: module,
          initialRoute: '/tab/popular/',
          child: Builder(
            builder: (context) => MaterialApp.router(
              routerConfig: ModularApp.routerConfigOf(context),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 首页（index 0）向右滑 -> 保持在 index 0。
      await tester.drag(find.byType(PageView), const Offset(320, 0));
      await tester.pumpAndSettle();
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        0,
      );
      expect(find.text('swipe-page:popular'), findsOneWidget);

      // 跳到末页（我的，index 4），向左滑 -> 保持在 index 4。
      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        4,
      );
      expect(find.text('swipe-page:my'), findsOneWidget);

      await tester.drag(find.byType(PageView), const Offset(-320, 0));
      await tester.pumpAndSettle();
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        4,
      );
      expect(find.text('swipe-page:my'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      '3. disabling navigationSwipe restores RouterOutlet with zero swipe switching and live toggle syncs current tab',
      (tester) async {
        await _resetNavSettings(tester);
        await _setSetting(tester, SettingsKeys.navigationSwipe, false);
        tester.view.physicalSize = const Size(400, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final module = _buildShellTestModule(
          tabPageBuilder: (context, item) =>
              Center(child: Text('swipe-page:${item.id}')),
        );

        await tester.pumpWidget(
          ModularApp(
            module: module,
            initialRoute: '/tab/popular/',
            child: Builder(
              builder: (context) => MaterialApp.router(
                routerConfig: ModularApp.routerConfigOf(context),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 开关关闭 -> 使用原生 RouterOutlet，无 PageView。
        expect(find.byType(PageView), findsNothing);
        expect(find.text('router-outlet:popular'), findsOneWidget);

        // 内容区左滑不应触发 Tab 切换。
        await tester.drag(
          find.text('router-outlet:popular'),
          const Offset(-320, 0),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          0,
        );
        expect(find.text('router-outlet:popular'), findsOneWidget);

        // 点击底栏仍正常切换。
        await tester.tap(find.text('追番'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          2,
        );
        expect(find.text('router-outlet:collect'), findsOneWidget);

        // 运行时开启开关 -> 保持在当前 Tab（index 2），立即可滑屏。
        await _setSetting(tester, SettingsKeys.navigationSwipe, true);
        await tester.pumpAndSettle();
        expect(find.byType(PageView), findsOneWidget);
        expect(find.text('swipe-page:collect'), findsOneWidget);

        // 滑到媒体库（index 3），再实时关闭开关 -> RouterOutlet 同步停留在媒体库。
        await tester.drag(find.byType(PageView), const Offset(-320, 0));
        await tester.pumpAndSettle();
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          3,
        );

        await _setSetting(tester, SettingsKeys.navigationSwipe, false);
        await tester.pumpAndSettle();
        expect(find.byType(PageView), findsNothing);
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          3,
        );
        expect(find.text('router-outlet:library'), findsOneWidget);
      },
    );

    testWidgets(
      '4a. inner horizontal ListView rail and chip bar absorb horizontal drags without switching outer tab',
      (tester) async {
        await _resetNavSettings(tester);
        tester.view.physicalSize = const Size(400, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final railController = ScrollController();
        final chipController = ScrollController();
        addTearDown(railController.dispose);
        addTearDown(chipController.dispose);

        final module = _buildShellTestModule(
          tabPageBuilder: (context, item) {
            if (item.id == 'popular') {
              return _HorizontalRailTab(
                railController: railController,
                chipController: chipController,
              );
            }
            return Center(child: Text('swipe-page:${item.id}'));
          },
        );

        await tester.pumpWidget(
          ModularApp(
            module: module,
            initialRoute: '/tab/popular/',
            child: Builder(
              builder: (context) => MaterialApp.router(
                routerConfig: ModularApp.routerConfigOf(context),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 在内层横向番剧推荐行上向左滑 -> 只滚动内层列表，绝不切到时间表 Tab。
        expect(railController.offset, 0);
        await tester.drag(
          find.byKey(const ValueKey('inner-horizontal-rail')),
          const Offset(-300, 0),
        );
        await tester.pumpAndSettle();
        expect(railController.offset, greaterThan(100));
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          0,
        );

        // 在内层横向芯片栏上向左滑 -> 只滚动芯片栏，绝不切 Tab。
        expect(chipController.offset, 0);
        await tester.drag(
          find.byKey(const ValueKey('inner-chip-bar')),
          const Offset(-260, 0),
        );
        await tester.pumpAndSettle();
        expect(chipController.offset, greaterThan(50));
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          0,
        );

        // 在非横滑的空白内容区向左滑 -> 正常切到相邻 Tab（时间表，index 1）。
        await tester.drag(find.text('tab-body-area'), const Offset(-320, 0));
        await tester.pumpAndSettle();
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          1,
        );
        expect(find.text('swipe-page:timeline'), findsOneWidget);
      },
    );

    testWidgets(
      '4b. inner Dismissible row wins horizontal swipe-to-delete without switching outer tab',
      (tester) async {
        await _resetNavSettings(tester);
        tester.view.physicalSize = const Size(400, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        var dismissAttempts = 0;
        final module = _buildShellTestModule(
          tabPageBuilder: (context, item) {
            if (item.id == 'library') {
              return _DismissibleTab(
                onDismissAttempt: () => dismissAttempts++,
              );
            }
            return Center(child: Text('swipe-page:${item.id}'));
          },
        );

        await tester.pumpWidget(
          ModularApp(
            module: module,
            initialRoute: '/tab/library/',
            child: Builder(
              builder: (context) => MaterialApp.router(
                routerConfig: ModularApp.routerConfigOf(context),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          3,
        );

        // 在本地视频行上左滑 -> 触发 Dismissible 删除确认，不切到「我的」Tab。
        await tester.drag(find.text('本地视频记录-1'), const Offset(-260, 0));
        await tester.pumpAndSettle();
        expect(dismissAttempts, 1);
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          3,
        );

        // 在顶部非 Dismissible 区域左滑 -> 正常切到「我的」（index 4）。
        await tester.drag(
          find.text('dismissible-header'),
          const Offset(-320, 0),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          4,
        );
      },
    );

    testWidgets(
      '4c. nested full-body TabBarView prioritizes inner tabs and smoothly hands off at first/last boundary',
      (tester) async {
        await _resetNavSettings(tester);
        tester.view.physicalSize = const Size(400, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        var innerIndex = 1;
        final module = _buildShellTestModule(
          tabPageBuilder: (context, item) {
            if (item.id == 'timeline') {
              return _NestedTabBarViewTab(
                initialInnerIndex: 1,
                onInnerIndexChanged: (idx) => innerIndex = idx,
              );
            }
            return Center(child: Text('swipe-page:${item.id}'));
          },
        );

        await tester.pumpWidget(
          ModularApp(
            module: module,
            initialRoute: '/tab/timeline/',
            child: Builder(
              builder: (context) => MaterialApp.router(
                routerConfig: ModularApp.routerConfigOf(context),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          1,
        );
        expect(find.text('inner-tab-1'), findsOneWidget);

        // 中间页向右滑 -> 先切到内层首页 inner-tab-0，不切外层 Tab。
        await tester.drag(find.text('inner-tab-1'), const Offset(300, 0));
        await tester.pumpAndSettle();
        expect(innerIndex, 0);
        expect(find.text('inner-tab-0'), findsOneWidget);
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          1,
        );

        // 已处于内层首页再向右滑 -> 平滑交接外层，切到上一个外层 Tab（推荐，index 0）。
        await tester.drag(find.text('inner-tab-0'), const Offset(300, 0));
        await tester.pumpAndSettle();
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          0,
        );
        expect(find.text('swipe-page:popular'), findsOneWidget);

        // 滑回时间表（index 1），切到内层末页（0 -> 1 -> 2），再向左滑交接切到追番（index 2）。
        await tester.drag(find.text('swipe-page:popular'), const Offset(-300, 0));
        await tester.pumpAndSettle();
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          1,
        );
        await tester.drag(find.text('inner-tab-0'), const Offset(-300, 0));
        await tester.pumpAndSettle();
        expect(innerIndex, 1);
        await tester.drag(find.text('inner-tab-1'), const Offset(-300, 0));
        await tester.pumpAndSettle();
        expect(innerIndex, 2);
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          1,
        );

        // 内层末页继续向左滑 -> 平滑切到下一个外层 Tab（追番，index 2）。
        await tester.drag(find.text('inner-tab-2'), const Offset(-300, 0));
        await tester.pumpAndSettle();
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          2,
        );
        expect(find.text('swipe-page:collect'), findsOneWidget);
      },
    );

    testWidgets(
      '5. preserves scroll position, lazy-loads unvisited tabs, and updates RouteVisibility for inactive tabs',
      (tester) async {
        await _resetNavSettings(tester);
        tester.view.physicalSize = const Size(400, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final initCounts = <String, int>{};
        final coveredState = <String, bool>{};
        final controllers = <String, ScrollController>{
          for (final item in menu.menuList) item.id: ScrollController(),
        };
        addTearDown(() {
          for (final c in controllers.values) {
            c.dispose();
          }
        });

        final module = _buildShellTestModule(
          tabPageBuilder: (context, item) => _StatefulScrollTab(
            id: item.id,
            controller: controllers[item.id]!,
            onInit: () => initCounts[item.id] = (initCounts[item.id] ?? 0) + 1,
            onCoveredChanged: (covered) => coveredState[item.id] = covered,
          ),
        );

        await tester.pumpWidget(
          ModularApp(
            module: module,
            initialRoute: '/tab/popular/',
            child: Builder(
              builder: (context) => MaterialApp.router(
                routerConfig: ModularApp.routerConfigOf(context),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 懒加载：仅初始化首屏 Tab，未访问的远端 Tab 不应初始化。
        expect(initCounts['popular'], 1);
        expect(initCounts['my'], isNull);
        expect(coveredState['popular'], isFalse);

        // 将首页竖向列表向下滚动 480px。
        await tester.drag(
          find.byKey(const ValueKey('vertical-list-popular')),
          const Offset(0, -480),
        );
        await tester.pumpAndSettle();
        final savedOffset = controllers['popular']!.offset;
        expect(savedOffset, greaterThan(300));

        // 向左滑切到时间表 Tab，再向右滑回推荐 Tab。
        await tester.drag(find.byType(PageView), const Offset(-320, 0));
        await tester.pumpAndSettle();
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          1,
        );
        // 离开后推荐页收到 RouteVisibility(isCovered: true)，时间表收到 false。
        expect(coveredState['popular'], isTrue);
        expect(coveredState['timeline'], isFalse);

        await tester.drag(find.byType(PageView), const Offset(320, 0));
        await tester.pumpAndSettle();
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          0,
        );
        // 回来后未重新 init，且列表滚动位置完整保留。
        expect(initCounts['popular'], 1);
        expect(controllers['popular']!.offset, closeTo(savedOffset, 1.0));
        expect(coveredState['popular'], isFalse);
        expect(coveredState['timeline'], isTrue);
      },
    );

    testWidgets(
      '6. unhiding/reordering tabs while on last tab keeps PageView synced without out-of-range spring-back',
      (tester) async {
        await _resetNavSettings(tester);
        // 初始隐藏「时间表」，共 4 个标签：推荐(0)、追番(1)、媒体库(2)、我的(3)。
        await tester.runAsync(
          () => saveNavigationTabPreferences(const [
            NavigationTabPreference(id: 'popular', visible: true),
            NavigationTabPreference(id: 'timeline', visible: false),
            NavigationTabPreference(id: 'collect', visible: true),
            NavigationTabPreference(id: 'library', visible: true),
            NavigationTabPreference(id: 'my', visible: true),
          ]),
        );
        tester.view.physicalSize = const Size(400, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final module = _buildShellTestModule(
          tabPageBuilder: (context, item) =>
              Center(child: Text('swipe-page:${item.id}')),
        );

        await tester.pumpWidget(
          ModularApp(
            module: module,
            initialRoute: '/tab/my/',
            child: Builder(
              builder: (context) => MaterialApp.router(
                routerConfig: ModularApp.routerConfigOf(context),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          3,
        );
        expect(find.text('swipe-page:my'), findsOneWidget);

        // 恢复显示「时间表」（4 -> 5 个标签，我的从 index 3 移到 index 4）。
        await tester.runAsync(resetNavigationTabPreferences);
        await tester.pumpAndSettle();

        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          4,
        );
        expect(find.text('swipe-page:my'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '7. capsule bottom bar and portrait/landscape rotation stay synced on swipe without losing active page',
      (tester) async {
        await _resetNavSettings(tester);
        await _setSetting(tester, SettingsKeys.featureCapsuleAppBar, true);
        tester.view.physicalSize = const Size(400, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final module = _buildShellTestModule(
          tabPageBuilder: (context, item) =>
              Center(child: Text('swipe-page:${item.id}')),
        );

        await tester.pumpWidget(
          ModularApp(
            module: module,
            initialRoute: '/tab/popular/',
            child: Builder(
              builder: (context) => MaterialApp.router(
                routerConfig: ModularApp.routerConfigOf(context),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 胶囊模式下左滑切到时间表（index 1）。
        await tester.drag(find.byType(PageView), const Offset(-320, 0));
        await tester.pumpAndSettle();
        expect(find.text('swipe-page:timeline'), findsOneWidget);

        // 旋转到横屏（NavigationRail），当前页面保持在时间表（index 1）且无异常。
        tester.view.physicalSize = const Size(900, 420);
        await tester.pumpAndSettle();
        expect(find.byType(NavigationRail), findsOneWidget);
        expect(
          tester
              .widget<NavigationRail>(find.byType(NavigationRail))
              .selectedIndex,
          1,
        );
        expect(find.text('swipe-page:timeline'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '8. inner-drag-then-pull-back in nested TabBarView and right-drag at offset 0 on reordered horizontal rail do not switch outer tab',
      (tester) async {
        await _resetNavSettings(tester);
        // 把「推荐」排到 index 1，使它在左侧也有相邻 Tab（时间表），用于验证
        // 横滑行在 offset == 0 时向右拖也绝不误触外层切换。
        await tester.runAsync(
          () => saveNavigationTabPreferences(const [
            NavigationTabPreference(id: 'timeline', visible: true),
            NavigationTabPreference(id: 'popular', visible: true),
            NavigationTabPreference(id: 'collect', visible: true),
            NavigationTabPreference(id: 'library', visible: true),
            NavigationTabPreference(id: 'my', visible: true),
          ]),
        );
        tester.view.physicalSize = const Size(400, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final railController = ScrollController();
        final chipController = ScrollController();
        addTearDown(railController.dispose);
        addTearDown(chipController.dispose);

        var innerIndex = 0;
        final module = _buildShellTestModule(
          tabPageBuilder: (context, item) {
            if (item.id == 'popular') {
              return _HorizontalRailTab(
                railController: railController,
                chipController: chipController,
              );
            }
            if (item.id == 'collect') {
              return _NestedTabBarViewTab(
                initialInnerIndex: 0,
                onInnerIndexChanged: (idx) => innerIndex = idx,
              );
            }
            return Center(child: Text('swipe-page:${item.id}'));
          },
        );

        await tester.pumpWidget(
          ModularApp(
            module: module,
            initialRoute: '/tab/popular/',
            child: Builder(
              builder: (context) => MaterialApp.router(
                routerConfig: ModularApp.routerConfigOf(context),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          1,
        );

        // 横滑行处于 offset == 0 时向右拖 -> 不切到左侧「时间表」(index 0)。
        await tester.drag(
          find.byKey(const ValueKey('inner-horizontal-rail')),
          const Offset(300, 0),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          1,
        );

        // 切到追番（index 2，内层 TabBarView 初始在 index 0）。
        await tester.tap(find.text('追番'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          2,
        );
        expect(find.text('inner-tab-0'), findsOneWidget);

        // 在同一手势中先向左滑进 inner-tab-1，再不松手向右回拉超过起点 -> 绝不越界切外层 Tab。
        // 第一步 (-30) 用于越过 kTouchSlop 进入拖动，第二步 (-120) 让内层实际向左滚动。
        final gesture = await tester.startGesture(const Offset(260, 400));
        await gesture.moveBy(const Offset(-30, 0));
        await tester.pump();
        await gesture.moveBy(const Offset(-120, 0));
        await tester.pump();
        await gesture.moveBy(const Offset(240, 0));
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();

        expect(innerIndex, 0);
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          2,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '9. interrupted adjacent-tab tap animation reconciles selectedIndex and RouteVisibility',
      (tester) async {
        await _resetNavSettings(tester);
        tester.view.physicalSize = const Size(400, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        bool? popularCovered;
        final module = _buildShellTestModule(
          tabPageBuilder: (context, item) {
            if (item.id == 'popular') {
              return Builder(
                builder: (ctx) {
                  popularCovered = RouteVisibility.isCoveredOf(ctx);
                  return Center(child: Text('swipe-page:${item.id}'));
                },
              );
            }
            return Center(child: Text('swipe-page:${item.id}'));
          },
        );

        await tester.pumpWidget(
          ModularApp(
            module: module,
            initialRoute: '/tab/popular/',
            child: Builder(
              builder: (context) => MaterialApp.router(
                routerConfig: ModularApp.routerConfigOf(context),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(popularCovered, isFalse);

        // 点击相邻 Tab「时间表」启动 240ms 滑屏动画，但只推进 40ms（未过 0.5 中点）就按住内容区打断。
        await tester.tap(find.text('时间表'));
        await tester.pump(const Duration(milliseconds: 40));

        final hold = await tester.startGesture(const Offset(200, 400));
        await tester.pump();
        await hold.up();
        await tester.pumpAndSettle();

        // PageView 回弹回推荐页（index 0），底栏高亮与 RouteVisibility 必须同步回到 index 0。
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          0,
        );
        expect(popularCovered, isFalse);
        expect(find.text('swipe-page:popular'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '10. TabSwipeBoundaryBridge cancels outer drag on pointer cancel and prevents mid-drag pullback into opposite outer tab',
      (tester) async {
        await _resetNavSettings(tester);
        tester.view.physicalSize = const Size(400, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final module = _buildShellTestModule(
          tabPageBuilder: (context, item) {
            if (item.id == 'timeline') {
              return _NestedTabBarViewTab(
                initialInnerIndex: 0,
                onInnerIndexChanged: (_) {},
              );
            }
            return Center(child: Text('swipe-page:${item.id}'));
          },
        );

        await tester.pumpWidget(
          ModularApp(
            module: module,
            initialRoute: '/tab/timeline/',
            child: Builder(
              builder: (context) => MaterialApp.router(
                routerConfig: ModularApp.routerConfigOf(context),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          1,
        );

        // (a) 边界快速右滑后发生 PointerCancelEvent（模拟系统边缘返回/下拉通知栏打断），
        // 不得把历史速度当成甩动切到推荐页（index 0）。
        final canceledGesture = await tester.startGesture(
          const Offset(80, 400),
        );
        await canceledGesture.moveBy(
          const Offset(35, 0),
          timeStamp: const Duration(milliseconds: 10),
        );
        await tester.pump();
        await canceledGesture.moveBy(
          const Offset(45, 0),
          timeStamp: const Duration(milliseconds: 20),
        );
        await tester.pump();
        await canceledGesture.cancel();
        await tester.pumpAndSettle();
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          1,
        );

        // (b) 处于内层首页（inner-tab-0）先向右拖 40px 露出推荐页，再不松手大幅向左回拉 -260px，
        // 必须钳位在当前时间表 Tab（index 1），绝不能越界切入追番 Tab（index 2）。
        final pullback = await tester.startGesture(const Offset(200, 400));
        await pullback.moveBy(const Offset(30, 0));
        await tester.pump();
        await pullback.moveBy(const Offset(40, 0));
        await tester.pump();
        await pullback.moveBy(const Offset(-260, 0));
        await tester.pump();
        await pullback.up();
        await tester.pumpAndSettle();

        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          1,
        );
        expect(find.text('inner-tab-0'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '11. unhiding tabs does not eagerly mount unvisited heavy tab during 1-frame sync, and landscape NavigationRail disables horizontal swipe',
      (tester) async {
        await _resetNavSettings(tester);
        await tester.runAsync(
          () => saveNavigationTabPreferences(const [
            NavigationTabPreference(id: 'popular', visible: true),
            NavigationTabPreference(id: 'timeline', visible: false),
            NavigationTabPreference(id: 'collect', visible: true),
            NavigationTabPreference(id: 'library', visible: true),
            NavigationTabPreference(id: 'my', visible: true),
          ]),
        );
        tester.view.physicalSize = const Size(400, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final builtIds = <String>[];
        final module = _buildShellTestModule(
          tabPageBuilder: (context, item) {
            builtIds.add(item.id);
            return Center(child: Text('swipe-page:${item.id}'));
          },
        );

        await tester.pumpWidget(
          ModularApp(
            module: module,
            initialRoute: '/tab/my/',
            child: Builder(
              builder: (context) => MaterialApp.router(
                routerConfig: ModularApp.routerConfigOf(context),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(builtIds.contains('library'), isFalse);

        // 恢复时间表（4 -> 5 个标签，my 从 3 -> 4，library 占到 3）：
        // 同步期间不得误把未访问的 library 构建出来。
        await tester.runAsync(resetNavigationTabPreferences);
        await tester.pumpAndSettle();
        expect(builtIds.contains('library'), isFalse);
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          4,
        );

        // 旋转到横屏（NavigationRail）：水平拖动不应切换侧栏标签。
        tester.view.physicalSize = const Size(900, 420);
        await tester.pumpAndSettle();
        expect(find.byType(NavigationRail), findsOneWidget);
        await tester.drag(find.byType(PageView), const Offset(320, 0));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<NavigationRail>(find.byType(NavigationRail))
              .selectedIndex,
          4,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });
}
