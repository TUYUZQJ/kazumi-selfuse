import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/modules/neosekai/neosekai_models.dart';
import 'package:kazumi/repositories/manga_repository.dart';
import 'package:kazumi/services/neosekai/neosekai_service.dart';

/// Adapter implementing [IMangaRepository] so Kazumi's unmodified
/// `MangaReaderPage` can read NeoSekai manga works while:
/// - Inheriting global and per-manga reading mode, reading direction, and
///   preload preferences cleanly from [delegate].
/// - Reading and persisting per-work manga progress via [NeoSekaiService].
class NeoSekaiMangaReaderRepository implements IMangaRepository {
  NeoSekaiMangaReaderRepository({
    required this.workId,
    required this.units,
    required this.service,
    required this.delegate,
  });

  final int workId;
  final List<NeoSekaiUnit> units;
  final NeoSekaiService service;
  final IMangaRepository delegate;

  @override
  MangaReadingMode getDefaultReadingMode() => delegate.getDefaultReadingMode();

  @override
  Future<void> setDefaultReadingMode(MangaReadingMode mode) =>
      delegate.setDefaultReadingMode(mode);

  @override
  MangaReadingMode getReadingModeForManga(String mangaPath) =>
      delegate.getReadingModeForManga(mangaPath);

  @override
  Future<void> setReadingModeForManga(
    String mangaPath,
    MangaReadingMode mode,
  ) => delegate.setReadingModeForManga(mangaPath, mode);

  @override
  MangaReadingDirection getReadingDirection() => delegate.getReadingDirection();

  @override
  Future<void> setReadingDirection(MangaReadingDirection direction) =>
      delegate.setReadingDirection(direction);

  @override
  int getPreloadPages() => delegate.getPreloadPages();

  @override
  Future<void> setPreloadPages(int pages) => delegate.setPreloadPages(pages);

  @override
  MangaReadingProgress? getProgress(String mangaPath) {
    if (units.isEmpty) {
      return null;
    }

    final saved = service.getMangaProgress(workId);
    if (saved == null) {
      return null;
    }

    final chapterIndex = units.indexWhere((unit) => unit.id == saved.unitId);
    if (chapterIndex < 0) {
      return null;
    }

    final unit = units[chapterIndex];
    final effectiveTotal =
        unit.itemCount > 0 ? unit.itemCount : saved.totalPages;
    final clampedPage = effectiveTotal > 0
        ? saved.pageIndex.clamp(0, effectiveTotal - 1)
        : (saved.pageIndex < 0 ? 0 : saved.pageIndex);

    final trimmedSavedTitle = saved.unitTitle.trim();
    final trimmedUnitTitle = unit.title.trim();
    final chapterTitle = trimmedSavedTitle.isNotEmpty
        ? trimmedSavedTitle
        : (trimmedUnitTitle.isNotEmpty ? trimmedUnitTitle : null);

    return MangaReadingProgress(
      chapterIndex: chapterIndex,
      pageIndex: clampedPage,
      chapterTitle: chapterTitle,
      totalPages: effectiveTotal,
      updatedAtMs: saved.updatedAtMs,
    );
  }

  @override
  Map<String, MangaReadingProgress> getAllProgress() =>
      delegate.getAllProgress();

  @override
  Future<void> saveProgress(
    String mangaPath,
    MangaReadingProgress progress,
  ) async {
    if (units.isEmpty ||
        progress.chapterIndex < 0 ||
        progress.chapterIndex >= units.length) {
      return;
    }

    final unit = units[progress.chapterIndex];
    final totalPages =
        progress.totalPages > 0 ? progress.totalPages : unit.itemCount;
    final clampedPage = totalPages > 0
        ? progress.pageIndex.clamp(0, totalPages - 1)
        : (progress.pageIndex < 0 ? 0 : progress.pageIndex);

    final trimmedTitle = progress.chapterTitle?.trim() ?? '';
    final unitTitle = trimmedTitle.isNotEmpty ? trimmedTitle : unit.title;
    final updatedAtMs = progress.updatedAtMs > 0
        ? progress.updatedAtMs
        : DateTime.now().millisecondsSinceEpoch;

    await service.saveMangaProgress(
      NeoSekaiMangaProgress(
        workId: workId,
        unitId: unit.id,
        unitIndex: progress.chapterIndex,
        unitTitle: unitTitle,
        pageIndex: clampedPage,
        totalPages: totalPages,
        updatedAtMs: updatedAtMs,
      ),
    );
  }

  @override
  Future<void> clearProgress(String mangaPath) =>
      delegate.clearProgress(mangaPath);

  @override
  Set<String> getHiddenPaths() => delegate.getHiddenPaths();

  @override
  bool isHidden(String mangaPath) => delegate.isHidden(mangaPath);

  @override
  Future<void> setHidden(String mangaPath, bool hidden) =>
      delegate.setHidden(mangaPath, hidden);

  @override
  List<String> getRootDirectories() => delegate.getRootDirectories();

  @override
  Future<void> addRootDirectory(String path) =>
      delegate.addRootDirectory(path);

  @override
  Future<void> removeRootDirectory(String path) =>
      delegate.removeRootDirectory(path);

  @override
  List<String> getArchiveFiles() => delegate.getArchiveFiles();

  @override
  Future<void> addArchiveFile(String path) => delegate.addArchiveFile(path);

  @override
  Future<void> removeArchiveFile(String path) =>
      delegate.removeArchiveFile(path);

  @override
  Stream<void> watchChanges() => delegate.watchChanges();
}
