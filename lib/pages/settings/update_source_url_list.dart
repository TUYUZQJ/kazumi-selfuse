// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/update/update_source_prober.dart';

class UpdateSourceUrlEntry {
  UpdateSourceUrlEntry({
    String? id,
    String initialText = '',
  })  : id = id ?? _nextId(),
        controller = TextEditingController(text: initialText);

  static int _idCounter = 0;

  static String _nextId() => 'update_source_url_${++_idCounter}';

  final String id;
  final TextEditingController controller;

  String get text => controller.text;

  String? get normalizedUrl => normalizeUpdateSourceUrl(controller.text);

  void dispose() {
    controller.dispose();
  }
}

class UpdateSourceUrlList extends StatelessWidget {
  const UpdateSourceUrlList({
    super.key,
    required this.entries,
    required this.onAdd,
    required this.onRemove,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onProbeAll,
    required this.onSave,
    this.onChanged,
    this.activeSourceUrl,
    this.probeResults = const <String, UpdateSourceProbeResult>{},
    this.probing = false,
    this.hasUnsavedChanges = false,
    this.enabled = true,
    this.maxEntries = defaultMaxEntries,
    this.derivedSourceUrls = const <String>[],
    this.fallbackSourceUrls = const <String>[],
    this.onManageServiceHosts,
  });

  static const int defaultMaxEntries = 10;

  final List<UpdateSourceUrlEntry> entries;
  final VoidCallback onAdd;
  final ValueChanged<int> onRemove;
  final ValueChanged<int> onMoveUp;
  final ValueChanged<int> onMoveDown;
  final VoidCallback onProbeAll;
  final VoidCallback onSave;
  final VoidCallback? onChanged;
  final String? activeSourceUrl;
  final Map<String, UpdateSourceProbeResult> probeResults;
  final bool probing;
  final bool hasUnsavedChanges;
  final bool enabled;
  final int maxEntries;
  final List<String> derivedSourceUrls;
  final List<String> fallbackSourceUrls;
  final VoidCallback? onManageServiceHosts;

  String? get _normalizedActiveSourceUrl {
    final raw = activeSourceUrl?.trim() ?? '';
    if (raw.isEmpty) {
      return null;
    }
    return normalizeUpdateSourceUrl(raw) ?? raw;
  }

  String _hintForIndex(int index) {
    if (index == 0) {
      return 'http://192.168.1.10:8080/update.json';
    }
    if (index == 1) {
      return 'http://100.x.x.x:8080/update.json';
    }
    return 'http://host:port/update.json';
  }

  String? _validateEntry(int index, String? value) {
    final trimmed = (value ?? '').trim();
    if (trimmed.isEmpty) {
      return null;
    }

    final normalized = normalizeUpdateSourceUrl(trimmed);
    if (normalized == null) {
      return '请输入完整的 http:// 或 https:// 地址';
    }

    for (var i = 0; i < index; i++) {
      final earlier = normalizeUpdateSourceUrl(entries[i].controller.text);
      if (earlier != null && earlier == normalized) {
        return '该地址与上方更新源重复';
      }
    }

    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final activeUrl = _normalizedActiveSourceUrl;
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
                    '自建更新源地址（从上到下排列优先级）',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colors.onSurface,
                    ),
                  ),
                  Text(
                    '支持局域网 / Tailscale 自建目录、update.json 或 GitHub 仓库清单地址（自动兼容 Release 资产命名），优先使用靠前且可用的源',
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
              label: Text(
                probing
                    ? '探测中…'
                    : (probeResults.values.any((result) => !result.isReachable)
                          ? '重试'
                          : '探测更新源'),
              ),
            ),
          ],
        ),
        Text(
          '每次探测最多 ${defaultUpdateProbeTimeout.inSeconds} 秒，超时后自动重试一次。'
          '超时表示未在时限内完成请求；连接失败表示网络、DNS 或 TLS 等环节报错。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        if (fallbackSourceUrls.isNotEmpty) ...[
          Text('已使用内置默认更新源（${fallbackSourceUrls.length} 个），可在下方添加/调整'),
          for (final url in fallbackSourceUrls)
            _ReadOnlySourceUrlRow(
              url: url,
              isActive: url == activeUrl,
              probeResult: probeResults[url],
              probing: probing,
            ),
        ],
        for (var i = 0; i < entries.length; i++)
          _SourceUrlRow(
            key: ValueKey<String>(entries[i].id),
            index: i,
            totalCount: entries.length,
            entry: entries[i],
            enabled: enabled,
            probing: probing,
            activeSourceUrl: activeUrl,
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
              label: const Text('添加更新源'),
            ),
            if (hasUnsavedChanges)
              FilledButton.icon(
                onPressed: enabled ? onSave : null,
                icon: const Icon(Icons.save_rounded, size: 18),
                label: const Text('保存更新源'),
              )
            else
              FilledButton.tonalIcon(
                onPressed: enabled ? onSave : null,
                icon: const Icon(Icons.save_outlined, size: 18),
                label: const Text('保存更新源'),
              ),
            if (entries.length >= maxEntries)
              Text(
                '最多支持 $maxEntries 个更新源',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
          ],
        ),
        if (derivedSourceUrls.isNotEmpty)
          _DerivedSourceSection(
            derivedSourceUrls: derivedSourceUrls,
            activeSourceUrl: activeUrl,
            probeResults: probeResults,
            probing: probing,
            enabled: enabled,
            onManageServiceHosts: onManageServiceHosts,
          ),
      ],
    );
  }
}

