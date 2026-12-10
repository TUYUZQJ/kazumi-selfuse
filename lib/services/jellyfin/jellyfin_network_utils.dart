import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:kazumi/request/core/network_config.dart';
import 'package:kazumi/services/network/image_file_response.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/network/system_proxy_service.dart';

bool isPrivateOrLoopbackHost(String host) {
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

bool shouldBypassJellyfinProxy(Uri uri) =>
    isPrivateOrLoopbackHost(uri.host) ||
    ServiceHostRegistry.instance.isManagedNonPublicHost(uri.host);

bool isTailscaleHost(String host) {
  final cleaned = host.toLowerCase().replaceFirst(RegExp(r'\.+$'), '');
  if (cleaned.endsWith('.ts.net')) return true;

  final address = InternetAddress.tryParse(cleaned);
  if (address == null || address.type != InternetAddressType.IPv4) return false;
  final bytes = address.rawAddress;
  return _isTailscaleIPv4(bytes[0], bytes[1]);
}

// Tailscale 使用的 IPv4 地址范围为 100.64.0.0/10。
bool _isTailscaleIPv4(int first, int second) =>
    first == 100 && second >= 64 && second <= 127;

bool _isPrivateOrLoopbackIPv4(Uint8List bytes) {
  if (bytes.length != 4) {
    return false;
  }
  final b0 = bytes[0];
  final b1 = bytes[1];
  // 127.0.0.0/8 (loopback, including 127.0.0.1)
  if (b0 == 127) {
    return true;
  }
  // 10.0.0.0/8 (RFC 1918)
  if (b0 == 10) {
    return true;
  }
  // 172.16.0.0/12 (RFC 1918: 172.16.0.0 - 172.31.255.255)
  if (b0 == 172 && b1 >= 16 && b1 <= 31) {
    return true;
  }
  // 192.168.0.0/16 (RFC 1918)
  if (b0 == 192 && b1 == 168) {
    return true;
  }
  if (_isTailscaleIPv4(b0, b1)) {
    return true;
  }
  // 169.254.0.0/16 (link-local)
  if (b0 == 169 && b1 == 254) {
    return true;
  }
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
  // fc00::/7 (Unique Local Address, including Tailscale fd7a:115c:a1e0::/48)
  if ((bytes[0] & 0xfe) == 0xfc) {
    return true;
  }
  // fe80::/10 (Link-local)
  if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) {
    return true;
  }
  // IPv4-mapped IPv6 ::ffff:a.b.c.d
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

String? normalizeJellyfinBaseUrl(String rawUrl) {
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

  var normalized = uri.toString();
  while (normalized.endsWith('/')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  return normalized.isEmpty ? null : normalized;
}

List<String> normalizeJellyfinServerUrls(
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
    final normalized = normalizeJellyfinBaseUrl(trimmed);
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

List<String> parseStoredJellyfinServerUrls(
  String rawStored, {
  String fallbackSingleUrl = '',
}) {
  final trimmedStored = rawStored.trim();
  if (trimmedStored.isNotEmpty) {
    try {
      final decoded = jsonDecode(trimmedStored);
      if (decoded is List) {
        final parsed = normalizeJellyfinServerUrls(
          decoded.whereType<String>(),
          keepInvalid: true,
        );
        if (parsed.isNotEmpty) {
          return parsed;
        }
      } else if (decoded is String && decoded.trim().isNotEmpty) {
        final parsed = normalizeJellyfinServerUrls(
          <String>[decoded],
          keepInvalid: true,
        );
        if (parsed.isNotEmpty) {
          return parsed;
        }
      }
    } catch (_) {
      final split = trimmedStored.split(RegExp(r'[\r\n,]+'));
      final parsed = normalizeJellyfinServerUrls(split, keepInvalid: true);
      if (parsed.isNotEmpty) {
        return parsed;
      }
    }
  }

  final fallback = fallbackSingleUrl.trim();
  if (fallback.isNotEmpty) {
    return normalizeJellyfinServerUrls(<String>[fallback], keepInvalid: true);
  }
  return const <String>[];
}

String encodeJellyfinServerUrls(Iterable<String> urls) {
  final normalized = normalizeJellyfinServerUrls(urls, keepInvalid: true);
  if (normalized.isEmpty) {
    return '';
  }
  return jsonEncode(normalized);
}

HttpClient createJellyfinHttpClient(
  Uri targetUri, {
  Duration connectionTimeout = const Duration(seconds: 8),
}) {
  if (shouldBypassJellyfinProxy(targetUri)) {
    final client = HttpClient();
    client.findProxy = (_) => 'DIRECT';
    client.connectionTimeout = connectionTimeout;
    return client;
  }

  final networkConfig = NetworkConfig.fromSettings();
  final client = networkConfig.createHttpClient();
  if (networkConfig.hasProxy) {
    final proxy = 'PROXY ${networkConfig.proxyHost}:${networkConfig.proxyPort}';
    client.findProxy = (uri) => shouldBypassJellyfinProxy(uri) ? 'DIRECT' : proxy;
  } else if (Platform.isWindows) {
    client.findProxy = (uri) => shouldBypassJellyfinProxy(uri)
        ? 'DIRECT'
        : SystemProxyService.findProxy(uri);
  } else {
    client.findProxy = (uri) => shouldBypassJellyfinProxy(uri)
        ? 'DIRECT'
        : HttpClient.findProxyFromEnvironment(uri);
  }
  client.connectionTimeout = connectionTimeout;
  return client;
}

class JellyfinImageFileService extends FileService {
  final _clients = <http.Client>{};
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
      throw StateError('Jellyfin image file service is closed');
    }

    final uri = Uri.parse(url);
    final client = IOClient(createJellyfinHttpClient(uri));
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

class JellyfinImageCacheManager extends CacheManager with ImageCacheManager {
  static const String key = 'jellyfinImageCache';

  static final JellyfinImageCacheManager instance =
      JellyfinImageCacheManager._(JellyfinImageFileService());

  JellyfinImageCacheManager._(this._fileService)
      : super(Config(key, fileService: _fileService));

  final JellyfinImageFileService _fileService;

  @override
  Future<void> dispose() async {
    _fileService.close();
    await super.dispose();
  }
}
