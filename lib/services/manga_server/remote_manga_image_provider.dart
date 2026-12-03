import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/modules/manga_server/manga_server_models.dart';
import 'package:kazumi/services/manga/manga_image_provider.dart';
import 'package:kazumi/services/manga_server/manga_server_network_utils.dart';
import 'package:kazumi/services/manga_server/manga_server_service.dart';

/// Bounded in-memory LRU byte cache with in-flight deduplication for remote
/// manga pages downloaded during a single reading session.
class RemoteMangaByteCache {
  RemoteMangaByteCache({
    this.maxEntries = 16,
    this.maxTotalBytes = 32 * 1024 * 1024,
  });

  final int maxEntries;
  final int maxTotalBytes;

  final LinkedHashMap<String, Uint8List> _cache =
      LinkedHashMap<String, Uint8List>();
  final Map<String, Future<Uint8List>> _inFlight =
      <String, Future<Uint8List>>{};
  int _currentBytes = 0;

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

    final future = loader().then((bytes) {
      _inFlight.remove(key);
      if (bytes.isNotEmpty) {
        _put(key, bytes);
      }
      return bytes;
    }, onError: (Object error, StackTrace stackTrace) {
      _inFlight.remove(key);
      Error.throwWithStackTrace(error, stackTrace);
    });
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

@immutable
class RemoteMangaPageImageKey {
  const RemoteMangaPageImageKey({
    required this.pageId,
    required this.imageUrl,
    required this.allowInsecureTls,
    this.scale = 1.0,
  });

  final String pageId;
  final String imageUrl;
  final bool allowInsecureTls;
  final double scale;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is RemoteMangaPageImageKey &&
        other.pageId == pageId &&
        other.imageUrl == imageUrl &&
        other.allowInsecureTls == allowInsecureTls &&
        other.scale == scale;
  }

  @override
  int get hashCode => Object.hash(pageId, imageUrl, allowInsecureTls, scale);
}

/// Decodes a remote Komga/Kavita manga page image using [HttpClient] with LAN
/// proxy bypass, per-server `allowInsecureTls`, dynamic auth headers, and
/// single-retry Kavita JWT auto-refresh on HTTP 401.
@immutable
class RemoteMangaPageImageProvider
    extends ImageProvider<RemoteMangaPageImageKey> {
  const RemoteMangaPageImageProvider({
    required this.pageId,
    required this.imageUrl,
    required this.serverId,
    required this.allowInsecureTls,
    required this.service,
    required this.byteCache,
    this.scale = 1.0,
  });

  final String pageId;
  final String imageUrl;
  final String serverId;
  final bool allowInsecureTls;
  final MangaServerService service;
  final RemoteMangaByteCache byteCache;
  final double scale;

  @override
  Future<RemoteMangaPageImageKey> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<RemoteMangaPageImageKey>(
      RemoteMangaPageImageKey(
        pageId: pageId,
        imageUrl: imageUrl,
        allowInsecureTls: allowInsecureTls,
        scale: scale,
      ),
    );
  }

  @override
  ImageStreamCompleter loadImage(
    RemoteMangaPageImageKey key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, decode),
      scale: key.scale,
      debugLabel: key.pageId,
      informationCollector: () => <DiagnosticsNode>[
        ErrorDescription('RemoteMangaPage: ${key.pageId}'),
        ErrorDescription(
          'URL: ${redactMangaServerUrlForDisplay(key.imageUrl)}',
        ),
      ],
    );
  }

  Future<ui.Codec> _loadAsync(
    RemoteMangaPageImageKey key,
    ImageDecoderCallback decode,
  ) async {
    final bytes = await byteCache.getOrLoad(
      key.pageId,
      () => _downloadWithAuthRetry(key.imageUrl),
    );
    if (bytes.isEmpty) {
      byteCache.evict(key.pageId);
      PaintingBinding.instance.imageCache.evict(key);
      throw StateError('RemoteMangaPageImageProvider: empty image bytes');
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buffer);
  }

  Future<Uint8List> _downloadWithAuthRetry(String url) async {
    var result = await _downloadOnce(url, service.buildImageHeaders(serverId));
    if (result.statusCode == 401) {
      final config = service.getConfig(serverId);
      if (config != null && config.type == MangaServerType.kavita) {
        await service.ensureKavitaJwt(serverId, forceRefresh: true);
        result = await _downloadOnce(url, service.buildImageHeaders(serverId));
      }
    }
    if (result.statusCode != 200) {
      throw HttpException(
        '图片加载失败（HTTP ${result.statusCode}）',
        uri: Uri.tryParse(redactMangaServerUrlForDisplay(url)),
      );
    }
    return result.bytes;
  }

  Future<({int statusCode, Uint8List bytes})> _downloadOnce(
    String url,
    Map<String, String> headers,
  ) async {
    final uri = Uri.parse(url);
    final client = createMangaServerHttpClient(
      uri,
      allowInsecureTls: allowInsecureTls,
      connectionTimeout: const Duration(seconds: 15),
    );
    try {
      final request = await client.getUrl(uri);
      request.persistentConnection = false;
      headers.forEach((key, value) {
        request.headers.set(key, value);
      });
      final response = await request.close().timeout(
        const Duration(seconds: 30),
      );
      if (response.statusCode != 200) {
        await response.drain<void>();
        return (statusCode: response.statusCode, bytes: Uint8List(0));
      }
      final bytes = await consolidateHttpClientResponseBytes(response);
      return (statusCode: response.statusCode, bytes: bytes);
    } finally {
      client.close(force: true);
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is RemoteMangaPageImageProvider &&
        other.pageId == pageId &&
        other.imageUrl == imageUrl &&
        other.serverId == serverId &&
        other.allowInsecureTls == allowInsecureTls &&
        other.scale == scale;
  }

  @override
  int get hashCode =>
      Object.hash(pageId, imageUrl, serverId, allowInsecureTls, scale);
}

