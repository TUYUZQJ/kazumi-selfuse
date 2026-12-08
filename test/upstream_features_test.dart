import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/bean/appbar/drag_to_move_bar.dart' as dtb;
import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/bean/card/bangumi_card.dart';
import 'package:kazumi/bean/widget/android_caption_bar_padding.dart';
import 'package:kazumi/bean/widget/wavy_progress_indicator.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/pages/collect/collect_controller.dart';
import 'package:kazumi/pages/collect/collect_page.dart';
import 'package:kazumi/pages/download/download_widgets.dart';
import 'package:kazumi/pages/library/library_tab_state.dart';
import 'package:kazumi/pages/library/media_library_page.dart';
import 'package:kazumi/pages/local/local_history_controller.dart';
import 'package:kazumi/pages/menu/menu.dart';
import 'package:kazumi/pages/my/my_controller.dart';
import 'package:kazumi/pages/my/my_page.dart';
import 'package:kazumi/pages/player/player_adjustment_hud.dart';
import 'package:kazumi/pages/popular/discovery_home_view.dart';
import 'package:kazumi/pages/popular/popular_controller.dart';
import 'package:kazumi/pages/popular/popular_page.dart';
import 'package:kazumi/pages/router.dart';
import 'package:kazumi/pages/settings/interface_settings.dart';
import 'package:kazumi/pages/settings/sync/sync_settings_widgets.dart';
import 'package:kazumi/pages/timeline/timeline_controller.dart';
import 'package:kazumi/pages/timeline/timeline_page.dart';
import 'package:kazumi/repositories/collect_crud_repository.dart';
import 'package:kazumi/repositories/collect_repository.dart';
import 'package:kazumi/repositories/danmaku_shield_repository.dart';
import 'package:kazumi/repositories/download_repository.dart';
import 'package:kazumi/repositories/history_repository.dart';
import 'package:kazumi/repositories/local_history_repository.dart';
import 'package:kazumi/services/jellyfin/jellyfin_playback_reporter.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/local/local_media_picker_service.dart';
import 'package:kazumi/services/platform/android_caption_bar.dart';
import 'package:kazumi/services/storage/feature_flags.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/device.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

class _OfflinePopularController extends PopularController {
  _OfflinePopularController() {
    trendList.addAll(
      List.generate(
        24,
        (index) => BangumiItem(
          id: index + 1,
          type: 2,
          name: 'Story $index',
          nameCn: '一部标题比较长的测试番组 $index',
          summary: '这个故事有一段比较长的简介，用来检查横幅和卡片在小屏幕上的显示。',
          airDate: '2026-10-01',
          airWeekday: 4,
          rank: 1,
          images: const {},
          tags: const [],
          alias: const [],
          ratingScore: 8.2,
          votes: 0,
          votesCount: const [],
          info: '',
        ),
      ),
    );
  }

  @override
  Future<void> queryBangumiByTrend({String type = 'add'}) async {}

  @override
  Future<void> queryBangumiByTag({String type = 'add'}) async {
    bangumiList.clear();
    bangumiList.addAll(trendList);
  }
}

class _OfflineTimelineController extends TimelineController {
  _OfflineTimelineController() : super(CollectRepository()) {
    bangumiCalendar.addAll(
      List.generate(7, (_) => <BangumiItem>[]),
    );
  }

  @override
  Future<void> loadSeason(DateTime date) async {}
}

Future<void> _setFlag(
  WidgetTester tester,
  SettingKey<bool> key,
  bool value,
) async {
  await tester.runAsync(() => GStorage.putSetting(key, value));
}

Future<void> _resetFlagsInWidgetTest(WidgetTester tester) async {
  await tester.runAsync(_resetAllFeatureFlags);
}

