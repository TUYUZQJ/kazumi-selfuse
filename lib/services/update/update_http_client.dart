import 'dart:io';
import 'dart:typed_data';

import 'package:kazumi/request/core/network_config.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/network/system_proxy_service.dart';
import 'package:kazumi/services/storage/storage.dart';

bool isUpdatePrivateOrLoopbackHost(String host) {
  var cleaned = host.trim().toLowerCase();
  if (cleaned.isEmpty) {
    return false;
  }

  while (cleaned.endsWith('.')) {
    cleaned = cleaned.substring(0, cleaned.length - 1);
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
      _hasDomainSuffix(cleaned, '.localhost') ||
      _hasDomainSuffix(cleaned, '.local') ||
      _hasDomainSuffix(cleaned, '.lan') ||
      _hasDomainSuffix(cleaned, '.ts.net')) {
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

bool shouldBypassUpdateProxy(Uri uri) =>
    isUpdatePrivateOrLoopbackHost(uri.host) ||
    ServiceHostRegistry.instance.isManagedNonPublicHost(uri.host);

HttpClient createUpdateHttpClient(
  Uri targetUri, {
  Duration connectionTimeout = const Duration(seconds: 10),
}) {
  if (shouldBypassUpdateProxy(targetUri)) {
    final client = HttpClient();
    client.findProxy = (_) => 'DIRECT';
    client.connectionTimeout = connectionTimeout;
    return client;
  }

  if (GStorage.isSettingReady) {
    final networkConfig = NetworkConfig.fromSettings(
      connectTimeout: connectionTimeout,
    );
    final client = networkConfig.createHttpClient();
    if (networkConfig.hasProxy) {
      final proxy =
          'PROXY ${networkConfig.proxyHost}:${networkConfig.proxyPort}';
      client.findProxy =
          (uri) => shouldBypassUpdateProxy(uri) ? 'DIRECT' : proxy;
    } else if (Platform.isWindows) {
      client.findProxy = (uri) => shouldBypassUpdateProxy(uri)
          ? 'DIRECT'
          : SystemProxyService.findProxy(uri);
    } else {
      client.findProxy = (uri) => shouldBypassUpdateProxy(uri)
          ? 'DIRECT'
          : HttpClient.findProxyFromEnvironment(uri);
    }
    client.connectionTimeout = connectionTimeout;
    return client;
  }

  final client = HttpClient();
  client.findProxy = (uri) => shouldBypassUpdateProxy(uri)
      ? 'DIRECT'
      : HttpClient.findProxyFromEnvironment(uri);
  client.connectionTimeout = connectionTimeout;
  return client;
}

bool _hasDomainSuffix(String host, String suffix) {
  return host.length > suffix.length && host.endsWith(suffix);
}

bool _isPrivateOrLoopbackIPv4(Uint8List bytes) {
  if (bytes.length != 4) {
    return false;
  }
  final b0 = bytes[0];
  final b1 = bytes[1];
  // 127.0.0.0/8 (loopback)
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
  // 100.64.0.0/10 (RFC 6598 CGNAT / Tailscale: 100.64.0.0 - 100.127.255.255)
  if (b0 == 100 && b1 >= 64 && b1 <= 127) {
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
  // fe80::/10 (link-local)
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
