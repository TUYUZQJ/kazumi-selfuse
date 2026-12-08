// B 站直播间页：HLS/FLV 播放（带 Referer/UA）、画质与协议切换、轻量实时直播弹幕列表。
//
// 直播弹幕采用独立轻量列表渲染，不复用视频弹幕画布层。

import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/widget/network_failure_state.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/pages/bili/bili_playback_adapter.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_formatters.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_quality_sheet.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_live.dart';
import 'package:kazumi/services/bili/bili_live_danmaku.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:skeletonizer/skeletonizer.dart';

/// 直播间路由参数。
class BiliLiveRouteArgs {
  const BiliLiveRouteArgs({
    required this.roomId,
    this.title = '',
    this.uname = '',
    this.cover = '',
    this.face = '',
    this.areaName = '',
    this.online = 0,
  });

  factory BiliLiveRouteArgs.fromRoom(BiliLiveRoom room) {
    return BiliLiveRouteArgs(
      roomId: room.roomId,
      title: room.title,
      uname: room.uname,
      cover: room.cover,
      face: room.face,
      areaName: room.areaName,
      online: room.online,
    );
  }

  final int roomId;
  final String title;
  final String uname;
  final String cover;
  final String face;
  final String areaName;
  final int online;
}

/// B 站直播间页面（支持 HLS/FLV 切换、备用线路切换、轻量直播弹幕列表）。
class BiliLivePage extends StatefulWidget {
  const BiliLivePage({
    super.key,
    required this.args,
    this.authService,
    this.liveService,
    this.danmakuService,
    this.danmakuController,
    this.backendFactory,
    this.autoStart = true,
    this.onOpenLogin,
  });

  final BiliLiveRouteArgs args;
  final BiliAuthService? authService;
  final BiliLiveService? liveService;
  final BiliLiveDanmakuService? danmakuService;
  final BiliLiveDanmakuController? danmakuController;
  final BiliMediaPlayerBackend Function()? backendFactory;
  final bool autoStart;
  final VoidCallback? onOpenLogin;

  @override
  State<BiliLivePage> createState() => _BiliLivePageState();
}

class _BiliLivePageState extends State<BiliLivePage> {
  late final BiliAuthService _authService;
  late final BiliLiveService _liveService;
  late final BiliLiveDanmakuService _danmakuService;
  late final BiliLiveDanmakuController _danmakuController;
  late final BiliMediaPlayerBackend _backend;

  bool _ownsAuthService = false;
  bool _ownsDanmakuController = false;

  final ScrollController _danmakuScrollController = ScrollController();
  final List<StreamSubscription<dynamic>> _subs =
      <StreamSubscription<dynamic>>[];

  CancelToken? _cancelToken;
  BiliLiveRoom? _roomInfo;
  BiliLivePlayInfo? _playInfo;
  BiliLiveStream? _activeStream;
  int _urlIndex = 0;

  bool _preferHls = true;
  int _selectedQn = 10000;
  bool _loading = true;
  bool _playing = false;
  bool _buffering = false;
  bool _muted = false;
  bool _autoScrollDanmaku = true;
  BiliPlaybackDiagnostic? _diagnostic;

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
    _liveService = widget.liveService ??
        _tryInject<BiliLiveService>() ??
        BiliLiveService(_authService.client);
    _danmakuService = widget.danmakuService ??
        _tryInject<BiliLiveDanmakuService>() ??
        BiliLiveDanmakuService(_authService.client);

    if (widget.danmakuController != null) {
      _danmakuController = widget.danmakuController!;
    } else {
      final resolvedUid = _authService.currentUser?.mid ??
          int.tryParse(_authService.credentials.dedeUserId.trim()) ??
          0;
      _danmakuController = BiliLiveDanmakuController(
        roomId: widget.args.roomId,
        service: _danmakuService,
        uid: resolvedUid,
      );
      _ownsDanmakuController = true;
    }

