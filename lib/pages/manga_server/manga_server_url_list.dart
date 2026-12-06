import 'package:flutter/material.dart';
import 'package:kazumi/modules/manga_server/manga_server_models.dart';
import 'package:kazumi/services/manga_server/manga_server_network_utils.dart';
import 'package:kazumi/services/manga_server/manga_server_probe.dart';

class MangaServerUrlEntry {
  MangaServerUrlEntry({
    String? id,
    String initialText = '',
  })  : id = id ?? _nextId(),
        controller = TextEditingController(text: initialText);

  static int _idCounter = 0;

  static String _nextId() => 'manga_server_url_${++_idCounter}';

  final String id;
  final TextEditingController controller;

  String get text => controller.text;

  String? get normalizedUrl => normalizeMangaServerBaseUrl(controller.text);

  void dispose() {
    controller.dispose();
  }
}

/// Ordered candidate URL editor with priority reordering and concurrent probing
/// badges, mirroring `JellyfinServerUrlList`.
class MangaServerUrlList extends StatelessWidget {
  const MangaServerUrlList({
    super.key,
    required this.serverType,
    required this.entries,
    required this.onAdd,
    required this.onRemove,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onProbeAll,
    this.onChanged,
    this.activeServerUrl,
    this.probeResults = const <String, MangaServerEndpointProbeResult>{},
    this.derivedServerUrls = const <String>[],
    this.onManageServiceHosts,
    this.probing = false,
    this.enabled = true,
    this.maxEntries = defaultMaxEntries,
  });

  static const int defaultMaxEntries = 10;

  final MangaServerType serverType;
  final List<MangaServerUrlEntry> entries;
  final VoidCallback onAdd;
  final ValueChanged<int> onRemove;
  final ValueChanged<int> onMoveUp;
  final ValueChanged<int> onMoveDown;
  final VoidCallback onProbeAll;
  final VoidCallback? onChanged;
  final String? activeServerUrl;
  final Map<String, MangaServerEndpointProbeResult> probeResults;
  final List<String> derivedServerUrls;
  final VoidCallback? onManageServiceHosts;
  final bool probing;
  final bool enabled;
  final int maxEntries;

  String? get _normalizedActiveServerUrl {
    final raw = activeServerUrl?.trim() ?? '';
    if (raw.isEmpty) return null;
    return normalizeMangaServerBaseUrl(raw) ?? raw;
  }

  String _hintForIndex(int index) {
    if (index == 0) return serverType.defaultPortHint;
    if (index == 1) return serverType.secondaryHint;
    return serverType.publicHint;
  }

  String? _validateEntry(int index, String? value) {
    final trimmed = (value ?? '').trim();
    if (index == 0) {
      if (normalizeMangaServerBaseUrl(trimmed) == null) {
        return '请输入有效的主服务器地址（http:// 或 https://）';
      }
      return null;
    }

    if (trimmed.isEmpty) return null;

    final normalized = normalizeMangaServerBaseUrl(trimmed);
    if (normalized == null) {
      return '请输入完整的 http:// 或 https:// 地址';
    }

    for (var i = 0; i < index; i++) {
      final earlier = normalizeMangaServerBaseUrl(entries[i].controller.text);
      if (earlier != null && earlier == normalized) {
        return '该地址与上方候选地址重复';
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final activeUrl = _normalizedActiveServerUrl;
    final canAddMore = enabled && entries.length < maxEntries;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [
                  Text(
                    '服务器地址（按优先级探测）',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colors.onSurface,
                    ),
                  ),
                  Text(
                    '支持局域网、Tailscale 与公网多地址，按顺序自动探测切换',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            TextButton.icon(
              onPressed: enabled && !probing ? onProbeAll : null,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
              ),
              icon: probing
                  ? RepaintBoundary(
                      child: SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: colors.primary,
                        ),
                      ),
                    )
                  : const Icon(Icons.network_check_rounded, size: 18),
              label: Text(probing ? '探测中…' : '探测地址'),
            ),
          ],
        ),
        for (var i = 0; i < entries.length; i++)
          _MangaServerUrlRow(
            key: ValueKey<String>(entries[i].id),
            index: i,
            totalCount: entries.length,
            entry: entries[i],
            enabled: enabled,
            probing: probing,
            activeServerUrl: activeUrl,
            probeResults: probeResults,
            hintText: _hintForIndex(i),
            validator: (value) => _validateEntry(i, value),
            onChanged: onChanged,
            onMoveUp: () => onMoveUp(i),
            onMoveDown: () => onMoveDown(i),
            onRemove: () => onRemove(i),
          ),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              onPressed: canAddMore ? onAdd : null,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('添加候选地址'),
            ),
            if (entries.length >= maxEntries)
              Text(
                '最多支持 $maxEntries 个候选地址',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
          ],
        ),
        if (derivedServerUrls.isNotEmpty)
          _DerivedServiceHostSection(
            derivedServerUrls: derivedServerUrls,
            activeServerUrl: activeUrl,
            probeResults: probeResults,
            probing: probing,
            enabled: enabled,
            onManageServiceHosts: onManageServiceHosts,
          ),
      ],
    );
  }
}

