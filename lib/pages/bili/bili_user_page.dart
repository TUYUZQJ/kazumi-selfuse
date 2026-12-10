// B 站用户个人空间页：顶部 UP 主资料卡 + 「投稿 / 动态」双 Tab。

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/widget/network_failure_state.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/pages/bili/bili_playback_adapter.dart';
import 'package:kazumi/pages/bili/bili_video_page.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_dynamic_card.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_formatters.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_user_dynamic_list.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_video_card.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_user.dart';
import 'package:kazumi/services/bili/bili_user_dynamic.dart';
import 'package:kazumi/services/bili/bili_video.dart';
import 'package:skeletonizer/skeletonizer.dart';

/// B 站用户空间页路由参数。
class BiliUserRouteArgs {
  const BiliUserRouteArgs({
    required this.mid,
    this.initialName = '',
    this.initialFace = '',
    this.initialTabIndex = 0,
  });

  final int mid;
  final String initialName;
  final String initialFace;

  /// 初始选中的 Tab 索引：0 = 投稿，1 = 动态。
  final int initialTabIndex;
}

/// B 站用户个人空间页（支持游客态风控兜底、投稿分页与动态 Tab 扩展点）。
class BiliUserPage extends StatefulWidget {
  const BiliUserPage({
    super.key,
    required this.args,
    this.authService,
    this.userService,
    this.userDynamicService,
    this.videoService,
    this.dynamicsTabBuilder,
    this.onOpenVideo,
    this.onOpenUser,
    this.onOpenLogin,
  });

  final BiliUserRouteArgs args;
  final BiliAuthService? authService;
  final BiliUserService? userService;
  final BiliUserDynamicService? userDynamicService;
  final BiliVideoService? videoService;

  /// 「动态」标签页构建器；未提供时默认渲染 [BiliUserDynamicList]。
  final Widget Function(BuildContext context, int mid)? dynamicsTabBuilder;

  final ValueChanged<BiliVideoSummary>? onOpenVideo;
  final BiliDynamicAuthorTapCallback? onOpenUser;
  final VoidCallback? onOpenLogin;

  @override
  State<BiliUserPage> createState() => _BiliUserPageState();
}

