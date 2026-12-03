import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:kazumi/bean/dialog/adaptive_bottom_sheet.dart';
import 'package:kazumi/bean/dialog/material_bottom_sheet.dart';
import 'package:kazumi/bean/widget/connected_button_group.dart';
import 'package:kazumi/modules/manga/manga_models.dart';

/// Shows the manga reader settings bottom sheet.
///
/// Updates reflect immediately inside the sheet while also invoking the
/// corresponding callbacks right away.
Future<void> showMangaReaderSettingsSheet({
  required BuildContext context,
  required MangaReadingMode currentMode,
  required MangaReadingDirection currentDirection,
  required int currentPreloadPages,
  required ValueChanged<MangaReadingMode> onModeChanged,
  required ValueChanged<MangaReadingDirection> onDirectionChanged,
  required ValueChanged<int> onPreloadPagesChanged,
  required VoidCallback onStartFromBeginning,
}) {
  return showAdaptiveBottomSheet<void>(
    context: context,
    builder: (context) => _MangaReaderSettingsSheet(
      currentMode: currentMode,
      currentDirection: currentDirection,
      currentPreloadPages: currentPreloadPages,
      onModeChanged: onModeChanged,
      onDirectionChanged: onDirectionChanged,
      onPreloadPagesChanged: onPreloadPagesChanged,
      onStartFromBeginning: onStartFromBeginning,
    ),
  );
}

/// Shows the manga chapter picker bottom sheet with a virtualized chapter list.
Future<void> showMangaChapterSheet({
  required BuildContext context,
  required MangaItem manga,
  required int currentChapterIndex,
  required ValueChanged<int> onChapterSelected,
  required VoidCallback onStartFromBeginning,
}) {
  return showAdaptiveBottomSheet<void>(
    context: context,
    builder: (context) => _MangaChapterSheet(
      manga: manga,
      currentChapterIndex: currentChapterIndex,
      onChapterSelected: onChapterSelected,
      onStartFromBeginning: onStartFromBeginning,
    ),
  );
}

class _MangaReaderSettingsSheet extends StatefulWidget {
  const _MangaReaderSettingsSheet({
    required this.currentMode,
    required this.currentDirection,
    required this.currentPreloadPages,
    required this.onModeChanged,
    required this.onDirectionChanged,
    required this.onPreloadPagesChanged,
    required this.onStartFromBeginning,
  });

  final MangaReadingMode currentMode;
  final MangaReadingDirection currentDirection;
  final int currentPreloadPages;
  final ValueChanged<MangaReadingMode> onModeChanged;
  final ValueChanged<MangaReadingDirection> onDirectionChanged;
  final ValueChanged<int> onPreloadPagesChanged;
  final VoidCallback onStartFromBeginning;

  @override
  State<_MangaReaderSettingsSheet> createState() =>
      _MangaReaderSettingsSheetState();
}

class _MangaReaderSettingsSheetState extends State<_MangaReaderSettingsSheet> {
  static const int _minPreloadPages = 0;
  static const int _maxPreloadPages = 10;

  late MangaReadingMode _mode = widget.currentMode;
  late MangaReadingDirection _direction = widget.currentDirection;
  late int _preloadPages =
      widget.currentPreloadPages.clamp(_minPreloadPages, _maxPreloadPages);

  void _selectMode(MangaReadingMode mode) {
    if (mode == _mode) {
      return;
    }
    setState(() => _mode = mode);
    widget.onModeChanged(mode);
  }

  void _selectDirection(MangaReadingDirection direction) {
    if (direction == _direction) {
      return;
    }
    setState(() => _direction = direction);
    widget.onDirectionChanged(direction);
  }

