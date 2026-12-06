import 'dart:io';

import 'package:dio/io.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/network/proxy_utils.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/network/system_proxy_service.dart';
import 'package:kazumi/services/storage/storage.dart';

class NetworkConfig {
  const NetworkConfig({
    this.connectTimeout = const Duration(seconds: 12),
    this.receiveTimeout = const Duration(seconds: 12),
    this.sendTimeout,
    this.proxyHost,
    this.proxyPort,
    this.allowBadCertificates = false,
    this.enableLog = true,
  });

  final Duration connectTimeout;
  final Duration receiveTimeout;
  final Duration? sendTimeout;
  final String? proxyHost;
  final int? proxyPort;
  final bool allowBadCertificates;
  final bool enableLog;

  bool get hasProxy => proxyHost != null && proxyPort != null;

  /// 局域网 / 回环 / Tailscale（CGNAT）地址一律不走代理。
  ///
  /// 原因：手机开关「全局代理」或系统代理时，请求 `192.168.x.x:9321` 这类地址
  /// 会被代理接管，代理端当然到不了你的内网，表现就是「自建弹幕服务连接失败」。
  /// 这些地址本来就只在本地网络内可达，直连是唯一正确做法。
  static bool isLanOrLoopbackHost(String host) {
    var h = host.trim().toLowerCase();
    if (h.isEmpty) return false;
    if (h.startsWith('[') && h.endsWith(']') && h.length > 2) {
      h = h.substring(1, h.length - 1);
    }
    while (h.endsWith('.')) {
      h = h.substring(0, h.length - 1);
    }
    if (h.isEmpty) return false;
    if (h == 'localhost' ||
        h == '::1' ||
        h.endsWith('.local') ||
        h.endsWith('.localhost') ||
        h.endsWith('.lan') ||
        h.endsWith('.ts.net')) {
      return true;
    }

    final zoneIndex = h.indexOf('%');
    final ipCandidate = zoneIndex >= 0 ? h.substring(0, zoneIndex) : h;
    final addr = InternetAddress.tryParse(ipCandidate);
    if (addr == null) {
      return false;
    }
    if (addr.type == InternetAddressType.IPv4) {
      final bytes = addr.rawAddress;
      if (bytes.length != 4) return false;
      final a = bytes[0];
      final b = bytes[1];
      if (a == 127 || a == 10) return true;
      if (a == 192 && b == 168) return true;
      if (a == 172 && b >= 16 && b <= 31) return true;
      // Tailscale / CGNAT 100.64.0.0/10
      if (a == 100 && b >= 64 && b <= 127) return true;
      if (a == 169 && b == 254) return true; // link-local
      return false;
    }
    if (addr.type == InternetAddressType.IPv6) {
      if (addr.isLoopback) return true;
      final bytes = addr.rawAddress;
      if (bytes.length != 16) return false;
      // IPv4-mapped IPv6 (::ffff:a.b.c.d)
      var isV4Mapped = true;
      for (var i = 0; i < 10; i++) {
        if (bytes[i] != 0) {
          isV4Mapped = false;
          break;
        }
      }
      if (isV4Mapped && bytes[10] == 0xff && bytes[11] == 0xff) {
        return isLanOrLoopbackHost(
          '${bytes[12]}.${bytes[13]}.${bytes[14]}.${bytes[15]}',
        );
      }
      // IPv6 ULA fc00::/7 (含 Tailscale fd7a:115c:a1e0::/48) 与链路本地 fe80::/10
      if ((bytes[0] & 0xfe) == 0xfc) return true;
      if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) return true;
    }
    return false;
  }

  bool shouldBypassProxy(Uri uri) =>
      isLanOrLoopbackHost(uri.host) ||
      ServiceHostRegistry.instance.isManagedNonPublicHost(uri.host);

  Uri? proxyForUri(Uri uri) {
    if (shouldBypassProxy(uri)) return null;
    if (hasProxy) return Uri(scheme: 'http', host: proxyHost, port: proxyPort);
    if (Platform.isWindows) {
      final proxy = SystemProxyService.findProxy(uri);
      if (proxy.startsWith('PROXY ')) {
        return Uri.parse('http://${proxy.substring(6)}');
      }
    }
    return null;
  }

  HttpClient createHttpClient() {
    final client = HttpClient();
    if (hasProxy) {
      client.findProxy = (uri) =>
          shouldBypassProxy(uri) ? 'DIRECT' : 'PROXY $proxyHost:$proxyPort';
    } else if (Platform.isWindows) {
      client.findProxy =
          (uri) => shouldBypassProxy(uri) ? 'DIRECT' : SystemProxyService.findProxy(uri);
    }
    if (allowBadCertificates) {
      client.badCertificateCallback = (cert, host, port) => true;
    }
    return client;
  }

  IOHttpClientAdapter createAdapter() =>
      IOHttpClientAdapter(createHttpClient: createHttpClient);

  NetworkConfig copyWith({
    Duration? connectTimeout,
    Duration? receiveTimeout,
    Duration? sendTimeout,
    String? proxyHost,
    int? proxyPort,
    bool? clearProxy,
    bool? allowBadCertificates,
    bool? enableLog,
  }) {
    final shouldClearProxy = clearProxy ?? false;
    return NetworkConfig(
      connectTimeout: connectTimeout ?? this.connectTimeout,
      receiveTimeout: receiveTimeout ?? this.receiveTimeout,
      sendTimeout: sendTimeout ?? this.sendTimeout,
      proxyHost: shouldClearProxy ? null : proxyHost ?? this.proxyHost,
      proxyPort: shouldClearProxy ? null : proxyPort ?? this.proxyPort,
      allowBadCertificates: allowBadCertificates ?? this.allowBadCertificates,
      enableLog: enableLog ?? this.enableLog,
    );
  }

  static NetworkConfig fromSettings({
    Duration connectTimeout = const Duration(seconds: 12),
    Duration receiveTimeout = const Duration(seconds: 12),
    Duration? sendTimeout,
  }) {
    final bool proxyEnable = GStorage.getSetting(SettingsKeys.proxyEnable);
    if (!proxyEnable) {
      return NetworkConfig(
        connectTimeout: connectTimeout,
        receiveTimeout: receiveTimeout,
        sendTimeout: sendTimeout,
      );
    }

    final proxyUrl = GStorage.getSetting(SettingsKeys.proxyUrl);
    final parsed = ProxyUtils.parseProxyUrl(proxyUrl);
    if (parsed == null) {
      KazumiLogger().w('Proxy: 代理地址格式错误或为空');
      return NetworkConfig(
        connectTimeout: connectTimeout,
        receiveTimeout: receiveTimeout,
        sendTimeout: sendTimeout,
      );
    }

    return NetworkConfig(
      connectTimeout: connectTimeout,
      receiveTimeout: receiveTimeout,
      sendTimeout: sendTimeout,
      proxyHost: parsed.$1,
      proxyPort: parsed.$2,
      allowBadCertificates: true,
    );
  }
}
