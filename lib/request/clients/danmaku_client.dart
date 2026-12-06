import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:kazumi/request/config/api_endpoints.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/utils/crypto.dart';
import 'package:kazumi/utils/dandan_credentials.dart';
import 'package:kazumi/utils/danmaku_server.dart';
import 'package:kazumi/utils/http_headers.dart';

class DandanCredentialsMissingException implements Exception {
  const DandanCredentialsMissingException([
    this.message = dandanCredentialsMissingMessage,
  ]);

  final String message;

  @override
  String toString() => 'DandanCredentialsMissingException: $message';
}

class DandanConnectionTestResult {
  const DandanConnectionTestResult({
    required this.success,
    required this.summary,
    this.statusCode,
    this.serverErrorMessage,
    this.detail,
  });

  final bool success;
  final String summary;
  final int? statusCode;

  /// Raw `X-Error-Message` header returned by the DanDanPlay server (verbatim).
  final String? serverErrorMessage;

  /// Additional human-readable failure detail when no server header is present.
  final String? detail;
}

class DanmakuClient {
  DanmakuClient._({Dio? dio}) : _dioOverride = dio;

  static final DanmakuClient instance = DanmakuClient._();

  @visibleForTesting
  factory DanmakuClient.forTesting({required Dio dio}) =>
      DanmakuClient._(dio: dio);

  final Dio? _dioOverride;

  Dio get _dio => _dioOverride ?? DioFactory.apiDio;

  Map<String, dynamic> _buildSignedHeaders(
    Uri uri, {
    required String appId,
    required String appSecret,
    Map<String, dynamic> extraHeaders = const {},
  }) {
    final timestamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return <String, dynamic>{
      'user-agent': getRandomUA(),
      'referer': '',
      'X-Auth': 1,
      'X-AppId': appId,
      'X-Timestamp': timestamp,
      'X-Signature': generateDandanSignature(
        uri.path,
        timestamp,
        appId: appId,
        appSecret: appSecret,
      ),
      ...extraHeaders,
    };
  }

  String? _extractServerErrorMessage(Headers? headers) {
    final values = headers?['x-error-message'];
    if (values == null || values.isEmpty) {
      return null;
    }
    final nonEmpty = values
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toList();
    if (nonEmpty.isEmpty) {
      return null;
    }
    return nonEmpty.join('; ');
  }

  String? _extractBodyErrorMessage(dynamic data) {
    if (data is Map) {
      final raw = data['errorMessage'];
      if (raw is String) {
        final trimmed = raw.trim();
        if (trimmed.isNotEmpty) {
          return trimmed;
        }
      }
    }
    return null;
  }

  Future<dynamic> get(
    String url, {
    Map<String, dynamic>? queryParameters,
    Map<String, dynamic> headers = const {},
    CancelToken? cancelToken,
    DandanCredentials? credentialsOverride,
  }) async {
    final uri = Uri.parse(url);
    // 根据本次实际请求的 URL 判定是否官方服务，避免自建候选全部失败回退官方时漏签或误带自定义 token。
    final official = isOfficialDanmakuServer(url);

    if (!official) {
      // 自建服务（如 danmu_api）：不签名，按需带 token。
      final token = resolveDanmakuApiToken();
      final requestHeaders = <String, dynamic>{
        ...buildDanmakuRequestHeaders(
          base: url,
          appId: '',
          appSecret: '',
          path: uri.path,
          userAgent: getRandomUA(),
        ),
        ...headers,
      };
      try {
        final response = await _dio.get<dynamic>(
          url,
          queryParameters: mergeDanmakuTokenQuery(queryParameters, token),
          options: Options(headers: requestHeaders),
          cancelToken: cancelToken,
        );
        return response.data;
      } on DioException catch (e) {
        // 自建服务加一次重试，缓解局域网抖动。
        if (e.type == DioExceptionType.connectionTimeout ||
            e.type == DioExceptionType.receiveTimeout ||
            e.type == DioExceptionType.connectionError) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          try {
            final retry = await _dio.get<dynamic>(
              url,
              queryParameters: mergeDanmakuTokenQuery(queryParameters, token),
              options: Options(headers: requestHeaders),
              cancelToken: cancelToken,
            );
            return retry.data;
          } on DioException catch (retryError) {
            throw await NetworkErrorMapper.mapException(retryError);
          }
        }
        throw await NetworkErrorMapper.mapException(e);
      }
    }

    final credentials = credentialsOverride ?? resolveDandanCredentials();
    final appId = credentials.appId.trim();
    final appSecret = credentials.appSecret.trim();
    if (!credentials.isConfigured || appId.isEmpty || appSecret.isEmpty) {
      throw const DandanCredentialsMissingException();
    }

    final requestHeaders = _buildSignedHeaders(
      uri,
      appId: appId,
      appSecret: appSecret,
      extraHeaders: headers,
    );

    try {
      final response = await _dio.get<dynamic>(
        url,
        queryParameters: queryParameters,
        options: Options(headers: requestHeaders),
        cancelToken: cancelToken,
      );
      return response.data;
    } on DioException catch (e) {
      throw await NetworkErrorMapper.mapException(e);
    }
  }

  Future<DandanConnectionTestResult> testConnection({
    required String appId,
    required String appSecret,
    CancelToken? cancelToken,
  }) async {
    final trimmedAppId = appId.trim();
    final trimmedAppSecret = appSecret.trim();
    if (trimmedAppId.isEmpty || trimmedAppSecret.isEmpty) {
      return const DandanConnectionTestResult(
        success: false,
        summary: '请填写完整的 AppId 与 AppSecret',
      );
    }

    const url = '${ApiEndpoints.dandanAPIDomain}${ApiEndpoints.dandanAPIInfo}1';
    final uri = Uri.parse(url);
    final requestHeaders = _buildSignedHeaders(
      uri,
      appId: trimmedAppId,
      appSecret: trimmedAppSecret,
    );

    try {
      final response = await _dio.get<dynamic>(
        url,
        options: Options(headers: requestHeaders),
        cancelToken: cancelToken,
      );
      final statusCode = response.statusCode ?? 200;
      final xErrorHeader = _extractServerErrorMessage(response.headers);
      final data = response.data;
      if (data is Map && data['success'] == false) {
        final bodyError = _extractBodyErrorMessage(data);
        return DandanConnectionTestResult(
          success: false,
          statusCode: statusCode,
          summary: '连接失败（HTTP $statusCode）',
          serverErrorMessage: xErrorHeader,
          detail: bodyError != null && bodyError != xErrorHeader
              ? bodyError
              : null,
        );
      }
      return DandanConnectionTestResult(
        success: true,
        statusCode: statusCode,
        summary: '连接成功（HTTP $statusCode），弹弹play 凭据有效',
      );
    } on DioException catch (e) {
      final statusCode = e.response?.statusCode;
      final xErrorHeader = _extractServerErrorMessage(e.response?.headers);
      final bodyError = _extractBodyErrorMessage(e.response?.data);
      if (statusCode != null) {
        return DandanConnectionTestResult(
          success: false,
          statusCode: statusCode,
          summary: '连接失败（HTTP $statusCode）',
          serverErrorMessage: xErrorHeader,
          detail: bodyError != null && bodyError != xErrorHeader
              ? bodyError
              : null,
        );
      }
      final mapped = await NetworkErrorMapper.mapException(e);
      return DandanConnectionTestResult(
        success: false,
        summary: '连接失败：${mapped.message}',
        detail: mapped.message,
      );
    }
  }
}