    _backend = (widget.backendFactory ?? MediaKitBiliPlayerBackend.new)();
    _danmakuController.addListener(_onDanmakuUpdated);
    _danmakuScrollController.addListener(_onDanmakuScroll);

    _subs
      ..add(
        _backend.playingStream.listen((v) {
          if (mounted) setState(() => _playing = v);
        }),
      )
      ..add(
        _backend.bufferingStream.listen((v) {
          if (mounted) setState(() => _buffering = v);
        }),
      )
      ..add(_backend.errorStream.listen(_onBackendError));

    if (widget.autoStart) {
      unawaited(_loadRoomAndStream());
      unawaited(_danmakuController.start());
    } else {
      _loading = false;
    }
  }

  @override
  void dispose() {
    _danmakuController.removeListener(_onDanmakuUpdated);
    _danmakuScrollController.dispose();
    if (_cancelToken != null && !_cancelToken!.isCancelled) {
      _cancelToken!.cancel('disposed');
    }
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _subs.clear();
    unawaited(_backend.dispose());
    if (_ownsDanmakuController) {
      _danmakuController.dispose();
    } else if (widget.autoStart) {
      unawaited(_danmakuController.stop());
    }
    if (_ownsAuthService) {
      _authService.dispose();
    }
    super.dispose();
  }

  void _onDanmakuScroll() {
    if (!mounted || !_danmakuScrollController.hasClients) return;
    final nearBottom = _danmakuScrollController.position.extentAfter <= 48;
    if (nearBottom != _autoScrollDanmaku) {
      setState(() => _autoScrollDanmaku = nearBottom);
    }
  }

  void _onDanmakuUpdated() {
    if (!mounted) return;
    setState(() {});
    if (_autoScrollDanmaku) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_danmakuScrollController.hasClients) return;
        _danmakuScrollController.jumpTo(
          _danmakuScrollController.position.maxScrollExtent,
        );
      });
    }
  }

  Future<void> _loadRoomAndStream({int? qn}) async {
    if (_cancelToken != null && !_cancelToken!.isCancelled) {
      _cancelToken!.cancel('superseded');
    }
    final token = CancelToken();
    _cancelToken = token;

    final targetQn = qn ?? _selectedQn;
    setState(() {
      _loading = true;
      _diagnostic = null;
    });

    // 异步刷新房间基础信息，不阻塞直播流起播。
    unawaited(
      _liveService.fetchRoomInfo(widget.args.roomId, cancelToken: token).then(
        (info) {
          if (mounted && !token.isCancelled) {
            setState(() => _roomInfo = info);
          }
        },
        onError: (_) {},
      ),
    );

    try {
      final playInfo = await _liveService.fetchRoomPlayInfo(
        widget.args.roomId,
        qn: targetQn,
        cancelToken: token,
      );
      if (!mounted || token.isCancelled) return;

      if (!playInfo.isLive) {
        unawaited(_backend.stop());
        setState(() {
          _playInfo = playInfo;
          _activeStream = null;
          _loading = false;
          _diagnostic = const BiliPlaybackDiagnostic(
            kind: BiliPlaybackErrorKind.streamUnavailable,
            title: '主播当前未开播',
            message: '该直播间暂未开播或正在休息中，稍后可点击刷新重试。',
          );
        });
        return;
      }

      if (playInfo.roomId > 0 &&
          playInfo.roomId != _danmakuController.effectiveRoomId) {
        unawaited(_danmakuController.updateResolvedRoomId(playInfo.roomId));
      }

      final preferred = playInfo.selectPreferredStream(preferHls: _preferHls);
      if (preferred == null || preferred.allUrls.isEmpty) {
        unawaited(_backend.stop());
        setState(() {
          _playInfo = playInfo;
          _activeStream = null;
          _loading = false;
          _diagnostic = const BiliPlaybackDiagnostic(
            kind: BiliPlaybackErrorKind.streamUnavailable,
            title: '暂无可用直播流',
            message: '未获取到可播放的 HLS/FLV 直播线路，请切换协议或刷新重试。',
            suggestSwitchLine: true,
          );
        });
        return;
      }

      setState(() {
        _playInfo = playInfo;
        _activeStream = preferred;
        _urlIndex = 0;
        _selectedQn = preferred.qn > 0
            ? preferred.qn
            : (playInfo.currentQn > 0 ? playInfo.currentQn : targetQn);
      });
      await _openCurrentStream();
    } catch (e) {
      if (!mounted || token.isCancelled) return;
      unawaited(_backend.stop());
      final diag = BiliPlaybackDiagnostic.classify(
        e,
        isLoggedIn: _authService.isLoggedIn,
        isVip: _authService.isVip,
        extraSecrets: _authService.client.currentCredentials.secretValues,
      );
      setState(() {
        _loading = false;
        _diagnostic = diag;
      });
    }
  }

  Future<void> _openCurrentStream() async {
    final stream = _activeStream;
    final playInfo = _playInfo;
    if (stream == null || playInfo == null) return;
    final urls = stream.allUrls;
    if (_urlIndex < 0 || _urlIndex >= urls.length) return;

    final safeHeaders = BiliPlaybackResolver.sanitizePlaybackHeaders(
      playInfo.headers,
      defaultReferer: BiliClient.liveReferer,
    );

    try {
      await _backend.openMedia(
        BiliPlaybackOpenRequest(
          videoUrl: urls[_urlIndex],
          headers: safeHeaders,
          autoPlay: true,
          isLive: true,
        ),
      );
      if (!mounted) return;
      setState(() {
        _loading = false;
        _diagnostic = null;
      });
    } catch (e) {
      if (!mounted) return;
      final diag = BiliPlaybackDiagnostic.classify(
        e,
        isLoggedIn: _authService.isLoggedIn,
        isVip: _authService.isVip,
        extraSecrets: _authService.client.currentCredentials.secretValues,
      );
      setState(() {
        _loading = false;
        _diagnostic = diag;
      });
    }
  }

  void _onBackendError(String rawError) {
    if (!mounted) return;
    final stream = _activeStream;
    if (stream != null && _urlIndex + 1 < stream.allUrls.length) {
      setState(() {
        _urlIndex++;
        _loading = true;
        _diagnostic = null;
      });
      unawaited(_openCurrentStream());
      return;
    }
    setState(() {
      _loading = false;
      _diagnostic = BiliPlaybackDiagnostic.classify(
        rawError,
        isLoggedIn: _authService.isLoggedIn,
        isVip: _authService.isVip,
        extraSecrets: _authService.client.currentCredentials.secretValues,
      );
    });
  }

  void _toggleProtocol() {
    setState(() {
      _preferHls = !_preferHls;
    });
    final info = _playInfo;
    if (info != null && info.isLive) {
      final preferred = info.selectPreferredStream(preferHls: _preferHls);
      if (preferred != null) {
        setState(() {
          _activeStream = preferred;
          _urlIndex = 0;
          _loading = true;
          _diagnostic = null;
        });
        unawaited(_openCurrentStream());
        return;
      }
    }
    unawaited(_loadRoomAndStream());
  }

  Future<void> _pickLiveQuality() async {
    final info = _playInfo;
    if (info == null || info.acceptQn.isEmpty) return;
    final picked = await showBiliLiveQualitySheet(
      context: context,
      acceptQn: info.acceptQn,
      qnDescriptions: info.qnDescriptions,
      currentQn: _selectedQn,
    );
    if (picked == null || !mounted || picked == _selectedQn) return;
    _selectedQn = picked;
    await _loadRoomAndStream(qn: picked);
  }

  Future<void> _toggleMute() async {
    final next = !_muted;
    setState(() => _muted = next);
    await _backend.setVolume(next ? 0 : 100);
  }

  void _openLogin() {
    if (widget.onOpenLogin != null) {
      widget.onOpenLogin!();
      return;
    }
    context.pushNamed('/bili/login');
  }

  String get _displayTitle {
    final roomTitle = _roomInfo?.title ?? '';
    if (roomTitle.isNotEmpty) return roomTitle;
    if (widget.args.title.isNotEmpty) return widget.args.title;
    return '直播间 ${widget.args.roomId}';
  }

  String get _displayUname {
    final uname = _roomInfo?.uname ?? '';
    if (uname.isNotEmpty) return uname;
    return widget.args.uname.isNotEmpty ? widget.args.uname : '主播';
  }

  String get _displayFace {
    final face = _roomInfo?.face ?? '';
    return face.isNotEmpty ? face : widget.args.face;
  }

  String get _displayArea {
    final area = _roomInfo?.areaName ?? '';
    return area.isNotEmpty ? area : widget.args.areaName;
  }

  int get _displayOnline {
    return _danmakuController.popularity ??
        _roomInfo?.online ??
        widget.args.online;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final activeStream = _activeStream;
    final protocolBadge = activeStream == null
        ? (_preferHls ? 'HLS' : 'FLV')
        : '${activeStream.formatName.toUpperCase()} · ${activeStream.codecName.toUpperCase()}';
    final qualityDesc =
        _playInfo?.qnDescriptions[_selectedQn] ?? '原画';

    final screenSize = MediaQuery.sizeOf(context);
    final playerHeight = math.min(
      screenSize.width * 9 / 16,
      screenSize.height * 0.42,
    );

    return Scaffold(
      appBar: SysAppBar(
        needTopOffset: false,
        title: Text(
          _displayTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            key: const ValueKey<String>('bili_live_refresh_btn'),
            tooltip: '刷新直播流',
            onPressed: () => unawaited(_loadRoomAndStream()),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Column(
        children: [
          // 1. 顶部 16:9 直播播放区（宽屏下限高，保证弹幕列表有充足可视空间）
          SizedBox(
            width: double.infinity,
            height: playerHeight,
            child: ColoredBox(
              color: Colors.black,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (_activeStream == null && widget.args.cover.isNotEmpty)
                    Opacity(
                      opacity: 0.45,
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          return NetworkImgLayer(
                            src: widget.args.cover,
                            width: constraints.maxWidth,
                            height: constraints.maxHeight,
                            borderRadius: BorderRadius.zero,
                          );
                        },
                      ),
                    )
                  else
                    _backend.buildVideoSurface(context),
                  if ((_loading || _buffering) && _diagnostic == null)
                    const Center(
                      child: CircularProgressIndicator(color: Colors.white),
                    ),
                  if (_diagnostic != null)
                    Positioned.fill(
                      child: _buildLiveErrorOverlay(context, _diagnostic!),
                    ),
                  if (_diagnostic == null)
                    Positioned(
                      left: 8,
                      right: 8,
                      bottom: 4,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          children: [
                            IconButton(
                              key: const ValueKey<String>(
                                'bili_live_play_pause',
                              ),
                              visualDensity: VisualDensity.compact,
                              onPressed: () => unawaited(_backend.playOrPause()),
                              icon: Icon(
                                _playing
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                color: Colors.white,
                              ),
                            ),
                            IconButton(
                              key: const ValueKey<String>('bili_live_mute_btn'),
                              visualDensity: VisualDensity.compact,
                              onPressed: () => unawaited(_toggleMute()),
                              icon: Icon(
                                _muted
                                    ? Icons.volume_off_rounded
                                    : Icons.volume_up_rounded,
                                color: Colors.white,
                                size: 20,
                              ),
                            ),
                            const Spacer(),
                            TextButton(
                              key: const ValueKey<String>(
                                'bili_live_protocol_btn',
                              ),
                              onPressed: _toggleProtocol,
                              style: TextButton.styleFrom(
                                foregroundColor: Colors.white,
                                visualDensity: VisualDensity.compact,
                              ),
                              child: Text(
                                protocolBadge,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                            if ((_playInfo?.acceptQn.isNotEmpty ?? false))
                              TextButton(
                                key: const ValueKey<String>(
                                  'bili_live_quality_btn',
                                ),
                                onPressed: () => unawaited(_pickLiveQuality()),
                                style: TextButton.styleFrom(
                                  foregroundColor: Colors.white,
                                  visualDensity: VisualDensity.compact,
                                ),
                                child: Text(
                                  qualityDesc,
                                  style: const TextStyle(fontSize: 12),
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

          // 2. 主播与房间信息栏
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
            child: Row(
              children: [
                if (_displayFace.isNotEmpty)
                  NetworkImgLayer(
                    src: _displayFace,
                    width: 36,
                    height: 36,
                    type: 'avatar',
                  )
                else
                  CircleAvatar(
                    radius: 18,
                    backgroundColor: colors.surfaceContainerHighest,
                    child: Icon(
                      Icons.live_tv_rounded,
                      size: 18,
                      color: colors.primary,
                    ),
                  ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _displayUname,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        [
                          if (_displayArea.isNotEmpty) _displayArea,
                          '房间号 ${widget.args.roomId}',
                          if (_displayOnline > 0)
                            '人气 ${formatBiliCount(_displayOnline)}',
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
                _buildDanmakuStatusChip(context),
              ],
            ),
          ),
          Divider(
            height: 1,
            color: colors.outlineVariant.withValues(alpha: 0.4),
          ),

          // 3. 轻量直播弹幕列表（懒加载 ListView.builder，不复用视频弹幕画布）
          Expanded(
            child: _buildLiveDanmakuPanel(context),
          ),
        ],
      ),
    );
  }

  Widget _buildDanmakuStatusChip(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final (label, bg, fg) = switch (_danmakuController.connectionState) {
      BiliLiveDanmakuConnectionState.connectedWs => (
        '实时弹幕',
        colors.primaryContainer,
        colors.onPrimaryContainer,
      ),
      BiliLiveDanmakuConnectionState.pollingFallback => (
        '轮询弹幕',
        colors.secondaryContainer,
        colors.onSecondaryContainer,
      ),
      BiliLiveDanmakuConnectionState.connecting => (
        '连接弹幕中',
        colors.surfaceContainerHighest,
        colors.onSurfaceVariant,
      ),
      BiliLiveDanmakuConnectionState.error => (
        '弹幕重连',
        colors.errorContainer,
        colors.onErrorContainer,
      ),
      BiliLiveDanmakuConnectionState.idle => (
        '未连接',
        colors.surfaceContainerHighest,
        colors.onSurfaceVariant,
      ),
    };
    return Container(
      key: const ValueKey<String>('bili_live_danmaku_status'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: fg,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildLiveDanmakuPanel(BuildContext context) {
    final messages = _danmakuController.messages;
    if (messages.isEmpty) {
      if (_danmakuController.connectionState ==
          BiliLiveDanmakuConnectionState.connecting) {
        return ListView.separated(
          key: const ValueKey<String>('bili_live_danmaku_skeleton'),
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
          physics: const NeverScrollableScrollPhysics(),
          itemCount: 6,
          separatorBuilder: (_, _) => const SizedBox(height: 10),
          itemBuilder: (context, index) {
            return const Skeletonizer.zone(
              child: Row(
                children: [
                  Bone(width: 56, height: 14, uniRadius: 4),
                  SizedBox(width: 8),
                  Expanded(child: Bone.text(words: 4)),
                ],
              ),
            );
          },
        );
      }
      if (_danmakuController.connectionState ==
          BiliLiveDanmakuConnectionState.error) {
        final failure = biliErrorToNetworkFailure(
          _danmakuController.lastError ??
              const BiliException(
                kind: BiliErrorKind.network,
                message: '直播弹幕连接失败，请检查网络后重试',
              ),
        );
        return NetworkFailureView(
          key: const ValueKey<String>('bili_live_danmaku_error'),
          failure: failure,
          scope: NetworkFailureScope.bili,
          compact: true,
          onRetry: () => unawaited(_danmakuController.start()),
        );
      }
      return NetworkEmptyState(
        key: const ValueKey<String>('bili_live_danmaku_empty'),
        icon: Icons.chat_outlined,
        title: '等待直播弹幕…',
        hint: '新弹幕到达后会实时滚动展示在此处。',
        actions: [
          StateActionButton(
            onPressed: () => unawaited(_danmakuController.start()),
            text: '刷新弹幕',
            icon: Icons.refresh_rounded,
          ),
        ],
      );
    }

    return Stack(
      children: [
        ListView.builder(
          key: const ValueKey<String>('bili_live_danmaku_list'),
          controller: _danmakuScrollController,
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
          itemCount: messages.length,
          itemBuilder: (context, index) {
            final msg = messages[index];
            return _BiliLiveDanmakuRow(
              key: ValueKey<String>('bili_live_dm_${msg.id}'),
              message: msg,
            );
          },
        ),
        if (!_autoScrollDanmaku)
          Positioned(
            right: 12,
            bottom: 12,
            child: FilledButton.tonalIcon(
              key: const ValueKey<String>('bili_live_scroll_bottom'),
              onPressed: () {
                setState(() => _autoScrollDanmaku = true);
                if (_danmakuScrollController.hasClients) {
                  _danmakuScrollController.animateTo(
                    _danmakuScrollController.position.maxScrollExtent,
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOut,
                  );
                }
              },
              icon: const Icon(Icons.arrow_downward_rounded, size: 16),
              label: const Text('最新弹幕'),
            ),
          ),
      ],
    );
  }

  Widget _buildLiveErrorOverlay(
    BuildContext context,
    BiliPlaybackDiagnostic diagnostic,
  ) {
    return ColoredBox(
      color: Colors.black.withValues(alpha: 0.8),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            key: const ValueKey<String>('bili_live_error_panel'),
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.live_tv_outlined,
                color: Colors.amberAccent,
                size: 32,
              ),
              const SizedBox(height: 8),
              Text(
                diagnostic.title,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                diagnostic.message,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Colors.white70,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: () => unawaited(_loadRoomAndStream()),
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('重试'),
                  ),
                  if (diagnostic.suggestSwitchLine)
                    OutlinedButton.icon(
                      onPressed: _toggleProtocol,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Colors.white54),
                      ),
                      icon: const Icon(Icons.swap_horiz_rounded, size: 16),
                      label: Text(_preferHls ? '切换 FLV' : '切换 HLS'),
                    ),
                  if (diagnostic.suggestLogin && !_authService.isLoggedIn)
                    FilledButton.tonalIcon(
                      onPressed: _openLogin,
                      icon: const Icon(Icons.qr_code_scanner_rounded, size: 16),
                      label: const Text('扫码登录'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BiliLiveDanmakuRow extends StatelessWidget {
  const _BiliLiveDanmakuRow({
    super.key,
    required this.message,
  });

  final BiliLiveDanmakuMessage message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: colors.surfaceContainerLow,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text.rich(
          TextSpan(
            style: theme.textTheme.bodySmall?.copyWith(height: 1.35),
            children: [
              if (message.medalName.isNotEmpty) ...[
                WidgetSpan(
                  alignment: PlaceholderAlignment.middle,
                  child: Container(
                    margin: const EdgeInsets.only(right: 6),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: colors.secondaryContainer,
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      '${message.medalName} ${message.medalLevel}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSecondaryContainer,
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
              TextSpan(
                text: '${message.uname}：',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              TextSpan(
                text: message.text,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
