import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show BytesBuilder;

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:kazumi/modules/neosekai/neosekai_models.dart';
import 'package:kazumi/request/core/json_decode_pool.dart';
import 'package:kazumi/request/core/network_config.dart';
import 'package:kazumi/services/neosekai/neosekai_exception.dart';
import 'package:kazumi/services/neosekai/neosekai_rate_limiter.dart';
import 'package:kazumi/services/network/system_proxy_service.dart';
import 'package:kazumi/services/storage/storage.dart';

/// Returns `true` if [host] is a loopback, localhost, RFC1918 LAN, link-local,
/// CGNAT/Tailscale, or IPv6 ULA host that should bypass HTTP proxies.
bool _isNeoSekaiPrivateOrLoopbackHost(String host) {
  var cleaned = host.trim().toLowerCase();
  if (cleaned.isEmpty) {
    return false;
  }

  if (cleaned.startsWith('[') && cleaned.endsWith(']') && cleaned.length > 2) {
    cleaned = cleaned.substring(1, cleaned.length - 1);
  }
  while (cleaned.endsWith('.')) {
    cleaned = cleaned.substring(0, cleaned.length - 1);
  }
  if (cleaned.isEmpty) {
    return false;
  }

  if (cleaned == 'localhost' ||
      cleaned.endsWith('.localhost') ||
      cleaned.endsWith('.local') ||
      cleaned.endsWith('.lan') ||
      cleaned.endsWith('.ts.net')) {
    return true;
  }

  final zoneIndex = cleaned.indexOf('%');
  final ipCandidate =
      zoneIndex == -1 ? cleaned : cleaned.substring(0, zoneIndex);
  final address = InternetAddress.tryParse(ipCandidate);
  if (address == null) {
    return false;
  }

  if (address.type == InternetAddressType.IPv4) {
    return _isPrivateOrLoopbackIPv4(address.rawAddress);
  }

  if (address.type == InternetAddressType.IPv6) {
    return _isPrivateOrLoopbackIPv6(address);
  }

  return false;
}

bool _shouldBypassNeoSekaiProxy(Uri uri) =>
    _isNeoSekaiPrivateOrLoopbackHost(uri.host);

bool _isPrivateOrLoopbackIPv4(Uint8List bytes) {
  if (bytes.length != 4) {
    return false;
  }
  final b0 = bytes[0];
  final b1 = bytes[1];
  if (b0 == 127) return true; // 127.0.0.0/8 loopback
  if (b0 == 10) return true; // 10.0.0.0/8 RFC1918
  if (b0 == 172 && b1 >= 16 && b1 <= 31) return true; // 172.16.0.0/12 RFC1918
  if (b0 == 192 && b1 == 168) return true; // 192.168.0.0/16 RFC1918
  if (b0 == 100 && b1 >= 64 && b1 <= 127) return true; // 100.64.0.0/10 CGNAT
  if (b0 == 169 && b1 == 254) return true; // 169.254.0.0/16 link-local
  return false;
}

bool _isPrivateOrLoopbackIPv6(InternetAddress address) {
  if (address.isLoopback) {
    return true;
  }
  final bytes = address.rawAddress;
  if (bytes.length != 16) {
    return false;
  }
  if ((bytes[0] & 0xfe) == 0xfc) return true; // fc00::/7 ULA
  if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) {
    return true; // fe80::/10 link-local
  }
  var isIpv4Mapped = bytes[10] == 0xff && bytes[11] == 0xff;
  for (var i = 0; isIpv4Mapped && i < 10; i++) {
    if (bytes[i] != 0) {
      isIpv4Mapped = false;
    }
  }
  if (isIpv4Mapped) {
    return _isPrivateOrLoopbackIPv4(Uint8List.sublistView(bytes, 12, 16));
  }
  return false;
}

