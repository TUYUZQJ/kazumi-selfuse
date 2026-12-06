import 'package:flutter/material.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/pages/onboarding/onboarding_step_layout.dart';
import 'package:kazumi/services/update/update_source_prober.dart';

/// 首次引导页的应用更新配置步骤（对齐自建 update.json 更新语境）。
class UpdateSourceStep extends StatelessWidget {
  const UpdateSourceStep({
    super.key,
    required this.autoUpdateEnabled,
    required this.onAutoUpdateChanged,
    required this.primaryUrlController,
    required this.backupUrlController,
    this.primaryUrlError,
    this.backupUrlError,
    this.onSourceUrlChanged,
  });

  final bool autoUpdateEnabled;
  final ValueChanged<bool> onAutoUpdateChanged;
  final TextEditingController primaryUrlController;
  final TextEditingController backupUrlController;
  final String? primaryUrlError;
  final String? backupUrlError;
  final VoidCallback? onSourceUrlChanged;

  static const String primaryExampleUrl = 'http://192.168.1.10:8899';
  static const String backupExampleUrl = 'http://my-pc.tailxxxx.ts.net:8899';

  @override
  Widget build(BuildContext context) {
    return OnboardingStepLayout(
      leading: const OnboardingStepIcon(
        icon: Icons.system_update_rounded,
        shape: OnboardingIconShape.cookie,
      ),
      title: '配置应用更新',
      subtitle:
          '应用通过清单文件 update.json 检查更新，支持自建局域网 / Tailscale 服务或 GitHub 仓库清单；可现在填写，也可留空跳过。',
      child: RadioGroup<bool>(
        groupValue: autoUpdateEnabled,
        onChanged: (value) {
          if (value != null) onAutoUpdateChanged(value);
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _OptionCard(
              icon: Icons.cloud_sync_rounded,
              title: '应用内自动检查',
              description:
                  '启动时按优先级探测已配置的更新源（如局域网 → Tailscale），发现新版本后提示下载，不会静默安装。',
              value: true,
              selected: autoUpdateEnabled,
              recommended: true,
            ),
            const SizedBox(height: 12),
            _OptionCard(
              icon: Icons.pause_circle_outline_rounded,
              title: '暂不自动检查',
              description: '关闭启动自动检查，之后仍可在「设置 → 更新设置」中手动检查或随时开启。',
              value: false,
              selected: !autoUpdateEnabled,
            ),
            if (autoUpdateEnabled)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: _SourceUrlConfigCard(
                  primaryUrlController: primaryUrlController,
                  backupUrlController: backupUrlController,
                  primaryUrlError: primaryUrlError,
                  backupUrlError: backupUrlError,
                  onSourceUrlChanged: onSourceUrlChanged,
                ),
              ),
            const OnboardingHint(
              text: '留空可直接跳过，之后可在「设置 → 更新设置」中添加更多更新源、调整优先级或探测连通状态。',
            ),
          ],
        ),
      ),
    );
  }
}

class _SourceUrlConfigCard extends StatelessWidget {
  const _SourceUrlConfigCard({
    required this.primaryUrlController,
    required this.backupUrlController,
    required this.primaryUrlError,
    required this.backupUrlError,
    required this.onSourceUrlChanged,
  });

  final TextEditingController primaryUrlController;
  final TextEditingController backupUrlController;
  final String? primaryUrlError;
  final String? backupUrlError;
  final VoidCallback? onSourceUrlChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return TonalCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.link_rounded, size: 20, color: colors.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '更新源地址（可选）',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colors.onSurface,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '填写可访问 update.json 的 HTTP 目录地址（自动补全 /update.json）或完整清单地址，也兼容 GitHub 仓库清单。按从上到下优先级探测，先通先用；留空可直接跳过。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 14),
          _SourceUrlField(
            controller: primaryUrlController,
            priorityLabel: '主源 #1',
            isPrimary: true,
            caption: '优先探测（如局域网更新服务）',
            hintText: UpdateSourceStep.primaryExampleUrl,
            helperText:
                '支持目录地址（如 ${UpdateSourceStep.primaryExampleUrl}）或清单地址（如 .../update.json）',
            errorText: primaryUrlError,
            textInputAction: TextInputAction.next,
            onChanged: onSourceUrlChanged,
          ),
          const SizedBox(height: 14),
          _SourceUrlField(
            controller: backupUrlController,
            priorityLabel: '备用 #2',
            isPrimary: false,
            caption: '主源不可达时自动回退（可选）',
            hintText: UpdateSourceStep.backupExampleUrl,
            helperText:
                '可填 Tailscale 地址（如 ${UpdateSourceStep.backupExampleUrl}）或 GitHub 仓库清单地址',
            errorText: backupUrlError,
            textInputAction: TextInputAction.done,
            onChanged: onSourceUrlChanged,
          ),
        ],
      ),
    );
  }
}

