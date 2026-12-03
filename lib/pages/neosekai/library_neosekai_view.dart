import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/dialog/adaptive_bottom_sheet.dart';
import 'package:kazumi/bean/dialog/material_bottom_sheet.dart';
import 'package:kazumi/bean/widget/empty_state_widget.dart';
import 'package:kazumi/bean/widget/loading_indicator.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/modules/neosekai/neosekai_models.dart';
import 'package:kazumi/pages/library/library_tab_state.dart';
import 'package:kazumi/pages/neosekai/neosekai_route_args.dart';
import 'package:kazumi/pages/neosekai/widgets/neosekai_work_card.dart';
import 'package:kazumi/services/neosekai/neosekai_exception.dart';
import 'package:kazumi/services/neosekai/neosekai_service.dart';

/// Reusable NeoSekai library browser embedded in both `MediaLibraryPage` and
/// standalone `NeoSekaiBrowsePage`.
class LibraryNeoSekaiView extends StatefulWidget {
  const LibraryNeoSekaiView({
    super.key,
    required this.service,
    this.isActive = true,
    this.initialFilter,
    this.onLoadingChanged,
    this.showSearchBar = true,
  });

  final NeoSekaiService service;
  final bool isActive;
  final NeoSekaiWorksFilter? initialFilter;
  final ValueChanged<bool>? onLoadingChanged;
  final bool showSearchBar;

  @override
  State<LibraryNeoSekaiView> createState() => LibraryNeoSekaiViewState();
}

class LibraryNeoSekaiViewState extends State<LibraryNeoSekaiView> {
  static const int _pageSize = 20;
  static const Duration _searchDebounce = Duration(milliseconds: 400);

  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();

  late NeoSekaiWorksFilter _filter;
  NeoSekaiFacets? _facets;
  bool _facetsLoading = false;

  List<NeoSekaiWork> _works = const <NeoSekaiWork>[];
  String? _nextCursor;
  bool _hasMore = false;

  bool _loading = false;
  bool _loadingMore = false;
  String? _errorMessage;
  NeoSekaiErrorKind? _errorKind;
  String? _loadMoreError;
  bool _hasLoaded = false;

  String _activeSearchQuery = '';
  int? _searchTotal;
  bool _searchTotalExact = false;
  bool _searchDegraded = false;
  Timer? _searchDebounceTimer;

  int _requestGeneration = 0;
  CancelToken? _activeCancelToken;
  late bool _lastEnabled;
  late String _lastBaseUrl;

  @override
  void initState() {
    super.initState();
    _filter = widget.initialFilter ?? const NeoSekaiWorksFilter();
    _lastEnabled = widget.service.enabled;
    _lastBaseUrl = widget.service.baseUrl;
    _scrollController.addListener(_onScroll);
    widget.service.addListener(_onServiceChanged);
    if (widget.isActive && widget.service.enabled) {
      unawaited(refresh(force: true));
    }
  }

  @override
  void didUpdateWidget(covariant LibraryNeoSekaiView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      oldWidget.service.removeListener(_onServiceChanged);
      widget.service.addListener(_onServiceChanged);
      _lastEnabled = widget.service.enabled;
      _lastBaseUrl = widget.service.baseUrl;
    }

    if (widget.initialFilter != oldWidget.initialFilter &&
        widget.initialFilter != null &&
        widget.initialFilter != _filter) {
      _filter = widget.initialFilter!;
      _hasLoaded = false;
      if (widget.isActive && widget.service.enabled) {
        unawaited(refresh(force: true));
      }
      return;
    }

