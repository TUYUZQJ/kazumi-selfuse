import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/dialog/update_available_dialog.dart';
import 'package:kazumi/bean/widget/wavy_progress_indicator.dart';
import 'package:kazumi/request/config/api_endpoints.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/network/network_connectivity_monitor.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/update/android_apk_installer.dart';
import 'package:kazumi/services/update/startup_update_check.dart';
import 'package:kazumi/services/update/update_downloader.dart';
import 'package:kazumi/services/update/update_manifest.dart';
import 'package:kazumi/services/update/update_models.dart';
import 'package:kazumi/services/update/update_source_prober.dart';
import 'package:kazumi/utils/format.dart';
import 'package:kazumi/utils/version.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

export 'package:kazumi/services/update/update_models.dart';

const String _kDefaultUpdateSourcesRaw = String.fromEnvironment(
  'UPDATE_SOURCES_DEFAULT',
  defaultValue: '',
);

class AutoUpdater {
  static final AutoUpdater _instance = AutoUpdater._internal();

  static final RegExp _unsafeFileNameChars = RegExp(r'[^A-Za-z0-9._-]+');

  factory AutoUpdater() => _instance;

  AutoUpdater._internal()
    : _prober = UpdateSourceProber(),
      _installer = AndroidApkInstaller(),
      _currentVersionProvider = _defaultCurrentVersion,
      _connectivityChecker = null,
      _isAndroid = _defaultIsAndroid,
      _isWindows = _defaultIsWindows,
      _now = DateTime.now,
      _sourceUrlsLoader = null,
      _sourceUrlsSaver = null,
      _defaultSourceUrls = _parseDefaultUpdateSources(
        _kDefaultUpdateSourcesRaw,
      ),
      _urlLauncher = null,
      _httpClientFactory = null,
      _autoUpdateEnabledProvider = null,
      _wifiOnlyEnabledProvider = null,
      _tempDirectoryProvider = null,
      _hostRegistry = ServiceHostRegistry.instance {
    // 生产单例监听网络切换与服务主机变更事件，及时清理活跃源缓存
    NetworkConnectivityMonitor.instance.registerInvalidationHook(
      invalidateProbeCache,
    );
    _hostRegistry.addListener(invalidateProbeCache);
  }

  AutoUpdater.forTest({
    UpdateSourceProber? prober,
    AndroidApkInstaller? installer,
    AppVersion Function()? currentVersionProvider,
    Future<List<ConnectivityResult>> Function()? connectivityChecker,
    bool Function()? isAndroidOverride,
    bool Function()? isWindowsOverride,
    DateTime Function()? nowProvider,
    List<String> Function()? sourceUrlsLoader,
    Future<void> Function(List<String>)? sourceUrlsSaver,
    String defaultUpdateSourcesRaw = '',
    Future<bool> Function(Uri)? urlLauncherOverride,
    HttpClient Function(Uri)? httpClientFactory,
    bool Function()? autoUpdateEnabledProvider,
    bool Function()? wifiOnlyEnabledProvider,
    Future<Directory> Function()? tempDirectoryProvider,
    ServiceHostRegistry? hostRegistry,
  }) : _prober =
           prober ?? UpdateSourceProber(httpClientFactory: httpClientFactory),
       _installer =
           installer ??
           AndroidApkInstaller(isAndroidOverride: isAndroidOverride),
       _currentVersionProvider =
           currentVersionProvider ?? _defaultCurrentVersion,
       _connectivityChecker = connectivityChecker,
       _isAndroid = isAndroidOverride ?? _defaultIsAndroid,
       _isWindows = isWindowsOverride ?? _defaultIsWindows,
       _now = nowProvider ?? DateTime.now,
       _sourceUrlsLoader = sourceUrlsLoader,
       _sourceUrlsSaver = sourceUrlsSaver,
       _defaultSourceUrls = _parseDefaultUpdateSources(defaultUpdateSourcesRaw),
       _urlLauncher = urlLauncherOverride,
       _httpClientFactory = httpClientFactory,
       _autoUpdateEnabledProvider = autoUpdateEnabledProvider,
       _wifiOnlyEnabledProvider = wifiOnlyEnabledProvider,
       _tempDirectoryProvider = tempDirectoryProvider,
       _hostRegistry = hostRegistry ?? ServiceHostRegistry.instance;

