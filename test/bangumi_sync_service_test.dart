import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/pages/collect/collect_controller.dart';
import 'package:kazumi/repositories/collect_crud_repository.dart';
import 'package:kazumi/request/clients/bangumi_client.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/request/core/network_exception.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/sync/bangumi_sync_service.dart';
import 'package:kazumi/utils/bangumi_mirror_credentials.dart';
import 'package:logger/logger.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

void main() {
  final bangumi = BangumiSyncService();
  late Directory directory;
  late PathProviderPlatform originalPathProvider;
  late _BangumiAdapter adapter;

  setUpAll(() async {
    Logger.level = Level.off;
    directory = await Directory.systemTemp.createTemp('kazumi_bangumi_test_');
    originalPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(directory.path);
    Hive.init(directory.path);
    await GStorage.init();
  });

  setUp(() async {
    resetBangumiMirrorCredentialsProviderForTesting();
    bangumi.resetForTesting();
    await GStorage.putSetting(SettingsKeys.bangumiAccessToken, 'saved-token');
    await GStorage.putSetting(SettingsKeys.bangumiSyncEnable, true);
    await GStorage.putSetting(SettingsKeys.bangumiAcceleration, '');
    await GStorage.putSetting(SettingsKeys.enableBangumiProxy, false);
    await GStorage.collectibles.clear();
    DioFactory.reset();
    adapter = _BangumiAdapter();
    DioFactory.bangumiDio.httpClientAdapter.close();
    DioFactory.bangumiDio.httpClientAdapter = adapter;
  });

  tearDown(() {
    resetBangumiMirrorCredentialsProviderForTesting();
  });

  tearDownAll(() async {
    DioFactory.bangumiDio.close(force: true);
    DioFactory.reset();
    await Hive.close();
    PathProviderPlatform.instance = originalPathProvider;
    final testRoot = directory.absolute.path;
    expect(testRoot.startsWith(Directory.systemTemp.absolute.path), isTrue);
    expect(directory.uri.pathSegments.where((part) => part.isNotEmpty).last,
        startsWith('kazumi_bangumi_test_'));
    await directory.delete(recursive: true);
  });

  test('startup connection failure preserves enabled preference and can retry',
      () async {
    adapter.respond = (request) => throw DioException(
          requestOptions: request,
          type: DioExceptionType.connectionTimeout,
        );
    await expectLater(bangumi.ping(), throwsA(isA<NetworkException>()));
    expect(GStorage.getSetting(SettingsKeys.bangumiSyncEnable), isTrue);
    expect(bangumi.initialized, isFalse);
    expect(bangumi.isConnecting, isFalse);
    expect(bangumi.lastError, contains('超时'));

    adapter.respond = (_) async => _user();
    await bangumi.ping();
    expect(bangumi.initialized, isTrue);
    expect(bangumi.username, 'saved-user');
    expect(bangumi.lastError, isNull);
  });

  test('enabling sends authorization while sync is disabled', () async {
    await GStorage.putSetting(SettingsKeys.bangumiSyncEnable, false);
    await bangumi.setEnabled(true);
    expect(
        adapter.requests.single.headers['Authorization'], 'Bearer saved-token');
    expect(GStorage.getSetting(SettingsKeys.bangumiSyncEnable), isTrue);
  });

  group('Bangumi API mirror routing with ECH image acceleration', () {
    late String previousImageAcceleration;

    setUp(() async {
      previousImageAcceleration = GStorage.getSetting<String>(
        SettingsKeys.imageAcceleration,
      );
      await GStorage.putSetting(SettingsKeys.imageAcceleration, 'ech');
      await GStorage.putSetting(SettingsKeys.bangumiAcceleration, 'mirror');
      await GStorage.putSetting(SettingsKeys.enableBangumiProxy, true);
    });

    tearDown(() async {
      resetBangumiMirrorCredentialsProviderForTesting();
      await GStorage.putSetting(
        SettingsKeys.imageAcceleration,
        previousImageAcceleration,
      );
      await GStorage.putSetting(SettingsKeys.bangumiAcceleration, '');
    });

    group('when mirror credentials are configured', () {
      setUp(() {
        setBangumiMirrorCredentialsProviderForTesting(
          () => const <String, String>{
            'id': 'test-mirror-app-id',
            'value': 'test-mirror-app-key',
          },
        );
      });

      test('ECH image acceleration preserves Bangumi API mirror routing',
          () async {
        for (final url in [
          'https://api.bgm.tv/v0/subjects/1',
          'https://next.bgm.tv/p1/subjects/1?test=value',
        ]) {
          await BangumiClient.instance.get(url);
          expect(
            adapter.requests.last.uri,
            Uri.parse(url).replace(host: 'api.kazumi.fyi'),
          );
        }
      });

      test('signed search hits api.kazumi.fyi and 401 falls back once to direct api.bgm.tv',
          () async {
        adapter.respond = (request) async {
          if (request.uri.host == 'api.kazumi.fyi') {
            return _json({}, status: 401);
          }
          return _json({'data': [], 'total': 0});
        };
        final result = await BangumiClient.instance.post(
          'https://api.bgm.tv/v0/search/subjects?limit=20&offset=0',
          data: {'keyword': 'frieren'},
        );
        expect(result, {'data': [], 'total': 0});
        expect(adapter.requests, hasLength(2));
        expect(adapter.requests[0].uri.host, 'api.kazumi.fyi');
        expect(adapter.requests[0].headers['X-AppId'], 'test-mirror-app-id');
        expect(adapter.requests[0].headers['X-Signature'], isNotEmpty);
        expect(
          adapter.requests[1].uri,
          Uri.parse('https://api.bgm.tv/v0/search/subjects?limit=20&offset=0'),
        );
        expect(adapter.requests[1].data, {'keyword': 'frieren'});
        expect(adapter.requests[1].headers.containsKey('X-AppId'), isFalse);
        expect(adapter.requests[1].headers.containsKey('X-Signature'), isFalse);
      });

      for (final status in [403, 500]) {
        test('signed search HTTP $status on mirror does not fall back to direct',
            () async {
          adapter.respond = (_) async => _json({}, status: status);
          await expectLater(
            BangumiClient.instance.post(
              'https://api.bgm.tv/v0/search/subjects?limit=20&offset=0',
              data: {'keyword': 'frieren'},
            ),
            throwsA(
              isA<NetworkException>()
                  .having((e) => e.statusCode, 'statusCode', status),
            ),
          );
          expect(adapter.requests, hasLength(1));
          expect(adapter.requests.single.uri.host, 'api.kazumi.fyi');
        });
      }
    });

    test(
      'without credentials routes protected search to unsigned mirror and keeps unprotected paths on api.kazumi.fyi',
      () async {
        for (final url in [
          'https://api.bgm.tv/v0/subjects/1',
          'https://next.bgm.tv/p1/subjects/1?test=value',
          'https://next.bgm.tv/p1/calendar',
        ]) {
          await BangumiClient.instance.get(url);
          expect(
            adapter.requests.last.uri,
            Uri.parse(url).replace(host: 'api.kazumi.fyi'),
          );
        }

        await BangumiClient.instance.post(
          'https://api.bgm.tv/v0/search/subjects?limit=20&offset=0',
          data: {'keyword': 'frieren'},
        );
        final searchReq = adapter.requests.last;
        expect(
          searchReq.uri,
          Uri.parse('https://api.bgmapi.com/v0/search/subjects?limit=20&offset=0'),
        );
        expect(searchReq.headers.containsKey('X-AppId'), isFalse);
        expect(searchReq.headers.containsKey('X-Signature'), isFalse);
      },
    );

    test('mirror mode does not retry unsigned mirror on connection timeout',
        () async {
      adapter.respond = (request) => throw DioException(
            requestOptions: request,
            type: DioExceptionType.connectionTimeout,
          );
      await expectLater(
        BangumiClient.instance.post(
          'https://api.bgm.tv/v0/search/subjects?limit=20&offset=0',
          data: {'keyword': 'frieren'},
        ),
        throwsA(isA<NetworkException>()),
      );
      expect(adapter.requests, hasLength(1));
      expect(adapter.requests.single.uri.host, 'api.bgmapi.com');
    });
  });

  group('BangumiClient connectivity fallback to unsigned mirror', () {
    setUp(() async {
      await GStorage.putSetting(SettingsKeys.bangumiAcceleration, 'direct');
      await GStorage.putSetting(SettingsKeys.enableBangumiProxy, false);
    });

    tearDown(() async {
      await GStorage.putSetting(SettingsKeys.bangumiAcceleration, '');
    });

    for (final errorFactory in <String, DioException Function(RequestOptions)>{
      'connectionTimeout': (req) => DioException(
            requestOptions: req,
            type: DioExceptionType.connectionTimeout,
          ),
      'receiveTimeout': (req) => DioException(
            requestOptions: req,
            type: DioExceptionType.receiveTimeout,
          ),
      'connectionError': (req) => DioException(
            requestOptions: req,
            type: DioExceptionType.connectionError,
          ),
      'SocketException': (req) => DioException(
            requestOptions: req,
            type: DioExceptionType.unknown,
            error: const SocketException('Connection timed out'),
          ),
    }.entries) {
      test(
        'falls back once to api.bgmapi.com when official domain fails with ${errorFactory.key}',
        () async {
          adapter.respond = (request) async {
            if (request.uri.host == 'api.bgm.tv') {
              throw errorFactory.value(request);
            }
            return _json({'data': [], 'total': 0});
          };

          final result = await BangumiClient.instance.post(
            'https://api.bgm.tv/v0/search/subjects?limit=20&offset=0',
            data: {'keyword': 'bocchi'},
          );

          expect(result, {'data': [], 'total': 0});
          expect(adapter.requests, hasLength(2));
          expect(
            adapter.requests[0].uri,
            Uri.parse('https://api.bgm.tv/v0/search/subjects?limit=20&offset=0'),
          );
          expect(
            adapter.requests[1].uri,
            Uri.parse(
              'https://api.bgmapi.com/v0/search/subjects?limit=20&offset=0',
            ),
          );
          expect(adapter.requests[1].data, {'keyword': 'bocchi'});
          expect(adapter.requests[1].headers.containsKey('X-AppId'), isFalse);
          expect(adapter.requests[1].headers.containsKey('X-Signature'), isFalse);
        },
      );
    }

    test('ECH mode falls back to plain unsigned mirror without ech extra',
        () async {
      await GStorage.putSetting(SettingsKeys.bangumiAcceleration, 'ech');
      adapter.respond = (request) async {
        if (request.uri.host == 'api.bgm.tv') {
          throw DioException(
            requestOptions: request,
            type: DioExceptionType.connectionError,
          );
        }
        return _json({'data': []});
      };

      await BangumiClient.instance.post(
        'https://api.bgm.tv/v0/search/subjects?limit=10&offset=0',
        data: {'keyword': 'frieren'},
      );

      expect(adapter.requests, hasLength(2));
      expect(adapter.requests[0].extra['ech'], isTrue);
      expect(adapter.requests[1].uri.host, 'api.bgmapi.com');
      expect(adapter.requests[1].extra['ech'], isNull);
    });

    for (final status in [400, 401, 403, 404]) {
      test('business error HTTP $status does not fall back to unsigned mirror',
          () async {
        adapter.respond = (_) async => _json({'error': 'client'}, status: status);

        await expectLater(
          BangumiClient.instance.post(
            'https://api.bgm.tv/v0/search/subjects?limit=20&offset=0',
            data: {'keyword': 'frieren'},
          ),
          throwsA(
            isA<NetworkException>()
                .having((e) => e.statusCode, 'statusCode', status),
          ),
        );

        expect(adapter.requests, hasLength(1));
        expect(adapter.requests.single.uri.host, 'api.bgm.tv');
      });
    }

    test('/p1/calendar does not fall back to unsigned mirror on timeout',
        () async {
      adapter.respond = (request) => throw DioException(
            requestOptions: request,
            type: DioExceptionType.connectionTimeout,
          );

      await expectLater(
        BangumiClient.instance.get('https://next.bgm.tv/p1/calendar'),
        throwsA(isA<NetworkException>()),
      );

      expect(adapter.requests, hasLength(1));
      expect(
        adapter.requests.single.uri,
        Uri.parse('https://next.bgm.tv/p1/calendar'),
      );
    });

    test('non-public API host does not fall back to unsigned mirror', () async {
      adapter.respond = (request) => throw DioException(
            requestOptions: request,
            type: DioExceptionType.connectionTimeout,
          );

      await expectLater(
        BangumiClient.instance.get(
          'https://api.kazumi.fyi/kazumi/v1/popular/subjects?limit=24&offset=0',
        ),
        throwsA(isA<NetworkException>()),
      );

      expect(adapter.requests, hasLength(1));
      expect(adapter.requests.single.uri.host, 'api.kazumi.fyi');
    });

    test('authenticated user requests do not fall back to unsigned mirror',
        () async {
      adapter.respond = (request) => throw DioException(
            requestOptions: request,
            type: DioExceptionType.connectionTimeout,
          );

      await expectLater(
        BangumiClient.instance.get(
          'https://api.bgm.tv/v0/me',
          requiresAuth: true,
        ),
        throwsA(isA<NetworkException>()),
      );

      expect(adapter.requests, hasLength(1));
      expect(adapter.requests.single.uri.host, 'api.bgm.tv');
    });
  });

  test('failed draft validation preserves credentials and connected account',
      () async {
    await bangumi.ping();
    adapter.respond = (_) async => _json({}, status: 401);
    await expectLater(
        bangumi.saveToken('invalid-draft'), throwsA(isA<NetworkException>()));
    expect(
        adapter.requests.last.headers['Authorization'], 'Bearer invalid-draft');
    expect(GStorage.getSetting(SettingsKeys.bangumiAccessToken), 'saved-token');
    expect(GStorage.getSetting(SettingsKeys.bangumiSyncEnable), isTrue);
    expect(bangumi.initialized, isTrue);
    expect(bangumi.username, 'saved-user');
    expect(bangumi.isConnecting, isFalse);
  });

  test('draft validation is isolated and only commits after success', () async {
    final response = Completer<ResponseBody>();
    final started = Completer<void>();
    adapter.respond = (request) async {
      if (request.uri.path == '/v0/me') {
        started.complete();
        return response.future;
      }
      return _json({});
    };
    final saving = bangumi.saveToken('  replacement-token  ');
    await started.future;
    expect(GStorage.getSetting(SettingsKeys.bangumiAccessToken), 'saved-token');
    await BangumiClient.instance.get('https://api.bgm.tv/v0/subjects/1');
    expect(
        adapter.requests.last.headers['Authorization'], 'Bearer saved-token');
    response.complete(_user('replacement-user'));
    await saving;
    expect(GStorage.getSetting(SettingsKeys.bangumiAccessToken),
        'replacement-token');
    expect(bangumi.username, 'replacement-user');
    expect(GStorage.getSetting(SettingsKeys.bangumiSyncEnable), isTrue);
  });

  test('revalidating an expired saved token updates status without disabling',
      () async {
    await bangumi.ping();
    adapter.respond = (_) async => _json({}, status: 401);
    await expectLater(
        bangumi.saveToken('saved-token'), throwsA(isA<NetworkException>()));
    expect(bangumi.initialized, isFalse);
    expect(bangumi.lastError, contains('无效或已过期'));
    expect(GStorage.getSetting(SettingsKeys.bangumiAccessToken), 'saved-token');
    expect(GStorage.getSetting(SettingsKeys.bangumiSyncEnable), isTrue);
  });

  test('saving a token while disabled does not enable sync', () async {
    await GStorage.putSetting(SettingsKeys.bangumiSyncEnable, false);
    await bangumi.saveToken('replacement-token');
    expect(bangumi.initialized, isTrue);
    expect(GStorage.getSetting(SettingsKeys.bangumiSyncEnable), isFalse);
  });

  test('empty draft does not erase the saved token', () async {
    await expectLater(bangumi.saveToken('   '), throwsStateError);
    expect(GStorage.getSetting(SettingsKeys.bangumiAccessToken), 'saved-token');
    expect(adapter.requests, isEmpty);
    expect(bangumi.isConnecting, isFalse);
  });

  for (final status in [401, 403, 429, 503]) {
    test('HTTP $status leaves a persistent actionable connection error',
        () async {
      adapter.respond = (_) async => _json({}, status: status);
      await expectLater(bangumi.ping(), throwsA(isA<NetworkException>()));
      expect(GStorage.getSetting(SettingsKeys.bangumiSyncEnable), isTrue);
      expect(
          bangumi.lastError,
          contains(switch (status) {
            401 => '无效或已过期',
            403 => '拒绝访问',
            429 => '请求过于频繁',
            _ => 'HTTP 503',
          }));
    });
  }

  test('malformed user response does not enable sync', () async {
    await GStorage.putSetting(SettingsKeys.bangumiSyncEnable, false);
    adapter.respond = (_) async => _json({'id': 123, 'avatar': {}});
    await expectLater(bangumi.setEnabled(true), throwsFormatException);
    expect(bangumi.lastError, contains('格式异常'));
    expect(GStorage.getSetting(SettingsKeys.bangumiSyncEnable), isFalse);
  });

  test('busy connection checks serialize without clearing a valid session',
      () async {
    await bangumi.ping();
    final response = Completer<void>();
    final started = Completer<void>();
    adapter.respond = (_) async {
      if (!started.isCompleted) started.complete();
      await response.future;
      return _user();
    };
    final first = bangumi.ping();
    await started.future;
    final second = bangumi.ping();
    expect(bangumi.initialized, isTrue);
    expect(bangumi.username, 'saved-user');
    response.complete();
    await Future.wait([first, second]);
    expect(bangumi.initialized, isTrue);
  });

  test('immediate sync reconnects after initialization failure', () async {
    adapter.respond = (_) async => _json({}, status: 503);
    await expectLater(bangumi.ping(), throwsA(isA<NetworkException>()));
    adapter.respond =
        (request) async => request.method == 'POST' ? _json({}) : _user();
    expect(await bangumi.syncCollectibleWhenIdle(123, 1), isTrue);
    expect(adapter.requests.last.method, 'POST');
    expect(bangumi.initialized, isTrue);
    expect(bangumi.lastError, isNull);
  });

  test('manual collection sync reconnects instead of rejecting uninitialized',
      () async {
    adapter.respond = (request) async => request.uri.path == '/v0/me'
        ? _user()
        : _json({'data': [], 'total': 0, 'limit': 50});
    final errors = <String>[];
    final controller = CollectController(CollectCrudRepository());
    expect(
        await controller.syncCollectiblesBangumi(
            onProgress: (message, current, total) {}, onError: errors.add),
        isTrue);
    expect(errors, isEmpty);
    expect(bangumi.initialized, isTrue);
  });

  test('queued disable prevents subsequent full sync requests', () async {
    final response = Completer<ResponseBody>();
    final started = Completer<void>();
    adapter.respond = (_) {
      started.complete();
      return response.future;
    };
    final connecting = bangumi.ping();
    await started.future;
    final disabling = bangumi.setEnabled(false);
    final syncing = expectLater(bangumi.syncCollectibles(), throwsStateError);
    response.complete(_user());
    await Future.wait([connecting, disabling, syncing]);
    expect(GStorage.getSetting(SettingsKeys.bangumiSyncEnable), isFalse);
    expect(adapter.requests, hasLength(1));
  });
}

ResponseBody _json(Object data, {int status = 200}) => ResponseBody.fromString(
      jsonEncode(data),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType]
      },
    );

ResponseBody _user([String username = 'saved-user']) => _json({
      'id': 123,
      'username': username,
      'avatar': <String, String>{},
    });

class _BangumiAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  Future<ResponseBody> Function(RequestOptions) respond = (_) async => _user();

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) {
    requests.add(options);
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}
