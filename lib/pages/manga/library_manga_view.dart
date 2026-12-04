import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/dialog/adaptive_bottom_sheet.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/widget/empty_state_widget.dart';
import 'package:kazumi/bean/widget/loading_indicator.dart';
import 'package:kazumi/bean/widget/split_list_row.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/pages/library/library_tab_state.dart';
import 'package:kazumi/pages/manga/manga_cover_image.dart';
import 'package:kazumi/pages/manga/manga_library_controller.dart';
import 'package:kazumi/pages/manga/manga_route_args.dart';
import 'package:kazumi/services/manga/manga_picker_service.dart';
import 'package:path/path.dart' as p;

class LibraryMangaView extends StatefulWidget {
  const LibraryMangaView({
    super.key,
    required this.controller,
    this.onBusyChanged,
  });

  final MangaLibraryController controller;
  final ValueChanged<bool>? onBusyChanged;

  @override
  State<LibraryMangaView> createState() => LibraryMangaViewState();
}

class LibraryMangaViewState extends State<LibraryMangaView> {
  bool _hasDirectStorageAccess = true;
  bool _picking = false;
  bool _requestingAccess = false;
  bool _lastNotifiedBusy = false;

  bool get isBusy =>
      _picking || _requestingAccess || widget.controller.isScanning;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _notifyBusyIfChanged();
      unawaited(widget.controller.ensureScanned());
    });
    if (Platform.isAndroid) {
      unawaited(_checkDirectStorageAccess());
    }
  }

  @override
  void didUpdateWidget(covariant LibraryMangaView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _notifyBusyIfChanged();
        unawaited(widget.controller.ensureScanned());
      });
      if (Platform.isAndroid) {
        unawaited(_checkDirectStorageAccess());
      }
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    _notifyBusyIfChanged();
  }

  void _notifyBusyIfChanged() {
    final nextBusy = isBusy;
    if (nextBusy != _lastNotifiedBusy) {
      _lastNotifiedBusy = nextBusy;
      widget.onBusyChanged?.call(nextBusy);
    }
  }

  void _setStateAndNotifyBusy(VoidCallback fn) {
    setState(fn);
    _notifyBusyIfChanged();
  }

  Future<void> refresh() => widget.controller.scan();

  Future<void> _checkDirectStorageAccess() async {
    final granted =
        await widget.controller.pickerService.hasDirectStorageAccess();
    if (!mounted) return;
    setState(() => _hasDirectStorageAccess = granted);
  }

  Future<void> _requestStorageAccess() async {
    if (_requestingAccess || _picking) return;
    _setStateAndNotifyBusy(() => _requestingAccess = true);
    try {
      final granted =
          await widget.controller.pickerService.requestDirectStorageAccess();
      if (!mounted) return;
      setState(() => _hasDirectStorageAccess = granted);
      if (granted) {
        KazumiDialog.showToast(
          context: context,
          message: '已授予存储访问权限，正在重新扫描本地漫画',
        );
        unawaited(widget.controller.scan());
      }
    } finally {
      if (mounted) {
        _setStateAndNotifyBusy(() => _requestingAccess = false);
      }
    }
  }

  Future<void> _pickAndAddDirectory() async {
    if (_picking || _requestingAccess) return;
    _setStateAndNotifyBusy(() => _picking = true);
    try {
      final added = await widget.controller.pickAndAddDirectory();
      if (!mounted) return;
      if (Platform.isAndroid) {
        unawaited(_checkDirectStorageAccess());
      }
      if (added) {
        KazumiDialog.showToast(context: context, message: '已添加漫画目录');
      }
    } on MangaPickerException catch (e) {
      if (mounted) {
        KazumiDialog.showToast(context: context, message: e.message);
      }
    } catch (_) {
      if (mounted) {
        KazumiDialog.showToast(context: context, message: '选择漫画目录失败，请重试');
      }
    } finally {
      if (mounted) {
        _setStateAndNotifyBusy(() => _picking = false);
      }
    }
  }

  Future<void> _pickAndImportArchive() async {
    if (_picking || _requestingAccess) return;
    _setStateAndNotifyBusy(() => _picking = true);
    MangaItem? importedItem;
    try {
      importedItem = await widget.controller.pickAndImportArchive();
    } on MangaPickerException catch (e) {
      if (mounted) {
        KazumiDialog.showToast(context: context, message: e.message);
      }
      return;
    } catch (_) {
      if (mounted) {
        KazumiDialog.showToast(context: context, message: '打开漫画压缩包失败，请重试');
      }
      return;
    } finally {
      if (mounted) {
        _setStateAndNotifyBusy(() => _picking = false);
      }
    }

    if (!mounted || importedItem == null) return;
    await _openReader(importedItem);
  }

  Future<void> _openManga(MangaItem item) async {
    if (item.chapterCount <= 1) {
      await _openReader(item);
      return;
    }
    await _openDetail(item);
  }

  Future<void> _openDetail(MangaItem item) async {
    await context.pushNamed(
      '/manga/detail',
      arguments: MangaDetailRouteArgs(manga: item),
    );
    if (mounted) {
      widget.controller.refreshMetadataFromStorage();
    }
  }

  Future<void> _openReader(
    MangaItem item, {
    bool startFromBeginning = false,
  }) async {
    if (item.chapters.isEmpty) {
      KazumiDialog.showToast(context: context, message: '该漫画暂无可阅读页面');
      return;
    }
    await context.pushNamed(
      '/manga/reader',
      arguments: MangaReaderRouteArgs(
        manga: item,
        startFromBeginning: startFromBeginning,
      ),
    );
    if (mounted) {
      widget.controller.refreshMetadataFromStorage();
    }
  }

  Future<void> _toggleHidden(MangaItem item) async {
    final currentlyHidden = widget.controller.isHidden(item.path);
    await widget.controller.setHidden(item.path, !currentlyHidden);
    if (!mounted) return;
    KazumiDialog.showToast(
      context: context,
      message: currentlyHidden
          ? '已取消隐藏「${item.title}」'
          : '已隐藏「${item.title}」',
    );
  }

  Future<void> _resetProgress(MangaItem item) async {
    await widget.controller.resetProgress(item.path);
    if (!mounted) return;
    KazumiDialog.showToast(context: context, message: '已重置阅读进度');
  }

  Future<void> _showMangaActionsSheet(MangaItem item) async {
    final progress = widget.controller.progressFor(item.path);
    final isHidden = widget.controller.isHidden(item.path);
    final hasProgress = progress != null;
    final subtitleText =
        '${item.chapterCount > 1 ? '${item.chapterCount} 话' : '单章'} · ${item.totalPageCount} 页';

    await showAdaptiveBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final colors = theme.colorScheme;

        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  SizedBox(
                    width: 44,
                    child: MangaCoverImage(
                      coverPage: item.coverPage,
                      archiveService: widget.controller.archiveService,
                      fallbackTitle: item.title,
                      cacheWidth: 44,
                      borderRadius: BorderRadius.circular(8),
                      clipBehavior: Clip.antiAlias,
                      compactFallback: true,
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
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '$subtitleText · ${formatLocalPathTail(item.path)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Divider(
                height: 1,
                color: colors.outlineVariant.withValues(alpha: 0.5),
              ),
              const SizedBox(height: 6),
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                leading: const Icon(Icons.menu_book_rounded),
                title: Text(hasProgress ? '继续阅读' : '开始阅读'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  unawaited(_openReader(item));
                },
              ),
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                leading: const Icon(Icons.format_list_bulleted_rounded),
                title: const Text('查看章节详情'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  unawaited(_openDetail(item));
                },
              ),
              if (hasProgress) ...[
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  leading: const Icon(Icons.restart_alt_rounded),
                  title: const Text('从头开始'),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(_openReader(item, startFromBeginning: true));
                  },
                ),
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  leading: const Icon(Icons.history_toggle_off_rounded),
                  title: const Text('重置阅读进度'),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(_resetProgress(item));
                  },
                ),
              ],
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                leading: Icon(
                  isHidden
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
                title: Text(isHidden ? '取消隐藏' : '隐藏此漫画'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  unawaited(_toggleHidden(item));
                },
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> openSourceManager() async {
    await showAdaptiveBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        return ListenableBuilder(
          listenable: widget.controller,
          builder: (sheetContext, _) {
            final theme = Theme.of(sheetContext);
            final colors = theme.colorScheme;
            final dirs = widget.controller.rootDirectories;
            final archives = widget.controller.archiveFiles;
            final entries = _buildSourceEntries(dirs, archives);
            final actionDisabled = _picking || _requestingAccess;

            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '漫画来源管理',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '管理已添加的本地目录与 CBZ/ZIP 文件，移除不会删除本地文件',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: () => Navigator.of(sheetContext).pop(),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 40),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                        ),
                        onPressed: actionDisabled ? null : _pickAndAddDirectory,
                        icon: const Icon(
                          Icons.create_new_folder_outlined,
                          size: 18,
                        ),
                        label: const Text('添加目录'),
                      ),
                      FilledButton.tonalIcon(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 40),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                        ),
                        onPressed: actionDisabled
                            ? null
                            : () {
                                Navigator.of(sheetContext).pop();
                                unawaited(_pickAndImportArchive());
                              },
                        icon: const Icon(
                          Icons.folder_zip_outlined,
                          size: 18,
                        ),
                        label: const Text('打开 CBZ/ZIP'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (entries.isEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 24,
                      ),
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.folder_off_outlined,
                            size: 28,
                            color: colors.onSurfaceVariant,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '尚未添加任何漫画目录或压缩包',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    Flexible(
                      child: ListView.builder(
                        itemCount: entries.length,
                        itemBuilder: (context, index) {
                          final entry = entries[index];
                          if (entry.isHeader) {
                            return Padding(
                              padding: EdgeInsets.fromLTRB(
                                4,
                                index == 0 ? 4 : 12,
                                4,
                                6,
                              ),
                              child: Text(
                                entry.label,
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: colors.onSurfaceVariant,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            );
                          }

                          final path = entry.path!;
                          final title = p.basename(path).isNotEmpty
                              ? p.basename(path)
                              : path;
                          return Padding(
                            padding: EdgeInsets.only(
                              top: entry.isFirstInGroup ? 0 : splitListRowGap,
                            ),
                            child: Material(
                              color: colors.surfaceContainerLow,
                              borderRadius: splitListRowRadius(
                                first: entry.isFirstInGroup,
                                last: entry.isLastInGroup,
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  10,
                                  6,
                                  10,
                                ),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 36,
                                      height: 36,
                                      decoration: BoxDecoration(
                                        color: entry.isArchive
                                            ? colors.tertiaryContainer
                                            : colors.secondaryContainer,
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: Icon(
                                        entry.isArchive
                                            ? Icons.folder_zip_outlined
                                            : Icons.folder_outlined,
                                        size: 18,
                                        color: entry.isArchive
                                            ? colors.onTertiaryContainer
                                            : colors.onSecondaryContainer,
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.titleSmall
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w600,
                                                ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            path,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                                  color: colors.onSurfaceVariant,
                                                ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: '移除来源',
                                      icon: const Icon(
                                        Icons.delete_outline_rounded,
                                      ),
                                      onPressed: () async {
                                        if (entry.isArchive) {
                                          await widget.controller.removeArchive(
                                            path,
                                          );
                                        } else {
                                          await widget.controller
                                              .removeDirectory(path);
                                        }
                                        if (!mounted) return;
                                        KazumiDialog.showToast(
                                          context: this.context,
                                          message: '已移除漫画来源',
                                        );
                                      },
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  List<_MangaSourceEntry> _buildSourceEntries(
    List<String> directories,
    List<String> archives,
  ) {
    final entries = <_MangaSourceEntry>[];
    if (directories.isNotEmpty) {
      entries.add(
        _MangaSourceEntry.header('漫画目录 (${directories.length})'),
      );
      for (var i = 0; i < directories.length; i++) {
        entries.add(
          _MangaSourceEntry.item(
            path: directories[i],
            isArchive: false,
            isFirstInGroup: i == 0,
            isLastInGroup: i == directories.length - 1,
          ),
        );
      }
    }
    if (archives.isNotEmpty) {
      entries.add(
        _MangaSourceEntry.header('CBZ / ZIP 文件 (${archives.length})'),
      );
      for (var i = 0; i < archives.length; i++) {
        entries.add(
          _MangaSourceEntry.item(
            path: archives[i],
            isArchive: true,
            isFirstInGroup: i == 0,
            isLastInGroup: i == archives.length - 1,
          ),
        );
      }
    }
    return entries;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final controller = widget.controller;
        final displayedItems = controller.displayedItems;
        final textScaler = MediaQuery.textScalerOf(context);

        return LayoutBuilder(
          builder: (context, constraints) {
            final metrics = _MangaPosterGridMetrics.fromConstraints(
              constraints,
              textScaler,
            );
            final horizontalInset = metrics.horizontalInset;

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
                      _buildActionBar(context, controller),
                      if (Platform.isAndroid && !_hasDirectStorageAccess) ...[
                        const SizedBox(height: 8),
                        _buildStoragePermissionBanner(context),
                      ],
                      if (controller.showHidden) ...[
                        const SizedBox(height: 8),
                        _buildHiddenModeBanner(context, controller),
                      ],
                      if (controller.errorMessage != null) ...[
                        const SizedBox(height: 8),
                        _buildErrorBanner(context, controller.errorMessage!),
                      ],
                    ],
                  ),
                ),
                if (controller.isScanning &&
                    controller.hasScannedOnce &&
                    displayedItems.isNotEmpty)
                  const LinearProgressIndicator(minHeight: 2),
                Expanded(
                  child: _buildShelfContent(
                    context,
                    controller: controller,
                    items: displayedItems,
                    metrics: metrics,
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildActionBar(
    BuildContext context,
    MangaLibraryController controller,
  ) {
    final disabled = _picking || _requestingAccess;

    return SizedBox(
      width: double.infinity,
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 42),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                ),
                onPressed: disabled ? null : _pickAndAddDirectory,
                icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                label: Text(_picking ? '正在选择…' : '选择目录'),
              ),
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 42),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                ),
                onPressed: disabled ? null : _pickAndImportArchive,
                icon: const Icon(Icons.folder_zip_outlined, size: 18),
                label: const Text('打开 CBZ/ZIP'),
              ),
            ],
          ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _buildSourceCountPill(context, controller.totalSourceCount),
              if (controller.hiddenCount > 0 || controller.showHidden)
                _buildHiddenToggleChip(context, controller),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSourceCountPill(BuildContext context, int sourceCount) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Material(
      color: colors.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: openSourceManager,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.folder_copy_outlined,
                size: 14,
                color: colors.onSurfaceVariant,
              ),
              const SizedBox(width: 5),
              Text(
                '$sourceCount 个来源',
                maxLines: 1,
                softWrap: false,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHiddenToggleChip(
    BuildContext context,
    MangaLibraryController controller,
  ) {
    final colors = Theme.of(context).colorScheme;
    final selected = controller.showHidden;

    return FilterChip(
      selected: selected,
      onSelected: controller.setShowHidden,
      showCheckmark: false,
      avatar: Icon(
        selected ? Icons.visibility_outlined : Icons.visibility_off_outlined,
        size: 15,
        color: selected ? colors.onSecondaryContainer : colors.onSurfaceVariant,
      ),
      label: Text(
        '已隐藏 (${controller.hiddenCount})',
        style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
      ),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }

  Widget _buildStoragePermissionBanner(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final disabled = _requestingAccess || _picking;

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
                  '未授予存储权限，点此授权以扫描本地漫画目录',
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

  Widget _buildHiddenModeBanner(
    BuildContext context,
    MangaLibraryController controller,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Material(
      color: colors.secondaryContainer,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
        child: Row(
          children: [
            Icon(
              Icons.visibility_off_outlined,
              size: 18,
              color: colors.onSecondaryContainer,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '当前正在查看已隐藏的漫画（${controller.hiddenCount} 部），点卡片菜单可取消隐藏',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.onSecondaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 6),
            TextButton(
              onPressed: () => controller.setShowHidden(false),
              style: TextButton.styleFrom(
                foregroundColor: colors.onSecondaryContainer,
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('返回书架'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorBanner(BuildContext context, String message) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Material(
      color: colors.errorContainer,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Row(
          children: [
            Icon(
              Icons.warning_amber_rounded,
              size: 18,
              color: colors.onErrorContainer,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onErrorContainer,
                ),
              ),
            ),
            const SizedBox(width: 6),
            TextButton(
              onPressed: widget.controller.isScanning ? null : refresh,
              style: TextButton.styleFrom(
                foregroundColor: colors.onErrorContainer,
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildShelfContent(
    BuildContext context, {
    required MangaLibraryController controller,
    required List<MangaItem> items,
    required _MangaPosterGridMetrics metrics,
  }) {
    if (controller.isScanning &&
        !controller.hasScannedOnce &&
        controller.allItems.isEmpty) {
      final theme = Theme.of(context);
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const LoadingIndicator(),
            const SizedBox(height: 16),
            Text(
              '正在扫描本地漫画…',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }

    if (items.isEmpty) {
      return _buildEmptyState(context, controller);
    }

    final bottomPadding = 24.0 + MediaQuery.paddingOf(context).bottom;

    return RefreshIndicator(
      onRefresh: refresh,
      child: GridView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          metrics.horizontalInset,
          4,
          metrics.horizontalInset,
          bottomPadding,
        ),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: metrics.crossAxisCount,
          mainAxisSpacing: metrics.mainAxisSpacing,
          crossAxisSpacing: metrics.crossAxisSpacing,
          mainAxisExtent: metrics.mainAxisExtent,
        ),
        itemCount: items.length,
        itemBuilder: (context, index) => _buildMangaCard(
          context,
          items[index],
          controller: controller,
          tileWidth: metrics.tileWidth,
        ),
      ),
    );
  }

  Widget _buildEmptyState(
    BuildContext context,
    MangaLibraryController controller,
  ) {
    final disabled = _picking || _requestingAccess;
    final Widget emptyWidget;

    if (controller.totalSourceCount == 0) {
      emptyWidget = GeneralEmptyState(
        icon: Icons.menu_book_outlined,
        title: '暂无本地漫画',
        actions: [
          StateActionButton(
            text: _picking ? '正在选择…' : '选择漫画目录',
            icon: Icons.create_new_folder_outlined,
            onPressed: disabled ? null : _pickAndAddDirectory,
          ),
          StateActionButton.tonal(
            text: '打开 CBZ/ZIP',
            icon: Icons.folder_zip_outlined,
            onPressed: disabled ? null : _pickAndImportArchive,
          ),
        ],
      );
    } else if (!controller.showHidden &&
        controller.visibleItems.isEmpty &&
        controller.hiddenCount > 0) {
      emptyWidget = GeneralEmptyState(
        icon: Icons.visibility_off_outlined,
        title: '当前书架漫画已全部隐藏',
        actions: [
          StateActionButton(
            text: '查看已隐藏 (${controller.hiddenCount})',
            icon: Icons.visibility_outlined,
            onPressed: () => controller.setShowHidden(true),
          ),
          StateActionButton.tonal(
            text: '添加漫画目录',
            icon: Icons.create_new_folder_outlined,
            onPressed: disabled ? null : _pickAndAddDirectory,
          ),
        ],
      );
    } else {
      emptyWidget = GeneralEmptyState(
        icon: Icons.menu_book_outlined,
        title: '所选目录中未发现本地漫画',
        actions: [
          StateActionButton(
            text: '添加漫画目录',
            icon: Icons.create_new_folder_outlined,
            onPressed: disabled ? null : _pickAndAddDirectory,
          ),
          StateActionButton.tonal(
            text: '管理来源',
            icon: Icons.folder_copy_outlined,
            onPressed: openSourceManager,
          ),
        ],
      );
    }

    return SafeArea(
      top: false,
      child: RefreshIndicator(
        onRefresh: refresh,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverFillRemaining(hasScrollBody: false, child: emptyWidget),
          ],
        ),
      ),
    );
  }

  Widget _buildMangaCard(
    BuildContext context,
    MangaItem item, {
    required MangaLibraryController controller,
    required double tileWidth,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final progress = controller.progressFor(item.path);
    final horizontalPad = tileWidth < 100 ? 6.0 : 8.0;

    final String? topLeftBadge;
    if (item.sourceType == MangaSourceType.archive) {
      topLeftBadge = item.archiveFormatBadge;
    } else if (item.chapterCount > 1) {
      topLeftBadge = '${item.chapterCount} 话';
    } else {
      topLeftBadge = null;
    }

    final String? progressBadge = _formatCardProgressBadge(item, progress);
    final double? progressRatio = _computeCardProgressRatio(item, progress);
    final subtitleText =
        '${item.chapterCount > 1 ? '${item.chapterCount} 话' : '单章'} · ${item.totalPageCount} 页';

    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openManga(item),
        onLongPress: () => _showMangaActionsSheet(item),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 2 / 3,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  MangaCoverImage(
                    coverPage: item.coverPage,
                    archiveService: controller.archiveService,
                    fallbackTitle: item.title,
                    cacheWidth: tileWidth,
                    clipBehavior: Clip.none,
                  ),
                  if (topLeftBadge != null)
                    Positioned(
                      top: 5,
                      left: 5,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.62),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          topLeftBadge,
                          maxLines: 1,
                          softWrap: false,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 10,
                            height: 1.15,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                  if (controller.showHidden)
                    Positioned(
                      top: 5,
                      right: 5,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colors.tertiaryContainer,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '已隐藏',
                          maxLines: 1,
                          softWrap: false,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onTertiaryContainer,
                            fontWeight: FontWeight.w700,
                            fontSize: 10,
                            height: 1.15,
                          ),
                        ),
                      ),
                    )
                  else if (progressBadge != null)
                    Positioned(
                      top: 5,
                      right: 5,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colors.primary,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          progressBadge,
                          maxLines: 1,
                          softWrap: false,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onPrimary,
                            fontWeight: FontWeight.w700,
                            fontSize: 10,
                            height: 1.15,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                  if (progressRatio != null)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: LinearProgressIndicator(
                        value: progressRatio,
                        minHeight: 3,
                        backgroundColor: Colors.black.withValues(alpha: 0.45),
                        color: colors.primary,
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  horizontalPad,
                  6,
                  math.max(2.0, horizontalPad - 4.0),
                  6,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Text(
                        item.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          height: 1.25,
                        ),
                      ),
                    ),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Text(
                            subtitleText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            softWrap: false,
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontSize: 10.5,
                              color: colors.onSurfaceVariant,
                              height: 1.2,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                        Semantics(
                          button: true,
                          label: '更多操作',
                          child: Tooltip(
                            message: '更多操作',
                            child: InkResponse(
                              onTap: () => _showMangaActionsSheet(item),
                              radius: 16,
                              child: SizedBox(
                                width: 24,
                                height: 24,
                                child: Icon(
                                  Icons.more_vert_rounded,
                                  size: 16,
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String? _formatCardProgressBadge(
    MangaItem item,
    MangaReadingProgress? progress,
  ) {
    if (progress == null || item.chapterCount <= 0) return null;
    if (item.chapterCount > 1) {
      final safeChapter = progress.chapterIndex.clamp(0, item.chapterCount - 1);
      return '第${safeChapter + 1}话';
    }
    final totalPages = item.totalPageCount;
    if (totalPages <= 0) return null;
    final safePage = progress.pageIndex.clamp(0, totalPages - 1);
    return '${safePage + 1}/$totalPages';
  }

  double? _computeCardProgressRatio(
    MangaItem item,
    MangaReadingProgress? progress,
  ) {
    if (progress == null || item.chapterCount <= 0) return null;
    if (item.chapterCount > 1) {
      final safeChapter = progress.chapterIndex.clamp(0, item.chapterCount - 1);
      return ((safeChapter + 1) / item.chapterCount).clamp(0.0, 1.0);
    }
    final totalPages = item.totalPageCount;
    if (totalPages <= 0) return null;
    final safePage = progress.pageIndex.clamp(0, totalPages - 1);
    return ((safePage + 1) / totalPages).clamp(0.0, 1.0);
  }
}

class _MangaPosterGridMetrics {
  const _MangaPosterGridMetrics({
    required this.horizontalInset,
    required this.crossAxisCount,
    required this.crossAxisSpacing,
    required this.mainAxisSpacing,
    required this.tileWidth,
    required this.mainAxisExtent,
  });

  factory _MangaPosterGridMetrics.fromConstraints(
    BoxConstraints constraints,
    TextScaler textScaler,
  ) {
    final width = constraints.maxWidth;
    final layout = LibraryPosterLayout.fromWidth(width, wideInset: 16);
    final horizontalInset = layout.horizontalInset;
    final crossAxisCount = layout.crossAxisCount;
    final crossAxisSpacing = width < 400 ? 8.0 : 10.0;
    const mainAxisSpacing = 10.0;
    final contentWidth = layout.contentWidth;
    final tileWidth = math.max(
      1.0,
      (contentWidth - crossAxisSpacing * (crossAxisCount - 1)) / crossAxisCount,
    );
    // Top/bottom padding (12dp) + gap (4dp) + 2-line 12.5sp title budget +
    // subtitle row with 24dp action icon button.
    final subtitleRowHeight = math.max(24.0, textScaler.scale(16.0));
    final mainAxisExtent =
        tileWidth * 1.5 + 16.0 + textScaler.scale(38.0) + subtitleRowHeight;

    return _MangaPosterGridMetrics(
      horizontalInset: horizontalInset,
      crossAxisCount: crossAxisCount,
      crossAxisSpacing: crossAxisSpacing,
      mainAxisSpacing: mainAxisSpacing,
      tileWidth: tileWidth,
      mainAxisExtent: mainAxisExtent,
    );
  }

  final double horizontalInset;
  final int crossAxisCount;
  final double crossAxisSpacing;
  final double mainAxisSpacing;
  final double tileWidth;
  final double mainAxisExtent;
}

class _MangaSourceEntry {
  const _MangaSourceEntry.header(this.label)
    : isHeader = true,
      path = null,
      isArchive = false,
      isFirstInGroup = false,
      isLastInGroup = false;

  const _MangaSourceEntry.item({
    required String this.path,
    required this.isArchive,
    required this.isFirstInGroup,
    required this.isLastInGroup,
  }) : isHeader = false,
       label = '';

  final bool isHeader;
  final String label;
  final String? path;
  final bool isArchive;
  final bool isFirstInGroup;
  final bool isLastInGroup;
}
