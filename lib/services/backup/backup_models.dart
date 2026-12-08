import 'dart:convert';
import 'dart:typed_data';

import 'package:kazumi/services/jellyfin/jellyfin_network_utils.dart';
import 'package:kazumi/services/storage/settings_keys.dart';

/// Schema constants, key classifications, and URL sanitization helpers for
/// Kazumi's portable backup format.
abstract final class BackupSchema {
  static const String backupFormatId = 'kazumi.backup';
  static const int currentSchemaVersion = 1;
  static const int minSupportedSchemaVersion = 1;
  static const int minPassphraseLength = 6;
  static const int maxLocalSnapshots = 5;

  /// Sensitive credential keys that MUST NEVER be written in plaintext to any
  /// backup or snapshot file.
  static final Set<String> sensitiveSettingKeys = Set<String>.unmodifiable({
    SettingsKeys.jellyfinPassword.name,
    SettingsKeys.jellyfinAccessToken.name,
    SettingsKeys.bangumiAccessToken.name,
    SettingsKeys.webDavPassword.name, // 'webDavPasswd'
    SettingsKeys.webDavUsername.name,
    SettingsKeys.mangaServerCredentials.name,
    SettingsKeys.dandanAppId.name,
    SettingsKeys.dandanAppSecret.name,
  });

  /// Device-local or internal CRDT/sync-state keys that are excluded from
  /// portable backups and preserved across restores so restoring never breaks
  /// another device.
  static final Set<String> deviceLocalSettingKeys = Set<String>.unmodifiable({
    SettingsKeys.downloadDirectory.name,
    SettingsKeys.downloadDirectoryBookmark.name,
    SettingsKeys.displayMode.name,
    SettingsKeys.historySyncDeviceId.name,
    SettingsKeys.historySyncSequence.name,
    SettingsKeys.historySyncSnapshotInitialized.name,
    SettingsKeys.danmakuShieldSyncDeviceId.name,
    SettingsKeys.danmakuShieldSyncState.name,
    SettingsKeys.danmakuShieldSyncCorruptState.name,
    SettingsKeys.jellyfinDeviceId.name,
    SettingsKeys.shortcutDialogShown.name,
    // B 站 Cookie / 登录令牌与账号缓存严格绑定本机，不进任何跨设备备份。
    SettingsKeys.biliSessdata.name,
    SettingsKeys.biliJct.name,
    SettingsKeys.biliDedeUserId.name,
    SettingsKeys.biliDedeUserIdCkMd5.name,
    SettingsKeys.biliBuvid3.name,
    SettingsKeys.biliRefreshToken.name,
    SettingsKeys.biliUserInfoCache.name,
  });

  /// Single-URL setting keys that must be scrubbed of embedded `userinfo@`
  /// credentials before export.
  static final Set<String> urlSanitizeSettingKeys = Set<String>.unmodifiable({
    SettingsKeys.webDavURL.name,
    SettingsKeys.proxyUrl.name,
    SettingsKeys.proxyTestUrl.name,
    SettingsKeys.jellyfinServerUrl.name,
    SettingsKeys.jellyfinActiveServerUrl.name,
    SettingsKeys.ruleRepositoryUrl.name,
    SettingsKeys.syncPlayEndPoint.name,
  });

  /// Multi-URL setting keys whose embedded URL list must be scrubbed of
  /// `userinfo@` credentials before export.
  static final Set<String> multiUrlSanitizeSettingKeys =
      Set<String>.unmodifiable({
        SettingsKeys.jellyfinServerUrls.name,
      });

  /// Strips embedded `user:pass@` userinfo from a URL (or scheme-less proxy
  /// authority like `user:pass@127.0.0.1:7890`) while leaving clean URLs
  /// untouched.
  static String sanitizeUrlForBackup(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || !trimmed.contains('@')) {
      return raw;
    }

    final parsed = Uri.tryParse(trimmed);
    if (parsed != null && parsed.hasScheme && parsed.hasAuthority) {
      if (parsed.userInfo.isEmpty) {
        return raw;
      }
      return parsed.replace(userInfo: '').toString();
    }

