/// Error categories for self-hosted manga servers (Komga & Kavita).
enum MangaServerErrorKind {
  unconfigured,
  invalidUrl,
  network,
  timeout,
  tlsCertificate,
  unauthorized,
  forbidden,
  notFound,
  serverError,
  invalidResponse,
  unsupportedFormat,
  unknown,
}

/// Domain exception raised by Komga / Kavita clients and [MangaServerService].
///
/// Messages are always user-friendly Chinese strings and never embed raw
/// passwords, API keys, or JWTs.
class MangaServerException implements Exception {
  const MangaServerException(
    this.message, {
    required this.kind,
    this.statusCode,
    this.cause,
  });

  final String message;
  final MangaServerErrorKind kind;
  final int? statusCode;
  final Object? cause;

  bool get isAuthError =>
      kind == MangaServerErrorKind.unauthorized ||
      kind == MangaServerErrorKind.forbidden;

  bool get isConnectivityError =>
      kind == MangaServerErrorKind.network ||
      kind == MangaServerErrorKind.timeout;

  bool get isTlsError => kind == MangaServerErrorKind.tlsCertificate;

  @override
  String toString() => message;
}