/// 展示由全局「共享服务主机」自动派生的只读候选地址及探测状态。
class _DerivedServiceHostSection extends StatelessWidget {
  const _DerivedServiceHostSection({
    required this.derivedServerUrls,
    required this.activeServerUrl,
    required this.probeResults,
    required this.probing,
    required this.enabled,
    this.onManageServiceHosts,
  });

  final List<String> derivedServerUrls;
  final String? activeServerUrl;
  final Map<String, MangaServerEndpointProbeResult> probeResults;
  final bool probing;
  final bool enabled;
  final VoidCallback? onManageServiceHosts;

  MangaServerEndpointProbeResult? _probeResultFor(String url) {
    final normalized = normalizeMangaServerBaseUrl(url);
    if (normalized != null) {
      final byNormalized = probeResults[normalized];
      if (byNormalized != null) return byNormalized;
    }
    return probeResults[url];
  }

  bool _isActiveUrl(String url) {
    if (activeServerUrl == null || activeServerUrl!.isEmpty) return false;
    final normalized = normalizeMangaServerBaseUrl(url) ?? url.trim();
    return normalized.isNotEmpty && normalized == activeServerUrl;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: colors.outlineVariant.withValues(alpha: 0.65),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(
                Icons.dns_rounded,
                size: 16,
                color: colors.primary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '共享服务主机派生候选',
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colors.onSurface,
                  ),
                ),
              ),
              if (onManageServiceHosts != null)
                TextButton(
                  onPressed: enabled ? onManageServiceHosts : null,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('管理服务主机'),
                ),
            ],
          ),
          Text(
            '自动结合共享服务主机与上方端口/路径生成，按局域网 → Tailscale → 公网优先探测',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          for (final url in derivedServerUrls) _buildDerivedRow(context, url),
        ],
      ),
    );
  }

  Widget _buildDerivedRow(BuildContext context, String url) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isActive = _isActiveUrl(url);
    final probeResult = _probeResultFor(url);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: isActive
            ? colors.primaryContainer.withValues(alpha: 0.28)
            : colors.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isActive
              ? colors.primary.withValues(alpha: 0.55)
              : colors.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 6,
        children: [
          Text(
            url,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurface,
              fontWeight: isActive ? FontWeight.w600 : FontWeight.w400,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          if (isActive || probing || probeResult != null)
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (isActive)
                  _StatusPill(
                    label: '当前使用中',
                    icon: Icons.check_circle_rounded,
                    backgroundColor: colors.primary,
                    foregroundColor: colors.onPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                if (probing)
                  _ProbingPill(
                    backgroundColor: colors.secondaryContainer,
                    foregroundColor: colors.onSecondaryContainer,
                  )
                else if (probeResult != null)
                  _ProbeResultPill(result: probeResult),
              ],
            ),
        ],
      ),
    );
  }
}

class _MangaServerUrlRow extends StatelessWidget {
  const _MangaServerUrlRow({
    super.key,
    required this.index,
    required this.totalCount,
    required this.entry,
    required this.enabled,
    required this.probing,
    required this.activeServerUrl,
    required this.probeResults,
    required this.hintText,
    required this.validator,
    required this.onChanged,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onRemove,
  });

