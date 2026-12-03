import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/player/playback_memory_models.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/async_serial_queue.dart';

abstract class IPlaybackMemoryRepository {
  PlaybackMemoryRecord? getByKey(String key);

  ResolvedPlaybackMemory resolve(PlaybackMemoryContext context);

  Future<void> saveSubtitleSelection(
    PlaybackMemoryContext context, {
    required SubtitleMemoryRecord selection,
    bool propagateToSeries = true,
  });

  Future<void> saveSubtitleDelay(
    PlaybackMemoryContext context, {
    required double delaySeconds,
  });

  Future<void> saveSubtitleFontScale(
    PlaybackMemoryContext context, {
    required double? fontScale,
    bool propagateToSeries = true,
  });

  Future<void> saveAudioSelection(
    PlaybackMemoryContext context, {
    required AudioMemoryRecord selection,
    bool propagateToSeries = true,
  });

  Future<void> clearAll();
}

/// Persists per-video and per-series subtitle & audio preferences in the
/// dedicated `playbackMemory` Hive `Box<String>` (JSON values, zero TypeAdapter).
///
/// Key namespaces:
/// - `video:*`  — per-video memory (LRU-capped at [maxVideoEntries])
/// - `series:*` — per-series memory (LRU-capped at [maxSeriesEntries])
class PlaybackMemoryRepository implements IPlaybackMemoryRepository {
  PlaybackMemoryRepository({
    Box<String>? box,
    bool Function()? isPrivateMode,
    int Function()? nowMillis,
    this.maxVideoEntries = 500,
    this.maxSeriesEntries = 200,
  })  : _boxOverride = box,
        _isPrivateMode = isPrivateMode,
        _nowMillis = nowMillis ?? (() => DateTime.now().millisecondsSinceEpoch);

  final Box<String>? _boxOverride;
  final bool Function()? _isPrivateMode;
  final int Function() _nowMillis;
  final int maxVideoEntries;
  final int maxSeriesEntries;
  final AsyncSerialQueue _writes = AsyncSerialQueue();

  Box<String>? get _box {
    if (_boxOverride != null) {
      return _boxOverride;
    }
    try {
      return GStorage.playbackMemory;
    } catch (_) {
      return null;
    }
  }

  bool get _privateModeEnabled {
    final override = _isPrivateMode;
    if (override != null) {
      return override();
    }
    try {
      return GStorage.getSetting(SettingsKeys.privateMode);
    } catch (_) {
      return false;
    }
  }

  @override
  PlaybackMemoryRecord? getByKey(String key) {
    final trimmed = key.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final box = _box;
    if (box == null) {
      return null;
    }
    try {
      final decoded = PlaybackMemoryRecord.tryDecode(box.get(trimmed));
      if (decoded == null) {
        return null;
      }
      final sub = decoded.subtitle;
      if (sub?.externalPath != null) {
        final sanitized =
            SubtitleMemoryRecord.sanitizeExternalSubtitleRef(sub!.externalPath!);
        if (sanitized != sub.externalPath) {
          return decoded.copyWith(
            subtitle: sanitized.isEmpty
                ? sub.copyWith(clearExternalPath: true)
                : sub.copyWith(externalPath: sanitized),
          );
        }
      }
      return decoded;
    } catch (e) {
      KazumiLogger().w(
        'PlaybackMemoryRepository: failed to read key $trimmed',
        error: e,
      );
      return null;
    }
  }

  @override
  ResolvedPlaybackMemory resolve(PlaybackMemoryContext context) {
    final videoRecord = getByKey(context.videoKey);
    final seriesRecord = context.seriesKey != null
        ? getByKey(context.seriesKey!)
        : null;
    return ResolvedPlaybackMemory(
      videoRecord: videoRecord,
      seriesRecord: seriesRecord,
    );
  }

  @override
  Future<void> saveSubtitleSelection(
    PlaybackMemoryContext context, {
    required SubtitleMemoryRecord selection,
    bool propagateToSeries = true,
  }) {
    return _writes.run(() async {
      if (_privateModeEnabled) {
        return;
      }
      final now = _nowMillis();
      await _upsertRecord(context.videoKey, (existing) {
        final prevSub = existing?.subtitle;
        final sanitizedExternalPath = selection.externalPath != null
            ? SubtitleMemoryRecord.sanitizeExternalSubtitleRef(
                selection.externalPath!,
              )
            : null;
        final mergedSub = SubtitleMemoryRecord(
          disabled: selection.disabled,
          externalPath:
              (sanitizedExternalPath != null && sanitizedExternalPath.isNotEmpty)
                  ? sanitizedExternalPath
                  : null,
          externalTitle: selection.externalTitle,
          externalStreamIndex: selection.externalStreamIndex,
          trackId: selection.trackId,
          trackLanguage: selection.trackLanguage,
          trackTitle: selection.trackTitle,
          trackCodec: selection.trackCodec,
          delaySeconds: selection.delaySeconds ?? prevSub?.delaySeconds,
          fontScale: selection.fontScale ?? prevSub?.fontScale,
        );
        return PlaybackMemoryRecord(
          updatedAtMs: now,
          subtitle: mergedSub,
          audio: existing?.audio,
        );
      });

      final seriesKey = context.seriesKey;
      if (propagateToSeries && seriesKey != null && seriesKey.isNotEmpty) {
        final seriesSub = selection.forSeriesInheritance();
        await _upsertRecord(seriesKey, (existing) {
          final prevSub = existing?.subtitle;
          final mergedSub = SubtitleMemoryRecord(
            disabled: seriesSub.disabled,
            externalTitle: seriesSub.externalTitle,
            trackLanguage: seriesSub.trackLanguage,
            trackTitle: seriesSub.trackTitle,
            trackCodec: seriesSub.trackCodec,
            fontScale: seriesSub.fontScale ?? prevSub?.fontScale,
          );
          return PlaybackMemoryRecord(
            updatedAtMs: now,
            subtitle: mergedSub,
            audio: existing?.audio,
          );
        });
      }
      await _pruneIfNeeded();
    });
  }