  final UpdateSourceProber _prober;
  final AndroidApkInstaller _installer;
  final AppVersion Function() _currentVersionProvider;
  final Future<List<ConnectivityResult>> Function()? _connectivityChecker;
  final bool Function() _isAndroid;
  final bool Function() _isWindows;
  final DateTime Function() _now;
  final List<String> Function()? _sourceUrlsLoader;
  final Future<void> Function(List<String>)? _sourceUrlsSaver;
  final List<String> _defaultSourceUrls;
  final Future<bool> Function(Uri)? _urlLauncher;
  final HttpClient Function(Uri)? _httpClientFactory;
  final bool Function()? _autoUpdateEnabledProvider;
  final bool Function()? _wifiOnlyEnabledProvider;
  final Future<Directory> Function()? _tempDirectoryProvider;
  final ServiceHostRegistry _hostRegistry;

  ValueNotifier<UpdateStatusSnapshot>? _statusNotifier;
  bool _activeSourceInvalidated = false;
  int _invalidationGeneration = 0;

  final ValueNotifier<UpdateDownloadProgress> _downloadProgress =
      ValueNotifier<UpdateDownloadProgress>(
    const UpdateDownloadProgress(
      receivedBytes: 0,
      totalBytes: -1,
      bytesPerSecond: 0,
      resumed: false,
      stage: UpdateDownloadStage.downloading,
    ),
  );
  final KazumiDialogController _downloadDialogs = KazumiDialogController();

  static AppVersion _defaultCurrentVersion() => AppVersion.fromParts(
        ApiEndpoints.version,
        buildNumber: ApiEndpoints.buildNumber,
      );

  static bool _defaultIsAndroid() => Platform.isAndroid;

  static bool _defaultIsWindows() => Platform.isWindows;

  static List<String> _parseDefaultUpdateSources(String raw) {
    final seenManifests = <Uri>{};
    return List<String>.unmodifiable(
      normalizeUpdateSourceUrls(
        raw.split(RegExp(r'[;|]')),
      ).where((url) => seenManifests.add(resolveManifestUri(url))),
    );
  }

  bool _isDesktopPlatform() {
    if (_isAndroid()) {
      return false;
    }
    if (_isWindows()) {
      return true;
    }
    return Platform.isWindows || Platform.isMacOS || Platform.isLinux;
  }

  ValueNotifier<UpdateStatusSnapshot> _ensureStatusNotifier() {
    return _statusNotifier ??=
        ValueNotifier<UpdateStatusSnapshot>(_loadInitialStatusSnapshot());
  }

  UpdateStatusSnapshot _loadInitialStatusSnapshot() {
    if (!GStorage.isSettingReady) {
      return const UpdateStatusSnapshot();
    }
    final lastAtMs = GStorage.tryGetSetting(SettingsKeys.lastUpdateCheckAt);
    final lastCheckedAt =
        lastAtMs > 0 ? DateTime.fromMillisecondsSinceEpoch(lastAtMs) : null;
    var status = UpdateCheckStatus.fromStorageValue(
      GStorage.tryGetSetting(SettingsKeys.lastUpdateCheckStatus),
    );
    if (status == UpdateCheckStatus.checking) {
      status = UpdateCheckStatus.idle;
    }
    final lastResult =
        GStorage.tryGetSetting(SettingsKeys.lastUpdateCheckResult);
    final activeSource = _activeSourceInvalidated
        ? ''
        : GStorage.tryGetSetting(SettingsKeys.updateActiveSourceUrl);
    return UpdateStatusSnapshot(
      status: status,
      lastCheckedAt: lastCheckedAt,
      lastResultMessage: lastResult,
      activeSourceUrl: activeSource,
    );
  }

  ServiceHostRegistry get hostRegistry => _hostRegistry;

  ValueListenable<UpdateStatusSnapshot> get statusListenable =>
      _ensureStatusNotifier();

  UpdateStatusSnapshot get status => _ensureStatusNotifier().value;

  AppVersion get currentAppVersion => _currentVersionProvider();

  /// 网络状态变化或服务主机变更时清理内存中的活跃更新源缓存，确保下次按局域网优先重新探测。
  void invalidateProbeCache() {
    _prober.closeIdleConnections();
    _invalidationGeneration++;
    _activeSourceInvalidated = true;
    if (GStorage.isSettingReady) {
      final persistedActive =
          GStorage.tryGetSetting(SettingsKeys.updateActiveSourceUrl);
      if (persistedActive.isNotEmpty &&
          !getEffectiveSourceUrls().contains(persistedActive)) {
        unawaited(
          GStorage.putSetting(SettingsKeys.updateActiveSourceUrl, ''),
        );
      }
    }
    final notifier = _statusNotifier;
    if (notifier == null || notifier.value.activeSourceUrl.isEmpty) {
      return;
    }
    notifier.value = notifier.value.copyWith(activeSourceUrl: '');
  }

