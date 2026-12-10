import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/request/config/api_endpoints.dart';
import 'package:kazumi/services/jellyfin/jellyfin_exception.dart';
import 'package:kazumi/services/jellyfin/jellyfin_network_utils.dart';
import 'package:kazumi/services/jellyfin/jellyfin_probe.dart';
import 'package:kazumi/services/jellyfin/jellyfin_resume_aggregator.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/network/network_connectivity_monitor.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/constants.dart';

class JellyfinService extends ChangeNotifier {
  JellyfinService({
    JellyfinEndpointProber? prober,
    DateTime Function()? nowProvider,
    ServiceHostRegistry? hostRegistry,
    NetworkConnectivityMonitor? connectivityMonitor,
  }) : _prober = prober ?? JellyfinEndpointProber(),
       _nowProvider = nowProvider ?? DateTime.now,
       _hostRegistry = hostRegistry ?? ServiceHostRegistry.instance,
       _connectivityMonitor =
           connectivityMonitor ??
           (hostRegistry == null ? NetworkConnectivityMonitor.instance : null) {
    _hostRegistry.addListener(_onHostRegistryChanged);
    _unregisterConnectivityHook =
        _connectivityMonitor?.registerInvalidationHook(invalidateProbeCache);
  }

  /// 同会话内自动探测结果复用窗口，避免短时间反复切页触发重复探测。
  static const Duration probeCacheTtl = Duration(seconds: 60);

  final JellyfinEndpointProber _prober;
  final DateTime Function() _nowProvider;
  final ServiceHostRegistry _hostRegistry;
  final NetworkConnectivityMonitor? _connectivityMonitor;
  VoidCallback? _unregisterConnectivityHook;
  bool _skipCacheFastPathNextProbe = false;
  Map<String, JellyfinEndpointProbeResult> _lastProbeResults =
      const <String, JellyfinEndpointProbeResult>{};
  JellyfinProbeReport? _lastSuccessfulProbeReport;
  DateTime? _lastSuccessfulProbeAt;
  List<String> _lastSuccessfulProbeCandidates = const <String>[];
  Future<JellyfinProbeReport>? _inFlightPreferCachedProbe;
  int _invalidationGeneration = 0;
  final Map<String, String> _seriesOriginalLanguageCache = <String, String>{};

  static const Set<String> _excludedCollectionTypes = <String>{
    'music',
    'books',
    'playlists',
    'livetv',
    'trailers',
    'photos',
  };

  static const List<String> _chineseCjkKeywords = <String>[
    '简体',
    '繁体',
    '简中',
    '繁中',
    '中文',
    '双语',
  ];

  static final RegExp _chineseAsciiKeywordPattern = RegExp(
    r'(?<![a-z])(zh|chi|chs|cht|sc|tc|cn|hans|hant)(?![a-z])',
  );

  static const String _libraryItemFields =
      'Path,ProductionYear,Overview,UserData,CommunityRating,MediaSources';

  static const String _resumeItemFields =
      'Path,ProductionYear,Overview,UserData,CommunityRating,MediaSources,PrimaryImageAspectRatio';

  static const String _episodeFields =
      'Path,Overview,MediaSources,MediaStreams,UserData,RunTimeTicks';

  static const String _directPlayContainers =
      'mkv,mp4,webm,mov,avi,ts,m2ts,mts,flv,wmv,m4v,3gp,mpg,mpeg,vob';

  static const List<String> _textSubtitleFormats = <String>[
    'ass',
    'ssa',
    'srt',
    'subrip',
    'vtt',
    'webvtt',
  ];

  String? _cachedDeviceId;

  String getOrCreateDeviceId() {
    final cached = _cachedDeviceId;
    if (cached != null && cached.isNotEmpty) {
      return cached;
    }

    final stored = GStorage.getSetting(SettingsKeys.jellyfinDeviceId).trim();
    if (stored.isNotEmpty) {
      _cachedDeviceId = stored;
      return stored;
    }

    final generated = _generateRandomHex(16);
    _cachedDeviceId = generated;
    unawaited(GStorage.putSetting(SettingsKeys.jellyfinDeviceId, generated));
    return generated;
  }

  ServiceHostRegistry get hostRegistry => _hostRegistry;

  Map<String, JellyfinEndpointProbeResult> get lastProbeResults =>
      _lastProbeResults;

  void _clearProbeCache() {
    _lastSuccessfulProbeReport = null;
    _lastSuccessfulProbeAt = null;
    _lastSuccessfulProbeCandidates = const <String>[];
    _inFlightPreferCachedProbe = null;
  }

  /// 清除自动探测 TTL 缓存及探测记录（网络切换或共享主机变更时触发）。
  void invalidateProbeCache() {
    _invalidationGeneration++;
    _clearProbeCache();
    _skipCacheFastPathNextProbe = true;
    _lastProbeResults = const <String, JellyfinEndpointProbeResult>{};
    notifyListeners();
  }

  void _onHostRegistryChanged() {
    invalidateProbeCache();
  }

  /// 将自定义 Jellyfin 地址与共享服务主机派生候选合并、去重并按优先级排序。
  ///
  /// 未配置启用中的共享主机或无法从现有地址提取模板时，原样返回规范化后的自定义地址列表。
  List<String> resolveCandidateServerUrls(Iterable<String> customUrls) {
    final normalizedCustom = normalizeJellyfinServerUrls(
      customUrls,
      keepInvalid: true,
    );
    final enabledHosts = _hostRegistry.enabledHosts;
    if (enabledHosts.isEmpty) {
      return normalizedCustom;
    }
    final validCustom = normalizeJellyfinServerUrls(customUrls);
    final spec = ServiceEndpointSpec.extractFromUrls(validCustom);
    if (spec == null) {
      return normalizedCustom;
    }
    return mergeServiceCandidateUrls(
      customUrls: normalizedCustom,
      hosts: enabledHosts,
      spec: spec,
      normalizeUrl: normalizeJellyfinBaseUrl,
    );
  }

  /// 供设置页预览及配置构建使用：返回由共享服务主机派生、且不在 [customUrls] 中重复的候选地址。
  List<String> deriveServerUrlsFromHosts(Iterable<String> customUrls) {
    final enabledHosts = _hostRegistry.enabledHosts;
    if (enabledHosts.isEmpty) {
      return const <String>[];
    }
    final validCustom = normalizeJellyfinServerUrls(customUrls);
    final spec = ServiceEndpointSpec.extractFromUrls(validCustom);
    if (spec == null) {
      return const <String>[];
    }
    final customSet = validCustom.toSet();
    final derived = <String>[];
    final seen = <String>{};
    for (final host in enabledHosts) {
      final raw = deriveServiceUrl(
        host: host.host,
        port: spec.port,
        path: spec.path,
        defaultScheme: spec.scheme,
      );
      if (raw == null) {
        continue;
      }
      final normalized = normalizeJellyfinBaseUrl(raw);
      if (normalized == null ||
          customSet.contains(normalized) ||
          !seen.add(normalized)) {
        continue;
      }
      derived.add(normalized);
    }
    return List<String>.unmodifiable(derived);
  }

  @override
  void dispose() {
    _hostRegistry.removeListener(_onHostRegistryChanged);
    _unregisterConnectivityHook?.call();
    _unregisterConnectivityHook = null;
    super.dispose();
  }

