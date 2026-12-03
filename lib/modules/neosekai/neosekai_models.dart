import 'package:flutter/foundation.dart';

/// Default NeoSekai public API base URL.
const String kNeoSekaiDefaultBaseUrl = 'https://api.neosek.ai/api/v1';

/// Default User-Agent header accepted by the NeoSekai API.
const String kNeoSekaiUserAgent = 'NeoSekai/1.8.1';

/// Content types supported by NeoSekai.
enum NeoSekaiContentType {
  manga(apiValue: 'manga', label: '漫画'),
  novel(apiValue: 'novel', label: '小说'),
  asmr(apiValue: 'asmr', label: '音声'),
  unknown(apiValue: '', label: '其他');

  const NeoSekaiContentType({
    required this.apiValue,
    required this.label,
  });

  final String apiValue;
  final String label;

  static NeoSekaiContentType fromApi(String? raw) {
    final normalized = raw?.trim().toLowerCase() ?? '';
    switch (normalized) {
      case 'manga':
        return NeoSekaiContentType.manga;
      case 'novel':
        return NeoSekaiContentType.novel;
      case 'asmr':
        return NeoSekaiContentType.asmr;
      default:
        return NeoSekaiContentType.unknown;
    }
  }
}

/// Media item kinds inside a NeoSekai unit.
enum NeoSekaiItemKind {
  image,
  text,
  audio,
  video,
  unknown;

  static NeoSekaiItemKind fromApi(String? raw) {
    final normalized = raw?.trim().toLowerCase() ?? '';
    switch (normalized) {
      case 'image':
        return NeoSekaiItemKind.image;
      case 'text':
        return NeoSekaiItemKind.text;
      case 'audio':
        return NeoSekaiItemKind.audio;
      case 'video':
        return NeoSekaiItemKind.video;
      default:
        return NeoSekaiItemKind.unknown;
    }
  }
}

/// Preferred image resolution tier on NeoSekai.
enum NeoSekaiImageStyle {
  thumb,
  medium,
  large,
  original,
}

/// Visual reading theme presets for the NeoSekai novel reader.
enum NeoSekaiNovelTheme {
  system(storageValue: 'system', label: '跟随系统'),
  sepia(storageValue: 'sepia', label: '护眼米黄'),
  green(storageValue: 'green', label: '护眼浅绿'),
  dark(storageValue: 'dark', label: '夜间深色');

  const NeoSekaiNovelTheme({
    required this.storageValue,
    required this.label,
  });

  final String storageValue;
  final String label;

  static NeoSekaiNovelTheme fromStorage(String? raw) {
    final normalized = raw?.trim().toLowerCase() ?? '';
    for (final value in NeoSekaiNovelTheme.values) {
      if (value.storageValue == normalized || value.name == normalized) {
        return value;
      }
    }
    return NeoSekaiNovelTheme.sepia;
  }
}

/// Converts a NeoSekai language code (e.g. `zh`, `ja`, `en`, `ko`) into a
/// human-readable Chinese display label.
String neoSekaiLanguageLabel(String? code) {
  final normalized = code?.trim().toLowerCase() ?? '';
  if (normalized.isEmpty) {
    return '';
  }
  if (normalized == 'zh' || normalized.startsWith('zh-') || normalized.startsWith('zh_')) {
    return '中文';
  }
  if (normalized == 'ja' || normalized == 'jp' || normalized.startsWith('ja-')) {
    return '日语';
  }
  if (normalized == 'en' || normalized.startsWith('en-')) {
    return '英语';
  }
  if (normalized == 'ko' || normalized == 'kr' || normalized.startsWith('ko-')) {
    return '韩语';
  }
  if (normalized == 'other') {
    return '其他';
  }
  return code!.trim();
}

/// Formats a duration in seconds as `H:MM:SS` or `MM:SS`.
String formatNeoSekaiDuration(double? seconds) {
  if (seconds == null || !seconds.isFinite || seconds <= 0) {
    return '';
  }
  final totalSeconds = seconds.round();
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final secs = totalSeconds % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = secs.toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:$mm:$ss';
  }
  return '$mm:$ss';
}

/// Formats a byte count into a compact human-readable size string.
String formatNeoSekaiSizeBytes(int? bytes) {
  if (bytes == null || bytes <= 0) {
    return '';
  }
  const kb = 1024.0;
  const mb = kb * 1024.0;
  const gb = mb * 1024.0;
  if (bytes >= gb) {
    return '${(bytes / gb).toStringAsFixed(2)} GB';
  }
  if (bytes >= mb) {
    return '${(bytes / mb).toStringAsFixed(1)} MB';
  }
  if (bytes >= kb) {
    return '${(bytes / kb).toStringAsFixed(1)} KB';
  }
  return '$bytes B';
}

// ---------------------------------------------------------------------------
// Media & URL models
// ---------------------------------------------------------------------------

/// Signed media file reference with primary URL, ordered fallback mirrors, and
/// optional expiration timestamp.
@immutable
class NeoSekaiMediaFile {
  const NeoSekaiMediaFile({
    required this.url,
    this.fallbacks = const <String>[],
    this.expiresAt,
  });

  factory NeoSekaiMediaFile.fromJson(Map<String, dynamic> json) {
    final url = _asNonNullString(json['url']).trim();
    final fallbacks = _asStringList(json['fallbacks']);
    final expiresAt = _asDateTime(json['expires_at']);
    return NeoSekaiMediaFile(
      url: url,
      fallbacks: List<String>.unmodifiable(fallbacks),
      expiresAt: expiresAt,
    );
  }

  final String url;
  final List<String> fallbacks;
  final DateTime? expiresAt;

  /// Non-empty deduplicated list of candidate URLs in priority order:
  /// `[url, ...fallbacks]`.
  List<String> get candidateUrls {
    final seen = <String>{};
    final result = <String>[];
    void addIfValid(String raw) {
      final trimmed = raw.trim();
      if (trimmed.isNotEmpty && seen.add(trimmed)) {
        result.add(trimmed);
      }
    }

    addIfValid(url);
    for (final fallback in fallbacks) {
      addIfValid(fallback);
    }
    return List<String>.unmodifiable(result);
  }

  /// Returns `true` when [expiresAt] is set and `(now ?? DateTime.now()) + leeway`
  /// is at or after [expiresAt].
  bool isExpired({
    DateTime? now,
    Duration leeway = const Duration(seconds: 60),
  }) {
    final expiry = expiresAt;
    if (expiry == null) {
      return false;
    }
    final checkTime = (now ?? DateTime.now()).add(leeway);
    return checkTime.isAfter(expiry) || checkTime.isAtSameMomentAs(expiry);
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is NeoSekaiMediaFile &&
            other.url == url &&
            listEquals(other.fallbacks, fallbacks) &&
            other.expiresAt == expiresAt);
  }

  @override
  int get hashCode => Object.hash(url, Object.hashAll(fallbacks), expiresAt);

  @override
  String toString() =>
      'NeoSekaiMediaFile(url: $url, fallbacks: ${fallbacks.length}, expiresAt: $expiresAt)';
}

/// Single resolution variant of a NeoSekai image (`thumb`, `medium`, `large`,
/// or `original`).
@immutable
class NeoSekaiImageStyleVariant {
  const NeoSekaiImageStyleVariant({
    required this.name,
    this.width,
    this.height,
    required this.file,
  });

  factory NeoSekaiImageStyleVariant.fromJson(
    Map<String, dynamic> json, {
    String defaultName = '',
  }) {
    final fileMap = _asMap(json['file']) ?? json;
    return NeoSekaiImageStyleVariant(
      name: _asNonNullString(json['name'], defaultName).trim(),
      width: _asInt(json['width']),
      height: _asInt(json['height']),
      file: NeoSekaiMediaFile.fromJson(fileMap),
    );
  }

  final String name;
  final int? width;
  final int? height;
  final NeoSekaiMediaFile file;

  double? get aspectRatio {
    final w = width;
    final h = height;
    if (w != null && h != null && w > 0 && h > 0) {
      return w / h;
    }
    return null;
  }
}

/// Dominant color / blurhash placeholder metadata for an image.
@immutable
class NeoSekaiImagePlaceholder {
  const NeoSekaiImagePlaceholder({
    this.color,
    this.blurhash,
  });

  factory NeoSekaiImagePlaceholder.fromJson(Map<String, dynamic> json) {
    return NeoSekaiImagePlaceholder(
      color: _asNullableNonEmptyString(json['color']),
      blurhash: _asNullableNonEmptyString(json['blurhash']),
    );
  }

  final String? color;
  final String? blurhash;
}

/// Multi-resolution image metadata returned for covers, manga pages, and
/// illustrations.
@immutable
class NeoSekaiImageMedia {
  const NeoSekaiImageMedia({
    required this.uid,
    this.width,
    this.height,
    this.placeholder,
    this.styles = const <NeoSekaiImageStyleVariant>[],
    this.original,
    this.preview = false,
    this.restricted,
  });

