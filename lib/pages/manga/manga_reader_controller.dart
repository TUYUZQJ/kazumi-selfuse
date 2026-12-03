import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/repositories/manga_repository.dart';

/// State controller for a local manga reading session.
///
/// Manages chapter/page navigation, HUD overlay visibility, zoom lock state,
/// per-manga reading mode, reading direction, preload window, and debounced
/// progress persistence through [IMangaRepository].
class MangaReaderController extends ChangeNotifier {
  MangaReaderController({
    required this.manga,
    required IMangaRepository repository,
    int? initialChapterIndex,
    int? initialPageIndex,
    bool startFromBeginning = false,
    DateTime Function()? nowProvider,
  }) : _repository = repository,
       _nowProvider = nowProvider ?? DateTime.now {
    _readingMode = _repository.getReadingModeForManga(manga.path);
    _readingDirection = _repository.getReadingDirection();
    _preloadPages = _repository.getPreloadPages().clamp(
      minPreloadPages,
      maxPreloadPages,
    );

    if (manga.chapters.isEmpty || startFromBeginning) {
      _chapterIndex = 0;
      _pageIndex = 0;
    } else if (initialChapterIndex != null) {
      _chapterIndex = _clampChapterIndex(initialChapterIndex);
      _pageIndex = _clampPageIndex(
        initialPageIndex ?? 0,
        chapterIndex: _chapterIndex,
      );
    } else {
      final saved = _repository.getProgress(manga.path);
      if (saved != null) {
        _chapterIndex = _clampChapterIndex(saved.chapterIndex);
        _pageIndex = _clampPageIndex(
          initialPageIndex ?? saved.pageIndex,
          chapterIndex: _chapterIndex,
        );
      } else {
        _chapterIndex = 0;
        _pageIndex = _clampPageIndex(initialPageIndex ?? 0, chapterIndex: 0);
      }
    }
  }

  static const Duration progressSaveDebounce = Duration(milliseconds: 400);
  static const int minPreloadPages = 0;
  static const int maxPreloadPages = 10;

  final MangaItem manga;
  final IMangaRepository _repository;
  final DateTime Function() _nowProvider;

  late int _chapterIndex;
  late int _pageIndex;
  late MangaReadingMode _readingMode;
  late MangaReadingDirection _readingDirection;
  late int _preloadPages;

  bool _showOverlay = false;
  bool _isZoomed = false;
  bool _hasUnsavedPageChange = false;
  Timer? _saveDebounceTimer;
  bool _disposed = false;

  MangaChapter? get currentChapter {
    if (manga.chapters.isEmpty ||
        _chapterIndex < 0 ||
        _chapterIndex >= manga.chapters.length) {
      return null;
    }
    return manga.chapters[_chapterIndex];
  }

  List<MangaPageSource> get currentPages =>
      currentChapter?.pages ?? const <MangaPageSource>[];

  int get chapterIndex => _chapterIndex;
  int get pageIndex => _pageIndex;
  int get pageCount => currentPages.length;
  int get chapterCount => manga.chapters.length;

  bool get hasPreviousChapter => _chapterIndex > 0;
  bool get hasNextChapter =>
      manga.chapters.isNotEmpty && _chapterIndex < manga.chapters.length - 1;

  MangaReadingMode get readingMode => _readingMode;
  MangaReadingDirection get readingDirection => _readingDirection;
  int get preloadPages => _preloadPages;

  bool get showOverlay => _showOverlay;
  bool get isZoomed => _isZoomed;

  String get pageProgressLabel => formatPageProgress(_pageIndex);

  /// Formats a 0-based [targetPageIndex] using the reader's standard page label.
  String formatPageProgress(int targetPageIndex) {
    final total = pageCount;
    if (total <= 0) {
      return '第 0/0 页';
    }
    final safeIndex = targetPageIndex.clamp(0, total - 1);
    return '第 ${safeIndex + 1}/$total 页';
  }

  void toggleOverlay() => setOverlayVisible(!_showOverlay);

  void setOverlayVisible(bool visible) {
    if (_disposed || _showOverlay == visible) {
      return;
    }
    _showOverlay = visible;
    notifyListeners();
  }

  void setZoomed(bool zoomed) {
    if (_disposed || _isZoomed == zoomed) {
      return;
    }
    _isZoomed = zoomed;
    notifyListeners();
  }

