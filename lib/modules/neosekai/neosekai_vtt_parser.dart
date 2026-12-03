import 'package:flutter/foundation.dart';

/// A single timed subtitle cue parsed from WebVTT, SRT, or LRC text.
@immutable
class NeoSekaiSubtitleCue {
  const NeoSekaiSubtitleCue({
    required this.start,
    required this.end,
    required this.text,
  });

  final Duration start;
  final Duration end;
  final String text;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is NeoSekaiSubtitleCue &&
            other.start == start &&
            other.end == end &&
            other.text == text);
  }

  @override
  int get hashCode => Object.hash(start, end, text);

  @override
  String toString() =>
      'NeoSekaiSubtitleCue(start: $start, end: $end, text: $text)';
}

final RegExp _cueTimingPattern = RegExp(
  r'^\s*(\d{1,3}:\d{2}(?::\d{2})?(?:[.,]\d{1,3})?)\s*-->\s*(\d{1,3}:\d{2}(?::\d{2})?(?:[.,]\d{1,3})?)(?:\s+.*)?$',
);

final RegExp _lrcTimestampPattern = RegExp(
  r'\[(\d{1,3}:\d{2}(?::\d{2})?(?:[.,]\d{1,3})?)\]',
);

final RegExp _markupTagPattern = RegExp(r'<[^>]*>');

final RegExp _pureIntegerPattern = RegExp(r'^\d+$');

/// Parses WebVTT, SRT, or LRC subtitle content into sorted
/// [NeoSekaiSubtitleCue] entries.
///
/// - Strips a leading UTF-8 BOM and normalizes `\r\n` / `\r` line endings.
/// - Skips WebVTT header metadata as well as `NOTE`, `STYLE`, and `REGION`
///   blocks.
/// - Strips inline `<...>` markup tags and decodes common HTML entities.
/// - Applies [offsetMs], clamping `start` to [Duration.zero] and ensuring
///   `end >= start`.
List<NeoSekaiSubtitleCue> parseNeoSekaiSubtitles(
  String raw, {
  int offsetMs = 0,
}) {
  if (raw.isEmpty) {
    return const <NeoSekaiSubtitleCue>[];
  }

  var normalized = raw;
  if (normalized.startsWith('\uFEFF')) {
    normalized = normalized.substring(1);
  }
  normalized = normalized.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  if (normalized.trim().isEmpty) {
    return const <NeoSekaiSubtitleCue>[];
  }

  final vttOrSrt = normalized.contains('-->')
      ? _parseVttOrSrt(normalized)
      : const <NeoSekaiSubtitleCue>[];
  final rawCues = vttOrSrt.isNotEmpty ? vttOrSrt : _parseLrc(normalized);
  if (rawCues.isEmpty) {
    return const <NeoSekaiSubtitleCue>[];
  }

  final offset = Duration(milliseconds: offsetMs);
  final adjusted = <({int order, NeoSekaiSubtitleCue cue})>[];
  for (var i = 0; i < rawCues.length; i++) {
    final cue = rawCues[i];
    final rawStart = cue.start + offset;
    final start = rawStart < Duration.zero ? Duration.zero : rawStart;
    final rawEnd = cue.end + offset;
    final end = rawEnd < start ? start : rawEnd;
    adjusted.add((
      order: i,
      cue: NeoSekaiSubtitleCue(
        start: start,
        end: end,
        text: cue.text,
      ),
    ));
  }

  adjusted.sort((a, b) {
    final startCompare = a.cue.start.compareTo(b.cue.start);
    if (startCompare != 0) {
      return startCompare;
    }
    return a.order.compareTo(b.order);
  });

  return List<NeoSekaiSubtitleCue>.unmodifiable(
    adjusted.map((entry) => entry.cue),
  );
}

