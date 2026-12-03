import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/pages/manga/widgets/manga_page_image.dart';
import 'package:kazumi/pages/manga/widgets/manga_zoomable_viewport.dart';
import 'package:kazumi/services/manga/manga_image_provider.dart';
import 'package:scrollview_observer/scrollview_observer.dart';

const double _defaultMangaPageAspectRatio = 0.707;
const Duration _wheelTurnDebounce = Duration(milliseconds: 220);
const Duration _pageTurnAnimationDuration = Duration(milliseconds: 200);

/// Continuous vertical (webtoon) manga reader view with lazy decoding,
/// aspect-ratio memory for jitter-free layout, viewport zoom, and visible page
/// observation via [ListViewObserver].
class MangaVerticalReaderView extends StatefulWidget {
  const MangaVerticalReaderView({
    super.key,
    required this.pages,
    required this.cacheScope,
    required this.initialPageIndex,
    required this.preloadPages,
    required this.chapterTitle,
    required this.hasNextChapter,
    required this.onPageChanged,
    required this.onSingleTap,
    required this.onZoomChanged,
    required this.onRequestNextChapter,
  });

  final List<MangaPageSource> pages;
  final MangaImageCacheScope cacheScope;
  final int initialPageIndex;
  final int preloadPages;
  final String chapterTitle;
  final bool hasNextChapter;
  final ValueChanged<int> onPageChanged;
  final VoidCallback onSingleTap;
  final ValueChanged<bool> onZoomChanged;
  final VoidCallback onRequestNextChapter;

  @override
  State<MangaVerticalReaderView> createState() =>
      MangaVerticalReaderViewState();
}

class MangaVerticalReaderViewState extends State<MangaVerticalReaderView> {
  late final ScrollController _scrollController;
  late final ListObserverController _observerController;
  final MangaZoomableViewportController _zoomController =
      MangaZoomableViewportController();

  final Map<String, double> _aspectRatios = <String, double>{};

  bool _isZoomed = false;
  bool _isProgrammaticJump = false;
  int _jumpSequence = 0;
  int _lastReportedPageIndex = 0;

