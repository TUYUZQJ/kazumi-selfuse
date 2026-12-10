// B 站首页（批次 3A：推荐流 / 热门 / 直播分区、搜索入口、登录轻提示与 B 站设置入口）。
//
// 布局与分区交互参考 guozhigq/pilipala（GPL-3.0）与 Kazumi 现有设计体系。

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
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_live.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_search.dart';
import 'package:kazumi/services/bili/bili_video.dart';
import 'package:kazumi/services/storage/feature_flags.dart';
import 'package:kazumi/services/storage/storage.dart';

/// B 站首页分区枚举。
enum BiliHomeSection {
  recommend('推荐'),
  popular('热门'),
  live('直播');

  const BiliHomeSection(this.label);
  final String label;
}

class _BiliFeedState<T> {
  final List<T> items = <T>[];
  int page = 0;
  bool isLoading = false;
  bool isLoadingMore = false;
  bool hasLoadedOnce = false;
  bool hasMore = true;
  NetworkFailure? error;
  NetworkFailure? loadMoreError;
}

/// B 站首页：支持推荐 / 热门 / 直播分区切换、懒加载网格、下拉刷新、触底加载更多与登录入口。
class BiliHomePage extends StatefulWidget {
  const BiliHomePage({
    super.key,
    this.authService,
    this.searchService,
    this.liveService,
    this.videoService,
    this.showLiveEntry,
    this.autoLoad = true,
    this.autoValidateSession = true,
    this.onOpenSearch,
    this.onOpenLogin,
    this.onOpenSettings,
    this.onVideoTap,
    this.onOwnerTap,
    this.onLiveRoomTap,
  });

  final BiliAuthService? authService;
  final BiliSearchService? searchService;
  final BiliLiveService? liveService;
  final BiliVideoService? videoService;

  /// 测试可显式覆写是否展示「直播」入口；为 null 时读取 [SettingsKeys.biliShowLiveEntry]。
  final bool? showLiveEntry;
  final bool autoLoad;
  final bool autoValidateSession;
  final VoidCallback? onOpenSearch;
  final VoidCallback? onOpenLogin;
  final VoidCallback? onOpenSettings;
  final ValueChanged<BiliVideoSummary>? onVideoTap;
  final ValueChanged<BiliOwner>? onOwnerTap;
  final ValueChanged<BiliLiveRoom>? onLiveRoomTap;

  @override
  State<BiliHomePage> createState() => _BiliHomePageState();
}

class _BiliHomePageState extends State<BiliHomePage> {
  late final BiliAuthService _authService;
  late final BiliSearchService _searchService;
  late final BiliLiveService _liveService;
  BiliVideoService? _videoService;
  bool _ownsAuthService = false;

  final _recommendState = _BiliFeedState<BiliVideoSummary>();
  final _popularState = _BiliFeedState<BiliVideoSummary>();
  final _liveState = _BiliFeedState<BiliLiveRoom>();

  final Map<BiliHomeSection, ScrollController> _scrollControllers =
      <BiliHomeSection, ScrollController>{
    BiliHomeSection.recommend: ScrollController(),
    BiliHomeSection.popular: ScrollController(),
    BiliHomeSection.live: ScrollController(),
  };

  final Map<BiliHomeSection, CancelToken> _cancelTokens =
      <BiliHomeSection, CancelToken>{};

  BiliHomeSection _activeSection = BiliHomeSection.recommend;
  bool _didValidateSession = false;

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
    _liveService = widget.liveService ??
        _tryInject<BiliLiveService>() ??
        BiliLiveService(_authService.client);
    _videoService = widget.videoService ?? _tryInject<BiliVideoService>();

    _authService.addListener(_onAuthChanged);
    for (final entry in _scrollControllers.entries) {
      entry.value.addListener(() => _onScroll(entry.key));
    }

