import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:kazumi/modules/neosekai/neosekai_models.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/neosekai/neosekai_client.dart';
import 'package:kazumi/services/neosekai/neosekai_exception.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/async_serial_queue.dart';

/// Structured outcome of a NeoSekai API connectivity check (`GET /works/facets`).
@immutable
class NeoSekaiConnectionTestResult {
  const NeoSekaiConnectionTestResult({
    required this.success,
    required this.latencyMs,
    required this.message,
    this.tagCount,
    this.languageCount,
  });

  final bool success;
  final int latencyMs;
  final String message;
  final int? tagCount;
  final int? languageCount;
}

/// Application service coordinating NeoSekai settings, API access, facet
/// caching, and local manga/novel/ASMR reading & playback progress persistence.
class NeoSekaiService extends ChangeNotifier {
  NeoSekaiService({
    NeoSekaiClient? client,
    DateTime Function()? nowProvider,
  })  : _ownsClient = client == null,
        _nowProvider = nowProvider ?? DateTime.now {
    _client = client ?? NeoSekaiClient(baseUrlProvider: () => baseUrl);
    _watchSubscription = GStorage.tryWatchSettings(const <SettingKey<Object?>>[
      SettingsKeys.neosekaiEnabled,
      SettingsKeys.neosekaiBaseUrl,
      SettingsKeys.neosekaiMangaProgressMap,
      SettingsKeys.neosekaiNovelProgressMap,
      SettingsKeys.neosekaiNovelReaderPrefs,
      SettingsKeys.neosekaiAsmrProgressMap,
    ]).listen((_) {
      if (!_disposed && !_internalWriteInProgress) {
        _invalidateFacetsCache();
        _bumpProgressRevision();
        notifyListeners();
      }
    });
  }

  static const Duration _facetsCacheTtl = Duration(minutes: 15);
  static const int _maxProgressEntries = 200;

  final bool _ownsClient;
  late final NeoSekaiClient _client;
  final DateTime Function() _nowProvider;
  final AsyncSerialQueue _storageWrites = AsyncSerialQueue();

  /// In-memory fallback used only when Hive settings box is not initialized
  /// (e.g. pure unit tests without `GStorage.init()`).
  final Map<String, Object?> _memoryFallback = <String, Object?>{};

  /// Incremented whenever NeoSekai reading/listening progress changes, allowing
  /// open work detail and browse screens to refresh resume badges cleanly.
  final ValueNotifier<int> progressRevision = ValueNotifier<int>(0);

  NeoSekaiFacets? _cachedFacets;
  DateTime? _facetsCachedAt;
  String? _facetsCachedBaseUrl;

  StreamSubscription<void>? _watchSubscription;
  bool _internalWriteInProgress = false;
  bool _disposed = false;

  /// Underlying HTTP client used for NeoSekai API and media requests.
  NeoSekaiClient get client => _client;

