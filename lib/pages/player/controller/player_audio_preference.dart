import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:kazumi/modules/player/playback_memory_models.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:media_kit/media_kit.dart';

/// Global automatic audio track selection strategy.
enum AudioSelectionMode {
  originalFirst(
    id: 'originalFirst',
    label: '原声优先',
    optionLabel: '原声优先（推荐）',
    description: '默认优先片源原声（如日漫日语、美剧英语），自动跳过所有配音轨',
  ),
  languagePriority(
    id: 'languagePriority',
    label: '指定语言优先',
    optionLabel: '指定语言优先',
    description: '按下方自定义语言顺序依次匹配音轨',
  );

  const AudioSelectionMode({
    required this.id,
    required this.label,
    required this.optionLabel,
    required this.description,
  });

  final String id;
  final String label;
  final String optionLabel;
  final String description;

  static AudioSelectionMode fromId(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    if (normalized == 'languagepriority' ||
        normalized == 'language_priority') {
      return AudioSelectionMode.languagePriority;
    }
    return AudioSelectionMode.originalFirst;
  }
}

/// Supported audio language preference buckets for `languagePriority` mode.
enum AudioLanguageGroup {
  zh(
    id: 'zh',
    label: '中文',
    description: '国语 / 粤语 / 普通话 (zh, chi, zho)',
  ),
  ja(
    id: 'ja',
    label: '日语',
    description: '日配 / 日本语 (ja, jpn)',
  ),
  en(
    id: 'en',
    label: '英语',
    description: '英配 / English (en, eng)',
  ),
  orig(
    id: 'orig',
    label: '原声 / 默认',
    description: '媒体文件默认音轨或原声音轨',
  ),
  other(
    id: 'other',
    label: '其它',
    description: '其余语言音轨',
  );

  const AudioLanguageGroup({
    required this.id,
    required this.label,
    required this.description,
  });

  final String id;
  final String label;
  final String description;

  static AudioLanguageGroup? fromId(String raw) {
    final normalized = raw.trim().toLowerCase();
    for (final group in AudioLanguageGroup.values) {
      if (group.id == normalized) {
        return group;
      }
    }
    return null;
  }
}

@immutable
class AudioLanguagePreference {
  const AudioLanguagePreference({
    required this.group,
    required this.enabled,
  });

  final AudioLanguageGroup group;
  final bool enabled;

  AudioLanguagePreference copyWith({bool? enabled}) {
    return AudioLanguagePreference(
      group: group,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': group.id,
        'enabled': enabled,
      };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AudioLanguagePreference &&
        other.group == group &&
        other.enabled == enabled;
  }

  @override
  int get hashCode => Object.hash(group, enabled);
}

const List<AudioLanguagePreference> defaultAudioLanguagePreferences = [
  AudioLanguagePreference(group: AudioLanguageGroup.zh, enabled: true),
  AudioLanguagePreference(group: AudioLanguageGroup.ja, enabled: true),
  AudioLanguagePreference(group: AudioLanguageGroup.en, enabled: true),
  AudioLanguagePreference(group: AudioLanguageGroup.orig, enabled: true),
  AudioLanguagePreference(group: AudioLanguageGroup.other, enabled: true),
];

List<AudioLanguagePreference> parseAudioLanguagePreferences(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return List<AudioLanguagePreference>.unmodifiable(
      defaultAudioLanguagePreferences,
    );
  }
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! List) {
      return List<AudioLanguagePreference>.unmodifiable(
        defaultAudioLanguagePreferences,
      );
    }
    final result = <AudioLanguagePreference>[];
    final seen = <AudioLanguageGroup>{};
    for (final entry in decoded) {
      if (entry is String) {
        final group = AudioLanguageGroup.fromId(entry);
        if (group != null && seen.add(group)) {
          result.add(AudioLanguagePreference(group: group, enabled: true));
        }
      } else if (entry is Map) {
        final rawId = entry['id']?.toString() ?? '';
        final group = AudioLanguageGroup.fromId(rawId);
        if (group != null && seen.add(group)) {
          final enabled = entry['enabled'] is bool
              ? entry['enabled'] as bool
              : true;
          result.add(AudioLanguagePreference(group: group, enabled: enabled));
        }
      }
    }
    for (final fallback in defaultAudioLanguagePreferences) {
      if (seen.add(fallback.group)) {
        result.add(fallback);
      }
    }
    return List<AudioLanguagePreference>.unmodifiable(result);
  } catch (_) {
    return List<AudioLanguagePreference>.unmodifiable(
      defaultAudioLanguagePreferences,
    );
  }
}

String encodeAudioLanguagePreferences(List<AudioLanguagePreference> prefs) {
  return jsonEncode([for (final p in prefs) p.toJson()]);
}

List<AudioLanguagePreference> loadAudioLanguagePreferences() {
  try {
    final raw = GStorage.getSetting(SettingsKeys.preferredAudioLanguages);
    return parseAudioLanguagePreferences(raw);
  } catch (_) {
    return List<AudioLanguagePreference>.unmodifiable(
      defaultAudioLanguagePreferences,
    );
  }
}

Future<void> saveAudioLanguagePreferences(
  List<AudioLanguagePreference> prefs,
) async {
  await GStorage.putSetting(
    SettingsKeys.preferredAudioLanguages,
    encodeAudioLanguagePreferences(prefs),
  );
}

Future<void> resetAudioLanguagePreferences() async {
  await GStorage.putSetting(SettingsKeys.preferredAudioLanguages, '');
}

bool isDefaultAudioLanguagePreferences(List<AudioLanguagePreference> prefs) {
  if (prefs.length != defaultAudioLanguagePreferences.length) {
    return false;
  }
  for (var i = 0; i < prefs.length; i++) {
    if (prefs[i] != defaultAudioLanguagePreferences[i]) {
      return false;
    }
  }
  return true;
}