    if (widget.autoValidateSession && _authService.isLoggedIn) {
      _didValidateSession = true;
      unawaited(_authService.validateSessionOnStartup());
    }
    if (widget.autoLoad) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_loadSection(_activeSection, refresh: true));
        }
      });
    }
  }

  @override
  void dispose() {
    _authService.removeListener(_onAuthChanged);
    for (final token in _cancelTokens.values) {
      if (!token.isCancelled) {
        token.cancel('disposed');
      }
    }
    for (final controller in _scrollControllers.values) {
      controller.dispose();
    }
    if (_ownsAuthService) {
      _authService.dispose();
    }
    super.dispose();
  }

  void _onAuthChanged() {
    if (!mounted) return;
    if (widget.autoValidateSession &&
        !_didValidateSession &&
        _authService.isLoggedIn) {
      _didValidateSession = true;
      unawaited(_authService.validateSessionOnStartup());
    }
    setState(() {});
  }

  void _onScroll(BiliHomeSection section) {
    if (section != _activeSection) return;
    final controller = _scrollControllers[section];
    if (controller == null || !controller.hasClients) return;
    if (controller.position.extentAfter <= 240) {
      unawaited(_loadMore(section));
    }
  }

  void _selectSection(BiliHomeSection section) {
    if (_activeSection == section) return;
    setState(() {
      _activeSection = section;
    });
    final state = _stateFor(section);
    if (!state.hasLoadedOnce && !state.isLoading) {
      unawaited(_loadSection(section, refresh: true));
    }
  }

  _BiliFeedState<dynamic> _stateFor(BiliHomeSection section) {
    return switch (section) {
      BiliHomeSection.recommend => _recommendState,
      BiliHomeSection.popular => _popularState,
      BiliHomeSection.live => _liveState,
    };
  }

  CancelToken _nextCancelToken(BiliHomeSection section) {
    final prev = _cancelTokens[section];
    if (prev != null && !prev.isCancelled) {
      prev.cancel('superseded');
    }
    final token = CancelToken();
    _cancelTokens[section] = token;
    return token;
  }

  Future<void> _loadSection(
    BiliHomeSection section, {
    required bool refresh,
  }) async {
    final state = _stateFor(section);
    if (refresh && state.isLoading) {
      return;
    }
    if (!refresh && (state.isLoading || state.isLoadingMore || !state.hasMore)) {
      return;
    }

    final nextPage = refresh ? 1 : state.page + 1;
    final token = refresh ? _nextCancelToken(section) : CancelToken();
    if (!refresh) {
      _cancelTokens[section] = token;
    }

    setState(() {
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
      switch (section) {
        case BiliHomeSection.recommend:
          final fetched = await _searchService.fetchRecommendFeed(
            page: nextPage,
            pageSize: 12,
            cancelToken: token,
          );
          if (!mounted || token.isCancelled) return;
          _applyVideoPage(_recommendState, fetched, nextPage, refresh);
        case BiliHomeSection.popular:
          final fetched = await _searchService.fetchPopularVideos(
            page: nextPage,
            pageSize: 20,
            cancelToken: token,
          );
          if (!mounted || token.isCancelled) return;
          _applyVideoPage(_popularState, fetched, nextPage, refresh);
        case BiliHomeSection.live:
          final fetched = await _liveService.fetchLiveRooms(
            page: nextPage,
            pageSize: 20,
            cancelToken: token,
          );
          if (!mounted || token.isCancelled) return;
          _applyLivePage(_liveState, fetched, nextPage, refresh);
      }
    } catch (e) {
      if (!mounted || token.isCancelled) return;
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

  void _applyVideoPage(
    _BiliFeedState<BiliVideoSummary> state,
    List<BiliVideoSummary> fetched,
    int page,
    bool refresh,
  ) {
    setState(() {
      state.isLoading = false;
      state.isLoadingMore = false;
      state.hasLoadedOnce = true;
      state.error = null;
      state.loadMoreError = null;
      if (refresh) {
        state.items
          ..clear()
          ..addAll(fetched);
        state.page = page;
        state.hasMore = fetched.isNotEmpty;
      } else {
        final existingKeys = state.items
            .map((e) => e.bvid.isNotEmpty ? e.bvid : 'aid:${e.aid}')
            .toSet();
        var added = 0;
        for (final item in fetched) {
          final key = item.bvid.isNotEmpty ? item.bvid : 'aid:${item.aid}';
          if (existingKeys.add(key)) {
            state.items.add(item);
            added++;
          }
        }
        state.page = page;
        state.hasMore = fetched.isNotEmpty && added > 0;
      }
    });
  }

  void _applyLivePage(
    _BiliFeedState<BiliLiveRoom> state,
    List<BiliLiveRoom> fetched,
    int page,
    bool refresh,
  ) {
    setState(() {
      state.isLoading = false;
      state.isLoadingMore = false;
      state.hasLoadedOnce = true;
      state.error = null;
      state.loadMoreError = null;
      if (refresh) {
        state.items
          ..clear()
          ..addAll(fetched);
        state.page = page;
        state.hasMore = fetched.isNotEmpty;
      } else {
        final existingIds = state.items.map((e) => e.roomId).toSet();
        var added = 0;
        for (final room in fetched) {
          if (existingIds.add(room.roomId)) {
            state.items.add(room);
            added++;
          }
        }
        state.page = page;
        state.hasMore = fetched.isNotEmpty && added > 0;
      }
    });
  }

  Future<void> _loadMore(BiliHomeSection section) async {
    await _loadSection(section, refresh: false);
  }

  void _openSearch() {
    if (widget.onOpenSearch != null) {
      widget.onOpenSearch!();
      return;
    }
    context.pushNamed('/bili/search');
  }

  void _openLogin() {
    if (widget.onOpenLogin != null) {
      widget.onOpenLogin!();
      return;
    }
    context.pushNamed('/bili/login');
  }

  void _openSettings() {
    if (widget.onOpenSettings != null) {
      widget.onOpenSettings!();
      return;
    }
    context.pushNamed('/settings/bili');
  }

  void _handleVideoTap(BiliVideoSummary video) {
    // 卡片点击即刻并行预取 playurl，减少进入播放页后的串行等待。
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

  void _handleOwnerTap(BiliOwner owner) {
    if (owner.mid <= 0) return;
    if (widget.onOwnerTap != null) {
      widget.onOwnerTap!(owner);
      return;
    }
    context.pushNamed(
      '/bili/user',
      arguments: BiliUserRouteArgs(
        mid: owner.mid,
        initialName: owner.name,
        initialFace: owner.face,
      ),
    );
  }

  int _resolveCrossAxisCount(double width) {
    if (width >= 1200) return 5;
    if (width >= 900) return 4;
    if (width >= 600) return 3;
    return 2;
  }

  Widget _buildBody({
    required bool capsuleStyle,
    required bool showLiveEntry,
  }) {
    final sections = <BiliHomeSection>[
      BiliHomeSection.recommend,
      BiliHomeSection.popular,
      if (showLiveEntry) BiliHomeSection.live,
    ];
    final effectiveSection = sections.contains(_activeSection)
        ? _activeSection
        : BiliHomeSection.recommend;
    if (effectiveSection != _activeSection) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _selectSection(BiliHomeSection.recommend);
        }
      });
    }

    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final bottomInset = capsuleStyle ? 88 + safeBottom : 16 + safeBottom;

    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildSessionHeader(context),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Wrap(
              alignment: WrapAlignment.spaceEvenly,
              children: [
                TextButton.icon(
                  onPressed: () => context.pushNamed('/bili/history'),
                  icon: const Icon(Icons.history_rounded),
                  label: const Text('历史'),
                ),
                TextButton.icon(
                  onPressed: () => context.pushNamed('/bili/toview'),
                  icon: const Icon(Icons.watch_later_outlined),
                  label: const Text('稍后再看'),
                ),
                TextButton.icon(
                  onPressed: () => context.pushNamed('/bili/dynamic'),
                  icon: const Icon(Icons.dynamic_feed_outlined),
                  label: const Text('动态'),
                ),
              ],
            ),
          ),
          _buildSectionBar(context, sections, effectiveSection),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final columns = _resolveCrossAxisCount(constraints.maxWidth);
                return _buildSectionContent(
                  section: effectiveSection,
                  columns: columns,
                  bottomInset: bottomInset,
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSessionHeader(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final notice = _authService.lastSessionNotice;

    if (notice != null && notice.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
        child: Material(
          key: const ValueKey<String>('bili_home_expired_banner'),
          color: colors.errorContainer,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  size: 18,
                  color: colors.onErrorContainer,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    notice,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onErrorContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _openLogin,
                  style: TextButton.styleFrom(
                    foregroundColor: colors.onErrorContainer,
                    visualDensity: VisualDensity.compact,
                  ),
                  child: const Text('去登录'),
                ),
                IconButton(
                  tooltip: '关闭提示',
                  visualDensity: VisualDensity.compact,
                  onPressed: _authService.clearSessionNotice,
                  icon: Icon(
                    Icons.close_rounded,
                    size: 16,
                    color: colors.onErrorContainer,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (!_authService.isLoggedIn) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
        child: Material(
          key: const ValueKey<String>('bili_home_login_prompt'),
          color: colors.secondaryContainer.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: _openLogin,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Icon(
                    Icons.qr_code_scanner_rounded,
                    size: 18,
                    color: colors.onSecondaryContainer,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '未登录 · 去登录',
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: colors.onSecondaryContainer,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          '游客模式可刷推荐与搜索（最高 480P），扫码登录解锁 1080P 与番剧',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onSecondaryContainer.withValues(
                              alpha: 0.85,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: colors.onSecondaryContainer,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final user = _authService.currentUser;
    if (user == null) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
      child: Material(
        key: const ValueKey<String>('bili_home_account_bar'),
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _openLogin,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              children: [
                NetworkImgLayer(
                  src: user.face,
                  width: 28,
                  height: 28,
                  type: 'avatar',
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    user.uname.isNotEmpty ? user.uname : 'B 站用户',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (user.isVip) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: colors.tertiaryContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      user.vipLabel.isNotEmpty ? user.vipLabel : '大会员',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onTertiaryContainer,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 4),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: colors.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSectionBar(
    BuildContext context,
    List<BiliHomeSection> sections,
    BiliHomeSection active,
  ) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 8),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          for (final section in sections)
            ChoiceChip(
              key: ValueKey<String>('bili_home_tab_${section.name}'),
              label: Text(section.label),
              selected: section == active,
              showCheckmark: false,
              selectedColor: colors.secondaryContainer,
              onSelected: (_) => _selectSection(section),
            ),
          TextButton.icon(
            key: const ValueKey<String>('bili_home_settings_chip'),
            onPressed: _openSettings,
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            ),
            icon: const Icon(Icons.tune_rounded, size: 16),
            label: const Text('B 站设置'),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionContent({
    required BiliHomeSection section,
    required int columns,
    required double bottomInset,
  }) {
    final state = _stateFor(section);
    final itemsEmpty = state.items.isEmpty;

    if (state.isLoading && itemsEmpty) {
      return BiliCardSkeletonGrid(
        key: ValueKey<String>('bili_home_skeleton_${section.name}'),
        crossAxisCount: columns,
        padding: EdgeInsets.fromLTRB(12, 0, 12, bottomInset),
      );
    }

    if (state.error != null && itemsEmpty) {
      return NetworkFailureView(
        key: ValueKey<String>('bili_home_error_${section.name}'),
        failure: state.error!,
        scope: NetworkFailureScope.bili,
        onRetry: () => _loadSection(section, refresh: true),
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

    if (state.hasLoadedOnce && itemsEmpty) {
      return NetworkEmptyState(
        key: ValueKey<String>('bili_home_empty_${section.name}'),
        icon: section == BiliHomeSection.live
            ? Icons.live_tv_outlined
            : Icons.ondemand_video_outlined,
        title: section == BiliHomeSection.live ? '暂无开播中的直播间' : '暂无视频内容',
        hint: '下拉或点击刷新重新获取最新内容。',
        actions: [
          StateActionButton(
            onPressed: () => _loadSection(section, refresh: true),
            text: '刷新',
            icon: Icons.refresh_rounded,
          ),
        ],
      );
    }

    final controller = _scrollControllers[section]!;
    final showBanner = state.error != null && !itemsEmpty;

    return RefreshIndicator(
      onRefresh: () => _loadSection(section, refresh: true),
      child: CustomScrollView(
        key: ValueKey<String>('bili_home_scroll_${section.name}'),
        controller: controller,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (showBanner)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              sliver: SliverToBoxAdapter(
                child: NetworkFailureBanner(
                  failure: state.error!,
                  scope: NetworkFailureScope.bili,
                  onRetry: () => _loadSection(section, refresh: true),
                ),
              ),
            ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 0.92,
              ),
              itemCount: state.items.length,
              itemBuilder: (context, index) {
                if (section == BiliHomeSection.live) {
                  final room = _liveState.items[index];
                  return BiliLiveRoomCard(
                    key: ValueKey<String>('bili_live_${room.roomId}_$index'),
                    room: room,
                    onTap: () => _handleLiveRoomTap(room),
                  );
                }
                final video = section == BiliHomeSection.recommend
                    ? _recommendState.items[index]
                    : _popularState.items[index];
                return BiliVideoCard(
                  key: ValueKey<String>(
                    'bili_video_${section.name}_${video.bvid}_$index',
                  ),
                  video: video,
                  onTap: () => _handleVideoTap(video),
                  onOwnerTap: video.owner.mid > 0
                      ? () => _handleOwnerTap(video.owner)
                      : null,
                );
              },
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(12, 12, 12, bottomInset),
            sliver: SliverToBoxAdapter(
              child: _buildFooter(context, section, state),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFooter(
    BuildContext context,
    BiliHomeSection section,
    _BiliFeedState<dynamic> state,
  ) {
    final textTheme = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;

    if (state.isLoadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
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
      return NetworkFailureBanner(
        failure: state.loadMoreError!,
        scope: NetworkFailureScope.bili,
        onRetry: () => _loadMore(section),
      );
    }

    if (!state.hasMore && state.items.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Center(
          child: Text(
            '已经到底了',
            style: textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    return const SizedBox(height: 16);
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final appBarActions = <Widget>[
      IconButton(
        key: const ValueKey<String>('bili_home_search_button'),
        tooltip: '搜索 B 站',
        icon: const Icon(Icons.search_rounded),
        onPressed: _openSearch,
      ),
      IconButton(
        key: const ValueKey<String>('bili_home_settings_button'),
        tooltip: 'B 站设置',
        icon: const Icon(Icons.settings_outlined),
        onPressed: _openSettings,
      ),
    ];

    Widget buildScaffold(bool capsuleStyle, bool showLiveEntry) {
      return Scaffold(
        appBar: capsuleStyle
            ? CapsuleAppBar(
                context,
                title: Text(
                  'B 站',
                  style: textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                actions: appBarActions,
              )
            : SysAppBar(
                needTopOffset: false,
                toolbarHeight: kToolbarHeight,
                title: Text(
                  'B 站',
                  style: textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                actions: appBarActions,
              ),
        body: _buildBody(
          capsuleStyle: capsuleStyle,
          showLiveEntry: showLiveEntry,
        ),
      );
    }

    return FeatureFlagBuilder(
      featureKey: SettingsKeys.featureCapsuleAppBar,
      builder: (context, capsuleStyle, _) {
        if (widget.showLiveEntry != null) {
          return buildScaffold(capsuleStyle, widget.showLiveEntry!);
        }
        return FeatureFlagBuilder(
          featureKey: SettingsKeys.biliShowLiveEntry,
          builder: (context, showLiveEntry, _) {
            return buildScaffold(capsuleStyle, showLiveEntry);
          },
        );
      },
    );
  }
}
