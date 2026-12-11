// B 站搜索页：多类型 Tab、独立搜索历史、懒加载列表与三态处理。

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/widget/network_failure_state.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/pages/bili/bili_live_page.dart';
import 'package:kazumi/pages/bili/bili_playback_adapter.dart';
import 'package:kazumi/pages/bili/bili_user_page.dart';
import 'package:kazumi/pages/bili/bili_video_page.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_formatters.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_video_card.dart';
import 'package:kazumi/repositories/bili_search_history_repository.dart';
import 'package:kazumi/repositories/search_history_repository.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_search.dart';
import 'package:kazumi/services/bili/bili_video.dart';
import 'package:kazumi/services/storage/storage.dart';

/// B 站搜索页支持的内容分类 Tab。
enum BiliSearchTab {
  video('视频'),
  bangumi('番剧'),
  user('用户'),
  live('直播');

  const BiliSearchTab(this.label);
  final String label;
}

class _BiliSearchTabState<T> {
  final List<T> items = <T>[];
  String query = '';
  int page = 0;
  bool isLoading = false;
  bool isLoadingMore = false;
  bool hasLoadedOnce = false;
  bool hasMore = false;
  NetworkFailure? error;
  NetworkFailure? loadMoreError;

  void resetForQuery(String nextQuery) {
    items.clear();
    query = nextQuery;
    page = 0;
    isLoading = false;
    isLoadingMore = false;
    hasLoadedOnce = false;
    hasMore = false;
    error = null;
    loadMoreError = null;
  }
}

/// B 站搜索页：支持视频 / 番剧 / 用户 / 直播四类搜索及懒加载分页。
class BiliSearchScreen extends StatefulWidget {
  const BiliSearchScreen({
    super.key,
    this.searchService,
    this.authService,
    this.videoService,
    // 兼容现有路由的构造参数，页面使用独立的 B 站历史仓库。
    ISearchHistoryRepository? historyRepository,
    this.biliHistoryRepository,
    this.initialQuery = '',
    this.onOpenLogin,
    this.onVideoTap,
    this.onBangumiTap,
    this.onUserTap,
    this.onLiveRoomTap,
  });

  final BiliSearchService? searchService;
  final BiliAuthService? authService;
  final BiliVideoService? videoService;
  final BiliSearchHistoryRepository? biliHistoryRepository;
  final String initialQuery;
  final VoidCallback? onOpenLogin;
  final ValueChanged<BiliVideoSummary>? onVideoTap;
  final ValueChanged<BiliBangumiSummary>? onBangumiTap;
  final ValueChanged<BiliUserSearchItem>? onUserTap;
  final ValueChanged<BiliLiveRoom>? onLiveRoomTap;

  @override
  State<BiliSearchScreen> createState() => _BiliSearchScreenState();
}

class _BiliSearchScreenState extends State<BiliSearchScreen> {
  late final BiliAuthService _authService;
  late final BiliSearchService _searchService;
  BiliVideoService? _videoService;
  late final BiliSearchHistoryRepository? _historyRepository;
  bool _ownsAuthService = false;

  final TextEditingController _inputController = TextEditingController();
  final FocusNode _inputFocusNode = FocusNode();

  final _videoState = _BiliSearchTabState<BiliVideoSummary>();
  final _bangumiState = _BiliSearchTabState<BiliBangumiSummary>();
  final _userState = _BiliSearchTabState<BiliUserSearchItem>();
  final _liveState = _BiliSearchTabState<BiliLiveRoom>();

  final Map<BiliSearchTab, ScrollController> _scrollControllers =
      <BiliSearchTab, ScrollController>{
    BiliSearchTab.video: ScrollController(),
    BiliSearchTab.bangumi: ScrollController(),
    BiliSearchTab.user: ScrollController(),
    BiliSearchTab.live: ScrollController(),
  };

  final Map<BiliSearchTab, CancelToken> _cancelTokens =
      <BiliSearchTab, CancelToken>{};