/// 共享服务主机派生候选列表（只读预览，随主机注册表与自建源模板实时联动）。
class _DerivedSourceSection extends StatelessWidget {
  const _DerivedSourceSection({
    required this.derivedSourceUrls,
    required this.activeSourceUrl,
    required this.probeResults,
    required this.probing,
    required this.enabled,
    required this.onManageServiceHosts,
  });

  final List<String> derivedSourceUrls;
  final String? activeSourceUrl;
  final Map<String, UpdateSourceProbeResult> probeResults;
  final bool probing;
  final bool enabled;
  final VoidCallback? onManageServiceHosts;

  bool _isActive(String url) {
    if (activeSourceUrl == null || activeSourceUrl!.isEmpty) {
      return false;
    }
    final normalized = normalizeUpdateSourceUrl(url) ?? url.trim();
    return normalized.isNotEmpty && normalized == activeSourceUrl;
  }

  UpdateSourceProbeResult? _probeResultFor(String url) {
    final trimmed = url.trim();
    final normalized = normalizeUpdateSourceUrl(trimmed);
    if (normalized != null) {
      final byNormalized = probeResults[normalized];
      if (byNormalized != null) {
        return byNormalized;
      }
    }
    if (trimmed.isNotEmpty) {
      return probeResults[trimmed];
    }
    return null;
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
            children: [
              Icon(
                Icons.hub_outlined,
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
                TextButton.icon(
                  onPressed: enabled ? onManageServiceHosts : null,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.dns_outlined, size: 16),
                  label: const Text('管理服务主机'),
                ),
            ],
          ),
          Text(
            '按 局域网 → Tailscale → 公网 优先级与上方自建源自动合并探测',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          for (final url in derivedSourceUrls)
            _ReadOnlySourceUrlRow(
              url: url,
              isActive: _isActive(url),
              probeResult: _probeResultFor(url),
              probing: probing,
            ),
        ],
      ),
    );
  }
}

class _ReadOnlySourceUrlRow extends StatelessWidget {
  const _ReadOnlySourceUrlRow({
    required this.url,
    required this.isActive,
    required this.probeResult,
    required this.probing,
  });

  final String url;
  final bool isActive;
  final UpdateSourceProbeResult? probeResult;
  final bool probing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final hostType = ServiceHostRegistry.instance.effectiveTypeForHost(url);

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
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _StatusPill(
                label: hostType.displayName,
                backgroundColor: colors.secondaryContainer,
                foregroundColor: colors.onSecondaryContainer,
              ),
              if (isActive)
                _StatusPill(
                  label: '当前可用',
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
                _ProbeResultPill(result: probeResult!),
            ],
          ),
          Text(
            url,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurface,
            ),
          ),
          if (!probing && probeResult != null)
            _ProbeDiagnostics(result: probeResult!),
        ],
      ),
    );
  }
}

class _SourceUrlRow extends StatelessWidget {
  const _SourceUrlRow({
    super.key,
    required this.index,
    required this.totalCount,
    required this.entry,
    required this.enabled,
    required this.probing,
    required this.activeSourceUrl,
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
  final UpdateSourceUrlEntry entry;
  final bool enabled;
  final bool probing;
  final String? activeSourceUrl;
  final Map<String, UpdateSourceProbeResult> probeResults;
  final String hintText;
  final FormFieldValidator<String> validator;
  final VoidCallback? onChanged;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;
  final VoidCallback onRemove;

  UpdateSourceProbeResult? _probeResultFor(
    String rawText,
    String? normalizedUrl,
  ) {
    if (normalizedUrl != null) {
      final byNormalized = probeResults[normalizedUrl];
      if (byNormalized != null) {
        return byNormalized;
      }
    }
    if (rawText.isNotEmpty) {
      return probeResults[rawText];
    }
    return null;
  }

  bool _isActiveUrl(String? normalizedUrl) {
    if (activeSourceUrl == null || activeSourceUrl!.isEmpty) {
      return false;
    }
    return normalizedUrl != null &&
        normalizedUrl.isNotEmpty &&
        normalizedUrl == activeSourceUrl;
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
      textInputAction:
          index < totalCount - 1 ? TextInputAction.next : TextInputAction.done,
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
        final normalizedUrl = normalizeUpdateSourceUrl(trimmedText);
        final isActive = _isActiveUrl(normalizedUrl);
        final probeResult = _probeResultFor(trimmedText, normalizedUrl);
        final isGitHubSource =
            normalizedUrl != null && isGitHubUpdateSourceUrl(normalizedUrl);
        final canDeleteOrClear =
            enabled && (totalCount > 1 || value.text.isNotEmpty);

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
                          label: isPrimary ? '主源 #1' : '备用 #${index + 1}',
                          backgroundColor: isPrimary
                              ? colors.secondaryContainer
                              : colors.surfaceContainerHigh,
                          foregroundColor: isPrimary
                              ? colors.onSecondaryContainer
                              : colors.onSurfaceVariant,
                          fontWeight:
                              isPrimary ? FontWeight.w600 : FontWeight.w500,
                        ),
                        if (normalizedUrl != null)
                          _StatusPill(
                            label: isGitHubSource ? 'GitHub 源' : '自建源',
                            backgroundColor: isGitHubSource
                                ? colors.tertiaryContainer
                                : colors.surfaceContainerHigh,
                            foregroundColor: isGitHubSource
                                ? colors.onTertiaryContainer
                                : colors.onSurfaceVariant,
                          ),
                        if (isActive)
                          _StatusPill(
                            label: '当前可用',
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
                        tooltip: totalCount > 1 ? '删除' : '清空',
                        icon: Icons.delete_outline_rounded,
                        onPressed: canDeleteOrClear ? onRemove : null,
                      ),
                    ],
                  ),
                ],
              ),
              child!,
              if (!probing && probeResult != null)
                _ProbeDiagnostics(result: probeResult),
            ],
          ),
        );
      },
    );
  }
}