  bool _sameCandidateOrder(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Clears in-memory endpoint/device caches and notifies listeners after
  /// settings are externally restored from backup or snapshot rollback.
  void reloadFromStorage() {
    _cachedDeviceId = null;
    _lastProbeResults = const <String, JellyfinEndpointProbeResult>{};
    _clearProbeCache();
    _seriesOriginalLanguageCache.clear();
    notifyListeners();
  }

  String get activeServerUrl => loadConfig().effectiveServerUrl;

  JellyfinConfig loadConfig() {
    final legacyServerUrl = GStorage.getSetting(SettingsKeys.jellyfinServerUrl);
    final storedUrls = GStorage.getSetting(SettingsKeys.jellyfinServerUrls);
    final candidates = parseStoredJellyfinServerUrls(
      storedUrls,
      fallbackSingleUrl: legacyServerUrl,
    );
    final primaryUrl = candidates.isNotEmpty
        ? candidates.first
        : legacyServerUrl.trim();
    final effectiveCandidates = resolveCandidateServerUrls(candidates);
    final derivedUrls = deriveServerUrlsFromHosts(candidates);
    final savedServerId = GStorage.getSetting(SettingsKeys.jellyfinServerId).trim();
    final storedActive =
        GStorage.getSetting(SettingsKeys.jellyfinActiveServerUrl).trim();
    final normalizedStoredActive = normalizeJellyfinBaseUrl(storedActive);
    final derivedSet = derivedUrls
        .map((u) => normalizeJellyfinBaseUrl(u) ?? u.trim())
        .where((u) => u.isNotEmpty)
        .toSet();
    String activeUrl = '';
    if (normalizedStoredActive != null &&
        effectiveCandidates.contains(normalizedStoredActive)) {
      // 未绑定 ServerId 时禁止沿用历史遗留的派生活跃地址（防止旧版升级/备份恢复绕过身份校验）。
      if (savedServerId.isNotEmpty || !derivedSet.contains(normalizedStoredActive)) {
        activeUrl = normalizedStoredActive;
      }
    } else if (storedActive.isNotEmpty &&
        effectiveCandidates.contains(storedActive)) {
      if (savedServerId.isNotEmpty || !derivedSet.contains(storedActive)) {
        activeUrl = storedActive;
      }
    }

    final hasResolvedDiff =
        derivedUrls.isNotEmpty ||
        !_sameCandidateOrder(effectiveCandidates, candidates);

    return JellyfinConfig(
      serverUrl: primaryUrl,
      serverUrls: candidates,
      derivedServerUrls: derivedUrls,
      resolvedCandidateServerUrls: hasResolvedDiff
          ? effectiveCandidates
          : const <String>[],
      activeServerUrl: activeUrl,
      username: GStorage.getSetting(SettingsKeys.jellyfinUsername),
      password: GStorage.getSetting(SettingsKeys.jellyfinPassword),
      accessToken: GStorage.getSetting(SettingsKeys.jellyfinAccessToken),
      userId: GStorage.getSetting(SettingsKeys.jellyfinUserId),
      serverName: GStorage.getSetting(SettingsKeys.jellyfinServerName),
      serverVersion: GStorage.getSetting(SettingsKeys.jellyfinServerVersion),
      serverId: GStorage.getSetting(SettingsKeys.jellyfinServerId),
      deviceId: GStorage.getSetting(SettingsKeys.jellyfinDeviceId),
    );
  }

  bool get isConfigured => loadConfig().isConfigured;

  bool get hasSession => loadConfig().hasSession;

  Future<void> saveConfig({
    String? serverUrl,
    List<String>? serverUrls,
    required String username,
    required String password,
  }) async {
    final old = loadConfig();
    final rawCandidates = serverUrls ??
        (serverUrl != null ? <String>[serverUrl] : const <String>[]);
    final normalizedUrls = normalizeJellyfinServerUrls(
      rawCandidates,
      keepInvalid: true,
    );
    final primaryUrl = normalizedUrls.isNotEmpty ? normalizedUrls.first : '';
    final trimmedUsername = username.trim();

    // 仅基于用户手填地址判断是否为同一服务器，避免共享主机派生地址导致换机时不重置会话与 ServerId。
    final oldCustomCandidates = old.candidateServerUrls
        .map((url) => normalizeJellyfinBaseUrl(url) ?? url.trim())
        .where((url) => url.isNotEmpty)
        .toSet();
    final newCustomCandidates = normalizedUrls
        .map((url) => normalizeJellyfinBaseUrl(url) ?? url.trim())
        .where((url) => url.isNotEmpty)
        .toSet();
    final newResolvedUrls = resolveCandidateServerUrls(normalizedUrls);
    final newCandidates = newResolvedUrls
        .map((url) => normalizeJellyfinBaseUrl(url) ?? url.trim())
        .toSet();
    final hasServerOverlap =
        oldCustomCandidates.isNotEmpty &&
        oldCustomCandidates.any(newCustomCandidates.contains);
    final shouldResetSession =
        !hasServerOverlap ||
        trimmedUsername != old.username.trim() ||
        password != old.password;

    final oldActiveNormalized =
        normalizeJellyfinBaseUrl(old.activeServerUrl) ??
        old.activeServerUrl.trim();
    final oldActiveIsUserEntered =
        newCustomCandidates.contains(oldActiveNormalized);
    final nextActiveUrl =
        !shouldResetSession &&
            oldActiveNormalized.isNotEmpty &&
            newCandidates.contains(oldActiveNormalized) &&
            (oldActiveIsUserEntered || old.serverId.trim().isNotEmpty)
        ? oldActiveNormalized
        : '';

    await GStorage.putSetting(SettingsKeys.jellyfinServerUrl, primaryUrl);
    await GStorage.putSetting(
      SettingsKeys.jellyfinServerUrls,
      encodeJellyfinServerUrls(normalizedUrls),
    );
    await GStorage.putSetting(
      SettingsKeys.jellyfinActiveServerUrl,
      nextActiveUrl,
    );
    await GStorage.putSetting(SettingsKeys.jellyfinUsername, trimmedUsername);
    await GStorage.putSetting(SettingsKeys.jellyfinPassword, password);

    if (shouldResetSession) {
      await GStorage.putSetting(SettingsKeys.jellyfinAccessToken, '');
      await GStorage.putSetting(SettingsKeys.jellyfinUserId, '');
      await GStorage.putSetting(SettingsKeys.jellyfinServerName, '');
      await GStorage.putSetting(SettingsKeys.jellyfinServerVersion, '');
      await GStorage.putSetting(SettingsKeys.jellyfinServerId, '');
      await GStorage.putSetting(SettingsKeys.jellyfinLibraryCache, '');
    }

    _clearProbeCache();
    if (_lastProbeResults.isNotEmpty) {
      _lastProbeResults = Map<String, JellyfinEndpointProbeResult>.unmodifiable(
        <String, JellyfinEndpointProbeResult>{
          for (final entry in _lastProbeResults.entries)
            if (newCandidates.contains(entry.key)) entry.key: entry.value,
        },
      );
    }

    notifyListeners();
  }

  Future<void> clearConfig() async {
    await GStorage.putSetting(SettingsKeys.jellyfinServerUrl, '');
    await GStorage.putSetting(SettingsKeys.jellyfinServerUrls, '');
    await GStorage.putSetting(SettingsKeys.jellyfinActiveServerUrl, '');
    await GStorage.putSetting(SettingsKeys.jellyfinUsername, '');
    await GStorage.putSetting(SettingsKeys.jellyfinPassword, '');
    await GStorage.putSetting(SettingsKeys.jellyfinAccessToken, '');
    await GStorage.putSetting(SettingsKeys.jellyfinUserId, '');
    await GStorage.putSetting(SettingsKeys.jellyfinServerName, '');
    await GStorage.putSetting(SettingsKeys.jellyfinServerVersion, '');
    await GStorage.putSetting(SettingsKeys.jellyfinServerId, '');
    await GStorage.putSetting(SettingsKeys.jellyfinLibraryCache, '');
    _lastProbeResults = const <String, JellyfinEndpointProbeResult>{};
    _clearProbeCache();
    _seriesOriginalLanguageCache.clear();
    notifyListeners();
  }

  Future<JellyfinProbeReport> probeServerUrls(
    Iterable<String> rawUrls, {
    bool waitForAll = true,
    bool persistActive = false,
  }) async {
    final config = loadConfig();
    final normalizedRawCustom = normalizeJellyfinServerUrls(rawUrls);
    final oldCustomSet = config.candidateServerUrls
        .map((url) => normalizeJellyfinBaseUrl(url) ?? url.trim())
        .toSet();
    final hasCustomOverlap =
        oldCustomSet.isNotEmpty && normalizedRawCustom.any(oldCustomSet.contains);
    final resolvedUrls = resolveCandidateServerUrls(rawUrls);
    final derivedUrls = deriveServerUrlsFromHosts(rawUrls).toSet();
    final report = await _prober.probeCandidates(
      resolvedUrls,
      useCacheFirst: false,
      waitForAll: waitForAll,
      preserveOrder: _hostRegistry.enabledHosts.isNotEmpty,
      hostRegistry: _hostRegistry,
      expectedServerId: hasCustomOverlap ? config.serverId : '',
      derivedUrls: derivedUrls,
      allowUserEnteredIdentityOverride: true,
    );
    _lastProbeResults = Map<String, JellyfinEndpointProbeResult>.unmodifiable(
      <String, JellyfinEndpointProbeResult>{
        for (final result in report.results) result.url: result,
      },
    );
    if (persistActive && report.selectedUrl != null) {
      await GStorage.putSetting(
        SettingsKeys.jellyfinActiveServerUrl,
        report.selectedUrl!,
      );
      final selectedServerId =
          report.resultFor(report.selectedUrl!)?.serverId?.trim() ?? '';
      if (selectedServerId.isNotEmpty &&
          !derivedUrls.contains(report.selectedUrl!)) {
        await GStorage.putSetting(
          SettingsKeys.jellyfinServerId,
          selectedServerId,
        );
      }
      _clearProbeCache();
    }
    notifyListeners();
    return report;
  }

  Future<JellyfinProbeReport> probeAndSelectServer({
    bool preferCached = true,
    bool waitForAll = false,
  }) async {
    final config = loadConfig();
    final candidates = config.allCandidateServerUrls;
    if (candidates.isEmpty) {
      throw const JellyfinException(
        '尚未配置 Jellyfin 服务器',
        kind: JellyfinErrorKind.unconfigured,
      );
    }

    final normalizedCandidates = normalizeJellyfinServerUrls(
      candidates,
      keepInvalid: true,
    );

    if (preferCached && !waitForAll) {
      final cachedReport = _lastSuccessfulProbeReport;
      final cachedAt = _lastSuccessfulProbeAt;
      if (cachedReport != null &&
          cachedAt != null &&
          cachedReport.selectedUrl != null &&
          _sameCandidateOrder(
            _lastSuccessfulProbeCandidates,
            normalizedCandidates,
          )) {
        final elapsed = _nowProvider().difference(cachedAt);
        if (!elapsed.isNegative && elapsed < probeCacheTtl) {
          return cachedReport;
        }
      }
      final existingInFlight = _inFlightPreferCachedProbe;
      if (existingInFlight != null) {
        return existingInFlight;
      }
    } else {
      _clearProbeCache();
    }

    final future = _runProbeAndSelectServer(
      config: config,
      candidates: candidates,
      normalizedCandidates: normalizedCandidates,
      preferCached: preferCached,
      waitForAll: waitForAll,
    );
    if (preferCached && !waitForAll) {
      _inFlightPreferCachedProbe = future;
      try {
        return await future;
      } finally {
        if (identical(_inFlightPreferCachedProbe, future)) {
          _inFlightPreferCachedProbe = null;
        }
      }
    }
    return future;
  }

  Future<JellyfinProbeReport> _runProbeAndSelectServer({
    required JellyfinConfig config,
    required List<String> candidates,
    required List<String> normalizedCandidates,
    required bool preferCached,
    required bool waitForAll,
  }) async {
    final probeGeneration = _invalidationGeneration;
    final derivedUrls = config.derivedServerUrls
        .map((url) => normalizeJellyfinBaseUrl(url) ?? url.trim())
        .where((url) => url.isNotEmpty)
        .toSet();
    final report = await _prober.probeCandidates(
      candidates,
      preferredCachedUrl: config.activeServerUrl,
      useCacheFirst: preferCached && !_skipCacheFastPathNextProbe,
      waitForAll: waitForAll,
      preserveOrder: _hostRegistry.enabledHosts.isNotEmpty,
      hostRegistry: _hostRegistry,
      expectedServerId: config.serverId,
      derivedUrls: derivedUrls,
    );

    final isStale = probeGeneration != _invalidationGeneration;
    if (!isStale) {
      if (report.usedCachedUrl) {
        final merged = Map<String, JellyfinEndpointProbeResult>.from(
          _lastProbeResults,
        );
        for (final result in report.results) {
          merged[result.url] = result;
        }
        _lastProbeResults =
            Map<String, JellyfinEndpointProbeResult>.unmodifiable(merged);
      } else {
        _lastProbeResults =
            Map<String, JellyfinEndpointProbeResult>.unmodifiable(
              <String, JellyfinEndpointProbeResult>{
                for (final result in report.results) result.url: result,
              },
            );
      }
    }

    final selected = report.selectedUrl;
    if (selected == null || selected.isEmpty) {
      if (!isStale) {
        _lastSuccessfulProbeReport = null;
        _lastSuccessfulProbeAt = null;
        _lastSuccessfulProbeCandidates = const <String>[];
        notifyListeners();
      }
      throw JellyfinException(
        report.formatFailureMessage(),
        kind: report.toErrorKind(),
      );
    }

    if (isStale) {
      return report;
    }

    _skipCacheFastPathNextProbe = false;
    _lastSuccessfulProbeReport = report;
    _lastSuccessfulProbeAt = _nowProvider();
    _lastSuccessfulProbeCandidates = List<String>.unmodifiable(
      normalizedCandidates,
    );

    if (selected != config.activeServerUrl) {
      await GStorage.putSetting(SettingsKeys.jellyfinActiveServerUrl, selected);
      KazumiLogger().i('Jellyfin: 自动切换当前生效地址 -> $selected');
    }

    // 首次配置（尚无已保存 ServerId）且命中用户手填地址时，自动记住其 ServerId。
    final selectedServerId = report.resultFor(selected)?.serverId?.trim() ?? '';
    if (config.serverId.trim().isEmpty &&
        selectedServerId.isNotEmpty &&
        !derivedUrls.contains(selected)) {
      await GStorage.putSetting(
        SettingsKeys.jellyfinServerId,
        selectedServerId,
      );
      KazumiLogger().i('Jellyfin: 首次绑定服务器标识 ServerId=$selectedServerId');
    }

    notifyListeners();
    return report;
  }

  Map<String, String> buildAuthHeaders({String? token}) {
    final device = _sanitizeHeaderValue(_platformDeviceName());
    final deviceId = _sanitizeHeaderValue(getOrCreateDeviceId());
    final version = _sanitizeHeaderValue(ApiEndpoints.version);
    final cleanToken = token == null ? '' : _sanitizeHeaderValue(token);

    final buffer = StringBuffer(
      'MediaBrowser Client="Kazumi", Device="$device", '
      'DeviceId="$deviceId", Version="$version"',
    );
    if (cleanToken.isNotEmpty) {
      buffer.write(', Token="$cleanToken"');
    }

    return <String, String>{
      'Authorization': buffer.toString(),
      if (cleanToken.isNotEmpty) 'X-Emby-Token': cleanToken,
    };
  }

  Future<JellyfinConnectionResult> testAndSaveConnection({
    String? serverUrl,
    List<String>? serverUrls,
    required String username,
    required String password,
  }) async {
    final rawInputs = serverUrls ??
        (serverUrl != null ? <String>[serverUrl] : const <String>[]);
    final candidates = <String>[];
    final seen = <String>{};
    for (final raw in rawInputs) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      final normalized = normalizeJellyfinBaseUrl(trimmed);
      if (normalized == null) {
        throw const JellyfinException(
          '服务器地址格式无效，请输入以 http:// 或 https:// 开头的有效地址',
          kind: JellyfinErrorKind.invalidUrl,
        );
      }
      if (seen.add(normalized)) {
        candidates.add(normalized);
      }
    }

    if (candidates.isEmpty) {
      throw const JellyfinException(
        '请至少输入一个有效的服务器地址（http:// 或 https://）',
        kind: JellyfinErrorKind.invalidUrl,
      );
    }

    final trimmedUsername = username.trim();
    if (trimmedUsername.isEmpty) {
      throw const JellyfinException(
        '请输入用户名',
        kind: JellyfinErrorKind.unauthorized,
      );
    }

    final oldConfig = loadConfig();
    final oldCustomSet = oldConfig.candidateServerUrls
        .map((url) => normalizeJellyfinBaseUrl(url) ?? url.trim())
        .toSet();
    final hasCustomOverlap =
        oldCustomSet.isNotEmpty && candidates.any(oldCustomSet.contains);
    final probeExpectedServerId =
        hasCustomOverlap ? oldConfig.serverId.trim() : '';
    final derivedUrls = deriveServerUrlsFromHosts(candidates).toSet();

    final probeCandidates = resolveCandidateServerUrls(candidates);
    final probeReport = await _prober.probeCandidates(
      probeCandidates,
      useCacheFirst: false,
      waitForAll: true,
      preserveOrder: _hostRegistry.enabledHosts.isNotEmpty,
      hostRegistry: _hostRegistry,
      expectedServerId: probeExpectedServerId,
      derivedUrls: derivedUrls,
      allowUserEnteredIdentityOverride: true,
    );
    _lastProbeResults = Map<String, JellyfinEndpointProbeResult>.unmodifiable(
      <String, JellyfinEndpointProbeResult>{
        for (final result in probeReport.results) result.url: result,
      },
    );

    final activeUrl = probeReport.selectedUrl;
    if (activeUrl == null || activeUrl.isEmpty) {
      notifyListeners();
      throw JellyfinException(
        probeReport.formatFailureMessage(),
        kind: probeReport.toErrorKind(),
      );
    }

    final JellyfinConnectionResult result;
    try {
      result = await _authenticate(
        baseUrl: activeUrl,
        username: trimmedUsername,
        password: password,
      );
    } catch (_) {
      notifyListeners();
      rethrow;
    }

    await GStorage.putSetting(SettingsKeys.jellyfinServerUrl, candidates.first);
    await GStorage.putSetting(
      SettingsKeys.jellyfinServerUrls,
      encodeJellyfinServerUrls(candidates),
    );
    await GStorage.putSetting(SettingsKeys.jellyfinActiveServerUrl, activeUrl);
    await GStorage.putSetting(SettingsKeys.jellyfinUsername, trimmedUsername);
    await GStorage.putSetting(SettingsKeys.jellyfinPassword, password);
    await GStorage.putSetting(
      SettingsKeys.jellyfinAccessToken,
      result.accessToken,
    );
    await GStorage.putSetting(SettingsKeys.jellyfinUserId, result.userId);
    await GStorage.putSetting(
      SettingsKeys.jellyfinServerName,
      result.serverName,
    );
    final resolvedServerId = result.serverId.trim().isNotEmpty
        ? result.serverId.trim()
        : (probeReport.resultFor(activeUrl)?.serverId?.trim() ?? '');
    await GStorage.putSetting(
      SettingsKeys.jellyfinServerVersion,
      result.serverVersion,
    );
    await GStorage.putSetting(
      SettingsKeys.jellyfinServerId,
      resolvedServerId,
    );
    _clearProbeCache();
    notifyListeners();
    return result;
  }

