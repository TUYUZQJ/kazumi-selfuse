import 'package:path/path.dart' as p;

/// Supported local manga image extensions (lowercase, without leading dot).
const Set<String> supportedMangaImageExtensions = <String>{
  'jpg',
  'jpeg',
  'png',
  'webp',
  'gif',
  'avif',
};

/// Supported local manga archive extensions (lowercase, without leading dot).
const Set<String> supportedMangaArchiveExtensions = <String>{
  'cbz',
  'zip',
};

const Set<String> _ignoredFileNames = <String>{
  '.ds_store',
  'thumbs.db',
  'desktop.ini',
};

/// Returns true if [nameOrPath] should be ignored during manga scanning
/// (hidden dotfiles, macOS resource forks, `__MACOSX`, OS thumbnail caches).
bool isIgnoredMangaEntryName(String nameOrPath) {
  final normalized = nameOrPath.replaceAll('\\', '/').trim();
  if (normalized.isEmpty) return true;
  final segments = normalized
      .split('/')
      .where((segment) => segment.isNotEmpty)
      .toList(growable: false);
  if (segments.isEmpty) return true;
  for (final segment in segments) {
    final lower = segment.toLowerCase();
    if (lower == '__macosx' ||
        segment.startsWith('.') ||
        segment.startsWith('._') ||
        _ignoredFileNames.contains(lower)) {
      return true;
    }
  }
  return false;
}

/// Extracts lowercase file extension without leading dot, or empty string.
String mangaFileExtension(String nameOrPath) {
  final normalized = nameOrPath.replaceAll('\\', '/');
  final ext = p.posix.extension(normalized);
  if (ext.isEmpty) return '';
  return ext.substring(1).toLowerCase();
}

/// Returns true if [nameOrPath] is a non-ignored supported manga image file.
bool isSupportedMangaImage(String nameOrPath) {
  if (isIgnoredMangaEntryName(nameOrPath)) return false;
  return supportedMangaImageExtensions.contains(mangaFileExtension(nameOrPath));
}

/// Returns true if [nameOrPath] is a non-ignored CBZ or ZIP archive file.
bool isSupportedMangaArchive(String nameOrPath) {
  if (isIgnoredMangaEntryName(nameOrPath)) return false;
  return supportedMangaArchiveExtensions.contains(
    mangaFileExtension(nameOrPath),
  );
}

/// Normalizes a filesystem path into a stable storage key across trailing
/// slashes and redundant segments while preserving platform root syntax.
String normalizeMangaPath(String rawPath) {
  final trimmed = rawPath.trim();
  if (trimmed.isEmpty) return '';
  var normalized = p.normalize(trimmed);
  if (normalized.length > 1 &&
      (normalized.endsWith('/') || normalized.endsWith('\\'))) {
    // Preserve Windows drive root such as `C:\`.
    final isWindowsDriveRoot =
        normalized.length == 3 &&
        normalized[1] == ':' &&
        (normalized[2] == '\\' || normalized[2] == '/');
    if (!isWindowsDriveRoot) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
  }
  return normalized;
}

final RegExp _naturalTokenRegex = RegExp(r'(\d+|\D+)');

