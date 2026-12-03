import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/danmaku/danmaku_source_memory.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/async_serial_queue.dart';

abstract interface class IDanmakuSourceMemoryRepository {
  DanmakuSeriesSourceMemory? readForBangumi(int bangumiId);

  DanmakuSeriesSourceMemory? read(String seriesKey);

  List<DanmakuSeriesSourceMemory> listAll();

  int count();

  Future<void> rememberSelection({
    required int bangumiId,
    required String seriesTitle,
    required int animeId,
    required String animeTitle,
    required int episodeId,
    required String episodeTitle,
    required int sourceEpisodeNumber,
    required int playEpisodeNumber,
  });

  Future<void> clearForBangumi(int bangumiId);

  Future<void> clear(String seriesKey);

  Future<void> clearAll();
}

/// Persists manual danmaku source memory per Bangumi series in the dedicated
/// `danmakuSourceMemory` Hive `Box<String>` (JSON values, zero TypeAdapter).
class DanmakuSourceMemoryRepository implements IDanmakuSourceMemoryRepository {
  DanmakuSourceMemoryRepository({
    Box<String>? box,
    bool Function()? isPrivateMode,
    int Function()? nowMillis,
    this.maxSeriesEntries = 500,
    this.maxOverridesPerSeries = 200,
  })  : _boxOverride = box,
        _isPrivateMode = isPrivateMode,
        _nowMillis = nowMillis ?? (() => DateTime.now().millisecondsSinceEpoch);

  final Box<String>? _boxOverride;
  final bool Function()? _isPrivateMode;
  final int Function() _nowMillis;
  final int maxSeriesEntries;
  final int maxOverridesPerSeries;
  final AsyncSerialQueue _writes = AsyncSerialQueue();

  Box<String>? get _box {
    if (_boxOverride != null) {
      return _boxOverride;
    }
    if (!GStorage.isDanmakuSourceMemoryReady) {
      return null;
    }
    try {
      return GStorage.danmakuSourceMemory;
    } catch (_) {
      return null;
    }
  }

  bool get _privateModeEnabled {
    final override = _isPrivateMode;
    if (override != null) {
      return override();
    }
    return GStorage.tryGetSetting(SettingsKeys.privateMode);
  }

  @override
  DanmakuSeriesSourceMemory? readForBangumi(int bangumiId) {
    if (bangumiId <= 0) {
      return null;
    }
    return read(DanmakuSeriesSourceMemory.bangumiSeriesKey(bangumiId));
  }

  @override
  DanmakuSeriesSourceMemory? read(String seriesKey) {
    final trimmed = seriesKey.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final box = _box;
    if (box == null) {
      return null;
    }
    try {
      return DanmakuSeriesSourceMemory.tryDecode(box.get(trimmed));
    } catch (e) {
      KazumiLogger().w(
        'DanmakuSourceMemoryRepository: failed to read key $trimmed',
        error: e,
      );
      return null;
    }
  }

  @override
  List<DanmakuSeriesSourceMemory> listAll() {
    final box = _box;
    if (box == null) {
      return const [];
    }
    final items = <DanmakuSeriesSourceMemory>[];
    for (final rawKey in box.keys) {
      if (rawKey is! String) {
        continue;
      }
      try {
        final decoded = DanmakuSeriesSourceMemory.tryDecode(box.get(rawKey));
        if (decoded != null) {
          items.add(decoded);
        }
      } catch (e) {
        KazumiLogger().w(
          'DanmakuSourceMemoryRepository: failed to decode key $rawKey',
          error: e,
        );
      }
    }
    items.sort((a, b) {
      final byTime = b.updatedAtMs.compareTo(a.updatedAtMs);
      if (byTime != 0) {
        return byTime;
      }
      return a.seriesKey.compareTo(b.seriesKey);
    });
    return items;
  }

  @override
  int count() => listAll().length;

