import 'dart:collection';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:path/path.dart' as p;

/// Exception thrown when a manga CBZ/ZIP archive entry cannot be extracted.
class MangaArchiveException implements Exception {
  const MangaArchiveException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Reads CBZ/ZIP manga archives lazily via the ZIP central directory without
/// decompressing the entire archive upfront, paired with a bounded in-memory
/// LRU cache and in-flight request deduplication.
class MangaArchiveService {
  MangaArchiveService({
    this.maxEntries = 16,
    this.maxTotalBytes = 32 * 1024 * 1024,
  }) : assert(maxEntries > 0, 'maxEntries must be positive'),
       assert(maxTotalBytes > 0, 'maxTotalBytes must be positive');

  final int maxEntries;
  final int maxTotalBytes;

  final LinkedHashMap<String, Uint8List> _cache =
      LinkedHashMap<String, Uint8List>();
  final Map<String, Future<Uint8List>> _inFlight =
      <String, Future<Uint8List>>{};
  final Map<String, int> _archiveEpochs = <String, int>{};

  int _cachedBytes = 0;
  int _globalEpoch = 0;

  int get cachedEntryCount => _cache.length;

  int get cachedBytes => _cachedBytes;

  /// Lists all non-ignored image entries inside [archivePath], naturally sorted.
  ///
  /// Only parses the ZIP central directory via [InputFileStream] and never
  /// decompresses file contents. Returns an empty list if the file is missing,
  /// unreadable, or not a valid ZIP archive.
  Future<List<String>> listImageEntries(
    String archivePath, {
    bool useIsolate = true,
  }) async {
    final normalizedPath = normalizeMangaPath(archivePath);
    if (normalizedPath.isEmpty) {
      return const <String>[];
    }
    try {
      final entries = useIsolate
          ? await Isolate.run(() => _listImageEntriesSync(normalizedPath))
          : _listImageEntriesSync(normalizedPath);
      return List<String>.unmodifiable(entries);
    } catch (e) {
      KazumiLogger().w(
        'MangaArchiveService: failed to list image entries for $normalizedPath',
        error: e,
      );
      return const <String>[];
    }
  }

  /// Inspects [archivePath] and groups its image entries into [MangaChapter]s.
  ///
  /// If all image entries share a single common top-level directory prefix
  /// (e.g. `MyManga/001.jpg` or `MyManga/Ch01/001.jpg`), that redundant wrapper
  /// directory is stripped for chapter grouping while preserving each entry's
  /// original name inside [MangaPageSource.archiveEntry].
  Future<List<MangaChapter>> inspectArchiveChapters(
    String archivePath, {
    bool useIsolate = true,
  }) async {
    final normalizedPath = normalizeMangaPath(archivePath);
    if (normalizedPath.isEmpty) {
      return const <MangaChapter>[];
    }
    final entries = await listImageEntries(
      normalizedPath,
      useIsolate: useIsolate,
    );
    if (entries.isEmpty) {
      return const <MangaChapter>[];
    }

    final records = entries
        .map(
          (entry) => _ArchiveEntryRecord(
            originalName: entry,
            posixPath: _normalizeEntryPosixPath(entry),
          ),
        )
        .toList(growable: false);

    final strippedRecords = _stripSingleCommonTopFolder(records);

    final allAtRoot = strippedRecords.every((record) {
      final dir = p.posix.dirname(record.groupedPath);
      return dir.isEmpty || dir == '.' || dir == '/';
    });

    if (allAtRoot) {
      final sorted = strippedRecords.toList(growable: false)
        ..sort((a, b) => compareMangaNatural(a.groupedPath, b.groupedPath));
      final baseName = p.basenameWithoutExtension(normalizedPath);
      final title = baseName.isNotEmpty ? baseName : p.basename(normalizedPath);
      return List<MangaChapter>.unmodifiable(<MangaChapter>[
        MangaChapter(
          id: normalizedPath,
          title: title,
          index: 0,
          sourceType: MangaSourceType.archive,
          pages: sorted
              .map(
                (record) => MangaPageSource.archiveEntry(
                  archivePath: normalizedPath,
                  entryName: record.originalName,
                ),
              )
              .toList(growable: false),
        ),
      ]);
    }

    final rootRecords = <_ArchiveEntryRecord>[];
    final dirGroups = <String, List<_ArchiveEntryRecord>>{};

    for (final record in strippedRecords) {
      final dir = p.posix.dirname(record.groupedPath);
      if (dir.isEmpty || dir == '.' || dir == '/') {
        rootRecords.add(record);
      } else {
        dirGroups.putIfAbsent(dir, () => <_ArchiveEntryRecord>[]).add(record);
      }
    }

    final chapters = <MangaChapter>[];
    var chapterIndex = 0;

    if (rootRecords.isNotEmpty) {
      rootRecords.sort(
        (a, b) => compareMangaNatural(a.groupedPath, b.groupedPath),
      );
      chapters.add(
        MangaChapter(
          id: '$normalizedPath::__root__',
          title: '封面与序章',
          index: chapterIndex++,
          sourceType: MangaSourceType.archive,
          pages: rootRecords
              .map(
                (record) => MangaPageSource.archiveEntry(
                  archivePath: normalizedPath,
                  entryName: record.originalName,
                ),
              )
              .toList(growable: false),
        ),
      );
    }

    final sortedDirs = dirGroups.keys.toList(growable: false)
      ..sort(compareMangaNatural);

    for (final dirKey in sortedDirs) {
      final group = dirGroups[dirKey]!
        ..sort((a, b) => compareMangaNatural(a.groupedPath, b.groupedPath));
      final title = dirKey
          .split('/')
          .where((segment) => segment.isNotEmpty)
          .join(' / ');
      chapters.add(
        MangaChapter(
          id: '$normalizedPath::$dirKey',
          title: title,
          index: chapterIndex++,
          sourceType: MangaSourceType.archive,
          pages: group
              .map(
                (record) => MangaPageSource.archiveEntry(
                  archivePath: normalizedPath,
                  entryName: record.originalName,
                ),
              )
              .toList(growable: false),
        ),
      );
    }

    return List<MangaChapter>.unmodifiable(chapters);
  }

