import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/pages/manga/manga_reader_controller.dart';
import 'package:kazumi/pages/manga/manga_route_args.dart';
import 'package:kazumi/pages/manga/widgets/manga_reader_sheets.dart';
import 'package:kazumi/pages/manga/widgets/manga_reader_views.dart';
import 'package:kazumi/repositories/manga_repository.dart';
import 'package:kazumi/services/manga/manga_archive_service.dart';
import 'package:kazumi/services/manga/manga_image_provider.dart';
import 'package:kazumi/services/platform/display_mode_service.dart';

/// Full-screen local manga reader supporting continuous vertical (webtoon),
/// single-page horizontal, and double-page spread modes with zoom, RTL/LTR
/// reading directions, keyboard shortcuts, and automatic progress persistence.
class MangaReaderPage extends StatefulWidget {
  const MangaReaderPage({
    super.key,
    required this.args,
    required this.repository,
    required this.archiveService,
    this.cacheScope,
    this.enableImmersiveBars = true,
  });

  final MangaReaderRouteArgs args;
  final IMangaRepository repository;
  final MangaArchiveService archiveService;
  final MangaImageCacheScope? cacheScope;
  final bool enableImmersiveBars;

  @override
  State<MangaReaderPage> createState() => _MangaReaderPageState();
}

