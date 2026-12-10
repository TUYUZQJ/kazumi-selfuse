import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/pages/library/library_jellyfin_view.dart';
import 'package:kazumi/pages/library/library_local_view.dart';
import 'package:kazumi/pages/library/library_tab_state.dart';
import 'package:kazumi/pages/library/media_library_page.dart';
import 'package:kazumi/pages/local/local_history_controller.dart';
import 'package:kazumi/pages/manga/library_manga_view.dart';
import 'package:kazumi/pages/manga_server/library_manga_server_view.dart';
import 'package:kazumi/pages/neosekai/library_neosekai_view.dart';
import 'package:kazumi/repositories/local_history_repository.dart';
import 'package:kazumi/services/jellyfin/jellyfin_playback_reporter.dart';
import 'package:kazumi/services/jellyfin/jellyfin_probe.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/local/local_media_picker_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:skeletonizer/skeletonizer.dart';

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.rootPath);

  final String rootPath;

  @override
  Future<String?> getApplicationSupportPath() async => rootPath;

  @override
  Future<String?> getTemporaryPath() async => rootPath;
}

class _RealHttpOverrides extends HttpOverrides {}

Future<void> _drainWidgetTreeAndHive(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump();
  }
  await tester.runAsync(() => GStorage.flushSettings());
  await tester.pump();
}

class _FakeJellyfinService extends JellyfinService {
  _FakeJellyfinService({required this.fetchCompleterFactory});

  final Future<List<JellyfinLibraryGroup>> Function({required bool probeServer})
  fetchCompleterFactory;

  int fetchCount = 0;
  final List<bool> probeServerCalls = <bool>[];

  @override
  Future<List<JellyfinLibraryGroup>> fetchLibraryGroups({
    bool probeServer = true,
  }) {
    fetchCount++;
    probeServerCalls.add(probeServer);
    return fetchCompleterFactory(probeServer: probeServer);
  }

