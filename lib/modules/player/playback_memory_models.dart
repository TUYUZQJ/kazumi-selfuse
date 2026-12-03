import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// Identifies the current playback item (single video) and its enclosing
/// series/group (for series-level inheritance).
@immutable
class PlaybackMemoryContext {
  const PlaybackMemoryContext({
    required this.videoKey,
    this.seriesKey,
  });

  /// Unique key for this exact video (highest priority).
  final String videoKey;

  /// Optional key for the enclosing series/folder (second priority).
  final String? seriesKey;

  static String _shortHash(String input) {
    final digest = sha256.convert(utf8.encode(input)).toString();
    return digest.substring(0, 20);
  }

  static String _normalizeLocalSource(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return '';
    }
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('content://') ||
        lower.startsWith('http://') ||
        lower.startsWith('https://')) {
      return trimmed;
    }
    final normalized = p.normalize(trimmed);
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  /// Builds memory keys for a local file playback session.
  ///
  /// When a physical [filePath] is available, its parent directory is used as
  /// the series key so subsequent episodes in the same folder inherit track
  /// choices and subtitle font scale.
  factory PlaybackMemoryContext.forLocalFile({
    required String uri,
    String? filePath,
  }) {
    final cleanPath = _normalizeLocalSource(filePath ?? '');
    final cleanUri = _normalizeLocalSource(uri);
    final videoSeed = cleanPath.isNotEmpty ? cleanPath : cleanUri;
    final videoKey = 'video:local:${_shortHash(videoSeed)}';

    String? seriesKey;
    if (cleanPath.isNotEmpty && !cleanPath.startsWith('content://')) {
      final parentDir = p.dirname(cleanPath);
      if (parentDir.isNotEmpty && parentDir != '.' && parentDir != cleanPath) {
        seriesKey = 'series:local:${_shortHash(parentDir)}';
      }
    }

    return PlaybackMemoryContext(
      videoKey: videoKey,
      seriesKey: seriesKey,
    );
  }

  /// Builds memory keys for a Jellyfin item (movie or series episode).
  factory PlaybackMemoryContext.forJellyfin({
    required String itemId,
    String? seriesId,
    String? seriesTitle,
    bool isMovie = false,
  }) {
    final trimmedItemId = itemId.trim();
    final videoKey = 'video:jellyfin:$trimmedItemId';

    String? seriesKey;
    if (!isMovie) {
      final trimmedSeriesId = seriesId?.trim() ?? '';
      final trimmedTitle = seriesTitle?.trim() ?? '';
      if (trimmedSeriesId.isNotEmpty) {
        seriesKey = 'series:jellyfin:$trimmedSeriesId';
      } else if (trimmedTitle.isNotEmpty) {
        seriesKey = 'series:jellyfin_title:${_shortHash(trimmedTitle.toLowerCase())}';
      }
    }

    return PlaybackMemoryContext(
      videoKey: videoKey,
      seriesKey: seriesKey,
    );
  }

  /// Builds memory keys for an online or offline Bangumi episode.
  factory PlaybackMemoryContext.forBangumi({
    required int bangumiId,
    required int road,
    required int episode,
  }) {
    return PlaybackMemoryContext(
      videoKey: 'video:bangumi:$bangumiId:$road:$episode',
      seriesKey: 'series:bangumi:$bangumiId',
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PlaybackMemoryContext &&
        other.videoKey == videoKey &&
        other.seriesKey == seriesKey;
  }

  @override
  int get hashCode => Object.hash(videoKey, seriesKey);
}

@immutable
class SubtitleMemoryRecord {
  const SubtitleMemoryRecord({
    this.disabled,
    this.externalPath,
    this.externalTitle,
    this.externalStreamIndex,
    this.trackId,
    this.trackLanguage,
    this.trackTitle,
    this.trackCodec,
    this.delaySeconds,
    this.fontScale,
  });

  /// Explicitly remembers that the user turned subtitles off (`SubtitleTrack.no()`).
  final bool? disabled;

  /// Remembered local external subtitle path (token-free; HTTP URLs are not stored with credentials).
  final String? externalPath;

  /// Human-readable title of the external subtitle (used for cross-episode and Jellyfin matching).
  final String? externalTitle;

  /// Jellyfin MediaStream index for external subtitles, if applicable.
  final int? externalStreamIndex;

  final String? trackId;
  final String? trackLanguage;
  final String? trackTitle;
  final String? trackCodec;

  /// Subtitle sync delay in seconds (stored per-video only).
  final double? delaySeconds;

  /// Per-video / per-series font scale override (0.5..2.0).
  final double? fontScale;

