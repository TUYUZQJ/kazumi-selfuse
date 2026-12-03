import 'dart:io';

import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/manga/manga_archive_service.dart';
import 'package:path/path.dart' as p;

/// Scans local directories and standalone CBZ/ZIP archives into [MangaItem]s
/// with naturally sorted chapters and pages.
class MangaScannerService {
  MangaScannerService({MangaArchiveService? archiveService})
    : _archiveService = archiveService ?? MangaArchiveService();

  final MangaArchiveService _archiveService;

  static final RegExp _cjkChapterPattern = RegExp(
    r'第\s*\d+\s*[话話章卷回册部]',
    caseSensitive: false,
  );

  static final RegExp _prefixedChapterPattern = RegExp(
    r'^(ch(apter)?|vol(ume)?|ep(isode)?|part|stage|act|scene|话|話|卷|章)[\s._#-]*\d+',
    caseSensitive: false,
  );

  static final RegExp _numericChapterPattern = RegExp(
    r'^\d+([\s._-]+\d+)*$',
  );

  /// Returns true if [folderName] looks like a chapter/volume directory name
  /// rather than a top-level manga title.
  static bool isChapterLikeFolderName(String folderName) {
    final trimmed = folderName.trim();
    if (trimmed.isEmpty) return false;
    return _cjkChapterPattern.hasMatch(trimmed) ||
        _prefixedChapterPattern.hasMatch(trimmed) ||
        _numericChapterPattern.hasMatch(trimmed);
  }

  /// Scans all unique normalized [rootDirectories] and [standaloneArchives],
  /// deduplicating discovered items by normalized path ID and sorting naturally
  /// by title.
  Future<List<MangaItem>> scanLibrary({
    required List<String> rootDirectories,
    List<String> standaloneArchives = const <String>[],
  }) async {
    final discoveredById = <String, MangaItem>{};

    final uniqueDirs = <String>{};
    for (final rawDir in rootDirectories) {
      final normalized = normalizeMangaPath(rawDir);
      if (normalized.isNotEmpty) {
        uniqueDirs.add(normalized);
      }
    }

    for (final dirPath in uniqueDirs) {
      final items = await scanDirectory(dirPath);
      for (final item in items) {
        discoveredById.putIfAbsent(item.id, () => item);
      }
    }

    final uniqueArchives = <String>{};
    for (final rawArchive in standaloneArchives) {
      final normalized = normalizeMangaPath(rawArchive);
      if (normalized.isNotEmpty) {
        uniqueArchives.add(normalized);
      }
    }

    for (final archivePath in uniqueArchives) {
      final item = await scanArchiveFile(archivePath);
      if (item != null) {
        discoveredById.putIfAbsent(item.id, () => item);
      }
    }

    final result = discoveredById.values.toList(growable: false)
      ..sort(_compareMangaItems);
    return result;
  }

  /// Scans a single CBZ/ZIP archive file into a [MangaItem], or returns `null`
  /// if the file does not exist, has an unsupported extension, or contains no
  /// supported image pages.
  Future<MangaItem?> scanArchiveFile(
    String archivePath, {
    String? rootDirectory,
  }) async {
    final normalizedPath = normalizeMangaPath(archivePath);
    if (normalizedPath.isEmpty || !isSupportedMangaArchive(normalizedPath)) {
      return null;
    }

    final file = File(normalizedPath);
    try {
      if (!file.existsSync()) {
        return null;
      }
    } catch (e) {
      KazumiLogger().w(
        'MangaScannerService: failed to check archive existence: $normalizedPath',
        error: e,
      );
      return null;
    }

    final chapters = await _archiveService.inspectArchiveChapters(
      normalizedPath,
    );
    if (chapters.isEmpty) {
      return null;
    }

    final stat = await _safeStat(file);
    final baseName = p.basenameWithoutExtension(normalizedPath);
    final title = baseName.isNotEmpty ? baseName : p.basename(normalizedPath);
    final normalizedRoot =
        rootDirectory != null && rootDirectory.trim().isNotEmpty
            ? normalizeMangaPath(rootDirectory)
            : null;

    return MangaItem(
      id: normalizedPath,
      title: title,
      path: normalizedPath,
      rootDirectory: normalizedRoot,
      sourceType: MangaSourceType.archive,
      chapters: chapters,
      modifiedAt: stat?.modified,
    );
  }

