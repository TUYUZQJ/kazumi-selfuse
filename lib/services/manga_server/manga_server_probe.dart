import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:kazumi/modules/manga_server/manga_server_models.dart';
import 'package:kazumi/services/manga_server/manga_server_exception.dart';
import 'package:kazumi/services/manga_server/manga_server_network_utils.dart';
import 'package:kazumi/services/network/service_host.dart';

const Duration mangaServerProbeTimeout = Duration(seconds: 2);

/// 判断在「局域网优先」策略下是否允许直接复用缓存地址。
///
/// - 缓存为空：不复用（`false`）。
/// - 缓存本身为局域网地址：直接复用（`true`）。
/// - 缓存为 Tailscale / 公网地址：仅当候选列表中不存在局域网地址时才复用，
///   防止切回局域网后仍长期粘滞在远程地址上。
bool shouldPreferCachedMangaServerUrl(
  String? cachedUrl,
  Iterable<String> candidates,
) {
  final trimmed = (cachedUrl ?? '').trim();
  if (trimmed.isEmpty) {
    return false;
  }
  final normalized = normalizeMangaServerBaseUrl(trimmed) ?? trimmed;
  if (classifyServiceHost(normalized) == ServiceHostType.lan) {
    return true;
  }
  return !candidates.any((url) {
    final clean = normalizeMangaServerBaseUrl(url) ?? url.trim();
    if (clean.isEmpty) return false;
    return classifyServiceHost(clean) == ServiceHostType.lan;
  });
}

enum MangaServerEndpointStatus {
  reachable,
  timeout,
  connectionRefused,
  certificateError,
  dnsError,
  networkError,
  httpError,
  invalidUrl,
  unknownError,
}

class MangaServerEndpointProbeResult {
  const MangaServerEndpointProbeResult({
    required this.url,
    required this.status,
    required this.reason,
    this.statusCode,
    this.latency,
  });

  final String url;
  final MangaServerEndpointStatus status;
  final String reason;
  final int? statusCode;
  final Duration? latency;

  bool get isReachable => status == MangaServerEndpointStatus.reachable;

  String get statusLabel {
    switch (status) {
      case MangaServerEndpointStatus.reachable:
        return '可连接';
      case MangaServerEndpointStatus.timeout:
        return '超时';
      case MangaServerEndpointStatus.connectionRefused:
        return '拒绝连接';
      case MangaServerEndpointStatus.certificateError:
        return '证书错误';
      case MangaServerEndpointStatus.dnsError:
        return '无法解析地址';
      case MangaServerEndpointStatus.networkError:
        return '网络不可达';
      case MangaServerEndpointStatus.httpError:
        return statusCode != null ? 'HTTP $statusCode' : '服务异常';
      case MangaServerEndpointStatus.invalidUrl:
        return '地址无效';
      case MangaServerEndpointStatus.unknownError:
        return '连接失败';
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MangaServerEndpointProbeResult &&
        other.url == url &&
        other.status == status &&
        other.reason == reason &&
        other.statusCode == statusCode &&
        other.latency == latency;
  }

  @override
  int get hashCode => Object.hash(url, status, reason, statusCode, latency);

  @override
  String toString() =>
      'MangaServerEndpointProbeResult(url: $url, status: ${status.name}, '
      'reason: $reason, statusCode: $statusCode, '
      'latencyMs: ${latency?.inMilliseconds})';
}

class MangaServerProbeReport {
  const MangaServerProbeReport({
    required this.results,
    required this.selectedUrl,
    this.usedCachedUrl = false,
  });

  final List<MangaServerEndpointProbeResult> results;
  final String? selectedUrl;
  final bool usedCachedUrl;

  bool get hasReachable => selectedUrl != null && selectedUrl!.isNotEmpty;