  Future<JellyfinConfig> ensureAuthenticated({bool forceReauth = false}) async {
    final config = loadConfig();
    if (!config.isConfigured) {
      throw const JellyfinException(
        '尚未配置 Jellyfin 服务器',
        kind: JellyfinErrorKind.unconfigured,
      );
    }

    final baseUrl = normalizeJellyfinBaseUrl(config.effectiveServerUrl);
    if (baseUrl == null) {
      throw const JellyfinException(
        'Jellyfin 服务器地址格式无效，请重新检查配置',
        kind: JellyfinErrorKind.invalidUrl,
      );
    }

    if (config.hasSession && !forceReauth) {
      return config;
    }

    final result = await _authenticate(
      baseUrl: baseUrl,
      username: config.username.trim(),
      password: config.password,
    );

    final expectedId = config.serverId.trim();
    final actualId = result.serverId.trim();
    if (expectedId.isNotEmpty &&
        actualId.isNotEmpty &&
        actualId != expectedId) {
      KazumiLogger().w(
        'Jellyfin: 认证返回的 ServerId 不匹配（expected=$expectedId, actual=$actualId），拒绝保存会话',
      );
      throw const JellyfinException(
        '目标 Jellyfin 服务器身份与已保存实例不一致，请前往设置页重新测试并保存',
        kind: JellyfinErrorKind.network,
      );
    }

    await GStorage.putSetting(
      SettingsKeys.jellyfinAccessToken,
      result.accessToken,
    );
    await GStorage.putSetting(SettingsKeys.jellyfinUserId, result.userId);
    await GStorage.putSetting(
      SettingsKeys.jellyfinServerName,
      result.serverName,
    );
    await GStorage.putSetting(
      SettingsKeys.jellyfinServerVersion,
      result.serverVersion,
    );
    if (actualId.isNotEmpty && expectedId.isEmpty) {
      await GStorage.putSetting(
        SettingsKeys.jellyfinServerId,
        actualId,
      );
    }
    notifyListeners();
    return loadConfig();
  }

