import 'dart:io';

import 'package:kazumi/services/logging/logger.dart';
import 'package:path/path.dart' as p;

class DiscoveredSubtitle {
  const DiscoveredSubtitle({
    required this.path,
    required this.fileName,
    required this.priority,
  });

  final String path;
  final String fileName;
  final int priority;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is DiscoveredSubtitle &&
        other.path == path &&
        other.fileName == fileName &&
        other.priority == priority;
  }

  @override
  int get hashCode => Object.hash(path, fileName, priority);

  @override
  String toString() {
    return 'DiscoveredSubtitle(path: $path, fileName: $fileName, priority: $priority)';
  }
}

class _SubtitleCandidate {
  const _SubtitleCandidate({
    required this.subtitle,
    required this.isChinese,
  });

  final DiscoveredSubtitle subtitle;
  final bool isChinese;
}

class LocalSubtitleService {
  LocalSubtitleService._();

  static const List<String> autoDiscoveryExtensions = [
    '.ass',
    '.srt',
    '.ssa',
    '.vtt',
  ];

  static const Set<String> _chineseLanguageTags = {
    'zh',
    'chs',
    'sc',
    'cht',
    'tc',
    'cn',
    'hans',
    'hant',
    'jpsc',
    'jptc',
    'gb',
    'big5',
    'chi',
    '简体',
    '繁中',
    '简日',
    '繁日',
    '简中',
    '繁体',
  };

  static const List<String> _chineseSubstringTags = [
    '简体',
    '繁中',
    '简日',
    '繁日',
    '简中',
    '繁体',
  ];

  static final RegExp _tokenSplitter = RegExp(r'[^a-z0-9\u4e00-\u9fff]+');

  /// Scans [videoFilePath]'s parent directory for same-basename external subtitle files.
  /// Priority order (lower = higher priority):
  /// 0: exact stem + .ass
  /// 1: exact stem + .srt
  /// 2: exact stem + .ssa / .vtt
  /// 3: stem + '.' + suffix + .ass (e.g. movie.zh.ass, movie.chs.ass, movie.sc.ass)
  /// 4: stem + '.' + suffix + .srt
  /// 5: stem + '.' + suffix + .ssa / .vtt
  /// Matching is case-insensitive on stem and extension.
  /// Never throws; returns [] if [videoFilePath] is null, empty, content://, or directory cannot be listed.
  static Future<List<DiscoveredSubtitle>> discoverSiblingSubtitles(
    String? videoFilePath,
  ) async {
    final resolvedVideoPath = _resolveLocalPath(videoFilePath);
    if (resolvedVideoPath == null) {
      return <DiscoveredSubtitle>[];
    }

    final parentDirPath = p.dirname(resolvedVideoPath);
    final videoStem = p.basenameWithoutExtension(resolvedVideoPath);
    if (parentDirPath.isEmpty || videoStem.isEmpty) {
      return <DiscoveredSubtitle>[];
    }

    final lowerStem = videoStem.toLowerCase();
    final stemPrefix = '$lowerStem.';
    final videoKey = _dedupeKey(resolvedVideoPath);
    final candidates = <_SubtitleCandidate>[];

    try {
      final parentDir = Directory(parentDirPath);
      if (!await parentDir.exists()) {
        return <DiscoveredSubtitle>[];
      }

      await for (final entity in parentDir.list()) {
        if (entity is! File) {
          continue;
        }
        if (_dedupeKey(entity.path) == videoKey) {
          continue;
        }

        final fileName = p.basename(entity.path);
        final extension = p.extension(fileName).toLowerCase();
        if (!autoDiscoveryExtensions.contains(extension)) {
          continue;
        }

        final lowerFileStem = p.basenameWithoutExtension(fileName).toLowerCase();
        int? priority;
        var isChinese = false;

        if (lowerFileStem == lowerStem) {
          priority = _exactPriorityForExtension(extension);
        } else if (lowerFileStem.startsWith(stemPrefix) &&
            lowerFileStem.length > stemPrefix.length) {
          final suffix = lowerFileStem.substring(stemPrefix.length);
          if (suffix.trim().isEmpty) {
            continue;
          }
          priority = _suffixPriorityForExtension(extension);
          isChinese = _hasChineseLanguageTag(suffix);
        } else {
          continue;
        }

        candidates.add(
          _SubtitleCandidate(
            subtitle: DiscoveredSubtitle(
              path: entity.path,
              fileName: fileName,
              priority: priority,
            ),
            isChinese: isChinese,
          ),
        );
      }
    } on FileSystemException catch (error) {
      KazumiLogger().w(
        'LocalSubtitleService: failed to scan directory "$parentDirPath"',
        error: error,
      );
      return <DiscoveredSubtitle>[];
    } catch (error) {
      KazumiLogger().w(
        'LocalSubtitleService: unexpected error scanning "$parentDirPath"',
        error: error,
      );
      return <DiscoveredSubtitle>[];
    }

    candidates.sort((a, b) {
      final priorityCompare = a.subtitle.priority.compareTo(b.subtitle.priority);
      if (priorityCompare != 0) {
        return priorityCompare;
      }

      final chineseCompare =
          (a.isChinese ? 0 : 1).compareTo(b.isChinese ? 0 : 1);
      if (chineseCompare != 0) {
        return chineseCompare;
      }

      final lowerNameCompare = a.subtitle.fileName
          .toLowerCase()
          .compareTo(b.subtitle.fileName.toLowerCase());
      if (lowerNameCompare != 0) {
        return lowerNameCompare;
      }

      return a.subtitle.fileName.compareTo(b.subtitle.fileName);
    });

    return [
      for (final candidate in candidates) candidate.subtitle,
    ];
  }