    if (widget.isActive &&
        !oldWidget.isActive &&
        !_hasLoaded &&
        widget.service.enabled) {
      unawaited(refresh(force: true));
    }
  }

  @override
  void dispose() {
    _searchDebounceTimer?.cancel();
    _cancelActiveRequest();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _searchController.dispose();
    widget.service.removeListener(_onServiceChanged);
    super.dispose();
  }

  /// Opens the NeoSekai source configuration page.
  void openSettings() {
    unawaited(context.pushNamed('/settings/neosekai'));
  }

  /// Reloads facets and the first page of works (or inline search results).
  Future<void> refresh({bool force = false}) async {
    if (!widget.service.enabled) {
      return;
    }
    if (_loading && !force) {
      return;
    }
    if (_facets == null || force) {
      unawaited(_loadFacets(forceRefresh: force));
    }
    await _loadFirstPage();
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
        _setLoading(false);
        _loadingMore = false;
        _loadMoreError = null;
      });
      return;
    }

    if (baseUrlChanged || (enabledChanged && nowEnabled)) {
      _cancelActiveRequest();
      _requestGeneration++;
      setState(() {
        _facets = null;
        _works = const <NeoSekaiWork>[];
        _nextCursor = null;
        _hasMore = false;
        _errorMessage = null;
        _errorKind = null;
        _loadMoreError = null;
        _hasLoaded = false;
      });
      if (widget.isActive) {
        unawaited(refresh(force: true));
      }
      return;
    }

    setState(() {});
  }

  void _setLoading(bool value) {
    if (_loading == value) {
      return;
    }
    _loading = value;
    widget.onLoadingChanged?.call(value);
  }

  void _cancelActiveRequest() {
    final token = _activeCancelToken;
    _activeCancelToken = null;
    if (token != null && !token.isCancelled) {
      token.cancel('Superseded by newer NeoSekai browse request');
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

  Future<void> _loadFacets({bool forceRefresh = false}) async {
    if (!widget.service.enabled || _facetsLoading) {
      return;
    }
    _facetsLoading = true;
    final capturedBaseUrl = widget.service.baseUrl;
    try {
      final facets = await widget.service.fetchFacets(
        forceRefresh: forceRefresh,
      );
      if (!mounted || widget.service.baseUrl != capturedBaseUrl) {
        return;
      }
      setState(() {
        _facets = facets;
      });
    } catch (_) {
      // Non-fatal: the browse grid can still render even if facets fail.
    } finally {
      _facetsLoading = false;
    }
  }

  Future<void> _loadFirstPage() async {
    if (!widget.service.enabled) {
      return;
    }
    _cancelActiveRequest();
    final generation = ++_requestGeneration;
    final token = CancelToken();
    _activeCancelToken = token;

    setState(() {
      _setLoading(true);
      _loadingMore = false;
      _loadMoreError = null;
      if (_works.isEmpty) {
        _errorMessage = null;
        _errorKind = null;
      }
    });

    final query = _activeSearchQuery;
    try {
      if (query.isNotEmpty) {
        final page = await widget.service.searchWorks(
          query,
          limit: _pageSize,
          cancelToken: token,
        );
        if (!mounted || generation != _requestGeneration) {
          return;
        }
        setState(() {
          _works = page.items;
          _nextCursor = page.nextCursor;
          _hasMore = page.hasMore;
          _searchTotal = page.total;
          _searchTotalExact = page.totalExact;
          _searchDegraded = page.degraded;
          _errorMessage = null;
          _errorKind = null;
          _loadMoreError = null;
          _hasLoaded = true;
          _setLoading(false);
        });
      } else {
        final page = await widget.service.fetchWorks(
          limit: _pageSize,
          filter: _filter,
          cancelToken: token,
        );
        if (!mounted || generation != _requestGeneration) {
          return;
        }
        setState(() {
          _works = page.items;
          _nextCursor = page.nextCursor;
          _hasMore = page.hasMore;
          _searchTotal = null;
          _searchTotalExact = false;
          _searchDegraded = false;
          _errorMessage = null;
          _errorKind = null;
          _loadMoreError = null;
          _hasLoaded = true;
          _setLoading(false);
        });
      }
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
          : '加载 NeoSekai 作品失败，请检查网络连接后重试';
      setState(() {
        _errorMessage = message;
        _errorKind = kind;
        _hasLoaded = true;
        _setLoading(false);
      });
    }
  }

  Future<void> _loadMore() async {
    if (!widget.service.enabled ||
        !_hasMore ||
        _loading ||
        _loadingMore ||
        _nextCursor == null ||
        _nextCursor!.isEmpty) {
      return;
    }
    final generation = _requestGeneration;
    final cursor = _nextCursor!;
    final query = _activeSearchQuery;
    final token = CancelToken();
    _activeCancelToken = token;

    setState(() {
      _loadingMore = true;
      _loadMoreError = null;
    });

    try {
      final List<NeoSekaiWork> incoming;
      final String? nextCursor;
      final bool hasMore;

      if (query.isNotEmpty) {
        final page = await widget.service.searchWorks(
          query,
          limit: _pageSize,
          cursor: cursor,
          cancelToken: token,
        );
        incoming = page.items;
        nextCursor = page.nextCursor;
        hasMore = page.hasMore;
      } else {
        final page = await widget.service.fetchWorks(
          limit: _pageSize,
          cursor: cursor,
          filter: _filter,
          cancelToken: token,
        );
        incoming = page.items;
        nextCursor = page.nextCursor;
        hasMore = page.hasMore;
      }

      if (!mounted || generation != _requestGeneration) {
        return;
      }

      final seenIds = _works.map((work) => work.id).toSet();
      final appended = incoming.where((work) => seenIds.add(work.id));
      final merged = <NeoSekaiWork>[..._works, ...appended];
      final cursorProgressed =
          nextCursor != null && nextCursor.isNotEmpty && nextCursor != cursor;

      setState(() {
        _works = List<NeoSekaiWork>.unmodifiable(merged);
        _nextCursor = cursorProgressed ? nextCursor : null;
        _hasMore = hasMore && cursorProgressed;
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
          : '加载更多内容失败，请检查网络连接后重试';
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

  void _onSearchChanged(String raw) {
    _searchDebounceTimer?.cancel();
    _searchDebounceTimer = Timer(_searchDebounce, () {
      if (!mounted) {
        return;
      }
      final trimmed = raw.trim();
      if (trimmed == _activeSearchQuery) {
        return;
      }
      _applySearchQuery(trimmed);
    });
  }

  void _submitSearch(String raw) {
    _searchDebounceTimer?.cancel();
    final trimmed = raw.trim();
    if (trimmed == _activeSearchQuery && _works.isNotEmpty) {
      return;
    }
    _applySearchQuery(trimmed);
  }

  void _applySearchQuery(String query) {
    setState(() {
      _activeSearchQuery = query;
      _works = const <NeoSekaiWork>[];
      _nextCursor = null;
      _hasMore = false;
      _errorMessage = null;
      _errorKind = null;
      _loadMoreError = null;
    });
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    unawaited(_loadFirstPage());
  }

  void _clearSearch() {
    _searchDebounceTimer?.cancel();
    _searchController.clear();
    if (_activeSearchQuery.isEmpty) {
      return;
    }
    _applySearchQuery('');
  }

  void _updateFilter(NeoSekaiWorksFilter next) {
    if (_filter == next) {
      return;
    }
    setState(() {
      _filter = next;
      _works = const <NeoSekaiWork>[];
      _nextCursor = null;
      _hasMore = false;
      _errorMessage = null;
      _errorKind = null;
      _loadMoreError = null;
    });
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    unawaited(_loadFirstPage());
  }

  void _selectContentType(NeoSekaiContentType? type) {
    if (_filter.contentType == type) {
      return;
    }
    _updateFilter(
      type == null
          ? _filter.copyWith(clearContentType: true)
          : _filter.copyWith(contentType: type),
    );
  }

  Future<void> _openFilterSheet() async {
    FocusScope.of(context).unfocus();
    final result = await showAdaptiveBottomSheet<NeoSekaiWorksFilter>(
      context: context,
      maxHeightFactor: 0.85,
      builder: (_) => _NeoSekaiFacetFilterSheet(
        service: widget.service,
        initialFilter: _filter,
        initialFacets: _facets,
        onFacetsLoaded: (facets) {
          if (mounted) {
            setState(() => _facets = facets);
          }
        },
      ),
    );
    if (!mounted || result == null) {
      return;
    }
    _updateFilter(result);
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

  int get _activeFacetCount {
    var count = 0;
    if (_filter.language != null && _filter.language!.trim().isNotEmpty) {
      count++;
    }
    if (_filter.year != null) {
      count++;
    }
    if (_filter.tagId != null) {
      count++;
    }
    return count;
  }

  String _resolveSelectedTagName() {
    final direct = _filter.tagName?.trim() ?? '';
    if (direct.isNotEmpty) {
      return direct;
    }
    final tagId = _filter.tagId;
    if (tagId == null) {
      return '';
    }
    final facets = _facets;
    if (facets != null) {
      for (final tag in facets.tags) {
        if (tag.id == tagId && tag.name.trim().isNotEmpty) {
          return tag.name.trim();
        }
      }
    }
    return '标签 #$tagId';
  }

  IconData _iconForError(NeoSekaiErrorKind? kind) {
    switch (kind) {
      case NeoSekaiErrorKind.blocked403:
        return Icons.shield_outlined;
      case NeoSekaiErrorKind.timeout:
        return Icons.timer_off_outlined;
      case NeoSekaiErrorKind.network:
        return Icons.wifi_off_rounded;
      case NeoSekaiErrorKind.notFound404:
        return Icons.search_off_rounded;
      case NeoSekaiErrorKind.rateLimited:
        return Icons.hourglass_disabled_rounded;
      default:
        return Icons.cloud_off_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.service.enabled) {
      return SafeArea(
        top: false,
        child: GeneralEmptyState(
          icon: Icons.cloud_off_outlined,
          title: 'NeoSekai 源已关闭',
          actions: [
            StateActionButton(
              text: '前往设置启用',
              icon: Icons.settings_outlined,
              onPressed: openSettings,
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 600;
        final horizontalInset = isCompact ? 12.0 : 20.0;
        final contentWidth = math.max(
          0.0,
          constraints.maxWidth - horizontalInset * 2,
        );
        final crossAxisCount = libraryPosterGridColumns(constraints.maxWidth);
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

        return RefreshIndicator(
          onRefresh: () => refresh(force: true),
          child: CustomScrollView(
            controller: _scrollController,
            physics: const AlwaysScrollableScrollPhysics(),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  horizontalInset,
                  8,
                  horizontalInset,
                  10,
                ),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 10,
                    children: [
                      if (widget.showSearchBar) _buildSearchBar(context),
                      if (_activeSearchQuery.isNotEmpty)
                        _buildSearchModeHeader(context)
                      else ...[
                        _buildTypeAndFilterRow(context),
                        if (_filter.hasFacetFilter)
                          _buildActiveFilterChipsRow(context),
                      ],
                      if (_errorMessage != null && _works.isNotEmpty)
                        _buildInlineErrorBanner(
                          context,
                          message: _errorMessage!,
                          onRetry: () => refresh(force: true),
                        ),
                    ],
                  ),
                ),
              ),
              if (_loading && _works.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const LoadingIndicator(),
                        const SizedBox(height: 16),
                        Text(
                          _activeSearchQuery.isNotEmpty
                              ? '正在搜索 NeoSekai…'
                              : '正在加载 NeoSekai 作品…',
                          style:
                              Theme.of(context).textTheme.bodyMedium?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                        ),
                      ],
                    ),
                  ),
                )
              else if (_errorMessage != null && _works.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: GeneralEmptyState(
                    icon: _iconForError(_errorKind),
                    title: _errorMessage!,
                    actions: [
                      StateActionButton(
                        text: '重试',
                        icon: Icons.refresh_rounded,
                        onPressed: () => refresh(force: true),
                      ),
                      StateActionButton.tonal(
                        text: '源设置',
                        icon: Icons.settings_outlined,
                        onPressed: openSettings,
                      ),
                    ],
                  ),
                )
              else if (_works.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: _buildEmptyResultsState(),
                )
              else ...[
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
                        final work = _works[index];
                        return NeoSekaiWorkCard(
                          work: work,
                          coverCacheWidth: tileWidth,
                          compact: compactCard,
                          onTap: () => _openWork(work),
                        );
                      },
                      childCount: _works.length,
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
            ],
          ),
        );
      },
    );
  }

  Widget _buildSearchBar(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _searchController,
      builder: (context, value, _) {
        final hasText =
            value.text.isNotEmpty || _activeSearchQuery.isNotEmpty;
        return TextField(
          controller: _searchController,
          textInputAction: TextInputAction.search,
          onChanged: _onSearchChanged,
          onSubmitted: _submitSearch,
          decoration: InputDecoration(
            hintText: '搜索 NeoSekai 漫画、小说、音声…',
            prefixIcon: const Icon(Icons.search_rounded, size: 20),
            suffixIcon: hasText
                ? IconButton(
                    tooltip: '清除搜索',
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: _clearSearch,
                  )
                : null,
            isDense: true,
            filled: true,
            fillColor: colors.surfaceContainerLow,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide.none,
            ),
          ),
        );
      },
    );
  }

  Widget _buildSearchModeHeader(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final countText = _searchTotal != null
        ? '${_searchTotalExact ? '共' : '约'} $_searchTotal 条结果'
        : '已加载 ${_works.length} 条结果';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '搜索「$_activeSearchQuery」· $countText',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            TextButton.icon(
              onPressed: _clearSearch,
              icon: const Icon(Icons.arrow_back_rounded, size: 16),
              label: const Text('返回浏览'),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
            ),
          ],
        ),
        if (_searchDegraded)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: colors.secondaryContainer.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(10),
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
                    '当前为降级搜索结果，排序可能略有简化',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSecondaryContainer,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildTypeAndFilterRow(BuildContext context) {
    final facetCount = _activeFacetCount;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        spacing: 8,
        children: [
          ChoiceChip(
            label: const Text('全部'),
            selected: _filter.contentType == null,
            onSelected: (selected) {
              if (selected) {
                _selectContentType(null);
              }
            },
          ),
          ChoiceChip(
            label: const Text('漫画'),
            selected: _filter.contentType == NeoSekaiContentType.manga,
            onSelected: (selected) {
              if (selected) {
                _selectContentType(NeoSekaiContentType.manga);
              }
            },
          ),
          ChoiceChip(
            label: const Text('小说'),
            selected: _filter.contentType == NeoSekaiContentType.novel,
            onSelected: (selected) {
              if (selected) {
                _selectContentType(NeoSekaiContentType.novel);
              }
            },
          ),
          ChoiceChip(
            label: const Text('音声'),
            selected: _filter.contentType == NeoSekaiContentType.asmr,
            onSelected: (selected) {
              if (selected) {
                _selectContentType(NeoSekaiContentType.asmr);
              }
            },
          ),
          FilterChip(
            showCheckmark: false,
            avatar: Badge(
              isLabelVisible: facetCount > 0,
              smallSize: 7,
              child: const Icon(Icons.tune_rounded, size: 17),
            ),
            label: Text(facetCount > 0 ? '筛选 ($facetCount)' : '筛选'),
            selected: facetCount > 0,
            onSelected: (_) => _openFilterSheet(),
          ),
        ],
      ),
    );
  }

  Widget _buildActiveFilterChipsRow(BuildContext context) {
    final tagLabel = _resolveSelectedTagName();
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        spacing: 8,
        children: [
          if (_filter.language != null && _filter.language!.trim().isNotEmpty)
            InputChip(
              label: Text('语言：${neoSekaiLanguageLabel(_filter.language)}'),
              onDeleted: () =>
                  _updateFilter(_filter.copyWith(clearLanguage: true)),
            ),
          if (_filter.year != null)
            InputChip(
              label: Text('年份：${_filter.year}'),
              onDeleted: () => _updateFilter(_filter.copyWith(clearYear: true)),
            ),
          if (_filter.tagId != null)
            InputChip(
              label: Text('标签：$tagLabel'),
              onDeleted: () => _updateFilter(_filter.copyWith(clearTag: true)),
            ),
          ActionChip(
            avatar: const Icon(Icons.clear_all_rounded, size: 17),
            label: const Text('清除全部'),
            onPressed: () => _updateFilter(
              _filter.copyWith(
                clearLanguage: true,
                clearYear: true,
                clearTag: true,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyResultsState() {
    if (_activeSearchQuery.isNotEmpty) {
      return GeneralEmptyState(
        icon: Icons.search_off_rounded,
        title: '没有找到匹配「$_activeSearchQuery」的作品',
        actions: [
          StateActionButton(
            text: '清除搜索',
            icon: Icons.clear_rounded,
            onPressed: _clearSearch,
          ),
        ],
      );
    }

    if (!_filter.isEmpty) {
      return GeneralEmptyState(
        icon: Icons.filter_alt_off_rounded,
        title: '当前筛选条件下暂无作品',
        actions: [
          StateActionButton(
            text: '清除筛选',
            icon: Icons.clear_all_rounded,
            onPressed: () => _updateFilter(_filter.clearAll()),
          ),
          StateActionButton.tonal(
            text: '重新刷新',
            icon: Icons.refresh_rounded,
            onPressed: () => refresh(force: true),
          ),
        ],
      );
    }

    return GeneralEmptyState(
      icon: Icons.menu_book_outlined,
      title: '暂无可展示的 NeoSekai 作品',
      actions: [
        StateActionButton(
          text: '重新刷新',
          icon: Icons.refresh_rounded,
          onPressed: () => refresh(force: true),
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
      return _buildInlineErrorBanner(
        context,
        message: _loadMoreError!,
        onRetry: _loadMore,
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
          '已加载全部内容',
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Widget _buildInlineErrorBanner(
    BuildContext context, {
    required String message,
    required VoidCallback onRetry,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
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
                message,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onErrorContainer,
                ),
              ),
            ),
            TextButton(
              onPressed: _loading || _loadingMore ? null : onRetry,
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

class _NeoSekaiFacetFilterSheet extends StatefulWidget {
  const _NeoSekaiFacetFilterSheet({
    required this.service,
    required this.initialFilter,
    required this.initialFacets,
    required this.onFacetsLoaded,
  });

  final NeoSekaiService service;
  final NeoSekaiWorksFilter initialFilter;
  final NeoSekaiFacets? initialFacets;
  final ValueChanged<NeoSekaiFacets> onFacetsLoaded;

  @override
  State<_NeoSekaiFacetFilterSheet> createState() =>
      _NeoSekaiFacetFilterSheetState();
}

class _NeoSekaiFacetFilterSheetState extends State<_NeoSekaiFacetFilterSheet> {
  final TextEditingController _tagSearchController = TextEditingController();

  late NeoSekaiWorksFilter _draft;
  NeoSekaiFacets? _facets;
  bool _loadingFacets = false;
  String? _facetsError;
  bool _showAllYears = false;
  bool _showAllTags = false;
  String _tagQuery = '';

  @override
  void initState() {
    super.initState();
    _draft = widget.initialFilter;
    _facets = widget.initialFacets;
    if (_facets == null) {
      unawaited(_fetchFacets(forceRefresh: false));
    }
  }

  @override
  void dispose() {
    _tagSearchController.dispose();
    super.dispose();
  }

  Future<void> _fetchFacets({required bool forceRefresh}) async {
    setState(() {
      _loadingFacets = true;
      _facetsError = null;
    });
    try {
      final loaded = await widget.service.fetchFacets(
        forceRefresh: forceRefresh,
      );
      if (!mounted) {
        return;
      }
      widget.onFacetsLoaded(loaded);
      setState(() {
        _facets = loaded;
        _loadingFacets = false;
      });
    } catch (e) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loadingFacets = false;
        _facetsError = e is NeoSekaiException
            ? e.message
            : '加载筛选选项失败，请稍后重试';
      });
    }
  }

  void _resetFacets() {
    setState(() {
      _draft = _draft.copyWith(
        clearLanguage: true,
        clearYear: true,
        clearTag: true,
      );
      _tagSearchController.clear();
      _tagQuery = '';
    });
  }

  void _apply() {
    Navigator.of(context).pop(_draft);
  }

  @override
  Widget build(BuildContext context) {
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Padding(
      padding: EdgeInsets.only(bottom: keyboardInset),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final shortWindow = keyboardInset > 0 && constraints.maxHeight < 280;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!shortWindow)
                MaterialBottomSheetHeader(
                  title: '筛选条件',
                  onClose: () => Navigator.of(context).pop(),
                ),
              Flexible(
                child: _buildSheetBody(context, theme, colors),
              ),
              if (!shortWindow)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
                  child: Row(
                    children: [
                      TextButton(
                        onPressed: _resetFacets,
                        child: const Text('重置筛选'),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton(
                          onPressed: _apply,
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          child: const Text('应用'),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildSheetBody(
    BuildContext context,
    ThemeData theme,
    ColorScheme colors,
  ) {
    if (_loadingFacets && _facets == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 40),
        child: Center(child: LoadingIndicator(size: 36)),
      );
    }

    if (_facetsError != null && _facets == null) {
      return GeneralEmptyState(
        compact: true,
        icon: Icons.cloud_off_rounded,
        title: _facetsError!,
        actions: [
          StateActionButton.tonal(
            text: '重试',
            icon: Icons.refresh_rounded,
            onPressed: () => _fetchFacets(forceRefresh: true),
          ),
        ],
      );
    }

    final facets = _facets ?? const NeoSekaiFacets();
    final languages = facets.languages;
    final sortedYears = List<NeoSekaiFacetYear>.from(facets.years)
      ..sort((a, b) => b.year.compareTo(a.year));
    final visibleYears =
        _showAllYears ? sortedYears : sortedYears.take(15).toList();

    final normalizedQuery = _tagQuery.trim().toLowerCase();
    final matchingTags = normalizedQuery.isEmpty
        ? facets.tags
        : facets.tags
            .where((t) => t.name.toLowerCase().contains(normalizedQuery))
            .toList(growable: false);
    final visibleTags = _showAllTags || normalizedQuery.isNotEmpty
        ? matchingTags.take(120).toList(growable: false)
        : matchingTags.take(36).toList(growable: false);

    return ListView(
      shrinkWrap: true,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 12),
      children: [
        _buildSectionTitle(theme, '语言'),
        const SizedBox(height: 8),
        if (languages.isEmpty)
          Text(
            '暂无可用语言选项',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              ChoiceChip(
                label: const Text('不限'),
                selected: _draft.language == null ||
                    _draft.language!.trim().isEmpty,
                onSelected: (selected) {
                  if (selected) {
                    setState(
                      () => _draft = _draft.copyWith(clearLanguage: true),
                    );
                  }
                },
              ),
              for (final lang in languages)
                ChoiceChip(
                  label: Text('${lang.label} (${lang.count})'),
                  selected: _draft.language?.toLowerCase() ==
                      lang.code.toLowerCase(),
                  onSelected: (selected) {
                    setState(() {
                      _draft = selected
                          ? _draft.copyWith(language: lang.code)
                          : _draft.copyWith(clearLanguage: true);
                    });
                  },
                ),
            ],
          ),
        const SizedBox(height: 18),
        Row(
          children: [
            Expanded(child: _buildSectionTitle(theme, '年份')),
            if (sortedYears.length > 15)
              TextButton(
                onPressed: () =>
                    setState(() => _showAllYears = !_showAllYears),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                child: Text(_showAllYears ? '收起' : '全部 (${sortedYears.length})'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (sortedYears.isEmpty)
          Text(
            '暂无可用年份选项',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              ChoiceChip(
                label: const Text('不限'),
                selected: _draft.year == null,
                onSelected: (selected) {
                  if (selected) {
                    setState(() => _draft = _draft.copyWith(clearYear: true));
                  }
                },
              ),
              for (final yearItem in visibleYears)
                ChoiceChip(
                  label: Text('${yearItem.year} (${yearItem.count})'),
                  selected: _draft.year == yearItem.year,
                  onSelected: (selected) {
                    setState(() {
                      _draft = selected
                          ? _draft.copyWith(year: yearItem.year)
                          : _draft.copyWith(clearYear: true);
                    });
                  },
                ),
            ],
          ),
        const SizedBox(height: 18),
        Row(
          children: [
            Expanded(child: _buildSectionTitle(theme, '热门标签')),
            if (matchingTags.length > 36 && normalizedQuery.isEmpty)
              TextButton(
                onPressed: () => setState(() => _showAllTags = !_showAllTags),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                child: Text(_showAllTags ? '收起' : '更多 (${matchingTags.length})'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (facets.tags.isNotEmpty) ...[
          TextField(
            controller: _tagSearchController,
            textInputAction: TextInputAction.search,
            onChanged: (value) => setState(() => _tagQuery = value),
            decoration: InputDecoration(
              hintText: '筛选热门标签…',
              prefixIcon: const Icon(Icons.search_rounded, size: 18),
              suffixIcon: _tagQuery.isNotEmpty
                  ? IconButton(
                      tooltip: '清空',
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () {
                        _tagSearchController.clear();
                        setState(() => _tagQuery = '');
                      },
                    )
                  : null,
              isDense: true,
              filled: true,
              fillColor: colors.surfaceContainerLow,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          const SizedBox(height: 10),
        ],
        if (visibleTags.isEmpty && _draft.tagId == null)
          Text(
            normalizedQuery.isNotEmpty ? '没有匹配的标签' : '暂无可用标签选项',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              ChoiceChip(
                label: const Text('不限'),
                selected: _draft.tagId == null,
                onSelected: (selected) {
                  if (selected) {
                    setState(() => _draft = _draft.copyWith(clearTag: true));
                  }
                },
              ),
              if (_draft.tagId != null &&
                  !visibleTags.any((tag) => tag.id == _draft.tagId))
                ChoiceChip(
                  label: Text(
                    (_draft.tagName?.trim().isNotEmpty ?? false)
                        ? _draft.tagName!.trim()
                        : '标签 #${_draft.tagId}',
                  ),
                  selected: true,
                  onSelected: (selected) {
                    if (!selected) {
                      setState(() => _draft = _draft.copyWith(clearTag: true));
                    }
                  },
                ),
              for (final tag in visibleTags)
                ChoiceChip(
                  label: Text('${tag.name} (${tag.count})'),
                  selected: _draft.tagId == tag.id,
                  onSelected: (selected) {
                    setState(() {
                      _draft = selected
                          ? _draft.copyWith(tagId: tag.id, tagName: tag.name)
                          : _draft.copyWith(clearTag: true);
                    });
                  },
                ),
            ],
          ),
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _buildSectionTitle(ThemeData theme, String label) {
    return Text(
      label,
      style: theme.textTheme.titleSmall?.copyWith(
        fontWeight: FontWeight.w700,
      ),
    );
  }
}