  Future<T> _withAutoReauth<T>(
    Future<T> Function(JellyfinConfig config) action, {
    bool allowFailover = true,
  }) async {
    Future<T> executeOnce() async {
      final config = await ensureAuthenticated();
      try {
        return await action(config);
      } on JellyfinException catch (e) {
        if (e.kind != JellyfinErrorKind.unauthorized) {
          rethrow;
        }
        KazumiLogger().w('Jellyfin: 登录会话已过期，正在重新认证');
        final refreshed = await ensureAuthenticated(forceReauth: true);
        return action(refreshed);
      }
    }

    try {
      return await executeOnce();
    } on JellyfinException catch (e) {
      final isConnectivityError =
          e.kind == JellyfinErrorKind.timeout ||
          e.kind == JellyfinErrorKind.network;
      if (!allowFailover || !isConnectivityError) {
        rethrow;
      }
      final currentConfig = loadConfig();
      if (currentConfig.allCandidateServerUrls.length <= 1) {
        rethrow;
      }
      KazumiLogger().w('Jellyfin: 当前地址不可用，正在自动探测其他候选地址');
      await probeAndSelectServer(preferCached: false, waitForAll: false);
      return executeOnce();
    }
  }

  Future<List<JellyfinLibraryGroup>> fetchLibraryGroups({
    bool probeServer = true,
  }) async {
    var skippedSerialSingleUrlProbe = false;
    if (probeServer) {
      final config = loadConfig();
      if (!config.isConfigured) {
        throw const JellyfinException(
          '尚未配置 Jellyfin 服务器',
          kind: JellyfinErrorKind.unconfigured,
        );
      }
      // 仅配置单一候选地址（含共享主机派生）且已有会话时，串行探测无法切换候选地址，直接拉取视图并顺便记录 RTT。
      if (config.allCandidateServerUrls.length == 1 && config.hasSession) {
        skippedSerialSingleUrlProbe = true;
      } else {
        await probeAndSelectServer(preferCached: true, waitForAll: false);
      }
    }

    return _withAutoReauth((config) async {
      final baseUrl = _requireBaseUrl(config);
      final headers = buildAuthHeaders(token: config.accessToken);

      return _withDio(baseUrl, (dio) async {
        final viewsStopwatch = Stopwatch()..start();
        final viewsPayload = await _requestJsonMap(
          () => dio.get<dynamic>(
            '/Users/${config.userId}/Views',
            options: Options(headers: headers),
          ),
          endpoint: '/Users/{userId}/Views',
        );
        viewsStopwatch.stop();
        if (skippedSerialSingleUrlProbe ||
            !(_lastProbeResults[baseUrl]?.isReachable ?? false)) {
          final merged = Map<String, JellyfinEndpointProbeResult>.from(
            _lastProbeResults,
          );
          merged[baseUrl] = JellyfinEndpointProbeResult(
            url: baseUrl,
            status: JellyfinEndpointStatus.reachable,
            statusCode: 200,
            latency: viewsStopwatch.elapsed,
            serverName: config.serverName.trim().isNotEmpty
                ? config.serverName.trim()
                : null,
            serverVersion: config.serverVersion.trim().isNotEmpty
                ? config.serverVersion.trim()
                : null,
            reason: '可连接',
          );
          _lastProbeResults =
              Map<String, JellyfinEndpointProbeResult>.unmodifiable(merged);
          notifyListeners();
        }

        final rawViews = _parseItemsList(
          viewsPayload['Items'] ?? viewsPayload['items'],
          JellyfinLibraryView.fromJson,
        );

        if (rawViews.isEmpty) {
          final fallbackPayload = await _requestJsonMap(
            () => dio.get<dynamic>(
              '/Items',
              queryParameters: <String, dynamic>{
                'UserId': config.userId,
                'Recursive': true,
                'IncludeItemTypes': 'Series,Movie',
                'Fields': _libraryItemFields,
                'SortBy': 'SortName',
                'SortOrder': 'Ascending',
              },
              options: Options(headers: headers),
            ),
            endpoint: '/Items',
          );
          final fallbackItems = _parseItemsList(
            fallbackPayload['Items'] ?? fallbackPayload['items'],
            JellyfinMediaItem.fromJson,
          );
          return <JellyfinLibraryGroup>[
            JellyfinLibraryGroup(
              view: const JellyfinLibraryView(id: 'all', name: '媒体库'),
              items: fallbackItems,
            ),
          ];
        }

        final videoViews = rawViews.where((view) {
          final type = view.collectionType.trim().toLowerCase();
          return !_excludedCollectionTypes.contains(type);
        }).toList(growable: false);

        final groups = await Future.wait(
          videoViews.map((view) async {
            final itemsPayload = await _requestJsonMap(
              () => dio.get<dynamic>(
                '/Items',
                queryParameters: <String, dynamic>{
                  'UserId': config.userId,
                  'ParentId': view.id,
                  'Recursive': true,
                  'IncludeItemTypes': 'Series,Movie',
                  'Fields': _libraryItemFields,
                  'SortBy': 'SortName',
                  'SortOrder': 'Ascending',
                },
                options: Options(headers: headers),
              ),
              endpoint: '/Items',
            );
            final items = _parseItemsList(
              itemsPayload['Items'] ?? itemsPayload['items'],
              JellyfinMediaItem.fromJson,
            );
            return JellyfinLibraryGroup(view: view, items: items);
          }),
        );

        return groups;
      });
    }, allowFailover: !probeServer);
  }

  /// 拉取服务端「继续观看」列表（`GET /Users/{userId}/Items/Resume`），
  /// 在数据层按剧集（`SeriesId`）聚合，使每部剧仅保留最近观看的一集；
  /// 电影或无 `SeriesId` 的独立条目各自保留，结果按最近观看时间倒序返回。
  Future<List<JellyfinMediaItem>> fetchResumeItems({
    int limit = 20,
    bool probeServer = false,
  }) async {
    if (probeServer) {
      await probeAndSelectServer(preferCached: true, waitForAll: false);
    }

    return _withAutoReauth((config) async {
      final baseUrl = _requireBaseUrl(config);
      final headers = buildAuthHeaders(token: config.accessToken);
      // 适当放大服务端单次拉取窗口，避免同一部剧的多集旧断点把其他在看剧集挤出前 limit 条。
      final requestLimit = limit > 0 ? max(limit * 3, 60) : limit;

      return _withDio(baseUrl, (dio) async {
        final payload = await _requestJsonMap(
          () => dio.get<dynamic>(
            '/Users/${config.userId}/Items/Resume',
            queryParameters: <String, dynamic>{
              'Limit': requestLimit,
              'Recursive': true,
              'MediaTypes': 'Video',
              'Fields': _resumeItemFields,
              'ImageTypeLimit': 1,
              'EnableImageTypes': 'Primary,Backdrop,Thumb',
              'EnableTotalRecordCount': false,
            },
            options: Options(headers: headers),
          ),
          endpoint: '/Users/{userId}/Items/Resume',
        );
        final rawItems = _parseItemsList(
          payload['Items'] ?? payload['items'],
          JellyfinMediaItem.fromJson,
        );
        final aggregated = aggregateJellyfinResumeItems(rawItems);
        if (limit > 0 && aggregated.length > limit) {
          return List<JellyfinMediaItem>.unmodifiable(aggregated.take(limit));
        }
        return aggregated;
      });
    }, allowFailover: !probeServer);
  }

