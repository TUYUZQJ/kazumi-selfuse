import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/danmaku/danmaku_module.dart';
import 'package:kazumi/pages/collect/collect_controller.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/pages/history/history_controller.dart';
import 'package:kazumi/pages/my/my_controller.dart';
import 'package:kazumi/pages/player/controller/player_danmaku_controller.dart';
import 'package:kazumi/pages/player/danmaku_source_sheet.dart';
import 'package:kazumi/pages/settings/danmaku/danmaku_settings.dart';
import 'package:kazumi/pages/settings/danmaku/dandan_credentials_settings_page.dart';
import 'package:kazumi/pages/settings/settings_page.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/repositories/collect_crud_repository.dart';
import 'package:kazumi/repositories/danmaku_shield_repository.dart';
import 'package:kazumi/repositories/danmaku_source_memory_repository.dart';
import 'package:kazumi/repositories/download_repository.dart';
import 'package:kazumi/repositories/history_repository.dart';
import 'package:kazumi/request/apis/danmaku_api.dart';
import 'package:kazumi/request/clients/danmaku_client.dart';
import 'package:kazumi/request/core/dio_logger_interceptor.dart';
import 'package:kazumi/request/core/network_exception.dart';
import 'package:kazumi/services/backup/backup_models.dart';
import 'package:kazumi/services/backup/backup_service.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/network/service_host_prober.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/sync/webdav.dart';
import 'package:kazumi/services/update/update_manifest.dart';
import 'package:kazumi/utils/crypto.dart';
import 'package:kazumi/utils/dandan_credentials.dart';
import 'package:kazumi/utils/danmaku_server.dart';
import 'package:logger/logger.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;

  @override
  Future<String?> getTemporaryPath() async => path;
}

class _MockDanmakuAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  Future<ResponseBody> Function(RequestOptions) respond =
      (_) async => _jsonResponse({'success': true});

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requests.add(options);
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonResponse(
  Object data, {
  int status = 200,
  Map<String, List<String>> extraHeaders = const {},
}) =>
    ResponseBody.fromString(
      jsonEncode(data),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
        ...extraHeaders,
      },
    );

