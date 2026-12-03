enum JellyfinErrorKind {
  unconfigured,
  invalidUrl,
  network,
  timeout,
  unauthorized,
  forbidden,
  notFound,
  serverError,
  invalidResponse,
  unknown,
}

class JellyfinException implements Exception {
  const JellyfinException(
    this.message, {
    required this.kind,
    this.statusCode,
    this.cause,
  });

  final String message;
  final JellyfinErrorKind kind;
  final int? statusCode;
  final Object? cause;

  @override
  String toString() => message;
}