class _SourceUrlField extends StatelessWidget {
  const _SourceUrlField({
    required this.controller,
    required this.priorityLabel,
    required this.isPrimary,
    required this.caption,
    required this.hintText,
    required this.helperText,
    required this.errorText,
    required this.textInputAction,
    required this.onChanged,
  });

  final TextEditingController controller;
  final String priorityLabel;
  final bool isPrimary;
  final String caption;
  final String hintText;
  final String helperText;
  final String? errorText;
  final TextInputAction textInputAction;
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        final trimmed = value.text.trim();
        final normalized = normalizeUpdateSourceUrl(trimmed);
        final isGitHubSource =
            normalized != null && isGitHubUpdateSourceUrl(normalized);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _SourcePill(
                  label: priorityLabel,
                  backgroundColor: isPrimary
                      ? colors.secondaryContainer
                      : colors.surfaceContainerHigh,
                  foregroundColor: isPrimary
                      ? colors.onSecondaryContainer
                      : colors.onSurfaceVariant,
                  fontWeight: isPrimary ? FontWeight.w600 : FontWeight.w500,
                ),
                if (normalized != null)
                  _SourcePill(
                    label: isGitHubSource ? 'GitHub 源' : '自建源',
                    backgroundColor: isGitHubSource
                        ? colors.tertiaryContainer
                        : colors.surfaceContainerHigh,
                    foregroundColor: isGitHubSource
                        ? colors.onTertiaryContainer
                        : colors.onSurfaceVariant,
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              caption,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            TextField(
              controller: controller,
              keyboardType: TextInputType.url,
              textInputAction: textInputAction,
              autocorrect: false,
              onChanged: (_) => onChanged?.call(),
              decoration: InputDecoration(
                hintText: hintText,
                helperText: errorText == null ? helperText : null,
                helperMaxLines: 3,
                errorText: errorText,
                errorMaxLines: 3,
                border: const OutlineInputBorder(),
                isDense: true,
                suffixIcon: value.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清空',
                        icon: const Icon(Icons.clear_rounded, size: 18),
                        onPressed: () {
                          controller.clear();
                          onChanged?.call();
                        },
                      ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _SourcePill extends StatelessWidget {
  const _SourcePill({
    required this.label,
    required this.backgroundColor,
    required this.foregroundColor,
    this.fontWeight = FontWeight.w500,
  });

  final String label;
  final Color backgroundColor;
  final Color foregroundColor;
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
      child: Text(label, style: textStyle),
    );
  }
}

class _OptionCard extends StatelessWidget {
  const _OptionCard({
    required this.icon,
    required this.title,
    required this.description,
    required this.value,
    required this.selected,
    this.recommended = false,
  });

  final IconData icon;
  final String title;
  final String description;
  final bool value;
  final bool selected;
  final bool recommended;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final foreground =
        selected ? colors.onSecondaryContainer : colors.onSurface;
    return AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 250),
      curve: Curves.easeInOutCubicEmphasized,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color:
            selected ? colors.secondaryContainer : colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(selected ? 20 : 28),
        border: Border.all(
          color: selected ? colors.secondary : Colors.transparent,
          width: 2,
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: RadioListTile<bool>(
          value: value,
          controlAffinity: ListTileControlAffinity.trailing,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          secondary: Icon(icon, size: 28, color: foreground),
          title: Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(title,
                  style: theme.textTheme.titleLarge?.copyWith(
                      color: foreground, fontWeight: FontWeight.w700)),
              if (recommended)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: ShapeDecoration(
                      color: colors.tertiaryContainer,
                      shape: const StadiumBorder()),
                  child: Text('推荐',
                      style: theme.textTheme.labelMedium
                          ?.copyWith(color: colors.onTertiaryContainer)),
                ),
            ],
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(description,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: selected ? foreground : colors.onSurfaceVariant,
                  height: 1.5,
                )),
          ),
        ),
      ),
    );
  }
}
