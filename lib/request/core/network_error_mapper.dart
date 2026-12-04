import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:kazumi/request/core/network_exception.dart';

/// Coarse failure buckets shared by the request layer and the UI error states.
///
/// The buckets are deliberately transport-oriented: they answer "did the
/// request leave the device, did the server answer, and if it answered, with
/// what". UI code maps them onto the four user-facing states (offline /
/// server unreachable / unauthorized / empty).
enum NetworkFailureKind {
  /// The device itself has no usable connection.
  offline,

  /// The host name could not be resolved (DNS broken, wrong domain).
  dnsFailure,

  /// The TCP/TLS handshake never completed within the timeout.
  connectTimeout,
  sendTimeout,
  receiveTimeout,

  /// The device is online but nothing accepts the connection.
  refused,
  badCertificate,

  unauthorized,
  forbidden,
  notFound,
  rateLimited,
  serverError,

  cancelled,
  badResponse,
  parseError,
  unknown;

  /// True when the request most likely never reached the intended server
  /// because of the local network or name resolution.
  bool get isOfflineLike =>
      this == offline || this == dnsFailure || this == connectTimeout;

  /// True when the server was supposed to answer and did not answer usefully.
  bool get isServerUnreachable =>
      this == refused ||
      this == badCertificate ||
      this == serverError ||
      this == badResponse ||
      this == receiveTimeout ||
      this == sendTimeout ||
      this == parseError ||
      this == rateLimited;

  bool get isUnauthorized => this == unauthorized || this == forbidden;
}

/// A classified failure: what went wrong, and enough context for the UI to
/// render an actionable state instead of a single generic message.
class NetworkFailure {
  const NetworkFailure({
    required this.kind,
    required this.message,
    this.statusCode,
    this.cause,
  });

  final NetworkFailureKind kind;

  /// Raw message from the transport or the domain exception.
  final String message;
  final int? statusCode;
  final Object? cause;

  bool get isOfflineLike => kind.isOfflineLike;
  bool get isServerUnreachable => kind.isServerUnreachable;
  bool get isUnauthorized => kind.isUnauthorized;

  @override
  String toString() {
    final status = statusCode == null ? '' : ' (status=$statusCode)';
    return 'NetworkFailure.${kind.name}$status: $message';
  }
}

class NetworkErrorMapper {
  const NetworkErrorMapper._();

  static Future<NetworkException> mapException(DioException error) async {
    switch (error.type) {
      case DioExceptionType.badCertificate:
        return NetworkException(
          type: NetworkExceptionType.badCertificate,
          message: '证书有误！',
          rawError: error,
          stackTrace: error.stackTrace,
        );
      case DioExceptionType.badResponse:
        final statusCode = error.response?.statusCode;
        return NetworkException(
          type: NetworkExceptionType.badResponse,
          message: '服务器异常，请稍后重试！',
          statusCode: statusCode,
          rawError: error,
          stackTrace: error.stackTrace,
        );
      case DioExceptionType.cancel:
        return NetworkException(
          type: NetworkExceptionType.cancel,
          message: '请求已被取消，请重新请求',
          rawError: error,
          stackTrace: error.stackTrace,
        );
      case DioExceptionType.connectionError:
        return NetworkException(
          type: NetworkExceptionType.connectionError,
          message: '连接错误，请检查网络设置',
          rawError: error,
          stackTrace: error.stackTrace,
        );
      case DioExceptionType.connectionTimeout:
        return NetworkException(
          type: NetworkExceptionType.connectionTimeout,
          message: '网络连接超时，请检查网络设置',
          rawError: error,
          stackTrace: error.stackTrace,
        );
      case DioExceptionType.receiveTimeout:
        return NetworkException(
          type: NetworkExceptionType.receiveTimeout,
          message: '响应超时，请稍后重试！',
          rawError: error,
          stackTrace: error.stackTrace,
        );
      case DioExceptionType.sendTimeout:
        return NetworkException(
          type: NetworkExceptionType.sendTimeout,
          message: '发送请求超时，请检查网络设置',
          rawError: error,
          stackTrace: error.stackTrace,
        );
      case DioExceptionType.transformTimeout:
        return NetworkException(
          type: NetworkExceptionType.parseError,
          message: '响应解析超时，请稍后重试！',
          rawError: error,
          stackTrace: error.stackTrace,
        );
      case DioExceptionType.unknown:
        var connection = '';
        try {
          connection = await _connectionLabel().timeout(
            const Duration(seconds: 1),
          );
        } catch (_) {}
        return NetworkException(
          type: NetworkExceptionType.unknown,
          message: '$connection 网络异常'.trimLeft(),
          rawError: error,
          stackTrace: error.stackTrace,
        );
    }
  }

