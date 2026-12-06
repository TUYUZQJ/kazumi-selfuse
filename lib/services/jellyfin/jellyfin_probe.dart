import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:kazumi/services/jellyfin/jellyfin_exception.dart';
import 'package:kazumi/services/jellyfin/jellyfin_network_utils.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/network/service_host.dart';

/// 常规探测超时。首屏快速探测窗口为 3 秒，加快局域网不可达时向 Tailscale/公网切换；
/// 若慢链路（如 Tailscale DERP）在此窗口内超时，会由 [jellyfinSlowProbeTimeout] 兜底重试。
const Duration jellyfinProbeTimeout = Duration(seconds: 3);

/// 全部候选都超时时使用的兜底超时。
const Duration jellyfinSlowProbeTimeout = Duration(seconds: 15);

/// 局域网 / 回环地址优先：回到家里时应先命中 LAN，而不是继续走
/// 慢速的 Tailscale 中继地址。
///
/// 排序优先级：用户手填地址始终优先于共享主机派生地址；
/// 在各自组内按真局域网（RFC1918 / 回环 / .local） < Tailscale（100.64/10、*.ts.net） < 公网排序。
List<String> orderJellyfinCandidatesByPreference(
  Iterable<String> urls, {
  ServiceHostRegistry? hostRegistry,
  Set<String> derivedUrls = const <String>{},
}) {
  final normalizedDerived = <String>{
    for (final raw in derivedUrls)
      normalizeJellyfinBaseUrl(raw) ?? raw.trim(),
  }..remove('');
  final indexed = urls.toList(growable: false).asMap().entries.toList();
  indexed.sort((a, b) {
    final normA = normalizeJellyfinBaseUrl(a.value) ?? a.value.trim();
    final normB = normalizeJellyfinBaseUrl(b.value) ?? b.value.trim();
    final derivedA = normalizedDerived.contains(normA) ? 1 : 0;
    final derivedB = normalizedDerived.contains(normB) ? 1 : 0;
    if (derivedA != derivedB) {
      return derivedA.compareTo(derivedB);
    }
    final rankDiff = _rank(
      a.value,
      hostRegistry: hostRegistry,
    ).compareTo(_rank(b.value, hostRegistry: hostRegistry));
    if (rankDiff != 0) {
      return rankDiff;
    }
    return a.key.compareTo(b.key);
  });
  return indexed.map((entry) => entry.value).toList(growable: false);
}

int _rank(String url, {ServiceHostRegistry? hostRegistry}) {
  final registry = hostRegistry ?? ServiceHostRegistry.instance;
  final effectiveType = registry.effectiveTypeForHost(url);
  if (effectiveType != ServiceHostType.public) {
    return effectiveType.priority;
  }
  final host = (Uri.tryParse(url)?.host ?? '').toLowerCase();
  if (host.isEmpty) {
    return 2;
  }
  final isTailscale =
      host.endsWith('.ts.net') ||
      (RegExp(r'^100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.').hasMatch(host));
  if (isTailscale) {
    return 1;
  }
  return isPrivateOrLoopbackHost(host) ? 0 : 2;
}

/// 缓存地址是否值得优先尝试：缓存是局域网地址时优先；
/// 缓存是远程 / Tailscale 地址、但候选里存在真局域网地址时，不优先（让 LAN 先上）。
bool shouldPreferCachedJellyfinUrl(
  String? cachedUrl,
  Iterable<String> candidates, {
  ServiceHostRegistry? hostRegistry,
}) {
  if (cachedUrl == null || cachedUrl.trim().isEmpty) {
    return false;
  }
  if (_rank(cachedUrl, hostRegistry: hostRegistry) == 0) {
    return true;
  }
  final hasLanCandidate = candidates.any(
    (url) => _rank(url, hostRegistry: hostRegistry) == 0,
  );
  return !hasLanCandidate;
}

enum JellyfinEndpointStatus {
  reachable,
  identityMismatch,
  timeout,
  connectionRefused,
  certificateError,
  dnsError,
  networkError,
  httpError,
  invalidUrl,
  unknownError,
}

class JellyfinEndpointProbeResult {
  const JellyfinEndpointProbeResult({
    required this.url,
    required this.status,
    required this.reason,
    this.statusCode,
    this.latency,
    this.serverName,
    this.serverVersion,
    this.serverId,
  });

