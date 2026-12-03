import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Per-episode manual danmaku source selection override.
///
/// Stored inside [DanmakuSeriesSourceMemory.episodeOverrides] keyed by the
/// 1-based played episode number so revisiting a specific episode always
/// restores its explicitly chosen DanDanPlay episode ID first.
@immutable
class DanmakuEpisodeSourceOverride {
  const DanmakuEpisodeSourceOverride({
    required this.animeId,
    required this.animeTitle,
    required this.episodeId,
    required this.episodeTitle,
    required this.updatedAtMs,
  });

  final int animeId;
  final String animeTitle;
  final int episodeId;
  final String episodeTitle;
  final int updatedAtMs;

  DanmakuEpisodeSourceOverride copyWith({
    int? animeId,
    String? animeTitle,
    int? episodeId,
    String? episodeTitle,
    int? updatedAtMs,
  }) {
    return DanmakuEpisodeSourceOverride(
      animeId: animeId ?? this.animeId,
      animeTitle: animeTitle ?? this.animeTitle,
      episodeId: episodeId ?? this.episodeId,
      episodeTitle: episodeTitle ?? this.episodeTitle,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'animeId': animeId,
      'animeTitle': animeTitle,
      'episodeId': episodeId,
      'episodeTitle': episodeTitle,
      'updatedAtMs': updatedAtMs,
    };
  }