  factory NeoSekaiImageMedia.fromJson(Map<String, dynamic> json) {
    final styles = <NeoSekaiImageStyleVariant>[];
    for (final entry in _asList(json['styles'])) {
      final map = _asMap(entry);
      if (map != null) {
        styles.add(NeoSekaiImageStyleVariant.fromJson(map));
      }
    }
    final originalMap = _asMap(json['original']);
    final placeholderMap = _asMap(json['placeholder']);
    return NeoSekaiImageMedia(
      uid: _asNonNullString(json['uid']),
      width: _asInt(json['width']),
      height: _asInt(json['height']),
      placeholder: placeholderMap == null
          ? null
          : NeoSekaiImagePlaceholder.fromJson(placeholderMap),
      styles: List<NeoSekaiImageStyleVariant>.unmodifiable(styles),
      original: originalMap == null
          ? null
          : NeoSekaiImageStyleVariant.fromJson(
              originalMap,
              defaultName: 'original',
            ),
      preview: _asBool(json['preview']),
      restricted: _asNullableNonEmptyString(json['restricted']),
    );
  }

  final String uid;
  final int? width;
  final int? height;
  final NeoSekaiImagePlaceholder? placeholder;
  final List<NeoSekaiImageStyleVariant> styles;
  final NeoSekaiImageStyleVariant? original;
  final bool preview;
  final String? restricted;

  NeoSekaiImageStyleVariant? _findStyle(String styleName) {
    final target = styleName.toLowerCase();
    for (final variant in styles) {
      if (variant.name.toLowerCase() == target &&
          variant.file.candidateUrls.isNotEmpty) {
        return variant;
      }
    }
    return null;
  }

  NeoSekaiImageStyleVariant? get _validOriginal {
    final orig = original;
    if (orig != null && orig.file.candidateUrls.isNotEmpty) {
      return orig;
    }
    return null;
  }

  /// Selects the best matching [NeoSekaiImageStyleVariant] for [preferred].
  ///
  /// Tier priority:
  /// - [NeoSekaiImageStyle.thumb]: `thumb -> medium -> large -> original`
  /// - [NeoSekaiImageStyle.medium]: `medium -> large -> thumb -> original`
  /// - [NeoSekaiImageStyle.large]: `large -> medium -> original -> thumb`
  /// - [NeoSekaiImageStyle.original]: `original -> large -> medium -> thumb`
  NeoSekaiImageStyleVariant? selectVariant(NeoSekaiImageStyle preferred) {
    NeoSekaiImageStyleVariant? pickStyles(List<String> order) {
      for (final name in order) {
        final found = _findStyle(name);
        if (found != null) {
          return found;
        }
      }
      return null;
    }

    NeoSekaiImageStyleVariant? selected;
    switch (preferred) {
      case NeoSekaiImageStyle.thumb:
        selected = pickStyles(const <String>['thumb', 'medium', 'large']) ??
            _validOriginal;
      case NeoSekaiImageStyle.medium:
        selected = pickStyles(const <String>['medium', 'large', 'thumb']) ??
            _validOriginal;
      case NeoSekaiImageStyle.large:
        selected = pickStyles(const <String>['large', 'medium']) ??
            _validOriginal ??
            _findStyle('thumb');
      case NeoSekaiImageStyle.original:
        selected = _validOriginal ??
            pickStyles(const <String>['large', 'medium', 'thumb']);
    }

    if (selected != null) {
      return selected;
    }
    for (final variant in styles) {
      if (variant.file.candidateUrls.isNotEmpty) {
        return variant;
      }
    }
    return _validOriginal;
  }

  /// Selects the [NeoSekaiMediaFile] for [preferred].
  NeoSekaiMediaFile? selectFile(NeoSekaiImageStyle preferred) =>
      selectVariant(preferred)?.file;

  /// Returns candidate URLs for the selected [preferred] style tier.
  List<String> candidateUrlsFor(NeoSekaiImageStyle preferred) =>
      selectFile(preferred)?.candidateUrls ?? const <String>[];

  /// Returns `true` if the selected [preferred] style file is expired.
  bool isExpiredFor(
    NeoSekaiImageStyle preferred, {
    DateTime? now,
    Duration leeway = const Duration(seconds: 60),
  }) =>
      selectFile(preferred)?.isExpired(now: now, leeway: leeway) ?? false;

  /// Returns the image aspect ratio (`width / height`) from the selected
  /// variant or top-level image dimensions.
  double? aspectRatioFor(NeoSekaiImageStyle preferred) {
    final variantRatio = selectVariant(preferred)?.aspectRatio;
    if (variantRatio != null) {
      return variantRatio;
    }
    final w = width;
    final h = height;
    if (w != null && h != null && w > 0 && h > 0) {
      return w / h;
    }
    return null;
  }
}

/// Ordered stream candidate for audio/video playback with fallback mirrors.
@immutable
class NeoSekaiStreamCandidate {
  const NeoSekaiStreamCandidate({
    required this.url,
    required this.isHls,
    this.expiresAt,
  });

  final String url;
  final bool isHls;
  final DateTime? expiresAt;

  bool isExpired({
    DateTime? now,
    Duration leeway = const Duration(seconds: 60),
  }) {
    final expiry = expiresAt;
    if (expiry == null) {
      return false;
    }
    final checkTime = (now ?? DateTime.now()).add(leeway);
    return checkTime.isAfter(expiry) || checkTime.isAtSameMomentAs(expiry);
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is NeoSekaiStreamCandidate &&
            other.url == url &&
            other.isHls == isHls &&
            other.expiresAt == expiresAt);
  }

  @override
  int get hashCode => Object.hash(url, isHls, expiresAt);

  @override
  String toString() =>
      'NeoSekaiStreamCandidate(url: $url, isHls: $isHls, expiresAt: $expiresAt)';
}

/// Subtitle track attached to an audio or video item.
@immutable
class NeoSekaiSubtitleTrack {
  const NeoSekaiSubtitleTrack({
    required this.id,
    this.language,
    required this.label,
    this.isDefault = false,
    this.offsetMs = 0,
    this.vtt,
    this.ass,
    this.pgs,
  });

  factory NeoSekaiSubtitleTrack.fromJson(Map<String, dynamic> json) {
    return NeoSekaiSubtitleTrack(
      id: _asNonNullString(json['id']),
      language: _asNullableNonEmptyString(json['language']),
      label: _asNonNullString(json['label']),
      isDefault: _asBool(json['default']),
      offsetMs: _asInt(json['offset_ms']) ?? 0,
      vtt: _parseMediaFile(json['vtt']),
      ass: _parseMediaFile(json['ass']),
      pgs: _parseMediaFile(json['pgs']),
    );
  }

  final String id;
  final String? language;
  final String label;
  final bool isDefault;
  final int offsetMs;
  final NeoSekaiMediaFile? vtt;
  final NeoSekaiMediaFile? ass;
  final NeoSekaiMediaFile? pgs;

  NeoSekaiMediaFile? get preferredFile => vtt ?? ass;

  List<String> get vttCandidateUrls =>
      vtt?.candidateUrls ?? const <String>[];

  String get displayLabel {
    if (label.trim().isNotEmpty) {
      return label.trim();
    }
    if (language != null && language!.trim().isNotEmpty) {
      return language!.trim();
    }
    if (id.trim().isNotEmpty) {
      return id.trim();
    }
    return '字幕';
  }
}

/// Audio media payload for ASMR / music tracks.
@immutable
class NeoSekaiAudioMedia {
  const NeoSekaiAudioMedia({
    required this.uid,
    this.status,
    this.duration,
    this.container,
    this.m4a,
    this.hls,
    this.peaks,
    this.cover,
    this.subtitles = const <NeoSekaiSubtitleTrack>[],
    this.preview = false,
    this.restricted,
    this.sourceKept = false,
    this.stream,
  });

  factory NeoSekaiAudioMedia.fromJson(Map<String, dynamic> json) {
    final coverMap = _asMap(json['cover']);
    return NeoSekaiAudioMedia(
      uid: _asNonNullString(json['uid']),
      status: _asNullableNonEmptyString(json['status']),
      duration: _asDouble(json['duration']),
      container: _asNullableNonEmptyString(json['container']),
      m4a: _parseMediaFile(json['m4a']),
      hls: _parseMediaFile(json['hls']),
      peaks: _parseMediaFile(json['peaks']),
      cover: coverMap == null ? null : NeoSekaiImageMedia.fromJson(coverMap),
      subtitles: _parseSubtitles(json['subtitles']),
      preview: _asBool(json['preview']),
      restricted: _asNullableNonEmptyString(json['restricted']),
      sourceKept: _asBool(json['source_kept']),
      stream: _asNullableNonEmptyString(json['stream']),
    );
  }

  final String uid;
  final String? status;
  final double? duration;
  final String? container;
  final NeoSekaiMediaFile? m4a;
  final NeoSekaiMediaFile? hls;
  final NeoSekaiMediaFile? peaks;
  final NeoSekaiImageMedia? cover;
  final List<NeoSekaiSubtitleTrack> subtitles;
  final bool preview;
  final String? restricted;
  final bool sourceKept;
  final String? stream;

  /// Builds ordered playback stream candidates: HLS candidates first (with
  /// `isHls: true`), followed by M4A candidates (`isHls: false`), deduplicated
  /// by URL.
  List<NeoSekaiStreamCandidate> buildPlaybackCandidates() {
    final seen = <String>{};
    final result = <NeoSekaiStreamCandidate>[];
    void addFile(NeoSekaiMediaFile? file, {required bool isHls}) {
      if (file == null) {
        return;
      }
      for (final candidateUrl in file.candidateUrls) {
        if (seen.add(candidateUrl)) {
          result.add(
            NeoSekaiStreamCandidate(
              url: candidateUrl,
              isHls: isHls,
              expiresAt: file.expiresAt,
            ),
          );
        }
      }
    }

    addFile(hls, isHls: true);
    addFile(m4a, isHls: false);
    return List<NeoSekaiStreamCandidate>.unmodifiable(result);
  }