Future<void> _resetAllFeatureFlags() async {
  await GStorage.putSetting(SettingsKeys.featureNewHome, false);
  await GStorage.putSetting(SettingsKeys.featureCapsuleAppBar, false);
  await GStorage.putSetting(SettingsKeys.featureCompactHud, false);
  await GStorage.putSetting(SettingsKeys.featureWavyProgress, false);
  await GStorage.putSetting(SettingsKeys.featureImmersiveBars, false);
  await GStorage.putSetting(SettingsKeys.navigationTabs, '');
  AndroidCaptionBar.setTopInsetForTest(0);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform originalPaths;

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('kazumi_upstream_test_');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(directory.path);
    Hive.init(directory.path);
    await GStorage.init();
  });

  tearDownAll(() async {
    await _resetAllFeatureFlags();
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    await directory.delete(recursive: true);
  });

  group('Feature toggle keys & defaults', () {
    test('all 5 upstream feature keys are registered and default to false', () {
      const featureKeys = <SettingKey<bool>>[
        SettingsKeys.featureNewHome,
        SettingsKeys.featureCapsuleAppBar,
        SettingsKeys.featureCompactHud,
        SettingsKeys.featureWavyProgress,
        SettingsKeys.featureImmersiveBars,
      ];
      const expectedNames = <String>[
        'featureNewHome',
        'featureCapsuleAppBar',
        'featureCompactHud',
        'featureWavyProgress',
        'featureImmersiveBars',
      ];

      final interfaceKeys = SettingsKeys.byGroup(SettingGroup.interface);
      for (var i = 0; i < featureKeys.length; i++) {
        final key = featureKeys[i];
        expect(key.name, expectedNames[i]);
        expect(key.defaultValue, isFalse);
        expect(key.group, SettingGroup.interface);
        expect(SettingsKeys.all, contains(key));
        expect(interfaceKeys, contains(key));
        expect(GStorage.getSetting(key), isFalse);
      }

      expect(FeatureFlags.newHome, isFalse);
      expect(FeatureFlags.capsuleAppBar, isFalse);
      expect(FeatureFlags.compactHud, isFalse);
      expect(FeatureFlags.wavyProgress, isFalse);
      expect(FeatureFlags.immersiveBars, isFalse);
    });

    testWidgets('InterfaceSettingsPage displays all 5 feature enhancement switches OFF by default', (
      tester,
    ) async {
      await _resetFlagsInWidgetTest(tester);
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        const MaterialApp(home: InterfaceSettingsPage()),
      );
      await tester.pumpAndSettle();

      expect(find.text('界面增强'), findsOneWidget);

      const switchTitles = <String>[
        '新发现页',
        '胶囊样式',
        '精简播放提示',
        '波浪进度条',
        '沉浸式标题栏（Android 16）',
      ];

      for (final title in switchTitles) {
        final tileFinder = find.text(title);
        await tester.scrollUntilVisible(
          tileFinder,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(tileFinder, findsOneWidget);
      }
      final switches = tester.widgetList<Switch>(find.byType(Switch)).toList();
      // The 5 new switches (in addition to existing switches like showRating)
      // must all start OFF; verify persisted defaults are all false.
      expect(switches.length, greaterThanOrEqualTo(5));
      expect(GStorage.getSetting(SettingsKeys.featureNewHome), isFalse);
      expect(GStorage.getSetting(SettingsKeys.featureCapsuleAppBar), isFalse);
      expect(GStorage.getSetting(SettingsKeys.featureCompactHud), isFalse);
      expect(GStorage.getSetting(SettingsKeys.featureWavyProgress), isFalse);
      expect(GStorage.getSetting(SettingsKeys.featureImmersiveBars), isFalse);
    });
  });

  group('PR #2715: 新发现页 (featureNewHome)', () {
    testWidgets('OFF builds classic PopularPage and ON switches live to DiscoveryHomeView', (
      tester,
    ) async {
      await _resetFlagsInWidgetTest(tester);
      final controller = _OfflinePopularController();
      await tester.pumpWidget(
        MaterialApp(home: PopularPage(controller: controller)),
      );
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(DiscoveryHomeView), findsNothing);
      expect(find.text('今天想看什么？'), findsNothing);
      expect(find.text('热门番组'), findsOneWidget);
      expect(find.byType(BangumiCardV), findsWidgets);

      await _setFlag(tester, SettingsKeys.featureNewHome, true);
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(DiscoveryHomeView), findsOneWidget);
      expect(find.text('今天想看什么？'), findsOneWidget);
      expect(find.text('✦  本周焦点'), findsOneWidget);
      for (final chip in const ['推荐', '日常', '奇幻', '恋爱', '治愈', '热血']) {
        expect(find.text(chip), findsOneWidget);
      }
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -450));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('正在热议'), findsOneWidget);

      await _setFlag(tester, SettingsKeys.featureNewHome, false);
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(DiscoveryHomeView), findsNothing);
      expect(find.text('热门番组'), findsOneWidget);
    });

    for (final size in [
      const Size(320, 740),
      const Size(390, 844),
      const Size(1280, 850),
    ]) {
      for (final scale in [1.0, 1.5, 2.0]) {
        testWidgets('DiscoveryHomeView fits $size at text scale $scale', (
          tester,
        ) async {
          await _resetFlagsInWidgetTest(tester);
          await _setFlag(tester, SettingsKeys.featureNewHome, true);
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);

          await tester.pumpWidget(
            MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: PopularPage(controller: _OfflinePopularController()),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('今天想看什么？'), findsOneWidget);

          for (var i = 0; i < 4; i++) {
            await tester.drag(
              find.byType(CustomScrollView),
              const Offset(0, -520),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
          }
        });
      }
    }

    testWidgets('desktop window controls remain reachable after scrolling', (
      tester,
    ) async {
      await _resetFlagsInWidgetTest(tester);
      await _setFlag(tester, SettingsKeys.featureNewHome, true);
      tester.view.physicalSize = const Size(1280, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final controller = _OfflinePopularController();
      await tester.pumpWidget(
        MaterialApp(home: PopularPage(controller: controller)),
      );
      await tester.pumpAndSettle();

      final closeButton = find.byTooltip('关闭窗口');
      final initialPosition = tester.getTopLeft(closeButton);
      expect(closeButton.hitTestable(), findsOneWidget);
      for (var i = 0; i < 3; i++) {
        await tester.drag(
          find.byType(CustomScrollView),
          const Offset(0, -520),
        );
        await tester.pumpAndSettle();
      }
      expect(controller.scrollOffset, greaterThan(600));
      expect(closeButton.hitTestable(), findsOneWidget);
      expect(find.byType(dtb.DragToMoveArea).hitTestable(), findsOneWidget);
      expect(tester.getTopLeft(closeButton), initialPosition);
      expect(tester.takeException(), isNull);
    }, skip: !isDesktop());

    testWidgets('category selection updates feed and errors stay readable on dark surface', (
      tester,
    ) async {
      await _resetFlagsInWidgetTest(tester);
      await _setFlag(tester, SettingsKeys.featureNewHome, true);
      final controller = _OfflinePopularController();
      await tester.pumpWidget(
        MaterialApp(home: PopularPage(controller: controller)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('奇幻'));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -450));
      await tester.pumpAndSettle();
      expect(controller.currentTag, '奇幻');
      expect(find.text('奇幻 · 精选'), findsOneWidget);

      final errorController = _OfflinePopularController();
      errorController.trendList.clear();
      errorController.isTimeOut = true;
      await tester.pumpWidget(
        MaterialApp(home: PopularPage(controller: errorController)),
      );
      await tester.pumpAndSettle();
      final title = tester.widget<Text>(find.text('暂时无法加载番剧'));
      expect(title.style!.color!.computeLuminance(), greaterThan(.5));
      expect(find.text('重试'), findsOneWidget);
    });

    test('PopularController.withTagLoader drops stale tag results safely', () async {
      final requests = <String, Completer<List<BangumiItem>>>{};
      final controller = PopularController.withTagLoader((tag, _) {
        final request = Completer<List<BangumiItem>>();
        requests[tag] = request;
        return request.future;
      });
      final items = _OfflinePopularController().trendList;
      controller.setCurrentTag('奇幻');
      final first = controller.queryBangumiByTag(type: 'init');
      controller.setCurrentTag('恋爱');
      final second = controller.queryBangumiByTag(type: 'init');
      requests['奇幻']!.complete([items.first]);
      await first;
      expect(controller.bangumiList, isEmpty);
      expect(controller.isLoadingMore, isTrue);
      requests['恋爱']!.complete([items[1]]);
      await second;
      expect(controller.bangumiList.map((item) => item.id), [items[1].id]);
      expect(controller.isLoadingMore, isFalse);
      expect(controller.isTimeOut, isFalse);

      // Returning to recommendations invalidates pending category.
      final pendingReq = Completer<List<BangumiItem>>();
      final controller2 = PopularController.withTagLoader(
        (_, _) => pendingReq.future,
      );
      controller2.setCurrentTag('奇幻');
      final pending = controller2.queryBangumiByTag(type: 'init');
      controller2.setCurrentTag('');
      pendingReq.complete([]);
      await pending;
      expect(controller2.currentTag, isEmpty);
      expect(controller2.isLoadingMore, isFalse);
      expect(controller2.isTimeOut, isFalse);
    });

    testWidgets('DiscoveryHomeView._artwork passes bounded memCacheWidth', (
      tester,
    ) async {
      await _resetFlagsInWidgetTest(tester);
      await _setFlag(tester, SettingsKeys.featureNewHome, true);
      tester.view.physicalSize = const Size(780, 1688);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);

      final controller = _OfflinePopularController();
      controller.trendList[0] = BangumiItem(
        id: 101,
        type: 2,
        name: 'Cover Test',
        nameCn: '封面缓存测试',
        summary: '检查 memCacheWidth 是否按控件像素尺寸设置。',
        airDate: '2026-10-01',
        airWeekday: 4,
        rank: 1,
        images: const {'large': 'https://example.invalid/cover.jpg'},
        tags: const [],
        alias: const [],
        ratingScore: 8.5,
        votes: 0,
        votesCount: const [],
        info: '',
      );

      await tester.pumpWidget(
        MaterialApp(home: PopularPage(controller: controller)),
      );
      await tester.pump();

      final image = tester.widget<CachedNetworkImage>(
        find.byType(CachedNetworkImage).first,
      );
      // Width is (390 - 40) = 350 logical px * 2.0 DPR = 700 physical px.
      expect(image.memCacheWidth, 700);
    });

    testWidgets(
      'DiscoveryHomeView timeline shortcut pushes standalone route without deadlocking hidden timeline tab',
      (tester) async {
        await _resetFlagsInWidgetTest(tester);
        await _setFlag(tester, SettingsKeys.featureNewHome, true);
        await tester.runAsync(
          () => saveNavigationTabPreferences(const [
            NavigationTabPreference(id: 'bili', visible: true),
            NavigationTabPreference(id: 'popular', visible: true),
            NavigationTabPreference(id: 'collect', visible: true),
            NavigationTabPreference(id: 'library', visible: true),
            NavigationTabPreference(id: 'my', visible: true),
          ]),
        );

        final popularController = _OfflinePopularController();
        final testModule = createModule(
          register: (c) {
            c
              ..route(
                '/tab',
                child: (context, state) =>
                    ScaffoldMenu(location: state.uri.path),
                children: (sub) {
                  sub
                    ..route(
                      '/bili/',
                      child: (context, state) =>
                          const Center(child: Text('page:bili')),
                    )
                    ..route(
                      '/popular/',
                      child: (context, state) =>
                          PopularPage(controller: popularController),
                    )
                    ..route(
                      '/timeline/',
                      child: (context, state) => TimelinePage(
                        controller: _OfflineTimelineController(),
                      ),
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
                '/timeline/',
                child: (context, state) => TimelinePage(
                  controller: _OfflineTimelineController(),
                ),
              );
          },
        );

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          ModularApp(
            module: testModule,
            initialRoute: '/tab/popular/',
            child: Builder(
              builder: (context) => MaterialApp.router(
                routerConfig: ModularApp.routerConfigOf(context),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(DiscoveryHomeView), findsOneWidget);
        final initialNavBar = tester.widget<NavigationBar>(
          find.byType(NavigationBar),
        );
        expect(initialNavBar.destinations.length, 5);
        expect(initialNavBar.selectedIndex, 1);

        // Tap the timeline shortcut on DiscoveryHomeView (timeline is not in bottom nav).
        await tester.tap(find.text('时间表'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // TimelinePage should open as an independent pushed route with a back button,
        // leaving ScaffoldMenu's _selectedIndex pointing at 推荐 (1) without mutating the tab outlet.
        expect(find.byType(TimelinePage), findsOneWidget);
        expect(find.byIcon(Icons.arrow_back), findsOneWidget);
        final coveredNavBar = tester.widget<NavigationBar>(
          find.byType(NavigationBar, skipOffstage: false),
        );
        expect(coveredNavBar.selectedIndex, 1);

        // Pop back to DiscoveryHomeView; 推荐 tab must remain active and functional.
        await tester.tap(find.byIcon(Icons.arrow_back));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(DiscoveryHomeView), findsOneWidget);
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          1,
        );

        // Switch away to 追番 and back to 推荐 to confirm no navigation deadlock.
        await tester.tap(find.text('追番'));
        await tester.pumpAndSettle();
        expect(find.text('page:collect'), findsOneWidget);
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          2,
        );

        await tester.tap(find.text('推荐'));
        await tester.pumpAndSettle();
        expect(find.byType(DiscoveryHomeView), findsOneWidget);
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          1,
        );
      },
    );
  });

  group('PR #2924: 胶囊样式 (featureCapsuleAppBar)', () {
    testWidgets('PopularPage toggles between SysAppBar/SliverAppBar and CapsuleAppBar', (
      tester,
    ) async {
      await _resetFlagsInWidgetTest(tester);
      final controller = _OfflinePopularController();
      await tester.pumpWidget(
        MaterialApp(home: PopularPage(controller: controller)),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(CapsuleAppBar), findsNothing);

      await _setFlag(tester, SettingsKeys.featureCapsuleAppBar, true);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(CapsuleAppBar), findsOneWidget);

      await _setFlag(tester, SettingsKeys.featureCapsuleAppBar, false);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(CapsuleAppBar), findsNothing);
    });

    testWidgets('CollectPage, MyPage, TimelinePage, and MediaLibraryPage toggle CapsuleAppBar', (
      tester,
    ) async {
      await _resetFlagsInWidgetTest(tester);
      // CollectPage
      final collectController = CollectController(CollectCrudRepository());
      await tester.pumpWidget(
        MaterialApp(home: CollectPage(controller: collectController)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(CapsuleAppBar), findsNothing);
      expect(find.byType(SysAppBar), findsOneWidget);

      await _setFlag(tester, SettingsKeys.featureCapsuleAppBar, true);
      await tester.pumpAndSettle();
      expect(find.byType(CapsuleAppBar), findsOneWidget);
      expect(tester.widget<Scaffold>(find.byType(Scaffold)).extendBodyBehindAppBar, isTrue);

      // MyPage
      await _setFlag(tester, SettingsKeys.featureCapsuleAppBar, false);
      final myController = MyController(
        HistoryRepository(),
        DownloadRepository(),
        DanmakuShieldRepository(),
      );
      await tester.pumpWidget(
        MaterialApp(home: MyPage(controller: myController)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(CapsuleAppBar), findsNothing);
      expect(find.text('本地播放'), findsOneWidget);
      expect(find.text('Jellyfin 媒体库'), findsOneWidget);

      await _setFlag(tester, SettingsKeys.featureCapsuleAppBar, true);
      await tester.pumpAndSettle();
      expect(find.byType(CapsuleAppBar), findsOneWidget);
      expect(find.text('本地播放'), findsOneWidget);
      expect(find.text('Jellyfin 媒体库'), findsOneWidget);

      // TimelinePage
      await _setFlag(tester, SettingsKeys.featureCapsuleAppBar, false);
      final timelineController = _OfflineTimelineController();
      await tester.pumpWidget(
        MaterialApp(home: TimelinePage(controller: timelineController)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(CapsuleAppBar), findsNothing);

      await _setFlag(tester, SettingsKeys.featureCapsuleAppBar, true);
      await tester.pumpAndSettle();
      expect(find.byType(CapsuleAppBar), findsOneWidget);

      // MediaLibraryPage (custom 5th tab)
      await _setFlag(tester, SettingsKeys.featureCapsuleAppBar, false);
      final jellyfinService = JellyfinService();
      final playbackReporter = JellyfinPlaybackReporter(jellyfinService);
      final localHistoryController =
          LocalHistoryController(LocalHistoryRepository());
      final localPickerService = LocalMediaPickerService();
      final tabState = MediaLibraryTabState();
      addTearDown(tabState.dispose);
      addTearDown(localHistoryController.dispose);
      addTearDown(jellyfinService.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: MediaLibraryPage(
            jellyfinService: jellyfinService,
            playbackReporter: playbackReporter,
            localHistoryController: localHistoryController,
            localPickerService: localPickerService,
            tabState: tabState,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(CapsuleAppBar), findsNothing);
      expect(find.text('媒体库'), findsOneWidget);
      expect(find.text('Jellyfin'), findsOneWidget);
      expect(find.text('本地文件'), findsOneWidget);

      await _setFlag(tester, SettingsKeys.featureCapsuleAppBar, true);
      await tester.pumpAndSettle();
      expect(find.byType(CapsuleAppBar), findsOneWidget);
      expect(find.text('Jellyfin'), findsOneWidget);
      expect(find.text('本地文件'), findsOneWidget);
    });

    testWidgets('ScaffoldMenu supports 5 dynamic tabs in both classic and capsule modes', (
      tester,
    ) async {
      await _resetFlagsInWidgetTest(tester);
      final testModule = createModule(
        register: (c) {
          c.route(
            '/tab',
            child: (context, state) => ScaffoldMenu(location: state.uri.path),
            children: (sub) {
              for (final item in menu.menuList) {
                sub.route(
                  '${item.path}/',
                  child: (context, state) =>
                      Center(child: Text('page:${item.id}')),
                );
              }
            },
          );
        },
      );

      // Portrait mode -> bottom bar
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ModularApp(
          module: testModule,
          initialRoute: '/tab/popular/',
          child: Builder(
            builder: (context) => MaterialApp.router(
              routerConfig: ModularApp.routerConfigOf(context),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // OFF -> classic NavigationBar with all 5 tabs including 媒体库
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.text('媒体库'), findsOneWidget);
      expect(tester.widget<Scaffold>(find.byType(Scaffold)).extendBody, isFalse);

      // ON -> capsule floating bottom bar preserving all 5 tabs
      await _setFlag(tester, SettingsKeys.featureCapsuleAppBar, true);
      await tester.pumpAndSettle();
      expect(find.byType(NavigationBar), findsNothing);
      expect(tester.widget<Scaffold>(find.byType(Scaffold)).extendBody, isTrue);
      for (final label in const ['B 站', '推荐', '追番', '媒体库', '我的']) {
        expect(find.text(label), findsOneWidget);
      }

      // Combined with featureNewHome ON -> renders cleanly without error
      await _setFlag(tester, SettingsKeys.featureNewHome, true);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Landscape mode -> capsule NavigationRail preserving all 5 tabs
      tester.view.physicalSize = const Size(1280, 800);
      await tester.pumpAndSettle();
      final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
      expect(rail.scrollable, isTrue);
      expect(rail.destinations.length, 5);
      expect(tester.takeException(), isNull);
    });

    testWidgets('CapsuleAppBar respects left safe-area notch in narrow landscape split-screen', (
      tester,
    ) async {
      // Narrow landscape (500x360, width < 600) with a 44px left display cutout:
      // ScaffoldMenu uses bottom bar (not side rail), so CapsuleAppBar must clear safe.left.
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(500, 360),
              padding: EdgeInsets.only(left: 44, top: 24, right: 12),
            ),
            child: Builder(
              builder: (context) => Scaffold(
                appBar: CapsuleAppBar(context, title: const Text('测试标题')),
                body: const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final capsuleMaterial = find.descendant(
        of: find.byType(CapsuleAppBar),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Material &&
              w.type == MaterialType.canvas &&
              w.shape is StadiumBorder,
        ),
      );
      expect(tester.getTopLeft(capsuleMaterial).dx, 44.0);

      // Narrow landscape (500x360) without notch: keeps default 16px horizontal margin.
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(500, 360),
              padding: EdgeInsets.only(top: 24),
            ),
            child: Builder(
              builder: (context) => Scaffold(
                appBar: CapsuleAppBar(context, title: const Text('测试标题')),
                body: const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.getTopLeft(capsuleMaterial).dx, 16.0);

      // Wide landscape (800x480, width >= 600) inside shell with left padding already
      // removed by side NavigationRail: aligns flush at dx == 0.
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(800, 480),
              padding: EdgeInsets.only(top: 24),
            ),
            child: Builder(
              builder: (context) => Scaffold(
                appBar: CapsuleAppBar(context, title: const Text('测试标题')),
                body: const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.getTopLeft(capsuleMaterial).dx, 0.0);
    });
  });

  group('PR #2916: 精简播放提示 (featureCompactHud)', () {
    testWidgets('PlayerAdjustmentHud switches between Slider (OFF) and slim LinearProgressIndicator (ON)', (
      tester,
    ) async {
      await _resetFlagsInWidgetTest(tester);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: PlayerAdjustmentHud(
                visible: true,
                type: PlayerAdjustmentHudType.volume,
                value: 60,
                disableAnimations: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // OFF -> original Slider HUD
      expect(find.byType(Slider), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);

      // ON -> compact LinearProgressIndicator HUD
      await _setFlag(tester, SettingsKeys.featureCompactHud, true);
      await tester.pumpAndSettle();
      expect(find.byType(Slider), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      // Back to OFF -> Slider restored
      await _setFlag(tester, SettingsKeys.featureCompactHud, false);
      await tester.pumpAndSettle();
      expect(find.byType(Slider), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });

    testWidgets('PlayerSpeedHud hot-toggles cleanly between compact (ON) and icon pill (OFF) with animations enabled', (
      tester,
    ) async {
      await _resetFlagsInWidgetTest(tester);
      expect(PlayerSpeedHud.topInset, 12.5);

      await _setFlag(tester, SettingsKeys.featureCompactHud, true);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: PlayerSpeedHud(
                visible: true,
                speed: 2.0,
                disableAnimations: false,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // ON -> compact '2.0x 倍速' box without icon
      expect(find.byIcon(Icons.speed_rounded), findsNothing);
      expect(find.text('2.0x 倍速'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Hot-toggle OFF while animations are active
      await _setFlag(tester, SettingsKeys.featureCompactHud, false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byIcon(Icons.speed_rounded), findsOneWidget);
      expect(find.text('2.0x'), findsOneWidget);
      expect(find.text('2.0x 倍速'), findsNothing);

      // Hot-toggle back ON while animations are active
      await _setFlag(tester, SettingsKeys.featureCompactHud, true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byIcon(Icons.speed_rounded), findsNothing);
      expect(find.text('2.0x 倍速'), findsOneWidget);
    });
  });

  group('PR #2819: 波浪进度条 (featureWavyProgress)', () {
    testWidgets('AdaptiveLinearProgressIndicator toggles between LinearProgressIndicator and WavyProgressIndicator', (
      tester,
    ) async {
      await _resetFlagsInWidgetTest(tester);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AdaptiveLinearProgressIndicator(),
                  AdaptiveLinearProgressIndicator(value: 0.65),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(LinearProgressIndicator), findsNWidgets(2));
      expect(find.byType(WavyProgressIndicator), findsNothing);

      await _setFlag(tester, SettingsKeys.featureWavyProgress, true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.byType(WavyProgressIndicator), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('DownloadRecordCard, DownloadEpisodeTile, SyncFeedback, and PopularPage follow featureWavyProgress', (
      tester,
    ) async {
      await _resetFlagsInWidgetTest(tester);
      final episode = DownloadEpisode(
        1,
        '第 1 集',
        0,
        DownloadStatus.downloading,
        0.5,
        100,
        50,
        '',
        '',
        '',
        null,
        '',
        0,
        '',
      );
      final record = DownloadRecord(
        1,
        '测试番剧',
        '',
        '测试规则',
        {1: episode},
        DateTime(2026, 1, 1),
      );
      final popularController = _OfflinePopularController()..isLoadingMore = true;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  DownloadRecordCard(
                    record: record,
                    expanded: true,
                    onToggle: () {},
                    onResumeAll: () {},
                    onDeleteAll: () {},
                    totalSpeed: 0,
                    episodeTileBuilder: () => [
                      DownloadEpisodeTile(
                        episode: episode,
                        statusText: '下载中 50%',
                      ),
                    ],
                  ),
                  const SyncFeedback(
                    message: '正在同步',
                    busy: true,
                    progress: 0.4,
                  ),
                  SizedBox(
                    height: 300,
                    child: PopularPage(controller: popularController),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // OFF -> 4 LinearProgressIndicators (record, episode, sync, popular)
      expect(find.byType(LinearProgressIndicator), findsNWidgets(4));
      expect(find.byType(WavyProgressIndicator), findsNothing);

      // ON -> 4 WavyProgressIndicators
      await _setFlag(tester, SettingsKeys.featureWavyProgress, true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.byType(WavyProgressIndicator), findsNWidgets(4));
      expect(tester.takeException(), isNull);
    });

    testWidgets('WavyProgressIndicator stays idle at 0 and 1 and stops for inactive downloads', (
      tester,
    ) async {
      await _resetFlagsInWidgetTest(tester);

      // value: 0.0 -> flat / idle, must not schedule continuous animation frames
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(child: WavyProgressIndicator(value: 0.0)),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.binding.hasScheduledFrame, isFalse);

      // Transition into active wave range (0.5) -> animates
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(child: WavyProgressIndicator(value: 0.5)),
          ),
        ),
      );
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isTrue);

      // value: 1.0 -> complete / idle, stops animating
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(child: WavyProgressIndicator(value: 1.0)),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.binding.hasScheduledFrame, isFalse);

      // Explicit animate: false keeps active midpoint completely static
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: AdaptiveLinearProgressIndicator(
                value: 0.5,
                forceWavy: true,
                animate: false,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.binding.hasScheduledFrame, isFalse);

      // Inactive downloads (paused / failed / pending) with intermediate progress
      // must not spin WavyProgressIndicator.
      await _setFlag(tester, SettingsKeys.featureWavyProgress, true);
      final pausedEpisode = DownloadEpisode(
        1,
        '第 1 集',
        0,
        DownloadStatus.paused,
        0.5,
        100,
        50,
        '',
        '',
        '',
        null,
        '',
        0,
        '',
      );
      final pendingEpisode = DownloadEpisode(
        2,
        '第 2 集',
        0,
        DownloadStatus.pending,
        0.0,
        100,
        0,
        '',
        '',
        '',
        null,
        '',
        0,
        '',
      );
      final failedEpisode = DownloadEpisode(
        3,
        '第 3 集',
        0,
        DownloadStatus.failed,
        0.5,
        100,
        50,
        '',
        '',
        '',
        null,
        '网络错误',
        0,
        '',
      );
      final pausedRecord = DownloadRecord(
        1,
        '暂停番剧',
        '',
        '测试规则',
        {1: pausedEpisode, 2: pendingEpisode, 3: failedEpisode},
        DateTime(2026, 1, 1),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: DownloadRecordCard(
                record: pausedRecord,
                expanded: true,
                onToggle: () {},
                onResumeAll: () {},
                onDeleteAll: () {},
                totalSpeed: 0,
                episodeTileBuilder: () => [
                  DownloadEpisodeTile(
                    episode: pausedEpisode,
                    statusText: '已暂停 50%',
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(WavyProgressIndicator), findsNWidgets(2));
      expect(tester.binding.hasScheduledFrame, isFalse);
    });
  });

  group('PR #2495: 沉浸式标题栏 (featureImmersiveBars)', () {
    testWidgets('AndroidCaptionBarTopPadding is a pure passthrough when OFF and applies top inset when ON', (
      tester,
    ) async {
      await _resetFlagsInWidgetTest(tester);
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);

      AndroidCaptionBar.setTopInsetForTest(90.0);

      const markerKey = Key('caption_bar_child');
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: AndroidCaptionBarTopPadding(
                enabled: true,
                child: SizedBox(key: markerKey, width: 100, height: 40),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // OFF -> zero top offset (exact pre-change behavior)
      expect(tester.getTopLeft(find.byKey(markerKey)).dy, 0.0);

      // ON -> 90px / 3.0 DPR = 30.0 logical px top offset
      await _setFlag(tester, SettingsKeys.featureImmersiveBars, true);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.byKey(markerKey)).dy, 30.0);

      // Live inset change updates immediately
      AndroidCaptionBar.setTopInsetForTest(120.0);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.byKey(markerKey)).dy, 40.0);

      // Toggle back OFF -> immediately returns to 0.0
      await _setFlag(tester, SettingsKeys.featureImmersiveBars, false);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.byKey(markerKey)).dy, 0.0);

      // Even when feature is ON, enabled: false (non-fullscreen or PiP) applies 0 padding
      await _setFlag(tester, SettingsKeys.featureImmersiveBars, true);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: AndroidCaptionBarTopPadding(
                enabled: false,
                child: SizedBox(key: markerKey, width: 100, height: 40),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.byKey(markerKey)).dy, 0.0);
    });
  });
}
