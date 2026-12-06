import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:kazumi/modules/collect/collect_module.dart';
import 'package:kazumi/modules/danmaku/danmaku_shield_rule.dart';
import 'package:kazumi/modules/history/history_module.dart';
import 'package:kazumi/modules/history/history_sync.dart';
import 'package:kazumi/modules/player/playback_memory_models.dart';
import 'package:kazumi/modules/search/search_history_module.dart';
import 'package:kazumi/pages/collect/collect_controller.dart';
import 'package:kazumi/pages/history/history_controller.dart';
import 'package:kazumi/pages/my/my_controller.dart';
import 'package:kazumi/plugins/plugins.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/repositories/danmaku_shield_repository.dart';
import 'package:kazumi/request/apis/danmaku_api.dart';
import 'package:kazumi/request/config/api_endpoints.dart';
import 'package:kazumi/request/core/json_decode_pool.dart';
import 'package:kazumi/services/backup/backup_crypto.dart';
import 'package:kazumi/services/backup/backup_models.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/network/proxy_manager.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/network/service_host_migration.dart';
import 'package:kazumi/services/storage/history_storage_coordinator.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/sync/webdav.dart';
import 'package:kazumi/services/update/auto_updater.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class BackupService {
  BackupService({
    required PluginsController pluginsController,
    required CollectController collectController,
    required HistoryController historyController,
    required MyController myController,
    required IDanmakuShieldRepository danmakuShieldRepository,
    required JellyfinService jellyfinService,
    required WebDav webDav,
    Directory Function()? snapshotDirectoryProvider,
    int kdfIterations = BackupCrypto.defaultIterations,
    String Function()? appVersionProvider,
    String Function()? platformProvider,
    DateTime Function()? nowProvider,
  }) : _pluginsController = pluginsController,
       _collectController = collectController,
       _historyController = historyController,
       _myController = myController,
       _danmakuShieldRepository = danmakuShieldRepository,
       _jellyfinService = jellyfinService,
       _webDav = webDav,
       _snapshotDirectoryProvider = snapshotDirectoryProvider,
       _kdfIterations = kdfIterations,
       _appVersionProvider = appVersionProvider ?? (() => ApiEndpoints.version),
       _platformProvider = platformProvider ?? (() => Platform.operatingSystem),
       _nowProvider = nowProvider ?? DateTime.now;

  static const String _shortcutKeyPrefix = 'shortcut_';
  static const String _danmakuSearchHistoryPrefix = 'danmakuSearchHistory_';
  static const String _snapshotFilePrefix = 'snapshot_';
  static const String _snapshotFileSuffix = '.json';
  static const String _snapshotKeyFileName = '.snapshot.key';
  static const int _snapshotMaxKdfIterations = 10000;

  static final Map<String, SettingKey<Object?>> _settingsKeyByName = {
    for (final key in SettingsKeys.all) key.name: key,
  };

  final PluginsController _pluginsController;
  final CollectController _collectController;
  final HistoryController _historyController;
  final MyController _myController;
  final IDanmakuShieldRepository _danmakuShieldRepository;
  final JellyfinService _jellyfinService;
  final WebDav _webDav;
  final Directory Function()? _snapshotDirectoryProvider;
  final int _kdfIterations;
  final String Function() _appVersionProvider;
  final String Function() _platformProvider;
  final DateTime Function() _nowProvider;

  /// Returns current local item counts across all five backup categories for
  /// previewing export scope in the UI.
  BackupCategoryCounts getCurrentLocalCounts() {
    final rawSettings = GStorage.exportSettingEntries();
    var settingsKeyCount = 0;
    var shortcutsCount = 0;
    var danmakuSearchHistoryCount = 0;

    for (final key in SettingsKeys.all) {
      if (BackupSchema.sensitiveSettingKeys.contains(key.name) ||
          BackupSchema.deviceLocalSettingKeys.contains(key.name)) {
        continue;
      }
      if (rawSettings.containsKey(key.name)) {
        settingsKeyCount++;
      }
    }
    for (final entry in rawSettings.entries) {
      if (entry.key.startsWith(_shortcutKeyPrefix) && entry.value is List) {
        shortcutsCount++;
      } else if (entry.key.startsWith(_danmakuSearchHistoryPrefix) &&
          entry.value is List) {
        danmakuSearchHistoryCount++;
      }
    }

    final danmakuShieldCount = _danmakuShieldRepository.getRules().length;
    final playbackMemoryCount = GStorage.isPlaybackMemoryReady
        ? GStorage.playbackMemory.length
        : 0;
    final danmakuSourceMemoryCount = GStorage.isDanmakuSourceMemoryReady
        ? GStorage.danmakuSourceMemory.length
        : 0;

    return BackupCategoryCounts(
      settingsKeyCount: settingsKeyCount,
      shortcutsCount: shortcutsCount,
      danmakuShieldCount: danmakuShieldCount,
      danmakuSearchHistoryCount: danmakuSearchHistoryCount,
      playbackMemoryCount: playbackMemoryCount,
      danmakuSourceMemoryCount: danmakuSourceMemoryCount,
      pluginsCount: _pluginsController.pluginList.length,
      collectiblesCount: GStorage.collectibles.length,
      historiesCount: _deduplicatedHistoryCount(),
      searchHistoryCount: GStorage.searchHistory.length,
    );
  }

  /// Counts how many sensitive credential keys currently hold non-empty values.
  int getCurrentSecretKeyCount() => _collectSensitiveCredentials().length;

  /// Exports a portable backup document and returns its UTF-8 bytes alongside
  /// summary metadata.
  Future<BackupExportPackage> exportBackupPackage(BackupExportOptions options) {
    return _exportInternal(
      categories: options.categories,
      includeEncryptedSecrets: options.includeEncryptedSecrets,
      passphrase: options.passphrase,
      kdfIterations: _kdfIterations,
      isLocalSnapshot: false,
    );
  }

  /// Exports a portable backup as UTF-8 encoded JSON bytes.
  Future<Uint8List> exportBackupBytes(BackupExportOptions options) async {
    return (await exportBackupPackage(options)).bytes;
  }

  /// Exports a portable backup as a JSON string.
  Future<String> exportBackupJson(BackupExportOptions options) async {
    return utf8.decode(await exportBackupBytes(options));
  }

  /// Inspects and validates raw backup bytes without modifying any local state.
  BackupPreview previewBackupBytes(Uint8List bytes) {
    return _parseAndValidateDocument(bytes).preview;
  }

  /// Inspects and validates a raw JSON backup string without modifying state.
  BackupPreview previewBackupJson(String rawJson) {
    return previewBackupBytes(Uint8List.fromList(utf8.encode(rawJson)));
  }

  /// Restores selected categories from [bytes] according to [mode].
  ///
  /// Validates the entire backup and (when [restoreSecrets] is enabled)
  /// decrypts sensitive credentials BEFORE mutating any live storage. Creates
  /// an automatic local snapshot before applying changes when
  /// [createAutoSnapshot] is true.
  Future<BackupRestoreResult> restoreBackupBytes(
    Uint8List bytes, {
    required Set<BackupCategory> categories,
    required BackupRestoreMode mode,
    String? secretsPassphrase,
    bool restoreSecrets = false,
    bool createAutoSnapshot = true,
    VoidCallback? onAfterApply,
  }) {
    return _restoreInternal(
      bytes,
      categories: categories,
      mode: mode,
      secretsPassphrase: secretsPassphrase,
      restoreSecrets: restoreSecrets,
      createAutoSnapshot: createAutoSnapshot,
      isSnapshotRollback: false,
      onAfterApply: onAfterApply,
    );
  }

  /// Creates an automatic local snapshot containing all five categories plus
  /// encrypted sensitive credentials (protected with a local private key file
  /// so no plaintext secrets are ever stored on disk).
  Future<BackupSnapshotInfo> createLocalSnapshot({
    String reason = '恢复前自动快照',
  }) async {
    final snapshotsDir = await _resolveSnapshotsDirectory();
    await snapshotsDir.create(recursive: true);

    final localKey = await _getOrCreateSnapshotKey();
    final snapshotIterations = _kdfIterations < _snapshotMaxKdfIterations
        ? _kdfIterations
        : _snapshotMaxKdfIterations;

    final package = await _exportInternal(
      categories: BackupCategory.values.toSet(),
      includeEncryptedSecrets: true,
      passphrase: localKey,
      kdfIterations: snapshotIterations,
      isLocalSnapshot: true,
      snapshotReason: reason,
    );

    final now = _nowProvider().toUtc();
    final epochMs = now.millisecondsSinceEpoch;
    var snapshotId = '$_snapshotFilePrefix$epochMs';
    var targetFile = File(p.join(snapshotsDir.path, '$snapshotId$_snapshotFileSuffix'));
    var suffix = 1;
    while (await targetFile.exists()) {
      snapshotId = '$_snapshotFilePrefix${epochMs}_$suffix';
      targetFile = File(p.join(snapshotsDir.path, '$snapshotId$_snapshotFileSuffix'));
      suffix++;
    }

    await _writeBytesAtomically(targetFile, package.bytes);
    await _pruneOldSnapshots(snapshotsDir);

    return BackupSnapshotInfo(
      id: snapshotId,
      filePath: targetFile.path,
      createdAt: now.toLocal(),
      reason: reason,
      byteLength: package.bytes.length,
      counts: package.counts,
      containsEncryptedSecrets: package.includedEncryptedSecrets,
    );
  }

  /// Lists available local pre-restore snapshots sorted newest-first.
  Future<List<BackupSnapshotInfo>> listLocalSnapshots() async {
    final snapshotsDir = await _resolveSnapshotsDirectory();
    if (!await snapshotsDir.exists()) {
      return const <BackupSnapshotInfo>[];
    }

    final snapshots = <BackupSnapshotInfo>[];
    await for (final entity in snapshotsDir.list(followLinks: false)) {
      if (entity is! File) {
        continue;
      }
      final name = p.basename(entity.path);
      if (!name.startsWith(_snapshotFilePrefix) ||
          !name.endsWith(_snapshotFileSuffix)) {
        continue;
      }
      final snapshotId = name.substring(
        0,
        name.length - _snapshotFileSuffix.length,
      );
      try {
        final bytes = await entity.readAsBytes();
        final parsed = await _parseAndValidateDocumentAsync(bytes);
        snapshots.add(
          BackupSnapshotInfo(
            id: snapshotId,
            filePath: entity.path,
            createdAt: parsed.preview.createdAt.toLocal(),
            reason: parsed.snapshotReason ?? '恢复前自动快照',
            byteLength: bytes.length,
            counts: parsed.preview.counts,
            containsEncryptedSecrets: parsed.preview.containsEncryptedSecrets,
          ),
        );
      } catch (e) {
        KazumiLogger().w(
          'BackupService: skipping unreadable local snapshot $name',
          error: e,
        );
      }
    }

    snapshots.sort((a, b) {
      final timeCmp = b.createdAt.millisecondsSinceEpoch.compareTo(
        a.createdAt.millisecondsSinceEpoch,
      );
      if (timeCmp != 0) {
        return timeCmp;
      }
      return b.id.compareTo(a.id);
    });
    return snapshots;
  }

  /// Rolls back local state to the specified [snapshotId] in overwrite mode
  /// (including decrypting and restoring its exact credential state).
  Future<BackupRestoreResult> rollbackToSnapshot(
    String snapshotId, {
    VoidCallback? onAfterApply,
  }) async {
    final file = await _resolveSnapshotFile(snapshotId);
    if (!await file.exists()) {
      throw const BackupFormatException('指定的本地快照不存在或已被删除');
    }

    final bytes = await file.readAsBytes();
    final preview = previewBackupBytes(bytes);
    String? localKey;
    if (preview.containsEncryptedSecrets) {
      final keyFile = await _resolveSnapshotKeyFile();
      if (!await keyFile.exists()) {
        throw const BackupCryptoException('本地快照密钥缺失，无法解密该快照');
      }
      localKey = (await keyFile.readAsString()).trim();
    }

    return _restoreInternal(
      bytes,
      categories: BackupCategory.values.toSet(),
      mode: BackupRestoreMode.overwrite,
      secretsPassphrase: localKey,
      restoreSecrets: preview.containsEncryptedSecrets,
      createAutoSnapshot: false,
      isSnapshotRollback: true,
      onAfterApply: onAfterApply,
    );
  }

  /// Deletes a single local pre-restore snapshot by [snapshotId].
  Future<void> deleteLocalSnapshot(String snapshotId) async {
    final file = await _resolveSnapshotFile(snapshotId);
    if (await file.exists()) {
      await file.delete();
    }
  }

  Future<BackupExportPackage> _exportInternal({
    required Set<BackupCategory> categories,
    required bool includeEncryptedSecrets,
    required String? passphrase,
    required int kdfIterations,
    required bool isLocalSnapshot,
    String? snapshotReason,
  }) async {
    if (categories.isEmpty) {
      throw const BackupFormatException('请至少选择一个要导出的分类');
    }

    if (includeEncryptedSecrets) {
      final pwd = passphrase ?? '';
      if (!isLocalSnapshot && pwd.length < BackupSchema.minPassphraseLength) {
        throw const BackupFormatException(
          '请设置至少 ${BackupSchema.minPassphraseLength} 位的备份密码',
        );
      }
      if (pwd.isEmpty) {
        throw const BackupCryptoException('备份密码不能为空');
      }
    }

    await GStorage.flushAllPersistentBoxes();

    final sections = <String, dynamic>{};
    var settingsKeyCount = 0;
    var shortcutsCount = 0;
    var danmakuShieldCount = 0;
    var danmakuSearchHistoryCount = 0;
    var playbackMemoryCount = 0;
    var danmakuSourceMemoryCount = 0;
    var pluginsCount = 0;
    var collectiblesCount = 0;
    var historiesCount = 0;
    var searchHistoryCount = 0;

    if (categories.contains(BackupCategory.settings)) {
      final settingsData = _exportSettingsSection();
      sections[BackupCategory.settings.id] = settingsData.section;
      settingsKeyCount = settingsData.settingsKeyCount;
      shortcutsCount = settingsData.shortcutsCount;
      danmakuShieldCount = settingsData.danmakuShieldCount;
      danmakuSearchHistoryCount = settingsData.danmakuSearchHistoryCount;
    }

    if (categories.contains(BackupCategory.playbackMemory)) {
      final memoryData = _exportPlaybackMemorySection();
      sections[BackupCategory.playbackMemory.id] = memoryData.section;
      playbackMemoryCount = memoryData.playbackMemoryCount;
      danmakuSourceMemoryCount = memoryData.danmakuSourceMemoryCount;
    }

    if (categories.contains(BackupCategory.plugins)) {
      final plugins = _pluginsController.exportPluginsJsonList();
      sections[BackupCategory.plugins.id] = plugins;
      pluginsCount = plugins.length;
    }

    if (categories.contains(BackupCategory.collectibles)) {
      final collectibles = _exportCollectiblesSection();
      sections[BackupCategory.collectibles.id] = collectibles;
      collectiblesCount = collectibles.length;
    }

    if (categories.contains(BackupCategory.histories)) {
      final historiesData = await _exportHistoriesSection();
      sections[BackupCategory.histories.id] = historiesData.section;
      historiesCount = historiesData.historiesCount;
      searchHistoryCount = historiesData.searchHistoryCount;
    }

    Map<String, dynamic>? encryptedSecretsJson;
    var containsEncryptedSecrets = false;
    var secretKeyCount = 0;

    if (includeEncryptedSecrets) {
      final secrets = _collectSensitiveCredentials(
        includeEmptyKeys: isLocalSnapshot,
      );
      final nonEmptyCount = secrets.values.where((v) => v.isNotEmpty).length;
      if (isLocalSnapshot || nonEmptyCount > 0) {
        final envelope = await BackupCrypto.encryptJson(
          secrets,
          passphrase!,
          iterations: kdfIterations,
        );
        encryptedSecretsJson = envelope.toJson();
        containsEncryptedSecrets = true;
        secretKeyCount = nonEmptyCount;
      }
    }

    final checksum = _computeSectionsChecksum(
      sections: sections,
      encryptedSecrets: encryptedSecretsJson,
    );

    final createdAt = _nowProvider().toUtc();
    final orderedCategories = [
      for (final category in BackupCategory.values)
        if (categories.contains(category)) category.id,
    ];

    final document = <String, dynamic>{
      'format': BackupSchema.backupFormatId,
      'schemaVersion': BackupSchema.currentSchemaVersion,
      'createdAt': createdAt.toIso8601String(),
      'appVersion': _appVersionProvider(),
      'platform': _platformProvider(),
      'categories': orderedCategories,
      'containsEncryptedSecrets': containsEncryptedSecrets,
      'secretKeyCount': secretKeyCount,
      if (isLocalSnapshot) 'snapshotFullSecrets': true,
      'snapshotReason': ?snapshotReason,
      'checksum': checksum,
      'sections': sections,
      'encryptedSecrets': encryptedSecretsJson,
    };

    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(document)));
    final counts = BackupCategoryCounts(
      settingsKeyCount: settingsKeyCount,
      shortcutsCount: shortcutsCount,
      danmakuShieldCount: danmakuShieldCount,
      danmakuSearchHistoryCount: danmakuSearchHistoryCount,
      playbackMemoryCount: playbackMemoryCount,
      danmakuSourceMemoryCount: danmakuSourceMemoryCount,
      pluginsCount: pluginsCount,
      collectiblesCount: collectiblesCount,
      historiesCount: historiesCount,
      searchHistoryCount: searchHistoryCount,
    );

    return BackupExportPackage(
      bytes: bytes,
      categories: Set<BackupCategory>.unmodifiable(categories),
      counts: counts,
      includedEncryptedSecrets: containsEncryptedSecrets,
      secretKeyCount: secretKeyCount,
    );
  }

  ({
    Map<String, dynamic> section,
    int settingsKeyCount,
    int shortcutsCount,
    int danmakuShieldCount,
    int danmakuSearchHistoryCount,
  }) _exportSettingsSection() {
    final rawSettings = GStorage.exportSettingEntries();
    final values = <String, dynamic>{};

    for (final key in SettingsKeys.all) {
      if (BackupSchema.sensitiveSettingKeys.contains(key.name) ||
          BackupSchema.deviceLocalSettingKeys.contains(key.name)) {
        continue;
      }
      if (!rawSettings.containsKey(key.name)) {
        continue;
      }
      final coerced = _coerceSettingValue(key, rawSettings[key.name]);
      if (!coerced.valid) {
        continue;
      }
      var exportValue = coerced.value;
      if (exportValue is String) {
        if (BackupSchema.urlSanitizeSettingKeys.contains(key.name)) {
          exportValue = BackupSchema.sanitizeUrlForBackup(exportValue);
        } else if (BackupSchema.multiUrlSanitizeSettingKeys.contains(key.name)) {
          exportValue = BackupSchema.sanitizeJellyfinServerUrlsForBackup(
            exportValue,
          );
        }
      }
      values[key.name] = exportValue;
    }

    final shortcuts = <String, List<String>>{};
    final danmakuSearchHistories = <String, List<String>>{};
    for (final entry in rawSettings.entries) {
      final key = entry.key;
      final value = entry.value;
      if (BackupSchema.sensitiveSettingKeys.contains(key) ||
          BackupSchema.deviceLocalSettingKeys.contains(key)) {
        continue;
      }
      if (key.startsWith(_shortcutKeyPrefix) && value is List) {
        final cleaned = value
            .whereType<String>()
            .where((item) => item.isNotEmpty && item != '...')
            .toList(growable: false);
        if (cleaned.isNotEmpty) {
          shortcuts[key] = cleaned;
        }
      } else if (key.startsWith(_danmakuSearchHistoryPrefix) && value is List) {
        final cleaned = value
            .whereType<String>()
            .where((item) => item.isNotEmpty)
            .toList(growable: false);
        if (cleaned.isNotEmpty) {
          danmakuSearchHistories[key] = cleaned;
        }
      }
    }

    final danmakuShields = _danmakuShieldRepository
        .getRules()
        .where((rule) => DanmakuShieldRule.validate(rule) == null)
        .toSet()
        .toList(growable: false)
      ..sort();

    // Defensive guard: never allow any sensitive or device-local key into the
    // portable settings section.
    values.removeWhere(
      (k, _) =>
          BackupSchema.sensitiveSettingKeys.contains(k) ||
          BackupSchema.deviceLocalSettingKeys.contains(k),
    );
    assert(
      values.keys.every(
        (k) => !BackupSchema.sensitiveSettingKeys.contains(k),
      ),
      'Sensitive setting key must never appear in portable settings section',
    );

    return (
      section: <String, dynamic>{
        'values': values,
        'shortcuts': shortcuts,
        'danmakuShields': danmakuShields,
        'danmakuSearchHistories': danmakuSearchHistories,
      },
      settingsKeyCount: values.length,
      shortcutsCount: shortcuts.length,
      danmakuShieldCount: danmakuShields.length,
      danmakuSearchHistoryCount: danmakuSearchHistories.length,
    );
  }

  ({
    Map<String, dynamic> section,
    int playbackMemoryCount,
    int danmakuSourceMemoryCount,
  }) _exportPlaybackMemorySection() {
    final playbackEntries = <String, dynamic>{};
    if (GStorage.isPlaybackMemoryReady) {
      for (final rawKey in GStorage.playbackMemory.keys) {
        if (rawKey is! String || rawKey.isEmpty) {
          continue;
        }
        final rawValue = GStorage.playbackMemory.get(rawKey);
        final decoded = _tryDecodeJsonMap(rawValue);
        if (decoded == null) {
          continue;
        }
        playbackEntries[rawKey] = _sanitizePlaybackMemoryMap(decoded);
      }
    }

    final danmakuSourceEntries = <String, dynamic>{};
    if (GStorage.isDanmakuSourceMemoryReady) {
      for (final rawKey in GStorage.danmakuSourceMemory.keys) {
        if (rawKey is! String || rawKey.isEmpty) {
          continue;
        }
        final rawValue = GStorage.danmakuSourceMemory.get(rawKey);
        final decoded = _tryDecodeJsonMap(rawValue);
        if (decoded == null) {
          continue;
        }
        danmakuSourceEntries[rawKey] = decoded;
      }
    }

    return (
      section: <String, dynamic>{
        'playbackMemory': playbackEntries,
        'danmakuSourceMemory': danmakuSourceEntries,
      },
      playbackMemoryCount: playbackEntries.length,
      danmakuSourceMemoryCount: danmakuSourceEntries.length,
    );
  }

  List<Map<String, dynamic>> _exportCollectiblesSection() {
    final items = GStorage.collectibles.values.toList(growable: false)
      ..sort((a, b) => a.bangumiItem.id.compareTo(b.bangumiItem.id));
    return [
      for (final item in items)
        <String, dynamic>{
          'bangumiItem': HistorySyncCodec.bangumiItemToJson(item.bangumiItem),
          'time': item.time.toUtc().toIso8601String(),
          'type': item.type,
        },
    ];
  }

  Future<({
    Map<String, dynamic> section,
    int historiesCount,
    int searchHistoryCount,
  })> _exportHistoriesSection() async {
    final historiesJson = await HistoryStorageCoordinator().run(() async {
      final byKey = <String, History>{};
      for (final history in GStorage.histories.values) {
        history.entryKind = HistoryEntryKind.normalize(history.entryKind);
        final existing = byKey[history.key];
        if (existing == null ||
            existing.lastWatchTime.isBefore(history.lastWatchTime)) {
          byKey[history.key] = history;
        }
      }
      final sorted = byKey.values.toList(growable: false)
        ..sort((a, b) => a.key.compareTo(b.key));
      return [
        for (final history in sorted) HistorySyncCodec.historyToJson(history),
      ];
    });

    final searchItems = GStorage.searchHistory.values.toList(growable: false)
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    final searchJson = [
      for (final item in searchItems)
        <String, dynamic>{
          'keyword': item.keyword,
          'timestamp': item.timestamp,
        },
    ];

    return (
      section: <String, dynamic>{
        'histories': historiesJson,
        'searchHistory': searchJson,
      },
      historiesCount: historiesJson.length,
      searchHistoryCount: searchJson.length,
    );
  }

  Map<String, String> _collectSensitiveCredentials({
    bool includeEmptyKeys = false,
  }) {
    final secrets = <String, String>{};
    for (final keyName in BackupSchema.sensitiveSettingKeys) {
      final raw = GStorage.getRawSettingByName(keyName);
      if (raw is String && raw.isNotEmpty) {
        secrets[keyName] = raw;
      } else if (includeEmptyKeys) {
        secrets[keyName] = '';
      }
    }
    return secrets;
  }

  _ParsedBackupDocument _parseAndValidateDocument(Uint8List bytes) {
    if (bytes.isEmpty) {
      throw const BackupFormatException('备份文件为空或无法读取');
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      throw const BackupFormatException('备份文件格式无效，不是有效的 JSON 文件');
    }

    return _validateDecodedDocument(decoded, byteLength: bytes.length);
  }

  /// Parses a backup without renting the main isolate for a multi-MB decode.
  ///
  /// A full export carries every history entry, setting, subtitle preference
  /// and plugin config, so the JSON routinely reaches several MB and
  /// `jsonDecode` on it blocks the UI thread for tens of milliseconds. Kept
  /// separate from [_parseAndValidateDocument] because [previewBackupBytes]
  /// and [previewBackupJson] are synchronous public entry points.
  Future<_ParsedBackupDocument> _parseAndValidateDocumentAsync(
    Uint8List bytes,
  ) async {
    if (bytes.isEmpty) {
      throw const BackupFormatException('备份文件为空或无法读取');
    }

    final Object? decoded;
    try {
      decoded = await decodeJsonAdaptive(utf8.decode(bytes));
    } catch (_) {
      throw const BackupFormatException('备份文件格式无效，不是有效的 JSON 文件');
    }

    return _validateDecodedDocument(decoded, byteLength: bytes.length);
  }

  _ParsedBackupDocument _validateDecodedDocument(
    Object? decoded, {
    required int byteLength,
  }) {
    if (decoded is! Map) {
      throw const BackupFormatException('备份文件根节点格式无效');
    }
    final root = Map<String, dynamic>.from(decoded);

    if (root['format'] != BackupSchema.backupFormatId) {
      throw const BackupFormatException('不是有效的 Kazumi 备份文件');
    }

    final rawVersion = root['schemaVersion'];
    if (rawVersion is! int) {
      throw const BackupFormatException('备份文件缺少有效的版本号信息');
    }
    if (rawVersion > BackupSchema.currentSchemaVersion) {
      throw BackupCompatibilityException(
        foundVersion: rawVersion,
        supportedMinVersion: BackupSchema.minSupportedSchemaVersion,
        supportedMaxVersion: BackupSchema.currentSchemaVersion,
        message:
            '备份文件版本过高（v$rawVersion），当前应用仅支持 '
            'v${BackupSchema.minSupportedSchemaVersion}–'
            'v${BackupSchema.currentSchemaVersion}，请升级 Kazumi 后再试',
      );
    }
    if (rawVersion < BackupSchema.minSupportedSchemaVersion) {
      throw BackupCompatibilityException(
        foundVersion: rawVersion,
        supportedMinVersion: BackupSchema.minSupportedSchemaVersion,
        supportedMaxVersion: BackupSchema.currentSchemaVersion,
        message: '备份文件版本过旧（v$rawVersion），已不受当前版本支持',
      );
    }

    final rawSections = root['sections'];
    if (rawSections is! Map) {
      throw const BackupFormatException('备份文件缺少有效的数据内容');
    }
    final sections = Map<String, dynamic>.from(rawSections);

    final rawEncryptedSecrets = root['encryptedSecrets'];
    Map<String, dynamic>? encryptedSecretsMap;
    EncryptedSecretsEnvelope? encryptedSecrets;
    if (rawEncryptedSecrets != null) {
      if (rawEncryptedSecrets is! Map) {
        throw const BackupFormatException('备份文件中的加密凭据数据格式无效');
      }
      encryptedSecretsMap = Map<String, dynamic>.from(rawEncryptedSecrets);
      try {
        encryptedSecrets = EncryptedSecretsEnvelope.fromJson(
          encryptedSecretsMap,
        );
      } on BackupCryptoException {
        throw const BackupFormatException('备份文件中的加密凭据元数据已损坏或不受支持');
      }
    }

    final rawChecksum = root['checksum'];
    String? checksum;
    if (rawChecksum != null) {
      if (rawChecksum is! String || rawChecksum.isEmpty) {
        throw const BackupFormatException('备份文件校验和格式无效');
      }
      checksum = rawChecksum;
      final expectedChecksum = _computeSectionsChecksum(
        sections: sections,
        encryptedSecrets: encryptedSecretsMap,
      );
      if (checksum != expectedChecksum) {
        throw const BackupFormatException('备份文件校验失败，文件可能已损坏或被篡改');
      }
    }

    final createdAt = _parseDateTime(root['createdAt']) ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final appVersion = root['appVersion'] is String
        ? root['appVersion'] as String
        : '未知';
    final platform = root['platform'] is String
        ? root['platform'] as String
        : '未知';

    final availableCategories = <BackupCategory>{};
    for (final category in BackupCategory.values) {
      if (sections.containsKey(category.id)) {
        availableCategories.add(category);
      }
    }

    final counts = _countSections(sections);
    final containsEncryptedSecrets = encryptedSecrets != null;
    final rawSecretCount = root['secretKeyCount'];
    final secretKeyCount = !containsEncryptedSecrets
        ? 0
        : (rawSecretCount is int && rawSecretCount >= 0 ? rawSecretCount : 1);

    final preview = BackupPreview(
      schemaVersion: rawVersion,
      appVersion: appVersion,
      platform: platform,
      createdAt: createdAt,
      availableCategories: Set<BackupCategory>.unmodifiable(availableCategories),
      counts: counts,
      containsEncryptedSecrets: containsEncryptedSecrets,
      secretKeyCount: secretKeyCount,
      byteLength: byteLength,
      checksum: checksum,
    );

    return _ParsedBackupDocument(
      preview: preview,
      sections: sections,
      encryptedSecrets: encryptedSecrets,
      snapshotReason: root['snapshotReason'] is String
          ? root['snapshotReason'] as String
          : null,
      snapshotFullSecrets: root['snapshotFullSecrets'] == true,
    );
  }

  Future<BackupRestoreResult> _restoreInternal(
    Uint8List bytes, {
    required Set<BackupCategory> categories,
    required BackupRestoreMode mode,
    required String? secretsPassphrase,
    required bool restoreSecrets,
    required bool createAutoSnapshot,
    required bool isSnapshotRollback,
    VoidCallback? onAfterApply,
  }) async {
    final doc = await _parseAndValidateDocumentAsync(bytes);
    final selectedCategories = categories.intersection(
      doc.preview.availableCategories,
    );
    final shouldDecryptSecrets =
        restoreSecrets && doc.encryptedSecrets != null;

    if (selectedCategories.isEmpty && !shouldDecryptSecrets) {
      throw const BackupFormatException('未选择任何可恢复的数据分类');
    }

    // Step 1: Parse and validate all selected sections strictly BEFORE touching
    // any live storage or creating snapshots.
    _ParsedSettingsSection? parsedSettings;
    if (selectedCategories.contains(BackupCategory.settings)) {
      parsedSettings = _parseSettingsSection(
        doc.sections[BackupCategory.settings.id],
      );
    }

    _ParsedPlaybackMemorySection? parsedPlaybackMemory;
    if (selectedCategories.contains(BackupCategory.playbackMemory)) {
      parsedPlaybackMemory = _parsePlaybackMemorySection(
        doc.sections[BackupCategory.playbackMemory.id],
      );
    }

    List<Plugin>? parsedPlugins;
    if (selectedCategories.contains(BackupCategory.plugins)) {
      parsedPlugins = _parsePluginsSection(
        doc.sections[BackupCategory.plugins.id],
      );
    }

    List<CollectedBangumi>? parsedCollectibles;
    if (selectedCategories.contains(BackupCategory.collectibles)) {
      parsedCollectibles = _parseCollectiblesSection(
        doc.sections[BackupCategory.collectibles.id],
      );
    }

    _ParsedHistoriesSection? parsedHistories;
    if (selectedCategories.contains(BackupCategory.histories)) {
      parsedHistories = _parseHistoriesSection(
        doc.sections[BackupCategory.histories.id],
      );
    }

    // Step 2: Decrypt sensitive secrets BEFORE mutating any live storage. If
    // the passphrase is wrong, fail immediately with zero side effects.
    Map<String, String>? decryptedSecrets;
    if (shouldDecryptSecrets) {
      final pwd = secretsPassphrase ?? '';
      if (pwd.isEmpty) {
        throw const BackupCryptoException('请输入备份密码以解密敏感凭据');
      }
      final rawDecrypted = await BackupCrypto.decryptJson(
        doc.encryptedSecrets!,
        pwd,
      );
      decryptedSecrets = <String, String>{};
      for (final entry in rawDecrypted.entries) {
        if (!BackupSchema.sensitiveSettingKeys.contains(entry.key)) {
          continue;
        }
        if (entry.value is String) {
          decryptedSecrets[entry.key] = entry.value as String;
        }
      }
    }

    // Step 3: Create automatic pre-restore local snapshot (for user restores).
    String? snapshotId;
    if (createAutoSnapshot) {
      final snapshot = await createLocalSnapshot(reason: '恢复前自动快照');
      snapshotId = snapshot.id;
    }

    // Step 4: Apply each selected category to persistent storage.
    var restoredSettingsKeys = 0;
    var restoredShortcuts = 0;
    var restoredShields = 0;
    var restoredDanmakuSearchHistories = 0;
    var restoredPlaybackMemory = 0;
    var restoredDanmakuSourceMemory = 0;
    var restoredPlugins = 0;
    var restoredCollectibles = 0;
    var restoredHistories = 0;
    var restoredSearchHistory = 0;

    if (parsedSettings != null) {
      final applied = await _applySettingsSection(parsedSettings, mode: mode);
      restoredSettingsKeys = applied.settingsKeys;
      restoredShortcuts = applied.shortcuts;
      restoredShields = applied.shields;
      restoredDanmakuSearchHistories = applied.danmakuSearchHistories;
    }

    var restoredSecretCount = 0;
    if (decryptedSecrets != null) {
      restoredSecretCount = await _applyDecryptedSecrets(
        decryptedSecrets,
        clearMissingKeys: isSnapshotRollback && doc.snapshotFullSecrets,
      );
    }

    if (parsedPlaybackMemory != null) {
      final applied = await _applyPlaybackMemorySection(
        parsedPlaybackMemory,
        mode: mode,
      );
      restoredPlaybackMemory = applied.playbackMemory;
      restoredDanmakuSourceMemory = applied.danmakuSourceMemory;
    }

    if (parsedPlugins != null) {
      if (mode == BackupRestoreMode.overwrite) {
        await _pluginsController.replacePluginsFromBackup(parsedPlugins);
      } else {
        await _pluginsController.mergePluginsFromBackup(parsedPlugins);
      }
      restoredPlugins = parsedPlugins.length;
    }

    if (parsedCollectibles != null) {
      await _applyCollectiblesSection(parsedCollectibles, mode: mode);
      restoredCollectibles = parsedCollectibles.length;
    }

    if (parsedHistories != null) {
      await _applyHistoriesSection(parsedHistories, mode: mode);
      restoredHistories = parsedHistories.histories.length;
      restoredSearchHistory = parsedHistories.searchHistory.length;
    }

    // Step 5: Flush all persistent Hive boxes and refresh live controllers.
    await GStorage.flushAllPersistentBoxes();
    await _refreshLiveState();
    onAfterApply?.call();

    return BackupRestoreResult(
      mode: mode,
      restoredCategories: Set<BackupCategory>.unmodifiable(selectedCategories),
      restoredCounts: BackupCategoryCounts(
        settingsKeyCount: restoredSettingsKeys,
        shortcutsCount: restoredShortcuts,
        danmakuShieldCount: restoredShields,
        danmakuSearchHistoryCount: restoredDanmakuSearchHistories,
        playbackMemoryCount: restoredPlaybackMemory,
        danmakuSourceMemoryCount: restoredDanmakuSourceMemory,
        pluginsCount: restoredPlugins,
        collectiblesCount: restoredCollectibles,
        historiesCount: restoredHistories,
        searchHistoryCount: restoredSearchHistory,
      ),
      secretsRestored: decryptedSecrets != null,
      restoredSecretCount: restoredSecretCount,
      snapshotId: snapshotId,
    );
  }

  _ParsedSettingsSection _parseSettingsSection(Object? rawSection) {
    if (rawSection is! Map) {
      throw const BackupFormatException('应用设置数据格式无效');
    }
    final map = Map<String, dynamic>.from(rawSection);

    final rawValues = map['values'];
    if (rawValues != null && rawValues is! Map) {
      throw const BackupFormatException('设置项数据格式无效');
    }
    final values = <String, Object?>{};
    if (rawValues is Map) {
      for (final entry in rawValues.entries) {
        final keyName = entry.key.toString();
        if (BackupSchema.sensitiveSettingKeys.contains(keyName) ||
            BackupSchema.deviceLocalSettingKeys.contains(keyName)) {
          continue;
        }
        final settingKey = _settingsKeyByName[keyName];
        if (settingKey == null) {
          // Gracefully ignore unknown future keys.
          continue;
        }
        final coerced = _coerceSettingValue(settingKey, entry.value);
        if (!coerced.valid) {
          continue;
        }
        values[keyName] = coerced.value;
      }
    }

    final shortcuts = _parseStringListMap(
      map['shortcuts'],
      requiredPrefix: _shortcutKeyPrefix,
      stripPlaceholders: true,
    );
    final danmakuSearchHistories = _parseStringListMap(
      map['danmakuSearchHistories'],
      requiredPrefix: _danmakuSearchHistoryPrefix,
    );

    final rawShields = map['danmakuShields'];
    if (rawShields != null && rawShields is! List) {
      throw const BackupFormatException('弹幕屏蔽规则数据格式无效');
    }
    final danmakuShields = <String>[
      if (rawShields is List)
        for (final rule in rawShields)
          if (rule is String && DanmakuShieldRule.validate(rule) == null) rule,
    ];

    return _ParsedSettingsSection(
      values: values,
      shortcuts: shortcuts,
      danmakuShields: danmakuShields,
      danmakuSearchHistories: danmakuSearchHistories,
    );
  }

  Map<String, List<String>> _parseStringListMap(
    Object? raw, {
    required String requiredPrefix,
    bool stripPlaceholders = false,
  }) {
    if (raw == null) {
      return const <String, List<String>>{};
    }
    if (raw is! Map) {
      throw const BackupFormatException('列表型设置数据格式无效');
    }
    final result = <String, List<String>>{};
    for (final entry in raw.entries) {
      final key = entry.key.toString();
      if (!key.startsWith(requiredPrefix) ||
          BackupSchema.sensitiveSettingKeys.contains(key) ||
          BackupSchema.deviceLocalSettingKeys.contains(key)) {
        continue;
      }
      final val = entry.value;
      if (val is! List) {
        continue;
      }
      final items = val
          .whereType<String>()
          .where(
            (item) => item.isNotEmpty && (!stripPlaceholders || item != '...'),
          )
          .toList(growable: false);
      if (items.isNotEmpty) {
        result[key] = items;
      }
    }
    return result;
  }

  _ParsedPlaybackMemorySection _parsePlaybackMemorySection(Object? rawSection) {
    if (rawSection is! Map) {
      throw const BackupFormatException('播放记忆数据格式无效');
    }
    final map = Map<String, dynamic>.from(rawSection);

    final playbackMemory = _parseJsonObjectMap(
      map['playbackMemory'],
      errorMessage: '播放记忆条目格式无效',
    );
    final danmakuSourceMemory = _parseJsonObjectMap(
      map['danmakuSourceMemory'],
      errorMessage: '弹幕源记忆条目格式无效',
    );

    return _ParsedPlaybackMemorySection(
      playbackMemory: playbackMemory,
      danmakuSourceMemory: danmakuSourceMemory,
    );
  }

  Map<String, Map<String, dynamic>> _parseJsonObjectMap(
    Object? raw, {
    required String errorMessage,
  }) {
    if (raw == null) {
      return const <String, Map<String, dynamic>>{};
    }
    if (raw is! Map) {
      throw BackupFormatException(errorMessage);
    }
    final result = <String, Map<String, dynamic>>{};
    for (final entry in raw.entries) {
      final key = entry.key.toString().trim();
      final value = entry.value;
      if (key.isEmpty || value is! Map) {
        continue;
      }
      result[key] = Map<String, dynamic>.from(value);
    }
    return result;
  }

  List<Plugin> _parsePluginsSection(Object? rawSection) {
    if (rawSection is! List) {
      throw const BackupFormatException('规则源列表数据格式无效');
    }
    final plugins = <Plugin>[];
    for (final item in rawSection) {
      if (item is! Map) {
        throw const BackupFormatException('规则源条目格式无效');
      }
      try {
        final plugin = Plugin.fromJson(Map<String, dynamic>.from(item));
        if (plugin.name.trim().isEmpty) {
          throw const BackupFormatException('规则源缺少有效名称');
        }
        plugins.add(plugin);
      } on BackupFormatException {
        rethrow;
      } catch (_) {
        throw const BackupFormatException('规则源条目解析失败，数据可能已损坏');
      }
    }
    return plugins;
  }

  List<CollectedBangumi> _parseCollectiblesSection(Object? rawSection) {
    if (rawSection is! List) {
      throw const BackupFormatException('追番列表数据格式无效');
    }
    final result = <CollectedBangumi>[];
    for (final item in rawSection) {
      if (item is! Map) {
        throw const BackupFormatException('追番条目格式无效');
      }
      final map = Map<String, dynamic>.from(item);
      final rawBangumi = map['bangumiItem'];
      final rawType = map['type'];
      final parsedTime = _parseDateTime(map['time']);
      if (rawBangumi is! Map || rawType is! num || parsedTime == null) {
        throw const BackupFormatException('追番条目缺少必要字段');
      }
      try {
        final bangumiItem = HistorySyncCodec.bangumiItemFromJson(
          Map<String, dynamic>.from(rawBangumi),
        );
        result.add(
          CollectedBangumi(bangumiItem, parsedTime.toLocal(), rawType.toInt()),
        );
      } catch (_) {
        throw const BackupFormatException('追番条目解析失败，数据可能已损坏');
      }
    }
    return result;
  }

  _ParsedHistoriesSection _parseHistoriesSection(Object? rawSection) {
    if (rawSection is! Map) {
      throw const BackupFormatException('观看历史数据格式无效');
    }
    final map = Map<String, dynamic>.from(rawSection);

    final rawHistories = map['histories'];
    if (rawHistories != null && rawHistories is! List) {
      throw const BackupFormatException('观看历史列表格式无效');
    }
    final histories = <History>[];
    if (rawHistories is List) {
      for (final item in rawHistories) {
        if (item is! Map) {
          throw const BackupFormatException('观看历史条目格式无效');
        }
        try {
          final history = HistorySyncCodec.historyFromJson(
            Map<String, dynamic>.from(item),
          );
          history.entryKind = HistoryEntryKind.normalize(history.entryKind);
          histories.add(history);
        } catch (_) {
          throw const BackupFormatException('观看历史条目解析失败，数据可能已损坏');
        }
      }
    }

    final rawSearch = map['searchHistory'];
    if (rawSearch != null && rawSearch is! List) {
      throw const BackupFormatException('搜索历史列表格式无效');
    }
    final searchHistory = <SearchHistory>[];
    if (rawSearch is List) {
      for (final item in rawSearch) {
        if (item is! Map) {
          throw const BackupFormatException('搜索历史条目格式无效');
        }
        final keyword = item['keyword'];
        final timestamp = item['timestamp'];
        if (keyword is! String || keyword.isEmpty || timestamp is! num) {
          continue;
        }
        searchHistory.add(SearchHistory(keyword, timestamp.toInt()));
      }
    }

    return _ParsedHistoriesSection(
      histories: histories,
      searchHistory: searchHistory,
    );
  }

  Future<({
    int settingsKeys,
    int shortcuts,
    int shields,
    int danmakuSearchHistories,
  })> _applySettingsSection(
    _ParsedSettingsSection parsed, {
    required BackupRestoreMode mode,
  }) async {
    if (mode == BackupRestoreMode.overwrite) {
      final existing = GStorage.exportSettingEntries();
      for (final keyName in existing.keys) {
        if (BackupSchema.sensitiveSettingKeys.contains(keyName) ||
            BackupSchema.deviceLocalSettingKeys.contains(keyName)) {
          continue;
        }
        final isPortableTypedKey = _settingsKeyByName.containsKey(keyName);
        final isShortcut = keyName.startsWith(_shortcutKeyPrefix);
        final isDanmakuSearch = keyName.startsWith(_danmakuSearchHistoryPrefix);
        if (isPortableTypedKey || isShortcut || isDanmakuSearch) {
          await GStorage.deleteRawSettingByName(keyName);
        }
      }
    }

    for (final entry in parsed.values.entries) {
      if (entry.value == null) {
        await GStorage.deleteRawSettingByName(entry.key);
      } else if (mode == BackupRestoreMode.merge &&
          entry.key == SettingsKeys.serviceHosts.name &&
          entry.value is String) {
        final mergedJson = _mergeServiceHostsJson(
          existingRaw: GStorage.tryGetSetting(SettingsKeys.serviceHosts),
          incomingRaw: entry.value as String,
        );
        await GStorage.putRawSettingByName(entry.key, mergedJson);
      } else {
        await GStorage.putRawSettingByName(entry.key, entry.value);
      }
    }

    // 若恢复的是 2.9.7 之前的旧备份（不含 serviceHosts 键）且当前主机表为空，
    // 重置迁移标记，以便 _refreshLiveState 从恢复的服务 URL 自动提取共享主机。
    if (!parsed.values.containsKey(SettingsKeys.serviceHosts.name)) {
      final currentRawHosts =
          GStorage.tryGetSetting(SettingsKeys.serviceHosts).trim();
      if (currentRawHosts.isEmpty || currentRawHosts == '[]') {
        await GStorage.putSetting(SettingsKeys.serviceHostsMigrated, false);
      }
    }

    for (final entry in parsed.shortcuts.entries) {
      await GStorage.putStringListSettingByName(entry.key, entry.value);
    }

    for (final entry in parsed.danmakuSearchHistories.entries) {
      if (mode == BackupRestoreMode.merge) {
        final existing = GStorage.getStringListSettingByName(entry.key);
        final merged = <String>[
          ...entry.value,
          for (final item in existing)
            if (!entry.value.contains(item)) item,
        ];
        await GStorage.putStringListSettingByName(entry.key, merged);
      } else {
        await GStorage.putStringListSettingByName(entry.key, entry.value);
      }
    }

    await GStorage.flushSettings();

    final existingShields = _danmakuShieldRepository.getRules().toSet();
    final incomingShields = parsed.danmakuShields.toSet();
    if (mode == BackupRestoreMode.overwrite) {
      for (final toRemove in existingShields.difference(incomingShields)) {
        await _danmakuShieldRepository.setRule(toRemove, deleted: true);
      }
    }
    for (final toAdd in incomingShields.difference(existingShields)) {
      await _danmakuShieldRepository.setRule(toAdd, deleted: false);
    }

    return (
      settingsKeys: parsed.values.length,
      shortcuts: parsed.shortcuts.length,
      shields: incomingShields.length,
      danmakuSearchHistories: parsed.danmakuSearchHistories.length,
    );
  }

  Future<int> _applyDecryptedSecrets(
    Map<String, String> decryptedSecrets, {
    required bool clearMissingKeys,
  }) async {
    var writtenCount = 0;
    final dandanIdKey = SettingsKeys.dandanAppId.name;
    final dandanSecretKey = SettingsKeys.dandanAppSecret.name;
    final dandanId = (decryptedSecrets[dandanIdKey] ?? '').trim();
    final dandanSecret = (decryptedSecrets[dandanSecretKey] ?? '').trim();
    final hasCompleteDandanPair = dandanId.isNotEmpty && dandanSecret.isNotEmpty;

    for (final keyName in BackupSchema.sensitiveSettingKeys) {
      if (!clearMissingKeys &&
          (keyName == dandanIdKey || keyName == dandanSecretKey)) {
        // 弹弹play AppId / AppSecret 必须成对恢复，避免残缺备份覆盖半边破坏现有本地凭据。
        continue;
      }
      final value = decryptedSecrets[keyName];
      if (value != null && value.isNotEmpty) {
        await GStorage.putRawSettingByName(keyName, value);
        writtenCount++;
      } else if (clearMissingKeys) {
        await GStorage.deleteRawSettingByName(keyName);
      }
    }
    if (!clearMissingKeys && hasCompleteDandanPair) {
      await GStorage.putRawSettingByName(dandanIdKey, dandanId);
      await GStorage.putRawSettingByName(dandanSecretKey, dandanSecret);
      writtenCount += 2;
    }
    await GStorage.flushSettings();
    return writtenCount;
  }

  String _mergeServiceHostsJson({
    required String existingRaw,
    required String incomingRaw,
  }) {
    List<ServiceHost> decode(String raw) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty || trimmed == '[]') {
        return const [];
      }
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is! List) return const [];
        return decoded
            .map(ServiceHost.fromJson)
            .whereType<ServiceHost>()
            .toList(growable: false);
      } catch (_) {
        return const [];
      }
    }

    final incoming = decode(incomingRaw);
    final existing = decode(existingRaw);
    final merged = <ServiceHost>[];
    final seenHosts = <String>{};
    final seenIds = <String>{};
    for (final item in [...incoming, ...existing]) {
      final normalized = normalizeServiceHost(item.host);
      if (normalized.isEmpty || !seenHosts.add(normalized)) {
        continue;
      }
      var id = item.id.trim();
      if (id.isEmpty || !seenIds.add(id)) {
        var suffix = 2;
        final baseId = id.isEmpty ? 'host_$normalized' : id;
        while (!seenIds.add('${baseId}_$suffix')) {
          suffix++;
        }
        id = '${baseId}_$suffix';
      }
      merged.add(item.copyWith(id: id, host: normalized));
    }
    final sorted = sortServiceHosts(merged);
    return jsonEncode(
      sorted.map((item) => item.toJson()).toList(growable: false),
    );
  }

  Future<({int playbackMemory, int danmakuSourceMemory})>
      _applyPlaybackMemorySection(
    _ParsedPlaybackMemorySection parsed, {
    required BackupRestoreMode mode,
  }) async {
    var playbackRestored = 0;
    if (GStorage.isPlaybackMemoryReady) {
      final box = GStorage.playbackMemory;
      if (mode == BackupRestoreMode.overwrite) {
        await box.clear();
      }
      for (final entry in parsed.playbackMemory.entries) {
        final incoming = _sanitizePlaybackMemoryMap(entry.value);
        if (mode == BackupRestoreMode.merge) {
          final existing = _tryDecodeJsonMap(box.get(entry.key));
          if (existing != null &&
              _readUpdatedAtMs(existing) > _readUpdatedAtMs(incoming)) {
            continue;
          }
        }
        await box.put(entry.key, jsonEncode(incoming));
        playbackRestored++;
      }
      await box.flush();
    }

    var danmakuSourceRestored = 0;
    if (GStorage.isDanmakuSourceMemoryReady) {
      final box = GStorage.danmakuSourceMemory;
      if (mode == BackupRestoreMode.overwrite) {
        await box.clear();
        for (final entry in parsed.danmakuSourceMemory.entries) {
          await box.put(entry.key, jsonEncode(entry.value));
          danmakuSourceRestored++;
        }
      } else {
        for (final entry in parsed.danmakuSourceMemory.entries) {
          final existing = _tryDecodeJsonMap(box.get(entry.key));
          final merged = existing == null
              ? entry.value
              : _mergeDanmakuSourceMemoryEntry(existing, entry.value);
          await box.put(entry.key, jsonEncode(merged));
          danmakuSourceRestored++;
        }
      }
      await box.flush();
    }

    return (
      playbackMemory: playbackRestored,
      danmakuSourceMemory: danmakuSourceRestored,
    );
  }

  Map<String, dynamic> _mergeDanmakuSourceMemoryEntry(
    Map<String, dynamic> existing,
    Map<String, dynamic> incoming,
  ) {
    final existingUpdated = _readUpdatedAtMs(existing);
    final incomingUpdated = _readUpdatedAtMs(incoming);
    final merged = Map<String, dynamic>.from(
      existingUpdated > incomingUpdated ? existing : incoming,
    );

    final existingOverrides = _asStringMap(existing['episodeOverrides']);
    final incomingOverrides = _asStringMap(incoming['episodeOverrides']);
    if (existingOverrides != null || incomingOverrides != null) {
      final mergedOverrides = <String, dynamic>{...?existingOverrides};
      if (incomingOverrides != null) {
        for (final entry in incomingOverrides.entries) {
          final existingOv = _asStringMap(mergedOverrides[entry.key]);
          final incomingOv = _asStringMap(entry.value);
          if (existingOv == null) {
            mergedOverrides[entry.key] = entry.value;
          } else if (incomingOv != null) {
            if (_readUpdatedAtMs(incomingOv) >= _readUpdatedAtMs(existingOv)) {
              mergedOverrides[entry.key] = incomingOv;
            }
          } else if (incomingUpdated >= existingUpdated) {
            mergedOverrides[entry.key] = entry.value;
          }
        }
      }
      merged['episodeOverrides'] = mergedOverrides;
    }

    return merged;
  }

  Future<void> _applyCollectiblesSection(
    List<CollectedBangumi> incoming, {
    required BackupRestoreMode mode,
  }) async {
    if (mode == BackupRestoreMode.overwrite) {
      final map = <int, CollectedBangumi>{
        for (final item in incoming) item.bangumiItem.id: item,
      };
      await GStorage.replaceCollectiblesAtomic(map);
      return;
    }

    final merged = <int, CollectedBangumi>{
      for (final existing in GStorage.collectibles.values)
        existing.bangumiItem.id: existing,
    };
    for (final item in incoming) {
      final existing = merged[item.bangumiItem.id];
      if (existing == null || !existing.time.isAfter(item.time)) {
        merged[item.bangumiItem.id] = item;
      }
    }
    await GStorage.replaceCollectiblesAtomic(merged);
  }

  Future<void> _applyHistoriesSection(
    _ParsedHistoriesSection parsed, {
    required BackupRestoreMode mode,
  }) async {
    await HistoryStorageCoordinator().run(() async {
      if (mode == BackupRestoreMode.overwrite) {
        await GStorage.histories.clear();
        for (final history in parsed.histories) {
          history.entryKind = HistoryEntryKind.normalize(history.entryKind);
          await GStorage.histories.put(history.key, history);
        }
        await GStorage.histories.flush();
        return;
      }

      final byKey = <String, History>{};
      final legacyKeysToRemove = <dynamic>[];
      for (final rawKey in GStorage.histories.keys) {
        final history = GStorage.histories.get(rawKey);
        if (history == null) {
          continue;
        }
        history.entryKind = HistoryEntryKind.normalize(history.entryKind);
        final canonicalKey = history.key;
        if (rawKey != canonicalKey) {
          legacyKeysToRemove.add(rawKey);
        }
        final current = byKey[canonicalKey];
        byKey[canonicalKey] = current == null
            ? history
            : _mergeHistoryEntries(current, history);
      }

      for (final incoming in parsed.histories) {
        incoming.entryKind = HistoryEntryKind.normalize(incoming.entryKind);
        final existing = byKey[incoming.key];
        byKey[incoming.key] = existing == null
            ? incoming
            : _mergeHistoryEntries(existing, incoming);
      }

      if (legacyKeysToRemove.isNotEmpty) {
        await GStorage.histories.deleteAll(legacyKeysToRemove);
      }
      for (final entry in byKey.entries) {
        await GStorage.histories.put(entry.key, entry.value);
      }
      await GStorage.histories.flush();
    });

    if (mode == BackupRestoreMode.overwrite) {
      await GStorage.searchHistory.clear();
      final usedKeys = <String>{};
      for (final item in parsed.searchHistory) {
        var key = item.key;
        var suffix = 1;
        while (!usedKeys.add(key)) {
          key = '${item.timestamp}_$suffix';
          suffix++;
        }
        await GStorage.searchHistory.put(key, item);
      }
      await GStorage.searchHistory.flush();
    } else {
      final byKeyword = <String, SearchHistory>{};
      for (final existing in GStorage.searchHistory.values) {
        final prev = byKeyword[existing.keyword];
        if (prev == null || existing.timestamp > prev.timestamp) {
          byKeyword[existing.keyword] = existing;
        }
      }
      for (final incoming in parsed.searchHistory) {
        final prev = byKeyword[incoming.keyword];
        if (prev == null || incoming.timestamp >= prev.timestamp) {
          byKeyword[incoming.keyword] = incoming;
        }
      }
      await GStorage.searchHistory.clear();
      final usedKeys = <String>{};
      for (final item in byKeyword.values) {
        var key = item.key;
        var suffix = 1;
        while (!usedKeys.add(key)) {
          key = '${item.timestamp}_$suffix';
          suffix++;
        }
        await GStorage.searchHistory.put(key, item);
      }
      await GStorage.searchHistory.flush();
    }
  }

  History _mergeHistoryEntries(History existing, History incoming) {
    final incomingWinsWatchState = !existing.lastWatchTime.isAfter(
      incoming.lastWatchTime,
    );
    final winner = incomingWinsWatchState ? incoming : existing;
    final loser = incomingWinsWatchState ? existing : incoming;

    final merged = History(
      winner.bangumiItem,
      winner.lastWatchEpisode,
      winner.adapterName,
      winner.lastWatchTime,
      winner.lastSrc.isNotEmpty ? winner.lastSrc : loser.lastSrc,
      winner.lastWatchEpisodeName.isNotEmpty
          ? winner.lastWatchEpisodeName
          : loser.lastWatchEpisodeName,
      entryKind: HistoryEntryKind.normalize(winner.entryKind),
      episodePageUrl: winner.episodePageUrl.isNotEmpty
          ? winner.episodePageUrl
          : loser.episodePageUrl,
    );

    final episodeKeys = <int>{
      ...existing.progresses.keys,
      ...incoming.progresses.keys,
    };
    for (final ep in episodeKeys) {
      final exProg = existing.progresses[ep];
      final inProg = incoming.progresses[ep];
      if (exProg == null && inProg != null) {
        merged.progresses[ep] = Progress(
          inProg.episode,
          inProg.road,
          inProg.progress.inMilliseconds,
          updatedAtMs: inProg.updatedAtMs,
        );
      } else if (inProg == null && exProg != null) {
        merged.progresses[ep] = Progress(
          exProg.episode,
          exProg.road,
          exProg.progress.inMilliseconds,
          updatedAtMs: exProg.updatedAtMs,
        );
      } else if (exProg != null && inProg != null) {
        final exUpdated = exProg.effectiveUpdatedAtMs(existing.lastWatchTime);
        final inUpdated = inProg.effectiveUpdatedAtMs(incoming.lastWatchTime);
        final chosen = inUpdated >= exUpdated ? inProg : exProg;
        merged.progresses[ep] = Progress(
          chosen.episode,
          chosen.road,
          chosen.progress.inMilliseconds,
          updatedAtMs: chosen.updatedAtMs,
        );
      }
    }

    return merged;
  }

  Future<void> _refreshLiveState() async {
    _collectController.loadCollectibles();
    _historyController.init();
    await _myController.loadShieldList();
    ServiceHostRegistry.instance.reloadFromStorage(notify: true);
    if (GStorage.isSettingReady &&
        !GStorage.tryGetSetting(SettingsKeys.serviceHostsMigrated) &&
        ServiceHostRegistry.instance.isEmpty) {
      try {
        await migrateServiceHostsIfNeeded();
      } catch (e) {
        KazumiLogger().w(
          'BackupService: skipped post-restore service host migration',
          error: e,
        );
      }
    }
    DanmakuApi.invalidateProbeCache();
    AutoUpdater().invalidateProbeCache();
    _jellyfinService.reloadFromStorage();
    _webDav.initialized = false;
    try {
      ProxyManager.applyProxy();
    } catch (e) {
      KazumiLogger().w(
        'BackupService: skipped proxy refresh in current environment',
        error: e,
      );
    }
  }

  Future<Directory> _resolveSnapshotsDirectory() async {
    final override = _snapshotDirectoryProvider;
    if (override != null) {
      return override();
    }
    final supportDir = await getApplicationSupportDirectory();
    return Directory(p.join(supportDir.path, 'backups', 'snapshots'));
  }

  Future<File> _resolveSnapshotKeyFile() async {
    final override = _snapshotDirectoryProvider;
    if (override != null) {
      final dir = override();
      return File(p.join(dir.path, _snapshotKeyFileName));
    }
    final supportDir = await getApplicationSupportDirectory();
    return File(p.join(supportDir.path, 'backups', _snapshotKeyFileName));
  }

  Future<File> _resolveSnapshotFile(String snapshotId) async {
    final trimmed = snapshotId.trim();
    if (trimmed.isEmpty ||
        trimmed.contains('/') ||
        trimmed.contains('\\') ||
        trimmed.contains('..') ||
        !trimmed.startsWith(_snapshotFilePrefix)) {
      throw const BackupFormatException('无效的本地快照标识');
    }
    final snapshotsDir = await _resolveSnapshotsDirectory();
    return File(p.join(snapshotsDir.path, '$trimmed$_snapshotFileSuffix'));
  }

  Future<String> _getOrCreateSnapshotKey() async {
    final keyFile = await _resolveSnapshotKeyFile();
    if (await keyFile.exists()) {
      final existing = (await keyFile.readAsString()).trim();
      if (existing.length >= 32) {
        return existing;
      }
    }
    await keyFile.parent.create(recursive: true);
    final random = Random.secure();
    final keyHex = List<String>.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    await _writeBytesAtomically(keyFile, Uint8List.fromList(utf8.encode(keyHex)));
    return keyHex;
  }

  Future<void> _pruneOldSnapshots(Directory snapshotsDir) async {
    final snapshots = await listLocalSnapshots();
    if (snapshots.length <= BackupSchema.maxLocalSnapshots) {
      return;
    }
    for (var i = BackupSchema.maxLocalSnapshots; i < snapshots.length; i++) {
      try {
        final file = File(snapshots[i].filePath);
        if (await file.exists()) {
          await file.delete();
        }
      } catch (e) {
        KazumiLogger().w(
          'BackupService: failed to prune old snapshot ${snapshots[i].id}',
          error: e,
        );
      }
    }
  }

  Future<void> _writeBytesAtomically(File target, Uint8List bytes) async {
    await target.parent.create(recursive: true);
    final tempFile = File('${target.path}.tmp');
    try {
      await tempFile.writeAsBytes(bytes, flush: true);
      try {
        await tempFile.rename(target.path);
      } on FileSystemException {
        if (await target.exists()) {
          await target.delete();
        }
        await tempFile.rename(target.path);
      }
    } catch (_) {
      try {
        if (await tempFile.exists()) {
          await tempFile.delete();
        }
      } catch (_) {}
      rethrow;
    }
  }

  int _deduplicatedHistoryCount() {
    final keys = <String>{};
    for (final history in GStorage.histories.values) {
      keys.add(
        History.scopedKey(
          history.adapterName,
          history.bangumiItem,
          HistoryEntryKind.normalize(history.entryKind),
        ),
      );
    }
    return keys.length;
  }

  static BackupCategoryCounts _countSections(Map<String, dynamic> sections) {
    var settingsKeyCount = 0;
    var shortcutsCount = 0;
    var danmakuShieldCount = 0;
    var danmakuSearchHistoryCount = 0;

    final rawSettings = sections[BackupCategory.settings.id];
    if (rawSettings is Map) {
      if (rawSettings['values'] is Map) {
        settingsKeyCount = (rawSettings['values'] as Map).length;
      }
      if (rawSettings['shortcuts'] is Map) {
        shortcutsCount = (rawSettings['shortcuts'] as Map).length;
      }
      if (rawSettings['danmakuShields'] is List) {
        danmakuShieldCount = (rawSettings['danmakuShields'] as List).length;
      }
      if (rawSettings['danmakuSearchHistories'] is Map) {
        danmakuSearchHistoryCount =
            (rawSettings['danmakuSearchHistories'] as Map).length;
      }
    }

    var playbackMemoryCount = 0;
    var danmakuSourceMemoryCount = 0;
    final rawMemory = sections[BackupCategory.playbackMemory.id];
    if (rawMemory is Map) {
      if (rawMemory['playbackMemory'] is Map) {
        playbackMemoryCount = (rawMemory['playbackMemory'] as Map).length;
      }
      if (rawMemory['danmakuSourceMemory'] is Map) {
        danmakuSourceMemoryCount =
            (rawMemory['danmakuSourceMemory'] as Map).length;
      }
    }

    final rawPlugins = sections[BackupCategory.plugins.id];
    final pluginsCount = rawPlugins is List ? rawPlugins.length : 0;

    final rawCollectibles = sections[BackupCategory.collectibles.id];
    final collectiblesCount =
        rawCollectibles is List ? rawCollectibles.length : 0;

    var historiesCount = 0;
    var searchHistoryCount = 0;
    final rawHistories = sections[BackupCategory.histories.id];
    if (rawHistories is Map) {
      if (rawHistories['histories'] is List) {
        historiesCount = (rawHistories['histories'] as List).length;
      }
      if (rawHistories['searchHistory'] is List) {
        searchHistoryCount = (rawHistories['searchHistory'] as List).length;
      }
    }

    return BackupCategoryCounts(
      settingsKeyCount: settingsKeyCount,
      shortcutsCount: shortcutsCount,
      danmakuShieldCount: danmakuShieldCount,
      danmakuSearchHistoryCount: danmakuSearchHistoryCount,
      playbackMemoryCount: playbackMemoryCount,
      danmakuSourceMemoryCount: danmakuSourceMemoryCount,
      pluginsCount: pluginsCount,
      collectiblesCount: collectiblesCount,
      historiesCount: historiesCount,
      searchHistoryCount: searchHistoryCount,
    );
  }

  static ({bool valid, Object? value}) _coerceSettingValue(
    SettingKey<Object?> key,
    Object? raw,
  ) {
    if (key is SettingKey<bool>) {
      return raw is bool ? (valid: true, value: raw) : (valid: false, value: null);
    }
    if (key is SettingKey<int>) {
      return raw is int ? (valid: true, value: raw) : (valid: false, value: null);
    }
    if (key is SettingKey<double>) {
      return raw is num
          ? (valid: true, value: raw.toDouble())
          : (valid: false, value: null);
    }
    // Check non-nullable String BEFORE nullable String? due to Dart covariance.
    if (key is SettingKey<String>) {
      return raw is String
          ? (valid: true, value: raw)
          : (valid: false, value: null);
    }
    if (key is SettingKey<String?>) {
      if (raw == null) {
        return (valid: true, value: null);
      }
      return raw is String
          ? (valid: true, value: raw)
          : (valid: false, value: null);
    }
    return (valid: false, value: null);
  }

  static Map<String, dynamic> _sanitizePlaybackMemoryMap(
    Map<String, dynamic> input,
  ) {
    final copy = Map<String, dynamic>.from(input);
    final rawSub = copy['subtitle'];
    if (rawSub is Map) {
      final subCopy = Map<String, dynamic>.from(rawSub);
      final extPath = subCopy['externalPath'];
      if (extPath is String && extPath.isNotEmpty) {
        final cleaned = BackupSchema.sanitizeUrlForBackup(
          SubtitleMemoryRecord.sanitizeExternalSubtitleRef(extPath),
        );
        if (cleaned.isEmpty) {
          subCopy.remove('externalPath');
        } else {
          subCopy['externalPath'] = cleaned;
        }
      }
      copy['subtitle'] = subCopy;
    }
    return copy;
  }

  static Map<String, dynamic>? _tryDecodeJsonMap(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    return null;
  }

  static Map<String, dynamic>? _asStringMap(Object? raw) {
    if (raw is Map) {
      return Map<String, dynamic>.from(raw);
    }
    return null;
  }

  static int _readUpdatedAtMs(Map<String, dynamic> map) {
    final raw = map['updatedAtMs'];
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw.trim()) ?? 0;
    return 0;
  }

  static DateTime? _parseDateTime(Object? raw) {
    if (raw is String && raw.isNotEmpty) {
      return DateTime.tryParse(raw);
    }
    if (raw is num) {
      return DateTime.fromMillisecondsSinceEpoch(raw.toInt(), isUtc: true);
    }
    return null;
  }

  static String _computeSectionsChecksum({
    required Map<String, dynamic> sections,
    required Map<String, dynamic>? encryptedSecrets,
  }) {
    final payload = <String, dynamic>{
      'sections': sections,
      'encryptedSecrets': ?encryptedSecrets,
    };
    final canonical = jsonEncode(_canonicalizeJson(payload));
    return sha256.convert(utf8.encode(canonical)).toString();
  }

  static Object? _canonicalizeJson(Object? value) {
    if (value is Map) {
      final sortedKeys = value.keys.map((k) => k.toString()).toList()..sort();
      final result = <String, Object?>{};
      for (final key in sortedKeys) {
        result[key] = _canonicalizeJson(value[key]);
      }
      return result;
    }
    if (value is List) {
      return [for (final item in value) _canonicalizeJson(item)];
    }
    return value;
  }
}

