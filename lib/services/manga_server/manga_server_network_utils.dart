import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:kazumi/request/core/network_config.dart';
import 'package:kazumi/services/network/image_file_response.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/network/system_proxy_service.dart';

/// Returns true if [host] is a loopback, RFC1918 LAN, Tailscale/CGNAT
/// (`100.64.0.0/10`), link-local, IPv6 ULA, or local mDNS/Tailnet domain.
bool isMangaServerPrivateOrLoopbackHost(String host) {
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

bool shouldBypassMangaServerProxy(Uri uri) =>
    isMangaServerPrivateOrLoopbackHost(uri.host) ||
    ServiceHostRegistry.instance.isManagedNonPublicHost(uri.host);

bool _isPrivateOrLoopbackIPv4(Uint8List bytes) {
  if (bytes.length != 4) return false;
  final b0 = bytes[0];
  final b1 = bytes[1];
  if (b0 == 127) return true; // 127.0.0.0/8 loopback
  if (b0 == 10) return true; // 10.0.0.0/8 RFC1918
  if (b0 == 172 && b1 >= 16 && b1 <= 31) return true; // 172.16.0.0/12
  if (b0 == 192 && b1 == 168) return true; // 192.168.0.0/16
  if (b0 == 100 && b1 >= 64 && b1 <= 127) return true; // 100.64.0.0/10 Tailscale
  if (b0 == 169 && b1 == 254) return true; // 169.254.0.0/16 link-local
  return false;
}

bool _isPrivateOrLoopbackIPv6(InternetAddress address) {
  if (address.isLoopback) return true;
  final bytes = address.rawAddress;
  if (bytes.length != 16) return false;
  if ((bytes[0] & 0xfe) == 0xfc) return true; // fc00::/7 ULA
  if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) return true; // fe80::/10
  var isIpv4Mapped = bytes[10] == 0xff && bytes[11] == 0xff;
  for (var i = 0; isIpv4Mapped && i < 10; i++) {
    if (bytes[i] != 0) isIpv4Mapped = false;
  }
  if (isIpv4Mapped) {
    return _isPrivateOrLoopbackIPv4(Uint8List.sublistView(bytes, 12, 16));
  }
  return false;
}

/// Validates and normalizes a manga server base URL.
///
/// - Accepts `http://` and `https://` with optional reverse-proxy subpaths
///   (e.g. `https://home.example.com/komga`).
/// - Rejects query strings, fragments, and whitespace.
/// - Strips embedded `user:pass@` credentials so secrets never persist inside
///   non-sensitive server profiles or portable backups.
/// - Strips trailing slashes.
String? normalizeMangaServerBaseUrl(String rawUrl) {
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

/// Normalizes and deduplicates an ordered list of candidate server URLs while
/// preserving priority order.
List<String> normalizeMangaServerUrls(
  Iterable<String> rawUrls, {
  bool keepInvalid = false,
}) {
  final result = <String>[];
  final seen = <String>{};
  for (final raw in rawUrls) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) continue;
    final normalized = normalizeMangaServerBaseUrl(trimmed);
    final candidate = normalized ?? (keepInvalid ? trimmed : null);
    if (candidate == null || candidate.isEmpty) continue;
    if (seen.add(candidate)) {
      result.add(candidate);
    }
  }
  return List<String>.unmodifiable(result);
}

/// Joins a normalized [baseUrl] (which may include a subpath like `/komga`)
/// with an API [path] (such as `/api/v1/libraries`) and optional
/// [queryParameters].
String joinMangaServerUrl(
  String baseUrl,
  String path, {
  Map<String, String>? queryParameters,
}) {
  var cleanBase = baseUrl.trim();
  while (cleanBase.endsWith('/')) {
    cleanBase = cleanBase.substring(0, cleanBase.length - 1);
  }
  final cleanPath = path.startsWith('/') ? path : '/$path';
  final uri = Uri.parse('$cleanBase$cleanPath');
  if (queryParameters == null || queryParameters.isEmpty) {
    return uri.toString();
  }
  return uri.replace(queryParameters: queryParameters).toString();
}

/// Creates a `dart:io` [HttpClient] configured for self-hosted manga servers:
/// - Automatically bypasses HTTP proxies for LAN / Tailscale / loopback hosts.
/// - Respects Kazumi proxy settings for public hosts.
/// - Accepts self-signed / untrusted TLS certificates when
///   [allowInsecureTls] is `true`.
HttpClient createMangaServerHttpClient(
  Uri targetUri, {
  bool allowInsecureTls = false,
  Duration connectionTimeout = const Duration(seconds: 8),
}) {
  HttpClient client;
  if (shouldBypassMangaServerProxy(targetUri)) {
    client = HttpClient();
    client.findProxy = (_) => 'DIRECT';
  } else {
    final networkConfig = NetworkConfig.fromSettings();
    client = networkConfig.createHttpClient();
    if (networkConfig.hasProxy) {
      final proxy =
          'PROXY ${networkConfig.proxyHost}:${networkConfig.proxyPort}';
      client.findProxy = (uri) =>
          shouldBypassMangaServerProxy(uri) ? 'DIRECT' : proxy;
    } else if (Platform.isWindows) {
      client.findProxy = (uri) => shouldBypassMangaServerProxy(uri)
          ? 'DIRECT'
          : SystemProxyService.findProxy(uri);
    } else {
      client.findProxy = (uri) => shouldBypassMangaServerProxy(uri)
          ? 'DIRECT'
          : HttpClient.findProxyFromEnvironment(uri);
    }
  }

  client.connectionTimeout = connectionTimeout;
  if (allowInsecureTls) {
    client.badCertificateCallback =
        (X509Certificate cert, String host, int port) => true;
  }
  return client;
}