  @override
  Future<List<JellyfinMediaItem>> fetchResumeItems({
    int limit = 20,
    bool probeServer = false,
  }) async {
    return const <JellyfinMediaItem>[];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory hiveRootDir;
  late PathProviderPlatform originalPaths;

  Future<void> clearSettings() async {
    final entries = GStorage.exportSettingEntries();
    for (final key in entries.keys) {
      await GStorage.deleteRawSettingByName(key);
    }
    await GStorage.flushSettings();
  }

  Future<void> seedConfiguredJellyfin({
    required List<String> serverUrls,
    String activeServerUrl = '',
    String username = 'demo',
    String userId = 'user-1',
    String accessToken = 'token-1',
    String serverName = 'HomeNAS',
  }) async {
    await GStorage.putSetting(SettingsKeys.jellyfinServerUrl, serverUrls.first);
    await GStorage.putSetting(
      SettingsKeys.jellyfinServerUrls,
      jsonEncode(serverUrls),
    );
    await GStorage.putSetting(
      SettingsKeys.jellyfinActiveServerUrl,
      activeServerUrl.isNotEmpty ? activeServerUrl : serverUrls.first,
    );
    await GStorage.putSetting(SettingsKeys.jellyfinUsername, username);
    await GStorage.putSetting(SettingsKeys.jellyfinPassword, 'secret');
    await GStorage.putSetting(SettingsKeys.jellyfinUserId, userId);
    await GStorage.putSetting(SettingsKeys.jellyfinAccessToken, accessToken);
    await GStorage.putSetting(SettingsKeys.jellyfinServerName, serverName);
  }

  setUpAll(() async {
    hiveRootDir = await Directory.systemTemp.createTemp('kazumi_lib_perf_');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPathProvider(hiveRootDir.path);
    Hive.init(p.join(hiveRootDir.path, 'hive'));
    await GStorage.init();
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    if (await hiveRootDir.exists()) {
      await hiveRootDir.delete(recursive: true);
    }
  });

  setUp(() async {
    await clearSettings();
  });

  group('Jellyfin 媒体库缓存序列化往返', () {
    test('SettingsKeys.jellyfinLibraryCache 归属 jellyfin 分组且不纳入跨设备备份清单', () {
      expect(SettingsKeys.jellyfinLibraryCache.group, SettingGroup.jellyfin);
      expect(SettingsKeys.jellyfinLibraryCache.defaultValue, '');
      expect(SettingsKeys.all, isNot(contains(SettingsKeys.jellyfinLibraryCache)));
    });

    test('分组、视图与紧凑条目序列化往返保留首屏字段并裁剪大字段与条数上限', () {
      const config = JellyfinConfig(
        serverUrls: <String>[
          'http://192.168.1.10:8096/',
          'http://100.64.1.2:8096',
        ],
        activeServerUrl: 'http://192.168.1.10:8096',
        username: 'DemoUser',
        userId: 'u-123',
      );
      final switchedActiveConfig = config.copyWith(
        activeServerUrl: 'http://100.64.1.2:8096',
      );
      expect(
        JellyfinLibraryCacheSnapshot.buildScope(config),
        JellyfinLibraryCacheSnapshot.buildScope(switchedActiveConfig),
      );

      final items = List<JellyfinMediaItem>.generate(
        50,
        (index) => JellyfinMediaItem(
          id: 'item-$index',
          name: '番剧 $index',
          type: index.isEven ? 'Series' : 'Movie',
          parentId: 'view-1',
          productionYear: 2024,
          communityRating: 8.6,
          overview: '这是一段非常长且不该落盘的简介内容' * 20,
          primaryImageTag: 'tag-$index',
          backdropImageTag: 'bg-$index',
          runTimeTicks: 1440 * jellyfinTicksPerSecond,
          playbackPositionTicks: 300 * jellyfinTicksPerSecond,
          played: index == 1,
          unplayedItemCount: index.isEven ? 12 : 0,
          originalLanguage: 'ja',
          mediaSources: const <JellyfinMediaSource>[
            JellyfinMediaSource(id: 'ms-1', container: 'mkv'),
          ],
          mediaStreams: const <JellyfinMediaStream>[
            JellyfinMediaStream(index: 0, type: 'Video', codec: 'hevc'),
          ],
        ),
      );
      final groups = <JellyfinLibraryGroup>[
        JellyfinLibraryGroup(
          view: const JellyfinLibraryView(
            id: 'view-1',
            name: '番剧',
            collectionType: 'tvshows',
            type: 'CollectionFolder',
          ),
          items: items,
        ),
        const JellyfinLibraryGroup(
          view: JellyfinLibraryView(
            id: 'view-2',
            name: '剧场版',
            collectionType: 'movies',
          ),
          items: <JellyfinMediaItem>[],
        ),
      ];

      final now = DateTime.utc(2026, 12, 6, 8);
      final snapshot = JellyfinLibraryCacheSnapshot(
        scope: JellyfinLibraryCacheSnapshot.buildScope(config),
        savedAtMs: now.millisecondsSinceEpoch,
        selectedViewId: 'view-1',
        groups: groups,
      );
      final encoded = snapshot.encode();
      // 不含大字段 overview / mediaSources / mediaStreams
      expect(encoded, isNot(contains('不该落盘的简介')));
      expect(encoded, isNot(contains('mediaSources')));
      expect(encoded, isNot(contains('mediaStreams')));

      final decoded = JellyfinLibraryCacheSnapshot.tryDecode(
        encoded,
        expectedScope: JellyfinLibraryCacheSnapshot.buildScope(
          switchedActiveConfig,
        ),
        now: now.add(const Duration(hours: 12)),
      );
      expect(decoded, isNotNull);
      expect(decoded!.selectedViewId, 'view-1');
      expect(decoded.groups, hasLength(2));
      expect(decoded.groups.first.view.id, 'view-1');
      expect(decoded.groups.first.view.name, '番剧');
      expect(decoded.groups.first.view.collectionType, 'tvshows');
      // 超过上限时按 maxCachedItemsPerView 截断
      expect(
        decoded.groups.first.items,
        hasLength(JellyfinLibraryCacheSnapshot.maxCachedItemsPerView),
      );

      final first = decoded.groups.first.items.first;
      expect(first.id, 'item-0');
      expect(first.name, '番剧 0');
      expect(first.type, 'Series');
      expect(first.productionYear, 2024);
      expect(first.communityRating, 8.6);
      expect(first.primaryImageTag, 'tag-0');
      expect(first.backdropImageTag, 'bg-0');
      expect(first.runTimeTicks, 1440 * jellyfinTicksPerSecond);
      expect(first.playbackPositionTicks, 300 * jellyfinTicksPerSecond);
      expect(first.unplayedItemCount, 12);
      expect(first.originalLanguage, 'ja');
      expect(first.overview, isEmpty);
      expect(first.mediaSources, isEmpty);
      expect(first.mediaStreams, isEmpty);

      // 作用域不匹配、超时或损坏 JSON 均安全返回 null
      expect(
        JellyfinLibraryCacheSnapshot.tryDecode(
          encoded,
          expectedScope: 'other-user|u-999|http://other:8096',
          now: now,
        ),
        isNull,
      );
      expect(
        JellyfinLibraryCacheSnapshot.tryDecode(
          encoded,
          expectedScope: JellyfinLibraryCacheSnapshot.buildScope(config),
          now: now.add(const Duration(days: 8)),
        ),
        isNull,
      );
      expect(
        JellyfinLibraryCacheSnapshot.tryDecode(
          '{broken json',
          expectedScope: JellyfinLibraryCacheSnapshot.buildScope(config),
          now: now,
        ),
        isNull,
      );
    });

    test('MediaLibraryTabState 持久化落盘与冷启动恢复及热切保鲜窗口', () async {
      const config = JellyfinConfig(
        serverUrls: <String>['http://192.168.1.10:8096'],
        activeServerUrl: 'http://192.168.1.10:8096',
        username: 'demo',
        userId: 'u-1',
      );
      const groups = <JellyfinLibraryGroup>[
        JellyfinLibraryGroup(
          view: JellyfinLibraryView(
            id: 'v1',
            name: '动画',
            collectionType: 'tvshows',
          ),
          items: <JellyfinMediaItem>[
            JellyfinMediaItem(
              id: 's1',
              name: '葬送的芙莉莲',
              type: 'Series',
              productionYear: 2023,
              unplayedItemCount: 4,
            ),
          ],
        ),
      ];

      final t0 = DateTime.utc(2026, 12, 6, 9, 0, 0);
      final tabState1 = MediaLibraryTabState();
      addTearDown(tabState1.dispose);
      tabState1.updateJellyfinCache(
        groups: groups,
        selectedViewId: 'v1',
        persistForConfig: config,
        progressRevision: 3,
        syncedAt: t0,
      );
      expect(tabState1.isJellyfinCacheFromDisk, isFalse);
      expect(
        tabState1.isJellyfinCacheFresh(
          progressRevision: 3,
          now: t0.add(const Duration(seconds: 10)),
        ),
        isTrue,
      );
      // 播放进度变更或超过 30s 后不再视为新鲜
      expect(
        tabState1.isJellyfinCacheFresh(
          progressRevision: 4,
          now: t0.add(const Duration(seconds: 10)),
        ),
        isFalse,
      );
      expect(
        tabState1.isJellyfinCacheFresh(
          progressRevision: 3,
          now: t0.add(const Duration(seconds: 31)),
        ),
        isFalse,
      );

      await GStorage.flushSettings();

      // 模拟 App 重启：全新 MediaLibraryTabState 同步从 Hive 恢复
      final tabState2 = MediaLibraryTabState();
      addTearDown(tabState2.dispose);
      expect(tabState2.cachedGroups, isEmpty);
      final hydrated = tabState2.hydrateJellyfinCacheIfNeeded(
        config,
        now: t0.add(const Duration(hours: 1)),
      );
      expect(hydrated, isTrue);
      expect(tabState2.isJellyfinCacheFromDisk, isTrue);
      expect(tabState2.selectedViewId, 'v1');
      expect(tabState2.cachedGroups, hasLength(1));
      expect(tabState2.cachedGroups.first.items.first.name, '葬送的芙莉莲');

      // 清除持久缓存后无法再恢复
      tabState2.clearJellyfinCache(clearPersisted: true);
      await GStorage.flushSettings();
      final tabState3 = MediaLibraryTabState();
      addTearDown(tabState3.dispose);
      expect(tabState3.hydrateJellyfinCacheIfNeeded(config, now: t0), isFalse);
    });
  });

  group('JellyfinService 探测复用与单地址免串行探测', () {
    test('probeAndSelectServer 在 TTL 内复用探测结果，preferCached=false 强制重探', () async {
      await seedConfiguredJellyfin(
        serverUrls: const <String>[
          'http://192.168.1.10:8096',
          'http://100.64.1.2:8096',
        ],
      );

      var now = DateTime.utc(2026, 12, 6, 10, 0, 0);
      var probeCalls = 0;
      final service = JellyfinService(
        nowProvider: () => now,
        prober: JellyfinEndpointProber(
          probeOverride: (url, {required timeout, cancelToken}) async {
            probeCalls++;
            return JellyfinEndpointProbeResult(
              url: url,
              status: JellyfinEndpointStatus.reachable,
              statusCode: 200,
              latency: const Duration(milliseconds: 12),
              reason: '可连接',
            );
          },
        ),
      );
      addTearDown(service.dispose);

      final first = await service.probeAndSelectServer(preferCached: true);
      expect(first.selectedUrl, 'http://192.168.1.10:8096');
      expect(probeCalls, 1);

      // 30 秒内再次调用命中缓存，不再发起网络探测
      now = now.add(const Duration(seconds: 30));
      final second = await service.probeAndSelectServer(preferCached: true);
      expect(second.selectedUrl, 'http://192.168.1.10:8096');
      expect(probeCalls, 1);

      // 显式重连（preferCached: false）强制绕过缓存并并发探测 2 个候选地址
      await service.probeAndSelectServer(preferCached: false);
      expect(probeCalls, 3);

      // 超过 60 秒后再次自动探测（命中局域网缓存仅探 1 次）
      now = now.add(const Duration(seconds: 61));
      await service.probeAndSelectServer(preferCached: true);
      expect(probeCalls, 4);
    });

    test('单地址且已有会话时 fetchLibraryGroups 跳过串行探测并从 Views 记录延迟', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var publicInfoHits = 0;
      var viewsHits = 0;
      server.listen((request) {
        if (request.uri.path == '/System/Info/Public') {
          publicInfoHits++;
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(<String, dynamic>{'ServerName': 'Mock'}));
        } else if (request.uri.path == '/Users/user-1/Views') {
          viewsHits++;
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, dynamic>{
                'Items': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'Id': 'v1',
                    'Name': '番剧',
                    'CollectionType': 'tvshows',
                  },
                ],
              }),
            );
        } else if (request.uri.path == '/Items') {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, dynamic>{
                'Items': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'Id': 's1',
                    'Name': '孤独摇滚！',
                    'Type': 'Series',
                  },
                ],
              }),
            );
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        unawaited(request.response.close());
      });
      addTearDown(() => server.close(force: true));

      final baseUrl = 'http://127.0.0.1:${server.port}';
      await seedConfiguredJellyfin(serverUrls: <String>[baseUrl]);

      var probeOverrideHits = 0;
      final service = JellyfinService(
        prober: JellyfinEndpointProber(
          probeOverride: (url, {required timeout, cancelToken}) async {
            probeOverrideHits++;
            return JellyfinEndpointProbeResult(
              url: url,
              status: JellyfinEndpointStatus.reachable,
              statusCode: 200,
              reason: '可连接',
            );
          },
        ),
      );
      addTearDown(service.dispose);

      final groups = await HttpOverrides.runWithHttpOverrides(
        () => service.fetchLibraryGroups(probeServer: true),
        _RealHttpOverrides(),
      );
      expect(groups, hasLength(1));
      expect(groups.first.items.single.name, '孤独摇滚！');
      expect(viewsHits, 1);
      expect(publicInfoHits, 0);
      expect(probeOverrideHits, 0);
      expect(service.lastProbeResults[baseUrl]?.isReachable, isTrue);
      expect(service.lastProbeResults[baseUrl]?.latency, isNotNull);
    });
  });

  group('媒体库打开 Tailscale', () {
    const intentUrl = 'intent://#Intent;package=com.tailscale.ipn;end';
    const machinesUrl = 'https://login.tailscale.com/admin/machines';
    const tooltip = '打开 Tailscale';
    const tailnetTooltip = '打开 Tailscale（当前服务器需要 Tailscale）';
    const lanMessage = '当前使用的是局域网地址，可能不需要 Tailscale';
    const failureMessage = '未检测到 Tailscale，请先安装或在系统里打开';

    List<String> mockLaunchers(
      WidgetTester tester, {
      required TargetPlatform platform,
      required bool Function(String url) launchUrl,
      bool opensNativeApp = false,
    }) {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final calls = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/url_launcher'),
        (call) async {
          expect(call.method, 'launch');
          expect(call.arguments['useWebView'], isFalse);
          expect(call.arguments['useSafariVC'], isFalse);
          expect(call.arguments['universalLinksOnly'], isFalse);
          final url = call.arguments['url'] as String;
          calls.add(url);
          return launchUrl(url);
        },
      );
      messenger.setMockMethodCallHandler(
        const MethodChannel('com.predidit.kazumi/intent'),
        (call) async {
          expect(call.method, 'openTailscale');
          calls.add(call.method);
          return opensNativeApp;
        },
      );
      return calls;
    }

    Future<_FakeJellyfinService> pumpLibrary(
      WidgetTester tester, {
      List<String> serverUrls = const [],
    }) async {
      if (serverUrls.isNotEmpty) {
        await tester.runAsync(
          () => seedConfiguredJellyfin(serverUrls: serverUrls),
        );
      }
      final service = _FakeJellyfinService(
        fetchCompleterFactory: ({required probeServer}) async => const [],
      );
      final reporter = JellyfinPlaybackReporter(service);
      final history = LocalHistoryController(LocalHistoryRepository());
      final tabState = MediaLibraryTabState();
      addTearDown(() {
        reporter.dispose();
        service.dispose();
        history.dispose();
        tabState.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: MediaLibraryPage(
            jellyfinService: service,
            playbackReporter: reporter,
            localHistoryController: history,
            localPickerService: const LocalMediaPickerService(),
            tabState: tabState,
          ),
        ),
      );
      await tester.pumpAndSettle();
      return service;
    }

    testWidgets('只在 Jellyfin 分段显示，位于刷新和设置之间且仍可刷新', (tester) async {
      final service = await pumpLibrary(
        tester,
        serverUrls: const ['http://192.168.1.10:8096'],
      );
      final refresh = find.byTooltip('刷新媒体库');
      final tailscale = find.byTooltip(tooltip);
      final settings = find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == 'Jellyfin 设置',
      );
      expect(tailscale, findsOneWidget);
      expect(
        tester.getCenter(refresh).dx,
        lessThan(tester.getCenter(tailscale).dx),
      );
      expect(
        tester.getCenter(tailscale).dx,
        lessThan(tester.getCenter(settings).dx),
      );
      expect(tester.widget<IconButton>(settings).onPressed, isNotNull);
      expect(service.fetchCount, 1);
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      expect(service.probeServerCalls, [true, true]);

      for (final tab in ['本地文件', '本地漫画']) {
        await tester.tap(find.text(tab));
        await tester.pumpAndSettle();
        expect(tailscale, findsNothing);
        expect(settings, findsNothing);
        expect(refresh, findsNothing);
      }
      await _drainWidgetTreeAndHive(tester);
    });

    testWidgets('Android 先提交 intent URL，纯局域网仍可打开并提示', (tester) async {
      final calls = mockLaunchers(
        tester,
        platform: TargetPlatform.android,
        launchUrl: (_) => true,
      );
      final service = await pumpLibrary(
        tester,
        serverUrls: const ['http://192.168.1.10:8096', 'http://nas.local'],
      );
      await tester.tap(find.byTooltip(tooltip));
      await tester.pumpAndSettle();
      expect(calls, [intentUrl]);
      expect(find.text(lanMessage), findsOneWidget);
      expect(service.fetchCount, 1);
      await _drainWidgetTreeAndHive(tester);
    });

    testWidgets('Android 插件拒绝 intent 时，原生包启动成功即停止降级', (tester) async {
      final calls = mockLaunchers(
        tester,
        platform: TargetPlatform.android,
        launchUrl: (_) => throw PlatformException(code: 'ACTIVITY_NOT_FOUND'),
        opensNativeApp: true,
      );
      await pumpLibrary(tester, serverUrls: const ['http://100.64.1.2:8096']);
      await tester.tap(find.byTooltip(tailnetTooltip));
      await tester.pumpAndSettle();
      expect(calls, [intentUrl, 'openTailscale']);
      expect(find.byType(SnackBar), findsNothing);
      await _drainWidgetTreeAndHive(tester);
    });

    testWidgets('任一 Jellyfin 候选是 ts.net 时提示，App 无法启动则打开管理页', (tester) async {
      final calls = mockLaunchers(
        tester,
        platform: TargetPlatform.android,
        launchUrl: (url) => url == machinesUrl,
      );
      await pumpLibrary(
        tester,
        serverUrls: const [
          'http://192.168.1.10:8096',
          'https://nas.demo.ts.net',
        ],
      );
      await tester.tap(find.byTooltip(tailnetTooltip));
      await tester.pumpAndSettle();
      expect(calls, [intentUrl, 'openTailscale', machinesUrl]);
      expect(find.byType(SnackBar), findsNothing);
      await _drainWidgetTreeAndHive(tester);
    });

    testWidgets('Android App 和管理页都打不开时显示 SnackBar', (tester) async {
      final calls = mockLaunchers(
        tester,
        platform: TargetPlatform.android,
        launchUrl: (_) => throw PlatformException(code: 'ACTIVITY_NOT_FOUND'),
      );
      await pumpLibrary(tester);
      await tester.tap(find.byTooltip(tooltip));
      await tester.pumpAndSettle();
      expect(calls, [intentUrl, 'openTailscale', machinesUrl]);
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.text(failureMessage), findsOneWidget);
      expect(find.text(lanMessage), findsNothing);
      expect(tester.takeException(), isNull);
      await _drainWidgetTreeAndHive(tester);
    });

    for (final desktop in [
      TargetPlatform.windows,
      TargetPlatform.macOS,
      TargetPlatform.linux,
    ]) {
      testWidgets('$desktop 点击直接打开管理页', (tester) async {
        final calls = mockLaunchers(
          tester,
          platform: desktop,
          launchUrl: (_) => true,
        );
        await pumpLibrary(
          tester,
          serverUrls: const ['https://nas.ts.net.example.com'],
        );
        await tester.tap(find.byTooltip(tooltip));
        await tester.pumpAndSettle();
        expect(calls, [machinesUrl]);
        expect(find.byType(SnackBar), findsNothing);
        await _drainWidgetTreeAndHive(tester);
      });
    }
  });

  group('MediaLibraryPage 懒加载与冷启动首屏渲染', () {
    testWidgets('初始仅构建当前分段，切走再切回保持原 State 实例且不重复触发拉取', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(800, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.runAsync(
        () => seedConfiguredJellyfin(
          serverUrls: const <String>['http://192.168.1.10:8096'],
        ),
      );

      final fetchCompleter = Completer<List<JellyfinLibraryGroup>>();
      final service = _FakeJellyfinService(
        fetchCompleterFactory: ({required probeServer}) =>
            fetchCompleter.future,
      );
      final playbackReporter = JellyfinPlaybackReporter(service);
      final localHistoryController = LocalHistoryController(
        LocalHistoryRepository(),
      );
      final tabState = MediaLibraryTabState();
      addTearDown(() {
        service.dispose();
        playbackReporter.dispose();
        localHistoryController.dispose();
        tabState.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: MediaLibraryPage(
            jellyfinService: service,
            playbackReporter: playbackReporter,
            localHistoryController: localHistoryController,
            localPickerService: const LocalMediaPickerService(),
            tabState: tabState,
          ),
        ),
      );
      await tester.pump();

      // 首次打开：仅 Jellyfin 分段被构建，其余 4 个分段连 offstage 节点都不存在；且无缓存时首帧即出骨架屏
      expect(find.byType(LibraryJellyfinView, skipOffstage: false), findsOneWidget);
      expect(find.byType(LibraryLocalView, skipOffstage: false), findsNothing);
      expect(find.byType(LibraryMangaView, skipOffstage: false), findsNothing);
      expect(find.byType(LibraryMangaServerView, skipOffstage: false), findsNothing);
      expect(find.byType(LibraryNeoSekaiView, skipOffstage: false), findsNothing);
      expect(find.bySubtype<Bone>(), findsWidgets);
      expect(service.fetchCount, 1);

      final initialJellyfinState = tester.state<LibraryJellyfinViewState>(
        find.byType(LibraryJellyfinView),
      );

      // 完成首次拉取，骨架切换为海报墙
      fetchCompleter.complete(const <JellyfinLibraryGroup>[
        JellyfinLibraryGroup(
          view: JellyfinLibraryView(
            id: 'v1',
            name: '番剧',
            collectionType: 'tvshows',
          ),
          items: <JellyfinMediaItem>[
            JellyfinMediaItem(id: 's1', name: '钢之炼金术师', type: 'Series'),
          ],
        ),
      ]);
      await tester.pumpAndSettle();
      expect(find.text('钢之炼金术师'), findsAtLeastNWidgets(1));

      // 切换到「本地文件」：仅按需构建 Local，Jellyfin 保持 offstage 挂载，未访问的漫画分段仍未构建
      await tester.tap(find.text('本地文件'));
      await tester.pumpAndSettle();
      expect(find.byType(LibraryLocalView), findsOneWidget);
      expect(find.byType(LibraryJellyfinView, skipOffstage: false), findsOneWidget);
      expect(find.byType(LibraryMangaView, skipOffstage: false), findsNothing);

      // 切回「Jellyfin」：复用同一个 State 实例，不会重新 initState 或触发重复探测/拉取
      await tester.tap(find.text('Jellyfin'));
      await tester.pumpAndSettle();
      final returnedJellyfinState = tester.state<LibraryJellyfinViewState>(
        find.byType(LibraryJellyfinView),
      );
      expect(identical(initialJellyfinState, returnedJellyfinState), isTrue);
      expect(service.fetchCount, 1);

      // 程序化 selectSegment 同样会按需构建对应分段
      tabState.selectSegment(MediaLibrarySegment.mangaServer);
      await tester.pump();
      expect(find.byType(LibraryMangaServerView), findsOneWidget);

      await _drainWidgetTreeAndHive(tester);
    });

    testWidgets('冷启动命中磁盘缓存时首帧即出海报墙，后台静默刷新再无感更新真实数据', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(800, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.runAsync(() async {
        await seedConfiguredJellyfin(
          serverUrls: const <String>[
            'http://192.168.1.10:8096',
            'http://100.64.1.2:8096',
          ],
        );
        const config = JellyfinConfig(
          serverUrls: <String>[
            'http://192.168.1.10:8096',
            'http://100.64.1.2:8096',
          ],
          username: 'demo',
          userId: 'user-1',
        );
        final snapshot = JellyfinLibraryCacheSnapshot(
          scope: JellyfinLibraryCacheSnapshot.buildScope(config),
          savedAtMs: DateTime.now().millisecondsSinceEpoch,
          selectedViewId: null,
          groups: const <JellyfinLibraryGroup>[
            JellyfinLibraryGroup(
              view: JellyfinLibraryView(
                id: 'v1',
                name: '番剧',
                collectionType: 'tvshows',
              ),
              items: <JellyfinMediaItem>[
                JellyfinMediaItem(id: 's-old', name: '缓存旧番剧', type: 'Series'),
              ],
            ),
          ],
        );
        await GStorage.putSetting(
          SettingsKeys.jellyfinLibraryCache,
          snapshot.encode(),
        );
        await GStorage.flushSettings();
      });

      final refreshCompleter = Completer<List<JellyfinLibraryGroup>>();
      final service = _FakeJellyfinService(
        fetchCompleterFactory: ({required probeServer}) =>
            refreshCompleter.future,
      );
      final playbackReporter = JellyfinPlaybackReporter(service);
      final localHistoryController = LocalHistoryController(
        LocalHistoryRepository(),
      );
      // 全新 tabState，模拟冷启动内存缓存为空
      final tabState = MediaLibraryTabState();
      addTearDown(() {
        service.dispose();
        playbackReporter.dispose();
        localHistoryController.dispose();
        tabState.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: MediaLibraryPage(
            jellyfinService: service,
            playbackReporter: playbackReporter,
            localHistoryController: localHistoryController,
            localPickerService: const LocalMediaPickerService(),
            tabState: tabState,
          ),
        ),
      );
      await tester.pump();

      // 网络尚未返回，但首帧已经用磁盘缓存渲染出海报墙，且没有阻塞在骨架屏
      expect(find.text('缓存旧番剧'), findsAtLeastNWidgets(1));
      expect(find.bySubtype<Bone>(), findsNothing);
      expect(service.fetchCount, 1);
      expect(service.probeServerCalls, <bool>[true]);

      // 后台真实数据返回后无感替换
      refreshCompleter.complete(const <JellyfinLibraryGroup>[
        JellyfinLibraryGroup(
          view: JellyfinLibraryView(
            id: 'v1',
            name: '番剧',
            collectionType: 'tvshows',
          ),
          items: <JellyfinMediaItem>[
            JellyfinMediaItem(id: 's-new', name: '最新同步番剧', type: 'Series'),
          ],
        ),
      ]);
      await tester.pumpAndSettle();

      expect(find.text('最新同步番剧'), findsAtLeastNWidgets(1));
      expect(find.text('缓存旧番剧'), findsNothing);
      expect(tabState.isJellyfinCacheFromDisk, isFalse);

      await _drainWidgetTreeAndHive(tester);
    });
  });
}
