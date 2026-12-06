import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';

import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/pages/settings/update_source_url_list.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/update/auto_updater.dart';
import 'package:kazumi/services/update/update_source_prober.dart';

class UpdateSettingsPage extends StatefulWidget {
  const UpdateSettingsPage({
    super.key,
    this.updater,
  });

  final AutoUpdater? updater;

  @override
  State<UpdateSettingsPage> createState() => _UpdateSettingsPageState();
}

class _UpdateSettingsPageState extends State<UpdateSettingsPage> {
  final _formKey = GlobalKey<FormState>();
  final List<UpdateSourceUrlEntry> _urlEntries = <UpdateSourceUrlEntry>[];
  final List<UpdateSourceUrlEntry> _pendingDisposeEntries =
      <UpdateSourceUrlEntry>[];

  late bool _autoUpdate;
  late bool _wifiOnly;
  late bool _pluginUpdate;
  List<String> _savedNormalizedUrls = const <String>[];
  Map<String, UpdateSourceProbeResult> _probeResults =
      const <String, UpdateSourceProbeResult>{};
  bool _probing = false;
  bool _checking = false;
  bool _hasUnsavedChanges = false;
  bool _hasProbeActiveOverride = false;
  String? _probeActiveUrl;
  List<String> _lastDerivedSourceUrls = const <String>[];
  StreamSubscription<void>? _settingsSub;

  AutoUpdater get _updater => widget.updater ?? AutoUpdater();

  ServiceHostRegistry get _hostRegistry => _updater.hostRegistry;

  @override
  void initState() {
    super.initState();
    _loadToggleSettings();
    _loadConfiguredUrls();
    _lastDerivedSourceUrls = _computeDerivedSourceUrls();
    _hostRegistry.addListener(_handleServiceHostsChanged);
    _settingsSub = GStorage.tryWatchSettings(const [
      SettingsKeys.autoUpdate,
      SettingsKeys.autoUpdateWifiOnly,
      SettingsKeys.checkPluginUpdateOnStartup,
    ]).listen((_) {
      if (!mounted) return;
      final autoUpdate = GStorage.tryGetSetting(SettingsKeys.autoUpdate);
      final wifiOnly = GStorage.tryGetSetting(SettingsKeys.autoUpdateWifiOnly);
      final pluginUpdate =
          GStorage.tryGetSetting(SettingsKeys.checkPluginUpdateOnStartup);
      if (autoUpdate != _autoUpdate ||
          wifiOnly != _wifiOnly ||
          pluginUpdate != _pluginUpdate) {
        setState(() {
          _autoUpdate = autoUpdate;
          _wifiOnly = wifiOnly;
          _pluginUpdate = pluginUpdate;
        });
      }
    });
  }

  @override
  void didUpdateWidget(covariant UpdateSettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldRegistry = (oldWidget.updater ?? AutoUpdater()).hostRegistry;
    final nextRegistry = _hostRegistry;
    if (!identical(oldRegistry, nextRegistry)) {
      oldRegistry.removeListener(_handleServiceHostsChanged);
      nextRegistry.addListener(_handleServiceHostsChanged);
      _lastDerivedSourceUrls = _computeDerivedSourceUrls();
    }
  }

  @override
  void dispose() {
    _hostRegistry.removeListener(_handleServiceHostsChanged);
    unawaited(_settingsSub?.cancel());
    for (final entry in _urlEntries) {
      entry.dispose();
    }
    _urlEntries.clear();
    for (final entry in _pendingDisposeEntries) {
      entry.dispose();
    }
    _pendingDisposeEntries.clear();
    super.dispose();
  }

  void _loadToggleSettings() {
    _autoUpdate = GStorage.tryGetSetting(SettingsKeys.autoUpdate);
    _wifiOnly = GStorage.tryGetSetting(SettingsKeys.autoUpdateWifiOnly);
    _pluginUpdate =
        GStorage.tryGetSetting(SettingsKeys.checkPluginUpdateOnStartup);
  }

  void _loadConfiguredUrls() {
    final configured = _updater.getConfiguredSourceUrls();
    _savedNormalizedUrls = normalizeUpdateSourceUrls(configured);
    if (configured.isEmpty) {
      _urlEntries.add(UpdateSourceUrlEntry());
    } else {
      for (final url in configured) {
        _urlEntries.add(UpdateSourceUrlEntry(initialText: url));
      }
    }
  }

