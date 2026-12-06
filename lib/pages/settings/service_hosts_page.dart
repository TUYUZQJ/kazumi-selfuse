import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/network/service_host_migration.dart';
import 'package:kazumi/services/network/service_host_prober.dart';

/// 「我的服务主机」设置页：统一维护局域网 / Tailscale / 公网服务主机，
/// 供 Jellyfin、漫画服务器、更新源与弹幕服务按优先级自动派生候选地址。
class ServiceHostsPage extends StatefulWidget {
  const ServiceHostsPage({
    super.key,
    this.registry,
    this.prober,
    this.onImportFromSettings,
    this.targetsResolver,
  });

  static const String routePath = '/settings/service-hosts';

  final ServiceHostRegistry? registry;
  final ServiceHostProber? prober;
  final Future<int> Function()? onImportFromSettings;
  final List<ServiceProbeTarget> Function()? targetsResolver;

  @override
  State<ServiceHostsPage> createState() => _ServiceHostsPageState();
}

class _ServiceHostsPageState extends State<ServiceHostsPage> {
  late ServiceHostRegistry _registry;
  late ServiceHostProber _prober;

  bool _probing = false;
  CancelToken? _probeCancelToken;
  Set<String> _probingHostIds = const <String>{};
  bool _importing = false;
  bool _dialogOpen = false;
  String? _statusMessage;
  bool _statusIsError = false;
  Map<String, ServiceHostProbeSummary> _probeResults = const {};

  @override
  void initState() {
    super.initState();
    _registry = widget.registry ?? ServiceHostRegistry.instance;
    _prober = widget.prober ?? ServiceHostProber();
    _registry.addListener(_onRegistryChanged);
  }

  @override
  void didUpdateWidget(covariant ServiceHostsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextRegistry = widget.registry ?? ServiceHostRegistry.instance;
    final registryChanged = !identical(_registry, nextRegistry);
    final proberChanged = widget.prober != oldWidget.prober;
    if (registryChanged || proberChanged) {
      final activeToken = _probeCancelToken;
      _probeCancelToken = null;
      if (activeToken != null && !activeToken.isCancelled) {
        activeToken.cancel('widget_updated');
      }
      _probing = false;
      _probingHostIds = const <String>{};
    }
    if (registryChanged) {
      _registry.removeListener(_onRegistryChanged);
      _registry = nextRegistry;
      _registry.addListener(_onRegistryChanged);
      _probeResults = const {};
    }
    if (proberChanged) {
      _prober = widget.prober ?? ServiceHostProber();
    }
  }

  @override
  void dispose() {
    final activeToken = _probeCancelToken;
    _probeCancelToken = null;
    if (activeToken != null && !activeToken.isCancelled) {
      activeToken.cancel('page_disposed');
    }
    _registry.removeListener(_onRegistryChanged);
    super.dispose();
  }

  void _onRegistryChanged() {
    if (!mounted) {
      return;
    }
    // 清理已删除或已变更主机地址的旧探测结果，避免展示陈旧状态。
    final currentById = <String, ServiceHost>{
      for (final item in _registry.hosts) item.id: item,
    };
    final cleaned = <String, ServiceHostProbeSummary>{};
    for (final entry in _probeResults.entries) {
      final current = currentById[entry.key];
      if (current != null &&
          current.enabled &&
          current.host == entry.value.host.host) {
        cleaned[entry.key] = entry.value;
      }
    }
    setState(() {
      _probeResults = cleaned;
    });
  }

  List<ServiceProbeTarget> _resolveTargets() {
    final resolver =
        widget.targetsResolver ?? ServiceHostProber.resolveTargetsFromStorage;
    return resolver();
  }

  void _showStatusBanner(String message, {bool isError = false, bool toast = false}) {
    if (!mounted) {
      return;
    }
    setState(() {
      _statusMessage = message;
      _statusIsError = isError;
    });
    if (toast) {
      try {
        KazumiDialog.showToast(message: message, context: context);
      } catch (_) {
        // 测试环境无 ScaffoldMessenger 时静默降级为内联提示条。
      }
    }
  }