AudioSelectionMode parseAudioSelectionMode(String? raw) {
  return AudioSelectionMode.fromId(raw);
}

AudioSelectionMode loadAudioSelectionMode() {
  try {
    final raw = GStorage.getSetting(SettingsKeys.audioSelectionMode);
    return parseAudioSelectionMode(raw);
  } catch (_) {
    return AudioSelectionMode.originalFirst;
  }
}

Future<void> saveAudioSelectionMode(AudioSelectionMode mode) async {
  await GStorage.putSetting(SettingsKeys.audioSelectionMode, mode.id);
}

Future<void> resetAudioSelectionMode() async {
  await GStorage.putSetting(SettingsKeys.audioSelectionMode, '');
}

bool loadRememberManualAudioSelection() {
  try {
    return GStorage.getSetting(SettingsKeys.rememberManualAudioSelection);
  } catch (_) {
    return true;
  }
}

Future<void> saveRememberManualAudioSelection(bool enabled) async {
  await GStorage.putSetting(SettingsKeys.rememberManualAudioSelection, enabled);
}

Future<void> resetAudioSelectionSettings() async {
  await Future.wait([
    resetAudioSelectionMode(),
    saveRememberManualAudioSelection(true),
    resetAudioLanguagePreferences(),
  ]);
}

String summarizeAudioLanguagePreferences(List<AudioLanguagePreference> prefs) {
  final enabled = [
    for (final p in prefs)
      if (p.enabled) p.group.label,
  ];
  if (enabled.isEmpty) {
    return '保持媒体默认';
  }
  return enabled.join(' > ');
}

String summarizeAudioSelectionStrategy({
  AudioSelectionMode? mode,
  List<AudioLanguagePreference>? preferences,
}) {
  final resolvedMode = mode ?? loadAudioSelectionMode();
  if (resolvedMode == AudioSelectionMode.originalFirst) {
    return '原声优先（自动跳过配音轨）';
  }
  final resolvedPrefs = preferences ?? loadAudioLanguagePreferences();
  return '指定语言优先：${summarizeAudioLanguagePreferences(resolvedPrefs)}';
}

/// Parsed FFmpeg/MPV disposition flags for a single audio track.
@immutable
class MpvAudioTrackDisposition {
  const MpvAudioTrackDisposition({
    this.isDefault = false,
    this.isOriginal = false,
    this.isDub = false,
    this.isCommentary = false,
  });

  final bool isDefault;
  final bool isOriginal;
  final bool isDub;
  final bool isCommentary;
}

/// Optional metadata hint from external media servers (e.g. Jellyfin
/// `MediaStreams`) to supplement MPV's `AudioTrack` list during direct play.
@immutable
class PlayerAudioTrackHint {
  const PlayerAudioTrackHint({
    required this.orderIndex,
    this.streamIndex,
    this.language = '',
    this.title = '',
    this.rawTitle = '',
    this.codec = '',
    this.channels = '',
    this.isDefault = false,
    this.isOriginal = false,
    this.isDub = false,
  });

  /// 0-based ordinal among audio streams (aligns with MPV's real audio tracks).
  final int orderIndex;

  /// Server-side stream index (e.g. Jellyfin MediaStream.Index).
  final int? streamIndex;
  final String language;
  final String title;
  final String rawTitle;
  final String codec;
  final String channels;
  final bool isDefault;
  final bool isOriginal;
  final bool isDub;
}

/// Optional metadata for an external subtitle URL or local file.
@immutable
class ExternalSubtitleMeta {
  const ExternalSubtitleMeta({
    required this.title,
    this.language = '',
    this.codec = '',
    this.streamIndex,
    this.isDefault = false,
  });

  final String title;
  final String language;
  final String codec;
  final int? streamIndex;
  final bool isDefault;
}

/// Combined audio candidate merging MPV [AudioTrack] and optional server hint.
@immutable
class ResolvedAudioCandidate {
  const ResolvedAudioCandidate({
    required this.track,
    required this.orderIndex,
    this.hint,
    this.mpvIsDefault = false,
    this.mpvIsOriginal = false,
    this.mpvIsDub = false,
    this.mpvIsCommentary = false,
  });

  final AudioTrack track;
  final int orderIndex;
  final PlayerAudioTrackHint? hint;
  final bool mpvIsDefault;
  final bool mpvIsOriginal;
  final bool mpvIsDub;
  final bool mpvIsCommentary;

  String get effectiveLanguage {
    final mpvLang = track.language?.trim() ?? '';
    if (mpvLang.isNotEmpty && mpvLang.toLowerCase() != 'und') {
      return mpvLang;
    }
    final hintLang = hint?.language.trim() ?? '';
    if (hintLang.isNotEmpty) {
      return hintLang;
    }
    return mpvLang;
  }

  String get effectiveTitle {
    final mpvTitle = track.title?.trim() ?? '';
    if (mpvTitle.isNotEmpty) {
      return mpvTitle;
    }
    return hint?.title.trim() ?? '';
  }

  /// Combines MPV title, server displayTitle, and server raw Title so markers
  /// such as `dub` or `original` are never lost if only one source carries them.
  String get combinedTitleForMatching {
    final parts = <String>[];
    void addUnique(String? raw) {
      final trimmed = raw?.trim() ?? '';
      if (trimmed.isEmpty) return;
      final lower = trimmed.toLowerCase();
      for (final existing in parts) {
        if (existing.toLowerCase().contains(lower)) {
          return;
        }
      }
      parts.add(trimmed);
    }

    addUnique(track.title);
    addUnique(hint?.title);
    addUnique(hint?.rawTitle);
    return parts.join(' ');
  }

  String get effectiveCodec {
    final mpvCodec = track.codec?.trim() ?? '';
    if (mpvCodec.isNotEmpty) {
      return mpvCodec;
    }
    return hint?.codec.trim() ?? '';
  }