/// Custom [MangaImageCacheScope] subclass that serves remote Komga/Kavita pages
/// through Kazumi's unmodified local `MangaReaderPage`, preserving ResizeImage
/// downsampling, ±N page preloading, far-page eviction, and deterministic cache
/// cleanup on exit.
class RemoteMangaImageCacheScope extends MangaImageCacheScope {
  RemoteMangaImageCacheScope({
    required this.serverId,
    required this.allowInsecureTls,
    required this.service,
    required Map<String, String> pageUrlById,
    RemoteMangaByteCache? byteCache,
  })  : _pageUrlById = Map<String, String>.of(pageUrlById),
        _byteCache = byteCache ?? RemoteMangaByteCache();

  final String serverId;
  final bool allowInsecureTls;
  final MangaServerService service;
  final Map<String, String> _pageUrlById;
  final RemoteMangaByteCache _byteCache;

  final Set<ImageProvider<Object>> _remoteTrackedProviders =
      <ImageProvider<Object>>{};
  final Set<Object> _remoteTrackedKeys = <Object>{};
  final Map<int, Set<ImageProvider<Object>>> _remotePageProviders =
      <int, Set<ImageProvider<Object>>>{};
  final Map<int, Set<Object>> _remotePageKeys = <int, Set<Object>>{};
  final Set<String> _remotePreloadedKeys = <String>{};
  final Map<int, Set<String>> _remotePagePreloadTokens = <int, Set<String>>{};

  bool _remoteDisposed = false;

  @override
  bool get isDisposed => _remoteDisposed;

  @override
  int get trackedProviderCount => _remoteTrackedProviders.length;

  /// Registers additional page URLs dynamically (e.g. if a sibling chapter is
  /// loaded lazily).
  void registerPageUrls(Map<String, String> entries) {
    _pageUrlById.addAll(entries);
  }