  bool get prefersHls => hls != null && hls!.candidateUrls.isNotEmpty;

  bool isExpired({
    DateTime? now,
    Duration leeway = const Duration(seconds: 60),
  }) {
    final primary = prefersHls ? hls : m4a;
    return primary?.isExpired(now: now, leeway: leeway) ?? false;
  }

  /// Subtitles sorted with `isDefault == true` first, then Chinese labels,
  /// preserving original relative order within each tier.
  List<NeoSekaiSubtitleTrack> get orderedSubtitles =>
      _orderSubtitles(subtitles);
}

/// Video media payload for video-enabled ASMR items.
@immutable
class NeoSekaiVideoMedia {
  const NeoSekaiVideoMedia({
    required this.uid,
    this.status,
    this.duration,
    this.width,
    this.height,
    this.container,
    this.hls,
    this.mp4,
    this.file,
    this.cover,
    this.subtitles = const <NeoSekaiSubtitleTrack>[],
    this.preview = false,
    this.restricted,
    this.stream,
  });

  factory NeoSekaiVideoMedia.fromJson(Map<String, dynamic> json) {
    final coverRaw = json['cover'] ?? json['poster'];
    NeoSekaiImageMedia? cover;
    final coverMap = _asMap(coverRaw);
    if (coverMap != null) {
      cover = NeoSekaiImageMedia.fromJson(coverMap);
    } else if (coverRaw is String && coverRaw.trim().isNotEmpty) {
      final url = coverRaw.trim();
      cover = NeoSekaiImageMedia(
        uid: '',
        original: NeoSekaiImageStyleVariant(
          name: 'original',
          file: NeoSekaiMediaFile(url: url),
        ),
      );
    }
    return NeoSekaiVideoMedia(
      uid: _asNonNullString(json['uid']),
      status: _asNullableNonEmptyString(json['status']),
      duration: _asDouble(json['duration']),
      width: _asInt(json['width']),
      height: _asInt(json['height']),
      container: _asNullableNonEmptyString(json['container']),
      hls: _parseMediaFile(json['hls']),
      mp4: _parseMediaFile(json['mp4']),
      file: _parseMediaFile(json['file']),
      cover: cover,
      subtitles: _parseSubtitles(json['subtitles']),
      preview: _asBool(json['preview']),
      restricted: _asNullableNonEmptyString(json['restricted']),
      stream: _asNullableNonEmptyString(json['stream']),
    );
  }

  final String uid;
  final String? status;
  final double? duration;
  final int? width;
  final int? height;
  final String? container;
  final NeoSekaiMediaFile? hls;
  final NeoSekaiMediaFile? mp4;
  final NeoSekaiMediaFile? file;
  final NeoSekaiImageMedia? cover;
  final List<NeoSekaiSubtitleTrack> subtitles;
  final bool preview;
  final String? restricted;
  final String? stream;

  /// Builds ordered playback stream candidates: HLS first (`isHls: true`),
  /// then MP4 (`isHls: false`), then direct `file` (`isHls: false`),
  /// deduplicated by URL.
  List<NeoSekaiStreamCandidate> buildPlaybackCandidates() {
    final seen = <String>{};
    final result = <NeoSekaiStreamCandidate>[];
    void addFile(NeoSekaiMediaFile? mediaFile, {required bool isHls}) {
      if (mediaFile == null) {
        return;
      }
      for (final candidateUrl in mediaFile.candidateUrls) {
        if (seen.add(candidateUrl)) {
          result.add(
            NeoSekaiStreamCandidate(
              url: candidateUrl,
              isHls: isHls,
              expiresAt: mediaFile.expiresAt,
            ),
          );
        }
      }
    }

    addFile(hls, isHls: true);
    addFile(mp4, isHls: false);
    addFile(file, isHls: false);
    return List<NeoSekaiStreamCandidate>.unmodifiable(result);
  }

  bool get prefersHls => hls != null && hls!.candidateUrls.isNotEmpty;

  bool isExpired({
    DateTime? now,
    Duration leeway = const Duration(seconds: 60),
  }) {
    NeoSekaiMediaFile? primary;
    if (hls != null && hls!.candidateUrls.isNotEmpty) {
      primary = hls;
    } else if (mp4 != null && mp4!.candidateUrls.isNotEmpty) {
      primary = mp4;
    } else if (file != null && file!.candidateUrls.isNotEmpty) {
      primary = file;
    }
    return primary?.isExpired(now: now, leeway: leeway) ?? false;
  }

  /// Subtitles sorted with `isDefault == true` first, then Chinese labels,
  /// preserving original relative order within each tier.
  List<NeoSekaiSubtitleTrack> get orderedSubtitles =>
      _orderSubtitles(subtitles);
}

/// Resilient text payload for novel items, supporting inline strings, structured
/// JSON (`content` / `body` / `text` / `markdown` / `html` / `paragraphs`), and
/// remote text files (`file` or direct `url` + `fallbacks`).
@immutable
class NeoSekaiTextMedia {
  const NeoSekaiTextMedia({
    this.content,
    this.file,
    this.wordCount,
    this.format,
    this.title,
  });

  factory NeoSekaiTextMedia.fromJson(Map<String, dynamic> json) {
    final format = _asNullableNonEmptyString(json['format']);
    final title = _asNullableNonEmptyString(json['title']);
    final wordCount = _asInt(json['word_count'] ?? json['wordCount']);

    String? rawInline;
    var isHtmlSource = format?.toLowerCase() == 'html';

    final directKeys = const <String>['content', 'body', 'text', 'markdown'];
    for (final key in directKeys) {
      final value = json[key];
      if (value is String && value.isNotEmpty) {
        rawInline = value;
        break;
      }
    }

    if (rawInline == null && json['paragraphs'] is List) {
      final paragraphs = <String>[];
      for (final entry in json['paragraphs'] as List<dynamic>) {
        if (entry is String) {
          paragraphs.add(entry);
        } else if (entry is Map) {
          final map = _asMap(entry);
          final text = _asNullableNonEmptyString(
            map?['text'] ?? map?['content'] ?? map?['body'],
          );
          if (text != null) {
            paragraphs.add(text);
          }
        }
      }
      if (paragraphs.isNotEmpty) {
        rawInline = paragraphs.join('\n\n');
      }
    }

    if (rawInline == null) {
      final htmlValue = json['html'];
      if (htmlValue is String && htmlValue.isNotEmpty) {
        rawInline = htmlValue;
        isHtmlSource = true;
      }
    }

    final content = rawInline == null
        ? null
        : (isHtmlSource ? _stripSimpleHtml(rawInline) : rawInline);

    final file = _parseMediaFile(json['file']) ??
        _parseMediaFile(json['txt']) ??
        _parseDirectUrlMediaFile(json);

    return NeoSekaiTextMedia(
      content: content,
      file: file,
      wordCount: wordCount,
      format: format,
      title: title,
    );
  }

  /// Parses `item['text']`, accepting either a plain [String] or a JSON [Map].
  static NeoSekaiTextMedia? fromDynamic(dynamic raw) {
    if (raw == null) {
      return null;
    }
    if (raw is String) {
      return NeoSekaiTextMedia(content: raw);
    }
    final map = _asMap(raw);
    if (map != null) {
      return NeoSekaiTextMedia.fromJson(map);
    }
    return null;
  }

  final String? content;
  final NeoSekaiMediaFile? file;
  final int? wordCount;
  final String? format;
  final String? title;

  bool get hasInlineContent => content != null && content!.trim().isNotEmpty;

  bool get hasRemoteFile => file != null && file!.candidateUrls.isNotEmpty;
}

// ---------------------------------------------------------------------------
// Work, Unit, Item, Search, and Facet models
// ---------------------------------------------------------------------------

/// Work category descriptor (e.g. `music`, `light_novel`, `doujin_voice`).
@immutable
class NeoSekaiCategory {
  const NeoSekaiCategory({
    required this.id,
    required this.code,
    required this.name,
  });

  factory NeoSekaiCategory.fromJson(Map<String, dynamic> json) {
    return NeoSekaiCategory(
      id: _asInt(json['id']) ?? 0,
      code: _asNonNullString(json['code']),
      name: _asNonNullString(json['name']),
    );
  }

  final int id;
  final String code;
  final String name;
}

/// Creator (author, circle, voice actor, etc.) attached to a work.
@immutable
class NeoSekaiCreator {
  const NeoSekaiCreator({
    required this.id,
    required this.name,
    this.roles = const <String>[],
  });

  factory NeoSekaiCreator.fromJson(Map<String, dynamic> json) {
    return NeoSekaiCreator(
      id: _asInt(json['id']) ?? 0,
      name: _asNonNullString(json['name']),
      roles: List<String>.unmodifiable(_asStringList(json['roles'])),
    );
  }

  final int id;
  final String name;
  final List<String> roles;
}

/// Highlight tag returned in work list cards and detail responses.
@immutable
class NeoSekaiTagHighlight {
  const NeoSekaiTagHighlight({
    required this.id,
    required this.namespace,
    required this.name,
  });

