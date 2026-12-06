import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/widget/connected_button_group.dart';
import 'package:kazumi/bean/widget/empty_state_widget.dart';
import 'package:kazumi/bean/widget/kazumi_menu.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/collect/collect_layout.dart';
import 'package:kazumi/modules/collect/collect_module.dart';
import 'package:kazumi/modules/collect/collect_type.dart';
import 'package:kazumi/pages/collect/collect_library_query.dart';
import 'package:kazumi/pages/menu/tab_swipe_bridge.dart';
import 'package:kazumi/utils/constants.dart';

part 'collect_library_card.dart';
part 'collect_library_controls.dart';

const _collectCategories = <CollectType?>[
  null,
  CollectType.watching,
  CollectType.planToWatch,
  CollectType.watched,
  CollectType.onHold,
  CollectType.abandoned,
];

class CollectLibraryView extends StatefulWidget {
  const CollectLibraryView({
    super.key,
    required this.entries,
    required this.showRating,
    required this.onOpen,
    required this.onChangeType,
    required this.canEdit,
    required this.layout,
    required this.onLayoutChanged,
    this.capsuleStyle = false,
  });

  final List<CollectedBangumi> entries;
  final bool showRating;
  final ValueChanged<BangumiItem> onOpen;
  final void Function(BangumiItem, CollectType) onChangeType;
  final bool Function(BangumiItem) canEdit;
  final CollectLayout layout;
  final ValueChanged<CollectLayout> onLayoutChanged;
  final bool capsuleStyle;

  @override
  State<CollectLibraryView> createState() => _CollectLibraryViewState();
}

