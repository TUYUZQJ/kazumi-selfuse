import 'dart:async';
import 'dart:convert';

import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/local/local_history_item.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/async_serial_queue.dart';
import 'package:kazumi/utils/constants.dart';

abstract interface class ILocalHistoryRepository {
  Stream<void> get changes;
  List<LocalHistoryItem> getAll();
  LocalHistoryItem? findBySource(String uri, {String? filePath});
  Future<void> recordPlayback({
    required String uri,
    required String title,
    String? filePath,
    bool isContentUri = false,
    required Duration position,
    Duration duration = Duration.zero,
    String? lastSubtitlePath,
    bool updateSubtitlePath = false,
  });
  Future<void> updateLastSubtitle({
    required String uri,
    String? filePath,
    required String? subtitlePath,
  });
  Future<void> deleteById(String id);
  Future<void> clearAll();
}

class LocalHistoryRepository implements ILocalHistoryRepository {
  LocalHistoryRepository({
    Box<String>? box,
    bool Function()? privateModeReader,
  })  : _box = box ?? GStorage.localHistory,
        _privateModeReader = privateModeReader ??
            (() => GStorage.getSetting(SettingsKeys.privateMode));

  final Box<String> _box;
  final bool Function() _privateModeReader;
  final AsyncSerialQueue _writes = AsyncSerialQueue();

  @override
  Stream<void> get changes => _box.watch().map((_) {});

  @override
  List<LocalHistoryItem> getAll() {
    final items = <LocalHistoryItem>[];
    try {
      for (final key in _box.keys) {
        final raw = _box.get(key);
        if (raw == null) continue;
        final item = _decodeItem(raw, key: key);
        if (item != null) {
          items.add(item);
        }
      }
      items.sort((a, b) => b.lastPlayedAtMs.compareTo(a.lastPlayedAtMs));
    } catch (e, stackTrace) {
      KazumiLogger().e(
        'LocalHistoryRepository: getAll failed',
        error: e,
        stackTrace: stackTrace,
      );
    }
    return items;
  }

