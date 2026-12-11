import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/update/update_http_client.dart';
import 'package:kazumi/services/update/update_manifest.dart';
import 'package:kazumi/utils/version.dart';

const String defaultUpdateManifestFileName = 'update.json';
const Duration defaultUpdateProbeTimeout = Duration(seconds: 10);
const Duration updateProbeRetryDelay = Duration(milliseconds: 800);
const int defaultMaxReachableUpdateSources = 3;
const int _maxManifestResponseBytes = 512 * 1024;

final RegExp _invalidSourceUrlChars = RegExp(r'[\s\x00-\x1F\x7F]');

/// Normalizes a user-configured self-hosted update source URL.
///
/// Accepts `http` / `https` URLs with a valid authority and host, without
/// embedded whitespace or fragments. Paths ending in `.json` (case-insensitive)
/// are preserved as-is; all other paths have trailing `/` characters stripped.
String? normalizeUpdateSourceUrl(String rawUrl) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty || _invalidSourceUrlChars.hasMatch(trimmed)) {
    return null;
  }

  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      !uri.hasScheme ||
      !uri.hasAuthority ||
      uri.host.trim().isEmpty ||
      uri.hasFragment) {
    return null;
  }

  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') {
    return null;
  }

  if (uri.hasPort && (uri.port <= 0 || uri.port > 65535)) {
    return null;
  }

  var path = uri.path;
  if (!path.toLowerCase().endsWith('.json')) {
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
  }

  final normalized = uri.replace(path: path).toString();
  return normalized.isEmpty ? null : normalized;
}

/// 判断更新源地址是否指向 GitHub（含直连与代理前缀封装的仓库/raw/Release 地址）。
bool isGitHubUpdateSourceUrl(String rawUrl) {
  final trimmed = rawUrl.trim().toLowerCase();
  if (trimmed.isEmpty) {
    return false;
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme) {
    return false;
  }
  final host = uri.host.toLowerCase();
  if (host == 'github.com' ||
      host == 'www.github.com' ||
      host == 'raw.githubusercontent.com' ||
      host == 'objects.githubusercontent.com' ||
      host == 'release-assets.githubusercontent.com') {
    return true;
  }
  return trimmed.contains('://github.com/') ||
      trimmed.contains('://raw.githubusercontent.com/');
}

/// 将用户填写的 GitHub 仓库网页地址（仓库根、`blob`、`raw`、`tree`）转换为对应的 raw 清单地址。
///
/// 例如：
/// - `https://github.com/owner/repo` → `https://raw.githubusercontent.com/owner/repo/main/update.json`
/// - `https://github.com/owner/repo/blob/main/update.json?raw=true` → `https://raw.githubusercontent.com/owner/repo/main/update.json`
/// - `https://github.com/owner/repo/raw/main/update.json` → `https://raw.githubusercontent.com/owner/repo/main/update.json`
/// - `https://github.com/owner/repo/tree/main/dist` → `https://raw.githubusercontent.com/owner/repo/main/dist/update.json`
///
/// Release 下载路径（`/releases/...`）保持原样，不改写为 raw。
Uri? _tryConvertGitHubRepoPageToRawManifestUri(String normalizedSourceUrl) {
  final queryIndex = normalizedSourceUrl.indexOf('?');
  final withoutQuery = queryIndex == -1
      ? normalizedSourceUrl
      : normalizedSourceUrl.substring(0, queryIndex);

  final match = RegExp(
    r'^(https?://[^/]+/)?https?://(?:www\.)?github\.com/([^/]+)/([^/]+)(/.*)?$',
    caseSensitive: false,
  ).firstMatch(withoutQuery);
  if (match == null) {
    return null;
  }

  final proxyPrefix = match.group(1) ?? '';
  final owner = match.group(2) ?? '';
  final repoRaw = match.group(3) ?? '';
  final repo = repoRaw.toLowerCase().endsWith('.git')
      ? repoRaw.substring(0, repoRaw.length - 4)
      : repoRaw;
  final tail = match.group(4) ?? '';
  if (owner.isEmpty || repo.isEmpty) {
    return null;
  }

  final segments = tail
      .split('/')
      .where((segment) => segment.isNotEmpty)
      .toList(growable: false);

  if (segments.isEmpty) {
    return Uri.tryParse(
      '${proxyPrefix}https://raw.githubusercontent.com/$owner/$repo/main/$defaultUpdateManifestFileName',
    );
  }

  final head = segments.first.toLowerCase();
  if (head == 'releases') {
    return null;
  }
  if ((head == 'blob' || head == 'raw') && segments.length >= 3) {
    final rest = segments.sublist(1).join('/');
    final targetPath = rest.toLowerCase().endsWith('.json')
        ? rest
        : '$rest/$defaultUpdateManifestFileName';
    return Uri.tryParse(
      '${proxyPrefix}https://raw.githubusercontent.com/$owner/$repo/$targetPath',
    );
  }
  if (head == 'tree' && segments.length >= 2) {
    final rest = segments.sublist(1).join('/');
    final targetPath = rest.toLowerCase().endsWith('.json')
        ? rest
        : '$rest/$defaultUpdateManifestFileName';
    return Uri.tryParse(
      '${proxyPrefix}https://raw.githubusercontent.com/$owner/$repo/$targetPath',
    );
  }
  return null;
}