  Future<void> setReadingMode(MangaReadingMode mode) async {
    if (_disposed) {
      return;
    }
    final changed = _readingMode != mode || _isZoomed;
    _readingMode = mode;
    _isZoomed = false;
    if (changed) {
      notifyListeners();
    }
    await _repository.setReadingModeForManga(manga.path, mode);
  }

  Future<void> setReadingDirection(MangaReadingDirection direction) async {
    if (_disposed) {
      return;
    }
    final changed = _readingDirection != direction;
    _readingDirection = direction;
    if (changed) {
      notifyListeners();
    }
    await _repository.setReadingDirection(direction);
  }

  Future<void> setPreloadPages(int pages) async {
    if (_disposed) {
      return;
    }
    final clamped = pages.clamp(minPreloadPages, maxPreloadPages);
    final changed = _preloadPages != clamped;
    _preloadPages = clamped;
    if (changed) {
      notifyListeners();
    }
    await _repository.setPreloadPages(clamped);
  }

  void updateCurrentPage(int newPageIndex, {bool persist = true}) {
    if (_disposed) {
      return;
    }
    final clamped = _clampPageIndex(newPageIndex);
    final changed = clamped != _pageIndex;
    if (changed) {
      _pageIndex = clamped;
      _hasUnsavedPageChange = true;
      notifyListeners();
    }
    if (persist && (changed || _hasUnsavedPageChange || _saveDebounceTimer != null)) {
      _scheduleDebouncedSave();
    }
  }

  Future<void> goToChapter(int newChapterIndex, {int initialPage = 0}) async {
    if (_disposed || manga.chapters.isEmpty) {
      return;
    }
    final targetChapter = _clampChapterIndex(newChapterIndex);
    final targetPage = _clampPageIndex(
      initialPage,
      chapterIndex: targetChapter,
    );
    _chapterIndex = targetChapter;
    _pageIndex = targetPage;
    _isZoomed = false;
    notifyListeners();
    await saveProgressNow();
  }

  Future<bool> nextChapter() async {
    if (_disposed || !hasNextChapter) {
      return false;
    }
    await goToChapter(_chapterIndex + 1, initialPage: 0);
    return true;
  }

  Future<bool> previousChapter() async {
    if (_disposed || !hasPreviousChapter) {
      return false;
    }
    await goToChapter(_chapterIndex - 1, initialPage: 0);
    return true;
  }

  Future<void> startFromBeginning() async {
    if (_disposed) {
      return;
    }
    _chapterIndex = 0;
    _pageIndex = 0;
    _isZoomed = false;
    notifyListeners();
    await saveProgressNow();
  }

  Future<void> saveProgressNow() async {
    _saveDebounceTimer?.cancel();
    _saveDebounceTimer = null;
    _hasUnsavedPageChange = false;

    final progress = MangaReadingProgress(
      chapterIndex: _chapterIndex,
      pageIndex: _pageIndex,
      chapterTitle: currentChapter?.title,
      totalPages: pageCount,
      updatedAtMs: _nowProvider().millisecondsSinceEpoch,
    );
    await _repository.saveProgress(manga.path, progress);
  }

  void _scheduleDebouncedSave() {
    _saveDebounceTimer?.cancel();
    _saveDebounceTimer = Timer(progressSaveDebounce, () {
      _saveDebounceTimer = null;
      if (_disposed) {
        return;
      }
      unawaited(saveProgressNow());
    });
  }

  int _clampChapterIndex(int index) {
    if (manga.chapters.isEmpty) {
      return 0;
    }
    return index.clamp(0, manga.chapters.length - 1);
  }

  int _clampPageIndex(int index, {int? chapterIndex}) {
    final targetChapter = chapterIndex ?? _chapterIndex;
    if (manga.chapters.isEmpty ||
        targetChapter < 0 ||
        targetChapter >= manga.chapters.length) {
      return 0;
    }
    final total = manga.chapters[targetChapter].pageCount;
    if (total <= 0) {
      return 0;
    }
    return index.clamp(0, total - 1);
  }

  @override
  void dispose() {
    _disposed = true;
    _saveDebounceTimer?.cancel();
    _saveDebounceTimer = null;
    super.dispose();
  }
}