  factory NeoSekaiTagHighlight.fromJson(Map<String, dynamic> json) {
    return NeoSekaiTagHighlight(
      id: _asInt(json['id']) ?? 0,
      namespace: _asNonNullString(json['namespace']),
      name: _asNonNullString(json['name']),
    );
  }

  final int id;
  final String namespace;
  final String name;
}

/// Entry inside a namespaced tag group on work detail responses.
@immutable
class NeoSekaiTagEntry {
  const NeoSekaiTagEntry({
    required this.kind,
    required this.id,
    required this.name,
  });

  factory NeoSekaiTagEntry.fromJson(Map<String, dynamic> json) {
    return NeoSekaiTagEntry(
      kind: _asNonNullString(json['kind'], 'tag'),
      id: _asInt(json['id']) ?? 0,
      name: _asNonNullString(json['name']),
    );
  }

  final String kind;
  final int id;
  final String name;
}

/// Grouped tags by namespace (e.g. `parody`, `character`, `female`, `genre`).
@immutable
class NeoSekaiTagGroup {
  const NeoSekaiTagGroup({
    required this.namespaceCode,
    required this.namespaceName,
    this.entries = const <NeoSekaiTagEntry>[],
  });

  factory NeoSekaiTagGroup.fromJson(Map<String, dynamic> json) {
    final nsMap = _asMap(json['namespace']);
    final entries = <NeoSekaiTagEntry>[];
    for (final rawEntry in _asList(json['entries'])) {
      final map = _asMap(rawEntry);
      if (map != null) {
        entries.add(NeoSekaiTagEntry.fromJson(map));
      }
    }
    return NeoSekaiTagGroup(
      namespaceCode: _asNonNullString(
        nsMap?['code'] ?? json['namespace_code'],
      ),
      namespaceName: _asNonNullString(
        nsMap?['name'] ?? json['namespace_name'],
      ),
      entries: List<NeoSekaiTagEntry>.unmodifiable(entries),
    );
  }

  final String namespaceCode;
  final String namespaceName;
  final List<NeoSekaiTagEntry> entries;
}

/// Engagement statistics on a work.
@immutable
class NeoSekaiStats {
  const NeoSekaiStats({
    this.views = 0,
    this.favorites = 0,
    this.score,
    this.scoreCount = 0,
    this.comments = 0,
    this.likes = 0,
    this.plays,
    this.completions,
  });

  factory NeoSekaiStats.fromJson(Map<String, dynamic> json) {
    return NeoSekaiStats(
      views: _asInt(json['views']) ?? 0,
      favorites: _asInt(json['favorites']) ?? 0,
      score: _asDouble(json['score']),
      scoreCount: _asInt(json['score_count']) ?? 0,
      comments: _asInt(json['comments']) ?? 0,
      likes: _asInt(json['likes']) ?? 0,
      plays: _asInt(json['plays']),
      completions: _asInt(json['completions']),
    );
  }

  final int views;
  final int favorites;
  final double? score;
  final int scoreCount;
  final int comments;
  final int likes;
  final int? plays;
  final int? completions;
}

/// Uploader account info on a work.
@immutable
class NeoSekaiUploader {
  const NeoSekaiUploader({
    required this.id,
    required this.name,
    this.avatar,
    this.deleted = false,
  });

  factory NeoSekaiUploader.fromJson(Map<String, dynamic> json) {
    return NeoSekaiUploader(
      id: _asInt(json['id']) ?? 0,
      name: _asNonNullString(json['name']),
      avatar: _asNullableNonEmptyString(json['avatar']),
      deleted: _asBool(json['deleted']),
    );
  }

  final int id;
  final String name;
  final String? avatar;
  final bool deleted;
}

/// Latest updated unit/item pointer on a work.
@immutable
class NeoSekaiLatestInfo {
  const NeoSekaiLatestInfo({
    this.unitId,
    this.itemId,
    this.title,
    this.publishedAt,
  });

  factory NeoSekaiLatestInfo.fromJson(Map<String, dynamic> json) {
    return NeoSekaiLatestInfo(
      unitId: _asInt(json['unit_id']),
      itemId: _asInt(json['item_id']),
      title: _asNullableNonEmptyString(json['title']),
      publishedAt: _asDateTime(json['published_at']),
    );
  }

  final int? unitId;
  final int? itemId;
  final String? title;
  final DateTime? publishedAt;
}

/// Localized/original title variant on work detail responses.
@immutable
class NeoSekaiWorkTitle {
  const NeoSekaiWorkTitle({
    required this.text,
    this.lang,
    this.original = false,
  });

  factory NeoSekaiWorkTitle.fromJson(Map<String, dynamic> json) {
    return NeoSekaiWorkTitle(
      text: _asNonNullString(json['text']),
      lang: _asNullableNonEmptyString(json['lang']),
      original: _asBool(json['original']),
    );
  }

  final String text;
  final String? lang;
  final bool original;
}

/// External catalog identifier (e.g. DLsite `RJ358630`).
@immutable
class NeoSekaiExternalCode {
  const NeoSekaiExternalCode({
    required this.kind,
    required this.value,
  });

  factory NeoSekaiExternalCode.fromJson(Map<String, dynamic> json) {
    return NeoSekaiExternalCode(
      kind: _asNonNullString(json['kind']),
      value: _asNonNullString(json['value']),
    );
  }

  final String kind;
  final String value;
}

/// External store/reference link on a work detail response.
@immutable
class NeoSekaiExternalLink {
  const NeoSekaiExternalLink({
    required this.kind,
    required this.url,
    this.title,
  });

  factory NeoSekaiExternalLink.fromJson(Map<String, dynamic> json) {
    return NeoSekaiExternalLink(
      kind: _asNonNullString(json['kind']),
      url: _asNonNullString(json['url']),
      title: _asNullableNonEmptyString(json['title']),
    );
  }

  final String kind;
  final String url;
  final String? title;
}

/// Viewer access and bookmark state returned on work detail responses.
@immutable
class NeoSekaiViewerState {
  const NeoSekaiViewerState({
    this.canRead = true,
    this.readBlockReason,
    this.following = false,
    this.unlocked = false,
    this.price,
  });

  factory NeoSekaiViewerState.fromJson(Map<String, dynamic> json) {
    return NeoSekaiViewerState(
      canRead: _asBool(json['can_read'], true),
      readBlockReason: _asNullableNonEmptyString(json['read_block_reason']),
      following: _asBool(json['following']),
      unlocked: _asBool(json['unlocked']),
      price: _asInt(json['price']),
    );
  }

  final bool canRead;
  final String? readBlockReason;
  final bool following;
  final bool unlocked;
  final int? price;
}

/// Unified NeoSekai work model supporting browse list cards, search hits,
/// compact unit-detail headers, and full work detail payloads.
@immutable
class NeoSekaiWork {
  const NeoSekaiWork({
    required this.id,
    required this.contentType,
    this.category,
    this.rating,
    required this.title,
    this.titleLang,
    this.cover,
    this.language,
    this.translationStatus,
    this.unitCount = 0,
    this.itemCount = 0,
    this.itemCounts = const <String, int>{},
    this.creators = const <NeoSekaiCreator>[],
    this.tagHighlights = const <NeoSekaiTagHighlight>[],
    this.stats,
    this.uploader,
    this.serialStatus,
    this.preview = false,
    this.publishedAt,
    this.updatedAt,
    this.wordCount,
    this.latest,
    this.duration,
    this.status,
    this.titles = const <NeoSekaiWorkTitle>[],
    this.aliases = const <String>[],
    this.description = '',
    this.codes = const <NeoSekaiExternalCode>[],
    this.links = const <NeoSekaiExternalLink>[],
    this.releasedOn,
    this.tags = const <NeoSekaiTagGroup>[],
    this.sizeBytes,
    this.createdAt,
    this.viewer,
  });