  @override
  void initState() {
    super.initState();
    _lastReportedPageIndex = _clampedIndex(widget.initialPageIndex);
    _scrollController = ScrollController();
    _observerController = ListObserverController(controller: _scrollController)
      ..cacheJumpIndexOffset = false;

    if (widget.initialPageIndex > 0 && widget.pages.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(jumpToPage(widget.initialPageIndex));
      });
    }
  }

  @override
  void didUpdateWidget(covariant MangaVerticalReaderView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_samePageList(oldWidget.pages, widget.pages)) {
      _aspectRatios.clear();
      _zoomController.resetZoom(animate: false);
      _lastReportedPageIndex = _clampedIndex(widget.initialPageIndex);
      if (_isZoomed) {
        _isZoomed = false;
        widget.onZoomChanged(false);
      }
      if (widget.pages.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          unawaited(jumpToPage(widget.initialPageIndex));
        });
      }
    }
  }

  @override
  void dispose() {
    _zoomController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  int _clampedIndex(int index) {
    if (widget.pages.isEmpty) return 0;
    return index.clamp(0, widget.pages.length - 1);
  }

  /// Jumps directly to page [index] without emitting intermediate scroll noise.
  Future<void> jumpToPage(int index) async {
    if (!mounted || widget.pages.isEmpty) {
      return;
    }
    final target = _clampedIndex(index);
    _lastReportedPageIndex = target;

    if (!_scrollController.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(jumpToPage(target));
        }
      });
      return;
    }

    final seq = ++_jumpSequence;
    _isProgrammaticJump = true;
    try {
      await _observerController.jumpTo(index: target);
    } catch (_) {
      // ScrollView may detach while switching modes or leaving the reader.
    } finally {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _jumpSequence == seq) {
          _isProgrammaticJump = false;
        }
      });
    }
  }

  /// Scrolls vertically by [dy] logical pixels (used by keyboard navigation).
  void scrollByDelta(double dy) {
    if (!mounted || !_scrollController.hasClients || _isZoomed || dy == 0) {
      return;
    }
    final position = _scrollController.position;
    final target = (position.pixels + dy).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if ((target - position.pixels).abs() < 0.5) {
      return;
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      _scrollController.jumpTo(target);
    } else {
      unawaited(
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  /// Resets the vertical viewport zoom level back to `1.0x`.
  void resetZoom({bool animate = true}) {
    _zoomController.resetZoom(animate: animate);
  }

  void _handleZoomChanged(bool zoomed) {
    if (_isZoomed == zoomed) return;
    setState(() {
      _isZoomed = zoomed;
    });
    widget.onZoomChanged(zoomed);
  }

  void _handleAspectRatioResolved(String pageId, double ratio) {
    final clamped = ratio.clamp(0.08, 6.0);
    final previous = _aspectRatios[pageId];
    if (previous != null && (previous - clamped).abs() < 0.005) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _aspectRatios[pageId] = clamped;
    });
  }

  void _handleObserve(ListViewObserveModel resultModel) {
    if (_isProgrammaticJump || widget.pages.isEmpty) {
      return;
    }
    final observed = _pickObservedPageIndex(resultModel);
    if (observed == null || observed == _lastReportedPageIndex) {
      return;
    }
    _lastReportedPageIndex = observed;
    widget.onPageChanged(observed);
  }

  int? _pickObservedPageIndex(ListViewObserveModel resultModel) {
    final pageCount = widget.pages.length;
    if (pageCount == 0) return null;

    final pageChildren = resultModel.displayingChildModelList
        .where((child) => child.index >= 0 && child.index < pageCount)
        .toList(growable: false);

    if (pageChildren.isEmpty) {
      final first = resultModel.firstChild;
      if (first == null) return null;
      return first.index.clamp(0, pageCount - 1);
    }

    final anchorY = pageChildren.first.viewportMainAxisExtent * 0.35;
    for (final child in pageChildren) {
      final top = child.leadingMarginToViewport;
      final bottom = top + child.mainAxisSize;
      if (top <= anchorY && bottom >= anchorY) {
        return child.index;
      }
    }

    var best = pageChildren.first;
    for (final child in pageChildren.skip(1)) {
      if (child.visibleMainAxisSize > best.visibleMainAxisSize) {
        best = child;
      }
    }
    return best.index;
  }

  Widget _buildChapterFooter(BuildContext context) {
    final theme = Theme.of(context);
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(24, 36, 24, 40 + bottomInset),
      color: const Color(0xFF0E0E12),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: const Color(0xFF191A20),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.08),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.chapterTitle.isNotEmpty) ...[
                    Text(
                      widget.chapterTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: Colors.white.withValues(alpha: 0.62),
                      ),
                    ),
                    const SizedBox(height: 6),
                  ],
                  Text(
                    widget.hasNextChapter ? '本章已完结' : '已读完最后一话',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: Colors.white.withValues(alpha: 0.94),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (widget.hasNextChapter) ...[
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: widget.onRequestNextChapter,
                      icon: const Icon(Icons.skip_next_rounded, size: 20),
                      label: const Text('下一话'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final viewportWidth = constraints.maxWidth.isFinite &&
                constraints.maxWidth > 0
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final viewportHeight = constraints.maxHeight.isFinite &&
                constraints.maxHeight > 0
            ? constraints.maxHeight
            : MediaQuery.sizeOf(context).height;

        final cacheWidth = MangaImageCacheScope.computeCacheWidth(
          logicalWidth: viewportWidth,
          devicePixelRatio: dpr,
        );
        final double cacheExtent = math.min(viewportHeight * 1.5, 1600.0);

        return MangaZoomableViewport(
          controller: _zoomController,
          onSingleTap: widget.onSingleTap,
          onZoomChanged: _handleZoomChanged,
          child: ListViewObserver(
            controller: _observerController,
            onObserve: _handleObserve,
            child: ListView.builder(
              controller: _scrollController,
              physics: _isZoomed
                  ? const NeverScrollableScrollPhysics()
                  : const BouncingScrollPhysics(),
              padding: EdgeInsets.zero,
              scrollCacheExtent: ScrollCacheExtent.pixels(cacheExtent),
              itemCount: widget.pages.length + 1,
              itemBuilder: (BuildContext context, int index) {
                if (index >= widget.pages.length) {
                  return _buildChapterFooter(context);
                }
                final page = widget.pages[index];
                final aspectRatio =
                    _aspectRatios[page.id] ?? _defaultMangaPageAspectRatio;
                final itemHeight = (viewportWidth / aspectRatio).clamp(
                  80.0,
                  viewportWidth * 12.0,
                );
                return SizedBox(
                  width: viewportWidth,
                  height: itemHeight,
                  child: MangaPageImage(
                    page: page,
                    cacheScope: widget.cacheScope,
                    cacheWidth: cacheWidth,
                    pageIndex: index,
                    fit: BoxFit.fitWidth,
                    fallbackAspectRatio: aspectRatio,
                    onAspectRatioResolved: (double ratio) =>
                        _handleAspectRatioResolved(page.id, ratio),
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}

/// Single-page horizontal swipe manga reader view supporting RTL/LTR direction,
/// pinch/double-tap zoom lock, and debounced desktop mouse-wheel page turning.
class MangaSinglePageReaderView extends StatefulWidget {
  const MangaSinglePageReaderView({
    super.key,
    required this.pages,
    required this.cacheScope,
    required this.initialPageIndex,
    required this.direction,
    required this.onPageChanged,
    required this.onSingleTap,
    required this.onZoomChanged,
    this.onBoundarySwipe,
  });

  final List<MangaPageSource> pages;
  final MangaImageCacheScope cacheScope;
  final int initialPageIndex;
  final MangaReadingDirection direction;
  final ValueChanged<int> onPageChanged;
  final VoidCallback onSingleTap;
  final ValueChanged<bool> onZoomChanged;

  /// Optional callback fired when user overscrolls past chapter boundaries
  /// (`true` = next chapter, `false` = previous chapter).
  final ValueChanged<bool>? onBoundarySwipe;

  @override
  State<MangaSinglePageReaderView> createState() =>
      MangaSinglePageReaderViewState();
}

class MangaSinglePageReaderViewState extends State<MangaSinglePageReaderView> {
  static const double _boundaryOverscrollThreshold = 72.0;

  late final PageController _pageController;
  final Map<int, MangaZoomableViewportController> _zoomControllers =
      <int, MangaZoomableViewportController>{};

  late int _currentPageIndex;
  bool _isZoomed = false;
  DateTime? _lastWheelTurnAt;
  bool _boundaryTriggeredForDrag = false;

  @override
  void initState() {
    super.initState();
    _currentPageIndex = _clampedIndex(widget.initialPageIndex);
    _pageController = PageController(initialPage: _currentPageIndex);
  }

  @override
  void didUpdateWidget(covariant MangaSinglePageReaderView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_samePageList(oldWidget.pages, widget.pages)) {
      _disposeAllZoomControllers();
      _currentPageIndex = _clampedIndex(widget.initialPageIndex);
      if (_isZoomed) {
        _isZoomed = false;
        widget.onZoomChanged(false);
      }
      if (_pageController.hasClients && widget.pages.isNotEmpty) {
        _pageController.jumpToPage(_currentPageIndex);
      }
    }
  }

  @override
  void dispose() {
    _disposeAllZoomControllers();
    _pageController.dispose();
    super.dispose();
  }

  int _clampedIndex(int index) {
    if (widget.pages.isEmpty) return 0;
    return index.clamp(0, widget.pages.length - 1);
  }

  MangaZoomableViewportController _zoomControllerFor(int index) {
    return _zoomControllers.putIfAbsent(
      index,
      MangaZoomableViewportController.new,
    );
  }

  void _evictDistantZoomControllers(int centerIndex) {
    final staleKeys = _zoomControllers.keys
        .where((int k) => (k - centerIndex).abs() > 3)
        .toList(growable: false);
    for (final key in staleKeys) {
      _zoomControllers.remove(key)?.dispose();
    }
  }

  void _disposeAllZoomControllers() {
    for (final controller in _zoomControllers.values) {
      controller.dispose();
    }
    _zoomControllers.clear();
  }

  /// Jumps directly to page [index].
  void jumpToPage(int index) {
    if (!mounted || widget.pages.isEmpty) {
      return;
    }
    final target = _clampedIndex(index);
    if (target == _currentPageIndex) {
      return;
    }
    resetZoom(animate: false);
    _currentPageIndex = target;
    if (_pageController.hasClients) {
      _pageController.jumpToPage(target);
    }
  }

  /// Advances to the next logical page; returns `false` if already at the end.
  bool nextPage() {
    if (!mounted || widget.pages.isEmpty) {
      return false;
    }
    if (_currentPageIndex >= widget.pages.length - 1) {
      return false;
    }
    _animateOrJumpTo(_currentPageIndex + 1);
    return true;
  }

  /// Moves back to the previous logical page; returns `false` if at page 0.
  bool previousPage() {
    if (!mounted || widget.pages.isEmpty) {
      return false;
    }
    if (_currentPageIndex <= 0) {
      return false;
    }
    _animateOrJumpTo(_currentPageIndex - 1);
    return true;
  }

  /// Resets zoom on the currently visible page.
  void resetZoom({bool animate = true}) {
    _zoomControllers[_currentPageIndex]?.resetZoom(animate: animate);
    if (_isZoomed) {
      setState(() {
        _isZoomed = false;
      });
      widget.onZoomChanged(false);
    }
  }

  void _animateOrJumpTo(int target) {
    resetZoom(animate: false);
    if (!_pageController.hasClients) {
      return;
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      _pageController.jumpToPage(target);
    } else {
      unawaited(
        _pageController.animateToPage(
          target,
          duration: _pageTurnAnimationDuration,
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  void _handlePageChanged(int index) {
    final previous = _currentPageIndex;
    if (previous != index) {
      _zoomControllers[previous]?.resetZoom(animate: false);
    }
    _currentPageIndex = index;
    _evictDistantZoomControllers(index);
    if (_isZoomed) {
      setState(() {
        _isZoomed = false;
      });
      widget.onZoomChanged(false);
    }
    widget.onPageChanged(index);
  }

  void _handleZoomChanged(int pageIndex, bool zoomed) {
    if (pageIndex != _currentPageIndex && zoomed) {
      return;
    }
    if (_isZoomed == zoomed) return;
    setState(() {
      _isZoomed = zoomed;
    });
    widget.onZoomChanged(zoomed);
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (_isZoomed) return;
    if (HardwareKeyboard.instance.isControlPressed) return;
    if (event.scrollDelta.dy == 0) return;

    GestureBinding.instance.pointerSignalResolver.register(
      event,
      _resolveMouseWheelTurn,
    );
  }

  void _resolveMouseWheelTurn(PointerSignalEvent event) {
    if (!mounted || _isZoomed || event is! PointerScrollEvent) {
      return;
    }
    final dy = event.scrollDelta.dy;
    if (dy == 0) return;

    final now = DateTime.now();
    final last = _lastWheelTurnAt;
    if (last != null && now.difference(last) < _wheelTurnDebounce) {
      return;
    }
    _lastWheelTurnAt = now;

    if (dy > 0) {
      nextPage();
    } else {
      previousPage();
    }
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    final onBoundary = widget.onBoundarySwipe;
    if (onBoundary == null) return false;
    if (notification is ScrollStartNotification) {
      _boundaryTriggeredForDrag = false;
    } else if (notification is ScrollUpdateNotification &&
        !_boundaryTriggeredForDrag &&
        notification.dragDetails != null) {
      final metrics = notification.metrics;
      if (metrics.pixels > metrics.maxScrollExtent + _boundaryOverscrollThreshold) {
        _boundaryTriggeredForDrag = true;
        onBoundary(true);
      } else if (metrics.pixels <
          metrics.minScrollExtent - _boundaryOverscrollThreshold) {
        _boundaryTriggeredForDrag = true;
        onBoundary(false);
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final viewportWidth = constraints.maxWidth.isFinite &&
                constraints.maxWidth > 0
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final cacheWidth = MangaImageCacheScope.computeCacheWidth(
          logicalWidth: viewportWidth,
          devicePixelRatio: dpr,
        );

        Widget pageView = PageView.builder(
          controller: _pageController,
          reverse: widget.direction.isRtl,
          physics: _isZoomed
              ? const NeverScrollableScrollPhysics()
              : const BouncingScrollPhysics(),
          allowImplicitScrolling: false,
          itemCount: widget.pages.length,
          onPageChanged: _handlePageChanged,
          itemBuilder: (BuildContext context, int index) {
            return MangaZoomableViewport(
              controller: _zoomControllerFor(index),
              onSingleTap: widget.onSingleTap,
              onZoomChanged: (bool zoomed) => _handleZoomChanged(index, zoomed),
              child: SizedBox.expand(
                child: MangaPageImage(
                  page: widget.pages[index],
                  cacheScope: widget.cacheScope,
                  cacheWidth: cacheWidth,
                  pageIndex: index,
                  fit: BoxFit.contain,
                ),
              ),
            );
          },
        );

        if (widget.onBoundarySwipe != null) {
          pageView = NotificationListener<ScrollNotification>(
            onNotification: _handleScrollNotification,
            child: pageView,
          );
        }

        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerSignal: _handlePointerSignal,
          child: pageView,
        );
      },
    );
  }
}

/// Double-page side-by-side spread reader view.
///
/// Pairs pages using [buildMangaSpreads], orders left/right halves respecting
/// [MangaReadingDirection], downsamples each half to half-screen physical pixel
/// width, and wraps each complete spread inside a single [MangaZoomableViewport].
class MangaDoublePageReaderView extends StatefulWidget {
  const MangaDoublePageReaderView({
    super.key,
    required this.pages,
    required this.cacheScope,
    required this.initialPageIndex,
    required this.direction,
    required this.onPageChanged,
    required this.onSingleTap,
    required this.onZoomChanged,
  });

  final List<MangaPageSource> pages;
  final MangaImageCacheScope cacheScope;
  final int initialPageIndex;
  final MangaReadingDirection direction;
  final ValueChanged<int> onPageChanged;
  final VoidCallback onSingleTap;
  final ValueChanged<bool> onZoomChanged;

  @override
  State<MangaDoublePageReaderView> createState() =>
      MangaDoublePageReaderViewState();
}

class MangaDoublePageReaderViewState extends State<MangaDoublePageReaderView> {
  late List<MangaSpread> _spreads;
  late int _currentSpreadIndex;
  late final PageController _pageController;
  final Map<int, MangaZoomableViewportController> _zoomControllers =
      <int, MangaZoomableViewportController>{};

  bool _isZoomed = false;
  DateTime? _lastWheelTurnAt;

  @override
  void initState() {
    super.initState();
    _spreads = buildMangaSpreads(widget.pages.length);
    _currentSpreadIndex = mangaSpreadIndexForPage(
      widget.initialPageIndex,
      widget.pages.length,
    );
    _pageController = PageController(initialPage: _currentSpreadIndex);
  }

  @override
  void didUpdateWidget(covariant MangaDoublePageReaderView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_samePageList(oldWidget.pages, widget.pages)) {
      _disposeAllZoomControllers();
      _spreads = buildMangaSpreads(widget.pages.length);
      _currentSpreadIndex = mangaSpreadIndexForPage(
        widget.initialPageIndex,
        widget.pages.length,
      );
      if (_isZoomed) {
        _isZoomed = false;
        widget.onZoomChanged(false);
      }
      if (_pageController.hasClients && _spreads.isNotEmpty) {
        _pageController.jumpToPage(_currentSpreadIndex);
      }
    }
  }

  @override
  void dispose() {
    _disposeAllZoomControllers();
    _pageController.dispose();
    super.dispose();
  }

  MangaZoomableViewportController _zoomControllerFor(int spreadIndex) {
    return _zoomControllers.putIfAbsent(
      spreadIndex,
      MangaZoomableViewportController.new,
    );
  }

  void _evictDistantZoomControllers(int centerSpreadIndex) {
    final staleKeys = _zoomControllers.keys
        .where((int k) => (k - centerSpreadIndex).abs() > 3)
        .toList(growable: false);
    for (final key in staleKeys) {
      _zoomControllers.remove(key)?.dispose();
    }
  }

  void _disposeAllZoomControllers() {
    for (final controller in _zoomControllers.values) {
      controller.dispose();
    }
    _zoomControllers.clear();
  }

  /// Jumps directly to the spread containing 0-based [pageIndex].
  void jumpToPage(int pageIndex) {
    if (!mounted || _spreads.isEmpty) {
      return;
    }
    final targetSpread = mangaSpreadIndexForPage(
      pageIndex,
      widget.pages.length,
    );
    if (targetSpread == _currentSpreadIndex) {
      return;
    }
    resetZoom(animate: false);
    _currentSpreadIndex = targetSpread;
    if (_pageController.hasClients) {
      _pageController.jumpToPage(targetSpread);
    }
  }

  /// Advances to the next spread; returns `false` if already at the last spread.
  bool nextSpread() {
    if (!mounted || _spreads.isEmpty) {
      return false;
    }
    if (_currentSpreadIndex >= _spreads.length - 1) {
      return false;
    }
    _animateOrJumpToSpread(_currentSpreadIndex + 1);
    return true;
  }

  /// Moves back to the previous spread; returns `false` if at spread 0.
  bool previousSpread() {
    if (!mounted || _spreads.isEmpty) {
      return false;
    }
    if (_currentSpreadIndex <= 0) {
      return false;
    }
    _animateOrJumpToSpread(_currentSpreadIndex - 1);
    return true;
  }

  /// Resets zoom on the active spread.
  void resetZoom({bool animate = true}) {
    _zoomControllers[_currentSpreadIndex]?.resetZoom(animate: animate);
    if (_isZoomed) {
      setState(() {
        _isZoomed = false;
      });
      widget.onZoomChanged(false);
    }
  }

  void _animateOrJumpToSpread(int targetSpread) {
    resetZoom(animate: false);
    if (!_pageController.hasClients) {
      return;
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      _pageController.jumpToPage(targetSpread);
    } else {
      unawaited(
        _pageController.animateToPage(
          targetSpread,
          duration: _pageTurnAnimationDuration,
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  void _handleSpreadChanged(int spreadIndex) {
    if (spreadIndex < 0 || spreadIndex >= _spreads.length) {
      return;
    }
    final previous = _currentSpreadIndex;
    if (previous != spreadIndex) {
      _zoomControllers[previous]?.resetZoom(animate: false);
    }
    _currentSpreadIndex = spreadIndex;
    _evictDistantZoomControllers(spreadIndex);
    if (_isZoomed) {
      setState(() {
        _isZoomed = false;
      });
      widget.onZoomChanged(false);
    }
    widget.onPageChanged(_spreads[spreadIndex].firstPageIndex);
  }

  void _handleZoomChanged(int spreadIndex, bool zoomed) {
    if (spreadIndex != _currentSpreadIndex && zoomed) {
      return;
    }
    if (_isZoomed == zoomed) return;
    setState(() {
      _isZoomed = zoomed;
    });
    widget.onZoomChanged(zoomed);
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (_isZoomed) return;
    if (HardwareKeyboard.instance.isControlPressed) return;
    if (event.scrollDelta.dy == 0) return;

    GestureBinding.instance.pointerSignalResolver.register(
      event,
      _resolveMouseWheelTurn,
    );
  }

  void _resolveMouseWheelTurn(PointerSignalEvent event) {
    if (!mounted || _isZoomed || event is! PointerScrollEvent) {
      return;
    }
    final dy = event.scrollDelta.dy;
    if (dy == 0) return;

    final now = DateTime.now();
    final last = _lastWheelTurnAt;
    if (last != null && now.difference(last) < _wheelTurnDebounce) {
      return;
    }
    _lastWheelTurnAt = now;

    if (dy > 0) {
      nextSpread();
    } else {
      previousSpread();
    }
  }

  Widget _buildSpreadContent({
    required MangaSpread spread,
    required double viewportWidth,
    required double viewportHeight,
    required int halfCacheWidth,
  }) {
    final (int? leftIndex, int? rightIndex) = spread.orderedForDirection(
      widget.direction,
    );

    if (leftIndex != null && rightIndex != null) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: MangaPageImage(
              page: widget.pages[leftIndex],
              cacheScope: widget.cacheScope,
              cacheWidth: halfCacheWidth,
              pageIndex: leftIndex,
              fit: BoxFit.contain,
              alignment: Alignment.centerRight,
            ),
          ),
          Expanded(
            child: MangaPageImage(
              page: widget.pages[rightIndex],
              cacheScope: widget.cacheScope,
              cacheWidth: halfCacheWidth,
              pageIndex: rightIndex,
              fit: BoxFit.contain,
              alignment: Alignment.centerLeft,
            ),
          ),
        ],
      );
    }

    final loneIndex = leftIndex ?? rightIndex;
    if (loneIndex == null) {
      return const SizedBox.shrink();
    }
    return Center(
      child: SizedBox(
        width: viewportWidth / 2.0,
        height: viewportHeight,
        child: MangaPageImage(
          page: widget.pages[loneIndex],
          cacheScope: widget.cacheScope,
          cacheWidth: halfCacheWidth,
          pageIndex: loneIndex,
          fit: BoxFit.contain,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final viewportWidth = constraints.maxWidth.isFinite &&
                constraints.maxWidth > 0
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final viewportHeight = constraints.maxHeight.isFinite &&
                constraints.maxHeight > 0
            ? constraints.maxHeight
            : MediaQuery.sizeOf(context).height;

        final halfCacheWidth = MangaImageCacheScope.computeCacheWidth(
          logicalWidth: viewportWidth / 2.0,
          devicePixelRatio: dpr,
        );

        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerSignal: _handlePointerSignal,
          child: PageView.builder(
            controller: _pageController,
            reverse: widget.direction.isRtl,
            physics: _isZoomed
                ? const NeverScrollableScrollPhysics()
                : const BouncingScrollPhysics(),
            allowImplicitScrolling: false,
            itemCount: _spreads.length,
            onPageChanged: _handleSpreadChanged,
            itemBuilder: (BuildContext context, int spreadIndex) {
              final spread = _spreads[spreadIndex];
              return MangaZoomableViewport(
                controller: _zoomControllerFor(spreadIndex),
                onSingleTap: widget.onSingleTap,
                onZoomChanged: (bool zoomed) =>
                    _handleZoomChanged(spreadIndex, zoomed),
                child: SizedBox.expand(
                  child: _buildSpreadContent(
                    spread: spread,
                    viewportWidth: viewportWidth,
                    viewportHeight: viewportHeight,
                    halfCacheWidth: halfCacheWidth,
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }
}

bool _samePageList(List<MangaPageSource> a, List<MangaPageSource> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