/// Validates and normalizes a NeoSekai API base URL.
///
/// - Accepts `http://` and `https://`.
/// - Trims surrounding whitespace and rejects internal whitespace, query
///   strings, and fragments.
/// - Strips embedded `user:pass@` credentials.
/// - Strips trailing slashes.
String? normalizeNeoSekaiBaseUrl(String rawUrl) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty || trimmed.contains(RegExp(r'\s'))) {
    return null;
  }

  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      !uri.hasScheme ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      !uri.hasAuthority ||
      uri.host.trim().isEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    return null;
  }

  final cleanedUri = uri.userInfo.isNotEmpty ? uri.replace(userInfo: '') : uri;
  var normalized = cleanedUri.toString();
  while (normalized.endsWith('/')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  return normalized.isEmpty ? null : normalized;
}

/// Creates a `dart:io` [HttpClient] configured for NeoSekai requests:
/// - Always bypasses proxies (`DIRECT`) for loopback, localhost, and private
///   IP targets so loopback tests and local reverse proxies work cleanly.
/// - Otherwise respects Kazumi's `NetworkConfig.fromSettings()`, Windows
///   `SystemProxyService.findProxy`, or environment proxies, while gracefully
///   falling back when `GStorage` is uninitialized in pure unit tests.
HttpClient createNeoSekaiHttpClient(
  Uri targetUri, {
  Duration connectionTimeout = const Duration(seconds: 12),
}) {
  HttpClient client;
  if (_shouldBypassNeoSekaiProxy(targetUri)) {
    client = HttpClient();
    client.findProxy = (_) => 'DIRECT';
  } else {
    NetworkConfig? networkConfig;
    try {
      if (GStorage.isSettingReady) {
        networkConfig = NetworkConfig.fromSettings();
      }
    } catch (_) {
      networkConfig = null;
    }

    if (networkConfig != null) {
      client = networkConfig.createHttpClient();
      if (networkConfig.hasProxy) {
        final proxy =
            'PROXY ${networkConfig.proxyHost}:${networkConfig.proxyPort}';
        client.findProxy =
            (uri) => _shouldBypassNeoSekaiProxy(uri) ? 'DIRECT' : proxy;
      } else if (Platform.isWindows) {
        client.findProxy = (uri) => _shouldBypassNeoSekaiProxy(uri)
            ? 'DIRECT'
            : SystemProxyService.findProxy(uri);
      } else {
        client.findProxy = (uri) => _shouldBypassNeoSekaiProxy(uri)
            ? 'DIRECT'
            : HttpClient.findProxyFromEnvironment(uri);
      }
    } else {
      client = HttpClient();
      if (Platform.isWindows) {
        client.findProxy = (uri) => _shouldBypassNeoSekaiProxy(uri)
            ? 'DIRECT'
            : SystemProxyService.findProxy(uri);
      } else {
        client.findProxy = (uri) => _shouldBypassNeoSekaiProxy(uri)
            ? 'DIRECT'
            : HttpClient.findProxyFromEnvironment(uri);
      }
    }
  }

  client.connectionTimeout = connectionTimeout;
  return client;
}

/// Result of downloading a NeoSekai signed media file across primary and
/// fallback CDN URLs.
@immutable
class NeoSekaiMediaDownloadResult {
  const NeoSekaiMediaDownloadResult({
    required this.bytes,
    required this.resolvedUrl,
    required this.attemptCount,
    required this.refreshed,
  });

  final Uint8List bytes;
  final String resolvedUrl;
  final int attemptCount;
  final bool refreshed;
}

/// Public HTTP client for the NeoSekai API and signed media CDN downloads.
///
/// - API calls use only the public `User-Agent: NeoSekai/1.8.1` and
///   `Accept: application/json` headers (no login or token).
/// - All API calls pass through [NeoSekaiRateLimiter] (`<= 5 req/s`) and
///   retry transient failures with power-of-two exponential backoff.
/// - Media CDN downloads iterate through primary + `fallbacks[]` sequentially
///   without sending NeoSekai API headers, refreshing signed URLs once on
///   expiration or 403/410/404 failure.
class NeoSekaiClient {
  NeoSekaiClient({
    String Function()? baseUrlProvider,
    Dio? dio,
    NeoSekaiRateLimiter? rateLimiter,
    int maxRetries = 2,
    Duration initialRetryDelay = const Duration(milliseconds: 400),
    Future<void> Function(Duration delay)? retryWait,
    DateTime Function()? now,
    Future<({int statusCode, Uint8List bytes})> Function(
      String url,
      Duration timeout,
    )? mediaDownloader,
  })  : _baseUrlProvider = baseUrlProvider ?? _defaultBaseUrlProvider,
        _injectedDio = dio,
        _rateLimiter = rateLimiter ?? NeoSekaiRateLimiter(),
        _maxRetries = maxRetries < 0 ? 0 : maxRetries,
        _initialRetryDelay = initialRetryDelay,
        _retryWait = retryWait ?? Future<void>.delayed,
        _now = now ?? DateTime.now,
        _mediaDownloader = mediaDownloader;