  /// Extracts a single entry [entryName] from [archivePath] into memory.
  ///
  /// Uses a bounded LRU cache and deduplicates concurrent in-flight requests
  /// for the same archive entry. Throws [MangaArchiveException] if the archive
  /// cannot be read, the entry is missing, or the extracted content is empty.
  Future<Uint8List> readEntryBytes(
    String archivePath,
    String entryName, {
    bool useIsolate = true,
  }) {
    final normalizedArchive = normalizeMangaPath(archivePath);
    if (normalizedArchive.isEmpty || entryName.isEmpty) {
      return Future<Uint8List>.error(
        const MangaArchiveException('无效的压缩包路径或页面条目名'),
      );
    }

    final cacheKey = _cacheKey(normalizedArchive, entryName);
    final cached = _touchCache(cacheKey);
    if (cached != null) {
      return Future<Uint8List>.value(cached);
    }

    final existing = _inFlight[cacheKey];
    if (existing != null) {
      return existing;
    }

    final startGlobalEpoch = _globalEpoch;
    final startArchiveEpoch = _archiveEpochs[normalizedArchive] ?? 0;

    final future = _extractAndCache(
      normalizedArchive: normalizedArchive,
      entryName: entryName,
      cacheKey: cacheKey,
      useIsolate: useIsolate,
      startGlobalEpoch: startGlobalEpoch,
      startArchiveEpoch: startArchiveEpoch,
    );

    _inFlight[cacheKey] = future;
    return future;
  }

  Future<Uint8List> _extractAndCache({
    required String normalizedArchive,
    required String entryName,
    required String cacheKey,
    required bool useIsolate,
    required int startGlobalEpoch,
    required int startArchiveEpoch,
  }) async {
    try {
      final bytes = useIsolate
          ? await Isolate.run(
              () => _readEntryBytesSync(normalizedArchive, entryName),
            )
          : _readEntryBytesSync(normalizedArchive, entryName);

      final stillValid = _globalEpoch == startGlobalEpoch &&
          (_archiveEpochs[normalizedArchive] ?? 0) == startArchiveEpoch;
      if (stillValid) {
        _insertCache(cacheKey, bytes);
      }
      return bytes;
    } finally {
      _inFlight.remove(cacheKey);
    }
  }

  /// Clears all cached decompressed page bytes.
  void clearCache() {
    _globalEpoch++;
    _archiveEpochs.clear();
    _cache.clear();
    _cachedBytes = 0;
  }

  /// Evicts all cached entries belonging to [archivePath].
  void evictArchive(String archivePath) {
    final normalized = normalizeMangaPath(archivePath);
    if (normalized.isEmpty) return;
    _archiveEpochs[normalized] = (_archiveEpochs[normalized] ?? 0) + 1;
    final prefix = '$normalized::';
    final keysToRemove = _cache.keys
        .where((key) => key.startsWith(prefix))
        .toList(growable: false);
    for (final key in keysToRemove) {
      final removed = _cache.remove(key);
      if (removed != null) {
        _cachedBytes -= removed.length;
      }
    }
    if (_cachedBytes < 0) {
      _cachedBytes = 0;
    }
  }

  String _cacheKey(String normalizedArchive, String entryName) =>
      '$normalizedArchive::$entryName';

  Uint8List? _touchCache(String key) {
    final value = _cache.remove(key);
    if (value == null) return null;
    _cache[key] = value;
    return value;
  }