  MangaServerEndpointProbeResult? resultFor(String rawUrl) {
    final normalized = normalizeMangaServerBaseUrl(rawUrl) ?? rawUrl.trim();
    if (normalized.isEmpty) return null;
    for (final result in results) {
      if (result.url == normalized) {
        return result;
      }
    }
    return null;
  }

  MangaServerErrorKind toErrorKind() {
    if (results.isEmpty) {
      return MangaServerErrorKind.unconfigured;
    }
    if (results.every((r) => r.status == MangaServerEndpointStatus.invalidUrl)) {
      return MangaServerErrorKind.invalidUrl;
    }
    if (results.any(
      (r) => r.status == MangaServerEndpointStatus.certificateError,
    )) {
      return MangaServerErrorKind.tlsCertificate;
    }
    if (results.every((r) => r.status == MangaServerEndpointStatus.timeout)) {
      return MangaServerErrorKind.timeout;
    }
    if (results.any(
      (r) =>
          r.status == MangaServerEndpointStatus.networkError ||
          r.status == MangaServerEndpointStatus.connectionRefused ||
          r.status == MangaServerEndpointStatus.dnsError,
    )) {
      return MangaServerErrorKind.network;
    }
    if (results.any((r) => r.status == MangaServerEndpointStatus.timeout)) {
      return MangaServerErrorKind.timeout;
    }
    return MangaServerErrorKind.network;
  }

  String formatFailureMessage({
    required MangaServerType serverType,
    bool allowInsecureTls = false,
    Duration timeout = mangaServerProbeTimeout,
  }) {
    if (results.isEmpty) {
      return '尚未配置有效的 ${serverType.displayName} 服务器地址';
    }
    final timeoutSec = timeout.inMilliseconds % 1000 == 0
        ? '${timeout.inSeconds}'
        : (timeout.inMilliseconds / 1000).toStringAsFixed(1);
    final header = results.length > 1
        ? '所有候选地址均无法连接（探测超时 $timeoutSec 秒）：'
        : '无法连接到 ${serverType.displayName} 服务器（探测超时 $timeoutSec 秒）：';
    final buffer = StringBuffer(header);
    for (final result in results) {
      final detail = result.reason.trim().isNotEmpty
          ? result.reason.trim()
          : result.statusLabel;
      buffer.write('\n• ${result.url}：$detail');
    }
    final hasCertErr = results.any(
      (r) => r.status == MangaServerEndpointStatus.certificateError,
    );
    if (hasCertErr && !allowInsecureTls) {
      buffer.write('\n提示：如服务器使用自签证书，请开启「允许不安全 TLS」后重试。');
    }
    return buffer.toString();
  }
}

typedef MangaServerSingleProbeCallback =
    Future<MangaServerEndpointProbeResult> Function(
      String url, {
      required MangaServerType serverType,
      required bool allowInsecureTls,
      required Duration timeout,
      CancelToken? cancelToken,
    });

/// Multi-address concurrent endpoint prober mirroring Kazumi's Jellyfin prober
/// rules:
/// - 2-second default per-address timeout.
/// - Cache-first fast path when `useCacheFirst` is enabled.
/// - Priority-preserving concurrent probe with automatic cancellation of lower-
///   priority candidates once a higher-priority endpoint succeeds.
/// - Full parallel probe mode (`waitForAll: true`) for settings diagnostics.
/// - Supports per-server `allowInsecureTls` for self-signed HTTPS certificates.
class MangaServerEndpointProber {
  MangaServerEndpointProber({MangaServerSingleProbeCallback? probeOverride})
      : _probeOverride = probeOverride;

  final MangaServerSingleProbeCallback? _probeOverride;