  void _updatePreloadPages(double rawValue) {
    final next = rawValue.round().clamp(_minPreloadPages, _maxPreloadPages);
    if (next == _preloadPages) {
      return;
    }
    setState(() => _preloadPages = next);
    widget.onPreloadPagesChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final compact = MediaQuery.sizeOf(context).height < 600;
    final directionHelperText = _mode == MangaReadingMode.vertical
        ? '阅读方向适用于单页翻页与双页并排模式（当前竖向模式上下滚动）'
        : '阅读方向适用于单页翻页与双页并排模式';

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MaterialBottomSheetHeader(
          title: '阅读设置',
          compact: compact,
          onClose: () => Navigator.of(context).pop(),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: materialBottomSheetContentPadding,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const _SheetSectionTitle(title: '阅读模式'),
                const SizedBox(height: 10),
                ConnectedButtonGroup<MangaReadingMode>(
                  selected: _mode,
                  onSelected: _selectMode,
                  segments: const [
                    ButtonSegment<MangaReadingMode>(
                      value: MangaReadingMode.vertical,
                      icon: Icon(Icons.view_day_outlined, size: 18),
                      label: Text('竖向'),
                    ),
                    ButtonSegment<MangaReadingMode>(
                      value: MangaReadingMode.single,
                      icon: Icon(Icons.crop_portrait_rounded, size: 18),
                      label: Text('单页'),
                    ),
                    ButtonSegment<MangaReadingMode>(
                      value: MangaReadingMode.doublePage,
                      icon: Icon(Icons.menu_book_rounded, size: 18),
                      label: Text('双页'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  _mode.description,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 20),
                const _SheetSectionTitle(title: '阅读方向'),
                const SizedBox(height: 10),
                ConnectedButtonGroup<MangaReadingDirection>(
                  selected: _direction,
                  onSelected: _selectDirection,
                  segments: [
                    ButtonSegment<MangaReadingDirection>(
                      value: MangaReadingDirection.rtl,
                      label: Text(MangaReadingDirection.rtl.label),
                    ),
                    ButtonSegment<MangaReadingDirection>(
                      value: MangaReadingDirection.ltr,
                      label: Text(MangaReadingDirection.ltr.label),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  directionHelperText,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 20),
                _SheetSectionTitle(
                  title: '预加载页数',
                  trailing: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: colorScheme.secondaryContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      '当前页前后 ±$_preloadPages 页',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: colorScheme.onSecondaryContainer,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Slider(
                          value: _preloadPages.toDouble(),
                          min: _minPreloadPages.toDouble(),
                          max: _maxPreloadPages.toDouble(),
                          divisions: _maxPreloadPages - _minPreloadPages,
                          label: '±$_preloadPages 页',
                          onChanged: _updatePreloadPages,
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                '0 页（关闭）',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                              Text(
                                '10 页',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                const _SheetSectionTitle(title: '进度操作'),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.of(context).pop();
                      widget.onStartFromBeginning();
                    },
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(double.infinity, 48),
                    ),
                    icon: const Icon(Icons.replay_rounded),
                    label: const Text('从头开始阅读（第 1 话第 1 页）'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _SheetSectionTitle extends StatelessWidget {
  const _SheetSectionTitle({
    required this.title,
    this.trailing,
  });

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              color: colorScheme.onSurface,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: 12),
          trailing!,
        ],
      ],
    );
  }
}

class _MangaChapterSheet extends StatefulWidget {
  const _MangaChapterSheet({
    required this.manga,
    required this.currentChapterIndex,
    required this.onChapterSelected,
    required this.onStartFromBeginning,
  });

  final MangaItem manga;
  final int currentChapterIndex;
  final ValueChanged<int> onChapterSelected;
  final VoidCallback onStartFromBeginning;

  @override
  State<_MangaChapterSheet> createState() => _MangaChapterSheetState();
}

class _MangaChapterSheetState extends State<_MangaChapterSheet> {
  final ScrollController _scrollController = ScrollController();
  bool _scrolledToCurrent = false;

  double _rowExtent(BuildContext context) {
    return math.max(
      64.0,
      MediaQuery.textScalerOf(context).scale(22) + 42.0,
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _jumpToCurrentChapterIfNeeded();
    });
  }

  void _jumpToCurrentChapterIfNeeded() {
    if (_scrolledToCurrent || !mounted || !_scrollController.hasClients) {
      return;
    }
    _scrolledToCurrent = true;
    final chapters = widget.manga.chapters;
    if (chapters.isEmpty ||
        widget.currentChapterIndex <= 1 ||
        widget.currentChapterIndex >= chapters.length) {
      return;
    }
    final position = _scrollController.position;
    if (position.maxScrollExtent <= 0) {
      return;
    }
    final targetOffset =
        ((widget.currentChapterIndex - 1) * _rowExtent(context))
            .clamp(0.0, position.maxScrollExtent);
    _scrollController.jumpTo(targetOffset);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final compact = MediaQuery.sizeOf(context).height < 600;
    final chapters = widget.manga.chapters;
    final rowExtent = _rowExtent(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxSheetHeight = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : MediaQuery.sizeOf(context).height * 0.65;
        final headerEstimate = compact ? 76.0 : 88.0;
        final desiredContentHeight = chapters.isEmpty
            ? headerEstimate + 148.0
            : headerEstimate + chapters.length * rowExtent + 28.0;
        final double minSheetHeight = math.min(maxSheetHeight, 220.0);
        final double boundedHeight = desiredContentHeight
            .clamp(minSheetHeight, maxSheetHeight)
            .toDouble();

        return SizedBox(
          height: boundedHeight,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(24, 0, 16, compact ? 8 : 14),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Semantics(
                            header: true,
                            child: Text(
                              widget.manga.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleLarge?.copyWith(
                                color: colorScheme.onSurface,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '共 ${widget.manga.chapterCount} 话 · ${widget.manga.totalPageCount} 页',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton.icon(
                      onPressed: chapters.isEmpty
                          ? null
                          : () {
                              Navigator.of(context).pop();
                              widget.onStartFromBeginning();
                            },
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                      ),
                      icon: const Icon(Icons.replay_rounded, size: 18),
                      label: const Text('从头开始'),
                    ),
                  ],
                ),
              ),
              Divider(
                height: 1,
                color: colorScheme.outlineVariant.withValues(alpha: 0.5),
              ),
              Expanded(
                child: chapters.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.menu_book_outlined,
                                size: 36,
                                color: colorScheme.onSurfaceVariant,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                '暂无可用章节',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                    : ListView.builder(
                        controller: _scrollController,
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 18),
                        itemCount: chapters.length,
                        itemExtent: rowExtent,
                        itemBuilder: (context, index) {
                          final chapter = chapters[index];
                          final isCurrent = index == widget.currentChapterIndex;
                          return _MangaChapterTile(
                            chapter: chapter,
                            displayIndex: index + 1,
                            isCurrent: isCurrent,
                            onTap: () {
                              Navigator.of(context).pop();
                              widget.onChapterSelected(index);
                            },
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _MangaChapterTile extends StatelessWidget {
  const _MangaChapterTile({
    required this.chapter,
    required this.displayIndex,
    required this.isCurrent,
    required this.onTap,
  });

  final MangaChapter chapter;
  final int displayIndex;
  final bool isCurrent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Material(
        color: isCurrent
            ? colorScheme.primaryContainer
            : colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(
              children: [
                Container(
                  constraints: const BoxConstraints(
                    minWidth: 36,
                    minHeight: 34,
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: isCurrent
                        ? colorScheme.primary
                        : colorScheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '$displayIndex',
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: isCurrent
                          ? colorScheme.onPrimary
                          : colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    chapter.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      color: isCurrent
                          ? colorScheme.onPrimaryContainer
                          : colorScheme.onSurface,
                      fontWeight:
                          isCurrent ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  '${chapter.pageCount} 页',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: isCurrent
                        ? colorScheme.onPrimaryContainer
                        : colorScheme.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                if (isCurrent) ...[
                  const SizedBox(width: 6),
                  Icon(
                    Icons.check_circle_rounded,
                    size: 18,
                    color: colorScheme.primary,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