  @override
  Future<void> saveSubtitleDelay(
    PlaybackMemoryContext context, {
    required double delaySeconds,
  }) {
    return _writes.run(() async {
      if (_privateModeEnabled) {
        return;
      }
      final now = _nowMillis();
      final normalized =
          delaySeconds.abs() < 0.001 ? null : delaySeconds.clamp(-10.0, 10.0);
      await _upsertRecord(context.videoKey, (existing) {
        final prevSub = existing?.subtitle ?? const SubtitleMemoryRecord();
        final nextSub = normalized == null
            ? prevSub.copyWith(clearDelaySeconds: true)
            : prevSub.copyWith(delaySeconds: normalized);
        return PlaybackMemoryRecord(
          updatedAtMs: now,
          subtitle: nextSub.isEmpty ? null : nextSub,
          audio: existing?.audio,
        );
      });
      await _pruneIfNeeded();
    });
  }

  @override
  Future<void> saveSubtitleFontScale(
    PlaybackMemoryContext context, {
    required double? fontScale,
    bool propagateToSeries = true,
  }) {
    return _writes.run(() async {
      if (_privateModeEnabled) {
        return;
      }
      final now = _nowMillis();
      final normalized = fontScale?.clamp(0.5, 2.0).toDouble();

      Future<void> applyToKey(String key) async {
        await _upsertRecord(key, (existing) {
          final prevSub = existing?.subtitle ?? const SubtitleMemoryRecord();
          final nextSub = normalized == null
              ? prevSub.copyWith(clearFontScale: true)
              : prevSub.copyWith(fontScale: normalized);
          return PlaybackMemoryRecord(
            updatedAtMs: now,
            subtitle: nextSub.isEmpty ? null : nextSub,
            audio: existing?.audio,
          );
        });
      }

      await applyToKey(context.videoKey);
      final seriesKey = context.seriesKey;
      if (propagateToSeries && seriesKey != null && seriesKey.isNotEmpty) {
        await applyToKey(seriesKey);
      }
      await _pruneIfNeeded();
    });
  }

  @override
  Future<void> saveAudioSelection(
    PlaybackMemoryContext context, {
    required AudioMemoryRecord selection,
    bool propagateToSeries = true,
  }) {
    return _writes.run(() async {
      if (_privateModeEnabled) {
        return;
      }
      final now = _nowMillis();
      await _upsertRecord(context.videoKey, (existing) {
        return PlaybackMemoryRecord(
          updatedAtMs: now,
          subtitle: existing?.subtitle,
          audio: selection.isEmpty ? null : selection,
        );
      });

      final seriesKey = context.seriesKey;
      if (propagateToSeries && seriesKey != null && seriesKey.isNotEmpty) {
        await _upsertRecord(seriesKey, (existing) {
          return PlaybackMemoryRecord(
            updatedAtMs: now,
            subtitle: existing?.subtitle,
            audio: selection.isEmpty ? null : selection,
          );
        });
      }
      await _pruneIfNeeded();
    });
  }

  @override
  Future<void> clearAll() {
    return _writes.run(() async {
      final box = _box;
      if (box == null) {
        return;
      }
      await box.clear();
      await box.flush();
    });
  }

  Future<void> _upsertRecord(
    String key,
    PlaybackMemoryRecord Function(PlaybackMemoryRecord? existing) updater,
  ) async {
    final box = _box;
    final trimmed = key.trim();
    if (box == null || trimmed.isEmpty) {
      return;
    }
    try {
      final existing = PlaybackMemoryRecord.tryDecode(box.get(trimmed));
      final next = updater(existing);
      if (next.isEmpty) {
        if (box.containsKey(trimmed)) {
          await box.delete(trimmed);
        }
      } else {
        await box.put(trimmed, next.encode());
      }
    } catch (e) {
      KazumiLogger().w(
        'PlaybackMemoryRepository: failed to update key $trimmed',
        error: e,
      );
    }
  }

  Future<void> _pruneIfNeeded() async {
    final box = _box;
    if (box == null) {
      return;
    }
    await _prunePrefix(box, 'video:', maxVideoEntries);
    await _prunePrefix(box, 'series:', maxSeriesEntries);
  }

  Future<void> _prunePrefix(Box<String> box, String prefix, int limit) async {
    final entries = <(String key, int updatedAtMs)>[];
    for (final rawKey in box.keys) {
      if (rawKey is! String || !rawKey.startsWith(prefix)) {
        continue;
      }
      final record = PlaybackMemoryRecord.tryDecode(box.get(rawKey));
      entries.add((rawKey, record?.updatedAtMs ?? 0));
    }
    if (entries.length <= limit) {
      return;
    }
    entries.sort((a, b) => a.$2.compareTo(b.$2));
    final toRemove = entries.length - limit;
    final keysToDelete = [
      for (var i = 0; i < toRemove; i++) entries[i].$1,
    ];
    await box.deleteAll(keysToDelete);
  }
}
