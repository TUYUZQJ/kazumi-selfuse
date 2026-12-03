import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kazumi/modules/neosekai/neosekai_models.dart';
import 'package:kazumi/pages/neosekai/neosekai_route_args.dart';
import 'package:kazumi/pages/neosekai/widgets/neosekai_cover_image.dart';
import 'package:kazumi/services/neosekai/neosekai_exception.dart';
import 'package:kazumi/services/neosekai/neosekai_service.dart';

/// Pure-text long-form reader page for NeoSekai novel works (`kind == text`),
/// with inline illustration support, paginated chunk loading, eye-care themes,
/// typography customization, and local reading progress persistence.
class NeoSekaiNovelReaderPage extends StatefulWidget {
  const NeoSekaiNovelReaderPage({
    super.key,
    required this.args,
    required this.service,
  });

  final NeoSekaiNovelReaderRouteArgs args;
  final NeoSekaiService service;

  @override
  State<NeoSekaiNovelReaderPage> createState() =>
      _NeoSekaiNovelReaderPageState();
}

class _NeoSekaiNovelReaderPageState extends State<NeoSekaiNovelReaderPage> {
  static const int _itemsPageSize = 30;
  static const int _maxConcurrentTextDownloads = 3;
  static const double _maxContentWidth = 760.0;
  static const double _minFontSize = 14.0;
  static const double _maxFontSize = 28.0;
  static const double _minLineHeight = 1.3;
  static const double _maxLineHeight = 2.2;
  static const double _minHorizontalPadding = 12.0;
  static const double _maxHorizontalPadding = 36.0;
  static const Duration _progressSaveDebounce = Duration(milliseconds: 500);
  static const Duration _prefsSaveDebounce = Duration(milliseconds: 250);
  static const double _loadMoreTriggerDistance = 480.0;

  late final ScrollController _scrollController;
  late List<NeoSekaiUnit> _units;
  late NeoSekaiNovelReaderPrefs _prefs;

  int _currentUnitIndex = 0;
  NeoSekaiUnitDetail? _unitDetail;

  final List<_ReaderEntry> _entries = <_ReaderEntry>[];
  List<_ReaderBlock> _blocks = const <_ReaderBlock>[];

  bool _isLoadingUnits = false;
  bool _isInitialLoading = true;
  bool _isLoadingMore = false;
  NeoSekaiException? _fatalError;
  NeoSekaiException? _loadMoreError;

  int _totalItems = 0;
  int? _nextStart;

  bool _showHud = true;
  double _scrollProgress = 0.0;
  double _lastKnownScrollOffset = 0.0;
  double? _pendingRestoreScrollOffset;
  bool _isProgrammaticScroll = false;

  int _loadGeneration = 0;
  CancelToken? _loadCancelToken;
  final Map<int, Future<NeoSekaiUnitItemsPage?>> _inFlightChunkRefreshes =
      <int, Future<NeoSekaiUnitItemsPage?>>{};

  Timer? _progressSaveTimer;
  Timer? _prefsSaveTimer;

  NeoSekaiUnit? get _currentUnit {
    if (_currentUnitIndex < 0 || _currentUnitIndex >= _units.length) {
      return null;
    }
    return _units[_currentUnitIndex];
  }

  bool get _hasMoreItems => _nextStart != null && _nextStart! < _totalItems;

  bool get _hasPrevUnit {
    if (_currentUnitIndex > 0) {
      return true;
    }
    final prev = _unitDetail?.prev;
    final current = _currentUnit;
    return prev != null && (current == null || prev.id != current.id);
  }

  bool get _hasNextUnit {
    if (_currentUnitIndex + 1 < _units.length) {
      return true;
    }
    final next = _unitDetail?.next;
    final current = _currentUnit;
    return next != null && (current == null || next.id != current.id);
  }

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController()..addListener(_handleScroll);
    _units = List<NeoSekaiUnit>.of(widget.args.units);
    _prefs = _sanitizePrefs(widget.service.getNovelReaderPrefs());