class _ParsedBackupDocument {
  const _ParsedBackupDocument({
    required this.preview,
    required this.sections,
    required this.encryptedSecrets,
    this.snapshotReason,
    this.snapshotFullSecrets = false,
  });

  final BackupPreview preview;
  final Map<String, dynamic> sections;
  final EncryptedSecretsEnvelope? encryptedSecrets;
  final String? snapshotReason;
  final bool snapshotFullSecrets;
}

class _ParsedSettingsSection {
  const _ParsedSettingsSection({
    required this.values,
    required this.shortcuts,
    required this.danmakuShields,
    required this.danmakuSearchHistories,
  });

  final Map<String, Object?> values;
  final Map<String, List<String>> shortcuts;
  final List<String> danmakuShields;
  final Map<String, List<String>> danmakuSearchHistories;
}

class _ParsedPlaybackMemorySection {
  const _ParsedPlaybackMemorySection({
    required this.playbackMemory,
    required this.danmakuSourceMemory,
  });

  final Map<String, Map<String, dynamic>> playbackMemory;
  final Map<String, Map<String, dynamic>> danmakuSourceMemory;
}

class _ParsedHistoriesSection {
  const _ParsedHistoriesSection({
    required this.histories,
    required this.searchHistory,
  });

  final List<History> histories;
  final List<SearchHistory> searchHistory;
}