  /// Returns ordered, deduplicated list of existing local subtitle file paths to mount:
  /// 1. [preferredSubtitlePath] first if non-empty and the file exists
  /// 2. All discovered sibling subtitles sorted by priority (then filename).
  static Future<List<String>> resolveAutoMountSubtitles({
    required String? videoFilePath,
    String? preferredSubtitlePath,
  }) async {
    final resolved = <String>[];
    final seen = <String>{};

    final localPreferred = _resolveLocalPath(preferredSubtitlePath);
    if (localPreferred != null) {
      try {
        if (await File(localPreferred).exists()) {
          final key = _dedupeKey(localPreferred);
          if (seen.add(key)) {
            resolved.add(localPreferred);
          }
        }
      } on FileSystemException catch (error) {
        KazumiLogger().w(
          'LocalSubtitleService: failed to inspect preferred subtitle "$localPreferred"',
          error: error,
        );
      } catch (error) {
        KazumiLogger().w(
          'LocalSubtitleService: unexpected error inspecting preferred subtitle "$localPreferred"',
          error: error,
        );
      }
    }

    final discovered = await discoverSiblingSubtitles(videoFilePath);
    for (final subtitle in discovered) {
      final key = _dedupeKey(subtitle.path);
      if (seen.add(key)) {
        resolved.add(subtitle.path);
      }
    }

    return resolved;
  }

  static int _exactPriorityForExtension(String extension) {
    return switch (extension) {
      '.ass' => 0,
      '.srt' => 1,
      _ => 2,
    };
  }

  static int _suffixPriorityForExtension(String extension) {
    return switch (extension) {
      '.ass' => 3,
      '.srt' => 4,
      _ => 5,
    };
  }

  static bool _hasChineseLanguageTag(String lowerSuffix) {
    final tokens = lowerSuffix.split(_tokenSplitter);
    for (final token in tokens) {
      if (token.isEmpty) {
        continue;
      }
      if (_chineseLanguageTags.contains(token)) {
        return true;
      }
      for (final tag in _chineseSubstringTags) {
        if (token.contains(tag)) {
          return true;
        }
      }
    }
    return false;
  }

  static String? _resolveLocalPath(String? rawPath) {
    if (rawPath == null) {
      return null;
    }
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) {
      return null;
    }

    final lower = trimmed.toLowerCase();
    if (lower.startsWith('content://') ||
        lower.startsWith('http://') ||
        lower.startsWith('https://')) {
      return null;
    }

    if (lower.startsWith('file://')) {
      try {
        final filePath = Uri.parse(trimmed).toFilePath();
        return filePath.trim().isEmpty ? null : filePath;
      } catch (_) {
        return null;
      }
    }

    return trimmed;
  }

  static String _dedupeKey(String filePath) {
    final normalized = p.normalize(filePath);
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }
}
