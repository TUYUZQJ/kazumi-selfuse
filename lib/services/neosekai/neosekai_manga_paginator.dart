import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:kazumi/modules/neosekai/neosekai_models.dart';
import 'package:kazumi/services/neosekai/neosekai_service.dart';

/// Session-scoped lazy chunked paginator for NeoSekai manga unit items
/// (`GET /units/{unitId}/items?start={chunkStart}&limit={chunkSize}`).
///
/// Signed media URLs returned by the API are kept strictly in memory for the
/// active reading session and discarded on [clear] (chapter switch or reader
/// exit) — they are NEVER persisted to disk.
class NeoSekaiUnitItemPaginator {
  NeoSekaiUnitItemPaginator({
    required this.unitId,
    required this.service,
    this.chunkSize = 40,
    int? initialTotal,
    DateTime Function()? now,
  }) : assert(chunkSize > 0, 'chunkSize must be positive'),
       _total = (initialTotal != null && initialTotal > 0) ? initialTotal : 0,
       _now = now ?? DateTime.now;

  static const int _prefetchLeadPages = 8;

  final int unitId;
  final NeoSekaiService service;
  final int chunkSize;
  final DateTime Function() _now;

  final Map<int, NeoSekaiItem> _itemsByIndex = <int, NeoSekaiItem>{};
  final Map<int, Future<void>> _inFlightChunks = <int, Future<void>>{};
  final Set<int> _loadedChunkStarts = <int>{};

  int _total;
  int _generation = 0;

  /// Latest authoritative item count for this unit (updated from API `total`).
  int get total => _total;

  /// Number of items currently cached in memory for this session.
  int get loadedItemCount => _itemsByIndex.length;

  /// Loads ONLY the single chunk containing [startPage] (never enumerating the
  /// entire unit) and returns the authoritative total item count reported by
  /// the API.
  Future<int> loadInitialChunk({int startPage = 0}) async {
    final safeStartPage = startPage < 0 ? 0 : startPage;
    final chunkStart = _chunkStartFor(safeStartPage);
    await _fetchChunk(chunkStart, forceRefresh: false);
    return _total;
  }

  /// Resolves the [NeoSekaiItem] at 0-based [pageIndex], lazily fetching its
  /// chunk on demand, coalescing concurrent requests for the same chunk, and
  /// automatically refreshing expired signed URLs.
  ///
  /// Also opportunistically prefetches the next chunk in the background once
  /// the reader approaches the end of the current chunk.
  Future<NeoSekaiItem?> getItem(
    int pageIndex, {
    bool forceRefresh = false,
    NeoSekaiImageStyle preferredStyle = NeoSekaiImageStyle.large,
  }) async {
    if (pageIndex < 0) {
      return null;
    }

    final chunkStart = _chunkStartFor(pageIndex);
    final cached = _itemsByIndex[pageIndex];
    final expired = cached != null && _isItemExpired(cached, preferredStyle);

    if (!forceRefresh && cached != null && !expired) {
      _maybePrefetchNextChunk(pageIndex, chunkStart);
      return cached;
    }

    if (!forceRefresh &&
        cached == null &&
        _loadedChunkStarts.isNotEmpty &&
        pageIndex >= _total) {
      return null;
    }

    await _fetchChunk(
      chunkStart,
      forceRefresh: forceRefresh || expired,
    );

    final resolved = _itemsByIndex[pageIndex];
    if (resolved != null) {
      _maybePrefetchNextChunk(pageIndex, chunkStart);
    }
    return resolved;
  }

  /// Clears all cached items, loaded chunk markers, and in-flight coalescing
  /// state so short-lived signed URLs are wiped cleanly from memory.
  void clear() {
    _generation++;
    _itemsByIndex.clear();
    _loadedChunkStarts.clear();
    _inFlightChunks.clear();
  }

  int _chunkStartFor(int pageIndex) => (pageIndex ~/ chunkSize) * chunkSize;

  bool _isItemExpired(NeoSekaiItem item, NeoSekaiImageStyle preferredStyle) {
    final image = item.image;
    if (image == null) {
      return false;
    }
    return image.isExpiredFor(preferredStyle, now: _now());
  }

  void _maybePrefetchNextChunk(int pageIndex, int chunkStart) {
    final threshold = chunkSize > _prefetchLeadPages
        ? chunkSize - _prefetchLeadPages
        : math.max(1, chunkSize - 1);
    final offsetInChunk = pageIndex - chunkStart;
    final nextChunkStart = chunkStart + chunkSize;

    if (offsetInChunk < threshold) {
      return;
    }
    if (_total <= 0 || nextChunkStart >= _total) {
      return;
    }
    if (_loadedChunkStarts.contains(nextChunkStart) ||
        _inFlightChunks.containsKey(nextChunkStart)) {
      return;
    }

    unawaited(
      _fetchChunk(nextChunkStart, forceRefresh: false).catchError((Object _) {}),
    );
  }

  Future<void> _fetchChunk(int chunkStart, {required bool forceRefresh}) {
    final existing = _inFlightChunks[chunkStart];
    if (existing != null) {
      return existing;
    }
    if (!forceRefresh && _loadedChunkStarts.contains(chunkStart)) {
      return SynchronousFuture<void>(null);
    }

    final generation = _generation;
    late final Future<void> future;
    future = () async {
      try {
        final page = await service.fetchUnitItems(
          unitId,
          start: chunkStart,
          limit: chunkSize,
        );
        if (generation != _generation) {
          return;
        }

        if (page.total > 0) {
          _total = page.total;
        } else if (page.total == 0 && chunkStart == 0 && page.items.isEmpty) {
          _total = 0;
        } else if (_total < chunkStart + page.items.length) {
          _total = chunkStart + page.items.length;
        }

        final seenIndicesInChunk = <int>{};
        for (var offset = 0; offset < page.items.length; offset++) {
          final item = page.items[offset];
          final fallbackIndex = chunkStart + offset;
          final useItemIndex =
              item.index >= chunkStart && seenIndicesInChunk.add(item.index);
          final resolvedIndex = useItemIndex ? item.index : fallbackIndex;
          _itemsByIndex[resolvedIndex] = item;
        }

        _loadedChunkStarts.add(chunkStart);
      } finally {
        if (identical(_inFlightChunks[chunkStart], future)) {
          _inFlightChunks.remove(chunkStart);
        }
      }
    }();

    _inFlightChunks[chunkStart] = future;
    return future;
  }
}