/// Resolves the concrete `update.json` manifest URI from a source URL.
///
/// If [normalizedSourceUrl] already points to a `.json` path (case-insensitive),
/// it is returned directly; GitHub 仓库网页地址会自动转为对应的 raw 清单地址；
/// otherwise `/update.json` is appended cleanly onto the base path.
Uri resolveManifestUri(String normalizedSourceUrl) {
  final normalized = normalizeUpdateSourceUrl(normalizedSourceUrl);
  if (normalized == null) {
    throw FormatException('无效的更新源地址', normalizedSourceUrl);
  }
  final githubRawUri = _tryConvertGitHubRepoPageToRawManifestUri(normalized);
  if (githubRawUri != null) {
    return githubRawUri;
  }
  final uri = Uri.parse(normalized);
  if (uri.path.toLowerCase().endsWith('.json')) {
    return uri;
  }
  final basePath = uri.path;
  final manifestPath = basePath.isEmpty
      ? '/$defaultUpdateManifestFileName'
      : '$basePath/$defaultUpdateManifestFileName';
  return uri.replace(path: manifestPath);
}

/// Normalizes and deduplicates update source URLs while preserving priority
/// order.
List<String> normalizeUpdateSourceUrls(
  Iterable<String> rawUrls, {
  bool keepInvalid = false,
}) {
  final result = <String>[];
  final seen = <String>{};
  for (final raw in rawUrls) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      continue;
    }
    final normalized = normalizeUpdateSourceUrl(trimmed);
    final candidate = normalized ?? (keepInvalid ? trimmed : null);
    if (candidate == null || candidate.isEmpty) {
      continue;
    }
    if (seen.add(candidate)) {
      result.add(candidate);
    }
  }
  return List<String>.unmodifiable(result);
}

/// Decodes a persisted update source URL list from JSON (falling back to
/// newline/comma splitting) while deduplicating in priority order.
List<String> parseStoredUpdateSourceUrls(String rawStored) {
  final trimmed = rawStored.trim();
  if (trimmed.isEmpty) {
    return const <String>[];
  }

  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is List) {
      return normalizeUpdateSourceUrls(
        decoded.whereType<String>(),
        keepInvalid: true,
      );
    }
    if (decoded is String && decoded.trim().isNotEmpty) {
      return normalizeUpdateSourceUrls(<String>[decoded], keepInvalid: true);
    }
    return const <String>[];
  } catch (_) {
    final split = trimmed.split(RegExp(r'[\r\n,]+'));
    return normalizeUpdateSourceUrls(split, keepInvalid: true);
  }
}

/// JSON-encodes normalized non-empty update source URLs (returns `''` when
/// empty).
String encodeUpdateSourceUrls(Iterable<String> urls) {
  final normalized = normalizeUpdateSourceUrls(urls);
  if (normalized.isEmpty) {
    return '';
  }
  return jsonEncode(normalized);
}

/// 将用户配置的更新源与共享服务主机派生候选合并、去重并按优先级排序。
///
/// - 若共享服务主机注册表中无启用主机，或 [customUrls] 中无有效的自建更新源模板
///   （例如列表为空或仅配置了 GitHub 源），原样返回规范化后的自定义列表，保持向后兼容。
/// - 启用共享主机时按「局域网 → Tailscale → 公网」排序，GitHub 更新源固定置于末尾。
List<String> resolveUpdateSourceCandidatesWithHosts(
  Iterable<String> customUrls, {
  ServiceHostRegistry? registry,
}) {
  final normalizedCustom = normalizeUpdateSourceUrls(
    customUrls,
    keepInvalid: true,
  );
  final effectiveRegistry = registry ?? ServiceHostRegistry.instance;
  final enabledHosts = effectiveRegistry.enabledHosts;
  if (enabledHosts.isEmpty) {
    return normalizedCustom;
  }
  final spec = ServiceEndpointSpec.extractFromUrls(
    normalizedCustom,
    exclude: (url) =>
        normalizeUpdateSourceUrl(url) == null || isGitHubUpdateSourceUrl(url),
  );
  if (spec == null) {
    return normalizedCustom;
  }
  return mergeServiceCandidateUrls(
    customUrls: normalizedCustom,
    hosts: enabledHosts,
    spec: spec,
    normalizeUrl: normalizeUpdateSourceUrl,
    keepCustomAtEnd: isGitHubUpdateSourceUrl,
  );
}