  bool get isDefault => mpvIsDefault || (hint?.isDefault ?? false);
  bool get isOriginalFlag => mpvIsOriginal || (hint?.isOriginal ?? false);
  bool get isDubFlag => mpvIsDub || (hint?.isDub ?? false);
  int? get jellyfinStreamIndex => hint?.streamIndex;
}

enum AudioSelectionSource {
  videoMemory,
  seriesMemory,
  originalFirst,
  languagePreference,
}

@immutable
class AudioSelectionDecision {
  const AudioSelectionDecision({
    required this.track,
    required this.source,
  });

  final AudioTrack track;
  final AudioSelectionSource source;
}

/// Pure audio & subtitle matching helper implementing:
/// - Audio priority: single-video memory > series memory > preferred language order > default (null).
/// - Subtitle priority: single-video memory > series memory > default (null).
class AudioTrackSelector {
  AudioTrackSelector._();

  static const Set<String> _zhLangCodes = {
    'zh',
    'zho',
    'chi',
    'chs',
    'cht',
    'zh-cn',
    'zh-tw',
    'zh-hk',
    'zh-sg',
    'zh-hans',
    'zh-hant',
    'zh_cn',
    'zh_tw',
    'zh_hk',
    'cmn',
    'yue',
    'cn',
    'sc',
    'tc',
  };

  static const List<String> _zhTitleKeywords = [
    '中文',
    '国语',
    '國語',
    '普通话',
    '普通話',
    '汉语',
    '漢語',
    '粤语',
    '粵語',
    '华语',
    '華語',
    '中配',
    '简体',
    '繁体',
    '简中',
    '繁中',
    'chinese',
    'mandarin',
    'cantonese',
  ];

  static final RegExp _zhAsciiTokenPattern = RegExp(
    r'(?<![a-z])(zh|zho|chi|chs|cht|cmn|yue|sc|tc|cn)(?![a-z])',
  );

  static const Set<String> _jaLangCodes = {
    'ja',
    'jpn',
    'jp',
    'ja-jp',
    'ja_jp',
  };

  static const List<String> _jaTitleKeywords = [
    '日语',
    '日語',
    '日配',
    '日音',
    '日本语',
    '日本語',
    'japanese',
    'nihongo',
  ];

  static final RegExp _jaAsciiTokenPattern = RegExp(
    r'(?<![a-z])(ja|jpn|jp)(?![a-z])',
  );

  static const Set<String> _enLangCodes = {
    'en',
    'eng',
    'en-us',
    'en-gb',
    'en-au',
    'en-ca',
    'en_us',
    'en_gb',
  };

  static const List<String> _enTitleKeywords = [
    '英语',
    '英語',
    '英文',
    '英配',
    'english',
  ];

  static final RegExp _enAsciiTokenPattern = RegExp(
    r'(?<![a-z])(en|eng)(?![a-z])',
  );

  static const List<String> _origTitleKeywords = [
    '原声',
    '原音',
    '原版',
    '默认',
    '主音轨',
    'original',
    'default',
  ];

  static const List<String> _explicitOriginalTitleKeywords = [
    '原声',
    '原音',
    '原版',
  ];

  static final RegExp _explicitOriginalAsciiPattern = RegExp(
    r'(?<![a-z])(original|orig)(?![a-z])',
  );

  static const List<String> _dubTitleKeywords = [
    '配音',
    '中配',
    '国配',
    '國配',
    '粤配',
    '粵配',
    '台配',
    '港配',
    '陆配',
    '陸配',
    '英配',
    '日配',
    '俄配',
    '韩配',
    '韓配',
    '法配',
    '德配',
    '西配',
    '译制',
    '譯製',
    '吹替',
    '吹き替え',
    'дубляж',
    'озвучка',
    'закадр',
    'doblaje',
    'doblado',
    'doublage',
  ];

  static final RegExp _dubAsciiTokenPattern = RegExp(
    r'(dubbed|dubbing|(?<![a-z])(dub|fandub|redub|overdub|voice[\s-]?over|mvo|dvo|avo)(?![a-z])|[a-z0-9_-]dub(?![a-z]))',
  );

  static const Map<String, String> _canonicalLanguageAliases = {
    'zh': 'zh',
    'zho': 'zh',
    'chi': 'zh',
    'chs': 'zh',
    'cht': 'zh',
    'cmn': 'zh',
    'yue': 'zh',
    'cn': 'zh',
    'sc': 'zh',
    'tc': 'zh',
    'chinese': 'zh',
    'mandarin': 'zh',
    'cantonese': 'zh',
    'ja': 'ja',
    'jpn': 'ja',
    'jp': 'ja',
    'japanese': 'ja',
    'en': 'en',
    'eng': 'en',
    'english': 'en',
    'ko': 'ko',
    'kor': 'ko',
    'korean': 'ko',
    'fr': 'fr',
    'fra': 'fr',
    'fre': 'fr',
    'french': 'fr',
    'de': 'de',
    'deu': 'de',
    'ger': 'de',
    'german': 'de',
    'es': 'es',
    'spa': 'es',
    'spanish': 'es',
    'ru': 'ru',
    'rus': 'ru',
    'russian': 'ru',
    'it': 'it',
    'ita': 'it',
    'italian': 'it',
    'pt': 'pt',
    'por': 'pt',
    'portuguese': 'pt',
    'th': 'th',
    'tha': 'th',
    'thai': 'th',
    'vi': 'vi',
    'vie': 'vi',
    'vietnamese': 'vi',
    'hi': 'hi',
    'hin': 'hi',
    'hindi': 'hi',
    'ar': 'ar',
    'ara': 'ar',
    'arabic': 'ar',
    'nl': 'nl',
    'nld': 'nl',
    'dut': 'nl',
    'dutch': 'nl',
    'sv': 'sv',
    'swe': 'sv',
    'swedish': 'sv',
    'no': 'no',
    'nor': 'no',
    'nob': 'no',
    'nno': 'no',
    'norwegian': 'no',
    'da': 'da',
    'dan': 'da',
    'danish': 'da',
    'fi': 'fi',
    'fin': 'fi',
    'finnish': 'fi',
    'pl': 'pl',
    'pol': 'pl',
    'polish': 'pl',
    'tr': 'tr',
    'tur': 'tr',
    'turkish': 'tr',
    'uk': 'uk',
    'ukr': 'uk',
    'ukrainian': 'uk',
    'cs': 'cs',
    'ces': 'cs',
    'cze': 'cs',
    'czech': 'cs',
    'el': 'el',
    'ell': 'el',
    'gre': 'el',
    'greek': 'el',
    'he': 'he',
    'heb': 'he',
    'hebrew': 'he',
    'id': 'id',
    'ind': 'id',
    'indonesian': 'id',
    'ms': 'ms',
    'msa': 'ms',
    'may': 'ms',
    'malay': 'ms',
    'fa': 'fa',
    'fas': 'fa',
    'per': 'fa',
    'persian': 'fa',
    'ro': 'ro',
    'ron': 'ro',
    'rum': 'ro',
    'romanian': 'ro',
    'hu': 'hu',
    'hun': 'hu',
    'hungarian': 'hu',
  };

