import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/repositories/manga_repository.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/manga/manga_archive_service.dart';
import 'package:kazumi/services/manga/manga_picker_service.dart';
import 'package:kazumi/services/manga/manga_scanner_service.dart';

/// State controller for the local manga shelf, directory/archive sources,
/// hidden items, and persisted reading progress.
class MangaLibraryController extends ChangeNotifier {
  MangaLibraryController({
    required IMangaRepository repository,
    required MangaScannerService scannerService,
    required MangaPickerService pickerService,
    required MangaArchiveService archiveService,
  }) : _repository = repository,
       _scannerService = scannerService,
       _pickerService = pickerService,
       _archiveService = archiveService {
    _rootDirectories = List<String>.unmodifiable(
      _repository.getRootDirectories(),
    );
    _archiveFiles = List<String>.unmodifiable(_repository.getArchiveFiles());
    _hiddenPaths = Set<String>.unmodifiable(_repository.getHiddenPaths());
    _progressByPath = Map<String, MangaReadingProgress>.unmodifiable(
      _repository.getAllProgress(),
    );
    _changesSubscription = _repository.watchChanges().listen(
      _handleRepositoryChange,
      onError: (Object error, StackTrace stackTrace) {
        KazumiLogger().w(
          'MangaLibraryController: watchChanges stream error',
          error: error,
          stackTrace: stackTrace,
        );
      },
    );
  }

  final IMangaRepository _repository;
  final MangaScannerService _scannerService;
  final MangaPickerService _pickerService;
  final MangaArchiveService _archiveService;

  StreamSubscription<void>? _changesSubscription;

  List<MangaItem> _allItems = const <MangaItem>[];
  List<MangaItem> _visibleItems = const <MangaItem>[];
  List<MangaItem> _hiddenItems = const <MangaItem>[];
  List<String> _rootDirectories = const <String>[];
  List<String> _archiveFiles = const <String>[];
  Set<String> _hiddenPaths = const <String>{};
  Map<String, MangaReadingProgress> _progressByPath =
      const <String, MangaReadingProgress>{};

  bool _isScanning = false;
  bool _hasScannedOnce = false;
  bool _showHidden = false;
  String? _errorMessage;

  int _scanGeneration = 0;
  int _suppressSourceAutoScan = 0;
  bool _disposed = false;

  List<MangaItem> get allItems => _allItems;
  List<MangaItem> get visibleItems => _visibleItems;
  List<MangaItem> get hiddenItems => _hiddenItems;
  List<MangaItem> get displayedItems =>
      _showHidden ? _hiddenItems : _visibleItems;

  List<String> get rootDirectories => _rootDirectories;
  List<String> get archiveFiles => _archiveFiles;
  Set<String> get hiddenPaths => _hiddenPaths;

  bool get isScanning => _isScanning;
  bool get hasScannedOnce => _hasScannedOnce;
  bool get showHidden => _showHidden;
  String? get errorMessage => _errorMessage;

  int get hiddenCount => _hiddenItems.length;
  int get totalSourceCount => _rootDirectories.length + _archiveFiles.length;

  MangaArchiveService get archiveService => _archiveService;
  IMangaRepository get repository => _repository;
  MangaPickerService get pickerService => _pickerService;

  MangaReadingProgress? progressFor(String mangaPath) {
    final normalized = normalizeMangaPath(mangaPath);
    if (normalized.isEmpty) return null;
    return _progressByPath[normalized];
  }

  bool isHidden(String mangaPath) {
    final normalized = normalizeMangaPath(mangaPath);
    if (normalized.isEmpty) return false;
    return _hiddenPaths.contains(normalized);
  }

  MangaItem? itemForPath(String mangaPath) {
    final normalized = normalizeMangaPath(mangaPath);
    if (normalized.isEmpty) return null;
    for (final item in _allItems) {
      if (item.id == normalized || normalizeMangaPath(item.path) == normalized) {
        return item;
      }
    }
    return null;
  }

