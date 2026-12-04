import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/request/core/network_config.dart';

void main() {
  group('NetworkConfig.isLanOrLoopbackHost', () {
    test('回环与局域网地址识别为内网', () {
      for (final host in [
        'localhost',
        '127.0.0.1',
        '192.168.1.20',
        '192.168.0.1',
        '10.0.0.5',
        '172.16.3.4',
        '172.31.255.254',
        '169.254.1.1',
      ]) {
        expect(NetworkConfig.isLanOrLoopbackHost(host), isTrue, reason: host);
      }
    });

    test('Tailscale / CGNAT 网段识别为内网', () {
      for (final host in [
        '100.64.0.1',
        '100.64.28.69',
        '100.119.183.43',
        '100.127.255.255',
      ]) {
        expect(NetworkConfig.isLanOrLoopbackHost(host), isTrue, reason: host);
      }
    });

    test('内网后缀也识别为内网', () {
      for (final host in [
        'nas.local',
        'pc.lan',
        'desktop.tailnet.ts.net',
      ]) {
        expect(NetworkConfig.isLanOrLoopbackHost(host), isTrue, reason: host);
      }
    });

    test('公网地址不识别为内网', () {
      for (final host in [
        'api.dandanplay.net',
        '8.8.8.8',
        '1.1.1.1',
        '172.32.0.1',
        '100.128.0.1',
        '11.0.0.1',
        '',
      ]) {
        expect(NetworkConfig.isLanOrLoopbackHost(host), isFalse, reason: host);
      }
    });

    test('shouldBypassProxy 用 host 判断，端口与路径不参与', () {
      const config = NetworkConfig(proxyHost: '127.0.0.1', proxyPort: 7890);
      expect(
        config.shouldBypassProxy(Uri.parse('http://192.168.1.20:9321/api/v2')),
        isTrue,
      );
      expect(
        config.shouldBypassProxy(Uri.parse('http://100.119.183.43:9321/')),
        isTrue,
      );
      expect(
        config.shouldBypassProxy(Uri.parse('https://api.dandanplay.net/api/v2')),
        isFalse,
      );
    });

    test('内网地址的 proxyForUri 返回 null，公网地址仍走代理', () {
      const config = NetworkConfig(proxyHost: '127.0.0.1', proxyPort: 7890);
      expect(
        config.proxyForUri(Uri.parse('http://192.168.1.20:9321/x')),
        isNull,
      );
      expect(
        config.proxyForUri(Uri.parse('https://api.dandanplay.net/x')),
        Uri.parse('http://127.0.0.1:7890'),
      );
    });
  });
}
