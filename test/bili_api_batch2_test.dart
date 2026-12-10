import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Color;

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/pages/collect/collect_controller.dart';
import 'package:kazumi/pages/history/history_controller.dart';
import 'package:kazumi/pages/my/my_controller.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/repositories/collect_crud_repository.dart';
import 'package:kazumi/repositories/danmaku_shield_repository.dart';
import 'package:kazumi/repositories/download_repository.dart';
import 'package:kazumi/repositories/history_repository.dart';
import 'package:kazumi/request/core/dio_logger_interceptor.dart';
import 'package:kazumi/services/backup/backup_models.dart';
import 'package:kazumi/services/backup/backup_service.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_comment.dart';
import 'package:kazumi/services/bili/bili_danmaku.dart';
import 'package:kazumi/services/bili/bili_live.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_search.dart';
import 'package:kazumi/services/bili/bili_video.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/sync/webdav.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

typedef _StubResponder =
    Response<dynamic> Function(RequestOptions options);

/// 离线 Fake Dio 适配器：记录所有请求并按自定义处理函数返回响应。
class _FakeBiliAdapter implements HttpClientAdapter {
  _FakeBiliAdapter(this._handler);

  final _StubResponder _handler;
  final List<RequestOptions> requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final res = _handler(options);
    final headers = <String, List<String>>{};
    res.headers.forEach((name, values) {
      headers[name] = List<String>.from(values);
    });
    final statusCode = res.statusCode ?? 200;
    final data = res.data;
    if (data is List<int>) {
      return ResponseBody.fromBytes(data, statusCode, headers: headers);
    }
    if (data is String) {
      headers.putIfAbsent('content-type', () => ['application/json; charset=utf-8']);
      return ResponseBody.fromString(data, statusCode, headers: headers);
    }
    headers.putIfAbsent('content-type', () => ['application/json; charset=utf-8']);
    return ResponseBody.fromString(
      jsonEncode(data),
      statusCode,
      headers: headers,
    );
  }

  @override
  void close({bool force = false}) {}
}

Dio _buildStubDio(_FakeBiliAdapter adapter, {bool attachLogger = true}) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  if (attachLogger) {
    dio.interceptors.add(DioLoggerInterceptor());
  }
  return dio;
}