  @override
  LocalHistoryItem? findBySource(String uri, {String? filePath}) {
    try {
      return _findEntryBySource(uri, filePath: filePath)?.item;
    } catch (e, stackTrace) {
      KazumiLogger().e(
        'LocalHistoryRepository: findBySource failed',
        error: e,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  @override
  Future<void> recordPlayback({
    required String uri,
    required String title,
    String? filePath,
    bool isContentUri = false,
    required Duration position,
    Duration duration = Duration.zero,
    String? lastSubtitlePath,
    bool updateSubtitlePath = false,
  }) {
    return _writes.run(() async {
      try {
        if (_isPrivateMode()) {
          return;
        }

        final trimmedUri = uri.trim();
        final trimmedFilePath = filePath?.trim();
        final hasFilePath =
            trimmedFilePath != null && trimmedFilePath.isNotEmpty;
        final primarySourceKey = hasFilePath ? trimmedFilePath : trimmedUri;
        if (primarySourceKey.isEmpty) {
          return;
        }

        final id = LocalHistoryItem.computeId(primarySourceKey);
        var existing = _readById(id);
        String? fallbackIdToMigrate;

        if (existing == null &&
            hasFilePath &&
            trimmedUri.isNotEmpty &&
            trimmedFilePath != trimmedUri) {
          final fallbackId = LocalHistoryItem.computeId(trimmedUri);
          final fallbackExisting = _readById(fallbackId);
          if (fallbackExisting != null) {
            existing = fallbackExisting;
            fallbackIdToMigrate = fallbackId;
          }
        }

        final int effectivePositionMs;
        if (duration > Duration.zero &&
            position >= duration - nearEndWatchedThreshold) {
          effectivePositionMs = 0;
        } else {
          final posMs = position.inMilliseconds;
          effectivePositionMs = posMs < 0 ? 0 : posMs;
        }

        final int effectiveDurationMs;
        if (duration > Duration.zero) {
          effectiveDurationMs = duration.inMilliseconds;
        } else if (existing != null && existing.durationMs > 0) {
          effectiveDurationMs = existing.durationMs;
        } else {
          effectiveDurationMs = 0;
        }

        final String? effectiveSubtitlePath;
        if (updateSubtitlePath) {
          effectiveSubtitlePath =
              lastSubtitlePath == null || lastSubtitlePath.trim().isEmpty
                  ? null
                  : lastSubtitlePath;
        } else {
          effectiveSubtitlePath = existing?.lastSubtitlePath;
        }

        final effectiveTitle = title.trim().isNotEmpty
            ? title.trim()
            : (existing?.title ?? primarySourceKey);
        final effectiveUri = trimmedUri.isNotEmpty
            ? trimmedUri
            : (existing?.uri ?? primarySourceKey);
        final effectiveFilePath =
            hasFilePath ? trimmedFilePath : existing?.filePath;

        final item = LocalHistoryItem(
          id: id,
          uri: effectiveUri,
          title: effectiveTitle,
          filePath: effectiveFilePath,
          isContentUri: isContentUri,
          lastPositionMs: effectivePositionMs,
          durationMs: effectiveDurationMs,
          lastPlayedAtMs: DateTime.now().millisecondsSinceEpoch,
          lastSubtitlePath: effectiveSubtitlePath,
        );

        await _box.put(id, jsonEncode(item.toJson()));
        if (fallbackIdToMigrate != null && fallbackIdToMigrate != id) {
          await _box.delete(fallbackIdToMigrate);
        }
      } catch (e, stackTrace) {
        KazumiLogger().e(
          'LocalHistoryRepository: recordPlayback failed. title=$title',
          error: e,
          stackTrace: stackTrace,
        );
      }
    });
  }

  @override
  Future<void> updateLastSubtitle({
    required String uri,
    String? filePath,
    required String? subtitlePath,
  }) {
    return _writes.run(() async {
      try {
        if (_isPrivateMode()) {
          return;
        }

        final entry = _findEntryBySource(uri, filePath: filePath);
        if (entry == null) {
          return;
        }

        final normalizedSubtitlePath =
            subtitlePath == null || subtitlePath.trim().isEmpty
                ? null
                : subtitlePath;
        final updated = entry.item.copyWith(
          lastSubtitlePath: normalizedSubtitlePath,
          clearLastSubtitlePath: normalizedSubtitlePath == null,
        );
        await _box.put(entry.key, jsonEncode(updated.toJson()));
      } catch (e, stackTrace) {
        KazumiLogger().e(
          'LocalHistoryRepository: updateLastSubtitle failed',
          error: e,
          stackTrace: stackTrace,
        );
      }
    });
  }

  @override
  Future<void> deleteById(String id) {
    return _writes.run(() async {
      try {
        await _box.delete(id);
      } catch (e, stackTrace) {
        KazumiLogger().e(
          'LocalHistoryRepository: deleteById failed. id=$id',
          error: e,
          stackTrace: stackTrace,
        );
      }
    });
  }

  @override
  Future<void> clearAll() {
    return _writes.run(() async {
      try {
        await _box.clear();
      } catch (e, stackTrace) {
        KazumiLogger().e(
          'LocalHistoryRepository: clearAll failed',
          error: e,
          stackTrace: stackTrace,
        );
      }
    });
  }

  bool _isPrivateMode() {
    try {
      return _privateModeReader();
    } catch (e, stackTrace) {
      KazumiLogger().e(
        'LocalHistoryRepository: get private mode setting failed, using default false',
        error: e,
        stackTrace: stackTrace,
      );
      return false;
    }
  }

  ({String key, LocalHistoryItem item})? _findEntryBySource(
    String uri, {
    String? filePath,
  }) {
    final trimmedUri = uri.trim();
    final trimmedFilePath = filePath?.trim();
    final hasFilePath = trimmedFilePath != null && trimmedFilePath.isNotEmpty;

    final primarySourceKey = hasFilePath ? trimmedFilePath : trimmedUri;
    if (primarySourceKey.isEmpty) {
      return null;
    }

    final primaryId = LocalHistoryItem.computeId(primarySourceKey);
    final primaryItem = _readById(primaryId);
    if (primaryItem != null) {
      return (key: primaryId, item: primaryItem);
    }

    if (hasFilePath &&
        trimmedUri.isNotEmpty &&
        trimmedFilePath != trimmedUri) {
      final fallbackId = LocalHistoryItem.computeId(trimmedUri);
      final fallbackItem = _readById(fallbackId);
      if (fallbackItem != null) {
        return (key: fallbackId, item: fallbackItem);
      }
    }

    return null;
  }

  LocalHistoryItem? _readById(String id) {
    final raw = _box.get(id);
    if (raw == null) {
      return null;
    }
    return _decodeItem(raw, key: id);
  }

  LocalHistoryItem? _decodeItem(String raw, {Object? key}) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        KazumiLogger().w(
          'LocalHistoryRepository: skipping malformed entry (expected JSON object), key=$key',
        );
        return null;
      }
      final item = LocalHistoryItem.fromJson(decoded);
      if (item == null) {
        KazumiLogger().w(
          'LocalHistoryRepository: skipping invalid local history entry, key=$key',
        );
        return null;
      }
      return item;
    } catch (e) {
      KazumiLogger().w(
        'LocalHistoryRepository: skipping corrupt JSON entry, key=$key',
        error: e,
      );
      return null;
    }
  }
}
