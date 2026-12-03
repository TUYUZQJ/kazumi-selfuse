import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/modules/neosekai/neosekai_models.dart';
import 'package:kazumi/services/manga/manga_image_provider.dart';
import 'package:kazumi/services/neosekai/neosekai_exception.dart';
import 'package:kazumi/services/neosekai/neosekai_manga_paginator.dart';
import 'package:kazumi/services/neosekai/neosekai_service.dart';

/// Bounded in-memory LRU byte cache with in-flight deduplication for NeoSekai
/// manga pages downloaded during a single reading session.
class NeoSekaiByteCache {
  NeoSekaiByteCache({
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
  int _currentBytes = 0;
  int _generation = 0;

  int get length => _cache.length;
  int get currentBytes => _currentBytes;

  Future<Uint8List> getOrLoad(
    String key,
    Future<Uint8List> Function() loader,
  ) {
    final cached = _cache.remove(key);
    if (cached != null) {
      _cache[key] = cached;
      return SynchronousFuture<Uint8List>(cached);
    }

    final existing = _inFlight[key];
    if (existing != null) {
      return existing;
    }

    final generation = _generation;
    late final Future<Uint8List> future;
    future = loader().then(
      (Uint8List bytes) {
        if (identical(_inFlight[key], future)) {
          _inFlight.remove(key);
        }
        if (generation == _generation && bytes.isNotEmpty) {
          _put(key, bytes);
        }
        return bytes;
      },
      onError: (Object error, StackTrace stackTrace) {
        if (identical(_inFlight[key], future)) {
          _inFlight.remove(key);
        }
        Error.throwWithStackTrace(error, stackTrace);
      },
    );
    _inFlight[key] = future;
    return future;
  }

  void evict(String key) {
    final removed = _cache.remove(key);
    if (removed != null) {
      _currentBytes -= removed.lengthInBytes;
    }
  }

  void clear() {
    _generation++;
    _cache.clear();
    _inFlight.clear();
    _currentBytes = 0;
  }

  void _put(String key, Uint8List bytes) {
    if (bytes.lengthInBytes > maxTotalBytes) {
      return;
    }
    final previous = _cache.remove(key);
    if (previous != null) {
      _currentBytes -= previous.lengthInBytes;
    }
    while (_cache.isNotEmpty &&
        (_cache.length >= maxEntries ||
            _currentBytes + bytes.lengthInBytes > maxTotalBytes)) {
      final oldestKey = _cache.keys.first;
      final oldest = _cache.remove(oldestKey);
      if (oldest != null) {
        _currentBytes -= oldest.lengthInBytes;
      }
    }
    _cache[key] = bytes;
    _currentBytes += bytes.lengthInBytes;
  }
}

/// Immutable cache key for a NeoSekai manga page image.
@immutable
class NeoSekaiMangaPageImageKey {
  const NeoSekaiMangaPageImageKey({
    required this.pageId,
    required this.unitId,
    required this.pageIndex,
    required this.preferredStyle,
    this.scale = 1.0,
  });

  final String pageId;
  final int unitId;
  final int pageIndex;
  final NeoSekaiImageStyle preferredStyle;
  final double scale;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is NeoSekaiMangaPageImageKey &&
        other.pageId == pageId &&
        other.unitId == unitId &&
        other.pageIndex == pageIndex &&
        other.preferredStyle == preferredStyle &&
        other.scale == scale;
  }

  @override
  int get hashCode =>
      Object.hash(pageId, unitId, pageIndex, preferredStyle, scale);

  @override
  String toString() =>
      'NeoSekaiMangaPageImageKey(pageId: $pageId, unitId: $unitId, '
      'pageIndex: $pageIndex, preferredStyle: $preferredStyle, scale: $scale)';
}

/// Lazy-loading [ImageProvider] for a single NeoSekai manga page.
///
/// Defaults to [NeoSekaiImageStyle.large] (1280×1920) rather than full-size
/// `original`, fetches item metadata lazily through [NeoSekaiUnitItemPaginator],
/// downloads bytes with CDN mirror fallback and signed-URL auto-refresh, and
/// caches compressed bytes in [NeoSekaiByteCache].
@immutable
class NeoSekaiMangaPageImageProvider
    extends ImageProvider<NeoSekaiMangaPageImageKey> {
  const NeoSekaiMangaPageImageProvider({
    required this.pageId,
    required this.unitId,
    required this.pageIndex,
    required this.paginator,
    required this.service,
    required this.byteCache,
    this.preferredStyle = NeoSekaiImageStyle.large,
    this.scale = 1.0,
  });

  final String pageId;
  final int unitId;
  final int pageIndex;
  final NeoSekaiUnitItemPaginator paginator;
  final NeoSekaiService service;
  final NeoSekaiByteCache byteCache;
  final NeoSekaiImageStyle preferredStyle;
  final double scale;

  @override
  Future<NeoSekaiMangaPageImageKey> obtainKey(
    ImageConfiguration configuration,
  ) {
    return SynchronousFuture<NeoSekaiMangaPageImageKey>(
      NeoSekaiMangaPageImageKey(
        pageId: pageId,
        unitId: unitId,
        pageIndex: pageIndex,
        preferredStyle: preferredStyle,
        scale: scale,
      ),
    );
  }

  @override
  ImageStreamCompleter loadImage(
    NeoSekaiMangaPageImageKey key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, decode),
      scale: key.scale,
      debugLabel: key.pageId,
      informationCollector: () => <DiagnosticsNode>[
        ErrorDescription('NeoSekaiMangaPage: ${key.pageId}'),
        ErrorDescription('Unit: ${key.unitId}, PageIndex: ${key.pageIndex}'),
        ErrorDescription('Style: ${key.preferredStyle.name}'),
      ],
    );
  }

  Future<ui.Codec> _loadAsync(
    NeoSekaiMangaPageImageKey key,
    ImageDecoderCallback decode,
  ) async {
    final bytes = await byteCache.getOrLoad(
      key.pageId,
      () => _fetchPageBytes(key),
    );
    if (bytes.isEmpty) {
      byteCache.evict(key.pageId);
      _evictFromImageCache(key);
      throw NeoSekaiException.invalidResponse(
        message: '第 ${key.pageIndex + 1} 页图片内容为空',
      );
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buffer);
  }

  Future<Uint8List> _fetchPageBytes(NeoSekaiMangaPageImageKey key) async {
    final item = await paginator.getItem(
      key.pageIndex,
      preferredStyle: key.preferredStyle,
    );
    if (item == null) {
      throw NeoSekaiException.invalidResponse(
        message: '未能找到第 ${key.pageIndex + 1} 页对应的图片项',
      );
    }

    final file = item.image?.selectFile(key.preferredStyle);
    if (file == null || file.candidateUrls.isEmpty) {
      throw NeoSekaiException.invalidResponse(
        message: '第 ${key.pageIndex + 1} 页缺少可用的图片链接',
      );
    }

    final result = await service.client.fetchMediaBytesWithFallback(
      file,
      onRefreshExpired: () async {
        final refreshed = await paginator.getItem(
          key.pageIndex,
          forceRefresh: true,
          preferredStyle: key.preferredStyle,
        );
        return refreshed?.image?.selectFile(key.preferredStyle);
      },
    );
    return result.bytes;
  }

  void _evictFromImageCache(NeoSekaiMangaPageImageKey key) {
    try {
      PaintingBinding.instance.imageCache.evict(key);
    } catch (_) {
      // PaintingBinding may not be initialized in pure unit tests.
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is NeoSekaiMangaPageImageProvider &&
        other.pageId == pageId &&
        other.unitId == unitId &&
        other.pageIndex == pageIndex &&
        other.preferredStyle == preferredStyle &&
        other.scale == scale;
  }

  @override
  int get hashCode =>
      Object.hash(pageId, unitId, pageIndex, preferredStyle, scale);

  @override
  String toString() =>
      'NeoSekaiMangaPageImageProvider(pageId: $pageId, unitId: $unitId, '
      'pageIndex: $pageIndex, preferredStyle: $preferredStyle, scale: $scale)';
}