Response<dynamic> _jsonResponse(
  RequestOptions options,
  Map<String, dynamic> body, {
  int statusCode = 200,
  Map<String, List<String>> headers = const <String, List<String>>{},
}) {
  return Response<dynamic>(
    requestOptions: options,
    statusCode: statusCode,
    headers: Headers.fromMap(headers),
    data: body,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late PathProviderPlatform originalPathProvider;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('kazumi_bili_batch2_test_');
    originalPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPathProvider(tempDir.path);
    Hive.init(tempDir.path);
    await GStorage.init();
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPathProvider;
    for (var attempt = 0; attempt < 5; attempt++) {
      if (!await tempDir.exists()) break;
      try {
        await tempDir.delete(recursive: true);
        break;
      } on FileSystemException {
        if (attempt == 4) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  setUp(() async {
    for (final key in SettingsKeys.biliCredentialKeys) {
      await GStorage.putSetting(key, '');
    }
    await GStorage.putSetting(SettingsKeys.biliUserInfoCache, '');
    await GStorage.flushSettings();
  });

  group('WBI signing fixed vectors', () {
    test('extracts keys and computes official mixinKey and w_rid fixed vector', () {
      const imgUrl =
          'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png';
      const subUrl =
          'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png';

      final imgKey = BiliWbiSigner.extractKeyFromUrl(imgUrl);
      final subKey = BiliWbiSigner.extractKeyFromUrl(subUrl);
      expect(imgKey, '7cd084941338484aae1ad9425b84077c');
      expect(subKey, '4932caff0ff746eab6f01bf08b70ac45');

      final mixinKey = BiliWbiSigner.getMixinKey(imgKey + subKey);
      expect(mixinKey, 'ea1db124af3c7062474693fa704f4ff8');

      // 固定向量：使用 bilibili-API-collect wbi.md 官方示例密钥与参数 + 固定 wts
      const fixedWts = 1702204169;
      final signed = BiliWbiSigner.sign(
        const <String, Object?>{'foo': '114', 'bar': '514', 'baz': 1919810},
        imgKey: imgKey,
        subKey: subKey,
        wts: fixedWts,
      );

      const expectedBase = 'bar=514&baz=1919810&foo=114&wts=1702204169';
      const expectedFixedRid = '6149fdadf571698ca7e6a567265cd0ee';
      final expectedMd5 = md5
          .convert(utf8.encode('${expectedBase}ea1db124af3c7062474693fa704f4ff8'))
          .toString();

      expect(expectedMd5, expectedFixedRid);
      expect(signed.wRid, expectedFixedRid);
      expect(
        signed.queryString,
        'bar=514&baz=1919810&foo=114&wts=1702204169&w_rid=$expectedFixedRid',
      );
      expect(signed.params['w_rid'], expectedFixedRid);
      expect(signed.params['wts'], '1702204169');
    });

    test('filters !\x27()* characters and encodes spaces as %20 (never +)', () {
      const imgKey = '7cd084941338484aae1ad9425b84077c';
      const subKey = '4932caff0ff746eab6f01bf08b70ac45';
      final signed = BiliWbiSigner.sign(
        const <String, Object?>{
          'keyword': "初音 未来!'()*",
          'page': 1,
        },
        imgKey: imgKey,
        subKey: subKey,
        wts: 1700000000,
      );

      // 过滤掉 !'()*，且空格必须是 %20 而非 +
      expect(signed.params['keyword'], '初音 未来');
      expect(signed.queryString, contains('keyword=%E5%88%9D%E9%9F%B3%20%E6%9C%AA%E6%9D%A5'));
      expect(signed.queryString, isNot(contains('+')));

      final expectedBase =
          'keyword=%E5%88%9D%E9%9F%B3%20%E6%9C%AA%E6%9D%A5&page=1&wts=1700000000';
      final expectedRid = md5
          .convert(utf8.encode('${expectedBase}ea1db124af3c7062474693fa704f4ff8'))
          .toString();
      expect(signed.wRid, expectedRid);
    });

    test('client caches WBI keys and retries once after refreshing on -352', () async {
      var navCalls = 0;
      var searchCalls = 0;
      final adapter = _FakeBiliAdapter((options) {
        final path = options.uri.path;
        if (path == '/x/frontend/finger/spi') {
          return _jsonResponse(options, {
            'code': 0,
            'data': {'b_3': 'TEST-BUVID3-SPI-001'},
          });
        }
        if (path == '/x/web-interface/nav') {
          navCalls++;
          final img = navCalls == 1
              ? '7cd084941338484aae1ad9425b84077c'
              : 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
          final sub = navCalls == 1
              ? '4932caff0ff746eab6f01bf08b70ac45'
              : 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
          return _jsonResponse(options, {
            'code': -101,
            'data': {
              'isLogin': false,
              'wbi_img': {
                'img_url': 'https://i0.hdslb.com/bfs/wbi/$img.png',
                'sub_url': 'https://i0.hdslb.com/bfs/wbi/$sub.png',
              },
            },
          });
        }
        if (path == '/x/web-interface/wbi/search/type') {
          searchCalls++;
          if (searchCalls == 1) {
            return _jsonResponse(options, {'code': -352, 'message': '风控校验失败'});
          }
          return _jsonResponse(options, {
            'code': 0,
            'data': {'page': 1, 'pagesize': 20, 'numResults': 0, 'numPages': 0, 'result': []},
          });
        }
        return _jsonResponse(options, {'code': 0, 'data': {}});
      });

      final client = BiliClient(dio: _buildStubDio(adapter));
      final search = BiliSearchService(client);
      final page = await search.searchVideos('测试 空格');

      expect(page.items, isEmpty);
      expect(navCalls, 2);
      expect(searchCalls, 2);
      // 确认发往 B 站的 URL 保留了 %20 而非 +
      final searchReq = adapter.requests.last;
      expect(searchReq.uri.toString(), contains('%20'));
      expect(searchReq.uri.toString(), contains('w_rid='));
      expect(searchReq.uri.toString(), contains('wts='));
    });
  });

  group('QR login auth module, persistence, startup check, and secret hygiene', () {
    const fakeSessdata = 'FAKE_FIXTURE_sessdata_abc123%2Cdef456';
    const fakeJct = 'FAKE_FIXTURE_jct_112233';
    const fakeUid = '123456789';
    const fakeCkMd5 = 'FAKE_FIXTURE_ckmd5_445566';
    const fakeBuvid3 = 'FAKE-FIXTURE-buvid3-778899infoc';
    const fakeRefreshToken = 'FAKE_FIXTURE_refresh_aabbccdd';
    const fakeQrKey = 'FAKE_FIXTURE_qrkey_xyz123456';

    test('QR state machine transitions waiting -> scanned -> confirmed -> nav profile persisted', () async {
      final pollResponses = <Map<String, dynamic>>[
        {'code': 0, 'data': {'code': 86101, 'message': '未扫码'}},
        {'code': 0, 'data': {'code': 86090, 'message': '二维码已扫码未确认'}},
        {
          'code': 0,
          'data': {
            'code': 0,
            'message': '',
            'refresh_token': fakeRefreshToken,
            'url':
                'https://passport.biligame.com/x/passport-login/web/crossDomain?DedeUserID=$fakeUid&DedeUserID__ckMd5=$fakeCkMd5&SESSDATA=$fakeSessdata&bili_jct=$fakeJct',
          },
        },
      ];
      var pollIndex = 0;

      final adapter = _FakeBiliAdapter((options) {
        final path = options.uri.path;
        if (path == '/x/passport-login/web/qrcode/generate') {
          return _jsonResponse(options, {
            'code': 0,
            'data': {
              'url': 'https://passport.bilibili.com/h5-app/passport/login/scan?navhide=1&qrcode_key=$fakeQrKey',
              'qrcode_key': fakeQrKey,
            },
          });
        }
        if (path == '/x/passport-login/web/qrcode/poll') {
          final payload = pollResponses[pollIndex++];
          final isSuccess = (payload['data'] as Map)['code'] == 0;
          return _jsonResponse(
            options,
            payload,
            headers: isSuccess
                ? <String, List<String>>{
                    'set-cookie': <String>[
                      'SESSDATA=$fakeSessdata; Domain=.bilibili.com; Path=/; HttpOnly',
                      'bili_jct=$fakeJct; Domain=.bilibili.com; Path=/',
                      'DedeUserID=$fakeUid; Domain=.bilibili.com; Path=/',
                      'DedeUserID__ckMd5=$fakeCkMd5; Domain=.bilibili.com; Path=/',
                      'buvid3=$fakeBuvid3; Domain=.bilibili.com; Path=/',
                    ],
                  }
                : const <String, List<String>>{},
          );
        }
        if (path == '/x/web-interface/nav') {
          // 确认请求头中已经自动携带了登录后的 Cookie
          final cookieHeader = options.headers['Cookie']?.toString() ?? '';
          expect(cookieHeader, contains('SESSDATA=$fakeSessdata'));
          expect(cookieHeader, contains('bili_jct=$fakeJct'));
          return _jsonResponse(options, {
            'code': 0,
            'data': {
              'isLogin': true,
              'mid': 123456789,
              'uname': '测试大会员UP',
              'face': '//i0.hdslb.com/bfs/face/avatar.jpg',
              'level_info': {'current_level': 6},
              'vipType': 2,
              'vipStatus': 1,
              'vip': {
                'type': 2,
                'status': 1,
                'label': {'text': '年度大会员'},
              },
              'wbi_img': {
                'img_url': 'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png',
                'sub_url': 'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png',
              },
            },
          });
        }
        return _jsonResponse(options, {'code': 0, 'data': {}});
      });

      final capturedLogs = <String>[];
      await runZoned(
        () async {
          final auth = BiliAuthService(dio: _buildStubDio(adapter));
          final controller = BiliQrLoginController(auth);

          final session = await controller.startOrRefresh();
          expect(session, isNotNull);
          expect(controller.status, BiliQrLoginStatus.waiting);
          expect(controller.shouldContinuePolling, isTrue);

          final r1 = await controller.pollOnce();
          expect(r1.status, BiliQrLoginStatus.waiting);
          expect(controller.shouldContinuePolling, isTrue);

          final r2 = await controller.pollOnce();
          expect(r2.status, BiliQrLoginStatus.scanned);
          expect(controller.shouldContinuePolling, isTrue);

          final r3 = await controller.pollOnce();
          expect(r3.status, BiliQrLoginStatus.confirmed);
          expect(controller.shouldContinuePolling, isFalse);

          // nav 用户信息已同步写入并持久化
          expect(auth.isLoggedIn, isTrue);
          expect(auth.isVip, isTrue);
          expect(auth.currentUser?.uname, '测试大会员UP');
          expect(auth.currentUser?.level, 6);
          expect(auth.currentUser?.face, 'https://i0.hdslb.com/bfs/face/avatar.jpg');
          expect(auth.currentUser?.vipLabel, '年度大会员');
          expect(auth.client.cachedWbiKeys?.mixinKey, 'ea1db124af3c7062474693fa704f4ff8');

          // Cookie 持久化到 GStorage
          expect(GStorage.getSetting(SettingsKeys.biliSessdata), fakeSessdata);
          expect(GStorage.getSetting(SettingsKeys.biliJct), fakeJct);
          expect(GStorage.getSetting(SettingsKeys.biliDedeUserId), fakeUid);
          expect(GStorage.getSetting(SettingsKeys.biliDedeUserIdCkMd5), fakeCkMd5);
          expect(GStorage.getSetting(SettingsKeys.biliBuvid3), fakeBuvid3);
          expect(GStorage.getSetting(SettingsKeys.biliRefreshToken), fakeRefreshToken);

          // 任何 toString() 与日志输出均不得包含敏感 Cookie/Token
          final stringified = [
            session.toString(),
            r3.toString(),
            auth.credentials.toString(),
            ...capturedLogs,
          ].join('\n');
          for (final secret in const [
            fakeSessdata,
            fakeJct,
            fakeCkMd5,
            fakeBuvid3,
            fakeRefreshToken,
            fakeQrKey,
          ]) {
            expect(
              stringified,
              isNot(contains(secret)),
              reason: '敏感凭据 $secret 不得出现在日志或对象字符串中',
            );
          }
        },
        zoneSpecification: ZoneSpecification(
          print: (self, parent, zone, line) {
            capturedLogs.add(line);
          },
        ),
      );
    });

    test('QR expired state (86038) stops polling and refresh resets to waiting', () async {
      var generateCount = 0;
      final adapter = _FakeBiliAdapter((options) {
        if (options.uri.path == '/x/passport-login/web/qrcode/generate') {
          generateCount++;
          return _jsonResponse(options, {
            'code': 0,
            'data': {
              'url': 'https://passport.bilibili.com/qr/$generateCount',
              'qrcode_key': 'KEY_$generateCount',
            },
          });
        }
        if (options.uri.path == '/x/passport-login/web/qrcode/poll') {
          return _jsonResponse(options, {
            'code': 0,
            'data': {'code': 86038, 'message': '二维码已失效'},
          });
        }
        return _jsonResponse(options, {'code': 0, 'data': {}});
      });

      final auth = BiliAuthService(dio: _buildStubDio(adapter));
      final controller = BiliQrLoginController(auth);

      await controller.startOrRefresh();
      final expired = await controller.pollOnce();
      expect(expired.status, BiliQrLoginStatus.expired);
      expect(controller.shouldContinuePolling, isFalse);

      // 刷新二维码后重置为 waiting
      final refreshed = await controller.startOrRefresh();
      expect(refreshed?.url, 'https://passport.bilibili.com/qr/2');
      expect(controller.status, BiliQrLoginStatus.waiting);
      expect(controller.shouldContinuePolling, isTrue);
    });

    test('startup nav check auto-falls back to guest on expired cookie without crashing or looping', () async {
      await GStorage.putSetting(SettingsKeys.biliSessdata, fakeSessdata);
      await GStorage.putSetting(SettingsKeys.biliJct, fakeJct);
      await GStorage.putSetting(SettingsKeys.biliDedeUserId, fakeUid);
      await GStorage.putSetting(SettingsKeys.biliBuvid3, fakeBuvid3);
      await GStorage.flushSettings();

      var navCalls = 0;
      final adapter = _FakeBiliAdapter((options) {
        if (options.uri.path == '/x/web-interface/nav') {
          navCalls++;
          return _jsonResponse(options, {
            'code': -101,
            'message': '账号未登录',
            'data': {'isLogin': false},
          });
        }
        return _jsonResponse(options, {'code': 0, 'data': {}});
      });

      final auth = BiliAuthService(dio: _buildStubDio(adapter));
      expect(auth.isLoggedIn, isTrue);

      final result = await auth.validateSessionOnStartup();
      expect(result.isLoggedIn, isFalse);
      expect(result.expired, isTrue);
      expect(result.message, '登录已过期，请重新扫码');
      expect(auth.isLoggedIn, isFalse);
      expect(auth.currentUser, isNull);
      expect(auth.lastSessionNotice, '登录已过期，请重新扫码');
      // 登录 Cookie 已清空，但 buvid3 保留供游客态继续搜索
      expect(GStorage.getSetting(SettingsKeys.biliSessdata), isEmpty);
      expect(GStorage.getSetting(SettingsKeys.biliJct), isEmpty);
      expect(GStorage.getSetting(SettingsKeys.biliBuvid3), fakeBuvid3);
      expect(navCalls, 1);

      // 再次调用启动校验直接跳过网络请求（绝不死循环）
      final second = await auth.validateSessionOnStartup();
      expect(second.isLoggedIn, isFalse);
      expect(second.expired, isFalse);
      expect(navCalls, 1);
    });

    test('Bili cookies are marked sensitive and strictly excluded from both plaintext and encrypted backups', () async {
      for (final key in SettingsKeys.biliCredentialKeys) {
        expect(key.sensitive, isTrue, reason: '${key.name} 必须标记为 sensitive');
        expect(
          SettingsKeys.all,
          isNot(contains(key)),
          reason: '${key.name} 不得进入 SettingsKeys.all',
        );
        expect(
          BackupSchema.deviceLocalSettingKeys,
          contains(key.name),
          reason: '${key.name} 必须纳入 deviceLocalSettingKeys 以禁止跨设备备份',
        );
      }

      await GStorage.putSetting(SettingsKeys.biliSessdata, fakeSessdata);
      await GStorage.putSetting(SettingsKeys.biliJct, fakeJct);
      await GStorage.putSetting(SettingsKeys.biliDedeUserId, fakeUid);
      await GStorage.putSetting(SettingsKeys.biliDedeUserIdCkMd5, fakeCkMd5);
      await GStorage.putSetting(SettingsKeys.biliBuvid3, fakeBuvid3);
      await GStorage.putSetting(SettingsKeys.biliRefreshToken, fakeRefreshToken);
      await GStorage.flushSettings();

      final historyRepo = HistoryRepository(
        progressSyncAppender: ({
          required history,
          required episode,
          required road,
          required progressMs,
          required updatedAt,
        }) async {},
        deleteSyncAppender: (_) async {},
        clearSyncAppender: () async {},
      );
      final shieldRepo = DanmakuShieldRepository();
      final backupService = BackupService(
        pluginsController: PluginsController(),
        collectController: CollectController(CollectCrudRepository()),
        historyController: HistoryController(historyRepo),
        myController: MyController(
          historyRepo,
          DownloadRepository(),
          shieldRepo,
        ),
        danmakuShieldRepository: shieldRepo,
        jellyfinService: JellyfinService(),
        webDav: WebDav(),
        kdfIterations: 1000,
      );

      final plainJson = await backupService.exportBackupJson(
        BackupExportOptions(
          categories: {BackupCategory.settings},
          includeEncryptedSecrets: false,
        ),
      );
      final encryptedJson = await backupService.exportBackupJson(
        BackupExportOptions(
          categories: {BackupCategory.settings},
          includeEncryptedSecrets: true,
          passphrase: 'TestPass!2026',
        ),
      );

      for (final secret in const [
        fakeSessdata,
        fakeJct,
        fakeUid,
        fakeCkMd5,
        fakeBuvid3,
        fakeRefreshToken,
      ]) {
        expect(plainJson, isNot(contains(secret)));
        expect(encryptedJson, isNot(contains(secret)));
      }
      for (final key in SettingsKeys.biliCredentialKeys) {
        expect(plainJson, isNot(contains(key.name)));
      }
    });

    test('DioLoggerInterceptor and redactBiliSecrets redact Bili cookies and tokens', () {
      final uri = Uri.parse(
        'https://passport.bilibili.com/x/passport-login/web/qrcode/poll'
        '?qrcode_key=$fakeQrKey&SESSDATA=$fakeSessdata&bili_jct=$fakeJct',
      );
      final redacted = DioLoggerInterceptor.redactUri(uri);
      expect(redacted, isNot(contains(fakeQrKey)));
      expect(redacted, isNot(contains(fakeSessdata)));
      expect(redacted, isNot(contains(fakeJct)));
      expect(redacted, contains('FAKE%2A%2A%2A'));

      final rawLog =
          'Cookie: SESSDATA=$fakeSessdata; bili_jct=$fakeJct\n'
          'Set-Cookie: DedeUserID=$fakeUid; Path=/\n'
          'error refresh_token=$fakeRefreshToken';
      final scrubbed = redactBiliSecrets(rawLog, const [
        fakeSessdata,
        fakeJct,
        fakeRefreshToken,
      ]);
      expect(scrubbed, isNot(contains(fakeSessdata)));
      expect(scrubbed, isNot(contains(fakeJct)));
      expect(scrubbed, isNot(contains(fakeRefreshToken)));
      expect(scrubbed, contains('[REDACTED]'));
    });

    test('logout clears auth cookies while keeping buvid3 and offline startup preserves session', () async {
      await GStorage.putSetting(SettingsKeys.biliSessdata, fakeSessdata);
      await GStorage.putSetting(SettingsKeys.biliJct, fakeJct);
      await GStorage.putSetting(SettingsKeys.biliBuvid3, fakeBuvid3);
      await GStorage.flushSettings();

      final failingAdapter = _FakeBiliAdapter((options) {
        throw DioException.connectionTimeout(
          requestOptions: options,
          timeout: const Duration(seconds: 5),
        );
      });
      final auth = BiliAuthService(dio: _buildStubDio(failingAdapter));
      final offlineResult = await auth.validateSessionOnStartup();
      // 弱网/超时不应误踢登录
      expect(offlineResult.isLoggedIn, isTrue);
      expect(offlineResult.expired, isFalse);
      expect(GStorage.getSetting(SettingsKeys.biliSessdata), fakeSessdata);

      await auth.logout();
      expect(auth.isLoggedIn, isFalse);
      expect(GStorage.getSetting(SettingsKeys.biliSessdata), isEmpty);
      expect(GStorage.getSetting(SettingsKeys.biliJct), isEmpty);
      expect(GStorage.getSetting(SettingsKeys.biliBuvid3), fakeBuvid3);
    });
  });

  group('Video playurl (DASH separation, PCDN deprioritization, guest degradation)', () {
    test('parses DASH video+audio streams, prefers AVC and non-PCDN UPOS URLs', () async {
      final adapter = _FakeBiliAdapter((options) {
        if (options.uri.path == '/x/frontend/finger/spi') {
          return _jsonResponse(options, {'code': 0, 'data': {'b_3': 'BUVID-TEST'}});
        }
        if (options.uri.path == '/x/web-interface/nav') {
          return _jsonResponse(options, {
            'code': 0,
            'data': {
              'isLogin': true,
              'wbi_img': {
                'img_url': 'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png',
                'sub_url': 'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png',
              },
            },
          });
        }
        if (options.uri.path == '/x/player/wbi/playurl') {
          return _jsonResponse(options, {
            'code': 0,
            'data': {
              'quality': 80,
              'format': 'hdflv2',
              'timelength': 123000,
              'accept_quality': [112, 80, 64, 32, 16],
              'accept_description': ['高清 1080P+', '高清 1080P', '高清 720P', '清晰 480P', '流畅 360P'],
              'dash': {
                'video': [
                  {
                    'id': 80,
                    'baseUrl': 'https://xy123.mcdn.bilivideo.cn:4483/video-avc.m4s',
                    'backupUrl': ['https://upos-sz-mirrorcos.bilivideo.com/video-avc.m4s'],
                    'bandwidth': 2400000,
                    'mimeType': 'video/mp4',
                    'codecs': 'avc1.640028',
                    'width': 1920,
                    'height': 1080,
                    'frameRate': '30.000',
                    'codecid': 7,
                  },
                  {
                    'id': 80,
                    'baseUrl': 'https://upos-sz-mirrorcos.bilivideo.com/video-av1.m4s',
                    'bandwidth': 1800000,
                    'mimeType': 'video/mp4',
                    'codecs': 'av01.0.08M.08',
                    'width': 1920,
                    'height': 1080,
                    'codecid': 13,
                  },
                ],
                'audio': [
                  {
                    'id': 30216,
                    'baseUrl': 'https://upos-sz-mirrorcos.bilivideo.com/audio-64k.m4s',
                    'bandwidth': 64000,
                    'mimeType': 'audio/mp4',
                    'codecs': 'mp4a.40.2',
                  },
                  {
                    'id': 30280,
                    'baseUrl': 'https://upos-sz-mirrorcos.bilivideo.com/audio-192k.m4s',
                    'bandwidth': 192000,
                    'mimeType': 'audio/mp4',
                    'codecs': 'mp4a.40.2',
                  },
                ],
              },
            },
          });
        }
        return _jsonResponse(options, {'code': 0, 'data': {}});
      });

      final client = BiliClient(
        dio: _buildStubDio(adapter),
        credentialsProvider: () => const BiliCredentials(sessdata: 'OK_LOGIN'),
      );
      final videoService = BiliVideoService(client);
      final result = await videoService.fetchPlayUrl(
        bvid: 'BV1xx411c7m9',
        cid: 123456,
        preferredQn: 80,
      );

      expect(result.isDash, isTrue);
      expect(result.isGuestDegraded, isFalse);
      expect(result.videoStreams.length, 2);
      expect(result.audioStreams.length, 2);

      final selected = result.selectDashMedia(preferredQn: 80);
      expect(selected, isNotNull);
      // 优先选择 AVC(7) 且将 mcdn 降权到 UPOS 之后
      expect(selected!.video.codecid, 7);
      expect(selected.videoUrl, 'https://upos-sz-mirrorcos.bilivideo.com/video-avc.m4s');
      // 优先选择最高码率音频流
      expect(selected.audio?.id, 30280);
      expect(selected.audioUrl, 'https://upos-sz-mirrorcos.bilivideo.com/audio-192k.m4s');
      expect(selected.headers['Referer'], 'https://www.bilibili.com/');

      final descriptor = selected.toMediaKitDescriptor();
      expect(descriptor['videoUrl'], selected.videoUrl);
      expect(descriptor['audioUrl'], selected.audioUrl);
    });

    test('guest mode clamps high quality to 480P with explicit degradeReason and quality gating', () async {
      final adapter = _FakeBiliAdapter((options) {
        if (options.uri.path == '/x/frontend/finger/spi') {
          return _jsonResponse(options, {'code': 0, 'data': {'b_3': 'GUEST-BUVID'}});
        }
        if (options.uri.path == '/x/web-interface/nav') {
          return _jsonResponse(options, {
            'code': -101,
            'data': {
              'isLogin': false,
              'wbi_img': {
                'img_url': 'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png',
                'sub_url': 'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png',
              },
            },
          });
        }
        if (options.uri.path == '/x/player/wbi/playurl') {
          // 确认发往 B 站的 qn 已被游客上限收窄到 32
          expect(options.uri.queryParameters['qn'], '32');
          return _jsonResponse(options, {
            'code': 0,
            'data': {
              'quality': 32,
              'format': 'mp4',
              'timelength': 60000,
              'accept_quality': [112, 80, 64, 32, 16],
              'accept_description': ['1080P+', '1080P', '720P', '480P', '360P'],
              'durl': [
                {'order': 1, 'length': 60000, 'size': 1024000, 'url': 'https://upos.example/480p.mp4'},
              ],
            },
          });
        }
        return _jsonResponse(options, {'code': 0, 'data': {}});
      });

      final client = BiliClient(dio: _buildStubDio(adapter));
      final videoService = BiliVideoService(client);
      final result = await videoService.fetchPlayUrl(
        bvid: 'BV1xx411c7m9',
        cid: 123456,
        preferredQn: 80,
      );

      expect(result.quality, 32);
      expect(result.isGuestDegraded, isTrue);
      expect(result.degradeReason, contains('480P'));
      expect(result.degradeReason, contains('登录'));
      expect(result.durlSegments.single.url, 'https://upos.example/480p.mp4');

      // 校验各档清晰度权限门控（未登录 / 登录 / 大会员）
      final q480 = BiliQualityOption.forQn(32);
      final q1080 = BiliQualityOption.forQn(80);
      final q4k = BiliQualityOption.forQn(120);

      expect(q480.isAvailableFor(isLoggedIn: false, isVip: false), isTrue);
      expect(q1080.isAvailableFor(isLoggedIn: false, isVip: false), isFalse);
      expect(q1080.unavailableReason(isLoggedIn: false, isVip: false), contains('登录'));
      expect(q1080.isAvailableFor(isLoggedIn: true, isVip: false), isTrue);
      expect(q4k.isAvailableFor(isLoggedIn: true, isVip: false), isFalse);
      expect(q4k.unavailableReason(isLoggedIn: true, isVip: false), contains('大会员'));
      expect(q4k.isAvailableFor(isLoggedIn: true, isVip: true), isTrue);
    });
  });

  group('Search, Live, Comment cursor pagination, and Danmaku XML conversion', () {
    test('search strips HTML highlight tags and parses duration strings', () async {
      final adapter = _FakeBiliAdapter((options) {
        if (options.uri.path == '/x/frontend/finger/spi') {
          return _jsonResponse(options, {'code': 0, 'data': {'b_3': 'SEARCH-BUVID'}});
        }
        if (options.uri.path == '/x/web-interface/nav') {
          return _jsonResponse(options, {
            'code': -101,
            'data': {
              'isLogin': false,
              'wbi_img': {
                'img_url': 'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png',
                'sub_url': 'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png',
              },
            },
          });
        }
        if (options.uri.path == '/x/web-interface/wbi/search/type') {
          return _jsonResponse(options, {
            'code': 0,
            'data': {
              'page': 1,
              'pagesize': 20,
              'numResults': 50,
              'numPages': 3,
              'result': [
                {
                  'aid': 170001,
                  'bvid': 'BV17x411w7KC',
                  'title': '<em class="keyword">孤独摇滚</em> &amp; 吉他英雄',
                  'pic': '//i0.hdslb.com/bfs/archive/cover.jpg',
                  'duration': '12:34',
                  'author': '测试UP',
                  'mid': 42,
                  'play': 9988,
                  'video_review': 321,
                },
              ],
            },
          });
        }
        return _jsonResponse(options, {'code': 0, 'data': {}});
      });

      final client = BiliClient(dio: _buildStubDio(adapter));
      final search = BiliSearchService(client);
      final page = await search.searchVideos('孤独摇滚');

      expect(page.hasMore, isTrue);
      expect(page.items.length, 1);
      final item = page.items.single;
      expect(item.title, '孤独摇滚 & 吉他英雄');
      expect(item.cover, 'https://i0.hdslb.com/bfs/archive/cover.jpg');
      expect(item.duration, 12 * 60 + 34);
      expect(item.bvid, 'BV17x411w7KC');
    });

    test('live playInfo parses multi-protocol HLS/FLV streams with live referer', () async {
      final adapter = _FakeBiliAdapter((options) {
        if (options.uri.path == '/x/frontend/finger/spi') {
          return _jsonResponse(options, {'code': 0, 'data': {'b_3': 'LIVE-BUVID'}});
        }
        if (options.uri.path == '/xlive/web-room/v2/index/getRoomPlayInfo') {
          expect(options.headers['Referer'], 'https://live.bilibili.com/');
          return _jsonResponse(options, {
            'code': 0,
            'data': {
              'room_id': 21452505,
              'uid': 99999,
              'live_status': 1,
              'playurl_info': {
                'playurl': {
                  'g_qn_desc': [
                    {'qn': 10000, 'desc': '原画'},
                    {'qn': 400, 'desc': '蓝光'},
                  ],
                  'stream': [
                    {
                      'protocol_name': 'http_stream',
                      'format': [
                        {
                          'format_name': 'flv',
                          'codec': [
                            {
                              'codec_name': 'avc',
                              'current_qn': 10000,
                              'accept_qn': [10000, 400],
                              'base_url': '/live-bvc/room.flv',
                              'url_info': [
                                {'host': 'https://d1.bilivideo.com', 'extra': '?token=abc'},
                              ],
                            },
                          ],
                        },
                      ],
                    },
                    {
                      'protocol_name': 'http_hls',
                      'format': [
                        {
                          'format_name': 'fmp4',
                          'codec': [
                            {
                              'codec_name': 'avc',
                              'current_qn': 10000,
                              'accept_qn': [10000, 400],
                              'base_url': '/live-bvc/index.m3u8',
                              'url_info': [
                                {'host': 'https://d2.bilivideo.com', 'extra': '?sign=xyz'},
                              ],
                            },
                          ],
                        },
                      ],
                    },
                  ],
                },
              },
            },
          });
        }
        return _jsonResponse(options, {'code': 0, 'data': {}});
      });

      final client = BiliClient(dio: _buildStubDio(adapter));
      final live = BiliLiveService(client);
      final info = await live.fetchRoomPlayInfo(21452505);

      expect(info.isLive, isTrue);
      expect(info.streams.length, 2);
      expect(info.headers['Referer'], 'https://live.bilibili.com/');
      final preferredHls = info.selectPreferredStream(preferHls: true);
      expect(preferredHls?.protocolName, 'http_hls');
      expect(preferredHls?.url, 'https://d2.bilivideo.com/live-bvc/index.m3u8?sign=xyz');
      final preferredFlv = info.selectPreferredStream(preferHls: false);
      expect(preferredFlv?.protocolName, 'http_stream');
    });

    test('comment cursor pagination forwards pagination_str offset and parses sub-replies', () async {
      final commentQueries = <Map<String, String>>[];
      final adapter = _FakeBiliAdapter((options) {
        if (options.uri.path == '/x/frontend/finger/spi') {
          return _jsonResponse(options, {'code': 0, 'data': {'b_3': 'CMT-BUVID'}});
        }
        if (options.uri.path == '/x/web-interface/nav') {
          return _jsonResponse(options, {
            'code': -101,
            'data': {
              'isLogin': false,
              'wbi_img': {
                'img_url': 'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png',
                'sub_url': 'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png',
              },
            },
          });
        }
        if (options.uri.path == '/x/v2/reply/wbi/main') {
          commentQueries.add(options.uri.queryParameters);
          final isPage1 = commentQueries.length == 1;
          return _jsonResponse(options, {
            'code': 0,
            'data': {
              'cursor': {
                'all_count': 42,
                'is_end': !isPage1,
                'next': isPage1 ? 2 : 3,
                'mode': 3,
                'pagination_reply': {
                  'next_offset': isPage1 ? 'CURSOR_TOKEN_PAGE_2' : '',
                },
              },
              'top': {
                'upper': isPage1
                    ? {
                        'rpid': 9001,
                        'oid': 170001,
                        'type': 1,
                        'ctime': 1700000001,
                        'like': 999,
                        'rcount': 2,
                        'content': {'message': 'UP 主置顶评论'},
                        'member': {'mid': 1, 'uname': 'UP主', 'avatar': '//i0.hdslb.com/a.jpg'},
                      }
                    : null,
              },
              'replies': [
                {
                  'rpid': isPage1 ? 1001 : 1002,
                  'oid': 170001,
                  'type': 1,
                  'ctime': 1700000010,
                  'like': 88,
                  'rcount': 5,
                  'content': {'message': isPage1 ? '第一页主评论' : '第二页主评论'},
                  'member': {'mid': 10, 'uname': '观众A', 'avatar': '//i0.hdslb.com/b.jpg'},
                  'replies': [
                    {
                      'rpid': 2001,
                      'oid': 170001,
                      'root': 1001,
                      'parent': 1001,
                      'content': {'message': '楼中楼预览'},
                      'member': {'mid': 11, 'uname': '观众B', 'avatar': '//i0.hdslb.com/c.jpg'},
                    },
                  ],
                },
              ],
            },
          });
        }
        if (options.uri.path == '/x/v2/reply/reply') {
          return _jsonResponse(options, {
            'code': 0,
            'data': {
              'page': {'num': 1, 'size': 10, 'count': 15},
              'replies': [
                {
                  'rpid': 2001,
                  'oid': 170001,
                  'root': 1001,
                  'parent': 1001,
                  'content': {'message': '二级回复 1'},
                  'member': {'mid': 11, 'uname': '观众B', 'avatar': '//i0.hdslb.com/c.jpg'},
                },
              ],
            },
          });
        }
        return _jsonResponse(options, {'code': 0, 'data': {}});
      });

      final client = BiliClient(dio: _buildStubDio(adapter));
      final comments = BiliCommentService(client);

      final page1 = await comments.fetchComments(oid: 170001);
      expect(page1.totalCount, 42);
      expect(page1.topReplies.single.rpid, 9001);
      expect(page1.replies.single.previewReplies.single.message, '楼中楼预览');
      expect(page1.hasMore, isTrue);
      expect(page1.nextOffset, 'CURSOR_TOKEN_PAGE_2');

      final page2 = await comments.fetchComments(
        oid: 170001,
        nextCursor: page1.nextCursor,
        nextOffset: page1.nextOffset,
      );
      expect(page2.isEnd, isTrue);
      expect(page2.hasMore, isFalse);
      expect(page2.replies.single.message, '第二页主评论');
      expect(commentQueries[0]['pagination_str'], '{"offset":""}');
      expect(commentQueries[0]['seek_rpid'], '');
      expect(commentQueries[1]['pagination_str'], '{"offset":"CURSOR_TOKEN_PAGE_2"}');
      expect(commentQueries[1], isNot(contains('next')));
      expect(commentQueries[1], isNot(contains('seek_rpid')));

      await comments.fetchComments(
        oid: 170001,
        mode: BiliCommentService.modeLatest,
        nextCursor: 12,
      );
      expect(commentQueries[2]['mode'], '2');
      expect(commentQueries[2]['next'], '12');
      expect(commentQueries[2], isNot(contains('seek_rpid')));

      final subPage = await comments.fetchSubReplies(oid: 170001, rootRpid: 1001);
      expect(subPage.totalCount, 15);
      expect(subPage.hasMore, isTrue);
      expect(subPage.replies.single.message, '二级回复 1');
    });

    test('评论附件兼容单图、多图及两种表情字段', () {
      final multi = BiliCommentItem.fromJson({
        'content': {
          'pictures': [
            {'img_src': '//i0.hdslb.com/first.png'},
            {'img_src': 'http://i0.hdslb.com/second.png'},
            {'img_src': null},
            '无效图片',
          ],
          'picture': {'img_src': 'https://i0.hdslb.com/first.png'},
          'emote': {
            '[笑哭]': {'url': '//i0.hdslb.com/emote.png'},
          },
          'emots': {
            '[赞]': {'url': 'https://i0.hdslb.com/like.png'},
            '[坏数据]': 5,
          },
        },
      });
      expect(multi.imageUrls, [
        'https://i0.hdslb.com/first.png',
        'https://i0.hdslb.com/second.png',
      ]);
      expect(multi.emoteUrls, {
        '[笑哭]': 'https://i0.hdslb.com/emote.png',
        '[赞]': 'https://i0.hdslb.com/like.png',
      });
      for (final picture in [
        '//i0.hdslb.com/single.jpg',
        {'img_src': '//i0.hdslb.com/single.jpg'},
      ]) {
        final single = BiliCommentItem.fromJson({
          'content': {'picture': picture},
        });
        expect(single.message, isEmpty);
        expect(single.imageUrls, ['https://i0.hdslb.com/single.jpg']);
      }
    });

    test('danmaku XML decodes raw deflate, unescapes entities, converts to Kazumi DanmakuEntry', () async {
      const sampleXml = '''<?xml version="1.0" encoding="UTF-8"?><i>
        <d p="12.50000,5,25,16711680,1700000002,0,abc12345,2002">顶部红字 &lt;高能&gt;</d>
        <d p="3.25000,1,25,16777215,1700000001,0,def67890,2001">普通滚动 &amp; 哈哈</d>
        <d p="8.90000,4,25,65280,1700000003,0,fff00011,2003">底部绿字</d>
        <d p="bad_attr">应被跳过</d>
      </i>''';
      final rawDeflateBytes = ZLibEncoder(raw: true).convert(utf8.encode(sampleXml));

      final adapter = _FakeBiliAdapter((options) {
        if (options.uri.host == 'comment.bilibili.com') {
          return Response<dynamic>(
            requestOptions: options,
            statusCode: 200,
            data: rawDeflateBytes,
          );
        }
        return _jsonResponse(options, {'code': 0, 'data': {}});
      });

      final client = BiliClient(dio: _buildStubDio(adapter));
      final danmakuService = BiliDanmakuService(client);
      final entries = await danmakuService.fetchDanmakuEntries(123456);

      expect(entries.length, 3);
      // 已按出现时间升序排列
      expect(entries[0].time, closeTo(3.25, 0.001));
      expect(entries[0].type, 1); // 滚动
      expect(entries[0].message, '普通滚动 & 哈哈');
      expect(entries[0].color, const Color.fromARGB(255, 255, 255, 255));
      expect(entries[0].source, '[BiliBili]');

      expect(entries[1].time, closeTo(8.9, 0.001));
      expect(entries[1].type, 4); // 底部
      expect(entries[1].color, const Color.fromARGB(255, 0, 255, 0));

      expect(entries[2].time, closeTo(12.5, 0.001));
      expect(entries[2].type, 5); // 顶部
      expect(entries[2].message, '顶部红字 <高能>');
      expect(entries[2].color, const Color.fromARGB(255, 255, 0, 0));

      // 按秒分桶验证
      final buckets = BiliDanmakuService.groupDanmakuBySecond(entries);
      expect(buckets.keys, containsAll(<int>[3, 8, 12]));

      // 校验 gzip 压缩也能正常解码
      final gzipBytes = gzip.encode(utf8.encode(sampleXml));
      expect(BiliDanmakuService.decodeDanmakuXmlBytes(gzipBytes), contains('普通滚动'));
    });

    test('bangumi playurl unwraps video_info and flags preview-only restriction', () async {
      final adapter = _FakeBiliAdapter((options) {
        if (options.uri.path == '/x/frontend/finger/spi') {
          return _jsonResponse(options, {'code': 0, 'data': {'b_3': 'PGC-BUVID'}});
        }
        if (options.uri.path == '/pgc/player/web/v2/playurl') {
          return _jsonResponse(options, {
            'code': 0,
            'result': {
              'is_preview': 1,
              'video_info': {
                'quality': 32,
                'format': 'mp4',
                'timelength': 360000,
                'accept_quality': [80, 64, 32],
                'accept_description': ['1080P', '720P', '480P'],
                'durl': [
                  {'order': 1, 'length': 360000, 'size': 2048000, 'url': 'https://upos.example/preview.mp4'},
                ],
              },
            },
          });
        }
        return _jsonResponse(options, {'code': 0, 'data': {}});
      });

      final client = BiliClient(
        dio: _buildStubDio(adapter),
        credentialsProvider: () => const BiliCredentials(sessdata: 'NORMAL_USER'),
      );
      final video = BiliVideoService(client);
      final pgc = await video.fetchBangumiPlayUrl(epId: 700001, preferredQn: 80);

      expect(pgc.isGuestDegraded, isTrue);
      expect(pgc.degradeReason, contains('试看'));
      expect(pgc.durlSegments.single.url, 'https://upos.example/preview.mp4');
    });

    test('recommend feed falls back to popular on risk-control and danmaku falls back to list.so', () async {
      const fallbackXml = '<i><d p="1.5,1,25,16777215,1700000000,0,abcd,1">来自 list.so</d></i>';
      final adapter = _FakeBiliAdapter((options) {
        if (options.uri.path == '/x/frontend/finger/spi') {
          return _jsonResponse(options, {'code': 0, 'data': {'b_3': 'FB-BUVID'}});
        }
        if (options.uri.path == '/x/web-interface/nav') {
          return _jsonResponse(options, {
            'code': -101,
            'data': {
              'isLogin': false,
              'wbi_img': {
                'img_url': 'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png',
                'sub_url': 'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png',
              },
            },
          });
        }
        if (options.uri.path == '/x/web-interface/wbi/index/top/feed/rcmd') {
          return _jsonResponse(options, {'code': -352, 'message': '风控'});
        }
        if (options.uri.path == '/x/web-interface/popular') {
          return _jsonResponse(options, {
            'code': 0,
            'data': {
              'list': [
                {
                  'aid': 999,
                  'bvid': 'BV1popular999',
                  'cid': 888,
                  'title': '热门兜底视频',
                  'pic': '//i0.hdslb.com/p.jpg',
                  'duration': 90,
                  'pubdate': 1700000000,
                  'owner': {'mid': 1, 'name': 'UP'},
                  'stat': {'view': 10000},
                },
              ],
            },
          });
        }
        if (options.uri.host == 'comment.bilibili.com') {
          return _jsonResponse(options, {'error': 'gone'}, statusCode: 404);
        }
        if (options.uri.path == '/x/v1/dm/list.so') {
          return Response<dynamic>(
            requestOptions: options,
            statusCode: 200,
            data: ZLibEncoder(raw: true).convert(utf8.encode(fallbackXml)),
          );
        }
        return _jsonResponse(options, {'code': 0, 'data': {}});
      });

      final client = BiliClient(dio: _buildStubDio(adapter));
      final feed = await BiliSearchService(client).fetchRecommendFeed();
      expect(feed.single.bvid, 'BV1popular999');

      final danmakus = await BiliDanmakuService(client).fetchDanmakuEntries(888);
      expect(danmakus.single.message, '来自 list.so');
    });
  });
}