  Future<List<JellyfinMediaItem>> fetchSeriesEpisodes(String seriesId) {
    return _withAutoReauth((config) async {
      final baseUrl = _requireBaseUrl(config);
      final headers = buildAuthHeaders(token: config.accessToken);

      return _withDio(baseUrl, (dio) async {
        final payload = await _requestJsonMap(
          () => dio.get<dynamic>(
            '/Shows/$seriesId/Episodes',
            queryParameters: <String, dynamic>{
              'UserId': config.userId,
              'Fields': _episodeFields,
            },
            options: Options(headers: headers),
          ),
          endpoint: '/Shows/{seriesId}/Episodes',
        );
        return _parseItemsList(
          payload['Items'] ?? payload['items'],
          JellyfinMediaItem.fromJson,
        );
      });
    });
  }

  Future<JellyfinMediaItem?> fetchItemDetails(String itemId) {
    return _withAutoReauth((config) async {
      final baseUrl = _requireBaseUrl(config);
      return _withDio(baseUrl, (dio) async {
        return _fetchItemDetailsWithDio(dio, config, itemId);
      });
    });
  }

  String? buildPrimaryImageUrl(
    JellyfinMediaItem item, {
    int? maxHeight = 450,
    int? maxWidth,
    JellyfinConfig? config,
    String? baseUrl,
  }) {
    if (item.hasPrimaryImage) {
      return buildItemPrimaryImageUrlById(
        item.id,
        item.primaryImageTag,
        maxHeight: maxHeight,
        maxWidth: maxWidth,
        config: config,
        baseUrl: baseUrl,
      );
    }
    if (item.isEpisode &&
        item.seriesId != null &&
        item.seriesId!.trim().isNotEmpty &&
        item.hasSeriesPrimaryImage) {
      return buildItemPrimaryImageUrlById(
        item.seriesId!,
        item.seriesPrimaryImageTag,
        maxHeight: maxHeight,
        maxWidth: maxWidth,
        config: config,
        baseUrl: baseUrl,
      );
    }
    return null;
  }

  /// 为「继续观看」卡片构建封面地址：
  /// 剧集分集优先使用所属剧集（Series）的 Primary 海报，而非单集缩略图；
  /// 若剧集无 Primary 海报标签或条目为电影/独立单集，则回退条目自身 Primary 封面。
  String? buildResumeCardImageUrl(
    JellyfinMediaItem item, {
    int? maxHeight = 450,
    int? maxWidth,
    JellyfinConfig? config,
    String? baseUrl,
  }) {
    final seriesId = item.seriesId?.trim() ?? '';
    if (seriesId.isNotEmpty && item.hasSeriesPrimaryImage) {
      return buildItemPrimaryImageUrlById(
        seriesId,
        item.seriesPrimaryImageTag,
        maxHeight: maxHeight,
        maxWidth: maxWidth,
        config: config,
        baseUrl: baseUrl,
      );
    }
    return buildPrimaryImageUrl(
      item,
      maxHeight: maxHeight,
      maxWidth: maxWidth,
      config: config,
      baseUrl: baseUrl,
    );
  }

  String? buildItemPrimaryImageUrlById(
    String itemId,
    String? tag, {
    int? maxHeight = 450,
    int? maxWidth,
    JellyfinConfig? config,
    String? baseUrl,
  }) {
    final trimmedId = itemId.trim();
    if (trimmedId.isEmpty) {
      return null;
    }

    final resolvedConfig = config ?? loadConfig();
    if (!resolvedConfig.hasSession) {
      return null;
    }

    final resolvedBaseUrl =
        baseUrl ?? normalizeJellyfinBaseUrl(resolvedConfig.effectiveServerUrl);
    if (resolvedBaseUrl == null) {
      return null;
    }

    final trimmedTag = tag?.trim() ?? '';
    final query = <String, String>{
      if (maxHeight != null) 'maxHeight': '$maxHeight',
      if (maxWidth != null) 'maxWidth': '$maxWidth',
      if (trimmedTag.isNotEmpty) 'tag': trimmedTag,
      'api_key': resolvedConfig.accessToken,
    };

    return Uri.parse(
      '$resolvedBaseUrl/Items/$trimmedId/Images/Primary',
    ).replace(queryParameters: query).toString();
  }

  String? buildBackdropImageUrl(
    JellyfinMediaItem item, {
    int maxWidth = 960,
  }) {
    if (!item.hasBackdropImage) {
      return null;
    }

    final config = loadConfig();
    if (!config.hasSession) {
      return null;
    }

    final baseUrl = normalizeJellyfinBaseUrl(config.effectiveServerUrl);
    if (baseUrl == null) {
      return null;
    }

    final query = <String, String>{
      'maxWidth': '$maxWidth',
      'tag': item.backdropImageTag!.trim(),
      'api_key': config.accessToken,
    };

    return Uri.parse(
      '$baseUrl/Items/${item.id}/Images/Backdrop/0',
    ).replace(queryParameters: query).toString();
  }

