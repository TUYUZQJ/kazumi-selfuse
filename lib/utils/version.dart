import 'dart:math';

/// Immutable semantic/app version supporting optional pre-release tags and
/// Android/Flutter `+buildNumber` suffixes (e.g. `2.4.7+20407`, `v1.0.2`,
/// `2.4.7-beta.1+20408`).
class AppVersion implements Comparable<AppVersion> {
  static final RegExp _digitsPattern = RegExp(r'^[0-9]+$');
  static final RegExp _whitespacePattern = RegExp(r'\s');

  AppVersion._({
    required this.versionName,
    required List<int> numericParts,
    this.buildNumber,
    this.preRelease,
  }) : numericParts = List<int>.unmodifiable(numericParts);

  /// Cleaned version name without leading `v`/`V` or `+buildNumber`
  /// (e.g. `2.4.7` or `2.4.7-beta.1`).
  final String versionName;

  /// Dot-separated non-negative numeric segments before any `-preRelease`.
  final List<int> numericParts;

  /// Optional non-negative integer build number after `+`.
  final int? buildNumber;

  /// Optional pre-release identifier after `-`.
  final String? preRelease;

  /// Parses [raw] into an [AppVersion], throwing [FormatException] on invalid
  /// input.
  factory AppVersion.parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw FormatException('Version string is empty', raw);
    }

    final cleaned =
        (trimmed.startsWith('v') || trimmed.startsWith('V'))
            ? trimmed.substring(1)
            : trimmed;
    if (cleaned.isEmpty) {
      throw FormatException('Version string is empty', raw);
    }

    final plusParts = cleaned.split('+');
    if (plusParts.length > 2) {
      throw FormatException(
        'Version string contains multiple "+" separators',
        raw,
      );
    }

    final namePart = plusParts[0];
    if (namePart.isEmpty) {
      throw FormatException('Missing version name before "+"', raw);
    }

    int? parsedBuildNumber;
    if (plusParts.length == 2) {
      final buildRaw = plusParts[1];
      if (!_digitsPattern.hasMatch(buildRaw)) {
        throw FormatException('Invalid build number: "$buildRaw"', raw);
      }
      final buildValue = int.tryParse(buildRaw);
      if (buildValue == null || buildValue < 0) {
        throw FormatException('Invalid build number: "$buildRaw"', raw);
      }
      parsedBuildNumber = buildValue;
    }

    final dashIndex = namePart.indexOf('-');
    final String corePart;
    final String? parsedPreRelease;
    if (dashIndex >= 0) {
      corePart = namePart.substring(0, dashIndex);
      final pre = namePart.substring(dashIndex + 1);
      if (pre.isEmpty || _whitespacePattern.hasMatch(pre)) {
        throw FormatException('Invalid pre-release identifier: "$pre"', raw);
      }
      parsedPreRelease = pre;
    } else {
      corePart = namePart;
      parsedPreRelease = null;
    }

    if (corePart.isEmpty) {
      throw FormatException('Missing numeric version core', raw);
    }

    final rawSegments = corePart.split('.');
    final parsedParts = <int>[];
    for (final segment in rawSegments) {
      if (!_digitsPattern.hasMatch(segment)) {
        throw FormatException(
          'Invalid numeric version segment: "$segment"',
          raw,
        );
      }
      final value = int.tryParse(segment);
      if (value == null || value < 0) {
        throw FormatException(
          'Invalid numeric version segment: "$segment"',
          raw,
        );
      }
      parsedParts.add(value);
    }

    if (parsedParts.isEmpty) {
      throw FormatException(
        'Version must contain at least one numeric part',
        raw,
      );
    }

    return AppVersion._(
      versionName: namePart,
      numericParts: parsedParts,
      buildNumber: parsedBuildNumber,
      preRelease: parsedPreRelease,
    );
  }

  /// Parses [raw] into an [AppVersion], returning `null` if [raw] is invalid.
  static AppVersion? tryParse(String raw) {
    try {
      return AppVersion.parse(raw);
    } on FormatException {
      return null;
    }
  }

  /// Validates [versionName] via [AppVersion.parse] and attaches [buildNumber].
  factory AppVersion.fromParts(String versionName, {int? buildNumber}) {
    if (buildNumber != null && buildNumber < 0) {
      throw FormatException(
        'Build number must be non-negative: $buildNumber',
        buildNumber,
      );
    }
    final parsed = AppVersion.parse(versionName);
    if (buildNumber != null &&
        parsed.buildNumber != null &&
        parsed.buildNumber != buildNumber) {
      throw FormatException(
        'Conflicting build numbers: ${parsed.buildNumber} vs $buildNumber',
        versionName,
      );
    }
    return AppVersion._(
      versionName: parsed.versionName,
      numericParts: parsed.numericParts,
      buildNumber: buildNumber ?? parsed.buildNumber,
      preRelease: parsed.preRelease,
    );
  }

  String get displayString =>
      buildNumber != null ? '$versionName+$buildNumber' : versionName;

  @override
  int compareTo(AppVersion other) {
    final thisBuild = buildNumber;
    final otherBuild = other.buildNumber;
    if (thisBuild != null && otherBuild != null && thisBuild != otherBuild) {
      return thisBuild.compareTo(otherBuild);
    }
    return _compareNumericParts(numericParts, other.numericParts);
  }

  static int _compareNumericParts(List<int> a, List<int> b) {
    final maxLength = max(a.length, b.length);
    for (var i = 0; i < maxLength; i++) {
      final aPart = i < a.length ? a[i] : 0;
      final bPart = i < b.length ? b[i] : 0;
      if (aPart != bPart) {
        return aPart.compareTo(bPart);
      }
    }
    return 0;
  }

  bool isNewerThan(AppVersion other) => compareTo(other) > 0;

  bool isOlderThan(AppVersion other) => compareTo(other) < 0;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! AppVersion) return false;
    if (versionName != other.versionName ||
        buildNumber != other.buildNumber ||
        preRelease != other.preRelease ||
        numericParts.length != other.numericParts.length) {
      return false;
    }
    for (var i = 0; i < numericParts.length; i++) {
      if (numericParts[i] != other.numericParts[i]) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
        versionName,
        buildNumber,
        preRelease,
        Object.hashAll(numericParts),
      );

  @override
  String toString() => displayString;
}

bool needUpdate(String localVersion, String remoteVersion) {
  final local = AppVersion.parse(localVersion);
  final remote = AppVersion.parse(remoteVersion);
  return remote.isNewerThan(local);
}