  static NetworkException parse(Object error, StackTrace stackTrace) {
    return NetworkException(
      type: NetworkExceptionType.parseError,
      message: '响应解析失败',
      rawError: error,
      stackTrace: stackTrace,
    );
  }

  static Future<String> _connectionLabel() async {
    final connectivityResult = await Connectivity().checkConnectivity();
    if (connectivityResult.contains(ConnectivityResult.mobile)) {
      return '正在使用移动流量';
    }
    if (connectivityResult.contains(ConnectivityResult.wifi)) {
      return '正在使用wifi';
    }
    if (connectivityResult.contains(ConnectivityResult.ethernet)) {
      return '正在使用局域网';
    }
    if (connectivityResult.contains(ConnectivityResult.vpn)) {
      return '正在使用代理网络';
    }
    if (connectivityResult.contains(ConnectivityResult.other)) {
      return '正在使用其他网络';
    }
    if (connectivityResult.contains(ConnectivityResult.none)) {
      return '未连接到任何网络';
    }
    return '';
  }

  // ---------------------------------------------------------------------------
  // Failure classification (added for the four-state error UI).
  //
  // Everything below is additive: [mapException] and [parse] keep their
  // existing behaviour so no other request-layer caller changes.
  // ---------------------------------------------------------------------------

  /// Maps an HTTP status code onto a [NetworkFailureKind]. Pure function.
  static NetworkFailureKind kindForStatusCode(int? statusCode) {
    if (statusCode == null) {
      return NetworkFailureKind.unknown;
    }
    if (statusCode == 401 || statusCode == 407) {
      return NetworkFailureKind.unauthorized;
    }
    if (statusCode == 403) {
      return NetworkFailureKind.forbidden;
    }
    if (statusCode == 404 || statusCode == 410) {
      return NetworkFailureKind.notFound;
    }
    if (statusCode == 408) {
      return NetworkFailureKind.receiveTimeout;
    }
    if (statusCode == 429) {
      return NetworkFailureKind.rateLimited;
    }
    if (statusCode >= 500 && statusCode < 600) {
      return NetworkFailureKind.serverError;
    }
    if (statusCode >= 400) {
      return NetworkFailureKind.badResponse;
    }
    // 1xx/2xx/3xx means the server answered; transport already succeeded.
    return NetworkFailureKind.unknown;
  }

  /// Maps a Dio transport failure type onto a [NetworkFailureKind]. Pure.
  static NetworkFailureKind kindForDioType(DioExceptionType type) {
    switch (type) {
      case DioExceptionType.badCertificate:
        return NetworkFailureKind.badCertificate;
      case DioExceptionType.badResponse:
        return NetworkFailureKind.badResponse;
      case DioExceptionType.cancel:
        return NetworkFailureKind.cancelled;
      case DioExceptionType.connectionError:
        return NetworkFailureKind.refused;
      case DioExceptionType.connectionTimeout:
        return NetworkFailureKind.connectTimeout;
      case DioExceptionType.receiveTimeout:
        return NetworkFailureKind.receiveTimeout;
      case DioExceptionType.sendTimeout:
        return NetworkFailureKind.sendTimeout;
      case DioExceptionType.transformTimeout:
        return NetworkFailureKind.parseError;
      case DioExceptionType.unknown:
        return NetworkFailureKind.unknown;
    }
  }