  @override
  void dispose() {
    _disposed = true;
    unawaited(_watchSubscription?.cancel());
    _watchSubscription = null;
    progressRevision.dispose();
    if (_ownsClient) {
      _client.close();
    }
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Configuration (Hive-backed)
  // ---------------------------------------------------------------------------

  bool get enabled => _readSetting(SettingsKeys.neosekaiEnabled);

  String get baseUrl {
    final raw = _readSetting(SettingsKeys.neosekaiBaseUrl);
    return normalizeNeoSekaiBaseUrl(raw) ?? kNeoSekaiDefaultBaseUrl;
  }

  Future<void> setEnabled(bool value) async {
    await _storageWrites.run(() async {
      await _writeSetting(SettingsKeys.neosekaiEnabled, value);
    });
    _notifySafe();
  }

  Future<void> setBaseUrl(String rawUrl) async {
    final normalized = normalizeNeoSekaiBaseUrl(rawUrl);
    if (normalized == null) {
      throw ArgumentError.value(
        rawUrl,
        'rawUrl',
        '无效的 NeoSekai 接口地址（仅支持 http:// 或 https://，且不能包含空白、查询参数或片段）',
      );
    }

    await _storageWrites.run(() async {
      await _writeSetting(SettingsKeys.neosekaiBaseUrl, normalized);
    });
    _invalidateFacetsCache();
    _notifySafe();
  }

  Future<void> resetBaseUrl() => setBaseUrl(kNeoSekaiDefaultBaseUrl);

  // ---------------------------------------------------------------------------
  // Connectivity test
  // ---------------------------------------------------------------------------

  /// Probes `GET /works/facets` against [overrideBaseUrl] (or the current
  /// configured [baseUrl]), measuring latency and returning a structured result.
  Future<NeoSekaiConnectionTestResult> testConnection({
    String? overrideBaseUrl,
  }) async {
    String? resolvedOverride;
    if (overrideBaseUrl != null) {
      final normalized = normalizeNeoSekaiBaseUrl(overrideBaseUrl);
      if (normalized == null) {
        return const NeoSekaiConnectionTestResult(
          success: false,
          latencyMs: 0,
          message: '接口地址格式无效，请输入以 http:// 或 https:// 开头的有效地址',
        );
      }
      resolvedOverride = normalized;
    }

    final stopwatch = Stopwatch()..start();
    try {
      final facets = await _client.fetchFacets(
        overrideBaseUrl: resolvedOverride,
      );
      stopwatch.stop();

      final currentBase = baseUrl;
      if (resolvedOverride == null || resolvedOverride == currentBase) {
        _cachedFacets = facets;
        _facetsCachedAt = _nowProvider();
        _facetsCachedBaseUrl = currentBase;
      }

      return NeoSekaiConnectionTestResult(
        success: true,
        latencyMs: stopwatch.elapsedMilliseconds,
        message:
            '连接成功（${facets.tags.length} 个标签 / ${facets.languages.length} 种语言）',
        tagCount: facets.tags.length,
        languageCount: facets.languages.length,
      );
    } on NeoSekaiException catch (e) {
      stopwatch.stop();
      return NeoSekaiConnectionTestResult(
        success: false,
        latencyMs: stopwatch.elapsedMilliseconds,
        message: e.message,
      );
    } catch (e) {
      stopwatch.stop();
      return NeoSekaiConnectionTestResult(
        success: false,
        latencyMs: stopwatch.elapsedMilliseconds,
        message: '连接测试失败：$e',
      );
    }
  }

  // ---------------------------------------------------------------------------
  // API passthrough & facet cache (NEVER caches signed media URLs)
  // ---------------------------------------------------------------------------

  /// Returns available filter facets with an in-memory 15-minute TTL cache.
  Future<NeoSekaiFacets> fetchFacets({bool forceRefresh = false}) async {
    final currentBase = baseUrl;
    final cached = _cachedFacets;
    final cachedAt = _facetsCachedAt;
    if (!forceRefresh &&
        cached != null &&
        cachedAt != null &&
        _facetsCachedBaseUrl == currentBase &&
        _nowProvider().difference(cachedAt) < _facetsCacheTtl) {
      return cached;
    }

    final facets = await _client.fetchFacets();
    _cachedFacets = facets;
    _facetsCachedAt = _nowProvider();
    _facetsCachedBaseUrl = currentBase;
    return facets;
  }

  Future<NeoSekaiWorksPage> fetchWorks({
    int limit = 20,
    String? cursor,
    NeoSekaiWorksFilter? filter,
    CancelToken? cancelToken,
  }) {
    return _client.fetchWorks(
      limit: limit,
      cursor: cursor,
      contentType: filter?.contentType,
      language: filter?.language,
      year: filter?.year,
      tagId: filter?.tagId,
      cancelToken: cancelToken,
    );
  }

  Future<NeoSekaiWork> fetchWorkDetail(
    int workId, {
    CancelToken? cancelToken,
  }) {
    return _client.fetchWorkDetail(workId, cancelToken: cancelToken);
  }

  Future<List<NeoSekaiUnit>> fetchWorkUnits(
    int workId, {
    CancelToken? cancelToken,
  }) {
    return _client.fetchWorkUnits(workId, cancelToken: cancelToken);
  }

  Future<NeoSekaiUnitDetail> fetchUnitDetail(
    int unitId, {
    CancelToken? cancelToken,
  }) {
    return _client.fetchUnitDetail(unitId, cancelToken: cancelToken);
  }

  Future<NeoSekaiUnitItemsPage> fetchUnitItems(
    int unitId, {
    int start = 0,
    int limit = 40,
    CancelToken? cancelToken,
  }) {
    return _client.fetchUnitItems(
      unitId,
      start: start,
      limit: limit,
      cancelToken: cancelToken,
    );
  }

  Future<NeoSekaiSearchPage> searchWorks(
    String query, {
    int limit = 20,
    String? cursor,
    CancelToken? cancelToken,
  }) {
    return _client.searchWorks(
      query,
      limit: limit,
      cursor: cursor,
      cancelToken: cancelToken,
    );
  }

  Future<Uint8List> downloadMediaBytes(
    NeoSekaiMediaFile file, {
    Future<NeoSekaiMediaFile?> Function()? onRefreshExpired,
  }) async {
    final result = await _client.fetchMediaBytesWithFallback(
      file,
      onRefreshExpired: onRefreshExpired,
    );
    return result.bytes;
  }

  Future<String> downloadMediaText(
    NeoSekaiMediaFile file, {
    Future<NeoSekaiMediaFile?> Function()? onRefreshExpired,
  }) {
    return _client.fetchMediaTextWithFallback(
      file,
      onRefreshExpired: onRefreshExpired,
    );
  }

  // ---------------------------------------------------------------------------
  // Progress & Novel Reader Preferences persistence (capped at 200 entries)
  // ---------------------------------------------------------------------------

  static String _workProgressKey(int workId) => '$workId';

  static String _asmrProgressKey(int workId, int unitId) => '$workId:$unitId';

  NeoSekaiMangaProgress? getMangaProgress(int workId) {
    final map = _loadProgressMap<NeoSekaiMangaProgress>(
      SettingsKeys.neosekaiMangaProgressMap,
      NeoSekaiMangaProgress.fromJson,
      logLabel: 'manga progress',
    );
    return map[_workProgressKey(workId)];
  }

  Future<void> saveMangaProgress(NeoSekaiMangaProgress progress) async {
    await _storageWrites.run(() async {
      final map = _loadProgressMap<NeoSekaiMangaProgress>(
        SettingsKeys.neosekaiMangaProgressMap,
        NeoSekaiMangaProgress.fromJson,
        logLabel: 'manga progress',
      );
      final key = _workProgressKey(progress.workId);
      map.remove(key);
      map[key] = progress;
      final capped = _capEntriesByTimestamp(
        map,
        (entry) => entry.updatedAtMs,
      );
      await _writeSetting(
        SettingsKeys.neosekaiMangaProgressMap,
        jsonEncode(<String, dynamic>{
          for (final entry in capped.entries) entry.key: entry.value.toJson(),
        }),
      );
    });
    _bumpProgressRevision();
  }

  NeoSekaiNovelProgress? getNovelProgress(int workId) {
    final map = _loadProgressMap<NeoSekaiNovelProgress>(
      SettingsKeys.neosekaiNovelProgressMap,
      NeoSekaiNovelProgress.fromJson,
      logLabel: 'novel progress',
    );
    return map[_workProgressKey(workId)];
  }

  Future<void> saveNovelProgress(NeoSekaiNovelProgress progress) async {
    await _storageWrites.run(() async {
      final map = _loadProgressMap<NeoSekaiNovelProgress>(
        SettingsKeys.neosekaiNovelProgressMap,
        NeoSekaiNovelProgress.fromJson,
        logLabel: 'novel progress',
      );
      final key = _workProgressKey(progress.workId);
      map.remove(key);
      map[key] = progress;
      final capped = _capEntriesByTimestamp(
        map,
        (entry) => entry.updatedAtMs,
      );
      await _writeSetting(
        SettingsKeys.neosekaiNovelProgressMap,
        jsonEncode(<String, dynamic>{
          for (final entry in capped.entries) entry.key: entry.value.toJson(),
        }),
      );
    });
    _bumpProgressRevision();
  }

  NeoSekaiNovelReaderPrefs getNovelReaderPrefs() {
    final raw = _readSetting(SettingsKeys.neosekaiNovelReaderPrefs).trim();
    if (raw.isEmpty || raw == '{}') {
      return const NeoSekaiNovelReaderPrefs();
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return NeoSekaiNovelReaderPrefs.fromJson(_asStringKeyMap(decoded));
      }
    } catch (e) {
      KazumiLogger().w(
        'NeoSekaiService: failed to decode novel reader prefs',
        error: e,
      );
    }
    return const NeoSekaiNovelReaderPrefs();
  }