/// Finds the active cue index for [position] in a `start`-sorted [cues] list
/// using binary search.
///
/// Returns the index of the cue satisfying `start <= position <= end`, or `-1`
/// if no cue is active at [position].
int findActiveNeoSekaiCueIndex(
  List<NeoSekaiSubtitleCue> cues,
  Duration position,
) {
  if (cues.isEmpty) {
    return -1;
  }

  var low = 0;
  var high = cues.length - 1;
  var candidate = -1;
  while (low <= high) {
    final mid = low + ((high - low) >> 1);
    if (cues[mid].start <= position) {
      candidate = mid;
      low = mid + 1;
    } else {
      high = mid - 1;
    }
  }

  if (candidate == -1) {
    return -1;
  }

  if (position <= cues[candidate].end) {
    return candidate;
  }

  // Handle overlapping cues where an earlier cue extends beyond a shorter
  // nested cue without breaking O(log n) lookup in typical subtitle files.
  final minScanIndex = candidate - 16 > 0 ? candidate - 16 : 0;
  for (var i = candidate - 1; i >= minScanIndex; i--) {
    if (cues[i].start <= position && position <= cues[i].end) {
      return i;
    }
  }
  return -1;
}

List<NeoSekaiSubtitleCue> _parseVttOrSrt(String normalized) {
  final lines = normalized.split('\n');
  final cues = <NeoSekaiSubtitleCue>[];

  var index = 0;

  // Skip leading blank lines.
  while (index < lines.length && lines[index].trim().isEmpty) {
    index++;
  }

  // Skip optional WEBVTT header block.
  if (index < lines.length && _isWebVttHeader(lines[index])) {
    index++;
    while (index < lines.length &&
        lines[index].trim().isNotEmpty &&
        !_cueTimingPattern.hasMatch(lines[index])) {
      index++;
    }
  }

  while (index < lines.length) {
    final trimmed = lines[index].trim();
    if (trimmed.isEmpty) {
      index++;
      continue;
    }

    // Skip NOTE / STYLE / REGION blocks up to the next blank line.
    if (_isIgnoredVttBlock(trimmed)) {
      index++;
      while (index < lines.length && lines[index].trim().isNotEmpty) {
        index++;
      }
      continue;
    }

    var match = _cueTimingPattern.firstMatch(lines[index]);
    if (match == null) {
      // Optional cue identifier / SRT numeric index line before timing line.
      if (index + 1 < lines.length) {
        final nextMatch = _cueTimingPattern.firstMatch(lines[index + 1]);
        if (nextMatch != null) {
          index++;
          match = nextMatch;
        }
      }
      if (match == null) {
        index++;
        continue;
      }
    }

    final start = _parseTimestamp(match.group(1)!);
    final end = _parseTimestamp(match.group(2)!);
    index++;

    final textLines = <String>[];
    while (index < lines.length) {
      final line = lines[index];
      if (line.trim().isEmpty) {
        index++;
        break;
      }
      if (_cueTimingPattern.hasMatch(line)) {
        break;
      }
      if (_pureIntegerPattern.hasMatch(line.trim()) &&
          index + 1 < lines.length &&
          _cueTimingPattern.hasMatch(lines[index + 1])) {
        break;
      }
      textLines.add(line);
      index++;
    }

    if (start == null || end == null) {
      continue;
    }

    final cleaned = _cleanCueText(textLines.join('\n'));
    if (cleaned.isEmpty) {
      continue;
    }

    cues.add(
      NeoSekaiSubtitleCue(
        start: start,
        end: end < start ? start : end,
        text: cleaned,
      ),
    );
  }

  return cues;
}