    // Handle scheme-less proxy strings such as `user:pass@127.0.0.1:7890`.
    if (!trimmed.contains('://')) {
      final synthetic = Uri.tryParse('http://$trimmed');
      if (synthetic != null && synthetic.userInfo.isNotEmpty) {
        final cleaned = synthetic.replace(userInfo: '').toString();
        const prefix = 'http://';
        return cleaned.startsWith(prefix)
            ? cleaned.substring(prefix.length)
            : cleaned;
      }
    }

    return raw;
  }

  /// Sanitizes every URL stored inside `jellyfinServerUrls` (JSON array or
  /// newline/comma-separated list).
  static String sanitizeJellyfinServerUrlsForBackup(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return raw;
    }

    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is List) {
        final sanitized = decoded
            .whereType<String>()
            .map(sanitizeUrlForBackup)
            .toList(growable: false);
        return jsonEncode(sanitized);
      }
      if (decoded is String) {
        return jsonEncode(sanitizeUrlForBackup(decoded));
      }
    } catch (_) {
      // Fall back to line/comma parsing matching Jellyfin network utils.
    }

    final parsed = parseStoredJellyfinServerUrls(trimmed);
    if (parsed.isEmpty) {
      return sanitizeUrlForBackup(raw);
    }
    return encodeJellyfinServerUrls(parsed.map(sanitizeUrlForBackup));
  }
}

/// Thrown when a backup file is malformed, unreadable, or fails checksum
/// verification.
class BackupFormatException implements Exception {
  const BackupFormatException(this.message);

  final String message;

  @override
  String toString() => 'BackupFormatException: $message';
}

/// Thrown when a backup file's `schemaVersion` is newer or older than what this
/// version of Kazumi supports.
class BackupCompatibilityException implements Exception {
  const BackupCompatibilityException({
    required this.foundVersion,
    required this.supportedMinVersion,
    required this.supportedMaxVersion,
    required this.message,
  });

  final int foundVersion;
  final int supportedMinVersion;
  final int supportedMaxVersion;
  final String message;

  @override
  String toString() =>
      'BackupCompatibilityException(v$foundVersion, supported '
      'v$supportedMinVersion-v$supportedMaxVersion): $message';
}

/// Thrown when encrypted secrets fail authentication, decryption, or validation
/// (for example due to an incorrect passphrase or corrupted ciphertext).
class BackupCryptoException implements Exception {
  const BackupCryptoException(this.message);

  final String message;

  @override
  String toString() => 'BackupCryptoException: $message';
}

enum BackupCategory {
  settings(
    id: 'settings',
    title: '应用与界面设置',
    description: '外观、5项界面特性、导航栏顺序、播放器、字幕/音轨偏好、Jellyfin地址、弹幕与快捷键等',
  ),
  playbackMemory(
    id: 'playbackMemory',
    title: '播放记忆',
    description: '单集与系列字幕/音轨记忆、弹幕源自动沿用记忆',
  ),
  plugins(
    id: 'plugins',
    title: '规则源列表',
    description: '已安装的番剧解析规则',
  ),
  collectibles(
    id: 'collectibles',
    title: '追番列表',
    description: '收藏状态与分类',
  ),
  histories(
    id: 'histories',
    title: '观看历史',
    description: '观看进度与搜索历史',
  );

  const BackupCategory({
    required this.id,
    required this.title,
    required this.description,
  });

  final String id;
  final String title;
  final String description;

  static BackupCategory? fromId(String id) {
    for (final category in BackupCategory.values) {
      if (category.id == id) {
        return category;
      }
    }
    return null;
  }
}

enum BackupRestoreMode {
  merge(
    id: 'merge',
    title: '合并恢复（推荐）',
    description: '保留本机独有的规则、追番、历史与记忆，相同条目优先保留较新记录',
  ),
  overwrite(
    id: 'overwrite',
    title: '覆盖恢复',
    description: '用备份内容替换所选分类的现有数据，但始终保留本机下载目录、同步设备 ID 等设备专属设置',
  );

  const BackupRestoreMode({
    required this.id,
    required this.title,
    required this.description,
  });

  final String id;
  final String title;
  final String description;
}

class BackupExportOptions {
  BackupExportOptions({
    Set<BackupCategory>? categories,
    this.includeEncryptedSecrets = false,
    this.passphrase,
  }) : categories = Set<BackupCategory>.unmodifiable(
         categories ?? BackupCategory.values.toSet(),
       );