  final String url;
  final JellyfinEndpointStatus status;
  final String reason;
  final int? statusCode;
  final Duration? latency;
  final String? serverName;
  final String? serverVersion;

  /// `/System/Info/Public` 返回的服务器唯一标识（`Id` / `ServerId`）。
  final String? serverId;

  bool get isReachable => status == JellyfinEndpointStatus.reachable;

  String get statusLabel {
    switch (status) {
      case JellyfinEndpointStatus.reachable:
        return '可连接';
      case JellyfinEndpointStatus.identityMismatch:
        return '服务器身份不匹配';
      case JellyfinEndpointStatus.timeout:
        return '超时';
      case JellyfinEndpointStatus.connectionRefused:
        return '拒绝连接';
      case JellyfinEndpointStatus.certificateError:
        return '证书错误';
      case JellyfinEndpointStatus.dnsError:
        return '无法解析地址';
      case JellyfinEndpointStatus.networkError:
        return '网络不可达';
      case JellyfinEndpointStatus.httpError:
        return statusCode != null ? 'HTTP $statusCode' : '服务异常';
      case JellyfinEndpointStatus.invalidUrl:
        return '地址无效';
      case JellyfinEndpointStatus.unknownError:
        return '连接失败';
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is JellyfinEndpointProbeResult &&
        other.url == url &&
        other.status == status &&
        other.reason == reason &&
        other.statusCode == statusCode &&
        other.latency == latency &&
        other.serverName == serverName &&
        other.serverVersion == serverVersion &&
        other.serverId == serverId;
  }

  @override
  int get hashCode => Object.hash(
        url,
        status,
        reason,
        statusCode,
        latency,
        serverName,
        serverVersion,
        serverId,
      );

  @override
  String toString() {
    return 'JellyfinEndpointProbeResult(url: $url, status: ${status.name}, '
        'reason: $reason, statusCode: $statusCode, '
        'serverId: $serverId, latencyMs: ${latency?.inMilliseconds})';
  }
}

class JellyfinProbeReport {
  const JellyfinProbeReport({
    required this.results,
    required this.selectedUrl,
    this.usedCachedUrl = false,
  });

  final List<JellyfinEndpointProbeResult> results;
  final String? selectedUrl;
  final bool usedCachedUrl;

  bool get hasReachable => selectedUrl != null && selectedUrl!.isNotEmpty;

  JellyfinEndpointProbeResult? resultFor(String rawUrl) {
    final normalized = normalizeJellyfinBaseUrl(rawUrl) ?? rawUrl.trim();
    if (normalized.isEmpty) {
      return null;
    }
    for (final result in results) {
      if (result.url == normalized) {
        return result;
      }
    }
    return null;
  }

  JellyfinErrorKind toErrorKind() {
    if (results.isEmpty) {
      return JellyfinErrorKind.unconfigured;
    }
    if (results.every((r) => r.status == JellyfinEndpointStatus.invalidUrl)) {
      return JellyfinErrorKind.invalidUrl;
    }
    if (results.every((r) => r.status == JellyfinEndpointStatus.timeout)) {
      return JellyfinErrorKind.timeout;
    }
    if (results.any(
      (r) =>
          r.status == JellyfinEndpointStatus.networkError ||
          r.status == JellyfinEndpointStatus.connectionRefused ||
          r.status == JellyfinEndpointStatus.certificateError ||
          r.status == JellyfinEndpointStatus.dnsError,
    )) {
      return JellyfinErrorKind.network;
    }
    if (results.any((r) => r.status == JellyfinEndpointStatus.timeout)) {
      return JellyfinErrorKind.timeout;
    }
    return JellyfinErrorKind.network;
  }