List<NeoSekaiSubtitleCue> _parseLrc(String normalized) {
  final lines = normalized.split('\n');
  final rawEntries = <({int order, Duration time, String text})>[];
  var order = 0;

  for (final line in lines) {
    final matches = _lrcTimestampPattern.allMatches(line).toList();
    if (matches.isEmpty) {
      continue;
    }

    final textPart = line.replaceAll(_lrcTimestampPattern, '');
    final cleanedText = _cleanCueText(textPart);

    for (final match in matches) {
      final parsedTime = _parseTimestamp(match.group(1)!);
      if (parsedTime != null) {
        rawEntries.add((
          order: order++,
          time: parsedTime,
          text: cleanedText,
        ));
      }
    }
  }

  if (rawEntries.isEmpty) {
    return const <NeoSekaiSubtitleCue>[];
  }

  rawEntries.sort((a, b) {
    final cmp = a.time.compareTo(b.time);
    if (cmp != 0) {
      return cmp;
    }
    return a.order.compareTo(b.order);
  });

  const defaultLastDuration = Duration(seconds: 5);
  final cues = <NeoSekaiSubtitleCue>[];
  for (var i = 0; i < rawEntries.length; i++) {
    final entry = rawEntries[i];
    if (entry.text.isEmpty) {
      continue;
    }

    Duration? nextTime;
    for (var j = i + 1; j < rawEntries.length; j++) {
      if (rawEntries[j].time > entry.time) {
        nextTime = rawEntries[j].time;
        break;
      }
    }

    final end = nextTime ?? (entry.time + defaultLastDuration);
    cues.add(
      NeoSekaiSubtitleCue(
        start: entry.time,
        end: end,
        text: entry.text,
      ),
    );
  }

  return cues;
}

bool _isWebVttHeader(String line) {
  final trimmed = line.trim();
  if (trimmed.length < 6) {
    return false;
  }
  final prefix = trimmed.substring(0, 6).toUpperCase();
  if (prefix != 'WEBVTT') {
    return false;
  }
  if (trimmed.length == 6) {
    return true;
  }
  final nextChar = trimmed[6];
  return nextChar == ' ' || nextChar == '\t' || nextChar == '-';
}

bool _isIgnoredVttBlock(String trimmedLine) {
  bool matchesKeyword(String keyword) {
    if (trimmedLine == keyword) {
      return true;
    }
    if (!trimmedLine.startsWith(keyword)) {
      return false;
    }
    final nextChar = trimmedLine[keyword.length];
    return nextChar == ' ' || nextChar == '\t';
  }

  return matchesKeyword('NOTE') ||
      matchesKeyword('STYLE') ||
      matchesKeyword('REGION');
}

Duration? _parseTimestamp(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return null;
  }

  var mainPart = trimmed;
  var millis = 0;
  final sepIndex = trimmed.lastIndexOf(RegExp(r'[.,]'));
  if (sepIndex != -1) {
    mainPart = trimmed.substring(0, sepIndex);
    final fracStr = trimmed.substring(sepIndex + 1);
    if (fracStr.isEmpty) {
      return null;
    }
    final padded = fracStr.length >= 3
        ? fracStr.substring(0, 3)
        : fracStr.padRight(3, '0');
    final parsedMillis = int.tryParse(padded);
    if (parsedMillis == null) {
      return null;
    }
    millis = parsedMillis;
  }

  final segments = mainPart.split(':');
  if (segments.length != 2 && segments.length != 3) {
    return null;
  }

  final int hours;
  final int minutes;
  final int seconds;
  if (segments.length == 3) {
    final h = int.tryParse(segments[0]);
    final m = int.tryParse(segments[1]);
    final s = int.tryParse(segments[2]);
    if (h == null || m == null || s == null) {
      return null;
    }
    hours = h;
    minutes = m;
    seconds = s;
  } else {
    final m = int.tryParse(segments[0]);
    final s = int.tryParse(segments[1]);
    if (m == null || s == null) {
      return null;
    }
    hours = 0;
    minutes = m;
    seconds = s;
  }

  return Duration(
    hours: hours,
    minutes: minutes,
    seconds: seconds,
    milliseconds: millis,
  );
}

String _cleanCueText(String rawText) {
  final withoutTags = rawText.replaceAll(_markupTagPattern, '');
  final decoded = _decodeCueEntities(withoutTags);
  final lines = decoded.split('\n').map((line) => line.trim()).toList();
  while (lines.isNotEmpty && lines.first.isEmpty) {
    lines.removeAt(0);
  }
  while (lines.isNotEmpty && lines.last.isEmpty) {
    lines.removeLast();
  }
  return lines.join('\n');
}

String _decodeCueEntities(String input) {
  return input
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&');
}
