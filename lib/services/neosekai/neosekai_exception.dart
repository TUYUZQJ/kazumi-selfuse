/// Categorized error kinds for NeoSekai API and media requests.
enum NeoSekaiErrorKind {
  network,
  timeout,
  blocked403,
  notFound404,
  urlExpired,
  rateLimited,
  serverError,
  invalidResponse,
  disabled,
  unknown,
}

/// Typed exception thrown by NeoSekai API and media operations.
class NeoSekaiException implements Exception {
  const NeoSekaiException({
    required this.kind,
    required this.message,
    this.statusCode,
    this.cause,
  });

  /// Builds a [NeoSekaiException] with a clear Chinese user-facing message for
  /// a given HTTP [statusCode].
  ///
  /// When [isMediaRequest] is `true`, HTTP 401/403 responses are treated as
  /// [NeoSekaiErrorKind.urlExpired] rather than Cloudflare IP blocks, because
  /// NeoSekai media CDN URLs are short-lived signed URLs.
  factory NeoSekaiException.fromHttpStatus(
    int statusCode, {
    bool isMediaRequest = false,
    String? detail,
    Object? cause,
  }) {
    final suffix =
        (detail != null && detail.trim().isNotEmpty) ? '（${detail.trim()}）' : '';

    if (statusCode == 403) {
      if (isMediaRequest) {
        return NeoSekaiException(
          kind: NeoSekaiErrorKind.urlExpired,
          message: '媒体链接签名已过期或无权访问（HTTP 403），请刷新章节重试$suffix',
          statusCode: statusCode,
          cause: cause,
        );
      }
      return NeoSekaiException(
        kind: NeoSekaiErrorKind.blocked403,
        message: '访问被 Cloudflare 拦截（HTTP 403），机房/代理 IP 可能受限，请切换家庭网络或移动数据后重试$suffix',
        statusCode: statusCode,
        cause: cause,
      );
    }

    if (statusCode == 401) {
      if (isMediaRequest) {
        return NeoSekaiException(
          kind: NeoSekaiErrorKind.urlExpired,
          message: '媒体链接签名已失效（HTTP 401），请刷新章节重试$suffix',
          statusCode: statusCode,
          cause: cause,
        );
      }
      return NeoSekaiException(
        kind: NeoSekaiErrorKind.blocked403,
        message: '接口访问未授权（HTTP 401）$suffix',
        statusCode: statusCode,
        cause: cause,
      );
    }

    if (statusCode == 404) {
      return NeoSekaiException(
        kind: NeoSekaiErrorKind.notFound404,
        message: isMediaRequest
            ? '媒体资源不存在或已被移除（HTTP 404）$suffix'
            : '内容不存在或已被删除（HTTP 404）$suffix',
        statusCode: statusCode,
        cause: cause,
      );
    }

    if (statusCode == 410) {
      return NeoSekaiException(
        kind: NeoSekaiErrorKind.urlExpired,
        message: '媒体链接已过期（HTTP 410），请刷新重试$suffix',
        statusCode: statusCode,
        cause: cause,
      );
    }

    if (statusCode == 429) {
      return NeoSekaiException(
        kind: NeoSekaiErrorKind.rateLimited,
        message: '请求过于频繁，已触发限流（HTTP 429），请稍后重试$suffix',
        statusCode: statusCode,
        cause: cause,
      );
    }

    if (statusCode >= 500 && statusCode < 600) {
      return NeoSekaiException(
        kind: NeoSekaiErrorKind.serverError,
        message: 'NeoSekai 服务器暂时不可用（HTTP $statusCode），请稍后重试$suffix',
        statusCode: statusCode,
        cause: cause,
      );
    }

    return NeoSekaiException(
      kind: NeoSekaiErrorKind.unknown,
      message: '请求失败（HTTP $statusCode）$suffix',
      statusCode: statusCode,
      cause: cause,
    );
  }

  factory NeoSekaiException.network({
    String? message,
    Object? cause,
  }) {
    return NeoSekaiException(
      kind: NeoSekaiErrorKind.network,
      message: message ?? '网络连接失败，请检查网络或代理设置后重试',
      cause: cause,
    );
  }

  factory NeoSekaiException.timeout({
    String? message,
    Object? cause,
  }) {
    return NeoSekaiException(
      kind: NeoSekaiErrorKind.timeout,
      message: message ?? '请求超时，请检查网络连接后重试',
      cause: cause,
    );
  }

  factory NeoSekaiException.invalidResponse({
    String? message,
    Object? cause,
  }) {
    return NeoSekaiException(
      kind: NeoSekaiErrorKind.invalidResponse,
      message: message ?? '服务器返回的数据格式异常',
      cause: cause,
    );
  }

  factory NeoSekaiException.disabled({
    String? message,
  }) {
    return NeoSekaiException(
      kind: NeoSekaiErrorKind.disabled,
      message: message ?? 'NeoSekai 功能当前未启用',
    );
  }

  factory NeoSekaiException.urlExpired({
    String? message,
    int? statusCode,
    Object? cause,
  }) {
    return NeoSekaiException(
      kind: NeoSekaiErrorKind.urlExpired,
      message: message ?? '媒体链接已过期，正在重新获取',
      statusCode: statusCode,
      cause: cause,
    );
  }

  final NeoSekaiErrorKind kind;
  final String message;
  final int? statusCode;
  final Object? cause;

  bool get isRetryable =>
      kind == NeoSekaiErrorKind.network ||
      kind == NeoSekaiErrorKind.timeout ||
      kind == NeoSekaiErrorKind.rateLimited ||
      kind == NeoSekaiErrorKind.serverError;

  bool get isUrlExpired => kind == NeoSekaiErrorKind.urlExpired;

  bool get isNotFound => kind == NeoSekaiErrorKind.notFound404;

  bool get isBlocked => kind == NeoSekaiErrorKind.blocked403;

  @override
  String toString() {
    final codePart = statusCode != null ? ', status=$statusCode' : '';
    return 'NeoSekaiException($kind$codePart): $message';
  }
}
