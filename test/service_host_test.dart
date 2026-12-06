import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/manga_server/manga_server_models.dart';
import 'package:kazumi/pages/settings/service_hosts_page.dart';
import 'package:kazumi/pages/settings/settings_search_index.dart';
import 'package:kazumi/request/apis/danmaku_api.dart';
import 'package:kazumi/request/clients/danmaku_client.dart';
import 'package:kazumi/services/jellyfin/jellyfin_probe.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/manga_server/manga_server_probe.dart';
import 'package:kazumi/services/manga_server/manga_server_service.dart';
import 'package:kazumi/services/network/network_connectivity_monitor.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/network/service_host_migration.dart';
import 'package:kazumi/services/network/service_host_prober.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/update/auto_updater.dart';
import 'package:kazumi/services/update/update_manifest.dart';
import 'package:kazumi/services/update/update_source_prober.dart';
import 'package:kazumi/utils/danmaku_server.dart';
import 'package:kazumi/utils/version.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _FakeDanmakuHttpAdapter implements HttpClientAdapter {
  _FakeDanmakuHttpAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      handler(options);

  @override
  void close({bool force = false}) {}
}

UpdateManifest _sampleManifest({
  String versionName = '2.9.9',
  int buildNumber = 20909,
}) {
  return UpdateManifest.fromJson(<String, dynamic>{
    'schemaVersion': 1,
    'versionName': versionName,
    'buildNumber': buildNumber,
    'minSupportedVersion': '2.4.0+20400',
    'apkUrl': 'Kazumi-$versionName+$buildNumber-arm64.apk',
    'sha256': 'a' * 64,
    'fileSize': 1024,
    'changelog': 'test update',
    'publishedAt': '2026-12-06',
    'downloadPageUrl': './',
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late PathProviderPlatform originalPaths;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('kazumi_hosts_test_');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPathProvider(tempDir.path);
    Hive.init(tempDir.path);
    await GStorage.init();
  });

  tearDownAll(() async {
    ServiceHostRegistry.instance.resetMemoryForTest();
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    await tempDir.delete(recursive: true);
  });

  group('1. ServiceHost 类型判定（LAN / Tailscale / 公网与边界 IP）', () {
    test('准确识别 LAN 私有网段、回环、链路本地、内网域名与 IPv6', () {
      const lanHosts = <String>[
        '192.168.0.0',
        '192.168.1.10',
        '192.168.255.255',
        '10.0.0.1',
        '10.255.255.255',
        '172.16.0.0',
        '172.20.5.8',
        '172.31.255.255',
        '127.0.0.1',
        '169.254.1.10',
        'localhost',
        'nas.local',
        'home.lan',
        'sub.localhost',
        '::1',
        '[::1]',
        'fc00::1',
        'fd12:3456:789a::1',
        'fe80::1',
        'fe80::1%eth0',
        '::ffff:192.168.1.10',
        'http://192.168.1.10:8096/',
      ];
      for (final host in lanHosts) {
        expect(
          classifyServiceHost(host),
          ServiceHostType.lan,
          reason: '$host 应被判定为局域网',
        );
      }
    });

    test('准确识别 Tailscale CGNAT (100.64.0.0/10)、*.ts.net 与 Tailscale IPv6', () {
      const tailscaleHosts = <String>[
        '100.64.0.0',
        '100.64.1.2',
        '100.100.100.100',
        '100.127.255.255',
        'my-pc.tail12345.ts.net',
        'NAS.TAIL-ABCD.TS.NET',
        'fd7a:115c:a1e0::1',
        'fd7a:115c:a1e0:ab12::42',
        '::ffff:100.64.1.2',
        'http://100.64.1.2:8096/jellyfin',
      ];
      for (final host in tailscaleHosts) {
        expect(
          classifyServiceHost(host),
          ServiceHostType.tailscale,
          reason: '$host 应被判定为 Tailscale',
        );
      }
    });

    test('准确识别公网地址与严格 IP 边界值（含越界段）', () {
      const publicHosts = <String>[
        '100.63.255.255',
        '100.128.0.0',
        '172.15.255.255',
        '172.32.0.0',
        '192.167.1.1',
        '192.169.1.1',
        '11.0.0.1',
        '8.8.8.8',
        'example.com',
        'jellyfin.example.org',
        'ts.net',
        '192.168.1.256',
        '100.64.0.300',
        '2001:db8::1',
      ];
      for (final host in publicHosts) {
        expect(
          classifyServiceHost(host),
          ServiceHostType.public,
          reason: '$host 应被判定为公网',
        );
      }
    });

    test('支持手动类型覆盖与规范化剥离协议/端口/尾部斜杠', () {
      expect(normalizeServiceHost('  http://192.168.1.10:8096/path/  '),
          '192.168.1.10');
      expect(normalizeServiceHost('https://NAS.Tail123.ts.net/'),
          'nas.tail123.ts.net');
      expect(normalizeServiceHost('[fd7a:115c:a1e0::1]:8096'),
          'fd7a:115c:a1e0::1');

      const overridden = ServiceHost(
        id: 'h1',
        label: '内网域名',
        host: 'home.example.com',
        type: ServiceHostType.lan,
        typeOverridden: true,
      );
      expect(classifyServiceHost(overridden.host), ServiceHostType.public);
      expect(overridden.effectiveType, ServiceHostType.lan);
    });

    test('SettingsKeys.serviceHosts 注册到跨设备备份，迁移标记不进入备份', () {
      expect(SettingsKeys.all.contains(SettingsKeys.serviceHosts), isTrue);
      expect(
        SettingsKeys.all.contains(SettingsKeys.serviceHostsMigrated),
        isFalse,
      );
    });
  });

  group('2. 派生候选地址正确性（主机 × 端口 × 路径）', () {
    test('处理纯主机、尾部斜杠、已带协议、默认端口省略与 IPv6', () {
      expect(
        deriveServiceUrl(host: '192.168.1.10', port: 8096),
        'http://192.168.1.10:8096',
      );
      expect(
        deriveServiceUrl(host: '192.168.1.10/', port: 8096, path: '/'),
        'http://192.168.1.10:8096',
      );
      expect(
        deriveServiceUrl(
          host: 'https://nas.example.com/',
          port: 8096,
          path: '/jellyfin/',
        ),
        'https://nas.example.com:8096/jellyfin',
      );
      expect(
        deriveServiceUrl(
          host: 'http://100.64.1.2/',
          port: 8899,
          path: 'update.json',
        ),
        'http://100.64.1.2:8899/update.json',
      );
      expect(
        deriveServiceUrl(
          host: 'https://nas.example.com',
          port: 443,
          path: '/komga/',
        ),
        'https://nas.example.com/komga',
      );
      expect(
        deriveServiceUrl(
          host: '192.168.1.10',
          port: 80,
          path: '/api/v2/',
          defaultScheme: 'http',
        ),
        'http://192.168.1.10/api/v2',
      );
      expect(
        deriveServiceUrl(
          host: 'fd7a:115c:a1e0::1',
          port: 8096,
        ),
        'http://[fd7a:115c:a1e0::1]:8096',
      );
      expect(deriveServiceUrl(host: '   ', port: 8096), isNull);
    });

    test('ServiceEndpointSpec.extractFromUrls 优先选取内网模板并支持排除项', () {
      final spec = ServiceEndpointSpec.extractFromUrls(const [
        'https://github.com/owner/repo',
        'https://public.example.com/apk',
        'http://192.168.1.10:8899/update.json',
      ], exclude: isGitHubUpdateSourceUrl);

      expect(spec, isNotNull);
      expect(spec!.scheme, 'http');
      expect(spec.port, 8899);
      expect(spec.path, '/update.json');
    });
  });

  group('3 & 4. Registry 为空兼容 & 混排顺序 & 四个服务真实接入与网络切换重探', () {
    setUp(() async {
      await GStorage.putSetting(SettingsKeys.serviceHosts, '[]');
      await GStorage.putSetting(SettingsKeys.serviceHostsMigrated, false);
      await GStorage.putSetting(SettingsKeys.jellyfinServerUrl, '');
      await GStorage.putSetting(SettingsKeys.jellyfinServerUrls, '');
      await GStorage.putSetting(SettingsKeys.jellyfinActiveServerUrl, '');
      await GStorage.putSetting(SettingsKeys.jellyfinUsername, '');
      await GStorage.putSetting(SettingsKeys.jellyfinPassword, '');
      await GStorage.putSetting(SettingsKeys.mangaServers, '[]');
      await GStorage.putSetting(SettingsKeys.mangaServerCredentials, '{}');
      await GStorage.putSetting(SettingsKeys.updateManifestUrls, '');
      await GStorage.putSetting(SettingsKeys.updateActiveSourceUrl, '');
      await GStorage.putSetting(SettingsKeys.danmakuApiServer, '');
      await GStorage.putSetting(SettingsKeys.danmakuApiToken, '');
      await GStorage.flushSettings();
      ServiceHostRegistry.instance.resetMemoryForTest();
      DanmakuApi.invalidateProbeCache();
    });

    test('mergeServiceCandidateUrls：registry 为空时完全保留原顺序，非空时按 LAN→Tailscale→公网 混排',
        () {
      const custom = <String>[
        'https://public.example.com:8096',
        'http://100.64.9.9:8096',
        'http://192.168.1.10:8096',
      ];
      final spec = ServiceEndpointSpec.extractFromUrls(custom);

      // Registry 为空：原顺序不变
      final unchanged = mergeServiceCandidateUrls(
        customUrls: custom,
        hosts: const [],
        spec: spec,
      );
      expect(unchanged, custom);

      // Registry 非空：按 LAN(派生→自有) → Tailscale(派生→自有) → 公网(派生→自有)
      final merged = mergeServiceCandidateUrls(
        customUrls: custom,
        hosts: const [
          ServiceHost(
            id: 'ts',
            label: 'Tailscale',
            host: '100.64.1.2',
            type: ServiceHostType.tailscale,
          ),
          ServiceHost(
            id: 'lan',
            label: '新局域网',
            host: '192.168.2.20',
            type: ServiceHostType.lan,
          ),
          ServiceHost(
            id: 'disabled',
            label: '已禁用',
            host: '192.168.9.9',
            type: ServiceHostType.lan,
            enabled: false,
          ),
        ],
        spec: spec,
      );

      expect(merged, const [
        'http://192.168.2.20:8096',
        'http://192.168.1.10:8096',
        'http://100.64.1.2:8096',
        'http://100.64.9.9:8096',
        'https://public.example.com:8096',
      ]);
    });

    test('更新源：registry 为空行为不变；非空时自动派生并保留 GitHub 源在末尾兜底', () async {
      final emptyRegistry = ServiceHostRegistry.forTest();
      final custom = const [
        'https://github.com/owner/repo',
        'http://192.168.1.10:8899',
      ];
      expect(
        resolveUpdateSourceCandidatesWithHosts(custom, registry: emptyRegistry),
        custom,
      );

      final hostsRegistry = ServiceHostRegistry.forTest(
        initialHosts: const [
          ServiceHost(
            id: 'ts',
            label: 'TS',
            host: '100.64.1.2',
            type: ServiceHostType.tailscale,
          ),
          ServiceHost(
            id: 'lan',
            label: 'LAN',
            host: '192.168.2.20',
            type: ServiceHostType.lan,
          ),
        ],
      );

      final probedOrder = <String>[];
      final prober = UpdateSourceProber(
        probeOverride: (url, {required timeout, cancelToken}) async {
          probedOrder.add(url);
          if (url == 'http://100.64.1.2:8899') {
            return UpdateSourceProbeResult(
              sourceUrl: url,
              manifestUrl: '$url/update.json',
              status: UpdateSourceProbeStatus.reachable,
              reason: '可连接',
              statusCode: 200,
              latency: const Duration(milliseconds: 42),
              manifest: _sampleManifest(),
            );
          }
          return UpdateSourceProbeResult(
            sourceUrl: url,
            manifestUrl: '$url/update.json',
            status: UpdateSourceProbeStatus.timeout,
            reason: '超时',
          );
        },
      );

      final updater = AutoUpdater.forTest(
        prober: prober,
        hostRegistry: hostsRegistry,
        currentVersionProvider: () => AppVersion.parse('2.9.6+20906'),
        sourceUrlsLoader: () => custom,
        sourceUrlsSaver: (_) async {},
      );

      final effective = updater.getEffectiveSourceUrls();
      expect(effective, const [
        'http://192.168.2.20:8899',
        'http://192.168.1.10:8899',
        'http://100.64.1.2:8899',
        'https://github.com/owner/repo',
      ]);

      final outcome = await updater.checkForUpdatesDetailed(recordResult: false);
      expect(outcome.hasUpdate, isTrue);
      expect(outcome.updateInfo!.sourceUrl, 'http://100.64.1.2:8899');
      expect(probedOrder, const [
        'http://192.168.2.20:8899',
        'http://192.168.1.10:8899',
        'http://100.64.1.2:8899',
      ]);
    });

    test('Jellyfin：registry 为空不变；非空时命中派生 Tailscale 地址且网络切换后自动重探 LAN',
        () async {
      // 1. Registry 为空时行为不变
      await GStorage.putSetting(
        SettingsKeys.jellyfinServerUrls,
        jsonEncode(['http://192.168.1.10:8096']),
      );
      await GStorage.putSetting(SettingsKeys.jellyfinUsername, 'tester');

      final emptyReg = ServiceHostRegistry.forTest();
      final svcEmpty = JellyfinService(hostRegistry: emptyReg);
      expect(
        svcEmpty.loadConfig().allCandidateServerUrls,
        const ['http://192.168.1.10:8096'],
      );
      svcEmpty.dispose();

      // 2. Registry 非空 + 网络切换监听
      final reg = ServiceHostRegistry.forTest(
        initialHosts: const [
          ServiceHost(
            id: 'lan',
            label: '家里',
            host: '192.168.1.10',
            type: ServiceHostType.lan,
          ),
          ServiceHost(
            id: 'ts',
            label: 'Tailscale',
            host: '100.64.1.2',
            type: ServiceHostType.tailscale,
          ),
        ],
      );
      final netController = StreamController<List<ConnectivityResult>>.broadcast();
      final monitor = NetworkConnectivityMonitor.forTest(
        connectivityStream: netController.stream,
      )..start();
      // 发送初始基线事件（外出蜂窝 + VPN）
      netController.add(const [ConnectivityResult.mobile, ConnectivityResult.vpn]);
      await Future<void>.delayed(Duration.zero);

      var lanReachable = false;
      final probedUrls = <String>[];
      final prober = JellyfinEndpointProber(
        probeOverride: (url, {required timeout, cancelToken}) async {
          probedUrls.add(url);
          if (url == 'http://192.168.1.10:8096' && lanReachable) {
            return JellyfinEndpointProbeResult(
              url: url,
              status: JellyfinEndpointStatus.reachable,
              reason: '可连接',
              statusCode: 200,
              latency: const Duration(milliseconds: 8),
            );
          }
          if (url == 'http://100.64.1.2:8096') {
            return JellyfinEndpointProbeResult(
              url: url,
              status: JellyfinEndpointStatus.reachable,
              reason: '可连接',
              statusCode: 200,
              latency: const Duration(milliseconds: 65),
            );
          }
          return JellyfinEndpointProbeResult(
            url: url,
            status: JellyfinEndpointStatus.connectionRefused,
            reason: '拒绝连接',
          );
        },
      );

      final service = JellyfinService(
        prober: prober,
        hostRegistry: reg,
        connectivityMonitor: monitor,
      );

      // 第一次探测（外出）：LAN 不可达，命中派生的 Tailscale 地址
      final firstReport = await service.probeAndSelectServer();
      expect(firstReport.selectedUrl, 'http://100.64.1.2:8096');
      // 关键：loadConfig().effectiveServerUrl 必须返回派生的 Tailscale 地址而非回退到主地址
      expect(service.loadConfig().effectiveServerUrl, 'http://100.64.1.2:8096');

      // 60s TTL 内无网络切换时直接复用缓存，不发新探测
      probedUrls.clear();
      final cachedReport = await service.probeAndSelectServer();
      expect(cachedReport.selectedUrl, 'http://100.64.1.2:8096');
      expect(probedUrls, isEmpty);

      // 回到家连上 Wi-Fi → NetworkConnectivityMonitor 清除 60s 缓存，下一次重探命中 LAN
      lanReachable = true;
      netController.add(const [ConnectivityResult.wifi]);
      await Future<void>.delayed(Duration.zero);

      final homeReport = await service.probeAndSelectServer();
      expect(homeReport.selectedUrl, 'http://192.168.1.10:8096');
      expect(service.loadConfig().effectiveServerUrl, 'http://192.168.1.10:8096');
      expect(probedUrls, contains('http://192.168.1.10:8096'));

      service.dispose();
      await monitor.stop();
      monitor.dispose();
      await netController.close();
      reg.dispose();
    });

    test('漫画服务器：单地址配置结合共享主机自动派生 Tailscale 并在网络切换后重探 LAN', () async {
      final reg = ServiceHostRegistry.forTest(
        initialHosts: const [
          ServiceHost(
            id: 'lan',
            label: '家里',
            host: '192.168.1.10',
            type: ServiceHostType.lan,
          ),
          ServiceHost(
            id: 'ts',
            label: 'TS',
            host: '100.64.1.2',
            type: ServiceHostType.tailscale,
          ),
        ],
      );
      final netController = StreamController<List<ConnectivityResult>>.broadcast();
      final monitor = NetworkConnectivityMonitor.forTest(
        connectivityStream: netController.stream,
      )..start();
      netController.add(const [ConnectivityResult.mobile]);
      await Future<void>.delayed(Duration.zero);

      var lanReachable = false;
      final prober = MangaServerEndpointProber(
        probeOverride: (
          url, {
          required serverType,
          required allowInsecureTls,
          required timeout,
          cancelToken,
        }) async {
          if (url == 'http://192.168.1.10:25600' && lanReachable) {
            return MangaServerEndpointProbeResult(
              url: url,
              status: MangaServerEndpointStatus.reachable,
              reason: '可连接',
              statusCode: 200,
              latency: const Duration(milliseconds: 5),
            );
          }
          if (url == 'http://100.64.1.2:25600') {
            return MangaServerEndpointProbeResult(
              url: url,
              status: MangaServerEndpointStatus.reachable,
              reason: '可连接',
              statusCode: 200,
              latency: const Duration(milliseconds: 50),
            );
          }
          return MangaServerEndpointProbeResult(
            url: url,
            status: MangaServerEndpointStatus.connectionRefused,
            reason: '拒绝连接',
          );
        },
      );

      final service = MangaServerService(
        prober: prober,
        hostRegistry: reg,
        connectivityMonitor: monitor,
      );

      final saved = await service.saveServer(
        type: MangaServerType.komga,
        name: 'Home Komga',
        serverUrls: const ['http://192.168.1.10:25600'],
        authMode: MangaServerAuthMode.apiKey,
        credentials: const MangaServerCredentials(apiKey: 'demo-key'),
        allowInsecureTls: false,
      );

      // 外出：命中派生 Tailscale 地址
      final report1 = await service.probeAndSelectServer(saved.id);
      expect(report1.selectedUrl, 'http://100.64.1.2:25600');
      expect(
        service.getConfig(saved.id)!.effectiveServerUrl,
        'http://100.64.1.2:25600',
      );
      // 持久化列表仍然只保存用户手填的自有地址，未被派生污染
      expect(
        service.getProfileById(saved.id)!.candidateServerUrls,
        const ['http://192.168.1.10:25600'],
      );

      // 切换回 Wi-Fi 后重新按 LAN 优先探测
      lanReachable = true;
      netController.add(const [ConnectivityResult.wifi]);
      await Future<void>.delayed(Duration.zero);

      final report2 = await service.probeAndSelectServer(saved.id);
      expect(report2.selectedUrl, 'http://192.168.1.10:25600');
      expect(
        service.getConfig(saved.id)!.effectiveServerUrl,
        'http://192.168.1.10:25600',
      );

      service.dispose();
      await monitor.stop();
      monitor.dispose();
      await netController.close();
      reg.dispose();
    });

    test('自审回归：派生预览去重、手动类型覆盖保序及多漫画服务器独立重探', () async {
      final reg = ServiceHostRegistry.forTest(
        initialHosts: const [
          ServiceHost(
            id: 'override_lan',
            label: '内网域名',
            host: 'home.example.com',
            type: ServiceHostType.lan,
            typeOverridden: true,
          ),
          ServiceHost(
            id: 'same_lan',
            label: '原局域网',
            host: '192.168.1.10',
            type: ServiceHostType.lan,
          ),
          ServiceHost(
            id: 'ts',
            label: 'TS',
            host: '100.64.1.2',
            type: ServiceHostType.tailscale,
          ),
        ],
      );

      // 更新源与弹幕预览应剔除已在自定义列表中的重复 URL
      expect(
        deriveUpdateSourceUrlsFromHosts(
          const ['http://192.168.1.10:8899'],
          registry: reg,
        ),
        const ['http://home.example.com:8899', 'http://100.64.1.2:8899'],
      );
      expect(
        deriveDanmakuServerUrlsFromHosts(
          const ['http://192.168.1.10:9321'],
          registry: reg,
        ),
        const ['http://home.example.com:9321', 'http://100.64.1.2:9321'],
      );

      // Jellyfin 保留手动覆盖为 LAN 的域名优先顺序
      await GStorage.putSetting(
        SettingsKeys.jellyfinServerUrls,
        jsonEncode(['http://192.168.1.10:8096']),
      );
      await GStorage.putSetting(SettingsKeys.jellyfinUsername, 'tester');
      final jfProber = JellyfinEndpointProber(
        probeOverride: (url, {required timeout, cancelToken}) async {
          return JellyfinEndpointProbeResult(
            url: url,
            status: JellyfinEndpointStatus.reachable,
            reason: '可连接',
            statusCode: 200,
            latency: const Duration(milliseconds: 10),
          );
        },
      );
      final jfService = JellyfinService(prober: jfProber, hostRegistry: reg);
      final jfReport = await jfService.probeAndSelectServer();
      expect(jfReport.selectedUrl, 'http://home.example.com:8096');
      expect(
        jfService.loadConfig().effectiveServerUrl,
        'http://home.example.com:8096',
      );
      jfService.dispose();

      // 漫画服务器多实例：网络切换后探测 A 不应清除 B 的强刷标记
      var lanOk = false;
      final msProber = MangaServerEndpointProber(
        probeOverride: (
          url, {
          required serverType,
          required allowInsecureTls,
          required timeout,
          cancelToken,
        }) async {
          if (url.contains('192.168.1.10') && lanOk) {
            return MangaServerEndpointProbeResult(
              url: url,
              status: MangaServerEndpointStatus.reachable,
              reason: '可连接',
              statusCode: 200,
              latency: const Duration(milliseconds: 5),
            );
          }
          if (url.contains('100.64.1.2')) {
            return MangaServerEndpointProbeResult(
              url: url,
              status: MangaServerEndpointStatus.reachable,
              reason: '可连接',
              statusCode: 200,
              latency: const Duration(milliseconds: 40),
            );
          }
          return MangaServerEndpointProbeResult(
            url: url,
            status: MangaServerEndpointStatus.connectionRefused,
            reason: '拒绝连接',
          );
        },
      );
      final msService = MangaServerService(prober: msProber, hostRegistry: reg);
      final sA = await msService.saveServer(
        type: MangaServerType.komga,
        name: 'Komga A',
        serverUrls: const ['http://192.168.1.10:25600'],
        authMode: MangaServerAuthMode.apiKey,
        credentials: const MangaServerCredentials(apiKey: 'k1'),
        allowInsecureTls: false,
      );
      final sB = await msService.saveServer(
        type: MangaServerType.kavita,
        name: 'Kavita B',
        serverUrls: const ['http://192.168.1.10:5000'],
        authMode: MangaServerAuthMode.apiKey,
        credentials: const MangaServerCredentials(apiKey: 'k2'),
        allowInsecureTls: false,
      );
      await msService.probeAndSelectServer(sA.id);
      await msService.probeAndSelectServer(sB.id);
      expect(msService.getConfig(sB.id)!.effectiveServerUrl, 'http://100.64.1.2:5000');

      lanOk = true;
      msService.invalidateProbeCache();
      await msService.probeAndSelectServer(sA.id);
      // 此时探测 B 仍应忽略旧的 Tailscale 缓存并命中 LAN
      final repB = await msService.probeAndSelectServer(sB.id);
      expect(repB.selectedUrl, 'http://192.168.1.10:5000');

      msService.dispose();
      reg.dispose();
    });

    test('弹幕服务：派生共享主机候选、自动故障切换、缓存失效及官方兜底签名隔离', () async {
      // 未配置自建时保持仅官方
      expect(
        resolveDanmakuApiCandidates(registry: ServiceHostRegistry.forTest()),
        const [officialDanmakuApiServer],
      );

      await GStorage.putSetting(
        SettingsKeys.danmakuApiServer,
        'http://192.168.1.10:9321',
      );
      await GStorage.putSetting(SettingsKeys.danmakuApiToken, 'tok123');
      await GStorage.flushSettings();

      final reg = ServiceHostRegistry.forTest(
        initialHosts: const [
          ServiceHost(
            id: 'ts',
            label: 'Tailscale',
            host: '100.64.1.2',
            type: ServiceHostType.tailscale,
          ),
          ServiceHost(
            id: 'lan',
            label: '新局域网',
            host: '192.168.2.20',
            type: ServiceHostType.lan,
          ),
        ],
      );

      final candidates = resolveDanmakuApiCandidates(registry: reg);
      expect(candidates, const [
        'http://192.168.2.20:9321',
        'http://192.168.1.10:9321',
        'http://100.64.1.2:9321',
        officialDanmakuApiServer,
      ]);

      final requestedUrls = <String>[];
      final dio = Dio();
      dio.httpClientAdapter = _FakeDanmakuHttpAdapter((options) async {
        requestedUrls.add(options.uri.toString());
        if (options.uri.host == '100.64.1.2') {
          expect(options.queryParameters['token'], 'tok123');
          expect(options.headers.containsKey('X-Signature'), isFalse);
          return ResponseBody.fromString(
            '{"animes":[]}',
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        }
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
          message: 'unreachable',
        );
      });
      final client = DanmakuClient.forTesting(dio: dio);

      final data = await DanmakuApi.getPathForTest(
        '/api/v2/search/episodes',
        queryParameters: const {'anime': 'test'},
        client: client,
        registry: reg,
      );
      expect(data, isA<Map>());
      expect(DanmakuApi.debugActiveBaseUrl, 'http://100.64.1.2:9321');
      expect(
        requestedUrls.any((u) => u.startsWith('http://100.64.1.2:9321')),
        isTrue,
      );

      // 清理探测缓存后 activeBase 归零
      DanmakuApi.invalidateProbeCache();
      expect(DanmakuApi.debugActiveBaseUrl, isNull);
      reg.dispose();
    });
  });

  group('5. 设置页组件测试（添加 / 删除 / 一键探测 / 导入现有配置 / 搜索）', () {
    testWidgets('支持添加、删除主机，执行一键探测展示三态格子，以及从现有配置导入', (tester) async {
      tester.view.physicalSize = const Size(540, 1100);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final registry = ServiceHostRegistry.forTest();
      final targets = const <ServiceProbeTarget>[
        ServiceProbeTarget(
          kind: ManagedServiceKind.jellyfin,
          configured: true,
          spec: ServiceEndpointSpec(scheme: 'http', port: 8096),
          probePath: '/System/Info/Public',
        ),
        ServiceProbeTarget(
          kind: ManagedServiceKind.mangaServer,
          configured: false,
        ),
        ServiceProbeTarget(
          kind: ManagedServiceKind.updateSource,
          configured: true,
          spec: ServiceEndpointSpec(
            scheme: 'http',
            port: 8899,
            path: '/update.json',
          ),
        ),
        ServiceProbeTarget(
          kind: ManagedServiceKind.danmaku,
          configured: false,
        ),
      ];

      final prober = ServiceHostProber(
        probeOverride: (host, target, timeout) async {
          if (target.kind == ManagedServiceKind.jellyfin) {
            return const ServiceCellProbeResult(
              kind: ManagedServiceKind.jellyfin,
              status: ServiceCellProbeStatus.reachable,
              statusCode: 200,
              latency: Duration(milliseconds: 15),
            );
          }
          return ServiceCellProbeResult(
            kind: target.kind,
            status: ServiceCellProbeStatus.timeout,
          );
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ServiceHostsPage(
            registry: registry,
            prober: prober,
            targetsResolver: () => targets,
            onImportFromSettings: () async {
              return registry.importHosts(const [
                ServiceHost(
                  id: 'imp_ts',
                  label: 'Tailscale 主机',
                  host: '100.64.1.2',
                  type: ServiceHostType.tailscale,
                ),
              ]);
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 空态引导文案存在
      expect(find.textContaining('端口与路径仍由各服务自己的设置决定'), findsOneWidget);

      // 1. 添加主机（192.168.1.10，自动识别为局域网）
      await tester.tap(find.byKey(const ValueKey<String>('service_hosts_add_button')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey<String>('service_host_input')),
        '192.168.1.10',
      );
      await tester.enterText(
        find.byKey(const ValueKey<String>('service_host_label_input')),
        '家里电脑',
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('自动识别类型：局域网'), findsOneWidget);

      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      expect(find.text('家里电脑'), findsOneWidget);
      expect(find.text('192.168.1.10'), findsOneWidget);

      // 2. 从现有配置导入（导入 100.64.1.2）
      await tester.tap(
        find.byKey(const ValueKey<String>('service_hosts_import_button')),
      );
      await tester.pumpAndSettle();

      expect(find.text('100.64.1.2'), findsOneWidget);
      expect(find.textContaining('已从现有服务配置导入 1 台主机'), findsAtLeastNWidgets(1));
      expect(registry.hosts.map((h) => h.host).toList(), [
        '192.168.1.10',
        '100.64.1.2',
      ]);

      // 3. 一键探测：验证 ✅ 200 / ❌ 超时 / — 未配置该服务 均正确显示
      await tester.tap(
        find.byKey(const ValueKey<String>('service_hosts_probe_button')),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('✅ 200'), findsAtLeastNWidgets(2));
      expect(find.textContaining('❌ 超时'), findsAtLeastNWidgets(2));
      expect(find.textContaining('— 未配置该服务'), findsAtLeastNWidgets(4));

      // 4. 删除第一台主机
      final deleteButtons = find.byTooltip('删除主机');
      expect(deleteButtons, findsNWidgets(2));
      await tester.tap(deleteButtons.first);
      await tester.pumpAndSettle();

      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();

      expect(find.text('192.168.1.10'), findsNothing);
      expect(find.text('100.64.1.2'), findsOneWidget);
      registry.dispose();
    });

    test('设置全局搜索可命中「我的服务主机」与 Tailscale 关键词', () {
      for (final query in ['我的服务主机', 'tailscale', 'fwzj', '局域网']) {
        final hits = searchSettings(query);
        expect(
          hits.any((r) => r.entry.id == 'page.service_hosts'),
          isTrue,
          reason: '关键词 "$query" 应命中 page.service_hosts',
        );
      }
    });
  });

  group('6. 迁移逻辑（提取去重、不改写原配置、幂等）', () {
    test('从 Jellyfin + 漫画 + 更新源 + 弹幕提取去重主机并排除 GitHub 与官方弹弹play', () async {
      final jellyfinRaw = jsonEncode([
        'http://192.168.1.10:8096',
        'http://100.64.1.2:8096',
      ]);
      final mangaRaw = jsonEncode([
        {
          'id': 'm1',
          'type': 'komga',
          'name': 'Komga',
          'serverUrls': [
            'http://192.168.1.10:25600',
            'https://nas.tail123.ts.net:25600/komga',
          ],
          'authMode': 'apiKey',
          'allowInsecureTls': false,
        },
      ]);
      final updateRaw = jsonEncode([
        'http://192.168.1.10:8899/update.json',
        'http://100.64.1.2:8899/update.json',
        'https://github.com/owner/repo',
      ]);
      const danmakuRaw =
          'http://192.168.1.10:9321\nhttps://api.dandanplay.net\nhttps://danmu.example.com:9321';

      await GStorage.putSetting(SettingsKeys.jellyfinServerUrls, jellyfinRaw);
      await GStorage.putSetting(SettingsKeys.mangaServers, mangaRaw);
      await GStorage.putSetting(SettingsKeys.updateManifestUrls, updateRaw);
      await GStorage.putSetting(SettingsKeys.danmakuApiServer, danmakuRaw);
      await GStorage.putSetting(SettingsKeys.serviceHosts, '[]');
      await GStorage.putSetting(SettingsKeys.serviceHostsMigrated, false);
      await GStorage.flushSettings();

      final reg = ServiceHostRegistry.forTest(useStorage: true);
      final added = await migrateServiceHostsIfNeeded(registry: reg);

      expect(added, 4);
      expect(reg.hosts.map((h) => h.host).toList(), const [
        '192.168.1.10',
        '100.64.1.2',
        'nas.tail123.ts.net',
        'danmu.example.com',
      ]);
      expect(reg.hosts.map((h) => h.effectiveType).toList(), const [
        ServiceHostType.lan,
        ServiceHostType.tailscale,
        ServiceHostType.tailscale,
        ServiceHostType.public,
      ]);

      // 原有配置必须完全未被改写
      expect(GStorage.getSetting(SettingsKeys.jellyfinServerUrls), jellyfinRaw);
      expect(GStorage.getSetting(SettingsKeys.mangaServers), mangaRaw);
      expect(GStorage.getSetting(SettingsKeys.updateManifestUrls), updateRaw);
      expect(GStorage.getSetting(SettingsKeys.danmakuApiServer), danmakuRaw);

      // 再次调用迁移应幂等（即使之后用户删光主机，也不会强行重导）
      await reg.clear();
      final secondAdded = await migrateServiceHostsIfNeeded(registry: reg);
      expect(secondAdded, 0);
      expect(reg.hosts, isEmpty);

      // 但用户手动点「从现有配置导入」可以再次导入回来
      final manualImported =
          await importServiceHostsFromExistingSettings(registry: reg);
      expect(manualImported, 4);
      reg.dispose();
    });
  });
}