  Future<JellyfinResolvedPlayback> resolvePlayback(
    JellyfinPlayableItem item, {
    bool useResumeOffset = true,
    int? maxStreamingBitrate,
    int? maxVideoHeight,
    bool forceTranscode = false,
  }) {
    return _withAutoReauth((config) async {
      final baseUrl = _requireBaseUrl(config);
      final authHeaders = buildAuthHeaders(token: config.accessToken);
      final deviceId = getOrCreateDeviceId();

      return _withDio(baseUrl, (dio) async {
        final playbackInfo = await _requestJsonMap(
          () => dio.post<dynamic>(
            '/Items/${item.itemId}/PlaybackInfo',
            data: buildPlaybackInfoRequestBody(
              config.userId,
              maxStreamingBitrate: maxStreamingBitrate,
              maxVideoHeight: maxVideoHeight,
              forceTranscode: forceTranscode,
            ),
            options: Options(
              headers: <String, String>{
                ...authHeaders,
                'Content-Type': 'application/json',
              },
            ),
          ),
          endpoint: '/Items/{itemId}/PlaybackInfo',
        );

        JellyfinMediaItem? freshItem;
        try {
          freshItem = await _fetchItemDetailsWithDio(dio, config, item.itemId);
        } catch (e) {
          KazumiLogger().w(
            'Jellyfin: 获取条目最新播放进度失败，将使用缓存信息 | ${_safeErrorSummary(e)}',
          );
        }

        final rawPlaySessionId = _readString(
          playbackInfo['PlaySessionId'] ?? playbackInfo['playSessionId'],
        ).trim();
        final playSessionId = rawPlaySessionId.isNotEmpty
            ? rawPlaySessionId
            : _generateRandomHex(16);

        final mediaSources = _parseItemsList(
          playbackInfo['MediaSources'] ?? playbackInfo['mediaSources'],
          JellyfinMediaSource.fromJson,
        );

        final JellyfinMediaSource mediaSource;
        if (mediaSources.isNotEmpty) {
          mediaSource = mediaSources.first;
        } else {
          mediaSource = JellyfinMediaSource(
            id: item.itemId,
            supportsDirectPlay: true,
            supportsDirectStream: true,
          );
        }

        final mediaSourceId = mediaSource.id.trim().isNotEmpty
            ? mediaSource.id.trim()
            : item.itemId;
        final encodedMediaSourceId = Uri.encodeQueryComponent(mediaSourceId);
        final encodedToken = Uri.encodeQueryComponent(config.accessToken);

        final directStreamUrl =
            '$baseUrl/Videos/${item.itemId}/stream'
            '?static=true'
            '&mediaSourceId=$encodedMediaSourceId'
            '&api_key=$encodedToken';

        final effectiveBitrate = maxStreamingBitrate ?? 20000000;
        final rawTranscodingUrl = mediaSource.transcodingUrl?.trim() ?? '';
        final transcodeHlsUrl = rawTranscodingUrl.isNotEmpty
            ? _resolveJellyfinUrl(
                baseUrl,
                rawTranscodingUrl,
                accessToken: config.accessToken,
              )
            : '$baseUrl/Videos/${item.itemId}/master.m3u8'
                  '?mediaSourceId=$encodedMediaSourceId'
                  '&deviceId=${Uri.encodeQueryComponent(deviceId)}'
                  '&playSessionId=${Uri.encodeQueryComponent(playSessionId)}'
                  '&api_key=$encodedToken'
                  '&videoCodec=h264'
                  '&audioCodec=aac'
                  '&maxStreamingBitrate=$effectiveBitrate'
                  '${maxVideoHeight != null ? '&maxHeight=$maxVideoHeight' : ''}';

        final preferDirectPlay = !forceTranscode &&
            (mediaSource.supportsDirectPlay ||
                mediaSource.supportsDirectStream);

        final streamSource = mediaSource.mediaStreams.isNotEmpty
            ? mediaSource.mediaStreams
            : (freshItem != null && freshItem.mediaStreams.isNotEmpty
                  ? freshItem.mediaStreams
                  : (freshItem != null && freshItem.mediaSources.isNotEmpty
                        ? freshItem.mediaSources.first.mediaStreams
                        : const <JellyfinMediaStream>[]));

        final externalSubtitles = _extractExternalSubtitles(
          streams: streamSource,
          baseUrl: baseUrl,
          itemId: item.itemId,
          mediaSourceId: mediaSourceId,
          accessToken: config.accessToken,
        );
        final audioStreams = _extractAudioStreams(streamSource);

        var originalLanguage = freshItem?.originalLanguage?.trim();
        if ((originalLanguage == null || originalLanguage.isEmpty) &&
            !item.isMovie) {
          final seriesId =
              (freshItem?.seriesId ?? item.seriesId)?.trim() ?? '';
          if (seriesId.isNotEmpty) {
            if (_seriesOriginalLanguageCache.containsKey(seriesId)) {
              originalLanguage = _seriesOriginalLanguageCache[seriesId];
            } else {
              try {
                final seriesItem = await _fetchItemDetailsWithDio(
                  dio,
                  config,
                  seriesId,
                );
                final seriesLang = seriesItem?.originalLanguage?.trim() ?? '';
                _seriesOriginalLanguageCache[seriesId] = seriesLang;
                originalLanguage = seriesLang;
              } catch (_) {
                // Non-critical metadata lookup; fall back gracefully.
              }
            }
          }
        }
        if (originalLanguage != null && originalLanguage.isEmpty) {
          originalLanguage = null;
        }

        final freshPositionTicks =
            freshItem?.playbackPositionTicks ?? item.resumePositionTicks;
        final freshRunTimeTicks =
            (freshItem != null && freshItem.runTimeTicks > 0)
                ? freshItem.runTimeTicks
                : item.runTimeTicks;

        var resumeOffsetSeconds = 0;
        final allowResume =
            useResumeOffset && GStorage.getSetting(SettingsKeys.playResume);
        if (allowResume && freshPositionTicks > 0) {
          final resumeDuration = jellyfinTicksToDuration(freshPositionTicks);
          final totalDuration = jellyfinTicksToDuration(freshRunTimeTicks);
          final isNearEnd =
              freshRunTimeTicks > 0 &&
              resumeDuration >= totalDuration - nearEndWatchedThreshold;
          if (!isNearEnd) {
            resumeOffsetSeconds = resumeDuration.inSeconds;
          }
        }

        final bypassProxy = isPrivateOrLoopbackHost(Uri.parse(baseUrl).host);
        final resolvedCoverUrl =
            (item.coverUrl != null && item.coverUrl!.trim().isNotEmpty)
                ? item.coverUrl
                : (freshItem != null ? buildPrimaryImageUrl(freshItem) : null);

        return JellyfinResolvedPlayback(
          itemId: item.itemId,
          mediaSourceId: mediaSourceId,
          playSessionId: playSessionId,
          directStreamUrl: directStreamUrl,
          transcodeHlsUrl: transcodeHlsUrl,
          preferDirectPlay: preferDirectPlay,
          httpHeaders: authHeaders,
          externalSubtitles: externalSubtitles,
          audioStreams: audioStreams,
          originalLanguage: originalLanguage,
          resumeOffsetSeconds: resumeOffsetSeconds,
          runTimeTicks: freshRunTimeTicks,
          bypassProxy: bypassProxy,
          coverUrl: resolvedCoverUrl,
        );
      });
    });
  }

