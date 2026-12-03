import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/widget/empty_state_widget.dart';
import 'package:kazumi/bean/widget/error_widget.dart';
import 'package:kazumi/bean/widget/loading_indicator.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/modules/neosekai/neosekai_models.dart';
import 'package:kazumi/pages/library/library_tab_state.dart';
import 'package:kazumi/pages/neosekai/neosekai_route_args.dart';
import 'package:kazumi/pages/neosekai/widgets/neosekai_work_card.dart';
import 'package:kazumi/services/neosekai/neosekai_exception.dart';
import 'package:kazumi/services/neosekai/neosekai_service.dart';

/// Embeddable NeoSekai search results view for Kazumi's global `SearchPage`.
class NeoSekaiSearchView extends StatefulWidget {
  const NeoSekaiSearchView({
    super.key,
    required this.service,
    required this.query,
    this.onRetry,
    this.maxWidth,
  });

  final NeoSekaiService service;
  final String query;
  final VoidCallback? onRetry;
  final double? maxWidth;

  @override
  State<NeoSekaiSearchView> createState() => _NeoSekaiSearchViewState();
}

class _NeoSekaiSearchViewState extends State<NeoSekaiSearchView> {
  static const int _pageSize = 20;

  final ScrollController _scrollController = ScrollController();

  List<NeoSekaiWork> _items = const <NeoSekaiWork>[];
  String? _nextCursor;
  bool _hasMore = false;
  int _total = 0;
  bool _totalExact = false;
  bool _degraded = false;
  NeoSekaiContentType? _selectedType;

  bool _loading = false;
  bool _loadingMore = false;
  String? _errorMessage;
  NeoSekaiErrorKind? _errorKind;
  String? _loadMoreError;
  bool _hasCompletedInitialSearch = false;

  int _requestGeneration = 0;
  CancelToken? _activeCancelToken;
  late bool _lastEnabled;
  late String _lastBaseUrl;

  String get _trimmedQuery => widget.query.trim();

  @override
  void initState() {
    super.initState();
    _lastEnabled = widget.service.enabled;
    _lastBaseUrl = widget.service.baseUrl;
    _scrollController.addListener(_onScroll);
    widget.service.addListener(_onServiceChanged);
    if (_trimmedQuery.isNotEmpty && widget.service.enabled) {
      unawaited(_executeSearch(_trimmedQuery));
    }
  }

  @override
  void didUpdateWidget(covariant NeoSekaiSearchView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      oldWidget.service.removeListener(_onServiceChanged);
      widget.service.addListener(_onServiceChanged);
      _lastEnabled = widget.service.enabled;
      _lastBaseUrl = widget.service.baseUrl;
    }