  static const Duration _connectTimeout = Duration(seconds: 12);
  static const Duration _receiveTimeout = Duration(seconds: 20);
  static const Duration _sendTimeout = Duration(seconds: 12);

  /// Public headers attached exclusively to NeoSekai API calls.
  static const Map<String, String> apiHeaders = <String, String>{
    'User-Agent': kNeoSekaiUserAgent,
    'Accept': 'application/json',
  };

  static String _defaultBaseUrlProvider() => kNeoSekaiDefaultBaseUrl;

  final String Function() _baseUrlProvider;
  final Dio? _injectedDio;
  final NeoSekaiRateLimiter _rateLimiter;
  final int _maxRetries;
  final Duration _initialRetryDelay;
  final Future<void> Function(Duration delay) _retryWait;
  final DateTime Function() _now;
  final Future<({int statusCode, Uint8List bytes})> Function(
    String url,
    Duration timeout,
  )? _mediaDownloader;

  Dio? _ownedDio;
  bool? _ownedDioBypassedProxy;

  // ---------------------------------------------------------------------------
  // Public API methods
  // ---------------------------------------------------------------------------

  /// Fetches a cursor-paginated works list from `GET /works`.
  Future<NeoSekaiWorksPage> fetchWorks({
    int limit = 20,
    String? cursor,
    NeoSekaiContentType? contentType,
    String? language,
    int? year,
    int? tagId,
    String? overrideBaseUrl,
    CancelToken? cancelToken,
  }) async {
    final queryParameters = <String, dynamic>{
      'limit': limit,
    };
    final trimmedCursor = cursor?.trim() ?? '';
    if (trimmedCursor.isNotEmpty) {
      queryParameters['cursor'] = trimmedCursor;
    }
    if (contentType != null && contentType != NeoSekaiContentType.unknown) {
      queryParameters['content_type'] = contentType.apiValue;
    }
    final trimmedLanguage = language?.trim() ?? '';
    if (trimmedLanguage.isNotEmpty) {
      queryParameters['language'] = trimmedLanguage;
    }
    if (year != null) {
      queryParameters['year'] = year;
    }
    if (tagId != null) {
      queryParameters['tags'] = tagId;
    }

    final data = await _requestApiDataMap(
      '/works',
      queryParameters: queryParameters,
      overrideBaseUrl: overrideBaseUrl,
      cancelToken: cancelToken,
    );
    return NeoSekaiWorksPage.fromJson(data);
  }

  /// Fetches full work metadata from `GET /works/{workId}`.
  Future<NeoSekaiWork> fetchWorkDetail(
    int workId, {
    String? overrideBaseUrl,
    CancelToken? cancelToken,
  }) async {
    final data = await _requestApiDataMap(
      '/works/$workId',
      overrideBaseUrl: overrideBaseUrl,
      cancelToken: cancelToken,
    );
    return NeoSekaiWork.fromJson(data);
  }

  /// Fetches the unit (chapter / volume / track group) list for [workId] from
  /// `GET /works/{workId}/units`.
  Future<List<NeoSekaiUnit>> fetchWorkUnits(
    int workId, {
    String? overrideBaseUrl,
    CancelToken? cancelToken,
  }) async {
    final data = await _requestApiData(
      '/works/$workId/units',
      overrideBaseUrl: overrideBaseUrl,
      cancelToken: cancelToken,
    );

    List<dynamic>? rawList;
    if (data is List) {
      rawList = data;
    } else if (data is Map) {
      final map = _asStringKeyMap(data);
      if (map['items'] is List) {
        rawList = map['items'] as List<dynamic>;
      } else if (map['units'] is List) {
        rawList = map['units'] as List<dynamic>;
      }
    }

    if (rawList == null) {
      throw NeoSekaiException.invalidResponse(
        message: '服务器返回的章节列表数据格式异常',
      );
    }

    final units = <NeoSekaiUnit>[];
    for (final entry in rawList) {
      if (entry is Map) {
        units.add(NeoSekaiUnit.fromJson(_asStringKeyMap(entry)));
      }
    }
    return List<NeoSekaiUnit>.unmodifiable(units);
  }