  static const Set<String> _unknownLanguageTokens = {
    'und',
    'unknown',
    'none',
    'mul',
    'zxx',
  };

  static const Map<String, List<String>> _otherTitleLanguageHints = {
    'es': ['spanish', 'español', 'espanol', '西班牙语', '西班牙語'],
    'ru': ['russian', 'русский', '俄语', '俄語', '俄配'],
    'ko': ['korean', '한국어', '韩语', '韓語', '韩配', '韓配'],
    'fr': ['french', 'français', 'francais', '法语', '法語', '法配'],
    'de': ['german', 'deutsch', '德语', '德語', '德配'],
    'it': ['italian', 'italiano', '意大利语', '義大利語'],
    'pt': ['portuguese', 'português', 'portugues', '葡萄牙语', '葡萄牙語'],
  };

  static const List<String> _commentaryKeywords = [
    'commentary',
    'audio description',
    'descriptive',
    '评论',
    '評論',
    '副音轨',
    '解说',
    '解說',
    '导演评论',
    '副聲道',
  ];

  /// Parses MPV's `track-list` JSON (or FFprobe-style stream JSON with
  /// `disposition`) into per-track disposition flags keyed by audio track ID.
  static Map<String, MpvAudioTrackDisposition> parseMpvTrackListDispositions(
    String rawJson,
  ) {
    final trimmed = rawJson.trim();
    if (trimmed.isEmpty) {
      return const {};
    }
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! List) {
        return const {};
      }
      bool readFlag(Map<dynamic, dynamic> item, String key, [String? dispKey]) {
        final direct = item[key];
        if (direct == true || direct == 1 || direct == '1') {
          return true;
        }
        final disp = item['disposition'];
        if (disp is Map) {
          final val = disp[dispKey ?? key];
          if (val == true || val == 1 || val == '1') {
            return true;
          }
        }
        return false;
      }