  /// Scans a root directory into one or more [MangaItem]s.
  ///
  /// Handles three layouts:
  /// - Case A: Flat image folder (only direct images) -> single manga item.
  /// - Case B: Single-manga root containing only chapter-like image folders ->
  ///   single multi-chapter manga item.
  /// - Case C: Standard library root containing manga folders and/or archives.
  Future<List<MangaItem>> scanDirectory(String rootPath) async {
    final normalizedRoot = normalizeMangaPath(rootPath);
    if (normalizedRoot.isEmpty) {
      return const <MangaItem>[];
    }

    final rootDir = Directory(normalizedRoot);
    final classified = await _listAndClassifyDirectory(rootDir);
    if (classified == null) {
      return const <MangaItem>[];
    }

    final directImages = classified.images;
    final directArchives = classified.archives;
    final childDirs = classified.directories;

    // Case A: Flat image folder with no child directories or archives.
    if (childDirs.isEmpty && directArchives.isEmpty) {
      if (directImages.isEmpty) {
        return const <MangaItem>[];
      }
      final title = _directoryTitle(normalizedRoot);
      final stat = await _safeStat(rootDir);
      final pages = directImages
          .map((file) => MangaPageSource.file(file.path))
          .toList(growable: false);
      return <MangaItem>[
        MangaItem(
          id: normalizedRoot,
          title: title,
          path: normalizedRoot,
          rootDirectory: normalizedRoot,
          sourceType: MangaSourceType.folder,
          chapters: <MangaChapter>[
            MangaChapter(
              id: normalizedRoot,
              title: title,
              index: 0,
              sourceType: MangaSourceType.folder,
              pages: pages,
            ),
          ],
          modifiedAt: stat?.modified,
        ),
      ];
    }

    // Case B: Single-manga root heuristic (child folders look like chapters).
    if (directImages.isEmpty &&
        directArchives.isEmpty &&
        childDirs.isNotEmpty) {
      final singleManga = await _tryBuildSingleMangaRoot(
        rootDir: rootDir,
        normalizedRoot: normalizedRoot,
        childDirs: childDirs,
      );
      if (singleManga != null) {
        return <MangaItem>[singleManga];
      }
    }

    // Case C: Standard library root.
    final discovered = <MangaItem>[];

    for (final archiveFile in directArchives) {
      final item = await scanArchiveFile(
        archiveFile.path,
        rootDirectory: normalizedRoot,
      );
      if (item != null) {
        discovered.add(item);
      }
    }

    for (final dir in childDirs) {
      final item = await _scanMangaFolder(
        dir,
        rootDirectory: normalizedRoot,
      );
      if (item != null) {
        discovered.add(item);
      }
    }

    if (directImages.isNotEmpty) {
      final title = _directoryTitle(normalizedRoot);
      final stat = await _safeStat(rootDir);
      final pages = directImages
          .map((file) => MangaPageSource.file(file.path))
          .toList(growable: false);
      discovered.add(
        MangaItem(
          id: normalizedRoot,
          title: title,
          path: normalizedRoot,
          rootDirectory: normalizedRoot,
          sourceType: MangaSourceType.folder,
          chapters: <MangaChapter>[
            MangaChapter(
              id: normalizedRoot,
              title: title,
              index: 0,
              sourceType: MangaSourceType.folder,
              pages: pages,
            ),
          ],
          modifiedAt: stat?.modified,
        ),
      );
    }

    discovered.sort(_compareMangaItems);
    return discovered;
  }

  Future<MangaItem?> _tryBuildSingleMangaRoot({
    required Directory rootDir,
    required String normalizedRoot,
    required List<Directory> childDirs,
  }) async {
    final chapterCandidates = <({Directory dir, List<File> images})>[];

    for (final childDir in childDirs) {
      final classified = await _listAndClassifyDirectory(childDir);
      if (classified == null) {
        continue;
      }

      if (classified.archives.isNotEmpty) {
        return null;
      }

      for (final grandDir in classified.directories) {
        if (await _directoryHasImagesOrArchives(grandDir, maxDepth: 2)) {
          return null;
        }
      }

      if (classified.images.isNotEmpty) {
        final name = p.basename(normalizeMangaPath(childDir.path));
        if (!isChapterLikeFolderName(name)) {
          return null;
        }
        chapterCandidates.add((dir: childDir, images: classified.images));
      }
    }

    if (chapterCandidates.isEmpty) {
      return null;
    }

    chapterCandidates.sort(
      (a, b) => compareMangaNatural(
        p.basename(normalizeMangaPath(a.dir.path)),
        p.basename(normalizeMangaPath(b.dir.path)),
      ),
    );

    final chapters = <MangaChapter>[];
    for (var i = 0; i < chapterCandidates.length; i++) {
      final candidate = chapterCandidates[i];
      final normalizedChapterPath = normalizeMangaPath(candidate.dir.path);
      final chapterTitle = _directoryTitle(normalizedChapterPath);
      chapters.add(
        MangaChapter(
          id: normalizedChapterPath,
          title: chapterTitle,
          index: i,
          sourceType: MangaSourceType.folder,
          pages: candidate.images
              .map((file) => MangaPageSource.file(file.path))
              .toList(growable: false),
        ),
      );
    }

    final stat = await _safeStat(rootDir);
    return MangaItem(
      id: normalizedRoot,
      title: _directoryTitle(normalizedRoot),
      path: normalizedRoot,
      rootDirectory: normalizedRoot,
      sourceType: MangaSourceType.folder,
      chapters: chapters,
      modifiedAt: stat?.modified,
    );
  }