/// 根据共享服务主机与 [customUrls] 中的自建更新源模板，派生有序候选地址列表（供设置页预览）。
///
/// 按「局域网 → Tailscale → 公网」排序并去重，同时排除已存在于自定义列表中的地址；
/// 无启用主机或无自建模板时返回空列表。
List<String> deriveUpdateSourceUrlsFromHosts(
  Iterable<String> customUrls, {
  ServiceHostRegistry? registry,
}) {
  final normalizedCustom = normalizeUpdateSourceUrls(
    customUrls,
    keepInvalid: true,
  );
  final effectiveRegistry = registry ?? ServiceHostRegistry.instance;
  final enabledHosts = effectiveRegistry.enabledHosts;
  if (enabledHosts.isEmpty) {
    return const <String>[];
  }
  final spec = ServiceEndpointSpec.extractFromUrls(
    normalizedCustom,
    exclude: (url) =>
        normalizeUpdateSourceUrl(url) == null || isGitHubUpdateSourceUrl(url),
  );
  if (spec == null) {
    return const <String>[];
  }
  final customSet = normalizedCustom.toSet();
  final sortedHosts = sortServiceHosts(enabledHosts);
  final derived = <String>[];
  final seen = <String>{};
  for (final host in sortedHosts) {
    final rawDerived = deriveServiceUrl(
      host: host.host,
      port: spec.port,
      path: spec.path,
      defaultScheme: spec.scheme,
    );
    if (rawDerived == null) {
      continue;
    }
    final normalized = normalizeUpdateSourceUrl(rawDerived);
    if (normalized == null ||
        normalized.isEmpty ||
        customSet.contains(normalized)) {
      continue;
    }
    if (seen.add(normalized)) {
      derived.add(normalized);
    }
  }
  return List<String>.unmodifiable(derived);
}

enum UpdateSourceProbeStatus {
  reachable,
  timeout,
  connectionRefused,
  dnsError,
  networkError,
  certificateError,
  httpError,
  invalidManifest,
  invalidUrl,
  unknownError,
}

class UpdateSourceProbeResult {
  const UpdateSourceProbeResult({
    required this.sourceUrl,
    required this.manifestUrl,
    required this.status,
    required this.reason,
    this.statusCode,
    this.latency,
    this.manifest,
    this.invalidField,
    this.attempts = 1,
  });

  final String sourceUrl;
  final String manifestUrl;
  final UpdateSourceProbeStatus status;
  final String reason;
  final int? statusCode;
  final Duration? latency;
  final UpdateManifest? manifest;
  final int attempts;

  /// 当 `status == invalidManifest` 时记录出错字段名（例如 `apkUrl`）。
  final String? invalidField;

  bool get isReachable =>
      status == UpdateSourceProbeStatus.reachable && manifest != null;

  UpdateSourceProbeResult _afterRetry(Duration elapsed) =>
      UpdateSourceProbeResult(
        sourceUrl: sourceUrl,
        manifestUrl: manifestUrl,
        status: status,
        reason: reason,
        statusCode: statusCode,
        latency: elapsed,
        manifest: manifest,
        invalidField: invalidField,
        attempts: 2,
      );

  String get statusLabel {
    switch (status) {
      case UpdateSourceProbeStatus.reachable:
        return '可连接';
      case UpdateSourceProbeStatus.timeout:
        return '超时';
      case UpdateSourceProbeStatus.connectionRefused:
        return '拒绝连接';
      case UpdateSourceProbeStatus.dnsError:
        return 'DNS 解析失败';
      case UpdateSourceProbeStatus.networkError:
        return '网络不可达';
      case UpdateSourceProbeStatus.certificateError:
        return 'TLS 连接失败';
      case UpdateSourceProbeStatus.httpError:
        return statusCode != null ? 'HTTP $statusCode' : '服务异常';
      case UpdateSourceProbeStatus.invalidManifest:
        return '清单无效';
      case UpdateSourceProbeStatus.invalidUrl:
        return '地址无效';
      case UpdateSourceProbeStatus.unknownError:
        return '连接失败';
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is UpdateSourceProbeResult &&
        other.sourceUrl == sourceUrl &&
        other.manifestUrl == manifestUrl &&
        other.status == status &&
        other.reason == reason &&
        other.statusCode == statusCode &&
        other.latency == latency &&
        other.manifest == manifest &&
        other.invalidField == invalidField &&
        other.attempts == attempts;
  }

  @override
  int get hashCode => Object.hash(
    sourceUrl,
    manifestUrl,
    status,
    reason,
    statusCode,
    latency,
    manifest,
    invalidField,
    attempts,
  );

  @override
  String toString() {
    return 'UpdateSourceProbeResult(sourceUrl: $sourceUrl, '
        'manifestUrl: $manifestUrl, status: ${status.name}, '
        'reason: $reason, statusCode: $statusCode, '
        'latencyMs: ${latency?.inMilliseconds})';
  }
}

class UpdateSourceProbeReport {
  const UpdateSourceProbeReport({
    required this.results,
    required this.selectedResult,
  });