  List<String> getConfiguredSourceUrls() {
    if (_sourceUrlsLoader != null) {
      return normalizeUpdateSourceUrls(
        _sourceUrlsLoader(),
        keepInvalid: true,
      );
    }
    if (!GStorage.isSettingReady) {
      return const <String>[];
    }
    final raw = GStorage.tryGetSetting(SettingsKeys.updateManifestUrls);
    return parseStoredUpdateSourceUrls(raw);
  }

  /// 仅在没有有效手动源时公开内置候选，保留编译期配置顺序。
  List<String> getFallbackSourceUrls({Iterable<String>? overrideUrls}) {
    final configured = overrideUrls ?? getConfiguredSourceUrls();
    return configured.any((url) => normalizeUpdateSourceUrl(url) != null)
        ? const <String>[]
        : _defaultSourceUrls;
  }

  /// 有效手动源及其共享主机派生项优先。没有有效手动源时才使用内置源。
  List<String> getEffectiveSourceUrls({Iterable<String>? overrideUrls}) {
    final raw = overrideUrls ?? getConfiguredSourceUrls();
    final fallback = getFallbackSourceUrls(overrideUrls: raw);
    if (fallback.isNotEmpty) {
      return fallback;
    }
    return resolveUpdateSourceCandidatesWithHosts(raw, registry: _hostRegistry);
  }

  Future<void> saveConfiguredSourceUrls(Iterable<String> urls) async {
    final normalized = normalizeUpdateSourceUrls(urls);
    if (_sourceUrlsSaver != null) {
      await _sourceUrlsSaver(normalized);
    } else if (GStorage.isSettingReady) {
      await GStorage.putSetting(
        SettingsKeys.updateManifestUrls,
        encodeUpdateSourceUrls(normalized),
      );
    }

    final currentActive = _readActiveSourceUrl();
    final effectiveUrls = getEffectiveSourceUrls(overrideUrls: normalized);
    final activeStillValid =
        currentActive.isNotEmpty && effectiveUrls.contains(currentActive);
    if (!activeStillValid && currentActive.isNotEmpty) {
      await _persistActiveSourceUrl('');
      final notifier = _ensureStatusNotifier();
      notifier.value = notifier.value.copyWith(activeSourceUrl: '');
    }
  }

  Future<UpdateSourceProbeReport> probeConfiguredSources({
    Iterable<String>? overrideUrls,
    bool probeAll = true,
    Duration timeout = defaultUpdateProbeTimeout,
  }) async {
    final generation = _invalidationGeneration;
    final sources = getEffectiveSourceUrls(overrideUrls: overrideUrls);
    final report = await _prober.probeSources(
      sources,
      timeout: timeout,
      probeAll: probeAll,
    );
    final matchedSource = report.selectedResult?.sourceUrl;
    if (generation == _invalidationGeneration &&
        matchedSource != null &&
        matchedSource.isNotEmpty) {
      _activeSourceInvalidated = false;
      await _persistActiveSourceUrl(matchedSource);
      final notifier = _ensureStatusNotifier();
      notifier.value = notifier.value.copyWith(activeSourceUrl: matchedSource);
    }
    return report;
  }

