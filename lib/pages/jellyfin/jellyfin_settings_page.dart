// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';

import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/pages/jellyfin/jellyfin_server_url_list.dart';
import 'package:kazumi/pages/settings/sync/sync_settings_widgets.dart';
import 'package:kazumi/services/jellyfin/jellyfin_exception.dart';
import 'package:kazumi/services/jellyfin/jellyfin_network_utils.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/logging/logger.dart';

enum _JellyfinSettingsAction { probing, testing, saving, clearing }

class JellyfinSettingsPage extends StatefulWidget {
  const JellyfinSettingsPage({
    super.key,
    required this.jellyfinService,
  });

  final JellyfinService jellyfinService;

  @override
  State<JellyfinSettingsPage> createState() => _JellyfinSettingsPageState();
}

class _JellyfinSettingsPageState extends State<JellyfinSettingsPage> {
  final _formKey = GlobalKey<FormState>();
  final List<JellyfinServerUrlEntry> _urlEntries = <JellyfinServerUrlEntry>[];
  final List<JellyfinServerUrlEntry> _pendingDisposeEntries =
      <JellyfinServerUrlEntry>[];
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();

  bool _passwordVisible = false;
  _JellyfinSettingsAction? _action;
  bool _failed = false;
  String? _message;
  String? _previewActiveUrl;
  bool _hasPreviewActiveOverride = false;

  bool get _busy => _action != null;

  @override
  void initState() {
    super.initState();
    final config = widget.jellyfinService.loadConfig();
    final candidates = config.candidateServerUrls;
    if (candidates.isEmpty) {
      _urlEntries.add(JellyfinServerUrlEntry());
    } else {
      for (final url in candidates) {
        _urlEntries.add(JellyfinServerUrlEntry(initialText: url));
      }
    }
    _usernameController.text = config.username;
    _passwordController.text = config.password;
    widget.jellyfinService.hostRegistry.addListener(_onServiceHostsChanged);
  }