  @override
  ImageProvider<Object> providerFor(
    MangaPageSource page, {
    required int cacheWidth,
    int? pageIndex,
  }) {
    final resolvedUrl = _pageUrlById[page.id] ?? page.filePath ?? '';
    final ImageProvider<Object> baseProvider = RemoteMangaPageImageProvider(
      pageId: page.id,
      imageUrl: resolvedUrl,
      serverId: serverId,
      allowInsecureTls: allowInsecureTls,
      service: service,
      byteCache: _byteCache,
    );

    final int? effectiveWidth = cacheWidth > 0 ? cacheWidth : null;
    final ImageProvider<Object> wrappedProvider = ResizeImage.resizeIfNeeded(
      effectiveWidth,
      null,
      baseProvider,
    );

    _trackRemoteProvider(wrappedProvider, pageIndex: pageIndex);
    if (!identical(wrappedProvider, baseProvider)) {
      _trackRemoteProvider(baseProvider, pageIndex: pageIndex);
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
    if (_remoteDisposed || pages.isEmpty || !context.mounted) {
      return;
    }

    final clampedCount = preloadCount.clamp(0, 10);
    final safeCenter = centerIndex.clamp(0, pages.length - 1);

    final keepRadius = math.max(clampedCount * 2 + 4, 12);
    _evictRemotePagesOutsideWindow(safeCenter, keepRadius);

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
      if (_remoteDisposed || !context.mounted) {
        return;
      }

      final page = pages[index];
      final preloadToken = '${page.id}@$cacheWidth';
      if (!_remotePreloadedKeys.add(preloadToken)) {
        continue;
      }
      _remotePagePreloadTokens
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

      if (!succeeded || _remoteDisposed || !context.mounted) {
        _remotePreloadedKeys.remove(preloadToken);
        _remotePagePreloadTokens[index]?.remove(preloadToken);
      }
    }
  }

  @override
  void resetForChapterChange() {
    final providersSnapshot = _remoteTrackedProviders.toList(growable: false);
    final keysSnapshot = _remoteTrackedKeys.toList(growable: false);

    _remoteTrackedProviders.clear();
    _remoteTrackedKeys.clear();
    _remotePageProviders.clear();
    _remotePageKeys.clear();
    _remotePreloadedKeys.clear();
    _remotePagePreloadTokens.clear();

    _evictSnapshot(providersSnapshot, keysSnapshot);
    _byteCache.clear();
    super.resetForChapterChange();
  }

  @override
  void releaseAll() {
    _remoteDisposed = true;

    final providersSnapshot = _remoteTrackedProviders.toList(growable: false);
    final keysSnapshot = _remoteTrackedKeys.toList(growable: false);

    _remoteTrackedProviders.clear();
    _remoteTrackedKeys.clear();
    _remotePageProviders.clear();
    _remotePageKeys.clear();
    _remotePreloadedKeys.clear();
    _remotePagePreloadTokens.clear();

    _evictSnapshot(providersSnapshot, keysSnapshot);
    _byteCache.clear();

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

  void _trackRemoteProvider(ImageProvider<Object> provider, {int? pageIndex}) {
    if (_remoteDisposed) return;

    final isNew = _remoteTrackedProviders.add(provider);
    if (pageIndex != null) {
      _remotePageProviders
          .putIfAbsent(pageIndex, () => <ImageProvider<Object>>{})
          .add(provider);
    }

    if (isNew || pageIndex != null) {
      unawaited(
        provider
            .obtainKey(ImageConfiguration.empty)
            .then((Object key) {
              if (_remoteDisposed) {
                _evictKey(key);
                return;
              }
              _remoteTrackedKeys.add(key);
              if (pageIndex != null) {
                _remotePageKeys
                    .putIfAbsent(pageIndex, () => <Object>{})
                    .add(key);
              }
            })
            .catchError((Object _) {}),
      );
    }
  }

  void _evictRemotePagesOutsideWindow(int centerIndex, int keepRadius) {
    final farIndices = _remotePageProviders.keys
        .where((idx) => (idx - centerIndex).abs() > keepRadius)
        .toList(growable: false);
    if (farIndices.isEmpty) return;

    final providersToEvict = <ImageProvider<Object>>[];
    final keysToEvict = <Object>[];

    for (final idx in farIndices) {
      final providers = _remotePageProviders.remove(idx);
      if (providers != null) {
        providersToEvict.addAll(providers);
        _remoteTrackedProviders.removeAll(providers);
      }

      final keys = _remotePageKeys.remove(idx);
      if (keys != null) {
        keysToEvict.addAll(keys);
        _remoteTrackedKeys.removeAll(keys);
      }

      final tokens = _remotePagePreloadTokens.remove(idx);
      if (tokens != null) {
        _remotePreloadedKeys.removeAll(tokens);
      }
    }

    _evictSnapshot(providersToEvict, keysToEvict);
  }

  void _evictKey(Object key) {
    try {
      PaintingBinding.instance.imageCache.evict(key, includeLive: true);
    } catch (_) {}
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