  Future<UpdateCheckOutcome> checkForUpdatesDetailed({
    Iterable<String>? overrideUrls,
    bool recordResult = true,
  }) async {
    final generation = _invalidationGeneration;
    final notifier = _ensureStatusNotifier();
    final localVersion = currentAppVersion;
    notifier.value = notifier.value.copyWith(
      status: UpdateCheckStatus.checking,
      isChecking: true,
    );

    try {
      final sources = getEffectiveSourceUrls(overrideUrls: overrideUrls);
      if (sources.isEmpty) {
        final outcome = UpdateCheckOutcome(
          status: UpdateCheckStatus.unconfigured,
          checkedAt: _now(),
          message: '尚未配置更新源，请先添加自建清单地址',
          currentVersion: localVersion,
        );
        await _applyCheckOutcome(outcome, recordResult: recordResult);
        return outcome;
      }

      // 并行探测并按优先级核对前 3 个可达源，取 buildNumber 最大者（同等版本时局域网/自建优先）；
      // 若前 3 个源均无高于当前版本的清单，则继续核对后续兜底源（如 GitHub），全部源无更新才判「已是最新」。
      final report = await _prober.probeSources(
        sources,
        probeAll: false,
        currentVersion: localVersion,
      );
      final selected = report.selectedResult;
      if (selected == null || selected.manifest == null) {
        final outcome = _buildProbeFailureOutcome(report, localVersion);
        await _applyCheckOutcome(outcome, recordResult: recordResult);
        return outcome;
      }

      final manifest = selected.manifest!;
      final Uri manifestUri;
      final List<Uri> apkCandidates;
      final Uri downloadPageUri;
      try {
        manifestUri = Uri.parse(selected.manifestUrl);
        apkCandidates = manifest.resolveApkCandidateUris(manifestUri);
        downloadPageUri = manifest.resolveDownloadPageUri(manifestUri);
      } on UpdateManifestException catch (e) {
        final isApkUrlError = e.fieldName == 'apkUrl' ||
            (e.fieldName == null && e.message.contains('apkUrl'));
        final outcome = UpdateCheckOutcome(
          status: UpdateCheckStatus.error,
          checkedAt: _now(),
          message: isApkUrlError
              ? '更新清单中的安装包地址 (apkUrl) 无效：${e.message}'
              : '更新清单无效：${e.message}',
          currentVersion: localVersion,
          probeReport: report,
          errorCategory: isApkUrlError
              ? UpdateErrorCategory.invalidApkUrl
              : UpdateErrorCategory.invalidManifest,
        );
        await _applyCheckOutcome(outcome, recordResult: recordResult);
        return outcome;
      } on FormatException catch (e) {
        final outcome = UpdateCheckOutcome(
          status: UpdateCheckStatus.error,
          checkedAt: _now(),
          message: '无法获取更新清单：更新源地址无效（${e.message}）',
          currentVersion: localVersion,
          probeReport: report,
          errorCategory: UpdateErrorCategory.manifestUnreachable,
        );
        await _applyCheckOutcome(outcome, recordResult: recordResult);
        return outcome;
      }

      if (manifest.isNewerThan(localVersion)) {
        final updateInfo = UpdateInfo(
          manifest: manifest,
          currentVersion: localVersion,
          sourceUrl: selected.sourceUrl,
          manifestUrl: selected.manifestUrl,
          apkDownloadUrl: apkCandidates.first.toString(),
          fallbackApkDownloadUrls: apkCandidates
              .skip(1)
              .map((candidate) => candidate.toString())
              .toList(growable: false),
          downloadPageUrl: downloadPageUri.toString(),
          sourceLatency: selected.latency,
        );
        final outcome = UpdateCheckOutcome(
          status: UpdateCheckStatus.updateAvailable,
          checkedAt: _now(),
          message: '发现新版本 ${manifest.appVersion.displayString}',
          currentVersion: localVersion,
          updateInfo: updateInfo,
          probeReport: report,
        );
        await _applyCheckOutcome(
          outcome,
          activeSourceUrl:
              generation == _invalidationGeneration ? selected.sourceUrl : null,
          recordResult: recordResult,
        );
        return outcome;
      }

      final outcome = UpdateCheckOutcome(
        status: UpdateCheckStatus.upToDate,
        checkedAt: _now(),
        message: '已是最新版本 (${localVersion.displayString})',
        currentVersion: localVersion,
        probeReport: report,
      );
      await _applyCheckOutcome(
        outcome,
        activeSourceUrl:
            generation == _invalidationGeneration ? selected.sourceUrl : null,
        recordResult: recordResult,
      );
      return outcome;
    } catch (e, stackTrace) {
      KazumiLogger().e(
        'Update: check for updates failed',
        error: e,
        stackTrace: stackTrace,
      );
      final outcome = UpdateCheckOutcome(
        status: UpdateCheckStatus.error,
        checkedAt: _now(),
        message: '检查更新失败，请稍后重试',
        currentVersion: localVersion,
        errorCategory: UpdateErrorCategory.other,
      );
      await _applyCheckOutcome(outcome, recordResult: recordResult);
      return outcome;
    }
  }

