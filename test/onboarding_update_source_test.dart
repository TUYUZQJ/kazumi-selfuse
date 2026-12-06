import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/pages/my/my_controller.dart';
import 'package:kazumi/pages/onboarding/onboarding_page.dart';
import 'package:kazumi/pages/onboarding/steps/update_source_step.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/repositories/danmaku_shield_repository.dart';
import 'package:kazumi/repositories/download_repository.dart';
import 'package:kazumi/repositories/history_repository.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/update/update_source_prober.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestOnboardingPaths extends PathProviderPlatform {
  _TestOnboardingPaths(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;

  @override
  Future<String?> getTemporaryPath() async => path;
}

Future<void> _tapWithRealIo(
  WidgetTester tester,
  Finder finder, {
  required bool Function() isDone,
  Duration timeout = const Duration(seconds: 5),
}) async {
  await tester.runAsync(() async {
    await tester.tap(finder);
  });
  final deadline = DateTime.now().add(timeout);
  while (true) {
    await tester.pump(const Duration(milliseconds: 50));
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
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  group('UpdateSourceStep wording and source-type badges', () {
    testWidgets(
      'displays self-hosted update.json copy with generic placeholders and no upstream wording',
      (tester) async {
        final primaryController = TextEditingController();
        final backupController = TextEditingController();
        addTearDown(() {
          primaryController.dispose();
          backupController.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: UpdateSourceStep(
                autoUpdateEnabled: true,
                onAutoUpdateChanged: (_) {},
                primaryUrlController: primaryController,
                backupUrlController: backupController,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('配置应用更新'), findsOneWidget);
        expect(find.textContaining('update.json'), findsWidgets);
        expect(find.text('应用内自动检查'), findsOneWidget);
        expect(find.text('暂不自动检查'), findsOneWidget);
        expect(find.text('更新源地址（可选）'), findsOneWidget);
        expect(find.text('主源 #1'), findsOneWidget);
        expect(find.text('备用 #2'), findsOneWidget);
        expect(
          find.textContaining('http://192.168.1.10:8899'),
          findsWidgets,
        );
        expect(
          find.textContaining('http://my-pc.tailxxxx.ts.net:8899'),
          findsWidgets,
        );
        expect(find.textContaining('留空可直接跳过'), findsWidgets);

        // 上游语境词不可残留
        expect(find.textContaining('F-Droid'), findsNothing);
        expect(find.textContaining('Releases'), findsNothing);
        expect(find.textContaining('Predidit'), findsNothing);
        expect(find.textContaining('上游'), findsNothing);
      },
    );

    testWidgets(
      'shows 自建源 and GitHub 源 pills aligned with update_source_url_list',
      (tester) async {
        final primaryController = TextEditingController();
        final backupController = TextEditingController();
        var changeCount = 0;
        addTearDown(() {
          primaryController.dispose();
          backupController.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: UpdateSourceStep(
                autoUpdateEnabled: true,
                onAutoUpdateChanged: (_) {},
                primaryUrlController: primaryController,
                backupUrlController: backupController,
                onSourceUrlChanged: () => changeCount++,
              ),
            ),
          ),
        );

        expect(find.text('自建源'), findsNothing);
        expect(find.text('GitHub 源'), findsNothing);

        final fields = find.byType(TextField);
        expect(fields, findsNWidgets(2));

        // 主源输入局域网目录地址 → 识别为「自建源」
        await tester.enterText(fields.at(0), 'http://192.168.1.10:8899');
        await tester.pump();
        expect(find.text('自建源'), findsOneWidget);
        expect(changeCount, greaterThan(0));

        // 备用输入 GitHub 仓库清单地址 → 识别为「GitHub 源」
        await tester.enterText(
          fields.at(1),
          'https://github.com/example/kazumi-selfuse',
        );
        await tester.pump();
        expect(find.text('自建源'), findsOneWidget);
        expect(find.text('GitHub 源'), findsOneWidget);

        // 点击清空按钮可清空主源
        final clearButton = find.byTooltip('清空').first;
        await tester.ensureVisible(clearButton);
        await tester.pump();
        await tester.tap(clearButton);
        await tester.pump();
        expect(primaryController.text, isEmpty);
        expect(find.text('自建源'), findsNothing);
        expect(find.text('GitHub 源'), findsOneWidget);
      },
    );

    testWidgets(
      'hides optional URL card when autoUpdateEnabled is false',
      (tester) async {
        final primaryController = TextEditingController();
        final backupController = TextEditingController();
        addTearDown(() {
          primaryController.dispose();
          backupController.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: UpdateSourceStep(
                autoUpdateEnabled: false,
                onAutoUpdateChanged: (_) {},
                primaryUrlController: primaryController,
                backupUrlController: backupController,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('更新源地址（可选）'), findsNothing);
        expect(find.byType(TextField), findsNothing);
      },
    );

    testWidgets(
      'renders cleanly without overflow on narrow 360dp screen with 2.0x text scaling',
      (tester) async {
        tester.view.physicalSize = const Size(360, 740);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final primaryController = TextEditingController(
          text: 'http://192.168.1.10:8899',
        );
        final backupController = TextEditingController(
          text: 'https://github.com/example/kazumi-selfuse',
        );
        addTearDown(() {
          primaryController.dispose();
          backupController.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(360, 740),
                textScaler: TextScaler.linear(2.0),
              ),
              child: Scaffold(
                body: UpdateSourceStep(
                  autoUpdateEnabled: true,
                  onAutoUpdateChanged: (_) {},
                  primaryUrlController: primaryController,
                  backupUrlController: backupController,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('配置应用更新'), findsOneWidget);
        expect(find.text('自建源'), findsOneWidget);
        expect(find.text('GitHub 源'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('OnboardingPage update step flow and persistence', () {
    late Directory hiveDir;
    late PathProviderPlatform originalPaths;

    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      hiveDir = await Directory.systemTemp.createTemp('kazumi_onboarding_');
      originalPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _TestOnboardingPaths(hiveDir.path);
      Hive.init(hiveDir.path);
      await GStorage.init();
    });

    setUp(() async {
      await GStorage.putSetting(SettingsKeys.autoUpdate, true);
      await GStorage.putSetting(SettingsKeys.updateManifestUrls, '');
      await GStorage.putSetting(SettingsKeys.onboardingCompleted, false);
    });

    tearDownAll(() async {
      await Hive.close();
      PathProviderPlatform.instance = originalPaths;
      for (var attempt = 0; attempt < 5; attempt++) {
        if (!await hiveDir.exists()) break;
        try {
          await hiveDir.delete(recursive: true);
          break;
        } on FileSystemException {
          if (attempt == 4) rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    });

    Future<void> pumpOnboardingToUpdateStep(WidgetTester tester) async {
      tester.view.physicalSize = const Size(900, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final pluginsController = PluginsController(
        catalogLoader: (repo, {bool forceRefresh = false}) async => const [],
      );
      final myController = MyController(
        HistoryRepository(),
        DownloadRepository(),
        DanmakuShieldRepository(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(900, 1200),
              disableAnimations: true,
            ),
            child: OnboardingPage(
              pluginsController: pluginsController,
              myController: myController,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // 从免责声明进入「更新来源」步骤
      await tester.tap(find.text('同意并继续'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('配置应用更新'), findsOneWidget);
    }

    testWidgets(
      'allows leaving source URLs empty and skipping with 跳过 button',
      (tester) async {
        await pumpOnboardingToUpdateStep(tester);

        expect(find.text('跳过'), findsOneWidget);
        await tester.tap(find.text('跳过'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        // 已前进到「访问加速」步骤
        expect(find.text('让连接更顺畅'), findsOneWidget);
        expect(GStorage.getSetting(SettingsKeys.autoUpdate), isTrue);
        expect(GStorage.getSetting(SettingsKeys.updateManifestUrls), '');
      },
    );

    testWidgets(
      'validates invalid and duplicate URLs, persists valid LAN + Tailscale URLs',
      (tester) async {
        await pumpOnboardingToUpdateStep(tester);

        final fields = find.byType(TextField);
        expect(fields, findsNWidgets(2));

        // 1. 非法地址阻止继续并给出明确错误提示
        await tester.enterText(fields.at(0), '192.168.1.10:8899');
        await tester.pump();
        expect(find.text('继续'), findsOneWidget);

        await tester.tap(find.text('继续'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('配置应用更新'), findsOneWidget);
        expect(find.text('请输入完整的 http:// 或 https:// 地址'), findsOneWidget);

        // 2. 修正主源后，填入重复备用源 → 提示重复
        await tester.enterText(fields.at(0), 'http://192.168.1.10:8899/');
        await tester.enterText(fields.at(1), 'http://192.168.1.10:8899');
        await tester.pump();

        await tester.tap(find.text('继续'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('配置应用更新'), findsOneWidget);
        expect(find.text('该地址与主源重复'), findsOneWidget);

        // 3. 备用源改为 Tailscale 清单地址 → 校验通过、规范化保存并进入下一步
        await tester.enterText(
          fields.at(1),
          'http://my-pc.tailxxxx.ts.net:8899/update.json',
        );
        await tester.pump();

        await _tapWithRealIo(
          tester,
          find.text('继续'),
          isDone: () =>
              parseStoredUpdateSourceUrls(
                    GStorage.getSetting(SettingsKeys.updateManifestUrls),
                  ).length ==
                  2 &&
              find.text('让连接更顺畅').evaluate().isNotEmpty,
        );
        await tester.pump(const Duration(seconds: 3));

        expect(find.text('让连接更顺畅'), findsOneWidget);
        final saved = parseStoredUpdateSourceUrls(
          GStorage.getSetting(SettingsKeys.updateManifestUrls),
        );
        expect(
          saved,
          const <String>[
            'http://192.168.1.10:8899',
            'http://my-pc.tailxxxx.ts.net:8899/update.json',
          ],
        );
      },
    );

    testWidgets(
      'switching to 暂不自动检查 persists autoUpdate=false and skips URL validation',
      (tester) async {
        await pumpOnboardingToUpdateStep(tester);

        // 先输入一个未填完的地址，再切换为「暂不自动检查」
        await tester.enterText(find.byType(TextField).first, 'invalid-url');
        await tester.pump();

        await _tapWithRealIo(
          tester,
          find.text('暂不自动检查'),
          isDone: () =>
              GStorage.getSetting(SettingsKeys.autoUpdate) == false &&
              find.text('更新源地址（可选）').evaluate().isEmpty,
        );

        expect(GStorage.getSetting(SettingsKeys.autoUpdate), isFalse);
        expect(find.text('更新源地址（可选）'), findsNothing);
        expect(find.text('继续'), findsOneWidget);

        await tester.tap(find.text('继续'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('让连接更顺畅'), findsOneWidget);
      },
    );
  });
}