  factory NeoSekaiWork.fromJson(Map<String, dynamic> json) {
    final data = _unwrapEnvelopeData(json);
    final categoryMap = _asMap(data['category']);
    final coverMap = _asMap(data['cover']);
    final statsMap = _asMap(data['stats']);
    final uploaderMap = _asMap(data['uploader']);
    final latestMap = _asMap(data['latest']);
    final viewerMap = _asMap(data['viewer']);

    return NeoSekaiWork(
      id: _asInt(data['id']) ?? 0,
      contentType: NeoSekaiContentType.fromApi(_asString(data['content_type'])),
      category:
          categoryMap == null ? null : NeoSekaiCategory.fromJson(categoryMap),
      rating: _asNullableNonEmptyString(data['rating']),
      title: _asNonNullString(data['title']),
      titleLang: _asNullableNonEmptyString(data['title_lang']),
      cover: coverMap == null ? null : NeoSekaiImageMedia.fromJson(coverMap),
      language: _asNullableNonEmptyString(data['language']),
      translationStatus: _asNullableNonEmptyString(data['translation_status']),
      unitCount: _asInt(data['unit_count']) ?? 0,
      itemCount: _asInt(data['item_count']) ?? 0,
      itemCounts: Map<String, int>.unmodifiable(
        _asIntMap(data['item_counts']),
      ),
      creators: List<NeoSekaiCreator>.unmodifiable(
        _asList(data['creators'])
            .map(_asMap)
            .whereType<Map<String, dynamic>>()
            .map(NeoSekaiCreator.fromJson),
      ),
      tagHighlights: List<NeoSekaiTagHighlight>.unmodifiable(
        _asList(data['tag_highlights'])
            .map(_asMap)
            .whereType<Map<String, dynamic>>()
            .map(NeoSekaiTagHighlight.fromJson),
      ),
      stats: statsMap == null ? null : NeoSekaiStats.fromJson(statsMap),
      uploader:
          uploaderMap == null ? null : NeoSekaiUploader.fromJson(uploaderMap),
      serialStatus: _asNullableNonEmptyString(data['serial_status']),
      preview: _asBool(data['preview']),
      publishedAt: _asDateTime(data['published_at']),
      updatedAt: _asDateTime(data['updated_at']),
      wordCount: _asInt(data['word_count']),
      latest:
          latestMap == null ? null : NeoSekaiLatestInfo.fromJson(latestMap),
      duration: _asDouble(data['duration']),
      status: _asNullableNonEmptyString(data['status']),
      titles: List<NeoSekaiWorkTitle>.unmodifiable(
        _asList(data['titles'])
            .map(_asMap)
            .whereType<Map<String, dynamic>>()
            .map(NeoSekaiWorkTitle.fromJson),
      ),
      aliases: List<String>.unmodifiable(_asStringList(data['aliases'])),
      description: _asNonNullString(data['description']),
      codes: List<NeoSekaiExternalCode>.unmodifiable(
        _asList(data['codes'])
            .map(_asMap)
            .whereType<Map<String, dynamic>>()
            .map(NeoSekaiExternalCode.fromJson),
      ),
      links: List<NeoSekaiExternalLink>.unmodifiable(
        _asList(data['links'])
            .map(_asMap)
            .whereType<Map<String, dynamic>>()
            .map(NeoSekaiExternalLink.fromJson),
      ),
      releasedOn: _asNullableNonEmptyString(data['released_on']),
      tags: List<NeoSekaiTagGroup>.unmodifiable(
        _asList(data['tags'])
            .map(_asMap)
            .whereType<Map<String, dynamic>>()
            .map(NeoSekaiTagGroup.fromJson),
      ),
      sizeBytes: _asInt(data['size_bytes']),
      createdAt: _asDateTime(data['created_at']),
      viewer:
          viewerMap == null ? null : NeoSekaiViewerState.fromJson(viewerMap),
    );
  }

  final int id;
  final NeoSekaiContentType contentType;
  final NeoSekaiCategory? category;
  final String? rating;
  final String title;
  final String? titleLang;
  final NeoSekaiImageMedia? cover;
  final String? language;
  final String? translationStatus;
  final int unitCount;
  final int itemCount;
  final Map<String, int> itemCounts;
  final List<NeoSekaiCreator> creators;
  final List<NeoSekaiTagHighlight> tagHighlights;
  final NeoSekaiStats? stats;
  final NeoSekaiUploader? uploader;
  final String? serialStatus;
  final bool preview;
  final DateTime? publishedAt;
  final DateTime? updatedAt;
  final int? wordCount;
  final NeoSekaiLatestInfo? latest;
  final double? duration;
  final String? status;
  final List<NeoSekaiWorkTitle> titles;
  final List<String> aliases;
  final String description;
  final List<NeoSekaiExternalCode> codes;
  final List<NeoSekaiExternalLink> links;
  final String? releasedOn;
  final List<NeoSekaiTagGroup> tags;
  final int? sizeBytes;
  final DateTime? createdAt;
  final NeoSekaiViewerState? viewer;

  String get languageLabel => neoSekaiLanguageLabel(language);

  String get formattedDuration => formatNeoSekaiDuration(duration);

  String get formattedSize => formatNeoSekaiSizeBytes(sizeBytes);

  /// Concise summary subtitle tailored to [contentType] (unit/page/track/word
  /// counts and audio duration).
  String get primarySubtitle {
    final parts = <String>[];
    switch (contentType) {
      case NeoSekaiContentType.manga:
        final pages = itemCounts['page'] ?? itemCount;
        if (unitCount > 1) {
          parts.add('$unitCount 话');
        }
        if (pages > 0) {
          parts.add('$pages 页');
        } else if (unitCount > 0 && parts.isEmpty) {
          parts.add('$unitCount 话');
        }
      case NeoSekaiContentType.novel:
        final chapters = itemCounts['chapter'] ?? itemCount;
        if (chapters > 0) {
          parts.add('$chapters 章');
        } else if (unitCount > 0) {
          parts.add('$unitCount 卷');
        }
        final words = wordCount;
        if (words != null && words > 0) {
          if (words >= 10000) {
            parts.add('${(words / 10000).toStringAsFixed(1)} 万字');
          } else {
            parts.add('$words 字');
          }
        }
      case NeoSekaiContentType.asmr:
        final tracks = itemCounts['track'] ?? itemCount;
        if (tracks > 0) {
          parts.add('$tracks 轨');
        }
        final dur = formattedDuration;
        if (dur.isNotEmpty) {
          parts.add(dur);
        }
        if (parts.isEmpty && unitCount > 0) {
          parts.add('$unitCount 组');
        }
      case NeoSekaiContentType.unknown:
        if (unitCount > 0) {
          parts.add('$unitCount 单元');
        }
        if (itemCount > 0) {
          parts.add('$itemCount 项');
        }
    }
    return parts.join(' · ');
  }
}

/// Cursor-paginated works list page from `GET /works`.
@immutable
class NeoSekaiWorksPage {
  const NeoSekaiWorksPage({
    required this.items,
    this.nextCursor,
  });

  factory NeoSekaiWorksPage.fromJson(Map<String, dynamic> json) {
    final data = _unwrapEnvelopeData(json);
    final items = _asList(data['items'])
        .map(_asMap)
        .whereType<Map<String, dynamic>>()
        .map(NeoSekaiWork.fromJson)
        .toList();
    return NeoSekaiWorksPage(
      items: List<NeoSekaiWork>.unmodifiable(items),
      nextCursor: _asNullableNonEmptyString(data['next_cursor']),
    );
  }

  final List<NeoSekaiWork> items;
  final String? nextCursor;

  bool get hasMore => nextCursor != null && nextCursor!.isNotEmpty;
}

/// Parsed query echo metadata returned by `GET /search`.
@immutable
class NeoSekaiSearchQueryInfo {
  const NeoSekaiSearchQueryInfo({
    required this.q,
    this.termTexts = const <String>[],
    this.warnings = const <String>[],
  });

  factory NeoSekaiSearchQueryInfo.fromJson(Map<String, dynamic> json) {
    final termTexts = <String>[];
    for (final rawTerm in _asList(json['terms'])) {
      if (rawTerm is String && rawTerm.trim().isNotEmpty) {
        termTexts.add(rawTerm.trim());
      } else {
        final map = _asMap(rawTerm);
        if (map != null) {
          final text =
              _asNullableNonEmptyString(map['text']) ??
              _asNullableNonEmptyString(map['raw']);
          if (text != null) {
            termTexts.add(text);
          }
        }
      }
    }
    return NeoSekaiSearchQueryInfo(
      q: _asNonNullString(json['q']),
      termTexts: List<String>.unmodifiable(termTexts),
      warnings: List<String>.unmodifiable(_asStringList(json['warnings'])),
    );
  }

  final String q;
  final List<String> termTexts;
  final List<String> warnings;
}

/// Cursor-paginated search response from `GET /search`.
@immutable
class NeoSekaiSearchPage {
  const NeoSekaiSearchPage({
    this.query,
    required this.items,
    this.nextCursor,
    this.total = 0,
    this.totalExact = false,
    this.degraded = false,
  });

  factory NeoSekaiSearchPage.fromJson(Map<String, dynamic> json) {
    final data = _unwrapEnvelopeData(json);
    final queryMap = _asMap(data['query']);
    final items = _asList(data['items'])
        .map(_asMap)
        .whereType<Map<String, dynamic>>()
        .map(NeoSekaiWork.fromJson)
        .toList();
    return NeoSekaiSearchPage(
      query: queryMap == null
          ? null
          : NeoSekaiSearchQueryInfo.fromJson(queryMap),
      items: List<NeoSekaiWork>.unmodifiable(items),
      nextCursor: _asNullableNonEmptyString(data['next_cursor']),
      total: _asInt(data['total']) ?? items.length,
      totalExact: _asBool(data['total_exact']),
      degraded: _asBool(data['degraded']),
    );
  }

  final NeoSekaiSearchQueryInfo? query;
  final List<NeoSekaiWork> items;
  final String? nextCursor;
  final int total;
  final bool totalExact;
  final bool degraded;

  bool get hasMore => nextCursor != null && nextCursor!.isNotEmpty;
}

/// Tag facet entry from `GET /works/facets`.
@immutable
class NeoSekaiFacetTag {
  const NeoSekaiFacetTag({
    required this.id,
    required this.name,
    required this.count,
  });

  factory NeoSekaiFacetTag.fromJson(Map<String, dynamic> json) {
    return NeoSekaiFacetTag(
      id: _asInt(json['id']) ?? 0,
      name: _asNonNullString(json['name']),
      count: _asInt(json['count']) ?? 0,
    );
  }

  final int id;
  final String name;
  final int count;
}