    final oldQuery = oldWidget.query.trim();
    final newQuery = _trimmedQuery;
    if (oldQuery != newQuery) {
      _cancelActiveRequest();
      _requestGeneration++;
      if (newQuery.isEmpty) {
        setState(() {
          _items = const <NeoSekaiWork>[];
          _nextCursor = null;
          _hasMore = false;
          _total = 0;
          _totalExact = false;
          _degraded = false;
          _selectedType = null;
          _loading = false;
          _loadingMore = false;
          _errorMessage = null;
          _errorKind = null;
          _loadMoreError = null;
          _hasCompletedInitialSearch = false;
        });
      } else {
        setState(() {
          _selectedType = null;
        });
        if (_scrollController.hasClients) {
          _scrollController.jumpTo(0);
        }
        if (widget.service.enabled) {
          unawaited(_executeSearch(newQuery));
        }
      }
    }
  }

  @override
  void dispose() {
    _cancelActiveRequest();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    widget.service.removeListener(_onServiceChanged);
    super.dispose();
  }

  void _onServiceChanged() {
    if (!mounted) {
      return;
    }
    final nowEnabled = widget.service.enabled;
    final nowBaseUrl = widget.service.baseUrl;
    final baseUrlChanged = nowBaseUrl != _lastBaseUrl;
    final enabledChanged = nowEnabled != _lastEnabled;
    _lastEnabled = nowEnabled;
    _lastBaseUrl = nowBaseUrl;

    if (!nowEnabled) {
      _cancelActiveRequest();
      _requestGeneration++;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _loadMoreError = null;
      });
      return;
    }

    if ((baseUrlChanged || (enabledChanged && nowEnabled)) &&
        _trimmedQuery.isNotEmpty) {
      unawaited(_executeSearch(_trimmedQuery));
    } else {
      setState(() {});
    }
  }

  void _cancelActiveRequest() {
    final token = _activeCancelToken;
    _activeCancelToken = null;
    if (token != null && !token.isCancelled) {
      token.cancel('Superseded by newer NeoSekai search request');
    }
  }

  bool _isCancellationError(Object error) {
    if (error is DioException && error.type == DioExceptionType.cancel) {
      return true;
    }
    if (error is NeoSekaiException &&
        error.cause is DioException &&
        (error.cause as DioException).type == DioExceptionType.cancel) {
      return true;
    }
    return false;
  }

  Future<void> _executeSearch(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty || !widget.service.enabled) {
      return;
    }
    _cancelActiveRequest();
    final generation = ++_requestGeneration;
    final token = CancelToken();
    _activeCancelToken = token;

    setState(() {
      _loading = true;
      _loadingMore = false;
      _items = const <NeoSekaiWork>[];
      _nextCursor = null;
      _hasMore = false;
      _total = 0;
      _totalExact = false;
      _degraded = false;
      _errorMessage = null;
      _errorKind = null;
      _loadMoreError = null;
      _hasCompletedInitialSearch = false;
    });

    try {
      final page = await widget.service.searchWorks(
        trimmed,
        limit: _pageSize,
        cancelToken: token,
      );
      if (!mounted || generation != _requestGeneration) {
        return;
      }
      setState(() {
        _items = page.items;
        _nextCursor = page.nextCursor;
        _hasMore = page.hasMore;
        _total = page.total;
        _totalExact = page.totalExact;
        _degraded = page.degraded;
        _loading = false;
        _errorMessage = null;
        _errorKind = null;
        _loadMoreError = null;
        _hasCompletedInitialSearch = true;
      });
    } catch (e) {
      if (!mounted ||
          generation != _requestGeneration ||
          _isCancellationError(e)) {
        return;
      }
      final kind =
          e is NeoSekaiException ? e.kind : NeoSekaiErrorKind.unknown;
      final message = e is NeoSekaiException
          ? e.message
          : '搜索 NeoSekai 失败，请检查网络连接后重试';
      setState(() {
        _loading = false;
        _errorMessage = message;
        _errorKind = kind;
        _hasCompletedInitialSearch = true;
      });
    }
  }

  Future<void> _loadMore() async {
    if (!widget.service.enabled ||
        !_hasMore ||
        _loading ||
        _loadingMore ||
        _nextCursor == null ||
        _nextCursor!.isEmpty ||
        _trimmedQuery.isEmpty) {
      return;
    }
    final generation = _requestGeneration;
    final cursor = _nextCursor!;
    final token = CancelToken();
    _activeCancelToken = token;

    setState(() {
      _loadingMore = true;
      _loadMoreError = null;
    });

    try {
      final page = await widget.service.searchWorks(
        _trimmedQuery,
        limit: _pageSize,
        cursor: cursor,
        cancelToken: token,
      );
      if (!mounted || generation != _requestGeneration) {
        return;
      }
      final seenIds = _items.map((w) => w.id).toSet();
      final appended = page.items.where((w) => seenIds.add(w.id));
      final merged = <NeoSekaiWork>[..._items, ...appended];
      final cursorProgressed = page.nextCursor != null &&
          page.nextCursor!.isNotEmpty &&
          page.nextCursor != cursor;

      setState(() {
        _items = List<NeoSekaiWork>.unmodifiable(merged);
        _nextCursor = cursorProgressed ? page.nextCursor : null;
        _hasMore = page.hasMore && cursorProgressed;
        if (page.total > _total) {
          _total = page.total;
          _totalExact = page.totalExact;
        }
        _degraded = _degraded || page.degraded;
        _loadingMore = false;
        _loadMoreError = null;
      });
    } catch (e) {
      if (!mounted ||
          generation != _requestGeneration ||
          _isCancellationError(e)) {
        return;
      }
      final message = e is NeoSekaiException
          ? e.message
          : '加载更多搜索结果失败，请重试';
      setState(() {
        _loadingMore = false;
        _loadMoreError = message;
      });
    }
  }

  void _onScroll() {
    if (!_hasMore || _loading || _loadingMore || _loadMoreError != null) {
      return;
    }
    if (!_scrollController.hasClients) {
      return;
    }
    if (_scrollController.position.extentAfter <= 420) {
      unawaited(_loadMore());
    }
  }

  void _handleRetry() {
    widget.onRetry?.call();
    if (_trimmedQuery.isNotEmpty) {
      unawaited(_executeSearch(_trimmedQuery));
    }
  }

  void _openBrowse({NeoSekaiContentType? contentType}) {
    unawaited(
      context.pushNamed(
        '/neosekai/',
        arguments: contentType == null
            ? const NeoSekaiBrowseRouteArgs()
            : NeoSekaiBrowseRouteArgs(
                initialFilter: NeoSekaiWorksFilter(contentType: contentType),
              ),
      ),
    );
  }

  void _openWork(NeoSekaiWork work) {
    unawaited(
      context.pushNamed(
        '/neosekai/work',
        arguments: NeoSekaiWorkRouteArgs(
          workId: work.id,
          initialWork: work,
        ),
      ),
    );
  }

  void _openSettings() {
    unawaited(context.pushNamed('/settings/neosekai'));
  }

  static String _errorTitleFor(NeoSekaiErrorKind? kind) {
    switch (kind) {
      case NeoSekaiErrorKind.blocked403:
        return '访问受限（HTTP 403）';
      case NeoSekaiErrorKind.timeout:
        return '搜索请求超时';
      case NeoSekaiErrorKind.network:
        return '网络连接失败';
      case NeoSekaiErrorKind.rateLimited:
        return '请求过于频繁';
      default:
        return 'NeoSekai 搜索失败';
    }
  }

  static IconData _errorIconFor(NeoSekaiErrorKind? kind) {
    switch (kind) {
      case NeoSekaiErrorKind.blocked403:
        return Icons.shield_outlined;
      case NeoSekaiErrorKind.timeout:
        return Icons.timer_off_outlined;
      case NeoSekaiErrorKind.network:
        return Icons.wifi_off_rounded;
      default:
        return Icons.cloud_off_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.service.enabled) {
      return GeneralEmptyState(
        icon: Icons.cloud_off_outlined,
        title: 'NeoSekai 源已关闭',
        actions: [
          StateActionButton(
            text: '前往设置启用',
            icon: Icons.settings_outlined,
            onPressed: _openSettings,
          ),
        ],
      );
    }

    if (_trimmedQuery.isEmpty) {
      return _buildPreSearchState(context);
    }

    if (_loading && _items.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const LoadingIndicator(),
            const SizedBox(height: 16),
            Text(
              '正在搜索 NeoSekai…',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ],
        ),
      );
    }

    if (_errorMessage != null && _items.isEmpty) {
      return GeneralErrorWidget(
        title: _errorTitleFor(_errorKind),
        errMsg: _errorMessage!,
        icon: _errorIconFor(_errorKind),
        onRetry: _handleRetry,
        actions: [
          StateActionButton.tonal(
            text: '源设置',
            icon: Icons.settings_outlined,
            onPressed: _openSettings,
          ),
        ],
      );
    }

    if (_hasCompletedInitialSearch && _items.isEmpty) {
      return GeneralEmptyState(
        icon: Icons.search_off_rounded,
        title: '没有找到相关作品',
        actions: [
          StateActionButton.tonal(
            text: '浏览 NeoSekai 书库',
            icon: Icons.explore_outlined,
            onPressed: () => _openBrowse(),
          ),
        ],
      );
    }

    final filteredItems = _selectedType == null
        ? _items
        : _items
            .where((work) => work.contentType == _selectedType)
            .toList(growable: false);

    return LayoutBuilder(
      builder: (context, constraints) {
        final availableWidth = constraints.maxWidth;
        final isCompact = availableWidth < 600;
        final basePad = availableWidth >= 700 ? 24.0 : 12.0;
        final double contentWidth;
        if (widget.maxWidth != null && widget.maxWidth! > 0) {
          contentWidth = math.min(
            widget.maxWidth!,
            math.max(0.0, availableWidth - basePad * 2),
          );
        } else {
          contentWidth = math.max(0.0, availableWidth - basePad * 2);
        }
        final horizontalInset = math.max(
          0.0,
          (availableWidth - contentWidth) / 2,
        );
        final crossAxisCount = libraryPosterGridColumns(contentWidth);
        final crossAxisSpacing = isCompact ? 10.0 : 12.0;
        final mainAxisSpacing = isCompact ? 12.0 : 14.0;
        final tileWidth = math.max(
          1.0,
          (contentWidth - crossAxisSpacing * (crossAxisCount - 1)) /
              crossAxisCount,
        );
        final compactCard = tileWidth < 120;
        final textScaler = MediaQuery.textScalerOf(context);
        final mainAxisExtent = tileWidth * 1.5 +
            (compactCard ? 20.0 : 24.0) +
            textScaler.scale(compactCard ? 50.0 : 54.0);
        final bottomInset = 24.0 + MediaQuery.paddingOf(context).bottom;

        return CustomScrollView(
          controller: _scrollController,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                horizontalInset,
                4,
                horizontalInset,
                12,
              ),
              sliver: SliverToBoxAdapter(
                child: _buildResultsHeader(
                  context,
                  filteredCount: filteredItems.length,
                ),
              ),
            ),
            if (filteredItems.isEmpty)
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: horizontalInset),
                sliver: SliverToBoxAdapter(
                  child: GeneralEmptyState(
                    compact: true,
                    icon: Icons.filter_alt_off_rounded,
                    title: '已加载结果中暂无${_selectedType?.label ?? ''}作品',
                    actions: [
                      StateActionButton.tonal(
                        text: '显示全部',
                        icon: Icons.visibility_outlined,
                        onPressed: () => setState(() => _selectedType = null),
                      ),
                      if (_hasMore)
                        StateActionButton(
                          text: '加载更多结果',
                          icon: Icons.expand_more_rounded,
                          onPressed: _loadMore,
                        ),
                    ],
                  ),
                ),
              )
            else
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: horizontalInset),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: crossAxisCount,
                    mainAxisSpacing: mainAxisSpacing,
                    crossAxisSpacing: crossAxisSpacing,
                    mainAxisExtent: mainAxisExtent,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final work = filteredItems[index];
                      return NeoSekaiWorkCard(
                        work: work,
                        coverCacheWidth: tileWidth,
                        compact: compactCard,
                        onTap: () => _openWork(work),
                      );
                    },
                    childCount: filteredItems.length,
                  ),
                ),
              ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                horizontalInset,
                16,
                horizontalInset,
                bottomInset,
              ),
              sliver: SliverToBoxAdapter(
                child: _buildFooter(context),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildPreSearchState(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: widget.maxWidth != null && widget.maxWidth! > 0
                ? math.min(widget.maxWidth!, 480.0)
                : 480.0,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              StateIconBadge(
                icon: Icons.travel_explore_rounded,
                size: 72,
                iconSize: 34,
                backgroundColor: colors.secondaryContainer,
                foregroundColor: colors.onSecondaryContainer,
              ),
              const SizedBox(height: 20),
              Text(
                '输入关键词搜索 NeoSekai 漫画、小说与音声',
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: colors.onSurface,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 20),
              StateActionButton(
                text: '浏览 NeoSekai 书库',
                icon: Icons.explore_outlined,
                onPressed: () => _openBrowse(),
              ),
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  ActionChip(
                    avatar: const Icon(Icons.menu_book_outlined, size: 17),
                    label: const Text('浏览漫画'),
                    onPressed: () => _openBrowse(
                      contentType: NeoSekaiContentType.manga,
                    ),
                  ),
                  ActionChip(
                    avatar: const Icon(Icons.auto_stories_outlined, size: 17),
                    label: const Text('浏览小说'),
                    onPressed: () => _openBrowse(
                      contentType: NeoSekaiContentType.novel,
                    ),
                  ),
                  ActionChip(
                    avatar: const Icon(Icons.headphones_outlined, size: 17),
                    label: const Text('浏览音声'),
                    onPressed: () => _openBrowse(
                      contentType: NeoSekaiContentType.asmr,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildResultsHeader(
    BuildContext context, {
    required int filteredCount,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final totalCount = _total > 0 ? _total : _items.length;
    final countHeadline = _totalExact ? '共 $totalCount 条结果' : '约 $totalCount 条结果';
    final subCount = _selectedType != null ? ' · 当前显示 $filteredCount 条' : '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '$countHeadline$subCount',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            TextButton.icon(
              onPressed: () => _openBrowse(contentType: _selectedType),
              icon: const Icon(Icons.explore_outlined, size: 16),
              label: const Text('书库筛选'),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
            ),
          ],
        ),
        if (_degraded)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: colors.secondaryContainer.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  size: 16,
                  color: colors.onSecondaryContainer,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '当前检索处于降级模式，结果相关性排序可能有所简化',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSecondaryContainer,
                    ),
                  ),
                ),
              ],
            ),
          ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            spacing: 8,
            children: [
              ChoiceChip(
                label: const Text('全部'),
                selected: _selectedType == null,
                onSelected: (selected) {
                  if (selected) {
                    setState(() => _selectedType = null);
                  }
                },
              ),
              ChoiceChip(
                label: const Text('漫画'),
                selected: _selectedType == NeoSekaiContentType.manga,
                onSelected: (selected) {
                  if (selected) {
                    setState(() => _selectedType = NeoSekaiContentType.manga);
                  }
                },
              ),
              ChoiceChip(
                label: const Text('小说'),
                selected: _selectedType == NeoSekaiContentType.novel,
                onSelected: (selected) {
                  if (selected) {
                    setState(() => _selectedType = NeoSekaiContentType.novel);
                  }
                },
              ),
              ChoiceChip(
                label: const Text('音声'),
                selected: _selectedType == NeoSekaiContentType.asmr,
                onSelected: (selected) {
                  if (selected) {
                    setState(() => _selectedType = NeoSekaiContentType.asmr);
                  }
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFooter(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    if (_loadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2.5),
          ),
        ),
      );
    }

    if (_loadMoreError != null) {
      return Material(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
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
                  _loadMoreError!,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onErrorContainer,
                  ),
                ),
              ),
              TextButton(
                onPressed: _loadMore,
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

    if (_hasMore) {
      return Center(
        child: TextButton.icon(
          onPressed: _loadMore,
          icon: const Icon(Icons.expand_more_rounded),
          label: const Text('加载更多'),
        ),
      );
    }

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(
          '已加载全部结果',
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