  bool get hasTrackSelection =>
      disabled == true ||
      (externalPath != null && externalPath!.isNotEmpty) ||
      (externalTitle != null && externalTitle!.isNotEmpty) ||
      externalStreamIndex != null ||
      (trackId != null && trackId!.isNotEmpty) ||
      (trackLanguage != null && trackLanguage!.isNotEmpty) ||
      (trackTitle != null && trackTitle!.isNotEmpty);

  bool get isEmpty =>
      !hasTrackSelection && delaySeconds == null && fontScale == null;

  /// Creates a sanitized copy suitable for series-level inheritance:
  /// strips per-file [externalPath] and per-file [delaySeconds], keeping
  /// language/title/codec/disabled and [fontScale].
  SubtitleMemoryRecord forSeriesInheritance() {
    return SubtitleMemoryRecord(
      disabled: disabled,
      externalTitle: externalTitle,
      trackLanguage: trackLanguage,
      trackTitle: trackTitle,
      trackCodec: trackCodec,
      fontScale: fontScale,
    );
  }

  SubtitleMemoryRecord copyWith({
    bool? disabled,
    bool clearDisabled = false,
    String? externalPath,
    bool clearExternalPath = false,
    String? externalTitle,
    bool clearExternalTitle = false,
    int? externalStreamIndex,
    bool clearExternalStreamIndex = false,
    String? trackId,
    bool clearTrackId = false,
    String? trackLanguage,
    bool clearTrackLanguage = false,
    String? trackTitle,
    bool clearTrackTitle = false,
    String? trackCodec,
    bool clearTrackCodec = false,
    double? delaySeconds,
    bool clearDelaySeconds = false,
    double? fontScale,
    bool clearFontScale = false,
  }) {
    return SubtitleMemoryRecord(
      disabled: clearDisabled ? null : (disabled ?? this.disabled),
      externalPath: clearExternalPath ? null : (externalPath ?? this.externalPath),
      externalTitle:
          clearExternalTitle ? null : (externalTitle ?? this.externalTitle),
      externalStreamIndex: clearExternalStreamIndex
          ? null
          : (externalStreamIndex ?? this.externalStreamIndex),
      trackId: clearTrackId ? null : (trackId ?? this.trackId),
      trackLanguage:
          clearTrackLanguage ? null : (trackLanguage ?? this.trackLanguage),
      trackTitle: clearTrackTitle ? null : (trackTitle ?? this.trackTitle),
      trackCodec: clearTrackCodec ? null : (trackCodec ?? this.trackCodec),
      delaySeconds:
          clearDelaySeconds ? null : (delaySeconds ?? this.delaySeconds),
      fontScale: clearFontScale ? null : (fontScale ?? this.fontScale),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      if (disabled != null) 'disabled': disabled,
      if (externalPath != null && externalPath!.isNotEmpty)
        'externalPath': sanitizeExternalSubtitleRef(externalPath!),
      if (externalTitle != null && externalTitle!.isNotEmpty)
        'externalTitle': externalTitle,
      if (externalStreamIndex != null)
        'externalStreamIndex': externalStreamIndex,
      if (trackId != null && trackId!.isNotEmpty) 'trackId': trackId,
      if (trackLanguage != null && trackLanguage!.isNotEmpty)
        'trackLanguage': trackLanguage,
      if (trackTitle != null && trackTitle!.isNotEmpty)
        'trackTitle': trackTitle,
      if (trackCodec != null && trackCodec!.isNotEmpty)
        'trackCodec': trackCodec,
      if (delaySeconds != null) 'delaySeconds': delaySeconds,
      if (fontScale != null) 'fontScale': fontScale,
    };
  }

  factory SubtitleMemoryRecord.fromJson(Map<String, dynamic> json) {
    final rawExternalPath = _readNonEmptyString(json['externalPath']);
    final sanitizedExternalPath = rawExternalPath != null
        ? sanitizeExternalSubtitleRef(rawExternalPath)
        : null;
    return SubtitleMemoryRecord(
      disabled: json['disabled'] is bool ? json['disabled'] as bool : null,
      externalPath:
          (sanitizedExternalPath != null && sanitizedExternalPath.isNotEmpty)
              ? sanitizedExternalPath
              : null,
      externalTitle: _readNonEmptyString(json['externalTitle']),
      externalStreamIndex: _readNullableInt(json['externalStreamIndex']),
      trackId: _readNonEmptyString(json['trackId']),
      trackLanguage: _readNonEmptyString(json['trackLanguage']),
      trackTitle: _readNonEmptyString(json['trackTitle']),
      trackCodec: _readNonEmptyString(json['trackCodec']),
      delaySeconds: _readNullableDouble(json['delaySeconds']),
      fontScale: _readNullableDouble(json['fontScale']),
    );
  }

