import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/pages/settings/interface_settings.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

Future<void> _invokeRealIoAndWait(
  WidgetTester tester,
  void Function() action, {
  required bool Function() isDone,
  Duration timeout = const Duration(seconds: 5),
}) async {
  await tester.runAsync(() async {
    action();
  });
  final deadline = DateTime.now().add(timeout);
  while (true) {
    await tester.pump();
    if (isDone()) {
      break;
    }
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out after $timeout waiting for real Hive IO to complete');
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pumpAndSettle();
}

Future<void> _tryDeleteDirectory(Directory dir) async {
  for (var attempt = 0; attempt < 5; attempt++) {
    if (!await dir.exists()) return;
    try {
      await dir.delete(recursive: true);
      return;
    } on FileSystemException {
      if (attempt == 4) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform originalPaths;

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('kazumi_iface_test_');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(directory.path);
    Hive.init(directory.path);
    await GStorage.init();
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    await _tryDeleteDirectory(directory);
  });

  testWidgets('toggling each of the 5 feature switches persists ON and OFF', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      const MaterialApp(home: InterfaceSettingsPage()),
    );
    await tester.pumpAndSettle();

    expect(find.text('界面增强'), findsOneWidget);

    final switchEntries = <(String, SettingKey<bool>)>[
      ('新发现页', SettingsKeys.featureNewHome),
      ('胶囊样式', SettingsKeys.featureCapsuleAppBar),
      ('精简播放提示', SettingsKeys.featureCompactHud),
      ('波浪进度条', SettingsKeys.featureWavyProgress),
      ('沉浸式标题栏（Android 16）', SettingsKeys.featureImmersiveBars),
    ];

    for (final (title, key) in switchEntries) {
      final tileFinder = find.text(title);
      await tester.scrollUntilVisible(
        tileFinder,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(tileFinder.hitTestable(), findsOneWidget);
      expect(GStorage.getSetting(key), isFalse);

      final tileWidgetFinder = find.ancestor(
        of: tileFinder,
        matching: find.byType(SettingsTile<dynamic>),
      );
      final inkWell = tester.widget<InkWell>(
        find.descendant(of: tileWidgetFinder, matching: find.byType(InkWell)),
      );
      final initialSwitch = tester.widget<Switch>(
        find.descendant(of: tileWidgetFinder, matching: find.byType(Switch)),
      );
      expect(initialSwitch.value, isFalse, reason: '$title starts OFF');

      // Invoke row tap handler inside real async zone and poll until both Hive
      // and the widget's post-save setState reflect the new value.
      bool switchMatches(bool expected) {
        final current = tester.widget<Switch>(
          find.descendant(of: tileWidgetFinder, matching: find.byType(Switch)),
        );
        return GStorage.getSetting(key) == expected &&
            current.value == expected;
      }

      await _invokeRealIoAndWait(
        tester,
        () => inkWell.onTap!(),
        isDone: () => switchMatches(true),
      );
      expect(GStorage.getSetting(key), isTrue, reason: '$title persisted ON');

      final enabledSwitch = tester.widget<Switch>(
        find.descendant(of: tileWidgetFinder, matching: find.byType(Switch)),
      );
      expect(enabledSwitch.value, isTrue, reason: '$title switch reflects ON');

      await _invokeRealIoAndWait(
        tester,
        () => enabledSwitch.onChanged!(false),
        isDone: () => switchMatches(false),
      );
      expect(GStorage.getSetting(key), isFalse, reason: '$title persisted OFF');

      final disabledSwitch = tester.widget<Switch>(
        find.descendant(of: tileWidgetFinder, matching: find.byType(Switch)),
      );
      expect(
        disabledSwitch.value,
        isFalse,
        reason: '$title switch reflects OFF',
      );
    }
  });
}
