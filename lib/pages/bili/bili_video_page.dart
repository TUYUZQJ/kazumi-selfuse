// B 站视频详情页：内嵌 DASH 播放器、封面/标题/UP主/简介、分P列表、相关推荐（懒加载）与评论区。
//
// 布局与交互参考 guozhigq/pilipala（GPL-3.0）及 Kazumi 现有设计体系。

import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/widget/network_failure_state.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/pages/bili/bili_playback_adapter.dart';
import 'package:kazumi/pages/bili/bili_player_page.dart';
import 'package:kazumi/pages/bili/bili_user_page.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_comment_list.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_formatters.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_fullscreen_controller.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_toview_button.dart';
import 'package:kazumi/pages/player/controller/player_danmaku_controller.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_comment.dart';
import 'package:kazumi/services/bili/bili_danmaku.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_progress_reporter.dart';
import 'package:kazumi/services/bili/bili_toview_store.dart';
import 'package:kazumi/services/bili/bili_video.dart';
import 'package:skeletonizer/skeletonizer.dart';

/// 视频详情页路由参数（兼容普通稿件与番剧剧集）。
class BiliVideoRouteArgs {
  const BiliVideoRouteArgs({
    this.bvid = '',
    this.aid = 0,
    this.cid = 0,
    this.seasonId,
    this.epId,
    this.title = '',
    this.cover = '',
    this.initialPosition = Duration.zero,
    this.startupTrace,
  });

  factory BiliVideoRouteArgs.fromSummary(
    BiliVideoSummary summary, {
    Duration initialPosition = Duration.zero,
    BiliPlaybackStartupTrace? startupTrace,
  }) {
    return BiliVideoRouteArgs(
      bvid: summary.bvid,
      aid: summary.aid,
      cid: summary.cid,
      title: summary.title,
      cover: summary.cover,
      initialPosition: initialPosition,
      startupTrace: startupTrace,
    );
  }

  factory BiliVideoRouteArgs.fromBangumi(
    BiliBangumiSummary bangumi, {
    BiliPlaybackStartupTrace? startupTrace,
  }) {
    return BiliVideoRouteArgs(
      seasonId: bangumi.seasonId,
      title: bangumi.title,
      cover: bangumi.cover,
      startupTrace: startupTrace,
    );
  }

  final String bvid;
  final int aid;
  final int cid;
  final int? seasonId;
  final int? epId;
  final String title;
  final String cover;
  final Duration initialPosition;
  final BiliPlaybackStartupTrace? startupTrace;

  bool get isBangumiMode => (seasonId ?? 0) > 0;
}

/// B 站视频详情页：顶部 16:9 播放器（支持切换独立全屏页）+ 底部「简介 / 评论」双 Tab。
class BiliVideoDetailPage extends StatefulWidget {
  const BiliVideoDetailPage({
    super.key,
    required this.args,
    this.authService,
    this.toview,
    this.videoService,
    this.commentService,
    this.danmakuService,
    this.danmakuController,
    this.progressReporter,
    this.backendFactory,
    this.fullscreenController,
    this.autoPlay = true,
    this.onOpenVideo,
    this.onOpenUser,
    this.onOpenLogin,
    this.onOpenFullscreen,
  });

  final BiliVideoRouteArgs args;
  final BiliAuthService? authService;
  final BiliToviewStore? toview;
  final BiliVideoService? videoService;
  final BiliCommentService? commentService;
  final BiliDanmakuService? danmakuService;
  final PlayerDanmakuController? danmakuController;
  final BiliProgressReporter? progressReporter;
  final BiliMediaPlayerBackend Function()? backendFactory;
  final BiliFullscreenController? fullscreenController;
  final bool autoPlay;
  final ValueChanged<BiliVideoSummary>? onOpenVideo;
  final void Function(int mid, String name, String face)? onOpenUser;
  final VoidCallback? onOpenLogin;
  final ValueChanged<BiliPlayerRouteArgs>? onOpenFullscreen;

  @override
  State<BiliVideoDetailPage> createState() => _BiliVideoDetailPageState();
}