/// Creates a [Dio] instance configured with LAN proxy bypass and optional
/// self-signed certificate acceptance.
Dio createMangaServerDio(
  String baseUrl, {
  required bool allowInsecureTls,
  Duration connectTimeout = const Duration(seconds: 10),
  Duration receiveTimeout = const Duration(seconds: 20),
  Duration sendTimeout = const Duration(seconds: 10),
}) {
  final cleanBase = normalizeMangaServerBaseUrl(baseUrl) ?? baseUrl.trim();
  final uri = Uri.parse(cleanBase);
  final dio = Dio(
    BaseOptions(
      baseUrl: cleanBase,
      connectTimeout: connectTimeout,
      receiveTimeout: receiveTimeout,
      sendTimeout: sendTimeout,
      headers: const <String, dynamic>{'Accept': 'application/json'},
      responseType: ResponseType.json,
      validateStatus: (_) => true,
    ),
  );
  dio.httpClientAdapter = IOHttpClientAdapter(
    createHttpClient: () => createMangaServerHttpClient(
      uri,
      allowInsecureTls: allowInsecureTls,
      connectionTimeout: connectTimeout,
    ),
  );
  return dio;
}

/// Strips sensitive query values such as `apiKey` before logging or displaying
/// a URL.
String redactMangaServerUrlForDisplay(String rawUrl) {
  final uri = Uri.tryParse(rawUrl);
  if (uri == null || uri.queryParameters.isEmpty) {
    return rawUrl;
  }
  final filtered = <String, String>{};
  for (final entry in uri.queryParameters.entries) {
    final lower = entry.key.toLowerCase();
    if (lower == 'apikey' || lower == 'api_key' || lower == 'token') {
      continue;
    }
    filtered[entry.key] = entry.value;
  }
  return uri
      .replace(
        userInfo: '',
        queryParameters: filtered.isEmpty ? null : filtered,
      )
      .toString();
}

/// CacheManager [FileService] honoring LAN proxy bypass and per-server
/// [allowInsecureTls] settings for cover thumbnails.
class MangaServerImageFileService extends FileService {
  MangaServerImageFileService({required this.allowInsecureTls});

  final bool allowInsecureTls;
  final Set<http.Client> _clients = <http.Client>{};
  bool _closed = false;

  void close() {
    _closed = true;
    for (final client in _clients) {
      client.close();
    }
    _clients.clear();
  }

  @override
  Future<FileServiceResponse> get(
    String url, {
    Map<String, String>? headers,
  }) async {
    if (_closed) {
      throw StateError('MangaServerImageFileService is closed');
    }

    final uri = Uri.parse(url);
    final client = IOClient(
      createMangaServerHttpClient(
        uri,
        allowInsecureTls: allowInsecureTls,
      ),
    );
    _clients.add(client);

    final request = http.Request('GET', uri);
    if (headers != null) {
      request.headers.addAll(headers);
    }

    final http.StreamedResponse response;
    try {
      response = await client.send(request);
    } catch (_) {
      _release(client);
      rethrow;
    }

    return createImageFileResponse(
      response,
      contentLength: response.contentLength,
      onComplete: () => _release(client),
    );
  }

  void _release(http.Client client) {
    if (_clients.remove(client)) {
      client.close();
    }
  }
}

/// Separate strict and insecure-TLS [CacheManager] instances for remote manga
/// server thumbnails and covers.
class MangaServerImageCacheManager extends CacheManager with ImageCacheManager {
  static const String strictKey = 'mangaServerImageCacheStrict';
  static const String insecureKey = 'mangaServerImageCacheInsecure';

  static final MangaServerImageCacheManager strict =
      MangaServerImageCacheManager._(
    strictKey,
    MangaServerImageFileService(allowInsecureTls: false),
  );

  static final MangaServerImageCacheManager insecure =
      MangaServerImageCacheManager._(
    insecureKey,
    MangaServerImageFileService(allowInsecureTls: true),
  );

  static MangaServerImageCacheManager forTls({
    required bool allowInsecureTls,
  }) =>
      allowInsecureTls ? insecure : strict;

  MangaServerImageCacheManager._(String key, this._fileService)
      : super(Config(key, fileService: _fileService));

  final MangaServerImageFileService _fileService;

  @override
  Future<void> dispose() async {
    _fileService.close();
    await super.dispose();
  }
}