  String formatFailureMessage({Duration timeout = jellyfinProbeTimeout}) {
    if (results.isEmpty) {
      return '尚未配置有效的 Jellyfin 服务器地址';
    }
    final timeoutSec = timeout.inMilliseconds % 1000 == 0
        ? '${timeout.inSeconds}'
        : (timeout.inMilliseconds / 1000).toStringAsFixed(1);
    final header = results.length > 1
        ? '所有候选地址均无法连接（探测超时 $timeoutSec 秒）：'
        : '无法连接到 Jellyfin 服务器（探测超时 $timeoutSec 秒）：';
    final buffer = StringBuffer(header);
    for (final result in results) {
      final detail = result.reason.trim().isNotEmpty
          ? result.reason.trim()
          : result.statusLabel;
      buffer.write('\n• ${result.url}：$detail');
    }
    if (results.every((r) => r.status == JellyfinEndpointStatus.timeout)) {
      buffer.write(
        '\n\n排查建议：'
        '\n• 在家请改用局域网地址（如 http://192.168.x.x:8096）'
        '\n• 在外请确认 Tailscale 未走中继（DERP）；中继下 RTT 常达 600ms 以上，会让播放与列表明显变慢',
      );
    }
    return buffer.toString();
  }
}

typedef JellyfinSingleProbeCallback =
    Future<JellyfinEndpointProbeResult> Function(
      String url, {
      required Duration timeout,
      CancelToken? cancelToken,
    });

class JellyfinEndpointProber {
  JellyfinEndpointProber({JellyfinSingleProbeCallback? probeOverride})
    : _probeOverride = probeOverride;

  final JellyfinSingleProbeCallback? _probeOverride;

  Future<JellyfinEndpointProbeResult> probeUrl(
    String rawUrl, {
    Duration timeout = jellyfinProbeTimeout,
    CancelToken? cancelToken,
  }) async {
    final trimmed = rawUrl.trim();
    final normalized = normalizeJellyfinBaseUrl(trimmed);
    if (normalized == null) {
      return JellyfinEndpointProbeResult(
        url: trimmed,
        status: JellyfinEndpointStatus.invalidUrl,
        reason: '地址格式无效',
      );
    }

    if (_probeOverride != null) {
      return _probeOverride(
        normalized,
        timeout: timeout,
        cancelToken: cancelToken,
      );
    }

    return _probeHttpEndpoint(
      normalized,
      timeout: timeout,
      cancelToken: cancelToken,
    );
  }

  /// 先按常规超时探测；若所有候选均未连上且存在"超时"候选（典型场景：局域网快速拒绝连接
  /// 或超时，而手机走 Tailscale DERP 中继需要 >3 秒），仅对超时的候选再用更长超时重试一次，
  /// 避免把"慢但可达"误报成"连不上"。
  ///
  /// 身份校验规则（P0-1）：
  /// - 若提供 [expectedServerId]（已绑定的 ServerId）：任何候选返回的 `serverId` 与之不一致或缺失，
  ///   一律判定为 [JellyfinEndpointStatus.identityMismatch] 并剔除（除非 [allowUserEnteredIdentityOverride]
  ///   为 `true` 且该候选为用户手填地址，用于「测试并保存 / 换机」场景）。
  /// - 若 [expectedServerId] 为空（首次配置尚未绑定 ServerId）：用户手填地址允许采用；
  ///   位于 [derivedUrls] 中的共享主机派生地址因无法核验归属，一律剔除并记录诊断日志。
  Future<JellyfinProbeReport> probeCandidates(
    Iterable<String> rawCandidates, {
    String? preferredCachedUrl,
    bool useCacheFirst = true,
    bool waitForAll = false,
    Duration timeout = jellyfinProbeTimeout,
    bool allowSlowRetry = true,
    bool preserveOrder = false,
    ServiceHostRegistry? hostRegistry,
    String? expectedServerId,
    Set<String> derivedUrls = const <String>{},
    bool allowUserEnteredIdentityOverride = false,
  }) async {
    final report = await _probeCandidatesOnce(
      rawCandidates,
      preferredCachedUrl: preferredCachedUrl,
      useCacheFirst: useCacheFirst,
      waitForAll: waitForAll,
      timeout: timeout,
      preserveOrder: preserveOrder,
      hostRegistry: hostRegistry,
      expectedServerId: expectedServerId,
      derivedUrls: derivedUrls,
      allowUserEnteredIdentityOverride: allowUserEnteredIdentityOverride,
    );
    if (!allowSlowRetry || report.selectedUrl != null || report.results.isEmpty) {
      return report;
    }
    final timedOutUrls = <String>[
      for (final result in report.results)
        if (result.status == JellyfinEndpointStatus.timeout) result.url,
    ];
    if (timedOutUrls.isEmpty) {
      return report;
    }
    // 慢重试阶段这些候选均已错过 3 秒快窗口：非 waitForAll 时谁先通就立刻选用，
    // 避免死掉的局域网地址把 15 秒兜底拖满。
    final slow = await _probeCandidatesOnce(
      timedOutUrls,
      useCacheFirst: false,
      waitForAll: waitForAll,
      timeout: jellyfinSlowProbeTimeout,
      preferFirstReachable: !waitForAll,
      preserveOrder: preserveOrder,
      hostRegistry: hostRegistry,
      expectedServerId: expectedServerId,
      derivedUrls: derivedUrls,
      allowUserEnteredIdentityOverride: allowUserEnteredIdentityOverride,
    );
    final mergedByUrl = <String, JellyfinEndpointProbeResult>{
      for (final result in report.results) result.url: result,
      for (final result in slow.results) result.url: result,
    };
    final orderedMerged = <JellyfinEndpointProbeResult>[
      for (final result in report.results)
        mergedByUrl[result.url] ?? result,
    ];
    return JellyfinProbeReport(
      results: List<JellyfinEndpointProbeResult>.unmodifiable(orderedMerged),
      selectedUrl: slow.selectedUrl,
      usedCachedUrl: false,
    );
  }