  Future<void> ensureScanned() async {
    if (_disposed || _hasScannedOnce || _isScanning) return;
    await scan();
  }

  Future<void> scan() async {
    if (_disposed) return;

    final generation = ++_scanGeneration;
    _rootDirectories = List<String>.unmodifiable(
      _repository.getRootDirectories(),
    );
    _archiveFiles = List<String>.unmodifiable(_repository.getArchiveFiles());
    _hiddenPaths = Set<String>.unmodifiable(_repository.getHiddenPaths());
    _progressByPath = Map<String, MangaReadingProgress>.unmodifiable(
      _repository.getAllProgress(),
    );
    _rebuildFilteredItems();
    _isScanning = true;
    _errorMessage = null;
    _notifyIfAlive();

    try {
      final scanned = await _scannerService.scanLibrary(
        rootDirectories: _rootDirectories,
        standaloneArchives: _archiveFiles,
      );
      if (_disposed || generation != _scanGeneration) return;

      _allItems = List<MangaItem>.unmodifiable(scanned);
      _hiddenPaths = Set<String>.unmodifiable(_repository.getHiddenPaths());
      _progressByPath = Map<String, MangaReadingProgress>.unmodifiable(
        _repository.getAllProgress(),
      );
      _rebuildFilteredItems();
      if (_showHidden && _hiddenItems.isEmpty) {
        _showHidden = false;
      }
      _isScanning = false;
      _hasScannedOnce = true;
      _errorMessage = null;
      _notifyIfAlive();
    } catch (e, st) {
      if (_disposed || generation != _scanGeneration) return;
      KazumiLogger().w(
        'MangaLibraryController: failed to scan local manga library',
        error: e,
        stackTrace: st,
      );
      _isScanning = false;
      _hasScannedOnce = true;
      _errorMessage = '扫描本地漫画失败，请检查目录权限后重试';
      _notifyIfAlive();
    }
  }

  Future<bool> pickAndAddDirectory() async {
    final picked = await _pickerService.pickDirectory();
    if (_disposed || picked == null) return false;
    final normalized = normalizeMangaPath(picked);
    if (normalized.isEmpty) return false;

    _suppressSourceAutoScan++;
    try {
      await _repository.addRootDirectory(normalized);
    } finally {
      _suppressSourceAutoScan--;
    }
    if (_disposed) return false;

    await scan();
    return true;
  }

  Future<void> removeDirectory(String path) async {
    if (_disposed) return;
    final normalized = normalizeMangaPath(path);
    if (normalized.isEmpty) return;

    _suppressSourceAutoScan++;
    try {
      await _repository.removeRootDirectory(normalized);
    } finally {
      _suppressSourceAutoScan--;
    }
    if (_disposed) return;

    await scan();
  }

  Future<MangaItem?> pickAndImportArchive() async {
    final picked = await _pickerService.pickArchive();
    if (_disposed || picked == null) return null;
    final normalized = normalizeMangaPath(picked);
    if (normalized.isEmpty) return null;

    final scanned = await _scannerService.scanArchiveFile(normalized);
    if (_disposed) return null;
    if (scanned == null) {
      return null;
    }

    _suppressSourceAutoScan++;
    try {
      await _repository.addArchiveFile(normalized);
    } finally {
      _suppressSourceAutoScan--;
    }
    if (_disposed) return scanned;

    await scan();
    if (_disposed) return scanned;

    return itemForPath(scanned.path) ?? scanned;
  }

  Future<void> removeArchive(String path) async {
    if (_disposed) return;
    final normalized = normalizeMangaPath(path);
    if (normalized.isEmpty) return;

    _archiveService.evictArchive(normalized);

    _suppressSourceAutoScan++;
    try {
      await _repository.removeArchiveFile(normalized);
    } finally {
      _suppressSourceAutoScan--;
    }
    if (_disposed) return;

    await scan();
  }