  static const Set<String> _sensitiveQueryKeys = <String>{
    'api_key',
    'apikey',
    'x-emby-token',
    'x-mediabrowser-token',
    'access_token',
    'accesstoken',
    'token',
  };

  static Uri _withoutQuery(Uri parsed) {
    final preserveRootSlash =
        parsed.hasAbsolutePath && parsed.pathSegments.isEmpty;
    return Uri(
      scheme: parsed.scheme,
      userInfo: parsed.userInfo.isEmpty ? null : parsed.userInfo,
      host: parsed.host,
      port: parsed.hasPort ? parsed.port : null,
      path: preserveRootSlash ? parsed.path : null,
      pathSegments: preserveRootSlash ? null : parsed.pathSegments,
      fragment: parsed.hasFragment ? parsed.fragment : null,
    );
  }

  /// Strips sensitive query tokens (e.g. Jellyfin `api_key`, `ApiKey`,
  /// `X-Emby-Token`, `access_token`, `token`) from HTTP(S) URLs while keeping
  /// the resource path and all other query parameters intact.
  static String sanitizeExternalSubtitleRef(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return '';
    }
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null ||
        (parsed.scheme != 'http' && parsed.scheme != 'https')) {
      return trimmed;
    }
    if (!parsed.hasQuery) {
      return trimmed;
    }
    try {
      final allParams = parsed.queryParametersAll;
      final filteredQuery = Map<String, List<String>>.from(allParams)
        ..removeWhere(
          (key, _) => _sensitiveQueryKeys.contains(key.toLowerCase()),
        );
      if (filteredQuery.length == allParams.length) {
        return trimmed;
      }
      if (filteredQuery.isEmpty) {
        return _withoutQuery(parsed).toString();
      }
      return parsed.replace(queryParameters: filteredQuery).toString();
    } on FormatException {
      final keptPairs = <String>[];
      var removedAny = false;
      for (final part in parsed.query.split('&')) {
        if (part.isEmpty) continue;
        final eq = part.indexOf('=');
        final rawKey = eq >= 0 ? part.substring(0, eq) : part;
        String key;
        try {
          key = Uri.decodeQueryComponent(rawKey);
        } catch (_) {
          key = rawKey;
        }
        if (_sensitiveQueryKeys.contains(key.toLowerCase())) {
          removedAny = true;
        } else {
          keptPairs.add(part);
        }
      }
      if (!removedAny) {
        return trimmed;
      }
      if (keptPairs.isEmpty) {
        return _withoutQuery(parsed).toString();
      }
      return parsed.replace(query: keptPairs.join('&')).toString();
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is SubtitleMemoryRecord &&
        other.disabled == disabled &&
        other.externalPath == externalPath &&
        other.externalTitle == externalTitle &&
        other.externalStreamIndex == externalStreamIndex &&
        other.trackId == trackId &&
        other.trackLanguage == trackLanguage &&
        other.trackTitle == trackTitle &&
        other.trackCodec == trackCodec &&
        other.delaySeconds == delaySeconds &&
        other.fontScale == fontScale;
  }

  @override
  int get hashCode => Object.hash(
        disabled,
        externalPath,
        externalTitle,
        externalStreamIndex,
        trackId,
        trackLanguage,
        trackTitle,
        trackCodec,
        delaySeconds,
        fontScale,
      );
}

@immutable
class AudioMemoryRecord {
  const AudioMemoryRecord({
    this.disabled = false,
    this.trackId,
    this.trackLanguage,
    this.trackTitle,
    this.trackCodec,
    this.jellyfinStreamIndex,
  });

  final bool disabled;
  final String? trackId;
  final String? trackLanguage;
  final String? trackTitle;
  final String? trackCodec;
  final int? jellyfinStreamIndex;

