import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/services/manga/manga_archive_service.dart';

/// Immutable cache key identifying an image entry inside a CBZ/ZIP archive.
@immutable
class MangaArchiveImageKey {
  const MangaArchiveImageKey({
    required this.archivePath,
    required this.entryName,
    this.scale = 1.0,
  });

  final String archivePath;
  final String entryName;
  final double scale;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MangaArchiveImageKey &&
        other.archivePath == archivePath &&
        other.entryName == entryName &&
        other.scale == scale;
  }

  @override
  int get hashCode => Object.hash(archivePath, entryName, scale);

  @override
  String toString() =>
      'MangaArchiveImageKey(archivePath: $archivePath, entryName: $entryName, scale: $scale)';
}

/// Decodes an image page directly from a CBZ/ZIP archive using
/// [MangaArchiveService] without extracting the archive to disk.
@immutable
class MangaArchiveImageProvider extends ImageProvider<MangaArchiveImageKey> {
  MangaArchiveImageProvider({
    required String archivePath,
    required this.entryName,
    required this.archiveService,
    this.scale = 1.0,
  }) : archivePath = normalizeMangaPath(archivePath);

  final String archivePath;
  final String entryName;
  final MangaArchiveService archiveService;
  final double scale;

  @override
  Future<MangaArchiveImageKey> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<MangaArchiveImageKey>(
      MangaArchiveImageKey(
        archivePath: archivePath,
        entryName: entryName,
        scale: scale,
      ),
    );
  }

  @override
  ImageStreamCompleter loadImage(
    MangaArchiveImageKey key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, decode),
      scale: key.scale,
      debugLabel: '${key.archivePath}::${key.entryName}',
      informationCollector: () => <DiagnosticsNode>[
        ErrorDescription('Archive: ${key.archivePath}'),
        ErrorDescription('Entry: ${key.entryName}'),
      ],
    );
  }

  Future<ui.Codec> _loadAsync(
    MangaArchiveImageKey key,
    ImageDecoderCallback decode,
  ) async {
    final bytes = await archiveService.readEntryBytes(
      key.archivePath,
      key.entryName,
    );
    if (bytes.isEmpty) {
      PaintingBinding.instance.imageCache.evict(key);
      throw StateError(
        'MangaArchiveImageProvider: empty image bytes for '
        '${key.archivePath}::${key.entryName}',
      );
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buffer);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MangaArchiveImageProvider &&
        other.archivePath == archivePath &&
        other.entryName == entryName &&
        other.scale == scale;
  }

  @override
  int get hashCode => Object.hash(archivePath, entryName, scale);

  @override
  String toString() =>
      'MangaArchiveImageProvider(archivePath: $archivePath, entryName: $entryName, scale: $scale)';
}

/// Scopes decoded image providers and preloading for a manga reader session,
/// ensuring far-away pages are trimmed during long scrolls and all cached
/// bitmaps + archive bytes are released deterministically on exit.
class MangaImageCacheScope {
  MangaImageCacheScope({MangaArchiveService? archiveService})
    : _archiveService = archiveService ?? MangaArchiveService();

  final MangaArchiveService _archiveService;

  final Set<ImageProvider<Object>> _trackedProviders =
      <ImageProvider<Object>>{};
  final Set<Object> _trackedKeys = <Object>{};
  final Map<int, Set<ImageProvider<Object>>> _pageProviders =
      <int, Set<ImageProvider<Object>>>{};
  final Map<int, Set<Object>> _pageKeys = <int, Set<Object>>{};
  final Set<String> _preloadedKeys = <String>{};
  final Map<int, Set<String>> _pagePreloadTokens = <int, Set<String>>{};

  bool _disposed = false;

  bool get isDisposed => _disposed;

  int get trackedProviderCount => _trackedProviders.length;

  /// Computes a bounded physical pixel decode width for [ResizeImage].
  static int computeCacheWidth({
    required double logicalWidth,
    required double devicePixelRatio,
    int maxWidth = 2560,
  }) {
    final safeMax = math.max(1, maxWidth);
    if (!logicalWidth.isFinite ||
        !devicePixelRatio.isFinite ||
        logicalWidth <= 0 ||
        devicePixelRatio <= 0) {
      return 1;
    }
    return (logicalWidth * devicePixelRatio).round().clamp(1, safeMax);
  }

  /// Creates and tracks a downscaled [ImageProvider] for [page].
  ImageProvider<Object> providerFor(
    MangaPageSource page, {
    required int cacheWidth,
    int? pageIndex,
  }) {
    final ImageProvider<Object> baseProvider = page.isArchiveEntry
        ? MangaArchiveImageProvider(
            archivePath: page.archivePath!,
            entryName: page.archiveEntryName!,
            archiveService: _archiveService,
          )
        : FileImage(File(page.filePath!));

    final int? effectiveWidth = cacheWidth > 0 ? cacheWidth : null;
    final ImageProvider<Object> wrappedProvider = ResizeImage.resizeIfNeeded(
      effectiveWidth,
      null,
      baseProvider,
    );

    _trackProvider(wrappedProvider, pageIndex: pageIndex);
    if (!identical(wrappedProvider, baseProvider)) {
      _trackProvider(baseProvider, pageIndex: pageIndex);
    }

    return wrappedProvider;
  }