  Future<void> setHidden(String mangaPath, bool hidden) async {
    if (_disposed) return;
    final normalized = normalizeMangaPath(mangaPath);
    if (normalized.isEmpty) return;

    final updated = Set<String>.from(_hiddenPaths);
    if (hidden) {
      updated.add(normalized);
    } else {
      updated.remove(normalized);
    }
    _hiddenPaths = Set<String>.unmodifiable(updated);
    _rebuildFilteredItems();
    if (_showHidden && _hiddenItems.isEmpty) {
      _showHidden = false;
    }
    _notifyIfAlive();

    await _repository.setHidden(normalized, hidden);
    if (_disposed) return;

    final persisted = Set<String>.unmodifiable(_repository.getHiddenPaths());
    if (!setEquals(persisted, _hiddenPaths)) {
      _hiddenPaths = persisted;
      _rebuildFilteredItems();
      if (_showHidden && _hiddenItems.isEmpty) {
        _showHidden = false;
      }
      _notifyIfAlive();
    }
  }

  void setShowHidden(bool value) {
    if (_disposed) return;
    final nextValue = value && _hiddenItems.isNotEmpty;
    if (_showHidden == nextValue) return;
    _showHidden = nextValue;
    _notifyIfAlive();
  }

  Future<void> resetProgress(String mangaPath) async {
    if (_disposed) return;
    final normalized = normalizeMangaPath(mangaPath);
    if (normalized.isEmpty) return;

    await _repository.clearProgress(normalized);
    if (_disposed) return;

    _progressByPath = Map<String, MangaReadingProgress>.unmodifiable(
      _repository.getAllProgress(),
    );
    _notifyIfAlive();
  }

  void refreshMetadataFromStorage() {
    if (_disposed) return;
    _hiddenPaths = Set<String>.unmodifiable(_repository.getHiddenPaths());
    _progressByPath = Map<String, MangaReadingProgress>.unmodifiable(
      _repository.getAllProgress(),
    );
    _rebuildFilteredItems();
    if (_showHidden && _hiddenItems.isEmpty) {
      _showHidden = false;
    }
    _notifyIfAlive();
  }

  void _handleRepositoryChange(void _) {
    if (_disposed) return;

    final nextDirs = _repository.getRootDirectories();
    final nextArchives = _repository.getArchiveFiles();
    final sourcesChanged =
        !listEquals(nextDirs, _rootDirectories) ||
        !listEquals(nextArchives, _archiveFiles);

    _hiddenPaths = Set<String>.unmodifiable(_repository.getHiddenPaths());
    _progressByPath = Map<String, MangaReadingProgress>.unmodifiable(
      _repository.getAllProgress(),
    );
    _rebuildFilteredItems();
    if (_showHidden && _hiddenItems.isEmpty) {
      _showHidden = false;
    }

    if (sourcesChanged) {
      _rootDirectories = List<String>.unmodifiable(nextDirs);
      _archiveFiles = List<String>.unmodifiable(nextArchives);
      if (_suppressSourceAutoScan == 0) {
        unawaited(scan());
        return;
      }
    }

    _notifyIfAlive();
  }

  void _rebuildFilteredItems() {
    if (_allItems.isEmpty) {
      _visibleItems = const <MangaItem>[];
      _hiddenItems = const <MangaItem>[];
      return;
    }

    final visible = <MangaItem>[];
    final hidden = <MangaItem>[];
    for (final item in _allItems) {
      if (isHidden(item.path)) {
        hidden.add(item);
      } else {
        visible.add(item);
      }
    }
    _visibleItems = List<MangaItem>.unmodifiable(visible);
    _hiddenItems = List<MangaItem>.unmodifiable(hidden);
  }

  void _notifyIfAlive() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _scanGeneration++;
    final sub = _changesSubscription;
    _changesSubscription = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    super.dispose();
  }
}