class _CollectLibraryViewState extends State<CollectLibraryView>
    with TickerProviderStateMixin {
  final _searchController = TextEditingController();
  final _searchFocus = FocusNode();
  final _libraryFocus = FocusNode();
  final _nestedScrollKey = GlobalKey<NestedScrollViewState>();
  late TabController _tabController;
  bool? _disableAnimations;
  PageStorageBucket _resultsStorage = PageStorageBucket();
  CollectSort _sort = CollectSort.recentlyChanged;
  String _query = '';
  bool _searchExpanded = false;
  List<_CollectEntrySignature>? _cachedSignatures;
  String? _cachedQueryText;
  CollectLibraryQuery? _cachedQuery;

  CollectLibraryQuery _resolveQuery() {
    final current = _cachedQuery;
    if (current != null &&
        _cachedQueryText == _query &&
        _cachedSignatures != null &&
        _matchesSignatures(_cachedSignatures!, widget.entries)) {
      return current;
    }
    final next = CollectLibraryQuery(widget.entries, _query);
    _cachedSignatures = _buildSignatures(widget.entries);
    _cachedQueryText = _query;
    _cachedQuery = next;
    return next;
  }

  static List<_CollectEntrySignature> _buildSignatures(
    List<CollectedBangumi> entries,
  ) {
    return List<_CollectEntrySignature>.generate(
      entries.length,
      (i) => _CollectEntrySignature.fromEntry(entries[i]),
      growable: false,
    );
  }

  static bool _matchesSignatures(
    List<_CollectEntrySignature> cached,
    List<CollectedBangumi> current,
  ) {
    if (cached.length != current.length) return false;
    for (var i = 0; i < cached.length; i++) {
      if (!cached[i].matches(current[i])) {
        return false;
      }
    }
    return true;
  }

  // The tapped tab while a tap animates, otherwise the dominant page so swipes
  // update mid-gesture. Tab switches rebuild nothing but its listeners.
  final _selectedType = ValueNotifier<CollectType?>(CollectType.watching);

  @override
  void initState() {
    super.initState();
    _selectedType.addListener(_libraryFocus.requestFocus);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (_disableAnimations == disableAnimations) return;
    if (_disableAnimations != null) {
      _tabController.dispose();
    }
    _disableAnimations = disableAnimations;
    _tabController = TabController(
      length: _collectCategories.length,
      initialIndex: _collectCategories.indexOf(_selectedType.value),
      animationDuration: disableAnimations ? Duration.zero : null,
      vsync: this,
    )
      ..addListener(_syncSelectedType)
      ..animation!.addListener(_syncSelectedType);
  }

  void _syncSelectedType() {
    final index = _tabController.indexIsChanging
        ? _tabController.index
        : _tabController.animation!.value
            .round()
            .clamp(0, _collectCategories.length - 1);
    _selectedType.value = _collectCategories[index];
  }

  @override
  void dispose() {
    _tabController.dispose();
    _selectedType.dispose();
    _searchController.dispose();
    _searchFocus.dispose();
    _libraryFocus.dispose();
    super.dispose();
  }

  void _jumpToTop() {
    final outer = _nestedScrollKey.currentState?.outerController;
    if (outer != null && outer.hasClients) outer.jumpTo(0);
  }

  void _resetResults() {
    // Reset saved offsets for unmounted categories too.
    _resultsStorage = PageStorageBucket();
    _jumpToTop();
  }

  void _focusSearch() {
    _jumpToTop();
    setState(() => _searchExpanded = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocus.requestFocus();
    });
  }

  void _closeSearch() {
    _libraryFocus.requestFocus();
    _searchController.clear();
    setState(() {
      if (_query.isNotEmpty) _resetResults();
      _searchExpanded = false;
      _query = '';
    });
  }

  void _search(String value) {
    setState(() {
      _query = value;
      _resetResults();
    });
  }

  @override
  Widget build(BuildContext context) {
    final query = _resolveQuery();
    final platform = Theme.of(context).platform;
    final mobile =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _focusSearch,
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
            _focusSearch,
        const SingleActivator(LogicalKeyboardKey.escape): _closeSearch,
      },
      child: Focus(
        focusNode: _libraryFocus,
        autofocus: true,
        child: LayoutBuilder(builder: (context, constraints) {
          final compact = constraints.maxWidth < 600;
          final compactHeight =
              constraints.maxHeight < LayoutBreakpoint.compact['height']!;
          final paged = mobile &&
              MediaQuery.orientationOf(context) == Orientation.portrait;
          final width = constraints.maxWidth.clamp(0.0, 1560.0);
          final pagePadding = widget.capsuleStyle &&
                  MediaQuery.orientationOf(context) == Orientation.landscape
              ? 0.0
              : (compact ? 16.0 : 32.0);
          final inset = EdgeInsets.symmetric(
            horizontal: (constraints.maxWidth - width) / 2 + pagePadding,
          );
          final contentWidth = constraints.maxWidth - inset.horizontal;
          final header = _header(query, compact: compact);
          return PageStorage(
            bucket: _resultsStorage,
            child: NotificationListener<ScrollUpdateNotification>(
              onNotification: (notification) {
                if (notification.dragDetails != null &&
                    notification.metrics.axis == Axis.vertical &&
                    _searchFocus.hasFocus) {
                  _libraryFocus.requestFocus();
                }
                return false;
              },
              child: NestedScrollView(
                key: _nestedScrollKey,
                physics: const ClampingScrollPhysics(),
                scrollBehavior: ScrollConfiguration.of(context).copyWith(
                  overscroll: false,
                  scrollbars: false,
                ),
                headerSliverBuilder: (context, innerBoxIsScrolled) => [
                  SliverPadding(
                    padding: widget.capsuleStyle
                        ? inset.copyWith(top: MediaQuery.paddingOf(context).top)
                        : inset,
                    sliver: SliverToBoxAdapter(child: header),
                  ),
                ],
                body: paged
                    ? TabSwipeBoundaryBridge(
                        builder: (context, physics) => TabBarView(
                          controller: _tabController,
                          physics: physics,
                          children: [
                            for (final type in _collectCategories)
                              ValueListenableBuilder(
                                valueListenable: _selectedType,
                                builder: (context, selected, child) => HeroMode(
                                  enabled: type == selected,
                                  child: child!,
                                ),
                                child: _results(
                                  query,
                                  type,
                                  inset: inset,
                                  contentWidth: contentWidth,
                                  compactHeight: compactHeight,
                                ),
                              ),
                          ],
                        ),
                      )
                    : ValueListenableBuilder(
                        valueListenable: _selectedType,
                        builder: (context, selected, _) => _results(
                          query,
                          selected,
                          inset: inset,
                          contentWidth: contentWidth,
                          compactHeight: compactHeight,
                        ),
                      ),
              ),
            ),
          );
        }),
      ),
    );
  }

  Widget _header(CollectLibraryQuery query, {required bool compact}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: _CollectCategories(
                controller: _tabController,
                selected: _selectedType,
                count: query.count,
              ),
            ),
            if (!compact)
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 16),
                child: _countLabel(query),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            if (!compact)
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 360),
                    child: _searchBar(),
                  ),
                ),
              )
            else
              Expanded(child: _countLabel(query)),
            const SizedBox(width: 12),
            _CollectSortMenu(
              value: _sort,
              showLabel: !compact,
              onChanged: (value) => setState(() {
                _sort = value;
                _resetResults();
              }),
            ),
            if (compact)
              IconButton(
                tooltip: _searchExpanded ? '收起搜索' : '搜索收藏',
                isSelected: _searchExpanded,
                selectedIcon: const Icon(Icons.search_off_rounded),
                icon: const Icon(Icons.search_rounded),
                onPressed: _searchExpanded ? _closeSearch : _focusSearch,
              ),
            const SizedBox(width: 8),
            _CollectLayoutSwitch(
              value: widget.layout,
              onChanged: (layout) {
                if (layout != widget.layout) _resetResults();
                widget.onLayoutChanged(layout);
              },
            ),
          ],
        ),
        if (compact && _searchExpanded) ...[
          const SizedBox(height: 8),
          _searchBar(),
        ],
        const SizedBox(height: 12),
      ],
    );
  }

  Widget _countLabel(CollectLibraryQuery query) => ValueListenableBuilder(
        valueListenable: _selectedType,
        builder: (context, selected, _) => Text(
          '${query.count(selected)} 部',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelLarge?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
        ),
      );

  Widget _searchBar() => Semantics(
        label: '搜索收藏',
        child: SearchBar(
          controller: _searchController,
          focusNode: _searchFocus,
          leading: const Icon(Icons.search_rounded, size: 22),
          trailing: [
            if (_query.isNotEmpty)
              IconButton(
                tooltip: '清除搜索',
                onPressed: () {
                  _searchController.clear();
                  _search('');
                },
                icon: const Icon(Icons.close_rounded),
              ),
          ],
          elevation: const WidgetStatePropertyAll(0),
          backgroundColor: WidgetStatePropertyAll(
              Theme.of(context).colorScheme.surfaceContainerLow),
          padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 16)),
          constraints: const BoxConstraints(minHeight: 48),
          onChanged: _search,
          onSubmitted: (_) => _libraryFocus.requestFocus(),
        ),
      );

  Widget _results(
    CollectLibraryQuery query,
    CollectType? type, {
    required EdgeInsets inset,
    required double contentWidth,
    required bool compactHeight,
  }) {
    return Builder(builder: (context) {
      final entries = query.results(type, _sort);
      return ScrollbarTheme(
        data: ScrollbarTheme.of(context).copyWith(crossAxisMargin: 0),
        child: CustomScrollView(
          key: PageStorageKey('collect-results-${type?.value ?? 'all'}'),
          semanticChildCount: entries.length,
          slivers: [
            if (entries.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Padding(
                  padding: inset,
                  child: _emptyState(query.count(null), type: type),
                ),
              )
            else
              SliverPadding(
                padding: inset.copyWith(
                  bottom: 24 + MediaQuery.paddingOf(context).bottom,
                ),
                sliver: widget.layout == CollectLayout.cards
                    ? _grid(
                        entries,
                        contentWidth,
                        type: type,
                        compactHeight: compactHeight,
                      )
                    : _list(entries, contentWidth),
              ),
          ],
        ),
      );
    });
  }

  Widget _list(List<CollectedBangumi> entries, double contentWidth) {
    const spacing = 12.0;
    final scaler = MediaQuery.textScalerOf(context);
    final textScale = (scaler.scale(14) / 14).clamp(1.0, double.infinity);
    final minWidth = 300 + 160 * (textScale - 1);
    final preferredWidth = 400 + 160 * (textScale - 1);
    final maxColumns =
        ((contentWidth + spacing) / (minWidth + spacing)).floor().clamp(1, 12);
    final columns = ((contentWidth + spacing) / (preferredWidth + spacing))
        .ceil()
        .clamp(1, maxColumns);

    Widget tile(int index) => _CollectListTile(
          key: ValueKey('collect-${entries[index].bangumiItem.id}'),
          entry: entries[index],
          showRating: widget.showRating,
          onOpen: () => widget.onOpen(entries[index].bangumiItem),
          onChangeType: _changeTypeFor(entries[index]),
        );

    if (columns == 1) {
      return SliverList.builder(
        itemCount: entries.length,
        itemBuilder: (context, index) => Padding(
          padding: index < entries.length - 1
              ? const EdgeInsets.only(bottom: 10)
              : EdgeInsets.zero,
          child: tile(index),
        ),
      );
    }

    return SliverGrid.builder(
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        crossAxisSpacing: spacing,
        mainAxisSpacing: 10,
        mainAxisExtent: _CollectListTile.extent(scaler),
      ),
      itemCount: entries.length,
      itemBuilder: (context, index) => tile(index),
    );
  }

  ValueChanged<CollectType>? _changeTypeFor(CollectedBangumi entry) =>
      widget.canEdit(entry.bangumiItem)
          ? (type) => widget.onChangeType(entry.bangumiItem, type)
          : null;

  Widget _grid(
    List<CollectedBangumi> entries,
    double contentWidth, {
    required CollectType? type,
    required bool compactHeight,
  }) {
    final portrait = MediaQuery.orientationOf(context) == Orientation.portrait;
    final compactGrid = compactHeight || contentWidth < 600;
    final spacing = portrait
        ? (contentWidth < 600 ? 8.0 : 12.0)
        : (compactGrid ? 10.0 : 16.0);
    final scaler = MediaQuery.textScalerOf(context);
    final textScale = (scaler.scale(14) / 14).clamp(1.0, double.infinity);
    final minWidth =
        (compactGrid ? 128.0 : 172.0) + 32 * (textScale - 1);
    final columns = portrait
        ? 3
        : ((contentWidth + spacing) / (minWidth + spacing)).floor().clamp(1, 6);
    final width = ((contentWidth - spacing * (columns - 1)) / columns)
        .clamp(0.0, double.infinity);
    return SliverGrid.builder(
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        crossAxisSpacing: spacing,
        mainAxisSpacing: portrait ? 12 : spacing,
        mainAxisExtent: _CollectPosterCard.extent(width, scaler,
            showRating: widget.showRating, showStatus: type == null),
      ),
      itemCount: entries.length,
      itemBuilder: (context, index) => _CollectPosterCard(
        key: ValueKey('collect-${entries[index].bangumiItem.id}'),
        entry: entries[index],
        width: width,
        showRating: widget.showRating,
        showStatus: type == null,
        onOpen: () => widget.onOpen(entries[index].bangumiItem),
        onChangeType: _changeTypeFor(entries[index]),
      ),
    );
  }

  Widget _emptyState(int matchCount, {required CollectType? type}) {
    final searching = _query.trim().isNotEmpty;
    final String title;

    if (searching) {
      title = matchCount > 0 ? '当前分类没有匹配的番剧' : '没有找到匹配的番剧';
    } else if (matchCount == 0) {
      title = '还没有收藏的番剧';
    } else {
      title = switch (type) {
        CollectType.watching => '还没有在追的番剧',
        CollectType.planToWatch => '还没有想看的番剧',
        CollectType.watched => '还没有看过的番剧',
        CollectType.onHold => '没有搁置的番剧',
        CollectType.abandoned => '没有弃追的番剧',
        _ => '还没有收藏的番剧',
      };
    }
    return GeneralEmptyState(
      icon: searching ? Icons.search_off_rounded : Icons.video_library_outlined,
      title: title,
    );
  }
}