      final result = <String, MpvAudioTrackDisposition>{};
      for (final item in decoded) {
        if (item is! Map) {
          continue;
        }
        final type = (item['type'] ?? item['codec_type'])
            ?.toString()
            .trim()
            .toLowerCase();
        if (type != 'audio' || item['id'] == null) {
          continue;
        }
        final id = item['id'].toString();
        result[id] = MpvAudioTrackDisposition(
          isDefault: readFlag(item, 'default'),
          isOriginal: readFlag(item, 'original'),
          isDub: readFlag(item, 'dub'),
          isCommentary:
              readFlag(item, 'commentary', 'comment') ||
              readFlag(item, 'comment'),
        );
      }
      return result;
    } catch (_) {
      return const {};
    }
  }

  static List<ResolvedAudioCandidate> buildCandidates(
    List<AudioTrack> tracks, {
    List<PlayerAudioTrackHint> hints = const [],
    Set<String> mpvDefaultTrackIds = const {},
    Map<String, MpvAudioTrackDisposition> mpvDispositions = const {},
  }) {
    final realTracks = [
      for (final track in tracks)
        if (track.id.isNotEmpty && track.id != 'auto' && track.id != 'no')
          track,
    ];
    final hintByOrder = <int, PlayerAudioTrackHint>{
      for (final hint in hints) hint.orderIndex: hint,
    };

    final candidates = <ResolvedAudioCandidate>[];
    for (var i = 0; i < realTracks.length; i++) {
      final track = realTracks[i];
      final hint = hintByOrder[i] ?? (i < hints.length ? hints[i] : null);
      final disp = mpvDispositions[track.id];
      candidates.add(
        ResolvedAudioCandidate(
          track: track,
          orderIndex: i,
          hint: hint,
          mpvIsDefault:
              mpvDefaultTrackIds.contains(track.id) || (disp?.isDefault ?? false),
          mpvIsOriginal: disp?.isOriginal ?? false,
          mpvIsDub: disp?.isDub ?? false,
          mpvIsCommentary: disp?.isCommentary ?? false,
        ),
      );
    }
    return candidates;
  }

  /// Normalizes ISO 639-1 / ISO 639-2 / BCP-47 / common language names to a
  /// canonical lowercase primary code (e.g. `zh`, `ja`, `en`, `es`, `ru`).
  static String normalizeLanguageCode(String? raw) {
    final trimmed = (raw ?? '').trim().toLowerCase();
    if (trimmed.isEmpty || _unknownLanguageTokens.contains(trimmed)) {
      return '';
    }
    final exact = _canonicalLanguageAliases[trimmed];
    if (exact != null) {
      return exact;
    }
    final primary = trimmed.split(RegExp(r'[-_\s]')).first;
    if (primary.isEmpty || _unknownLanguageTokens.contains(primary)) {
      return '';
    }
    return _canonicalLanguageAliases[primary] ?? primary;
  }

  /// Infers a candidate's canonical language code from its metadata language
  /// first, falling back to title keywords only when language metadata is empty
  /// or `und`.
  static String candidateCanonicalLanguage(ResolvedAudioCandidate candidate) {
    final normalized = normalizeLanguageCode(candidate.effectiveLanguage);
    if (normalized.isNotEmpty) {
      return normalized;
    }
    final title = candidate.combinedTitleForMatching;
    if (title.isEmpty) {
      return '';
    }
    final group = classifyLanguage(language: '', title: title);
    switch (group) {
      case AudioLanguageGroup.zh:
        return 'zh';
      case AudioLanguageGroup.ja:
        return 'ja';
      case AudioLanguageGroup.en:
        return 'en';
      case AudioLanguageGroup.orig:
      case AudioLanguageGroup.other:
        final lower = title.toLowerCase();
        for (final entry in _otherTitleLanguageHints.entries) {
          for (final kw in entry.value) {
            if (lower.contains(kw)) {
              return entry.key;
            }
          }
        }
        return '';
    }
  }

  static bool matchesNormalizedLanguage(
    ResolvedAudioCandidate candidate,
    String normalizedLanguage,
  ) {
    if (normalizedLanguage.isEmpty) {
      return false;
    }
    return candidateCanonicalLanguage(candidate) == normalizedLanguage;
  }

  static bool isDubTitle(String title) {
    final lower = title.trim().toLowerCase();
    if (lower.isEmpty) {
      return false;
    }
    for (final kw in _dubTitleKeywords) {
      if (lower.contains(kw)) {
        return true;
      }
    }
    return _dubAsciiTokenPattern.hasMatch(lower);
  }

  static bool isDubCandidate(ResolvedAudioCandidate candidate) {
    return candidate.isDubFlag || isDubTitle(candidate.combinedTitleForMatching);
  }

  static bool isExplicitOriginalCandidate(ResolvedAudioCandidate candidate) {
    if (candidate.isOriginalFlag) {
      return true;
    }
    if (isDubCandidate(candidate)) {
      return false;
    }
    final lower = candidate.combinedTitleForMatching.trim().toLowerCase();
    if (lower.isEmpty) {
      return false;
    }
    for (final kw in _explicitOriginalTitleKeywords) {
      if (lower.contains(kw)) {
        return true;
      }
    }
    return _explicitOriginalAsciiPattern.hasMatch(lower);
  }

  static bool isCommentaryCandidate(ResolvedAudioCandidate candidate) {
    return candidate.mpvIsCommentary ||
        isCommentary(candidate.combinedTitleForMatching);
  }

  /// Classifies a track into [AudioLanguageGroup.zh], [AudioLanguageGroup.ja],
  /// [AudioLanguageGroup.en], or [AudioLanguageGroup.other].
  static AudioLanguageGroup classifyLanguage({
    String? language,
    String? title,
  }) {
    final lang = (language ?? '').trim().toLowerCase();
    final titleLower = (title ?? '').trim().toLowerCase();

    if (_matchesChinese(lang, titleLower)) {
      return AudioLanguageGroup.zh;
    }
    if (_matchesJapanese(lang, titleLower)) {
      return AudioLanguageGroup.ja;
    }
    if (_matchesEnglish(lang, titleLower)) {
      return AudioLanguageGroup.en;
    }
    return AudioLanguageGroup.other;
  }

  static bool isCommentary(String title) {
    final lower = title.trim().toLowerCase();
    if (lower.isEmpty) return false;
    for (final kw in _commentaryKeywords) {
      if (lower.contains(kw)) {
        return true;
      }
    }
    return false;
  }

  static bool _matchesChinese(String lang, String titleLower) {
    if (_zhLangCodes.contains(lang) || lang.startsWith('zh-')) {
      return true;
    }
    for (final kw in _zhTitleKeywords) {
      if (titleLower.contains(kw)) {
        return true;
      }
    }
    return _zhAsciiTokenPattern.hasMatch(titleLower);
  }

  static bool _matchesJapanese(String lang, String titleLower) {
    if (_jaLangCodes.contains(lang) || lang.startsWith('ja-')) {
      return true;
    }
    for (final kw in _jaTitleKeywords) {
      if (titleLower.contains(kw)) {
        return true;
      }
    }
    return _jaAsciiTokenPattern.hasMatch(titleLower);
  }

  static bool _matchesEnglish(String lang, String titleLower) {
    if (_enLangCodes.contains(lang) || lang.startsWith('en-')) {
      return true;
    }
    for (final kw in _enTitleKeywords) {
      if (titleLower.contains(kw)) {
        return true;
      }
    }
    return _enAsciiTokenPattern.hasMatch(titleLower);
  }

  static bool _matchesOriginalHint(ResolvedAudioCandidate candidate) {
    if (candidate.isDefault) {
      return true;
    }
    final titleLower = candidate.effectiveTitle.toLowerCase();
    for (final kw in _origTitleKeywords) {
      if (titleLower.contains(kw)) {
        return true;
      }
    }
    return false;
  }

  /// Resolves the best audio track according to:
  /// 1. [memory.videoAudio] (when [rememberManualSelection] is true)
  /// 2. [memory.seriesAudio] (when [rememberManualSelection] is true)
  /// 3. Global [mode]:
  ///    - [AudioSelectionMode.originalFirst] (default):
  ///      1) default / original marker consistent with [originalLanguage]
  ///      2) track language == [originalLanguage]
  ///      3) Japanese or English
  ///      4) first track not marked as dub
  ///      5) fallback: first eligible track
  ///      (Any track marked as dub whose language conflicts with the original
  ///      language is excluded from all steps.)
  ///    - [AudioSelectionMode.languagePriority]:
  ///      existing ordered [preferences] list.
  /// Returns `null` when no rule matches (caller keeps existing default track).
  static AudioSelectionDecision? select({
    required List<ResolvedAudioCandidate> candidates,
    AudioSelectionMode mode = AudioSelectionMode.originalFirst,
    List<AudioLanguagePreference> preferences = defaultAudioLanguagePreferences,
    String? originalLanguage,
    ResolvedPlaybackMemory? memory,
    bool rememberManualSelection = true,
  }) {
    if (rememberManualSelection) {
      final videoAudio = memory?.videoAudio;
      if (videoAudio != null && !videoAudio.isEmpty) {
        if (videoAudio.disabled) {
          return AudioSelectionDecision(
            track: AudioTrack.no(),
            source: AudioSelectionSource.videoMemory,
          );
        }
        final matched = _matchAudioMemory(
          candidates,
          videoAudio,
          allowExactTrackId: true,
        );
        if (matched != null) {
          return AudioSelectionDecision(
            track: matched.track,
            source: AudioSelectionSource.videoMemory,
          );
        }
      }

      final seriesAudio = memory?.seriesAudio;
      if (seriesAudio != null && !seriesAudio.isEmpty) {
        if (seriesAudio.disabled) {
          return AudioSelectionDecision(
            track: AudioTrack.no(),
            source: AudioSelectionSource.seriesMemory,
          );
        }
        final matched = _matchAudioMemory(
          candidates,
          seriesAudio,
          allowExactTrackId: false,
        );
        if (matched != null) {
          return AudioSelectionDecision(
            track: matched.track,
            source: AudioSelectionSource.seriesMemory,
          );
        }
      }
    }

    if (candidates.isEmpty) {
      return null;
    }

    if (mode == AudioSelectionMode.originalFirst) {
      return _selectOriginalFirst(
        candidates,
        originalLanguage: originalLanguage,
      );
    }

    for (final pref in preferences) {
      if (!pref.enabled) {
        continue;
      }
      final matched = _matchByLanguageGroup(candidates, pref.group);
      if (matched != null) {
        return AudioSelectionDecision(
          track: matched.track,
          source: AudioSelectionSource.languagePreference,
        );
      }
    }

    return null;
  }

  static AudioSelectionDecision? _selectOriginalFirst(
    List<ResolvedAudioCandidate> candidates, {
    String? originalLanguage,
  }) {
    if (candidates.isEmpty) {
      return null;
    }

    final normalizedOrigLang = normalizeLanguageCode(originalLanguage);
    final hasOriginalLang = normalizedOrigLang.isNotEmpty;

    bool isExcludedDub(ResolvedAudioCandidate candidate) {
      if (!isDubCandidate(candidate)) {
        return false;
      }
      if (isExplicitOriginalCandidate(candidate)) {
        return false;
      }
      if (hasOriginalLang &&
          matchesNormalizedLanguage(candidate, normalizedOrigLang)) {
        return false;
      }
      return true;
    }

    final eligible = [
      for (final c in candidates)
        if (!isExcludedDub(c)) c,
    ];
    if (eligible.isEmpty) {
      return null;
    }

    // Step 1: default or original marker/association.
    // When originalLanguage is known (e.g. Jellyfin OriginalLanguage), ignore
    // IsDefault/original flags on tracks whose language contradicts it.
    final step1Original = <ResolvedAudioCandidate>[];
    final step1Default = <ResolvedAudioCandidate>[];
    for (final c in eligible) {
      final isExplicitOrig = isExplicitOriginalCandidate(c);
      final isDef = c.isDefault;
      if (!isExplicitOrig && !isDef) {
        continue;
      }
      if (hasOriginalLang) {
        final trackLang = candidateCanonicalLanguage(c);
        if (trackLang.isNotEmpty && trackLang != normalizedOrigLang) {
          continue;
        }
      }
      if (isExplicitOrig) {
        step1Original.add(c);
      } else {
        step1Default.add(c);
      }
    }
    if (step1Original.isNotEmpty) {
      return AudioSelectionDecision(
        track: _preferPrimaryTrack(step1Original).track,
        source: AudioSelectionSource.originalFirst,
      );
    }
    if (step1Default.isNotEmpty) {
      return AudioSelectionDecision(
        track: _preferPrimaryTrack(step1Default).track,
        source: AudioSelectionSource.originalFirst,
      );
    }

    // Step 2: track language == media's original language.
    if (hasOriginalLang) {
      final origLangMatches = [
        for (final c in eligible)
          if (matchesNormalizedLanguage(c, normalizedOrigLang)) c,
      ];
      if (origLangMatches.isNotEmpty) {
        return AudioSelectionDecision(
          track: _preferPrimaryTrack(origLangMatches).track,
          source: AudioSelectionSource.originalFirst,
        );
      }
    }

    // Step 3: track language is Japanese or English.
    final jaOrEnMatches = [
      for (final c in eligible)
        if (_isJapaneseOrEnglish(c)) c,
    ];
    if (jaOrEnMatches.isNotEmpty) {
      return AudioSelectionDecision(
        track: _preferPrimaryTrack(jaOrEnMatches).track,
        source: AudioSelectionSource.originalFirst,
      );
    }

    // Step 4: first track not marked as dub.
    final nonDubMatches = [
      for (final c in eligible)
        if (!isDubCandidate(c)) c,
    ];
    if (nonDubMatches.isNotEmpty) {
      return AudioSelectionDecision(
        track: _preferPrimaryTrack(nonDubMatches).track,
        source: AudioSelectionSource.originalFirst,
      );
    }

    // Step 5: fallback to first eligible track.
    return AudioSelectionDecision(
      track: eligible.first.track,
      source: AudioSelectionSource.originalFirst,
    );
  }

  static bool _isJapaneseOrEnglish(ResolvedAudioCandidate candidate) {
    final lang = candidateCanonicalLanguage(candidate);
    return lang == 'ja' || lang == 'en';
  }

  static ResolvedAudioCandidate? _matchAudioMemory(
    List<ResolvedAudioCandidate> candidates,
    AudioMemoryRecord record, {
    required bool allowExactTrackId,
  }) {
    if (candidates.isEmpty) {
      return null;
    }

    if (allowExactTrackId && record.jellyfinStreamIndex != null) {
      for (final c in candidates) {
        if (c.jellyfinStreamIndex == record.jellyfinStreamIndex) {
          return c;
        }
      }
    }

    final targetLang = (record.trackLanguage ?? '').trim().toLowerCase();
    final targetTitle = (record.trackTitle ?? '').trim().toLowerCase();
    final targetCodec = (record.trackCodec ?? '').trim().toLowerCase();
    final targetGroup = (targetLang.isNotEmpty || targetTitle.isNotEmpty)
        ? classifyLanguage(language: targetLang, title: targetTitle)
        : null;

    if (allowExactTrackId &&
        record.trackId != null &&
        record.trackId!.isNotEmpty) {
      for (final c in candidates) {
        if (c.track.id == record.trackId) {
          return c;
        }
      }
    }

    // Best-score matching for series inheritance or when track IDs shifted.
    ResolvedAudioCandidate? best;
    var bestScore = 0;
    for (final c in candidates) {
      var score = 0;
      final cLang = c.effectiveLanguage.toLowerCase();
      final cTitle = c.effectiveTitle.toLowerCase();
      final cCodec = c.effectiveCodec.toLowerCase();

      if (targetTitle.isNotEmpty && cTitle == targetTitle) {
        score += 50;
      } else if (targetTitle.isNotEmpty &&
          cTitle.isNotEmpty &&
          (cTitle.contains(targetTitle) || targetTitle.contains(cTitle))) {
        score += 25;
      }

      if (targetLang.isNotEmpty && cLang == targetLang) {
        score += 40;
      } else if (targetGroup != null &&
          targetGroup != AudioLanguageGroup.other &&
          classifyLanguage(language: cLang, title: cTitle) == targetGroup) {
        score += 30;
      }

      if (score > 0 && targetCodec.isNotEmpty && cCodec == targetCodec) {
        score += 10;
      }

      if (score > 0 &&
          !allowExactTrackId &&
          record.trackId != null &&
          c.track.id == record.trackId) {
        score += 5;
      }

      if (score > bestScore) {
        bestScore = score;
        best = c;
      }
    }

    if (best != null && bestScore >= 25) {
      return best;
    }

    // Fallback when series tracks had no language/title metadata at all:
    // match by ordinal trackId only if remembered track also lacked metadata.
    if (!allowExactTrackId &&
        targetLang.isEmpty &&
        targetTitle.isEmpty &&
        record.trackId != null &&
        record.trackId!.isNotEmpty) {
      for (final c in candidates) {
        if (c.track.id == record.trackId) {
          return c;
        }
      }
    }

    return null;
  }

  static ResolvedAudioCandidate? _matchByLanguageGroup(
    List<ResolvedAudioCandidate> candidates,
    AudioLanguageGroup group,
  ) {
    if (candidates.isEmpty) {
      return null;
    }

    if (group == AudioLanguageGroup.orig) {
      final explicit = [
        for (final c in candidates)
          if (_matchesOriginalHint(c)) c,
      ];
      if (explicit.isNotEmpty) {
        return _preferPrimaryTrack(explicit);
      }
      // Fall back to the container's first non-commentary audio track.
      return _preferPrimaryTrack(candidates);
    }

    if (group == AudioLanguageGroup.other) {
      final nonMajor = [
        for (final c in candidates)
          if (classifyLanguage(
                language: c.effectiveLanguage,
                title: c.effectiveTitle,
              ) ==
              AudioLanguageGroup.other)
            c,
      ];
      if (nonMajor.isNotEmpty) {
        return _preferPrimaryTrack(nonMajor);
      }
      return null;
    }

    final matched = [
      for (final c in candidates)
        if (classifyLanguage(
              language: c.effectiveLanguage,
              title: c.effectiveTitle,
            ) ==
            group)
          c,
    ];
    if (matched.isEmpty) {
      return null;
    }
    return _preferPrimaryTrack(matched);
  }

  static ResolvedAudioCandidate _preferPrimaryTrack(
    List<ResolvedAudioCandidate> pool,
  ) {
    final nonCommentary = [
      for (final c in pool)
        if (!isCommentaryCandidate(c)) c,
    ];
    final effectivePool = nonCommentary.isNotEmpty ? nonCommentary : pool;
    for (final c in effectivePool) {
      if (c.isDefault) {
        return c;
      }
    }
    return effectivePool.first;
  }
}

