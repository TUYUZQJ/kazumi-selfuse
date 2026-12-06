import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:kazumi/modules/manga_server/manga_server_models.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/manga_server/kavita_client.dart';
import 'package:kazumi/services/manga_server/komga_client.dart';
import 'package:kazumi/services/manga_server/manga_server_exception.dart';
import 'package:kazumi/services/manga_server/manga_server_network_utils.dart';
import 'package:kazumi/services/manga_server/manga_server_probe.dart';
import 'package:kazumi/services/network/network_connectivity_monitor.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/async_serial_queue.dart';

/// Central coordinator for multiple self-hosted manga servers (Komga & Kavita).
///
/// Responsibilities:
/// - Persists server profiles in `SettingsKeys.mangaServers` and sensitive
///   credentials in `SettingsKeys.mangaServerCredentials` (protected by
///   `BackupSchema.sensitiveSettingKeys`).
/// - Listens to Hive changes so backup restore automatically refreshes state.
/// - Manages per-server multi-address concurrent probing & automatic failover.
/// - Handles Komga Basic / `X-API-Key` auth and Kavita API Key -> JWT Bearer
///   token exchange + 401 auto-refresh.
/// - Persists local remote-reading progress and syncs upstream to Komga/Kavita.
class MangaServerService extends ChangeNotifier {
  MangaServerService({
    MangaServerEndpointProber? prober,
    KomgaClient? komgaClient,
    KavitaClient? kavitaClient,
    DateTime Function()? nowProvider,
    ServiceHostRegistry? hostRegistry,
    NetworkConnectivityMonitor? connectivityMonitor,
  })  : _prober = prober ?? MangaServerEndpointProber(),
        _komga = komgaClient ?? const KomgaClient(),
        _kavita = kavitaClient ?? const KavitaClient(),
        _nowProvider = nowProvider ?? DateTime.now,
        _hostRegistry = hostRegistry ?? ServiceHostRegistry.instance,
        _connectivityMonitor = connectivityMonitor ??
            (hostRegistry == null ? NetworkConnectivityMonitor.instance : null) {
    _watchSubscription = GStorage.tryWatchSettings(const <SettingKey<Object?>>[
      SettingsKeys.mangaServers,
      SettingsKeys.mangaServerCredentials,
      SettingsKeys.mangaServerProgressMap,
    ]).listen((_) {
      if (!_disposed && !_internalWriteInProgress) {
        notifyListeners();
      }
    });
    _hostRegistry.addListener(_onServiceHostsChanged);
    _unregisterConnectivityHook =
        _connectivityMonitor?.registerInvalidationHook(invalidateProbeCache);
  }

  static const Duration _jwtRefreshSkew = Duration(seconds: 60);

  final MangaServerEndpointProber _prober;
  final KomgaClient _komga;
  final KavitaClient _kavita;
  final DateTime Function() _nowProvider;
  final ServiceHostRegistry _hostRegistry;
  final NetworkConnectivityMonitor? _connectivityMonitor;
  final AsyncSerialQueue _storageWrites = AsyncSerialQueue();
  final AsyncSerialQueue _progressSyncQueue = AsyncSerialQueue();

  final Map<String, Map<String, MangaServerEndpointProbeResult>>
      _probeResultsByServer =
      <String, Map<String, MangaServerEndpointProbeResult>>{};

  /// Incremented whenever remote reading progress changes, allowing open
  /// series/library views to silently refresh progress indicators.
  final ValueNotifier<int> progressRevision = ValueNotifier<int>(0);

  StreamSubscription<void>? _watchSubscription;
  VoidCallback? _unregisterConnectivityHook;
  int _invalidationGeneration = 0;
  final Map<String, int> _probedGenerationByServer = <String, int>{};
  bool _internalWriteInProgress = false;
  bool _disposed = false;

  /// 当前关联的统一服务主机注册表。
  ServiceHostRegistry get hostRegistry => _hostRegistry;

  void _onServiceHostsChanged() {
    invalidateProbeCache();
  }

  /// 清除所有漫画服务器的内存探测结果，并标记各服务器下次探测按局域网优先重新评估。
  void invalidateProbeCache() {
    _probeResultsByServer.clear();
    _invalidationGeneration++;
    _probedGenerationByServer.clear();
    _notifySafe();
  }

  /// 将服务器自有候选地址与共享服务主机派生地址合并、去重并按局域网优先排序。
  ///
  /// 若当前未启用共享服务主机或无法从 [customUrls] 提取有效端口/路径模板，
  /// 则完全原样返回规范化后的 [customUrls]（保持向后兼容）。
  List<String> resolveCandidateUrls(Iterable<String> customUrls) {
    final normalizedCustom = normalizeMangaServerUrls(
      customUrls,
      keepInvalid: true,
    );
    final enabledHosts = _hostRegistry.enabledHosts;
    if (enabledHosts.isEmpty) {
      return normalizedCustom;
    }
    final spec = ServiceEndpointSpec.extractFromUrls(
      normalizedCustom,
      exclude: (url) => normalizeMangaServerBaseUrl(url) == null,
    );
    if (spec == null) {
      return normalizedCustom;
    }
    return mergeServiceCandidateUrls(
      customUrls: normalizedCustom,
      hosts: enabledHosts,
      spec: spec,
      normalizeUrl: normalizeMangaServerBaseUrl,
    );
  }