class _BiliUserPageState extends State<BiliUserPage>
    with SingleTickerProviderStateMixin {
  static const int _pageSize = 20;

  late final BiliAuthService _authService;
  late final BiliUserService _userService;
  late final BiliUserDynamicService _userDynamicService;
  BiliVideoService? _videoService;
  late final TabController _tabController;
  final ScrollController _videosScrollController = ScrollController();

  bool _ownsAuthService = false;
  bool _lastLoggedIn = false;
  int _dynamicsRefreshSignal = 0;

  CancelToken? _profileCancelToken;
  CancelToken? _videosCancelToken;

  BiliUserProfile? _profile;
  bool _loadingProfile = true;
  NetworkFailure? _profileError;

  final List<BiliVideoSummary> _videos = <BiliVideoSummary>[];
  final Set<String> _videoKeys = <String>{};
  int _videoPage = 0;
  int? _videoTotalCount;
  bool _hasMoreVideos = false;
  bool _loadingVideos = true;
  bool _loadingMoreVideos = false;
  bool _hasLoadedVideosOnce = false;
  NetworkFailure? _videosError;
  NetworkFailure? _loadMoreVideosError;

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
    _tabController = TabController(
      length: 2,
      vsync: this,
      initialIndex: widget.args.initialTabIndex.clamp(0, 1),
    );
    final injectedAuth = widget.authService ?? _tryInject<BiliAuthService>();
    if (injectedAuth != null) {
      _authService = injectedAuth;
    } else {
      _authService = BiliAuthService();
      _ownsAuthService = true;
    }
    _userService = widget.userService ??
        _tryInject<BiliUserService>() ??
        BiliUserService(_authService.client);
    _userDynamicService = widget.userDynamicService ??
        _tryInject<BiliUserDynamicService>() ??
        BiliUserDynamicService(_authService.client);
    _videoService = widget.videoService ?? _tryInject<BiliVideoService>();

    _lastLoggedIn = _authService.isLoggedIn;
    _authService.addListener(_onAuthChanged);
    _videosScrollController.addListener(_onVideosScroll);

    unawaited(_loadProfile());
    unawaited(_loadVideos(refresh: true));
  }

  @override
  void didUpdateWidget(covariant BiliUserPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.args.mid != widget.args.mid) {
      _cancelInFlight();
      setState(() {
        _profile = null;
        _loadingProfile = true;
        _profileError = null;
        _videos.clear();
        _videoKeys.clear();
        _videoPage = 0;
        _videoTotalCount = null;
        _hasMoreVideos = false;
        _loadingVideos = true;
        _loadingMoreVideos = false;
        _hasLoadedVideosOnce = false;
        _videosError = null;
        _loadMoreVideosError = null;
      });
      unawaited(_refreshAll());
    }
  }

  @override
  void dispose() {
    _authService.removeListener(_onAuthChanged);
    _videosScrollController.removeListener(_onVideosScroll);
    _cancelInFlight();
    _tabController.dispose();
    _videosScrollController.dispose();
    if (_ownsAuthService) {
      _authService.dispose();
    }
    super.dispose();
  }

  void _onAuthChanged() {
    if (!mounted) return;
    final nowLoggedIn = _authService.isLoggedIn;
    final loginRecovered = nowLoggedIn && !_lastLoggedIn;
    _lastLoggedIn = nowLoggedIn;
    if (loginRecovered && (_profile == null || _profile!.isPartial)) {
      unawaited(_refreshAll());
      return;
    }
    setState(() {});
  }

  void _cancelInFlight() {
    if (_profileCancelToken != null && !_profileCancelToken!.isCancelled) {
      _profileCancelToken!.cancel('disposed');
    }
    if (_videosCancelToken != null && !_videosCancelToken!.isCancelled) {
      _videosCancelToken!.cancel('disposed');
    }
  }

  String get _displayName {
    final profileName = _profile?.name.trim() ?? '';
    if (profileName.isNotEmpty) {
      return profileName;
    }
    final initialName = widget.args.initialName.trim();
    if (initialName.isNotEmpty) {
      return initialName;
    }
    return 'UID ${widget.args.mid}';
  }

  String get _effectiveFace {
    final profileFace = _profile?.face.trim() ?? '';
    if (profileFace.isNotEmpty) {
      return profileFace;
    }
    return normalizeBiliImageUrl(widget.args.initialFace);
  }

  Future<void> _refreshAll() {
    setState(() {
      _dynamicsRefreshSignal++;
    });
    return Future.wait<void>([
      _loadProfile(),
      _loadVideos(refresh: true),
    ]);
  }

  Future<void> _loadProfile() async {
    if (_profileCancelToken != null && !_profileCancelToken!.isCancelled) {
      _profileCancelToken!.cancel('superseded');
    }
    final token = CancelToken();
    _profileCancelToken = token;

    setState(() {
      _loadingProfile = true;
      _profileError = null;
    });

    try {
      final profile = await _userService.fetchUserInfo(
        mid: widget.args.mid,
        fallbackName: widget.args.initialName,
        fallbackFace: widget.args.initialFace,
        cancelToken: token,
      );
      if (!mounted || token.isCancelled) return;
      setState(() {
        _profile = profile;
        _loadingProfile = false;
        _profileError = null;
      });
    } catch (e) {
      if (!mounted || token.isCancelled) return;
      final failure = biliErrorToNetworkFailure(e);
      if (failure.kind == NetworkFailureKind.cancelled) return;
      setState(() {
        _loadingProfile = false;
        _profileError = failure;
      });
    }
  }

  Future<void> _loadVideos({required bool refresh}) async {
    if (!refresh) {
      if (_loadingVideos || _loadingMoreVideos || !_hasMoreVideos) {
        return;
      }
    }

    if (refresh &&
        _videosCancelToken != null &&
        !_videosCancelToken!.isCancelled) {
      _videosCancelToken!.cancel('superseded');
    }
    final token = CancelToken();
    _videosCancelToken = token;

    final targetPage = refresh ? 1 : _videoPage + 1;
    setState(() {
      if (refresh) {
        _loadingVideos = true;
        _loadingMoreVideos = false;
        _videosError = null;
        _loadMoreVideosError = null;
      } else {
        _loadingMoreVideos = true;
        _loadMoreVideosError = null;
      }
    });

    try {
      final page = await _userService.fetchUserVideos(
        mid: widget.args.mid,
        page: targetPage,
        pageSize: _pageSize,
        fallbackOwnerFace: _effectiveFace,
        cancelToken: token,
      );
      if (!mounted || token.isCancelled) return;
      setState(() {
        if (refresh) {
          _videos.clear();
          _videoKeys.clear();
        }
        for (final item in page.items) {
          final key = _videoDedupKey(item);
          if (_videoKeys.add(key)) {
            _videos.add(item);
          }
        }
        _videoPage = page.page;
        _videoTotalCount = page.totalCount;
        _hasMoreVideos = page.hasMore;
        _hasLoadedVideosOnce = true;
        _loadingVideos = false;
        _loadingMoreVideos = false;
        _videosError = null;
        _loadMoreVideosError = null;
      });
    } catch (e) {
      if (!mounted || token.isCancelled) return;
      final failure = biliErrorToNetworkFailure(e);
      if (failure.kind == NetworkFailureKind.cancelled) return;
      setState(() {
        if (refresh) {
          _loadingVideos = false;
          if (_videos.isEmpty) {
            _videosError = failure;
          } else {
            _loadMoreVideosError = failure;
          }
        } else {
          _loadingMoreVideos = false;
          _loadMoreVideosError = failure;
        }
      });
    }
  }

  void _onVideosScroll() {
    if (!_videosScrollController.hasClients) return;
    if (_loadingVideos ||
        _loadingMoreVideos ||
        !_hasMoreVideos ||
        _loadMoreVideosError != null) {
      return;
    }
    if (_videosScrollController.position.extentAfter <= 240) {
      unawaited(_loadVideos(refresh: false));
    }
  }

  static String _videoDedupKey(BiliVideoSummary video) {
    final bvid = video.bvid.trim();
    if (bvid.isNotEmpty) {
      return 'bv:$bvid';
    }
    if (video.aid > 0) {
      return 'av:${video.aid}';
    }
    return 'title:${video.title}:${video.pubdate}';
  }

  void _openVideo(BiliVideoSummary video) {
    if (widget.onOpenVideo != null) {
      widget.onOpenVideo!(video);
      return;
    }
    final trace = BiliPlaybackStartupTrace(
      videoKey:
          '${video.bvid.isNotEmpty ? video.bvid : 'av${video.aid}'}:${video.cid}',
    );
    final videoService = _videoService;
    if (videoService != null) {
      unawaited(videoService.prefetchVideoSummary(video));
    }
    context.pushNamed(
      '/bili/video',
      arguments: BiliVideoRouteArgs.fromSummary(video, startupTrace: trace),
    );
  }

  void _openLogin() {
    if (widget.onOpenLogin != null) {
      widget.onOpenLogin!();
      return;
    }
    context.pushNamed('/bili/login');
  }

  void _openUser(int mid, String name, String avatar) {
    if (mid <= 0 || mid == widget.args.mid) return;
    if (widget.onOpenUser != null) {
      widget.onOpenUser!(mid, name, avatar);
      return;
    }
    context.pushNamed(
      '/bili/user',
      arguments: BiliUserRouteArgs(
        mid: mid,
        initialName: name,
        initialFace: avatar,
      ),
    );
  }

  bool _shouldSuggestLogin(NetworkFailure failure) {
    return !_authService.isLoggedIn &&
        (failure.kind == NetworkFailureKind.rateLimited ||
            failure.kind == NetworkFailureKind.forbidden ||
            failure.kind == NetworkFailureKind.unauthorized);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final videosTabLabel =
        _videoTotalCount != null ? '投稿 ${_videoTotalCount!}' : '投稿';

    return Scaffold(
      appBar: AppBar(
        title: Text(
          _displayName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            key: const ValueKey<String>('bili_user_refresh_button'),
            tooltip: '刷新',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => unawaited(_refreshAll()),
          ),
        ],
      ),
      body: Column(
        children: [
          _buildProfileHeader(context),
          Material(
            color: colors.surface,
            child: TabBar(
              controller: _tabController,
              tabs: [
                Tab(
                  key: const ValueKey<String>('bili_user_tab_videos'),
                  text: videosTabLabel,
                ),
                const Tab(
                  key: ValueKey<String>('bili_user_tab_dynamics'),
                  text: '动态',
                ),
              ],
            ),
          ),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _buildVideosTab(context),
                _buildDynamicsTab(context),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProfileHeader(BuildContext context) {
    final profile = _profile;
    if (profile != null) {
      return _buildLoadedProfileHeader(context, profile);
    }
    if (_loadingProfile) {
      return _buildLoadingProfileHeader(context);
    }
    if (_profileError != null) {
      return ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 240),
        child: NetworkFailureView(
          key: const ValueKey<String>('bili_user_profile_error'),
          failure: _profileError!,
          scope: NetworkFailureScope.bili,
          compact: true,
          onRetry: () {
            if (_videosError != null && _videos.isEmpty) {
              unawaited(_refreshAll());
            } else {
              unawaited(_loadProfile());
            }
          },
          actions: [
            if (_shouldSuggestLogin(_profileError!))
              StateActionButton.tonal(
                onPressed: _openLogin,
                text: '扫码登录',
                icon: Icons.qr_code_scanner_rounded,
              ),
          ],
        ),
      );
    }
    return const SizedBox.shrink();
  }

  Widget _buildLoadingProfileHeader(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final initialName = widget.args.initialName.trim();
    final initialFace = normalizeBiliImageUrl(widget.args.initialFace);

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Card(
        margin: EdgeInsets.zero,
        elevation: 0,
        color: colors.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: colors.outlineVariant.withValues(alpha: 0.45),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: initialName.isNotEmpty
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    NetworkImgLayer(
                      src: initialFace,
                      width: 64,
                      height: 64,
                      type: 'avatar',
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            initialName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 8),
                          const Skeletonizer.zone(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Bone.text(words: 5),
                                SizedBox(height: 8),
                                Bone.text(words: 3),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                )
              : const Skeletonizer.zone(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Bone.circle(size: 64),
                      SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Bone.text(words: 2),
                            SizedBox(height: 8),
                            Bone.text(words: 5),
                            SizedBox(height: 8),
                            Bone.text(words: 3),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }

  Widget _buildLoadedProfileHeader(
    BuildContext context,
    BiliUserProfile profile,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final signText =
        profile.sign.trim().isNotEmpty ? profile.sign.trim() : '这个人很懒，什么都没有写';
    final followerText =
        profile.follower != null ? formatBiliCount(profile.follower!) : '--';
    final followingText =
        profile.following != null ? formatBiliCount(profile.following!) : '--';

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Card(
            margin: EdgeInsets.zero,
            elevation: 0,
            color: colors.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(
                color: colors.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      NetworkImgLayer(
                        src: profile.face,
                        width: 64,
                        height: 64,
                        type: 'avatar',
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  profile.name.isNotEmpty
                                      ? profile.name
                                      : 'UID ${profile.mid}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                if (!profile.isPartial || profile.level > 0)
                                  _ProfileTag(
                                    label: 'LV${profile.level}',
                                    backgroundColor:
                                        colors.secondaryContainer,
                                    foregroundColor:
                                        colors.onSecondaryContainer,
                                  ),
                                if (profile.isVip)
                                  _ProfileTag(
                                    label: profile.vipLabel.isNotEmpty
                                        ? profile.vipLabel
                                        : '大会员',
                                    backgroundColor: colors.primaryContainer,
                                    foregroundColor: colors.onPrimaryContainer,
                                  ),
                              ],
                            ),
                            if (profile.officialTitle.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Row(
                                children: [
                                  Icon(
                                    Icons.verified_rounded,
                                    size: 14,
                                    color: colors.primary,
                                  ),
                                  const SizedBox(width: 4),
                                  Expanded(
                                    child: Text(
                                      profile.officialTitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            color: colors.primary,
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                            const SizedBox(height: 6),
                            Text(
                              signText,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onSurfaceVariant,
                                height: 1.35,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 18,
                    runSpacing: 6,
                    children: [
                      _ProfileStatItem(label: '粉丝', value: followerText),
                      _ProfileStatItem(label: '关注', value: followingText),
                      if (_videoTotalCount != null)
                        _ProfileStatItem(
                          label: '投稿',
                          value: formatBiliCount(_videoTotalCount!),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (profile.isPartial && !_authService.isLoggedIn) ...[
            const SizedBox(height: 8),
            Material(
              key: const ValueKey<String>('bili_user_guest_banner'),
              color: colors.secondaryContainer.withValues(alpha: 0.65),
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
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
                        '未登录，部分个人资料已省略',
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
          ],
        ],
      ),
    );
  }

  Widget _buildVideosTab(BuildContext context) {
    if ((_loadingVideos || !_hasLoadedVideosOnce) &&
        _videos.isEmpty &&
        _videosError == null) {
      return const BiliListSkeleton(
        key: ValueKey<String>('bili_user_videos_skeleton'),
      );
    }

    if (_videosError != null && _videos.isEmpty) {
      return NetworkFailureView(
        key: const ValueKey<String>('bili_user_videos_error'),
        failure: _videosError!,
        scope: NetworkFailureScope.bili,
        compact: true,
        onRetry: () {
          if (_profileError != null && _profile == null) {
            unawaited(_refreshAll());
          } else {
            unawaited(_loadVideos(refresh: true));
          }
        },
        actions: [
          if (_shouldSuggestLogin(_videosError!))
            StateActionButton.tonal(
              onPressed: _openLogin,
              text: '扫码登录',
              icon: Icons.qr_code_scanner_rounded,
            ),
        ],
      );
    }

    if (_hasLoadedVideosOnce && _videos.isEmpty) {
      return NetworkEmptyState(
        key: const ValueKey<String>('bili_user_videos_empty'),
        icon: Icons.video_library_outlined,
        title: '暂无投稿视频',
        hint: '该 UP 主暂时还没有公开投稿视频。',
        actions: [
          StateActionButton(
            onPressed: () => unawaited(_loadVideos(refresh: true)),
            text: '刷新',
            icon: Icons.refresh_rounded,
          ),
        ],
      );
    }

    return RefreshIndicator(
      onRefresh: () => _loadVideos(refresh: true),
      child: ListView.builder(
        key: const ValueKey<String>('bili_user_videos_list'),
        controller: _videosScrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
        itemCount: _videos.length + 1,
        itemBuilder: (context, index) {
          if (index >= _videos.length) {
            return _buildVideosFooter(context);
          }
          final video = _videos[index];
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _BiliUserVideoTile(
              key: ValueKey<String>(
                'bili_user_video_${video.bvid.isNotEmpty ? video.bvid : video.aid}_$index',
              ),
              video: video,
              onTap: () => _openVideo(video),
            ),
          );
        },
      ),
    );
  }

  Widget _buildVideosFooter(BuildContext context) {
    if (_loadingMoreVideos) {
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
    if (_loadMoreVideosError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: NetworkFailureBanner(
          key: const ValueKey<String>('bili_user_videos_load_more_error'),
          failure: _loadMoreVideosError!,
          scope: NetworkFailureScope.bili,
          onRetry: () => unawaited(_loadVideos(refresh: false)),
        ),
      );
    }
    if (_hasMoreVideos) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Center(
          child: TextButton(
            key: const ValueKey<String>('bili_user_videos_load_more'),
            onPressed: () => unawaited(_loadVideos(refresh: false)),
            child: const Text('加载更多'),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Center(
        child: Text(
          '已经到底了',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Widget _buildDynamicsTab(BuildContext context) {
    if (widget.dynamicsTabBuilder != null) {
      return widget.dynamicsTabBuilder!(context, widget.args.mid);
    }
    return BiliUserDynamicList(
      key: ValueKey<String>('bili_user_dynamic_tab_${widget.args.mid}'),
      hostMid: widget.args.mid,
      dynamicService: _userDynamicService,
      isLoggedIn: _authService.isLoggedIn,
      refreshSignal: _dynamicsRefreshSignal,
      onOpenLogin: _openLogin,
      onOpenVideo: _openVideo,
      onOpenUser: _openUser,
    );
  }
}

class _ProfileTag extends StatelessWidget {
  const _ProfileTag({
    required this.label,
    required this.backgroundColor,
    required this.foregroundColor,
  });

  final String label;
  final Color backgroundColor;
  final Color foregroundColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: foregroundColor,
          fontWeight: FontWeight.w700,
          fontSize: 10,
        ),
      ),
    );
  }
}

class _ProfileStatItem extends StatelessWidget {
  const _ProfileStatItem({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(
          value,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _BiliUserVideoTile extends StatelessWidget {
  const _BiliUserVideoTile({
    super.key,
    required this.video,
    required this.onTap,
  });

  final BiliVideoSummary video;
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
                width: 144,
                child: AspectRatio(
                  aspectRatio: 16 / 10,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      NetworkImgLayer(
                        src: video.cover,
                        width: 144,
                        height: 90,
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
              ),
              const SizedBox(width: 10),
              Expanded(
                child: SizedBox(
                  height: 90,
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
                      Row(
                        children: [
                          Icon(
                            Icons.play_circle_outline_rounded,
                            size: 13,
                            color: colors.onSurfaceVariant,
                          ),
                          const SizedBox(width: 3),
                          Flexible(
                            child: Text(
                              formatBiliCount(video.stat.view),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Icon(
                            Icons.subtitles_outlined,
                            size: 13,
                            color: colors.onSurfaceVariant,
                          ),
                          const SizedBox(width: 3),
                          Flexible(
                            child: Text(
                              formatBiliCount(video.stat.danmaku),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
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