/// Pure matcher for restoring remembered subtitle tracks (embedded or external).
class SubtitleTrackSelector {
  SubtitleTrackSelector._();

  /// Matches an embedded/loaded MPV [SubtitleTrack] against [memory].
  static SubtitleTrack? matchTrack(
    List<SubtitleTrack> tracks,
    SubtitleMemoryRecord memory, {
    required bool allowExactTrackId,
    Map<String, String> externalPathByTrackId = const {},
    Map<String, ExternalSubtitleMeta> externalMetaByPath = const {},
  }) {
    if (memory.disabled == true) {
      return SubtitleTrack.no();
    }

    final realTracks = [
      for (final t in tracks)
        if (t.id.isNotEmpty && t.id != 'auto' && t.id != 'no') t,
    ];
    if (realTracks.isEmpty) {
      return null;
    }

    if (allowExactTrackId && memory.externalStreamIndex != null) {
      for (final t in realTracks) {
        final path = externalPathByTrackId[t.id];
        final meta = path != null ? externalMetaByPath[path] : null;
        if (meta?.streamIndex == memory.externalStreamIndex) {
          return t;
        }
      }
    }

    if (allowExactTrackId &&
        memory.externalPath != null &&
        memory.externalPath!.isNotEmpty) {
      final sanitizedTarget =
          SubtitleMemoryRecord.sanitizeExternalSubtitleRef(
        memory.externalPath!,
      );
      for (final t in realTracks) {
        final path = externalPathByTrackId[t.id];
        if (path != null &&
            SubtitleMemoryRecord.sanitizeExternalSubtitleRef(path) ==
                sanitizedTarget) {
          return t;
        }
      }
    }

    if (allowExactTrackId &&
        memory.trackId != null &&
        memory.trackId!.isNotEmpty) {
      for (final t in realTracks) {
        if (t.id == memory.trackId) {
          return t;
        }
      }
    }

    final targetTitle =
        (memory.externalTitle ?? memory.trackTitle ?? '').trim().toLowerCase();
    final targetLang = (memory.trackLanguage ?? '').trim().toLowerCase();
    final targetCodec = (memory.trackCodec ?? '').trim().toLowerCase();
    final targetGroup = (targetLang.isNotEmpty || targetTitle.isNotEmpty)
        ? AudioTrackSelector.classifyLanguage(
            language: targetLang,
            title: targetTitle,
          )
        : null;

    SubtitleTrack? best;
    var bestScore = 0;
    for (final t in realTracks) {
      final path = externalPathByTrackId[t.id];
      final meta = path != null ? externalMetaByPath[path] : null;
      final tTitle = (meta?.title.isNotEmpty == true
              ? meta!.title
              : (t.title ?? ''))
          .trim()
          .toLowerCase();
      final tLang = (meta?.language.isNotEmpty == true
              ? meta!.language
              : (t.language ?? ''))
          .trim()
          .toLowerCase();
      final tCodec = (meta?.codec.isNotEmpty == true
              ? meta!.codec
              : (t.codec ?? ''))
          .trim()
          .toLowerCase();

      var score = 0;
      if (targetTitle.isNotEmpty && tTitle == targetTitle) {
        score += 50;
      } else if (targetTitle.isNotEmpty &&
          tTitle.isNotEmpty &&
          (tTitle.contains(targetTitle) || targetTitle.contains(tTitle))) {
        score += 25;
      }

      if (targetLang.isNotEmpty && tLang == targetLang) {
        score += 40;
      } else if (targetGroup != null &&
          targetGroup != AudioLanguageGroup.other &&
          AudioTrackSelector.classifyLanguage(
                language: tLang,
                title: tTitle,
              ) ==
              targetGroup) {
        score += 30;
      }

      if (score > 0 && targetCodec.isNotEmpty && tCodec == targetCodec) {
        score += 10;
      }

      if (score > bestScore) {
        bestScore = score;
        best = t;
      }
    }

    return bestScore >= 25 ? best : null;
  }