  final List<UpdateSourceProbeResult> results;
  final UpdateSourceProbeResult? selectedResult;

  bool get hasMatch => selectedResult != null;

  UpdateSourceProbeResult? resultFor(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final normalized = normalizeUpdateSourceUrl(trimmed);
    for (final result in results) {
      if (result.sourceUrl == trimmed ||
          (normalized != null && result.sourceUrl == normalized)) {
        return result;
      }
    }
    return null;
  }

  String formatFailureMessage() {
    if (results.isEmpty) {
      return '尚未配置有效的更新源地址';
    }
    final header =
        results.length > 1 ? '所有更新源均无法连接：' : '无法连接到更新源：';
    final buffer = StringBuffer(header);
    for (final result in results) {
      final detail = result.reason.trim().isNotEmpty
          ? result.reason.trim()
          : result.statusLabel;
      buffer.write('\n• ${result.sourceUrl}：$detail');
    }
    return buffer.toString();
  }
}

typedef UpdateSingleSourceProbeCallback = Future<UpdateSourceProbeResult>
    Function(
  String sourceUrl, {
  required Duration timeout,
  CancelToken? cancelToken,
});

class UpdateSourceProber {
  UpdateSourceProber({
    UpdateSingleSourceProbeCallback? probeOverride,
    HttpClient Function(Uri uri)? httpClientFactory,
  })  : _probeOverride = probeOverride,
        _httpClientFactory = httpClientFactory;

  final UpdateSingleSourceProbeCallback? _probeOverride;
  final HttpClient Function(Uri uri)? _httpClientFactory;
  final _clients = <bool, HttpClient>{};
  (bool, bool, String)? _proxySettings;

  /// 网络或代理切换后放弃旧连接池，允许已经发出的请求收尾。
  void closeIdleConnections() {
    for (final client in _clients.values) {
      client.close();
    }
    _clients.clear();
  }

  HttpClient _pooledClient(Uri uri) {
    final proxySettings = (
      GStorage.isSettingReady,
      GStorage.tryGetSetting(SettingsKeys.proxyEnable),
      GStorage.tryGetSetting(SettingsKeys.proxyUrl),
    );
    if (_proxySettings != proxySettings) {
      closeIdleConnections();
      _proxySettings = proxySettings;
    }
    return _clients.putIfAbsent(
      shouldBypassUpdateProxy(uri),
      () => createUpdateHttpClient(
        uri,
        connectionTimeout: defaultUpdateProbeTimeout,
      )..idleTimeout = const Duration(seconds: 45),
    );
  }

  Future<UpdateSourceProbeResult> probeUrl(
    String rawUrl, {
    Duration timeout = defaultUpdateProbeTimeout,
    CancelToken? cancelToken,
  }) async {
    final trimmed = rawUrl.trim();
    final normalized = normalizeUpdateSourceUrl(trimmed);
    if (normalized == null) {
      return UpdateSourceProbeResult(
        sourceUrl: trimmed,
        manifestUrl: '',
        status: UpdateSourceProbeStatus.invalidUrl,
        reason: '地址格式无效',
      );
    }

    Future<UpdateSourceProbeResult> attempt() =>
        (_probeOverride ?? _probeHttpManifest)(
          normalized,
          timeout: timeout,
          cancelToken: cancelToken,
        );

    final stopwatch = Stopwatch()..start();
    final first = await attempt();
    if (first.status != UpdateSourceProbeStatus.timeout ||
        cancelToken?.isCancelled == true) {
      return first;
    }

    await Future<void>.delayed(updateProbeRetryDelay);
    if (cancelToken?.isCancelled == true) {
      return first;
    }
    final second = await attempt();
    return second._afterRetry(stopwatch.elapsed);
  }