    if (_units.isNotEmpty) {
      _currentUnitIndex = _clampUnitIndex(widget.args.initialUnitIndex);
      final restoreOffset = _resolveInitialRestoreOffset(_units[_currentUnitIndex]);
      if (restoreOffset != null) {
        _pendingRestoreScrollOffset = restoreOffset;
        _lastKnownScrollOffset = restoreOffset;
      }
      unawaited(
        _loadUnit(
          _currentUnitIndex,
          restoreScroll: restoreOffset != null,
          savePrevious: false,
        ),
      );
    } else {
      unawaited(_bootstrapEmptyUnits());
    }
  }

  @override
  void dispose() {
    _progressSaveTimer?.cancel();
    _prefsSaveTimer?.cancel();
    _loadCancelToken?.cancel('reader disposed');
    _persistProgressNow();
    _scrollController
      ..removeListener(_handleScroll)
      ..dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Initial bootstrap & unit loading
  // ---------------------------------------------------------------------------

  int _clampUnitIndex(int rawIndex) {
    if (_units.isEmpty) {
      return 0;
    }
    if (rawIndex < 0) {
      return 0;
    }
    if (rawIndex >= _units.length) {
      return _units.length - 1;
    }
    return rawIndex;
  }

  double? _resolveInitialRestoreOffset(NeoSekaiUnit targetUnit) {
    if (widget.args.startFromBeginning) {
      return null;
    }
    final saved = widget.service.getNovelProgress(widget.args.work.id);
    if (saved == null || saved.unitId != targetUnit.id) {
      return null;
    }
    if (!saved.scrollOffset.isFinite || saved.scrollOffset <= 0) {
      return null;
    }
    return saved.scrollOffset;
  }

  Future<void> _bootstrapEmptyUnits() async {
    final generation = ++_loadGeneration;
    _loadCancelToken?.cancel('reload units');
    final cancelToken = CancelToken();
    _loadCancelToken = cancelToken;

    setState(() {
      _isLoadingUnits = true;
      _isInitialLoading = true;
      _fatalError = null;
      _showHud = true;
    });

    try {
      final fetched = await widget.service.fetchWorkUnits(
        widget.args.work.id,
        cancelToken: cancelToken,
      );
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      _units = List<NeoSekaiUnit>.of(fetched);
      if (_units.isEmpty) {
        setState(() {
          _isLoadingUnits = false;
          _isInitialLoading = false;
          _fatalError = null;
          _blocks = const <_ReaderBlock>[];
        });
        return;
      }
      _currentUnitIndex = _clampUnitIndex(widget.args.initialUnitIndex);
      final restoreOffset =
          _resolveInitialRestoreOffset(_units[_currentUnitIndex]);
      if (restoreOffset != null) {
        _pendingRestoreScrollOffset = restoreOffset;
        _lastKnownScrollOffset = restoreOffset;
      }
      setState(() {
        _isLoadingUnits = false;
      });
      await _loadUnit(
        _currentUnitIndex,
        restoreScroll: restoreOffset != null,
        savePrevious: false,
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e) || !mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        _isLoadingUnits = false;
        _isInitialLoading = false;
        _fatalError = NeoSekaiException.network(cause: e);
        _showHud = true;
      });
    } on NeoSekaiException catch (e) {
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        _isLoadingUnits = false;
        _isInitialLoading = false;
        _fatalError = e;
        _showHud = true;
      });
    } catch (e) {
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        _isLoadingUnits = false;
        _isInitialLoading = false;
        _fatalError = NeoSekaiException(
          kind: NeoSekaiErrorKind.unknown,
          message: '加载章节目录失败：$e',
          cause: e,
        );
        _showHud = true;
      });
    }
  }

  Future<void> _loadUnit(
    int unitIndex, {
    bool restoreScroll = false,
    bool savePrevious = true,
  }) async {
    if (unitIndex < 0 || unitIndex >= _units.length) {
      return;
    }

    if (savePrevious && _currentUnit != null) {
      _persistProgressNow();
    }

    _progressSaveTimer?.cancel();
    _loadCancelToken?.cancel('unit changed');
    final cancelToken = CancelToken();
    _loadCancelToken = cancelToken;
    final generation = ++_loadGeneration;
    _inFlightChunkRefreshes.clear();

    final targetUnit = _units[unitIndex];
    final restoreOffset = restoreScroll ? _pendingRestoreScrollOffset : null;

    setState(() {
      _currentUnitIndex = unitIndex;
      _unitDetail = null;
      _entries.clear();
      _blocks = const <_ReaderBlock>[];
      _totalItems = 0;
      _nextStart = null;
      _isInitialLoading = true;
      _isLoadingMore = false;
      _fatalError = null;
      _loadMoreError = null;
      _scrollProgress = 0.0;
      if (!restoreScroll) {
        _pendingRestoreScrollOffset = null;
        _lastKnownScrollOffset = 0.0;
      }
    });

    if (!restoreScroll && _scrollController.hasClients) {
      _jumpScrollSafely(0.0);
    }

    // Best-effort unit detail fetch (provides prev/next links & fresh metadata)
    // without blocking initial text rendering.
    unawaited(
      widget.service
          .fetchUnitDetail(targetUnit.id, cancelToken: cancelToken)
          .then((detail) {
            if (!mounted || generation != _loadGeneration) {
              return;
            }
            setState(() {
              _unitDetail = detail;
              if (detail.unit.id == targetUnit.id &&
                  detail.unit.title.trim().isNotEmpty &&
                  _units[_currentUnitIndex].title.trim().isEmpty) {
                _units[_currentUnitIndex] = detail.unit;
              }
              _rebuildBlocks();
            });
          })
          .catchError((Object _) {}),
    );

    NeoSekaiUnitItemsPage itemsPage;
    try {
      itemsPage = await widget.service.fetchUnitItems(
        targetUnit.id,
        start: 0,
        limit: _itemsPageSize,
        cancelToken: cancelToken,
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e) || !mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        _isInitialLoading = false;
        _fatalError = NeoSekaiException.network(cause: e);
        _showHud = true;
      });
      return;
    } on NeoSekaiException catch (e) {
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        _isInitialLoading = false;
        _fatalError = e;
        _showHud = true;
      });
      return;
    } catch (e) {
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        _isInitialLoading = false;
        _fatalError = NeoSekaiException(
          kind: NeoSekaiErrorKind.unknown,
          message: '加载章节内容失败：$e',
          cause: e,
        );
        _showHud = true;
      });
      return;
    }

    if (!mounted || generation != _loadGeneration) {
      return;
    }

    final remoteIndices = _appendChunkEntries(
      itemsPage.items,
      chunkStart: 0,
    );

    setState(() {
      _totalItems = itemsPage.total;
      _nextStart = _resolveValidNextStart(
        previousStart: 0,
        page: itemsPage,
      );
      _isInitialLoading = false;
      _rebuildBlocks();
    });

    if (remoteIndices.isEmpty) {
      if (restoreOffset != null) {
        _schedulePendingScrollRestore();
      } else {
        _persistProgressNow();
      }
      return;
    }

    await _loadRemoteTextEntries(
      remoteIndices,
      unitId: targetUnit.id,
      generation: generation,
    );

    if (!mounted || generation != _loadGeneration) {
      return;
    }

    if (restoreOffset != null) {
      _schedulePendingScrollRestore();
    } else {
      _persistProgressNow();
    }
  }

  Future<void> _loadMoreItems() async {
    final unit = _currentUnit;
    final start = _nextStart;
    if (unit == null ||
        start == null ||
        !_hasMoreItems ||
        _isLoadingMore ||
        _isInitialLoading) {
      return;
    }

    final generation = _loadGeneration;
    final cancelToken = _loadCancelToken;

    setState(() {
      _isLoadingMore = true;
      _loadMoreError = null;
      _rebuildBlocks();
    });

    try {
      final page = await widget.service.fetchUnitItems(
        unit.id,
        start: start,
        limit: _itemsPageSize,
        cancelToken: cancelToken,
      );
      if (!mounted || generation != _loadGeneration) {
        return;
      }

      final remoteIndices = _appendChunkEntries(
        page.items,
        chunkStart: start,
      );

      setState(() {
        _totalItems = math.max(_totalItems, page.total);
        _nextStart = _resolveValidNextStart(
          previousStart: start,
          page: page,
        );
        _isLoadingMore = false;
        _loadMoreError = null;
        _rebuildBlocks();
      });

      if (remoteIndices.isNotEmpty) {
        unawaited(
          _loadRemoteTextEntries(
            remoteIndices,
            unitId: unit.id,
            generation: generation,
          ),
        );
      }
    } on DioException catch (e) {
      if (CancelToken.isCancel(e) || !mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        _isLoadingMore = false;
        _loadMoreError = NeoSekaiException.network(cause: e);
        _rebuildBlocks();
      });
    } on NeoSekaiException catch (e) {
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        _isLoadingMore = false;
        _loadMoreError = e;
        _rebuildBlocks();
      });
    } catch (e) {
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        _isLoadingMore = false;
        _loadMoreError = NeoSekaiException(
          kind: NeoSekaiErrorKind.unknown,
          message: '加载更多段落失败：$e',
          cause: e,
        );
        _rebuildBlocks();
      });
    }
  }

  int? _resolveValidNextStart({
    required int previousStart,
    required NeoSekaiUnitItemsPage page,
  }) {
    final next = page.nextStart;
    if (next == null || next <= previousStart || next >= page.total) {
      return null;
    }
    if (page.items.isEmpty) {
      return null;
    }
    return next;
  }

  List<int> _appendChunkEntries(
    List<NeoSekaiItem> items, {
    required int chunkStart,
  }) {
    final remoteIndices = <int>[];
    final existingIds = <int>{
      for (final entry in _entries)
        if (entry.item.id > 0) entry.item.id,
    };

    for (final item in items) {
      if (item.id > 0 && !existingIds.add(item.id)) {
        continue;
      }
      if (item.isImageItem) {
        _entries.add(
          _ReaderEntry(
            item: item,
            chunkStart: chunkStart,
            status: _ReaderItemStatus.ready,
          ),
        );
        continue;
      }
      if (item.isTextItem) {
        final textMedia = item.text;
        if (textMedia != null && textMedia.hasInlineContent) {
          final parsed = _parseParagraphs(
            textMedia.content!,
            format: textMedia.format,
          );
          if (parsed.isNotEmpty) {
            _entries.add(
              _ReaderEntry(
                item: item,
                chunkStart: chunkStart,
                status: _ReaderItemStatus.ready,
                paragraphs: parsed,
              ),
            );
          }
        } else if (textMedia != null && textMedia.hasRemoteFile) {
          final entryIndex = _entries.length;
          _entries.add(
            _ReaderEntry(
              item: item,
              chunkStart: chunkStart,
              status: _ReaderItemStatus.loading,
            ),
          );
          remoteIndices.add(entryIndex);
        }
      }
    }
    return remoteIndices;
  }

  Future<void> _loadRemoteTextEntries(
    List<int> entryIndices, {
    required int unitId,
    required int generation,
  }) async {
    if (entryIndices.isEmpty) {
      return;
    }

    var cursor = 0;
    final workerCount = math.min(_maxConcurrentTextDownloads, entryIndices.length);

    Future<void> worker() async {
      while (true) {
        if (!mounted || generation != _loadGeneration) {
          return;
        }
        final nextPos = cursor++;
        if (nextPos >= entryIndices.length) {
          return;
        }
        await _fetchSingleRemoteTextEntry(
          entryIndices[nextPos],
          unitId: unitId,
          generation: generation,
        );
      }
    }

    await Future.wait<void>(
      List<Future<void>>.generate(workerCount, (_) => worker()),
    );
  }

  Future<void> _fetchSingleRemoteTextEntry(
    int entryIndex, {
    required int unitId,
    required int generation,
  }) async {
    if (!mounted ||
        generation != _loadGeneration ||
        entryIndex < 0 ||
        entryIndex >= _entries.length) {
      return;
    }

    final entry = _entries[entryIndex];
    final file = entry.item.text?.file;
    if (file == null || file.candidateUrls.isEmpty) {
      setState(() {
        entry.status = _ReaderItemStatus.ready;
        entry.paragraphs = const <_ParagraphPiece>[];
        entry.error = null;
        _rebuildBlocks();
      });
      return;
    }

    try {
      final rawText = await widget.service.downloadMediaText(
        file,
        onRefreshExpired: () => _refreshExpiredTextFile(
          unitId: unitId,
          chunkStart: entry.chunkStart,
          targetItem: entry.item,
          generation: generation,
        ),
      );
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      final parsed = _parseParagraphs(
        rawText,
        format: entry.item.text?.format,
      );
      setState(() {
        entry.status = _ReaderItemStatus.ready;
        entry.paragraphs = parsed;
        entry.error = null;
        _rebuildBlocks();
      });
    } on DioException catch (e) {
      if (CancelToken.isCancel(e) || !mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        entry.status = _ReaderItemStatus.error;
        entry.error = NeoSekaiException.network(cause: e);
        _rebuildBlocks();
      });
    } on NeoSekaiException catch (e) {
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        entry.status = _ReaderItemStatus.error;
        entry.error = e;
        _rebuildBlocks();
      });
    } catch (e) {
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        entry.status = _ReaderItemStatus.error;
        entry.error = NeoSekaiException(
          kind: NeoSekaiErrorKind.unknown,
          message: '章节正文加载失败：$e',
          cause: e,
        );
        _rebuildBlocks();
      });
    }
  }

  Future<NeoSekaiMediaFile?> _refreshExpiredTextFile({
    required int unitId,
    required int chunkStart,
    required NeoSekaiItem targetItem,
    required int generation,
  }) async {
    if (!mounted || generation != _loadGeneration) {
      return null;
    }

    final existingFuture = _inFlightChunkRefreshes[chunkStart];
    final Future<NeoSekaiUnitItemsPage?> chunkFuture;
    if (existingFuture != null) {
      chunkFuture = existingFuture;
    } else {
      late final Future<NeoSekaiUnitItemsPage?> created;
      created = () async {
        try {
          return await widget.service.fetchUnitItems(
            unitId,
            start: chunkStart,
            limit: _itemsPageSize,
            cancelToken: _loadCancelToken,
          );
        } finally {
          if (identical(_inFlightChunkRefreshes[chunkStart], created)) {
            _inFlightChunkRefreshes.remove(chunkStart);
          }
        }
      }();
      _inFlightChunkRefreshes[chunkStart] = created;
      chunkFuture = created;
    }

    final refreshedPage = await chunkFuture;
    if (!mounted || generation != _loadGeneration || refreshedPage == null) {
      return null;
    }

    // Update items in this chunk with fresh signed URLs for the current session.
    final byId = <int, NeoSekaiItem>{
      for (final item in refreshedPage.items)
        if (item.id > 0) item.id: item,
    };
    final byIndex = <int, NeoSekaiItem>{
      for (final item in refreshedPage.items) item.index: item,
    };

    for (final entry in _entries) {
      if (entry.chunkStart != chunkStart) {
        continue;
      }
      final updated = byId[entry.item.id] ?? byIndex[entry.item.index];
      if (updated != null) {
        entry.item = updated;
      }
    }

    final matched = byId[targetItem.id] ?? byIndex[targetItem.index];
    return matched?.text?.file;
  }

  Future<void> _retrySingleEntry(int entryIndex) async {
    final unit = _currentUnit;
    if (unit == null || entryIndex < 0 || entryIndex >= _entries.length) {
      return;
    }
    final generation = _loadGeneration;
    setState(() {
      _entries[entryIndex].status = _ReaderItemStatus.loading;
      _entries[entryIndex].error = null;
      _rebuildBlocks();
    });
    await _fetchSingleRemoteTextEntry(
      entryIndex,
      unitId: unit.id,
      generation: generation,
    );
  }

  Future<void> _retryCurrentUnit() async {
    if (_units.isEmpty) {
      await _bootstrapEmptyUnits();
      return;
    }
    final restore = _pendingRestoreScrollOffset != null;
    await _loadUnit(
      _currentUnitIndex,
      restoreScroll: restore,
      savePrevious: false,
    );
  }

  // ---------------------------------------------------------------------------
  // Chapter navigation (supports unitDetail.prev / unitDetail.next)
  // ---------------------------------------------------------------------------

  Future<void> _goToPreviousUnit() async {
    if (_currentUnitIndex > 0) {
      await _loadUnit(_currentUnitIndex - 1);
      return;
    }
    final prev = _unitDetail?.prev;
    if (prev == null) {
      return;
    }
    final existingIdx = _units.indexWhere((u) => u.id == prev.id);
    if (existingIdx != -1) {
      await _loadUnit(existingIdx);
      return;
    }
    _units.insert(_currentUnitIndex, prev);
    await _loadUnit(_currentUnitIndex);
  }

  Future<void> _goToNextUnit() async {
    if (_currentUnitIndex + 1 < _units.length) {
      await _loadUnit(_currentUnitIndex + 1);
      return;
    }
    final next = _unitDetail?.next;
    if (next == null) {
      return;
    }
    final existingIdx = _units.indexWhere((u) => u.id == next.id);
    if (existingIdx != -1) {
      await _loadUnit(existingIdx);
      return;
    }
    final insertIndex = _currentUnitIndex + 1;
    _units.insert(insertIndex, next);
    await _loadUnit(insertIndex);
  }

  // ---------------------------------------------------------------------------
  // Scroll handling, progress restoration & persistence
  // ---------------------------------------------------------------------------

  void _handleScroll() {
    if (!_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    final pixels = position.pixels.clamp(0.0, double.infinity).toDouble();
    final maxExtent = position.maxScrollExtent;

    if (!_isProgrammaticScroll) {
      _lastKnownScrollOffset = pixels;
    }

    final ratio = maxExtent > 0 ? (pixels / maxExtent).clamp(0.0, 1.0) : 0.0;
    if ((ratio * 100).round() != (_scrollProgress * 100).round()) {
      setState(() {
        _scrollProgress = ratio;
      });
    } else {
      _scrollProgress = ratio;
    }

    if (!_isProgrammaticScroll) {
      _scheduleDebouncedProgressSave();
    }

    if (_hasMoreItems &&
        !_isLoadingMore &&
        !_isInitialLoading &&
        _loadMoreError == null &&
        maxExtent > 0 &&
        maxExtent - pixels <= _loadMoreTriggerDistance) {
      unawaited(_loadMoreItems());
    }
  }

  void _jumpScrollSafely(double offset) {
    if (!_scrollController.hasClients) {
      return;
    }
    final maxExtent = _scrollController.position.maxScrollExtent;
    final clamped = offset.clamp(0.0, maxExtent).toDouble();
    _isProgrammaticScroll = true;
    try {
      _scrollController.jumpTo(clamped);
      _lastKnownScrollOffset = clamped;
    } finally {
      _isProgrammaticScroll = false;
    }
  }

  void _schedulePendingScrollRestore() {
    final target = _pendingRestoreScrollOffset;
    if (target == null || target <= 0) {
      _pendingRestoreScrollOffset = null;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      final pending = _pendingRestoreScrollOffset;
      if (pending == null || !_scrollController.hasClients) {
        return;
      }
      final maxExtent = _scrollController.position.maxScrollExtent;
      if (maxExtent <= 0) {
        _pendingRestoreScrollOffset = null;
        return;
      }
      _pendingRestoreScrollOffset = null;
      _jumpScrollSafely(pending);
      final ratio = (pending.clamp(0.0, maxExtent) / maxExtent).clamp(0.0, 1.0);
      setState(() {
        _scrollProgress = ratio;
      });
    });
  }

  void _scheduleDebouncedProgressSave() {
    _progressSaveTimer?.cancel();
    _progressSaveTimer = Timer(_progressSaveDebounce, _persistProgressNow);
  }

  void _persistProgressNow() {
    _progressSaveTimer?.cancel();
    final unit = _currentUnit;
    if (unit == null) {
      return;
    }
    // Avoid overwriting saved offset with 0 while initial load hasn't restored yet.
    if (_isInitialLoading && _pendingRestoreScrollOffset != null) {
      return;
    }

    double offset = _lastKnownScrollOffset;
    if (_scrollController.hasClients) {
      offset = _scrollController.position.pixels;
    }
    if (!offset.isFinite || offset < 0) {
      offset = 0.0;
    }

    final progress = NeoSekaiNovelProgress(
      workId: widget.args.work.id,
      unitId: unit.id,
      unitIndex: _currentUnitIndex,
      unitTitle: _resolveUnitTitle(unit, _currentUnitIndex),
      itemIndex: _estimateCurrentItemIndex(),
      scrollOffset: offset,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    unawaited(widget.service.saveNovelProgress(progress));
  }

  int _estimateCurrentItemIndex() {
    if (_entries.isEmpty) {
      return 0;
    }
    return (_scrollProgress * (_entries.length - 1))
        .round()
        .clamp(0, _entries.length - 1);
  }

  // ---------------------------------------------------------------------------
  // Preferences
  // ---------------------------------------------------------------------------

  NeoSekaiNovelReaderPrefs _sanitizePrefs(NeoSekaiNovelReaderPrefs raw) {
    return raw.copyWith(
      fontSize: raw.fontSize.clamp(_minFontSize, _maxFontSize).toDouble(),
      lineHeight: raw.lineHeight.clamp(_minLineHeight, _maxLineHeight).toDouble(),
      horizontalPadding: raw.horizontalPadding
          .clamp(_minHorizontalPadding, _maxHorizontalPadding)
          .toDouble(),
    );
  }

  void _updatePrefs(
    NeoSekaiNovelReaderPrefs updated, {
    bool immediate = false,
  }) {
    final sanitized = _sanitizePrefs(updated);
    setState(() {
      _prefs = sanitized;
    });
    _prefsSaveTimer?.cancel();
    if (immediate) {
      unawaited(widget.service.saveNovelReaderPrefs(sanitized));
    } else {
      _prefsSaveTimer = Timer(_prefsSaveDebounce, () {
        unawaited(widget.service.saveNovelReaderPrefs(sanitized));
      });
    }
  }

  // ---------------------------------------------------------------------------
  // Content parsing & block list generation
  // ---------------------------------------------------------------------------

  void _rebuildBlocks() {
    final unit = _currentUnit;
    if (unit == null ||
        (_entries.isEmpty &&
            !_hasMoreItems &&
            !_isLoadingMore &&
            _loadMoreError == null)) {
      _blocks = const <_ReaderBlock>[];
      return;
    }

    final chapterTitle = _resolveUnitTitle(unit, _currentUnitIndex);
    final metaParts = <String>[];
    final wordCount = _unitDetail?.unit.wordCount ?? unit.wordCount;
    if (wordCount != null && wordCount > 0) {
      metaParts.add(
        wordCount >= 10000
            ? '约 ${(wordCount / 10000).toStringAsFixed(1)} 万字'
            : '约 $wordCount 字',
      );
    }
    if (_units.length > 1) {
      metaParts.add('第 ${_currentUnitIndex + 1} / ${_units.length} 章');
    }

    final blocks = <_ReaderBlock>[
      _ChapterHeaderBlock(
        title: chapterTitle,
        meta: metaParts.isEmpty ? null : metaParts.join(' · '),
      ),
    ];

    final multipleEntries = _entries.length > 1;
    for (var i = 0; i < _entries.length; i++) {
      final entry = _entries[i];
      final item = entry.item;

      if (item.isImageItem) {
        blocks.add(_ImageBlock(item: item));
        continue;
      }

      final sectionTitle = _resolveItemSectionTitle(
        item,
        chapterTitle: chapterTitle,
        hasMultipleEntries: multipleEntries,
      );

      switch (entry.status) {
        case _ReaderItemStatus.loading:
          if (sectionTitle != null) {
            blocks.add(_SectionTitleBlock(title: sectionTitle));
          }
          blocks.add(
            _ItemLoadingBlock(
              label: sectionTitle == null ? '正在加载章节正文...' : '正在加载「$sectionTitle」...',
            ),
          );
        case _ReaderItemStatus.error:
          if (sectionTitle != null) {
            blocks.add(_SectionTitleBlock(title: sectionTitle));
          }
          blocks.add(
            _ItemErrorBlock(
              entryIndex: i,
              error: entry.error ??
                  NeoSekaiException.network(message: '章节段落加载失败'),
            ),
          );
        case _ReaderItemStatus.ready:
          if (entry.paragraphs.isEmpty) {
            continue;
          }
          if (sectionTitle != null) {
            blocks.add(_SectionTitleBlock(title: sectionTitle));
          }
          for (final piece in entry.paragraphs) {
            blocks.add(
              _ParagraphBlock(
                text: piece.text,
                extraTopGap: piece.extraTopGap,
              ),
            );
          }
      }
    }

    if (_hasMoreItems || _isLoadingMore || _loadMoreError != null) {
      blocks.add(const _LoadMoreBlock());
    }

    blocks.add(const _ChapterFooterBlock());
    _blocks = blocks;
  }

  String? _resolveItemSectionTitle(
    NeoSekaiItem item, {
    required String chapterTitle,
    required bool hasMultipleEntries,
  }) {
    final candidate =
        (item.text?.title?.trim().isNotEmpty == true ? item.text!.title : item.title)
            ?.trim();
    if (candidate == null || candidate.isEmpty) {
      return null;
    }
    if (!hasMultipleEntries && candidate == chapterTitle) {
      return null;
    }
    return candidate;
  }

  static List<_ParagraphPiece> _parseParagraphs(
    String raw, {
    String? format,
  }) {
    var text = raw;
    if (format?.trim().toLowerCase() == 'html' || _looksLikeHtmlDocument(text)) {
      text = _stripHtml(text);
    }
    final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final lines = normalized.split('\n');
    final result = <_ParagraphPiece>[];
    var consecutiveBlanks = 0;

    for (final line in lines) {
      final trimmedRight = line.replaceFirst(RegExp(r'[ \t]+$'), '');
      if (trimmedRight.trim().isEmpty) {
        consecutiveBlanks++;
        continue;
      }
      result.add(
        _ParagraphPiece(
          text: trimmedRight,
          extraTopGap: result.isNotEmpty && consecutiveBlanks >= 2,
        ),
      );
      consecutiveBlanks = 0;
    }
    return result;
  }

  static bool _looksLikeHtmlDocument(String raw) {
    final trimmed = raw.trimLeft().toLowerCase();
    return trimmed.startsWith('<!doctype html') ||
        trimmed.startsWith('<html') ||
        (trimmed.startsWith('<p>') && trimmed.contains('</p>'));
  }

  static String _stripHtml(String html) {
    var result = html;
    result = result.replaceAll(
      RegExp(r'<(script|style)[^>]*>[\s\S]*?</\1>', caseSensitive: false),
      '',
    );
    result = result.replaceAll(
      RegExp(r'<br\s*/?>', caseSensitive: false),
      '\n',
    );
    result = result.replaceAll(
      RegExp(r'</(p|div|li|h[1-6]|blockquote|section|article)>',
          caseSensitive: false),
      '\n\n',
    );
    result = result.replaceAll(RegExp(r'<[^>]+>'), '');
    result = result
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'");
    return result;
  }

  bool get _hasAnyReadableEntry {
    if (_hasMoreItems || _isLoadingMore || _loadMoreError != null) {
      return true;
    }
    for (final entry in _entries) {
      if (entry.item.isImageItem) {
        return true;
      }
      if (entry.status == _ReaderItemStatus.loading) {
        return true;
      }
      if (entry.status == _ReaderItemStatus.ready &&
          entry.paragraphs.isNotEmpty) {
        return true;
      }
    }
    return false;
  }

  NeoSekaiException? get _allEntriesFailedError {
    if (_entries.isEmpty) {
      return null;
    }
    NeoSekaiException? firstError;
    for (final entry in _entries) {
      if (entry.status != _ReaderItemStatus.error) {
        return null;
      }
      firstError ??= entry.error;
    }
    return firstError;
  }

  String _resolveUnitTitle(NeoSekaiUnit? unit, int index) {
    final raw = unit?.title.trim() ?? '';
    if (raw.isNotEmpty) {
      return raw;
    }
    return '第 ${index + 1} 章';
  }

  void _toggleHud() {
    setState(() {
      _showHud = !_showHud;
    });
  }

  // ---------------------------------------------------------------------------
  // Bottom sheets: Typography Settings & Chapter List
  // ---------------------------------------------------------------------------

  void _showTypographySheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final palette = _NovelPalette.resolve(context, _prefs.theme);

            void applyPrefs(
              NeoSekaiNovelReaderPrefs next, {
              bool immediate = false,
            }) {
              _updatePrefs(next, immediate: immediate);
              setSheetState(() {});
            }

            return Container(
              decoration: BoxDecoration(
                color: palette.barBackground,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(20),
                ),
                border: Border(
                  top: BorderSide(color: palette.divider.withValues(alpha: 0.7)),
                ),
              ),
              child: SafeArea(
                top: false,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: Container(
                          width: 36,
                          height: 4,
                          margin: const EdgeInsets.only(bottom: 14),
                          decoration: BoxDecoration(
                            color: palette.secondaryText.withValues(alpha: 0.35),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          Icon(
                            Icons.tune_rounded,
                            size: 20,
                            color: palette.text,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '阅读排版与主题',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                color: palette.text,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: () => applyPrefs(
                              const NeoSekaiNovelReaderPrefs(),
                              immediate: true,
                            ),
                            style: TextButton.styleFrom(
                              foregroundColor: palette.accent,
                            ),
                            child: const Text('恢复默认'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Text(
                        '背景主题',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: palette.secondaryText,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: NeoSekaiNovelTheme.values.map((themeOption) {
                          final selected = _prefs.theme == themeOption;
                          final preview =
                              _NovelPalette.resolve(context, themeOption);
                          return InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: () => applyPrefs(
                              _prefs.copyWith(theme: themeOption),
                              immediate: true,
                            ),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 160),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 9,
                              ),
                              decoration: BoxDecoration(
                                color: selected
                                    ? palette.accent.withValues(alpha: 0.14)
                                    : palette.background,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: selected
                                      ? palette.accent
                                      : palette.divider,
                                  width: selected ? 1.6 : 1.0,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 18,
                                    height: 18,
                                    decoration: BoxDecoration(
                                      color: preview.background,
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: preview.text.withValues(alpha: 0.35),
                                        width: 1,
                                      ),
                                    ),
                                    child: selected
                                        ? Icon(
                                            Icons.check_rounded,
                                            size: 12,
                                            color: preview.text,
                                          )
                                        : null,
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    themeOption.label,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: selected
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      color: palette.text,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }).toList(growable: false),
                      ),
                      const SizedBox(height: 18),
                      _SettingHeaderRow(
                        label: '字号大小',
                        valueText: '${_prefs.fontSize.round()} pt',
                        palette: palette,
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          _StepperPillButton(
                            label: 'A-',
                            enabled: _prefs.fontSize > _minFontSize,
                            palette: palette,
                            onPressed: () => applyPrefs(
                              _prefs.copyWith(
                                fontSize: (_prefs.fontSize - 1.0)
                                    .clamp(_minFontSize, _maxFontSize)
                                    .toDouble(),
                              ),
                              immediate: true,
                            ),
                          ),
                          Expanded(
                            child: SliderTheme(
                              data: _sliderTheme(context, palette),
                              child: Slider(
                                value: _prefs.fontSize,
                                min: _minFontSize,
                                max: _maxFontSize,
                                divisions: (_maxFontSize - _minFontSize).round(),
                                onChanged: (val) => applyPrefs(
                                  _prefs.copyWith(fontSize: val.roundToDouble()),
                                ),
                                onChangeEnd: (val) => applyPrefs(
                                  _prefs.copyWith(fontSize: val.roundToDouble()),
                                  immediate: true,
                                ),
                              ),
                            ),
                          ),
                          _StepperPillButton(
                            label: 'A+',
                            enabled: _prefs.fontSize < _maxFontSize,
                            palette: palette,
                            onPressed: () => applyPrefs(
                              _prefs.copyWith(
                                fontSize: (_prefs.fontSize + 1.0)
                                    .clamp(_minFontSize, _maxFontSize)
                                    .toDouble(),
                              ),
                              immediate: true,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      _SettingHeaderRow(
                        label: '行距',
                        valueText: '${_prefs.lineHeight.toStringAsFixed(2)}x',
                        palette: palette,
                      ),
                      SliderTheme(
                        data: _sliderTheme(context, palette),
                        child: Slider(
                          value: _prefs.lineHeight,
                          min: _minLineHeight,
                          max: _maxLineHeight,
                          divisions: 18,
                          onChanged: (val) => applyPrefs(
                            _prefs.copyWith(
                              lineHeight: (val * 20).round() / 20.0,
                            ),
                          ),
                          onChangeEnd: (val) => applyPrefs(
                            _prefs.copyWith(
                              lineHeight: (val * 20).round() / 20.0,
                            ),
                            immediate: true,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      _SettingHeaderRow(
                        label: '左右页边距',
                        valueText: '${_prefs.horizontalPadding.round()} px',
                        palette: palette,
                      ),
                      SliderTheme(
                        data: _sliderTheme(context, palette),
                        child: Slider(
                          value: _prefs.horizontalPadding,
                          min: _minHorizontalPadding,
                          max: _maxHorizontalPadding,
                          divisions: 12,
                          onChanged: (val) => applyPrefs(
                            _prefs.copyWith(
                              horizontalPadding: val.roundToDouble(),
                            ),
                          ),
                          onChangeEnd: (val) => applyPrefs(
                            _prefs.copyWith(
                              horizontalPadding: val.roundToDouble(),
                            ),
                            immediate: true,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  SliderThemeData _sliderTheme(BuildContext context, _NovelPalette palette) {
    return SliderTheme.of(context).copyWith(
      activeTrackColor: palette.accent,
      inactiveTrackColor: palette.divider,
      thumbColor: palette.accent,
      overlayColor: palette.accent.withValues(alpha: 0.16),
      trackHeight: 3.5,
    );
  }

  void _showChapterListSheet() {
    final palette = _NovelPalette.resolve(context, _prefs.theme);
    final workTitle = widget.args.work.title.trim().isEmpty
        ? '未命名作品'
        : widget.args.work.title.trim();

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (sheetContext) {
        return _ChapterListSheet(
          palette: palette,
          workTitle: workTitle,
          units: List<NeoSekaiUnit>.unmodifiable(_units),
          currentUnitIndex: _currentUnitIndex,
          resolveUnitTitle: _resolveUnitTitle,
          onSelectUnit: (index) {
            Navigator.of(sheetContext).pop();
            if (index != _currentUnitIndex) {
              unawaited(_loadUnit(index));
            }
          },
          onClose: () => Navigator.of(sheetContext).pop(),
        );
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Main build & body states
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final palette = _NovelPalette.resolve(context, _prefs.theme);
    final overlayStyle = palette.brightness == Brightness.dark
        ? SystemUiOverlayStyle.light
        : SystemUiOverlayStyle.dark;

    final allEntriesError =
        (!_isInitialLoading && _fatalError == null && !_hasAnyReadableEntry)
            ? _allEntriesFailedError
            : null;
    final activeError = _fatalError ?? allEntriesError;
    final isEmptyState = !_isLoadingUnits &&
        !_isInitialLoading &&
        activeError == null &&
        (_units.isEmpty || !_hasAnyReadableEntry);

    final forceShowHud = _isLoadingUnits ||
        _isInitialLoading ||
        activeError != null ||
        isEmptyState;
    final hudVisible = forceShowHud || _showHud;

    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {
        _persistProgressNow();
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: overlayStyle.copyWith(
          statusBarColor: Colors.transparent,
        ),
        child: Scaffold(
          backgroundColor: palette.background,
          body: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            color: palette.background,
            child: Stack(
              children: [
                Positioned.fill(
                  child: _buildBody(
                    context,
                    palette: palette,
                    activeError: activeError,
                    isEmptyState: isEmptyState,
                  ),
                ),
                if (!hudVisible && _currentUnit != null)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: _buildSubtleStatusStrip(context, palette),
                  ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: _buildAnimatedTopBar(
                    context,
                    palette: palette,
                    visible: hudVisible,
                  ),
                ),
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  child: _buildAnimatedBottomBar(
                    context,
                    palette: palette,
                    visible: hudVisible,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(
    BuildContext context, {
    required _NovelPalette palette,
    required NeoSekaiException? activeError,
    required bool isEmptyState,
  }) {
    if (_isLoadingUnits || _isInitialLoading) {
      return _buildLoadingView(palette);
    }

    if (activeError != null) {
      return _buildErrorView(palette, activeError);
    }

    if (isEmptyState) {
      return _buildEmptyView(palette);
    }

    final mediaPadding = MediaQuery.paddingOf(context);
    final topPadding = mediaPadding.top + 72.0;
    final bottomPadding = mediaPadding.bottom + 84.0;

    return NotificationListener<ScrollStartNotification>(
      onNotification: (notification) {
        if (notification.dragDetails != null) {
          _pendingRestoreScrollOffset = null;
        }
        return false;
      },
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: _toggleHud,
        child: Scrollbar(
          controller: _scrollController,
          child: CustomScrollView(
            controller: _scrollController,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.only(top: topPadding, bottom: bottomPadding),
                sliver: SliverList.builder(
                  itemCount: _blocks.length,
                  itemBuilder: (context, index) => _buildBlock(
                    context,
                    _blocks[index],
                    palette: palette,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBlock(
    BuildContext context,
    _ReaderBlock block, {
    required _NovelPalette palette,
  }) {
    final Widget child;
    switch (block) {
      case _ChapterHeaderBlock():
        child = Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(
                block.title,
                onTap: _toggleHud,
                style: TextStyle(
                  fontSize: math.min(_prefs.fontSize + 6.0, 32.0),
                  fontWeight: FontWeight.w700,
                  height: 1.35,
                  color: palette.text,
                ),
              ),
              if (block.meta != null) ...[
                const SizedBox(height: 8),
                Text(
                  block.meta!,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: palette.secondaryText,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Divider(height: 1, color: palette.divider.withValues(alpha: 0.7)),
            ],
          ),
        );

      case _SectionTitleBlock():
        child = Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 12),
          child: SelectableText(
            block.title,
            onTap: _toggleHud,
            style: TextStyle(
              fontSize: _prefs.fontSize + 2.0,
              fontWeight: FontWeight.w600,
              height: 1.4,
              color: palette.text,
            ),
          ),
        );

      case _ParagraphBlock():
        final paragraphGap = _prefs.fontSize * 0.65;
        child = Padding(
          padding: EdgeInsets.only(
            top: block.extraTopGap ? paragraphGap * 0.75 : 0,
            bottom: paragraphGap,
          ),
          child: SelectableText(
            block.text,
            onTap: _toggleHud,
            style: TextStyle(
              fontSize: _prefs.fontSize,
              height: _prefs.lineHeight,
              color: palette.text,
              letterSpacing: 0.2,
            ),
          ),
        );

      case _ImageBlock():
        child = _buildInlineIllustration(block.item, palette: palette);

      case _ItemLoadingBlock():
        child = Container(
          margin: const EdgeInsets.symmetric(vertical: 14),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          decoration: BoxDecoration(
            color: palette.cardBackground,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: palette.divider.withValues(alpha: 0.65)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: palette.accent,
                ),
              ),
              const SizedBox(width: 12),
              Flexible(
                child: Text(
                  block.label,
                  style: TextStyle(
                    fontSize: 13.5,
                    color: palette.secondaryText,
                  ),
                ),
              ),
            ],
          ),
        );

      case _ItemErrorBlock():
        child = Container(
          margin: const EdgeInsets.symmetric(vertical: 14),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: palette.cardBackground,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: palette.divider),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    _iconForError(block.error.kind),
                    size: 18,
                    color: palette.accent,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _titleForError(block.error.kind),
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: palette.text,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                block.error.message,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.45,
                  color: palette.secondaryText,
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: () => unawaited(_retrySingleEntry(block.entryIndex)),
                style: FilledButton.styleFrom(
                  backgroundColor: palette.accent.withValues(alpha: 0.14),
                  foregroundColor: palette.accent,
                ),
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('重试加载'),
              ),
            ],
          ),
        );

      case _LoadMoreBlock():
        child = _buildLoadMoreSection(palette);

      case _ChapterFooterBlock():
        child = _buildChapterFooterCard(palette);
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _maxContentWidth),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: _prefs.horizontalPadding),
          child: child,
        ),
      ),
    );
  }

  Widget _buildInlineIllustration(
    NeoSekaiItem item, {
    required _NovelPalette palette,
  }) {
    final image = item.image;
    final rawRatio = image?.aspectRatioFor(NeoSekaiImageStyle.large);
    final aspectRatio = (rawRatio != null && rawRatio.isFinite && rawRatio > 0)
        ? rawRatio.clamp(0.4, 2.5).toDouble()
        : null;
    final caption = item.title?.trim() ?? '';

    final Widget imageWidget = aspectRatio != null
        ? AspectRatio(
            aspectRatio: aspectRatio,
            child: NeoSekaiCoverImage(
              image: image,
              preferredStyle: NeoSekaiImageStyle.large,
              fit: BoxFit.contain,
              borderRadius: BorderRadius.circular(10),
              fallbackIcon: Icons.broken_image_outlined,
            ),
          )
        : SizedBox(
            height: 280,
            width: double.infinity,
            child: NeoSekaiCoverImage(
              image: image,
              preferredStyle: NeoSekaiImageStyle.large,
              fit: BoxFit.contain,
              borderRadius: BorderRadius.circular(10),
              fallbackIcon: Icons.broken_image_outlined,
            ),
          );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            decoration: BoxDecoration(
              color: palette.cardBackground,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: palette.divider.withValues(alpha: 0.55),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: imageWidget,
          ),
          if (caption.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              caption,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                color: palette.secondaryText,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildLoadMoreSection(_NovelPalette palette) {
    if (_isLoadingMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: palette.accent,
              ),
            ),
            const SizedBox(width: 10),
            Text(
              '正在加载更多章节段落...',
              style: TextStyle(
                fontSize: 13.5,
                color: palette.secondaryText,
              ),
            ),
          ],
        ),
      );
    }

    if (_loadMoreError != null) {
      return Container(
        margin: const EdgeInsets.symmetric(vertical: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: palette.cardBackground,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: palette.divider),
        ),
        child: Row(
          children: [
            Icon(
              _iconForError(_loadMoreError!.kind),
              size: 18,
              color: palette.accent,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _loadMoreError!.message,
                style: TextStyle(
                  fontSize: 13,
                  color: palette.secondaryText,
                ),
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: () => unawaited(_loadMoreItems()),
              style: TextButton.styleFrom(foregroundColor: palette.accent),
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }

    final remaining = _nextStart != null
        ? math.max(0, _totalItems - _nextStart!)
        : 0;
    final buttonLabel = remaining > 0
        ? '加载更多章节段落（剩余 $remaining 段）'
        : '加载更多章节段落';

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: OutlinedButton.icon(
          onPressed: () => unawaited(_loadMoreItems()),
          style: OutlinedButton.styleFrom(
            foregroundColor: palette.accent,
            side: BorderSide(color: palette.divider),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          icon: const Icon(Icons.expand_more_rounded, size: 18),
          label: Text(buttonLabel),
        ),
      ),
    );
  }

  Widget _buildChapterFooterCard(_NovelPalette palette) {
    final unitTitle = _resolveUnitTitle(_currentUnit, _currentUnitIndex);
    final isEndOfChapter = !_hasMoreItems;

    return Container(
      margin: const EdgeInsets.only(top: 24, bottom: 16),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: palette.cardBackground,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: palette.divider.withValues(alpha: 0.75)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                isEndOfChapter
                    ? Icons.auto_stories_rounded
                    : Icons.bookmark_border_rounded,
                size: 18,
                color: palette.accent,
              ),
              const SizedBox(width: 8),
              Text(
                isEndOfChapter ? '本章已读完' : '章节导航',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                ),
              ),
              const Spacer(),
              if (_units.isNotEmpty)
                Text(
                  '第 ${_currentUnitIndex + 1} / ${_units.length} 章',
                  style: TextStyle(
                    fontSize: 12,
                    color: palette.secondaryText,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            unitTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              color: palette.secondaryText,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed:
                      _hasPrevUnit ? () => unawaited(_goToPreviousUnit()) : null,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: palette.text,
                    disabledForegroundColor:
                        palette.secondaryText.withValues(alpha: 0.45),
                    side: BorderSide(
                      color: _hasPrevUnit
                          ? palette.divider
                          : palette.divider.withValues(alpha: 0.45),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: const Icon(Icons.chevron_left_rounded, size: 18),
                  label: const Text('上一章'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed:
                      _hasNextUnit ? () => unawaited(_goToNextUnit()) : null,
                  style: FilledButton.styleFrom(
                    backgroundColor: palette.accent,
                    foregroundColor: palette.onAccent,
                    disabledBackgroundColor:
                        palette.divider.withValues(alpha: 0.5),
                    disabledForegroundColor:
                        palette.secondaryText.withValues(alpha: 0.6),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: const Icon(Icons.chevron_right_rounded, size: 18),
                  iconAlignment: IconAlignment.end,
                  label: Text(_hasNextUnit ? '下一章' : '已是最后一章'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildLoadingView(_NovelPalette palette) {
    final unitTitle = _currentUnit != null
        ? _resolveUnitTitle(_currentUnit, _currentUnitIndex)
        : widget.args.work.title.trim();

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: palette.accent),
            const SizedBox(height: 18),
            Text(
              _isLoadingUnits ? '正在获取章节目录...' : '正在加载章节内容...',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w500,
                color: palette.text,
              ),
            ),
            if (unitTitle.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                unitTitle,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  color: palette.secondaryText,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildErrorView(
    _NovelPalette palette,
    NeoSekaiException error,
  ) {
    final retryLabel =
        error.isUrlExpired ? '刷新章节重试' : '重试';

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 48),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: palette.cardBackground,
                  shape: BoxShape.circle,
                  border: Border.all(color: palette.divider),
                ),
                child: Icon(
                  _iconForError(error.kind),
                  size: 30,
                  color: palette.accent,
                ),
              ),
              const SizedBox(height: 18),
              Text(
                _titleForError(error.kind),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                error.message,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.5,
                  color: palette.secondaryText,
                ),
              ),
              const SizedBox(height: 22),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: () => unawaited(_retryCurrentUnit()),
                    style: FilledButton.styleFrom(
                      backgroundColor: palette.accent,
                      foregroundColor: palette.onAccent,
                    ),
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: Text(retryLabel),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => Navigator.of(context).maybePop(),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: palette.text,
                      side: BorderSide(color: palette.divider),
                    ),
                    icon: const Icon(Icons.arrow_back_rounded, size: 18),
                    label: const Text('返回'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyView(_NovelPalette palette) {
    final noUnits = _units.isEmpty;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 48),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: palette.cardBackground,
                  shape: BoxShape.circle,
                  border: Border.all(color: palette.divider),
                ),
                child: Icon(
                  Icons.auto_stories_outlined,
                  size: 30,
                  color: palette.secondaryText,
                ),
              ),
              const SizedBox(height: 18),
              Text(
                noUnits ? '暂无可阅读章节' : '本章节暂无正文内容',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                noUnits
                    ? '当前作品尚未包含可阅读的章节列表，请稍后重试或返回作品详情页。'
                    : '该章节没有返回可展示的文本或插图内容，可以尝试刷新或切换其他章节。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.5,
                  color: palette.secondaryText,
                ),
              ),
              const SizedBox(height: 22),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: () => unawaited(_retryCurrentUnit()),
                    style: FilledButton.styleFrom(
                      backgroundColor: palette.accent,
                      foregroundColor: palette.onAccent,
                    ),
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('重试'),
                  ),
                  if (!noUnits && _hasNextUnit)
                    FilledButton.tonalIcon(
                      onPressed: () => unawaited(_goToNextUnit()),
                      style: FilledButton.styleFrom(
                        backgroundColor: palette.accent.withValues(alpha: 0.14),
                        foregroundColor: palette.accent,
                      ),
                      icon: const Icon(Icons.chevron_right_rounded, size: 18),
                      label: const Text('下一章'),
                    ),
                  OutlinedButton.icon(
                    onPressed: () => Navigator.of(context).maybePop(),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: palette.text,
                      side: BorderSide(color: palette.divider),
                    ),
                    icon: const Icon(Icons.arrow_back_rounded, size: 18),
                    label: const Text('返回'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // HUD top / bottom bars & subtle distraction-free footer strip
  // ---------------------------------------------------------------------------

  Widget _buildSubtleStatusStrip(BuildContext context, _NovelPalette palette) {
    final unitTitle = _resolveUnitTitle(_currentUnit, _currentUnitIndex);
    final percent = (_scrollProgress * 100).round().clamp(0, 100);

    return IgnorePointer(
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  unitTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: palette.secondaryText.withValues(alpha: 0.72),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Text(
                '$percent%',
                style: TextStyle(
                  fontSize: 11,
                  color: palette.secondaryText.withValues(alpha: 0.72),
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAnimatedTopBar(
    BuildContext context, {
    required _NovelPalette palette,
    required bool visible,
  }) {
    final workTitle = widget.args.work.title.trim().isEmpty
        ? '小说阅读'
        : widget.args.work.title.trim();
    final unitTitle = _currentUnit != null
        ? _resolveUnitTitle(_currentUnit, _currentUnitIndex)
        : '';

    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedSlide(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        offset: visible ? Offset.zero : const Offset(0, -1),
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 180),
          opacity: visible ? 1.0 : 0.0,
          child: Material(
            color: palette.barBackground.withValues(alpha: 0.96),
            elevation: 0,
            child: Container(
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: palette.divider.withValues(alpha: 0.75),
                  ),
                ),
              ),
              child: SafeArea(
                bottom: false,
                child: SizedBox(
                  height: kToolbarHeight,
                  child: Row(
                    children: [
                      IconButton(
                        onPressed: () => Navigator.of(context).maybePop(),
                        icon: Icon(
                          Icons.arrow_back_rounded,
                          color: palette.text,
                        ),
                        tooltip: '返回',
                      ),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              unitTitle.isNotEmpty ? unitTitle : workTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: palette.text,
                              ),
                            ),
                            if (unitTitle.isNotEmpty)
                              Text(
                                workTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: palette.secondaryText,
                                ),
                              ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed:
                            _units.isNotEmpty ? _showChapterListSheet : null,
                        icon: Icon(
                          Icons.format_list_bulleted_rounded,
                          color: _units.isNotEmpty
                              ? palette.text
                              : palette.secondaryText.withValues(alpha: 0.4),
                        ),
                        tooltip: '章节目录',
                      ),
                      IconButton(
                        onPressed: _showTypographySheet,
                        icon: Icon(
                          Icons.text_fields_rounded,
                          color: palette.text,
                        ),
                        tooltip: '排版与主题设置',
                      ),
                      const SizedBox(width: 4),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAnimatedBottomBar(
    BuildContext context, {
    required _NovelPalette palette,
    required bool visible,
  }) {
    final chapterIndicator = _units.isEmpty
        ? '第 0 / 0 章'
        : '第 ${_currentUnitIndex + 1} / ${_units.length} 章';

    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedSlide(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        offset: visible ? Offset.zero : const Offset(0, 1),
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 180),
          opacity: visible ? 1.0 : 0.0,
          child: Material(
            color: palette.barBackground.withValues(alpha: 0.96),
            elevation: 0,
            child: Container(
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(
                    color: palette.divider.withValues(alpha: 0.75),
                  ),
                ),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      TextButton.icon(
                        onPressed: _hasPrevUnit
                            ? () => unawaited(_goToPreviousUnit())
                            : null,
                        style: TextButton.styleFrom(
                          foregroundColor: palette.text,
                          disabledForegroundColor:
                              palette.secondaryText.withValues(alpha: 0.4),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 10,
                          ),
                        ),
                        icon: const Icon(Icons.chevron_left_rounded, size: 20),
                        label: const Text('上一章'),
                      ),
                      Expanded(
                        child: Center(
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: _units.isNotEmpty
                                ? _showChapterListSheet
                                : null,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(
                                      chapterIndicator,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                        color: palette.text,
                                        fontFeatures: const <FontFeature>[
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ),
                                  if (_units.isNotEmpty) ...[
                                    const SizedBox(width: 4),
                                    Icon(
                                      Icons.unfold_more_rounded,
                                      size: 16,
                                      color: palette.secondaryText,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: _hasNextUnit
                            ? () => unawaited(_goToNextUnit())
                            : null,
                        style: TextButton.styleFrom(
                          foregroundColor: palette.text,
                          disabledForegroundColor:
                              palette.secondaryText.withValues(alpha: 0.4),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 10,
                          ),
                        ),
                        icon: const Icon(Icons.chevron_right_rounded, size: 20),
                        iconAlignment: IconAlignment.end,
                        label: const Text('下一章'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static IconData _iconForError(NeoSekaiErrorKind kind) {
    switch (kind) {
      case NeoSekaiErrorKind.network:
        return Icons.wifi_off_rounded;
      case NeoSekaiErrorKind.timeout:
        return Icons.timer_off_outlined;
      case NeoSekaiErrorKind.blocked403:
        return Icons.shield_outlined;
      case NeoSekaiErrorKind.notFound404:
        return Icons.search_off_rounded;
      case NeoSekaiErrorKind.urlExpired:
        return Icons.link_off_rounded;
      case NeoSekaiErrorKind.rateLimited:
        return Icons.speed_rounded;
      case NeoSekaiErrorKind.serverError:
        return Icons.cloud_off_rounded;
      case NeoSekaiErrorKind.invalidResponse:
        return Icons.error_outline_rounded;
      case NeoSekaiErrorKind.disabled:
        return Icons.block_rounded;
      case NeoSekaiErrorKind.unknown:
        return Icons.error_outline_rounded;
    }
  }

  static String _titleForError(NeoSekaiErrorKind kind) {
    switch (kind) {
      case NeoSekaiErrorKind.network:
        return '网络连接失败';
      case NeoSekaiErrorKind.timeout:
        return '请求超时';
      case NeoSekaiErrorKind.blocked403:
        return '访问受限（Cloudflare 403）';
      case NeoSekaiErrorKind.notFound404:
        return '章节不存在或已被删除';
      case NeoSekaiErrorKind.urlExpired:
        return '章节链接已过期';
      case NeoSekaiErrorKind.rateLimited:
        return '请求过于频繁';
      case NeoSekaiErrorKind.serverError:
        return '服务器暂时不可用';
      case NeoSekaiErrorKind.invalidResponse:
        return '章节数据格式异常';
      case NeoSekaiErrorKind.disabled:
        return 'NeoSekai 功能未启用';
      case NeoSekaiErrorKind.unknown:
        return '加载失败';
    }
  }
}

// -----------------------------------------------------------------------------
// Internal palette, entry state, and virtualized reader block models
// -----------------------------------------------------------------------------

@immutable
class _NovelPalette {
  const _NovelPalette({
    required this.background,
    required this.text,
    required this.secondaryText,
    required this.barBackground,
    required this.cardBackground,
    required this.divider,
    required this.accent,
    required this.onAccent,
    required this.brightness,
  });

  final Color background;
  final Color text;
  final Color secondaryText;
  final Color barBackground;
  final Color cardBackground;
  final Color divider;
  final Color accent;
  final Color onAccent;
  final Brightness brightness;

  static _NovelPalette resolve(
    BuildContext context,
    NeoSekaiNovelTheme themeMode,
  ) {
    switch (themeMode) {
      case NeoSekaiNovelTheme.system:
        final theme = Theme.of(context);
        final colors = theme.colorScheme;
        return _NovelPalette(
          background: colors.surface,
          text: colors.onSurface,
          secondaryText: colors.onSurfaceVariant,
          barBackground: colors.surfaceContainer,
          cardBackground: colors.surfaceContainerLow,
          divider: colors.outlineVariant,
          accent: colors.primary,
          onAccent: colors.onPrimary,
          brightness: theme.brightness,
        );
      case NeoSekaiNovelTheme.sepia:
        return const _NovelPalette(
          background: Color(0xFFF6F1E7),
          text: Color(0xFF2E261E),
          secondaryText: Color(0xFF6B5D4F),
          barBackground: Color(0xFFEDE5D5),
          cardBackground: Color(0xFFEDE5D5),
          divider: Color(0xFFDAD0BC),
          accent: Color(0xFF7D5A38),
          onAccent: Colors.white,
          brightness: Brightness.light,
        );
      case NeoSekaiNovelTheme.green:
        return const _NovelPalette(
          background: Color(0xFFE3EDCD),
          text: Color(0xFF1F2D1D),
          secondaryText: Color(0xFF4E624A),
          barBackground: Color(0xFFD6E4B9),
          cardBackground: Color(0xFFD6E4B9),
          divider: Color(0xFFBDD09C),
          accent: Color(0xFF3A6B35),
          onAccent: Colors.white,
          brightness: Brightness.light,
        );
      case NeoSekaiNovelTheme.dark:
        return const _NovelPalette(
          background: Color(0xFF16181D),
          text: Color(0xFFD6D9E0),
          secondaryText: Color(0xFF8E95A5),
          barBackground: Color(0xFF1E2128),
          cardBackground: Color(0xFF1E2128),
          divider: Color(0xFF2D313C),
          accent: Color(0xFF8AB4F8),
          onAccent: Color(0xFF0E1B30),
          brightness: Brightness.dark,
        );
    }
  }
}

enum _ReaderItemStatus {
  loading,
  ready,
  error,
}

@immutable
class _ParagraphPiece {
  const _ParagraphPiece({
    required this.text,
    this.extraTopGap = false,
  });

  final String text;
  final bool extraTopGap;
}

class _ReaderEntry {
  _ReaderEntry({
    required this.item,
    required this.chunkStart,
    required this.status,
    this.paragraphs = const <_ParagraphPiece>[],
  });

  NeoSekaiItem item;
  final int chunkStart;
  _ReaderItemStatus status;
  List<_ParagraphPiece> paragraphs;
  NeoSekaiException? error;
}

sealed class _ReaderBlock {
  const _ReaderBlock();
}

final class _ChapterHeaderBlock extends _ReaderBlock {
  const _ChapterHeaderBlock({
    required this.title,
    this.meta,
  });

  final String title;
  final String? meta;
}

final class _SectionTitleBlock extends _ReaderBlock {
  const _SectionTitleBlock({required this.title});

  final String title;
}

final class _ParagraphBlock extends _ReaderBlock {
  const _ParagraphBlock({
    required this.text,
    this.extraTopGap = false,
  });

  final String text;
  final bool extraTopGap;
}

final class _ImageBlock extends _ReaderBlock {
  const _ImageBlock({required this.item});

  final NeoSekaiItem item;
}

final class _ItemLoadingBlock extends _ReaderBlock {
  const _ItemLoadingBlock({required this.label});

  final String label;
}

final class _ItemErrorBlock extends _ReaderBlock {
  const _ItemErrorBlock({
    required this.entryIndex,
    required this.error,
  });

  final int entryIndex;
  final NeoSekaiException error;
}

final class _LoadMoreBlock extends _ReaderBlock {
  const _LoadMoreBlock();
}

final class _ChapterFooterBlock extends _ReaderBlock {
  const _ChapterFooterBlock();
}

class _ChapterListSheet extends StatefulWidget {
  const _ChapterListSheet({
    required this.palette,
    required this.workTitle,
    required this.units,
    required this.currentUnitIndex,
    required this.resolveUnitTitle,
    required this.onSelectUnit,
    required this.onClose,
  });

  final _NovelPalette palette;
  final String workTitle;
  final List<NeoSekaiUnit> units;
  final int currentUnitIndex;
  final String Function(NeoSekaiUnit? unit, int index) resolveUnitTitle;
  final ValueChanged<int> onSelectUnit;
  final VoidCallback onClose;

  @override
  State<_ChapterListSheet> createState() => _ChapterListSheetState();
}

class _ChapterListSheetState extends State<_ChapterListSheet> {
  static const double _estimatedTileHeight = 56.0;
  late final ScrollController _scrollController;

  @override
  void initState() {
    super.initState();
    final initialOffset = math.max(
      0.0,
      (widget.currentUnitIndex - 2) * _estimatedTileHeight,
    );
    _scrollController = ScrollController(initialScrollOffset: initialOffset);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.72;

    return Container(
      height: maxHeight,
      decoration: BoxDecoration(
        color: palette.barBackground,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(20),
        ),
        border: Border(
          top: BorderSide(color: palette.divider.withValues(alpha: 0.7)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(top: 10, bottom: 10),
                decoration: BoxDecoration(
                  color: palette.secondaryText.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 2, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '章节目录',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: palette.text,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${widget.workTitle} · 共 ${widget.units.length} 章',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: palette.secondaryText,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: widget.onClose,
                    icon: Icon(
                      Icons.close_rounded,
                      color: palette.secondaryText,
                    ),
                    tooltip: '关闭目录',
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: palette.divider.withValues(alpha: 0.7)),
            Expanded(
              child: widget.units.isEmpty
                  ? Center(
                      child: Text(
                        '暂无章节',
                        style: TextStyle(color: palette.secondaryText),
                      ),
                    )
                  : Scrollbar(
                      controller: _scrollController,
                      child: ListView.separated(
                        controller: _scrollController,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        itemCount: widget.units.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 4),
                        itemBuilder: (context, index) {
                          final unit = widget.units[index];
                          final isCurrent = index == widget.currentUnitIndex;
                          final title = widget.resolveUnitTitle(unit, index);
                          final subtitleParts = <String>[];
                          if (unit.wordCount != null && unit.wordCount! > 0) {
                            subtitleParts.add(
                              unit.wordCount! >= 10000
                                  ? '${(unit.wordCount! / 10000).toStringAsFixed(1)} 万字'
                                  : '${unit.wordCount} 字',
                            );
                          }
                          if (unit.itemCount > 1) {
                            subtitleParts.add('${unit.itemCount} 段');
                          }

                          return Material(
                            color: isCurrent
                                ? palette.accent.withValues(alpha: 0.14)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(12),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () => widget.onSelectUnit(index),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 11,
                                ),
                                child: Row(
                                  children: [
                                    SizedBox(
                                      width: 30,
                                      child: Text(
                                        '${index + 1}',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: isCurrent
                                              ? FontWeight.w700
                                              : FontWeight.w500,
                                          color: isCurrent
                                              ? palette.accent
                                              : palette.secondaryText,
                                          fontFeatures: const <FontFeature>[
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            title,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 14,
                                              fontWeight: isCurrent
                                                  ? FontWeight.w600
                                                  : FontWeight.w400,
                                              color: isCurrent
                                                  ? palette.accent
                                                  : palette.text,
                                            ),
                                          ),
                                          if (subtitleParts.isNotEmpty) ...[
                                            const SizedBox(height: 2),
                                            Text(
                                              subtitleParts.join(' · '),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                color: palette.secondaryText,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                    if (isCurrent) ...[
                                      const SizedBox(width: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 3,
                                        ),
                                        decoration: BoxDecoration(
                                          color: palette.accent,
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                        child: Text(
                                          '阅读中',
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w600,
                                            color: palette.onAccent,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SettingHeaderRow extends StatelessWidget {
  const _SettingHeaderRow({
    required this.label,
    required this.valueText,
    required this.palette,
  });

  final String label;
  final String valueText;
  final _NovelPalette palette;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: palette.secondaryText,
          ),
        ),
        const Spacer(),
        Text(
          valueText,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: palette.text,
            fontFeatures: const <FontFeature>[
              FontFeature.tabularFigures(),
            ],
          ),
        ),
      ],
    );
  }
}

class _StepperPillButton extends StatelessWidget {
  const _StepperPillButton({
    required this.label,
    required this.enabled,
    required this.palette,
    required this.onPressed,
  });

  final String label;
  final bool enabled;
  final _NovelPalette palette;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      onPressed: enabled ? onPressed : null,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(48, 36),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        foregroundColor: palette.text,
        disabledForegroundColor: palette.secondaryText.withValues(alpha: 0.4),
        side: BorderSide(
          color: enabled
              ? palette.divider
              : palette.divider.withValues(alpha: 0.45),
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        ),
      ),
      child: Text(
        label,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
    );
  }
}