  Future<void> _openHostEditorDialog({ServiceHost? existing}) async {
    if (_dialogOpen) {
      return;
    }
    _dialogOpen = true;
    try {
      final saved = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => _ServiceHostEditorDialog(
          registry: _registry,
          existing: existing,
        ),
      );
      if (saved == true && mounted) {
        _showStatusBanner(existing == null ? '已添加服务主机' : '已更新服务主机');
      }
    } finally {
      _dialogOpen = false;
    }
  }

  Future<void> _confirmDeleteHost(ServiceHost host) async {
    if (_dialogOpen) {
      return;
    }
    _dialogOpen = true;
    bool? confirmed;
    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) {
          final colorScheme = Theme.of(dialogContext).colorScheme;
          return AlertDialog(
            title: const Text('删除服务主机'),
            content: Text(
              '确定要删除「${host.displayLabel}」（${host.host}）吗？各服务原有地址配置不会被修改。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: colorScheme.error,
                  foregroundColor: colorScheme.onError,
                ),
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('删除'),
              ),
            ],
          );
        },
      );
    } finally {
      _dialogOpen = false;
    }
    if (confirmed != true) {
      return;
    }
    try {
      await _registry.removeHost(host.id);
      if (!mounted) {
        return;
      }
      setState(() {
        _probeResults = Map<String, ServiceHostProbeSummary>.of(_probeResults)
          ..remove(host.id);
      });
      _showStatusBanner('已删除主机「${host.displayLabel}」');
    } catch (error) {
      _showStatusBanner('删除失败：$error', isError: true);
    }
  }

  Future<void> _toggleHostEnabled(ServiceHost host, bool enabled) async {
    try {
      await _registry.setHostEnabled(host.id, enabled);
      if (!enabled && mounted) {
        setState(() {
          _probeResults = Map<String, ServiceHostProbeSummary>.of(_probeResults)
            ..remove(host.id);
        });
      }
    } catch (error) {
      _showStatusBanner('更新状态失败：$error', isError: true);
    }
  }

  Future<void> _probeAllHosts() async {
    final hosts = _registry.hosts;
    final enabledHosts = hosts.where((h) => h.enabled).toList(growable: false);
    if (_probing || enabledHosts.isEmpty) {
      return;
    }
    final previousToken = _probeCancelToken;
    if (previousToken != null && !previousToken.isCancelled) {
      previousToken.cancel('superseded');
    }
    final cancelToken = CancelToken();
    _probeCancelToken = cancelToken;

    setState(() {
      _probing = true;
      _probingHostIds = enabledHosts.map((h) => h.id).toSet();
      _statusMessage = null;
      _statusIsError = false;
    });
    try {
      final targets = _resolveTargets();
      final results = await _prober.probeAllHosts(
        hosts,
        targets: targets,
        cancelToken: cancelToken,
      );
      if (!mounted || cancelToken.isCancelled) {
        return;
      }
      // 过滤探测期间已被修改/停用/删除的旧主机结果，避免错配到新编辑的地址上
      final currentById = <String, ServiceHost>{
        for (final item in _registry.hosts) item.id: item,
      };
      final filteredResults = <String, ServiceHostProbeSummary>{};
      for (final entry in results.entries) {
        final current = currentById[entry.key];
        if (current != null &&
            current.enabled &&
            current.host == entry.value.host.host) {
          filteredResults[entry.key] = entry.value;
        }
      }
      setState(() {
        _probing = false;
        _probingHostIds = const <String>{};
        _probeResults = filteredResults;
      });
      _showStatusBanner('已完成 ${filteredResults.length} 台主机的服务探测');
    } catch (error) {
      if (!mounted || cancelToken.isCancelled) {
        return;
      }
      setState(() {
        _probing = false;
        _probingHostIds = const <String>{};
      });
      _showStatusBanner('探测失败：$error', isError: true);
    } finally {
      if (identical(_probeCancelToken, cancelToken)) {
        _probeCancelToken = null;
      }
    }
  }

  Future<void> _importFromSettings() async {
    if (_importing) {
      return;
    }
    setState(() {
      _importing = true;
    });
    try {
      final importer = widget.onImportFromSettings ??
          () => importServiceHostsFromExistingSettings(registry: _registry);
      final added = await importer();
      if (!mounted) {
        return;
      }
      setState(() {
        _importing = false;
      });
      final message =
          added > 0 ? '已从现有服务配置导入 $added 台主机' : '未发现可导入的新主机';
      _showStatusBanner(message, toast: true);
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _importing = false;
      });
      _showStatusBanner('导入失败：$error', isError: true, toast: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final hosts = _registry.hosts;
    final enabledHosts = hosts.where((h) => h.enabled).toList(growable: false);
    final targets = _resolveTargets();
    final targetsByKind = <ManagedServiceKind, ServiceProbeTarget>{
      for (final target in targets) target.kind: target,
    };

    return SettingsDetailScaffold(
      title: const Text('我的服务主机'),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1000),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // 顶部说明卡片
              TonalCard(
                padding: const EdgeInsets.all(16),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.dns_rounded,
                      size: 22,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        '一处维护局域网 / Tailscale / 公网服务主机，Jellyfin、漫画服务器、更新源与弹幕服务会自动按「局域网 → Tailscale → 公网」派生候选地址。这里只配置主机（IP 或域名），端口与路径仍由各服务自己的设置决定。',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              // 操作按钮栏（使用 Wrap 保证窄屏与大字号不溢出）
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    key: const ValueKey<String>('service_hosts_add_button'),
                    onPressed: () => _openHostEditorDialog(),
                    icon: const Icon(Icons.add_rounded),
                    label: const Text('添加主机'),
                  ),
                  FilledButton.tonalIcon(
                    key: const ValueKey<String>('service_hosts_probe_button'),
                    onPressed: (_probing || enabledHosts.isEmpty)
                        ? null
                        : _probeAllHosts,
                    icon: _probing
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: colorScheme.onSecondaryContainer,
                            ),
                          )
                        : const Icon(Icons.network_check_rounded),
                    label: Text(_probing ? '探测中…' : '一键探测'),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey<String>('service_hosts_import_button'),
                    onPressed: _importing ? null : _importFromSettings,
                    icon: _importing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.file_download_outlined),
                    label: const Text('从现有配置导入'),
                  ),
                ],
              ),
              if (_statusMessage != null) ...[
                const SizedBox(height: 12),
                _StatusBanner(
                  message: _statusMessage!,
                  isError: _statusIsError,
                  onDismiss: () => setState(() => _statusMessage = null),
                ),
              ],
              const SizedBox(height: 16),
              if (hosts.isEmpty)
                _EmptyHostsCard(
                  importing: _importing,
                  onAdd: () => _openHostEditorDialog(),
                  onImport: _importFromSettings,
                )
              else
                for (var i = 0; i < hosts.length; i++) ...[
                  if (i > 0) const SizedBox(height: 12),
                  _ServiceHostCard(
                    host: hosts[i],
                    probing: _probing && _probingHostIds.contains(hosts[i].id),
                    probeSummary: _probeResults[hosts[i].id],
                    targetsByKind: targetsByKind,
                    onToggleEnabled: (value) =>
                        _toggleHostEnabled(hosts[i], value),
                    onEdit: () => _openHostEditorDialog(existing: hosts[i]),
                    onDelete: () => _confirmDeleteHost(hosts[i]),
                  ),
                ],
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({
    required this.message,
    required this.isError,
    required this.onDismiss,
  });

  final String message;
  final bool isError;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final background = isError
        ? colorScheme.errorContainer
        : colorScheme.secondaryContainer;
    final foreground = isError
        ? colorScheme.onErrorContainer
        : colorScheme.onSecondaryContainer;

    return Material(
      color: background,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Icon(
              isError
                  ? Icons.error_outline_rounded
                  : Icons.check_circle_outline_rounded,
              size: 18,
              color: foreground,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: theme.textTheme.bodyMedium?.copyWith(color: foreground),
              ),
            ),
            IconButton(
              tooltip: '关闭提示',
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.close_rounded, size: 18, color: foreground),
              onPressed: onDismiss,
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyHostsCard extends StatelessWidget {
  const _EmptyHostsCard({
    required this.importing,
    required this.onAdd,
    required this.onImport,
  });

  final bool importing;
  final VoidCallback onAdd;
  final VoidCallback onImport;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return TonalCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.dns_outlined,
                size: 28,
                color: colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '尚未配置服务主机',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '添加家里电脑的局域网 IP、Tailscale IP 或公网域名后，四项自建服务会自动按网络优先级派生候选地址；也可以直接扫描现有服务配置一键导入。',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: onAdd,
                icon: const Icon(Icons.add_rounded),
                label: const Text('添加主机'),
              ),
              OutlinedButton.icon(
                onPressed: importing ? null : onImport,
                icon: const Icon(Icons.file_download_outlined),
                label: const Text('从现有配置导入'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ServiceHostCard extends StatelessWidget {
  const _ServiceHostCard({
    required this.host,
    required this.probing,
    required this.probeSummary,
    required this.targetsByKind,
    required this.onToggleEnabled,
    required this.onEdit,
    required this.onDelete,
  });

  final ServiceHost host;
  final bool probing;
  final ServiceHostProbeSummary? probeSummary;
  final Map<ManagedServiceKind, ServiceProbeTarget> targetsByKind;
  final ValueChanged<bool> onToggleEnabled;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return TonalCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 头部第一行：类型徽章 + 展示标签 + 启用开关
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _HostTypeBadge(host: host),
                    Text(
                      host.displayLabel,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: host.enabled
                            ? colorScheme.onSurface
                            : colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Switch(
                value: host.enabled,
                onChanged: onToggleEnabled,
              ),
            ],
          ),
          const SizedBox(height: 6),
          // 头部第二行：纯主机地址（等宽字体） + 编辑 / 删除操作按钮
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Text(
                  host.host,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontFamily: 'monospace',
                    color: host.enabled
                        ? colorScheme.onSurfaceVariant
                        : colorScheme.onSurfaceVariant.withValues(alpha: 0.65),
                  ),
                ),
              ),
              IconButton(
                tooltip: '编辑主机',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.edit_outlined, size: 20),
                onPressed: onEdit,
              ),
              IconButton(
                tooltip: '删除主机',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.delete_outline_rounded,
                  size: 20,
                  color: colorScheme.error,
                ),
                onPressed: onDelete,
              ),
            ],
          ),
          const Divider(height: 20),
          // 底部服务探测状态区域
          _buildProbeSection(context),
        ],
      ),
    );
  }

  Widget _buildProbeSection(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    if (!host.enabled) {
      return Text(
        '已停用，不参与派生与探测',
        style: theme.textTheme.bodySmall?.copyWith(
          color: colorScheme.onSurfaceVariant,
        ),
      );
    }

    if (probing) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: colorScheme.primary,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '探测中…',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      );
    }

    if (probeSummary != null) {
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final kind in ManagedServiceKind.values)
            _buildProbedCell(
              context,
              kind: kind,
              cell: probeSummary!.cellFor(kind) ??
                  ServiceCellProbeResult(
                    kind: kind,
                    status: ServiceCellProbeStatus.notConfigured,
                  ),
            ),
        ],
      );
    }

    // 未探测前展示各服务当前配置的端口摘要
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final kind in ManagedServiceKind.values)
          _buildPreProbeCell(
            context,
            kind: kind,
            target: targetsByKind[kind],
          ),
      ],
    );
  }

  Widget _buildProbedCell(
    BuildContext context, {
    required ManagedServiceKind kind,
    required ServiceCellProbeResult cell,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final Color background;
    final Color foreground;
    switch (cell.status) {
      case ServiceCellProbeStatus.reachable:
        background = colorScheme.primaryContainer.withValues(alpha: 0.7);
        foreground = colorScheme.onPrimaryContainer;
      case ServiceCellProbeStatus.notConfigured:
        background = colorScheme.surfaceContainerHighest.withValues(alpha: 0.75);
        foreground = colorScheme.onSurfaceVariant;
      case ServiceCellProbeStatus.timeout:
      case ServiceCellProbeStatus.connectionRefused:
      case ServiceCellProbeStatus.certificateError:
      case ServiceCellProbeStatus.dnsError:
      case ServiceCellProbeStatus.httpError:
      case ServiceCellProbeStatus.networkError:
      case ServiceCellProbeStatus.unknownError:
        background = colorScheme.errorContainer.withValues(alpha: 0.75);
        foreground = colorScheme.onErrorContainer;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        '${kind.displayName}  ${cell.statusLabel}',
        style: theme.textTheme.labelMedium?.copyWith(
          color: foreground,
          fontWeight: cell.isReachable ? FontWeight.w600 : FontWeight.w500,
        ),
      ),
    );
  }

  Widget _buildPreProbeCell(
    BuildContext context, {
    required ManagedServiceKind kind,
    required ServiceProbeTarget? target,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final configured = target != null && target.configured && target.spec != null;
    final label = configured
        ? '${kind.displayName} ${target.spec!.summaryLabel}'
        : '${kind.displayName} — 未配置该服务';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: configured
            ? colorScheme.surfaceContainerHigh
            : colorScheme.surfaceContainerHighest.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelMedium?.copyWith(
          color: configured
              ? colorScheme.onSurface
              : colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _HostTypeBadge extends StatelessWidget {
  const _HostTypeBadge({required this.host});

  final ServiceHost host;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final type = host.effectiveType;

    final Color background;
    final Color foreground;
    switch (type) {
      case ServiceHostType.lan:
        background = colorScheme.primaryContainer;
        foreground = colorScheme.onPrimaryContainer;
      case ServiceHostType.tailscale:
        background = colorScheme.tertiaryContainer;
        foreground = colorScheme.onTertiaryContainer;
      case ServiceHostType.public:
        background = colorScheme.secondaryContainer;
        foreground = colorScheme.onSecondaryContainer;
    }

    final text = host.typeOverridden
        ? '${type.displayName} · 手动'
        : type.displayName;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        style: theme.textTheme.labelSmall?.copyWith(
          color: foreground,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _ServiceHostEditorDialog extends StatefulWidget {
  const _ServiceHostEditorDialog({
    required this.registry,
    this.existing,
  });

  final ServiceHostRegistry registry;
  final ServiceHost? existing;

  @override
  State<_ServiceHostEditorDialog> createState() =>
      _ServiceHostEditorDialogState();
}

class _ServiceHostEditorDialogState extends State<_ServiceHostEditorDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _hostController;
  late final TextEditingController _labelController;

  ServiceHostType? _manualType;
  String? _hostError;
  bool _saving = false;

  bool get _isEditing => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _hostController = TextEditingController(text: existing?.host ?? '');
    _labelController = TextEditingController(text: existing?.label ?? '');
    _manualType = existing != null && existing.typeOverridden
        ? existing.type
        : null;
  }

  @override
  void dispose() {
    _hostController.dispose();
    _labelController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _hostError = null;
    });
    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }

    final normalized = normalizeServiceHost(_hostController.text);
    if (normalized.isEmpty) {
      setState(() {
        _hostError = '主机地址格式无效';
      });
      return;
    }

    final existingId = widget.existing?.id;
    final duplicated = widget.registry.hosts.any(
      (item) => item.id != existingId && item.host == normalized,
    );
    if (duplicated) {
      setState(() {
        _hostError = '该主机地址已存在';
      });
      return;
    }

    setState(() {
      _saving = true;
    });
    try {
      if (_isEditing) {
        await widget.registry.updateHost(
          widget.existing!.id,
          host: normalized,
          label: _labelController.text.trim(),
          manualType: _manualType,
        );
      } else {
        await widget.registry.addHost(
          host: normalized,
          label: _labelController.text.trim(),
          manualType: _manualType,
        );
      }
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(true);
    } on FormatException catch (e) {
      if (!mounted) {
        return;
      }
      setState(() {
        _saving = false;
        _hostError = e.message;
      });
    } catch (e) {
      if (!mounted) {
        return;
      }
      setState(() {
        _saving = false;
        _hostError = '保存失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final rawInput = _hostController.text.trim();
    final normalizedPreview = normalizeServiceHost(rawInput);
    final autoType = normalizedPreview.isNotEmpty
        ? classifyServiceHost(normalizedPreview)
        : null;

    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        title: Text(_isEditing ? '编辑服务主机' : '添加服务主机'),
        content: SingleChildScrollView(
          child: SizedBox(
            width: 420,
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFormField(
                    key: const ValueKey<String>('service_host_input'),
                    controller: _hostController,
                    autofocus: !_isEditing,
                    maxLength: 253,
                    decoration: InputDecoration(
                      labelText: '主机地址（IP 或域名）',
                      hintText: '例如 192.168.1.10 或 100.64.1.2 或 nas.tail.ts.net',
                      border: const OutlineInputBorder(),
                      counterText: '',
                      errorText: _hostError,
                    ),
                  onChanged: (_) {
                    setState(() {
                      if (_hostError != null) {
                        _hostError = null;
                      }
                    });
                  },
                  validator: (value) {
                    final normalized = normalizeServiceHost(value ?? '');
                    if (normalized.isEmpty) {
                      return '请输入有效的主机地址（IP 或域名）';
                    }
                    final existingId = widget.existing?.id;
                    final duplicated = widget.registry.hosts.any(
                      (item) =>
                          item.id != existingId && item.host == normalized,
                    );
                    if (duplicated) {
                      return '该主机地址已存在';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 8),
                Text(
                  autoType != null
                      ? '自动识别类型：${autoType.displayName}'
                      : '自动识别类型：输入地址后自动判定',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: autoType != null
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant,
                  ),
                ),
                if (normalizedPreview.isNotEmpty &&
                    rawInput.toLowerCase() != normalizedPreview) ...[
                  const SizedBox(height: 4),
                  Text(
                    '保存时将自动提取纯主机：$normalizedPreview',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                  TextFormField(
                    key: const ValueKey<String>('service_host_label_input'),
                    controller: _labelController,
                    maxLength: 64,
                    decoration: const InputDecoration(
                      labelText: '标签名称（可选）',
                      hintText: '例如 家里电脑、Tailscale',
                      border: OutlineInputBorder(),
                      counterText: '',
                    ),
                  ),
                const SizedBox(height: 16),
                Text(
                  '网络类型',
                  style: theme.textTheme.labelLarge,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ChoiceChip(
                      label: const Text('自动识别'),
                      selected: _manualType == null,
                      onSelected: (_) => setState(() => _manualType = null),
                    ),
                    for (final type in ServiceHostType.values)
                      ChoiceChip(
                        label: Text(type.displayName),
                        selected: _manualType == type,
                        onSelected: (_) => setState(() => _manualType = type),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: _saving ? null : _submit,
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }
}