  /// Preloads pages around [centerIndex] (forward pages first, then backward)
  /// and evicts tracked pages far outside the active reading window.
  Future<void> preloadAround({
    required BuildContext context,
    required List<MangaPageSource> pages,
    required int centerIndex,
    required int preloadCount,
    required int cacheWidth,
  }) async {
    if (_disposed || pages.isEmpty || !context.mounted) {
      return;
    }

    final clampedCount = preloadCount.clamp(0, 10);
    final safeCenter = centerIndex.clamp(0, pages.length - 1);

    // Evict far-away pages to prevent long webtoon scrolls from exhausting ImageCache.
    final keepRadius = math.max(clampedCount * 2 + 4, 12);
    _evictPagesOutsideWindow(safeCenter, keepRadius);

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
      if (_disposed || !context.mounted) {
        return;
      }

      final page = pages[index];
      final preloadToken = '${page.id}@$cacheWidth';
      if (!_preloadedKeys.add(preloadToken)) {
        continue;
      }
      _pagePreloadTokens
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

      if (!succeeded || _disposed || !context.mounted) {
        _preloadedKeys.remove(preloadToken);
        _pagePreloadTokens[index]?.remove(preloadToken);
      }
    }
  }

  /// Evicts all tracked pages from the current chapter and resets preload state
  /// without disposing the scope.
  void resetForChapterChange() {
    final providersSnapshot = _trackedProviders.toList(growable: false);
    final keysSnapshot = _trackedKeys.toList(growable: false);

    _trackedProviders.clear();
    _trackedKeys.clear();
    _pageProviders.clear();
    _pageKeys.clear();
    _preloadedKeys.clear();
    _pagePreloadTokens.clear();

    _evictSnapshot(providersSnapshot, keysSnapshot);
  }

  /// Marks this scope disposed, evicts every tracked provider and key from
  /// Flutter's [ImageCache], schedules one post-frame eviction sweep for
  /// just-unmounted widgets, and clears the underlying archive byte cache.
  void releaseAll() {
    _disposed = true;

    final providersSnapshot = _trackedProviders.toList(growable: false);
    final keysSnapshot = _trackedKeys.toList(growable: false);

    _trackedProviders.clear();
    _trackedKeys.clear();
    _pageProviders.clear();
    _pageKeys.clear();
    _preloadedKeys.clear();
    _pagePreloadTokens.clear();

    _evictSnapshot(providersSnapshot, keysSnapshot);
    _archiveService.clearCache();

    if (providersSnapshot.isNotEmpty || keysSnapshot.isNotEmpty) {
      try {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _evictSnapshot(providersSnapshot, keysSnapshot);
        });
      } catch (_) {
        // WidgetsBinding may not be initialized in pure unit tests.
      }
    }
  }

  void _trackProvider(ImageProvider<Object> provider, {int? pageIndex}) {
    if (_disposed) return;

    final isNew = _trackedProviders.add(provider);
    if (pageIndex != null) {
      _pageProviders
          .putIfAbsent(pageIndex, () => <ImageProvider<Object>>{})
          .add(provider);
    }

    if (isNew || pageIndex != null) {
      unawaited(
        provider
            .obtainKey(ImageConfiguration.empty)
            .then((Object key) {
              if (_disposed) {
                _evictKey(key);
                return;
              }
              _trackedKeys.add(key);
              if (pageIndex != null) {
                _pageKeys.putIfAbsent(pageIndex, () => <Object>{}).add(key);
              }
            })
            .catchError((Object _) {}),
      );
    }
  }

  void _evictPagesOutsideWindow(int centerIndex, int keepRadius) {
    final farIndices = _pageProviders.keys
        .where((idx) => (idx - centerIndex).abs() > keepRadius)
        .toList(growable: false);
    if (farIndices.isEmpty) return;

    final providersToEvict = <ImageProvider<Object>>[];
    final keysToEvict = <Object>[];

    for (final idx in farIndices) {
      final providers = _pageProviders.remove(idx);
      if (providers != null) {
        providersToEvict.addAll(providers);
        _trackedProviders.removeAll(providers);
      }

      final keys = _pageKeys.remove(idx);
      if (keys != null) {
        keysToEvict.addAll(keys);
        _trackedKeys.removeAll(keys);
      }

      final tokens = _pagePreloadTokens.remove(idx);
      if (tokens != null) {
        _preloadedKeys.removeAll(tokens);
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
