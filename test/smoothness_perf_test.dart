import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/app_widget.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/dialog/adaptive_bottom_sheet.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/collect/collect_layout.dart';
import 'package:kazumi/modules/collect/collect_module.dart';
import 'package:kazumi/modules/collect/collect_type.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/pages/collect/collect_library_query.dart';
import 'package:kazumi/pages/collect/collect_library_view.dart';
import 'package:kazumi/pages/menu/menu.dart';
import 'package:kazumi/pages/settings/displaymode_settings.dart';
import 'package:kazumi/pages/video/video_page_layout.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;

  @override
  Future<String?> getTemporaryPath() async => path;
}

BangumiItem _sampleBangumi(
  int id, {
  required String nameCn,
  required String airDate,
  required double rating,
}) {
  return BangumiItem(
    id: id,
    type: 2,
    name: 'Anime $id',
    nameCn: nameCn,
    summary: '',
    airDate: airDate,
    airWeekday: 1,
    rank: id,
    images: const {},
    tags: const [],
    alias: ['别名$id'],
    ratingScore: rating,
    votes: 100,
    votesCount: const [],
    info: '',
  );
}

void main() {
  group('selectPreferredDisplayMode', () {
    const mode60 = DisplayMode(id: 1, width: 1220, height: 2712, refreshRate: 60.0);
    const mode120 = DisplayMode(id: 2, width: 1220, height: 2712, refreshRate: 120.0);
    const modeLowRes120 = DisplayMode(id: 3, width: 1080, height: 2400, refreshRate: 120.0);
    final modes = <DisplayMode>[DisplayMode.auto, mode60, mode120, modeLowRes120];

    test('defaults to highest refresh rate at active resolution when unset', () {
      final selected = selectPreferredDisplayMode(
        modes,
        storedMode: null,
        activeMode: mode60,
      );
      expect(selected, mode120);
    });

    test('honors explicit user selection including DisplayMode.auto', () {
      final selectedAuto = selectPreferredDisplayMode(
        modes,
        storedMode: DisplayMode.auto.toString(),
        activeMode: mode60,
      );
      expect(selectedAuto, DisplayMode.auto);

      final selected60 = selectPreferredDisplayMode(
        modes,
        storedMode: mode60.toString(),
        activeMode: mode120,
      );
      expect(selected60, mode60);
    });

    test('picks highest resolution among max refresh rate ties when active is null', () {
      final selected = selectPreferredDisplayMode(modes, storedMode: null);
      expect(selected, mode120);
    });

    test('falls back to high refresh when storedMode is empty or from another device', () {
      expect(
        selectPreferredDisplayMode(modes, storedMode: '  ', activeMode: mode60),
        mode120,
      );
      expect(
        selectPreferredDisplayMode(
          modes,
          storedMode: '#9 1440x3200 @ 120Hz',
          activeMode: mode60,
        ),
        mode120,
      );
    });
  });

  group('CollectLibraryQuery caching & fast-path', () {
    final now = DateTime(2026, 12, 6, 12, 0);
    final entries = <CollectedBangumi>[
      CollectedBangumi(
        _sampleBangumi(1, nameCn: '芙莉莲', airDate: '2023-09-29', rating: 9.2),
        now.subtract(const Duration(hours: 2)),
        CollectType.watching.value,
      ),
      CollectedBangumi(
        _sampleBangumi(2, nameCn: '孤独摇滚', airDate: '2022-10-08', rating: 8.8),
        now.subtract(const Duration(hours: 1)),
        CollectType.watched.value,
      ),
      CollectedBangumi(
        _sampleBangumi(3, nameCn: '未收藏条目', airDate: '2024-01-01', rating: 7.0),
        now,
        CollectType.none.value,
      ),
    ];

    test('computes O(1) category counts and caches sorted results', () {
      final query = CollectLibraryQuery(entries, '');
      expect(query.count(null), 2);
      expect(query.count(CollectType.watching), 1);
      expect(query.count(CollectType.watched), 1);
      expect(query.count(CollectType.abandoned), 0);

      final byAirDate1 = query.results(null, CollectSort.airDate);
      final byAirDate2 = query.results(null, CollectSort.airDate);
      expect(identical(byAirDate1, byAirDate2), isTrue);
      expect(byAirDate1.map((e) => e.bangumiItem.id).toList(), [1, 2]);

      final byRating = query.results(null, CollectSort.rating);
      expect(byRating.map((e) => e.bangumiItem.id).toList(), [1, 2]);

      final byRecent = query.results(null, CollectSort.recentlyChanged);
      expect(byRecent.map((e) => e.bangumiItem.id).toList(), [2, 1]);
    });

    test('filters by multi-term query across nameCn and alias', () {
      final query = CollectLibraryQuery(entries, '别名1');
      expect(query.count(null), 1);
      expect(query.results(null, CollectSort.title).single.bangumiItem.id, 1);
    });
  });

  group('JellyfinService.buildPrimaryImageUrl with preloaded config', () {
    test('uses preloaded config and baseUrl without Hive access', () {
      final service = JellyfinService();
      const config = JellyfinConfig(
        serverUrl: 'http://192.168.1.10:8096',
        serverUrls: ['http://192.168.1.10:8096'],
        activeServerUrl: 'http://192.168.1.10:8096',
        username: 'demo',
        accessToken: 'tok-123',
        userId: 'usr-1',
      );
      const item = JellyfinMediaItem(
        id: 'item-42',
        name: 'Demo Series',
        type: 'Series',
        primaryImageTag: 'tag-abc',
      );
      final url = service.buildPrimaryImageUrl(
        item,
        maxHeight: 450,
        config: config,
        baseUrl: 'http://192.168.1.10:8096',
      );
      expect(
        url,
        'http://192.168.1.10:8096/Items/item-42/Images/Primary'
        '?maxHeight=450&tag=tag-abc&api_key=tok-123',
      );
    });
  });

  group('VideoPageLayout lazy panel builders', () {
    testWidgets('only builds tabs in portrait and only sidePanel in fullscreen',
        (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var tabsBuilds = 0;
      var sidePanelBuilds = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: VideoPageLayout(
            fullscreen: false,
            isPip: false,
            playerBuilder: (_, _) => const SizedBox.shrink(),
            tabsBuilder: (_) {
              tabsBuilds++;
              return const Text('PORTRAIT_TABS');
            },
            sidePanelBuilder: (_) {
              sidePanelBuilds++;
              return const Text('SIDE_PANEL');
            },
          ),
        ),
      );

      expect(tabsBuilds, 1);
      expect(sidePanelBuilds, 0);
      expect(find.text('PORTRAIT_TABS'), findsOneWidget);
      expect(find.text('SIDE_PANEL'), findsNothing);

      await tester.pumpWidget(
        MaterialApp(
          home: VideoPageLayout(
            fullscreen: true,
            isPip: false,
            playerBuilder: (_, _) => const SizedBox.shrink(),
            tabsBuilder: (_) {
              tabsBuilds++;
              return const Text('PORTRAIT_TABS');
            },
            sidePanelBuilder: (_) {
              sidePanelBuilds++;
              return const Text('SIDE_PANEL');
            },
          ),
        ),
      );

      expect(tabsBuilds, 1);
      expect(sidePanelBuilds, 1);
      expect(find.text('SIDE_PANEL'), findsOneWidget);
    });
  });

  group('ScaffoldMenu swipe tab caching & TickerMode gating', () {
    late Directory tempDir;

    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      tempDir = await Directory.systemTemp.createTemp('kazumi_smoothness_test_');
      PathProviderPlatform.instance = _TestPathProvider(tempDir.path);
      Hive.init(tempDir.path);
      await GStorage.init();
    });

    tearDownAll(() async {
      await Hive.close();
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    testWidgets('caches built tab widgets and mutes off-screen tab tickers',
        (tester) async {
      await tester.runAsync(() async {
        await GStorage.putSetting(SettingsKeys.navigationSwipe, true);
        await GStorage.putSetting(SettingsKeys.featureNewHome, false);
        await GStorage.putSetting(SettingsKeys.featureCapsuleAppBar, false);
      });
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final buildCounts = <String, int>{};
      final tickerStates = <String, bool>{};

      await tester.pumpWidget(
        MaterialApp(
          home: ScaffoldMenu(
            location: '/tab/popular/',
            tabPageBuilder: (context, item) {
              buildCounts[item.id] = (buildCounts[item.id] ?? 0) + 1;
              return Builder(
                builder: (innerContext) {
                  tickerStates[item.id] = TickerMode.valuesOf(innerContext).enabled;
                  return Center(child: Text('tab-${item.id}'));
                },
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(buildCounts['popular'], 1);
      expect(tickerStates['popular'], isTrue);

      // Tap second destination (timeline)
      await tester.tap(find.byType(NavigationDestination).at(1));
      await tester.pumpAndSettle();

      expect(buildCounts['popular'], 1);
      expect(buildCounts['timeline'], 1);
      expect(tickerStates['popular'], isFalse);
      expect(tickerStates['timeline'], isTrue);

      // Tap back to popular: neither tab should call tabPageBuilder again.
      await tester.tap(find.byType(NavigationDestination).at(0));
      await tester.pumpAndSettle();

      expect(buildCounts['popular'], 1);
      expect(buildCounts['timeline'], 1);
      expect(tickerStates['popular'], isTrue);
      expect(tickerStates['timeline'], isFalse);
    });

    testWidgets('opening SetDisplayMode with unset displayMode does not overwrite 120Hz default',
        (tester) async {
      await tester.runAsync(() async {
        await GStorage.putSetting(SettingsKeys.displayMode, null);
      });

      var setPreferredCalls = 0;
      const channel = MethodChannel('flutter_display_mode');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async {
          switch (call.method) {
            case 'getSupportedModes':
              return <Map<String, dynamic>>[
                {'id': 1, 'width': 1220, 'height': 2712, 'refreshRate': 60.0},
                {'id': 2, 'width': 1220, 'height': 2712, 'refreshRate': 120.0},
              ];
            case 'getActiveMode':
            case 'getPreferredMode':
              return {'id': 2, 'width': 1220, 'height': 2712, 'refreshRate': 120.0};
            case 'setPreferredMode':
              setPreferredCalls++;
              return null;
            default:
              return null;
          }
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      await tester.pumpWidget(const MaterialApp(home: SetDisplayMode()));
      await tester.pumpAndSettle();

      expect(setPreferredCalls, 0);
      expect(GStorage.getSetting(SettingsKeys.displayMode), isNull);
    });

    testWidgets('showAdaptiveBottomSheet removes bottom viewInsets to prevent double padding and landscape IME overflow',
        (tester) async {
      tester.view.physicalSize = const Size(854, 393);
      tester.view.devicePixelRatio = 1.0;
      tester.view.viewInsets = const FakeViewPadding(bottom: 240);
      addTearDown(tester.view.reset);

      double? innerBottomInset;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showAdaptiveBottomSheet<void>(
                    context: context,
                    builder: (sheetCtx) {
                      innerBottomInset =
                          MediaQuery.viewInsetsOf(sheetCtx).bottom;
                      return Padding(
                        padding: EdgeInsets.only(bottom: innerBottomInset!),
                        child: const SizedBox(
                          height: 80,
                          child: Center(child: Text('SHEET_BODY')),
                        ),
                      );
                    },
                  );
                },
                child: const Text('OPEN_SHEET'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('OPEN_SHEET'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(innerBottomInset, 0.0);
      expect(find.text('SHEET_BODY'), findsOneWidget);
    });

    testWidgets('NetworkImgLayer matches fadeOutDuration to fadeInDuration to avoid blank flash',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: NetworkImgLayer(
              src: 'https://example.com/poster.jpg',
              width: 120,
              height: 180,
            ),
          ),
        ),
      );
      final cached =
          tester.widget<CachedNetworkImage>(find.byType(CachedNetworkImage));
      expect(cached.fadeInDuration, const Duration(milliseconds: 80));
      expect(cached.fadeOutDuration, const Duration(milliseconds: 80));
    });

    testWidgets('CollectLibraryView invalidates query cache on in-place BangumiItem update',
        (tester) async {
      final now = DateTime(2026, 12, 6, 12, 0);
      final entry = CollectedBangumi(
        _sampleBangumi(10, nameCn: '旧标题', airDate: '2024-01-01', rating: 7.5),
        now,
        CollectType.watching.value,
      );
      final entries = <CollectedBangumi>[entry];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CollectLibraryView(
              entries: entries,
              showRating: true,
              onOpen: (_) {},
              onChangeType: (_, _) {},
              canEdit: (_) => true,
              layout: CollectLayout.list,
              onLayoutChanged: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('旧标题'), findsOneWidget);

      // 模拟 CollectCrudRepository.updateCollectible 原地替换 bangumiItem（保持同一 CollectedBangumi 与 time）。
      entry.bangumiItem = _sampleBangumi(
        10,
        nameCn: '刷新后的新标题',
        airDate: '2024-01-01',
        rating: 9.4,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CollectLibraryView(
              entries: entries,
              showRating: true,
              onOpen: (_) {},
              onChangeType: (_, _) {},
              canEdit: (_) => true,
              layout: CollectLayout.list,
              onLayoutChanged: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('刷新后的新标题'), findsOneWidget);
    });
  });
}