  JellyfinEndpointProbeResult _verifyEndpointIdentity(
    JellyfinEndpointProbeResult result, {
    required String expectedId,
    required Set<String> normalizedDerivedUrls,
    required bool allowUserEnteredIdentityOverride,
  }) {
    if (!result.isReachable) {
      return result;
    }
    final normalizedUrl = normalizeJellyfinBaseUrl(result.url) ?? result.url.trim();
    final isDerived = normalizedDerivedUrls.contains(normalizedUrl);
    final actualId = (result.serverId ?? '').trim();

    if (expectedId.isEmpty) {
      // 首次配置尚未绑定 ServerId：允许用户手填地址，禁止未经校验的派生地址自动成为活跃地址。
      if (isDerived) {
        KazumiLogger().w(
          'JellyfinProbe: 排除未校验的派生地址 ${result.url}（尚未绑定已保存的 ServerId）',
        );
        return JellyfinEndpointProbeResult(
          url: result.url,
          status: JellyfinEndpointStatus.identityMismatch,
          statusCode: result.statusCode,
          latency: result.latency,
          serverName: result.serverName,
          serverVersion: result.serverVersion,
          serverId: result.serverId,
          reason: '首次配置未绑定 ServerId，已拒绝自动选中派生地址',
        );
      }
      return result;
    }

    // 已有已保存的 ServerId：比对实例身份。
    if (!isDerived && allowUserEnteredIdentityOverride) {
      // 用户在设置页显式对「手填地址」执行测试并保存（换机场景），允许替换绑定。
      return result;
    }

    if (actualId.isEmpty) {
      KazumiLogger().w(
        'JellyfinProbe: 排除地址 ${result.url}${isDerived ? ' [派生]' : ''}：'
        '未返回 ServerId（期望 $expectedId）',
      );
      return JellyfinEndpointProbeResult(
        url: result.url,
        status: JellyfinEndpointStatus.identityMismatch,
        statusCode: result.statusCode,
        latency: result.latency,
        serverName: result.serverName,
        serverVersion: result.serverVersion,
        serverId: result.serverId,
        reason: isDerived
            ? '派生地址未返回服务器标识（ServerId），已拒绝连接'
            : '服务器未返回标识（ServerId），无法确认实例身份',
      );
    }

    if (actualId != expectedId) {
      KazumiLogger().w(
        'JellyfinProbe: 排除地址 ${result.url}${isDerived ? ' [派生]' : ''}：'
        'ServerId 不匹配（expected=$expectedId, actual=$actualId）',
      );
      return JellyfinEndpointProbeResult(
        url: result.url,
        status: JellyfinEndpointStatus.identityMismatch,
        statusCode: result.statusCode,
        latency: result.latency,
        serverName: result.serverName,
        serverVersion: result.serverVersion,
        serverId: result.serverId,
        reason: isDerived
            ? '派生地址指向其他 Jellyfin 实例（ServerId 不匹配），已排除'
            : '服务器身份不匹配（可能已更换主机，请前往设置页重新测试保存）',
      );
    }

    return result;
  }