/// Natural numeric comparator suitable for manga titles, chapters, and pages.
///
/// Examples:
/// - `2.jpg` < `10.jpg`
/// - `第2话` < `第10话`
/// - `Ch.01` < `Ch.2` < `Ch.10`
int compareMangaNatural(String a, String b) {
  if (a == b) return 0;
  final tokensA = _naturalTokenRegex
      .allMatches(a)
      .map((m) => m.group(0)!)
      .toList(growable: false);
  final tokensB = _naturalTokenRegex
      .allMatches(b)
      .map((m) => m.group(0)!)
      .toList(growable: false);

  final minLen =
      tokensA.length < tokensB.length ? tokensA.length : tokensB.length;
  for (var i = 0; i < minLen; i++) {
    final partA = tokensA[i];
    final partB = tokensB[i];
    if (partA == partB) continue;

    final isDigitA = _isAsciiDigit(partA.codeUnitAt(0));
    final isDigitB = _isAsciiDigit(partB.codeUnitAt(0));
    if (isDigitA && isDigitB) {
      final numA = BigInt.parse(partA);
      final numB = BigInt.parse(partB);
      final numCmp = numA.compareTo(numB);
      if (numCmp != 0) return numCmp;
      final lenCmp = partA.length.compareTo(partB.length);
      if (lenCmp != 0) return lenCmp;
      continue;
    }

    final lowerCmp = partA.toLowerCase().compareTo(partB.toLowerCase());
    if (lowerCmp != 0) return lowerCmp;
    final rawCmp = partA.compareTo(partB);
    if (rawCmp != 0) return rawCmp;
  }

  final countCmp = tokensA.length.compareTo(tokensB.length);
  if (countCmp != 0) return countCmp;
  return a.compareTo(b);
}

bool _isAsciiDigit(int codeUnit) => codeUnit >= 0x30 && codeUnit <= 0x39;

/// Source backing a manga item or chapter.
enum MangaSourceType {
  folder,
  archive;

  String get badgeLabel => switch (this) {
        MangaSourceType.folder => '文件夹',
        MangaSourceType.archive => 'CBZ',
      };
}

/// Supported reader layout modes (persisted per manga + global default).
enum MangaReadingMode {
  vertical(
    storageValue: 'vertical',
    label: '竖向连续',
    shortLabel: '竖向',
    description: '条漫无缝衔接，上下连续滚动',
  ),
  single(
    storageValue: 'single',
    label: '单页翻页',
    shortLabel: '单页',
    description: '逐页左右滑动翻页',
  ),
  doublePage(
    storageValue: 'double',
    label: '双页并排',
    shortLabel: '双页',
    description: '横屏左右并排展示跨页',
  );

  const MangaReadingMode({
    required this.storageValue,
    required this.label,
    required this.shortLabel,
    required this.description,
  });

  final String storageValue;
  final String label;
  final String shortLabel;
  final String description;

  static MangaReadingMode fromStorageValue(String? raw) {
    final normalized = raw?.trim().toLowerCase() ?? '';
    for (final mode in MangaReadingMode.values) {
      if (mode.storageValue == normalized || mode.name == normalized) {
        return mode;
      }
    }
    return MangaReadingMode.vertical;
  }
}

/// Horizontal page turn and spread ordering direction.
enum MangaReadingDirection {
  rtl(
    storageValue: 'rtl',
    label: '从右往左（日漫）',
    shortLabel: '日漫 RTL',
  ),
  ltr(
    storageValue: 'ltr',
    label: '从左往右',
    shortLabel: '常规 LTR',
  );

  const MangaReadingDirection({
    required this.storageValue,
    required this.label,
    required this.shortLabel,
  });

  final String storageValue;
  final String label;
  final String shortLabel;

  bool get isRtl => this == MangaReadingDirection.rtl;

  static MangaReadingDirection fromStorageValue(String? raw) {
    final normalized = raw?.trim().toLowerCase() ?? '';
    for (final dir in MangaReadingDirection.values) {
      if (dir.storageValue == normalized || dir.name == normalized) {
        return dir;
      }
    }
    return MangaReadingDirection.rtl;
  }
}

/// Immutable descriptor for a single manga page backed either by a local file
/// or an entry inside a CBZ/ZIP archive.
class MangaPageSource {
  const MangaPageSource({
    required this.id,
    required this.displayName,
    this.filePath,
    this.archivePath,
    this.archiveEntryName,
  }) : assert(
          (filePath != null && filePath != '') ||
              (archivePath != null &&
                  archivePath != '' &&
                  archiveEntryName != null &&
                  archiveEntryName != ''),
          'MangaPageSource must reference either a local file or an archive entry.',
        );

  factory MangaPageSource.file(String filePath) {
    final normalized = normalizeMangaPath(filePath);
    return MangaPageSource(
      id: normalized,
      displayName: p.basename(normalized),
      filePath: normalized,
    );
  }