  /// Fetches unit detail and prev/next navigation pointers from
  /// `GET /units/{unitId}`.
  Future<NeoSekaiUnitDetail> fetchUnitDetail(
    int unitId, {
    String? overrideBaseUrl,
    CancelToken? cancelToken,
  }) async {
    final data = await _requestApiDataMap(
      '/units/$unitId',
      overrideBaseUrl: overrideBaseUrl,
      cancelToken: cancelToken,
    );
    return NeoSekaiUnitDetail.fromJson(data);
  }

  /// Fetches offset-paginated items inside [unitId] from
  /// `GET /units/{unitId}/items`.
  Future<NeoSekaiUnitItemsPage> fetchUnitItems(
    int unitId, {
    int start = 0,
    int limit = 40,
    String? overrideBaseUrl,
    CancelToken? cancelToken,
  }) async {
    final data = await _requestApiDataMap(
      '/units/$unitId/items',
      queryParameters: <String, dynamic>{
        'start': start,
        'limit': limit,
      },
      overrideBaseUrl: overrideBaseUrl,
      cancelToken: cancelToken,
    );
    return NeoSekaiUnitItemsPage.fromJson(data);
  }

  /// Searches works via `GET /search`.
  Future<NeoSekaiSearchPage> searchWorks(
    String query, {
    int limit = 20,
    String? cursor,
    String? overrideBaseUrl,
    CancelToken? cancelToken,
  }) async {
    final queryParameters = <String, dynamic>{
      'q': query.trim(),
      'limit': limit,
    };
    final trimmedCursor = cursor?.trim() ?? '';
    if (trimmedCursor.isNotEmpty) {
      queryParameters['cursor'] = trimmedCursor;
    }

    final data = await _requestApiDataMap(
      '/search',
      queryParameters: queryParameters,
      overrideBaseUrl: overrideBaseUrl,
      cancelToken: cancelToken,
    );
    return NeoSekaiSearchPage.fromJson(data);
  }

  /// Fetches available tag, release year, and language filter facets from
  /// `GET /works/facets`.
  Future<NeoSekaiFacets> fetchFacets({
    String? overrideBaseUrl,
    CancelToken? cancelToken,
  }) async {
    final data = await _requestApiDataMap(
      '/works/facets',
      overrideBaseUrl: overrideBaseUrl,
      cancelToken: cancelToken,
    );
    return NeoSekaiFacets.fromJson(data);
  }

  // ---------------------------------------------------------------------------
  // Signed media download with sequential fallback & expiration refresh
  // ---------------------------------------------------------------------------