  Future<JellyfinProbeReport> _probeCandidatesOnce(
    Iterable<String> rawCandidates, {
    String? preferredCachedUrl,
    bool useCacheFirst = true,
    bool waitForAll = false,
    Duration timeout = jellyfinProbeTimeout,
    bool preferFirstReachable = false,
    bool preserveOrder = false,
    ServiceHostRegistry? hostRegistry,
    String? expectedServerId,
    Set<String> derivedUrls = const <String>{},
    bool allowUserEnteredIdentityOverride = false,
  }) async {
    final expectedId = (expectedServerId ?? '').trim();
    final normalizedDerived = <String>{
      for (final raw in derivedUrls)
        normalizeJellyfinBaseUrl(raw) ?? raw.trim(),
    }..remove('');

    final normalizedCandidates = normalizeJellyfinServerUrls(
      rawCandidates,
      keepInvalid: true,
    );
    final candidates = preserveOrder
        ? normalizedCandidates
        : orderJellyfinCandidatesByPreference(
            normalizedCandidates,
            hostRegistry: hostRegistry,
            derivedUrls: normalizedDerived,
          );
    if (candidates.isEmpty) {
      return const JellyfinProbeReport(
        results: <JellyfinEndpointProbeResult>[],
        selectedUrl: null,
      );
    }

    Future<JellyfinEndpointProbeResult> probeVerified(
      String url, {
      CancelToken? cancelToken,
    }) async {
      final rawResult = await probeUrl(
        url,
        timeout: timeout,
        cancelToken: cancelToken,
      );
      return _verifyEndpointIdentity(
        rawResult,
        expectedId: expectedId,
        normalizedDerivedUrls: normalizedDerived,
        allowUserEnteredIdentityOverride: allowUserEnteredIdentityOverride,
      );
    }

    if (waitForAll) {
      final results = await Future.wait<JellyfinEndpointProbeResult>(
        candidates.map((url) => probeVerified(url)),
      );
      String? selected;
      for (final result in results) {
        if (result.isReachable) {
          selected = result.url;
          break;
        }
      }
      return JellyfinProbeReport(
        results: List<JellyfinEndpointProbeResult>.unmodifiable(results),
        selectedUrl: selected,
        usedCachedUrl: false,
      );
    }

    final settled = List<JellyfinEndpointProbeResult?>.filled(
      candidates.length,
      null,
    );

    final cachedNorm = preferredCachedUrl == null
        ? null
        : (normalizeJellyfinBaseUrl(preferredCachedUrl) ??
            preferredCachedUrl.trim());
    final cachedIsDerived =
        cachedNorm != null && normalizedDerived.contains(cachedNorm);
    final hasUserEnteredCandidate = candidates.any((url) {
      final norm = normalizeJellyfinBaseUrl(url) ?? url.trim();
      return norm.isNotEmpty && !normalizedDerived.contains(norm);
    });
    if (useCacheFirst &&
        preferredCachedUrl != null &&
        !(cachedIsDerived && hasUserEnteredCandidate) &&
        shouldPreferCachedJellyfinUrl(
          preferredCachedUrl,
          candidates,
          hostRegistry: hostRegistry,
        )) {
      final normalizedCached = normalizeJellyfinBaseUrl(preferredCachedUrl);
      if (normalizedCached != null) {
        final cachedIndex = candidates.indexOf(normalizedCached);
        if (cachedIndex != -1) {
          final cachedResult = await probeVerified(normalizedCached);
          if (cachedResult.isReachable) {
            return JellyfinProbeReport(
              results: List<JellyfinEndpointProbeResult>.unmodifiable(
                <JellyfinEndpointProbeResult>[cachedResult],
              ),
              selectedUrl: cachedResult.url,
              usedCachedUrl: true,
            );
          }
          settled[cachedIndex] = cachedResult;
        }
      }
    }

    final pendingIndices = <int>[
      for (var i = 0; i < candidates.length; i++)
        if (settled[i] == null) i,
    ];
    if (pendingIndices.isEmpty) {
      return JellyfinProbeReport(
        results: List<JellyfinEndpointProbeResult>.unmodifiable(
          settled.whereType<JellyfinEndpointProbeResult>(),
        ),
        selectedUrl: null,
        usedCachedUrl: false,
      );
    }

    final completer = Completer<JellyfinProbeReport>();
    final tokens = <int, CancelToken>{};

    void cancelRemaining() {
      for (final token in tokens.values) {
        if (!token.isCancelled) {
          token.cancel('higher_priority_selected');
        }
      }
    }

    void evaluate() {
      if (completer.isCompleted) {
        return;
      }
      if (preferFirstReachable) {
        for (final result in settled) {
          if (result != null && result.isReachable) {
            cancelRemaining();
            completer.complete(
              JellyfinProbeReport(
                results: List<JellyfinEndpointProbeResult>.unmodifiable(
                  settled.whereType<JellyfinEndpointProbeResult>(),
                ),
                selectedUrl: result.url,
                usedCachedUrl: false,
              ),
            );
            return;
          }
        }
        if (settled.any((result) => result == null)) {
          return;
        }
        completer.complete(
          JellyfinProbeReport(
            results: List<JellyfinEndpointProbeResult>.unmodifiable(
              settled.whereType<JellyfinEndpointProbeResult>(),
            ),
            selectedUrl: null,
            usedCachedUrl: false,
          ),
        );
        return;
      }
      for (var i = 0; i < settled.length; i++) {
        final result = settled[i];
        if (result == null) {
          return;
        }
        if (result.isReachable) {
          cancelRemaining();
          completer.complete(
            JellyfinProbeReport(
              results: List<JellyfinEndpointProbeResult>.unmodifiable(
                settled.whereType<JellyfinEndpointProbeResult>(),
              ),
              selectedUrl: result.url,
              usedCachedUrl: false,
            ),
          );
          return;
        }
      }
      completer.complete(
        JellyfinProbeReport(
          results: List<JellyfinEndpointProbeResult>.unmodifiable(
            settled.whereType<JellyfinEndpointProbeResult>(),
          ),
          selectedUrl: null,
          usedCachedUrl: false,
        ),
      );
    }

    for (final index in pendingIndices) {
      final token = CancelToken();
      tokens[index] = token;
      unawaited(
        probeVerified(
          candidates[index],
          cancelToken: token,
        ).then(
          (result) {
            settled[index] = result;
            evaluate();
          },
          onError: (Object error, StackTrace _) {
            settled[index] = JellyfinEndpointProbeResult(
              url: candidates[index],
              status: JellyfinEndpointStatus.unknownError,
              reason: '连接失败',
            );
            evaluate();
          },
        ),
      );
    }

    return completer.future;
  }