/// Custom [MangaImageCacheScope] subclass serving NeoSekai paginated manga
/// pages through Kazumi's unmodified `MangaReaderPage`.
///
/// Lazily allocates a [NeoSekaiUnitItemPaginator] per unit, preserves
/// [ResizeImage] downsampling and ±N page preloading, trims far-away decoded
/// bitmaps, and wipes signed URLs + byte caches on every chapter switch or
/// reader exit.
class NeoSekaiMangaImageCacheScope extends MangaImageCacheScope {
  NeoSekaiMangaImageCacheScope({
    required this.service,
    required Map<String, ({int unitId, int pageIndex})> pageDescriptors,
    Map<int, NeoSekaiUnitItemPaginator>? initialPaginators,
    this.preferredStyle = NeoSekaiImageStyle.large,
    NeoSekaiByteCache? byteCache,
    this.chunkSize = 40,
  }) : assert(chunkSize > 0, 'chunkSize must be positive'),
       _pageDescriptors = Map<String, ({int unitId, int pageIndex})>.of(
         pageDescriptors,
       ),
       _paginatorsByUnitId = <int, NeoSekaiUnitItemPaginator>{
         ...?initialPaginators,
       },
       _byteCache = byteCache ?? NeoSekaiByteCache();

  final NeoSekaiService service;
  final NeoSekaiImageStyle preferredStyle;
  final int chunkSize;