  /// Downloads media bytes from [file], trying `url` followed by `fallbacks[]`
  /// sequentially without sending NeoSekai API headers.
  ///
  /// If [file] is already expired (per [NeoSekaiMediaFile.isExpired]) and
  /// [onRefreshExpired] is provided, refreshes the signed file before starting.
  /// If all candidates fail with 401/403/410, 404, or expiration and no refresh
  /// has occurred yet, invokes [onRefreshExpired] once and retries all
  /// refreshed candidates sequentially.
  Future<NeoSekaiMediaDownloadResult> fetchMediaBytesWithFallback(
    NeoSekaiMediaFile file, {
    Future<NeoSekaiMediaFile?> Function()? onRefreshExpired,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    var activeFile = file;
    var refreshed = false;
    var attemptCount = 0;

    if (activeFile.isExpired(now: _now()) && onRefreshExpired != null) {
      final fresh = await onRefreshExpired();
      refreshed = true;
      if (fresh != null && fresh.candidateUrls.isNotEmpty) {
        activeFile = fresh;
      }
    }

    var sawExpiredStatus = false;
    var sawNotFound = false;
    var sawTimeout = false;
    int? lastExpiredStatusCode;
    Object? lastError;

    Future<NeoSekaiMediaDownloadResult?> tryCandidates(
      NeoSekaiMediaFile target,
    ) async {
      final downloader = _mediaDownloader ?? _defaultDownloadMediaOnce;
      for (final candidateUrl in target.candidateUrls) {
        attemptCount++;
        try {
          final response = await downloader(candidateUrl, timeout);
          final status = response.statusCode;
          if ((status == HttpStatus.ok ||
                  status == HttpStatus.partialContent) &&
              response.bytes.isNotEmpty) {
            return NeoSekaiMediaDownloadResult(
              bytes: response.bytes,
              resolvedUrl: candidateUrl,
              attemptCount: attemptCount,
              refreshed: refreshed,
            );
          }

          if (status == HttpStatus.unauthorized ||
              status == HttpStatus.forbidden ||
              status == HttpStatus.gone) {
            sawExpiredStatus = true;
            lastExpiredStatusCode = status;
          } else if (status == HttpStatus.notFound) {
            sawNotFound = true;
          } else {
            lastError = HttpException(
              'Media request failed with status $status',
              uri: Uri.tryParse(candidateUrl),
            );
          }
        } on TimeoutException catch (e) {
          sawTimeout = true;
          lastError = e;
        } on SocketException catch (e) {
          lastError = e;
        } on HttpException catch (e) {
          lastError = e;
        } on NeoSekaiException catch (e) {
          if (e.kind == NeoSekaiErrorKind.urlExpired) {
            sawExpiredStatus = true;
            lastExpiredStatusCode = e.statusCode;
          } else if (e.kind == NeoSekaiErrorKind.notFound404) {
            sawNotFound = true;
          } else if (e.kind == NeoSekaiErrorKind.timeout) {
            sawTimeout = true;
          }
          lastError = e;
        } catch (e) {
          lastError = e;
        }
      }
      return null;
    }

    final initialResult = await tryCandidates(activeFile);
    if (initialResult != null) {
      return initialResult;
    }

    final shouldRefresh = !refreshed &&
        onRefreshExpired != null &&
        (sawExpiredStatus ||
            sawNotFound ||
            activeFile.isExpired(now: _now()) ||
            activeFile.candidateUrls.isEmpty);
    if (shouldRefresh) {
      final fresh = await onRefreshExpired();
      refreshed = true;
      if (fresh != null && fresh.candidateUrls.isNotEmpty) {
        activeFile = fresh;
        sawExpiredStatus = false;
        sawNotFound = false;
        sawTimeout = false;
        lastExpiredStatusCode = null;
        lastError = null;

        final refreshedResult = await tryCandidates(activeFile);
        if (refreshedResult != null) {
          return refreshedResult;
        }
      }
    }

    if (sawExpiredStatus || activeFile.isExpired(now: _now())) {
      throw NeoSekaiException.urlExpired(
        statusCode: lastExpiredStatusCode,
        cause: lastError,
      );
    }
    if (sawNotFound) {
      throw NeoSekaiException.fromHttpStatus(
        HttpStatus.notFound,
        isMediaRequest: true,
        cause: lastError,
      );
    }
    if (sawTimeout) {
      throw NeoSekaiException.timeout(cause: lastError);
    }
    throw NeoSekaiException.network(cause: lastError);
  }

  /// Downloads UTF-8 text media (e.g. novel chapter files or VTT subtitles)
  /// with fallback mirrors and expired-URL refresh.
  Future<String> fetchMediaTextWithFallback(
    NeoSekaiMediaFile file, {
    Future<NeoSekaiMediaFile?> Function()? onRefreshExpired,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final result = await fetchMediaBytesWithFallback(
      file,
      onRefreshExpired: onRefreshExpired,
      timeout: timeout,
    );
    return utf8.decode(result.bytes, allowMalformed: true);
  }

  /// Releases any internally owned HTTP resources.
  void close() {
    _ownedDio?.close(force: true);
    _ownedDio = null;
    _ownedDioBypassedProxy = null;
  }

  // ---------------------------------------------------------------------------
  // Internal API request pipeline
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> _requestApiDataMap(
    String path, {
    Map<String, dynamic>? queryParameters,
    String? overrideBaseUrl,
    CancelToken? cancelToken,
  }) async {
    final data = await _requestApiData(
      path,
      queryParameters: queryParameters,
      overrideBaseUrl: overrideBaseUrl,
      cancelToken: cancelToken,
    );
    if (data is Map) {
      return _asStringKeyMap(data);
    }
    throw NeoSekaiException.invalidResponse(
      message: '服务器返回的数据格式异常（data 字段非对象）',
    );
  }

  Future<dynamic> _requestApiData(
    String path, {
    Map<String, dynamic>? queryParameters,
    String? overrideBaseUrl,
    CancelToken? cancelToken,
  }) async {
    final baseUrl = _resolveBaseUrl(overrideBaseUrl);
    final cleanPath = path.startsWith('/') ? path : '/$path';
    final endpointUrl = '$baseUrl$cleanPath';
    final endpointUri = Uri.parse(endpointUrl);
    final dio = _obtainDio(endpointUri);

    for (var attempt = 0; attempt <= _maxRetries; attempt++) {
      _throwIfCancelled(cancelToken, endpointUrl);
      await _rateLimiter.acquire();
      _throwIfCancelled(cancelToken, endpointUrl);

      NeoSekaiException? retryableFailure;

      try {
        final response = await dio.get<dynamic>(
          endpointUrl,
          queryParameters:
              (queryParameters == null || queryParameters.isEmpty)
                  ? null
                  : queryParameters,
          options: Options(
            headers: apiHeaders,
            responseType: ResponseType.plain,
            validateStatus: (_) => true,
          ),
          cancelToken: cancelToken,
        );

        final statusCode = response.statusCode ?? 0;
        if (statusCode == HttpStatus.tooManyRequests ||
            (statusCode >= 500 && statusCode < 600)) {
          retryableFailure = NeoSekaiException.fromHttpStatus(
            statusCode,
            isMediaRequest: false,
            detail: _extractErrorDetail(response.data),
          );
        } else if (statusCode < 200 || statusCode >= 300) {
          throw NeoSekaiException.fromHttpStatus(
            statusCode,
            isMediaRequest: false,
            detail: _extractErrorDetail(response.data),
          );
        } else {
          return await _extractEnvelopeData(
            response.data,
            statusCode: statusCode,
          );
        }
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel || CancelToken.isCancel(e)) {
          rethrow;
        }
        final mapped = _mapDioException(e);
        if (mapped.retryable) {
          retryableFailure = mapped.exception;
        } else {
          throw mapped.exception;
        }
      } on SocketException catch (e) {
        retryableFailure = NeoSekaiException.network(cause: e);
      } on TimeoutException catch (e) {
        retryableFailure = NeoSekaiException.timeout(cause: e);
      } on HttpException catch (e) {
        retryableFailure = NeoSekaiException.network(cause: e);
      }

      if (attempt < _maxRetries) {
        final delayFactor = math.pow(2, attempt).toInt();
        final delay = _initialRetryDelay * delayFactor;
        _throwIfCancelled(cancelToken, endpointUrl);
        await _retryWait(delay);
        _throwIfCancelled(cancelToken, endpointUrl);
        continue;
      }

      throw retryableFailure;
    }

    throw NeoSekaiException.network();
  }

  String _resolveBaseUrl(String? overrideBaseUrl) {
    final raw = overrideBaseUrl ?? _baseUrlProvider();
    final normalized = normalizeNeoSekaiBaseUrl(raw);
    if (normalized == null) {
      throw NeoSekaiException.invalidResponse(
        message: 'NeoSekai 接口地址格式无效：$raw',
      );
    }
    return normalized;
  }

  Dio _obtainDio(Uri targetUri) {
    final injected = _injectedDio;
    if (injected != null) {
      return injected;
    }

    final shouldBypass = _shouldBypassNeoSekaiProxy(targetUri);
    if (_ownedDio != null && _ownedDioBypassedProxy == shouldBypass) {
      return _ownedDio!;
    }

    _ownedDio?.close(force: true);
    final dio = Dio(
      BaseOptions(
        connectTimeout: _connectTimeout,
        receiveTimeout: _receiveTimeout,
        sendTimeout: _sendTimeout,
        headers: apiHeaders,
        responseType: ResponseType.plain,
        validateStatus: (_) => true,
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () => createNeoSekaiHttpClient(
        targetUri,
        connectionTimeout: _connectTimeout,
      ),
    );
    _ownedDio = dio;
    _ownedDioBypassedProxy = shouldBypass;
    return dio;
  }

  void _throwIfCancelled(CancelToken? cancelToken, String path) {
    if (cancelToken != null && cancelToken.isCancelled) {
      throw DioException.requestCancelled(
        requestOptions: RequestOptions(path: path),
        reason: cancelToken.cancelError,
      );
    }
  }

  ({NeoSekaiException exception, bool retryable}) _mapDioException(
    DioException error,
  ) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return (
          exception: NeoSekaiException.timeout(cause: error),
          retryable: true,
        );
      case DioExceptionType.connectionError:
        return (
          exception: NeoSekaiException.network(cause: error),
          retryable: true,
        );
      case DioExceptionType.badCertificate:
        return (
          exception: NeoSekaiException.network(
            message: 'TLS 证书校验失败，请检查网络或代理设置',
            cause: error,
          ),
          retryable: false,
        );
      case DioExceptionType.badResponse:
        final statusCode = error.response?.statusCode;
        if (statusCode != null && statusCode > 0) {
          final retryable = statusCode == HttpStatus.tooManyRequests ||
              (statusCode >= 500 && statusCode < 600);
          return (
            exception: NeoSekaiException.fromHttpStatus(
              statusCode,
              isMediaRequest: false,
              detail: _extractErrorDetail(error.response?.data),
              cause: error,
            ),
            retryable: retryable,
          );
        }
        return (
          exception: NeoSekaiException.invalidResponse(cause: error),
          retryable: false,
        );
      case DioExceptionType.cancel:
        return (
          exception: NeoSekaiException.network(cause: error),
          retryable: false,
        );
      case DioExceptionType.unknown:
        final inner = error.error;
        if (inner is SocketException || inner is HttpException) {
          return (
            exception: NeoSekaiException.network(cause: error),
            retryable: true,
          );
        }
        if (inner is TimeoutException) {
          return (
            exception: NeoSekaiException.timeout(cause: error),
            retryable: true,
          );
        }
        if (inner is FormatException) {
          return (
            exception: NeoSekaiException.invalidResponse(cause: error),
            retryable: false,
          );
        }
        final statusCode = error.response?.statusCode;
        if (statusCode != null && statusCode > 0) {
          final retryable = statusCode == HttpStatus.tooManyRequests ||
              (statusCode >= 500 && statusCode < 600);
          return (
            exception: NeoSekaiException.fromHttpStatus(
              statusCode,
              isMediaRequest: false,
              detail: _extractErrorDetail(error.response?.data),
              cause: error,
            ),
            retryable: retryable,
          );
        }
        return (
          exception: NeoSekaiException.network(cause: error),
          retryable: false,
        );
    }
  }