  Future<MangaServerEndpointProbeResult> probeUrl(
    String rawUrl, {
    required MangaServerType serverType,
    bool allowInsecureTls = false,
    Duration timeout = mangaServerProbeTimeout,
    CancelToken? cancelToken,
  }) async {
    final trimmed = rawUrl.trim();
    final normalized = normalizeMangaServerBaseUrl(trimmed);
    if (normalized == null) {
      return MangaServerEndpointProbeResult(
        url: trimmed,
        status: MangaServerEndpointStatus.invalidUrl,
        reason: '地址格式无效',
      );
    }

    if (_probeOverride != null) {
      return _probeOverride(
        normalized,
        serverType: serverType,
        allowInsecureTls: allowInsecureTls,
        timeout: timeout,
        cancelToken: cancelToken,
      );
    }

    return _probeHttpEndpoint(
      normalized,
      serverType: serverType,
      allowInsecureTls: allowInsecureTls,
      timeout: timeout,
      cancelToken: cancelToken,
    );
  }

  Future<MangaServerProbeReport> probeCandidates(
    Iterable<String> rawCandidates, {
    required MangaServerType serverType,
    bool allowInsecureTls = false,
    String? preferredCachedUrl,
    bool useCacheFirst = true,
    bool preferLanOverRemoteCache = false,
    bool waitForAll = false,
    Duration timeout = mangaServerProbeTimeout,
  }) async {
    final candidates = normalizeMangaServerUrls(
      rawCandidates,
      keepInvalid: true,
    );
    if (candidates.isEmpty) {
      return const MangaServerProbeReport(
        results: <MangaServerEndpointProbeResult>[],
        selectedUrl: null,
      );
    }

    if (waitForAll) {
      final results = await Future.wait<MangaServerEndpointProbeResult>(
        candidates.map(
          (url) => probeUrl(
            url,
            serverType: serverType,
            allowInsecureTls: allowInsecureTls,
            timeout: timeout,
          ),
        ),
      );
      String? selected;
      for (final result in results) {
        if (result.isReachable) {
          selected = result.url;
          break;
        }
      }
      return MangaServerProbeReport(
        results: List<MangaServerEndpointProbeResult>.unmodifiable(results),
        selectedUrl: selected,
        usedCachedUrl: false,
      );
    }

    final settled = List<MangaServerEndpointProbeResult?>.filled(
      candidates.length,
      null,
    );

    final allowCacheFastPath =
        useCacheFirst &&
        preferredCachedUrl != null &&
        (!preferLanOverRemoteCache ||
            shouldPreferCachedMangaServerUrl(preferredCachedUrl, candidates));
    if (allowCacheFastPath) {
      final normalizedCached = normalizeMangaServerBaseUrl(preferredCachedUrl);
      if (normalizedCached != null) {
        final cachedIndex = candidates.indexOf(normalizedCached);
        if (cachedIndex != -1) {
          final cachedResult = await probeUrl(
            normalizedCached,
            serverType: serverType,
            allowInsecureTls: allowInsecureTls,
            timeout: timeout,
          );
          if (cachedResult.isReachable) {
            return MangaServerProbeReport(
              results: List<MangaServerEndpointProbeResult>.unmodifiable(
                <MangaServerEndpointProbeResult>[cachedResult],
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
      return MangaServerProbeReport(
        results: List<MangaServerEndpointProbeResult>.unmodifiable(
          settled.whereType<MangaServerEndpointProbeResult>(),
        ),
        selectedUrl: null,
        usedCachedUrl: false,
      );
    }

    final completer = Completer<MangaServerProbeReport>();
    final tokens = <int, CancelToken>{};

    void cancelRemaining() {
      for (final token in tokens.values) {
        if (!token.isCancelled) {
          token.cancel('higher_priority_selected');
        }
      }
    }

    void evaluate() {
      if (completer.isCompleted) return;
      for (var i = 0; i < settled.length; i++) {
        final result = settled[i];
        if (result == null) {
          return;
        }
        if (result.isReachable) {
          cancelRemaining();
          completer.complete(
            MangaServerProbeReport(
              results: List<MangaServerEndpointProbeResult>.unmodifiable(
                settled.whereType<MangaServerEndpointProbeResult>(),
              ),
              selectedUrl: result.url,
              usedCachedUrl: false,
            ),
          );
          return;
        }
      }
      completer.complete(
        MangaServerProbeReport(
          results: List<MangaServerEndpointProbeResult>.unmodifiable(
            settled.whereType<MangaServerEndpointProbeResult>(),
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
        probeUrl(
          candidates[index],
          serverType: serverType,
          allowInsecureTls: allowInsecureTls,
          timeout: timeout,
          cancelToken: token,
        ).then(
          (result) {
            settled[index] = result;
            evaluate();
          },
          onError: (Object error, StackTrace _) {
            settled[index] = MangaServerEndpointProbeResult(
              url: candidates[index],
              status: MangaServerEndpointStatus.unknownError,
              reason: '连接失败',
            );
            evaluate();
          },
        ),
      );
    }

    return completer.future;
  }

  /// Probe path tailored to [serverType]:
  /// - Komga: `/api/v1/libraries` (returns `200` when authenticated or `401`
  ///   when unauthenticated — both confirm an active Komga endpoint).
  /// - Kavita: `/api/Library/libraries` (returns `200` when authenticated or
  ///   `401` when unauthenticated — both confirm an active Kavita endpoint).
  static String probePathFor(MangaServerType serverType) {
    return switch (serverType) {
      MangaServerType.komga => '/api/v1/libraries',
      MangaServerType.kavita => '/api/Library/libraries',
    };
  }

  Future<MangaServerEndpointProbeResult> _probeHttpEndpoint(
    String normalizedUrl, {
    required MangaServerType serverType,
    required bool allowInsecureTls,
    required Duration timeout,
    CancelToken? cancelToken,
  }) async {
    final probeUrlString = joinMangaServerUrl(
      normalizedUrl,
      probePathFor(serverType),
    );
    final uri = Uri.parse(probeUrlString);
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
        connectTimeout: timeout,
        receiveTimeout: timeout,
        sendTimeout: timeout,
        headers: const <String, dynamic>{'Accept': 'application/json'},
        responseType: ResponseType.plain,
        validateStatus: (_) => true,
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () => createMangaServerHttpClient(
        uri,
        allowInsecureTls: allowInsecureTls,
        connectionTimeout: timeout,
      ),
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
          .get<dynamic>(probeUrlString, cancelToken: internalToken)
          .timeout(timeout);
      stopwatch.stop();

      final statusCode = response.statusCode;
      // 200 (OK) or 401/403 (auth challenge from active API route) confirms
      // that the server endpoint is alive and TLS handshake succeeded.
      if (statusCode == 200 || statusCode == 401 || statusCode == 403) {
        return MangaServerEndpointProbeResult(
          url: normalizedUrl,
          status: MangaServerEndpointStatus.reachable,
          statusCode: statusCode,
          latency: stopwatch.elapsed,
          reason: '可连接',
        );
      }

      return MangaServerEndpointProbeResult(
        url: normalizedUrl,
        status: MangaServerEndpointStatus.httpError,
        statusCode: statusCode,
        latency: stopwatch.elapsed,
        reason: statusCode != null ? 'HTTP $statusCode' : '服务响应异常',
      );
    } on TimeoutException {
      stopwatch.stop();
      return MangaServerEndpointProbeResult(
        url: normalizedUrl,
        status: MangaServerEndpointStatus.timeout,
        latency: stopwatch.elapsed,
        reason: '超时',
      );
    } on DioException catch (e) {
      stopwatch.stop();
      if (timedOut) {
        return MangaServerEndpointProbeResult(
          url: normalizedUrl,
          status: MangaServerEndpointStatus.timeout,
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
        return MangaServerEndpointProbeResult(
          url: normalizedUrl,
          status: MangaServerEndpointStatus.timeout,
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

  static MangaServerEndpointProbeResult _classifyDioError(
    String url,
    DioException error, {
    required Duration latency,
  }) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return MangaServerEndpointProbeResult(
          url: url,
          status: MangaServerEndpointStatus.timeout,
          latency: latency,
          reason: '超时',
        );
      case DioExceptionType.badCertificate:
        return MangaServerEndpointProbeResult(
          url: url,
          status: MangaServerEndpointStatus.certificateError,
          latency: latency,
          reason: '证书错误',
        );
      case DioExceptionType.badResponse:
        final statusCode = error.response?.statusCode;
        return MangaServerEndpointProbeResult(
          url: url,
          status: MangaServerEndpointStatus.httpError,
          statusCode: statusCode,
          latency: latency,
          reason: statusCode != null ? 'HTTP $statusCode' : '服务异常',
        );
      case DioExceptionType.cancel:
        return MangaServerEndpointProbeResult(
          url: url,
          status: MangaServerEndpointStatus.unknownError,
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
          fallbackStatus: MangaServerEndpointStatus.networkError,
          fallbackReason: '无法连接',
        );
    }
  }

  static MangaServerEndpointProbeResult _classifyGenericError(
    String url,
    Object error, {
    required Duration latency,
  }) {
    if (error is TimeoutException) {
      return MangaServerEndpointProbeResult(
        url: url,
        status: MangaServerEndpointStatus.timeout,
        latency: latency,
        reason: '超时',
      );
    }
    if (error is HandshakeException ||
        error is TlsException ||
        error is CertificateException) {
      return MangaServerEndpointProbeResult(
        url: url,
        status: MangaServerEndpointStatus.certificateError,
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
        return MangaServerEndpointProbeResult(
          url: url,
          status: MangaServerEndpointStatus.connectionRefused,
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
        return MangaServerEndpointProbeResult(
          url: url,
          status: MangaServerEndpointStatus.timeout,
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
        return MangaServerEndpointProbeResult(
          url: url,
          status: MangaServerEndpointStatus.dnsError,
          latency: latency,
          reason: '无法解析地址',
        );
      }

      return MangaServerEndpointProbeResult(
        url: url,
        status: MangaServerEndpointStatus.networkError,
        latency: latency,
        reason: '网络不可达',
      );
    }

    return _classifyFromText(
      url,
      error.toString(),
      latency: latency,
      fallbackStatus: MangaServerEndpointStatus.unknownError,
      fallbackReason: '连接失败',
    );
  }

  static MangaServerEndpointProbeResult _classifyFromText(
    String url,
    String rawText, {
    required Duration latency,
    required MangaServerEndpointStatus fallbackStatus,
    required String fallbackReason,
  }) {
    final lower = rawText.toLowerCase();
    if (lower.contains('certificate') ||
        lower.contains('handshake') ||
        lower.contains('tls') ||
        lower.contains('ssl') ||
        lower.contains('证书')) {
      return MangaServerEndpointProbeResult(
        url: url,
        status: MangaServerEndpointStatus.certificateError,
        latency: latency,
        reason: '证书错误',
      );
    }
    if (lower.contains('refused') || lower.contains('拒绝')) {
      return MangaServerEndpointProbeResult(
        url: url,
        status: MangaServerEndpointStatus.connectionRefused,
        latency: latency,
        reason: '拒绝连接',
      );
    }
    if (lower.contains('timed out') ||
        lower.contains('timeout') ||
        lower.contains('超时')) {
      return MangaServerEndpointProbeResult(
        url: url,
        status: MangaServerEndpointStatus.timeout,
        latency: latency,
        reason: '超时',
      );
    }
    if (lower.contains('failed host lookup') ||
        lower.contains('no address associated') ||
        lower.contains('name or service not known')) {
      return MangaServerEndpointProbeResult(
        url: url,
        status: MangaServerEndpointStatus.dnsError,
        latency: latency,
        reason: '无法解析地址',
      );
    }
    return MangaServerEndpointProbeResult(
      url: url,
      status: fallbackStatus,
      latency: latency,
      reason: fallbackReason,
    );
  }
}