  /// 依据当前启用的共享服务主机与 [customUrls] 模板，返回额外派生的候选地址
  /// （已去除与 [customUrls] 重复的地址），供编辑页预览与运行态展示。
  List<String> deriveServerUrlsFromHosts(Iterable<String> customUrls) {
    final enabledHosts = _hostRegistry.enabledHosts;
    if (enabledHosts.isEmpty) {
      return const <String>[];
    }
    final validCustom = normalizeMangaServerUrls(
      customUrls,
      keepInvalid: false,
    );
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
      if (raw == null) continue;
      final normalized = normalizeMangaServerBaseUrl(raw);
      if (normalized == null || normalized.isEmpty) continue;
      if (customSet.contains(normalized)) continue;
      if (seen.add(normalized)) {
        derived.add(normalized);
      }
    }
    return List<String>.unmodifiable(derived);
  }

  MangaServerProfile _attachResolvedCandidates(MangaServerProfile profile) {
    if (_hostRegistry.enabledHosts.isEmpty) {
      return profile;
    }
    final resolved = resolveCandidateUrls(profile.candidateServerUrls);
    return profile.copyWith(resolvedCandidateUrls: resolved);
  }

  @override
  void dispose() {
    _disposed = true;
    _hostRegistry.removeListener(_onServiceHostsChanged);
    _unregisterConnectivityHook?.call();
    _unregisterConnectivityHook = null;
    unawaited(_watchSubscription?.cancel());
    _watchSubscription = null;
    progressRevision.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Server profile & credential CRUD (Hive-backed)
  // ---------------------------------------------------------------------------

  List<MangaServerProfile> loadProfiles() {
    final raw = GStorage.tryGetSetting(SettingsKeys.mangaServers).trim();
    if (raw.isEmpty) return const <MangaServerProfile>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <MangaServerProfile>[];
      final seen = <String>{};
      final result = <MangaServerProfile>[];
      for (final item in decoded) {
        final profile = MangaServerProfile.fromJson(item);
        if (profile != null && seen.add(profile.id)) {
          result.add(_attachResolvedCandidates(profile));
        }
      }
      return List<MangaServerProfile>.unmodifiable(result);
    } catch (e) {
      KazumiLogger().w('MangaServerService: failed to decode profiles', error: e);
      return const <MangaServerProfile>[];
    }
  }

  Map<String, MangaServerCredentials> loadAllCredentials() {
    final raw =
        GStorage.tryGetSetting(SettingsKeys.mangaServerCredentials).trim();
    if (raw.isEmpty) return const <String, MangaServerCredentials>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const <String, MangaServerCredentials>{};
      final result = <String, MangaServerCredentials>{};
      decoded.forEach((Object? key, Object? value) {
        if (key is String && key.trim().isNotEmpty) {
          result[key.trim()] = MangaServerCredentials.fromJson(value);
        }
      });
      return Map<String, MangaServerCredentials>.unmodifiable(result);
    } catch (e) {
      KazumiLogger().w(
        'MangaServerService: failed to decode credentials',
        error: e,
      );
      return const <String, MangaServerCredentials>{};
    }
  }

  bool get hasServers => loadProfiles().isNotEmpty;

  MangaServerProfile? getProfileById(String serverId) {
    final trimmed = serverId.trim();
    if (trimmed.isEmpty) return null;
    for (final profile in loadProfiles()) {
      if (profile.id == trimmed) return profile;
    }
    return null;
  }

  MangaServerCredentials getCredentials(String serverId) {
    return loadAllCredentials()[serverId.trim()] ??
        const MangaServerCredentials();
  }

  MangaServerConfig? getConfig(String serverId) {
    final profile = getProfileById(serverId);
    if (profile == null) return null;
    return MangaServerConfig(
      profile: profile,
      credentials: getCredentials(profile.id),
      derivedServerUrls: deriveServerUrlsFromHosts(profile.candidateServerUrls),
    );
  }

  Map<String, MangaServerEndpointProbeResult> lastProbeResultsFor(
    String serverId,
  ) {
    return _probeResultsByServer[serverId] ??
        const <String, MangaServerEndpointProbeResult>{};
  }

  String generateServerId() {
    final random = Random.secure();
    final hex = List<String>.generate(
      12,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    return 'ms_$hex';
  }

  Future<MangaServerProfile> saveServer({
    String? id,
    required MangaServerType type,
    required String name,
    required List<String> serverUrls,
    required MangaServerAuthMode authMode,
    required MangaServerCredentials credentials,
    required bool allowInsecureTls,
    String? activeServerUrl,
    String? serverVersion,
    String? accountLabel,
    String? serverFingerprint,
    List<String>? confirmedDerivedUrls,
  }) async {
    final normalizedUrls = normalizeMangaServerUrls(
      serverUrls,
      keepInvalid: true,
    );
    final serverId = (id != null && id.trim().isNotEmpty)
        ? id.trim()
        : generateServerId();
    final existingProfile = getProfileById(serverId);
    final existingCreds = getCredentials(serverId);

    final resolvedName = name.trim().isNotEmpty
        ? name.trim()
        : (existingProfile?.name ?? type.displayName);
    final existingCustomSet =
        (existingProfile?.candidateServerUrls ?? const <String>[])
            .map((u) => normalizeMangaServerBaseUrl(u) ?? u.trim())
            .toSet();
    final hasCustomOverlap = existingCustomSet.isNotEmpty &&
        normalizedUrls.any(
          (u) => existingCustomSet.contains(
            normalizeMangaServerBaseUrl(u) ?? u.trim(),
          ),
        );
    final resolvedFingerprint = serverFingerprint ??
        (hasCustomOverlap ? (existingProfile?.serverFingerprint ?? '') : '');
    final resolvedConfirmedDerived = normalizeMangaServerUrls(
      confirmedDerivedUrls ??
          (hasCustomOverlap
              ? (existingProfile?.confirmedDerivedUrls ?? const <String>[])
              : const <String>[]),
      keepInvalid: false,
    );
    final nextActive = _resolveValidActiveUrl(
      preferred: activeServerUrl ?? existingProfile?.activeServerUrl ?? '',
      candidates: normalizedUrls,
      serverFingerprint: resolvedFingerprint.trim(),
      confirmedDerivedUrls: resolvedConfirmedDerived,
    );

    // Clear stale Kavita JWT if URLs or API Key changed.
    var nextCreds = credentials;
    if (type == MangaServerType.kavita) {
      final keyChanged =
          credentials.apiKey.trim() != existingCreds.apiKey.trim();
      final urlsChanged = !_sameNormalizedSet(
        existingProfile?.candidateServerUrls ?? const <String>[],
        normalizedUrls,
      );
      if ((keyChanged || urlsChanged) &&
          credentials.jwtToken == existingCreds.jwtToken) {
        nextCreds = credentials.copyWith(jwtToken: '', jwtObtainedAtMs: 0);
      }
    }

    final profile = MangaServerProfile(
      id: serverId,
      type: type,
      name: resolvedName,
      serverUrls: normalizedUrls,
      activeServerUrl: nextActive,
      authMode: authMode,
      allowInsecureTls: allowInsecureTls,
      serverVersion: serverVersion ?? existingProfile?.serverVersion ?? '',
      accountLabel: accountLabel ?? existingProfile?.accountLabel ?? '',
      serverFingerprint: resolvedFingerprint.trim(),
      confirmedDerivedUrls: resolvedConfirmedDerived,
    );

    await _storageWrites.run(() async {
      final profiles = List<MangaServerProfile>.of(loadProfiles());
      final idx = profiles.indexWhere((p) => p.id == serverId);
      if (idx >= 0) {
        profiles[idx] = profile;
      } else {
        profiles.add(profile);
      }

      final credsMap = Map<String, MangaServerCredentials>.of(
        loadAllCredentials(),
      );
      if (nextCreds.isEmpty) {
        credsMap.remove(serverId);
      } else {
        credsMap[serverId] = nextCreds;
      }

      await _persistProfilesAndCredentials(profiles, credsMap);
    });

    if (_probeResultsByServer.containsKey(serverId)) {
      final validSet = resolveCandidateUrls(normalizedUrls).toSet();
      _probeResultsByServer[serverId] =
          Map<String, MangaServerEndpointProbeResult>.unmodifiable(
        <String, MangaServerEndpointProbeResult>{
          for (final entry in _probeResultsByServer[serverId]!.entries)
            if (validSet.contains(entry.key)) entry.key: entry.value,
        },
      );
    }

    _notifySafe();
    return _attachResolvedCandidates(profile);
  }

  Future<void> deleteServer(String serverId) async {
    final trimmed = serverId.trim();
    if (trimmed.isEmpty) return;
    await _storageWrites.run(() async {
      final profiles = loadProfiles()
          .where((p) => p.id != trimmed)
          .toList(growable: false);
      final credsMap = Map<String, MangaServerCredentials>.of(
        loadAllCredentials(),
      )..remove(trimmed);
      await _persistProfilesAndCredentials(profiles, credsMap);
    });
    _probeResultsByServer.remove(trimmed);
    _probedGenerationByServer.remove(trimmed);
    _notifySafe();
  }

  // ---------------------------------------------------------------------------
  // Probing & Connection Testing
  // ---------------------------------------------------------------------------

  /// 用户显式确认信任某条共享主机派生地址（用于无公开实例指纹时的 Komga/Kavita 降级确认）。
  Future<MangaServerProfile?> confirmDerivedServerUrl(
    String serverId,
    String rawUrl,
  ) async {
    final normalized = normalizeMangaServerBaseUrl(rawUrl);
    if (normalized == null) return null;
    MangaServerProfile? updated;
    await _storageWrites.run(() async {
      final profiles = List<MangaServerProfile>.of(loadProfiles());
      final idx = profiles.indexWhere((p) => p.id == serverId.trim());
      if (idx < 0) return;
      final existing = profiles[idx];
      final nextConfirmed = normalizeMangaServerUrls(
        <String>[...existing.confirmedDerivedUrls, normalized],
        keepInvalid: false,
      );
      updated = existing.copyWith(confirmedDerivedUrls: nextConfirmed);
      profiles[idx] = updated!;
      await _persistProfilesAndCredentials(profiles, loadAllCredentials());
    });
    if (updated != null) {
      _notifySafe();
      return _attachResolvedCandidates(updated!);
    }
    return null;
  }

  /// 撤销对某条派生地址的显式信任确认。
  Future<MangaServerProfile?> revokeDerivedServerUrl(
    String serverId,
    String rawUrl,
  ) async {
    final normalized = normalizeMangaServerBaseUrl(rawUrl) ?? rawUrl.trim();
    if (normalized.isEmpty) return null;
    MangaServerProfile? updated;
    await _storageWrites.run(() async {
      final profiles = List<MangaServerProfile>.of(loadProfiles());
      final idx = profiles.indexWhere((p) => p.id == serverId.trim());
      if (idx < 0) return;
      final existing = profiles[idx];
      final nextConfirmed = existing.confirmedDerivedUrls
          .where((u) => (normalizeMangaServerBaseUrl(u) ?? u.trim()) != normalized)
          .toList(growable: false);
      final nextActive =
          (normalizeMangaServerBaseUrl(existing.activeServerUrl) ??
                      existing.activeServerUrl.trim()) ==
                  normalized
              ? existing.primaryServerUrl
              : existing.activeServerUrl;
      updated = existing.copyWith(
        confirmedDerivedUrls: nextConfirmed,
        activeServerUrl: nextActive,
      );
      profiles[idx] = updated!;
      await _persistProfilesAndCredentials(profiles, loadAllCredentials());
    });
    if (updated != null) {
      _notifySafe();
      return _attachResolvedCandidates(updated!);
    }
    return null;
  }

  Future<MangaServerProbeReport> probeUrls(
    Iterable<String> rawUrls, {
    required MangaServerType serverType,
    bool allowInsecureTls = false,
    String? serverId,
    bool waitForAll = true,
  }) async {
    final existing = serverId != null ? getProfileById(serverId) : null;
    final normalizedRawCustom = normalizeMangaServerUrls(rawUrls);
    final existingCustomSet =
        (existing?.candidateServerUrls ?? const <String>[])
            .map((u) => normalizeMangaServerBaseUrl(u) ?? u.trim())
            .toSet();
    final hasCustomOverlap = existingCustomSet.isNotEmpty &&
        normalizedRawCustom.any(existingCustomSet.contains);
    final candidates = resolveCandidateUrls(rawUrls);
    final derivedUrls = deriveServerUrlsFromHosts(rawUrls).toSet();
    final report = await _prober.probeCandidates(
      candidates,
      serverType: serverType,
      allowInsecureTls: allowInsecureTls,
      useCacheFirst: false,
      waitForAll: waitForAll,
      hostRegistry: _hostRegistry,
      expectedFingerprint: hasCustomOverlap ? existing?.serverFingerprint : '',
      derivedUrls: derivedUrls,
      confirmedDerivedUrls: hasCustomOverlap
          ? (existing?.confirmedDerivedUrls ?? const <String>[]).toSet()
          : const <String>{},
      allowUserEnteredIdentityOverride: true,
    );
    if (serverId != null && serverId.trim().isNotEmpty) {
      _probeResultsByServer[serverId.trim()] =
          Map<String, MangaServerEndpointProbeResult>.unmodifiable(
        <String, MangaServerEndpointProbeResult>{
          for (final result in report.results) result.url: result,
        },
      );
      _notifySafe();
    }
    return report;
  }

  Future<MangaServerProbeReport> probeAndSelectServer(
    String serverId, {
    bool preferCached = true,
    bool waitForAll = false,
  }) async {
    final config = _requireConfig(serverId);
    final candidates = resolveCandidateUrls(config.profile.candidateServerUrls);
    if (candidates.isEmpty) {
      throw MangaServerException(
        '尚未配置有效的 ${config.type.displayName} 服务器地址',
        kind: MangaServerErrorKind.unconfigured,
      );
    }

    final probeGeneration = _invalidationGeneration;
    final forceFresh = probeGeneration > 0 &&
        _probedGenerationByServer[serverId] != probeGeneration;
    final useCache = preferCached && !forceFresh;
    final preferLanOverRemoteCache =
        forceFresh || _hostRegistry.enabledHosts.isNotEmpty;
    final derivedUrls = deriveServerUrlsFromHosts(
      config.profile.candidateServerUrls,
    ).toSet();

    final report = await _prober.probeCandidates(
      candidates,
      serverType: config.type,
      allowInsecureTls: config.allowInsecureTls,
      preferredCachedUrl: config.profile.activeServerUrl,
      useCacheFirst: useCache,
      preferLanOverRemoteCache: preferLanOverRemoteCache,
      waitForAll: waitForAll,
      hostRegistry: _hostRegistry,
      expectedFingerprint: config.profile.serverFingerprint,
      derivedUrls: derivedUrls,
      confirmedDerivedUrls: config.profile.confirmedDerivedUrls.toSet(),
    );

    final isStale = probeGeneration != _invalidationGeneration;
    if (!isStale) {
      if (report.usedCachedUrl) {
        final merged = Map<String, MangaServerEndpointProbeResult>.of(
          _probeResultsByServer[serverId] ??
              const <String, MangaServerEndpointProbeResult>{},
        );
        for (final result in report.results) {
          merged[result.url] = result;
        }
        _probeResultsByServer[serverId] =
            Map<String, MangaServerEndpointProbeResult>.unmodifiable(merged);
      } else {
        _probeResultsByServer[serverId] =
            Map<String, MangaServerEndpointProbeResult>.unmodifiable(
              <String, MangaServerEndpointProbeResult>{
                for (final result in report.results) result.url: result,
              },
            );
      }
    }

    final selected = report.selectedUrl;
    if (selected == null || selected.isEmpty) {
      if (!isStale) {
        _notifySafe();
      }
      throw MangaServerException(
        report.formatFailureMessage(
          serverType: config.type,
          allowInsecureTls: config.allowInsecureTls,
        ),
        kind: report.toErrorKind(),
      );
    }

    if (isStale) {
      return report;
    }

    _probedGenerationByServer[serverId] = probeGeneration;

    if (selected != config.profile.activeServerUrl) {
      await _updateActiveUrl(serverId, selected);
      KazumiLogger().i(
        'MangaServer(${config.profile.displayName}): 切换当前生效地址 -> $selected',
      );
    }

    // 首次配置命中用户手填地址且返回了稳定实例指纹时，记住该指纹供后续派生地址校验。
    final selectedFp = report.resultFor(selected)?.serverFingerprint?.trim() ?? '';
    if (config.profile.serverFingerprint.trim().isEmpty &&
        selectedFp.isNotEmpty &&
        !derivedUrls.contains(selected)) {
      await _updateServerFingerprint(serverId, selectedFp);
      KazumiLogger().i(
        'MangaServer(${config.profile.displayName}): 绑定实例指纹 $selectedFp',
      );
    }

    _notifySafe();
    return report;
  }

  /// Probes all candidate URLs, authenticates against the highest-priority
  /// reachable address, and saves the server profile & credentials upon success.
  Future<({MangaServerProfile profile, MangaServerConnectionResult result})>
      testAndSaveServer({
    String? id,
    required MangaServerType type,
    required String name,
    required List<String> serverUrls,
    required MangaServerAuthMode authMode,
    required MangaServerCredentials credentials,
    required bool allowInsecureTls,
  }) async {
    final candidates = _validateCandidateUrls(serverUrls);
    final probeCandidates = resolveCandidateUrls(candidates);
    final effectiveAuthMode =
        type == MangaServerType.kavita ? MangaServerAuthMode.apiKey : authMode;

    if (!credentials.hasValidInputFor(type, effectiveAuthMode)) {
      if (type == MangaServerType.kavita ||
          effectiveAuthMode == MangaServerAuthMode.apiKey) {
        throw MangaServerException(
          '请输入有效的 ${type.displayName} API Key',
          kind: MangaServerErrorKind.unauthorized,
        );
      }
      throw const MangaServerException(
        '请输入 Komga 用户名与密码',
        kind: MangaServerErrorKind.unauthorized,
      );
    }

    final existingProfile = id != null ? getProfileById(id) : null;
    final existingCustomSet =
        (existingProfile?.candidateServerUrls ?? const <String>[])
            .map((u) => normalizeMangaServerBaseUrl(u) ?? u.trim())
            .toSet();
    final hasCustomOverlap = existingCustomSet.isNotEmpty &&
        candidates.any(existingCustomSet.contains);
    final derivedUrls = deriveServerUrlsFromHosts(candidates).toSet();

    final probeGeneration = _invalidationGeneration;
    final probeReport = await _prober.probeCandidates(
      probeCandidates,
      serverType: type,
      allowInsecureTls: allowInsecureTls,
      useCacheFirst: false,
      waitForAll: true,
      hostRegistry: _hostRegistry,
      expectedFingerprint:
          hasCustomOverlap ? existingProfile?.serverFingerprint : '',
      derivedUrls: derivedUrls,
      confirmedDerivedUrls: hasCustomOverlap
          ? (existingProfile?.confirmedDerivedUrls ?? const <String>[]).toSet()
          : const <String>{},
      allowUserEnteredIdentityOverride: true,
    );

    final activeUrl = probeReport.selectedUrl;
    if (activeUrl == null || activeUrl.isEmpty) {
      if (id != null && id.trim().isNotEmpty) {
        _probeResultsByServer[id.trim()] =
            Map<String, MangaServerEndpointProbeResult>.unmodifiable(
          <String, MangaServerEndpointProbeResult>{
            for (final r in probeReport.results) r.url: r,
          },
        );
        _notifySafe();
      }
      throw MangaServerException(
        probeReport.formatFailureMessage(
          serverType: type,
          allowInsecureTls: allowInsecureTls,
        ),
        kind: probeReport.toErrorKind(),
      );
    }

    final MangaServerConnectionResult connectionResult;
    var credsToSave = credentials;
    if (type == MangaServerType.komga) {
      connectionResult = await _komga.verifyConnection(
        baseUrl: activeUrl,
        authMode: effectiveAuthMode,
        credentials: credentials,
        allowInsecureTls: allowInsecureTls,
      );
    } else {
      final session = await _kavita.authenticate(
        baseUrl: activeUrl,
        apiKey: credentials.apiKey,
        allowInsecureTls: allowInsecureTls,
      );
      final libs = await _kavita.fetchLibraries(
        serverId: id ?? '',
        baseUrl: activeUrl,
        jwtToken: session.token,
        allowInsecureTls: allowInsecureTls,
      );
      credsToSave = credentials.copyWith(
        jwtToken: session.token,
        jwtObtainedAtMs: _nowProvider().millisecondsSinceEpoch,
      );
      connectionResult = MangaServerConnectionResult(
        serverType: MangaServerType.kavita,
        activeServerUrl: activeUrl,
        accountLabel:
            session.username.isNotEmpty ? session.username : 'API Key',
        serverVersion: session.kavitaVersion,
        jwtToken: session.token,
        libraryCount: libs.length,
      );
    }

    final selectedFingerprint =
        probeReport.resultFor(activeUrl)?.serverFingerprint?.trim() ?? '';
    final activeIsDerived = derivedUrls.contains(activeUrl);
    final savedProfile = await saveServer(
      id: id,
      type: type,
      name: name,
      serverUrls: candidates,
      authMode: effectiveAuthMode,
      credentials: credsToSave,
      allowInsecureTls: allowInsecureTls,
      activeServerUrl: activeUrl,
      serverVersion: connectionResult.serverVersion,
      accountLabel: connectionResult.accountLabel,
      // 若手填地址换机后不再暴露旧指纹，显式覆盖为空而非沿用旧机器指纹。
      serverFingerprint: activeIsDerived
          ? (selectedFingerprint.isNotEmpty ? selectedFingerprint : null)
          : selectedFingerprint,
    );

    _probedGenerationByServer[savedProfile.id] = probeGeneration;
    _probeResultsByServer[savedProfile.id] =
        Map<String, MangaServerEndpointProbeResult>.unmodifiable(
      <String, MangaServerEndpointProbeResult>{
        for (final r in probeReport.results) r.url: r,
      },
    );
    _notifySafe();
    return (profile: savedProfile, result: connectionResult);
  }

  // ---------------------------------------------------------------------------
  // Authentication & Failover Execution
  // ---------------------------------------------------------------------------

  Future<MangaServerConfig> ensureKavitaJwt(
    String serverId, {
    bool forceRefresh = false,
  }) async {
    final config = _requireConfig(serverId);
    if (config.type != MangaServerType.kavita) {
      return config;
    }
    final baseUrl = _requireBaseUrl(config);
    final existingJwt = config.credentials.jwtToken.trim();
    if (!forceRefresh && existingJwt.isNotEmpty && !_isJwtExpired(existingJwt)) {
      return config;
    }

    final session = await _kavita.authenticate(
      baseUrl: baseUrl,
      apiKey: config.credentials.apiKey,
      allowInsecureTls: config.allowInsecureTls,
    );
    final updatedCreds = config.credentials.copyWith(
      jwtToken: session.token,
      jwtObtainedAtMs: _nowProvider().millisecondsSinceEpoch,
    );
    await _storageWrites.run(() async {
      final profiles = loadProfiles();
      final credsMap = Map<String, MangaServerCredentials>.of(
        loadAllCredentials(),
      );
      credsMap[serverId] = updatedCreds;
      await _persistProfilesAndCredentials(profiles, credsMap);
    });
    return _requireConfig(serverId);
  }

  bool _isJwtExpired(String jwt) {
    final expiryMs = tryDecodeJwtExpiryMs(jwt);
    if (expiryMs == null) return false;
    final nowMs = _nowProvider().millisecondsSinceEpoch;
    return nowMs + _jwtRefreshSkew.inMilliseconds >= expiryMs;
  }

  Future<T> _runWithAuthAndFailover<T>(
    String serverId,
    Future<T> Function(MangaServerConfig config, String baseUrl) action, {
    bool allowFailover = true,
  }) async {
    Future<T> executeOnce() async {
      var config = _requireConfig(serverId);
      if (config.type == MangaServerType.kavita) {
        config = await ensureKavitaJwt(serverId);
      }
      final baseUrl = _requireBaseUrl(config);
      try {
        return await action(config, baseUrl);
      } on MangaServerException catch (e) {
        if (e.kind == MangaServerErrorKind.unauthorized &&
            config.type == MangaServerType.kavita) {
          KazumiLogger().w('Kavita: JWT 已过期，正在使用 API Key 重新换取令牌');
          final refreshed = await ensureKavitaJwt(serverId, forceRefresh: true);
          return action(refreshed, _requireBaseUrl(refreshed));
        }
        rethrow;
      }
    }

    try {
      return await executeOnce();
    } on MangaServerException catch (e) {
      if (!allowFailover || !e.isConnectivityError) {
        rethrow;
      }
      final config = getConfig(serverId);
      final effectiveCandidates = config == null
          ? const <String>[]
          : resolveCandidateUrls(config.profile.candidateServerUrls);
      if (config == null || effectiveCandidates.length <= 1) {
        rethrow;
      }
      KazumiLogger().w(
        'MangaServer(${config.profile.displayName}): 当前地址不可用，正在探测其他候选地址',
      );
      await probeAndSelectServer(
        serverId,
        preferCached: false,
        waitForAll: false,
      );
      return executeOnce();
    }
  }

  // ---------------------------------------------------------------------------
  // Catalog & Reading Operations
  // ---------------------------------------------------------------------------

  Future<List<MangaServerLibrary>> fetchLibraries(
    String serverId, {
    bool probeFirst = true,
  }) async {
    if (probeFirst) {
      await probeAndSelectServer(
        serverId,
        preferCached: true,
        waitForAll: false,
      );
    }
    return _runWithAuthAndFailover(
      serverId,
      (config, baseUrl) {
        if (config.type == MangaServerType.komga) {
          return _komga.fetchLibraries(
            serverId: config.id,
            baseUrl: baseUrl,
            authMode: config.authMode,
            credentials: config.credentials,
            allowInsecureTls: config.allowInsecureTls,
          );
        }
        return _kavita.fetchLibraries(
          serverId: config.id,
          baseUrl: baseUrl,
          jwtToken: config.credentials.jwtToken,
          allowInsecureTls: config.allowInsecureTls,
        );
      },
      allowFailover: !probeFirst,
    );
  }

  Future<MangaServerSeriesPage> fetchSeries(
    String serverId, {
    String? libraryId,
    String? searchQuery,
    MangaServerSortOrder sortOrder = MangaServerSortOrder.recentlyUpdated,
    int page = 0,
    int size = 40,
  }) {
    return _runWithAuthAndFailover(serverId, (config, baseUrl) {
      if (config.type == MangaServerType.komga) {
        return _komga.fetchSeries(
          serverId: config.id,
          baseUrl: baseUrl,
          authMode: config.authMode,
          credentials: config.credentials,
          allowInsecureTls: config.allowInsecureTls,
          libraryId: libraryId,
          searchQuery: searchQuery,
          sortOrder: sortOrder,
          page: page,
          size: size,
        );
      }
      return _kavita.fetchSeries(
        serverId: config.id,
        baseUrl: baseUrl,
        jwtToken: config.credentials.jwtToken,
        allowInsecureTls: config.allowInsecureTls,
        libraryId: libraryId,
        searchQuery: searchQuery,
        sortOrder: sortOrder,
        page: page,
        size: size,
      );
    });
  }

  Future<List<MangaServerChapter>> fetchSeriesChapters(
    String serverId,
    MangaServerSeries series,
  ) {
    return _runWithAuthAndFailover(serverId, (config, baseUrl) {
      if (config.type == MangaServerType.komga) {
        return _komga.fetchSeriesBooks(
          serverId: config.id,
          baseUrl: baseUrl,
          authMode: config.authMode,
          credentials: config.credentials,
          allowInsecureTls: config.allowInsecureTls,
          seriesId: series.id,
          libraryId: series.libraryId,
        );
      }
      return _kavita.fetchSeriesChapters(
        serverId: config.id,
        baseUrl: baseUrl,
        jwtToken: config.credentials.jwtToken,
        allowInsecureTls: config.allowInsecureTls,
        seriesId: series.id,
        libraryId: series.libraryId,
      );
    });
  }

  /// Fetches the full page list for [chapter]:
  /// - Komga: calls `GET /api/v1/books/{id}/pages` (and refreshes `readProgress`
  ///   best-effort via `GET /api/v1/books/{id}`).
  /// - Kavita: builds `0..pages-1` page list (querying `/api/Series/chapter`
  ///   if `pagesCount <= 0`).
  Future<({List<MangaServerPage> pages, MangaServerChapter latestChapter})>
      fetchChapterPages(
    String serverId,
    MangaServerChapter chapter,
  ) {
    return _runWithAuthAndFailover(serverId, (config, baseUrl) async {
      if (config.type == MangaServerType.komga) {
        final pages = await _komga.fetchBookPages(
          baseUrl: baseUrl,
          authMode: config.authMode,
          credentials: config.credentials,
          allowInsecureTls: config.allowInsecureTls,
          bookId: chapter.id,
        );
        var latestChapter = chapter.copyWith(pagesCount: pages.length);
        try {
          final fresh = await _komga.fetchBookDetails(
            serverId: config.id,
            baseUrl: baseUrl,
            authMode: config.authMode,
            credentials: config.credentials,
            allowInsecureTls: config.allowInsecureTls,
            bookId: chapter.id,
            seriesId: chapter.seriesId,
            libraryId: chapter.libraryId,
          );
          if (fresh != null) {
            latestChapter = fresh.copyWith(pagesCount: pages.length);
          }
        } catch (e) {
          KazumiLogger().w(
            'Komga: 获取书籍最新进度失败，将使用缓存进度',
            error: e,
          );
        }
        return (pages: pages, latestChapter: latestChapter);
      }

      var count = chapter.pagesCount;
      if (count <= 0) {
        count = await _kavita.fetchChapterPageCount(
          baseUrl: baseUrl,
          jwtToken: config.credentials.jwtToken,
          allowInsecureTls: config.allowInsecureTls,
          chapterId: chapter.id,
        );
      }
      final pages = KavitaClient.buildPagesForChapter(
        baseUrl: baseUrl,
        chapterId: chapter.id,
        pagesCount: count,
        apiKey: config.credentials.apiKey,
      );
      return (
        pages: pages,
        latestChapter: chapter.copyWith(pagesCount: pages.length),
      );
    });
  }

  /// Builds optimistic page descriptors for sibling chapters in a multi-chapter
  /// reading session without issuing N extra network calls upfront.
  List<MangaServerPage> buildSiblingChapterPages(
    String serverId,
    MangaServerChapter chapter,
  ) {
    final config = getConfig(serverId);
    if (config == null || chapter.pagesCount <= 0) {
      return const <MangaServerPage>[];
    }
    final baseUrl = normalizeMangaServerBaseUrl(config.effectiveServerUrl);
    if (baseUrl == null) return const <MangaServerPage>[];

    if (config.type == MangaServerType.komga) {
      return List<MangaServerPage>.unmodifiable(
        List<MangaServerPage>.generate(
          chapter.pagesCount,
          (index) => MangaServerPage(
            index: index,
            serverPageNumber: index + 1,
            imageUrl: KomgaClient.buildPageImageUrl(
              baseUrl,
              chapter.id,
              index + 1,
            ),
            fileName: '第 ${index + 1} 页',
          ),
        ),
      );
    }

    return KavitaClient.buildPagesForChapter(
      baseUrl: baseUrl,
      chapterId: chapter.id,
      pagesCount: chapter.pagesCount,
      apiKey: config.credentials.apiKey,
    );
  }

  // ---------------------------------------------------------------------------
  // Image URLs & Headers
  // ---------------------------------------------------------------------------

  String? buildSeriesCoverUrl(String serverId, MangaServerSeries series) {
    final config = getConfig(serverId);
    if (config == null) return null;
    final baseUrl = normalizeMangaServerBaseUrl(config.effectiveServerUrl);
    if (baseUrl == null) return null;

    if (config.type == MangaServerType.komga) {
      return KomgaClient.buildSeriesThumbnailUrl(baseUrl, series.id);
    }
    return KavitaClient.buildSeriesCoverUrl(
      baseUrl,
      series.id,
      apiKey: config.credentials.apiKey,
    );
  }

  String? buildChapterCoverUrl(String serverId, MangaServerChapter chapter) {
    final config = getConfig(serverId);
    if (config == null) return null;
    final baseUrl = normalizeMangaServerBaseUrl(config.effectiveServerUrl);
    if (baseUrl == null) return null;

    if (config.type == MangaServerType.komga) {
      return KomgaClient.buildBookThumbnailUrl(baseUrl, chapter.id);
    }
    return KavitaClient.buildChapterCoverUrl(
      baseUrl,
      chapter.id,
      apiKey: config.credentials.apiKey,
    );
  }

  Map<String, String> buildImageHeaders(String serverId) {
    final config = getConfig(serverId);
    if (config == null) return const <String, String>{};
    if (config.type == MangaServerType.komga) {
      return <String, String>{
        ...KomgaClient.buildAuthHeaders(
          authMode: config.authMode,
          credentials: config.credentials,
        ),
        'Accept': 'image/*,*/*;q=0.8',
      };
    }
    return <String, String>{
      ...KavitaClient.buildBearerHeaders(config.credentials.jwtToken),
      'Accept': 'image/*,*/*;q=0.8',
    };
  }

  // ---------------------------------------------------------------------------
  // Reading Progress Storage, Conflict Resolution & Upstream Sync
  // ---------------------------------------------------------------------------

  static String progressStorageKey(String serverId, String chapterId) =>
      '${serverId.trim()}::${chapterId.trim()}';

  Map<String, RemoteReadingProgressRecord> loadAllLocalProgress() {
    final raw =
        GStorage.tryGetSetting(SettingsKeys.mangaServerProgressMap).trim();
    if (raw.isEmpty) return const <String, RemoteReadingProgressRecord>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return const <String, RemoteReadingProgressRecord>{};
      }
      final result = <String, RemoteReadingProgressRecord>{};
      decoded.forEach((Object? key, Object? value) {
        if (key is! String || key.trim().isEmpty) return;
        final parsed = RemoteReadingProgressRecord.fromJson(value);
        if (parsed != null) {
          result[key] = parsed;
        }
      });
      return Map<String, RemoteReadingProgressRecord>.unmodifiable(result);
    } catch (_) {
      return const <String, RemoteReadingProgressRecord>{};
    }
  }

  RemoteReadingProgressRecord? getLocalProgress(
    String serverId,
    String chapterId,
  ) {
    return loadAllLocalProgress()[progressStorageKey(serverId, chapterId)];
  }

  Future<void> saveLocalProgress(
    String serverId,
    String chapterId,
    RemoteReadingProgressRecord record,
  ) {
    return _storageWrites.run(() async {
      if (!GStorage.isSettingReady) return;
      final all = Map<String, RemoteReadingProgressRecord>.of(
        loadAllLocalProgress(),
      );
      all[progressStorageKey(serverId, chapterId)] = record;
      _internalWriteInProgress = true;
      try {
        await GStorage.putSetting(
          SettingsKeys.mangaServerProgressMap,
          jsonEncode({
            for (final entry in all.entries) entry.key: entry.value.toJson(),
          }),
        );
      } finally {
        _internalWriteInProgress = false;
      }
    });
  }

  /// Reconciles local cached progress against [chapter]'s remote server
  /// progress. Updates local cache if remote won; pushes local upstream
  /// asynchronously if local won or had unsynced offline edits.
  Future<ProgressConflictResolution> reconcileChapterProgress(
    String serverId,
    MangaServerChapter chapter,
  ) async {
    final local = getLocalProgress(serverId, chapter.id);
    final remoteUpdatedMs =
        chapter.remoteReadProgressUpdatedAt?.millisecondsSinceEpoch ?? 0;
    final resolution = resolveReadingProgressConflict(
      local: local,
      remotePageIndex: chapter.remoteReadPageIndex,
      remoteCompleted: chapter.remoteCompleted,
      remoteUpdatedAtMs: remoteUpdatedMs,
      totalPages: chapter.pagesCount,
    );

    if (resolution.source == ProgressResolutionSource.remote ||
        resolution.source == ProgressResolutionSource.tieBreakerRemote) {
      await saveLocalProgress(
        serverId,
        chapter.id,
        RemoteReadingProgressRecord(
          pageIndex: resolution.pageIndex,
          totalPages: chapter.pagesCount,
          completed: resolution.completed,
          updatedAtMs: remoteUpdatedMs > 0
              ? remoteUpdatedMs
              : _nowProvider().millisecondsSinceEpoch,
          syncedAtMs: _nowProvider().millisecondsSinceEpoch,
          dirty: false,
        ),
      );
    } else if (resolution.shouldPushLocalToRemote) {
      unawaited(
        syncProgressToServer(
          serverId,
          chapter,
          pageIndex: resolution.pageIndex,
          totalPages: chapter.pagesCount,
          completed: resolution.completed,
        ),
      );
    }

    return resolution;
  }

  /// Persists local progress immediately and pushes it upstream to Komga
  /// (`PATCH /api/v1/books/{id}/read-progress`) or Kavita
  /// (`POST /api/Reader/progress`). If the network call fails (e.g. offline),
  /// keeps `dirty: true` locally so it reconciles on the next online open.
  Future<bool> syncProgressToServer(
    String serverId,
    MangaServerChapter chapter, {
    required int pageIndex,
    required int totalPages,
    required bool completed,
  }) async {
    final nowMs = _nowProvider().millisecondsSinceEpoch;
    final safePage = totalPages > 0
        ? pageIndex.clamp(0, totalPages - 1)
        : (pageIndex < 0 ? 0 : pageIndex);
    final isCompleted =
        completed || (totalPages > 0 && safePage >= totalPages - 1);

    await saveLocalProgress(
      serverId,
      chapter.id,
      RemoteReadingProgressRecord(
        pageIndex: safePage,
        totalPages: totalPages,
        completed: isCompleted,
        updatedAtMs: nowMs,
        dirty: true,
      ),
    );
    _bumpProgressRevision();

    return _progressSyncQueue.run<bool>(() async {
      try {
        await _runWithAuthAndFailover(serverId, (config, baseUrl) async {
          if (config.type == MangaServerType.komga) {
            await _komga.updateReadProgress(
              baseUrl: baseUrl,
              authMode: config.authMode,
              credentials: config.credentials,
              allowInsecureTls: config.allowInsecureTls,
              bookId: chapter.id,
              pageIndex: safePage,
              completed: isCompleted,
            );
          } else {
            await _kavita.updateReadProgress(
              baseUrl: baseUrl,
              jwtToken: config.credentials.jwtToken,
              allowInsecureTls: config.allowInsecureTls,
              libraryId: chapter.libraryId,
              seriesId: chapter.seriesId,
              volumeId: chapter.volumeId,
              chapterId: chapter.id,
              pageIndex: safePage,
              totalPages: totalPages,
              completed: isCompleted,
            );
          }
        });

        await saveLocalProgress(
          serverId,
          chapter.id,
          RemoteReadingProgressRecord(
            pageIndex: safePage,
            totalPages: totalPages,
            completed: isCompleted,
            updatedAtMs: nowMs,
            syncedAtMs: _nowProvider().millisecondsSinceEpoch,
            dirty: false,
          ),
        );
        _bumpProgressRevision();
        return true;
      } catch (e) {
        KazumiLogger().w(
          'MangaServer: 同步阅读进度失败（已保留本地进度，待恢复网络后自动补传）',
          error: e,
        );
        return false;
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Internal helpers
  // ---------------------------------------------------------------------------

  MangaServerConfig _requireConfig(String serverId) {
    final config = getConfig(serverId);
    if (config == null) {
      throw const MangaServerException(
        '指定的漫画服务器不存在或已被删除',
        kind: MangaServerErrorKind.unconfigured,
      );
    }
    if (!config.isConfigured) {
      throw MangaServerException(
        '${config.profile.displayName} 配置不完整，请检查服务器地址与认证凭据',
        kind: MangaServerErrorKind.unconfigured,
      );
    }
    return config;
  }

  String _requireBaseUrl(MangaServerConfig config) {
    final normalized = normalizeMangaServerBaseUrl(config.effectiveServerUrl);
    if (normalized == null) {
      throw MangaServerException(
        '${config.profile.displayName} 服务器地址格式无效，请重新检查配置',
        kind: MangaServerErrorKind.invalidUrl,
      );
    }
    return normalized;
  }

  List<String> _validateCandidateUrls(List<String> rawInputs) {
    final candidates = <String>[];
    final seen = <String>{};
    for (final raw in rawInputs) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      final normalized = normalizeMangaServerBaseUrl(trimmed);
      if (normalized == null) {
        throw MangaServerException(
          '服务器地址格式无效：$trimmed（请输入以 http:// 或 https:// 开头的有效地址）',
          kind: MangaServerErrorKind.invalidUrl,
        );
      }
      if (seen.add(normalized)) {
        candidates.add(normalized);
      }
    }
    if (candidates.isEmpty) {
      throw const MangaServerException(
        '请至少输入一个有效的服务器地址（http:// 或 https://）',
        kind: MangaServerErrorKind.invalidUrl,
      );
    }
    return List<String>.unmodifiable(candidates);
  }

  String _resolveValidActiveUrl({
    required String preferred,
    required List<String> candidates,
    String serverFingerprint = '',
    List<String> confirmedDerivedUrls = const <String>[],
  }) {
    final effectiveCandidates = resolveCandidateUrls(candidates);
    final normalizedCustom = candidates
        .map((u) => normalizeMangaServerBaseUrl(u) ?? u.trim())
        .where((u) => u.isNotEmpty)
        .toSet();
    final normalizedConfirmed = confirmedDerivedUrls
        .map((u) => normalizeMangaServerBaseUrl(u) ?? u.trim())
        .where((u) => u.isNotEmpty)
        .toSet();
    final normalizedPreferred =
        normalizeMangaServerBaseUrl(preferred) ?? preferred.trim();
    if (normalizedPreferred.isNotEmpty &&
        effectiveCandidates.contains(normalizedPreferred)) {
      final isUserEntered = normalizedCustom.contains(normalizedPreferred);
      final isVerifiedDerived =
          serverFingerprint.isNotEmpty ||
          normalizedConfirmed.contains(normalizedPreferred);
      if (isUserEntered || isVerifiedDerived) {
        return normalizedPreferred;
      }
    }
    // 未确立已校验的活跃地址前，默认返回用户手填的首选地址，而非未验证的派生地址。
    if (candidates.isNotEmpty) {
      return candidates.first;
    }
    return effectiveCandidates.isNotEmpty ? effectiveCandidates.first : '';
  }

  bool _sameNormalizedSet(List<String> a, List<String> b) {
    final sa = a.map((u) => normalizeMangaServerBaseUrl(u) ?? u.trim()).toSet();
    final sb = b.map((u) => normalizeMangaServerBaseUrl(u) ?? u.trim()).toSet();
    return sa.length == sb.length && sa.containsAll(sb);
  }

  Future<void> _updateActiveUrl(String serverId, String activeUrl) {
    return _storageWrites.run(() async {
      final profiles = List<MangaServerProfile>.of(loadProfiles());
      final idx = profiles.indexWhere((p) => p.id == serverId);
      if (idx < 0) return;
      profiles[idx] = profiles[idx].copyWith(activeServerUrl: activeUrl);
      await _persistProfilesAndCredentials(profiles, loadAllCredentials());
    });
  }

  Future<void> _updateServerFingerprint(String serverId, String fingerprint) {
    return _storageWrites.run(() async {
      final profiles = List<MangaServerProfile>.of(loadProfiles());
      final idx = profiles.indexWhere((p) => p.id == serverId);
      if (idx < 0) return;
      profiles[idx] = profiles[idx].copyWith(serverFingerprint: fingerprint);
      await _persistProfilesAndCredentials(profiles, loadAllCredentials());
    });
  }

  Future<void> _persistProfilesAndCredentials(
    List<MangaServerProfile> profiles,
    Map<String, MangaServerCredentials> credsMap,
  ) async {
    if (!GStorage.isSettingReady) return;
    _internalWriteInProgress = true;
    try {
      await GStorage.putSetting(
        SettingsKeys.mangaServers,
        jsonEncode([for (final p in profiles) p.toJson()]),
      );
      await GStorage.putSetting(
        SettingsKeys.mangaServerCredentials,
        credsMap.isEmpty
            ? ''
            : jsonEncode({
                for (final entry in credsMap.entries)
                  if (!entry.value.isEmpty) entry.key: entry.value.toJson(),
              }),
      );
    } finally {
      _internalWriteInProgress = false;
    }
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
