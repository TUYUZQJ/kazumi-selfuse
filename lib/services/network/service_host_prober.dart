import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:kazumi/modules/manga_server/manga_server_models.dart';
import 'package:kazumi/request/core/network_config.dart';
import 'package:kazumi/services/jellyfin/jellyfin_network_utils.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/update/update_source_prober.dart';
import 'package:kazumi/utils/danmaku_server.dart';

/// 纳入统一服务主机管理的四个自建服务类型。
enum ManagedServiceKind {
  jellyfin('Jellyfin'),
  mangaServer('漫画'),
  updateSource('更新源'),
  danmaku('弹幕');

  const ManagedServiceKind(this.displayName);

  final String displayName;
}

/// 单个「主机 × 服务」格子的探测状态。
enum ServiceCellProbeStatus {
  notConfigured,
  reachable,
  timeout,
  connectionRefused,
  certificateError,
  dnsError,
  httpError,
  networkError,
  unknownError,
}

/// 某项服务当前的端口/路径探测目标描述。
class ServiceProbeTarget {
  const ServiceProbeTarget({
    required this.kind,
    required this.configured,
    this.spec,
    this.probePath = '',
    this.queryParameters = const {},
    this.acceptAuthStatuses = false,
    this.allowInsecureTls = false,
  });

  final ManagedServiceKind kind;
  final bool configured;
  final ServiceEndpointSpec? spec;
  final String probePath;
  final Map<String, String> queryParameters;

  /// Komga/Kavita 探测接口返回 401/403 也表示服务可达。
  final bool acceptAuthStatuses;
  final bool allowInsecureTls;

  /// 生成某台主机对应的完整探测 URL。
  Uri? buildProbeUri(ServiceHost host) {
    if (!configured || spec == null) {
      return null;
    }
    final baseUrl = deriveServiceUrl(
      host: host.host,
      port: spec!.port,
      path: spec!.path,
      defaultScheme: spec!.scheme,
    );
    if (baseUrl == null) {
      return null;
    }

    Uri baseUri;
    if (kind == ManagedServiceKind.updateSource) {
      baseUri = resolveManifestUri(baseUrl);
    } else {
      final normalizedBase = baseUrl.endsWith('/')
          ? baseUrl.substring(0, baseUrl.length - 1)
          : baseUrl;
      final normalizedSuffix = probePath.isEmpty
          ? ''
          : (probePath.startsWith('/') ? probePath : '/$probePath');
      baseUri = Uri.parse('$normalizedBase$normalizedSuffix');
    }

    if (queryParameters.isEmpty) {
      return baseUri;
    }
    return baseUri.replace(
      queryParameters: {
        ...baseUri.queryParameters,
        ...queryParameters,
      },
    );
  }
}

/// 单个「主机 × 服务」格子的探测结果。
class ServiceCellProbeResult {
  const ServiceCellProbeResult({
    required this.kind,
    required this.status,
    this.statusCode,
    this.latency,
    this.targetUrl,
  });

  final ManagedServiceKind kind;
  final ServiceCellProbeStatus status;
  final int? statusCode;
  final Duration? latency;
  final String? targetUrl;

  bool get isReachable => status == ServiceCellProbeStatus.reachable;
  bool get isConfigured => status != ServiceCellProbeStatus.notConfigured;

  /// 简短状态标签（用于设置页探测矩阵单元格展示）。
  String get statusLabel {
    switch (status) {
      case ServiceCellProbeStatus.notConfigured:
        return '— 未配置该服务';
      case ServiceCellProbeStatus.reachable:
        final code = statusCode ?? 200;
        final ms = latency != null ? ' · ${latency!.inMilliseconds}ms' : '';
        return '✅ $code$ms';
      case ServiceCellProbeStatus.timeout:
        return '❌ 超时';
      case ServiceCellProbeStatus.connectionRefused:
        return '❌ 拒绝连接';
      case ServiceCellProbeStatus.certificateError:
        return '❌ 证书错误';
      case ServiceCellProbeStatus.dnsError:
        return '❌ DNS 失败';
      case ServiceCellProbeStatus.httpError:
        return '❌ HTTP ${statusCode ?? 0}';
      case ServiceCellProbeStatus.networkError:
        return '❌ 网络不可达';
      case ServiceCellProbeStatus.unknownError:
        return '❌ 失败';
    }
  }
}

/// 一台主机在全部四个服务上的探测结果集合。
class ServiceHostProbeSummary {
  const ServiceHostProbeSummary({
    required this.host,
    required this.cells,
  });

  final ServiceHost host;
  final Map<ManagedServiceKind, ServiceCellProbeResult> cells;

  ServiceCellProbeResult? cellFor(ManagedServiceKind kind) => cells[kind];
}

typedef ServiceCellProbeCallback = Future<ServiceCellProbeResult> Function(
  ServiceHost host,
  ServiceProbeTarget target,
  Duration timeout,
);

