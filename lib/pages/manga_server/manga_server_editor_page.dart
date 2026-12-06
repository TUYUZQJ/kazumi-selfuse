import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/widget/connected_button_group.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/modules/manga_server/manga_server_models.dart';
import 'package:kazumi/pages/manga_server/manga_server_route_args.dart';
import 'package:kazumi/pages/manga_server/manga_server_url_list.dart';
import 'package:kazumi/pages/settings/sync/sync_settings_widgets.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/manga_server/manga_server_exception.dart';
import 'package:kazumi/services/manga_server/manga_server_network_utils.dart';
import 'package:kazumi/services/manga_server/manga_server_probe.dart';
import 'package:kazumi/services/manga_server/manga_server_service.dart';
import 'package:kazumi/services/network/service_host.dart';

enum _EditorAction { probing, testing, saving, deleting }

/// Form page to add or edit a Komga / Kavita manga server configuration.
class MangaServerEditorPage extends StatefulWidget {
  const MangaServerEditorPage({
    super.key,
    required this.mangaServerService,
    this.serverId,
  });

  final MangaServerService mangaServerService;
  final String? serverId;

  @override
  State<MangaServerEditorPage> createState() => _MangaServerEditorPageState();
}

class _MangaServerEditorPageState extends State<MangaServerEditorPage> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _apiKeyController = TextEditingController();
  final List<MangaServerUrlEntry> _urlEntries = <MangaServerUrlEntry>[];
  final List<MangaServerUrlEntry> _pendingDisposeEntries =
      <MangaServerUrlEntry>[];

  late String? _editingServerId = widget.serverId;
  MangaServerType _serverType = MangaServerType.komga;
  MangaServerAuthMode _authMode = MangaServerAuthMode.basic;
  bool _allowInsecureTls = false;
  bool _passwordVisible = false;
  bool _apiKeyVisible = false;
  String _cachedJwtToken = '';
  int _cachedJwtObtainedAtMs = 0;

  _EditorAction? _action;
  bool _failed = false;
  String? _message;
  String? _previewActiveUrl;
  bool _hasPreviewActiveOverride = false;
  Map<String, MangaServerEndpointProbeResult> _localProbeResults =
      const <String, MangaServerEndpointProbeResult>{};
  String? _lastSavedServerId;

  bool get _busy => _action != null;
  bool get _isEditing => _editingServerId != null && _editingServerId!.isNotEmpty;

  @override
  void initState() {
    super.initState();
    final id = _editingServerId;
    if (id != null && id.isNotEmpty) {
      final config = widget.mangaServerService.getConfig(id);
      if (config != null) {
        _serverType = config.profile.type;
        _authMode = config.profile.authMode;
        _allowInsecureTls = config.profile.allowInsecureTls;
        _nameController.text = config.profile.name;
        _usernameController.text = config.credentials.username;
        _passwordController.text = config.credentials.password;
        _apiKeyController.text = config.credentials.apiKey;
        _cachedJwtToken = config.credentials.jwtToken;
        _cachedJwtObtainedAtMs = config.credentials.jwtObtainedAtMs;
        _localProbeResults = widget.mangaServerService.lastProbeResultsFor(id);
        _lastSavedServerId = id;
        for (final url in config.profile.candidateServerUrls) {
          _urlEntries.add(MangaServerUrlEntry(initialText: url));
        }
      }
    }
    if (_urlEntries.isEmpty) {
      _urlEntries.add(MangaServerUrlEntry());
    }
    ServiceHostRegistry.instance.addListener(_onServiceHostsChanged);
    if (!identical(
      widget.mangaServerService.hostRegistry,
      ServiceHostRegistry.instance,
    )) {
      widget.mangaServerService.hostRegistry.addListener(
        _onServiceHostsChanged,
      );
    }
  }

  @override
  void didUpdateWidget(covariant MangaServerEditorPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(
      oldWidget.mangaServerService.hostRegistry,
      widget.mangaServerService.hostRegistry,
    )) {
      if (!identical(
        oldWidget.mangaServerService.hostRegistry,
        ServiceHostRegistry.instance,
      )) {
        oldWidget.mangaServerService.hostRegistry.removeListener(
          _onServiceHostsChanged,
        );
      }
      if (!identical(
        widget.mangaServerService.hostRegistry,
        ServiceHostRegistry.instance,
      )) {
        widget.mangaServerService.hostRegistry.addListener(
          _onServiceHostsChanged,
        );
      }
    }
  }

  void _onServiceHostsChanged() {
    if (mounted) {
      setState(() {
        _previewActiveUrl = null;
        _localProbeResults = const <String, MangaServerEndpointProbeResult>{};
      });
    }
  }

  @override
  void dispose() {
    ServiceHostRegistry.instance.removeListener(_onServiceHostsChanged);
    if (!identical(
      widget.mangaServerService.hostRegistry,
      ServiceHostRegistry.instance,
    )) {
      widget.mangaServerService.hostRegistry.removeListener(
        _onServiceHostsChanged,
      );
    }
    for (final entry in _urlEntries) {
      entry.dispose();
    }
    _urlEntries.clear();
    for (final entry in _pendingDisposeEntries) {
      entry.dispose();
    }
    _pendingDisposeEntries.clear();
    _nameController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _apiKeyController.dispose();
    super.dispose();
  }

  void _disposeEntriesAfterFrame(Iterable<MangaServerUrlEntry> entries) {
    final batch = entries.toList(growable: false);
    if (batch.isEmpty) return;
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
    final removed = <MangaServerUrlEntry>[];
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
        _urlEntries.add(MangaServerUrlEntry(initialText: target[i]));
      }
    }
    _disposeEntriesAfterFrame(removed);
  }

  List<String> _collectNonEmptyUrls() {
    return _urlEntries
        .map((e) => e.controller.text.trim())
        .where((u) => u.isNotEmpty)
        .toList(growable: false);
  }

  MangaServerCredentials _buildCredentials() {
    if (_serverType == MangaServerType.kavita) {
      return MangaServerCredentials(
        apiKey: _apiKeyController.text.trim(),
        jwtToken: _cachedJwtToken,
        jwtObtainedAtMs: _cachedJwtObtainedAtMs,
      );
    }
    if (_authMode == MangaServerAuthMode.apiKey) {
      return MangaServerCredentials(apiKey: _apiKeyController.text.trim());
    }
    return MangaServerCredentials(
      username: _usernameController.text.trim(),
      password: _passwordController.text,
    );
  }

  void _addUrlEntry() {
    if (_busy || _urlEntries.length >= MangaServerUrlList.defaultMaxEntries) {
      return;
    }
    setState(() {
      _urlEntries.add(MangaServerUrlEntry());
      _message = null;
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
      _message = null;
    });
    _disposeEntriesAfterFrame(<MangaServerUrlEntry>[removed]);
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
      _message = null;
    });
  }

  Future<void> _probeAllUrls() async {
    if (_busy) return;
    final urls = <String>[];
    final seen = <String>{};
    for (final entry in _urlEntries) {
      final trimmed = entry.controller.text.trim();
      if (trimmed.isEmpty) continue;
      final normalized = normalizeMangaServerBaseUrl(trimmed);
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
      _action = _EditorAction.probing;
      _failed = false;
      _message = '正在并发探测候选地址（超时 2 秒）…';
    });

    try {
      final report = await widget.mangaServerService.probeUrls(
        urls,
        serverType: _serverType,
        allowInsecureTls: _allowInsecureTls,
        serverId: _editingServerId,
        waitForAll: true,
      );
      if (!mounted) return;
      _localProbeResults = <String, MangaServerEndpointProbeResult>{
        for (final r in report.results) r.url: r,
      };
      _hasPreviewActiveOverride = true;
      if (report.hasReachable) {
        _previewActiveUrl = report.selectedUrl;
        _failed = false;
        _message = '探测完成 · 当前优先可用地址：${report.selectedUrl}';
      } else {
        _previewActiveUrl = null;
        _failed = true;
        _message = report.formatFailureMessage(
          serverType: _serverType,
          allowInsecureTls: _allowInsecureTls,
        );
      }
    } catch (e) {
      KazumiLogger().w('Manga server URL probe failed', error: e);
      if (mounted) {
        _hasPreviewActiveOverride = true;
        _previewActiveUrl = null;
        _failed = true;
        _message = e is MangaServerException ? e.message : '探测失败，请检查网络连接后重试。';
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
      _action = _EditorAction.testing;
      _failed = false;
      _message = '正在探测并验证 ${_serverType.displayName} 服务器…';
    });

    try {
      final outcome = await widget.mangaServerService.testAndSaveServer(
        id: _editingServerId,
        type: _serverType,
        name: _nameController.text,
        serverUrls: urls,
        authMode: _authMode,
        credentials: _buildCredentials(),
        allowInsecureTls: _allowInsecureTls,
      );
      if (!mounted) return;
      _editingServerId = outcome.profile.id;
      _lastSavedServerId = outcome.profile.id;
      _localProbeResults = widget.mangaServerService.lastProbeResultsFor(
        outcome.profile.id,
      );
      _syncUrlEntries(outcome.profile.candidateServerUrls);
      if (_nameController.text.trim().isEmpty) {
        _nameController.text = outcome.profile.name;
      }
      if (outcome.result.jwtToken.isNotEmpty) {
        _cachedJwtToken = outcome.result.jwtToken;
        _cachedJwtObtainedAtMs = DateTime.now().millisecondsSinceEpoch;
      }
      _hasPreviewActiveOverride = true;
      _previewActiveUrl = outcome.result.activeServerUrl;
      _failed = false;
      final accountPart = outcome.result.accountLabel.isNotEmpty
          ? ' · 身份：${outcome.result.accountLabel}'
          : '';
      _message =
          '连接成功并已保存 · 当前地址：${outcome.result.activeServerUrl}$accountPart · 发现 ${outcome.result.libraryCount} 个书库';
    } on MangaServerException catch (e) {
      KazumiLogger().w('Manga server connection test failed', error: e);
      if (mounted) {
        if (_editingServerId != null) {
          _localProbeResults = widget.mangaServerService.lastProbeResultsFor(
            _editingServerId!,
          );
        }
        _failed = true;
        _message = e.message;
      }
    } catch (e) {
      KazumiLogger().w('Manga server connection test failed', error: e);
      if (mounted) {
        _failed = true;
        _message = '连接失败，请检查服务器地址与认证凭据后重试。';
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
      _action = _EditorAction.saving;
      _failed = false;
      _message = null;
    });

    try {
      final saved = await widget.mangaServerService.saveServer(
        id: _editingServerId,
        type: _serverType,
        name: _nameController.text,
        serverUrls: urls,
        authMode: _authMode,
        credentials: _buildCredentials(),
        allowInsecureTls: _allowInsecureTls,
        activeServerUrl: _previewActiveUrl,
      );
      if (!mounted) return;
      _editingServerId = saved.id;
      _lastSavedServerId = saved.id;
      _syncUrlEntries(saved.candidateServerUrls);
      if (_nameController.text.trim().isEmpty) {
        _nameController.text = saved.name;
      }
      KazumiDialog.showToast(
        context: context,
        message: '「${saved.displayName}」配置已保存',
      );
    } catch (e) {
      KazumiLogger().w('Failed to save manga server config', error: e);
      if (mounted) {
        _failed = true;
        _message = e is MangaServerException ? e.message : '保存配置失败，请稍后重试。';
      }
    } finally {
      if (mounted) setState(() => _action = null);
    }
  }

  Future<void> _confirmDelete() async {
    final id = _editingServerId;
    if (_busy || id == null || id.isEmpty) return;
    final confirmed = await KazumiDialog.show<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.delete_outline_rounded),
        title: const Text('删除该漫画服务器？'),
        content: const Text('将移除本地保存的地址与认证凭据，不会影响远程服务器内容。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _action = _EditorAction.deleting);
    try {
      await widget.mangaServerService.deleteServer(id);
      if (!mounted) return;
      KazumiDialog.showToast(context: context, message: '服务器已删除');
      Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _action = null);
    }
  }

  void _openLibrary() {
    final targetId = _lastSavedServerId ?? _editingServerId;
    if (_busy || targetId == null || targetId.isEmpty) return;
    context.pushNamed(
      '/manga-servers/',
      arguments: MangaServerLibraryRouteArgs(initialServerId: targetId),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isProbing = _action == _EditorAction.probing;
    final isTesting = _action == _EditorAction.testing;
    final existingConfig = _editingServerId != null
        ? widget.mangaServerService.getConfig(_editingServerId!)
        : null;
    final activeServerUrl = _hasPreviewActiveOverride
        ? _previewActiveUrl
        : (existingConfig != null &&
                existingConfig.profile.activeServerUrl.isNotEmpty
            ? existingConfig.profile.activeServerUrl
            : null);
    final derivedUrls = widget.mangaServerService.deriveServerUrlsFromHosts(
      _collectNonEmptyUrls(),
    );

    final useApiKey = _serverType == MangaServerType.kavita ||
        _authMode == MangaServerAuthMode.apiKey;

    return PopScope(
      canPop: !_busy,
      child: SettingsDetailScaffold(
        title: Text(_isEditing ? '编辑漫画服务器' : '添加漫画服务器'),
        body: SyncPageBody(
          maxWidth: 640,
          children: [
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
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 18,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 8,
                      children: [
                        Text(
                          '服务器类型',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        ConnectedButtonGroup<MangaServerType>(
                          selected: _serverType,
                          onSelected: _busy
                              ? null
                              : (type) {
                                  if (type == _serverType) return;
                                  setState(() {
                                    _serverType = type;
                                    if (type == MangaServerType.kavita) {
                                      _authMode = MangaServerAuthMode.apiKey;
                                    }
                                    _localProbeResults = const {};
                                    _message = null;
                                  });
                                },
                          segments: const [
                            ButtonSegment<MangaServerType>(
                              value: MangaServerType.komga,
                              icon: Icon(Icons.auto_stories_rounded, size: 18),
                              label: Text('Komga'),
                            ),
                            ButtonSegment<MangaServerType>(
                              value: MangaServerType.kavita,
                              icon: Icon(Icons.menu_book_rounded, size: 18),
                              label: Text('Kavita'),
                            ),
                          ],
                        ),
                      ],
                    ),
                    TextFormField(
                      controller: _nameController,
                      enabled: !_busy,
                      textInputAction: TextInputAction.next,
                      decoration: InputDecoration(
                        labelText: '服务器名称',
                        hintText: _serverType == MangaServerType.komga
                            ? '例如：家里 Komga（留空默认 Komga）'
                            : '例如：NAS Kavita（留空默认 Kavita）',
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    MangaServerUrlList(
                      serverType: _serverType,
                      entries: _urlEntries,
                      activeServerUrl: activeServerUrl,
                      probeResults: _localProbeResults,
                      derivedServerUrls: derivedUrls,
                      onManageServiceHosts: () =>
                          context.pushNamed('/settings/service-hosts'),
                      probing: isProbing || isTesting,
                      enabled: !_busy,
                      onAdd: _addUrlEntry,
                      onRemove: _removeUrlEntry,
                      onMoveUp: (index) => _moveUrlEntry(index, index - 1),
                      onMoveDown: (index) => _moveUrlEntry(index, index + 1),
                      onProbeAll: _probeAllUrls,
                      onChanged: () {
                        if (_busy) return;
                        final shouldClearMessage = _message != null;
                        if (shouldClearMessage ||
                            widget.mangaServerService.hostRegistry.enabledHosts
                                .isNotEmpty) {
                          setState(() {
                            if (shouldClearMessage) {
                              _message = null;
                            }
                          });
                        }
                      },
                    ),
                    if (_serverType == MangaServerType.komga)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 8,
                        children: [
                          Text(
                            'Komga 认证方式',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          ConnectedButtonGroup<MangaServerAuthMode>(
                            selected: _authMode,
                            onSelected: _busy
                                ? null
                                : (mode) {
                                    setState(() {
                                      _authMode = mode;
                                      _message = null;
                                    });
                                  },
                            segments: const [
                              ButtonSegment<MangaServerAuthMode>(
                                value: MangaServerAuthMode.basic,
                                icon: Icon(Icons.person_outline_rounded, size: 18),
                                label: Text('账号密码'),
                              ),
                              ButtonSegment<MangaServerAuthMode>(
                                value: MangaServerAuthMode.apiKey,
                                icon: Icon(Icons.key_rounded, size: 18),
                                label: Text('API Key'),
                              ),
                            ],
                          ),
                        ],
                      )
                    else
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: colors.surfaceContainerHighest.withValues(
                            alpha: 0.5,
                          ),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.info_outline_rounded,
                              size: 18,
                              color: colors.primary,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Kavita 使用用户中心（3rd Party Clients / Auth Keys）生成的 API Key，客户端将自动通过 /api/Plugin/authenticate 换取 Bearer JWT。',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (!useApiKey) ...[
                      TextFormField(
                        controller: _usernameController,
                        enabled: !_busy,
                        textInputAction: TextInputAction.next,
                        autocorrect: false,
                        decoration: const InputDecoration(
                          labelText: '邮箱 / 用户名',
                          hintText: 'Komga 登录邮箱',
                          border: OutlineInputBorder(),
                        ),
                        validator: (value) {
                          if (useApiKey) return null;
                          if (value == null || value.trim().isEmpty) {
                            return '请输入 Komga 用户名或邮箱';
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
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            tooltip: _passwordVisible ? '隐藏密码' : '显示密码',
                            onPressed: _busy
                                ? null
                                : () => setState(
                                      () => _passwordVisible = !_passwordVisible,
                                    ),
                            icon: Icon(
                              _passwordVisible
                                  ? Icons.visibility_off_rounded
                                  : Icons.visibility_rounded,
                            ),
                          ),
                        ),
                        validator: (value) {
                          if (useApiKey) return null;
                          if (value == null || value.isEmpty) {
                            return '请输入 Komga 密码';
                          }
                          return null;
                        },
                      ),
                    ] else
                      TextFormField(
                        controller: _apiKeyController,
                        enabled: !_busy,
                        obscureText: !_apiKeyVisible,
                        textInputAction: TextInputAction.done,
                        autocorrect: false,
                        enableSuggestions: false,
                        onFieldSubmitted: (_) => _testAndSave(),
                        decoration: InputDecoration(
                          labelText: _serverType == MangaServerType.komga
                              ? 'Komga API Key（X-API-Key）'
                              : 'Kavita API Key',
                          hintText: _serverType == MangaServerType.komga
                              ? '在 Komga 账号设置中生成的 API Key'
                              : '在 Kavita 用户设置中生成的 Auth Key / API Key',
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            tooltip: _apiKeyVisible ? '隐藏 API Key' : '显示 API Key',
                            onPressed: _busy
                                ? null
                                : () => setState(
                                      () => _apiKeyVisible = !_apiKeyVisible,
                                    ),
                            icon: Icon(
                              _apiKeyVisible
                                  ? Icons.visibility_off_rounded
                                  : Icons.visibility_rounded,
                            ),
                          ),
                        ),
                        validator: (value) {
                          if (!useApiKey) return null;
                          if (value == null || value.trim().isEmpty) {
                            return '请输入有效的 API Key';
                          }
                          return null;
                        },
                      ),
                    Material(
                      color: colors.surfaceContainerHighest.withValues(
                        alpha: 0.35,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(
                          color: _allowInsecureTls
                              ? colors.error.withValues(alpha: 0.45)
                              : colors.outlineVariant.withValues(alpha: 0.5),
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: SwitchListTile(
                        value: _allowInsecureTls,
                        onChanged: _busy
                            ? null
                            : (val) => setState(() {
                                  _allowInsecureTls = val;
                                  _message = null;
                                }),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 4,
                        ),
                        title: const Text('允许不安全 TLS'),
                        subtitle: Text(
                          _allowInsecureTls
                              ? '已跳过 HTTPS 证书校验，仅建议用于可信局域网或自签证书环境。'
                              : '适用于局域网自签 HTTPS 证书（默认严格校验）。',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            StateActionButton(
              onPressed: _busy ? null : _testAndSave,
              text: isTesting
                  ? '正在连接 ${_serverType.displayName} 服务器…'
                  : '连接测试并保存',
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
                if (_lastSavedServerId != null &&
                    _lastSavedServerId!.isNotEmpty)
                  FilledButton.tonalIcon(
                    onPressed: _busy ? null : _openLibrary,
                    icon: const Icon(Icons.library_books_rounded, size: 18),
                    label: const Text('立即打开书库'),
                  ),
                if (_isEditing)
                  TextButton.icon(
                    onPressed: _busy ? null : _confirmDelete,
                    style: TextButton.styleFrom(
                      foregroundColor: colors.error,
                    ),
                    icon: const Icon(Icons.delete_outline_rounded, size: 18),
                    label: const Text('删除服务器'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
