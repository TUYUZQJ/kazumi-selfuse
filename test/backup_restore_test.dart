import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/core_module.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/bangumi/bangumi_tag.dart';
import 'package:kazumi/modules/collect/collect_module.dart';
import 'package:kazumi/modules/history/history_module.dart';
import 'package:kazumi/modules/search/search_history_module.dart';
import 'package:kazumi/pages/collect/collect_controller.dart';
import 'package:kazumi/pages/history/history_controller.dart';
import 'package:kazumi/pages/my/my_controller.dart';
import 'package:kazumi/pages/settings/backup_settings_page.dart';
import 'package:kazumi/pages/settings/player_settings.dart';
import 'package:kazumi/pages/settings/settings_page.dart';
import 'package:kazumi/plugins/plugins.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/repositories/collect_crud_repository.dart';
import 'package:kazumi/repositories/danmaku_shield_repository.dart';
import 'package:kazumi/repositories/danmaku_source_memory_repository.dart';
import 'package:kazumi/repositories/download_repository.dart';
import 'package:kazumi/repositories/history_repository.dart';
import 'package:kazumi/services/backup/backup_controller.dart';
import 'package:kazumi/services/backup/backup_crypto.dart';
import 'package:kazumi/services/backup/backup_models.dart';
import 'package:kazumi/services/backup/backup_service.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/sync/webdav.dart';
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

class _FakeFilePicker extends FilePicker {
  String? nextSavePath;
  FilePickerResult? nextPickResult;
  Uint8List? lastSavedBytes;
  FileType? lastSaveFileType;
  FileType? lastPickFileType;

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    lastSaveFileType = type;
    lastSavedBytes = bytes;
    return nextSavePath;
  }

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    lastPickFileType = type;
    return nextPickResult;
  }
}

BangumiItem _sampleBangumi(int id, {String? name}) {
  return BangumiItem(
    id: id,
    type: 2,
    name: name ?? 'Bangumi $id',
    nameCn: '番剧 $id',
    summary: 'Summary for $id',
    airDate: '2026-01-01',
    airWeekday: 4,
    rank: id,
    images: const <String, String>{
      'large': 'https://example.com/large.jpg',
      'common': '',
      'medium': '',
      'small': '',
      'grid': '',
    },
    tags: <BangumiTag>[BangumiTag(name: '奇幻', count: 42, totalCount: 100)],
    alias: <String>['Alias $id'],
    ratingScore: 8.7,
    votes: 1000,
    votesCount: const <int>[1, 2, 3, 4, 5, 6, 7, 8, 9, 10],
    info: 'TV',
  );
}

