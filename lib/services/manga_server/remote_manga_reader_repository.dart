import 'dart:async';

import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/modules/manga_server/manga_server_models.dart';
import 'package:kazumi/repositories/manga_repository.dart';
import 'package:kazumi/services/manga_server/manga_server_service.dart';

/// Adapter implementing [IMangaRepository] so Kazumi's unmodified local
/// `MangaReaderPage` can read remote Komga/Kavita series while:
/// - Inheriting global/per-series reading mode, reading direction, and preload
///   preferences from [delegate].
/// - Storing remote progress in [MangaServerService] and syncing upstream to
///   Komga (`PATCH /api/v1/books/{id}/read-progress`) or Kavita
///   (`POST /api/Reader/progress`) with debouncing & immediate flush on chapter
///   switch or exit.
class RemoteMangaReaderRepository implements IMangaRepository {
  RemoteMangaReaderRepository({
    required this.serverId,
    required this.chapters,
    required this.service,
    required IMangaRepository delegate,
    this.remoteSyncDebounce = const Duration(milliseconds: 1200),
  }) : _delegate = delegate;

  final String serverId;
  final List<MangaServerChapter> chapters;
  final MangaServerService service;
  final IMangaRepository _delegate;
  final Duration remoteSyncDebounce;

  Timer? _syncTimer;
  int? _lastChapterIndex;
  bool _disposed = false;
  ({MangaServerChapter chapter, int pageIndex, int totalPages, bool completed})?
      _pendingSync;

  @override
  MangaReadingMode getDefaultReadingMode() => _delegate.getDefaultReadingMode();

  @override
  Future<void> setDefaultReadingMode(MangaReadingMode mode) =>
      _delegate.setDefaultReadingMode(mode);

  @override
  MangaReadingMode getReadingModeForManga(String mangaPath) =>
      _delegate.getReadingModeForManga(mangaPath);

  @override
  Future<void> setReadingModeForManga(String mangaPath, MangaReadingMode mode) =>
      _delegate.setReadingModeForManga(mangaPath, mode);

  @override
  MangaReadingDirection getReadingDirection() =>
      _delegate.getReadingDirection();

  @override
  Future<void> setReadingDirection(MangaReadingDirection direction) =>
      _delegate.setReadingDirection(direction);

  @override
  int getPreloadPages() => _delegate.getPreloadPages();

  @override
  Future<void> setPreloadPages(int pages) => _delegate.setPreloadPages(pages);

  @override
  MangaReadingProgress? getProgress(String mangaPath) {
    if (chapters.isEmpty) return null;
    for (var i = 0; i < chapters.length; i++) {
      final local = service.getLocalProgress(serverId, chapters[i].id);
      if (local != null && !local.completed) {
        return MangaReadingProgress(
          chapterIndex: i,
          pageIndex: local.pageIndex,
          chapterTitle: chapters[i].title,
          totalPages: local.totalPages,
          updatedAtMs: local.updatedAtMs,
        );
      }
    }
    return null;
  }

  @override
  Map<String, MangaReadingProgress> getAllProgress() =>
      const <String, MangaReadingProgress>{};

  @override
  Future<void> saveProgress(
    String mangaPath,
    MangaReadingProgress progress,
  ) async {
    if (progress.chapterIndex < 0 || progress.chapterIndex >= chapters.length) {
      return;
    }
    final chapter = chapters[progress.chapterIndex];
    final totalPages =
        progress.totalPages > 0 ? progress.totalPages : chapter.pagesCount;
    final completed = totalPages > 0 && progress.pageIndex >= totalPages - 1;
    final chapterChanged =
        _lastChapterIndex != null && _lastChapterIndex != progress.chapterIndex;
    _lastChapterIndex = progress.chapterIndex;

    // Persist local progress immediately so offline reading is never lost.
    await service.saveLocalProgress(
      serverId,
      chapter.id,
      RemoteReadingProgressRecord(
        pageIndex: progress.pageIndex,
        totalPages: totalPages,
        completed: completed,
        updatedAtMs: progress.updatedAtMs > 0
            ? progress.updatedAtMs
            : DateTime.now().millisecondsSinceEpoch,
        dirty: true,
      ),
    );

    // If chapter changed, flush the previous chapter's pending sync right away.
    if (chapterChanged && _pendingSync != null) {
      final prev = _pendingSync!;
      _pendingSync = null;
      _syncTimer?.cancel();
      _syncTimer = null;
      unawaited(
        service.syncProgressToServer(
          serverId,
          prev.chapter,
          pageIndex: prev.pageIndex,
          totalPages: prev.totalPages,
          completed: prev.completed,
        ),
      );
    }

    _pendingSync = (
      chapter: chapter,
      pageIndex: progress.pageIndex,
      totalPages: totalPages,
      completed: completed,
    );

    if (_disposed ||
        completed ||
        chapterChanged ||
        remoteSyncDebounce <= Duration.zero) {
      await flushPendingSync();
    } else {
      _syncTimer?.cancel();
      _syncTimer = Timer(remoteSyncDebounce, () {
        _syncTimer = null;
        unawaited(flushPendingSync());
      });
    }
  }

  /// Flushes any debounced remote progress update immediately (called on exit
  /// or disposal).
  Future<void> flushPendingSync() async {
    _syncTimer?.cancel();
    _syncTimer = null;
    final pending = _pendingSync;
    if (pending == null) return;
    _pendingSync = null;
    await service.syncProgressToServer(
      serverId,
      pending.chapter,
      pageIndex: pending.pageIndex,
      totalPages: pending.totalPages,
      completed: pending.completed,
    );
  }

  void dispose() {
    _disposed = true;
    unawaited(flushPendingSync());
  }

  @override
  Future<void> clearProgress(String mangaPath) async {}

  @override
  Set<String> getHiddenPaths() => const <String>{};

  @override
  bool isHidden(String mangaPath) => false;

  @override
  Future<void> setHidden(String mangaPath, bool hidden) async {}

  @override
  List<String> getRootDirectories() => const <String>[];

  @override
  Future<void> addRootDirectory(String path) async {}

  @override
  Future<void> removeRootDirectory(String path) async {}

  @override
  List<String> getArchiveFiles() => const <String>[];

  @override
  Future<void> addArchiveFile(String path) async {}

  @override
  Future<void> removeArchiveFile(String path) async {}

  @override
  Stream<void> watchChanges() => _delegate.watchChanges();
}