  @override
  Future<void> rememberSelection({
    required int bangumiId,
    required String seriesTitle,
    required int animeId,
    required String animeTitle,
    required int episodeId,
    required String episodeTitle,
    required int sourceEpisodeNumber,
    required int playEpisodeNumber,
  }) {
    return _writes.run(() async {
      if (_privateModeEnabled) {
        return;
      }
      if (bangumiId <= 0 ||
          animeId <= 0 ||
          episodeId <= 0 ||
          sourceEpisodeNumber <= 0 ||
          playEpisodeNumber <= 0) {
        return;
      }
      final box = _box;
      if (box == null) {
        return;
      }
      final seriesKey = DanmakuSeriesSourceMemory.bangumiSeriesKey(bangumiId);
      final now = _nowMillis();
      final trimmedSeriesTitle = seriesTitle.trim();
      final trimmedAnimeTitle = animeTitle.trim();
      final trimmedEpisodeTitle = episodeTitle.trim();

      try {
        final existing =
            DanmakuSeriesSourceMemory.tryDecode(box.get(seriesKey));
        final resolvedSeriesTitle = trimmedSeriesTitle.isNotEmpty
            ? trimmedSeriesTitle
            : (existing?.seriesTitle ?? '');

        final override = DanmakuEpisodeSourceOverride(
          animeId: animeId,
          animeTitle: trimmedAnimeTitle,
          episodeId: episodeId,
          episodeTitle: trimmedEpisodeTitle,
          updatedAtMs: now,
        );

        final base = (existing ??
                DanmakuSeriesSourceMemory(
                  seriesKey: seriesKey,
                  seriesTitle: resolvedSeriesTitle,
                  animeId: animeId,
                  animeTitle: trimmedAnimeTitle,
                  sourceEpisodeNumber: sourceEpisodeNumber,
                  playEpisodeNumber: playEpisodeNumber,
                  updatedAtMs: now,
                ))
            .copyWith(
          version: DanmakuSeriesSourceMemory.currentVersion,
          seriesKey: seriesKey,
          seriesTitle: resolvedSeriesTitle,
          animeId: animeId,
          animeTitle: trimmedAnimeTitle,
          sourceEpisodeNumber: sourceEpisodeNumber,
          playEpisodeNumber: playEpisodeNumber,
          updatedAtMs: now,
        );

        final updated = base.withEpisodeOverride(
          playEpisodeNumber,
          override,
          maxOverridesPerSeries: maxOverridesPerSeries,
        );

        await box.put(seriesKey, updated.encode());
        await _pruneIfNeeded(box);
        await box.flush();
      } catch (e) {
        KazumiLogger().w(
          'DanmakuSourceMemoryRepository: failed to remember selection for $seriesKey',
          error: e,
        );
      }
    });
  }

  @override
  Future<void> clearForBangumi(int bangumiId) {
    if (bangumiId <= 0) {
      return Future<void>.value();
    }
    return clear(DanmakuSeriesSourceMemory.bangumiSeriesKey(bangumiId));
  }

  @override
  Future<void> clear(String seriesKey) {
    return _writes.run(() async {
      final trimmed = seriesKey.trim();
      if (trimmed.isEmpty) {
        return;
      }
      final box = _box;
      if (box == null) {
        return;
      }
      try {
        if (box.containsKey(trimmed)) {
          await box.delete(trimmed);
          await box.flush();
        }
      } catch (e) {
        KazumiLogger().w(
          'DanmakuSourceMemoryRepository: failed to clear key $trimmed',
          error: e,
        );
      }
    });
  }

  @override
  Future<void> clearAll() {
    return _writes.run(() async {
      final box = _box;
      if (box == null) {
        return;
      }
      try {
        await box.clear();
        await box.flush();
      } catch (e) {
        KazumiLogger().w(
          'DanmakuSourceMemoryRepository: failed to clear all entries',
          error: e,
        );
      }
    });
  }

  Future<void> _pruneIfNeeded(Box<String> box) async {
    if (maxSeriesEntries <= 0) {
      return;
    }
    final entries = <(String key, int updatedAtMs)>[];
    for (final rawKey in box.keys) {
      if (rawKey is! String) {
        continue;
      }
      final decoded = DanmakuSeriesSourceMemory.tryDecode(box.get(rawKey));
      entries.add((rawKey, decoded?.updatedAtMs ?? 0));
    }
    if (entries.length <= maxSeriesEntries) {
      return;
    }
    entries.sort((a, b) {
      final byTime = a.$2.compareTo(b.$2);
      if (byTime != 0) {
        return byTime;
      }
      return a.$1.compareTo(b.$1);
    });
    final toRemove = entries.length - maxSeriesEntries;
    final keysToDelete = [
      for (var i = 0; i < toRemove; i++) entries[i].$1,
    ];
    await box.deleteAll(keysToDelete);
  }
}