/// 统一服务主机并发探测器：对每台启用的主机按四个服务端口并发探测。
class ServiceHostProber {
  ServiceHostProber({
    this.probeOverride,
    this.timeout = const Duration(seconds: 3),
  });

  final ServiceCellProbeCallback? probeOverride;
  final Duration timeout;

  /// 从当前存储配置解析四个服务的端口/路径与探测目标。
  static List<ServiceProbeTarget> resolveTargetsFromStorage() {
    if (!GStorage.isSettingReady) {
      return ManagedServiceKind.values
          .map(
            (kind) => ServiceProbeTarget(kind: kind, configured: false),
          )
          .toList(growable: false);
    }

    // 1. Jellyfin
    final jellyfinUrls = parseStoredJellyfinServerUrls(
      GStorage.tryGetSetting(SettingsKeys.jellyfinServerUrls),
      fallbackSingleUrl: GStorage.tryGetSetting(SettingsKeys.jellyfinServerUrl),
    );
    final jellyfinSpec = ServiceEndpointSpec.extractFromUrls(jellyfinUrls);
    final jellyfinTarget = ServiceProbeTarget(
      kind: ManagedServiceKind.jellyfin,
      configured: jellyfinUrls.isNotEmpty && jellyfinSpec != null,
      spec: jellyfinSpec,
      probePath: '/System/Info/Public',
    );

    // 2. 漫画服务器（取第一个有效配置的服务器模板）
    ServiceProbeTarget mangaTarget = const ServiceProbeTarget(
      kind: ManagedServiceKind.mangaServer,
      configured: false,
    );
    final rawMangaServers = GStorage.tryGetSetting(SettingsKeys.mangaServers);
    if (rawMangaServers.trim().isNotEmpty && rawMangaServers.trim() != '[]') {
      try {
        final decoded = jsonDecode(rawMangaServers);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is! Map) continue;
            final profile = MangaServerProfile.fromJson(
              Map<String, dynamic>.from(item),
            );
            if (profile == null || profile.candidateServerUrls.isEmpty) {
              continue;
            }
            final spec =
                ServiceEndpointSpec.extractFromUrls(profile.candidateServerUrls);
            if (spec == null) continue;
            mangaTarget = ServiceProbeTarget(
              kind: ManagedServiceKind.mangaServer,
              configured: true,
              spec: spec,
              probePath: profile.type == MangaServerType.komga
                  ? '/api/v1/libraries'
                  : '/api/Library/libraries',
              acceptAuthStatuses: true,
              allowInsecureTls: profile.allowInsecureTls,
            );
            break;
          }
        }
      } catch (_) {}
    }

    // 3. 更新源（仅针对自建更新源，排除纯 GitHub 源）
    final updateUrls = parseStoredUpdateSourceUrls(
      GStorage.tryGetSetting(SettingsKeys.updateManifestUrls),
    );
    final updateSpec = ServiceEndpointSpec.extractFromUrls(
      updateUrls,
      exclude: isGitHubUpdateSourceUrl,
    );
    final updateTarget = ServiceProbeTarget(
      kind: ManagedServiceKind.updateSource,
      configured: updateSpec != null,
      spec: updateSpec,
    );

    // 4. 自建弹幕服务（排除官方弹弹play）
    final danmakuUrls = parseDanmakuServerList(
      GStorage.tryGetSetting(SettingsKeys.danmakuApiServer),
    );
    final danmakuSpec = ServiceEndpointSpec.extractFromUrls(
      danmakuUrls,
      exclude: isOfficialDanmakuServer,
    );
    final token = resolveDanmakuApiToken();
    final danmakuTarget = ServiceProbeTarget(
      kind: ManagedServiceKind.danmaku,
      configured: danmakuSpec != null,
      spec: danmakuSpec,
      probePath: '/api/v2/search/episodes',
      queryParameters: {
        'anime': 'test',
        'v2': 'true',
        if (token.isNotEmpty) 'token': token,
      },
    );

    return List<ServiceProbeTarget>.unmodifiable([
      jellyfinTarget,
      mangaTarget,
      updateTarget,
      danmakuTarget,
    ]);
  }

  /// 对给定主机列表按各服务并发探测，返回按 `host.id` 索引的结果映射。
  Future<Map<String, ServiceHostProbeSummary>> probeAllHosts(
    List<ServiceHost> hosts, {
    List<ServiceProbeTarget>? targets,
  }) async {
    final effectiveTargets = targets ?? resolveTargetsFromStorage();
    final enabledHosts = hosts.where((h) => h.enabled).toList(growable: false);
    if (enabledHosts.isEmpty) {
      return const {};
    }

    final summaries = await Future.wait(
      enabledHosts.map((host) async {
        final cellList = await Future.wait(
          effectiveTargets.map((target) => _probeCell(host, target)),
        );
        final cellMap = <ManagedServiceKind, ServiceCellProbeResult>{
          for (final cell in cellList) cell.kind: cell,
        };
        return ServiceHostProbeSummary(host: host, cells: cellMap);
      }),
    );

    return <String, ServiceHostProbeSummary>{
      for (final summary in summaries) summary.host.id: summary,
    };
  }

  Future<ServiceCellProbeResult> _probeCell(
    ServiceHost host,
    ServiceProbeTarget target,
  ) async {
    if (!target.configured || target.spec == null) {
      return ServiceCellProbeResult(
        kind: target.kind,
        status: ServiceCellProbeStatus.notConfigured,
      );
    }
    if (probeOverride != null) {
      return probeOverride!(host, target, timeout);
    }
    return _probeHttpCell(host, target);
  }

  Future<ServiceCellProbeResult> _probeHttpCell(
    ServiceHost host,
    ServiceProbeTarget target,
  ) async {
    final uri = target.buildProbeUri(host);
    if (uri == null) {
      return ServiceCellProbeResult(
        kind: target.kind,
        status: ServiceCellProbeStatus.unknownError,
      );
    }

    final stopwatch = Stopwatch()..start();
    final client = _createDirectAwareHttpClient(
      uri,
      allowInsecureTls: target.allowInsecureTls,
    );
    try {
      final request = await client.getUrl(uri).timeout(timeout);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close().timeout(timeout);
      await response.drain<void>().timeout(timeout);
      stopwatch.stop();

      final code = response.statusCode;
      final ok = code == 200 ||
          (target.acceptAuthStatuses && (code == 401 || code == 403));
      return ServiceCellProbeResult(
        kind: target.kind,
        status: ok
            ? ServiceCellProbeStatus.reachable
            : ServiceCellProbeStatus.httpError,
        statusCode: code,
        latency: stopwatch.elapsed,
        targetUrl: uri.toString(),
      );
    } on TimeoutException {
      stopwatch.stop();
      return ServiceCellProbeResult(
        kind: target.kind,
        status: ServiceCellProbeStatus.timeout,
        latency: stopwatch.elapsed,
        targetUrl: uri.toString(),
      );
    } on HandshakeException {
      stopwatch.stop();
      return ServiceCellProbeResult(
        kind: target.kind,
        status: ServiceCellProbeStatus.certificateError,
        latency: stopwatch.elapsed,
        targetUrl: uri.toString(),
      );
    } on TlsException {
      stopwatch.stop();
      return ServiceCellProbeResult(
        kind: target.kind,
        status: ServiceCellProbeStatus.certificateError,
        latency: stopwatch.elapsed,
        targetUrl: uri.toString(),
      );
    } on SocketException catch (e) {
      stopwatch.stop();
      final msg = '${e.message} ${e.osError?.message ?? ''}'.toLowerCase();
      final status = _classifySocketError(msg, e.osError?.errorCode);
      return ServiceCellProbeResult(
        kind: target.kind,
        status: status,
        latency: stopwatch.elapsed,
        targetUrl: uri.toString(),
      );
    } catch (_) {
      stopwatch.stop();
      return ServiceCellProbeResult(
        kind: target.kind,
        status: ServiceCellProbeStatus.unknownError,
        latency: stopwatch.elapsed,
        targetUrl: uri.toString(),
      );
    } finally {
      client.close(force: true);
    }
  }

  HttpClient _createDirectAwareHttpClient(
    Uri uri, {
    bool allowInsecureTls = false,
  }) {
    final isDirectHost =
        NetworkConfig.isLanOrLoopbackHost(uri.host) ||
        classifyServiceHost(uri.host) != ServiceHostType.public;
    final HttpClient client;
    if (isDirectHost || !GStorage.isSettingReady) {
      client = HttpClient();
      if (isDirectHost) {
        client.findProxy = (_) => 'DIRECT';
      }
    } else {
      final config = NetworkConfig.fromSettings(
        connectTimeout: timeout,
        receiveTimeout: timeout,
      );
      client = config.createHttpClient();
    }
    client.connectionTimeout = timeout;
    if (allowInsecureTls) {
      client.badCertificateCallback = (_, __, ___) => true;
    }
    return client;
  }

  ServiceCellProbeStatus _classifySocketError(String msg, int? osCode) {
    if (msg.contains('timed out') || msg.contains('timeout')) {
      return ServiceCellProbeStatus.timeout;
    }
    if (msg.contains('refused') ||
        osCode == 111 ||
        osCode == 61 ||
        osCode == 10061) {
      return ServiceCellProbeStatus.connectionRefused;
    }
    if (msg.contains('failed host lookup') ||
        msg.contains('no address associated') ||
        msg.contains('getaddrinfo') ||
        osCode == 11001) {
      return ServiceCellProbeStatus.dnsError;
    }
    return ServiceCellProbeStatus.networkError;
  }
}