  /// 比较两个可达更新源的结果，返回版本更高的那一个；
  /// 版本完全相同时保留先出现的更高优先级源（例如局域网/自建优先于公网/GitHub）。
  static UpdateSourceProbeResult? _pickBetterReachableResult(
    UpdateSourceProbeResult? currentBest,
    UpdateSourceProbeResult candidate,
  ) {
    if (!candidate.isReachable || candidate.manifest == null) {
      return currentBest;
    }
    if (currentBest == null || currentBest.manifest == null) {
      return candidate;
    }
    final bestManifest = currentBest.manifest!;
    final candManifest = candidate.manifest!;
    if (candManifest.buildNumber != bestManifest.buildNumber) {
      return candManifest.buildNumber > bestManifest.buildNumber
          ? candidate
          : currentBest;
    }
    final versionCompare =
        candManifest.appVersion.compareTo(bestManifest.appVersion);
    if (versionCompare > 0) {
      return candidate;
    }
    // 同等版本时保持原有优先级语义（先出现的源胜出）。
    return currentBest;
  }

  /// 探测候选更新源，结果顺序始终与源优先级一致。
  ///
  /// - `probeAll == false`（默认）：按优先级核对有效清单
  ///   （最多核对 [maxReachableSources] 个有效可达源，默认 3 个），取 `buildNumber` 最大者；
  ///   若提供了 [currentVersion]，并行发起探测。已核对的源均不高于当前版本时，继续核对剩余源。
  ///   仅当版本相同时按原有优先级（局域网/自建优先）取先命中的源，避免较旧但可达的源屏蔽新版。
  /// - `probeAll == true`：并行探测全部候选源，选中优先级最高的可用源。
  Future<UpdateSourceProbeReport> probeSources(
    Iterable<String> rawSources, {
    Duration timeout = defaultUpdateProbeTimeout,
    bool probeAll = false,
    int maxReachableSources = defaultMaxReachableUpdateSources,
    AppVersion? currentVersion,
    CancelToken? cancelToken,
  }) async {
    final candidates = normalizeUpdateSourceUrls(rawSources, keepInvalid: true);
    if (candidates.isEmpty) {
      return const UpdateSourceProbeReport(
        results: <UpdateSourceProbeResult>[],
        selectedResult: null,
      );
    }

    Future<UpdateSourceProbeResult> probe(String candidate) =>
        _probeSingleSafe(candidate, timeout: timeout, cancelToken: cancelToken);

    if (probeAll) {
      final results = await Future.wait(candidates.map(probe));
      return UpdateSourceProbeReport(
        results: List<UpdateSourceProbeResult>.unmodifiable(results),
        selectedResult: results
            .where((result) => result.isReachable)
            .firstOrNull,
      );
    }

    final pending = currentVersion == null || cancelToken?.isCancelled == true
        ? null
        : candidates.map(probe).toList(growable: false);
    final results = <UpdateSourceProbeResult>[];
    UpdateSourceProbeResult? bestReachable;
    var reachableCount = 0;
    for (var i = 0; i < candidates.length; i++) {
      if (cancelToken?.isCancelled == true) {
        break;
      }
      final result = await (pending?[i] ?? probe(candidates[i]));
      results.add(result);
      if (result.isReachable) {
        reachableCount++;
        bestReachable = _pickBetterReachableResult(bestReachable, result);
        if (maxReachableSources > 0 && reachableCount >= maxReachableSources) {
          final hasNewerUpdate =
              currentVersion == null ||
              (bestReachable?.manifest?.isNewerThan(currentVersion) ?? false);
          if (hasNewerUpdate) {
            break;
          }
        }
      }
    }

    return UpdateSourceProbeReport(
      results: List<UpdateSourceProbeResult>.unmodifiable(results),
      selectedResult: bestReachable,
    );
  }

  Future<UpdateSourceProbeResult> _probeSingleSafe(
    String candidate, {
    required Duration timeout,
    CancelToken? cancelToken,
  }) async {
    try {
      return await probeUrl(
        candidate,
        timeout: timeout,
        cancelToken: cancelToken,
      );
    } catch (e) {
      final normalized = normalizeUpdateSourceUrl(candidate);
      final manifestUrl =
          normalized != null ? resolveManifestUri(normalized).toString() : '';
      return UpdateSourceProbeResult(
        sourceUrl: normalized ?? candidate.trim(),
        manifestUrl: manifestUrl,
        status: UpdateSourceProbeStatus.unknownError,
        reason: '连接失败',
      );
    }
  }

