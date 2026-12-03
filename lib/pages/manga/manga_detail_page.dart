import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/widget/empty_state_widget.dart';
import 'package:kazumi/bean/widget/split_list_row.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/pages/library/library_tab_state.dart';
import 'package:kazumi/pages/manga/manga_cover_image.dart';
import 'package:kazumi/pages/manga/manga_library_controller.dart';
import 'package:kazumi/pages/manga/manga_route_args.dart';

/// Detail and chapter selection page for route `/manga/detail`.
class MangaDetailPage extends StatefulWidget {
  const MangaDetailPage({
    super.key,
    required this.manga,
    required this.libraryController,
  });

  final MangaItem manga;
  final MangaLibraryController libraryController;

  @override
  State<MangaDetailPage> createState() => _MangaDetailPageState();
}

class _MangaDetailPageState extends State<MangaDetailPage> {
  Future<void> _openReader(
    MangaItem manga, {
    int? initialChapterIndex,
    int? initialPageIndex,
    bool startFromBeginning = false,
  }) async {
    if (manga.chapters.isEmpty) {
      KazumiDialog.showToast(context: context, message: '该漫画暂无可阅读页面');
      return;
    }

    await context.pushNamed(
      '/manga/reader',
      arguments: MangaReaderRouteArgs(
        manga: manga,
        initialChapterIndex: initialChapterIndex,
        initialPageIndex: initialPageIndex,
        startFromBeginning: startFromBeginning,
      ),
    );
    if (mounted) {
      widget.libraryController.refreshMetadataFromStorage();
    }
  }

  Future<void> _toggleHidden(MangaItem manga, bool currentlyHidden) async {
    await widget.libraryController.setHidden(manga.path, !currentlyHidden);
    if (!mounted) return;
    KazumiDialog.showToast(
      context: context,
      message: currentlyHidden
          ? '已取消隐藏「${manga.title}」'
          : '已隐藏「${manga.title}」',
    );
  }

  String _sourceBadgeLabel(MangaItem manga) {
    if (manga.sourceType == MangaSourceType.folder) {
      return '文件夹';
    }
    final ext = mangaFileExtension(manga.path).toUpperCase();
    return ext.isEmpty ? 'CBZ' : ext;
  }

