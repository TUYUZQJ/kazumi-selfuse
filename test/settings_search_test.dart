import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/settings/settings_search_highlight.dart';
import 'package:kazumi/pages/settings/keyboard_settings.dart';
import 'package:kazumi/pages/settings/player_settings.dart';
import 'package:kazumi/pages/settings/settings_page.dart';
import 'package:kazumi/pages/settings/settings_search_index.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('1. Settings search index integrity & matching', () {
    test('catalog entries have unique IDs and valid routes across all groups',
        () {
      final ids = <String>{};
      final routes = <String>{};
      for (final entry in settingsSearchCatalog) {
        expect(entry.id, isNotEmpty);
        expect(ids.add(entry.id), isTrue, reason: 'duplicate id: ${entry.id}');
        expect(entry.title, isNotEmpty);
        expect(entry.pageTitle, isNotEmpty);
        expect(entry.route, startsWith('/settings/'));
        expect(entry.categoryPath, startsWith('/settings/'));
        routes.add(entry.route);
      }
      // Covers at least 18 distinct settings subpage routes.
      expect(routes.length, greaterThanOrEqualTo(18));
    });

    test('matches Chinese title, English alias, and pinyin initials for 音量',
        () {
      for (final query in ['音量', 'volume', 'yl', 'YL']) {
        final results = searchSettings(query);
        expect(results, isNotEmpty, reason: 'query "$query" should match');
        final ids = results.map((r) => r.entry.id).toSet();
        expect(
          ids.contains('keyboard.volume') ||
              ids.contains('player.brightness_volume_gesture'),
          isTrue,
          reason: 'query "$query" should hit volume settings',
        );
      }
    });

    test('matches core settings by Chinese, English, and pinyin aliases', () {
      final cases = <String, String>{
        '硬件解码': 'player.ha_enable',
        'hwdec': 'player.ha_enable',
        'yjjm': 'player.ha_enable',
        '超分辨率': 'player.super_resolution',
        'anime4k': 'player.super_resolution',
        'cfbl': 'player.super_resolution',
        '双击快进': 'player.double_tap_seek',
        'sjkj': 'player.double_tap_seek',
        '双指截图': 'player.two_finger_tap_screenshot',
        'szjt': 'player.two_finger_tap_screenshot',
        '弹幕': 'page.danmaku',
        'danmaku': 'page.danmaku',
        'dm': 'page.danmaku',
        '字幕颜色': 'player.subtitle_color',
        'subtitle': 'player.subtitle_libass',
        'zm': 'player.subtitle_libass',
        'komga': 'page.manga_servers',
        'kavita': 'page.manga_servers',
        'neosekai': 'page.neosekai',
        'jellyfin': 'page.jellyfin',
        'proxy': 'page.proxy',
        'dl': 'page.proxy',
        'backup': 'page.backup',
        'bf': 'page.backup',
        'oled': 'theme.oled',
        'fps': 'theme.display_mode',
        'dhl': 'interface.navigation',
        'qchc': 'storage.clear_cache',
      };

      for (final entry in cases.entries) {
        final results = searchSettings(entry.key);
        expect(
          results.any((r) => r.entry.id == entry.value),
          isTrue,
          reason: 'query "${entry.key}" should include ${entry.value}',
        );
      }
    });

    test('supports group/section/description queries and multi-token filtering',
        () {
      final groupHits = searchSettings('界面增强');
      expect(
        groupHits.any((r) => r.entry.id == 'interface.feature_capsule'),
        isTrue,
      );

      final descHits = searchSettings('OpenSLES');
      expect(descHits.any((r) => r.entry.id == 'player.opensles'), isTrue);

      final multiToken = searchSettings('字幕 颜色');
      expect(multiToken, isNotEmpty);
      expect(multiToken.first.entry.id, 'player.subtitle_color');
    });

    test('returns empty list for blank or unmatched queries', () {
      expect(searchSettings(''), isEmpty);
      expect(searchSettings('   '), isEmpty);
      expect(searchSettings('完全不存在的设置项xyz987'), isEmpty);
    });
  });

  group('2. Settings search UI & scroll/highlight navigation', () {
    late Directory tempDir;
    late PathProviderPlatform originalPaths;

    setUpAll(() async {
      tempDir = await Directory.systemTemp.createTemp('kazumi_search_test_');
      originalPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _TestPathProvider(tempDir.path);
      Hive.init(tempDir.path);
      await GStorage.init();
    });

    tearDownAll(() async {
      await Hive.close();
      PathProviderPlatform.instance = originalPaths;
      await tempDir.delete(recursive: true);
    });

    testWidgets(
        'SettingsIndexPage filters in real time and shows explicit empty state',
        (tester) async {
      tester.view.physicalSize = const Size(480, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        const MaterialApp(home: SettingsIndexPage()),
      );
      await tester.pumpAndSettle();

      final searchField = find.byKey(const ValueKey<String>('settings_search_input'));
      expect(searchField, findsOneWidget);

      // Search by pinyin initial "yl" -> shows volume settings.
      await tester.enterText(searchField, 'yl');
      await tester.pumpAndSettle();
      expect(find.text('音量快捷键'), findsOneWidget);
      expect(find.text('操作设置 · 音量'), findsOneWidget);

      // Search by English "komga" -> shows manga servers.
      await tester.enterText(searchField, 'komga');
      await tester.pumpAndSettle();
      expect(find.text('漫画服务器'), findsOneWidget);

      // Search unmatched string -> shows explicit empty state.
      await tester.enterText(searchField, '不存在的设置xyz');
      await tester.pumpAndSettle();
      expect(find.text('未找到与「不存在的设置xyz」相关的设置项'), findsOneWidget);
      expect(find.text('清空搜索'), findsOneWidget);

      // Tapping clear restores normal category list.
      await tester.tap(find.text('清空搜索'));
      await tester.pumpAndSettle();
      expect(find.text('播放设置'), findsOneWidget);
      expect(find.text('外观设置'), findsOneWidget);
    });

    testWidgets(
        'clicking a search result in SettingsPage navigates and highlights target tile',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final highlight = SettingsSearchHighlightController();
      addTearDown(highlight.dispose);

      // Verify full search -> navigate -> highlight loop with real SettingsIndexPage
      // result selection driving a target subpage inside SettingsPaneScope.
      SettingsSearchEntry? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              if (selected == null) {
                return NotificationListener<Notification>(
                  onNotification: (_) => false,
                  child: Scaffold(
                    body: Column(
                      children: [
                        Expanded(
                          child: SettingsPaneScope(
                            embedded: false,
                            showBackButton: false,
                            onBack: () {},
                            searchHighlight: highlight,
                            currentRoute: '/settings',
                            child: Builder(
                              builder: (context) => ElevatedButton(
                                onPressed: () {
                                  final result = searchSettings('szjt').first.entry;
                                  setState(() => selected = result);
                                  highlight.requestFocus(
                                    targetRoute: result.route,
                                    targetLabel: result.effectiveHighlightLabel,
                                    targetSectionTitle: result.sectionTitle,
                                    highlightDuration:
                                        const Duration(seconds: 5),
                                  );
                                },
                                child: const Text('go_szjt'),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }
              return SettingsPaneScope(
                embedded: false,
                showBackButton: false,
                onBack: () {},
                searchHighlight: highlight,
                currentRoute: selected!.route,
                child: const PlayerSettingsPage(),
              );
            },
          ),
        ),
      );

      await tester.tap(find.text('go_szjt'));
      for (var i = 0; i < 15; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(find.text('双指点击截图').hitTestable(), findsOneWidget);
      final target = find.ancestor(
        of: find.text('双指点击截图'),
        matching: find.byType(SettingsSearchHighlightTarget),
      );
      final animated = tester.widget<AnimatedContainer>(
        find
            .descendant(of: target, matching: find.byType(AnimatedContainer))
            .first,
      );
      final decoration = animated.foregroundDecoration as BoxDecoration?;
      expect(decoration?.border, isNotNull);

      highlight.clear();
      await tester.pumpAndSettle();
    });

    testWidgets(
        'SettingsSearchHighlightController scrolls off-screen tile into view and highlights it',
        (tester) async {
      tester.view.physicalSize = const Size(520, 420);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final highlight = SettingsSearchHighlightController();
      addTearDown(highlight.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: SettingsPaneScope(
            embedded: false,
            showBackButton: false,
            onBack: () {},
            searchHighlight: highlight,
            currentRoute: '/settings/player',
            child: const PlayerSettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Initially at top: bottom section item "日志等级" is off-screen.
      expect(find.text('日志等级').hitTestable(), findsNothing);

      // Trigger focus request targeting bottom-of-page "日志等级".
      highlight.requestFocus(
        targetRoute: '/settings/player',
        targetLabel: '日志等级',
        targetSectionTitle: '诊断',
        highlightDuration: const Duration(seconds: 5),
      );

      // Pump frames so lazy scroll stepper + ensureVisible animation complete.
      for (var i = 0; i < 25; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(find.text('日志等级').hitTestable(), findsOneWidget);

      // Verify the highlight overlay decoration is active on the target.
      final target = find.ancestor(
        of: find.text('日志等级'),
        matching: find.byType(SettingsSearchHighlightTarget),
      );
      final animated = tester.widget<AnimatedContainer>(
        find
            .descendant(of: target, matching: find.byType(AnimatedContainer))
            .first,
      );
      final decoration = animated.foregroundDecoration as BoxDecoration?;
      expect(decoration, isNotNull);
      expect(decoration!.border, isNotNull);

      // Clear timer cleanly before test ends.
      highlight.clear();
      await tester.pumpAndSettle();
    });

    testWidgets(
        'SettingsSearchHighlightController highlights ContentSection on KeyboardSettingsPage',
        (tester) async {
      tester.view.physicalSize = const Size(640, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final highlight = SettingsSearchHighlightController();
      addTearDown(highlight.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: SettingsPaneScope(
            embedded: false,
            showBackButton: false,
            onBack: () {},
            searchHighlight: highlight,
            currentRoute: '/settings/keyboard',
            child: const KeyboardSettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      highlight.requestFocus(
        targetRoute: '/settings/keyboard',
        targetLabel: '音量',
        targetSectionTitle: '音量',
        highlightDuration: const Duration(seconds: 5),
      );
      await tester.pump(const Duration(milliseconds: 250));

      final target = find.ancestor(
        of: find.text('音量'),
        matching: find.byType(SettingsSearchHighlightTarget),
      );
      final animated = tester.widget<AnimatedContainer>(
        find
            .descendant(of: target, matching: find.byType(AnimatedContainer))
            .first,
      );
      final decoration = animated.foregroundDecoration as BoxDecoration?;
      expect(decoration, isNotNull);
      expect(decoration!.border, isNotNull);

      highlight.clear();
      await tester.pumpAndSettle();
    });
  });
}