  final Map<String, ({int unitId, int pageIndex})> _pageDescriptors;
  final Map<int, NeoSekaiUnitItemPaginator> _paginatorsByUnitId;
  final NeoSekaiByteCache _byteCache;

  final Set<ImageProvider<Object>> _neosekaiTrackedProviders =
      <ImageProvider<Object>>{};
  final Set<Object> _neosekaiTrackedKeys = <Object>{};
  final Map<int, Set<ImageProvider<Object>>> _neosekaiPageProviders =
      <int, Set<ImageProvider<Object>>>{};
  final Map<int, Set<Object>> _neosekaiPageKeys = <int, Set<Object>>{};
  final Set<String> _neosekaiPreloadedKeys = <String>{};
  final Map<int, Set<String>> _neosekaiPagePreloadTokens = <int, Set<String>>{};

  bool _neosekaiDisposed = false;

  @override
  bool get isDisposed => _neosekaiDisposed;

  @override
  int get trackedProviderCount => _neosekaiTrackedProviders.length;

  /// Underlying bounded session byte cache.
  NeoSekaiByteCache get byteCache => _byteCache;

  /// Returns an existing paginator for [unitId] or lazily creates a new one.
  NeoSekaiUnitItemPaginator paginatorForUnit(int unitId) {
    return _paginatorsByUnitId.putIfAbsent(
      unitId,
      () => NeoSekaiUnitItemPaginator(
        unitId: unitId,
        service: service,
        chunkSize: chunkSize,
      ),
    );
  }

  /// Registers additional page descriptors dynamically if needed.
  void registerPageDescriptors(
    Map<String, ({int unitId, int pageIndex})> entries,
  ) {
    _pageDescriptors.addAll(entries);
  }

  @override
  ImageProvider<Object> providerFor(
    MangaPageSource page, {
    required int cacheWidth,
    int? pageIndex,
  }) {
    final descriptor = _resolveDescriptor(page, fallbackPageIndex: pageIndex);
    final paginator = paginatorForUnit(descriptor.unitId);

    final ImageProvider<Object> baseProvider = NeoSekaiMangaPageImageProvider(
      pageId: page.id,
      unitId: descriptor.unitId,
      pageIndex: descriptor.pageIndex,
      paginator: paginator,
      service: service,
      byteCache: _byteCache,
      preferredStyle: preferredStyle,
    );

    final int? effectiveWidth = cacheWidth > 0 ? cacheWidth : null;
    final ImageProvider<Object> wrappedProvider = ResizeImage.resizeIfNeeded(
      effectiveWidth,
      null,
      baseProvider,
    );

    final trackingIndex = pageIndex ?? descriptor.pageIndex;
    _trackNeoSekaiProvider(wrappedProvider, pageIndex: trackingIndex);
    if (!identical(wrappedProvider, baseProvider)) {
      _trackNeoSekaiProvider(baseProvider, pageIndex: trackingIndex);
    }

    return wrappedProvider;
  }