  Future<void> saveNovelReaderPrefs(NeoSekaiNovelReaderPrefs prefs) async {
    await _storageWrites.run(() async {
      await _writeSetting(
        SettingsKeys.neosekaiNovelReaderPrefs,
        jsonEncode(prefs.toJson()),
      );
    });
    _notifySafe();
  }

  NeoSekaiAsmrProgress? getAsmrProgress(int workId, int unitId) {
    final map = _loadProgressMap<NeoSekaiAsmrProgress>(
      SettingsKeys.neosekaiAsmrProgressMap,
      NeoSekaiAsmrProgress.fromJson,
      logLabel: 'ASMR progress',
    );
    return map[_asmrProgressKey(workId, unitId)];
  }

  Future<void> saveAsmrProgress(NeoSekaiAsmrProgress progress) async {
    await _storageWrites.run(() async {
      final map = _loadProgressMap<NeoSekaiAsmrProgress>(
        SettingsKeys.neosekaiAsmrProgressMap,
        NeoSekaiAsmrProgress.fromJson,
        logLabel: 'ASMR progress',
      );
      final key = _asmrProgressKey(progress.workId, progress.unitId);
      map.remove(key);
      map[key] = progress;
      final capped = _capEntriesByTimestamp(
        map,
        (entry) => entry.updatedAtMs,
      );
      await _writeSetting(
        SettingsKeys.neosekaiAsmrProgressMap,
        jsonEncode(<String, dynamic>{
          for (final entry in capped.entries) entry.key: entry.value.toJson(),
        }),
      );
    });
    _bumpProgressRevision();
  }