  Future<JellyfinEndpointProbeResult> _probeHttpEndpoint(
    String normalizedUrl, {
    required Duration timeout,
    CancelToken? cancelToken,
  }) async {
    final uri = Uri.parse(normalizedUrl);
    final internalToken = CancelToken();
    var timedOut = false;

    void onOuterCancel() {
      if (!internalToken.isCancelled) {
        internalToken.cancel('cancelled');
      }
    }

    if (cancelToken != null) {
      if (cancelToken.isCancelled) {
        onOuterCancel();
      } else {
        unawaited(cancelToken.whenCancel.then((_) => onOuterCancel()));
      }
    }

    final dio = Dio(
      BaseOptions(
        baseUrl: normalizedUrl,
        connectTimeout: timeout,
        receiveTimeout: timeout,
        sendTimeout: timeout,
        headers: const <String, dynamic>{'Accept': 'application/json'},
        responseType: ResponseType.json,
        validateStatus: (_) => true,
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () =>
          createJellyfinHttpClient(uri, connectionTimeout: timeout),
    );

    final stopwatch = Stopwatch()..start();
    final hardTimer = Timer(timeout, () {
      timedOut = true;
      if (!internalToken.isCancelled) {
        internalToken.cancel('probe_timeout');
      }
    });

    try {
      final response = await dio
          .get<dynamic>('/System/Info/Public', cancelToken: internalToken)
          .timeout(timeout);
      stopwatch.stop();

      final statusCode = response.statusCode;
      if (statusCode == 200) {
        final info = _extractPublicServerInfo(response.data);
        return JellyfinEndpointProbeResult(
          url: normalizedUrl,
          status: JellyfinEndpointStatus.reachable,
          statusCode: 200,
          latency: stopwatch.elapsed,
          serverName: info.$1,
          serverVersion: info.$2,
          serverId: info.$3,
          reason: '可连接',
        );
      }

      return JellyfinEndpointProbeResult(
        url: normalizedUrl,
        status: JellyfinEndpointStatus.httpError,
        statusCode: statusCode,
        latency: stopwatch.elapsed,
        reason: statusCode != null ? 'HTTP $statusCode' : '服务响应异常',
      );
    } on TimeoutException {
      stopwatch.stop();
      return JellyfinEndpointProbeResult(
        url: normalizedUrl,
        status: JellyfinEndpointStatus.timeout,
        latency: stopwatch.elapsed,
        reason: '超时',
      );
    } on DioException catch (e) {
      stopwatch.stop();
      if (timedOut) {
        return JellyfinEndpointProbeResult(
          url: normalizedUrl,
          status: JellyfinEndpointStatus.timeout,
          latency: stopwatch.elapsed,
          reason: '超时',
        );
      }
      return _classifyDioError(
        normalizedUrl,
        e,
        latency: stopwatch.elapsed,
      );
    } catch (e) {
      stopwatch.stop();
      if (timedOut) {
        return JellyfinEndpointProbeResult(
          url: normalizedUrl,
          status: JellyfinEndpointStatus.timeout,
          latency: stopwatch.elapsed,
          reason: '超时',
        );
      }
      return _classifyGenericError(
        normalizedUrl,
        e,
        latency: stopwatch.elapsed,
      );
    } finally {
      hardTimer.cancel();
      dio.close(force: true);
    }
  }

  static JellyfinEndpointProbeResult _classifyDioError(
    String url,
    DioException error, {
    required Duration latency,
  }) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return JellyfinEndpointProbeResult(
          url: url,
          status: JellyfinEndpointStatus.timeout,
          latency: latency,
          reason: '超时',
        );
      case DioExceptionType.badCertificate:
        return JellyfinEndpointProbeResult(
          url: url,
          status: JellyfinEndpointStatus.certificateError,
          latency: latency,
          reason: '证书错误',
        );
      case DioExceptionType.badResponse:
        final statusCode = error.response?.statusCode;
        return JellyfinEndpointProbeResult(
          url: url,
          status: JellyfinEndpointStatus.httpError,
          statusCode: statusCode,
          latency: latency,
          reason: statusCode != null ? 'HTTP $statusCode' : '服务异常',
        );
      case DioExceptionType.cancel:
        return JellyfinEndpointProbeResult(
          url: url,
          status: JellyfinEndpointStatus.unknownError,
          latency: latency,
          reason: '已取消',
        );
      case DioExceptionType.connectionError:
      case DioExceptionType.unknown:
        final inner = error.error;
        if (inner != null) {
          return _classifyGenericError(url, inner, latency: latency);
        }
        return _classifyFromText(
          url,
          error.message ?? '',
          latency: latency,
          fallbackStatus: JellyfinEndpointStatus.networkError,
          fallbackReason: '无法连接',
        );
    }
  }