  static DanmakuEpisodeSourceOverride? tryFromJson(dynamic raw) {
    if (raw is! Map) {
      return null;
    }
    try {
      final animeId = _readInt(raw['animeId']);
      final episodeId = _readInt(raw['episodeId']);
      if (animeId == null ||
          animeId <= 0 ||
          episodeId == null ||
          episodeId <= 0) {
        return null;
      }
      final updatedAtMs = _readInt(raw['updatedAtMs']) ?? 0;
      return DanmakuEpisodeSourceOverride(
        animeId: animeId,
        animeTitle: _readTrimmedString(raw['animeTitle']),
        episodeId: episodeId,
        episodeTitle: _readTrimmedString(raw['episodeTitle']),
        updatedAtMs: updatedAtMs < 0 ? 0 : updatedAtMs,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is DanmakuEpisodeSourceOverride &&
        other.animeId == animeId &&
        other.animeTitle == animeTitle &&
        other.episodeId == episodeId &&
        other.episodeTitle == episodeTitle &&
        other.updatedAtMs == updatedAtMs;
  }

  @override
  int get hashCode => Object.hash(
        animeId,
        animeTitle,
        episodeId,
        episodeTitle,
        updatedAtMs,
      );

  @override
  String toString() {
    return 'DanmakuEpisodeSourceOverride('
        'animeId: $animeId, '
        'animeTitle: $animeTitle, '
        'episodeId: $episodeId, '
        'episodeTitle: $episodeTitle, '
        'updatedAtMs: $updatedAtMs)';
  }
}

/// Series-level danmaku source memory persisted as JSON in the
/// `danmakuSourceMemory` Hive box (`Box<String>`).
///
/// Tracks the last manually selected DanDanPlay anime and its 1-based episode
/// anchor `(sourceEpisodeNumber, playEpisodeNumber)` to compute episode offsets
/// (e.g. cour-2 split or prologue offset), plus per-episode exact overrides.
@immutable
class DanmakuSeriesSourceMemory {
  const DanmakuSeriesSourceMemory({
    this.version = currentVersion,
    required this.seriesKey,
    required this.seriesTitle,
    required this.animeId,
    required this.animeTitle,
    required this.sourceEpisodeNumber,
    required this.playEpisodeNumber,
    required this.updatedAtMs,
    this.episodeOverrides = const <int, DanmakuEpisodeSourceOverride>{},
  });

  static const int currentVersion = 1;

  static String bangumiSeriesKey(int bangumiId) => 'bangumi:$bangumiId';

  final int version;
  final String seriesKey;
  final String seriesTitle;
  final int animeId;
  final String animeTitle;
  final int sourceEpisodeNumber;
  final int playEpisodeNumber;
  final int updatedAtMs;
  final Map<int, DanmakuEpisodeSourceOverride> episodeOverrides;

  int get episodeOffset => sourceEpisodeNumber - playEpisodeNumber;

  int? get bangumiId {
    const prefix = 'bangumi:';
    if (!seriesKey.startsWith(prefix)) {
      return null;
    }
    return int.tryParse(seriesKey.substring(prefix.length));
  }

  int resolveSourceEpisode(int targetPlayEpisode) =>
      targetPlayEpisode + (sourceEpisodeNumber - playEpisodeNumber);

  DanmakuEpisodeSourceOverride? overrideForEpisode(int playEpisode) =>
      episodeOverrides[playEpisode];

  DanmakuSeriesSourceMemory copyWith({
    int? version,
    String? seriesKey,
    String? seriesTitle,
    int? animeId,
    String? animeTitle,
    int? sourceEpisodeNumber,
    int? playEpisodeNumber,
    int? updatedAtMs,
    Map<int, DanmakuEpisodeSourceOverride>? episodeOverrides,
  }) {
    return DanmakuSeriesSourceMemory(
      version: version ?? this.version,
      seriesKey: seriesKey ?? this.seriesKey,
      seriesTitle: seriesTitle ?? this.seriesTitle,
      animeId: animeId ?? this.animeId,
      animeTitle: animeTitle ?? this.animeTitle,
      sourceEpisodeNumber: sourceEpisodeNumber ?? this.sourceEpisodeNumber,
      playEpisodeNumber: playEpisodeNumber ?? this.playEpisodeNumber,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      episodeOverrides: episodeOverrides ?? this.episodeOverrides,
    );
  }

  DanmakuSeriesSourceMemory withEpisodeOverride(
    int playEpisode,
    DanmakuEpisodeSourceOverride override, {
    int maxOverridesPerSeries = 200,
  }) {
    if (playEpisode <= 0) {
      return this;
    }
    final next = Map<int, DanmakuEpisodeSourceOverride>.from(episodeOverrides);
    next[playEpisode] = override;

    if (maxOverridesPerSeries > 0 && next.length > maxOverridesPerSeries) {
      final removable = next.entries
          .where((entry) => entry.key != playEpisode)
          .toList()
        ..sort((a, b) {
          final byTime = a.value.updatedAtMs.compareTo(b.value.updatedAtMs);
          if (byTime != 0) {
            return byTime;
          }
          return a.key.compareTo(b.key);
        });
      final excess = next.length - maxOverridesPerSeries;
      for (var i = 0; i < excess && i < removable.length; i++) {
        next.remove(removable[i].key);
      }
    }

    return copyWith(
      episodeOverrides:
          Map<int, DanmakuEpisodeSourceOverride>.unmodifiable(next),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'version': version,
      'seriesKey': seriesKey,
      'seriesTitle': seriesTitle,
      'animeId': animeId,
      'animeTitle': animeTitle,
      'sourceEpisodeNumber': sourceEpisodeNumber,
      'playEpisodeNumber': playEpisodeNumber,
      'updatedAtMs': updatedAtMs,
      'episodeOverrides': <String, dynamic>{
        for (final entry in episodeOverrides.entries)
          entry.key.toString(): entry.value.toJson(),
      },
    };
  }

  String encode() => jsonEncode(toJson());

  static DanmakuSeriesSourceMemory? tryDecode(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return null;
    }
    try {
      return tryFromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  static DanmakuSeriesSourceMemory? tryFromJson(dynamic raw) {
    if (raw is! Map) {
      return null;
    }
    try {
      final rawVersion = raw['version'];
      final version =
          rawVersion == null ? currentVersion : _readInt(rawVersion);
      if (version == null || version <= 0) {
        return null;
      }

      final seriesKey = _readTrimmedString(raw['seriesKey']);
      final animeId = _readInt(raw['animeId']);
      final sourceEpisodeNumber = _readInt(raw['sourceEpisodeNumber']);
      final playEpisodeNumber = _readInt(raw['playEpisodeNumber']);
      if (seriesKey.isEmpty ||
          animeId == null ||
          animeId <= 0 ||
          sourceEpisodeNumber == null ||
          sourceEpisodeNumber <= 0 ||
          playEpisodeNumber == null ||
          playEpisodeNumber <= 0) {
        return null;
      }

      final updatedAtMs = _readInt(raw['updatedAtMs']) ?? 0;
      final overrides = <int, DanmakuEpisodeSourceOverride>{};
      final rawOverrides = raw['episodeOverrides'];
      if (rawOverrides is Map) {
        for (final entry in rawOverrides.entries) {
          final episodeKey = _readInt(entry.key);
          if (episodeKey == null || episodeKey <= 0) {
            continue;
          }
          final parsed = DanmakuEpisodeSourceOverride.tryFromJson(entry.value);
          if (parsed != null) {
            overrides[episodeKey] = parsed;
          }
        }
      }

      return DanmakuSeriesSourceMemory(
        version: version,
        seriesKey: seriesKey,
        seriesTitle: _readTrimmedString(raw['seriesTitle']),
        animeId: animeId,
        animeTitle: _readTrimmedString(raw['animeTitle']),
        sourceEpisodeNumber: sourceEpisodeNumber,
        playEpisodeNumber: playEpisodeNumber,
        updatedAtMs: updatedAtMs < 0 ? 0 : updatedAtMs,
        episodeOverrides:
            Map<int, DanmakuEpisodeSourceOverride>.unmodifiable(overrides),
      );
    } catch (_) {
      return null;
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is DanmakuSeriesSourceMemory &&
        other.version == version &&
        other.seriesKey == seriesKey &&
        other.seriesTitle == seriesTitle &&
        other.animeId == animeId &&
        other.animeTitle == animeTitle &&
        other.sourceEpisodeNumber == sourceEpisodeNumber &&
        other.playEpisodeNumber == playEpisodeNumber &&
        other.updatedAtMs == updatedAtMs &&
        mapEquals(other.episodeOverrides, episodeOverrides);
  }

  @override
  int get hashCode => Object.hash(
        version,
        seriesKey,
        seriesTitle,
        animeId,
        animeTitle,
        sourceEpisodeNumber,
        playEpisodeNumber,
        updatedAtMs,
        Object.hashAllUnordered(
          episodeOverrides.entries
              .map((entry) => Object.hash(entry.key, entry.value)),
        ),
      );

  @override
  String toString() {
    return 'DanmakuSeriesSourceMemory('
        'version: $version, '
        'seriesKey: $seriesKey, '
        'seriesTitle: $seriesTitle, '
        'animeId: $animeId, '
        'animeTitle: $animeTitle, '
        'sourceEpisodeNumber: $sourceEpisodeNumber, '
        'playEpisodeNumber: $playEpisodeNumber, '
        'updatedAtMs: $updatedAtMs, '
        'episodeOverrides: ${episodeOverrides.length})';
  }
}

String _readTrimmedString(Object? value) {
  if (value is String) {
    return value.trim();
  }
  return '';
}

int? _readInt(Object? value) {
  if (value is int) return value;
  if (value is num) {
    if (!value.isFinite) return null;
    return value.toInt();
  }
  if (value is String) return int.tryParse(value.trim());
  return null;
}