  /// Picks the best external subtitle path from [candidatePaths] matching
  /// [memory] (used to reorder auto-mount candidates before mounting).
  static String? matchExternalSubtitlePath(
    List<String> candidatePaths,
    SubtitleMemoryRecord memory, {
    required bool allowExactPath,
    Map<String, ExternalSubtitleMeta> metaByPath = const {},
  }) {
    if (candidatePaths.isEmpty || memory.disabled == true) {
      return null;
    }

    if (allowExactPath && memory.externalStreamIndex != null) {
      for (final path in candidatePaths) {
        if (metaByPath[path]?.streamIndex == memory.externalStreamIndex) {
          return path;
        }
      }
    }

    if (allowExactPath &&
        memory.externalPath != null &&
        memory.externalPath!.isNotEmpty) {
      final sanitizedTarget =
          SubtitleMemoryRecord.sanitizeExternalSubtitleRef(
        memory.externalPath!,
      );
      for (final path in candidatePaths) {
        if (SubtitleMemoryRecord.sanitizeExternalSubtitleRef(path) ==
            sanitizedTarget) {
          return path;
        }
      }
    }

    final targetTitle =
        (memory.externalTitle ?? memory.trackTitle ?? '').trim().toLowerCase();
    final targetLang = (memory.trackLanguage ?? '').trim().toLowerCase();
    final targetCodec = (memory.trackCodec ?? '').trim().toLowerCase();
    if (targetTitle.isEmpty && targetLang.isEmpty) {
      return null;
    }

    final targetGroup = AudioTrackSelector.classifyLanguage(
      language: targetLang,
      title: targetTitle,
    );

    String? best;
    var bestScore = 0;
    for (final path in candidatePaths) {
      final meta = metaByPath[path];
      final title = (meta?.title ?? path).trim().toLowerCase();
      final lang = (meta?.language ?? '').trim().toLowerCase();
      final codec = (meta?.codec ?? '').trim().toLowerCase();
      var score = 0;
      if (targetTitle.isNotEmpty && title == targetTitle) {
        score += 50;
      } else if (targetTitle.isNotEmpty &&
          (title.contains(targetTitle) || targetTitle.contains(title))) {
        score += 25;
      }
      if (targetLang.isNotEmpty && lang == targetLang) {
        score += 40;
      } else if (targetGroup != AudioLanguageGroup.other &&
          AudioTrackSelector.classifyLanguage(language: lang, title: title) ==
              targetGroup) {
        score += 30;
      }
      if (score > 0 && targetCodec.isNotEmpty && codec == targetCodec) {
        score += 10;
      }
      if (score > bestScore) {
        bestScore = score;
        best = path;
      }
    }

    return bestScore >= 25 ? best : null;
  }
}
