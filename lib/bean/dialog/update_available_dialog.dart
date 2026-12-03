import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:kazumi/bean/dialog/dialog.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/services/update/update_models.dart';
import 'package:kazumi/utils/date_time.dart';
import 'package:kazumi/utils/format.dart';

/// Pops with `true` when the user confirms the update action, or `false`/`null`
/// when dismissed or deferred via「稍后」.
class UpdateAvailableDialog extends StatefulWidget {
  const UpdateAvailableDialog({
    super.key,
    required this.updateInfo,
    this.onDisableAutoUpdateChanged,
    this.isAndroidOverride,
  });

  final UpdateInfo updateInfo;

  /// Shows the auto-update opt-out checkbox when non-null.
  final ValueChanged<bool>? onDisableAutoUpdateChanged;

  /// Overrides platform detection (defaults to [Platform.isAndroid]).
  final bool? isAndroidOverride;

  @override
  State<UpdateAvailableDialog> createState() => _UpdateAvailableDialogState();
}

class _UpdateAvailableDialogState extends State<UpdateAvailableDialog> {
  final _notesController = ScrollController();
  var _disableAutoUpdate = false;

  bool get _isAndroid => widget.isAndroidOverride ?? Platform.isAndroid;

  @override
  void dispose() {
    _notesController.dispose();
    super.dispose();
  }

  void _closeDialog(BuildContext context, {bool? result}) {
    final route = ModalRoute.of(context);
    if (route != null &&
        route.settings.name == KazumiDialog.routeSettings.name) {
      KazumiDialog.dismiss<bool>(context: context, popWith: result);
    } else {
      Navigator.of(context).maybePop<bool>(result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final info = widget.updateInfo;
    final isAndroid = _isAndroid;

    return AlertDialog(
      constraints: const BoxConstraints(minWidth: 280, maxWidth: 440),
      insetPadding: const EdgeInsets.all(24),
      backgroundColor: colors.surfaceContainerHigh,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      clipBehavior: Clip.antiAlias,
      scrollable: true,
      titlePadding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
      title: _buildHeader(context),
      contentPadding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
      content: SizedBox(
        width: 392,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildSourceMetadata(context),
            if (info.isBelowMinSupportedVersion) ...[
              const SizedBox(height: 12),
              _buildMinVersionWarning(context),
            ],
            const SizedBox(height: 12),
            _buildReleaseNotes(context),
            if (!isAndroid) ...[
              const SizedBox(height: 12),
              _buildDesktopHint(context),
            ],
            if (widget.onDisableAutoUpdateChanged != null) ...[
              const SizedBox(height: 8),
              CheckboxListTile(
                value: _disableAutoUpdate,
                onChanged: (value) {
                  setState(() => _disableAutoUpdate = value ?? false);
                  widget.onDisableAutoUpdateChanged!(_disableAutoUpdate);
                },
                dense: true,
                visualDensity: VisualDensity.compact,
                controlAffinity: ListTileControlAffinity.leading,
                contentPadding: EdgeInsets.zero,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                title: Text('不再自动检查', style: theme.textTheme.bodyMedium),
              ),
            ],
          ],
        ),
      ),
      actionsPadding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
      actionsOverflowButtonSpacing: 8,
      actions: [
        TextButton(
          style: TextButton.styleFrom(minimumSize: const Size(64, 48)),
          onPressed: () => _closeDialog(context, result: false),
          child: const Text('稍后'),
        ),
        StateActionButton(
          onPressed: () => _closeDialog(context, result: true),
          icon:
              isAndroid ? Icons.download_rounded : Icons.open_in_new_rounded,
          text: isAndroid ? '下载更新' : '打开下载页',
        ),
      ],
    );
  }

  Widget _buildHeader(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final info = widget.updateInfo;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        StateIconBadge(
          icon: Icons.system_update_alt_rounded,
          size: 48,
          iconSize: 24,
          backgroundColor: colors.primaryContainer,
          foregroundColor: colors.onPrimaryContainer,
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '发现新版本',
                style: theme.textTheme.headlineSmall?.copyWith(
                  color: colors.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 6,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: colors.secondaryContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      info.versionDisplay,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: colors.onSecondaryContainer,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    '当前 ${info.currentVersion.displayString}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSourceMetadata(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final info = widget.updateInfo;
    final latency = info.sourceLatency;
    final sourceLabel = latency != null
        ? '更新源：${info.sourceHostLabel} (${latency.inMilliseconds} ms)'
        : '更新源：${info.sourceHostLabel}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 6,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: colors.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                formatBytes(info.fileSize),
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
            if (info.publishedAt.isNotEmpty)
              Text(
                formatDate(info.publishedAt),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Icon(
              Icons.dns_rounded,
              size: 14,
              color: colors.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                sourceLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildMinVersionWarning(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final minVersion = widget.updateInfo.minSupportedVersion.displayString;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.warning_amber_rounded,
            size: 18,
            color: colors.onErrorContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '当前版本低于最低支持版本 $minVersion，建议尽快更新',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onErrorContainer,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReleaseNotes(BuildContext context) {
    final theme = Theme.of(context);
    final maxHeight =
        (MediaQuery.sizeOf(context).height * 0.24).clamp(96.0, 200.0);
    final changelog = widget.updateInfo.changelog.trim();
    final notesText =
        changelog.isNotEmpty ? changelog : '本次更新未提供详细说明';

    return TonalCard(
      padding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Scrollbar(
          controller: _notesController,
          child: SingleChildScrollView(
            controller: _notesController,
            padding: const EdgeInsets.only(right: 12),
            child: Text(
              notesText,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopHint(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          Icons.info_outline_rounded,
          size: 16,
          color: colors.onSurfaceVariant,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            '桌面端将打开浏览器下载页面，请手动下载并更新',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}