class _StubDownloadController implements DownloadController {
  @override
  Future<List<DanmakuEntry>?> getCachedDanmakus(
    int bangumiId,
    String pluginName,
    int episodeNumber,
  ) async =>
      null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Taps a button whose handler persists to Hive, and polls until that real
/// file IO and the page's busy state have both finished before returning.
///
/// A `testWidgets` body runs inside a `FakeAsync` zone: timers and microtasks
/// are fake while file IO is real, so a `box.put()`/`box.flush()` chain started
/// from a plain `tester.tap` never completes. Two things then break:
/// 1. the page never rebuilds, so the status banner keeps its stale text;
/// 2. the half-finished write keeps Hive's write queue locked, so every later
///    Hive call - this file's `tearDown` cleanup, the next test's `setUp`, and
///    `Hive.close()` in `tearDownAll` - waits forever and `flutter test` never
///    exits.
///
/// Previously this helper slept a fixed 100ms, which flaked under parallel
/// `flutter test` runs when concurrent NTFS writes / `FlushFileBuffers` calls
/// exceeded 100ms (leaving `_busy == true` so the next tap was silently
/// ignored, or leaving the status banner stale). Polling a completion predicate
/// on the real event loop eliminates that race while keeping fast runs fast.
Future<void> _tapWithRealIo(
  WidgetTester tester,
  String label, {
  required bool Function() isDone,
  Duration timeout = const Duration(seconds: 5),
}) async {
  await tester.runAsync(() async {
    await tester.tap(find.text(label));
  });
  final deadline = DateTime.now().add(timeout);
  while (true) {
    await tester.pump();
    if (isDone()) {
      break;
    }
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out after $timeout waiting for "$label" real IO to complete');
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pumpAndSettle();
}

Future<void> _tryDeleteDirectory(Directory dir) async {
  for (var attempt = 0; attempt < 5; attempt++) {
    if (!await dir.exists()) return;
    try {
      await dir.delete(recursive: true);
      return;
    } on FileSystemException {
      if (attempt == 4) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory rootDir;
  late PathProviderPlatform originalPaths;
  late Level originalLogLevel;

  setUpAll(() async {
    originalLogLevel = Logger.level;
    Logger.level = Level.off;
    rootDir = await Directory.systemTemp.createTemp('kazumi_dandan_cred_test_');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(rootDir.path);
    Hive.init(p.join(rootDir.path, 'hive'));
    await GStorage.init();
  });

  setUp(() async {
    resetCompileTimeDandanCredentialsProviderForTesting();
    await clearRuntimeDandanCredentials();
  });

  tearDown(() async {
    resetCompileTimeDandanCredentialsProviderForTesting();
    await clearRuntimeDandanCredentials();
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    Logger.level = originalLogLevel;
    await _tryDeleteDirectory(rootDir);
  });

  group('1. Credentials priority resolution (runtime > dart-define > empty)', () {
    test('prefers runtime credentials over compile-time dart-define values', () {
      final resolved = resolveDandanCredentials(
        runtimeAppId: '  runtime-id  ',
        runtimeAppSecret: '  runtime-secret  ',
        compileTimeAppId: 'compile-id',
        compileTimeAppSecret: 'compile-secret',
      );

      expect(resolved.isConfigured, isTrue);
      expect(resolved.isEmpty, isFalse);
      expect(resolved.source, DandanCredentialsSource.runtime);
      expect(resolved.appId, 'runtime-id');
      expect(resolved.appSecret, 'runtime-secret');
    });

    test('falls back to compile-time dart-define when runtime is empty', () {
      final resolved = resolveDandanCredentials(
        runtimeAppId: '',
        runtimeAppSecret: '   ',
        compileTimeAppId: ' compile-id ',
        compileTimeAppSecret: ' compile-secret ',
      );

      expect(resolved.isConfigured, isTrue);
      expect(resolved.source, DandanCredentialsSource.compileTime);
      expect(resolved.appId, 'compile-id');
      expect(resolved.appSecret, 'compile-secret');
    });

    test('returns empty when both runtime and compile-time are blank', () {
      final resolved = resolveDandanCredentials(
        runtimeAppId: '',
        runtimeAppSecret: '',
        compileTimeAppId: '',
        compileTimeAppSecret: '',
      );

      expect(resolved.isConfigured, isFalse);
      expect(resolved.isEmpty, isTrue);
      expect(resolved.source, DandanCredentialsSource.none);
      expect(resolved.appId, isEmpty);
      expect(resolved.appSecret, isEmpty);
    });

    test('never mixes partial runtime credentials with compile-time values', () {
      final resolved = resolveDandanCredentials(
        runtimeAppId: 'partial-runtime-id',
        runtimeAppSecret: '',
        compileTimeAppId: 'compile-id',
        compileTimeAppSecret: 'compile-secret',
      );

      expect(resolved.source, DandanCredentialsSource.compileTime);
      expect(resolved.appId, 'compile-id');
      expect(resolved.appSecret, 'compile-secret');

      final partialWithoutCompile = resolveDandanCredentials(
        runtimeAppId: 'partial-runtime-id',
        runtimeAppSecret: '',
        compileTimeAppId: '',
        compileTimeAppSecret: '',
      );
      expect(partialWithoutCompile.isConfigured, isFalse);
      expect(partialWithoutCompile.source, DandanCredentialsSource.none);
    });

    test('live storage priority overrides compile-time provider and reverts on clear',
        () async {
      setCompileTimeDandanCredentialsProviderForTesting(
        () => (appId: 'ct-app', appSecret: 'ct-secret'),
      );

      expect(resolveDandanCredentials().source, DandanCredentialsSource.compileTime);
      expect(resolveDandanCredentials().appId, 'ct-app');
      expect(hasDandanCredentials, isTrue);

      await saveRuntimeDandanCredentials(
        appId: '  rt-app  ',
        appSecret: '  rt-secret  ',
      );
      final afterSave = resolveDandanCredentials();
      expect(afterSave.source, DandanCredentialsSource.runtime);
      expect(afterSave.appId, 'rt-app');
      expect(afterSave.appSecret, 'rt-secret');
      expect(dandanCredentials, {'id': 'rt-app', 'value': 'rt-secret'});

      await clearRuntimeDandanCredentials();
      final afterClear = resolveDandanCredentials();
      expect(afterClear.source, DandanCredentialsSource.compileTime);
      expect(afterClear.appId, 'ct-app');
    });

    test('keys belong to SettingGroup.dandan and survive player/danmaku reset',
        () async {
      expect(SettingsKeys.dandanAppId.group, SettingGroup.dandan);
      expect(SettingsKeys.dandanAppSecret.group, SettingGroup.dandan);
      expect(SettingsKeys.all, contains(SettingsKeys.dandanAppId));
      expect(SettingsKeys.all, contains(SettingsKeys.dandanAppSecret));

      await saveRuntimeDandanCredentials(
        appId: 'keep-me-id',
        appSecret: 'keep-me-secret',
      );
      await GStorage.resetPlayerSettings();
      await GStorage.resetDanmakuSettings();

      final runtime = readRuntimeDandanCredentials();
      expect(runtime.appId, 'keep-me-id');
      expect(runtime.appSecret, 'keep-me-secret');
    });
  });

  group('2. DanDanPlay signature generation (known hand-verified vectors)', () {
    const vectors = <({
      String appId,
      String appSecret,
      int timestamp,
      String path,
      String expectedBase64,
    })>[
      (
        appId: 'test_app_id',
        appSecret: 'test_app_secret',
        timestamp: 1700000000,
        path: '/api/v2/bangumi/1',
        expectedBase64: 'AN+A3GNG88pbPwl96OCX92olFrKbFCvAMWF8MOa8yZo=',
      ),
      (
        appId: 'kazumi_demo',
        appSecret: 's3cr3t!key#2026',
        timestamp: 1735689600,
        path: '/api/v2/search/episodes',
        expectedBase64: 'XODBRCanF+zYSSp3hd1LBTYuEfJOIwG4okSpigEgEOA=',
      ),
      (
        appId: 'demo123',
        appSecret: 'abcdef0123456789',
        timestamp: 1700000123,
        path: '/api/v2/comment/123450001',
        expectedBase64: '2RDwqrVow7piw6Zg+3bb8NM5cJPOTCoofSixRV5f7Ko=',
      ),
    ];

    for (final vector in vectors) {
      test('matches known SHA256+Base64 vector for ${vector.path}', () {
        final actual = generateDandanSignature(
          vector.path,
          vector.timestamp,
          appId: vector.appId,
          appSecret: vector.appSecret,
        );
        expect(actual, vector.expectedBase64);
      });
    }

    test('reads live runtime credentials from Hive when no explicit override given',
        () async {
      await saveRuntimeDandanCredentials(
        appId: 'test_app_id',
        appSecret: 'test_app_secret',
      );
      expect(
        generateDandanSignature('/api/v2/bangumi/1', 1700000000),
        'AN+A3GNG88pbPwl96OCX92olFrKbFCvAMWF8MOa8yZo=',
      );

      await saveRuntimeDandanCredentials(
        appId: 'kazumi_demo',
        appSecret: 's3cr3t!key#2026',
      );
      expect(
        generateDandanSignature('/api/v2/search/episodes', 1735689600),
        'XODBRCanF+zYSSp3hd1LBTYuEfJOIwG4okSpigEgEOA=',
      );
    });
  });

  group('3. DanmakuClient short-circuit, hot-reload, and testConnection', () {
    late _MockDanmakuAdapter adapter;
    late Dio mockDio;
    late DanmakuClient client;

    setUp(() {
      adapter = _MockDanmakuAdapter();
      mockDio = Dio(
        BaseOptions(
          validateStatus: (status) =>
              status != null && status >= 200 && status < 300,
        ),
      )..httpClientAdapter = adapter;
      client = DanmakuClient.forTesting(dio: mockDio);
    });

    tearDown(() {
      mockDio.close(force: true);
    });

    test(
      'short-circuits with DandanCredentialsMissingException and sends zero HTTP requests when empty',
      () async {
        await expectLater(
          client.get('https://api.dandanplay.net/api/v2/search/episodes'),
          throwsA(
            isA<DandanCredentialsMissingException>().having(
              (e) => e.message,
              'message',
              dandanCredentialsMissingMessage,
            ),
          ),
        );
        expect(adapter.requests, isEmpty);
      },
    );

    test(
      'short-circuits when only AppId is set without AppSecret (zero HTTP requests)',
      () async {
        await GStorage.putSetting(SettingsKeys.dandanAppId, 'only-app-id');
        await GStorage.putSetting(SettingsKeys.dandanAppSecret, '');

        await expectLater(
          client.get('https://api.dandanplay.net/api/v2/bangumi/1'),
          throwsA(isA<DandanCredentialsMissingException>()),
        );
        expect(adapter.requests, isEmpty);
      },
    );

    test('applies updated runtime credentials immediately without restarting app',
        () async {
      // 1. Empty -> short-circuit.
      await expectLater(
        client.get('https://api.dandanplay.net/api/v2/bangumi/1'),
        throwsA(isA<DandanCredentialsMissingException>()),
      );
      expect(adapter.requests, isEmpty);

      // 2. Save first pair -> next request immediately succeeds with valid signature.
      await saveRuntimeDandanCredentials(
        appId: 'first-app-id',
        appSecret: 'first-app-secret',
      );
      adapter.respond = (_) async => _jsonResponse({'bangumi': {'animeId': 1}});
      final firstResp =
          await client.get('https://api.dandanplay.net/api/v2/bangumi/1');
      expect(firstResp, {'bangumi': {'animeId': 1}});
      expect(adapter.requests, hasLength(1));
      final firstReq = adapter.requests.last;
      final firstTs = firstReq.headers['X-Timestamp'] as int;
      expect(firstReq.headers['X-Auth'], 1);
      expect(firstReq.headers['X-AppId'], 'first-app-id');
      expect(
        firstReq.headers['X-Signature'],
        generateDandanSignature(
          '/api/v2/bangumi/1',
          firstTs,
          appId: 'first-app-id',
          appSecret: 'first-app-secret',
        ),
      );

      // 3. Update credentials -> next request uses updated credentials immediately.
      await saveRuntimeDandanCredentials(
        appId: 'second-app-id',
        appSecret: 'second-app-secret',
      );
      await client.get('https://api.dandanplay.net/api/v2/search/episodes');
      expect(adapter.requests, hasLength(2));
      final secondReq = adapter.requests.last;
      final secondTs = secondReq.headers['X-Timestamp'] as int;
      expect(secondReq.headers['X-AppId'], 'second-app-id');
      expect(
        secondReq.headers['X-Signature'],
        generateDandanSignature(
          '/api/v2/search/episodes',
          secondTs,
          appId: 'second-app-id',
          appSecret: 'second-app-secret',
        ),
      );

      // 4. Clear credentials -> next request short-circuits again.
      await clearRuntimeDandanCredentials();
      await expectLater(
        client.get('https://api.dandanplay.net/api/v2/bangumi/1'),
        throwsA(isA<DandanCredentialsMissingException>()),
      );
      expect(adapter.requests, hasLength(2));
    });

    test('testConnection validates inputs before sending any HTTP request',
        () async {
      final result = await client.testConnection(appId: '', appSecret: 'sec');
      expect(result.success, isFalse);
      expect(result.statusCode, isNull);
      expect(adapter.requests, isEmpty);
    });

    test('testConnection succeeds on HTTP 200 against GET /api/v2/bangumi/1',
        () async {
      adapter.respond = (_) async => _jsonResponse({'success': true});
      final result = await client.testConnection(
        appId: '  live-app  ',
        appSecret: '  live-secret  ',
      );

      expect(result.success, isTrue);
      expect(result.statusCode, 200);
      expect(result.summary, contains('200'));
      expect(adapter.requests, hasLength(1));
      final req = adapter.requests.single;
      expect(req.method, 'GET');
      expect(req.uri.toString(), 'https://api.dandanplay.net/api/v2/bangumi/1');
      expect(req.headers['X-AppId'], 'live-app');
      expect(
        req.headers['X-Signature'],
        generateDandanSignature(
          '/api/v2/bangumi/1',
          req.headers['X-Timestamp'] as int,
          appId: 'live-app',
          appSecret: 'live-secret',
        ),
      );
    });

    test('testConnection returns verbatim X-Error-Message header on HTTP 403',
        () async {
      adapter.respond = (_) async => _jsonResponse(
            {'errorCode': 403, 'success': false},
            status: 403,
            extraHeaders: {
              'X-Error-Message': ['Invalid AppId'],
            },
          );

      final result = await client.testConnection(
        appId: 'wrong-app-id',
        appSecret: 'some-secret',
      );

      expect(result.success, isFalse);
      expect(result.statusCode, 403);
      expect(result.summary, contains('403'));
      expect(result.serverErrorMessage, 'Invalid AppId');
    });

    test('testConnection maps network timeout cleanly', () async {
      adapter.respond = (req) => throw DioException(
            requestOptions: req,
            type: DioExceptionType.connectionTimeout,
          );

      final result = await client.testConnection(
        appId: 'some-id',
        appSecret: 'some-secret',
      );

      expect(result.success, isFalse);
      expect(result.statusCode, isNull);
      expect(result.summary, contains('超时'));
    });
  });

  group('4. Backup integration (sensitive keys omitted by default, encrypted opt-in)',
      () {
    late Directory snapshotsDir;
    late PluginsController pluginsController;
    late CollectController collectController;
    late HistoryController historyController;
    late MyController myController;
    late DanmakuShieldRepository shieldRepository;
    late JellyfinService jellyfinService;
    late WebDav webDav;
    late BackupService backupService;

    setUpAll(() async {
      snapshotsDir = Directory(p.join(rootDir.path, 'backup_snapshots'));
      await snapshotsDir.create(recursive: true);
      pluginsController = PluginsController();
      await pluginsController.init();
      collectController = CollectController(CollectCrudRepository());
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
      historyController = HistoryController(historyRepo);
      shieldRepository = DanmakuShieldRepository();
      myController = MyController(
        historyRepo,
        DownloadRepository(),
        shieldRepository,
      );
      jellyfinService = JellyfinService();
      webDav = WebDav();
      backupService = BackupService(
        pluginsController: pluginsController,
        collectController: collectController,
        historyController: historyController,
        myController: myController,
        danmakuShieldRepository: shieldRepository,
        jellyfinService: jellyfinService,
        webDav: webDav,
        snapshotDirectoryProvider: () => snapshotsDir,
        kdfIterations: 2000,
        appVersionProvider: () => '2.6.1-test',
        platformProvider: () => 'windows',
      );
    });

    tearDownAll(() async {
      jellyfinService.dispose();
      await shieldRepository.dispose();
    });

    test('default export omits DanDanPlay credentials; encrypted export round-trips them',
        () async {
      expect(
        BackupSchema.sensitiveSettingKeys,
        containsAll([
          SettingsKeys.dandanAppId.name,
          SettingsKeys.dandanAppSecret.name,
        ]),
      );

      const appId = 'dandan_backup_app_id_987';
      const appSecret = 'dandan_backup_secret_xyz!@#';
      await saveRuntimeDandanCredentials(appId: appId, appSecret: appSecret);

      // 1. Default export: zero plaintext leakage.
      final plainJson = await backupService.exportBackupJson(
        BackupExportOptions(
          categories: {BackupCategory.settings},
          includeEncryptedSecrets: false,
        ),
      );
      expect(plainJson, isNot(contains(appId)));
      expect(plainJson, isNot(contains(appSecret)));

      // 2. Encrypted export: zero plaintext leakage + restores both keys cleanly.
      final encryptedBytes = await backupService.exportBackupBytes(
        BackupExportOptions(
          categories: {BackupCategory.settings},
          includeEncryptedSecrets: true,
          passphrase: 'BackupPass!2026',
        ),
      );
      final encryptedRaw = utf8.decode(encryptedBytes);
      expect(encryptedRaw, isNot(contains(appId)));
      expect(encryptedRaw, isNot(contains(appSecret)));

      final preview = backupService.previewBackupBytes(encryptedBytes);
      expect(preview.containsEncryptedSecrets, isTrue);
      expect(preview.secretKeyCount, greaterThanOrEqualTo(2));

      // Clear local credentials, then restore with secrets enabled.
      await clearRuntimeDandanCredentials();
      expect(hasDandanCredentials, isFalse);

      final restoreResult = await backupService.restoreBackupBytes(
        encryptedBytes,
        categories: {BackupCategory.settings},
        mode: BackupRestoreMode.merge,
        restoreSecrets: true,
        secretsPassphrase: 'BackupPass!2026',
        createAutoSnapshot: false,
      );
      expect(restoreResult.secretsRestored, isTrue);
      expect(restoreResult.restoredSecretCount, greaterThanOrEqualTo(2));

      // 3. Compile-time credentials must NEVER leak into plain or encrypted backup exports.
      const ctAppId = 'compile_time_only_app_id_999';
      const ctAppSecret = 'compile_time_only_secret_xyz';
      await clearRuntimeDandanCredentials();
      setCompileTimeDandanCredentialsProviderForTesting(
        () => (appId: ctAppId, appSecret: ctAppSecret),
      );
      expect(
        resolveDandanCredentials().source,
        DandanCredentialsSource.compileTime,
      );

      final ctPlainBackup = await backupService.exportBackupJson(
        BackupExportOptions(
          categories: BackupCategory.values.toSet(),
          includeEncryptedSecrets: false,
        ),
      );
      expect(ctPlainBackup, isNot(contains(ctAppId)));
      expect(ctPlainBackup, isNot(contains(ctAppSecret)));

      final ctEncryptedBytes = await backupService.exportBackupBytes(
        BackupExportOptions(
          categories: BackupCategory.values.toSet(),
          includeEncryptedSecrets: true,
          passphrase: 'BackupPass!2026',
        ),
      );
      final ctEncryptedRaw = utf8.decode(ctEncryptedBytes);
      expect(ctEncryptedRaw, isNot(contains(ctAppId)));
      expect(ctEncryptedRaw, isNot(contains(ctAppSecret)));

      // Restore encrypted backup into empty storage: compile-time secrets must NOT have been copied into Hive runtime keys.
      await clearRuntimeDandanCredentials();
      await backupService.restoreBackupBytes(
        ctEncryptedBytes,
        categories: {BackupCategory.settings},
        mode: BackupRestoreMode.merge,
        restoreSecrets: true,
        secretsPassphrase: 'BackupPass!2026',
        createAutoSnapshot: false,
      );
      expect(readRuntimeDandanCredentials().appId, isEmpty);
      expect(readRuntimeDandanCredentials().appSecret, isEmpty);
    });
  });

  group('5. PlayerDanmakuController missing credentials status', () {
    test('returns DanmakuLoadStatus.missingCredentials immediately without fallback',
        () async {
      var resolveCalls = 0;
      var fetchEpisodeCalls = 0;

      final memoryRepo = DanmakuSourceMemoryRepository();
      addTearDown(memoryRepo.clearAll);
      await memoryRepo.clearAll();
      await memoryRepo.rememberSelection(
        bangumiId: 42,
        seriesTitle: '测试番剧',
        animeId: 9001,
        animeTitle: '弹弹源番剧',
        episodeId: 90010001,
        episodeTitle: '第1话',
        sourceEpisodeNumber: 1,
        playEpisodeNumber: 1,
      );

      final controller = PlayerDanmakuController(
        isLocalPlayback: () => false,
        downloadController: _StubDownloadController(),
        memoryRepository: memoryRepo,
        resolveDefaultBangumiId: (_) async {
          resolveCalls++;
          throw const DandanCredentialsMissingException();
        },
        fetchByAnimeAndEpisode: (_, _) async {
          throw const DandanCredentialsMissingException();
        },
        fetchByEpisodeId: (_) async {
          fetchEpisodeCalls++;
          throw const DandanCredentialsMissingException();
        },
        isRememberSourceEnabled: () => true,
      );

      final result = await controller.fetchDanmaku(42, 'pluginA', 1);
      expect(result.status, DanmakuLoadStatus.missingCredentials);
      expect(result.isMissingCredentials, isTrue);
      expect(result.hasDanmakus, isFalse);
      // Should short-circuit immediately on the first missing-credentials exception.
      expect(fetchEpisodeCalls, 1);
      expect(resolveCalls, 0);
    });
  });

  group('6. Widget tests (settings page, entries, and danmaku panel guidance)', () {
    testWidgets(
      'DandanCredentialsSettingsPage masks AppSecret by default, saves, tests verbatim X-Error-Message, and clears',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        DandanConnectionTestResult nextResult = const DandanConnectionTestResult(
          success: false,
          statusCode: 403,
          summary: '连接失败（HTTP 403）',
          serverErrorMessage: 'Invalid AppId',
        );
        ({String appId, String appSecret})? testedInputs;

        await tester.pumpWidget(
          MaterialApp(
            home: DandanCredentialsSettingsPage(
              testConnectionOverride: ({
                required String appId,
                required String appSecret,
              }) async {
                testedInputs = (appId: appId, appSecret: appSecret);
                return nextResult;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('弹幕服务凭据'), findsOneWidget);
        expect(find.text('当前状态：未配置凭据（弹幕功能不可用）'), findsOneWidget);

        // AppSecret input is obscured by default and toggleable.
        final secretFieldFinder =
            find.byKey(const ValueKey<String>('dandan_app_secret_input'));
        EditableText secretEditable() => tester.widget<EditableText>(
              find.descendant(
                of: secretFieldFinder,
                matching: find.byType(EditableText),
              ),
            );
        expect(secretEditable().obscureText, isTrue);

        await tester.tap(
          find.byKey(const ValueKey<String>('dandan_secret_visibility_toggle')),
        );
        await tester.pumpAndSettle();
        expect(secretEditable().obscureText, isFalse);

        await tester.tap(
          find.byKey(const ValueKey<String>('dandan_secret_visibility_toggle')),
        );
        await tester.pumpAndSettle();
        expect(secretEditable().obscureText, isTrue);

        // Enter credentials and run Test Connection -> verbatim X-Error-Message shown.
        await tester.enterText(
          find.byKey(const ValueKey<String>('dandan_app_id_input')),
          'my_draft_app_id',
        );
        await tester.enterText(secretFieldFinder, 'my_draft_app_secret');
        await tester.pumpAndSettle();

        await tester.tap(find.text('测试连接'));
        await tester.pumpAndSettle();

        expect(
          testedInputs,
          (appId: 'my_draft_app_id', appSecret: 'my_draft_app_secret'),
        );
        expect(find.text('连接失败（HTTP 403）'), findsOneWidget);
        expect(find.text('X-Error-Message: Invalid AppId'), findsOneWidget);

        // Switch mock to success and re-test.
        nextResult = const DandanConnectionTestResult(
          success: true,
          statusCode: 200,
          summary: '连接成功（HTTP 200），弹弹play 凭据有效',
        );
        await tester.tap(find.text('测试连接'));
        await tester.pumpAndSettle();
        expect(find.text('连接成功（HTTP 200），弹弹play 凭据有效'), findsOneWidget);

        bool isClearButtonReady() {
          final finder = find.widgetWithText(OutlinedButton, '清除');
          if (finder.evaluate().isEmpty) return false;
          return tester.widget<OutlinedButton>(finder).onPressed != null;
        }

        // Save -> persists to Hive and updates status banner.
        // Wait until both the save feedback appears and `_busy` resets to false
        // so the subsequent `清除` tap cannot hit a disabled button.
        await _tapWithRealIo(
          tester,
          '保存',
          isDone: () =>
              isClearButtonReady() &&
              find
                  .text('凭据已保存，下次加载弹幕立即生效（无需重启）')
                  .evaluate()
                  .isNotEmpty,
        );
        expect(find.text('当前生效：运行时配置（已保存在本地）'), findsOneWidget);
        expect(readRuntimeDandanCredentials().appId, 'my_draft_app_id');
        expect(readRuntimeDandanCredentials().appSecret, 'my_draft_app_secret');

        // Clear -> removes from Hive and resets status banner.
        await _tapWithRealIo(
          tester,
          '清除',
          isDone: () =>
              isClearButtonReady() &&
              find.text('已清除弹弹play 凭据').evaluate().isNotEmpty,
        );
        expect(find.text('当前状态：未配置凭据（弹幕功能不可用）'), findsOneWidget);
        expect(hasDandanCredentials, isFalse);
      },
    );

    testWidgets(
      'DanmakuSourceSheet shows explicit missing-credentials prompt and jump button when unconfigured',
      (tester) async {
        tester.view.physicalSize = const Size(480, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        var navigatedToSettings = false;
        final controller = PlayerDanmakuController(
          isLocalPlayback: () => false,
          downloadController: _StubDownloadController(),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () {
                    showDanmakuSourceSheet(
                      context,
                      bangumiId: 1,
                      initialKeyword: '测试番剧',
                      danmakuController: controller,
                      onBeforeApply: () {},
                      onOpenCredentialsSettings: () {
                        navigatedToSettings = true;
                      },
                    );
                  },
                  child: const Text('open_sheet'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('open_sheet'));
        await tester.pumpAndSettle();

        expect(find.text('未配置弹弹play凭据'), findsOneWidget);
        expect(find.text(dandanCredentialsMissingMessage), findsOneWidget);
        expect(find.text('前往弹幕服务凭据'), findsOneWidget);

        await tester.tap(find.text('前往弹幕服务凭据'));
        await tester.pumpAndSettle();
        expect(navigatedToSettings, isTrue);
      },
    );

    testWidgets(
      'SettingsIndexPage and DanmakuSettingsPage expose 弹幕服务凭据 entry',
      (tester) async {
        tester.view.physicalSize = const Size(480, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(const MaterialApp(home: SettingsIndexPage()));
        await tester.pumpAndSettle();
        expect(find.text('弹幕服务凭据'), findsOneWidget);

        await tester.pumpWidget(const MaterialApp(home: DanmakuSettingsPage()));
        await tester.pumpAndSettle();
        expect(find.text('弹幕服务凭据'), findsOneWidget);
        expect(find.text('未配置，弹幕不可用，点击填写'), findsOneWidget);
      },
    );
  });

  group('7. 2.9.7 adversarial regressions (redaction, HTTPS upgrade, self-hosted error, atomic backup)', () {
    test('DandanCredentials.toString redacts secrets and trims isConfigured', () {
      const creds = DandanCredentials(
        appId: 'secret_app_id_value',
        appSecret: 'secret_app_key_value',
        source: DandanCredentialsSource.compileTime,
      );
      expect(creds.toString(), isNot(contains('secret_app_id_value')));
      expect(creds.toString(), isNot(contains('secret_app_key_value')));
      expect(creds.isConfigured, isTrue);

      const blank = DandanCredentials(
        appId: '   ',
        appSecret: '\t',
        source: DandanCredentialsSource.runtime,
      );
      expect(blank.isConfigured, isFalse);
      expect(blank.isEmpty, isTrue);
    });

    test('DioLoggerInterceptor.redactUri masks token query params to first 4 chars + *** while preserving others', () {
      final redacted = DioLoggerInterceptor.redactUri(
        Uri.parse(
          'http://192.168.1.10:9321/api/v2/search/episodes?anime=test&token=my_private_tok&v2=true',
        ),
      );
      expect(redacted, isNot(contains('my_private_tok')));
      expect(redacted, contains('anime=test'));
      expect(redacted, contains('v2=true'));
      expect(redacted, contains('token='));
      expect(Uri.decodeQueryComponent(redacted), contains('token=my_p***'));
    });

    test('official DanDanPlay host upgrades http to https and rejects non-https schemes', () {
      expect(
        normalizeDanmakuServerUrl('api.dandanplay.net'),
        'https://api.dandanplay.net',
      );
      expect(
        normalizeDanmakuServerUrl('http://api.dandanplay.net/api/v2/'),
        'https://api.dandanplay.net',
      );
      expect(isOfficialDanmakuServer('https://api.dandanplay.net'), isTrue);
      expect(isOfficialDanmakuServer('ftp://api.dandanplay.net'), isFalse);
    });

    test('DanmakuApi preserves self-hosted network error when official fallback lacks credentials', () async {
      await GStorage.putSetting(
        SettingsKeys.danmakuApiServer,
        'http://192.168.1.10:9321',
      );
      await GStorage.putSetting(SettingsKeys.danmakuApiToken, '');
      await clearRuntimeDandanCredentials();
      setCompileTimeDandanCredentialsProviderForTesting(
        () => (appId: '', appSecret: ''),
      );
      addTearDown(() async {
        resetCompileTimeDandanCredentialsProviderForTesting();
        await GStorage.putSetting(SettingsKeys.danmakuApiServer, '');
        DanmakuApi.invalidateProbeCache();
      });

      final adapter = _MockDanmakuAdapter()
        ..respond = (options) async {
          throw DioException(
            requestOptions: options,
            type: DioExceptionType.connectionError,
            message: 'self-hosted offline',
          );
        };
      final dio = Dio()..httpClientAdapter = adapter;
      final client = DanmakuClient.forTesting(dio: dio);
      addTearDown(() => dio.close(force: true));

      await expectLater(
        DanmakuApi.getPathForTest(
          '/api/v2/search/episodes',
          client: client,
          registry: ServiceHostRegistry.forTest(),
        ),
        throwsA(isA<NetworkException>()),
      );
    });
  });

  group('8. 2.9.8 P1-3 & P2 (header token, masking, no leak, compile-time obfuscation)', () {
    test('P1-3: maskSecretValue and redactSecretsInText retain at most first 4 chars + ***', () {
      expect(maskSecretValue(''), '');
      expect(maskSecretValue('abc'), '***');
      expect(maskSecretValue('abcd'), '***');
      expect(maskSecretValue('abcd123456'), 'abcd***');
      expect(maskSecretValue('  my_secret_token_xyz  '), 'my_s***');

      const raw =
          'Request failed: Bearer tok_1234567890 at http://192.168.1.10:9321/api?token=tok_1234567890 appId=my_app_9999 secret=top_secret_value';
      final safe = redactSecretsInText(
        raw,
        const ['tok_1234567890', 'my_app_9999', 'top_secret_value'],
      );
      expect(safe, isNot(contains('tok_1234567890')));
      expect(safe, isNot(contains('my_app_9999')));
      expect(safe, isNot(contains('top_secret_value')));
      expect(safe, contains('tok_***'));
      expect(safe, contains('my_a***'));
      expect(safe, contains('top_***'));

      // 非法百分号编码不会抛 ArgumentError，且 X-Token / X-AppId 头值也被脱敏
      final malformedSafe = redactSecretsInText(
        'error ?token=100%ZZ X-Token: header_secret_999 X-AppId=appid_raw_888',
      );
      expect(malformedSafe, isNot(contains('header_secret_999')));
      expect(malformedSafe, isNot(contains('appid_raw_888')));
      expect(malformedSafe, contains('head***'));
      expect(malformedSafe, contains('appi***'));
      expect(malformedSafe, contains('token=100%***'));
    });

    test('P1-3: self-hosted danmaku requests & ServiceHostProber send token via Header, never URL query', () async {
      await GStorage.putSetting(
        SettingsKeys.danmakuApiServer,
        'http://192.168.1.10:9321',
      );
      await GStorage.putSetting(
        SettingsKeys.danmakuApiToken,
        'self_hosted_secret_9876',
      );
      addTearDown(() async {
        await GStorage.putSetting(SettingsKeys.danmakuApiServer, '');
        await GStorage.putSetting(SettingsKeys.danmakuApiToken, '');
      });

      // 1. DanmakuClient 请求自建服务：token 走 Header，不出现在 URL query 中
      final adapter = _MockDanmakuAdapter()
        ..respond = (_) async => _jsonResponse({'animes': []});
      final dio = Dio()..httpClientAdapter = adapter;
      final client = DanmakuClient.forTesting(dio: dio);
      addTearDown(() => dio.close(force: true));

      await client.get(
        'http://192.168.1.10:9321/api/v2/search/episodes',
        queryParameters: const {'anime': 'test', 'v2': 'true'},
      );
      final req = adapter.requests.single;
      expect(req.uri.query, isNot(contains('self_hosted_secret_9876')));
      expect(req.queryParameters.containsKey('token'), isFalse);
      expect(req.headers['Authorization'], 'Bearer self_hosted_secret_9876');
      expect(req.headers['X-Token'], 'self_hosted_secret_9876');
      expect(req.headers.containsKey('X-Signature'), isFalse);

      // 2. ServiceHostProber 探测目标同样把 token 放进 headers，不拼进探测 URI
      final targets = ServiceHostProber.resolveTargetsFromStorage();
      final danmakuTarget = targets.firstWhere(
        (t) => t.kind == ManagedServiceKind.danmaku,
      );
      expect(danmakuTarget.configured, isTrue);
      expect(danmakuTarget.queryParameters.containsKey('token'), isFalse);
      expect(
        danmakuTarget.headers['Authorization'],
        'Bearer self_hosted_secret_9876',
      );
      expect(danmakuTarget.headers['X-Token'], 'self_hosted_secret_9876');
      final probeUri = danmakuTarget.buildProbeUri(
        const ServiceHost(
          id: 'h1',
          label: 'LAN',
          host: '192.168.1.10',
          type: ServiceHostType.lan,
        ),
      );
      expect(probeUri.toString(), isNot(contains('self_hosted_secret_9876')));
    });

    test('P1-3: DanmakuClient.testConnection redacts echoed credentials and UpdateManifest never leaks compile-time credentials', () async {
      final adapter = _MockDanmakuAdapter()
        ..respond = (_) async => _jsonResponse(
              {
                'success': false,
                'errorMessage': 'Bad secret super_secret_value_123',
              },
              status: 403,
              extraHeaders: {
                'X-Error-Message': ['Rejected appId my_app_id_9988'],
              },
            );
      final dio = Dio()..httpClientAdapter = adapter;
      final client = DanmakuClient.forTesting(dio: dio);
      addTearDown(() => dio.close(force: true));

      final result = await client.testConnection(
        appId: 'my_app_id_9988',
        appSecret: 'super_secret_value_123',
      );
      expect(result.success, isFalse);
      expect(result.serverErrorMessage, isNot(contains('my_app_id_9988')));
      expect(result.serverErrorMessage, contains('my_a***'));
      expect(result.detail, isNot(contains('super_secret_value_123')));
      expect(result.detail, contains('supe***'));

      // UpdateManifest JSON 导出绝不含编译期凭据
      setCompileTimeDandanCredentialsProviderForTesting(
        () => (appId: 'ct_leak_check_id', appSecret: 'ct_leak_check_secret'),
      );
      final manifest = UpdateManifest.fromJson(<String, dynamic>{
        'schemaVersion': 1,
        'versionName': '2.9.8',
        'buildNumber': 20908,
        'minSupportedVersion': '2.4.0+20400',
        'apkUrl': 'Kazumi-2.9.8+20908-arm64.apk',
        'sha256': 'a' * 64,
        'fileSize': 1024,
        'changelog': 'fix',
      });
      final manifestJson = jsonEncode(manifest.toJson());
      expect(manifestJson, isNot(contains('ct_leak_check_id')));
      expect(manifestJson, isNot(contains('ct_leak_check_secret')));
      expect(
        const DandanCredentialsMissingException().toString(),
        isNot(contains('ct_leak_check_id')),
      );
    });

    test('P2: compile-time credential obfuscation & chunk reconstruction match original define verbatim', () {
      const samples = <String>[
        'dandan_app_id_2026',
        'S3cr3t!Key@#%^&*()_+-=0123456789',
        'ab',
        'a',
        '中文秘钥_utf8_测试',
      ];
      for (final sample in samples) {
        final obfHex = obfuscateCompileTimeCredential(sample);
        expect(obfHex, isNotEmpty);
        expect(obfHex, isNot(contains(sample)));
        expect(deobfuscateCompileTimeCredential(obfHex), sample);

        final chunks = splitCredentialIntoChunks(sample, chunkCount: 4);
        expect(chunks.length, 4);
        if (sample.length >= 4) {
          for (final chunk in chunks) {
            expect(chunk, isNot(equals(sample)));
          }
        }
        expect(reconstructCredentialFromChunks(chunks), sample);

        // 验证 resolveObfuscatedCompileTimeValue 三条路径还原与优先级
        expect(
          resolveObfuscatedCompileTimeValue(
            obfuscatedHex: obfHex,
            chunks: const ['', '', '', ''],
            legacyPlain: '',
          ),
          sample,
        );
        expect(
          resolveObfuscatedCompileTimeValue(
            obfuscatedHex: '',
            chunks: chunks,
            legacyPlain: '',
          ),
          sample,
        );
        expect(
          resolveObfuscatedCompileTimeValue(
            obfuscatedHex: '',
            chunks: const ['', '', '', ''],
            legacyPlain: sample,
          ),
          sample,
        );
      }

      // 非法十六进制不抛异常，返回空串并可回退到下一级
      expect(deobfuscateCompileTimeCredential('zzz_invalid'), isEmpty);
      expect(
        resolveObfuscatedCompileTimeValue(
          obfuscatedHex: 'not_hex',
          chunks: splitCredentialIntoChunks('fallback_chunk_id'),
          legacyPlain: 'legacy_id',
        ),
        'fallback_chunk_id',
      );
    });
  });
}