class _MangaReaderPageState extends State<MangaReaderPage>
    with SingleTickerProviderStateMixin {
  static const Color _canvasBackgroundColor = Color(0xFF0B0B0E);
  static const Duration _hudAnimationDuration = Duration(milliseconds: 160);

  late final MangaReaderController _controller;
  late final MangaImageCacheScope _cacheScope;
  late final AnimationController _hudAnimationController;
  late final Animation<double> _hudOpacity;

  final FocusNode _focusNode = FocusNode(debugLabel: 'MangaReaderFocus');
  GlobalKey<MangaVerticalReaderViewState> _verticalViewKey =
      GlobalKey<MangaVerticalReaderViewState>();
  GlobalKey<MangaSinglePageReaderViewState> _singleViewKey =
      GlobalKey<MangaSinglePageReaderViewState>();
  GlobalKey<MangaDoublePageReaderViewState> _doubleViewKey =
      GlobalKey<MangaDoublePageReaderViewState>();

  double? _sliderDraftValue;
  Size? _lastViewportSize;
  double? _lastDevicePixelRatio;
  bool _isExiting = false;

  void _resetReaderViewKeys() {
    _verticalViewKey = GlobalKey<MangaVerticalReaderViewState>();
    _singleViewKey = GlobalKey<MangaSinglePageReaderViewState>();
    _doubleViewKey = GlobalKey<MangaDoublePageReaderViewState>();
  }

  @override
  void initState() {
    super.initState();
    _controller = MangaReaderController(
      manga: widget.args.manga,
      repository: widget.repository,
      initialChapterIndex: widget.args.initialChapterIndex,
      initialPageIndex: widget.args.initialPageIndex,
      startFromBeginning: widget.args.startFromBeginning,
    );
    _cacheScope =
        widget.cacheScope ??
        MangaImageCacheScope(archiveService: widget.archiveService);

    _hudAnimationController = AnimationController(
      vsync: this,
      duration: _hudAnimationDuration,
      value: _controller.showOverlay ? 1.0 : 0.0,
    )..addStatusListener(_handleHudAnimationStatus);
    _hudOpacity = CurvedAnimation(
      parent: _hudAnimationController,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );

    _controller.addListener(_handleControllerChanged);

    if (widget.enableImmersiveBars) {
      unawaited(
        DisplayModeService.setSystemBarsHidden(owner: this, hidden: true),
      );
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _triggerPreload();
    });
  }

  @override
  void dispose() {
    _controller.removeListener(_handleControllerChanged);
    _hudAnimationController.removeStatusListener(_handleHudAnimationStatus);
    unawaited(_controller.saveProgressNow());
    _cacheScope.releaseAll();
    if (widget.enableImmersiveBars) {
      unawaited(DisplayModeService.releaseSystemBars(this));
    }
    _hudAnimationController.dispose();
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _handleHudAnimationStatus(AnimationStatus status) {
    if (!mounted) return;
    if (status == AnimationStatus.dismissed && !_controller.showOverlay) {
      setState(() {});
    }
  }

  void _handleControllerChanged() {
    if (!mounted) return;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (_controller.showOverlay) {
      if (disableAnimations) {
        _hudAnimationController.value = 1.0;
      } else if (_hudAnimationController.status != AnimationStatus.forward &&
          _hudAnimationController.status != AnimationStatus.completed) {
        unawaited(_hudAnimationController.forward());
      }
    } else {
      if (disableAnimations) {
        _hudAnimationController.value = 0.0;
      } else if (_hudAnimationController.status != AnimationStatus.reverse &&
          _hudAnimationController.status != AnimationStatus.dismissed) {
        unawaited(_hudAnimationController.reverse());
      }
    }
    setState(() {});
  }

  Future<void> _handleExit([Object? result]) async {
    if (_isExiting) return;
    _isExiting = true;
    await _controller.saveProgressNow();
    if (!mounted) return;
    Navigator.of(context).pop(result);
  }

  int _computeEffectiveCacheWidth(Size viewportSize, double dpr) {
    final logicalWidth = _controller.readingMode == MangaReadingMode.doublePage
        ? viewportSize.width / 2.0
        : viewportSize.width;
    return MangaImageCacheScope.computeCacheWidth(
      logicalWidth: logicalWidth,
      devicePixelRatio: dpr,
    );
  }

  void _triggerPreload() {
    if (!mounted || _cacheScope.isDisposed) return;
    final pages = _controller.currentPages;
    if (pages.isEmpty) return;

    final media = MediaQuery.maybeOf(context);
    final viewportSize =
        _lastViewportSize ?? media?.size ?? const Size(400, 800);
    final dpr = _lastDevicePixelRatio ?? media?.devicePixelRatio ?? 1.0;
    final cacheWidth = _computeEffectiveCacheWidth(viewportSize, dpr);

    unawaited(
      _cacheScope.preloadAround(
        context: context,
        pages: pages,
        centerIndex: _controller.pageIndex,
        preloadCount: _controller.preloadPages,
        cacheWidth: cacheWidth,
      ),
    );
  }

  void _handleViewportMetricsChanged(Size viewportSize, double dpr) {
    final prevSize = _lastViewportSize;
    final prevDpr = _lastDevicePixelRatio;
    final sizeChanged =
        prevSize == null ||
        (prevSize.width - viewportSize.width).abs() > 1.0 ||
        (prevSize.height - viewportSize.height).abs() > 1.0;
    final dprChanged = prevDpr == null || (prevDpr - dpr).abs() > 0.01;
    if (!sizeChanged && !dprChanged) {
      return;
    }

    _lastViewportSize = viewportSize;
    _lastDevicePixelRatio = dpr;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _triggerPreload();
    });
  }

  void _handlePageChanged(int newPageIndex) {
    if (_sliderDraftValue != null) {
      return;
    }
    _controller.updateCurrentPage(newPageIndex);
    _triggerPreload();
  }

  Future<void> _handleModeChanged(MangaReadingMode mode) async {
    if (mode == _controller.readingMode) return;
    setState(() {
      _sliderDraftValue = null;
    });
    await _controller.setReadingMode(mode);
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _triggerPreload();
    });
  }

  void _cycleReadingMode() {
    final nextMode = switch (_controller.readingMode) {
      MangaReadingMode.vertical => MangaReadingMode.single,
      MangaReadingMode.single => MangaReadingMode.doublePage,
      MangaReadingMode.doublePage => MangaReadingMode.vertical,
    };
    unawaited(_handleModeChanged(nextMode));
  }

  void _toggleReadingDirection() {
    final nextDirection = _controller.readingDirection.isRtl
        ? MangaReadingDirection.ltr
        : MangaReadingDirection.rtl;
    unawaited(_controller.setReadingDirection(nextDirection));
  }

  Future<void> _handlePreloadPagesChanged(int pages) async {
    await _controller.setPreloadPages(pages);
    if (!mounted) return;
    _triggerPreload();
  }

  Future<void> _switchToChapter(int chapterIndex, {int initialPage = 0}) async {
    if (widget.args.manga.chapters.isEmpty) return;
    final clampedChapter = chapterIndex.clamp(
      0,
      widget.args.manga.chapters.length - 1,
    );
    final chapterChanged = clampedChapter != _controller.chapterIndex;
    if (chapterChanged) {
      _cacheScope.resetForChapterChange();
      _resetReaderViewKeys();
    }
    setState(() {
      _sliderDraftValue = null;
    });
    await _controller.goToChapter(clampedChapter, initialPage: initialPage);
    if (!mounted) return;
    if (!chapterChanged) {
      _resetActiveViewZoom(animate: false);
      _jumpActiveViewToPage(_controller.pageIndex);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _triggerPreload();
    });
  }

  Future<void> _handleNextChapter() async {
    if (!_controller.hasNextChapter) return;
    await _switchToChapter(_controller.chapterIndex + 1, initialPage: 0);
  }

  Future<void> _handlePreviousChapter() async {
    if (!_controller.hasPreviousChapter) return;
    await _switchToChapter(_controller.chapterIndex - 1, initialPage: 0);
  }

  Future<void> _handleStartFromBeginning() async {
    final chapterChanged = _controller.chapterIndex != 0;
    if (chapterChanged) {
      _cacheScope.resetForChapterChange();
      _resetReaderViewKeys();
    }
    setState(() {
      _sliderDraftValue = null;
    });
    await _controller.startFromBeginning();
    if (!mounted) return;
    if (!chapterChanged) {
      _resetActiveViewZoom(animate: false);
      _jumpActiveViewToPage(0);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _triggerPreload();
    });
  }

  void _jumpActiveViewToPage(int pageIndex) {
    switch (_controller.readingMode) {
      case MangaReadingMode.vertical:
        unawaited(_verticalViewKey.currentState?.jumpToPage(pageIndex));
      case MangaReadingMode.single:
        _singleViewKey.currentState?.jumpToPage(pageIndex);
      case MangaReadingMode.doublePage:
        _doubleViewKey.currentState?.jumpToPage(pageIndex);
    }
  }

  void _resetActiveViewZoom({bool animate = true}) {
    switch (_controller.readingMode) {
      case MangaReadingMode.vertical:
        _verticalViewKey.currentState?.resetZoom(animate: animate);
      case MangaReadingMode.single:
        _singleViewKey.currentState?.resetZoom(animate: animate);
      case MangaReadingMode.doublePage:
        _doubleViewKey.currentState?.resetZoom(animate: animate);
    }
  }

  void _turnForward() {
    switch (_controller.readingMode) {
      case MangaReadingMode.vertical:
        final viewportHeight =
            _lastViewportSize?.height ?? MediaQuery.sizeOf(context).height;
        _verticalViewKey.currentState?.scrollByDelta(viewportHeight * 0.82);
      case MangaReadingMode.single:
        _singleViewKey.currentState?.nextPage();
      case MangaReadingMode.doublePage:
        _doubleViewKey.currentState?.nextSpread();
    }
  }

  void _turnBackward() {
    switch (_controller.readingMode) {
      case MangaReadingMode.vertical:
        final viewportHeight =
            _lastViewportSize?.height ?? MediaQuery.sizeOf(context).height;
        _verticalViewKey.currentState?.scrollByDelta(-viewportHeight * 0.82);
      case MangaReadingMode.single:
        _singleViewKey.currentState?.previousPage();
      case MangaReadingMode.doublePage:
        _doubleViewKey.currentState?.previousSpread();
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent) {
        unawaited(_handleExit());
      }
      return KeyEventResult.handled;
    }

    if (_controller.currentPages.isEmpty) {
      return KeyEventResult.ignored;
    }

    final mode = _controller.readingMode;
    final viewportHeight =
        _lastViewportSize?.height ?? MediaQuery.sizeOf(context).height;

    if (key == LogicalKeyboardKey.arrowLeft) {
      if (mode == MangaReadingMode.vertical) {
        return KeyEventResult.ignored;
      }
      if (_controller.readingDirection.isRtl) {
        _turnForward();
      } else {
        _turnBackward();
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowRight) {
      if (mode == MangaReadingMode.vertical) {
        return KeyEventResult.ignored;
      }
      if (_controller.readingDirection.isRtl) {
        _turnBackward();
      } else {
        _turnForward();
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowDown) {
      if (mode == MangaReadingMode.vertical) {
        _verticalViewKey.currentState?.scrollByDelta(viewportHeight * 0.35);
      } else {
        _turnForward();
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.pageDown || key == LogicalKeyboardKey.space) {
      _turnForward();
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowUp) {
      if (mode == MangaReadingMode.vertical) {
        _verticalViewKey.currentState?.scrollByDelta(-viewportHeight * 0.35);
      } else {
        _turnBackward();
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.pageUp) {
      _turnBackward();
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  void _openChapterSheet() {
    unawaited(
      showMangaChapterSheet(
        context: context,
        manga: widget.args.manga,
        currentChapterIndex: _controller.chapterIndex,
        onChapterSelected: (int index) {
          unawaited(_switchToChapter(index));
        },
        onStartFromBeginning: () {
          unawaited(_handleStartFromBeginning());
        },
      ),
    );
  }

  void _openSettingsSheet() {
    unawaited(
      showMangaReaderSettingsSheet(
        context: context,
        currentMode: _controller.readingMode,
        currentDirection: _controller.readingDirection,
        currentPreloadPages: _controller.preloadPages,
        onModeChanged: (MangaReadingMode mode) {
          unawaited(_handleModeChanged(mode));
        },
        onDirectionChanged: (MangaReadingDirection direction) {
          unawaited(_controller.setReadingDirection(direction));
        },
        onPreloadPagesChanged: (int pages) {
          unawaited(_handlePreloadPagesChanged(pages));
        },
        onStartFromBeginning: () {
          unawaited(_handleStartFromBeginning());
        },
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ColoredBox(
          color: Colors.black.withValues(alpha: 0.78),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                children: [
                  IconButton(
                    tooltip: '返回',
                    icon: const Icon(
                      Icons.arrow_back_rounded,
                      color: Colors.white,
                    ),
                    onPressed: _handleExit,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      widget.args.manga.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        Expanded(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.menu_book_outlined,
                    size: 48,
                    color: Colors.white.withValues(alpha: 0.48),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    '当前章节暂无可阅读图片',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: Colors.white.withValues(alpha: 0.86),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 16),
                  FilledButton.tonalIcon(
                    onPressed: _handleExit,
                    icon: const Icon(Icons.arrow_back_rounded, size: 18),
                    label: const Text('返回'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildReaderView() {
    final pages = _controller.currentPages;

    return switch (_controller.readingMode) {
      MangaReadingMode.vertical => MangaVerticalReaderView(
        key: _verticalViewKey,
        pages: pages,
        cacheScope: _cacheScope,
        initialPageIndex: _controller.pageIndex,
        preloadPages: _controller.preloadPages,
        chapterTitle: _controller.currentChapter?.title ?? '',
        hasNextChapter: _controller.hasNextChapter,
        onPageChanged: _handlePageChanged,
        onSingleTap: _controller.toggleOverlay,
        onZoomChanged: _controller.setZoomed,
        onRequestNextChapter: () => unawaited(_handleNextChapter()),
      ),
      MangaReadingMode.single => MangaSinglePageReaderView(
        key: _singleViewKey,
        pages: pages,
        cacheScope: _cacheScope,
        initialPageIndex: _controller.pageIndex,
        direction: _controller.readingDirection,
        onPageChanged: _handlePageChanged,
        onSingleTap: _controller.toggleOverlay,
        onZoomChanged: _controller.setZoomed,
      ),
      MangaReadingMode.doublePage => MangaDoublePageReaderView(
        key: _doubleViewKey,
        pages: pages,
        cacheScope: _cacheScope,
        initialPageIndex: _controller.pageIndex,
        direction: _controller.readingDirection,
        onPageChanged: _handlePageChanged,
        onSingleTap: _controller.toggleOverlay,
        onZoomChanged: _controller.setZoomed,
      ),
    };
  }

  IconData _modeIcon(MangaReadingMode mode) {
    return switch (mode) {
      MangaReadingMode.vertical => Icons.view_day_outlined,
      MangaReadingMode.single => Icons.crop_portrait_rounded,
      MangaReadingMode.doublePage => Icons.menu_book_rounded,
    };
  }

  Widget _buildTopBar(BuildContext context, double viewportWidth) {
    final theme = Theme.of(context);
    final chapterTitle = _controller.currentChapter?.title;
    final showSubtitle =
        chapterTitle != null &&
        chapterTitle.isNotEmpty &&
        chapterTitle != widget.args.manga.title;
    final compactPill = viewportWidth < 360;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.78),
          border: Border(
            bottom: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
          ),
        ),
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                IconButton(
                  tooltip: '返回',
                  icon: const Icon(
                    Icons.arrow_back_rounded,
                    color: Colors.white,
                  ),
                  onPressed: _handleExit,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.args.manga.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (showSubtitle)
                        Text(
                          chapterTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: Colors.white.withValues(alpha: 0.72),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Tooltip(
                  message: '切换阅读模式',
                  child: Material(
                    color: Colors.white.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(20),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: _cycleReadingMode,
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: compactPill ? 10 : 12,
                          vertical: 7,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _modeIcon(_controller.readingMode),
                              size: 16,
                              color: Colors.white.withValues(alpha: 0.92),
                            ),
                            if (!compactPill) ...[
                              const SizedBox(width: 6),
                              Text(
                                _controller.readingMode.label,
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: Colors.white.withValues(alpha: 0.94),
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '章节目录',
                  icon: const Icon(
                    Icons.format_list_bulleted_rounded,
                    color: Colors.white,
                  ),
                  onPressed: _openChapterSheet,
                ),
                IconButton(
                  tooltip: '阅读设置',
                  icon: const Icon(Icons.tune_rounded, color: Colors.white),
                  onPressed: _openSettingsSheet,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBottomBar(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final pageCount = _controller.pageCount;
    final hasMultiChapter = _controller.chapterCount > 1;
    final int displayedPageIndex = _sliderDraftValue != null
        ? _sliderDraftValue!
              .round()
              .clamp(0, math.max(0, pageCount - 1))
              .toInt()
        : _controller.pageIndex;
    final progressLabel = _controller.formatPageProgress(displayedPageIndex);

    final double sliderMax = math.max(1, pageCount - 1).toDouble();
    final double sliderValue =
        (_sliderDraftValue ?? _controller.pageIndex.toDouble()).clamp(
          0.0,
          sliderMax,
        );

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.78),
          border: Border(
            top: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
          ),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    if (hasMultiChapter)
                      _HudChapterButton(
                        label: '上一话',
                        icon: Icons.skip_previous_rounded,
                        iconFirst: true,
                        enabled: _controller.hasPreviousChapter,
                        onPressed: () => unawaited(_handlePreviousChapter()),
                      )
                    else
                      const SizedBox(width: 8),
                    Expanded(
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Text(
                            progressLabel,
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (hasMultiChapter)
                      _HudChapterButton(
                        label: '下一话',
                        icon: Icons.skip_next_rounded,
                        iconFirst: false,
                        enabled: _controller.hasNextChapter,
                        onPressed: () => unawaited(_handleNextChapter()),
                      )
                    else
                      const SizedBox(width: 8),
                  ],
                ),
                const SizedBox(height: 2),
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    activeTrackColor: colorScheme.primary,
                    thumbColor: colorScheme.primary,
                    inactiveTrackColor: Colors.white.withValues(alpha: 0.24),
                    disabledActiveTrackColor: Colors.white.withValues(
                      alpha: 0.24,
                    ),
                    disabledInactiveTrackColor: Colors.white.withValues(
                      alpha: 0.16,
                    ),
                    disabledThumbColor: Colors.white.withValues(alpha: 0.45),
                    overlayColor: colorScheme.primary.withValues(alpha: 0.20),
                    trackHeight: 4,
                  ),
                  child: Slider(
                    min: 0,
                    max: sliderMax,
                    value: pageCount <= 1 ? 0 : sliderValue,
                    onChanged: pageCount <= 1
                        ? null
                        : (double rawValue) {
                            final target = rawValue.round().clamp(
                              0,
                              pageCount - 1,
                            );
                            setState(() {
                              _sliderDraftValue = rawValue;
                            });
                            if (target != _controller.pageIndex) {
                              _controller.updateCurrentPage(
                                target,
                                persist: false,
                              );
                              _jumpActiveViewToPage(target);
                            }
                          },
                    onChangeEnd: pageCount <= 1
                        ? null
                        : (double rawValue) {
                            final target = rawValue.round().clamp(
                              0,
                              pageCount - 1,
                            );
                            setState(() {
                              _sliderDraftValue = null;
                            });
                            _controller.updateCurrentPage(
                              target,
                              persist: true,
                            );
                            _jumpActiveViewToPage(target);
                            _triggerPreload();
                          },
                  ),
                ),
                const SizedBox(height: 4),
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _HudModeSegmentedStrip(
                      currentMode: _controller.readingMode,
                      onModeSelected: (MangaReadingMode mode) =>
                          unawaited(_handleModeChanged(mode)),
                    ),
                    _HudQuickActionChip(
                      icon: Icons.swap_horiz_rounded,
                      label: _controller.readingDirection.shortLabel,
                      onPressed: _toggleReadingDirection,
                    ),
                    _HudQuickActionChip(
                      icon: Icons.replay_rounded,
                      label: '从头开始',
                      onPressed: () => unawaited(_handleStartFromBeginning()),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasPages =
        widget.args.manga.chapters.isNotEmpty &&
        _controller.currentPages.isNotEmpty;
    final showHudTree =
        _controller.showOverlay || !_hudAnimationController.isDismissed;
    final dpr = MediaQuery.devicePixelRatioOf(context);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? result) async {
        if (didPop) return;
        await _handleExit(result);
      },
      child: Focus(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: _handleKeyEvent,
        child: Scaffold(
          backgroundColor: _canvasBackgroundColor,
          body: !hasPages
              ? _buildEmptyState(context)
              : LayoutBuilder(
                  builder: (BuildContext context, BoxConstraints constraints) {
                    final viewportSize = Size(
                      constraints.maxWidth.isFinite && constraints.maxWidth > 0
                          ? constraints.maxWidth
                          : MediaQuery.sizeOf(context).width,
                      constraints.maxHeight.isFinite &&
                              constraints.maxHeight > 0
                          ? constraints.maxHeight
                          : MediaQuery.sizeOf(context).height,
                    );
                    _handleViewportMetricsChanged(viewportSize, dpr);

                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        _buildReaderView(),
                        if (showHudTree) ...[
                          Positioned(
                            top: 0,
                            left: 0,
                            right: 0,
                            child: IgnorePointer(
                              ignoring: !_controller.showOverlay,
                              child: FadeTransition(
                                opacity: _hudOpacity,
                                child: _buildTopBar(
                                  context,
                                  viewportSize.width,
                                ),
                              ),
                            ),
                          ),
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: IgnorePointer(
                              ignoring: !_controller.showOverlay,
                              child: FadeTransition(
                                opacity: _hudOpacity,
                                child: _buildBottomBar(context),
                              ),
                            ),
                          ),
                        ],
                      ],
                    );
                  },
                ),
        ),
      ),
    );
  }
}

class _HudChapterButton extends StatelessWidget {
  const _HudChapterButton({
    required this.label,
    required this.icon,
    required this.iconFirst,
    required this.enabled,
    required this.onPressed,
  });

  final String label;
  final IconData icon;
  final bool iconFirst;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final foreground = enabled
        ? Colors.white.withValues(alpha: 0.92)
        : Colors.white.withValues(alpha: 0.34);

    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: enabled ? onPressed : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (iconFirst) ...[
                Icon(icon, size: 18, color: foreground),
                const SizedBox(width: 2),
              ],
              Text(
                label,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: foreground,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (!iconFirst) ...[
                const SizedBox(width: 2),
                Icon(icon, size: 18, color: foreground),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _HudModeSegmentedStrip extends StatelessWidget {
  const _HudModeSegmentedStrip({
    required this.currentMode,
    required this.onModeSelected,
  });

  final MangaReadingMode currentMode;
  final ValueChanged<MangaReadingMode> onModeSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final mode in MangaReadingMode.values)
              _ModeChipItem(
                label: mode.shortLabel,
                selected: mode == currentMode,
                selectedBackground: colorScheme.primaryContainer,
                selectedForeground: colorScheme.onPrimaryContainer,
                onTap: () => onModeSelected(mode),
              ),
          ],
        ),
      ),
    );
  }
}

class _ModeChipItem extends StatelessWidget {
  const _ModeChipItem({
    required this.label,
    required this.selected,
    required this.selectedBackground,
    required this.selectedForeground,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color selectedBackground;
  final Color selectedForeground;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: selected ? selectedBackground : Colors.transparent,
      borderRadius: BorderRadius.circular(13),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          child: Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: selected
                  ? selectedForeground
                  : Colors.white.withValues(alpha: 0.84),
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

class _HudQuickActionChip extends StatelessWidget {
  const _HudQuickActionChip({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: Colors.white.withValues(alpha: 0.10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: Colors.white.withValues(alpha: 0.88)),
              const SizedBox(width: 5),
              Text(
                label,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: Colors.white.withValues(alpha: 0.90),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