/// Release year facet entry from `GET /works/facets`.
@immutable
class NeoSekaiFacetYear {
  const NeoSekaiFacetYear({
    required this.year,
    required this.count,
  });

  factory NeoSekaiFacetYear.fromJson(Map<String, dynamic> json) {
    return NeoSekaiFacetYear(
      year: _asInt(json['year']) ?? 0,
      count: _asInt(json['count']) ?? 0,
    );
  }

  final int year;
  final int count;
}

/// Language facet entry from `GET /works/facets`.
@immutable
class NeoSekaiFacetLanguage {
  const NeoSekaiFacetLanguage({
    required this.code,
    required this.count,
  });

  factory NeoSekaiFacetLanguage.fromJson(Map<String, dynamic> json) {
    return NeoSekaiFacetLanguage(
      code: _asNonNullString(json['code']),
      count: _asInt(json['count']) ?? 0,
    );
  }

  final String code;
  final int count;

  String get label => neoSekaiLanguageLabel(code);
}

/// Aggregated filter facets returned by `GET /works/facets`.
@immutable
class NeoSekaiFacets {
  const NeoSekaiFacets({
    this.tags = const <NeoSekaiFacetTag>[],
    this.years = const <NeoSekaiFacetYear>[],
    this.languages = const <NeoSekaiFacetLanguage>[],
  });

  factory NeoSekaiFacets.fromJson(Map<String, dynamic> json) {
    final data = _unwrapEnvelopeData(json);
    return NeoSekaiFacets(
      tags: List<NeoSekaiFacetTag>.unmodifiable(
        _asList(data['tags'])
            .map(_asMap)
            .whereType<Map<String, dynamic>>()
            .map(NeoSekaiFacetTag.fromJson),
      ),
      years: List<NeoSekaiFacetYear>.unmodifiable(
        _asList(data['years'])
            .map(_asMap)
            .whereType<Map<String, dynamic>>()
            .map(NeoSekaiFacetYear.fromJson),
      ),
      languages: List<NeoSekaiFacetLanguage>.unmodifiable(
        _asList(data['languages'])
            .map(_asMap)
            .whereType<Map<String, dynamic>>()
            .map(NeoSekaiFacetLanguage.fromJson),
      ),
    );
  }

  final List<NeoSekaiFacetTag> tags;
  final List<NeoSekaiFacetYear> years;
  final List<NeoSekaiFacetLanguage> languages;
}

/// A unit (chapter / volume / track group) belonging to a work.
@immutable
class NeoSekaiUnit {
  const NeoSekaiUnit({
    required this.id,
    required this.workId,
    this.sort = 0,
    required this.title,
    this.itemCount = 0,
    this.publishedAt,
    this.preview = false,
    this.status,
    this.wordCount,
    this.kind,
    this.duration,
    this.cover,
    this.plays,
    this.completions,
    this.likes = 0,
  });

  factory NeoSekaiUnit.fromJson(Map<String, dynamic> json) {
    final coverMap = _asMap(json['cover']);
    return NeoSekaiUnit(
      id: _asInt(json['id']) ?? 0,
      workId: _asInt(json['work_id']) ?? 0,
      sort: _asInt(json['sort'] ?? json['index']) ?? 0,
      title: _asNonNullString(json['title']),
      itemCount: _asInt(json['item_count']) ?? 0,
      publishedAt: _asDateTime(json['published_at']),
      preview: _asBool(json['preview']),
      status: _asNullableNonEmptyString(json['status']),
      wordCount: _asInt(json['word_count']),
      kind: _asNullableNonEmptyString(json['kind']),
      duration: _asDouble(json['duration']),
      cover: coverMap == null ? null : NeoSekaiImageMedia.fromJson(coverMap),
      plays: _asInt(json['plays']),
      completions: _asInt(json['completions']),
      likes: _asInt(json['likes']) ?? 0,
    );
  }

  final int id;
  final int workId;
  final int sort;
  final String title;
  final int itemCount;
  final DateTime? publishedAt;
  final bool preview;
  final String? status;
  final int? wordCount;
  final String? kind;
  final double? duration;
  final NeoSekaiImageMedia? cover;
  final int? plays;
  final int? completions;
  final int likes;

  String get formattedDuration => formatNeoSekaiDuration(duration);
}

/// Detailed unit response from `GET /units/{id}` including parent work summary
/// and prev/next unit navigation pointers.
@immutable
class NeoSekaiUnitDetail {
  const NeoSekaiUnitDetail({
    required this.unit,
    this.work,
    this.prev,
    this.next,
  });

  factory NeoSekaiUnitDetail.fromJson(Map<String, dynamic> json) {
    final data = _unwrapEnvelopeData(json);
    final unitMap = _asMap(data['unit']) ?? const <String, dynamic>{};
    final workMap = _asMap(data['work']);
    final prevMap = _asMap(data['prev']);
    final nextMap = _asMap(data['next']);
    return NeoSekaiUnitDetail(
      unit: NeoSekaiUnit.fromJson(unitMap),
      work: workMap == null ? null : NeoSekaiWork.fromJson(workMap),
      prev: prevMap == null ? null : NeoSekaiUnit.fromJson(prevMap),
      next: nextMap == null ? null : NeoSekaiUnit.fromJson(nextMap),
    );
  }

  final NeoSekaiUnit unit;
  final NeoSekaiWork? work;
  final NeoSekaiUnit? prev;
  final NeoSekaiUnit? next;
}

/// Single media item inside a unit (manga page, novel text, audio track, or
/// video track).
@immutable
class NeoSekaiItem {
  const NeoSekaiItem({
    required this.id,
    required this.unitId,
    this.index = 0,
    required this.kind,
    this.role,
    this.title,
    this.image,
    this.text,
    this.video,
    this.audio,
  });

  factory NeoSekaiItem.fromJson(Map<String, dynamic> json) {
    final imageMap = _asMap(json['image']);
    final videoMap = _asMap(json['video']);
    final audioMap = _asMap(json['audio']);
    return NeoSekaiItem(
      id: _asInt(json['id']) ?? 0,
      unitId: _asInt(json['unit_id']) ?? 0,
      index: _asInt(json['index']) ?? 0,
      kind: NeoSekaiItemKind.fromApi(_asString(json['kind'])),
      role: _asNullableNonEmptyString(json['role']),
      title: _asNullableNonEmptyString(json['title']),
      image: imageMap == null ? null : NeoSekaiImageMedia.fromJson(imageMap),
      text: NeoSekaiTextMedia.fromDynamic(json['text']),
      video: videoMap == null ? null : NeoSekaiVideoMedia.fromJson(videoMap),
      audio: audioMap == null ? null : NeoSekaiAudioMedia.fromJson(audioMap),
    );
  }

  final int id;
  final int unitId;
  final int index;
  final NeoSekaiItemKind kind;
  final String? role;
  final String? title;
  final NeoSekaiImageMedia? image;
  final NeoSekaiTextMedia? text;
  final NeoSekaiVideoMedia? video;
  final NeoSekaiAudioMedia? audio;

  bool get hasVideo =>
      video != null && video!.buildPlaybackCandidates().isNotEmpty;

  bool get hasAudio =>
      audio != null && audio!.buildPlaybackCandidates().isNotEmpty;

  bool get isTextItem => kind == NeoSekaiItemKind.text || text != null;

  bool get isImageItem => kind == NeoSekaiItemKind.image && image != null;

  String get displayTitle {
    final trimmed = title?.trim() ?? '';
    if (trimmed.isNotEmpty) {
      return trimmed;
    }
    return '第 ${index + 1} 项';
  }
}

/// Offset-paginated unit items page from `GET /units/{id}/items`.
@immutable
class NeoSekaiUnitItemsPage {
  const NeoSekaiUnitItemsPage({
    required this.items,
    required this.total,
    this.nextStart,
  });

  factory NeoSekaiUnitItemsPage.fromJson(Map<String, dynamic> json) {
    final data = _unwrapEnvelopeData(json);
    final items = _asList(data['items'])
        .map(_asMap)
        .whereType<Map<String, dynamic>>()
        .map(NeoSekaiItem.fromJson)
        .toList();
    return NeoSekaiUnitItemsPage(
      items: List<NeoSekaiItem>.unmodifiable(items),
      total: _asInt(data['total']) ?? items.length,
      nextStart: _asInt(data['next_start']),
    );
  }

  final List<NeoSekaiItem> items;
  final int total;
  final int? nextStart;

  bool get hasMore => nextStart != null && nextStart! < total;
}

// ---------------------------------------------------------------------------
// Filter & Persistence models
// ---------------------------------------------------------------------------

/// Active browse filter state for `GET /works`.
@immutable
class NeoSekaiWorksFilter {
  const NeoSekaiWorksFilter({
    this.contentType,
    this.language,
    this.year,
    this.tagId,
    this.tagName,
  });

  final NeoSekaiContentType? contentType;
  final String? language;
  final int? year;
  final int? tagId;
  final String? tagName;

  bool get isEmpty =>
      contentType == null &&
      (language == null || language!.trim().isEmpty) &&
      year == null &&
      tagId == null;

  bool get hasFacetFilter =>
      (language != null && language!.trim().isNotEmpty) ||
      year != null ||
      tagId != null;

