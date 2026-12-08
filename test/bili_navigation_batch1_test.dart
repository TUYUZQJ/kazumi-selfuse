import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/pages/bili/bili_home_page.dart';
import 'package:kazumi/pages/bili/bili_module.dart';
import 'package:kazumi/pages/menu/menu.dart';
import 'package:kazumi/pages/popular/popular_controller.dart';
import 'package:kazumi/pages/popular/popular_page.dart';
import 'package:kazumi/pages/router.dart';
import 'package:kazumi/pages/settings/interface_settings.dart';
import 'package:kazumi/pages/timeline/timeline_controller.dart';
import 'package:kazumi/pages/timeline/timeline_page.dart';
import 'package:kazumi/repositories/collect_repository.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_search.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _OfflinePopularController extends PopularController {
  @override
  Future<bool> queryBangumiByTrend({String type = 'append'}) async => true;

  @override
  Future<bool> queryBangumiByTag({String type = 'append'}) async => true;
}

class _OfflineTimelineController extends TimelineController {
  _OfflineTimelineController() : super(CollectRepository());

  @override
  Future<void> loadSeason(DateTime date) async {}
}

class _OfflineBiliSearchService extends BiliSearchService {
  _OfflineBiliSearchService() : super(BiliClient());

  @override
  Future<List<BiliVideoSummary>> fetchRecommendFeed({
    int page = 1,
    int pageSize = 12,
    bool fallbackToPopular = true,
    CancelToken? cancelToken,
  }) async => const <BiliVideoSummary>[];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late PathProviderPlatform originalPathProvider;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('kazumi_bili_batch1_test_');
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

