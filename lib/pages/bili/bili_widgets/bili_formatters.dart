import 'package:dio/dio.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/services/bili/bili_client.dart';

/// 格式化播放量、人气值、粉丝数等计数（如 `1.2万`、`1.3亿`）。
String formatBiliCount(int count) {
  if (count < 0) return '0';
  if (count >= 100000000) {
    return '${(count / 100000000).toStringAsFixed(1)}亿';
  }
  if (count >= 10000) {
    return '${(count / 10000).toStringAsFixed(1)}万';
  }
  return count.toString();
}

/// 格式化视频时长（秒 → `mm:ss` 或 `h:mm:ss`）。
String formatBiliDuration(int seconds) {
  if (seconds <= 0) return '00:00';
  final hours = seconds ~/ 3600;
  final minutes = (seconds % 3600) ~/ 60;
  final secs = seconds % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = secs.toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:$mm:$ss';
  }
  return '$mm:$ss';
}

/// 将 B 站异常（或 Dio / 任意异常）转换为项目统一的 [NetworkFailure]，
/// 明确区分网络超时与 403/风控（-352/-412/412），复用 `NetworkFailureView` / `NetworkFailureBanner`。
NetworkFailure biliErrorToNetworkFailure(Object error) {
  if (error is BiliException) {
    if (error.networkFailure != null) {
      final base = error.networkFailure!;
      // 若底层为 412 风控码，确保归类为 rateLimited 以展示风控提示而非泛化 badResponse。
      if (error.kind == BiliErrorKind.riskControl &&
          base.kind != NetworkFailureKind.rateLimited) {
        return NetworkFailure(
          kind: NetworkFailureKind.rateLimited,
          message: redactBiliSecrets(error.message),
          statusCode: error.statusCode ?? base.statusCode,
        );
      }
      return NetworkFailure(
        kind: base.kind,
        message: redactBiliSecrets(base.message),
        statusCode: base.statusCode ?? error.statusCode,
      );
    }
    final kind = switch (error.kind) {
      BiliErrorKind.network => _classifyBiliNetworkKind(error.message),
      BiliErrorKind.unauthorized => NetworkFailureKind.unauthorized,
      BiliErrorKind.riskControl => NetworkFailureKind.rateLimited,
      BiliErrorKind.forbidden => NetworkFailureKind.forbidden,
      BiliErrorKind.notFound => NetworkFailureKind.notFound,
      BiliErrorKind.parseError => NetworkFailureKind.parseError,
      BiliErrorKind.cancelled => NetworkFailureKind.cancelled,
      BiliErrorKind.serverError => NetworkFailureKind.serverError,
      BiliErrorKind.badRequest ||
      BiliErrorKind.commentsDisabled ||
      BiliErrorKind.unknown => NetworkFailureKind.unknown,
    };
    return NetworkFailure(
      kind: kind,
      message: redactBiliSecrets(error.message),
      statusCode: error.statusCode,
    );
  }
  if (error is DioException) {
    final statusCode = error.response?.statusCode;
    final kind = switch (error.type) {
      DioExceptionType.cancel => NetworkFailureKind.cancelled,
      DioExceptionType.connectionTimeout => NetworkFailureKind.connectTimeout,
      DioExceptionType.receiveTimeout => NetworkFailureKind.receiveTimeout,
      DioExceptionType.sendTimeout => NetworkFailureKind.sendTimeout,
      DioExceptionType.badCertificate => NetworkFailureKind.badCertificate,
      DioExceptionType.badResponse => switch (statusCode) {
          401 => NetworkFailureKind.unauthorized,
          403 => NetworkFailureKind.forbidden,
          404 => NetworkFailureKind.notFound,
          412 || 429 => NetworkFailureKind.rateLimited,
          final code? when code >= 500 => NetworkFailureKind.serverError,
          _ => NetworkFailureKind.badResponse,
        },
      DioExceptionType.connectionError ||
      DioExceptionType.unknown =>
        _classifyBiliNetworkKind(error.message ?? error.error?.toString() ?? ''),
      _ => NetworkFailureKind.receiveTimeout,
    };
    final rawMsg = error.message ?? error.error?.toString() ?? '';
    return NetworkFailure(
      kind: kind,
      message: redactBiliSecrets(rawMsg),
      statusCode: statusCode,
    );
  }
  final safeText = redactBiliSecrets(error.toString());
  final lower = safeText.toLowerCase();
  if (lower.contains('403')) {
    return NetworkFailure(
      kind: NetworkFailureKind.forbidden,
      message: safeText,
      statusCode: 403,
    );
  }
  if (lower.contains('timeout') || lower.contains('timed out') || lower.contains('超时')) {
    return NetworkFailure(
      kind: NetworkFailureKind.connectTimeout,
      message: safeText,
    );
  }
  return NetworkFailure(
    kind: NetworkFailureKind.unknown,
    message: safeText,
  );
}

NetworkFailureKind _classifyBiliNetworkKind(String rawMessage) {
  final lower = rawMessage.toLowerCase();
  if (lower.contains('无网络') ||
      lower.contains('network is unreachable') ||
      lower.contains('no internet') ||
      lower.contains('offline')) {
    return NetworkFailureKind.offline;
  }
  if (lower.contains('响应超时') || lower.contains('receive timeout')) {
    return NetworkFailureKind.receiveTimeout;
  }
  if (lower.contains('发送超时') || lower.contains('send timeout')) {
    return NetworkFailureKind.sendTimeout;
  }
  if (lower.contains('dns') ||
      lower.contains('host lookup') ||
      lower.contains('no address associated') ||
      lower.contains('name or service not known')) {
    return NetworkFailureKind.dnsFailure;
  }
  if (lower.contains('connection refused') || lower.contains('拒绝连接')) {
    return NetworkFailureKind.refused;
  }
  return NetworkFailureKind.connectTimeout;
}