class _CollectEntrySignature {
  const _CollectEntrySignature({
    required this.bangumiItem,
    required this.id,
    required this.type,
    required this.time,
    required this.name,
    required this.nameCn,
    required this.airDate,
    required this.ratingScore,
    required this.coverUrl,
    required this.alias,
  });

  factory _CollectEntrySignature.fromEntry(CollectedBangumi entry) {
    final item = entry.bangumiItem;
    return _CollectEntrySignature(
      bangumiItem: item,
      id: item.id,
      type: entry.type,
      time: entry.time,
      name: item.name,
      nameCn: item.nameCn,
      airDate: item.airDate,
      ratingScore: item.ratingScore,
      coverUrl: item.images['large'] ?? '',
      alias: List<String>.of(item.alias, growable: false),
    );
  }

  final Object bangumiItem;
  final int id;
  final int type;
  final DateTime time;
  final String name;
  final String nameCn;
  final String airDate;
  final double ratingScore;
  final String coverUrl;
  final List<String> alias;

  bool matches(CollectedBangumi entry) {
    final item = entry.bangumiItem;
    if (entry.type != type || entry.time != time) return false;
    if (!identical(bangumiItem, item)) {
      if (item.id != id ||
          item.name != name ||
          item.nameCn != nameCn ||
          item.airDate != airDate ||
          item.ratingScore != ratingScore ||
          (item.images['large'] ?? '') != coverUrl) {
        return false;
      }
      if (item.alias.length != alias.length) return false;
      for (var i = 0; i < alias.length; i++) {
        if (item.alias[i] != alias[i]) return false;
      }
      return true;
    }
    // 同一 BangumiItem 实例也可能原地修改别名/评分/标题，逐字段核验避免缓存陈旧。
    if (item.id != id ||
        item.name != name ||
        item.nameCn != nameCn ||
        item.airDate != airDate ||
        item.ratingScore != ratingScore ||
        (item.images['large'] ?? '') != coverUrl ||
        item.alias.length != alias.length) {
      return false;
    }
    for (var i = 0; i < alias.length; i++) {
      if (item.alias[i] != alias[i]) return false;
    }
    return true;
  }
}
