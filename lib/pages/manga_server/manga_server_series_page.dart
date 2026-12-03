import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/widget/empty_state_widget.dart';
import 'package:kazumi/bean/widget/error_widget.dart';
import 'package:kazumi/bean/widget/loading_indicator.dart';
import 'package:kazumi/bean/widget/split_list_row.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/modules/manga_server/manga_server_models.dart';
import 'package:kazumi/pages/manga_server/manga_server_cover_image.dart';
import 'package:kazumi/pages/manga_server/manga_server_route_args.dart';
import 'package:kazumi/services/manga_server/manga_server_exception.dart';
import 'package:kazumi/services/manga_server/manga_server_service.dart';

/// Series detail page (`/manga-servers/series`) listing Komga Books or Kavita
/// Volumes & Chapters with reconciled read progress and quick resume CTA.
class MangaServerSeriesPage extends StatefulWidget {
  const MangaServerSeriesPage({
    super.key,
    required this.serverId,
    required this.series,
    required this.mangaServerService,
  });

  final String serverId;
  final MangaServerSeries series;
  final MangaServerService mangaServerService;

  @override
  State<MangaServerSeriesPage> createState() => _MangaServerSeriesPageState();
}

class _MangaServerSeriesPageState extends State<MangaServerSeriesPage> {
  bool _loading = false;
  String? _errorMessage;
  MangaServerErrorKind? _errorKind;
  List<MangaServerChapter> _chapters = const <MangaServerChapter>[];
  List<String> _volumeLabels = const <String>[];
  String? _selectedVolumeLabel;
  bool _summaryExpanded = false;
  int _fetchGeneration = 0;

  @override
  void initState() {
    super.initState();
    widget.mangaServerService.progressRevision.addListener(_onProgressChanged);
    unawaited(_loadChapters());
  }