  final int index;
  final int totalCount;
  final MangaServerUrlEntry entry;
  final bool enabled;
  final bool probing;
  final String? activeServerUrl;
  final Map<String, MangaServerEndpointProbeResult> probeResults;
  final String hintText;
  final FormFieldValidator<String> validator;
  final VoidCallback? onChanged;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;
  final VoidCallback onRemove;

  MangaServerEndpointProbeResult? _probeResultFor(
    String rawText,
    String? normalizedUrl,
  ) {
    if (normalizedUrl != null) {
      final byNormalized = probeResults[normalizedUrl];
      if (byNormalized != null) return byNormalized;
    }
    if (rawText.isNotEmpty) {
      return probeResults[rawText];
    }
    return null;
  }

  bool _isActiveUrl(String? normalizedUrl) {
    if (activeServerUrl == null || activeServerUrl!.isEmpty) return false;
    return normalizedUrl != null &&
        normalizedUrl.isNotEmpty &&
        normalizedUrl == activeServerUrl;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isPrimary = index == 0;

    final urlField = TextFormField(
      controller: entry.controller,
      enabled: enabled,
      keyboardType: TextInputType.url,
      textInputAction: TextInputAction.next,
      autocorrect: false,
      onChanged: (_) => onChanged?.call(),
      decoration: InputDecoration(
        hintText: hintText,
        border: const OutlineInputBorder(),
        errorMaxLines: 3,
        isDense: true,
      ),
      validator: validator,
    );

    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: entry.controller,
      child: urlField,
      builder: (context, value, child) {
        final trimmedText = value.text.trim();
        final normalizedUrl = normalizeMangaServerBaseUrl(trimmedText);
        final isActive = _isActiveUrl(normalizedUrl);
        final probeResult = _probeResultFor(trimmedText, normalizedUrl);

        return Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
          decoration: BoxDecoration(
            color: isActive
                ? colors.primaryContainer.withValues(alpha: 0.28)
                : colors.surfaceContainerHighest.withValues(alpha: 0.4),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isActive
                  ? colors.primary.withValues(alpha: 0.55)
                  : colors.outlineVariant.withValues(alpha: 0.65),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _StatusPill(
                          label: isPrimary ? '主地址' : '候选 #${index + 1}',
                          backgroundColor: isPrimary
                              ? colors.secondaryContainer
                              : colors.surfaceContainerHigh,
                          foregroundColor: isPrimary
                              ? colors.onSecondaryContainer
                              : colors.onSurfaceVariant,
                          fontWeight:
                              isPrimary ? FontWeight.w600 : FontWeight.w500,
                        ),
                        if (isActive)
                          _StatusPill(
                            label: '当前使用中',
                            icon: Icons.check_circle_rounded,
                            backgroundColor: colors.primary,
                            foregroundColor: colors.onPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        if (probing && trimmedText.isNotEmpty)
                          _ProbingPill(
                            backgroundColor: colors.secondaryContainer,
                            foregroundColor: colors.onSecondaryContainer,
                          )
                        else if (probeResult != null)
                          _ProbeResultPill(result: probeResult),
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 2,
                    children: [
                      _CompactIconAction(
                        tooltip: '上移',
                        icon: Icons.arrow_upward_rounded,
                        onPressed: enabled && index > 0 ? onMoveUp : null,
                      ),
                      _CompactIconAction(
                        tooltip: '下移',
                        icon: Icons.arrow_downward_rounded,
                        onPressed: enabled && index < totalCount - 1
                            ? onMoveDown
                            : null,
                      ),
                      _CompactIconAction(
                        tooltip: '删除',
                        icon: Icons.delete_outline_rounded,
                        onPressed: enabled && totalCount > 1 ? onRemove : null,
                      ),
                    ],
                  ),
                ],
              ),
              child!,
            ],
          ),
        );
      },
    );
  }
}