class _BiliVideoDetailPageState extends State<BiliVideoDetailPage>
    with TickerProviderStateMixin {
  late final BiliAuthService _authService;
  late final BiliVideoService _videoService;
  late final BiliCommentService _commentService;
  late final BiliDanmakuService _danmakuService;
  late final TabController _tabController;
  late final AnimationController _fullscreenTransitionController;
  bool _ownsAuthService = false;

  final GlobalKey<BiliPlayerViewState> _playerKey =
      GlobalKey<BiliPlayerViewState>();
  final Object _fullscreenOwner = Object();
  bool _isFullscreen = false;

  BiliFullscreenController get _fullscreenController =>
      widget.fullscreenController ?? BiliFullscreenController.instance;

  CancelToken? _detailCancelToken;
  CancelToken? _relatedCancelToken;

  BiliVideoDetail? _detail;
  BiliBangumiSeasonDetail? _seasonDetail;
  List<BiliVideoSummary> _related = <BiliVideoSummary>[];

  int _selectedPartIndex = 0;
  bool _resumeInitialPart = true;
  bool _loadingDetail = true;
  bool _loadingRelated = false;
  bool _descExpanded = false;
  NetworkFailure? _detailError;
  NetworkFailure? _relatedError;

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
    _tabController = TabController(length: 2, vsync: this);
    _fullscreenTransitionController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..addStatusListener(_onFullscreenTransitionStatus);
    final injectedAuth = widget.authService ?? _tryInject<BiliAuthService>();
    if (injectedAuth != null) {
      _authService = injectedAuth;
    } else {
      _authService = BiliAuthService();
      _ownsAuthService = true;
    }
    _videoService = widget.videoService ??
        _tryInject<BiliVideoService>() ??
        BiliVideoService(_authService.client, authService: _authService);
    _commentService = widget.commentService ??
        _tryInject<BiliCommentService>() ??
        BiliCommentService(_authService.client);
    _danmakuService = widget.danmakuService ??
        _tryInject<BiliDanmakuService>() ??
        BiliDanmakuService(_authService.client);

    // 详情页首帧渲染完成打点（tapStart → routeReady）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        widget.args.startupTrace?.markRouteReady();
      }
    });

    // 详情页 onLoad 时若已有 cid/epId，立即与详情接口并行预取默认清晰度 playurl（与卡片预取同键去重）。
    _prefetchInitialPlayUrlIfKnown();
    unawaited(_loadDetail());
  }

  void _onFullscreenTransitionStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !_isFullscreen && mounted) {
      // 退出全屏回正竖屏过渡结束后，释放方向限制交还系统自动旋转策略。
      unawaited(
        _fullscreenController.releaseOnDispose(owner: _fullscreenOwner),
      );
    }
  }

  void _prefetchInitialPlayUrlIfKnown() {
    if (widget.args.isBangumiMode) {
      if ((widget.args.epId ?? 0) > 0) {
        unawaited(
          _videoService.prefetchBangumiPlayUrl(
            epId: widget.args.epId,
            cid: widget.args.cid > 0 ? widget.args.cid : null,
            aid: widget.args.aid > 0 ? widget.args.aid : null,
          ),
        );
      }
      return;
    }
    if (widget.args.cid > 0 &&
        (widget.args.bvid.isNotEmpty || widget.args.aid > 0)) {
      unawaited(
        _videoService.prefetchPlayUrl(
          bvid: widget.args.bvid.isNotEmpty ? widget.args.bvid : null,
          aid: widget.args.aid > 0 ? widget.args.aid : null,
          cid: widget.args.cid,
        ),
      );
    }
  }

  @override
  void dispose() {
    _cancelInFlight();
    _fullscreenTransitionController
      ..removeStatusListener(_onFullscreenTransitionStatus)
      ..dispose();
    unawaited(
      _fullscreenController.releaseOnDispose(owner: _fullscreenOwner),
    );
    _tabController.dispose();
    if (_ownsAuthService) {
      _authService.dispose();
    }
    super.dispose();
  }

  void _cancelInFlight() {
    if (_detailCancelToken != null && !_detailCancelToken!.isCancelled) {
      _detailCancelToken!.cancel('disposed');
    }
    if (_relatedCancelToken != null && !_relatedCancelToken!.isCancelled) {
      _relatedCancelToken!.cancel('disposed');
    }
  }

  Future<void> _loadDetail({bool forceRefresh = false}) async {
    _cancelInFlight();
    final token = CancelToken();
    _detailCancelToken = token;

    setState(() {
      _loadingDetail = true;
      _detailError = null;
    });

    try {
      if (widget.args.isBangumiMode) {
        final fetched = await _videoService.fetchBangumiSeasonDetailCached(
          seasonId: widget.args.seasonId!,
          forceRefresh: forceRefresh,
          cancelToken: token,
        );
        final season = fetched.season;
        if (fetched.fromPrefetch) {
          widget.args.startupTrace?.detailPrefetchHit = true;
        }
        if (!mounted || token.isCancelled) return;
        var initialIdx = 0;
        if (widget.args.epId != null) {
          final found = season.episodes.indexWhere(
            (e) => e.epId == widget.args.epId,
          );
          if (found >= 0) initialIdx = found;
        }
        if ((widget.args.epId ?? 0) <= 0 && season.episodes.isNotEmpty) {
          final ep = season.episodes[initialIdx];
          if (ep.epId > 0 || ep.cid > 0) {
            unawaited(
              _videoService.prefetchBangumiPlayUrl(
                epId: ep.epId > 0 ? ep.epId : null,
                cid: ep.cid > 0 ? ep.cid : null,
                aid: ep.aid > 0 ? ep.aid : null,
              ),
            );
          }
        }
        setState(() {
          _seasonDetail = season;
          _selectedPartIndex = initialIdx;
          _loadingDetail = false;
        });
      } else {
        final fetched = await _videoService.fetchVideoDetailCached(
          bvid: widget.args.bvid.isNotEmpty ? widget.args.bvid : null,
          aid: widget.args.aid > 0 ? widget.args.aid : null,
          forceRefresh: forceRefresh,
          cancelToken: token,
        );
        final detail = fetched.detail;
        if (fetched.fromPrefetch) {
          widget.args.startupTrace?.detailPrefetchHit = true;
        }
        if (!mounted || token.isCancelled) return;
        var initialIdx = 0;
        if (widget.args.cid > 0) {
          final found = detail.pages.indexWhere(
            (p) => p.cid == widget.args.cid,
          );
          if (found >= 0) initialIdx = found;
        }
        final resolvedCid =
            detail.pages.isNotEmpty ? detail.pages[initialIdx].cid : detail.cid;
        // 仅当进入详情页时未携带有效 cid（如搜索/动态入口）时，详情返回后立即触发 playurl 预取。
        if (widget.args.cid <= 0 &&
            resolvedCid > 0 &&
            (detail.bvid.isNotEmpty || detail.aid > 0)) {
          unawaited(
            _videoService.prefetchPlayUrl(
              bvid: detail.bvid.isNotEmpty ? detail.bvid : null,
              aid: detail.aid > 0 ? detail.aid : null,
              cid: resolvedCid,
            ),
          );
        }
        setState(() {
          _detail = detail;
          _selectedPartIndex = initialIdx;
          _loadingDetail = false;
        });
        unawaited(_loadRelated(detail));
      }
    } catch (e) {
      if (!mounted || token.isCancelled) return;
      final failure = biliErrorToNetworkFailure(e);
      if (failure.kind == NetworkFailureKind.cancelled) return;
      setState(() {
        _loadingDetail = false;
        _detailError = failure;
      });
    }
  }

  Future<void> _loadRelated(BiliVideoDetail detail) async {
    final token = CancelToken();
    _relatedCancelToken = token;
    setState(() {
      _loadingRelated = true;
      _relatedError = null;
    });
    try {
      final list = await _videoService.fetchRelatedVideos(
        bvid: detail.bvid.isNotEmpty ? detail.bvid : null,
        aid: detail.aid > 0 ? detail.aid : null,
        cancelToken: token,
      );
      if (!mounted || token.isCancelled) return;
      setState(() {
        _related = list;
        _loadingRelated = false;
        _relatedError = null;
      });
    } catch (e) {
      if (!mounted || token.isCancelled) return;
      final failure = biliErrorToNetworkFailure(e);
      if (failure.kind == NetworkFailureKind.cancelled) return;
      setState(() {
        _loadingRelated = false;
        _relatedError = failure;
      });
    }
  }

  String get _activeBvid {
    if (_seasonDetail != null && _seasonDetail!.episodes.isNotEmpty) {
      final ep = _seasonDetail!.episodes[_selectedPartIndex];
      return ep.bvid;
    }
    return _detail?.bvid ?? widget.args.bvid;
  }

  int get _activeAid {
    if (_seasonDetail != null && _seasonDetail!.episodes.isNotEmpty) {
      return _seasonDetail!.episodes[_selectedPartIndex].aid;
    }
    return _detail?.aid ?? widget.args.aid;
  }

  int get _activeCid {
    if (_seasonDetail != null && _seasonDetail!.episodes.isNotEmpty) {
      return _seasonDetail!.episodes[_selectedPartIndex].cid;
    }
    final detail = _detail;
    if (detail != null) {
      if (detail.pages.isNotEmpty &&
          _selectedPartIndex >= 0 &&
          _selectedPartIndex < detail.pages.length) {
        return detail.pages[_selectedPartIndex].cid;
      }
      return detail.cid;
    }
    return widget.args.cid;
  }

  int? get _activeEpId {
    if (_seasonDetail != null && _seasonDetail!.episodes.isNotEmpty) {
      return _seasonDetail!.episodes[_selectedPartIndex].epId;
    }
    return widget.args.epId;
  }

  int? get _activeSeasonId {
    return _seasonDetail?.seasonId ?? widget.args.seasonId;
  }

  String get _displayTitle {
    if (_seasonDetail != null) {
      if (_seasonDetail!.episodes.isNotEmpty) {
        final ep = _seasonDetail!.episodes[_selectedPartIndex];
        return '${_seasonDetail!.title} · ${ep.displayTitle}';
      }
      return _seasonDetail!.title;
    }
    return _detail?.title ?? widget.args.title;
  }

  String get _displayCover {
    return _detail?.cover ??
        _seasonDetail?.cover ??
        widget.args.cover;
  }

  void _toggleFullscreen() {
    if (_isFullscreen) {
      _exitFullscreen();
    } else {
      _enterFullscreen();
    }
  }

  /// 就地进入全屏：复用同一 [BiliPlayerView] 与播放器实例，只改变布局尺寸与屏幕朝向，
  /// 不重新创建后端、不重新 `open()` 媒体、不重新请求 playurl 或弹幕。
  void _enterFullscreen() {
    if (widget.onOpenFullscreen != null) {
      final playerState = _playerKey.currentState;
      final routeArgs = BiliPlayerRouteArgs(
        bvid: _activeBvid,
        aid: _activeAid,
        cid: _activeCid,
        epId: _activeEpId,
        seasonId: _activeSeasonId,
        isBangumi: widget.args.isBangumiMode,
        title: _displayTitle,
        cover: _displayCover,
        initialPosition: playerState?.currentPosition ?? Duration.zero,
        initialQn: playerState?.currentQn,
      );
      widget.onOpenFullscreen!(routeArgs);
      return;
    }
    if (_isFullscreen || !mounted) return;
    setState(() => _isFullscreen = true);
    _fullscreenTransitionController.forward(from: 0.0);
    unawaited(
      _fullscreenController.enterFullscreen(
        owner: _fullscreenOwner,
        currentOrientation: MediaQuery.orientationOf(context),
      ),
    );
  }

  /// 就地退出全屏：保持同一播放器会话连续播放，立即回正竖屏并显示系统栏，
  /// 待短过渡结束后再将方向策略交还系统自动旋转。
  void _exitFullscreen() {
    if (!_isFullscreen || !mounted) return;
    setState(() => _isFullscreen = false);
    unawaited(_fullscreenController.exitFullscreen(owner: _fullscreenOwner));
    _fullscreenTransitionController.reverse(from: 1.0);
  }

  void _openRelatedVideo(BiliVideoSummary video) {
    if (widget.onOpenVideo != null) {
      widget.onOpenVideo!(video);
      return;
    }
    final trace = BiliPlaybackStartupTrace(
      videoKey:
          '${video.bvid.isNotEmpty ? video.bvid : 'av${video.aid}'}:${video.cid}',
    );
    unawaited(_videoService.prefetchVideoSummary(video));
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

  void _openUser(int mid, String name, String face) {
    if (mid <= 0) return;
    if (widget.onOpenUser != null) {
      widget.onOpenUser!(mid, name, face);
      return;
    }
    context.pushNamed(
      '/bili/user',
      arguments: BiliUserRouteArgs(
        mid: mid,
        initialName: name,
        initialFace: face,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final commentCount = _detail?.stat.reply ?? 0;
    final commentTabLabel =
        commentCount > 0 ? '评论 ${formatBiliCount(commentCount)}' : '评论';

    final screenSize = MediaQuery.sizeOf(context);
    final playerHeight = math.min(
      screenSize.width * 9 / 16,
      screenSize.height * 0.42,
    );

    return PopScope(
      canPop: !_isFullscreen,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && _isFullscreen) {
          _exitFullscreen();
        }
      },
      child: Scaffold(
        backgroundColor: _isFullscreen ? Colors.black : null,
        body: SafeArea(
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 底层简介/评论区：全屏时 Offstage + TickerMode 暂停动画并保留滚动与加载状态。
              TickerMode(
                enabled: !_isFullscreen,
                child: Offstage(
                  offstage: _isFullscreen,
                  child: Column(
                    children: [
                      SizedBox(height: playerHeight),
                      Material(
                        color: colors.surface,
                        child: TabBar(
                          controller: _tabController,
                          tabs: [
                            const Tab(
                              key: ValueKey<String>('bili_video_tab_intro'),
                              text: '简介',
                            ),
                            Tab(
                              key: const ValueKey<String>(
                                'bili_video_tab_comments',
                              ),
                              text: commentTabLabel,
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: TabBarView(
                          controller: _tabController,
                          children: [
                            _buildIntroTab(context),
                            _buildCommentsTab(context),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              // 播放器锚定在同一 Stack 槽位与 GlobalKey，进出全屏不重建 Widget、不重新 open 媒体。
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                bottom: _isFullscreen ? 0 : null,
                height: _isFullscreen ? null : playerHeight,
                child: BiliPlayerView(
                  key: _playerKey,
                  bvid: _activeBvid,
                  aid: _activeAid,
                  cid: _activeCid,
                  epId: _activeEpId,
                  seasonId: _activeSeasonId,
                  isBangumi: widget.args.isBangumiMode,
                  title: _displayTitle,
                  cover: _displayCover,
                  initialPosition: _resumeInitialPart &&
                          (widget.args.cid <= 0 ||
                              widget.args.cid == _activeCid)
                      ? widget.args.initialPosition
                      : Duration.zero,
                  isFullscreen: _isFullscreen,
                  autoPlay: widget.autoPlay,
                  startupTrace: widget.args.startupTrace,
                  authService: _authService,
                  toview: _isFullscreen ? widget.toview : null,
                  videoService: _videoService,
                  danmakuService: _danmakuService,
                  danmakuController: widget.danmakuController,
                  progressReporter: widget.progressReporter,
                  backendFactory: widget.backendFactory,
                  onBack: _isFullscreen
                      ? _exitFullscreen
                      : () => Navigator.of(context).maybePop(),
                  onToggleFullscreen: _toggleFullscreen,
                  onOpenLogin: _openLogin,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCommentsTab(BuildContext context) {
    final oid = _activeAid;
    if (oid <= 0) {
      if (_loadingDetail) {
        return _buildCommentsLoadingSkeleton();
      }
      if (_detailError != null) {
        return NetworkFailureView(
          key: const ValueKey<String>('bili_video_comments_error'),
          failure: _detailError!,
          scope: NetworkFailureScope.bili,
          onRetry: () => _loadDetail(forceRefresh: true),
        );
      }
      return NetworkEmptyState(
        key: const ValueKey<String>('bili_video_comments_empty'),
        icon: Icons.chat_bubble_outline_rounded,
        title: '暂无评论',
        hint: '当前稿件暂无可用评论区。',
        actions: [
          StateActionButton(
            onPressed: () => _loadDetail(forceRefresh: true),
            text: '刷新',
            icon: Icons.refresh_rounded,
          ),
        ],
      );
    }
    return BiliCommentList(
      key: ValueKey<String>('bili_video_comment_list_$oid'),
      oid: oid,
      commentService: _commentService,
      isLoggedIn: _authService.isLoggedIn,
      onOpenLogin: _openLogin,
      onOpenUser: _openUser,
    );
  }

  Widget _buildCommentsLoadingSkeleton() {
    return ListView.separated(
      key: const ValueKey<String>('bili_video_comments_skeleton'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
      physics: const NeverScrollableScrollPhysics(),
      itemCount: 4,
      separatorBuilder: (_, _) => const SizedBox(height: 12),
      itemBuilder: (context, index) {
        return const Skeletonizer.zone(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Bone.circle(size: 36),
              SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Bone.text(words: 2),
                    SizedBox(height: 8),
                    Bone.text(words: 6),
                    SizedBox(height: 6),
                    Bone.text(words: 4),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildDetailSkeleton() {
    return ListView(
      key: const ValueKey<String>('bili_video_detail_skeleton'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
      physics: const NeverScrollableScrollPhysics(),
      children: const [
        Skeletonizer.zone(
          child: Row(
            children: [
              Bone.circle(size: 38),
              SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Bone.text(words: 2),
                    SizedBox(height: 6),
                    Bone.text(words: 1),
                  ],
                ),
              ),
            ],
          ),
        ),
        SizedBox(height: 14),
        Skeletonizer.zone(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Bone.text(words: 6),
              SizedBox(height: 8),
              Bone.text(words: 4),
            ],
          ),
        ),
        SizedBox(height: 20),
        Skeletonizer.zone(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Bone(width: 132, height: 80, uniRadius: 8),
              SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Bone.text(words: 4),
                    SizedBox(height: 8),
                    Bone.text(words: 3),
                    SizedBox(height: 8),
                    Bone.text(words: 2),
                  ],
                ),
              ),
            ],
          ),
        ),
        SizedBox(height: 12),
        Skeletonizer.zone(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Bone(width: 132, height: 80, uniRadius: 8),
              SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Bone.text(words: 4),
                    SizedBox(height: 8),
                    Bone.text(words: 3),
                    SizedBox(height: 8),
                    Bone.text(words: 2),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildIntroTab(BuildContext context) {
    if (_loadingDetail && _detail == null && _seasonDetail == null) {
      return _buildDetailSkeleton();
    }
    if (_detailError != null && _detail == null && _seasonDetail == null) {
      return NetworkFailureView(
        key: const ValueKey<String>('bili_video_detail_error'),
        failure: _detailError!,
        scope: NetworkFailureScope.bili,
        onRetry: _loadDetail,
        actions: [
          if (!_authService.isLoggedIn &&
              (_detailError!.kind == NetworkFailureKind.rateLimited ||
                  _detailError!.kind == NetworkFailureKind.forbidden ||
                  _detailError!.kind == NetworkFailureKind.unauthorized))
            StateActionButton.tonal(
              onPressed: _openLogin,
              text: '扫码登录',
              icon: Icons.qr_code_scanner_rounded,
            ),
        ],
      );
    }

    if (_seasonDetail != null) {
      return _buildBangumiIntro(context, _seasonDetail!);
    }

    final detail = _detail;
    if (detail == null) {
      return NetworkEmptyState(
        key: const ValueKey<String>('bili_video_detail_empty'),
        icon: Icons.ondemand_video_outlined,
        title: '暂无视频信息',
        hint: '未能获取到视频详情，请点击刷新重试。',
        actions: [
          StateActionButton(
            onPressed: () => _loadDetail(forceRefresh: true),
            text: '刷新',
            icon: Icons.refresh_rounded,
          ),
        ],
      );
    }

    // 懒加载 CustomScrollView：顶部详情信息 + 分P列表 + 懒加载相关推荐列表。
    return CustomScrollView(
      key: const ValueKey<String>('bili_video_intro_scroll'),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
          sliver: SliverToBoxAdapter(
            child: _buildVideoInfoHeader(context, detail),
          ),
        ),
        if (detail.pages.length > 1)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
            sliver: SliverToBoxAdapter(
              child: _buildPartSelector(context, detail.pages),
            ),
          ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
          sliver: SliverToBoxAdapter(
            child: Text(
              '相关推荐',
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
        if (_loadingRelated && _related.isEmpty)
          SliverPadding(
            key: const ValueKey<String>('bili_video_related_skeleton'),
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
            sliver: SliverList.builder(
              itemCount: 3,
              itemBuilder: (context, index) {
                return const Padding(
                  padding: EdgeInsets.only(bottom: 10),
                  child: Skeletonizer.zone(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Bone(width: 132, height: 80, uniRadius: 8),
                        SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Bone.text(words: 4),
                              SizedBox(height: 8),
                              Bone.text(words: 3),
                              SizedBox(height: 8),
                              Bone.text(words: 2),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          )
        else if (_relatedError != null && _related.isEmpty)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
            sliver: SliverToBoxAdapter(
              child: NetworkFailureBanner(
                key: const ValueKey<String>('bili_video_related_error'),
                failure: _relatedError!,
                scope: NetworkFailureScope.bili,
                onRetry: () => unawaited(_loadRelated(detail)),
              ),
            ),
          )
        else if (_related.isEmpty)
          SliverToBoxAdapter(
            child: NetworkEmptyState(
              key: const ValueKey<String>('bili_video_related_empty'),
              compact: true,
              icon: Icons.video_library_outlined,
              title: '暂无相关推荐',
              hint: '点击刷新重新获取相关视频。',
              actions: [
                StateActionButton(
                  onPressed: () => unawaited(_loadRelated(detail)),
                  text: '刷新',
                  icon: Icons.refresh_rounded,
                ),
              ],
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 24),
            sliver: SliverList.builder(
              itemCount: _related.length,
              itemBuilder: (context, index) {
                final item = _related[index];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _BiliRelatedVideoTile(
                    key: ValueKey<String>(
                      'bili_related_${item.bvid}_$index',
                    ),
                    video: item,
                    onTap: () => _openRelatedVideo(item),
                    onOwnerTap: item.owner.mid > 0
                        ? () => _openUser(
                            item.owner.mid,
                            item.owner.name,
                            item.owner.face,
                          )
                        : null,
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _buildVideoInfoHeader(BuildContext context, BiliVideoDetail detail) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // UP 主信息行（点击头像或昵称进入 UP 主个人空间）
        Row(
          children: [
            Expanded(
              child: InkWell(
                key: const ValueKey<String>('bili_video_owner_entry'),
                borderRadius: BorderRadius.circular(8),
                onTap: detail.owner.mid > 0
                    ? () => _openUser(
                        detail.owner.mid,
                        detail.owner.name,
                        detail.owner.face,
                      )
                    : null,
                child: Row(
                  children: [
                    NetworkImgLayer(
                      src: detail.owner.face,
                      width: 38,
                      height: 38,
                      type: 'avatar',
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            detail.owner.name.isNotEmpty
                                ? detail.owner.name
                                : 'UP 主',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (detail.tname.isNotEmpty)
                            Text(
                              detail.tname,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (widget.toview != null && (detail.aid > 0 || detail.bvid.isNotEmpty))
              BiliToviewButton(
                store: widget.toview!,
                onLogin: _openLogin,
                video: BiliVideoSummary(
                  aid: detail.aid,
                  bvid: detail.bvid,
                  cid: detail.cid,
                  title: detail.title,
                  cover: detail.cover,
                  duration: detail.duration,
                  pubdate: detail.pubdate,
                  owner: detail.owner,
                  stat: detail.stat,
                ),
              ),
            if (detail.bvid.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  detail.bvid,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        // 标题与展开简介开关
        InkWell(
          key: const ValueKey<String>('bili_video_desc_toggle'),
          onTap: () => setState(() => _descExpanded = !_descExpanded),
          borderRadius: BorderRadius.circular(8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  detail.title,
                  maxLines: _descExpanded ? null : 2,
                  overflow: _descExpanded
                      ? TextOverflow.visible
                      : TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                _descExpanded
                    ? Icons.keyboard_arrow_up_rounded
                    : Icons.keyboard_arrow_down_rounded,
                color: colors.onSurfaceVariant,
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        // 统计数据行
        Wrap(
          spacing: 14,
          runSpacing: 6,
          children: [
            _StatPill(
              icon: Icons.play_circle_outline_rounded,
              text: '${formatBiliCount(detail.stat.view)} 播放',
            ),
            _StatPill(
              icon: Icons.subtitles_outlined,
              text: '${formatBiliCount(detail.stat.danmaku)} 弹幕',
            ),
            _StatPill(
              icon: Icons.thumb_up_outlined,
              text: formatBiliCount(detail.stat.like),
            ),
            _StatPill(
              icon: Icons.monetization_on_outlined,
              text: formatBiliCount(detail.stat.coin),
            ),
            _StatPill(
              icon: Icons.star_border_rounded,
              text: formatBiliCount(detail.stat.favorite),
            ),
          ],
        ),
        if (_descExpanded && detail.desc.trim().isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: colors.surfaceContainerLow,
              borderRadius: BorderRadius.circular(10),
            ),
            child: SelectableText(
              detail.desc.trim(),
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
                height: 1.45,
              ),
            ),
          ),
        ],
        const SizedBox(height: 8),
        Divider(
          height: 1,
          color: colors.outlineVariant.withValues(alpha: 0.4),
        ),
      ],
    );
  }

  Widget _buildPartSelector(BuildContext context, List<BiliVideoPage> pages) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '选集（共 ${pages.length} P）',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 48,
          child: ListView.separated(
            key: const ValueKey<String>('bili_video_part_list'),
            scrollDirection: Axis.horizontal,
            itemCount: pages.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (context, index) {
              final part = pages[index];
              final selected = index == _selectedPartIndex;
              final title = part.part.isNotEmpty
                  ? 'P${part.page} ${part.part}'
                  : 'P${part.page}';
              return ChoiceChip(
                key: ValueKey<String>('bili_video_part_${part.cid}'),
                label: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 160),
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                selected: selected,
                showCheckmark: false,
                selectedColor: colors.secondaryContainer,
                onSelected: (_) {
                  if (selected) return;
                  setState(() {
                    _selectedPartIndex = index;
                    _resumeInitialPart = false;
                  });
                },
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildBangumiIntro(
    BuildContext context,
    BiliBangumiSeasonDetail season,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: NetworkImgLayer(
                src: season.cover,
                width: 86,
                height: 116,
                borderRadius: BorderRadius.zero,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    season.title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (season.subtitle.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      season.subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                  if (season.evaluate.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      season.evaluate,
                      maxLines: 4,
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
        if (season.episodes.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            '选集（共 ${season.episodes.length} 集）',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var i = 0; i < season.episodes.length; i++)
                ChoiceChip(
                  key: ValueKey<String>(
                    'bili_bangumi_ep_${season.episodes[i].epId}',
                  ),
                  label: Text(
                    season.episodes[i].badge.isNotEmpty
                        ? '${season.episodes[i].title} (${season.episodes[i].badge})'
                        : season.episodes[i].title,
                  ),
                  selected: i == _selectedPartIndex,
                  showCheckmark: false,
                  selectedColor: colors.secondaryContainer,
                  onSelected: (_) {
                    if (i == _selectedPartIndex) return;
                    setState(() => _selectedPartIndex = i);
                  },
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _StatPill extends StatelessWidget {
  const _StatPill({
    required this.icon,
    required this.text,
  });

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 4),
        Text(
          text,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color),
        ),
      ],
    );
  }
}

class _BiliRelatedVideoTile extends StatelessWidget {
  const _BiliRelatedVideoTile({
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
          padding: const EdgeInsets.all(8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 132,
                  height: 80,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      NetworkImgLayer(
                        src: video.cover,
                        width: 132,
                        height: 80,
                        borderRadius: BorderRadius.zero,
                      ),
                      if (video.duration > 0)
                        Positioned(
                          right: 4,
                          bottom: 4,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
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
                  height: 80,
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
                        onTap: onOwnerTap,
                        borderRadius: BorderRadius.circular(4),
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
                      const SizedBox(height: 2),
                      Text(
                        '${formatBiliCount(video.stat.view)} 播放 · ${formatBiliCount(video.stat.danmaku)} 弹幕',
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