Plugin _samplePlugin(String name, {String version = '1.0', String? baseUrl}) {
  return Plugin.fromTemplate()
    ..name = name
    ..version = version
    ..baseUrl = baseUrl ?? 'https://$name.example.com'
    ..searchURL = 'https://$name.example.com/search?q=@keyword'
    ..searchList = '//div[@class="item"]'
    ..searchName = './/a/text()'
    ..searchResult = './/a/@href'
    ..chapterRoads = '//ul[@class="roads"]'
    ..chapterResult = './/a';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const testIterations = 2000;

  late Directory rootDir;
  late Directory snapshotsDir;
  late PathProviderPlatform originalPaths;
  late PluginsController pluginsController;
  late CollectController collectController;
  late HistoryController historyController;
  late MyController myController;
  late DanmakuShieldRepository shieldRepository;
  late JellyfinService jellyfinService;
  late WebDav webDav;
  late BackupService backupService;
  late DateTime fakeNow;

  Future<void> clearAllStorage() async {
    final existingSettings = GStorage.exportSettingEntries();
    for (final key in existingSettings.keys) {
      await GStorage.deleteRawSettingByName(key);
    }
    await GStorage.flushSettings();
    await GStorage.collectibles.clear();
    await GStorage.collectChanges.clear();
    await GStorage.histories.clear();
    await GStorage.shieldList.clear();
    await GStorage.searchHistory.clear();
    await GStorage.playbackMemory.clear();
    await GStorage.danmakuSourceMemory.clear();
    await GStorage.flushAllPersistentBoxes();

    await pluginsController.replacePluginsFromBackup(const <Plugin>[]);
    collectController.loadCollectibles();
    historyController.init();
    await myController.loadShieldList();
    jellyfinService.reloadFromStorage();
    webDav.initialized = false;

    if (await snapshotsDir.exists()) {
      await snapshotsDir.delete(recursive: true);
    }
    await snapshotsDir.create(recursive: true);
  }

  setUpAll(() async {
    rootDir = await Directory.systemTemp.createTemp('kazumi_backup_test_');
    snapshotsDir = Directory(p.join(rootDir.path, 'snapshots'));
    await snapshotsDir.create(recursive: true);
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(rootDir.path);
    Hive.init(p.join(rootDir.path, 'hive'));
    await GStorage.init();

    pluginsController = PluginsController();
    await pluginsController.init();
    final collectCrudRepo = CollectCrudRepository();
    collectController = CollectController(collectCrudRepo);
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
  });

  setUp(() async {
    fakeNow = DateTime.utc(2026, 12, 3, 8, 0, 0);
    backupService = BackupService(
      pluginsController: pluginsController,
      collectController: collectController,
      historyController: historyController,
      myController: myController,
      danmakuShieldRepository: shieldRepository,
      jellyfinService: jellyfinService,
      webDav: webDav,
      snapshotDirectoryProvider: () => snapshotsDir,
      kdfIterations: testIterations,
      appVersionProvider: () => '2.4.7-test',
      platformProvider: () => 'windows',
      nowProvider: () {
        fakeNow = fakeNow.add(const Duration(seconds: 1));
        return fakeNow;
      },
    );
    await clearAllStorage();
  });

  tearDownAll(() async {
    jellyfinService.dispose();
    await shieldRepository.dispose();
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    for (var attempt = 0; attempt < 5; attempt++) {
      if (!await rootDir.exists()) break;
      try {
        await rootDir.delete(recursive: true);
        break;
      } on FileSystemException {
        if (attempt == 4) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  group('BackupCrypto', () {
    test(
      'encrypt/decrypt round-trip, distinct ciphertexts, and no plaintext leakage',
      () async {
        final payload = <String, dynamic>{
          'jellyfinPassword': 'SuperSecretPassword!@#',
          'bangumiAccessToken': 'bgm_live_token_987654',
          'webDavPasswd': 'dav_pass_xyz',
        };
        const passphrase = 'CorrectHorseBatteryStaple';

        final env1 = await BackupCrypto.encryptJson(
          payload,
          passphrase,
          iterations: testIterations,
        );
        final env2 = await BackupCrypto.encryptJson(
          payload,
          passphrase,
          iterations: testIterations,
        );

        expect(env1.algorithm, BackupCrypto.algorithmId);
        expect(env1.iterations, testIterations);
        expect(env1.salt, isNot(equals(env2.salt)));
        expect(env1.nonce, isNot(equals(env2.nonce)));
        expect(env1.ciphertext, isNot(equals(env2.ciphertext)));

        final serialized = jsonEncode(env1.toJson());
        expect(serialized, isNot(contains('SuperSecretPassword!@#')));
        expect(serialized, isNot(contains('bgm_live_token_987654')));
        expect(serialized, isNot(contains('dav_pass_xyz')));

        final decrypted = await BackupCrypto.decryptJson(
          EncryptedSecretsEnvelope.fromJson(
            Map<String, dynamic>.from(jsonDecode(serialized) as Map),
          ),
          passphrase,
        );
        expect(decrypted, equals(payload));
      },
    );

    test(
      'wrong passphrase, tampered ciphertext, and tampered MAC throw BackupCryptoException',
      () async {
        final env = await BackupCrypto.encryptJson(
          const <String, dynamic>{'jellyfinPassword': 'secret-value'},
          'valid-passphrase',
          iterations: testIterations,
        );

        await expectLater(
          BackupCrypto.decryptJson(env, 'wrong-passphrase'),
          throwsA(isA<BackupCryptoException>()),
        );

        final cipherBytes = Uint8List.fromList(base64Decode(env.ciphertext));
        cipherBytes[0] ^= 0x01;
        final tamperedCipher = EncryptedSecretsEnvelope(
          algorithm: env.algorithm,
          iterations: env.iterations,
          salt: env.salt,
          nonce: env.nonce,
          ciphertext: base64Encode(cipherBytes),
          mac: env.mac,
        );
        await expectLater(
          BackupCrypto.decryptJson(tamperedCipher, 'valid-passphrase'),
          throwsA(isA<BackupCryptoException>()),
        );

        final macBytes = Uint8List.fromList(base64Decode(env.mac));
        macBytes[macBytes.length - 1] ^= 0x80;
        final tamperedMac = EncryptedSecretsEnvelope(
          algorithm: env.algorithm,
          iterations: env.iterations,
          salt: env.salt,
          nonce: env.nonce,
          ciphertext: env.ciphertext,
          mac: base64Encode(macBytes),
        );
        await expectLater(
          BackupCrypto.decryptJson(tamperedMac, 'valid-passphrase'),
          throwsA(isA<BackupCryptoException>()),
        );
      },
    );
  });

  group('Full Export & Restore Round-Trip', () {
    test('round-trips all five categories losslessly', () async {
      // 1. Settings: theme, interface, all 5 feature flags, navigation, audio,
      // subtitle style, Jellyfin multi-URL, prebuffer, danmaku, shortcuts,
      // danmaku shields, danmaku search history.
      await GStorage.putSetting(SettingsKeys.themeMode, 'dark');
      await GStorage.putSetting(SettingsKeys.themeColor, 'ff2196f3');
      await GStorage.putSetting(SettingsKeys.oledEnhance, true);
      await GStorage.putSetting(
        SettingsKeys.defaultStartupPage,
        '/tab/timeline/',
      );
      await GStorage.putSetting(SettingsKeys.showRating, false);
      await GStorage.putSetting(SettingsKeys.defaultCollectLayout, 'grid');
      await GStorage.putSetting(SettingsKeys.exitBehavior, 1);

      await GStorage.putSetting(SettingsKeys.featureNewHome, true);
      await GStorage.putSetting(SettingsKeys.featureCapsuleAppBar, true);
      await GStorage.putSetting(SettingsKeys.featureCompactHud, true);
      await GStorage.putSetting(SettingsKeys.featureWavyProgress, true);
      await GStorage.putSetting(SettingsKeys.featureImmersiveBars, true);

      await GStorage.putSetting(
        SettingsKeys.navigationTabs,
        '["popular","timeline","collect","my"]',
      );
      await GStorage.putSetting(
        SettingsKeys.audioSelectionMode,
        'languagePriority',
      );
      await GStorage.putSetting(
        SettingsKeys.preferredAudioLanguages,
        '[{"id":"ja","enabled":true},{"id":"zh","enabled":true}]',
      );
      await GStorage.putSetting(
        SettingsKeys.rememberManualAudioSelection,
        false,
      );

      await GStorage.putSetting(SettingsKeys.subtitleFontScale, 1.25);
      await GStorage.putSetting(SettingsKeys.subtitleBottomMarginPortrait, 40.0);
      await GStorage.putSetting(
        SettingsKeys.subtitleBottomMarginLandscape,
        56.0,
      );
      await GStorage.putSetting(SettingsKeys.subtitleOutlineWidth, 2.5);
      await GStorage.putSetting(SettingsKeys.subtitleShadowEnabled, false);
      await GStorage.putSetting(SettingsKeys.subtitleBackgroundOpacity, 0.5);

      await GStorage.putSetting(
        SettingsKeys.jellyfinServerUrl,
        'http://192.168.1.10:8096',
      );
      await GStorage.putSetting(
        SettingsKeys.jellyfinServerUrls,
        '["http://192.168.1.10:8096","https://jf.example.com"]',
      );
      await GStorage.putSetting(
        SettingsKeys.jellyfinActiveServerUrl,
        'https://jf.example.com',
      );
      await GStorage.putSetting(SettingsKeys.jellyfinUsername, 'animeFan');
      await GStorage.putSetting(SettingsKeys.jellyfinUserId, 'user-007');
      await GStorage.putSetting(SettingsKeys.jellyfinServerName, 'HomeNAS');
      await GStorage.putSetting(SettingsKeys.jellyfinServerVersion, '10.10.3');

      await GStorage.putSetting(SettingsKeys.prebufferEnabled, false);
      await GStorage.putSetting(SettingsKeys.prebufferSeconds, 12);
      await GStorage.putSetting(SettingsKeys.danmakuRememberSource, false);

      await GStorage.putStringListSettingByName('shortcut_playorpause', [
        ' ',
        'K',
      ]);
      await GStorage.putStringListSettingByName('shortcut_fullscreen', ['F']);
      await GStorage.putStringListSettingByName('danmakuSearchHistory_42', [
        '葬送的芙莉莲',
        'Frieren',
      ]);
      await shieldRepository.setRule('剧透', deleted: false);
      await shieldRepository.setRule(r'/^刷屏+$/', deleted: false);

      // 2. PlaybackMemory & DanmakuSourceMemory (including a legacy api_key
      // that must be scrubbed on export).
      await GStorage.playbackMemory.put(
        'video:jellyfin:ep1',
        jsonEncode({
          'version': 1,
          'updatedAtMs': 5000,
          'subtitle': {
            'disabled': false,
            'externalPath':
                'http://192.168.1.10:8096/Subtitles/Stream.ass?api_key=LEAKED_SUB_TOKEN&static=true',
            'trackLanguage': 'chi',
            'fontScale': 1.2,
          },
          'audio': {'trackId': '2', 'trackLanguage': 'jpn'},
        }),
      );
      await GStorage.danmakuSourceMemory.put(
        'series:bangumi:42',
        jsonEncode({
          'animeId': 12345,
          'animeTitle': '葬送的芙莉莲',
          'episodeOffset': 0,
          'updatedAtMs': 6000,
          'episodeOverrides': {
            '3': {'episodeId': 99903, 'updatedAtMs': 6100},
          },
        }),
      );

      // 3. Plugins
      await pluginsController.replacePluginsFromBackup([
        _samplePlugin('AlphaSource', version: '2.1'),
        _samplePlugin('BetaSource', version: '1.3'),
      ]);

      // 4. Collectibles
      final item101 = _sampleBangumi(101, name: 'Frieren');
      final item202 = _sampleBangumi(202, name: 'Dungeon Meshi');
      await GStorage.replaceCollectiblesAtomic({
        101: CollectedBangumi(item101, DateTime.utc(2026, 6, 1, 12, 0), 1),
        202: CollectedBangumi(item202, DateTime.utc(2026, 6, 2, 12, 0), 4),
      });

      // 5. Histories & SearchHistory
      final history = History(
        item101,
        5,
        'AlphaSource',
        DateTime.utc(2026, 6, 3, 18, 30),
        'https://alphasource.example.com/bangumi/101',
        '第5话',
        entryKind: HistoryEntryKind.online,
        episodePageUrl: '/watch/101/5',
      );
      history.progresses[4] = Progress(4, 0, 900000, updatedAtMs: 1700000004000);
      history.progresses[5] = Progress(5, 1, 450000, updatedAtMs: 1700000005000);
      await GStorage.histories.put(history.key, history);
      await GStorage.searchHistory.put(
        '1700000001000',
        SearchHistory('芙莉莲', 1700000001000),
      );
      await GStorage.searchHistory.put(
        '1700000002000',
        SearchHistory('迷宫饭', 1700000002000),
      );

      // Export all categories.
      final exportedBytes = await backupService.exportBackupBytes(
        BackupExportOptions(),
      );
      final rawJson = utf8.decode(exportedBytes);
      expect(rawJson, isNot(contains('LEAKED_SUB_TOKEN')));

      final preview = backupService.previewBackupBytes(exportedBytes);
      expect(preview.schemaVersion, BackupSchema.currentSchemaVersion);
      expect(preview.appVersion, '2.4.7-test');
      expect(preview.containsEncryptedSecrets, isFalse);
      expect(preview.availableCategories, equals(BackupCategory.values.toSet()));
      expect(preview.counts.pluginsCount, 2);
      expect(preview.counts.collectiblesCount, 2);
      expect(preview.counts.historiesCount, 1);
      expect(preview.counts.searchHistoryCount, 2);
      expect(preview.counts.playbackMemoryCount, 1);
      expect(preview.counts.danmakuSourceMemoryCount, 1);

      // Wipe everything to simulate a fresh device.
      await clearAllStorage();
      expect(GStorage.getSetting(SettingsKeys.featureNewHome), isFalse);
      expect(pluginsController.pluginList, isEmpty);
      expect(GStorage.collectibles.isEmpty, isTrue);
      expect(GStorage.histories.isEmpty, isTrue);

      // Restore all categories.
      final restoreResult = await backupService.restoreBackupBytes(
        exportedBytes,
        categories: BackupCategory.values.toSet(),
        mode: BackupRestoreMode.overwrite,
        createAutoSnapshot: false,
      );
      expect(restoreResult.mode, BackupRestoreMode.overwrite);
      expect(restoreResult.secretsRestored, isFalse);

      // Verify all settings round-tripped cleanly.
      expect(GStorage.getSetting(SettingsKeys.themeMode), 'dark');
      expect(GStorage.getSetting(SettingsKeys.themeColor), 'ff2196f3');
      expect(GStorage.getSetting(SettingsKeys.oledEnhance), isTrue);
      expect(
        GStorage.getSetting(SettingsKeys.defaultStartupPage),
        '/tab/timeline/',
      );
      expect(GStorage.getSetting(SettingsKeys.showRating), isFalse);
      expect(GStorage.getSetting(SettingsKeys.defaultCollectLayout), 'grid');
      expect(GStorage.getSetting(SettingsKeys.exitBehavior), 1);

      expect(GStorage.getSetting(SettingsKeys.featureNewHome), isTrue);
      expect(GStorage.getSetting(SettingsKeys.featureCapsuleAppBar), isTrue);
      expect(GStorage.getSetting(SettingsKeys.featureCompactHud), isTrue);
      expect(GStorage.getSetting(SettingsKeys.featureWavyProgress), isTrue);
      expect(GStorage.getSetting(SettingsKeys.featureImmersiveBars), isTrue);

      expect(
        GStorage.getSetting(SettingsKeys.navigationTabs),
        '["popular","timeline","collect","my"]',
      );
      expect(
        GStorage.getSetting(SettingsKeys.audioSelectionMode),
        'languagePriority',
      );
      expect(
        GStorage.getSetting(SettingsKeys.preferredAudioLanguages),
        '[{"id":"ja","enabled":true},{"id":"zh","enabled":true}]',
      );
      expect(
        GStorage.getSetting(SettingsKeys.rememberManualAudioSelection),
        isFalse,
      );

      expect(GStorage.getSetting(SettingsKeys.subtitleFontScale), 1.25);
      expect(
        GStorage.getSetting(SettingsKeys.subtitleBottomMarginPortrait),
        40.0,
      );
      expect(
        GStorage.getSetting(SettingsKeys.subtitleBottomMarginLandscape),
        56.0,
      );
      expect(GStorage.getSetting(SettingsKeys.subtitleOutlineWidth), 2.5);
      expect(GStorage.getSetting(SettingsKeys.subtitleShadowEnabled), isFalse);
      expect(GStorage.getSetting(SettingsKeys.subtitleBackgroundOpacity), 0.5);

      expect(
        GStorage.getSetting(SettingsKeys.jellyfinServerUrls),
        '["http://192.168.1.10:8096","https://jf.example.com"]',
      );
      expect(
        GStorage.getSetting(SettingsKeys.jellyfinActiveServerUrl),
        'https://jf.example.com',
      );
      expect(GStorage.getSetting(SettingsKeys.jellyfinUsername), 'animeFan');
      expect(GStorage.getSetting(SettingsKeys.jellyfinUserId), 'user-007');
      expect(GStorage.getSetting(SettingsKeys.prebufferEnabled), isFalse);
      expect(GStorage.getSetting(SettingsKeys.prebufferSeconds), 12);
      expect(GStorage.getSetting(SettingsKeys.danmakuRememberSource), isFalse);

      expect(
        GStorage.getStringListSettingByName('shortcut_playorpause'),
        equals([' ', 'K']),
      );
      expect(
        GStorage.getStringListSettingByName('danmakuSearchHistory_42'),
        equals(['葬送的芙莉莲', 'Frieren']),
      );
      expect(
        shieldRepository.getRules().toSet(),
        equals({'剧透', r'/^刷屏+$/'}),
      );
      expect(myController.shieldList.toSet(), equals({'剧透', r'/^刷屏+$/'}));

      // Verify playbackMemory & danmakuSourceMemory.
      final restoredPb = jsonDecode(
        GStorage.playbackMemory.get('video:jellyfin:ep1')!,
      ) as Map<String, dynamic>;
      expect(restoredPb['audio']['trackLanguage'], 'jpn');
      expect(
        restoredPb['subtitle']['externalPath'],
        'http://192.168.1.10:8096/Subtitles/Stream.ass?static=true',
      );
      final restoredDm = jsonDecode(
        GStorage.danmakuSourceMemory.get('series:bangumi:42')!,
      ) as Map<String, dynamic>;
      expect(restoredDm['animeId'], 12345);
      expect(restoredDm['episodeOverrides']['3']['episodeId'], 99903);

      // Verify plugins, collectibles, histories, and live controllers.
      expect(
        pluginsController.pluginList.map((e) => e.name).toList(),
        equals(['AlphaSource', 'BetaSource']),
      );
      expect(collectController.collectibles.length, 2);
      expect(GStorage.collectibles.get(101)?.type, 1);
      expect(GStorage.collectibles.get(202)?.type, 4);

      expect(historyController.histories.length, 1);
      final restoredHistory = GStorage.histories.get(history.key)!;
      expect(restoredHistory.lastWatchEpisode, 5);
      expect(restoredHistory.lastWatchEpisodeName, '第5话');
      expect(restoredHistory.episodePageUrl, '/watch/101/5');
      expect(restoredHistory.progresses[4]?.progress.inMilliseconds, 900000);
      expect(restoredHistory.progresses[5]?.progress.inMilliseconds, 450000);
      expect(
        GStorage.searchHistory.values.map((e) => e.keyword).toSet(),
        equals({'芙莉莲', '迷宫饭'}),
      );
    });
  });

  group('Sensitive Credentials Protection', () {
    const jfPass = 'JF_SUPER_SECRET_PASS_123';
    const jfToken = 'JF_TOKEN_SECRET_456';
    const bgmToken = 'BGM_ACCESS_TOKEN_789';
    const davUser = 'WEBDAV_SECRET_USER';
    const davPass = 'WEBDAV_SECRET_PASS';
    const urlEmbeddedUser = 'EMBED_USER';
    const urlEmbeddedPass = 'EMBED_PASS';

    Future<void> seedSensitiveSettings() async {
      await GStorage.putSetting(SettingsKeys.jellyfinPassword, jfPass);
      await GStorage.putSetting(SettingsKeys.jellyfinAccessToken, jfToken);
      await GStorage.putSetting(SettingsKeys.bangumiAccessToken, bgmToken);
      await GStorage.putSetting(SettingsKeys.webDavUsername, davUser);
      await GStorage.putSetting(SettingsKeys.webDavPassword, davPass);
      await GStorage.putSetting(
        SettingsKeys.webDavURL,
        'https://$urlEmbeddedUser:$urlEmbeddedPass@dav.example.com/dav',
      );
      await GStorage.putSetting(
        SettingsKeys.proxyUrl,
        'http://$urlEmbeddedUser:$urlEmbeddedPass@127.0.0.1:7890',
      );
      await GStorage.putSetting(
        SettingsKeys.proxyTestUrl,
        'https://$urlEmbeddedUser:$urlEmbeddedPass@check.example.com/ping',
      );
      await GStorage.putSetting(SettingsKeys.themeMode, 'dark');
    }

    test(
      'default export omits all secrets and scrubs embedded URL userinfo',
      () async {
        await seedSensitiveSettings();

        final rawJson = await backupService.exportBackupJson(
          BackupExportOptions(),
        );

        for (final secret in const [
          jfPass,
          jfToken,
          bgmToken,
          davUser,
          davPass,
          urlEmbeddedUser,
          urlEmbeddedPass,
        ]) {
          expect(rawJson, isNot(contains(secret)));
        }

        final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
        expect(decoded['containsEncryptedSecrets'], isFalse);
        expect(decoded['encryptedSecrets'], isNull);

        final settingsValues =
            (decoded['sections']['settings']['values'] as Map)
                .cast<String, dynamic>();
        expect(settingsValues[SettingsKeys.webDavURL.name], 'https://dav.example.com/dav');
        expect(settingsValues[SettingsKeys.proxyUrl.name], 'http://127.0.0.1:7890');
        expect(
          settingsValues[SettingsKeys.proxyTestUrl.name],
          'https://check.example.com/ping',
        );
        for (final sensitiveKey in BackupSchema.sensitiveSettingKeys) {
          expect(settingsValues.containsKey(sensitiveKey), isFalse);
        }
      },
    );

    test(
      'encrypted export hides plaintext, rejects wrong passphrase cleanly, restores with right passphrase, and skips secrets when unchecked',
      () async {
        await seedSensitiveSettings();

        final encryptedBytes = await backupService.exportBackupBytes(
          BackupExportOptions(
            includeEncryptedSecrets: true,
            passphrase: 'BackupPass!2026',
          ),
        );
        final rawJson = utf8.decode(encryptedBytes);

        // Zero plaintext secrets anywhere in the serialized output.
        for (final secret in const [
          jfPass,
          jfToken,
          bgmToken,
          davUser,
          davPass,
          'BackupPass!2026',
        ]) {
          expect(rawJson, isNot(contains(secret)));
        }

        final preview = backupService.previewBackupBytes(encryptedBytes);
        expect(preview.containsEncryptedSecrets, isTrue);
        expect(preview.secretKeyCount, 5);

        // Prepare distinct local state on target device.
        await clearAllStorage();
        await GStorage.putSetting(SettingsKeys.themeMode, 'light');
        await GStorage.putSetting(
          SettingsKeys.jellyfinPassword,
          'LOCAL_ORIGINAL_PASS',
        );

        // 1. Wrong passphrase must throw BEFORE mutating live storage or
        // creating snapshots.
        await expectLater(
          backupService.restoreBackupBytes(
            encryptedBytes,
            categories: {BackupCategory.settings},
            mode: BackupRestoreMode.overwrite,
            restoreSecrets: true,
            secretsPassphrase: 'WrongPass123',
            createAutoSnapshot: true,
          ),
          throwsA(isA<BackupCryptoException>()),
        );
        expect(GStorage.getSetting(SettingsKeys.themeMode), 'light');
        expect(
          GStorage.getSetting(SettingsKeys.jellyfinPassword),
          'LOCAL_ORIGINAL_PASS',
        );
        expect(await backupService.listLocalSnapshots(), isEmpty);

        // 2. Restoring with restoreSecrets: false restores settings while
        // preserving existing local credentials.
        final skipResult = await backupService.restoreBackupBytes(
          encryptedBytes,
          categories: {BackupCategory.settings},
          mode: BackupRestoreMode.overwrite,
          restoreSecrets: false,
          createAutoSnapshot: false,
        );
        expect(skipResult.secretsRestored, isFalse);
        expect(GStorage.getSetting(SettingsKeys.themeMode), 'dark');
        expect(
          GStorage.getSetting(SettingsKeys.jellyfinPassword),
          'LOCAL_ORIGINAL_PASS',
        );

        // 3. Restoring with correct passphrase restores all 5 credentials.
        final fullResult = await backupService.restoreBackupBytes(
          encryptedBytes,
          categories: {BackupCategory.settings},
          mode: BackupRestoreMode.overwrite,
          restoreSecrets: true,
          secretsPassphrase: 'BackupPass!2026',
          createAutoSnapshot: false,
        );
        expect(fullResult.secretsRestored, isTrue);
        expect(fullResult.restoredSecretCount, 5);
        expect(GStorage.getSetting(SettingsKeys.jellyfinPassword), jfPass);
        expect(GStorage.getSetting(SettingsKeys.jellyfinAccessToken), jfToken);
        expect(GStorage.getSetting(SettingsKeys.bangumiAccessToken), bgmToken);
        expect(GStorage.getSetting(SettingsKeys.webDavUsername), davUser);
        expect(GStorage.getSetting(SettingsKeys.webDavPassword), davPass);
      },
    );
  });

  group('Schema Version & Integrity Validation', () {
    test('rejects future schemaVersion with BackupCompatibilityException', () {
      final doc = jsonEncode({
        'format': BackupSchema.backupFormatId,
        'schemaVersion': 99,
        'sections': <String, dynamic>{},
      });
      expect(
        () => backupService.previewBackupJson(doc),
        throwsA(
          isA<BackupCompatibilityException>()
              .having((e) => e.foundVersion, 'foundVersion', 99)
              .having((e) => e.message, 'message', contains('v99')),
        ),
      );
    });

    test('rejects unsupported old schemaVersion with BackupCompatibilityException', () {
      final doc = jsonEncode({
        'format': BackupSchema.backupFormatId,
        'schemaVersion': 0,
        'sections': <String, dynamic>{},
      });
      expect(
        () => backupService.previewBackupJson(doc),
        throwsA(
          isA<BackupCompatibilityException>()
              .having((e) => e.foundVersion, 'foundVersion', 0)
              .having((e) => e.message, 'message', contains('v0')),
        ),
      );
    });

    test(
      'rejects corrupted JSON, wrong format, and tampered checksum with BackupFormatException',
      () async {
        expect(
          () => backupService.previewBackupJson('{not valid json'),
          throwsA(isA<BackupFormatException>()),
        );
        expect(
          () => backupService.previewBackupJson(
            jsonEncode({'format': 'other.app', 'schemaVersion': 1}),
          ),
          throwsA(isA<BackupFormatException>()),
        );

        await GStorage.putSetting(SettingsKeys.themeMode, 'dark');
        final validJson = await backupService.exportBackupJson(
          BackupExportOptions(categories: {BackupCategory.settings}),
        );
        final tampered = jsonDecode(validJson) as Map<String, dynamic>;
        (tampered['sections']['settings']['values']
            as Map<String, dynamic>)['themeMode'] = 'light';

        expect(
          () => backupService.previewBackupJson(jsonEncode(tampered)),
          throwsA(isA<BackupFormatException>()),
        );
      },
    );
  });

  group('Merge vs Overwrite Restore Strategies', () {
    test(
      'merge preserves local-only data and selects newer records on conflicts',
      () async {
        // Seed "incoming backup" state and export it.
        await GStorage.putSetting(SettingsKeys.themeMode, 'dark');
        await shieldRepository.setRule('backup_rule', deleted: false);
        await pluginsController.replacePluginsFromBackup([
          _samplePlugin('SharedRule', version: '2.0'),
          _samplePlugin('BackupOnlyRule', version: '1.0'),
        ]);
        final sharedItem = _sampleBangumi(10, name: 'Shared Anime');
        final backupOnlyItem = _sampleBangumi(20, name: 'Backup Only Anime');
        await GStorage.replaceCollectiblesAtomic({
          10: CollectedBangumi(sharedItem, DateTime.utc(2026, 5, 1), 2), // older
          20: CollectedBangumi(backupOnlyItem, DateTime.utc(2026, 5, 5), 1),
        });
        final backupHistory = History(
          sharedItem,
          2,
          'SharedRule',
          DateTime.utc(2026, 5, 1, 10, 0),
          'https://backup.example.com/10',
          '第2集',
        );
        // Ep1 newer in backup; Ep2 older in backup; Ep3 only in backup.
        backupHistory.progresses[1] = Progress(1, 0, 50000, updatedAtMs: 2000);
        backupHistory.progresses[2] = Progress(2, 0, 10000, updatedAtMs: 1000);
        backupHistory.progresses[3] = Progress(3, 0, 30000, updatedAtMs: 1500);
        await GStorage.histories.put(backupHistory.key, backupHistory);

        await GStorage.playbackMemory.put(
          'video:shared-newer-local',
          jsonEncode({
            'version': 1,
            'updatedAtMs': 1000,
            'audio': {'trackLanguage': 'eng'},
          }),
        );
        await GStorage.playbackMemory.put(
          'video:shared-newer-backup',
          jsonEncode({
            'version': 1,
            'updatedAtMs': 3000,
            'audio': {'trackLanguage': 'jpn'},
          }),
        );
        await GStorage.danmakuSourceMemory.put(
          'series:bangumi:10',
          jsonEncode({
            'animeId': 100,
            'updatedAtMs': 1500,
            'episodeOverrides': {
              '1': {'episodeId': 1001, 'updatedAtMs': 2500}, // newer in backup
              '2': {'episodeId': 1002, 'updatedAtMs': 1000}, // older in backup
              '4': {'episodeId': 1004, 'updatedAtMs': 1200}, // backup-only
            },
          }),
        );

        final backupBytes = await backupService.exportBackupBytes(
          BackupExportOptions(),
        );

        // Now establish distinct local state.
        await clearAllStorage();
        await GStorage.putSetting(SettingsKeys.showRating, false);
        await shieldRepository.setRule('local_rule', deleted: false);
        await pluginsController.replacePluginsFromBackup([
          _samplePlugin('SharedRule', version: '1.0'),
          _samplePlugin('LocalOnlyRule', version: '1.0'),
        ]);
        final localOnlyItem = _sampleBangumi(30, name: 'Local Only Anime');
        await GStorage.replaceCollectiblesAtomic({
          10: CollectedBangumi(sharedItem, DateTime.utc(2026, 6, 1), 4), // newer
          30: CollectedBangumi(localOnlyItem, DateTime.utc(2026, 6, 2), 1),
        });
        final localHistory = History(
          sharedItem,
          2,
          'SharedRule',
          DateTime.utc(2026, 6, 1, 10, 0),
          'https://local.example.com/10',
          '第2集(新)',
        );
        localHistory.progresses[1] = Progress(1, 0, 20000, updatedAtMs: 1000);
        localHistory.progresses[2] = Progress(2, 0, 80000, updatedAtMs: 3000);
        await GStorage.histories.put(localHistory.key, localHistory);

        final localOnlyHistory = History(
          localOnlyItem,
          1,
          'LocalOnlyRule',
          DateTime.utc(2026, 6, 2, 10, 0),
          'https://local.example.com/30',
          '第1集',
        );
        await GStorage.histories.put(localOnlyHistory.key, localOnlyHistory);

        await GStorage.playbackMemory.put(
          'video:shared-newer-local',
          jsonEncode({
            'version': 1,
            'updatedAtMs': 2000,
            'audio': {'trackLanguage': 'chi'},
          }),
        );
        await GStorage.playbackMemory.put(
          'video:shared-newer-backup',
          jsonEncode({
            'version': 1,
            'updatedAtMs': 1000,
            'audio': {'trackLanguage': 'eng'},
          }),
        );
        await GStorage.danmakuSourceMemory.put(
          'series:bangumi:10',
          jsonEncode({
            'animeId': 200,
            'updatedAtMs': 2000,
            'episodeOverrides': {
              '1': {'episodeId': 2001, 'updatedAtMs': 1000}, // older
              '2': {'episodeId': 2002, 'updatedAtMs': 3000}, // newer
              '3': {'episodeId': 2003, 'updatedAtMs': 2000}, // local-only
            },
          }),
        );

        // Execute MERGE restore.
        await backupService.restoreBackupBytes(
          backupBytes,
          categories: BackupCategory.values.toSet(),
          mode: BackupRestoreMode.merge,
          createAutoSnapshot: false,
        );

        // Settings merged: local-only showRating preserved, incoming themeMode applied.
        expect(GStorage.getSetting(SettingsKeys.showRating), isFalse);
        expect(GStorage.getSetting(SettingsKeys.themeMode), 'dark');
        // Shields unioned.
        expect(
          shieldRepository.getRules().toSet(),
          equals({'local_rule', 'backup_rule'}),
        );
        // Plugins merged: LocalOnlyRule preserved, BackupOnlyRule added, SharedRule updated.
        final pluginsByName = {
          for (final pl in pluginsController.pluginList) pl.name: pl,
        };
        expect(
          pluginsByName.keys.toSet(),
          equals({'SharedRule', 'LocalOnlyRule', 'BackupOnlyRule'}),
        );
        expect(pluginsByName['SharedRule']?.version, '2.0');

        // Collectibles merged: all 3 present, shared ID 10 kept newer local type=4.
        expect(GStorage.collectibles.keys.toSet(), equals({10, 20, 30}));
        expect(GStorage.collectibles.get(10)?.type, 4);
        expect(GStorage.collectibles.get(20)?.type, 1);
        expect(GStorage.collectibles.get(30)?.type, 1);

        // Histories merged: local-only preserved, shared item merged per-episode.
        expect(GStorage.histories.containsKey(localOnlyHistory.key), isTrue);
        final mergedHistory = GStorage.histories.get(localHistory.key)!;
        expect(mergedHistory.lastWatchEpisodeName, '第2集(新)'); // newer local watchTime
        expect(mergedHistory.progresses[1]?.progress.inMilliseconds, 50000); // newer backup
        expect(mergedHistory.progresses[2]?.progress.inMilliseconds, 80000); // newer local
        expect(mergedHistory.progresses[3]?.progress.inMilliseconds, 30000); // backup-only

        // Playback memory: newer timestamp wins per key.
        final pbLocalNewer = jsonDecode(
          GStorage.playbackMemory.get('video:shared-newer-local')!,
        ) as Map<String, dynamic>;
        expect(pbLocalNewer['audio']['trackLanguage'], 'chi');
        final pbBackupNewer = jsonDecode(
          GStorage.playbackMemory.get('video:shared-newer-backup')!,
        ) as Map<String, dynamic>;
        expect(pbBackupNewer['audio']['trackLanguage'], 'jpn');

        // Danmaku source memory: base kept newer local animeId=200 AND
        // episodeOverrides merged keeping newer updatedAtMs per episode!
        final mergedDm = jsonDecode(
          GStorage.danmakuSourceMemory.get('series:bangumi:10')!,
        ) as Map<String, dynamic>;
        expect(mergedDm['animeId'], 200);
        final overrides = mergedDm['episodeOverrides'] as Map<String, dynamic>;
        expect(overrides['1']['episodeId'], 1001);
        expect(overrides['2']['episodeId'], 2002);
        expect(overrides['3']['episodeId'], 2003);
        expect(overrides['4']['episodeId'], 1004);
      },
    );

    test(
      'overwrite replaces selected categories while always preserving device-local keys',
      () async {
        // Export a minimal backup with themeMode=light and 1 plugin.
        await GStorage.putSetting(SettingsKeys.themeMode, 'light');
        await pluginsController.replacePluginsFromBackup([
          _samplePlugin('BackupOnly'),
        ]);
        final backupBytes = await backupService.exportBackupBytes(
          BackupExportOptions(),
        );

        // Seed target device with device-local keys + extra data.
        await clearAllStorage();
        await GStorage.putSetting(SettingsKeys.themeMode, 'dark');
        await GStorage.putSetting(SettingsKeys.featureNewHome, true);
        await GStorage.putSetting(
          SettingsKeys.historySyncDeviceId,
          'dev-hist-111',
        );
        await GStorage.putSetting(
          SettingsKeys.danmakuShieldSyncDeviceId,
          'dev-shield-222',
        );
        await GStorage.putSetting(
          SettingsKeys.downloadDirectory,
          'D:\\MyAnimeDownloads',
        );
        await GStorage.putSetting(
          SettingsKeys.jellyfinDeviceId,
          'dev-jf-333',
        );
        await pluginsController.replacePluginsFromBackup([
          _samplePlugin('LocalOld1'),
          _samplePlugin('LocalOld2'),
        ]);
        await GStorage.replaceCollectiblesAtomic({
          99: CollectedBangumi(_sampleBangumi(99), DateTime.utc(2026, 1, 1), 1),
        });

        await backupService.restoreBackupBytes(
          backupBytes,
          categories: BackupCategory.values.toSet(),
          mode: BackupRestoreMode.overwrite,
          createAutoSnapshot: false,
        );

        // Portable settings & categories overwritten.
        expect(GStorage.getSetting(SettingsKeys.themeMode), 'light');
        expect(GStorage.getSetting(SettingsKeys.featureNewHome), isFalse);
        expect(
          pluginsController.pluginList.map((e) => e.name).toList(),
          equals(['BackupOnly']),
        );
        expect(GStorage.collectibles.isEmpty, isTrue);

        // Device-local keys ALWAYS preserved!
        expect(
          GStorage.getSetting(SettingsKeys.historySyncDeviceId),
          'dev-hist-111',
        );
        expect(
          GStorage.getSetting(SettingsKeys.danmakuShieldSyncDeviceId),
          'dev-shield-222',
        );
        expect(
          GStorage.getSetting(SettingsKeys.downloadDirectory),
          'D:\\MyAnimeDownloads',
        );
        expect(
          GStorage.getSetting(SettingsKeys.jellyfinDeviceId),
          'dev-jf-333',
        );
      },
    );
  });

  group('Auto-Snapshot & Rollback', () {
    test(
      'auto-snapshot encrypts secrets on disk, rollback restores exact pre-restore state, and pruning caps at 5',
      () async {
        // Build an incoming backup to restore later (with BOTH jellyfinPassword
        // and webDavPassword populated).
        await GStorage.putSetting(SettingsKeys.themeMode, 'light');
        await GStorage.putSetting(SettingsKeys.featureNewHome, false);
        await GStorage.putSetting(
          SettingsKeys.jellyfinPassword,
          'INCOMING_JF_PASS',
        );
        await GStorage.putSetting(
          SettingsKeys.webDavPassword,
          'INCOMING_DAV_PASS',
        );
        await shieldRepository.setRule('incoming_shield', deleted: false);
        await pluginsController.replacePluginsFromBackup([
          _samplePlugin('IncomingPlugin'),
        ]);
        await GStorage.replaceCollectiblesAtomic({
          500: CollectedBangumi(_sampleBangumi(500), DateTime.utc(2026, 7, 1), 2),
        });
        final incomingBytes = await backupService.exportBackupBytes(
          BackupExportOptions(
            includeEncryptedSecrets: true,
            passphrase: 'IncomingPass!99',
          ),
        );

        // Establish rich pre-restore state on device.
        await clearAllStorage();
        await GStorage.putSetting(SettingsKeys.themeMode, 'dark');
        await GStorage.putSetting(SettingsKeys.featureNewHome, true);
        await GStorage.putSetting(
          SettingsKeys.jellyfinPassword,
          'PRE_RESTORE_SECRET_PASS',
        );
        await GStorage.putSetting(
          SettingsKeys.bangumiAccessToken,
          'PRE_RESTORE_BGM_TOKEN',
        );
        await shieldRepository.setRule('pre_shield', deleted: false);
        await pluginsController.replacePluginsFromBackup([
          _samplePlugin('PrePluginA'),
          _samplePlugin('PrePluginB'),
        ]);
        final preItem = _sampleBangumi(777, name: 'Pre Anime');
        await GStorage.replaceCollectiblesAtomic({
          777: CollectedBangumi(preItem, DateTime.utc(2026, 8, 1), 1),
        });
        final preHistory = History(
          preItem,
          8,
          'PrePluginA',
          DateTime.utc(2026, 8, 2),
          'https://pre.example.com/777',
          '第8话',
        );
        preHistory.progresses[8] = Progress(8, 0, 123456, updatedAtMs: 9000);
        await GStorage.histories.put(preHistory.key, preHistory);

        // Restore incoming backup (auto-snapshot enabled).
        final restoreResult = await backupService.restoreBackupBytes(
          incomingBytes,
          categories: BackupCategory.values.toSet(),
          mode: BackupRestoreMode.overwrite,
          restoreSecrets: true,
          secretsPassphrase: 'IncomingPass!99',
          createAutoSnapshot: true,
        );
        expect(restoreResult.snapshotId, isNotNull);

        // Verify live state changed to incoming backup.
        expect(GStorage.getSetting(SettingsKeys.themeMode), 'light');
        expect(GStorage.getSetting(SettingsKeys.featureNewHome), isFalse);
        expect(
          GStorage.getSetting(SettingsKeys.jellyfinPassword),
          'INCOMING_JF_PASS',
        );
        expect(
          GStorage.getSetting(SettingsKeys.webDavPassword),
          'INCOMING_DAV_PASS',
        );
        expect(
          pluginsController.pluginList.map((e) => e.name).toList(),
          equals(['IncomingPlugin']),
        );

        // Verify snapshot file on disk has ZERO plaintext secrets!
        final snapshots = await backupService.listLocalSnapshots();
        expect(snapshots.length, 1);
        final snapshotFileContent = await File(
          snapshots.first.filePath,
        ).readAsString();
        expect(snapshotFileContent, isNot(contains('PRE_RESTORE_SECRET_PASS')));
        expect(snapshotFileContent, isNot(contains('PRE_RESTORE_BGM_TOKEN')));

        // Rollback to pre-restore snapshot.
        await backupService.rollbackToSnapshot(restoreResult.snapshotId!);

        // Verify EXACT pre-restore state is back!
        expect(GStorage.getSetting(SettingsKeys.themeMode), 'dark');
        expect(GStorage.getSetting(SettingsKeys.featureNewHome), isTrue);
        expect(
          GStorage.getSetting(SettingsKeys.jellyfinPassword),
          'PRE_RESTORE_SECRET_PASS',
        );
        expect(
          GStorage.getSetting(SettingsKeys.bangumiAccessToken),
          'PRE_RESTORE_BGM_TOKEN',
        );
        // Secret that was empty before restore is cleared back to empty on rollback!
        expect(GStorage.getSetting(SettingsKeys.webDavPassword), isEmpty);
        expect(shieldRepository.getRules(), equals(['pre_shield']));
        expect(
          pluginsController.pluginList.map((e) => e.name).toList(),
          equals(['PrePluginA', 'PrePluginB']),
        );
        expect(GStorage.collectibles.keys.toList(), equals([777]));
        expect(GStorage.histories.containsKey(preHistory.key), isTrue);
        expect(
          GStorage.histories.get(preHistory.key)?.progresses[8]?.progress
              .inMilliseconds,
          123456,
        );

        // Create 7 more snapshots -> pruning must cap total at 5 newest.
        for (var i = 0; i < 7; i++) {
          await backupService.createLocalSnapshot(reason: 'snap-$i');
        }
        final pruned = await backupService.listLocalSnapshots();
        expect(pruned.length, BackupSchema.maxLocalSnapshots);
        expect(pruned.first.reason, 'snap-6');
        expect(pruned.last.reason, 'snap-2');
      },
    );
  });

  group('BackupController & BackupSettingsPage', () {
    test('desktop export appends .json atomically and pickBackupFile validates', () async {
      await GStorage.putSetting(SettingsKeys.themeMode, 'dark');
      final picker = _FakeFilePicker();
      final controller = BackupController(
        backupService,
        filePicker: picker,
        isMobileOverride: false,
      );

      final destWithoutExt = p.join(rootDir.path, 'my_export');
      picker.nextSavePath = destWithoutExt;

      final exported = await controller.exportToUserPickedFile(
        BackupExportOptions(),
      );
      expect(exported, isNotNull);
      expect(exported!.savedLocation, '$destWithoutExt.json');
      expect(picker.lastSaveFileType, FileType.custom);
      expect(picker.lastSavedBytes, isNull);
      expect(await File(exported.savedLocation).exists(), isTrue);

      picker.nextPickResult = FilePickerResult([
        PlatformFile(
          name: 'my_export.json',
          size: exported.byteLength,
          path: exported.savedLocation,
        ),
      ]);
      final picked = await controller.pickBackupFile();
      expect(picked, isNotNull);
      expect(picker.lastPickFileType, FileType.any);
      expect(picked!.preview.schemaVersion, BackupSchema.currentSchemaVersion);
    });

    test('mobile export passes bytes via FileType.any', () async {
      final picker = _FakeFilePicker()
        ..nextSavePath = 'content://com.android.providers/document/backup.json';
      final controller = BackupController(
        backupService,
        filePicker: picker,
        isMobileOverride: true,
      );

      final exported = await controller.exportToUserPickedFile(
        BackupExportOptions(),
      );
      expect(exported, isNotNull);
      expect(picker.lastSaveFileType, FileType.any);
      expect(picker.lastSavedBytes, isNotNull);
      expect(picker.lastSavedBytes!.isNotEmpty, isTrue);
      expect(
        exported!.savedLocation,
        'content://com.android.providers/document/backup.json',
      );
    });

    testWidgets('BackupSettingsPage renders sections and export dialog defaults', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(900, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controller = BackupController(
        backupService,
        filePicker: _FakeFilePicker(),
        isMobileOverride: false,
      );

      await tester.pumpWidget(
        MaterialApp(home: BackupSettingsPage(controller: controller)),
      );
      final listDeadline = DateTime.now().add(const Duration(seconds: 5));
      while (true) {
        await tester.pump(const Duration(milliseconds: 20));
        if (find.text('暂无自动快照').evaluate().isNotEmpty) {
          break;
        }
        if (DateTime.now().isAfter(listDeadline)) {
          fail('Timed out waiting for BackupSettingsPage snapshot list to load');
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.pumpAndSettle();

      expect(find.text('导出配置备份'), findsOneWidget);
      expect(find.text('从备份文件恢复'), findsOneWidget);
      expect(find.text('恢复前自动快照（可回滚）'), findsOneWidget);
      expect(find.text('暂无自动快照'), findsOneWidget);
      expect(find.text('导出范围与隐私说明'), findsOneWidget);

      // Tap export -> dialog opens with sensitive secrets switch defaulting OFF.
      await tester.tap(find.text('导出配置备份'));
      await tester.pumpAndSettle();

      expect(find.text('包含敏感凭据（加密保护）'), findsOneWidget);
      final secretsSwitch = tester.widget<Switch>(find.byType(Switch).first);
      expect(secretsSwitch.value, isFalse);

      // Toggling ON reveals passphrase inputs and disables submit until valid.
      await tester.tap(find.text('包含敏感凭据（加密保护）'));
      await tester.pumpAndSettle();
      expect(find.text('确认备份密码'), findsOneWidget);
      final exportBtnDisabled = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '导出'),
      );
      expect(exportBtnDisabled.onPressed, isNull);
    });

    testWidgets(
      'coreModule DI resolves BackupController & DanmakuSourceMemory and SettingsIndexPage shows Backup entry',
      (tester) async {
        tester.view.physicalSize = const Size(500, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          ModularApp(
            module: coreModule,
            child: const MaterialApp(home: SettingsIndexPage()),
          ),
        );
        await tester.pumpAndSettle();

        expect(inject<IDanmakuSourceMemoryRepository>(), isNotNull);
        expect(inject<BackupService>(), isNotNull);
        expect(inject<BackupController>(), isNotNull);

        await tester.scrollUntilVisible(
          find.text('备份与恢复'),
          200,
          scrollable: find.descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          ),
        );
        expect(find.text('备份与恢复'), findsOneWidget);
      },
    );

    testWidgets('PlayerSettingsPage shows prebuffer switch and persists changes', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.runAsync(() async {
        await GStorage.putSetting(SettingsKeys.prebufferEnabled, true);
        await GStorage.putSetting(SettingsKeys.prebufferSeconds, 5);
      });

      await tester.pumpWidget(
        const MaterialApp(home: PlayerSettingsPage()),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('起播预缓冲'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('起播预缓冲'), findsOneWidget);
      expect(find.text('起播预缓冲时长'), findsOneWidget);
      expect(find.text('5 秒'), findsOneWidget);

      final prebufferRow = find.ancestor(
        of: find.text('起播预缓冲'),
        matching: find.byType(SettingsTile<dynamic>),
      );
      final inkWell = tester.widget<InkWell>(
        find.descendant(of: prebufferRow, matching: find.byType(InkWell)),
      );

      Future<void> toggleAndWait(bool expected) async {
        await tester.runAsync(() async {
          inkWell.onTap!();
        });
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (true) {
          await tester.pump();
          final currentSwitch = tester.widget<Switch>(
            find.descendant(of: prebufferRow, matching: find.byType(Switch)),
          );
          if (GStorage.getSetting(SettingsKeys.prebufferEnabled) == expected &&
              currentSwitch.value == expected) {
            break;
          }
          if (DateTime.now().isAfter(deadline)) {
            fail('Timed out waiting for prebufferEnabled to become $expected');
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        await tester.pumpAndSettle();
      }

      await toggleAndWait(false);
      expect(GStorage.getSetting(SettingsKeys.prebufferEnabled), isFalse);

      await toggleAndWait(true);
      expect(GStorage.getSetting(SettingsKeys.prebufferEnabled), isTrue);
    });
  });

  group('2.9.7 BackupService regressions (serviceHosts merge/legacy migration & atomic dandan secrets)', () {
    test('restoring pre-2.9.7 backup without serviceHosts triggers auto-migration even when serviceHostsMigrated was true', () async {
      await GStorage.putSetting(SettingsKeys.serviceHosts, '[]');
      await GStorage.putSetting(SettingsKeys.serviceHostsMigrated, true);
      await GStorage.flushSettings();
      ServiceHostRegistry.instance.reloadFromStorage(notify: false);
      expect(ServiceHostRegistry.instance.hosts, isEmpty);

      // 构造一份不含 serviceHosts 键的旧版备份，只带 Jellyfin 旧地址
      await GStorage.putSetting(
        SettingsKeys.jellyfinServerUrls,
        jsonEncode(['http://192.168.1.10:8096', 'http://100.64.1.2:8096']),
      );
      await GStorage.flushSettings();
      final bytes = await backupService.exportBackupBytes(
        BackupExportOptions(categories: const {BackupCategory.settings}),
      );
      final map = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final settingsValues =
          (map['sections']['settings']['values'] as Map<String, dynamic>);
      settingsValues.remove(SettingsKeys.serviceHosts.name);
      map.remove('checksum');
      final legacyBytes = Uint8List.fromList(utf8.encode(jsonEncode(map)));

      // 清空当前设置模拟全新 2.9.7 安装已标记 migrated=true
      await GStorage.putSetting(SettingsKeys.jellyfinServerUrls, '[]');
      await GStorage.putSetting(SettingsKeys.serviceHosts, '[]');
      await GStorage.putSetting(SettingsKeys.serviceHostsMigrated, true);
      await GStorage.flushSettings();
      ServiceHostRegistry.instance.reloadFromStorage(notify: false);

      await backupService.restoreBackupBytes(
        legacyBytes,
        categories: const {BackupCategory.settings},
        mode: BackupRestoreMode.overwrite,
        createAutoSnapshot: false,
      );

      expect(
        ServiceHostRegistry.instance.hosts.map((h) => h.host).toList(),
        const ['192.168.1.10', '100.64.1.2'],
      );
    });

    test('merge restore unions serviceHosts instead of overwriting local hosts', () async {
      await ServiceHostRegistry.instance.replaceAll(const [
        ServiceHost(
          id: 'h_incoming',
          label: '备份主机',
          host: '100.64.1.2',
          type: ServiceHostType.tailscale,
        ),
      ]);
      final backupBytes = await backupService.exportBackupBytes(
        BackupExportOptions(categories: const {BackupCategory.settings}),
      );

      await ServiceHostRegistry.instance.replaceAll(const [
        ServiceHost(
          id: 'h_local',
          label: '本机主机',
          host: '192.168.1.10',
          type: ServiceHostType.lan,
        ),
      ]);

      await backupService.restoreBackupBytes(
        backupBytes,
        categories: const {BackupCategory.settings},
        mode: BackupRestoreMode.merge,
        createAutoSnapshot: false,
      );

      expect(
        ServiceHostRegistry.instance.hosts.map((h) => h.host).toList(),
        const ['192.168.1.10', '100.64.1.2'],
      );
    });

    test('partial encrypted backup containing only dandanAppId does not corrupt existing local runtime credentials', () async {
      // 1. 导出仅含 dandanAppId 的残缺加密备份
      await GStorage.putSetting(SettingsKeys.dandanAppId, 'partial_only_id');
      await GStorage.putSetting(SettingsKeys.dandanAppSecret, '');
      await GStorage.flushSettings();
      final partialBytes = await backupService.exportBackupBytes(
        BackupExportOptions(
          categories: const {BackupCategory.settings},
          includeEncryptedSecrets: true,
          passphrase: 'TestPass!123',
        ),
      );

      // 2. 本地已有完整有效的运行时凭据
      await GStorage.putSetting(SettingsKeys.dandanAppId, 'local_valid_id');
      await GStorage.putSetting(
        SettingsKeys.dandanAppSecret,
        'local_valid_secret',
      );
      await GStorage.flushSettings();

      // 3. 恢复残缺备份：不应把 local_valid_id 覆盖成 partial_only_id
      await backupService.restoreBackupBytes(
        partialBytes,
        categories: const {BackupCategory.settings},
        mode: BackupRestoreMode.merge,
        restoreSecrets: true,
        secretsPassphrase: 'TestPass!123',
        createAutoSnapshot: false,
      );

      expect(GStorage.getSetting(SettingsKeys.dandanAppId), 'local_valid_id');
      expect(
        GStorage.getSetting(SettingsKeys.dandanAppSecret),
        'local_valid_secret',
      );
    });
  });
}
