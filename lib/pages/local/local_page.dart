import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/widget/split_list_row.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/modules/local/local_history_item.dart';
import 'package:kazumi/pages/local/local_history_controller.dart';
import 'package:kazumi/pages/video/video_playback_args.dart';
import 'package:kazumi/services/local/local_media_picker_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/format.dart';
import 'package:path/path.dart' as p;

class LocalPage extends StatefulWidget {
  const LocalPage({
    super.key,
    required this.historyController,
    required this.pickerService,
  });

  final LocalHistoryController historyController;
  final LocalMediaPickerService pickerService;

  @override
  State<LocalPage> createState() => _LocalPageState();
}

class _LocalPageState extends State<LocalPage> {
  bool _hasDirectStorageAccess = true;
  bool _picking = false;
  bool _opening = false;
  bool _requestingAccess = false;
  bool _clearing = false;
  final Set<String> _deletingIds = <String>{};

  @override
  void initState() {
    super.initState();
    widget.historyController.refresh();
    if (Platform.isAndroid) {
      _checkDirectStorageAccess();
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
    if (_picking || _opening || _requestingAccess) return;
    setState(() => _picking = true);
    PickedLocalMedia? picked;
    try {
      picked = await widget.pickerService.pickVideo();
    } finally {
      if (mounted) {
        setState(() => _picking = false);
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
    setState(() => _opening = true);
    var accessible = false;
    try {
      accessible = await widget.pickerService.isMediaAccessible(
        item.uri,
        filePath: item.filePath,
      );
    } finally {
      if (mounted) {
        setState(() => _opening = false);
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

  Future<void> _deleteItem(LocalHistoryItem item) async {
    if (_clearing || _deletingIds.contains(item.id)) return;
    setState(() => _deletingIds.add(item.id));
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
        setState(() => _deletingIds.remove(item.id));
      }
    }
  }

  Future<void> _confirmClearAll() async {
    if (_clearing || _deletingIds.isNotEmpty) return;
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

    setState(() => _clearing = true);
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
        setState(() => _clearing = false);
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
        final items = widget.historyController.items;
        final hasItems = items.isNotEmpty;
        final now = DateTime.now();

        return Scaffold(
          appBar: SysAppBar(
            title: const Text('本地播放'),
            actions: [
              IconButton(
                tooltip: '本地漫画',
                icon: const Icon(Icons.menu_book_outlined),
                onPressed: () => context.pushNamed('/manga/'),
              ),
              if (hasItems)
                IconButton(
                  tooltip: '清空记录',
                  icon: const Icon(Icons.delete_sweep_outlined),
                  onPressed: _clearing || _deletingIds.isNotEmpty
                      ? null
                      : _confirmClearAll,
                ),
            ],
          ),
          floatingActionButton: hasItems ? _buildPickVideoFab(context) : null,
          body: SafeArea(
            top: false,
            bottom: false,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final baseInset = constraints.maxWidth < 600 ? 16.0 : 24.0;
                final contentWidth =
                    (constraints.maxWidth - baseInset * 2).clamp(0.0, 960.0);
                final horizontalInset =
                    (constraints.maxWidth - contentWidth) / 2;
                final bottomPadding = (hasItems ? 88.0 : 24.0) +
                    MediaQuery.paddingOf(context).bottom;

                return CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        horizontalInset,
                        hasItems ? 12 : 16,
                        horizontalInset,
                        0,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (hasItems)
                              _buildCompactHeroBar(context)
                            else
                              _buildHeroCard(context),
                            if (Platform.isAndroid &&
                                !_hasDirectStorageAccess) ...[
                              const SizedBox(height: 10),
                              _buildStoragePermissionBanner(context),
                            ],
                            SizedBox(height: hasItems ? 16 : 24),
                            _buildHistoryHeader(context, items.length),
                            const SizedBox(height: 12),
                          ],
                        ),
                      ),
                    ),
                    if (!hasItems)
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          horizontalInset,
                          0,
                          horizontalInset,
                          bottomPadding,
                        ),
                        sliver: SliverToBoxAdapter(
                          child: _buildEmptyState(context),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          horizontalInset,
                          0,
                          horizontalInset,
                          bottomPadding,
                        ),
                        sliver: SliverList.builder(
                          itemCount: items.length,
                          itemBuilder: (context, index) {
                            final tile = _buildHistoryItemTile(
                              context,
                              items[index],
                              splitListRowRadius(
                                first: index == 0,
                                last: index == items.length - 1,
                              ),
                              now,
                            );
                            if (index == 0) {
                              return tile;
                            }
                            return Padding(
                              padding:
                                  const EdgeInsets.only(top: splitListRowGap),
                              child: tile,
                            );
                          },
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  Widget _buildPickVideoFab(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final disabled = _picking || _opening || _requestingAccess;

    return FloatingActionButton.extended(
      tooltip: '选择视频',
      onPressed: disabled ? null : _pickAndPlayVideo,
      backgroundColor: disabled ? colors.surfaceContainerHighest : null,
      foregroundColor: disabled ? colors.onSurfaceVariant : null,
      elevation: disabled ? 0 : null,
      icon: _picking
          ? SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: colors.onSurfaceVariant,
              ),
            )
          : const Icon(Icons.video_library_outlined),
      label: const Text('选择视频'),
    );
  }

  Widget _buildHeroCard(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final textTheme = theme.textTheme;

    return Material(
      color: colors.primaryContainer,
      borderRadius: BorderRadius.circular(24),
      clipBehavior: Clip.none,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    color: colors.primary,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Icon(
                    Icons.video_library_rounded,
                    color: colors.onPrimary,
                    size: 28,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '打开本地视频',
                        style: textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: colors.onPrimaryContainer,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '支持 MKV、MP4、AVI、TS、M2TS 等格式，自动挂载同目录同名 .ass / .srt 字幕',
                        style: textTheme.bodyMedium?.copyWith(
                          color:
                              colors.onPrimaryContainer.withValues(alpha: 0.85),
                          height: 1.45,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: (_picking || _opening || _requestingAccess)
                  ? null
                  : _pickAndPlayVideo,
              icon: const Icon(Icons.folder_open_rounded),
              label: const Text('选择视频文件'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCompactHeroBar(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final textTheme = theme.textTheme;

    return Material(
      color: colors.primaryContainer,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.none,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: colors.primary,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                Icons.video_library_rounded,
                color: colors.onPrimary,
                size: 22,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '打开本地视频',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: colors.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '支持 MKV / MP4 / TS · 自动挂载字幕',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodySmall?.copyWith(
                      color: colors.onPrimaryContainer.withValues(alpha: 0.85),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            FilledButton.tonal(
              style: FilledButton.styleFrom(
                backgroundColor:
                    colors.onPrimaryContainer.withValues(alpha: 0.12),
                foregroundColor: colors.onPrimaryContainer,
                disabledBackgroundColor:
                    colors.onPrimaryContainer.withValues(alpha: 0.06),
                disabledForegroundColor:
                    colors.onPrimaryContainer.withValues(alpha: 0.38),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                minimumSize: const Size(0, 36),
              ),
              onPressed: (_picking || _opening || _requestingAccess)
                  ? null
                  : _pickAndPlayVideo,
              child: const Text('打开'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStoragePermissionBanner(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Material(
      color: colors.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.none,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(
              Icons.subtitles_outlined,
              color: colors.primary,
              size: 20,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '未授予存储权限，仍可手动选字幕；授权后可自动挂载同名字幕',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                  height: 1.35,
                ),
              ),
            ),
            const SizedBox(width: 10),
            FilledButton.tonal(
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                minimumSize: const Size(0, 36),
              ),
              onPressed: (_requestingAccess || _picking || _opening)
                  ? null
                  : _requestStorageAccess,
              child: const Text('授予权限'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHistoryHeader(BuildContext context, int count) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                '最近播放',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: colors.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              '$count 项',
              style: theme.textTheme.labelMedium?.copyWith(
                color: colors.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              StateIconBadge(
                icon: Icons.movie_outlined,
                size: 76,
                iconSize: 34,
                backgroundColor: colors.secondaryContainer,
                foregroundColor: colors.onSecondaryContainer,
              ),
              const SizedBox(height: 20),
              Text(
                '暂无本地播放记录',
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: colors.onSurface,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '选择本地视频播放后会自动记录在这里',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHistoryItemTile(
    BuildContext context,
    LocalHistoryItem item,
    BorderRadius borderRadius,
    DateTime now,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final busy = _clearing || _opening || _deletingIds.contains(item.id);

    final String progressText;
    if (item.durationMs > 0) {
      progressText =
          '${_formatDuration(item.lastPosition)} / ${_formatDuration(item.duration)}';
    } else if (item.lastPositionMs > 0) {
      progressText = '看到 ${_formatDuration(item.lastPosition)}';
    } else {
      progressText = '上次打开';
    }

    final hasExternalSubtitle =
        item.lastSubtitlePath != null && item.lastSubtitlePath!.isNotEmpty;
    final pathHint = (item.filePath != null && item.filePath!.isNotEmpty)
        ? p.dirname(item.filePath!)
        : '系统文件';
    final playedAtText = _formatLastPlayedAt(item.lastPlayedAt, now);

    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: borderRadius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: busy ? null : () => _openHistoryItem(item),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: colors.secondaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.movie_rounded,
                  color: colors.onSecondaryContainer,
                  size: 22,
                ),
              ),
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
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          progressText,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: item.lastPositionMs > 0
                                ? colors.primary
                                : colors.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        Text(
                          playedAtText,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        if (hasExternalSubtitle)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: colors.tertiaryContainer,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '外挂字幕',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.onTertiaryContainer,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (item.durationMs > 0 && item.lastPositionMs > 0) ...[
                      const SizedBox(height: 8),
                      LinearProgressIndicator(
                        value: item.progressRatio,
                        minHeight: 3,
                        borderRadius: BorderRadius.circular(2),
                        backgroundColor: colors.surfaceContainerHighest,
                      ),
                    ],
                    const SizedBox(height: 6),
                    Text(
                      pathHint,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant.withValues(alpha: 0.78),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                icon: const Icon(Icons.delete_outline_rounded),
                tooltip: '删除记录',
                onPressed: busy ? null : () => _deleteItem(item),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