  factory MangaPageSource.archiveEntry({
    required String archivePath,
    required String entryName,
  }) {
    final normalizedArchive = normalizeMangaPath(archivePath);
    final posixEntry = entryName.replaceAll('\\', '/');
    return MangaPageSource(
      id: '$normalizedArchive::$posixEntry',
      displayName: p.posix.basename(posixEntry),
      archivePath: normalizedArchive,
      archiveEntryName: entryName,
    );
  }

  final String id;
  final String displayName;
  final String? filePath;
  final String? archivePath;
  final String? archiveEntryName;

  bool get isArchiveEntry =>
      archivePath != null &&
      archivePath!.isNotEmpty &&
      archiveEntryName != null &&
      archiveEntryName!.isNotEmpty;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MangaPageSource && other.id == id;
  }

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'MangaPageSource(id: $id)';
}

/// A single chapter within a manga.
class MangaChapter {
  MangaChapter({
    required this.id,
    required this.title,
    required this.index,
    required this.sourceType,
    required List<MangaPageSource> pages,
  }) : pages = List<MangaPageSource>.unmodifiable(pages);

  final String id;
  final String title;
  final int index;
  final MangaSourceType sourceType;
  final List<MangaPageSource> pages;

  int get pageCount => pages.length;
  MangaPageSource? get coverPage => pages.isNotEmpty ? pages.first : null;

  MangaChapter copyWith({
    String? id,
    String? title,
    int? index,
    MangaSourceType? sourceType,
    List<MangaPageSource>? pages,
  }) {
    return MangaChapter(
      id: id ?? this.id,
      title: title ?? this.title,
      index: index ?? this.index,
      sourceType: sourceType ?? this.sourceType,
      pages: pages ?? this.pages,
    );
  }
}

/// A scanned local manga entry (folder or CBZ/ZIP archive).
class MangaItem {
  MangaItem({
    required this.id,
    required this.title,
    required this.path,
    required this.sourceType,
    required List<MangaChapter> chapters,
    this.rootDirectory,
    this.modifiedAt,
  }) : chapters = List<MangaChapter>.unmodifiable(chapters);

  /// Normalized canonical path used as persistence key.
  final String id;
  final String title;
  final String path;
  final String? rootDirectory;
  final MangaSourceType sourceType;
  final List<MangaChapter> chapters;
  final DateTime? modifiedAt;

  int get chapterCount => chapters.length;

  int get totalPageCount {
    var total = 0;
    for (final chapter in chapters) {
      total += chapter.pageCount;
    }
    return total;
  }

  /// Cover image: strictly the first image of the first non-empty chapter.
  MangaPageSource? get coverPage {
    for (final chapter in chapters) {
      if (chapter.coverPage != null) {
        return chapter.coverPage;
      }
    }
    return null;
  }

  String get archiveFormatBadge {
    if (sourceType != MangaSourceType.archive) return '$chapterCount 话';
    final ext = mangaFileExtension(path).toUpperCase();
    return ext.isEmpty ? 'CBZ' : ext;
  }
}

/// Persisted per-manga reading progress (`漫画路径 -> {chapterIndex, pageIndex}`).
class MangaReadingProgress {
  const MangaReadingProgress({
    required this.chapterIndex,
    required this.pageIndex,
    this.chapterTitle,
    this.totalPages = 0,
    this.updatedAtMs = 0,
  });

  final int chapterIndex;
  final int pageIndex;
  final String? chapterTitle;
  final int totalPages;
  final int updatedAtMs;