  void _insertCache(String key, Uint8List bytes) {
    final existing = _cache.remove(key);
    if (existing != null) {
      _cachedBytes -= existing.length;
    }

    if (bytes.length > maxTotalBytes) {
      if (_cachedBytes < 0) {
        _cachedBytes = 0;
      }
      return;
    }

    while (_cache.isNotEmpty &&
        (_cache.length >= maxEntries ||
            _cachedBytes + bytes.length > maxTotalBytes)) {
      final oldestKey = _cache.keys.first;
      final removed = _cache.remove(oldestKey);
      if (removed != null) {
        _cachedBytes -= removed.length;
      }
    }

    _cache[key] = bytes;
    _cachedBytes += bytes.length;
  }
}

class _ArchiveEntryRecord {
  const _ArchiveEntryRecord({
    required this.originalName,
    required this.posixPath,
    String? groupedPath,
  }) : groupedPath = groupedPath ?? posixPath;

  final String originalName;
  final String posixPath;
  final String groupedPath;
}

String _normalizeEntryPosixPath(String entryName) {
  var posix = entryName.replaceAll('\\', '/').trim();
  while (posix.startsWith('/')) {
    posix = posix.substring(1);
  }
  while (posix.startsWith('./')) {
    posix = posix.substring(2);
  }
  return posix;
}

List<_ArchiveEntryRecord> _stripSingleCommonTopFolder(
  List<_ArchiveEntryRecord> records,
) {
  if (records.isEmpty) return records;

  String? sharedTopDir;
  for (final record in records) {
    final slashIndex = record.posixPath.indexOf('/');
    if (slashIndex <= 0) {
      return records;
    }
    final topDir = record.posixPath.substring(0, slashIndex);
    if (sharedTopDir == null) {
      sharedTopDir = topDir;
    } else if (sharedTopDir != topDir) {
      return records;
    }
  }

  if (sharedTopDir == null || sharedTopDir.isEmpty) {
    return records;
  }

  final prefixLength = sharedTopDir.length + 1;
  return records.map((record) {
    var stripped = record.posixPath.substring(prefixLength);
    while (stripped.startsWith('/')) {
      stripped = stripped.substring(1);
    }
    return _ArchiveEntryRecord(
      originalName: record.originalName,
      posixPath: record.posixPath,
      groupedPath: stripped,
    );
  }).toList(growable: false);
}

List<String> _listImageEntriesSync(String archivePath) {
  final file = File(archivePath);
  if (!file.existsSync()) {
    throw MangaArchiveException('漫画压缩包不存在: $archivePath');
  }

  InputFileStream? input;
  try {
    input = InputFileStream(archivePath);
    final decoder = ZipDecoder();
    final archive = decoder.decodeStream(input);
    if (decoder.directory.filePosition < 0) {
      throw MangaArchiveException('无效或损坏的 ZIP 压缩包: $archivePath');
    }

    final entries = <String>[];
    for (final entry in archive.files) {
      if (!entry.isDirectory && isSupportedMangaImage(entry.name)) {
        entries.add(entry.name);
      }
    }
    entries.sort(compareMangaNatural);
    return entries;
  } finally {
    input?.closeSync();
  }
}

Uint8List _readEntryBytesSync(String archivePath, String entryName) {
  final file = File(archivePath);
  if (!file.existsSync()) {
    throw MangaArchiveException('漫画压缩包不存在: $archivePath');
  }

  InputFileStream? input;
  try {
    input = InputFileStream(archivePath);
    final decoder = ZipDecoder();
    final archive = decoder.decodeStream(input);
    if (decoder.directory.filePosition < 0) {
      throw MangaArchiveException('无效或损坏的 ZIP 压缩包: $archivePath');
    }

    ArchiveFile? target;
    final normalizedTarget = entryName.replaceAll('\\', '/');
    for (final entry in archive.files) {
      if (entry.isDirectory) continue;
      if (entry.name == entryName) {
        target = entry;
        break;
      }
      if (target == null &&
          entry.name.replaceAll('\\', '/') == normalizedTarget) {
        target = entry;
      }
    }

    if (target == null) {
      throw MangaArchiveException('压缩包中未找到页面: $entryName');
    }

    const maxHintBytes = 16 * 1024 * 1024;
    final initialSize = target.size > 0 && target.size <= maxHintBytes
        ? target.size
        : OutputMemoryStream.defaultBufferSize;
    final output = OutputMemoryStream(size: initialSize);
    target.writeContent(output, freeMemory: true);
    final bytes = Uint8List.fromList(output.getBytes());
    if (bytes.isEmpty) {
      throw MangaArchiveException('压缩包页面内容为空: $entryName');
    }
    return bytes;
  } on MangaArchiveException {
    rethrow;
  } catch (e) {
    throw MangaArchiveException('读取压缩包页面失败 ($entryName): $e');
  } finally {
    input?.closeSync();
  }
}
