import 'package:dio/dio.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/utils/dandan_credentials.dart';

class DioLoggerInterceptor extends Interceptor {
  static const _startedAtExtraKey = '_kazumiStartedAt';
  static const _sensitiveQueryKeys = <String>{
    'token',
    'access_token',
    'api_key',
    'apikey',
    'secret',
    'password',
    'key',
    'sessdata',
    'bili_jct',
    'dedeuserid',
    'dedeuserid__ckmd5',
    'buvid3',
    'qrcode_key',
    'refresh_token',
  };

  /// 脱敏 URI 中的敏感查询参数（仅保留前 4 位 + `***`），避免写入日志文件。
  static String redactUri(Uri uri) {
    if (uri.queryParametersAll.isEmpty) {
      return uri.toString();
    }
    var hasSensitive = false;
    final redacted = <String, List<String>>{};
    uri.queryParametersAll.forEach((key, values) {
      if (_sensitiveQueryKeys.contains(key.toLowerCase())) {
        hasSensitive = true;
        redacted[key] = [
          for (final value in values) maskSecretValue(value),
        ];
      } else {
        redacted[key] = values;
      }
    });
    if (!hasSensitive) {
      return uri.toString();
    }
    return uri.replace(queryParameters: redacted).toString();
  }

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    options.extra[_startedAtExtraKey] = DateTime.now();
    KazumiLogger().d('HTTP: --> ${options.method} ${redactUri(options.uri)}');
    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    final elapsed = _elapsed(response.requestOptions);
    KazumiLogger().d(
      'HTTP: <-- ${response.statusCode} '
      '${response.requestOptions.method} ${redactUri(response.requestOptions.uri)}'
      '${elapsed == null ? '' : ' ${elapsed}ms'}',
    );
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    final elapsed = _elapsed(err.requestOptions);
    final statusCode = err.response?.statusCode;
    final status = statusCode == null ? err.type.name : statusCode.toString();
    final safeErrorMessage = err.message == null
        ? null
        : redactSecretsInText(err.message!);
    KazumiLogger().w(
      'HTTP: <-- $status ${err.requestOptions.method} ${redactUri(err.requestOptions.uri)}'
      '${elapsed == null ? '' : ' ${elapsed}ms'}',
      error: safeErrorMessage,
    );
    handler.next(err);
  }

  int? _elapsed(RequestOptions options) {
    final startedAt = options.extra[_startedAtExtraKey];
    if (startedAt is! DateTime) {
      return null;
    }
    return DateTime.now().difference(startedAt).inMilliseconds;
  }
}