  /// 将探测全部失败的报告归类为「清单拿不到」「清单里 apkUrl 不对」或「清单格式无效」。
  UpdateCheckOutcome _buildProbeFailureOutcome(
    UpdateSourceProbeReport report,
    AppVersion localVersion,
  ) {
    UpdateSourceProbeResult? invalidApkUrlResult;
    UpdateSourceProbeResult? invalidManifestResult;

    for (final result in report.results) {
      if (result.status == UpdateSourceProbeStatus.invalidManifest) {
        final isApkUrlField = result.invalidField == 'apkUrl' ||
            (result.invalidField == null && result.reason.contains('apkUrl'));
        if (isApkUrlField) {
          invalidApkUrlResult ??= result;
        } else {
          invalidManifestResult ??= result;
        }
      }
    }

    if (invalidApkUrlResult != null) {
      return UpdateCheckOutcome(
        status: UpdateCheckStatus.error,
        checkedAt: _now(),
        message: '更新清单中的安装包地址 (apkUrl) 无效：${invalidApkUrlResult.reason}',
        currentVersion: localVersion,
        probeReport: report,
        errorCategory: UpdateErrorCategory.invalidApkUrl,
      );
    }

    if (invalidManifestResult != null) {
      return UpdateCheckOutcome(
        status: UpdateCheckStatus.error,
        checkedAt: _now(),
        message: '更新清单格式无效：${invalidManifestResult.reason}',
        currentVersion: localVersion,
        probeReport: report,
        errorCategory: UpdateErrorCategory.invalidManifest,
      );
    }

    final String detailMessage;
    if (report.results.length == 1) {
      final first = report.results.first;
      final detail = first.reason.trim().isNotEmpty
          ? first.reason.trim()
          : first.statusLabel;
      detailMessage = '无法获取更新清单：$detail';
    } else if (report.results.isNotEmpty) {
      final first = report.results.first;
      final detail = first.reason.trim().isNotEmpty
          ? first.reason.trim()
          : first.statusLabel;
      detailMessage = '无法获取更新清单：所有更新源均不可达（首个源：$detail）';
    } else {
      detailMessage = '无法获取更新清单：所有更新源均不可达';
    }

    return UpdateCheckOutcome(
      status: UpdateCheckStatus.error,
      checkedAt: _now(),
      message: detailMessage,
      currentVersion: localVersion,
      probeReport: report,
      errorCategory: UpdateErrorCategory.manifestUnreachable,
    );
  }

  Future<UpdateInfo?> checkForUpdates() async {
    final outcome = await checkForUpdatesDetailed();
    if (outcome.status == UpdateCheckStatus.error) {
      throw Exception(
        outcome.probeReport?.formatFailureMessage() ?? outcome.message,
      );
    }
    return outcome.updateInfo;
  }

  Future<void> autoCheckForUpdates() async {
    try {
      if (!_isAutoUpdateEnabled()) {
        return;
      }
      final sources = getEffectiveSourceUrls();
      if (sources.isEmpty) {
        return;
      }
      if (_isAutoUpdateWifiOnly()) {
        final wifiAllowed = await checkWifiAllowedForAutoUpdate(
          connectivityChecker: _connectivityChecker,
          isDesktopOverride: _isDesktopPlatform(),
        );
        if (!wifiAllowed) {
          KazumiLogger().i('Update: skipped auto check (not on Wi-Fi)');
          final skippedAt = _now();
          final notifier = _ensureStatusNotifier();
          notifier.value = notifier.value.copyWith(
            status: UpdateCheckStatus.skippedNotWifi,
            lastCheckedAt: skippedAt,
            lastResultMessage: '当前非 Wi-Fi 网络，已跳过自动检查',
            isChecking: false,
          );
          if (GStorage.isSettingReady) {
            await GStorage.putSetting(
              SettingsKeys.lastUpdateCheckAt,
              skippedAt.millisecondsSinceEpoch,
            );
            await GStorage.putSetting(
              SettingsKeys.lastUpdateCheckStatus,
              UpdateCheckStatus.skippedNotWifi.storageValue,
            );
            await GStorage.putSetting(
              SettingsKeys.lastUpdateCheckResult,
              '当前非 Wi-Fi 网络，已跳过自动检查',
            );
          }
          return;
        }
      }

      final outcome = await checkForUpdatesDetailed(recordResult: true);
      if (outcome.hasUpdate) {
        await presentUpdateDialog(outcome.updateInfo!, isAutoCheck: true);
      }
    } catch (e) {
      KazumiLogger().w('Update: auto check for updates failed', error: e);
    }
  }

  Future<UpdateCheckOutcome> manualCheckForUpdates({
    bool showToastOnUpToDate = true,
    bool showToastOnError = true,
  }) async {
    final outcome = await checkForUpdatesDetailed(recordResult: true);
    if (outcome.hasUpdate) {
      await presentUpdateDialog(outcome.updateInfo!, isAutoCheck: false);
    } else if (outcome.status == UpdateCheckStatus.upToDate &&
        showToastOnUpToDate) {
      KazumiDialog.showToast(
        message: '当前已经是最新版本 (${outcome.currentVersion.displayString})',
      );
    } else if (outcome.status == UpdateCheckStatus.unconfigured &&
        showToastOnError) {
      KazumiDialog.showToast(message: '请先在「更新设置」中配置更新源地址');
    } else if (outcome.status == UpdateCheckStatus.error && showToastOnError) {
      final msg = outcome.message.trim();
      final formatted = msg.startsWith('无法获取更新清单') ||
              msg.startsWith('更新清单') ||
              msg.startsWith('检查更新失败')
          ? msg
          : '检查更新失败：$msg';
      KazumiDialog.showToast(message: formatted);
    }
    return outcome;
  }