  Future<dynamic> _extractEnvelopeData(
    dynamic rawBody, {
    required int statusCode,
  }) async {
    final envelope = await _decodeJsonObject(rawBody);
    final rawCode = envelope['code'];
    final int? code = rawCode is int
        ? rawCode
        : (rawCode is num ? rawCode.toInt() : null);
    if (code == null) {
      throw NeoSekaiException.invalidResponse(
        message: '服务器响应缺少有效的状态码字段（code）',
      );
    }

    if (code != 0) {
      final serverMessage =
          (envelope['message'] ?? envelope['msg'] ?? envelope['error'])
              ?.toString()
              .trim();
      throw NeoSekaiException(
        kind: NeoSekaiErrorKind.serverError,
        message: (serverMessage != null && serverMessage.isNotEmpty)
            ? 'NeoSekai 接口错误（code=$code）：$serverMessage'
            : 'NeoSekai 接口返回错误状态码（code=$code）',
        statusCode: statusCode,
      );
    }

    if (!envelope.containsKey('data') || envelope['data'] == null) {
      throw NeoSekaiException.invalidResponse(
        message: '服务器响应缺少有效的 data 字段',
      );
    }

    return envelope['data'];
  }

  /// Decodes an API envelope, offloading the parse for large bodies.
  ///
  /// `/works` and `/units/{id}/items` reach here as raw [String] because the
  /// request pipeline asks for `ResponseType.plain`; without the offload a
  /// multi-hundred-KB catalogue page would be parsed on the main isolate while
  /// the UI animates. Small bodies stay inline.
  Future<Map<String, dynamic>> _decodeJsonObject(dynamic rawBody) async {
    if (rawBody is Map) {
      return _asStringKeyMap(rawBody);
    }

    try {
      final String text;
      if (rawBody is String) {
        text = rawBody;
      } else if (rawBody is Uint8List) {
        text = utf8.decode(rawBody, allowMalformed: false);
      } else if (rawBody is List<int>) {
        text = utf8.decode(rawBody, allowMalformed: false);
      } else {
        throw NeoSekaiException.invalidResponse(
          message: '服务器返回的数据格式异常',
        );
      }

      final trimmed = text.trim();
      if (trimmed.isEmpty) {
        throw NeoSekaiException.invalidResponse(
          message: '服务器返回空响应',
        );
      }

      final decoded = await decodeJsonAdaptive(trimmed);
      if (decoded is Map) {
        return _asStringKeyMap(decoded);
      }
      throw NeoSekaiException.invalidResponse(
        message: '服务器返回的数据格式异常（非 JSON 对象）',
      );
    } on FormatException catch (e) {
      throw NeoSekaiException.invalidResponse(
        message: '服务器返回的 JSON 格式无效',
        cause: e,
      );
    }
  }