  Future<void> reportPlaybackStart({
    required JellyfinPlaybackSession session,
    required int positionTicks,
    bool isPaused = false,
  }) {
    return _withAutoReauth((config) async {
      final baseUrl = _requireBaseUrl(config);
      final headers = <String, String>{
        ...buildAuthHeaders(token: config.accessToken),
        'Content-Type': 'application/json',
      };
      final safeTicks = positionTicks < 0 ? 0 : positionTicks;

      await _withDio(
        baseUrl,
        (dio) => _requestNoContent(
          () => dio.post<void>(
            '/Sessions/Playing',
            data: <String, dynamic>{
              'ItemId': session.itemId,
              'MediaSourceId': session.mediaSourceId,
              'PlaySessionId': session.playSessionId,
              'PlayMethod': session.playMethod,
              'PositionTicks': safeTicks,
              'IsPaused': isPaused,
              'IsMuted': false,
              'CanSeek': true,
            },
            options: Options(headers: headers),
          ),
          endpoint: '/Sessions/Playing',
        ),
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 8),
        sendTimeout: const Duration(seconds: 8),
      );
    }, allowFailover: false);
  }

  Future<void> reportPlaybackProgress({
    required JellyfinPlaybackSession session,
    required int positionTicks,
    required bool isPaused,
    bool isMuted = false,
    String eventName = 'TimeUpdate',
  }) {
    return _withAutoReauth((config) async {
      final baseUrl = _requireBaseUrl(config);
      final headers = <String, String>{
        ...buildAuthHeaders(token: config.accessToken),
        'Content-Type': 'application/json',
      };
      final safeTicks = positionTicks < 0 ? 0 : positionTicks;

      await _withDio(
        baseUrl,
        (dio) => _requestNoContent(
          () => dio.post<void>(
            '/Sessions/Playing/Progress',
            data: <String, dynamic>{
              'ItemId': session.itemId,
              'MediaSourceId': session.mediaSourceId,
              'PlaySessionId': session.playSessionId,
              'PlayMethod': session.playMethod,
              'PositionTicks': safeTicks,
              'IsPaused': isPaused,
              'IsMuted': isMuted,
              'CanSeek': true,
              'EventName': eventName,
            },
            options: Options(headers: headers),
          ),
          endpoint: '/Sessions/Playing/Progress',
        ),
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 8),
        sendTimeout: const Duration(seconds: 8),
      );
    }, allowFailover: false);
  }

  Future<void> reportPlaybackStopped({
    required JellyfinPlaybackSession session,
    required int positionTicks,
  }) {
    return _withAutoReauth((config) async {
      final baseUrl = _requireBaseUrl(config);
      final headers = <String, String>{
        ...buildAuthHeaders(token: config.accessToken),
        'Content-Type': 'application/json',
      };
      final safeTicks = positionTicks < 0 ? 0 : positionTicks;

      await _withDio(
        baseUrl,
        (dio) => _requestNoContent(
          () => dio.post<void>(
            '/Sessions/Playing/Stopped',
            data: <String, dynamic>{
              'ItemId': session.itemId,
              'MediaSourceId': session.mediaSourceId,
              'PlaySessionId': session.playSessionId,
              'PositionTicks': safeTicks,
              'Failed': false,
            },
            options: Options(headers: headers),
          ),
          endpoint: '/Sessions/Playing/Stopped',
        ),
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 8),
        sendTimeout: const Duration(seconds: 8),
      );
    }, allowFailover: false);
  }

  Future<JellyfinConnectionResult> _authenticate({
    required String baseUrl,
    required String username,
    required String password,
  }) async {
    final deviceId = getOrCreateDeviceId();
    await GStorage.putSetting(SettingsKeys.jellyfinDeviceId, deviceId);

    return _withDio(baseUrl, (dio) async {
      final authPayload = await _requestJsonMap(
        () => dio.post<dynamic>(
          '/Users/AuthenticateByName',
          data: <String, dynamic>{
            'Username': username,
            'Pw': password,
          },
          options: Options(
            headers: <String, String>{
              ...buildAuthHeaders(),
              'Content-Type': 'application/json',
            },
          ),
        ),
        endpoint: '/Users/AuthenticateByName',
        isLoginRequest: true,
      );

      final accessToken = _readString(
        authPayload['AccessToken'] ?? authPayload['accessToken'],
      ).trim();
      final userMap = _asJsonMap(authPayload['User'] ?? authPayload['user']);
      final userId = _readString(userMap?['Id'] ?? userMap?['id']).trim();
      final userName = _readString(
        userMap?['Name'] ?? userMap?['name'],
        username,
      ).trim();
      final serverId = _readString(
        authPayload['ServerId'] ?? authPayload['serverId'],
      ).trim();

      if (accessToken.isEmpty || userId.isEmpty) {
        throw const JellyfinException(
          'Jellyfin 服务器返回的认证信息不完整',
          kind: JellyfinErrorKind.invalidResponse,
        );
      }

      var serverName = '';
      var serverVersion = '';
      try {
        final serverInfo = await _fetchServerInfo(
          dio,
          accessToken: accessToken,
        );
        serverName = serverInfo.$1;
        serverVersion = serverInfo.$2;
      } catch (e) {
        KazumiLogger().w(
          'Jellyfin: 获取服务器信息失败 | ${_safeErrorSummary(e)}',
        );
      }

      return JellyfinConnectionResult(
        serverName: serverName,
        serverVersion: serverVersion,
        serverId: serverId,
        userName: userName.isNotEmpty ? userName : username,
        userId: userId,
        accessToken: accessToken,
        activeServerUrl: baseUrl,
      );
    });
  }

  Future<(String, String)> _fetchServerInfo(
    Dio dio, {
    required String accessToken,
  }) async {
    final headers = buildAuthHeaders(token: accessToken);
    try {
      final publicInfo = await _requestJsonMap(
        () => dio.get<dynamic>(
          '/System/Info/Public',
          options: Options(headers: headers),
        ),
        endpoint: '/System/Info/Public',
      );
      final name = _readString(
        publicInfo['ServerName'] ?? publicInfo['serverName'],
      ).trim();
      final version = _readString(
        publicInfo['Version'] ?? publicInfo['version'],
      ).trim();
      if (name.isNotEmpty || version.isNotEmpty) {
        return (name, version);
      }
    } catch (_) {
      // Fall through to authenticated /System/Info.
    }

    final fullInfo = await _requestJsonMap(
      () => dio.get<dynamic>(
        '/System/Info',
        options: Options(headers: headers),
      ),
      endpoint: '/System/Info',
    );
    final name = _readString(
      fullInfo['ServerName'] ?? fullInfo['serverName'],
    ).trim();
    final version = _readString(
      fullInfo['Version'] ?? fullInfo['version'],
    ).trim();
    return (name, version);
  }

  Future<JellyfinMediaItem?> _fetchItemDetailsWithDio(
    Dio dio,
    JellyfinConfig config,
    String itemId,
  ) async {
    final headers = buildAuthHeaders(token: config.accessToken);
    try {
      final payload = await _requestJsonMap(
        () => dio.get<dynamic>(
          '/Users/${config.userId}/Items/$itemId',
          options: Options(headers: headers),
        ),
        endpoint: '/Users/{userId}/Items/{itemId}',
      );
      final parsed = JellyfinMediaItem.fromJson(payload);
      if (parsed.id.trim().isEmpty) {
        return null;
      }
      return parsed;
    } on JellyfinException catch (e) {
      if (e.kind == JellyfinErrorKind.notFound) {
        return null;
      }
      rethrow;
    }
  }

  static Map<String, dynamic> buildPlaybackInfoRequestBody(
    String userId, {
    int? maxStreamingBitrate,
    int? maxVideoHeight,
    bool forceTranscode = false,
  }) {
    final effectiveBitrate = maxStreamingBitrate ?? 120000000;
    return <String, dynamic>{
      'UserId': userId,
      'AutoOpenLiveStream': true,
      if (maxStreamingBitrate != null) 'MaxStreamingBitrate': effectiveBitrate,
      if (forceTranscode) ...<String, dynamic>{
        'EnableDirectPlay': false,
        'EnableDirectStream': false,
        'EnableTranscoding': true,
      },
      'DeviceProfile': <String, dynamic>{
        'Name': 'Kazumi',
        'MaxStreamingBitrate': effectiveBitrate,
        if (!forceTranscode)
          'DirectPlayProfiles': <Map<String, dynamic>>[
            <String, dynamic>{
              'Container': _directPlayContainers,
              'Type': 'Video',
            },
          ],
        'TranscodingProfiles': <Map<String, dynamic>>[
          <String, dynamic>{
            'Container': 'ts',
            'Type': 'Video',
            'VideoCodec': 'h264',
            'AudioCodec': 'aac,mp3',
            'Protocol': 'hls',
            'Context': 'Streaming',
            'MaxAudioChannels': '6',
          },
        ],
        if (maxVideoHeight != null)
          'CodecProfiles': <Map<String, dynamic>>[
            <String, dynamic>{
              'Type': 'Video',
              'Conditions': <Map<String, dynamic>>[
                <String, dynamic>{
                  'Condition': 'LessThanEqual',
                  'Property': 'Height',
                  'Value': '$maxVideoHeight',
                  'IsRequired': false,
                },
              ],
            },
          ],
        'SubtitleProfiles': <Map<String, dynamic>>[
          for (final format in _textSubtitleFormats) ...<Map<String, dynamic>>[
            <String, dynamic>{'Format': format, 'Method': 'External'},
            <String, dynamic>{'Format': format, 'Method': 'Embed'},
          ],
        ],
      },
    };
  }

  List<JellyfinAudioStream> _extractAudioStreams(
    List<JellyfinMediaStream> streams,
  ) {
    final result = <JellyfinAudioStream>[];
    var orderIndex = 0;
    for (final stream in streams) {
      if (!stream.isAudio) {
        continue;
      }
      result.add(
        JellyfinAudioStream(
          index: stream.index,
          orderIndex: orderIndex++,
          language: stream.language.trim(),
          title: stream.displayTitle.trim(),
          rawTitle: stream.rawTitle.trim(),
          codec: stream.codec.trim(),
          channels: stream.channels.trim(),
          isDefault: stream.isDefault,
        ),
      );
    }
    return List<JellyfinAudioStream>.unmodifiable(result);
  }

  List<JellyfinExternalSubtitle> _extractExternalSubtitles({
    required List<JellyfinMediaStream> streams,
    required String baseUrl,
    required String itemId,
    required String mediaSourceId,
    required String accessToken,
  }) {
    final encodedMediaSourceId = Uri.encodeQueryComponent(mediaSourceId);
    final encodedToken = Uri.encodeQueryComponent(accessToken);

    final indexed = <(int, JellyfinExternalSubtitle)>[];
    var order = 0;

    for (final stream in streams) {
      if (!stream.isSubtitle || !stream.isExternal || !stream.isTextSubtitle) {
        continue;
      }

      final deliveryUrl = stream.deliveryUrl?.trim() ?? '';
      final url = deliveryUrl.isNotEmpty
          ? _resolveJellyfinUrl(
              baseUrl,
              deliveryUrl,
              accessToken: accessToken,
            )
          : '$baseUrl/Videos/$itemId/$encodedMediaSourceId'
                '/Subtitles/${stream.index}/0/Stream.${stream.normalizedSubtitleExt}'
                '?api_key=$encodedToken';

      final title = _buildSubtitleTitle(stream);
      indexed.add((
        order++,
        JellyfinExternalSubtitle(
          url: url,
          title: title,
          language: stream.language,
          codec: stream.codec,
          isDefault: stream.isDefault,
          streamIndex: stream.index,
        ),
      ));
    }

    indexed.sort((a, b) {
      final subA = a.$2;
      final subB = b.$2;

      if (subA.isDefault != subB.isDefault) {
        return subA.isDefault ? -1 : 1;
      }

      final chineseA = _isChineseSubtitle(subA);
      final chineseB = _isChineseSubtitle(subB);
      if (chineseA != chineseB) {
        return chineseA ? -1 : 1;
      }

      final codecRankA = _subtitleCodecRank(subA.codec);
      final codecRankB = _subtitleCodecRank(subB.codec);
      if (codecRankA != codecRankB) {
        return codecRankA.compareTo(codecRankB);
      }

      return a.$1.compareTo(b.$1);
    });

    return List<JellyfinExternalSubtitle>.unmodifiable(
      indexed.map((entry) => entry.$2),
    );
  }

  String _buildSubtitleTitle(JellyfinMediaStream stream) {
    final displayTitle = stream.displayTitle.trim();
    if (displayTitle.isNotEmpty) {
      return displayTitle;
    }

    final language = stream.language.trim();
    final codecUpper = stream.codec.trim().toUpperCase();
    if (language.isNotEmpty && codecUpper.isNotEmpty) {
      return '$language ($codecUpper)';
    }
    if (codecUpper.isNotEmpty) {
      return '外挂字幕 ($codecUpper)';
    }
    if (language.isNotEmpty) {
      return '$language 外挂字幕';
    }
    return '外挂字幕';
  }

  bool _isChineseSubtitle(JellyfinExternalSubtitle subtitle) {
    final combined = '${subtitle.language} ${subtitle.title}';
    for (final keyword in _chineseCjkKeywords) {
      if (combined.contains(keyword)) {
        return true;
      }
    }
    return _chineseAsciiKeywordPattern.hasMatch(combined.toLowerCase());
  }

  int _subtitleCodecRank(String codec) {
    switch (codec.trim().toLowerCase()) {
      case 'ass':
      case 'ssa':
        return 0;
      case 'srt':
      case 'subrip':
        return 1;
      case 'vtt':
      case 'webvtt':
        return 2;
      default:
        return 3;
    }
  }

  String _resolveJellyfinUrl(
    String baseUrl,
    String rawUrl, {
    required String accessToken,
  }) {
    final trimmed = rawUrl.trim();
    Uri uri;
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      uri = Uri.parse(trimmed);
    } else {
      final baseUri = Uri.parse(baseUrl);
      var basePath = baseUri.path;
      while (basePath.endsWith('/')) {
        basePath = basePath.substring(0, basePath.length - 1);
      }
      final normalizedPath = trimmed.startsWith('/') ? trimmed : '/$trimmed';
      if (basePath.isNotEmpty &&
          (normalizedPath == basePath ||
              normalizedPath.startsWith('$basePath/'))) {
        uri = Uri.parse('${baseUri.origin}$normalizedPath');
      } else {
        uri = Uri.parse('$baseUrl$normalizedPath');
      }
    }

    final hasApiKey = uri.queryParametersAll.keys.any((key) {
      final lower = key.toLowerCase();
      return lower == 'api_key' || lower == 'apikey';
    });
    if (!hasApiKey && accessToken.isNotEmpty) {
      final merged = Map<String, List<String>>.from(uri.queryParametersAll);
      merged['api_key'] = <String>[accessToken];
      uri = uri.replace(queryParameters: merged);
    }
    return uri.toString();
  }

  Future<T> _withDio<T>(
    String baseUrl,
    Future<T> Function(Dio dio) action, {
    Duration connectTimeout = const Duration(seconds: 10),
    Duration receiveTimeout = const Duration(seconds: 15),
    Duration sendTimeout = const Duration(seconds: 10),
  }) async {
    final uri = Uri.parse(baseUrl);
    final dio = Dio(
      BaseOptions(
        baseUrl: baseUrl,
        connectTimeout: connectTimeout,
        receiveTimeout: receiveTimeout,
        sendTimeout: sendTimeout,
        headers: const <String, dynamic>{'Accept': 'application/json'},
        responseType: ResponseType.json,
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () =>
          createJellyfinHttpClient(uri, connectionTimeout: connectTimeout),
    );
    try {
      return await action(dio);
    } finally {
      dio.close();
    }
  }

  Future<Map<String, dynamic>> _requestJsonMap(
    Future<Response<dynamic>> Function() send, {
    required String endpoint,
    bool isLoginRequest = false,
  }) async {
    try {
      final response = await send();
      final map = _asJsonMap(response.data);
      if (map == null) {
        throw const JellyfinException(
          'Jellyfin 服务器返回的数据格式无效',
          kind: JellyfinErrorKind.invalidResponse,
        );
      }
      return map;
    } on JellyfinException {
      rethrow;
    } on DioException catch (e) {
      throw _mapDioException(
        e,
        endpoint: endpoint,
        isLoginRequest: isLoginRequest,
      );
    } catch (e) {
      KazumiLogger().w(
        'Jellyfin: 请求 $endpoint 发生异常 | ${_safeErrorSummary(e)}',
      );
      throw JellyfinException(
        '请求 Jellyfin 服务器失败',
        kind: JellyfinErrorKind.unknown,
        cause: e,
      );
    }
  }

  Future<void> _requestNoContent(
    Future<Response<void>> Function() send, {
    required String endpoint,
  }) async {
    try {
      await send();
    } on JellyfinException {
      rethrow;
    } on DioException catch (e) {
      throw _mapDioException(e, endpoint: endpoint);
    } catch (e) {
      KazumiLogger().w(
        'Jellyfin: 请求 $endpoint 发生异常 | ${_safeErrorSummary(e)}',
      );
      throw JellyfinException(
        '请求 Jellyfin 服务器失败',
        kind: JellyfinErrorKind.unknown,
        cause: e,
      );
    }
  }

  JellyfinException _mapDioException(
    DioException error, {
    required String endpoint,
    bool isLoginRequest = false,
  }) {
    final statusCode = error.response?.statusCode;
    KazumiLogger().w(
      'Jellyfin: 请求 $endpoint 失败 '
      '(type=${error.type.name}, status=$statusCode)',
    );

    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return JellyfinException(
          '连接 Jellyfin 服务器超时，请检查网络或服务器地址',
          kind: JellyfinErrorKind.timeout,
          statusCode: statusCode,
          cause: error,
        );
      case DioExceptionType.badCertificate:
        return JellyfinException(
          'Jellyfin 服务器证书验证失败',
          kind: JellyfinErrorKind.network,
          statusCode: statusCode,
          cause: error,
        );
      case DioExceptionType.connectionError:
        return JellyfinException(
          '无法连接到 Jellyfin 服务器，请检查网络或服务器地址',
          kind: JellyfinErrorKind.network,
          statusCode: statusCode,
          cause: error,
        );
      case DioExceptionType.cancel:
        return JellyfinException(
          'Jellyfin 请求已取消',
          kind: JellyfinErrorKind.network,
          statusCode: statusCode,
          cause: error,
        );
      case DioExceptionType.badResponse:
        if (statusCode == 401) {
          return JellyfinException(
            isLoginRequest ? '用户名或密码错误' : 'Jellyfin 登录状态已失效，请重新登录',
            kind: JellyfinErrorKind.unauthorized,
            statusCode: statusCode,
            cause: error,
          );
        }
        if (statusCode == 403) {
          return JellyfinException(
            '没有权限访问该 Jellyfin 资源',
            kind: JellyfinErrorKind.forbidden,
            statusCode: statusCode,
            cause: error,
          );
        }
        if (statusCode == 404) {
          return JellyfinException(
            '请求的 Jellyfin 资源不存在',
            kind: JellyfinErrorKind.notFound,
            statusCode: statusCode,
            cause: error,
          );
        }
        if (statusCode != null && statusCode >= 500) {
          return JellyfinException(
            'Jellyfin 服务器内部错误 ($statusCode)',
            kind: JellyfinErrorKind.serverError,
            statusCode: statusCode,
            cause: error,
          );
        }
        return JellyfinException(
          'Jellyfin 请求失败 (HTTP ${statusCode ?? '未知'})',
          kind: JellyfinErrorKind.unknown,
          statusCode: statusCode,
          cause: error,
        );
      case DioExceptionType.unknown:
        final inner = error.error;
        if (inner is SocketException ||
            inner is HandshakeException ||
            inner is HttpException) {
          return JellyfinException(
            '网络异常，无法连接到 Jellyfin 服务器',
            kind: JellyfinErrorKind.network,
            statusCode: statusCode,
            cause: error,
          );
        }
        return JellyfinException(
          '连接 Jellyfin 服务器时发生未知错误',
          kind: JellyfinErrorKind.unknown,
          statusCode: statusCode,
          cause: error,
        );
    }
  }

  String _requireBaseUrl(JellyfinConfig config) {
    final baseUrl = normalizeJellyfinBaseUrl(config.effectiveServerUrl);
    if (baseUrl == null) {
      throw const JellyfinException(
        'Jellyfin 服务器地址格式无效，请重新检查配置',
        kind: JellyfinErrorKind.invalidUrl,
      );
    }
    return baseUrl;
  }

  static String _platformDeviceName() {
    if (Platform.isAndroid) return 'Android';
    if (Platform.isIOS) return 'iOS';
    if (Platform.isWindows) return 'Windows';
    if (Platform.isMacOS) return 'macOS';
    if (Platform.isLinux) return 'Linux';
    return 'Kazumi';
  }

  static String _sanitizeHeaderValue(String value) {
    return value.replaceAll('"', '').replaceAll(RegExp(r'[\r\n]+'), '').trim();
  }

  static String _generateRandomHex(int byteLength) {
    final random = Random.secure();
    final buffer = StringBuffer();
    for (var i = 0; i < byteLength; i++) {
      buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  static Map<String, dynamic>? _asJsonMap(Object? raw) {
    if (raw is Map<String, dynamic>) {
      return raw;
    }
    if (raw is Map) {
      return raw.map((key, value) => MapEntry(key.toString(), value));
    }
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          return decoded;
        }
        if (decoded is Map) {
          return decoded.map((key, value) => MapEntry(key.toString(), value));
        }
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  static List<T> _parseItemsList<T>(
    Object? raw,
    T Function(Map<String, dynamic> json) parser,
  ) {
    if (raw is! List) {
      return List<T>.unmodifiable(const <Never>[]);
    }
    final result = <T>[];
    for (final entry in raw) {
      final map = _asJsonMap(entry);
      if (map != null) {
        result.add(parser(map));
      }
    }
    return List<T>.unmodifiable(result);
  }

  static String _readString(Object? value, [String fallback = '']) {
    if (value is String) {
      return value;
    }
    if (value is num || value is bool) {
      return value.toString();
    }
    return fallback;
  }

  static String _safeErrorSummary(Object error) {
    if (error is JellyfinException) {
      return '${error.kind.name}(status=${error.statusCode}): ${error.message}';
    }
    if (error is DioException) {
      return 'DioException(${error.type.name}, '
          'status=${error.response?.statusCode})';
    }
    return error.runtimeType.toString();
  }
}