class _CompactIconAction extends StatelessWidget {
  const _CompactIconAction({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: 18),
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({
    required this.label,
    required this.backgroundColor,
    required this.foregroundColor,
    this.icon,
    this.fontWeight = FontWeight.w500,
  });

  final String label;
  final Color backgroundColor;
  final Color foregroundColor;
  final IconData? icon;
  final FontWeight fontWeight;

  @override
  Widget build(BuildContext context) {
    final textStyle = Theme.of(context).textTheme.labelSmall?.copyWith(
          color: foregroundColor,
          fontWeight: fontWeight,
          height: 1.2,
        );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: foregroundColor),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              style: textStyle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

class _ProbingPill extends StatelessWidget {
  const _ProbingPill({
    required this.backgroundColor,
    required this.foregroundColor,
  });

  final Color backgroundColor;
  final Color foregroundColor;

  @override
  Widget build(BuildContext context) {
    final textStyle = Theme.of(context).textTheme.labelSmall?.copyWith(
          color: foregroundColor,
          fontWeight: FontWeight.w500,
          height: 1.2,
        );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          RepaintBoundary(
            child: SizedBox(
              width: 11,
              height: 11,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                color: foregroundColor,
              ),
            ),
          ),
          const SizedBox(width: 5),
          Text('探测中…', style: textStyle),
        ],
      ),
    );
  }
}

class _ProbeResultPill extends StatelessWidget {
  const _ProbeResultPill({required this.result});

  final MangaServerEndpointProbeResult result;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    switch (result.status) {
      case MangaServerEndpointStatus.reachable:
        final latencyText = result.latency != null
            ? ' · ${result.latency!.inMilliseconds}ms'
            : '';
        return _StatusPill(
          label: '可连接$latencyText',
          icon: Icons.check_circle_outline_rounded,
          backgroundColor:
              isDark ? const Color(0xFF1B3A24) : const Color(0xFFE6F4EA),
          foregroundColor:
              isDark ? const Color(0xFF81C995) : const Color(0xFF137333),
          fontWeight: FontWeight.w600,
        );
      case MangaServerEndpointStatus.timeout:
        return _StatusPill(
          label: '超时',
          icon: Icons.timer_off_outlined,
          backgroundColor:
              isDark ? const Color(0xFF452C0A) : const Color(0xFFFEF3C7),
          foregroundColor:
              isDark ? const Color(0xFFFCD34D) : const Color(0xFF92400E),
        );
      case MangaServerEndpointStatus.connectionRefused:
        return _StatusPill(
          label: '拒绝连接',
          icon: Icons.block_rounded,
          backgroundColor: colors.errorContainer,
          foregroundColor: colors.onErrorContainer,
        );
      case MangaServerEndpointStatus.certificateError:
        return _StatusPill(
          label: '证书错误',
          icon: Icons.gpp_bad_outlined,
          backgroundColor: colors.errorContainer,
          foregroundColor: colors.onErrorContainer,
        );
      case MangaServerEndpointStatus.dnsError:
        return _StatusPill(
          label: '无法解析地址',
          icon: Icons.dns_outlined,
          backgroundColor: colors.errorContainer,
          foregroundColor: colors.onErrorContainer,
        );
      case MangaServerEndpointStatus.networkError:
        return _StatusPill(
          label: '网络不可达',
          icon: Icons.wifi_off_rounded,
          backgroundColor: colors.errorContainer,
          foregroundColor: colors.onErrorContainer,
        );
      case MangaServerEndpointStatus.httpError:
        return _StatusPill(
          label: result.statusLabel,
          icon: Icons.error_outline_rounded,
          backgroundColor: colors.errorContainer,
          foregroundColor: colors.onErrorContainer,
        );
      case MangaServerEndpointStatus.identityMismatch:
        return _StatusPill(
          label: '身份不匹配',
          icon: Icons.gpp_maybe_outlined,
          backgroundColor: colors.errorContainer,
          foregroundColor: colors.onErrorContainer,
        );
      case MangaServerEndpointStatus.confirmationRequired:
        return _StatusPill(
          label: '需确认派生地址',
          icon: Icons.verified_user_outlined,
          backgroundColor:
              isDark ? const Color(0xFF452C0A) : const Color(0xFFFEF3C7),
          foregroundColor:
              isDark ? const Color(0xFFFCD34D) : const Color(0xFF92400E),
        );
      case MangaServerEndpointStatus.invalidUrl:
      case MangaServerEndpointStatus.unknownError:
        final label = result.reason.trim().isNotEmpty
            ? result.reason.trim()
            : result.statusLabel;
        return _StatusPill(
          label: label,
          icon: Icons.error_outline_rounded,
          backgroundColor: colors.errorContainer,
          foregroundColor: colors.onErrorContainer,
        );
    }
  }
}