  String? _extractErrorDetail(dynamic rawBody) {
    try {
      Map<String, dynamic>? map;
      if (rawBody is Map) {
        map = _asStringKeyMap(rawBody);
      } else if (rawBody is String) {
        final trimmed = rawBody.trim();
        if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
          final decoded = jsonDecode(trimmed);
          if (decoded is Map) {
            map = _asStringKeyMap(decoded);
          }
        }
      }
      if (map == null) {
        return null;
      }
      final detail =
          (map['message'] ?? map['msg'] ?? map['error'])?.toString().trim();
      if (detail != null && detail.isNotEmpty) {
        return detail;
      }
    } catch (_) {
      // Ignore non-JSON error payloads (e.g. HTML error pages).
    }
    return null;
  }

  Map<String, dynamic> _asStringKeyMap(Map<dynamic, dynamic> raw) {
    if (raw is Map<String, dynamic>) {
      return raw;
    }
    return raw.map((key, value) => MapEntry(key.toString(), value));
  }

  // ---------------------------------------------------------------------------
  // Default media CDN downloader (no NeoSekai API headers)
  // ---------------------------------------------------------------------------

  Future<({int statusCode, Uint8List bytes})> _defaultDownloadMediaOnce(
    String url,
    Duration timeout,
  ) async {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.trim().isEmpty) {
      throw NeoSekaiException.invalidResponse(
        message: '无效的媒体链接：$url',
      );
    }

    final client = createNeoSekaiHttpClient(
      uri,
      connectionTimeout: timeout,
    );
    try {
      final request = await client.getUrl(uri).timeout(timeout);
      request.followRedirects = true;
      request.maxRedirects = 5;
      // Intentionally omit NeoSekai API headers (User-Agent: NeoSekai/1.8.1 and
      // Accept: application/json) on CDN media requests.
      final response = await request.close().timeout(timeout);
      final statusCode = response.statusCode;
      if (statusCode != HttpStatus.ok &&
          statusCode != HttpStatus.partialContent) {
        try {
          await response.drain<void>().timeout(const Duration(seconds: 2));
        } catch (_) {}
        return (statusCode: statusCode, bytes: Uint8List(0));
      }
      final bytes = await _collectResponseBytes(response).timeout(timeout);
      return (statusCode: statusCode, bytes: bytes);
    } finally {
      client.close(force: true);
    }
  }

  Future<Uint8List> _collectResponseBytes(HttpClientResponse response) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }
}