  MangaReadingProgress copyWith({
    int? chapterIndex,
    int? pageIndex,
    String? chapterTitle,
    int? totalPages,
    int? updatedAtMs,
  }) {
    return MangaReadingProgress(
      chapterIndex: chapterIndex ?? this.chapterIndex,
      pageIndex: pageIndex ?? this.pageIndex,
      chapterTitle: chapterTitle ?? this.chapterTitle,
      totalPages: totalPages ?? this.totalPages,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'chapterIndex': chapterIndex,
        'pageIndex': pageIndex,
        if (chapterTitle != null && chapterTitle!.isNotEmpty)
          'chapterTitle': chapterTitle,
        if (totalPages > 0) 'totalPages': totalPages,
        if (updatedAtMs > 0) 'updatedAtMs': updatedAtMs,
      };

  static MangaReadingProgress? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final rawChapter = raw['chapterIndex'];
    final rawPage = raw['pageIndex'];
    if (rawChapter is! num || rawPage is! num) return null;
    final chapterIndex = rawChapter.toInt();
    final pageIndex = rawPage.toInt();
    if (chapterIndex < 0 || pageIndex < 0) return null;
    final rawTitle = raw['chapterTitle'];
    final rawTotal = raw['totalPages'];
    final rawUpdated = raw['updatedAtMs'];
    return MangaReadingProgress(
      chapterIndex: chapterIndex,
      pageIndex: pageIndex,
      chapterTitle: rawTitle is String && rawTitle.isNotEmpty ? rawTitle : null,
      totalPages: rawTotal is num && rawTotal >= 0 ? rawTotal.toInt() : 0,
      updatedAtMs: rawUpdated is num && rawUpdated >= 0 ? rawUpdated.toInt() : 0,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MangaReadingProgress &&
        other.chapterIndex == chapterIndex &&
        other.pageIndex == pageIndex &&
        other.chapterTitle == chapterTitle &&
        other.totalPages == totalPages &&
        other.updatedAtMs == updatedAtMs;
  }

  @override
  int get hashCode => Object.hash(
        chapterIndex,
        pageIndex,
        chapterTitle,
        totalPages,
        updatedAtMs,
      );

  @override
  String toString() =>
      'MangaReadingProgress(chapterIndex: $chapterIndex, pageIndex: $pageIndex)';
}

/// Pair of page indices rendered side-by-side in double-page mode.
class MangaSpread {
  const MangaSpread({
    required this.spreadIndex,
    required this.firstPageIndex,
    this.secondPageIndex,
  });

  final int spreadIndex;
  final int firstPageIndex;
  final int? secondPageIndex;

  bool get isSingle => secondPageIndex == null;

  /// Returns the `(leftPageIndex, rightPageIndex)` visual order respecting
  /// [direction]. In Japanese RTL mode, the earlier page sits on the right.
  (int?, int?) orderedForDirection(MangaReadingDirection direction) {
    if (secondPageIndex == null) {
      return direction.isRtl
          ? (null, firstPageIndex)
          : (firstPageIndex, null);
    }
    return direction.isRtl
        ? (secondPageIndex, firstPageIndex)
        : (firstPageIndex, secondPageIndex);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MangaSpread &&
        other.spreadIndex == spreadIndex &&
        other.firstPageIndex == firstPageIndex &&
        other.secondPageIndex == secondPageIndex;
  }

  @override
  int get hashCode => Object.hash(spreadIndex, firstPageIndex, secondPageIndex);
}

/// Builds 2-page spreads for a chapter with [totalPages] pages.
List<MangaSpread> buildMangaSpreads(int totalPages) {
  if (totalPages <= 0) return const <MangaSpread>[];
  final spreads = <MangaSpread>[];
  for (var i = 0; i < totalPages; i += 2) {
    final second = (i + 1 < totalPages) ? i + 1 : null;
    spreads.add(
      MangaSpread(
        spreadIndex: i ~/ 2,
        firstPageIndex: i,
        secondPageIndex: second,
      ),
    );
  }
  return List<MangaSpread>.unmodifiable(spreads);
}

/// Maps a 0-based page index to its 0-based double-page spread index.
int mangaSpreadIndexForPage(int pageIndex, int totalPages) {
  if (totalPages <= 0) return 0;
  final safePage = pageIndex.clamp(0, totalPages - 1);
  return safePage ~/ 2;
}