  String? _formatProgressSummary(
    MangaItem manga,
    MangaReadingProgress? progress,
  ) {
    if (progress == null || manga.chapterCount <= 0) return null;
    final safeChapterIdx = progress.chapterIndex.clamp(
      0,
      manga.chapterCount - 1,
    );
    final chapter = manga.chapters[safeChapterIdx];
    final totalPages = chapter.pageCount > 0
        ? chapter.pageCount
        : progress.totalPages;
    final pageNumber = totalPages > 0
        ? progress.pageIndex.clamp(0, totalPages - 1) + 1
        : progress.pageIndex + 1;
    final pageText =
        totalPages > 0 ? '第 $pageNumber/$totalPages 页' : '第 $pageNumber 页';

    if (manga.chapterCount > 1) {
      return '上次读至：第 ${safeChapterIdx + 1} 话 · $pageText';
    }
    return '上次读至：$pageText';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.libraryController,
      builder: (context, _) {
        final activeManga =
            widget.libraryController.itemForPath(widget.manga.path) ??
            widget.manga;
        final progress = widget.libraryController.progressFor(activeManga.path);
        final isHidden = widget.libraryController.isHidden(activeManga.path);

        return Scaffold(
          appBar: SysAppBar(
            title: Text(
              activeManga.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            actions: [
              IconButton(
                tooltip: isHidden ? '取消隐藏' : '隐藏此漫画',
                icon: Icon(
                  isHidden
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
                onPressed: () => _toggleHidden(activeManga, isHidden),
              ),
            ],
          ),
          body: SafeArea(
            top: false,
            bottom: false,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final isCompact = constraints.maxWidth < 600;
                final baseInset = isCompact ? 16.0 : 24.0;
                final contentWidth = (constraints.maxWidth - baseInset * 2)
                    .clamp(0.0, 960.0);
                final horizontalInset =
                    (constraints.maxWidth - contentWidth) / 2;
                final bottomPadding =
                    24.0 + MediaQuery.paddingOf(context).bottom;

                return CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        horizontalInset,
                        isCompact ? 12 : 16,
                        horizontalInset,
                        0,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: _buildHeaderCard(
                          context,
                          manga: activeManga,
                          progress: progress,
                          isHidden: isHidden,
                          isCompact: isCompact,
                        ),
                      ),
                    ),
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        horizontalInset,
                        18,
                        horizontalInset,
                        10,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: _buildChapterSectionHeader(
                          context,
                          chapterCount: activeManga.chapterCount,
                        ),
                      ),
                    ),
                    if (activeManga.chapters.isEmpty)
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          horizontalInset,
                          12,
                          horizontalInset,
                          bottomPadding,
                        ),
                        sliver: const SliverToBoxAdapter(
                          child: GeneralEmptyState(
                            compact: true,
                            icon: Icons.menu_book_outlined,
                            title: '暂无可阅读章节',
                          ),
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
                          itemCount: activeManga.chapters.length,
                          itemBuilder: (context, index) {
                            final chapter = activeManga.chapters[index];
                            final isLastRead =
                                progress != null &&
                                progress.chapterIndex == index;
                            return Padding(
                              padding: EdgeInsets.only(
                                top: index == 0 ? 0 : splitListRowGap,
                              ),
                              child: _buildChapterRow(
                                context,
                                manga: activeManga,
                                chapter: chapter,
                                index: index,
                                isLastRead: isLastRead,
                                progress: isLastRead ? progress : null,
                                borderRadius: splitListRowRadius(
                                  first: index == 0,
                                  last: index == activeManga.chapters.length - 1,
                                ),
                              ),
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

  Widget _buildHeaderCard(
    BuildContext context, {
    required MangaItem manga,
    required MangaReadingProgress? progress,
    required bool isHidden,
    required bool isCompact,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final hasProgress = progress != null;
    final progressSummary = _formatProgressSummary(manga, progress);
    final pathTail = formatLocalPathTail(manga.path);

    return TonalCard(
      padding: EdgeInsets.all(isCompact ? 14 : 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 116,
                child: MangaCoverImage(
                  coverPage: manga.coverPage,
                  archiveService: widget.libraryController.archiveService,
                  fallbackTitle: manga.title,
                  cacheWidth: 116,
                  borderRadius: BorderRadius.circular(12),
                  clipBehavior: Clip.antiAlias,
                ),
              ),
              SizedBox(width: isCompact ? 14 : 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      manga.title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        _buildMetaBadge(
                          context,
                          label: _sourceBadgeLabel(manga),
                          backgroundColor: colors.secondaryContainer,
                          foregroundColor: colors.onSecondaryContainer,
                        ),
                        _buildMetaBadge(
                          context,
                          label:
                              '${manga.chapterCount} 话 · 共 ${manga.totalPageCount} 页',
                          backgroundColor: colors.surfaceContainerHigh,
                          foregroundColor: colors.onSurfaceVariant,
                        ),
                        if (isHidden)
                          _buildMetaBadge(
                            context,
                            label: '已隐藏',
                            backgroundColor: colors.tertiaryContainer,
                            foregroundColor: colors.onTertiaryContainer,
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Icon(
                          manga.sourceType == MangaSourceType.archive
                              ? Icons.folder_zip_outlined
                              : Icons.folder_outlined,
                          size: 14,
                          color: colors.onSurfaceVariant,
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            pathTail,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (progressSummary != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        progressSummary,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colors.primary,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: manga.chapters.isEmpty
                    ? null
                    : () => _openReader(manga),
                icon: const Icon(Icons.menu_book_rounded, size: 18),
                label: Text(hasProgress ? '继续阅读' : '开始阅读'),
              ),
              if (hasProgress)
                FilledButton.tonalIcon(
                  onPressed: manga.chapters.isEmpty
                      ? null
                      : () => _openReader(manga, startFromBeginning: true),
                  icon: const Icon(Icons.restart_alt_rounded, size: 18),
                  label: const Text('从头开始'),
                ),
              OutlinedButton.icon(
                onPressed: () => _toggleHidden(manga, isHidden),
                icon: Icon(
                  isHidden
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 18,
                ),
                label: Text(isHidden ? '取消隐藏' : '隐藏'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMetaBadge(
    BuildContext context, {
    required String label,
    required Color backgroundColor,
    required Color foregroundColor,
  }) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.labelSmall?.copyWith(
          color: foregroundColor,
          fontWeight: FontWeight.w600,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }

  Widget _buildChapterSectionHeader(
    BuildContext context, {
    required int chapterCount,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          Semantics(
            header: true,
            child: Text(
              '章节列表',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const Spacer(),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
            decoration: BoxDecoration(
              color: colors.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '$chapterCount 话',
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.onSurfaceVariant,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildChapterRow(
    BuildContext context, {
    required MangaItem manga,
    required MangaChapter chapter,
    required int index,
    required bool isLastRead,
    required MangaReadingProgress? progress,
    required BorderRadius borderRadius,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    final int? resumedPageNumber;
    if (isLastRead && progress != null && chapter.pageCount > 0) {
      resumedPageNumber =
          progress.pageIndex.clamp(0, chapter.pageCount - 1) + 1;
    } else {
      resumedPageNumber = null;
    }

    return Material(
      color: isLastRead
          ? Color.alphaBlend(
              colors.primaryContainer.withValues(alpha: 0.35),
              colors.surfaceContainerLow,
            )
          : colors.surfaceContainerLow,
      borderRadius: borderRadius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openReader(
          manga,
          initialChapterIndex: index,
          initialPageIndex:
              isLastRead && progress != null ? progress.pageIndex : 0,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                padding: const EdgeInsets.symmetric(horizontal: 6),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: isLastRead
                      ? colors.primary
                      : colors.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '${index + 1}',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: isLastRead
                        ? colors.onPrimary
                        : colors.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      chapter.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: colors.onSurface,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          '${chapter.pageCount} 页',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        if (isLastRead)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: colors.primaryContainer,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              resumedPageNumber != null
                                  ? '上次阅读 · 第 $resumedPageNumber 页'
                                  : '上次阅读',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.onPrimaryContainer,
                                fontWeight: FontWeight.w600,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: isLastRead ? colors.primary : colors.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