  Future<bool> _directoryHasImagesOrArchives(
    Directory dir, {
    required int maxDepth,
  }) async {
    if (maxDepth <= 0) return false;
    final classified = await _listAndClassifyDirectory(dir);
    if (classified == null) return false;
    if (classified.images.isNotEmpty || classified.archives.isNotEmpty) {
      return true;
    }
    if (maxDepth == 1) return false;
    for (final child in classified.directories) {
      if (await _directoryHasImagesOrArchives(child, maxDepth: maxDepth - 1)) {
        return true;
      }
    }
    return false;
  }

  Future<MangaItem?> _scanMangaFolder(
    Directory dir, {
    required String rootDirectory,
  }) async {
    final normalizedDir = normalizeMangaPath(dir.path);
    if (normalizedDir.isEmpty) return null;

    final classified = await _listAndClassifyDirectory(dir);
    if (classified == null) return null;

    final directImages = classified.images;
    final directArchives = classified.archives;
    final childDirs = classified.directories;

    final discoveredChapters = <MangaChapter>[];

    // Direct archives inside this manga folder.
    for (final archiveFile in directArchives) {
      final archiveChapters = await _archiveService.inspectArchiveChapters(
        archiveFile.path,
      );
      _appendArchiveChapters(
        target: discoveredChapters,
        archiveChapters: archiveChapters,
        archivePath: archiveFile.path,
        parentPrefix: null,
      );
    }

    // Chapter subdirectories up to 2 levels deep (e.g. Ch.01 or Vol.1/Ch.01).
    for (final level1Dir in childDirs) {
      final level1Path = normalizeMangaPath(level1Dir.path);
      final level1Name = _directoryTitle(level1Path);
      final level1 = await _listAndClassifyDirectory(level1Dir);
      if (level1 == null) continue;

      if (level1.images.isNotEmpty) {
        discoveredChapters.add(
          MangaChapter(
            id: level1Path,
            title: level1Name,
            index: 0,
            sourceType: MangaSourceType.folder,
            pages: level1.images
                .map((file) => MangaPageSource.file(file.path))
                .toList(growable: false),
          ),
        );
      }

      for (final archiveFile in level1.archives) {
        final archiveChapters = await _archiveService.inspectArchiveChapters(
          archiveFile.path,
        );
        _appendArchiveChapters(
          target: discoveredChapters,
          archiveChapters: archiveChapters,
          archivePath: archiveFile.path,
          parentPrefix: level1Name,
        );
      }

      for (final level2Dir in level1.directories) {
        final level2Path = normalizeMangaPath(level2Dir.path);
        final level2Name = _directoryTitle(level2Path);
        final combinedPrefix = '$level1Name / $level2Name';
        final level2 = await _listAndClassifyDirectory(level2Dir);
        if (level2 == null) continue;

        if (level2.images.isNotEmpty) {
          discoveredChapters.add(
            MangaChapter(
              id: level2Path,
              title: combinedPrefix,
              index: 0,
              sourceType: MangaSourceType.folder,
              pages: level2.images
                  .map((file) => MangaPageSource.file(file.path))
                  .toList(growable: false),
            ),
          );
        }

        for (final archiveFile in level2.archives) {
          final archiveChapters = await _archiveService.inspectArchiveChapters(
            archiveFile.path,
          );
          _appendArchiveChapters(
            target: discoveredChapters,
            archiveChapters: archiveChapters,
            archivePath: archiveFile.path,
            parentPrefix: combinedPrefix,
          );
        }
      }
    }

    final dirTitle = _directoryTitle(normalizedDir);
    final stat = await _safeStat(dir);

    if (discoveredChapters.isNotEmpty) {
      discoveredChapters.sort((a, b) {
        final titleCmp = compareMangaNatural(a.title, b.title);
        if (titleCmp != 0) return titleCmp;
        return a.id.compareTo(b.id);
      });

      final allChapters = <MangaChapter>[];
      if (directImages.isNotEmpty) {
        allChapters.add(
          MangaChapter(
            id: '$normalizedDir::__root__',
            title: '第0话 / 序章',
            index: 0,
            sourceType: MangaSourceType.folder,
            pages: directImages
                .map((file) => MangaPageSource.file(file.path))
                .toList(growable: false),
          ),
        );
      }
      allChapters.addAll(discoveredChapters);

      final indexedChapters = <MangaChapter>[
        for (var i = 0; i < allChapters.length; i++)
          allChapters[i].copyWith(index: i),
      ];

      return MangaItem(
        id: normalizedDir,
        title: dirTitle,
        path: normalizedDir,
        rootDirectory: rootDirectory,
        sourceType: MangaSourceType.folder,
        chapters: indexedChapters,
        modifiedAt: stat?.modified,
      );
    }

    if (directImages.isNotEmpty) {
      final pages = directImages
          .map((file) => MangaPageSource.file(file.path))
          .toList(growable: false);
      return MangaItem(
        id: normalizedDir,
        title: dirTitle,
        path: normalizedDir,
        rootDirectory: rootDirectory,
        sourceType: MangaSourceType.folder,
        chapters: <MangaChapter>[
          MangaChapter(
            id: normalizedDir,
            title: dirTitle,
            index: 0,
            sourceType: MangaSourceType.folder,
            pages: pages,
          ),
        ],
        modifiedAt: stat?.modified,
      );
    }

    return null;
  }

