import 'package:kazumi/utils/danmaku_server.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('normalizeDanmakuServerUrl', () {
    test('空串表示官方默认', () {
      expect(normalizeDanmakuServerUrl(''), '');
      expect(normalizeDanmakuServerUrl('   '), '');
    });

    test('缺少协议时补 http://', () {
      expect(
        normalizeDanmakuServerUrl('192.168.1.10:9321'),
        'http://192.168.1.10:9321',
      );
    });

    test('去掉结尾斜杠', () {
      expect(
        normalizeDanmakuServerUrl('http://192.168.1.10:9321///'),
        'http://192.168.1.10:9321',
      );
    });

    test('去掉结尾的 /api/v2', () {
      expect(
        normalizeDanmakuServerUrl('http://192.168.1.10:9321/api/v2'),
        'http://192.168.1.10:9321',
      );
      expect(
        normalizeDanmakuServerUrl('http://192.168.1.10:9321/api/v2/'),
        'http://192.168.1.10:9321',
      );
    });

    test('https 地址保持', () {
      expect(
        normalizeDanmakuServerUrl('https://danmu.example.com'),
        'https://danmu.example.com',
      );
    });
  });

  group('isOfficialDanmakuServer', () {
    test('官方地址与空串都算官方', () {
      expect(isOfficialDanmakuServer(officialDanmakuApiServer), isTrue);
      expect(isOfficialDanmakuServer(''), isTrue);
      expect(isOfficialDanmakuServer('https://api.dandanplay.net/'), isTrue);
    });

    test('自建地址不算官方', () {
      expect(isOfficialDanmakuServer('http://192.168.1.10:9321'), isFalse);
      expect(
        isOfficialDanmakuServer('https://danmu.example.com'),
        isFalse,
      );
    });
  });

  group('buildDanmakuRequestHeaders', () {
    test('自建服务不带签名头，有 token 时通过请求头传递', () {
      final headersNoToken = buildDanmakuRequestHeaders(
        base: 'http://192.168.1.10:9321',
        appId: 'should-not-be-used',
        appSecret: 'should-not-be-used',
        path: '/api/v2/bangumi/1',
        timestamp: 1700000000,
      );
      expect(headersNoToken.containsKey('X-AppId'), isFalse);
      expect(headersNoToken.containsKey('X-Signature'), isFalse);
      expect(headersNoToken.containsKey('X-Timestamp'), isFalse);
      expect(headersNoToken.containsKey('Authorization'), isFalse);
      expect(headersNoToken.containsKey('X-Token'), isFalse);
      expect(headersNoToken['user-agent'], isNotNull);

      final headersWithToken = buildDanmakuRequestHeaders(
        base: 'http://192.168.1.10:9321',
        appId: 'should-not-be-used',
        appSecret: 'should-not-be-used',
        path: '/api/v2/bangumi/1',
        token: 'my-self-token',
        timestamp: 1700000000,
      );
      expect(headersWithToken.containsKey('X-AppId'), isFalse);
      expect(headersWithToken.containsKey('X-Signature'), isFalse);
      expect(headersWithToken['Authorization'], 'Bearer my-self-token');
      expect(headersWithToken['X-Token'], 'my-self-token');
    });

    test('官方服务带完整签名头且不泄漏自建 token', () {
      final headers = buildDanmakuRequestHeaders(
        base: officialDanmakuApiServer,
        appId: 'appid-123',
        appSecret: 'secret-456',
        path: '/api/v2/bangumi/1',
        token: 'self-hosted-token-must-not-leak',
        timestamp: 1700000000,
      );
      expect(headers['X-AppId'], 'appid-123');
      expect(headers['X-Timestamp'], 1700000000);
      expect(headers['X-Auth'], 1);
      expect((headers['X-Signature'] as String).isNotEmpty, isTrue);
      expect(headers.containsKey('Authorization'), isFalse);
      expect(headers.containsKey('X-Token'), isFalse);
    });
  });

  group('mergeDanmakuTokenQuery', () {
    test('token 为空时不新增参数', () {
      final merged = mergeDanmakuTokenQuery({'anime': 'x'}, '');
      expect(merged, {'anime': 'x'});
    });

    test('token 非空时追加且不影响既有参数', () {
      final merged = mergeDanmakuTokenQuery(
        {'anime': 'x', 'v2': 'true'},
        'test-token-1234',
      );
      expect(merged['token'], 'test-token-1234');
      expect(merged['anime'], 'x');
      expect(merged['v2'], 'true');
    });

    test('null 查询参数下也能附加 token', () {
      final merged = mergeDanmakuTokenQuery(null, 't');
      expect(merged, {'token': 't'});
    });
  });
}