  NeoSekaiWorksFilter copyWith({
    NeoSekaiContentType? contentType,
    bool clearContentType = false,
    String? language,
    bool clearLanguage = false,
    int? year,
    bool clearYear = false,
    int? tagId,
    String? tagName,
    bool clearTag = false,
  }) {
    return NeoSekaiWorksFilter(
      contentType: clearContentType ? null : (contentType ?? this.contentType),
      language: clearLanguage ? null : (language ?? this.language),
      year: clearYear ? null : (year ?? this.year),
      tagId: clearTag ? null : (tagId ?? this.tagId),
      tagName: clearTag ? null : (tagName ?? this.tagName),
    );
  }

  NeoSekaiWorksFilter clearAll() => const NeoSekaiWorksFilter();

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is NeoSekaiWorksFilter &&
            other.contentType == contentType &&
            other.language == language &&
            other.year == year &&
            other.tagId == tagId &&
            other.tagName == tagName);
  }

  @override
  int get hashCode =>
      Object.hash(contentType, language, year, tagId, tagName);

  @override
  String toString() =>
      'NeoSekaiWorksFilter(contentType: $contentType, language: $language, '
      'year: $year, tagId: $tagId, tagName: $tagName)';
}

/// Persisted manga reading progress for a NeoSekai work.
@immutable
class NeoSekaiMangaProgress {
  const NeoSekaiMangaProgress({
    required this.workId,
    required this.unitId,
    required this.unitIndex,
    required this.unitTitle,
    required this.pageIndex,
    required this.totalPages,
    required this.updatedAtMs,
  });

  factory NeoSekaiMangaProgress.fromJson(Map<String, dynamic> json) {
    return NeoSekaiMangaProgress(
      workId: _asInt(json['workId'] ?? json['work_id']) ?? 0,
      unitId: _asInt(json['unitId'] ?? json['unit_id']) ?? 0,
      unitIndex: _asInt(json['unitIndex'] ?? json['unit_index']) ?? 0,
      unitTitle: _asNonNullString(json['unitTitle'] ?? json['unit_title']),
      pageIndex: _asInt(json['pageIndex'] ?? json['page_index']) ?? 0,
      totalPages: _asInt(json['totalPages'] ?? json['total_pages']) ?? 0,
      updatedAtMs: _asInt(json['updatedAtMs'] ?? json['updated_at_ms']) ?? 0,
    );
  }

  final int workId;
  final int unitId;
  final int unitIndex;
  final String unitTitle;
  final int pageIndex;
  final int totalPages;
  final int updatedAtMs;

  NeoSekaiMangaProgress copyWith({
    int? workId,
    int? unitId,
    int? unitIndex,
    String? unitTitle,
    int? pageIndex,
    int? totalPages,
    int? updatedAtMs,
  }) {
    return NeoSekaiMangaProgress(
      workId: workId ?? this.workId,
      unitId: unitId ?? this.unitId,
      unitIndex: unitIndex ?? this.unitIndex,
      unitTitle: unitTitle ?? this.unitTitle,
      pageIndex: pageIndex ?? this.pageIndex,
      totalPages: totalPages ?? this.totalPages,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'workId': workId,
      'unitId': unitId,
      'unitIndex': unitIndex,
      'unitTitle': unitTitle,
      'pageIndex': pageIndex,
      'totalPages': totalPages,
      'updatedAtMs': updatedAtMs,
    };
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is NeoSekaiMangaProgress &&
            other.workId == workId &&
            other.unitId == unitId &&
            other.unitIndex == unitIndex &&
            other.unitTitle == unitTitle &&
            other.pageIndex == pageIndex &&
            other.totalPages == totalPages &&
            other.updatedAtMs == updatedAtMs);
  }

  @override
  int get hashCode => Object.hash(
        workId,
        unitId,
        unitIndex,
        unitTitle,
        pageIndex,
        totalPages,
        updatedAtMs,
      );
}

/// Persisted novel reading progress for a NeoSekai work.
@immutable
class NeoSekaiNovelProgress {
  const NeoSekaiNovelProgress({
    required this.workId,
    required this.unitId,
    required this.unitIndex,
    required this.unitTitle,
    required this.itemIndex,
    required this.scrollOffset,
    required this.updatedAtMs,
  });

  factory NeoSekaiNovelProgress.fromJson(Map<String, dynamic> json) {
    return NeoSekaiNovelProgress(
      workId: _asInt(json['workId'] ?? json['work_id']) ?? 0,
      unitId: _asInt(json['unitId'] ?? json['unit_id']) ?? 0,
      unitIndex: _asInt(json['unitIndex'] ?? json['unit_index']) ?? 0,
      unitTitle: _asNonNullString(json['unitTitle'] ?? json['unit_title']),
      itemIndex: _asInt(json['itemIndex'] ?? json['item_index']) ?? 0,
      scrollOffset:
          _asDouble(json['scrollOffset'] ?? json['scroll_offset']) ?? 0.0,
      updatedAtMs: _asInt(json['updatedAtMs'] ?? json['updated_at_ms']) ?? 0,
    );
  }

  final int workId;
  final int unitId;
  final int unitIndex;
  final String unitTitle;
  final int itemIndex;
  final double scrollOffset;
  final int updatedAtMs;

  NeoSekaiNovelProgress copyWith({
    int? workId,
    int? unitId,
    int? unitIndex,
    String? unitTitle,
    int? itemIndex,
    double? scrollOffset,
    int? updatedAtMs,
  }) {
    return NeoSekaiNovelProgress(
      workId: workId ?? this.workId,
      unitId: unitId ?? this.unitId,
      unitIndex: unitIndex ?? this.unitIndex,
      unitTitle: unitTitle ?? this.unitTitle,
      itemIndex: itemIndex ?? this.itemIndex,
      scrollOffset: scrollOffset ?? this.scrollOffset,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'workId': workId,
      'unitId': unitId,
      'unitIndex': unitIndex,
      'unitTitle': unitTitle,
      'itemIndex': itemIndex,
      'scrollOffset': scrollOffset,
      'updatedAtMs': updatedAtMs,
    };
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is NeoSekaiNovelProgress &&
            other.workId == workId &&
            other.unitId == unitId &&
            other.unitIndex == unitIndex &&
            other.unitTitle == unitTitle &&
            other.itemIndex == itemIndex &&
            other.scrollOffset == scrollOffset &&
            other.updatedAtMs == updatedAtMs);
  }

  @override
  int get hashCode => Object.hash(
        workId,
        unitId,
        unitIndex,
        unitTitle,
        itemIndex,
        scrollOffset,
        updatedAtMs,
      );
}

/// Persisted typography and theme preferences for the NeoSekai novel reader.
@immutable
class NeoSekaiNovelReaderPrefs {
  const NeoSekaiNovelReaderPrefs({
    this.fontSize = 18.0,
    this.lineHeight = 1.75,
    this.theme = NeoSekaiNovelTheme.sepia,
    this.horizontalPadding = 20.0,
  });

  factory NeoSekaiNovelReaderPrefs.fromJson(Map<String, dynamic> json) {
    final fontSize =
        (_asDouble(json['fontSize'] ?? json['font_size']) ?? 18.0)
            .clamp(12.0, 36.0)
            .toDouble();
    final lineHeight =
        (_asDouble(json['lineHeight'] ?? json['line_height']) ?? 1.75)
            .clamp(1.1, 3.0)
            .toDouble();
    final horizontalPadding =
        (_asDouble(json['horizontalPadding'] ?? json['horizontal_padding']) ??
                20.0)
            .clamp(8.0, 64.0)
            .toDouble();
    return NeoSekaiNovelReaderPrefs(
      fontSize: fontSize,
      lineHeight: lineHeight,
      theme: NeoSekaiNovelTheme.fromStorage(_asString(json['theme'])),
      horizontalPadding: horizontalPadding,
    );
  }

  final double fontSize;
  final double lineHeight;
  final NeoSekaiNovelTheme theme;
  final double horizontalPadding;

  NeoSekaiNovelReaderPrefs copyWith({
    double? fontSize,
    double? lineHeight,
    NeoSekaiNovelTheme? theme,
    double? horizontalPadding,
  }) {
    return NeoSekaiNovelReaderPrefs(
      fontSize: fontSize ?? this.fontSize,
      lineHeight: lineHeight ?? this.lineHeight,
      theme: theme ?? this.theme,
      horizontalPadding: horizontalPadding ?? this.horizontalPadding,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'fontSize': fontSize,
      'lineHeight': lineHeight,
      'theme': theme.storageValue,
      'horizontalPadding': horizontalPadding,
    };
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is NeoSekaiNovelReaderPrefs &&
            other.fontSize == fontSize &&
            other.lineHeight == lineHeight &&
            other.theme == theme &&
            other.horizontalPadding == horizontalPadding);
  }

  @override
  int get hashCode =>
      Object.hash(fontSize, lineHeight, theme, horizontalPadding);
}

/// Persisted ASMR audio/video playback progress for a NeoSekai work.
@immutable
class NeoSekaiAsmrProgress {
  const NeoSekaiAsmrProgress({
    required this.workId,
    required this.unitId,
    required this.itemId,
    required this.itemIndex,
    required this.positionMs,
    required this.durationMs,
    required this.updatedAtMs,
  });