  // ---------------------------------------------------------------------------
  // Internal storage & helper utilities
  // ---------------------------------------------------------------------------

  T _readSetting<T>(SettingKey<T> key) {
    if (GStorage.isSettingReady) {
      return GStorage.tryGetSetting(key);
    }
    final fallback = _memoryFallback[key.name];
    if (fallback is T) {
      return fallback;
    }
    return key.resolveDefault(const SettingContext());
  }

  Future<void> _writeSetting<T>(SettingKey<T> key, T value) async {
    _memoryFallback[key.name] = value;
    if (!GStorage.isSettingReady) {
      return;
    }
    _internalWriteInProgress = true;
    try {
      await GStorage.putSetting(key, value);
    } finally {
      _internalWriteInProgress = false;
    }
  }

  Map<String, T> _loadProgressMap<T>(
    SettingKey<String> key,
    T Function(Map<String, dynamic> json) fromJson, {
    required String logLabel,
  }) {
    final raw = _readSetting(key).trim();
    if (raw.isEmpty || raw == '{}') {
      return <String, T>{};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return <String, T>{};
      }
      final result = <String, T>{};
      decoded.forEach((Object? entryKey, Object? entryValue) {
        if (entryKey is! String || entryKey.trim().isEmpty) {
          return;
        }
        if (entryValue is! Map) {
          return;
        }
        try {
          result[entryKey] = fromJson(_asStringKeyMap(entryValue));
        } catch (_) {
          // Skip malformed individual entries while preserving valid records.
        }
      });
      return result;
    } catch (e) {
      KazumiLogger().w(
        'NeoSekaiService: failed to decode $logLabel map',
        error: e,
      );
      return <String, T>{};
    }
  }

  Map<String, T> _capEntriesByTimestamp<T>(
    Map<String, T> entries,
    int Function(T value) timestampOf,
  ) {
    if (entries.length <= _maxProgressEntries) {
      return entries;
    }
    final indexed = <({int order, MapEntry<String, T> entry})>[];
    var order = 0;
    for (final entry in entries.entries) {
      indexed.add((order: order++, entry: entry));
    }
    indexed.sort((a, b) {
      final tsCompare =
          timestampOf(b.entry.value).compareTo(timestampOf(a.entry.value));
      if (tsCompare != 0) {
        return tsCompare;
      }
      return b.order.compareTo(a.order);
    });
    return <String, T>{
      for (final item in indexed.take(_maxProgressEntries))
        item.entry.key: item.entry.value,
    };
  }

  Map<String, dynamic> _asStringKeyMap(Map<dynamic, dynamic> raw) {
    if (raw is Map<String, dynamic>) {
      return raw;
    }
    return raw.map((key, value) => MapEntry(key.toString(), value));
  }

  void _invalidateFacetsCache() {
    _cachedFacets = null;
    _facetsCachedAt = null;
    _facetsCachedBaseUrl = null;
  }

  void _bumpProgressRevision() {
    if (!_disposed) {
      progressRevision.value++;
    }
  }

  void _notifySafe() {
    if (!_disposed) {
      notifyListeners();
    }
  }
}