  @override
  Future<void> preloadAround({
    required BuildContext context,
    required List<MangaPageSource> pages,
    required int centerIndex,
    required int preloadCount,
    required int cacheWidth,
  }) async {
    if (_neosekaiDisposed || pages.isEmpty || !context.mounted) {
      return;
    }

    final clampedCount = preloadCount.clamp(0, 10);
    final safeCenter = centerIndex.clamp(0, pages.length - 1);

    final keepRadius = math.max(clampedCount * 2 + 4, 12);
    _evictNeoSekaiPagesOutsideWindow(safeCenter, keepRadius);

    if (clampedCount == 0) {
      return;
    }

    final targetIndices = <int>[];
    for (var offset = 1; offset <= clampedCount; offset++) {
      final nextIndex = safeCenter + offset;
      if (nextIndex < pages.length) {
        targetIndices.add(nextIndex);
      }
    }
    for (var offset = 1; offset <= clampedCount; offset++) {
      final prevIndex = safeCenter - offset;
      if (prevIndex >= 0) {
        targetIndices.add(prevIndex);
      }
    }

    for (final index in targetIndices) {
      if (_neosekaiDisposed || !context.mounted) {
        return;
      }

      final page = pages[index];
      final preloadToken = '${page.id}@$cacheWidth';
      if (!_neosekaiPreloadedKeys.add(preloadToken)) {
        continue;
      }
      _neosekaiPagePreloadTokens
          .putIfAbsent(index, () => <String>{})
          .add(preloadToken);

      final provider = providerFor(
        page,
        cacheWidth: cacheWidth,
        pageIndex: index,
      );

      var succeeded = true;
      try {
        await precacheImage(
          provider,
          context,
          onError: (Object _, StackTrace? _) {
            succeeded = false;
          },
        );
      } catch (_) {
        succeeded = false;
      }

      if (!succeeded || _neosekaiDisposed || !context.mounted) {
        _neosekaiPreloadedKeys.remove(preloadToken);
        _neosekaiPagePreloadTokens[index]?.remove(preloadToken);
      }
    }
  }

  @override
  void resetForChapterChange() {
    final providersSnapshot = _neosekaiTrackedProviders.toList(growable: false);
    final keysSnapshot = _neosekaiTrackedKeys.toList(growable: false);

    _neosekaiTrackedProviders.clear();
    _neosekaiTrackedKeys.clear();
    _neosekaiPageProviders.clear();
    _neosekaiPageKeys.clear();
    _neosekaiPreloadedKeys.clear();
    _neosekaiPagePreloadTokens.clear();

    _evictSnapshot(providersSnapshot, keysSnapshot);
    _byteCache.clear();
    for (final paginator in _paginatorsByUnitId.values) {
      paginator.clear();
    }
    super.resetForChapterChange();
  }