  /// Pure: does this connectivity snapshot mean "no usable network"?
  static bool isOfflineConnectivity(List<ConnectivityResult> results) {
    if (results.isEmpty) {
      return true;
    }
    return results.every((result) => result == ConnectivityResult.none);
  }

  /// Pure: does this transport message look like a name-resolution failure?
  ///
  /// Covers the platform messages of Android/iOS/Windows/Linux DNS failures.
  static bool looksLikeDnsFailure(String? message) {
    if (message == null || message.isEmpty) {
      return false;
    }
    final lower = message.toLowerCase();
    return lower.contains('failed host lookup') ||
        lower.contains('no address associated with hostname') ||
        lower.contains('nodename nor servname provided') ||
        lower.contains('name or service not known') ||
        lower.contains('temporary failure in name resolution') ||
        lower.contains('dns error') ||
        lower.contains('host lookup failed');
  }

  /// Asks the platform whether the device currently has no usable network.
  ///
  /// Never throws: a platform failure is reported as "online" so callers keep
  /// their previous behaviour instead of mislabelling a server fault.
  static Future<bool> isOffline({
    Duration timeout = const Duration(seconds: 1),
  }) async {
    try {
      final results = await Connectivity().checkConnectivity().timeout(timeout);
      return isOfflineConnectivity(results);
    } catch (_) {
      return false;
    }
  }

  /// Pure: refines a transport-level kind with device/DNS facts.
  ///
  /// [offline] wins over everything: if the radio is off, the request never
  /// reached the network and DNS/connect errors are just symptoms.
  static NetworkFailureKind refineTransportKind(
    NetworkFailureKind base, {
    required bool offline,
    String? rawMessage,
  }) {
    if (offline) {
      return NetworkFailureKind.offline;
    }
    if (looksLikeDnsFailure(rawMessage)) {
      return NetworkFailureKind.dnsFailure;
    }
    return base;
  }

  /// Classifies a thrown error into a [NetworkFailure].
  ///
  /// [error] may be a [DioException] or the unwrapped `cause` of a domain
  /// exception. [kind] is the caller's own categorization (used when the
  /// transport detail is absent), [statusCode] the HTTP status when known and
  /// [message] the raw domain message to keep for the "detail" line.
  static Future<NetworkFailure> resolve({
    Object? error,
    int? statusCode,
    String? message,
    NetworkFailureKind? kind,
    bool checkConnectivity = true,
  }) async {
    final dio = error is DioException ? error : null;
    final status = statusCode ?? dio?.response?.statusCode;
    var resolved = kind ?? NetworkFailureKind.unknown;

    if (dio != null) {
      resolved = kindForDioType(dio.type);
      if (resolved == NetworkFailureKind.badResponse ||
          resolved == NetworkFailureKind.unknown) {
        final statusKind = kindForStatusCode(status);
        if (statusKind != NetworkFailureKind.unknown) {
          resolved = statusKind;
        }
      }
    } else if (status != null) {
      final statusKind = kindForStatusCode(status);
      if (statusKind != NetworkFailureKind.unknown) {
        resolved = statusKind;
      }
    }

    final transportLevel = resolved == NetworkFailureKind.refused ||
        resolved == NetworkFailureKind.unknown ||
        resolved == NetworkFailureKind.connectTimeout ||
        resolved == NetworkFailureKind.dnsFailure;

    if (transportLevel && checkConnectivity) {
      final offline = await isOffline();
      resolved = refineTransportKind(
        resolved,
        offline: offline,
        rawMessage: message ?? dio?.message ?? dio?.error?.toString(),
      );
    }

    return NetworkFailure(
      kind: resolved,
      message: message ?? dio?.message ?? '请求失败',
      statusCode: status,
      cause: error,
    );
  }
}