  factory NeoSekaiAsmrProgress.fromJson(Map<String, dynamic> json) {
    return NeoSekaiAsmrProgress(
      workId: _asInt(json['workId'] ?? json['work_id']) ?? 0,
      unitId: _asInt(json['unitId'] ?? json['unit_id']) ?? 0,
      itemId: _asInt(json['itemId'] ?? json['item_id']) ?? 0,
      itemIndex: _asInt(json['itemIndex'] ?? json['item_index']) ?? 0,
      positionMs: _asInt(json['positionMs'] ?? json['position_ms']) ?? 0,
      durationMs: _asInt(json['durationMs'] ?? json['duration_ms']) ?? 0,
      updatedAtMs: _asInt(json['updatedAtMs'] ?? json['updated_at_ms']) ?? 0,
    );
  }

  final int workId;
  final int unitId;
  final int itemId;
  final int itemIndex;
  final int positionMs;
  final int durationMs;
  final int updatedAtMs;

  NeoSekaiAsmrProgress copyWith({
    int? workId,
    int? unitId,
    int? itemId,
    int? itemIndex,
    int? positionMs,
    int? durationMs,
    int? updatedAtMs,
  }) {
    return NeoSekaiAsmrProgress(
      workId: workId ?? this.workId,
      unitId: unitId ?? this.unitId,
      itemId: itemId ?? this.itemId,
      itemIndex: itemIndex ?? this.itemIndex,
      positionMs: positionMs ?? this.positionMs,
      durationMs: durationMs ?? this.durationMs,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'workId': workId,
      'unitId': unitId,
      'itemId': itemId,
      'itemIndex': itemIndex,
      'positionMs': positionMs,
      'durationMs': durationMs,
      'updatedAtMs': updatedAtMs,
    };
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is NeoSekaiAsmrProgress &&
            other.workId == workId &&
            other.unitId == unitId &&
            other.itemId == itemId &&
            other.itemIndex == itemIndex &&
            other.positionMs == positionMs &&
            other.durationMs == durationMs &&
            other.updatedAtMs == updatedAtMs);
  }

  @override
  int get hashCode => Object.hash(
        workId,
        unitId,
        itemId,
        itemIndex,
        positionMs,
        durationMs,
        updatedAtMs,
      );
}

// ---------------------------------------------------------------------------
// Internal parsing helpers
// ---------------------------------------------------------------------------

Map<String, dynamic> _unwrapEnvelopeData(Map<String, dynamic> json) {
  if (json.containsKey('code')) {
    final inner = _asMap(json['data']);
    if (inner != null) {
      return inner;
    }
  }
  return json;
}

Map<String, dynamic>? _asMap(dynamic value) {
  if (value is Map<String, dynamic>) {
    return value;
  }
  if (value is Map) {
    return value.map((key, val) => MapEntry(key.toString(), val));
  }
  return null;
}

List<dynamic> _asList(dynamic value) {
  if (value is List) {
    return value;
  }
  return const <dynamic>[];
}

String? _asString(dynamic value) {
  if (value == null) {
    return null;
  }
  if (value is String) {
    return value;
  }
  return value.toString();
}

String _asNonNullString(dynamic value, [String fallback = '']) {
  return _asString(value) ?? fallback;
}

String? _asNullableNonEmptyString(dynamic value) {
  final str = _asString(value);
  if (str == null || str.trim().isEmpty) {
    return null;
  }
  return str;
}

int? _asInt(dynamic value) {
  if (value == null) {
    return null;
  }
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.round();
  }
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    return int.tryParse(trimmed) ?? double.tryParse(trimmed)?.round();
  }
  return null;
}

double? _asDouble(dynamic value) {
  if (value == null) {
    return null;
  }
  if (value is double) {
    return value;
  }
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    return double.tryParse(value.trim());
  }
  return null;
}

bool _asBool(dynamic value, [bool fallback = false]) {
  if (value is bool) {
    return value;
  }
  if (value is num) {
    return value != 0;
  }
  if (value is String) {
    final normalized = value.trim().toLowerCase();
    if (normalized == 'true' || normalized == '1' || normalized == 'yes') {
      return true;
    }
    if (normalized == 'false' || normalized == '0' || normalized == 'no') {
      return false;
    }
  }
  return fallback;
}

DateTime? _asDateTime(dynamic value) {
  if (value is DateTime) {
    return value;
  }
  if (value is String && value.trim().isNotEmpty) {
    return DateTime.tryParse(value.trim());
  }
  return null;
}

List<String> _asStringList(dynamic value) {
  final result = <String>[];
  for (final item in _asList(value)) {
    final text = _asString(item)?.trim() ?? '';
    if (text.isNotEmpty) {
      result.add(text);
    }
  }
  return result;
}

Map<String, int> _asIntMap(dynamic value) {
  final map = _asMap(value);
  if (map == null) {
    return const <String, int>{};
  }
  final result = <String, int>{};
  for (final entry in map.entries) {
    final parsed = _asInt(entry.value);
    if (parsed != null) {
      result[entry.key] = parsed;
    }
  }
  return result;
}

NeoSekaiMediaFile? _parseMediaFile(dynamic raw) {
  final map = _asMap(raw);
  if (map == null) {
    return null;
  }
  final parsed = NeoSekaiMediaFile.fromJson(map);
  if (parsed.candidateUrls.isEmpty) {
    return null;
  }
  return parsed;
}

NeoSekaiMediaFile? _parseDirectUrlMediaFile(Map<String, dynamic> json) {
  if (!json.containsKey('url') && !json.containsKey('fallbacks')) {
    return null;
  }
  final parsed = NeoSekaiMediaFile.fromJson(json);
  if (parsed.candidateUrls.isEmpty) {
    return null;
  }
  return parsed;
}

List<NeoSekaiSubtitleTrack> _parseSubtitles(dynamic raw) {
  final list = <NeoSekaiSubtitleTrack>[];
  for (final item in _asList(raw)) {
    final map = _asMap(item);
    if (map != null) {
      list.add(NeoSekaiSubtitleTrack.fromJson(map));
    }
  }
  return List<NeoSekaiSubtitleTrack>.unmodifiable(list);
}

List<NeoSekaiSubtitleTrack> _orderSubtitles(
  List<NeoSekaiSubtitleTrack> tracks,
) {
  if (tracks.length <= 1) {
    return List<NeoSekaiSubtitleTrack>.unmodifiable(tracks);
  }
  final indexed = <({int index, int rank, NeoSekaiSubtitleTrack track})>[
    for (var i = 0; i < tracks.length; i++)
      (index: i, rank: _subtitlePriorityRank(tracks[i]), track: tracks[i]),
  ];
  indexed.sort((a, b) {
    final rankCompare = a.rank.compareTo(b.rank);
    if (rankCompare != 0) {
      return rankCompare;
    }
    return a.index.compareTo(b.index);
  });
  return List<NeoSekaiSubtitleTrack>.unmodifiable(
    indexed.map((entry) => entry.track),
  );
}

int _subtitlePriorityRank(NeoSekaiSubtitleTrack track) {
  if (track.isDefault) {
    return 0;
  }
  if (_isChineseSubtitleTrack(track)) {
    return 1;
  }
  return 2;
}

bool _isChineseSubtitleTrack(NeoSekaiSubtitleTrack track) {
  final lang = (track.language ?? '').trim().toLowerCase();
  final label = track.label.trim().toLowerCase();
  final id = track.id.trim().toLowerCase();

  bool matchesCode(String value) {
    return value == 'zh' ||
        value.startsWith('zh-') ||
        value.startsWith('zh_') ||
        value == 'chs' ||
        value == 'cht' ||
        value == 'cmn' ||
        value == 'zho';
  }

  if (matchesCode(lang) || matchesCode(id)) {
    return true;
  }
  const zhKeywords = <String>[
    '中文',
    '简体',
    '繁体',
    '繁體',
    '中字',
    '中日',
    '双语',
    '雙語',
    '汉化',
    '漢化',
    'chinese',
    'zh-hans',
    'zh-hant',
  ];
  for (final keyword in zhKeywords) {
    if (label.contains(keyword) || id.contains(keyword) || lang.contains(keyword)) {
      return true;
    }
  }
  return false;
}

String _stripSimpleHtml(String html) {
  var result = html.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  result = result.replaceAll(
    RegExp(r'<br\s*/?>', caseSensitive: false),
    '\n',
  );
  result = result.replaceAll(
    RegExp(r'</(?:p|div|h[1-6]|li|blockquote|section|article)>',
        caseSensitive: false),
    '\n\n',
  );
  result = result.replaceAll(RegExp(r'<[^>]*>'), '');
  result = _decodeBasicHtmlEntities(result);
  result = result.replaceAll(RegExp(r'\n{3,}'), '\n\n');
  return result.trim();
}

String _decodeBasicHtmlEntities(String input) {
  var output = input
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&');
  output = output.replaceAllMapped(RegExp(r'&#(\d+);'), (match) {
    final code = int.tryParse(match.group(1) ?? '');
    if (code == null || code <= 0 || code > 0x10FFFF) {
      return match.group(0)!;
    }
    return String.fromCharCode(code);
  });
  output = output.replaceAllMapped(
    RegExp(r'&#x([0-9a-fA-F]+);'),
    (match) {
      final code = int.tryParse(match.group(1) ?? '', radix: 16);
      if (code == null || code <= 0 || code > 0x10FFFF) {
        return match.group(0)!;
      }
      return String.fromCharCode(code);
    },
  );
  return output;
}