  void _disposeEntriesAfterFrame(Iterable<UpdateSourceUrlEntry> entries) {
    final batch = entries.toList(growable: false);
    if (batch.isEmpty) {
      return;
    }
    _pendingDisposeEntries.addAll(batch);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final entry in batch) {
        if (_pendingDisposeEntries.remove(entry)) {
          entry.dispose();
        }
      }
    });
  }

  void _syncUrlEntries(List<String> urls) {
    final target = urls.isEmpty ? const <String>[''] : urls;
    final removed = <UpdateSourceUrlEntry>[];
    if (_urlEntries.length > target.length) {
      removed.addAll(_urlEntries.sublist(target.length));
      _urlEntries.removeRange(target.length, _urlEntries.length);
    }
    for (var i = 0; i < target.length; i++) {
      if (i < _urlEntries.length) {
        if (_urlEntries[i].controller.text != target[i]) {
          _urlEntries[i].controller.text = target[i];
        }
      } else {
        _urlEntries.add(UpdateSourceUrlEntry(initialText: target[i]));
      }
    }
    _disposeEntriesAfterFrame(removed);
  }

  bool _computeHasUnsavedChanges() {
    final currentNormalized = <String>[];
    final seen = <String>{};
    for (final entry in _urlEntries) {
      final trimmed = entry.text.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      final normalized = normalizeUpdateSourceUrl(trimmed);
      if (normalized == null || !seen.add(normalized)) {
        return true;
      }
      currentNormalized.add(normalized);
    }
    if (currentNormalized.length != _savedNormalizedUrls.length) {
      return true;
    }
    for (var i = 0; i < currentNormalized.length; i++) {
      if (currentNormalized[i] != _savedNormalizedUrls[i]) {
        return true;
      }
    }
    return false;
  }

  bool _validateSourceEntries() {
    final formValid = _formKey.currentState?.validate();
    if (formValid != null) {
      return formValid;
    }
    final seen = <String>{};
    for (final entry in _urlEntries) {
      final trimmed = entry.text.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      final normalized = normalizeUpdateSourceUrl(trimmed);
      if (normalized == null || !seen.add(normalized)) {
        return false;
      }
    }
    return true;
  }

  void _showToast(String message) {
    if (!mounted) return;
    KazumiDialog.showToast(context: context, message: message);
  }

  void _addUrlEntry() {
    if (_probing ||
        _checking ||
        _urlEntries.length >= UpdateSourceUrlList.defaultMaxEntries) {
      return;
    }
    setState(() {
      _urlEntries.add(UpdateSourceUrlEntry());
    });
  }

  void _removeUrlEntry(int index) {
    if (_probing ||
        _checking ||
        index < 0 ||
        index >= _urlEntries.length) {
      return;
    }
    if (_urlEntries.length == 1) {
      if (_urlEntries[0].controller.text.isEmpty) {
        return;
      }
      setState(() {
        _urlEntries[0].controller.clear();
        _hasUnsavedChanges = _computeHasUnsavedChanges();
      });
      return;
    }
    final removed = _urlEntries[index];
    setState(() {
      _urlEntries.removeAt(index);
      _hasUnsavedChanges = _computeHasUnsavedChanges();
    });
    _disposeEntriesAfterFrame(<UpdateSourceUrlEntry>[removed]);
  }

  void _moveUrlEntry(int fromIndex, int toIndex) {
    if (_probing ||
        _checking ||
        fromIndex < 0 ||
        fromIndex >= _urlEntries.length ||
        toIndex < 0 ||
        toIndex >= _urlEntries.length ||
        fromIndex == toIndex) {
      return;
    }
    setState(() {
      final entry = _urlEntries.removeAt(fromIndex);
      _urlEntries.insert(toIndex, entry);
      _hasUnsavedChanges = _computeHasUnsavedChanges();
    });
  }

  void _handleServiceHostsChanged() {
    if (!mounted) return;
    final nextDerived = _computeDerivedSourceUrls();
    if (!listEquals(nextDerived, _lastDerivedSourceUrls)) {
      setState(() {
        _lastDerivedSourceUrls = nextDerived;
        _probeResults = const <String, UpdateSourceProbeResult>{};
        _hasProbeActiveOverride = false;
        _probeActiveUrl = null;
      });
    }
  }

  List<String> _computeDerivedSourceUrls() {
    final currentFormUrls = _urlEntries
        .map((entry) => entry.text.trim())
        .where((url) => url.isNotEmpty);
    return deriveUpdateSourceUrlsFromHosts(
      currentFormUrls,
      registry: _hostRegistry,
    );
  }

  void _handleUrlChanged() {
    final dirty = _computeHasUnsavedChanges();
    final nextDerived = _computeDerivedSourceUrls();
    if (dirty != _hasUnsavedChanges ||
        !listEquals(nextDerived, _lastDerivedSourceUrls)) {
      setState(() {
        _hasUnsavedChanges = dirty;
        _lastDerivedSourceUrls = nextDerived;
      });
    }
  }

  Future<bool> _saveSourceUrls({bool showToast = true}) async {
    if (_probing) {
      return false;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    if (!_validateSourceEntries()) {
      _showToast('请检查更新源地址格式或去除重复地址');
      return false;
    }

    final rawUrls = _urlEntries
        .map((entry) => entry.text.trim())
        .where((url) => url.isNotEmpty)
        .toList(growable: false);
    final normalized = normalizeUpdateSourceUrls(rawUrls);

    try {
      await _updater.saveConfiguredSourceUrls(normalized);
    } catch (e, stackTrace) {
      KazumiLogger().e(
        'UpdateSettingsPage: failed to save source URLs',
        error: e,
        stackTrace: stackTrace,
      );
      _showToast('保存更新源失败，请稍后重试');
      return false;
    }

    if (!mounted) {
      return true;
    }

    setState(() {
      _syncUrlEntries(normalized);
      _savedNormalizedUrls = normalized;
      _hasUnsavedChanges = false;
      _hasProbeActiveOverride = false;
      _probeActiveUrl = null;
    });

    if (showToast) {
      _showToast('已保存更新源配置');
    }
    return true;
  }

  Future<void> _probeAllSources() async {
    if (_probing || _checking || _updater.status.isChecking) {
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    if (!_validateSourceEntries()) {
      _showToast('请先修正无效或重复的更新源地址');
      return;
    }

    final rawNonEmpty = <String>[];
    final normalizedUrls = <String>[];
    final seen = <String>{};
    for (final entry in _urlEntries) {
      final trimmed = entry.text.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      final normalized = normalizeUpdateSourceUrl(trimmed);
      if (normalized == null) {
        _showToast('更新源地址格式无效：$trimmed');
        return;
      }
      rawNonEmpty.add(trimmed);
      if (seen.add(normalized)) {
        normalizedUrls.add(normalized);
      }
    }

    if (normalizedUrls.isEmpty) {
      _showToast('请先输入至少一个更新源地址');
      return;
    }

    setState(() {
      _probing = true;
      _probeResults = const <String, UpdateSourceProbeResult>{};
    });

    try {
      final report = await _updater.probeConfiguredSources(
        overrideUrls: normalizedUrls,
        probeAll: true,
      );
      if (!mounted) return;

      final nextResults = <String, UpdateSourceProbeResult>{};
      for (final result in report.results) {
        nextResults[result.sourceUrl] = result;
        final normalized = normalizeUpdateSourceUrl(result.sourceUrl);
        if (normalized != null) {
          nextResults[normalized] = result;
        }
      }
      for (final raw in rawNonEmpty) {
        final matched = report.resultFor(raw);
        if (matched != null) {
          nextResults[raw] = matched;
          final normalized = normalizeUpdateSourceUrl(raw);
          if (normalized != null) {
            nextResults[normalized] = matched;
          }
        }
      }

      setState(() {
        _probeResults = nextResults;
        _hasProbeActiveOverride = true;
        _probeActiveUrl = report.selectedResult?.sourceUrl;
      });

      final selected = report.selectedResult;
      if (selected != null) {
        final latency = selected.latency != null
            ? ' (${selected.latency!.inMilliseconds}ms)'
            : '';
        _showToast('探测完成：找到可用源 ${selected.sourceUrl}$latency');
      } else {
        _showToast('探测完成：所有更新源均不可用');
      }
    } catch (e, stackTrace) {
      KazumiLogger().w(
        'UpdateSettingsPage: probe sources failed',
        error: e,
        stackTrace: stackTrace,
      );
      _showToast('探测更新源失败，请稍后重试');
    } finally {
      if (mounted) {
        setState(() => _probing = false);
      }
    }
  }

  Future<void> _checkForUpdates() async {
    if (_checking || _probing || _updater.status.isChecking) {
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();

    if (_hasUnsavedChanges) {
      final saved = await _saveSourceUrls(showToast: false);
      if (!saved || !mounted) {
        return;
      }
    }

    setState(() {
      _checking = true;
      _hasProbeActiveOverride = false;
      _probeActiveUrl = null;
    });
    try {
      await _updater.manualCheckForUpdates();
    } finally {
      if (mounted) {
        setState(() => _checking = false);
      }
    }
  }

  void _presentAvailableUpdate(UpdateInfo updateInfo) {
    unawaited(_updater.presentUpdateDialog(updateInfo, isAutoCheck: false));
  }

  String _platformLabel() {
    if (Platform.isAndroid) return 'Android';
    if (Platform.isWindows) return 'Windows';
    if (Platform.isMacOS) return 'macOS';
    if (Platform.isLinux) return 'Linux';
    if (Platform.isIOS) return 'iOS';
    return Platform.operatingSystem;
  }

  String _formatCheckedAt(DateTime? checkedAt) {
    if (checkedAt == null) {
      return '从未检查';
    }
    final local = checkedAt.toLocal();
    String pad(int n) => n.toString().padLeft(2, '0');
    return '${local.year}-${pad(local.month)}-${pad(local.day)} '
        '${pad(local.hour)}:${pad(local.minute)}';
  }

  IconData _statusIcon(UpdateCheckStatus status) {
    switch (status) {
      case UpdateCheckStatus.updateAvailable:
        return Icons.new_releases_rounded;
      case UpdateCheckStatus.upToDate:
        return Icons.check_circle_outline_rounded;
      case UpdateCheckStatus.checking:
        return Icons.sync_rounded;
      case UpdateCheckStatus.error:
        return Icons.error_outline_rounded;
      case UpdateCheckStatus.unconfigured:
        return Icons.link_off_rounded;
      case UpdateCheckStatus.skippedNotWifi:
        return Icons.signal_wifi_off_rounded;
      case UpdateCheckStatus.idle:
        return Icons.help_outline_rounded;
    }
  }

  Color _statusColor(BuildContext context, UpdateCheckStatus status) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    switch (status) {
      case UpdateCheckStatus.updateAvailable:
        return colors.primary;
      case UpdateCheckStatus.upToDate:
        return isDark ? const Color(0xFF81C995) : const Color(0xFF137333);
      case UpdateCheckStatus.error:
        return colors.error;
      case UpdateCheckStatus.checking:
      case UpdateCheckStatus.unconfigured:
      case UpdateCheckStatus.skippedNotWifi:
      case UpdateCheckStatus.idle:
        return colors.onSurfaceVariant;
    }
  }

  @override
  Widget build(BuildContext context) {
    return SettingsDetailScaffold(
      title: const Text('更新设置'),
      body: ValueListenableBuilder<UpdateStatusSnapshot>(
        valueListenable: _updater.statusListenable,
        builder: (context, snapshot, _) {
          final colors = Theme.of(context).colorScheme;
          final isChecking = snapshot.isChecking || _checking;
          final effectiveActiveSource = _hasProbeActiveOverride
              ? _probeActiveUrl
              : (snapshot.activeSourceUrl.isNotEmpty
                  ? snapshot.activeSourceUrl
                  : null);
          final resultText = snapshot.lastResultMessage.trim().isNotEmpty
              ? snapshot.lastResultMessage.trim()
              : (isChecking ? '正在检查更新…' : '尚未检查');
          final resultColor = _statusColor(context, snapshot.status);
          final availableUpdate = snapshot.availableUpdate;
          final derivedUrls = _computeDerivedSourceUrls();
          _lastDerivedSourceUrls = derivedUrls;

          return SettingsList(
            sections: [
              SettingsSection(
                title: const Text('软件更新'),
                tiles: [
                  SettingsTile(
                    leading: Icons.info_outline_rounded,
                    title: const Text('当前版本'),
                    description: Text('运行平台：${_platformLabel()}'),
                    value: Text(_updater.currentAppVersion.displayString),
                  ),
                  SettingsTile(
                    leading: Icons.schedule_rounded,
                    title: const Text('上次检查时间'),
                    value: Text(_formatCheckedAt(snapshot.lastCheckedAt)),
                  ),
                  SettingsTile(
                    leading: _statusIcon(snapshot.status),
                    title: const Text('检查结果'),
                    description: Text(
                      resultText,
                      style: TextStyle(
                        color: resultColor,
                        fontWeight:
                            snapshot.status == UpdateCheckStatus.updateAvailable
                                ? FontWeight.w600
                                : null,
                      ),
                    ),
                    trailing: availableUpdate != null
                        ? FilledButton.tonal(
                            onPressed: () =>
                                _presentAvailableUpdate(availableUpdate),
                            style: FilledButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                            child: const Text('查看'),
                          )
                        : null,
                    onPressed: availableUpdate != null
                        ? (_) => _presentAvailableUpdate(availableUpdate)
                        : null,
                  ),
                  SettingsTile(
                    leading: Icons.system_update_alt_rounded,
                    title: Text(isChecking ? '正在检查更新…' : '立即检查更新'),
                    description: Text(
                      isChecking
                          ? '正在按优先级探测更新源并获取版本清单…'
                          : (snapshot.activeSourceUrl.isNotEmpty
                              ? '当前可用源：${snapshot.activeSourceUrl}'
                              : '按优先级顺序探测已配置的更新源'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    enabled: !isChecking && !_probing,
                    onPressed: isChecking || _probing
                        ? null
                        : (_) => _checkForUpdates(),
                    trailing: isChecking
                        ? RepaintBoundary(
                            child: SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                                color: colors.primary,
                              ),
                            ),
                          )
                        : FilledButton.tonal(
                            onPressed: _probing ? null : _checkForUpdates,
                            style: FilledButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                            child: const Text('检查更新'),
                          ),
                  ),
                ],
              ),
              SettingsSection(
                title: const Text('更新源配置'),
                tiles: [
                  Form(
                    key: _formKey,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: UpdateSourceUrlList(
                        entries: _urlEntries,
                        onAdd: _addUrlEntry,
                        onRemove: _removeUrlEntry,
                        onMoveUp: (index) => _moveUrlEntry(index, index - 1),
                        onMoveDown: (index) => _moveUrlEntry(index, index + 1),
                        onProbeAll: _probeAllSources,
                        onSave: _saveSourceUrls,
                        onChanged: _handleUrlChanged,
                        activeSourceUrl: effectiveActiveSource,
                        probeResults: _probeResults,
                        probing: _probing,
                        hasUnsavedChanges: _hasUnsavedChanges,
                        enabled: !isChecking && !_probing,
                        derivedSourceUrls: derivedUrls,
                        onManageServiceHosts: () =>
                            context.pushNamed('/settings/service-hosts'),
                      ),
                    ),
                  ),
                ],
              ),
              SettingsSection(
                title: const Text('自动检查'),
                tiles: [
                  SettingsTile.switchTile(
                    leading: Icons.update_rounded,
                    title: const Text('启动时自动检查应用更新'),
                    description: const Text('应用启动后自动检查自建更新源'),
                    initialValue: _autoUpdate,
                    onToggle: (value) {
                      final next = value ?? !_autoUpdate;
                      setState(() => _autoUpdate = next);
                      if (GStorage.isSettingReady) {
                        unawaited(
                          GStorage.putSetting(SettingsKeys.autoUpdate, next),
                        );
                      }
                    },
                  ),
                  SettingsTile.switchTile(
                    leading: Icons.wifi_rounded,
                    title: const Text('仅在 Wi-Fi 下自动检查'),
                    description: const Text('移动网络下跳过启动自动检查，手动检查不受限制'),
                    initialValue: _wifiOnly,
                    enabled: _autoUpdate,
                    onToggle: (value) {
                      final next = value ?? !_wifiOnly;
                      setState(() => _wifiOnly = next);
                      if (GStorage.isSettingReady) {
                        unawaited(
                          GStorage.putSetting(
                            SettingsKeys.autoUpdateWifiOnly,
                            next,
                          ),
                        );
                      }
                    },
                  ),
                  SettingsTile.switchTile(
                    leading: Icons.extension_rounded,
                    title: const Text('启动时检查规则更新'),
                    initialValue: _pluginUpdate,
                    onToggle: (value) {
                      final next = value ?? !_pluginUpdate;
                      setState(() => _pluginUpdate = next);
                      if (GStorage.isSettingReady) {
                        unawaited(
                          GStorage.putSetting(
                            SettingsKeys.checkPluginUpdateOnStartup,
                            next,
                          ),
                        );
                      }
                    },
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}