  Future<UpdateSourceProbeResult> _probeHttpManifest(
    String normalizedSourceUrl, {
    required Duration timeout,
    CancelToken? cancelToken,
  }) async {
    final manifestUri = resolveManifestUri(normalizedSourceUrl);
    final manifestUrl = manifestUri.toString();

    if (cancelToken?.isCancelled == true) {
      return UpdateSourceProbeResult(
        sourceUrl: normalizedSourceUrl,
        manifestUrl: manifestUrl,
        status: UpdateSourceProbeStatus.unknownError,
        reason: '已取消',
      );
    }

    final usePool =
        _httpClientFactory == null && timeout <= defaultUpdateProbeTimeout;
    final client = usePool
        ? _pooledClient(manifestUri)
        : (_httpClientFactory?.call(manifestUri) ??
              createUpdateHttpClient(manifestUri, connectionTimeout: timeout));

    var timedOut = false;
    var cancelled = false;
    var finished = false;
    var forceClose = false;
    int? responseStatusCode;
    HttpClientRequest? activeRequest;
    final abortCompleter = Completer<void>();

    void abort({required bool isTimeout, required bool isCancel}) {
      if (finished) return;
      if (isTimeout) timedOut = true;
      if (isCancel) cancelled = true;
      forceClose = true;
      try {
        activeRequest?.abort();
      } catch (_) {}
      if (!abortCompleter.isCompleted) {
        abortCompleter.complete();
      }
    }

    if (cancelToken != null) {
      unawaited(
        cancelToken.whenCancel.then<void>(
          (_) => abort(isTimeout: false, isCancel: true),
          onError: (Object _) => abort(isTimeout: false, isCancel: true),
        ),
      );
    }

    final stopwatch = Stopwatch()..start();
    final hardTimer = Timer(timeout, () {
      abort(isTimeout: true, isCancel: false);
    });

    Duration remainingTimeout() {
      final remaining = timeout - stopwatch.elapsed;
      return remaining.isNegative ? Duration.zero : remaining;
    }

    try {
      final request = await _raceAbort<HttpClientRequest>(
        client.getUrl(manifestUri),
        abortCompleter.future,
        onLateValue: (req) {
          try {
            req.abort();
          } catch (_) {}
        },
      );
      activeRequest = request;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');

      final response = await _raceAbort<HttpClientResponse>(
        request.close(),
        abortCompleter.future,
        onLateValue: (res) {
          unawaited(_discardResponse(res));
        },
      );
      activeRequest = null;

      final statusCode = responseStatusCode = response.statusCode;
      if (statusCode != HttpStatus.ok) {
        // 限量读完错误响应，以便服务端允许时下次探测复用连接。
        _readResponseBytesLimited(
          response,
          maxBytes: _maxManifestResponseBytes,
          timeout: remainingTimeout(),
          abortSignal: abortCompleter.future,
        ).ignore();
        stopwatch.stop();
        final reason = switch (statusCode) {
          404 => '未找到更新清单 (HTTP 404)',
          401 || 403 => '更新源拒绝访问 (HTTP $statusCode)',
          >= 500 => '更新服务器异常 (HTTP $statusCode)',
          _ => 'HTTP $statusCode',
        };
        return UpdateSourceProbeResult(
          sourceUrl: normalizedSourceUrl,
          manifestUrl: manifestUrl,
          status: UpdateSourceProbeStatus.httpError,
          statusCode: statusCode,
          latency: stopwatch.elapsed,
          reason: reason,
        );
      }

      if (response.contentLength > _maxManifestResponseBytes) {
        unawaited(_discardResponse(response));
        stopwatch.stop();
        return UpdateSourceProbeResult(
          sourceUrl: normalizedSourceUrl,
          manifestUrl: manifestUrl,
          status: UpdateSourceProbeStatus.invalidManifest,
          statusCode: statusCode,
          latency: stopwatch.elapsed,
          reason: '更新清单文件过大（超过 512 KB）',
        );
      }

      final bodyBytes = await _readResponseBytesLimited(
        response,
        maxBytes: _maxManifestResponseBytes,
        timeout: remainingTimeout(),
        abortSignal: abortCompleter.future,
      );
      stopwatch.stop();

      final String bodyText;
      try {
        bodyText = utf8.decode(bodyBytes);
      } on FormatException {
        return UpdateSourceProbeResult(
          sourceUrl: normalizedSourceUrl,
          manifestUrl: manifestUrl,
          status: UpdateSourceProbeStatus.invalidManifest,
          statusCode: statusCode,
          latency: stopwatch.elapsed,
          reason: '更新清单编码无效',
        );
      }

      final UpdateManifest manifest;
      try {
        manifest = UpdateManifest.fromJsonString(bodyText);
      } on UpdateManifestException catch (e) {
        return UpdateSourceProbeResult(
          sourceUrl: normalizedSourceUrl,
          manifestUrl: manifestUrl,
          status: UpdateSourceProbeStatus.invalidManifest,
          statusCode: statusCode,
          latency: stopwatch.elapsed,
          reason: e.message,
          invalidField: e.fieldName,
        );
      }

      return UpdateSourceProbeResult(
        sourceUrl: normalizedSourceUrl,
        manifestUrl: manifestUrl,
        status: UpdateSourceProbeStatus.reachable,
        statusCode: statusCode,
        latency: stopwatch.elapsed,
        reason: '可连接',
        manifest: manifest,
      );
    } on _ProbeAbortedException {
      stopwatch.stop();
      forceClose = true;
      if (timedOut) {
        return UpdateSourceProbeResult(
          sourceUrl: normalizedSourceUrl,
          manifestUrl: manifestUrl,
          status: UpdateSourceProbeStatus.timeout,
          statusCode: responseStatusCode,
          latency: stopwatch.elapsed,
          reason: '超时',
        );
      }
      return UpdateSourceProbeResult(
        sourceUrl: normalizedSourceUrl,
        manifestUrl: manifestUrl,
        status: UpdateSourceProbeStatus.unknownError,
        latency: stopwatch.elapsed,
        reason: '已取消',
      );
    } on _ManifestTooLargeException {
      stopwatch.stop();
      forceClose = true;
      return UpdateSourceProbeResult(
        sourceUrl: normalizedSourceUrl,
        manifestUrl: manifestUrl,
        status: UpdateSourceProbeStatus.invalidManifest,
        statusCode: HttpStatus.ok,
        latency: stopwatch.elapsed,
        reason: '更新清单文件过大（超过 512 KB）',
      );
    } on TimeoutException {
      stopwatch.stop();
      forceClose = true;
      return UpdateSourceProbeResult(
        sourceUrl: normalizedSourceUrl,
        manifestUrl: manifestUrl,
        status: UpdateSourceProbeStatus.timeout,
        statusCode: responseStatusCode,
        latency: stopwatch.elapsed,
        reason: '超时',
      );
    } catch (e) {
      stopwatch.stop();
      forceClose = true;
      if (timedOut) {
        return UpdateSourceProbeResult(
          sourceUrl: normalizedSourceUrl,
          manifestUrl: manifestUrl,
          status: UpdateSourceProbeStatus.timeout,
          statusCode: responseStatusCode,
          latency: stopwatch.elapsed,
          reason: '超时',
        );
      }
      if (cancelled) {
        return UpdateSourceProbeResult(
          sourceUrl: normalizedSourceUrl,
          manifestUrl: manifestUrl,
          status: UpdateSourceProbeStatus.unknownError,
          latency: stopwatch.elapsed,
          reason: '已取消',
        );
      }
      return _classifyError(
        normalizedSourceUrl,
        manifestUrl,
        e,
        latency: stopwatch.elapsed,
        statusCode: responseStatusCode,
      );
    } finally {
      finished = true;
      hardTimer.cancel();
      activeRequest = null;
      if (!usePool) {
        try {
          client.close(force: forceClose);
        } catch (_) {}
      }
    }
  }

