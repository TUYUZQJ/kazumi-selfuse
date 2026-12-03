import 'dart:convert';

import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/async_serial_queue.dart';

/// Persistence contract for local manga library sources, reader preferences,
/// hidden items, and per-manga reading progress.
abstract interface class IMangaRepository {
  MangaReadingMode getDefaultReadingMode();
  Future<void> setDefaultReadingMode(MangaReadingMode mode);

  MangaReadingMode getReadingModeForManga(String mangaPath);
  Future<void> setReadingModeForManga(String mangaPath, MangaReadingMode mode);

  MangaReadingDirection getReadingDirection();
  Future<void> setReadingDirection(MangaReadingDirection direction);

  int getPreloadPages();
  Future<void> setPreloadPages(int pages);

  MangaReadingProgress? getProgress(String mangaPath);
  Map<String, MangaReadingProgress> getAllProgress();
  Future<void> saveProgress(String mangaPath, MangaReadingProgress progress);
  Future<void> clearProgress(String mangaPath);

  Set<String> getHiddenPaths();
  bool isHidden(String mangaPath);
  Future<void> setHidden(String mangaPath, bool hidden);

  List<String> getRootDirectories();
  Future<void> addRootDirectory(String path);
  Future<void> removeRootDirectory(String path);

  List<String> getArchiveFiles();
  Future<void> addArchiveFile(String path);
  Future<void> removeArchiveFile(String path);

  Stream<void> watchChanges();
}

/// Hive-backed [IMangaRepository] storing all manga state under
/// `SettingsKeys.manga*` keys via [GStorage].
class MangaRepository implements IMangaRepository {
  MangaRepository();

  static const int minPreloadPages = 0;
  static const int maxPreloadPages = 10;

  static const List<SettingKey<Object?>> _watchedKeys = <SettingKey<Object?>>[
    SettingsKeys.mangaReadingMode,
    SettingsKeys.mangaReadingModesByPath,
    SettingsKeys.mangaReadingDirection,
    SettingsKeys.mangaProgressMap,
    SettingsKeys.mangaHiddenPaths,
    SettingsKeys.mangaPreloadPages,
    SettingsKeys.mangaRootDirectories,
    SettingsKeys.mangaArchiveFiles,
  ];

  final AsyncSerialQueue _writes = AsyncSerialQueue();

  @override
  MangaReadingMode getDefaultReadingMode() {
    final raw = GStorage.tryGetSetting(SettingsKeys.mangaReadingMode);
    return MangaReadingMode.fromStorageValue(raw);
  }

  @override
  Future<void> setDefaultReadingMode(MangaReadingMode mode) {
    return _writes.run(() async {
      if (!GStorage.isSettingReady) return;
      await GStorage.putSetting(
        SettingsKeys.mangaReadingMode,
        mode.storageValue,
      );
    });
  }

  @override
  MangaReadingMode getReadingModeForManga(String mangaPath) {
    final normalized = normalizeMangaPath(mangaPath);
    if (normalized.isEmpty) {
      return getDefaultReadingMode();
    }

    final raw = GStorage.tryGetSetting(SettingsKeys.mangaReadingModesByPath);
    final decodedMap = _decodeNormalizedMap(raw);
    final storedValue = decodedMap[normalized];
    if (storedValue is String) {
      final parsed = _tryParseReadingMode(storedValue);
      if (parsed != null) {
        return parsed;
      }
    }
    return getDefaultReadingMode();
  }

  @override
  Future<void> setReadingModeForManga(String mangaPath, MangaReadingMode mode) {
    return _writes.run(() async {
      if (!GStorage.isSettingReady) return;
      final normalized = normalizeMangaPath(mangaPath);
      if (normalized.isNotEmpty) {
        final raw = GStorage.tryGetSetting(
          SettingsKeys.mangaReadingModesByPath,
        );
        final map = _decodeNormalizedMap(raw);
        map[normalized] = mode.storageValue;
        await GStorage.putSetting(
          SettingsKeys.mangaReadingModesByPath,
          jsonEncode(map),
        );
      }
      await GStorage.putSetting(
        SettingsKeys.mangaReadingMode,
        mode.storageValue,
      );
    });
  }

