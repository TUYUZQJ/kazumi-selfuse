import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:kazumi/modules/manga_server/manga_server_models.dart';
import 'package:kazumi/request/core/dio_logger_interceptor.dart';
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
    this.headers = const {},
    this.acceptAuthStatuses = false,
    this.allowInsecureTls = false,
  });

  final ManagedServiceKind kind;
  final bool configured;
  final ServiceEndpointSpec? spec;
  final String probePath;
  final Map<String, String> queryParameters;

  /// 探测请求的附加请求头（如自建弹幕服务 token，避免把凭据拼进 URL 查询参数）。
  final Map<String, String> headers;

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

typedef ServiceCellCancellableProbeCallback =
    Future<ServiceCellProbeResult> Function(
      ServiceHost host,
      ServiceProbeTarget target,
      Duration timeout,
      CancelToken? cancelToken,
    );

/// 统一服务主机探测器：对每台启用的主机按四个服务端口受控并发探测，支持 `CancelToken` 取消。
class ServiceHostProber {
  ServiceHostProber({
    this.probeOverride,
    this.cancellableProbeOverride,
    this.timeout = const Duration(seconds: 3),
    int maxConcurrency = defaultMaxConcurrency,
  }) : maxConcurrency = maxConcurrency < 1 ? 1 : maxConcurrency;

  /// 默认并发上限（避免多主机 × 多服务同时打出大量连接）。
  static const int defaultMaxConcurrency = 5;

  final ServiceCellProbeCallback? probeOverride;
  final ServiceCellCancellableProbeCallback? cancellableProbeOverride;
  final Duration timeout;
  final int maxConcurrency;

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