  @override
  void didUpdateWidget(covariant MangaServerSeriesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mangaServerService != widget.mangaServerService) {
      oldWidget.mangaServerService.progressRevision.removeListener(
        _onProgressChanged,
      );
      widget.mangaServerService.progressRevision.addListener(
        _onProgressChanged,
      );
    }
    if (oldWidget.series.id != widget.series.id ||
        oldWidget.serverId != widget.serverId) {
      _selectedVolumeLabel = null;
      _summaryExpanded = false;
      _chapters = const <MangaServerChapter>[];
      _volumeLabels = const <String>[];
      unawaited(_loadChapters(force: true));
    }
  }

  @override
  void dispose() {
    widget.mangaServerService.progressRevision.removeListener(
      _onProgressChanged,
    );
    super.dispose();
  }

  void _onProgressChanged() {
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _loadChapters({bool silent = false, bool force = false}) async {
    if (_loading && !force) return;
    final generation = ++_fetchGeneration;
    if (!silent) {
      setState(() {
        _loading = true;
        if (_chapters.isEmpty) {
          _errorMessage = null;
          _errorKind = null;
        }
      });
    } else {
      _loading = true;
    }

    try {
      final chapters = await widget.mangaServerService.fetchSeriesChapters(
        widget.serverId,
        widget.series,
      );
      if (!mounted || generation != _fetchGeneration) return;

      final distinctVolumes = <String>[];
      final seenVolumes = <String>{};
      for (final ch in chapters) {
        if (ch.volumeLabel.isNotEmpty && seenVolumes.add(ch.volumeLabel)) {
          distinctVolumes.add(ch.volumeLabel);
        }
      }

      setState(() {
        _chapters = chapters;
        _volumeLabels = List<String>.unmodifiable(distinctVolumes);
        if (_selectedVolumeLabel != null &&
            !distinctVolumes.contains(_selectedVolumeLabel)) {
          _selectedVolumeLabel = null;
        }
        _errorMessage = null;
        _errorKind = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || generation != _fetchGeneration) return;
      setState(() {
        _loading = false;
        _errorKind = e is MangaServerException
            ? e.kind
            : MangaServerErrorKind.unknown;
        _errorMessage = e is MangaServerException
            ? e.message
            : '加载章节列表失败，请检查网络连接或服务器状态';
      });
    }
  }

  ({int pageIndex, bool completed, bool hasProgress}) _effectiveProgress(
    MangaServerChapter chapter,
  ) {
    final local = widget.mangaServerService.getLocalProgress(
      widget.serverId,
      chapter.id,
    );
    final res = resolveReadingProgressConflict(
      local: local,
      remotePageIndex: chapter.remoteReadPageIndex,
      remoteCompleted: chapter.remoteCompleted,
      remoteUpdatedAtMs:
          chapter.remoteReadProgressUpdatedAt?.millisecondsSinceEpoch ?? 0,
      totalPages: chapter.pagesCount,
    );
    return (
      pageIndex: res.pageIndex,
      completed: res.completed,
      hasProgress: res.source != ProgressResolutionSource.none,
    );
  }

  MangaServerChapter? _pickTargetChapter() {
    final readable = _chapters
        .where((c) => c.isReadableAsImages)
        .toList(growable: false);
    if (readable.isEmpty) return null;
    for (final ch in readable) {
      final prog = _effectiveProgress(ch);
      if (prog.hasProgress && !prog.completed) return ch;
    }
    for (final ch in readable) {
      final prog = _effectiveProgress(ch);
      if (!prog.completed) return ch;
    }
    return readable.first;
  }

  Future<void> _openChapter(
    MangaServerChapter chapter, {
    bool startFromBeginning = false,
  }) async {
    if (!chapter.isReadableAsImages) {
      KazumiDialog.showToast(
        context: context,
        message: '该条目为 ${chapter.mediaProfile.isNotEmpty ? chapter.mediaProfile : "文本电子书"} 格式，漫画阅读器暂不支持',
      );
      return;
    }
    final readableChapters = _chapters
        .where((c) => c.isReadableAsImages)
        .toList(growable: false);
    final index = readableChapters.indexWhere((c) => c.id == chapter.id);
    if (index < 0) return;

    await context.pushNamed(
      '/manga-servers/reader',
      arguments: MangaServerReaderRouteArgs(
        serverId: widget.serverId,
        series: widget.series,
        chapters: readableChapters,
        initialChapterIndex: index,
        startFromBeginning: startFromBeginning,
      ),
    );
    if (!mounted) return;
    unawaited(_loadChapters(silent: true));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: SysAppBar(
        title: Text(
          widget.series.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            tooltip: '刷新章节列表',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading ? null : () => _loadChapters(force: true),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: _buildBody(context),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    if (_loading && _chapters.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const LoadingIndicator(),
            const SizedBox(height: 16),
            Text(
              '正在加载章节列表…',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }

    if (_errorMessage != null && _chapters.isEmpty) {
      final isAuth = _errorKind == MangaServerErrorKind.unauthorized ||
          _errorKind == MangaServerErrorKind.forbidden;
      return GeneralErrorWidget(
        title: isAuth ? '认证失败或凭据已过期' : '章节加载失败',
        errMsg: _errorMessage!,
        icon: isAuth ? Icons.lock_outline_rounded : Icons.cloud_off_rounded,
        onRetry: () => _loadChapters(force: true),
        actions: [
          if (isAuth)
            StateActionButton.tonal(
              text: '修改凭据',
              icon: Icons.settings_outlined,
              onPressed: () => context.pushNamed(
                '/settings/manga-servers/editor',
                arguments: MangaServerEditorRouteArgs(
                  serverId: widget.serverId,
                ),
              ),
            ),
        ],
      );
    }

    final profile = widget.mangaServerService.getProfileById(widget.serverId);
    final allowInsecureTls = profile?.allowInsecureTls ?? false;
    final headers =
        widget.mangaServerService.buildImageHeaders(widget.serverId);
    final targetChapter = _pickTargetChapter();
    final visibleChapters = _selectedVolumeLabel == null
        ? _chapters
        : _chapters
            .where((c) => c.volumeLabel == _selectedVolumeLabel)
            .toList(growable: false);
    final bottomInset = 24 + MediaQuery.paddingOf(context).bottom;
    final unitLabel =
        widget.series.serverType == MangaServerType.komga ? '册' : '话';

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 600;
        final baseInset = isCompact ? 16.0 : 24.0;
        final contentWidth = (constraints.maxWidth - baseInset * 2).clamp(
          0.0,
          1000.0,
        );
        final horizontalInset = (constraints.maxWidth - contentWidth) / 2;

        return RefreshIndicator(
          onRefresh: () => _loadChapters(force: true),
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  horizontalInset,
                  isCompact ? 12 : 16,
                  horizontalInset,
                  10,
                ),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_errorMessage != null) ...[
                        _buildErrorBanner(context, _errorMessage!),
                        const SizedBox(height: 12),
                      ],
                      _buildHeaderCard(
                        context,
                        allowInsecureTls: allowInsecureTls,
                        headers: headers,
                        targetChapter: targetChapter,
                        unitLabel: unitLabel,
                        isCompact: isCompact,
                      ),
                    ],
                  ),
                ),
              ),
              if (_volumeLabels.length > 1)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalInset,
                    4,
                    horizontalInset,
                    8,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        spacing: 8,
                        children: [
                          ChoiceChip(
                            label: Text('全部 (${_chapters.length})'),
                            selected: _selectedVolumeLabel == null,
                            onSelected: (selected) {
                              if (selected) {
                                setState(() => _selectedVolumeLabel = null);
                              }
                            },
                          ),
                          for (final vol in _volumeLabels)
                            ChoiceChip(
                              label: Text(vol),
                              selected: _selectedVolumeLabel == vol,
                              onSelected: (selected) {
                                if (selected) {
                                  setState(() => _selectedVolumeLabel = vol);
                                }
                              },
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              if (visibleChapters.isEmpty)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalInset,
                    20,
                    horizontalInset,
                    bottomInset,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: GeneralEmptyState(
                      compact: true,
                      icon: Icons.menu_book_outlined,
                      title: '该系列暂无可用章节',
                      actions: [
                        StateActionButton.tonal(
                          text: '刷新',
                          icon: Icons.refresh_rounded,
                          onPressed: () => _loadChapters(force: true),
                        ),
                      ],
                    ),
                  ),
                )
              else ...[
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalInset + 4,
                    8,
                    horizontalInset + 4,
                    8,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: Text(
                      '共 ${visibleChapters.length} $unitLabel',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: horizontalInset),
                  sliver: SliverList.builder(
                    itemCount: visibleChapters.length,
                    itemBuilder: (context, index) {
                      final chapter = visibleChapters[index];
                      return Padding(
                        padding: EdgeInsets.only(
                          top: index == 0 ? 0 : splitListRowGap,
                        ),
                        child: _buildChapterRow(
                          context,
                          chapter: chapter,
                          displayNumber: index + 1,
                          allowInsecureTls: allowInsecureTls,
                          headers: headers,
                          borderRadius: splitListRowRadius(
                            first: index == 0,
                            last: index == visibleChapters.length - 1,
                          ),
                        ),
                      );
                    },
                  ),
                ),
                SliverToBoxAdapter(child: SizedBox(height: bottomInset)),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildHeaderCard(
    BuildContext context, {
    required bool allowInsecureTls,
    required Map<String, String> headers,
    required MangaServerChapter? targetChapter,
    required String unitLabel,
    required bool isCompact,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final coverUrl = widget.mangaServerService.buildSeriesCoverUrl(
      widget.serverId,
      widget.series,
    );
    final completedCount = _chapters
        .where((c) => _effectiveProgress(c).completed)
        .length;
    final posterWidth = isCompact ? 96.0 : 110.0;
    final posterHeight = isCompact ? 144.0 : 165.0;

    String? ctaLabel;
    if (targetChapter != null) {
      final prog = _effectiveProgress(targetChapter);
      if (prog.hasProgress && !prog.completed) {
        ctaLabel = '继续阅读 · ${targetChapter.title}';
      } else {
        ctaLabel = '开始阅读 · ${targetChapter.title}';
      }
    }

    return TonalCard(
      padding: EdgeInsets.all(isCompact ? 14 : 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: posterWidth,
                height: posterHeight,
                child: MangaServerCoverImage(
                  imageUrl: coverUrl,
                  headers: headers,
                  allowInsecureTls: allowInsecureTls,
                  fallbackTitle: widget.series.title,
                  borderRadius: BorderRadius.circular(12),
                  cacheWidth: posterWidth,
                  cacheHeight: posterHeight,
                ),
              ),
              SizedBox(width: isCompact ? 14 : 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.series.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        _MetaBadge(
                          label: widget.series.serverType.displayName,
                          backgroundColor: colors.primaryContainer,
                          foregroundColor: colors.onPrimaryContainer,
                        ),
                        _MetaBadge(label: '共 ${_chapters.length} $unitLabel'),
                        if (completedCount > 0)
                          _MetaBadge(
                            label: '已读 $completedCount/${_chapters.length}',
                            backgroundColor: colors.secondaryContainer,
                            foregroundColor: colors.onSecondaryContainer,
                          ),
                        if (widget.series.authors.isNotEmpty)
                          _MetaBadge(
                            label: widget.series.authors.take(2).join(' / '),
                          ),
                      ],
                    ),
                    if (!isCompact && targetChapter != null && ctaLabel != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 14),
                        child: FilledButton.icon(
                          onPressed: () => _openChapter(targetChapter),
                          icon: const Icon(Icons.menu_book_rounded, size: 18),
                          label: Text(
                            ctaLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (isCompact && targetChapter != null && ctaLabel != null) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () => _openChapter(targetChapter),
                icon: const Icon(Icons.menu_book_rounded, size: 18),
                label: Text(
                  ctaLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ],
          if (widget.series.summary.trim().isNotEmpty) ...[
            const SizedBox(height: 12),
            GestureDetector(
              onTap: () => setState(() => _summaryExpanded = !_summaryExpanded),
              child: Text(
                widget.series.summary.trim(),
                maxLines: _summaryExpanded ? null : 3,
                overflow: _summaryExpanded
                    ? TextOverflow.visible
                    : TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildChapterRow(
    BuildContext context, {
    required MangaServerChapter chapter,
    required int displayNumber,
    required bool allowInsecureTls,
    required Map<String, String> headers,
    required BorderRadius borderRadius,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final coverUrl = widget.mangaServerService.buildChapterCoverUrl(
      widget.serverId,
      chapter,
    );
    final prog = _effectiveProgress(chapter);
    final double progressRatio;
    if (prog.completed) {
      progressRatio = 1.0;
    } else if (prog.hasProgress && chapter.pagesCount > 0) {
      progressRatio = ((prog.pageIndex + 1) / chapter.pagesCount).clamp(0.0, 1.0);
    } else {
      progressRatio = 0.0;
    }

    final metaParts = <String>[
      if (chapter.volumeLabel.isNotEmpty && _selectedVolumeLabel == null)
        chapter.volumeLabel,
      if (chapter.pagesCount > 0) '${chapter.pagesCount} 页',
      if (chapter.sizeLabel.isNotEmpty) chapter.sizeLabel,
      if (!chapter.isReadableAsImages) '暂不支持阅读',
    ];

    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: borderRadius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openChapter(chapter),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              SizedBox(
                width: 48,
                height: 68,
                child: MangaServerCoverImage(
                  imageUrl: coverUrl,
                  headers: headers,
                  allowInsecureTls: allowInsecureTls,
                  fallbackTitle: '$displayNumber',
                  compactFallback: true,
                  borderRadius: BorderRadius.circular(8),
                  cacheWidth: 48,
                  cacheHeight: 68,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    Text(
                      chapter.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: chapter.isReadableAsImages
                            ? colors.onSurface
                            : colors.onSurfaceVariant,
                      ),
                    ),
                    if (metaParts.isNotEmpty)
                      Text(
                        metaParts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    if (progressRatio > 0 && progressRatio < 1.0)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Row(
                          children: [
                            Expanded(
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: LinearProgressIndicator(
                                  value: progressRatio,
                                  minHeight: 4,
                                  backgroundColor:
                                      colors.surfaceContainerHighest,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '已读 ${math.min(prog.pageIndex + 1, math.max(1, chapter.pagesCount))}/${chapter.pagesCount}',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.primary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (prog.completed)
                Icon(
                  Icons.check_circle_rounded,
                  size: 20,
                  color: colors.primary,
                )
              else if (!chapter.isReadableAsImages)
                Icon(
                  Icons.block_rounded,
                  size: 20,
                  color: colors.onSurfaceVariant,
                )
              else
                Icon(
                  Icons.chevron_right_rounded,
                  size: 22,
                  color: colors.onSurfaceVariant,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildErrorBanner(BuildContext context, String message) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.errorContainer,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Row(
          children: [
            Icon(
              Icons.warning_amber_rounded,
              size: 20,
              color: colors.onErrorContainer,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colors.onErrorContainer,
                    ),
              ),
            ),
            TextButton(
              onPressed: _loading ? null : () => _loadChapters(force: true),
              style: TextButton.styleFrom(
                foregroundColor: colors.onErrorContainer,
              ),
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }
}

class _MetaBadge extends StatelessWidget {
  const _MetaBadge({
    required this.label,
    this.backgroundColor,
    this.foregroundColor,
  });

  final String label;
  final Color? backgroundColor;
  final Color? foregroundColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: backgroundColor ?? colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelMedium?.copyWith(
          color: foregroundColor ?? colors.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