class _ProbeDiagnostics extends StatelessWidget {
  const _ProbeDiagnostics({required this.result});

  final UpdateSourceProbeResult result;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final details = [
      result.statusCode == null ? 'HTTP —' : 'HTTP ${result.statusCode}',
      result.latency == null ? '耗时 —' : '${result.latency!.inMilliseconds} ms',
      if (result.attempts > 1) '已重试 1 次',
      if (!result.isReachable) result.reason.trim(),
    ];
    return Text(
      details.join(' · '),
      style: theme.textTheme.bodySmall?.copyWith(
        color: result.isReachable ? colors.onSurfaceVariant : colors.error,
      ),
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

  final UpdateSourceProbeResult result;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    switch (result.status) {
      case UpdateSourceProbeStatus.reachable:
        final parts = <String>['可连接'];
        if (result.manifest != null) {
          parts.add(result.manifest!.appVersion.displayString);
        }
        return _StatusPill(
          label: parts.join(' · '),
          icon: Icons.check_circle_outline_rounded,
          backgroundColor:
              isDark ? const Color(0xFF1B3A24) : const Color(0xFFE6F4EA),
          foregroundColor:
              isDark ? const Color(0xFF81C995) : const Color(0xFF137333),
          fontWeight: FontWeight.w600,
        );
      case UpdateSourceProbeStatus.timeout:
        return _StatusPill(
          label: '超时',
          icon: Icons.timer_off_outlined,
          backgroundColor:
              isDark ? const Color(0xFF452C0A) : const Color(0xFFFEF3C7),
          foregroundColor:
              isDark ? const Color(0xFFFCD34D) : const Color(0xFF92400E),
        );
      case UpdateSourceProbeStatus.invalidManifest:
        return _StatusPill(
          label: '清单无效',
          icon: Icons.description_outlined,
          backgroundColor: colors.errorContainer,
          foregroundColor: colors.onErrorContainer,
        );
      case UpdateSourceProbeStatus.connectionRefused:
        return _StatusPill(
          label: result.statusLabel,
          icon: Icons.block_rounded,
          backgroundColor: colors.errorContainer,
          foregroundColor: colors.onErrorContainer,
        );
      case UpdateSourceProbeStatus.certificateError:
        return _StatusPill(
          label: result.statusLabel,
          icon: Icons.gpp_bad_outlined,
          backgroundColor: colors.errorContainer,
          foregroundColor: colors.onErrorContainer,
        );
      case UpdateSourceProbeStatus.dnsError:
        return _StatusPill(
          label: result.statusLabel,
          icon: Icons.dns_outlined,
          backgroundColor: colors.errorContainer,
          foregroundColor: colors.onErrorContainer,
        );
      case UpdateSourceProbeStatus.networkError:
        return _StatusPill(
          label: result.statusLabel,
          icon: Icons.wifi_off_rounded,
          backgroundColor: colors.errorContainer,
          foregroundColor: colors.onErrorContainer,
        );
      case UpdateSourceProbeStatus.invalidUrl:
        return _StatusPill(
          label: result.statusLabel,
          icon: Icons.link_off_rounded,
          backgroundColor: colors.errorContainer,
          foregroundColor: colors.onErrorContainer,
        );
      case UpdateSourceProbeStatus.httpError:
      case UpdateSourceProbeStatus.unknownError:
        return _StatusPill(
          label: result.statusLabel,
          icon: Icons.error_outline_rounded,
          backgroundColor: colors.errorContainer,
          foregroundColor: colors.onErrorContainer,
        );
    }
  }
}