  final Set<BackupCategory> categories;
  final bool includeEncryptedSecrets;
  final String? passphrase;
}

class BackupCategoryCounts {
  const BackupCategoryCounts({
    this.settingsKeyCount = 0,
    this.shortcutsCount = 0,
    this.danmakuShieldCount = 0,
    this.danmakuSearchHistoryCount = 0,
    this.playbackMemoryCount = 0,
    this.danmakuSourceMemoryCount = 0,
    this.pluginsCount = 0,
    this.collectiblesCount = 0,
    this.historiesCount = 0,
    this.searchHistoryCount = 0,
  });

  final int settingsKeyCount;
  final int shortcutsCount;
  final int danmakuShieldCount;
  final int danmakuSearchHistoryCount;
  final int playbackMemoryCount;
  final int danmakuSourceMemoryCount;
  final int pluginsCount;
  final int collectiblesCount;
  final int historiesCount;
  final int searchHistoryCount;

  int get settingsTotalCount =>
      settingsKeyCount +
      shortcutsCount +
      danmakuShieldCount +
      danmakuSearchHistoryCount;

  int get playbackMemoryTotalCount =>
      playbackMemoryCount + danmakuSourceMemoryCount;

  int get historiesTotalCount => historiesCount + searchHistoryCount;

  int countFor(BackupCategory category) {
    return switch (category) {
      BackupCategory.settings => settingsTotalCount,
      BackupCategory.playbackMemory => playbackMemoryTotalCount,
      BackupCategory.plugins => pluginsCount,
      BackupCategory.collectibles => collectiblesCount,
      BackupCategory.histories => historiesTotalCount,
    };
  }
}

class BackupPreview {
  const BackupPreview({
    required this.schemaVersion,
    required this.appVersion,
    required this.platform,
    required this.createdAt,
    required this.availableCategories,
    required this.counts,
    required this.containsEncryptedSecrets,
    required this.secretKeyCount,
    required this.byteLength,
    this.checksum,
  });

  final int schemaVersion;
  final String appVersion;
  final String platform;
  final DateTime createdAt;
  final Set<BackupCategory> availableCategories;
  final BackupCategoryCounts counts;
  final bool containsEncryptedSecrets;
  final int secretKeyCount;
  final int byteLength;
  final String? checksum;
}

class BackupExportPackage {
  const BackupExportPackage({
    required this.bytes,
    required this.categories,
    required this.counts,
    required this.includedEncryptedSecrets,
    required this.secretKeyCount,
  });

  final Uint8List bytes;
  final Set<BackupCategory> categories;
  final BackupCategoryCounts counts;
  final bool includedEncryptedSecrets;
  final int secretKeyCount;
}

class BackupExportResult {
  const BackupExportResult({
    required this.savedLocation,
    required this.fileName,
    required this.byteLength,
    required this.categories,
    required this.counts,
    required this.includedEncryptedSecrets,
    required this.secretKeyCount,
  });

  final String savedLocation;
  final String fileName;
  final int byteLength;
  final Set<BackupCategory> categories;
  final BackupCategoryCounts counts;
  final bool includedEncryptedSecrets;
  final int secretKeyCount;
}

class PickedBackupFile {
  const PickedBackupFile({
    required this.bytes,
    required this.preview,
    required this.displayName,
  });

  final Uint8List bytes;
  final BackupPreview preview;
  final String displayName;
}

class BackupRestoreResult {
  const BackupRestoreResult({
    required this.mode,
    required this.restoredCategories,
    required this.restoredCounts,
    required this.secretsRestored,
    required this.restoredSecretCount,
    this.snapshotId,
  });

  final BackupRestoreMode mode;
  final Set<BackupCategory> restoredCategories;
  final BackupCategoryCounts restoredCounts;
  final bool secretsRestored;
  final int restoredSecretCount;
  final String? snapshotId;
}

class BackupSnapshotInfo {
  const BackupSnapshotInfo({
    required this.id,
    required this.filePath,
    required this.createdAt,
    required this.reason,
    required this.byteLength,
    required this.counts,
    required this.containsEncryptedSecrets,
  });

  final String id;
  final String filePath;
  final DateTime createdAt;
  final String reason;
  final int byteLength;
  final BackupCategoryCounts counts;
  final bool containsEncryptedSecrets;
}