    // 2. 漫画服务器（优先选取含局域网/Tailscale 地址的配置模板，避免公网反代覆盖内网端口）
    ServiceProbeTarget mangaTarget = const ServiceProbeTarget(
      kind: ManagedServiceKind.mangaServer,
      configured: false,
    );
    final rawMangaServers = GStorage.tryGetSetting(SettingsKeys.mangaServers);
    if (rawMangaServers.trim().isNotEmpty && rawMangaServers.trim() != '[]') {
      try {
        final decoded = jsonDecode(rawMangaServers);
        if (decoded is List) {
          ServiceProbeTarget? fallbackMangaTarget;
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
            final candidate = ServiceProbeTarget(
              kind: ManagedServiceKind.mangaServer,
              configured: true,
              spec: spec,
              probePath: profile.type == MangaServerType.komga
                  ? '/api/v1/libraries'
                  : '/api/Library/libraries',
              acceptAuthStatuses: true,
              allowInsecureTls: profile.allowInsecureTls,
            );
            final hasPrivateUrl = profile.candidateServerUrls.any((url) {
              final hostType =
                  ServiceHostRegistry.instance.effectiveTypeForHost(url);
              return hostType == ServiceHostType.lan ||
                  hostType == ServiceHostType.tailscale;
            });
            if (hasPrivateUrl) {
              mangaTarget = candidate;
              break;
            }
            fallbackMangaTarget ??= candidate;
          }
          if (!mangaTarget.configured && fallbackMangaTarget != null) {
            mangaTarget = fallbackMangaTarget;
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

    // 4. 自建弹幕服务（排除官方弹弹play；自建 token 走请求头，不拼进 URL query）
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
      queryParameters: const {
        'anime': 'test',
        'v2': 'true',
      },
      headers: {
        if (token.isNotEmpty) 'Authorization': 'Bearer $token',
        if (token.isNotEmpty) 'X-Token': token,
      },
    );

    return List<ServiceProbeTarget>.unmodifiable([
      jellyfinTarget,
      mangaTarget,
      updateTarget,
      danmakuTarget,
    ]);
  }

  /// 对给定主机列表按各服务受控并发探测（受 [maxConcurrency] 限制，其余排队），
  /// 支持通过 [cancelToken] 在页面销毁时立即取消未开始与在途请求。
  Future<Map<String, ServiceHostProbeSummary>> probeAllHosts(
    List<ServiceHost> hosts, {
    List<ServiceProbeTarget>? targets,
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled == true) {
      return const {};
    }
    final effectiveTargets = targets ?? resolveTargetsFromStorage();
    final enabledHosts = hosts.where((h) => h.enabled).toList(growable: false);
    if (enabledHosts.isEmpty) {
      return const {};
    }

    final cellMaps = <String, Map<ManagedServiceKind, ServiceCellProbeResult>>{
      for (final host in enabledHosts)
        host.id: <ManagedServiceKind, ServiceCellProbeResult>{},
    };
    final pendingTasks = <({ServiceHost host, ServiceProbeTarget target})>[];

    for (final host in enabledHosts) {
      for (final target in effectiveTargets) {
        if (!target.configured || target.spec == null) {
          cellMaps[host.id]![target.kind] = ServiceCellProbeResult(
            kind: target.kind,
            status: ServiceCellProbeStatus.notConfigured,
          );
        } else {
          pendingTasks.add((host: host, target: target));
        }
      }
    }

    if (pendingTasks.isNotEmpty && cancelToken?.isCancelled != true) {
      final workerCount = math.min(maxConcurrency, pendingTasks.length);
      var nextIndex = 0;

      Future<void> runWorker() async {
        while (true) {
          if (cancelToken?.isCancelled == true) {
            return;
          }
          final taskIndex = nextIndex++;
          if (taskIndex >= pendingTasks.length) {
            return;
          }
          final task = pendingTasks[taskIndex];
          final result = await _probeCell(
            task.host,
            task.target,
            cancelToken: cancelToken,
          );
          if (cancelToken?.isCancelled == true) {
            return;
          }
          cellMaps[task.host.id]![task.target.kind] = result;
        }
      }

      await Future.wait(
        List<Future<void>>.generate(workerCount, (_) => runWorker()),
      );
    }

    if (cancelToken?.isCancelled == true) {
      return const {};
    }

    return <String, ServiceHostProbeSummary>{
      for (final host in enabledHosts)
        host.id: ServiceHostProbeSummary(
          host: host,
          cells: Map<ManagedServiceKind, ServiceCellProbeResult>.unmodifiable(
            cellMaps[host.id]!,
          ),
        ),
    };
  }

  Future<ServiceCellProbeResult> _probeCell(
    ServiceHost host,
    ServiceProbeTarget target, {
    CancelToken? cancelToken,
  }) async {
    if (!target.configured || target.spec == null) {
      return ServiceCellProbeResult(
        kind: target.kind,
        status: ServiceCellProbeStatus.notConfigured,
      );
    }
    if (cancelToken?.isCancelled == true) {
      return ServiceCellProbeResult(
        kind: target.kind,
        status: ServiceCellProbeStatus.unknownError,
      );
    }
    if (cancellableProbeOverride != null) {
      try {
        return await cancellableProbeOverride!(
          host,
          target,
          timeout,
          cancelToken,
        );
      } catch (_) {
        return ServiceCellProbeResult(
          kind: target.kind,
          status: ServiceCellProbeStatus.unknownError,
        );
      }
    }
    if (probeOverride != null) {
      try {
        return await probeOverride!(host, target, timeout);
      } catch (_) {
        return ServiceCellProbeResult(
          kind: target.kind,
          status: ServiceCellProbeStatus.unknownError,
        );
      }
    }
    return _probeHttpCell(host, target, cancelToken: cancelToken);
  }

  Future<ServiceCellProbeResult> _probeHttpCell(
    ServiceHost host,
    ServiceProbeTarget target, {
    CancelToken? cancelToken,
  }) async {
    Uri? uri;
    try {
      uri = target.buildProbeUri(host);
    } catch (_) {
      uri = null;
    }
    if (uri == null) {
      return ServiceCellProbeResult(
        kind: target.kind,
        status: ServiceCellProbeStatus.unknownError,
      );
    }

    final safeTargetUrl = DioLoggerInterceptor.redactUri(uri);
    if (cancelToken?.isCancelled == true) {
      return ServiceCellProbeResult(
        kind: target.kind,
        status: ServiceCellProbeStatus.unknownError,
        targetUrl: safeTargetUrl,
      );
    }

    final stopwatch = Stopwatch()..start();
    Duration remainingTimeout() {
      final remaining = timeout - stopwatch.elapsed;
      return remaining > Duration.zero ? remaining : const Duration(milliseconds: 1);
    }

    final client = _createDirectAwareHttpClient(
      uri,
      host: host,
      allowInsecureTls: target.allowInsecureTls,
    );
    var finished = false;
    var closed = false;
    HttpClientRequest? activeRequest;
    final cancelCompleter = Completer<void>();

    void abortForCancel() {
      if (finished) return;
      try {
        activeRequest?.abort();
      } catch (_) {}
      if (!closed) {
        closed = true;
        try {
          client.close(force: true);
        } catch (_) {}
      }
      if (!cancelCompleter.isCompleted) {
        cancelCompleter.complete();
      }
    }

    if (cancelToken != null) {
      if (cancelToken.isCancelled) {
        abortForCancel();
      } else {
        unawaited(
          cancelToken.whenCancel.then<void>(
            (_) => abortForCancel(),
            onError: (Object _) => abortForCancel(),
          ),
        );
      }
    }

    Future<T> raceCancel<T>(
      Future<T> future, {
      void Function(T lateValue)? onLateValue,
    }) {
      final completer = Completer<T>();
      future.then(
        (value) {
          if (!completer.isCompleted) {
            completer.complete(value);
          } else {
            onLateValue?.call(value);
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!completer.isCompleted) {
            completer.completeError(error, stackTrace);
          }
        },
      );
      cancelCompleter.future.then((_) {
        if (!completer.isCompleted) {
          completer.completeError(const _ServiceProbeCancelledException());
        }
      });
      return completer.future;
    }

    try {
      final request = await raceCancel<HttpClientRequest>(
        client.getUrl(uri).timeout(remainingTimeout()),
        onLateValue: (req) {
          try {
            req.abort();
          } catch (_) {}
        },
      );
      activeRequest = request;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      target.headers.forEach((key, value) {
        if (value.isNotEmpty) {
          request.headers.set(key, value);
        }
      });
      final response = await raceCancel<HttpClientResponse>(
        request.close().timeout(remainingTimeout()),
        onLateValue: (res) {
          unawaited(res.drain<void>().catchError((_) {}));
        },
      );
      activeRequest = null;
      await raceCancel<void>(response.drain<void>().timeout(remainingTimeout()));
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
        targetUrl: safeTargetUrl,
      );
    } on _ServiceProbeCancelledException {
      stopwatch.stop();
      return ServiceCellProbeResult(
        kind: target.kind,
        status: ServiceCellProbeStatus.unknownError,
        latency: stopwatch.elapsed,
        targetUrl: safeTargetUrl,
      );
    } on TimeoutException {
      stopwatch.stop();
      return ServiceCellProbeResult(
        kind: target.kind,
        status: ServiceCellProbeStatus.timeout,
        latency: stopwatch.elapsed,
        targetUrl: safeTargetUrl,
      );
    } on HandshakeException {
      stopwatch.stop();
      return ServiceCellProbeResult(
        kind: target.kind,
        status: ServiceCellProbeStatus.certificateError,
        latency: stopwatch.elapsed,
        targetUrl: safeTargetUrl,
      );
    } on TlsException {
      stopwatch.stop();
      return ServiceCellProbeResult(
        kind: target.kind,
        status: ServiceCellProbeStatus.certificateError,
        latency: stopwatch.elapsed,
        targetUrl: safeTargetUrl,
      );
    } on SocketException catch (e) {
      stopwatch.stop();
      final msg = '${e.message} ${e.osError?.message ?? ''}'.toLowerCase();
      final status = _classifySocketError(msg, e.osError?.errorCode);
      return ServiceCellProbeResult(
        kind: target.kind,
        status: status,
        latency: stopwatch.elapsed,
        targetUrl: safeTargetUrl,
      );
    } catch (_) {
      stopwatch.stop();
      return ServiceCellProbeResult(
        kind: target.kind,
        status: ServiceCellProbeStatus.unknownError,
        latency: stopwatch.elapsed,
        targetUrl: safeTargetUrl,
      );
    } finally {
      finished = true;
      if (!closed) {
        closed = true;
        client.close(force: true);
      }
    }
  }

  HttpClient _createDirectAwareHttpClient(
    Uri uri, {
    required ServiceHost host,
    bool allowInsecureTls = false,
  }) {
    final isDirectHost =
        host.effectiveType != ServiceHostType.public ||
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

class _ServiceProbeCancelledException implements Exception {
  const _ServiceProbeCancelledException();
}