  @override
  void didUpdateWidget(covariant JellyfinSettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.jellyfinService.hostRegistry !=
        widget.jellyfinService.hostRegistry) {
      oldWidget.jellyfinService.hostRegistry.removeListener(
        _onServiceHostsChanged,
      );
      widget.jellyfinService.hostRegistry.addListener(_onServiceHostsChanged);
    }
  }

  void _onServiceHostsChanged() {
    if (mounted) {
      setState(() {
        _previewActiveUrl = null;
        _hasPreviewActiveOverride = false;
      });
    }
  }

  @override
  void dispose() {
    widget.jellyfinService.hostRegistry.removeListener(_onServiceHostsChanged);
    for (final entry in _urlEntries) {
      entry.dispose();
    }
    _urlEntries.clear();
    for (final entry in _pendingDisposeEntries) {
      entry.dispose();
    }
    _pendingDisposeEntries.clear();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  void _disposeEntriesAfterFrame(Iterable<JellyfinServerUrlEntry> entries) {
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
    final removed = <JellyfinServerUrlEntry>[];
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
        _urlEntries.add(JellyfinServerUrlEntry(initialText: target[i]));
      }
    }
    _disposeEntriesAfterFrame(removed);
  }

  List<String> _collectNonEmptyUrls() {
    return _urlEntries
        .map((entry) => entry.controller.text.trim())
        .where((url) => url.isNotEmpty)
        .toList(growable: false);
  }

  void _addUrlEntry() {
    if (_busy ||
        _urlEntries.length >= JellyfinServerUrlList.defaultMaxEntries) {
      return;
    }
    setState(() {
      _urlEntries.add(JellyfinServerUrlEntry());
      if (_message != null) {
        _message = null;
      }
    });
  }

  void _removeUrlEntry(int index) {
    if (_busy ||
        _urlEntries.length <= 1 ||
        index < 0 ||
        index >= _urlEntries.length) {
      return;
    }
    final removed = _urlEntries[index];
    setState(() {
      _urlEntries.removeAt(index);
      if (_message != null) {
        _message = null;
      }
    });
    _disposeEntriesAfterFrame(<JellyfinServerUrlEntry>[removed]);
  }

  void _moveUrlEntry(int fromIndex, int toIndex) {
    if (_busy ||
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
      if (_message != null) {
        _message = null;
      }
    });
  }

  void _openLibrary() {
    if (_busy) return;
    context.pushNamed('/jellyfin/');
  }

  void _openServiceHosts() {
    if (_busy) return;
    context.pushNamed('/settings/service-hosts');
  }

  Future<void> _probeAllUrls() async {
    if (_busy) return;
    final urls = <String>[];
    final seen = <String>{};
    for (final entry in _urlEntries) {
      final trimmed = entry.controller.text.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      final normalized = normalizeJellyfinBaseUrl(trimmed);
      if (normalized == null) {
        setState(() {
          _failed = true;
          _message = '服务器地址格式无效：$trimmed（请输入完整的 http:// 或 https:// 地址）';
        });
        return;
      }
      if (seen.add(normalized)) {
        urls.add(normalized);
      }
    }

    if (urls.isEmpty) {
      setState(() {
        _failed = true;
        _message = '请先输入至少一个有效的服务器地址（http:// 或 https://）';
      });
      return;
    }

    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _action = _JellyfinSettingsAction.probing;
      _failed = false;
      _message = '正在并发探测候选地址（超时 3 秒）…';
    });
    try {
      final report = await widget.jellyfinService.probeServerUrls(
        urls,
        waitForAll: true,
        persistActive: false,
      );
      if (!mounted) return;
      _hasPreviewActiveOverride = true;
      if (report.hasReachable) {
        _previewActiveUrl = report.selectedUrl;
        _failed = false;
        _message = '探测完成 · 当前优先可用地址：${report.selectedUrl}';
      } else {
        _previewActiveUrl = null;
        _failed = true;
        _message = report.formatFailureMessage();
      }
    } on JellyfinException catch (e) {
      KazumiLogger().w('Jellyfin server probe failed', error: e);
      if (mounted) {
        _hasPreviewActiveOverride = true;
        _previewActiveUrl = null;
        _failed = true;
        _message = e.message;
      }
    } catch (e) {
      KazumiLogger().w('Jellyfin server probe failed', error: e);
      if (mounted) {
        _hasPreviewActiveOverride = true;
        _previewActiveUrl = null;
        _failed = true;
        _message = '探测失败，请检查网络连接后重试。';
      }
    } finally {
      if (mounted) setState(() => _action = null);
    }
  }

  Future<void> _testAndSave() async {
    if (_busy || !(_formKey.currentState?.validate() ?? false)) return;
    final urls = _collectNonEmptyUrls();
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _action = _JellyfinSettingsAction.testing;
      _failed = false;
      _message = '正在连接 Jellyfin 服务器…';
    });
    try {
      final result = await widget.jellyfinService.testAndSaveConnection(
        serverUrls: urls,
        username: _usernameController.text,
        password: _passwordController.text,
      );
      if (!mounted) return;
      final savedConfig = widget.jellyfinService.loadConfig();
      final savedUrls = savedConfig.candidateServerUrls.isNotEmpty
          ? savedConfig.candidateServerUrls
          : normalizeJellyfinServerUrls(urls);
      _syncUrlEntries(savedUrls);
      if (savedConfig.username.isNotEmpty &&
          _usernameController.text != savedConfig.username) {
        _usernameController.text = savedConfig.username;
      }
      final activeUrl = result.activeServerUrl.trim().isNotEmpty
          ? result.activeServerUrl.trim()
          : savedConfig.effectiveServerUrl;
      _hasPreviewActiveOverride = true;
      _previewActiveUrl = activeUrl.isNotEmpty ? activeUrl : null;
      final serverName = result.serverName.trim().isNotEmpty
          ? result.serverName.trim()
          : 'Jellyfin';
      final serverVersion = result.serverVersion.trim().isNotEmpty
          ? result.serverVersion.trim()
          : '未知';
      _failed = false;
      _message =
          '连接成功 · 当前地址：$activeUrl · 服务器：$serverName · 版本：$serverVersion · 用户：${result.userName}';
    } on JellyfinException catch (e) {
      KazumiLogger().w('Jellyfin connection test failed', error: e);
      if (mounted) {
        final results = widget.jellyfinService.lastProbeResults;
        if (results.isNotEmpty) {
          String? reachableUrl;
          for (final url in widget.jellyfinService.resolveCandidateServerUrls(
            urls,
          )) {
            if (results[url]?.isReachable == true) {
              reachableUrl = url;
              break;
            }
          }
          _hasPreviewActiveOverride = true;
          _previewActiveUrl = reachableUrl;
        }
        _failed = true;
        _message = e.message;
      }
    } catch (e) {
      KazumiLogger().w('Jellyfin connection test failed', error: e);
      if (mounted) {
        _failed = true;
        _message = '连接失败，请检查服务器地址、账号和密码后重试。';
      }
    } finally {
      if (mounted) setState(() => _action = null);
    }
  }

  Future<void> _saveOnly() async {
    if (_busy || !(_formKey.currentState?.validate() ?? false)) return;
    final urls = _collectNonEmptyUrls();
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _action = _JellyfinSettingsAction.saving;
      _failed = false;
      _message = null;
    });
    try {
      await widget.jellyfinService.saveConfig(
        serverUrls: urls,
        username: _usernameController.text,
        password: _passwordController.text,
      );
      if (!mounted) return;
      final savedConfig = widget.jellyfinService.loadConfig();
      if (savedConfig.candidateServerUrls.isNotEmpty) {
        _syncUrlEntries(savedConfig.candidateServerUrls);
      }
      if (_previewActiveUrl != null &&
          !savedConfig.allCandidateServerUrls.contains(_previewActiveUrl)) {
        _previewActiveUrl = null;
        _hasPreviewActiveOverride = false;
      }
      if (savedConfig.username.isNotEmpty &&
          _usernameController.text != savedConfig.username) {
        _usernameController.text = savedConfig.username;
      }
      KazumiDialog.showToast(
        context: context,
        message: 'Jellyfin 配置已保存',
      );
    } on JellyfinException catch (e) {
      KazumiLogger().w('Failed to save Jellyfin config', error: e);
      if (mounted) {
        _failed = true;
        _message = e.message;
      }
    } catch (e) {
      KazumiLogger().w('Failed to save Jellyfin config', error: e);
      if (mounted) {
        _failed = true;
        _message = '保存配置失败，请稍后重试。';
      }
    } finally {
      if (mounted) setState(() => _action = null);
    }
  }

  Future<void> _confirmClearConfig() async {
    if (_busy) return;
    final confirmed = await KazumiDialog.show<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.delete_outline_rounded),
        title: const Text('清除 Jellyfin 配置？'),
        content: const Text(
          '将删除本地保存的服务器地址、账号、密码和登录会话，不会影响 Jellyfin 服务器上的媒体文件。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('清除配置'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _action = _JellyfinSettingsAction.clearing);
    try {
      await widget.jellyfinService.clearConfig();
      if (!mounted) return;
      final oldEntries = List<JellyfinServerUrlEntry>.of(_urlEntries);
      _urlEntries
        ..clear()
        ..add(JellyfinServerUrlEntry());
      _disposeEntriesAfterFrame(oldEntries);
      _formKey.currentState?.reset();
      _usernameController.clear();
      _passwordController.clear();
      _previewActiveUrl = null;
      _hasPreviewActiveOverride = false;
      _message = null;
      _failed = false;
      _passwordVisible = false;
      KazumiDialog.showToast(
        context: context,
        message: 'Jellyfin 配置已清除',
      );
    } catch (e) {
      KazumiLogger().w('Failed to clear Jellyfin config', error: e);
      if (mounted) {
        _failed = true;
        _message = '清除配置失败，请稍后重试。';
      }
    } finally {
      if (mounted) setState(() => _action = null);
    }
  }

  Widget _buildStatusCard(BuildContext context, JellyfinConfig config) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final serverName = config.serverName.trim().isNotEmpty
        ? config.serverName.trim()
        : 'Jellyfin 服务器';
    final serverVersion = config.serverVersion.trim().isNotEmpty
        ? config.serverVersion.trim()
        : '未知';
    final effectiveServerUrl = config.effectiveServerUrl.trim().isNotEmpty
        ? config.effectiveServerUrl.trim()
        : config.normalizedBaseUrl;
    final candidateCount = config.allCandidateServerUrls.length;
    final username = config.username.trim();

    return TonalCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          Row(
            children: [
              Icon(
                Icons.check_circle_rounded,
                size: 22,
                color: colors.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  serverName,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(
                  '已连接',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.onPrimaryContainer,
                  ),
                ),
              ),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              _StatusInfoRow(
                icon: Icons.info_outline_rounded,
                label: '服务器版本',
                value: serverVersion,
              ),
              _StatusInfoRow(
                icon: Icons.person_outline_rounded,
                label: '账号',
                value: username,
              ),
              _StatusInfoRow(
                icon: Icons.link_rounded,
                label: '当前生效地址',
                value: effectiveServerUrl,
              ),
              if (candidateCount > 1)
                _StatusInfoRow(
                  icon: Icons.alt_route_rounded,
                  label: '候选地址',
                  value: '共 $candidateCount 个（按优先级自动切换）',
                ),
            ],
          ),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.tonalIcon(
              onPressed: _busy ? null : _openLibrary,
              icon: const Icon(Icons.video_library_rounded, size: 18),
              label: const Text('打开媒体库'),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.jellyfinService,
      builder: (context, _) {
        final config = widget.jellyfinService.loadConfig();
        final isConfigured = config.isConfigured;
        final isProbing = _action == _JellyfinSettingsAction.probing;
        final isTesting = _action == _JellyfinSettingsAction.testing;
        final activeServerUrl = _hasPreviewActiveOverride
            ? _previewActiveUrl
            : (config.activeServerUrl.isNotEmpty
                ? config.activeServerUrl
                : null);
        final derivedUrls = widget.jellyfinService.deriveServerUrlsFromHosts(
          _collectNonEmptyUrls(),
        );
        return PopScope(
          canPop: !_busy,
          child: SettingsDetailScaffold(
            title: const Text('Jellyfin 服务器'),
            body: SyncPageBody(
              maxWidth: 640,
              children: [
                if (!config.hasSession)
                  const SyncPageIntro(
                    icon: Icons.live_tv_rounded,
                    title: '连接 Jellyfin',
                    description:
                        '配置局域网、Tailscale 或公网 Jellyfin 服务器，按优先级自动探测切换，内网地址自动直连，凭据仅保存在本地。',
                  ),
                if (config.hasSession) _buildStatusCard(context, config),
                TonalCard(
                  padding: const EdgeInsets.all(20),
                  child: Form(
                    key: _formKey,
                    onChanged: () {
                      if (_message != null && !_busy) {
                        setState(() => _message = null);
                      }
                    },
                    child: Column(
                      spacing: 20,
                      children: [
                        JellyfinServerUrlList(
                          entries: _urlEntries,
                          activeServerUrl: activeServerUrl,
                          probeResults: widget.jellyfinService.lastProbeResults,
                          derivedServerUrls: derivedUrls,
                          onManageServiceHosts: _openServiceHosts,
                          probing: isProbing || isTesting,
                          enabled: !_busy,
                          onAdd: _addUrlEntry,
                          onRemove: _removeUrlEntry,
                          onMoveUp: (index) => _moveUrlEntry(index, index - 1),
                          onMoveDown: (index) =>
                              _moveUrlEntry(index, index + 1),
                          onProbeAll: _probeAllUrls,
                          onChanged: () {
                            if (!_busy &&
                                (_message != null ||
                                    widget.jellyfinService.hostRegistry
                                        .enabledHosts.isNotEmpty ||
                                    derivedUrls.isNotEmpty)) {
                              setState(() {
                                if (_message != null) {
                                  _message = null;
                                }
                              });
                            }
                          },
                        ),
                        TextFormField(
                          controller: _usernameController,
                          enabled: !_busy,
                          textInputAction: TextInputAction.next,
                          autocorrect: false,
                          decoration: const InputDecoration(
                            labelText: '账号',
                            border: OutlineInputBorder(),
                          ),
                          validator: (value) {
                            if (value == null || value.trim().isEmpty) {
                              return '请输入 Jellyfin 账号';
                            }
                            return null;
                          },
                        ),
                        TextFormField(
                          controller: _passwordController,
                          enabled: !_busy,
                          obscureText: !_passwordVisible,
                          textInputAction: TextInputAction.done,
                          autocorrect: false,
                          enableSuggestions: false,
                          onFieldSubmitted: (_) => _testAndSave(),
                          decoration: InputDecoration(
                            labelText: '密码',
                            hintText: '如账号未设置密码可留空',
                            border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              tooltip: _passwordVisible ? '隐藏密码' : '显示密码',
                              onPressed: _busy
                                  ? null
                                  : () => setState(
                                        () => _passwordVisible =
                                            !_passwordVisible,
                                      ),
                              icon: Icon(
                                _passwordVisible
                                    ? Icons.visibility_off_rounded
                                    : Icons.visibility_rounded,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                StateActionButton(
                  onPressed: _busy ? null : _testAndSave,
                  text: isTesting ? '正在连接 Jellyfin 服务器…' : '连接测试并保存',
                  icon: Icons.wifi_tethering_rounded,
                ),
                if (_message != null)
                  SyncFeedback(
                    message: _message!,
                    error: _failed,
                    busy: isTesting || isProbing,
                  ),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _saveOnly,
                      icon: const Icon(Icons.save_outlined, size: 18),
                      label: const Text('仅保存配置'),
                    ),
                    if (isConfigured && !config.hasSession)
                      FilledButton.tonalIcon(
                        onPressed: _busy ? null : _openLibrary,
                        icon: const Icon(Icons.video_library_rounded, size: 18),
                        label: const Text('进入媒体库'),
                      ),
                    if (isConfigured)
                      TextButton.icon(
                        onPressed: _busy ? null : _confirmClearConfig,
                        style: TextButton.styleFrom(
                          foregroundColor: Theme.of(context).colorScheme.error,
                        ),
                        icon: const Icon(Icons.delete_outline_rounded, size: 18),
                        label: const Text('清除配置'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _StatusInfoRow extends StatelessWidget {
  const _StatusInfoRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, size: 16, color: colors.onSurfaceVariant),
        ),
        const SizedBox(width: 8),
        Text(
          '$label：',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurface,
            ),
          ),
        ),
      ],
    );
  }
}