  @override
  MangaReadingDirection getReadingDirection() {
    final raw = GStorage.tryGetSetting(SettingsKeys.mangaReadingDirection);
    return MangaReadingDirection.fromStorageValue(raw);
  }

  @override
  Future<void> setReadingDirection(MangaReadingDirection direction) {
    return _writes.run(() async {
      if (!GStorage.isSettingReady) return;
      await GStorage.putSetting(
        SettingsKeys.mangaReadingDirection,
        direction.storageValue,
      );
    });
  }

  @override
  int getPreloadPages() {
    final raw = GStorage.tryGetSetting(SettingsKeys.mangaPreloadPages);
    return raw.clamp(minPreloadPages, maxPreloadPages);
  }

  @override
  Future<void> setPreloadPages(int pages) {
    return _writes.run(() async {
      if (!GStorage.isSettingReady) return;
      await GStorage.putSetting(
        SettingsKeys.mangaPreloadPages,
        pages.clamp(minPreloadPages, maxPreloadPages),
      );
    });
  }

  @override
  MangaReadingProgress? getProgress(String mangaPath) {
    final normalized = normalizeMangaPath(mangaPath);
    if (normalized.isEmpty) return null;
    return getAllProgress()[normalized];
  }

  @override
  Map<String, MangaReadingProgress> getAllProgress() {
    final raw = GStorage.tryGetSetting(SettingsKeys.mangaProgressMap);
    final decoded = _decodeNormalizedMap(raw);
    final result = <String, MangaReadingProgress>{};
    decoded.forEach((String key, dynamic value) {
      final parsed = MangaReadingProgress.fromJson(value);
      if (parsed != null) {
        result[key] = parsed;
      }
    });
    return result;
  }

  @override
  Future<void> saveProgress(String mangaPath, MangaReadingProgress progress) {
    return _writes.run(() async {
      if (!GStorage.isSettingReady) return;
      final normalized = normalizeMangaPath(mangaPath);
      if (normalized.isEmpty) return;

      final sanitized = progress.copyWith(
        chapterIndex: progress.chapterIndex < 0 ? 0 : progress.chapterIndex,
        pageIndex: progress.pageIndex < 0 ? 0 : progress.pageIndex,
      );

      final raw = GStorage.tryGetSetting(SettingsKeys.mangaProgressMap);
      final map = _decodeNormalizedMap(raw);
      map[normalized] = sanitized.toJson();

      await GStorage.putSetting(
        SettingsKeys.mangaProgressMap,
        jsonEncode(map),
      );
    });
  }

  @override
  Future<void> clearProgress(String mangaPath) {
    return _writes.run(() async {
      if (!GStorage.isSettingReady) return;
      final normalized = normalizeMangaPath(mangaPath);
      if (normalized.isEmpty) return;

      final raw = GStorage.tryGetSetting(SettingsKeys.mangaProgressMap);
      final map = _decodeNormalizedMap(raw);
      if (map.remove(normalized) == null) return;

      await GStorage.putSetting(
        SettingsKeys.mangaProgressMap,
        jsonEncode(map),
      );
    });
  }

  @override
  Set<String> getHiddenPaths() {
    final raw = GStorage.tryGetSetting(SettingsKeys.mangaHiddenPaths);
    return _decodeNormalizedPathList(raw).toSet();
  }

  @override
  bool isHidden(String mangaPath) {
    final normalized = normalizeMangaPath(mangaPath);
    if (normalized.isEmpty) return false;
    return getHiddenPaths().contains(normalized);
  }

  @override
  Future<void> setHidden(String mangaPath, bool hidden) {
    return _writes.run(() async {
      if (!GStorage.isSettingReady) return;
      final normalized = normalizeMangaPath(mangaPath);
      if (normalized.isEmpty) return;

      final raw = GStorage.tryGetSetting(SettingsKeys.mangaHiddenPaths);
      final current = _decodeNormalizedPathList(raw);
      final bool changed;
      if (hidden) {
        if (current.contains(normalized)) {
          changed = false;
        } else {
          current.add(normalized);
          changed = true;
        }
      } else {
        changed = current.remove(normalized);
      }

      if (!changed) return;

      await GStorage.putSetting(
        SettingsKeys.mangaHiddenPaths,
        jsonEncode(current),
      );
    });
  }