  static JellyfinEndpointProbeResult _classifyGenericError(
    String url,
    Object error, {
    required Duration latency,
  }) {
    if (error is TimeoutException) {
      return JellyfinEndpointProbeResult(
        url: url,
        status: JellyfinEndpointStatus.timeout,
        latency: latency,
        reason: '超时',
      );
    }
    if (error is HandshakeException ||
        error is TlsException ||
        error is CertificateException) {
      return JellyfinEndpointProbeResult(
        url: url,
        status: JellyfinEndpointStatus.certificateError,
        latency: latency,
        reason: '证书错误',
      );
    }
    if (error is SocketException) {
      final code = error.osError?.errorCode;
      final combined =
          '${error.message} ${error.osError?.message ?? ''}'.toLowerCase();

      if (code == 111 ||
          code == 10061 ||
          code == 61 ||
          combined.contains('refused') ||
          combined.contains('拒绝')) {
        return JellyfinEndpointProbeResult(
          url: url,
          status: JellyfinEndpointStatus.connectionRefused,
          latency: latency,
          reason: '拒绝连接',
        );
      }

      if (code == 110 ||
          code == 10060 ||
          code == 60 ||
          combined.contains('timed out') ||
          combined.contains('timeout') ||
          combined.contains('超时')) {
        return JellyfinEndpointProbeResult(
          url: url,
          status: JellyfinEndpointStatus.timeout,
          latency: latency,
          reason: '超时',
        );
      }

      if (code == 11001 ||
          code == 11004 ||
          code == 7 ||
          combined.contains('failed host lookup') ||
          combined.contains('no address associated') ||
          combined.contains('name or service not known') ||
          combined.contains('不知道这样的主机')) {
        return JellyfinEndpointProbeResult(
          url: url,
          status: JellyfinEndpointStatus.dnsError,
          latency: latency,
          reason: '无法解析地址',
        );
      }

      return JellyfinEndpointProbeResult(
        url: url,
        status: JellyfinEndpointStatus.networkError,
        latency: latency,
        reason: '网络不可达',
      );
    }

    return _classifyFromText(
      url,
      error.toString(),
      latency: latency,
      fallbackStatus: JellyfinEndpointStatus.unknownError,
      fallbackReason: '连接失败',
    );
  }