  BiliSearchTab _activeTab = BiliSearchTab.video;
  String _submittedQuery = '';
  List<String> _histories = <String>[];

  static T? _tryInject<T extends Object>() {
    try {
      return inject<T>();
    } catch (_) {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    final injectedAuth = widget.authService ?? _tryInject<BiliAuthService>();
    if (injectedAuth != null) {
      _authService = injectedAuth;
    } else {
      _authService = BiliAuthService();
      _ownsAuthService = true;
    }
    _searchService = widget.searchService ??
        _tryInject<BiliSearchService>() ??
        BiliSearchService(_authService.client);
    _videoService = widget.videoService ?? _tryInject<BiliVideoService>();
    _historyRepository = widget.biliHistoryRepository ??
        (GStorage.isSettingReady ? BiliSearchHistoryRepository() : null);

    _authService.addListener(_onAuthChanged);
    _inputController.addListener(_onInputChanged);
    for (final entry in _scrollControllers.entries) {
      entry.value.addListener(() => _onScroll(entry.key));
    }

    _loadHistories();
    final initial = widget.initialQuery.trim();
    if (initial.isNotEmpty) {
      _inputController.text = initial;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_submitSearch(initial, dismissKeyboard: false));
        }
      });
    }
  }

  @override
  void dispose() {
    _authService.removeListener(_onAuthChanged);
    _inputController.removeListener(_onInputChanged);
    for (final token in _cancelTokens.values) {
      if (!token.isCancelled) {
        token.cancel('disposed');
      }
    }
    for (final controller in _scrollControllers.values) {
      controller.dispose();
    }
    _inputController.dispose();
    _inputFocusNode.dispose();
    if (_ownsAuthService) {
      _authService.dispose();
    }
    super.dispose();
  }

  void _onAuthChanged() {
    if (mounted) setState(() {});
  }

  void _onInputChanged() {
    if (mounted) setState(() {});
  }

  void _loadHistories() {
    final repo = _historyRepository;
    if (repo == null) return;
    setState(() {
      _histories = repo.getAllHistories();
    });
  }

  Future<void> _recordHistory(String keyword) async {
    final repo = _historyRepository;
    if (repo == null || GStorage.tryGetSetting(SettingsKeys.privateMode)) return;
    try {
      await repo.saveHistory(keyword);
      if (mounted) _loadHistories();
    } catch (_) {
      // 历史写入失败时，搜索仍可继续。
    }
  }

  Future<void> _deleteHistory(String history) async {
    final repo = _historyRepository;
    if (repo == null) return;
    await repo.deleteHistory(history);
    if (mounted) {
      _loadHistories();
    }
  }

  Future<void> _clearHistories() async {
    final repo = _historyRepository;
    if (repo == null) return;
    await repo.clearAllHistories();
    if (mounted) {
      _loadHistories();
    }
  }

  _BiliSearchTabState<dynamic> _stateFor(BiliSearchTab tab) {
    return switch (tab) {
      BiliSearchTab.video => _videoState,
      BiliSearchTab.bangumi => _bangumiState,
      BiliSearchTab.user => _userState,
      BiliSearchTab.live => _liveState,
    };
  }

  CancelToken _nextCancelToken(BiliSearchTab tab) {
    final prev = _cancelTokens[tab];
    if (prev != null && !prev.isCancelled) {
      prev.cancel('superseded');
    }
    final token = CancelToken();
    _cancelTokens[tab] = token;
    return token;
  }

  void _onScroll(BiliSearchTab tab) {
    if (tab != _activeTab) return;
    final controller = _scrollControllers[tab];
    if (controller == null || !controller.hasClients) return;
    if (controller.position.extentAfter <= 240) {
      unawaited(_fetchTab(tab, refresh: false));
    }
  }

  Future<void> _submitSearch(
    String rawKeyword, {
    bool dismissKeyboard = true,
  }) async {
    final keyword = rawKeyword.trim();
    if (dismissKeyboard) _inputFocusNode.unfocus();
    if (_inputController.text != keyword) {
      _inputController.value = TextEditingValue(
        text: keyword,
        selection: TextSelection.collapsed(offset: keyword.length),
      );
    }

    for (final token in _cancelTokens.values) {
      if (!token.isCancelled) {
        token.cancel('new_query');
      }
    }
    setState(() {
      _submittedQuery = keyword;
      _videoState.resetForQuery(keyword);
      _bangumiState.resetForQuery(keyword);
      _userState.resetForQuery(keyword);
      _liveState.resetForQuery(keyword);
    });

    if (keyword.isEmpty) return;
    unawaited(_recordHistory(keyword));
    await _fetchTab(_activeTab, refresh: true);
  }

  void _selectTab(BiliSearchTab tab) {
    if (_activeTab == tab) return;
    setState(() {
      _activeTab = tab;
    });
    if (_submittedQuery.isEmpty) return;
    final state = _stateFor(tab);
    if (state.query != _submittedQuery ||
        (!state.hasLoadedOnce && !state.isLoading)) {
      state.resetForQuery(_submittedQuery);
      unawaited(_fetchTab(tab, refresh: true));
    }
  }

  Future<void> _fetchTab(BiliSearchTab tab, {required bool refresh}) async {
    final keyword = _submittedQuery.trim();
    if (keyword.isEmpty) return;

    final state = _stateFor(tab);
    if (refresh && state.isLoading) return;
    if (!refresh && (state.isLoading || state.isLoadingMore || !state.hasMore)) {
      return;
    }

    final nextPage = refresh ? 1 : state.page + 1;
    final token = refresh ? _nextCancelToken(tab) : CancelToken();
    if (!refresh) {
      _cancelTokens[tab] = token;
    }

    setState(() {
      state.query = keyword;
      if (refresh) {
        state.isLoading = true;
        state.isLoadingMore = false;
        state.error = null;
        state.loadMoreError = null;
      } else {
        state.isLoadingMore = true;
        state.loadMoreError = null;
      }
    });

    try {
      switch (tab) {
        case BiliSearchTab.video:
          final pageResult = await _searchService.searchVideos(
            keyword,
            page: nextPage,
            cancelToken: token,
          );
          if (!mounted || token.isCancelled || _submittedQuery != keyword) {
            return;
          }
          _applySearchPage(
            _videoState,
            pageResult,
            refresh,
            keyOf: (item) =>
                item.bvid.isNotEmpty ? item.bvid : 'aid:${item.aid}',
          );
        case BiliSearchTab.bangumi:
          final pageResult = await _searchService.searchBangumi(
            keyword,
            page: nextPage,
            cancelToken: token,
          );
          if (!mounted || token.isCancelled || _submittedQuery != keyword) {
            return;
          }
          _applySearchPage(
            _bangumiState,
            pageResult,
            refresh,
            keyOf: (item) =>
                'ss:${item.seasonId}:md:${item.mediaId}:${item.title}',
          );
        case BiliSearchTab.user:
          final pageResult = await _searchService.searchUsers(
            keyword,
            page: nextPage,
            cancelToken: token,
          );
          if (!mounted || token.isCancelled || _submittedQuery != keyword) {
            return;
          }
          _applySearchPage(
            _userState,
            pageResult,
            refresh,
            keyOf: (item) => 'mid:${item.mid}',
          );
        case BiliSearchTab.live:
          final pageResult = await _searchService.searchLiveRooms(
            keyword,
            page: nextPage,
            cancelToken: token,
          );
          if (!mounted || token.isCancelled || _submittedQuery != keyword) {
            return;
          }
          _applySearchPage(
            _liveState,
            pageResult,
            refresh,
            keyOf: (item) => 'room:${item.roomId}',
          );
      }
    } catch (e) {
      if (!mounted || token.isCancelled || _submittedQuery != keyword) return;
      final failure = biliErrorToNetworkFailure(e);
      setState(() {
        state.hasLoadedOnce = true;
        if (refresh) {
          state.isLoading = false;
          state.isLoadingMore = false;
          state.error = failure;
        } else {
          state.isLoadingMore = false;
          state.loadMoreError = failure;
        }
      });
    }
  }

  void _applySearchPage<T>(
    _BiliSearchTabState<T> state,
    BiliSearchPage<T> pageResult,
    bool refresh, {
    required String Function(T item) keyOf,
  }) {
    setState(() {
      state.isLoading = false;
      state.isLoadingMore = false;
      state.hasLoadedOnce = true;
      state.error = null;
      state.loadMoreError = null;
      var added = 0;
      if (refresh) {
        state.items.clear();
        final seen = <String>{};
        for (final item in pageResult.items) {
          if (seen.add(keyOf(item))) {
            state.items.add(item);
            added++;
          }
        }
      } else {
        final seen = state.items.map(keyOf).toSet();
        for (final item in pageResult.items) {
          if (seen.add(keyOf(item))) {
            state.items.add(item);
            added++;
          }
        }
      }
      state.page = pageResult.page;
      state.hasMore = refresh ? pageResult.hasMore : (pageResult.hasMore && added > 0);
    });
  }

  void _openLogin() {
    if (widget.onOpenLogin != null) {
      widget.onOpenLogin!();
      return;
    }
    context.pushNamed('/bili/login');
  }

  void _handleVideoTap(BiliVideoSummary video) {
    if (widget.videoService != null || widget.onVideoTap == null) {
      final videoService = _videoService;
      if (videoService != null) {
        unawaited(videoService.prefetchVideoSummary(video));
      }
    }
    if (widget.onVideoTap != null) {
      widget.onVideoTap!(video);
      return;
    }
    final trace = BiliPlaybackStartupTrace(
      videoKey:
          '${video.bvid.isNotEmpty ? video.bvid : 'av${video.aid}'}:${video.cid}',
    );
    context.pushNamed(
      '/bili/video',
      arguments: BiliVideoRouteArgs.fromSummary(video, startupTrace: trace),
    );
  }

  void _handleBangumiTap(BiliBangumiSummary item) {
    if (widget.videoService != null || widget.onBangumiTap == null) {
      final videoService = _videoService;
      if (videoService != null) {
        unawaited(videoService.prefetchBangumiSummary(item));
      }
    }
    if (widget.onBangumiTap != null) {
      widget.onBangumiTap!(item);
      return;
    }
    final trace = BiliPlaybackStartupTrace(videoKey: 'ss:${item.seasonId}');
    context.pushNamed(
      '/bili/video',
      arguments: BiliVideoRouteArgs.fromBangumi(item, startupTrace: trace),
    );
  }

  void _handleUserTap(BiliUserSearchItem user) {
    if (widget.onUserTap != null) {
      widget.onUserTap!(user);
      return;
    }
    if (user.mid <= 0) return;
    context.pushNamed(
      '/bili/user',
      arguments: BiliUserRouteArgs(
        mid: user.mid,
        initialName: user.uname,
        initialFace: user.face,
      ),
    );
  }

  void _handleOwnerTap(BiliOwner owner) {
    if (owner.mid <= 0) return;
    context.pushNamed(
      '/bili/user',
      arguments: BiliUserRouteArgs(
        mid: owner.mid,
        initialName: owner.name,
        initialFace: owner.face,
      ),
    );
  }

  void _handleLiveRoomTap(BiliLiveRoom room) {
    if (widget.onLiveRoomTap != null) {
      widget.onLiveRoomTap!(room);
      return;
    }
    context.pushNamed(
      '/bili/live',
      arguments: BiliLiveRouteArgs.fromRoom(room),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final hasQuery = _submittedQuery.isNotEmpty;

    return Scaffold(
      appBar: SysAppBar(
        needTopOffset: false,
        title: TextField(
          key: const ValueKey<String>('bili_search_input'),
          controller: _inputController,
          focusNode: _inputFocusNode,
          autofocus: true,
          textInputAction: TextInputAction.search,
          onSubmitted: _submitSearch,
          decoration: InputDecoration(
            hintText: '搜索 B 站视频、番剧、UP 主或直播…',
            isDense: true,
            filled: true,
            fillColor: colors.surfaceContainerHighest.withValues(alpha: 0.6),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 10,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(24),
              borderSide: BorderSide.none,
            ),
            suffixIcon: _inputController.text.isNotEmpty
                ? IconButton(
                    key: const ValueKey<String>('bili_search_clear'),
                    tooltip: '清空输入',
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: () => _submitSearch('', dismissKeyboard: false),
                  )
                : null,
          ),
        ),
        actions: [
          IconButton(
            key: const ValueKey<String>('bili_search_submit'),
            tooltip: '搜索',
            icon: const Icon(Icons.search_rounded),
            onPressed: () => _submitSearch(_inputController.text),
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildTabBar(context),
          if (!hasQuery)
            Expanded(child: _buildHistoryView(context))
          else ...[
            if (!_authService.isLoggedIn && _activeTab == BiliSearchTab.bangumi)
              _buildGuestBangumiHint(context),
            Expanded(child: _buildResultBody(context, _activeTab)),
          ],
        ],
      ),
    );
  }

  Widget _buildTabBar(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
      child: Row(
        children: [
          for (var i = 0; i < BiliSearchTab.values.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            ChoiceChip(
              key: ValueKey<String>(
                'bili_search_tab_${BiliSearchTab.values[i].name}',
              ),
              label: Text(BiliSearchTab.values[i].label),
              selected: BiliSearchTab.values[i] == _activeTab,
              showCheckmark: false,
              selectedColor: colors.secondaryContainer,
              onSelected: (_) => _selectTab(BiliSearchTab.values[i]),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildGuestBangumiHint(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Material(
        color: colors.secondaryContainer.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Icon(
                Icons.info_outline_rounded,
                size: 18,
                color: colors.onSecondaryContainer,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '游客可搜索番剧，播放完整内容与 1080P 需要登录 B 站账号',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSecondaryContainer,
                  ),
                ),
              ),
              TextButton(
                onPressed: _openLogin,
                style: TextButton.styleFrom(
                  foregroundColor: colors.onSecondaryContainer,
                  visualDensity: VisualDensity.compact,
                ),
                child: const Text('去登录'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHistoryView(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    if (_histories.isEmpty) {
      return const NetworkEmptyState(
        key: ValueKey<String>('bili_search_history_empty'),
        icon: Icons.manage_search_rounded,
        title: '搜索 B 站内容',
        hint: '输入关键词搜索视频、番剧、UP 主或直播间，支持免登录游客搜索。',
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Row(
          children: [
            Text(
              '搜索历史',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const Spacer(),
            TextButton.icon(
              key: const ValueKey<String>('bili_search_clear_history'),
              onPressed: _clearHistories,
              icon: const Icon(Icons.delete_outline_rounded, size: 16),
              label: const Text('清空'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final history in _histories)
              InputChip(
                key: ValueKey<String>('bili_history_$history'),
                label: Text(history),
                onPressed: () => _submitSearch(history),
                onDeleted: () => _deleteHistory(history),
                deleteButtonTooltipMessage: '删除记录',
                backgroundColor: colors.surfaceContainerLow,
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildResultBody(BuildContext context, BiliSearchTab tab) {
    final state = _stateFor(tab);
    final isEmpty = state.items.isEmpty;

    if ((state.isLoading || !state.hasLoadedOnce) && isEmpty && state.error == null) {
      return BiliListSkeleton(
        key: ValueKey<String>('bili_search_skeleton_${tab.name}'),
      );
    }

    if (state.error != null && isEmpty) {
      return NetworkFailureView(
        key: ValueKey<String>('bili_search_error_${tab.name}'),
        failure: state.error!,
        scope: NetworkFailureScope.bili,
        onRetry: () => _fetchTab(tab, refresh: true),
        actions: [
          if (!_authService.isLoggedIn &&
              (state.error!.kind == NetworkFailureKind.rateLimited ||
                  state.error!.kind == NetworkFailureKind.forbidden ||
                  state.error!.kind == NetworkFailureKind.unauthorized))
            StateActionButton.tonal(
              onPressed: _openLogin,
              text: '扫码登录',
              icon: Icons.qr_code_scanner_rounded,
            ),
        ],
      );
    }

    if (state.hasLoadedOnce && isEmpty) {
      return NetworkEmptyState(
        key: ValueKey<String>('bili_search_empty_${tab.name}'),
        icon: Icons.search_off_rounded,
        title: '未找到相关${tab.label}',
        hint: '换个关键词或切换其他分类试试。',
        actions: [
          StateActionButton(
            onPressed: () => _fetchTab(tab, refresh: true),
            text: '重试',
            icon: Icons.refresh_rounded,
          ),
        ],
      );
    }

    final controller = _scrollControllers[tab]!;
    final showFooter =
        state.isLoadingMore || state.loadMoreError != null || !state.hasMore;
    final totalCount = state.items.length + (showFooter ? 1 : 0);

    return RefreshIndicator(
      onRefresh: () => _fetchTab(tab, refresh: true),
      child: ListView.builder(
        key: ValueKey<String>('bili_search_list_${tab.name}'),
        controller: controller,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
        itemCount: totalCount,
        itemBuilder: (context, index) {
          if (index >= state.items.length) {
            return _buildListFooter(context, tab, state);
          }
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _buildResultRow(context, tab, index),
          );
        },
      ),
    );
  }

  Widget _buildResultRow(BuildContext context, BiliSearchTab tab, int index) {
    switch (tab) {
      case BiliSearchTab.video:
        final item = _videoState.items[index];
        return _BiliSearchVideoTile(
          key: ValueKey<String>('bili_search_video_${item.bvid}_$index'),
          video: item,
          onTap: () => _handleVideoTap(item),
          onOwnerTap: item.owner.mid > 0
              ? () => _handleOwnerTap(item.owner)
              : null,
        );
      case BiliSearchTab.bangumi:
        final item = _bangumiState.items[index];
        return _BiliSearchBangumiTile(
          key: ValueKey<String>('bili_search_bangumi_${item.seasonId}_$index'),
          bangumi: item,
          onTap: () => _handleBangumiTap(item),
        );
      case BiliSearchTab.user:
        final item = _userState.items[index];
        return _BiliSearchUserTile(
          key: ValueKey<String>('bili_search_user_${item.mid}_$index'),
          user: item,
          onTap: () => _handleUserTap(item),
        );
      case BiliSearchTab.live:
        final item = _liveState.items[index];
        return _BiliSearchLiveTile(
          key: ValueKey<String>('bili_search_live_${item.roomId}_$index'),
          room: item,
          onTap: () => _handleLiveRoomTap(item),
        );
    }
  }

  Widget _buildListFooter(
    BuildContext context,
    BiliSearchTab tab,
    _BiliSearchTabState<dynamic> state,
  ) {
    if (state.isLoadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 14),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2.2),
          ),
        ),
      );
    }
    if (state.loadMoreError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: NetworkFailureBanner(
          failure: state.loadMoreError!,
          scope: NetworkFailureScope.bili,
          onRetry: () => _fetchTab(tab, refresh: false),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Center(
        child: Text(
          '没有更多结果了',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

class _BiliSearchVideoTile extends StatelessWidget {
  const _BiliSearchVideoTile({
    super.key,
    required this.video,
    required this.onTap,
    this.onOwnerTap,
  });

  final BiliVideoSummary video;
  final VoidCallback onTap;
  final VoidCallback? onOwnerTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      elevation: 0,
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 140,
                height: 86,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    NetworkImgLayer(
                      src: video.cover,
                      width: 140,
                      height: 86,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    if (video.duration > 0)
                      Positioned(
                        right: 4,
                        bottom: 4,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            formatBiliDuration(video.duration),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: Colors.white,
                              fontSize: 10,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: SizedBox(
                  height: 86,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        video.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          height: 1.25,
                        ),
                      ),
                      const Spacer(),
                      InkWell(
                        borderRadius: BorderRadius.circular(4),
                        onTap: onOwnerTap,
                        child: Row(
                          children: [
                            Icon(
                              Icons.person_outline_rounded,
                              size: 13,
                              color: colors.onSurfaceVariant,
                            ),
                            const SizedBox(width: 3),
                            Expanded(
                              child: Text(
                                video.owner.name.isNotEmpty
                                    ? video.owner.name
                                    : 'UP 主',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '播放 ${formatBiliCount(video.stat.view)} · 弹幕 ${formatBiliCount(video.stat.danmaku)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BiliSearchBangumiTile extends StatelessWidget {
  const _BiliSearchBangumiTile({
    super.key,
    required this.bangumi,
    required this.onTap,
  });

  final BiliBangumiSummary bangumi;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      elevation: 0,
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              NetworkImgLayer(
                src: bangumi.cover,
                width: 78,
                height: 104,
                borderRadius: BorderRadius.circular(8),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      bangumi.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 6),
                    if (bangumi.areas.isNotEmpty || bangumi.styles.isNotEmpty)
                      Text(
                        [
                          if (bangumi.areas.isNotEmpty) bangumi.areas,
                          if (bangumi.styles.isNotEmpty) bangumi.styles,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    if (bangumi.indexShow.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        bangumi.indexShow,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colors.primary,
                        ),
                      ),
                    ],
                    if (bangumi.score > 0 || bangumi.badges.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          if (bangumi.score > 0)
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
                                '${bangumi.score.toStringAsFixed(1)} 分',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colors.onTertiaryContainer,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          for (final badge in bangumi.badges.take(2))
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: colors.secondaryContainer,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                badge,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colors.onSecondaryContainer,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BiliSearchUserTile extends StatelessWidget {
  const _BiliSearchUserTile({
    super.key,
    required this.user,
    required this.onTap,
  });

  final BiliUserSearchItem user;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      elevation: 0,
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              NetworkImgLayer(
                src: user.face,
                width: 48,
                height: 48,
                type: 'avatar',
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            user.uname,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (user.level > 0) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: colors.secondaryContainer,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              'LV${user.level}',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.onSecondaryContainer,
                                fontSize: 10,
                              ),
                            ),
                          ),
                        ],
                        if (user.isLive) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: colors.error,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              '直播中',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.onError,
                                fontSize: 10,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '粉丝 ${formatBiliCount(user.fans)} · 视频 ${user.videos}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    if (user.usign.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        user.usign,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BiliSearchLiveTile extends StatelessWidget {
  const _BiliSearchLiveTile({
    super.key,
    required this.room,
    required this.onTap,
  });

  final BiliLiveRoom room;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      elevation: 0,
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 140,
                height: 86,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    NetworkImgLayer(
                      src: room.cover,
                      width: 140,
                      height: 86,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    if (room.isLive)
                      Positioned(
                        top: 4,
                        left: 4,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: colors.error,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            '直播中',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colors.onError,
                              fontSize: 10,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: SizedBox(
                  height: 86,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        room.title.isNotEmpty
                            ? room.title
                            : '直播间 ${room.roomId}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          height: 1.25,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        room.uname.isNotEmpty ? room.uname : '主播',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        [
                          if (room.areaName.isNotEmpty) room.areaName,
                          '人气 ${formatBiliCount(room.online)}',
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