  @override
  List<String> getRootDirectories() {
    final raw = GStorage.tryGetSetting(SettingsKeys.mangaRootDirectories);
    return _decodeNormalizedPathList(raw);
  }

  @override
  Future<void> addRootDirectory(String path) {
    return _writes.run(() async {
      if (!GStorage.isSettingReady) return;
      final normalized = normalizeMangaPath(path);
      if (normalized.isEmpty) return;

      final current = getRootDirectories();
      if (current.contains(normalized)) return;
      current.add(normalized);

      await GStorage.putSetting(
        SettingsKeys.mangaRootDirectories,
        jsonEncode(current),
      );
    });
  }

  @override
  Future<void> removeRootDirectory(String path) {
    return _writes.run(() async {
      if (!GStorage.isSettingReady) return;
      final normalized = normalizeMangaPath(path);
      if (normalized.isEmpty) return;

      final current = getRootDirectories();
      if (!current.remove(normalized)) return;

      await GStorage.putSetting(
        SettingsKeys.mangaRootDirectories,
        jsonEncode(current),
      );
    });
  }

  @override
  List<String> getArchiveFiles() {
    final raw = GStorage.tryGetSetting(SettingsKeys.mangaArchiveFiles);
    return _decodeNormalizedPathList(raw);
  }

  @override
  Future<void> addArchiveFile(String path) {
    return _writes.run(() async {
      if (!GStorage.isSettingReady) return;
      final normalized = normalizeMangaPath(path);
      if (normalized.isEmpty) return;

      final current = getArchiveFiles();
      if (current.contains(normalized)) return;
      current.add(normalized);

      await GStorage.putSetting(
        SettingsKeys.mangaArchiveFiles,
        jsonEncode(current),
      );
    });
  }

  @override
  Future<void> removeArchiveFile(String path) {
    return _writes.run(() async {
      if (!GStorage.isSettingReady) return;
      final normalized = normalizeMangaPath(path);
      if (normalized.isEmpty) return;

      final current = getArchiveFiles();
      if (!current.remove(normalized)) return;

      await GStorage.putSetting(
        SettingsKeys.mangaArchiveFiles,
        jsonEncode(current),
      );
    });
  }

  @override
  Stream<void> watchChanges() => GStorage.tryWatchSettings(_watchedKeys);

  MangaReadingMode? _tryParseReadingMode(String raw) {
    final normalized = raw.trim().toLowerCase();
    if (normalized.isEmpty) return null;
    for (final mode in MangaReadingMode.values) {
      if (mode.storageValue == normalized || mode.name == normalized) {
        return mode;
      }
    }
    return null;
  }

  Map<String, dynamic> _decodeNormalizedMap(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map) {
        return <String, dynamic>{};
      }
      final result = <String, dynamic>{};
      decoded.forEach((Object? key, Object? value) {
        if (key is! String) return;
        final normalizedKey = normalizeMangaPath(key);
        if (normalizedKey.isEmpty) return;
        result[normalizedKey] = value;
      });
      return result;
    } catch (e) {
      KazumiLogger().w(
        'MangaRepository: failed to decode JSON map setting',
        error: e,
      );
      return <String, dynamic>{};
    }
  }

  List<String> _decodeNormalizedPathList(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return <String>[];
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! List) {
        return <String>[];
      }
      final seen = <String>{};
      final result = <String>[];
      for (final entry in decoded) {
        if (entry is! String) continue;
        final normalized = normalizeMangaPath(entry);
        if (normalized.isEmpty) continue;
        if (seen.add(normalized)) {
          result.add(normalized);
        }
      }
      return result;
    } catch (e) {
      KazumiLogger().w(
        'MangaRepository: failed to decode JSON path list setting',
        error: e,
      );
      return <String>[];
    }
  }
}