  Future<void> resetSettings(WidgetTester tester) async {
    await tester.runAsync(() async {
      await resetNavigationTabPreferences();
      await GStorage.putSetting(SettingsKeys.navigationSwipe, false);
      await GStorage.putSetting(SettingsKeys.featureNewHome, false);
      await GStorage.putSetting(SettingsKeys.featureCapsuleAppBar, false);
      await GStorage.putSetting(
        SettingsKeys.defaultStartupPage,
        SettingsKeys.defaultStartupPage.defaultValue,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
  }

  group('Batch 1: Navigation reorder, migration, and Bili placeholder', () {
    test('default startup page points to B 站 and timeline is excluded from menu', () {
      expect(SettingsKeys.defaultStartupPage.defaultValue, '/tab/bili/');
      expect(
        menu.menuList.map((e) => e.id).toList(),
        ['bili', 'popular', 'collect', 'library', 'my'],
      );
      expect(menu.itemForId('timeline'), isNull);
      expect(menu.containsPath('/timeline'), isFalse);
      expect(menu.containsPath('/tab/timeline/'), isFalse);
    });

    test('legacy tab-hide preferences migrate safely without crashing or dropping below 3 visible', () {
      // 老用户隐藏了 popular / collect / library，原本只保留 timeline + my（或 3 项含 timeline）
      final legacyMinimalWithTimeline = jsonEncode([
        {'id': 'popular', 'visible': false},
        {'id': 'timeline', 'visible': true},
        {'id': 'collect', 'visible': false},
        {'id': 'library', 'visible': false},
        {'id': 'my', 'visible': true},
      ]);
      final migrated = decodeNavigationTabs(legacyMinimalWithTimeline);
      expect(migrated.any((p) => p.id == 'timeline'), isFalse);
      expect(migrated.first.id, 'bili');
      expect(migrated.first.visible, isTrue);
      expect(
        migrated.where((p) => p.visible).length,
        greaterThanOrEqualTo(minVisibleNavigationTabs),
      );
      expect(migrated.firstWhere((p) => p.id == 'my').visible, isTrue);

      // 老用户把启动页设成了时间表 -> 自动回落到首位可见标签（B 站）
      final activeMenu = resolveMenuRouteFromPreferences(migrated);
      expect(
        resolveStartupRouteForMenu('/tab/timeline/', activeMenu),
        '/tab/bili/',
      );
    });

    testWidgets('BiliHomePage renders title and feed sections in both classic and capsule modes', (
      tester,
    ) async {
      await resetSettings(tester);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        const MaterialApp(home: BiliHomePage(autoLoad: false)),
      );
      await tester.pumpAndSettle();

      expect(find.byType(SysAppBar), findsOneWidget);
      expect(find.byType(CapsuleAppBar), findsNothing);
      expect(find.text('B 站'), findsOneWidget);
      expect(find.text('推荐'), findsOneWidget);
      expect(find.text('热门'), findsOneWidget);
      expect(find.text('直播'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.runAsync(() async {
        await GStorage.putSetting(SettingsKeys.featureCapsuleAppBar, true);
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pumpAndSettle();

      expect(find.byType(CapsuleAppBar), findsOneWidget);
      expect(find.text('B 站'), findsOneWidget);
      expect(find.text('推荐'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'bottom navigation renders 5 tabs with B 站 first, omits 时间表, and deep link /timeline remains reachable',
      (tester) async {
        await resetSettings(tester);
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final popularController = _OfflinePopularController();
        final testModule = createModule(
          register: (c) {
            c
              ..addSingleton<BiliSearchService>(_OfflineBiliSearchService.new)
              ..route(
                '/tab',
                child: (context, state) =>
                    ScaffoldMenu(location: state.uri.path),
                children: (sub) {
                  sub
                    ..module(biliModule)
                    ..route(
                      '/popular/',
                      child: (context, state) =>
                          PopularPage(controller: popularController),
                    )
                    ..route(
                      '/collect/',
                      child: (context, state) =>
                          const Center(child: Text('page:collect')),
                    )
                    ..route(
                      '/library/',
                      child: (context, state) =>
                          const Center(child: Text('page:library')),
                    )
                    ..route(
                      '/my/',
                      child: (context, state) =>
                          const Center(child: Text('page:my')),
                    );
                },
              )
              ..route(
                '/bili',
                guards: [(state) => '/tab/bili/'],
                child: (context, state) => const SizedBox.shrink(),
                transition: TransitionType.none,
              )
              ..route(
                '/timeline/',
                child: (context, state) =>
                    TimelinePage(controller: _OfflineTimelineController()),
              );
          },
        );

        await tester.pumpWidget(
          ModularApp(
            module: testModule,
            initialRoute: '/tab/bili/',
            child: Builder(
              builder: (context) => MaterialApp.router(
                routerConfig: ModularApp.routerConfigOf(context),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final navBar = tester.widget<NavigationBar>(find.byType(NavigationBar));
        final labels = navBar.destinations
            .map((d) => (d as NavigationDestination).label)
            .toList();
        expect(labels, ['B 站', '推荐', '追番', '媒体库', '我的']);
        expect(labels, isNot(contains('时间表')));
        expect(navBar.selectedIndex, 0);
        expect(find.byType(BiliHomePage), findsOneWidget);

        // 切到「推荐」（经典模式），点击应用栏时间表入口 -> 弹出独立 TimelinePage。
        await tester.tap(
          find.descendant(
            of: find.byType(NavigationBar),
            matching: find.text('推荐'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(PopularPage), findsOneWidget);
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          1,
        );

        final timelineButton = find.byTooltip('时间表');
        expect(timelineButton, findsOneWidget);
        await tester.tap(timelineButton);
        await tester.pumpAndSettle();
        expect(find.byType(TimelinePage), findsOneWidget);
        expect(find.byIcon(Icons.arrow_back), findsOneWidget);

        await tester.tap(find.byIcon(Icons.arrow_back));
        await tester.pumpAndSettle();
        expect(find.byType(PopularPage), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('deep link /timeline and /timeline/ open TimelinePage directly', (
      tester,
    ) async {
      await resetSettings(tester);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      for (final deepLink in const ['/timeline', '/timeline/']) {
        final testModule = createModule(
          register: (c) {
            c.route(
              '/timeline/',
              child: (context, state) =>
                  TimelinePage(controller: _OfflineTimelineController()),
            );
          },
        );

        await tester.pumpWidget(
          ModularApp(
            module: testModule,
            initialRoute: deepLink,
            child: Builder(
              builder: (context) => MaterialApp.router(
                routerConfig: ModularApp.routerConfigOf(context),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byType(TimelinePage),
          findsOneWidget,
          reason: 'deepLink $deepLink should reach TimelinePage',
        );
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('InterfaceSettingsPage startup dropdown tolerates legacy /tab/timeline/ value', (
      tester,
    ) async {
      await resetSettings(tester);
      await tester.runAsync(() async {
        await GStorage.putSetting(
          SettingsKeys.defaultStartupPage,
          '/tab/timeline/',
        );
      });

      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        const MaterialApp(home: InterfaceSettingsPage()),
      );
      await tester.pumpAndSettle();

      expect(find.text('启动界面设置'), findsOneWidget);
      expect(find.text('B 站'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