  static JellyfinEndpointProbeResult _classifyFromText(
    String url,
    String rawText, {
    required Duration latency,
    required JellyfinEndpointStatus fallbackStatus,
    required String fallbackReason,
  }) {
    final lower = rawText.toLowerCase();
    if (lower.contains('certificate') ||
        lower.contains('handshake') ||
        lower.contains('tls') ||
        lower.contains('ssl') ||
        lower.contains('证书')) {
      return JellyfinEndpointProbeResult(
        url: url,
        status: JellyfinEndpointStatus.certificateError,
        latency: latency,
        reason: '证书错误',
      );
    }
    if (lower.contains('refused') || lower.contains('拒绝')) {
      return JellyfinEndpointProbeResult(
        url: url,
        status: JellyfinEndpointStatus.connectionRefused,
        latency: latency,
        reason: '拒绝连接',
      );
    }
    if (lower.contains('timed out') ||
        lower.contains('timeout') ||
        lower.contains('超时')) {
      return JellyfinEndpointProbeResult(
        url: url,
        status: JellyfinEndpointStatus.timeout,
        latency: latency,
        reason: '超时',
      );
    }
    if (lower.contains('failed host lookup') ||
        lower.contains('no address associated') ||
        lower.contains('name or service not known')) {
      return JellyfinEndpointProbeResult(
        url: url,
        status: JellyfinEndpointStatus.dnsError,
        latency: latency,
        reason: '无法解析地址',
      );
    }
    return JellyfinEndpointProbeResult(
      url: url,
      status: fallbackStatus,
      latency: latency,
      reason: fallbackReason,
    );
  }

  static (String?, String?, String?) _extractPublicServerInfo(Object? data) {
    Map<String, dynamic>? map;
    if (data is Map<String, dynamic>) {
      map = data;
    } else if (data is Map) {
      map = data.map((key, value) => MapEntry(key.toString(), value));
    } else if (data is String && data.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(data);
        if (decoded is Map<String, dynamic>) {
          map = decoded;
        } else if (decoded is Map) {
          map = decoded.map((key, value) => MapEntry(key.toString(), value));
        }
      } catch (_) {
        map = null;
      }
    }
    if (map == null) {
      return (null, null, null);
    }
    final rawName = map['ServerName'] ?? map['serverName'];
    final rawVersion = map['Version'] ?? map['version'];
    final rawId =
        map['Id'] ?? map['id'] ?? map['ServerId'] ?? map['serverId'];
    final name = rawName is String && rawName.trim().isNotEmpty
        ? rawName.trim()
        : null;
    final version = rawVersion is String && rawVersion.trim().isNotEmpty
        ? rawVersion.trim()
        : null;
    final serverId = rawId is String && rawId.trim().isNotEmpty
        ? rawId.trim()
        : null;
    return (name, version, serverId);
  }
}