  void _appendArchiveChapters({
    required List<MangaChapter> target,
    required List<MangaChapter> archiveChapters,
    required String archivePath,
    required String? parentPrefix,
  }) {
    if (archiveChapters.isEmpty) return;

    final normalizedArchive = normalizeMangaPath(archivePath);
    final archiveTitle = p.basenameWithoutExtension(normalizedArchive);

    if (archiveChapters.length == 1) {
      final chapter = archiveChapters.first;
      final title = parentPrefix != null && parentPrefix.isNotEmpty
          ? '$parentPrefix / ${chapter.title}'
          : chapter.title;
      target.add(chapter.copyWith(title: title));
      return;
    }

    for (final chapter in archiveChapters) {
      final basePrefix = parentPrefix != null && parentPrefix.isNotEmpty
          ? (archiveTitle.isNotEmpty
                ? '$parentPrefix / $archiveTitle'
                : parentPrefix)
          : archiveTitle;
      final title = basePrefix.isNotEmpty
          ? '$basePrefix / ${chapter.title}'
          : chapter.title;
      target.add(chapter.copyWith(title: title));
    }
  }

  Future<_ClassifiedDirectory?> _listAndClassifyDirectory(Directory dir) async {
    try {
      if (!await dir.exists()) {
        return null;
      }

      final images = <File>[];
      final archives = <File>[];
      final directories = <Directory>[];

      await for (final entity in dir.list(followLinks: false)) {
        final name = p.basename(entity.path);
        if (isIgnoredMangaEntryName(name)) {
          continue;
        }
        if (entity is Directory) {
          directories.add(entity);
        } else if (entity is File) {
          if (isSupportedMangaImage(name)) {
            images.add(entity);
          } else if (isSupportedMangaArchive(name)) {
            archives.add(entity);
          }
        }
      }

      images.sort(
        (a, b) => compareMangaNatural(p.basename(a.path), p.basename(b.path)),
      );
      archives.sort(
        (a, b) => compareMangaNatural(p.basename(a.path), p.basename(b.path)),
      );
      directories.sort(
        (a, b) => compareMangaNatural(p.basename(a.path), p.basename(b.path)),
      );

      return _ClassifiedDirectory(
        images: images,
        archives: archives,
        directories: directories,
      );
    } catch (e) {
      KazumiLogger().w(
        'MangaScannerService: unable to scan directory ${dir.path}',
        error: e,
      );
      return null;
    }
  }

  Future<FileStat?> _safeStat(FileSystemEntity entity) async {
    try {
      return await entity.stat();
    } catch (_) {
      return null;
    }
  }

  String _directoryTitle(String normalizedPath) {
    final base = p.basename(normalizedPath);
    if (base.isNotEmpty && base != p.separator && base != '/') {
      return base;
    }
    return normalizedPath;
  }

  int _compareMangaItems(MangaItem a, MangaItem b) {
    final titleCmp = compareMangaNatural(a.title, b.title);
    if (titleCmp != 0) return titleCmp;
    return a.id.compareTo(b.id);
  }
}

class _ClassifiedDirectory {
  const _ClassifiedDirectory({
    required this.images,
    required this.archives,
    required this.directories,
  });

  final List<File> images;
  final List<File> archives;
  final List<Directory> directories;
}