  static Future<T> _raceAbort<T>(
    Future<T> future,
    Future<void> abortSignal, {
    void Function(T value)? onLateValue,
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
    unawaited(
      abortSignal.then((_) {
        if (!completer.isCompleted) {
          completer.completeError(const _ProbeAbortedException());
        }
      }),
    );
    return completer.future;
  }

  static Future<Uint8List> _readResponseBytesLimited(
    HttpClientResponse response, {
    required int maxBytes,
    required Duration timeout,
    required Future<void> abortSignal,
  }) async {
    final completer = Completer<Uint8List>();
    final builder = BytesBuilder(copy: false);
    StreamSubscription<List<int>>? subscription;
    var totalBytes = 0;

    void cancelSub() {
      final sub = subscription;
      if (sub != null) {
        unawaited(sub.cancel().catchError((Object _) {}));
      }
    }

    final timer = Timer(timeout, () {
      if (!completer.isCompleted) {
        completer.completeError(TimeoutException('更新清单读取超时', timeout));
        cancelSub();
      }
    });

    unawaited(
      abortSignal.then((_) {
        if (!completer.isCompleted) {
          completer.completeError(const _ProbeAbortedException());
          cancelSub();
        }
      }),
    );

    subscription = response.listen(
      (chunk) {
        if (completer.isCompleted) return;
        totalBytes += chunk.length;
        if (totalBytes > maxBytes) {
          completer.completeError(const _ManifestTooLargeException());
          cancelSub();
          return;
        }
        builder.add(chunk);
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.complete(builder.takeBytes());
        }
      },
      cancelOnError: true,
    );

    try {
      return await completer.future;
    } finally {
      timer.cancel();
    }
  }