  @override
  void releaseAll() {
    _neosekaiDisposed = true;

    final providersSnapshot = _neosekaiTrackedProviders.toList(growable: false);
    final keysSnapshot = _neosekaiTrackedKeys.toList(growable: false);

    _neosekaiTrackedProviders.clear();
    _neosekaiTrackedKeys.clear();
    _neosekaiPageProviders.clear();
    _neosekaiPageKeys.clear();
    _neosekaiPreloadedKeys.clear();
    _neosekaiPagePreloadTokens.clear();

    _evictSnapshot(providersSnapshot, keysSnapshot);
    _byteCache.clear();
    for (final paginator in _paginatorsByUnitId.values) {
      paginator.clear();
    }
    _paginatorsByUnitId.clear();

    if (providersSnapshot.isNotEmpty || keysSnapshot.isNotEmpty) {
      try {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _evictSnapshot(providersSnapshot, keysSnapshot);
        });
      } catch (_) {
        // WidgetsBinding may not be initialized in pure unit tests.
      }
    }
    super.releaseAll();
  }

  ({int unitId, int pageIndex}) _resolveDescriptor(
    MangaPageSource page, {
    int? fallbackPageIndex,
  }) {
    final existing = _pageDescriptors[page.id];
    if (existing != null) {
      return existing;
    }

    final idParts = page.id.split(':');
    if (idParts.length == 3 && idParts[0] == 'neosekai') {
      final parsedUnit = int.tryParse(idParts[1]);
      final parsedPage = int.tryParse(idParts[2]);
      if (parsedUnit != null && parsedPage != null) {
        return (unitId: parsedUnit, pageIndex: parsedPage);
      }
    }

    final filePath = page.filePath;
    if (filePath != null && filePath.isNotEmpty) {
      final uri = Uri.tryParse(filePath);
      if (uri != null && uri.scheme == 'neosekai') {
        final parsedUnit = int.tryParse(uri.host);
        final pageSeg =
            uri.pathSegments.isNotEmpty ? uri.pathSegments.first : '';
        final parsedPage = int.tryParse(pageSeg);
        if (parsedUnit != null && parsedPage != null) {
          return (unitId: parsedUnit, pageIndex: parsedPage);
        }
      }
    }

    return (unitId: 0, pageIndex: fallbackPageIndex ?? 0);
  }

  void _trackNeoSekaiProvider(
    ImageProvider<Object> provider, {
    int? pageIndex,
  }) {
    if (_neosekaiDisposed) return;

    final isNew = _neosekaiTrackedProviders.add(provider);
    if (pageIndex != null) {
      _neosekaiPageProviders
          .putIfAbsent(pageIndex, () => <ImageProvider<Object>>{})
          .add(provider);
    }

    if (isNew || pageIndex != null) {
      unawaited(
        provider
            .obtainKey(ImageConfiguration.empty)
            .then((Object key) {
              if (_neosekaiDisposed) {
                _evictKey(key);
                return;
              }
              _neosekaiTrackedKeys.add(key);
              if (pageIndex != null) {
                _neosekaiPageKeys
                    .putIfAbsent(pageIndex, () => <Object>{})
                    .add(key);
              }
            })
            .catchError((Object _) {}),
      );
    }
  }

  void _evictNeoSekaiPagesOutsideWindow(int centerIndex, int keepRadius) {
    final farIndices = _neosekaiPageProviders.keys
        .where((idx) => (idx - centerIndex).abs() > keepRadius)
        .toList(growable: false);
    if (farIndices.isEmpty) return;

    final providersToEvict = <ImageProvider<Object>>[];
    final keysToEvict = <Object>[];

    for (final idx in farIndices) {
      final providers = _neosekaiPageProviders.remove(idx);
      if (providers != null) {
        providersToEvict.addAll(providers);
        _neosekaiTrackedProviders.removeAll(providers);
      }

      final keys = _neosekaiPageKeys.remove(idx);
      if (keys != null) {
        keysToEvict.addAll(keys);
        _neosekaiTrackedKeys.removeAll(keys);
      }

      final tokens = _neosekaiPagePreloadTokens.remove(idx);
      if (tokens != null) {
        _neosekaiPreloadedKeys.removeAll(tokens);
      }
    }

    _evictSnapshot(providersToEvict, keysToEvict);
  }

  void _evictKey(Object key) {
    try {
      PaintingBinding.instance.imageCache.evict(key, includeLive: true);
    } catch (_) {
      // PaintingBinding may not be initialized in pure unit tests.
    }
  }

  void _evictSnapshot(
    List<ImageProvider<Object>> providers,
    List<Object> keys,
  ) {
    if (providers.isEmpty && keys.isEmpty) return;

    final ImageCache cache;
    try {
      cache = PaintingBinding.instance.imageCache;
    } catch (_) {
      return;
    }

    for (final key in keys) {
      cache.evict(key, includeLive: true);
    }

    for (final provider in providers) {
      unawaited(
        provider
            .evict(cache: cache, configuration: ImageConfiguration.empty)
            .catchError((Object _) => false),
      );
      unawaited(
        provider
            .obtainKey(ImageConfiguration.empty)
            .then((Object key) {
              cache.evict(key, includeLive: true);
            })
            .catchError((Object _) {}),
      );
    }
  }
}
