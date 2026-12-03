import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/widget/empty_state_widget.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/modules/local/local_history_item.dart';
import 'package:kazumi/pages/library/library_tab_state.dart';
import 'package:kazumi/pages/local/local_history_controller.dart';
import 'package:kazumi/pages/video/video_playback_args.dart';
import 'package:kazumi/services/local/local_media_picker_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/format.dart';

class LibraryLocalView extends StatefulWidget {
  const LibraryLocalView({
    super.key,
    required this.historyController,
    required this.pickerService,
    this.onBusyChanged,
  });

  final LocalHistoryController historyController;
  final LocalMediaPickerService pickerService;
  final ValueChanged<bool>? onBusyChanged;

  @override
  State<LibraryLocalView> createState() => LibraryLocalViewState();
}

class LibraryLocalViewState extends State<LibraryLocalView> {
  bool _hasDirectStorageAccess = true;
  bool _picking = false;
  bool _opening = false;
  bool _requestingAccess = false;
  bool _clearing = false;
  bool _lastNotifiedBusy = false;
  final Set<String> _deletingIds = <String>{};
  final Set<String> _dismissedIds = <String>{};

  bool get isBusy =>
      _clearing || _deletingIds.isNotEmpty || _picking || _opening;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.historyController.refresh();
    });
    if (Platform.isAndroid) {
      unawaited(_checkDirectStorageAccess());
    }
  }

  @override
  void didUpdateWidget(covariant LibraryLocalView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.historyController != widget.historyController) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        widget.historyController.refresh();
      });
    }
    if (oldWidget.pickerService != widget.pickerService && Platform.isAndroid) {
      unawaited(_checkDirectStorageAccess());
    }
  }

  void _setStateAndNotifyBusy(VoidCallback fn) {
    setState(fn);
    final nextBusy = isBusy;
    if (nextBusy != _lastNotifiedBusy) {
      _lastNotifiedBusy = nextBusy;
      widget.onBusyChanged?.call(nextBusy);
    }
  }

  Future<void> _checkDirectStorageAccess() async {
    final granted = await widget.pickerService.hasDirectStorageAccess();
    if (!mounted) return;
    setState(() => _hasDirectStorageAccess = granted);
  }

  Future<void> _requestStorageAccess() async {
    if (_requestingAccess || _picking || _opening) return;
    setState(() => _requestingAccess = true);
    try {
      final granted = await widget.pickerService.requestDirectStorageAccess();
      if (!mounted) return;
      setState(() => _hasDirectStorageAccess = granted);
      if (granted) {
        KazumiDialog.showToast(
          context: context,
          message: '已授予存储访问权限，将自动挂载同目录同名字幕',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _requestingAccess = false);
      }
    }
  }

  Future<void> _pickAndPlayVideo() async {
    if (_picking || _opening || _requestingAccess || _clearing) return;
    _setStateAndNotifyBusy(() => _picking = true);
    PickedLocalMedia? picked;
    try {
      picked = await widget.pickerService.pickVideo();
    } finally {
      if (mounted) {
        _setStateAndNotifyBusy(() => _picking = false);
      }
    }
    if (!mounted || picked == null) return;

    final existing = widget.historyController.findBySource(
      picked.uri,
      filePath: picked.filePath,
    );
    final playResume = GStorage.getSetting(SettingsKeys.playResume);
    final initialOffset =
        playResume && existing != null ? existing.lastPosition.inSeconds : 0;

    context.pushNamed(
      '/video/',
      arguments: LocalFileVideoPlaybackArgs(
        uri: picked.uri,
        title: picked.title,
        filePath: picked.filePath,
        isContentUri: picked.isContentUri,
        initialOffset: initialOffset,
        preferredSubtitlePath: existing?.lastSubtitlePath,
      ),
    );
  }

  Future<void> _openHistoryItem(LocalHistoryItem item) async {
    if (_picking || _opening || _clearing || _deletingIds.contains(item.id)) {
      return;
    }
    _setStateAndNotifyBusy(() => _opening = true);
    var accessible = false;
    try {
      accessible = await widget.pickerService.isMediaAccessible(
        item.uri,
        filePath: item.filePath,
      );
    } finally {
      if (mounted) {
        _setStateAndNotifyBusy(() => _opening = false);
      }
    }
    if (!mounted) return;
    if (!accessible) {
      KazumiDialog.showToast(
        context: context,
        message: '文件已移动、删除或访问权限已失效，请重新选择',
      );
      return;
    }

    final playResume = GStorage.getSetting(SettingsKeys.playResume);
    final initialOffset = playResume ? item.lastPosition.inSeconds : 0;

    context.pushNamed(
      '/video/',
      arguments: LocalFileVideoPlaybackArgs(
        uri: item.uri,
        title: item.title,
        filePath: item.filePath,
        isContentUri: item.isContentUri,
        initialOffset: initialOffset,
        preferredSubtitlePath: item.lastSubtitlePath,
      ),
    );
  }

  Future<bool> _confirmDeleteDialog(LocalHistoryItem item) async {
    final confirmed = await KazumiDialog.show<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除播放记录？'),
        content: Text('确定删除「${item.title}」的本地播放记录吗？不会删除视频文件。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _confirmAndDeleteItem(LocalHistoryItem item) async {
    if (_clearing || _opening || _picking || _deletingIds.contains(item.id)) {
      return;
    }
    final confirmed = await _confirmDeleteDialog(item);
    if (!confirmed || !mounted) return;
    await _executeDeleteItem(item);
  }

  Future<void> _executeDeleteItem(
    LocalHistoryItem item, {
    bool fromDismiss = false,
  }) async {
    if (_clearing || _deletingIds.contains(item.id)) return;
    _setStateAndNotifyBusy(() {
      _deletingIds.add(item.id);
      if (fromDismiss) {
        _dismissedIds.add(item.id);
      }
    });
    try {
      await widget.historyController.deleteItem(item.id);
      if (mounted) {
        KazumiDialog.showToast(context: context, message: '已删除播放记录');
      }
    } catch (_) {
      if (mounted) {
        KazumiDialog.showToast(context: context, message: '删除失败，请稍后重试');
      }
    } finally {
      if (mounted) {
        _setStateAndNotifyBusy(() {
          _deletingIds.remove(item.id);
          _dismissedIds.remove(item.id);
        });
      }
    }
  }

  Future<void> confirmClearAll() async {
    if (isBusy) return;
    final count = widget.historyController.items.length;
    if (count == 0) return;

    final confirmed = await KazumiDialog.show<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.delete_sweep_outlined),
        title: const Text('清空本地播放记录？'),
        content: Text('将删除全部 $count 条本地播放记录，不会删除视频文件。此操作无法撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('清空全部'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    _setStateAndNotifyBusy(() => _clearing = true);
    try {
      await widget.historyController.clearAll();
      if (mounted) {
        KazumiDialog.showToast(context: context, message: '已清空本地播放记录');
      }
    } catch (_) {
      if (mounted) {
        KazumiDialog.showToast(context: context, message: '清空失败，请稍后重试');
      }
    } finally {
      if (mounted) {
        _setStateAndNotifyBusy(() => _clearing = false);
      }
    }
  }

  String _formatDuration(Duration duration) {
    return durationToString(duration.isNegative ? Duration.zero : duration);
  }

  String _formatLastPlayedAt(DateTime timestamp, DateTime now) {
    final local = timestamp.toLocal();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = DateTime(today.year, today.month, today.day - 1);
    final date = DateTime(local.year, local.month, local.day);

    final hour = local.hour.toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');
    final time = '$hour:$minute';

    if (date == today) {
      return '今天 $time';
    }
    if (date == yesterday) {
      return '昨天 $time';
    }
    if (date.year == today.year) {
      return '${local.month}月${local.day}日 $time';
    }
    return '${local.year}年${local.month}月${local.day}日 $time';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.historyController,
      builder: (context, _) {
        final rawItems = widget.historyController.items;
        final items = _dismissedIds.isEmpty
            ? rawItems
            : rawItems
                .where((item) => !_dismissedIds.contains(item.id))
                .toList(growable: false);
        final now = DateTime.now();

        return LayoutBuilder(
          builder: (context, constraints) {
            final baseInset = constraints.maxWidth < 600 ? 16.0 : 24.0;
            final contentWidth =
                (constraints.maxWidth - baseInset * 2).clamp(0.0, 960.0);
            final horizontalInset = (constraints.maxWidth - contentWidth) / 2;

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalInset,
                    10,
                    horizontalInset,
                    8,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildActionBar(context, items.length),
                      if (Platform.isAndroid && !_hasDirectStorageAccess) ...[
                        const SizedBox(height: 8),
                        _buildStoragePermissionBanner(context),
                      ],
                    ],
                  ),
                ),
                if (items.isEmpty)
                  Expanded(
                    child: SafeArea(
                      top: false,
                      child: GeneralEmptyState(
                        icon: Icons.video_file_outlined,
                        title: '暂无本地播放记录',
                        actions: [
                          StateActionButton(
                            text: _picking ? '正在选择…' : '选择视频',
                            icon: Icons.folder_open_rounded,
                            onPressed: (_picking ||
                                    _opening ||
                                    _requestingAccess ||
                                    _clearing)
                                ? null
                                : _pickAndPlayVideo,
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  Expanded(
                    child: ListView.builder(
                      padding: EdgeInsets.fromLTRB(
                        horizontalInset,
                        4,
                        horizontalInset,
                        24 + MediaQuery.paddingOf(context).bottom,
                      ),
                      itemCount: items.length,
                      itemBuilder: (context, index) {
                        final item = items[index];
                        return Padding(
                          padding: EdgeInsets.only(
                            bottom: index == items.length - 1 ? 0 : 8,
                          ),
                          child: _buildHistoryRow(context, item, now),
                        );
                      },
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildActionBar(BuildContext context, int itemCount) {
    final colors = Theme.of(context).colorScheme;
    final pickDisabled = _picking || _opening || _requestingAccess || _clearing;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        FilledButton.icon(
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 44),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          ),
          onPressed: pickDisabled ? null : _pickAndPlayVideo,
          icon: const Icon(Icons.folder_open_rounded, size: 20),
          label: Text(_picking ? '正在选择…' : '选择视频'),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            runSpacing: 6,
            children: [
              _buildStatusPill(
                context,
                label: '$itemCount 条记录',
                backgroundColor: colors.surfaceContainerHigh,
                foregroundColor: colors.onSurfaceVariant,
              ),
              if (Platform.isAndroid && _hasDirectStorageAccess)
                _buildStatusPill(
                  context,
                  icon: Icons.check_circle_outline_rounded,
                  label: '存储已授权',
                  backgroundColor: colors.secondaryContainer,
                  foregroundColor: colors.onSecondaryContainer,
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildStatusPill(
    BuildContext context, {
    IconData? icon,
    required String label,
    required Color backgroundColor,
    required Color foregroundColor,
  }) {
    final theme = Theme.of(context);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 14, color: foregroundColor),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                color: foregroundColor,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStoragePermissionBanner(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final disabled = _requestingAccess || _picking || _opening;

    return Material(
      color: colors.tertiaryContainer,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: disabled ? null : _requestStorageAccess,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(
                Icons.folder_off_outlined,
                size: 18,
                color: colors.onTertiaryContainer,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '未授予存储权限，点此授权以自动挂载同名字幕',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.onTertiaryContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '去授权',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.onTertiaryContainer,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: colors.onTertiaryContainer,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHistoryRow(
    BuildContext context,
    LocalHistoryItem item,
    DateTime now,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final busy = _clearing ||
        _opening ||
        _picking ||
        _deletingIds.contains(item.id);

    final String progressText;
    if (item.durationMs > 0) {
      progressText =
          '${_formatDuration(item.lastPosition)} / ${_formatDuration(item.duration)}';
    } else if (item.lastPositionMs > 0) {
      progressText = '已播 ${_formatDuration(item.lastPosition)}';
    } else {
      progressText = '未记录时长';
    }

    final pathTail = formatLocalPathTail(item.filePath);
    final playedAtText = _formatLastPlayedAt(item.lastPlayedAt, now);
    final hasExternalSubtitle =
        item.lastSubtitlePath != null && item.lastSubtitlePath!.isNotEmpty;

    return Dismissible(
      key: ValueKey('local-history-${item.id}'),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(
          color: colors.errorContainer,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.delete_outline_rounded,
              size: 20,
              color: colors.onErrorContainer,
            ),
            const SizedBox(width: 6),
            Text(
              '删除',
              style: theme.textTheme.labelLarge?.copyWith(
                color: colors.onErrorContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
      confirmDismiss: (_) =>
          busy ? Future<bool>.value(false) : _confirmDeleteDialog(item),
      onDismissed: (_) =>
          unawaited(_executeDeleteItem(item, fromDismiss: true)),
      child: Material(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: busy ? null : () => _openHistoryItem(item),
          onLongPress: busy ? null : () => _confirmAndDeleteItem(item),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 4, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                _buildThumbnail(context, item),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        item.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          height: 1.25,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        pathTail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 5,
                        runSpacing: 3,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            progressText,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: item.lastPositionMs > 0
                                  ? colors.primary
                                  : colors.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          Text(
                            '·',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colors.onSurfaceVariant
                                  .withValues(alpha: 0.7),
                            ),
                          ),
                          Text(
                            playedAtText,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                          if (hasExternalSubtitle)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: colors.tertiaryContainer,
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(
                                '字幕',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colors.onTertiaryContainer,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 10,
                                  height: 1.25,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  icon: const Icon(Icons.delete_outline_rounded, size: 20),
                  tooltip: '删除记录',
                  onPressed: busy ? null : () => _confirmAndDeleteItem(item),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildThumbnail(BuildContext context, LocalHistoryItem item) {
    final colors = Theme.of(context).colorScheme;
    final formatBadge = extractLocalVideoFormatBadge(item.filePath, item.title);
    final hasDuration = item.durationMs > 0;
    final hasProgress = hasDuration && item.lastPositionMs > 0;

    return SizedBox(
      width: 96,
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                colors.surfaceContainerHighest,
                colors.secondaryContainer,
              ],
            ),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Center(
                child: Icon(
                  Icons.play_circle_outline_rounded,
                  size: 24,
                  color: colors.onSecondaryContainer,
                ),
              ),
              if (formatBadge != null)
                Positioned(
                  left: 4,
                  top: 4,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.62),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      formatBadge,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        height: 1.2,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                ),
              if (hasDuration)
                Positioned(
                  right: 4,
                  bottom: hasProgress ? 5 : 4,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.65),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      _formatDuration(item.duration),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 9,
                        fontWeight: FontWeight.w600,
                        height: 1.2,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
              if (hasProgress)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: LinearProgressIndicator(
                    value: item.progressRatio,
                    minHeight: 3,
                    backgroundColor: Colors.black.withValues(alpha: 0.32),
                    color: colors.primary,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