  bool get isEmpty =>
      !disabled &&
      (trackId == null || trackId!.isEmpty) &&
      (trackLanguage == null || trackLanguage!.isEmpty) &&
      (trackTitle == null || trackTitle!.isEmpty) &&
      jellyfinStreamIndex == null;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      if (disabled) 'disabled': true,
      if (trackId != null && trackId!.isNotEmpty) 'trackId': trackId,
      if (trackLanguage != null && trackLanguage!.isNotEmpty)
        'trackLanguage': trackLanguage,
      if (trackTitle != null && trackTitle!.isNotEmpty)
        'trackTitle': trackTitle,
      if (trackCodec != null && trackCodec!.isNotEmpty)
        'trackCodec': trackCodec,
      if (jellyfinStreamIndex != null)
        'jellyfinStreamIndex': jellyfinStreamIndex,
    };
  }

  factory AudioMemoryRecord.fromJson(Map<String, dynamic> json) {
    return AudioMemoryRecord(
      disabled: json['disabled'] == true,
      trackId: _readNonEmptyString(json['trackId']),
      trackLanguage: _readNonEmptyString(json['trackLanguage']),
      trackTitle: _readNonEmptyString(json['trackTitle']),
      trackCodec: _readNonEmptyString(json['trackCodec']),
      jellyfinStreamIndex: _readNullableInt(json['jellyfinStreamIndex']),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AudioMemoryRecord &&
        other.disabled == disabled &&
        other.trackId == trackId &&
        other.trackLanguage == trackLanguage &&
        other.trackTitle == trackTitle &&
        other.trackCodec == trackCodec &&
        other.jellyfinStreamIndex == jellyfinStreamIndex;
  }

  @override
  int get hashCode => Object.hash(
        disabled,
        trackId,
        trackLanguage,
        trackTitle,
        trackCodec,
        jellyfinStreamIndex,
      );
}

@immutable
class PlaybackMemoryRecord {
  const PlaybackMemoryRecord({
    this.version = currentSchemaVersion,
    required this.updatedAtMs,
    this.subtitle,
    this.audio,
  });

  static const int currentSchemaVersion = 1;

  final int version;
  final int updatedAtMs;
  final SubtitleMemoryRecord? subtitle;
  final AudioMemoryRecord? audio;

  bool get isEmpty =>
      (subtitle == null || subtitle!.isEmpty) &&
      (audio == null || audio!.isEmpty);

  PlaybackMemoryRecord copyWith({
    int? updatedAtMs,
    SubtitleMemoryRecord? subtitle,
    bool clearSubtitle = false,
    AudioMemoryRecord? audio,
    bool clearAudio = false,
  }) {
    return PlaybackMemoryRecord(
      version: version,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      subtitle: clearSubtitle ? null : (subtitle ?? this.subtitle),
      audio: clearAudio ? null : (audio ?? this.audio),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'version': version,
      'updatedAtMs': updatedAtMs,
      if (subtitle != null && !subtitle!.isEmpty)
        'subtitle': subtitle!.toJson(),
      if (audio != null && !audio!.isEmpty) 'audio': audio!.toJson(),
    };
  }

  String encode() => jsonEncode(toJson());

  static PlaybackMemoryRecord? tryDecode(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return null;
      }
      final map = decoded.map((k, v) => MapEntry(k.toString(), v));
      final rawSub = map['subtitle'];
      final rawAudio = map['audio'];
      return PlaybackMemoryRecord(
        version: _readNullableInt(map['version']) ?? currentSchemaVersion,
        updatedAtMs: _readNullableInt(map['updatedAtMs']) ?? 0,
        subtitle: rawSub is Map
            ? SubtitleMemoryRecord.fromJson(
                rawSub.map((k, v) => MapEntry(k.toString(), v)),
              )
            : null,
        audio: rawAudio is Map
            ? AudioMemoryRecord.fromJson(
                rawAudio.map((k, v) => MapEntry(k.toString(), v)),
              )
            : null,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Resolved playback memory combining single-video and series records
/// with priority: single video > series > global default.
@immutable
class ResolvedPlaybackMemory {
  const ResolvedPlaybackMemory({
    this.videoRecord,
    this.seriesRecord,
  });

  final PlaybackMemoryRecord? videoRecord;
  final PlaybackMemoryRecord? seriesRecord;

  SubtitleMemoryRecord? get videoSubtitle => videoRecord?.subtitle;
  SubtitleMemoryRecord? get seriesSubtitle => seriesRecord?.subtitle;

  AudioMemoryRecord? get videoAudio => videoRecord?.audio;
  AudioMemoryRecord? get seriesAudio => seriesRecord?.audio;

  /// Effective fontScale override (video > series > null -> global default).
  double? get effectiveFontScale =>
      videoSubtitle?.fontScale ?? seriesSubtitle?.fontScale;

  /// Subtitle delay is strictly per-video (not inherited from other episodes).
  double get effectiveDelaySeconds => videoSubtitle?.delaySeconds ?? 0.0;

  bool get hasFontScaleOverride => effectiveFontScale != null;

  bool get hasAudioMemory =>
      (videoAudio != null && !videoAudio!.isEmpty) ||
      (seriesAudio != null && !seriesAudio!.isEmpty);
}

String? _readNonEmptyString(Object? value) {
  if (value is String) {
    final trimmed = value.trim();
    return trimmed.isNotEmpty ? trimmed : null;
  }
  return null;
}

int? _readNullableInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

double? _readNullableDouble(Object? value) {
  if (value is double) return value;
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value.trim());
  return null;
}