  static Future<void> _discardResponse(HttpClientResponse response) async {
    try {
      await response.listen(null).cancel();
    } catch (_) {}
  }

  static UpdateSourceProbeResult _classifyError(
    String sourceUrl,
    String manifestUrl,
    Object error, {
    required Duration latency,
    int? statusCode,
  }) {
    if (error is TimeoutException) {
      return UpdateSourceProbeResult(
        sourceUrl: sourceUrl,
        manifestUrl: manifestUrl,
        status: UpdateSourceProbeStatus.timeout,
        statusCode: statusCode,
        latency: latency,
        reason: '超时',
      );
    }
    if (error is HandshakeException ||
        error is TlsException ||
        error is CertificateException) {
      return UpdateSourceProbeResult(
        sourceUrl: sourceUrl,
        manifestUrl: manifestUrl,
        status: UpdateSourceProbeStatus.certificateError,
        latency: latency,
        reason: error is CertificateException ? 'TLS 证书校验失败' : 'TLS 握手失败',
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
        return UpdateSourceProbeResult(
          sourceUrl: sourceUrl,
          manifestUrl: manifestUrl,
          status: UpdateSourceProbeStatus.connectionRefused,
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
        return UpdateSourceProbeResult(
          sourceUrl: sourceUrl,
          manifestUrl: manifestUrl,
          status: UpdateSourceProbeStatus.timeout,
          statusCode: statusCode,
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
        return UpdateSourceProbeResult(
          sourceUrl: sourceUrl,
          manifestUrl: manifestUrl,
          status: UpdateSourceProbeStatus.dnsError,
          latency: latency,
          reason: 'DNS 解析失败',
        );
      }

      return UpdateSourceProbeResult(
        sourceUrl: sourceUrl,
        manifestUrl: manifestUrl,
        status: UpdateSourceProbeStatus.networkError,
        statusCode: statusCode,
        latency: latency,
        reason: statusCode == null ? '网络不可达' : '响应传输中断',
      );
    }
    if (error is HttpException) {
      return UpdateSourceProbeResult(
        sourceUrl: sourceUrl,
        manifestUrl: manifestUrl,
        status: UpdateSourceProbeStatus.networkError,
        statusCode: statusCode,
        latency: latency,
        reason: statusCode == null ? '连接中断' : '响应传输中断',
      );
    }

    final lower = error.toString().toLowerCase();
    if (lower.contains('certificate') ||
        lower.contains('handshake') ||
        lower.contains('tls') ||
        lower.contains('ssl') ||
        lower.contains('证书')) {
      return UpdateSourceProbeResult(
        sourceUrl: sourceUrl,
        manifestUrl: manifestUrl,
        status: UpdateSourceProbeStatus.certificateError,
        latency: latency,
        reason: 'TLS 握手或证书校验失败',
      );
    }
    if (lower.contains('refused') || lower.contains('拒绝')) {
      return UpdateSourceProbeResult(
        sourceUrl: sourceUrl,
        manifestUrl: manifestUrl,
        status: UpdateSourceProbeStatus.connectionRefused,
        latency: latency,
        reason: '拒绝连接',
      );
    }
    if (lower.contains('timed out') ||
        lower.contains('timeout') ||
        lower.contains('超时')) {
      return UpdateSourceProbeResult(
        sourceUrl: sourceUrl,
        manifestUrl: manifestUrl,
        status: UpdateSourceProbeStatus.timeout,
        latency: latency,
        reason: '超时',
      );
    }
    if (lower.contains('failed host lookup') ||
        lower.contains('no address associated') ||
        lower.contains('name or service not known')) {
      return UpdateSourceProbeResult(
        sourceUrl: sourceUrl,
        manifestUrl: manifestUrl,
        status: UpdateSourceProbeStatus.dnsError,
        latency: latency,
        reason: 'DNS 解析失败',
      );
    }
    return UpdateSourceProbeResult(
      sourceUrl: sourceUrl,
      manifestUrl: manifestUrl,
      status: UpdateSourceProbeStatus.unknownError,
        statusCode: statusCode,
      latency: latency,
      reason: '连接失败',
    );
  }
}

class _ProbeAbortedException implements Exception {
  const _ProbeAbortedException();
}

class _ManifestTooLargeException implements Exception {
  const _ManifestTooLargeException();
}