  Future<void> presentUpdateDialog(
    UpdateInfo updateInfo, {
    bool isAutoCheck = false,
  }) async {
    var disableAutoUpdate = false;
    final confirmed = await KazumiDialog.show<bool>(
      builder: (context) => UpdateAvailableDialog(
        updateInfo: updateInfo,
        isAndroidOverride: _isAndroid(),
        onDisableAutoUpdateChanged:
            isAutoCheck ? (value) => disableAutoUpdate = value : null,
      ),
    );
    if (disableAutoUpdate) {
      if (GStorage.isSettingReady) {
        await GStorage.putSetting(SettingsKeys.autoUpdate, false);
      }
      KazumiDialog.showToast(message: '已关闭自动检查更新');
    }
    if (confirmed == true) {
      if (_isAndroid()) {
        await startAndroidDownloadAndInstall(updateInfo);
      } else {
        await openDownloadPage(updateInfo);
      }
    }
  }

  Future<void> openDownloadPage(UpdateInfo updateInfo) async {
    final uri = Uri.tryParse(updateInfo.downloadPageUrl.trim());
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      KazumiDialog.showToast(message: '无法打开下载页面：地址无效');
      return;
    }
    try {
      final launched = _urlLauncher != null
          ? await _urlLauncher(uri)
          : await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!launched) {
        KazumiDialog.showToast(message: '无法打开浏览器，请手动访问下载页面');
      }
    } catch (e) {
      KazumiLogger().w(
        'Update: failed to open download page ${updateInfo.downloadPageUrl}',
        error: e,
      );
      KazumiDialog.showToast(message: '无法打开下载页面，请稍后重试');
    }
  }

  Future<void> startAndroidDownloadAndInstall(UpdateInfo updateInfo) async {
    if (!_isAndroid()) {
      await openDownloadPage(updateInfo);
      return;
    }
    if (_downloadDialogs.isRunning) {
      return;
    }

    final tempDir = await (_tempDirectoryProvider ?? getTemporaryDirectory)();
    final updateDir = Directory('${tempDir.path}/updates');
    final fileName = _buildApkFileName(updateInfo);
    final filePath = '${updateDir.path}/$fileName';

    String? verifiedFilePath;
    var cancelledByUser = false;
    var cancelToastShown = false;

    void notifyCancelledOnce() {
      if (cancelToastShown) return;
      cancelToastShown = true;
      KazumiDialog.showToast(message: '已取消下载，下次可断点续传');
    }

    await _downloadDialogs.run(
      (task) async {
        _downloadProgress.value = UpdateDownloadProgress(
          receivedBytes: 0,
          totalBytes: updateInfo.fileSize,
          bytesPerSecond: 0,
          resumed: false,
          stage: UpdateDownloadStage.downloading,
        );
        await cleanupStaleUpdateFiles(updateDir, keepFileName: fileName);
        final cancelToken = CancelToken();

        verifiedFilePath = await task.loading<String>(
          action: () => downloadUpdateFile(
            url: updateInfo.apkDownloadUrl,
            fallbackUrls: updateInfo.fallbackApkDownloadUrls,
            filePath: filePath,
            expectedHash: updateInfo.sha256,
            expectedFileSize: updateInfo.fileSize,
            cancelToken: cancelToken,
            httpClientFactory: _httpClientFactory,
            onProgress: (progress) {
              _downloadProgress.value = progress;
            },
          ),
          onCancel: () {
            cancelledByUser = true;
            if (!cancelToken.isCancelled) {
              cancelToken.cancel('user_cancelled');
            }
          },
          builder: (context) => _buildDownloadProgressDialog(
            context,
            updateInfo: updateInfo,
          ),
        );
      },
      onCancelled: notifyCancelledOnce,
      onError: (e, stackTrace) {
        if (e is UpdateDownloadCancelledException || cancelledByUser) {
          notifyCancelledOnce();
          return;
        }

        KazumiLogger().e(
          'Update: download failed | source=${updateInfo.apkDownloadUrl} | '
          '${describeUpdateDownloadError(e, stackTrace)}',
          error: e,
        );

        final errorCategory = classifyUpdateDownloadError(e);
        if (errorCategory == UpdateErrorCategory.integrityFailed) {
          KazumiDialog.show<void>(
            builder: (context) => AlertDialog(
              title: const Text('SHA256 校验失败'),
              content: const Text(
                '下载的安装包 SHA256 校验值与更新清单不一致，已自动删除损坏文件且不会安装。请检查更新源后重新下载。',
              ),
              actions: [
                TextButton(
                  onPressed: () => KazumiDialog.dismiss(context: context),
                  child: const Text('确定'),
                ),
              ],
            ),
          );
          return;
        }

        final dialogTitle = switch (errorCategory) {
          UpdateErrorCategory.invalidApkUrl => '安装包地址无效',
          UpdateErrorCategory.apkNotFound => '安装包不存在 (HTTP 404)',
          _ => '下载失败',
        };
        final baseMessage = getUpdateDownloadErrorMessage(e);
        final hasPartialProgress = _hasResumablePartialFile(filePath);
        final fullMessage = hasPartialProgress &&
                errorCategory != UpdateErrorCategory.apkNotFound &&
                errorCategory != UpdateErrorCategory.invalidApkUrl
            ? '$baseMessage\n已保留已下载的进度，下次下载可自动断点续传。'
            : baseMessage;

        KazumiDialog.show<void>(
          builder: (context) => AlertDialog(
            title: Text(dialogTitle),
            content: Text(fullMessage),
            actions: [
              TextButton(
                onPressed: () => KazumiDialog.dismiss(context: context),
                child: const Text('确定'),
              ),
            ],
          ),
        );
      },
    );

    if (verifiedFilePath != null) {
      await _showDownloadCompleteDialog(verifiedFilePath!, updateInfo);
    }
  }

  Widget _buildDownloadProgressDialog(
    BuildContext context, {
    required UpdateInfo updateInfo,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return ValueListenableBuilder<UpdateDownloadProgress>(
      valueListenable: _downloadProgress,
      builder: (context, progress, _) {
        final isVerifying = progress.stage == UpdateDownloadStage.verifying;
        final hasTotal = progress.totalBytes > 0;
        final double? indicatorValue =
            isVerifying || !hasTotal ? null : progress.fraction;
        final title = isVerifying ? '正在校验文件完整性' : '正在下载更新';
        final percentText = hasTotal
            ? '${(progress.fraction * 100).toStringAsFixed(1)}%'
            : '下载中...';
        final sizeText = hasTotal
            ? '${formatBytes(progress.receivedBytes)} / '
                '${formatBytes(progress.totalBytes)}'
            : formatBytes(progress.receivedBytes);
        final speedText = progress.bytesPerSecond > 0
            ? formatSpeed(progress.bytesPerSecond)
            : '';

        return AlertDialog(
          title: Row(
            children: [
              Expanded(child: Text(title)),
              if (progress.resumed && !isVerifying)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: colors.secondaryContainer,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '断点续传中',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSecondaryContainer,
                    ),
                  ),
                ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '版本 ${updateInfo.versionDisplay}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              AdaptiveLinearProgressIndicator(value: indicatorValue),
              const SizedBox(height: 10),
              if (isVerifying)
                Text(
                  '正在校验 SHA256，请稍候...',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                )
              else
                Row(
                  children: [
                    Text(
                      percentText,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: colors.onSurface,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        sizeText,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (speedText.isNotEmpty)
                      Text(
                        speedText,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.primary,
                        ),
                      ),
                  ],
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => KazumiDialog.dismiss(context: context),
              child: const Text('取消'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _showDownloadCompleteDialog(
    String filePath,
    UpdateInfo updateInfo,
  ) async {
    var displaySize = updateInfo.fileSize;
    try {
      final length = await File(filePath).length();
      if (length > 0) {
        displaySize = length;
      }
    } catch (_) {}

    final installNow = await KazumiDialog.show<bool>(
      clickMaskDismiss: false,
      builder: (context) {
        final theme = Theme.of(context);
        final colors = theme.colorScheme;
        return AlertDialog(
          title: const Text('下载完成'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '新版本 ${updateInfo.versionDisplay} 已下载完成',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurface,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Icon(
                    Icons.verified_user_rounded,
                    size: 18,
                    color: colors.primary,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'SHA256 校验通过',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '安装包大小：${formatBytes(displaySize)}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () =>
                  KazumiDialog.dismiss<bool>(context: context, popWith: false),
              child: Text(
                '稍后安装',
                style: TextStyle(color: colors.outline),
              ),
            ),
            FilledButton(
              onPressed: () =>
                  KazumiDialog.dismiss<bool>(context: context, popWith: true),
              child: const Text('立即安装'),
            ),
          ],
        );
      },
    );

    if (installNow == true) {
      await _installVerifiedApk(filePath);
    }
  }

  Future<void> _installVerifiedApk(String filePath) async {
    if (!_isAndroid()) {
      return;
    }

    final canInstall = await _installer.canRequestPackageInstalls();
    if (!canInstall) {
      final granted = await _requestUnknownSourcesPermission();
      if (!granted) {
        return;
      }
    }

    final result = await _installer.installApk(filePath);
    if (result.status == ApkInstallStatus.permissionRequired) {
      final granted = await _requestUnknownSourcesPermission();
      if (!granted) {
        return;
      }
      final retryResult = await _installer.installApk(filePath);
      if (!retryResult.isSuccess) {
        KazumiDialog.showToast(
          message: retryResult.message ?? '启动安装程序失败，请稍后重试',
        );
      }
      return;
    }

    if (!result.isSuccess) {
      KazumiDialog.showToast(
        message: result.message ?? '启动安装程序失败，请稍后重试',
      );
    }
  }

  Future<bool> _requestUnknownSourcesPermission() async {
    final openSettings = await KazumiDialog.show<bool>(
      builder: (context) => AlertDialog(
        title: const Text('需要开启「安装未知应用」权限'),
        content: const Text(
          'Android 8.0 及以上系统需要先允许 Kazumi 安装未知来源应用，才能继续安装已校验的更新包。',
        ),
        actions: [
          TextButton(
            onPressed: () =>
                KazumiDialog.dismiss<bool>(context: context, popWith: false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                KazumiDialog.dismiss<bool>(context: context, popWith: true),
            child: const Text('前往设置'),
          ),
        ],
      ),
    );
    if (openSettings != true) {
      return false;
    }

    final granted = await _installer.openUnknownSourcesSettings();
    if (!granted) {
      KazumiDialog.showToast(message: '未开启「安装未知应用」权限，请开启后重试');
      return false;
    }
    return true;
  }

  Future<void> _applyCheckOutcome(
    UpdateCheckOutcome outcome, {
    String? activeSourceUrl,
    required bool recordResult,
  }) async {
    if (activeSourceUrl != null && activeSourceUrl.isNotEmpty) {
      _activeSourceInvalidated = false;
    }
    final notifier = _ensureStatusNotifier();
    final current = notifier.value;
    final nextActive = activeSourceUrl ?? current.activeSourceUrl;
    notifier.value = current.copyWith(
      status: outcome.status,
      lastCheckedAt: outcome.checkedAt,
      lastResultMessage: outcome.message,
      activeSourceUrl: nextActive,
      availableUpdate: outcome.updateInfo,
      clearAvailableUpdate: outcome.updateInfo == null,
      isChecking: false,
    );

    if (recordResult && GStorage.isSettingReady) {
      await GStorage.putSetting(
        SettingsKeys.lastUpdateCheckAt,
        outcome.checkedAt.millisecondsSinceEpoch,
      );
      await GStorage.putSetting(
        SettingsKeys.lastUpdateCheckStatus,
        outcome.status.storageValue,
      );
      await GStorage.putSetting(
        SettingsKeys.lastUpdateCheckResult,
        outcome.message,
      );
      if (activeSourceUrl != null) {
        await GStorage.putSetting(
          SettingsKeys.updateActiveSourceUrl,
          activeSourceUrl,
        );
      }
    }
  }

  bool _isAutoUpdateEnabled() {
    return _autoUpdateEnabledProvider?.call() ??
        GStorage.tryGetSetting(SettingsKeys.autoUpdate);
  }

  bool _isAutoUpdateWifiOnly() {
    return _wifiOnlyEnabledProvider?.call() ??
        GStorage.tryGetSetting(SettingsKeys.autoUpdateWifiOnly);
  }

  String _readActiveSourceUrl() {
    if (GStorage.isSettingReady) {
      return GStorage.tryGetSetting(SettingsKeys.updateActiveSourceUrl);
    }
    return _statusNotifier?.value.activeSourceUrl ?? '';
  }

  Future<void> _persistActiveSourceUrl(String sourceUrl) async {
    if (GStorage.isSettingReady) {
      await GStorage.putSetting(
        SettingsKeys.updateActiveSourceUrl,
        sourceUrl,
      );
    }
  }

  static bool _hasResumablePartialFile(String filePath) {
    try {
      final part = File('$filePath.part');
      return part.existsSync() && part.lengthSync() > 0;
    } catch (_) {
      return false;
    }
  }

  static String _buildApkFileName(UpdateInfo updateInfo) {
    final sanitizedVersion = updateInfo.versionDisplay
        .replaceAll(_unsafeFileNameChars, '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final safeVersion = sanitizedVersion.isEmpty ? 'update' : sanitizedVersion;
    final hashPrefix = updateInfo.sha256.length >= 8
        ? updateInfo.sha256.substring(0, 8)
        : updateInfo.sha256;
    return 'kazumi-$safeVersion-$hashPrefix.apk';
  }
}
