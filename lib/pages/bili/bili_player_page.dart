// B 站视频播放器（支持 DASH 音视频分离播放、清晰度切换与降级提示、复用 PlayerDanmakuController 渲染弹幕）。
//
// DASH 音视频双轨接入与交互参考 guozhigq/pilipala（GPL-3.0）及 Kazumi 现有播放器。

import 'dart:async';

import 'package:canvas_danmaku/canvas_danmaku.dart' as canvas;
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_mobx/flutter_mobx.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/modules/danmaku/danmaku_module.dart';
import 'package:kazumi/pages/bili/bili_playback_adapter.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_formatters.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_quality_sheet.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_toview_button.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/pages/player/controller/player_danmaku_controller.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_danmaku.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_toview_store.dart';
import 'package:kazumi/services/bili/bili_video.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/async_serial_queue.dart';
import 'package:kazumi/utils/audio_boost.dart';
import 'package:kazumi/utils/constants.dart';

export 'package:kazumi/pages/bili/bili_playback_adapter.dart';

/// 独立 B 站播放页路由参数。
class BiliPlayerRouteArgs {
  const BiliPlayerRouteArgs({
    this.bvid = '',
    this.aid = 0,
    required this.cid,
    this.epId,
    this.title = '',
    this.cover = '',
    this.initialPosition = Duration.zero,
    this.initialQn,
    this.isBangumi = false,
    this.startupTrace,
  });

  final String bvid;
  final int aid;
  final int cid;
  final int? epId;
  final String title;
  final String cover;
  final Duration initialPosition;
  final int? initialQn;
  final bool isBangumi;
  final BiliPlaybackStartupTrace? startupTrace;
}

/// 独立全屏播放页（通过 `/bili/player` 打开或从详情页切换全屏）。
class BiliPlayerPage extends StatefulWidget {
  const BiliPlayerPage({
    super.key,
    required this.args,
    this.authService,
    this.toview,
    this.videoService,
    this.danmakuService,
    this.danmakuController,
    this.backendFactory,
    this.onOpenLogin,
  });

  final BiliPlayerRouteArgs args;
  final BiliAuthService? authService;
  final BiliToviewStore? toview;
  final BiliVideoService? videoService;
  final BiliDanmakuService? danmakuService;
  final PlayerDanmakuController? danmakuController;
  final BiliMediaPlayerBackend Function()? backendFactory;
  final VoidCallback? onOpenLogin;

  @override
  State<BiliPlayerPage> createState() => _BiliPlayerPageState();
}

class _BiliPlayerPageState extends State<BiliPlayerPage> {
  final GlobalKey<BiliPlayerViewState> _playerViewKey =
      GlobalKey<BiliPlayerViewState>();
  Duration _latestPosition = Duration.zero;
  int? _latestQn;

  @override
  void initState() {
    super.initState();
    _latestPosition = widget.args.initialPosition;
    _latestQn = widget.args.initialQn;
  }

  void _popWithProgress() {
    unawaited(
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge),
    );
    if (Navigator.of(context).canPop()) {
      final viewState = _playerViewKey.currentState;
      Navigator.of(context).pop(<String, dynamic>{
        'position': viewState?.currentPosition ?? _latestPosition,
        'qn': viewState?.currentQn ?? _latestQn,
        'playing': viewState?.isPlaying ?? true,
        'rate': viewState?.currentRate,
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          _popWithProgress();
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: BiliPlayerView(
            key: _playerViewKey,
            bvid: widget.args.bvid,
            aid: widget.args.aid,
            cid: widget.args.cid,
            epId: widget.args.epId,
            isBangumi: widget.args.isBangumi,
            title: widget.args.title,
            cover: widget.args.cover,
            initialPosition: widget.args.initialPosition,
            initialQn: widget.args.initialQn,
            isFullscreen: true,
            startupTrace: widget.args.startupTrace,
            authService: widget.authService,
            toview: widget.toview,
            videoService: widget.videoService,
            danmakuService: widget.danmakuService,
            danmakuController: widget.danmakuController,
            backendFactory: widget.backendFactory,
            onBack: _popWithProgress,
            onToggleFullscreen: _popWithProgress,
            onOpenLogin: widget.onOpenLogin,
            onPositionChanged: (pos) => _latestPosition = pos,
            onQualityChanged: (qn) => _latestQn = qn,
          ),
        ),
      ),
    );
  }
}

/// 可嵌入详情页顶部、也可全屏承载的 B 站视频播放器组件。
///
/// 弹幕渲染严格复用项目现有的 [PlayerDanmakuController] 与 `canvas_danmaku` 的 [canvas.DanmakuScreen]。
class BiliPlayerView extends StatefulWidget {
  const BiliPlayerView({
    super.key,
    this.bvid = '',
    this.aid = 0,
    required this.cid,
    this.epId,
    this.isBangumi = false,
    this.title = '',
    this.cover = '',
    this.initialPosition = Duration.zero,
    this.initialQn,
    this.isFullscreen = false,
    this.autoPlay = true,
    this.useDanmakuOverride,
    this.startupTrace,
    this.authService,
    this.toview,
    this.videoService,
    this.danmakuService,
    this.danmakuController,
    this.backendFactory,
    this.onBack,
    this.onToggleFullscreen,
    this.onOpenLogin,
    this.onPositionChanged,
    this.onQualityChanged,
  });

  final String bvid;
  final int aid;
  final int cid;
  final int? epId;
  final bool isBangumi;
  final String title;
  final String cover;
  final Duration initialPosition;
  final int? initialQn;
  final bool isFullscreen;
  final bool autoPlay;
  final bool? useDanmakuOverride;
  final BiliPlaybackStartupTrace? startupTrace;
  final BiliAuthService? authService;
  final BiliToviewStore? toview;
  final BiliVideoService? videoService;
  final BiliDanmakuService? danmakuService;
  final PlayerDanmakuController? danmakuController;
  final BiliMediaPlayerBackend Function()? backendFactory;
  final VoidCallback? onBack;
  final VoidCallback? onToggleFullscreen;
  final VoidCallback? onOpenLogin;
  final ValueChanged<Duration>? onPositionChanged;
  final ValueChanged<int>? onQualityChanged;

  @override
  State<BiliPlayerView> createState() => BiliPlayerViewState();
}

class BiliPlayerViewState extends State<BiliPlayerView> {
  static BiliPlayerViewState? _playbackOwner;
  static Future<void>? _pendingRelease;

  static const List<double> _speedPresets = <double>[
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    2.0,
  ];

  late final BiliAuthService _authService;
  late final BiliVideoService _videoService;
  late final BiliDanmakuService _danmakuService;
  late final PlayerDanmakuController _danmakuController;
  BiliMediaPlayerBackend? _activeBackend;
  ModalRoute<dynamic>? _route;
  bool _didInitializePlayback = false;
  final Set<Timer> _danmakuTimers = {};

  bool _ownsAuthService = false;
  final List<StreamSubscription<dynamic>> _subs =
      <StreamSubscription<dynamic>>[];
  StreamSubscription<void>? _biliSettingsSub;

  CancelToken? _playUrlCancelToken;
  CancelToken? _danmakuCancelToken;
  Timer? _hideControlsTimer;
  Timer? _failoverCooldownTimer;
  bool _inFailoverCooldown = false;

  BiliPlayUrlResult? _playUrlResult;
  BiliResolvedPlaybackSource? _resolvedSource;
  BiliPlaybackDiagnostic? _diagnostic;
  BiliPlaybackStartupTrace? _startupTrace;
  BiliPlayUrlCacheSource? _lastPlayUrlSource;
  bool _currentSourceFromCache = false;
  bool _didRetryStaleCache = false;

  bool _loadingStream = true;
  bool _playing = false;
  bool _buffering = false;
  bool _showControls = true;
  bool _draggingSlider = false;
  bool _degradeBannerDismissed = false;
  late bool _biliDanmakuEnabled;
  double _dragSliderSeconds = 0;

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration _buffer = Duration.zero;
  double _rate = 1.0;
  int? _selectedQn;
  int _lastEmittedDanmakuSecond = -1;
  int _loadGeneration = 0;
  final _openQueue = AsyncSerialQueue();
  bool _openingMedia = false;
  String? _deferredOpeningError;
  int _deferredOpeningErrorGeneration = -1;
  Duration? _pendingStartPosition;
  int _lastHandledErrorGeneration = -1;
  bool _lastAuthLoggedIn = false;
  bool _lastAuthVip = false;
  int _lastKnownMaxQualityCap = 0;
  AudioBoostMode _lastAudioBoostMode = AudioBoostMode.off;
  double _lastAudioBoostDb = 0.0;

  Duration get currentPosition => _pendingStartPosition ?? _position;
  int? get currentQn => _resolvedSource?.effectiveQn ?? _selectedQn;
  bool get isPlaying => _playing;
  double get currentRate => _rate;
  PlayerDanmakuController get danmakuController => _danmakuController;
  BiliPlaybackStartupTrace? get startupTrace => _startupTrace;
  BiliPlayUrlCacheSource? get lastPlayUrlSource => _lastPlayUrlSource;
  BiliResolvedPlaybackSource? get resolvedSource => _resolvedSource;
  int? get selectedAudioId => _resolvedSource?.audioId;
  String get selectedAudioSummary =>
      _resolvedSource?.audioDebugSummary ?? 'none';

  /// 自检输出快照：包含实际选中的音轨（id / codec / bandwidth）、声道下混、初始音量、音量增强档位与启动打点。
  Map<String, Object?> buildSelfCheckSnapshot() {
    final boostMode = GStorage.isSettingReady
        ? resolveAudioBoostMode()
        : AudioBoostMode.off;
    final boostDb = GStorage.isSettingReady ? resolveAudioBoostDb() : 0.0;
    return <String, Object?>{
      'videoKey': _traceVideoKey,
      'playUrlSource': _lastPlayUrlSource?.name ?? 'none',
      'effectiveQn': _resolvedSource?.effectiveQn,
      'audioId': _resolvedSource?.audioId,
      'audioCodecs': _resolvedSource?.audioCodecs ?? '',
      'audioBandwidth': _resolvedSource?.audioBandwidth ?? 0,
      'audioSummary': selectedAudioSummary,
      'audioChannels': 'stereo',
      'audioNormalizeDownmix': true,
      'volume': _activeBackend?.volume ?? 100.0,
      'audioBoostMode': boostMode.value,
      'audioBoostDb': boostDb,
      'warmedUp': _startupTrace?.playerWarmedUp ?? false,
      'firstFrameMs': _startupTrace?.firstFrameMs,
      'startupLog': _startupTrace?.formatLogLine() ?? '',
    };
  }

  String get _traceVideoKey {
    if (widget.isBangumi) {
      return 'ep:${widget.epId ?? 0}:cid:${widget.cid}';
    }
    final id = widget.bvid.isNotEmpty ? widget.bvid : 'av${widget.aid}';
    return '$id:${widget.cid}';
  }

  bool get _hasPlayback => _activeBackend != null;
  BiliMediaPlayerBackend get _backend => _activeBackend!;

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
    _videoService = widget.videoService ??
        _tryInject<BiliVideoService>() ??
        BiliVideoService(_authService.client, authService: _authService);
    _danmakuService = widget.danmakuService ??
        _tryInject<BiliDanmakuService>() ??
        BiliDanmakuService(_authService.client);
    _danmakuController = widget.danmakuController ??
        PlayerDanmakuController(
          isLocalPlayback: () => false,
          downloadController: _tryInject<DownloadController>(),
        );
    _selectedQn = widget.initialQn;
    _position = widget.initialPosition;
    _startupTrace =
        widget.startupTrace ?? BiliPlaybackStartupTrace(videoKey: _traceVideoKey);
    if (widget.initialPosition > Duration.zero) {
      _pendingStartPosition = widget.initialPosition;
    }
    _lastAuthLoggedIn = _authService.isLoggedIn;
    _lastAuthVip = _authService.isVip;
    _lastKnownMaxQualityCap =
        GStorage.tryGetSetting<int>(SettingsKeys.biliMaxQuality);
    _lastAudioBoostMode = GStorage.isSettingReady
        ? resolveAudioBoostMode()
        : AudioBoostMode.off;
    _lastAudioBoostDb = GStorage.isSettingReady ? resolveAudioBoostDb() : 0.0;
    _biliDanmakuEnabled = widget.useDanmakuOverride ??
        GStorage.tryGetSetting<bool>(SettingsKeys.biliUseDanmaku);
    if (!_biliDanmakuEnabled) {
      _danmakuController.setDanmakuEnabled(false);
    }
    _authService.addListener(_onAuthChanged);
    _biliSettingsSub = GStorage.tryWatchSettings(const [
      SettingsKeys.biliMaxQuality,
      SettingsKeys.biliUseDanmaku,
      SettingsKeys.audioBoostMode,
      SettingsKeys.audioBoostDb,
    ]).listen((_) => _onBiliSettingsChanged());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && !identical(route, _route)) {
      _route = route;
      // 路由弹出时立即停播，避免等退出动画结束才释放资源。
      unawaited(
        route.popped.then<void>((_) {
          if (mounted && identical(route, _route)) _releasePlayback();
        }),
      );
    }
    if (_didInitializePlayback) return;
    _didInitializePlayback = true;
    if (_activatePlayback() && _hasVideo) {
      unawaited(_loadVideoAndDanmaku(startAt: widget.initialPosition));
    }
  }

  bool get _hasVideo =>
      widget.cid > 0 || (widget.isBangumi && (widget.epId ?? 0) > 0);

  bool _activatePlayback() {
    if (!mounted || _route?.isCurrent == false) return false;
    if (_hasPlayback) return true;

    // 详情页可能继续留在路由栈中。新的播放页接管时主动释放旧会话。
    _playbackOwner?._releasePlayback();
    final backend = (widget.backendFactory ?? MediaKitBiliPlayerBackend.new)();
    _activeBackend = backend;
    _playbackOwner = this;
    _startupTrace?.markPageInit();
    _loadingStream = _hasVideo;
    _showControls = true;
    _buffering = false;
    _inFailoverCooldown = false;
    _draggingSlider = false;

    // 播放器预热：进入播放页即在后台初始化 Player / VideoController，与 playurl 请求并行。
    if (backend is BiliWarmablePlayerBackend) {
      final warmable = backend as BiliWarmablePlayerBackend;
      final previousRelease = _pendingRelease;
      _startupTrace?.markWarmUpStarted();
      unawaited(() async {
        if (previousRelease != null) {
          await previousRelease;
        }
        if (!mounted || !identical(_activeBackend, backend)) return;
        await warmable.warmUp();
      }());
    }

    _subs
      ..add(_backend.positionStream.listen(_onPositionUpdate))
      ..add(
        _backend.durationStream.listen((value) {
          if (!mounted) return;
          setState(() => _duration = value);
        }),
      )
      ..add(
        _backend.bufferStream.listen((value) {
          if (!mounted) return;
          setState(() => _buffer = value);
        }),
      )
      ..add(
        _backend.playingStream.listen((value) {
          if (!mounted) return;
          setState(() => _playing = value);
          if (value && !_buffering && !_loadingStream) {
            _recordFirstFrameIfReady();
          }
          if (_danmakuController.hasCanvasController) {
            if (value) {
              _danmakuController.canvasController.resume();
            } else {
              _danmakuController.canvasController.pause();
            }
          }
          if (value) {
            _scheduleAutoHideControls();
          }
        }),
      )
      ..add(
        _backend.bufferingStream.listen((value) {
          if (!mounted) return;
          setState(() => _buffering = value);
          if (!value && _playing && !_loadingStream) {
            _recordFirstFrameIfReady();
          }
        }),
      )
      ..add(_backend.errorStream.listen(_onBackendError));

    return true;
  }

  @override
  void didUpdateWidget(covariant BiliPlayerView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.useDanmakuOverride != widget.useDanmakuOverride) {
      _applyBiliDanmakuSetting(
        widget.useDanmakuOverride ??
            GStorage.tryGetSetting<bool>(SettingsKeys.biliUseDanmaku),
      );
    }
    final oldHasVideo = oldWidget.cid > 0 ||
        (oldWidget.isBangumi && (oldWidget.epId ?? 0) > 0);
    // 详情页补全同视频的辅助 ID（例如已有 bvid+cid 播放中，详情返回补全了 aid）不视为换视频。
    final sameUgcIdentityEnriched = !widget.isBangumi &&
        !oldWidget.isBangumi &&
        oldWidget.cid > 0 &&
        oldWidget.cid == widget.cid &&
        ((oldWidget.bvid.isNotEmpty &&
                oldWidget.bvid == widget.bvid &&
                oldWidget.aid <= 0) ||
            (oldWidget.aid > 0 &&
                oldWidget.aid == widget.aid &&
                oldWidget.bvid.isEmpty));
    final sameBangumiCidEnriched = widget.isBangumi &&
        oldWidget.isBangumi &&
        (oldWidget.epId ?? 0) > 0 &&
        oldWidget.epId == widget.epId &&
        oldWidget.cid <= 0 &&
        widget.cid > 0;
    if (sameBangumiCidEnriched) {
      if (_hasPlayback) {
        unawaited(_loadDanmaku());
      }
      return;
    }
    final videoChanged = !sameUgcIdentityEnriched &&
        (oldWidget.cid != widget.cid ||
            oldWidget.bvid != widget.bvid ||
            oldWidget.aid != widget.aid ||
            oldWidget.epId != widget.epId ||
            oldWidget.isBangumi != widget.isBangumi);
    if (videoChanged && _hasVideo) {
      // 详情首次补全 cid/epId 时沿用点击卡片传入的 startupTrace；切分P或换视频时新建打点。
      if (oldHasVideo) {
        _startupTrace = BiliPlaybackStartupTrace(videoKey: _traceVideoKey)
          ..markPageInit();
      }
      _degradeBannerDismissed = false;
      _resolvedSource = null;
      _playUrlResult = null;
      _lastPlayUrlSource = null;
      _currentSourceFromCache = false;
      _didRetryStaleCache = false;
      _position = widget.initialPosition;
      _duration = Duration.zero;
      _pendingStartPosition = _position > Duration.zero ? _position : null;
      if (_hasPlayback) {
        unawaited(_loadVideoAndDanmaku(startAt: widget.initialPosition));
      }
    }
  }

  void _releasePlayback({bool rebuild = true}) {
    final backend = _activeBackend;
    if (backend == null) return;
    _activeBackend = null;
    _playbackOwner = null;
    _loadGeneration++;
    _position = currentPosition;
    _pendingStartPosition = null;
    _playing = false;
    _hideControlsTimer?.cancel();
    _failoverCooldownTimer?.cancel();
    _cancelInFlight();
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _subs.clear();
    if (_danmakuController.hasCanvasController) {
      _danmakuController.canvasController.pause();
    }
    _danmakuController.detachCanvasController();
    _clearDanmaku();
    _danmakuController.finishDanmakuLoad(disableDanmaku: true);

    final previousRelease = _pendingRelease;
    final release = _openQueue.run(() async {
      await previousRelease;
      try {
        try {
          await backend.stop();
        } finally {
          await backend.dispose();
        }
      } catch (_) {
        KazumiLogger().w('B 站播放器释放失败');
      }
    });
    _pendingRelease = release;
    unawaited(
      release.whenComplete(() {
        if (identical(_pendingRelease, release)) _pendingRelease = null;
      }),
    );

    if (rebuild) {
      // 接管可能发生在另一页构建期间，帧末再刷新旧页 UI。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_hasPlayback) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _releasePlayback(rebuild: false);
    unawaited(_biliSettingsSub?.cancel());
    _authService.removeListener(_onAuthChanged);
    if (_ownsAuthService) {
      _authService.dispose();
    }
    super.dispose();
  }

  /// 供外部容器（如切换全屏页前）主动暂停播放。
  Future<void> pausePlayback() async {
    if (_hasPlayback) await _backend.pause();
  }

  /// 从全屏页返回后同步进度、倍速、播放状态并按需切换清晰度。
  Future<void> syncFromFullscreen({
    Duration? position,
    int? qn,
    bool? playing,
    double? rate,
  }) async {
    final needsNewBackend = !_hasPlayback;
    if (!_hasVideo || !_activatePlayback()) return;
    final backend = _backend;
    if (needsNewBackend) {
      // 全屏页已接管并释放旧后端，从返回进度用新后端续播同一个视频。
      _rate = rate ?? _rate;
      _selectedQn = qn ?? _selectedQn;
      await backend.setRate(_rate);
      if (!_hasPlayback || !identical(_backend, backend)) return;
      unawaited(_loadDanmaku());
      await _loadPlayUrl(
        preferredQn: _selectedQn,
        startAt: position ?? currentPosition,
        autoPlay: playing ?? true,
      );
      return;
    }
    if (rate != null && (rate - _rate).abs() > 0.01) {
      setState(() => _rate = rate);
      await backend.setRate(rate);
      if (!_hasPlayback || !identical(_backend, backend)) return;
      if (_biliDanmakuEnabled && _danmakuController.hasCanvasController) {
        _danmakuController.updateDanmakuSpeed(rate);
      }
    }
    if (qn != null && qn != currentQn) {
      await _loadPlayUrl(
        preferredQn: qn,
        startAt: position ?? currentPosition,
        autoPlay: playing,
      );
      return;
    }
    if (position != null &&
        (position - currentPosition).abs() > const Duration(seconds: 1)) {
      await _seekTo(position);
    }
    if (_hasPlayback && identical(_backend, backend)) {
      await ((playing ?? true) ? backend.play() : backend.pause());
    }
  }

  void _onAuthChanged() {
    if (!mounted) return;
    final nextLoggedIn = _authService.isLoggedIn;
    final nextVip = _authService.isVip;
    final authUpgradedOrChanged =
        nextLoggedIn != _lastAuthLoggedIn || nextVip != _lastAuthVip;
    _lastAuthLoggedIn = nextLoggedIn;
    _lastAuthVip = nextVip;
    setState(() {});
    if (authUpgradedOrChanged && _hasVideo) {
      _degradeBannerDismissed = false;
      _videoService.clearPlayUrlCache();
      if (nextLoggedIn) {
        _selectedQn = null;
      }
      unawaited(
        _loadPlayUrl(
          preferredQn: _selectedQn,
          startAt: currentPosition,
          forceRefresh: true,
        ),
      );
    }
  }

  void _onBiliSettingsChanged() {
    if (!mounted) return;
    if (widget.useDanmakuOverride == null) {
      final nextDanmaku =
          GStorage.tryGetSetting<bool>(SettingsKeys.biliUseDanmaku);
      _applyBiliDanmakuSetting(nextDanmaku);
    }
    final nextBoostMode = GStorage.isSettingReady
        ? resolveAudioBoostMode()
        : AudioBoostMode.off;
    final nextBoostDb = GStorage.isSettingReady ? resolveAudioBoostDb() : 0.0;
    if (nextBoostMode != _lastAudioBoostMode ||
        (nextBoostDb - _lastAudioBoostDb).abs() > 0.001) {
      _lastAudioBoostMode = nextBoostMode;
      _lastAudioBoostDb = nextBoostDb;
      final backend = _activeBackend;
      if (backend is BiliAudioBoostBackend) {
        unawaited((backend as BiliAudioBoostBackend).applyAudioBoost());
      }
    }
    final maxQualityCap =
        GStorage.tryGetSetting<int>(SettingsKeys.biliMaxQuality);
    if (maxQualityCap != _lastKnownMaxQualityCap) {
      _lastKnownMaxQualityCap = maxQualityCap;
      final activeQn = currentQn;
      if (maxQualityCap > 0 && activeQn != null && activeQn > maxQualityCap) {
        _selectedQn = maxQualityCap;
        unawaited(
          _loadPlayUrl(preferredQn: maxQualityCap, startAt: currentPosition),
        );
      } else if (maxQualityCap == 0 ||
          (activeQn != null && maxQualityCap > activeQn)) {
        // 上限调高或恢复自动后，允许后续选集不再被钉在旧上限。
        _selectedQn = null;
      }
    }
  }

  void _applyBiliDanmakuSetting(bool enabled) {
    if (enabled == _biliDanmakuEnabled) return;
    if (!enabled) {
      if (_danmakuCancelToken != null && !_danmakuCancelToken!.isCancelled) {
        _danmakuCancelToken!.cancel('danmaku_disabled');
      }
      _clearDanmaku();
      _danmakuController.detachCanvasController();
      _danmakuController.setDanmakuEnabled(false);
      _lastEmittedDanmakuSecond = -1;
      if (mounted) {
        setState(() => _biliDanmakuEnabled = false);
      }
    } else {
      if (mounted) {
        setState(() => _biliDanmakuEnabled = true);
      }
      if (widget.cid > 0) {
        unawaited(_loadDanmaku());
      }
    }
  }

  void _cancelInFlight() {
    if (_playUrlCancelToken != null && !_playUrlCancelToken!.isCancelled) {
      _playUrlCancelToken!.cancel('cancelled');
    }
    if (_danmakuCancelToken != null && !_danmakuCancelToken!.isCancelled) {
      _danmakuCancelToken!.cancel('cancelled');
    }
  }

  Future<void> _loadVideoAndDanmaku({Duration startAt = Duration.zero}) async {
    unawaited(_loadDanmaku());
    await _loadPlayUrl(preferredQn: _selectedQn, startAt: startAt);
  }

  Future<void> _loadPlayUrl({
    int? preferredQn,
    Duration startAt = Duration.zero,
    bool? autoPlay,
    bool forceRefresh = false,
  }) async {
    if (!_hasPlayback) return;
    final generation = ++_loadGeneration;
    if (_playUrlCancelToken != null && !_playUrlCancelToken!.isCancelled) {
      _playUrlCancelToken!.cancel('superseded');
    }
    final token = CancelToken();
    _playUrlCancelToken = token;

    final isLoggedIn = _authService.isLoggedIn;
    final isVip = _authService.isVip;
    final maxQualitySetting =
        GStorage.tryGetSetting<int>(SettingsKeys.biliMaxQuality);
    var requestedQn = preferredQn ??
        (maxQualitySetting > 0 ? maxQualitySetting : null);
    // 严格遵守清晰度上限：例如设置 720P(64) 时，绝不向接口请求 1080P(80)。
    if (maxQualitySetting > 0 &&
        requestedQn != null &&
        requestedQn > maxQualitySetting) {
      requestedQn = maxQualitySetting;
    }

    setState(() {
      _loadingStream = true;
      _diagnostic = null;
    });

    try {
      final fetched = widget.isBangumi
          ? await _videoService.fetchBangumiPlayUrlCached(
              epId: widget.epId,
              cid: widget.cid > 0 ? widget.cid : null,
              aid: widget.aid > 0 ? widget.aid : null,
              preferredQn: requestedQn,
              maxQualityCap: maxQualitySetting,
              forceRefresh: forceRefresh,
              cancelToken: token,
            )
          : await _videoService.fetchPlayUrlCached(
              bvid: widget.bvid.isNotEmpty ? widget.bvid : null,
              aid: widget.aid > 0 ? widget.aid : null,
              cid: widget.cid,
              preferredQn: requestedQn,
              maxQualityCap: maxQualitySetting,
              forceRefresh: forceRefresh,
              cancelToken: token,
            );

      if (!mounted || token.isCancelled || generation != _loadGeneration) {
        return;
      }

      final result = fetched.result;
      final resolved = BiliPlaybackResolver.resolve(
        result,
        isLoggedIn: isLoggedIn,
        isVip: isVip,
        preferredQn: requestedQn,
        maxQualitySetting: maxQualitySetting,
      );

      _lastPlayUrlSource = fetched.source;
      _currentSourceFromCache = fetched.fromCache;
      if (!fetched.fromCache) {
        _didRetryStaleCache = false;
      }
      _startupTrace?.markPlayUrlReady(
        cacheHit: fetched.source == BiliPlayUrlCacheSource.memoryCache,
        inFlightJoined:
            fetched.source == BiliPlayUrlCacheSource.inFlightPrefetch,
      );
      _startupTrace?.recordSelectedAudio(
        audioId: resolved.audioId,
        codecs: resolved.audioCodecs,
        bandwidth: resolved.audioBandwidth,
      );
      KazumiLogger().i(
        'BiliPlayer: resolved stream qn=${resolved.effectiveQn} '
        'source=${fetched.source.name} ${resolved.audioDebugSummary}',
      );

      setState(() {
        _playUrlResult = result;
        _resolvedSource = resolved;
        _selectedQn = resolved.effectiveQn;
        _diagnostic = null;
      });
      widget.onQualityChanged?.call(resolved.effectiveQn);

      await _openResolvedSource(
        resolved,
        startAt: startAt,
        generation: generation,
        autoPlay: autoPlay,
      );
    } catch (e) {
      if (!mounted || token.isCancelled || generation != _loadGeneration) {
        return;
      }
      _openingMedia = false;
      final diagnostic = BiliPlaybackDiagnostic.classify(
        e,
        isLoggedIn: isLoggedIn,
        isVip: isVip,
        extraSecrets: _authService.client.currentCredentials.secretValues,
      );
      setState(() {
        _loadingStream = false;
        _diagnostic = diagnostic;
      });
    }
  }

  bool _shouldRetryStaleCache(BiliPlaybackDiagnostic diagnostic) {
    if (!_currentSourceFromCache || _didRetryStaleCache) {
      return false;
    }
    return diagnostic.kind == BiliPlaybackErrorKind.http403 ||
        diagnostic.kind == BiliPlaybackErrorKind.http404 ||
        diagnostic.kind == BiliPlaybackErrorKind.streamUnavailable;
  }

  void _retryAfterStaleCache(BiliPlaybackDiagnostic diagnostic) {
    _didRetryStaleCache = true;
    _currentSourceFromCache = false;
    _videoService.invalidatePlayUrlCache(
      isBangumi: widget.isBangumi,
      bvid: widget.bvid.isNotEmpty ? widget.bvid : null,
      aid: widget.aid > 0 ? widget.aid : null,
      epId: widget.epId,
      cid: widget.cid,
    );
    KazumiLogger().w(
      'BiliPlayer: cached playurl rejected (${diagnostic.kind.name}), '
      'invalidating cache and refetching fresh playurl',
    );
    unawaited(
      _loadPlayUrl(
        preferredQn: _selectedQn,
        startAt: currentPosition,
        forceRefresh: true,
      ),
    );
  }

  void _recordFirstFrameIfReady() {
    final trace = _startupTrace;
    if (trace != null && trace.markFirstFrame()) {
      KazumiLogger().i(trace.formatLogLine());
    }
  }

  Future<void> _openResolvedSource(
    BiliResolvedPlaybackSource source, {
    Duration startAt = Duration.zero,
    required int generation,
    bool? autoPlay,
  }) {
    if (!mounted || generation != _loadGeneration) {
      return Future<void>.value();
    }
    final previousRelease = _pendingRelease;
    return _openQueue.run(() async {
      // 新页的开流必须排在旧后端的 stop/dispose 之后。
      await previousRelease;
      if (!_hasPlayback || generation != _loadGeneration) {
        return;
      }
      final backend = _backend;
      _openingMedia = true;
      _deferredOpeningError = null;
      _deferredOpeningErrorGeneration = -1;
      _pendingStartPosition = startAt > Duration.zero ? startAt : null;
      try {
        // 先静默开流，等待过程中若已被接管或退出，旧视频不会开始播放。
        await backend.openMedia(
          source.toOpenRequest(start: startAt, autoPlay: false),
        );
        if (_hasPlayback &&
            generation == _loadGeneration &&
            (autoPlay ?? widget.autoPlay)) {
          await backend.play();
        }
        _openingMedia = false;
        if (generation != _loadGeneration) {
          // 同一页切流时，停掉刚被取代的流；跨页接管由释放队列处理。
          if (identical(backend, _activeBackend)) {
            try {
              await backend.stop();
            } catch (_) {}
          }
          return;
        }
        // 若 openMedia/play 期间 media_kit 已异步上报快速 403/404，立即转交错误处理器（触发过期缓存自动重拉）。
        final deferredError = _deferredOpeningError;
        final deferredGen = _deferredOpeningErrorGeneration;
        _deferredOpeningError = null;
        _deferredOpeningErrorGeneration = -1;
        if (deferredError != null && deferredGen == generation) {
          _onBackendError(deferredError);
          return;
        }
        setState(() {
          _loadingStream = false;
          _diagnostic = null;
        });
        _startupTrace?.markOpenDone();
        if (_playing && !_buffering) {
          _recordFirstFrameIfReady();
        }
        _scheduleAutoHideControls();
      } catch (e) {
        if (!mounted || generation != _loadGeneration) {
          _openingMedia = false;
          return;
        }
        _openingMedia = false;
        final diagnostic = BiliPlaybackDiagnostic.classify(
          e,
          isLoggedIn: _authService.isLoggedIn,
          isVip: _authService.isVip,
          extraSecrets: _authService.client.currentCredentials.secretValues,
        );
        if (_shouldRetryStaleCache(diagnostic)) {
          _retryAfterStaleCache(diagnostic);
          return;
        }
        setState(() {
          _loadingStream = false;
          _diagnostic = diagnostic;
        });
      }
    });
  }

  void _onBackendError(String rawError) {
    if (!mounted) return;
    if (_openingMedia) {
      // openMedia 期间暂存首条异步错误，待 open 结束后立即派发，既防错误风暴又不丢快速 403/404。
      if (_deferredOpeningErrorGeneration != _loadGeneration) {
        _deferredOpeningError = rawError;
        _deferredOpeningErrorGeneration = _loadGeneration;
      }
      return;
    }
    // 同一次 403 故障引发的短时错误风暴只处理一次，避免瞬间打穿全部备用线路。
    if (_inFailoverCooldown ||
        _lastHandledErrorGeneration == _loadGeneration) {
      return;
    }
    final current = _resolvedSource;
    final diagnostic = BiliPlaybackDiagnostic.classify(
      rawError,
      isLoggedIn: _authService.isLoggedIn,
      isVip: _authService.isVip,
      extraSecrets: _authService.client.currentCredentials.secretValues,
    );
    // 命中缓存但 CDN 签名链接已过期（403/404/不可用）时，自动失效缓存并拉取全新 playurl 重试一次。
    if (_shouldRetryStaleCache(diagnostic)) {
      _lastHandledErrorGeneration = _loadGeneration;
      _retryAfterStaleCache(diagnostic);
      return;
    }
    // 遇到 403/线路不可用且存在备用节点时，自动切一次备用 CDN 线路。
    if (current != null &&
        current.hasNextBackupLine &&
        (diagnostic.kind == BiliPlaybackErrorKind.http403 ||
            diagnostic.kind == BiliPlaybackErrorKind.streamUnavailable)) {
      final backup = current.nextBackupLine();
      if (backup != null) {
        _lastHandledErrorGeneration = _loadGeneration;
        _inFailoverCooldown = true;
        _failoverCooldownTimer?.cancel();
        _failoverCooldownTimer = Timer(const Duration(milliseconds: 250), () {
          _inFailoverCooldown = false;
        });
        final nextGeneration = ++_loadGeneration;
        if (_playUrlCancelToken != null && !_playUrlCancelToken!.isCancelled) {
          _playUrlCancelToken!.cancel('failover');
        }
        final resumeAt = currentPosition;
        KazumiLogger().i('BiliPlayer: switching to backup CDN stream node');
        setState(() {
          _resolvedSource = backup;
          _loadingStream = true;
          _diagnostic = null;
        });
        unawaited(
          _openResolvedSource(
            backup,
            startAt: resumeAt,
            generation: nextGeneration,
          ),
        );
        return;
      }
    }

    _lastHandledErrorGeneration = _loadGeneration;
    setState(() {
      _loadingStream = false;
      _diagnostic = diagnostic;
    });
  }

  Future<void> _switchBackupLine() async {
    if (!_hasPlayback) return;
    final resumeAt = currentPosition;
    final current = _resolvedSource;
    if (current == null) {
      await _loadPlayUrl(
        preferredQn: _selectedQn,
        startAt: resumeAt,
        forceRefresh: true,
      );
      return;
    }
    final next = current.nextBackupLine();
    if (next == null) {
      // 无更多备用节点时重新拉取 playurl 刷新签名链接（绕过旧缓存）。
      await _loadPlayUrl(
        preferredQn: _selectedQn,
        startAt: resumeAt,
        forceRefresh: true,
      );
      return;
    }
    final nextGeneration = ++_loadGeneration;
    if (_playUrlCancelToken != null && !_playUrlCancelToken!.isCancelled) {
      _playUrlCancelToken!.cancel('manual_switch_line');
    }
    setState(() {
      _resolvedSource = next;
      _loadingStream = true;
      _diagnostic = null;
    });
    await _openResolvedSource(
      next,
      startAt: resumeAt,
      generation: nextGeneration,
    );
  }

  Future<void> _loadDanmaku() async {
    if (!_hasPlayback) return;
    if (_danmakuCancelToken != null && !_danmakuCancelToken!.isCancelled) {
      _danmakuCancelToken!.cancel('superseded');
    }
    _clearDanmaku();
    _lastEmittedDanmakuSecond = -1;
    if (widget.cid <= 0) return;

    final bool enableDanmaku = widget.useDanmakuOverride ??
        GStorage.tryGetSetting<bool>(SettingsKeys.biliUseDanmaku);

    // 开关关闭时彻底不发起 B 站弹幕网络请求，并保持弹幕关闭。
    if (!enableDanmaku) {
      _danmakuController.setDanmakuEnabled(false);
      if (_biliDanmakuEnabled && mounted) {
        setState(() => _biliDanmakuEnabled = false);
      }
      return;
    }

    final token = CancelToken();
    _danmakuCancelToken = token;
    _danmakuController.beginDanmakuLoad();

    try {
      final entries = await _danmakuService.fetchDanmakuEntries(
        widget.cid,
        cancelToken: token,
      );
      if (!mounted || token.isCancelled || !_biliDanmakuEnabled) return;
      _danmakuController.applyDanmakuLoad(
        DanmakuLoadResult.success(
          danmakus: entries,
          bangumiID: widget.cid,
        ),
        enableDanmaku: true,
      );
    } catch (e) {
      if (!mounted || token.isCancelled) return;
      KazumiLogger().w(
        'BiliPlayer: failed to load Bili XML danmaku',
        error: redactBiliSecrets(
          e.toString(),
          _authService.client.currentCredentials.secretValues,
        ),
      );
      _danmakuController.finishDanmakuLoad(disableDanmaku: false);
    }
  }

  void _onPositionUpdate(Duration value) {
    if (!mounted) return;
    // media_kit.open() 内部 stop(open: true) 会先发射一次 Duration.zero，
    // 在带 startAt 切换清晰度/备用线路或全屏刚打开时忽略该瞬态归零，避免覆盖真实播放进度。
    if (value == Duration.zero &&
        (_openingMedia || _pendingStartPosition != null)) {
      return;
    }
    if (value > Duration.zero) {
      _pendingStartPosition = null;
      if (!_loadingStream && !_buffering) {
        _recordFirstFrameIfReady();
      }
    }
    if (!_draggingSlider) {
      setState(() => _position = value);
    } else {
      _position = value;
    }
    widget.onPositionChanged?.call(value);
    _emitDanmakusForPosition(value);
  }

  void _emitDanmakusForPosition(Duration position) {
    if (!_biliDanmakuEnabled ||
        !_playing ||
        _buffering ||
        !_danmakuController.danmakuOn ||
        !_danmakuController.hasCanvasController) {
      return;
    }
    final resolvedSecond = _danmakuController.resolveDanmakuSecond(position);
    if (resolvedSecond == null || resolvedSecond == _lastEmittedDanmakuSecond) {
      return;
    }
    _lastEmittedDanmakuSecond = resolvedSecond;

    final danmakus = _danmakuController.danmakusForPlaybackPosition(position);
    if (danmakus.isEmpty) return;

    final generation = _danmakuController.scheduledDanmakuGeneration;
    final danmakuColor = GStorage.tryGetSetting(SettingsKeys.danmakuColor);
    for (var i = 0; i < danmakus.length; i++) {
      final entry = danmakus[i];
      final delay = DanmakuTimeline.staggerDelayMilliseconds(
        index: i,
        total: danmakus.length,
      );
      final color = danmakuColor ? entry.color : Colors.white;
      late final Timer timer;
      timer = Timer(Duration(milliseconds: delay), () {
        _danmakuTimers.remove(timer);
        if (!mounted ||
            !_hasPlayback ||
            !_playing ||
            _buffering ||
            !_danmakuController.danmakuOn ||
            !_danmakuController.hasCanvasController ||
            _danmakuController.scheduledDanmakuGeneration != generation) {
          return;
        }
        _danmakuController.canvasController.addDanmaku(
          canvas.DanmakuContentItem(
            entry.message,
            color: color,
            type: _toCanvasDanmakuType(entry),
          ),
        );
      });
      _danmakuTimers.add(timer);
    }
  }

  void _clearDanmaku() {
    for (final timer in _danmakuTimers) {
      timer.cancel();
    }
    _danmakuTimers.clear();
    _danmakuController.clearAndInvalidateScheduledDanmakus();
  }

  canvas.DanmakuItemType _toCanvasDanmakuType(DanmakuEntry entry) {
    if (entry.type == 4) return canvas.DanmakuItemType.bottom;
    if (entry.type == 5) return canvas.DanmakuItemType.top;
    return canvas.DanmakuItemType.scroll;
  }

  void _toggleDanmaku() {
    if (!_hasPlayback) return;
    final next = !_danmakuController.danmakuOn;
    _danmakuController.setDanmakuEnabled(next);
    if (!next) {
      _clearDanmaku();
    } else {
      _lastEmittedDanmakuSecond = -1;
    }
    setState(() {});
  }

  Future<void> _seekTo(Duration target) async {
    if (!_hasPlayback) return;
    final maxMs = _duration.inMilliseconds;
    final clampedMs = maxMs > 0
        ? target.inMilliseconds.clamp(0, maxMs)
        : (target.inMilliseconds < 0 ? 0 : target.inMilliseconds);
    final next = Duration(milliseconds: clampedMs);
    _pendingStartPosition = null;
    _clearDanmaku();
    _lastEmittedDanmakuSecond = -1;
    setState(() {
      _position = next;
    });
    await _backend.seek(next);
  }

  Future<void> _openQualityPicker() async {
    final options = _playUrlResult?.qualityOptions ??
        <BiliQualityOption>[
          BiliQualityOption.forQn(BiliQualityOption.qn4k),
          BiliQualityOption.forQn(BiliQualityOption.qn1080p),
          BiliQualityOption.forQn(BiliQualityOption.qn720p),
          BiliQualityOption.forQn(BiliQualityOption.qn480p),
          BiliQualityOption.forQn(BiliQualityOption.qn360p),
        ];
    final maxQualitySetting =
        GStorage.tryGetSetting<int>(SettingsKeys.biliMaxQuality);
    final picked = await showBiliQualitySheet(
      context: context,
      options: options,
      currentQn: currentQn ?? BiliQualityOption.qn480p,
      isLoggedIn: _authService.isLoggedIn,
      isVip: _authService.isVip,
      maxQualitySetting: maxQualitySetting > 0 ? maxQualitySetting : null,
      onOpenLogin: _openLogin,
    );
    if (picked == null || !mounted || picked == currentQn) return;
    _selectedQn = picked;
    _degradeBannerDismissed = false;
    await _loadPlayUrl(preferredQn: picked, startAt: currentPosition);
  }

  Future<void> _cycleSpeed() async {
    if (!_hasPlayback) return;
    final backend = _backend;
    final currentIdx = _speedPresets.indexWhere(
      (s) => (s - _rate).abs() < 0.01,
    );
    final nextRate = _speedPresets[(currentIdx + 1) % _speedPresets.length];
    setState(() => _rate = nextRate);
    await backend.setRate(nextRate);
    if (!_hasPlayback || !identical(_backend, backend)) return;
    if (_biliDanmakuEnabled && _danmakuController.hasCanvasController) {
      _danmakuController.updateDanmakuSpeed(nextRate);
    }
    if (mounted) {
      KazumiDialog.showToast(
        context: context,
        message: '播放倍速 ${nextRate}x',
      );
    }
  }

  void _openLogin() {
    if (widget.onOpenLogin != null) {
      widget.onOpenLogin!();
      return;
    }
    context.pushNamed('/bili/login');
  }

  void _toggleControls() {
    setState(() {
      _showControls = !_showControls;
    });
    if (_showControls) {
      _scheduleAutoHideControls();
    } else {
      _hideControlsTimer?.cancel();
    }
  }

  void _togglePlayback() {
    if (_hasPlayback && !_loadingStream) unawaited(_backend.playOrPause());
  }

  void _scheduleAutoHideControls() {
    _hideControlsTimer?.cancel();
    if (!_playing || _diagnostic != null) return;
    _hideControlsTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _playing && !_draggingSlider && _diagnostic == null) {
        setState(() => _showControls = false);
      }
    });
  }

  canvas.DanmakuOption _buildDanmakuOption(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).shortestSide < 600;
    final fontSize = GStorage.tryGetSetting(
      SettingsKeys.danmakuFontSize,
      context: SettingContext(compactLayout: compact),
    );
    final border = GStorage.tryGetSetting(SettingsKeys.danmakuBorder);
    final borderSize = GStorage.tryGetSetting(SettingsKeys.danmakuBorderSize);
    final useSystemFont =
        GStorage.tryGetSetting<bool>(SettingsKeys.useSystemFont);

    // 注意：SettingsKeys.danmakuTop/Scroll/Bottom 为「显示」开关，canvas_danmaku 需要「隐藏」标志，必须取反。
    return canvas.DanmakuOption(
      hideTop: !GStorage.tryGetSetting(SettingsKeys.danmakuTop),
      hideScroll: !GStorage.tryGetSetting(SettingsKeys.danmakuScroll),
      hideBottom: !GStorage.tryGetSetting(SettingsKeys.danmakuBottom),
      area: GStorage.tryGetSetting(SettingsKeys.danmakuArea),
      opacity: GStorage.tryGetSetting(SettingsKeys.danmakuOpacity),
      fontSize: fontSize,
      duration: GStorage.tryGetSetting(SettingsKeys.danmakuDuration),
      lineHeight: GStorage.tryGetSetting(SettingsKeys.danmakuLineHeight),
      strokeWidth: border ? borderSize : 0.0,
      fontWeight: GStorage.tryGetSetting(SettingsKeys.danmakuFontWeight),
      massiveMode: GStorage.tryGetSetting(SettingsKeys.danmakuMassive),
      fontFamily: useSystemFont ? null : customAppFontFamily,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final degradeReason = _resolvedSource?.degradeReason;
    final showDegradeBanner =
        _hasPlayback &&
        degradeReason != null &&
        degradeReason.isNotEmpty &&
        !_degradeBannerDismissed &&
        _diagnostic == null;

    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 1. 视频画面层：激活播放后立即挂载 Video surface 配合预热；流就绪前叠加半透明封面占位。
          if (_hasPlayback) _backend.buildVideoSurface(context),
          if ((!_hasPlayback || _resolvedSource == null) &&
              widget.cover.isNotEmpty)
            Opacity(
              opacity: 0.45,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  return NetworkImgLayer(
                    src: widget.cover,
                    width: constraints.maxWidth,
                    height: constraints.maxHeight,
                    borderRadius: BorderRadius.zero,
                  );
                },
              ),
            ),

          // 2. 弹幕渲染层：仅在「使用 B 站弹幕」开启时挂载，严格复用 PlayerDanmakuController + canvas_danmaku。
          if (_hasPlayback && _biliDanmakuEnabled)
            Positioned.fill(
              child: IgnorePointer(
                child: canvas.DanmakuScreen(
                  key: const ValueKey<String>('bili_player_danmaku_screen'),
                  createdController: (canvas.DanmakuController controller) {
                    _danmakuController.canvasController = controller;
                    if (!_playing) controller.pause();
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (!mounted ||
                          !_hasPlayback ||
                          !_biliDanmakuEnabled ||
                          !_danmakuController.hasCanvasController) {
                        return;
                      }
                      _danmakuController.updateDanmakuSpeed(_rate);
                    });
                  },
                  option: _buildDanmakuOption(context),
                ),
              ),
            ),

          // 3. 点击交互层（单击显隐控制条，双击播放/暂停）。
          if (_hasPlayback)
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: _toggleControls,
                onDoubleTap: _togglePlayback,
              ),
            )
          else if (_hasVideo)
            Center(
              child: IconButton(
                tooltip: '继续播放',
                onPressed: () {
                  if (!_hasPlayback) unawaited(syncFromFullscreen());
                },
                icon: const Icon(Icons.play_circle_fill_rounded),
                color: Colors.white,
                iconSize: 48,
              ),
            ),

          // 4. 加载/缓冲指示。
          if (_hasPlayback &&
              (_loadingStream || _buffering) &&
              _diagnostic == null)
            const Center(child: CircularProgressIndicator(color: Colors.white)),

          // 5. 清晰度降级轻提示条（未登录 480P / 非大会员降级时明确告知原因）。
          if (showDegradeBanner)
            Positioned(
              left: 10,
              right: 10,
              top: _showControls ? 44 : 10,
              child: Material(
                key: const ValueKey<String>('bili_player_degrade_banner'),
                color: Colors.black.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.info_outline_rounded,
                        size: 16,
                        color: Colors.amberAccent,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          degradeReason,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: Colors.white,
                          ),
                        ),
                      ),
                      if (!_authService.isLoggedIn)
                        TextButton(
                          onPressed: _openLogin,
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.amberAccent,
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                          ),
                          child: const Text('去登录'),
                        ),
                      IconButton(
                        tooltip: '关闭提示',
                        visualDensity: VisualDensity.compact,
                        onPressed: () =>
                            setState(() => _degradeBannerDismissed = true),
                        icon: const Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: Colors.white70,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // 6. 可诊断错误遮罩（403 / 404 / 需要登录 / 需要大会员 / 线路不可用）。
          if (_hasPlayback && _diagnostic != null)
            Positioned.fill(
              child: _buildDiagnosticOverlay(context, _diagnostic!, colors),
            ),

          // 7. 播放器上下控制栏。
          if (!_hasPlayback || (_showControls && _diagnostic == null)) ...[
            _buildTopBar(context),
            if (_hasPlayback) _buildBottomBar(context),
          ],
        ],
      ),
    );
  }

  Widget _buildTopBar(BuildContext context) {
    final source = _resolvedSource;
    return Positioned(
      left: 0,
      right: 0,
      top: 0,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xB3000000), Colors.transparent],
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Row(
            children: [
              if (widget.onBack != null)
                IconButton(
                  tooltip: '返回',
                  onPressed: widget.onBack,
                  icon: const Icon(
                    Icons.arrow_back_rounded,
                    color: Colors.white,
                  ),
                ),
              Expanded(
                child: Text(
                  widget.title.isNotEmpty ? widget.title : widget.bvid,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (widget.toview != null && !widget.isBangumi &&
                  (widget.aid > 0 || widget.bvid.isNotEmpty))
                BiliToviewButton(
                  store: widget.toview!,
                  onLogin: _openLogin,
                  color: Colors.white,
                  video: BiliVideoSummary(
                    aid: widget.aid,
                    bvid: widget.bvid,
                    cid: widget.cid,
                    title: widget.title,
                    cover: widget.cover,
                    duration: _duration.inSeconds,
                    pubdate: 0,
                    owner: const BiliOwner(mid: 0, name: ''),
                    stat: const BiliVideoStat(),
                  ),
                ),
              if (_hasPlayback && source != null)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      source.isDash ? 'DASH' : 'DURL',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: Colors.white,
                        fontSize: 10,
                      ),
                    ),
                  ),
                ),
              if (_hasPlayback)
                IconButton(
                  key: const ValueKey<String>('bili_player_switch_line'),
                  tooltip: '切换线路 / 刷新流',
                  onPressed: () => unawaited(_switchBackupLine()),
                  icon: const Icon(
                    Icons.swap_horiz_rounded,
                    color: Colors.white,
                    size: 20,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBottomBar(BuildContext context) {
    final totalSeconds =
        _duration.inSeconds > 0 ? _duration.inSeconds.toDouble() : 1.0;
    final currentSeconds = _draggingSlider
        ? _dragSliderSeconds.clamp(0.0, totalSeconds)
        : _position.inSeconds.toDouble().clamp(0.0, totalSeconds);
    final qualityLabel =
        _resolvedSource?.effectiveQualityLabel ??
        BiliQualityOption.forQn(currentQn ?? BiliQualityOption.qn480p)
            .description;

    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [Color(0xCC000000), Colors.transparent],
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 12, 8, 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Text(
                    formatBiliDuration(currentSeconds.round()),
                    style: const TextStyle(color: Colors.white, fontSize: 11),
                  ),
                  Expanded(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 2.6,
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 6,
                        ),
                        overlayShape: const RoundSliderOverlayShape(
                          overlayRadius: 12,
                        ),
                      ),
                      child: Slider(
                        value: currentSeconds,
                        secondaryTrackValue: _buffer.inSeconds
                            .toDouble()
                            .clamp(0.0, totalSeconds),
                        min: 0,
                        max: totalSeconds,
                        activeColor: Theme.of(context).colorScheme.primary,
                        inactiveColor: Colors.white30,
                        onChangeStart: (v) {
                          _hideControlsTimer?.cancel();
                          setState(() {
                            _draggingSlider = true;
                            _dragSliderSeconds = v;
                          });
                        },
                        onChanged: (v) {
                          setState(() => _dragSliderSeconds = v);
                        },
                        onChangeEnd: (v) {
                          setState(() => _draggingSlider = false);
                          unawaited(_seekTo(Duration(seconds: v.round())));
                          _scheduleAutoHideControls();
                        },
                      ),
                    ),
                  ),
                  Text(
                    formatBiliDuration(_duration.inSeconds),
                    style: const TextStyle(color: Colors.white70, fontSize: 11),
                  ),
                ],
              ),
              Row(
                children: [
                  IconButton(
                    key: const ValueKey<String>('bili_player_play_pause'),
                    tooltip: _playing ? '暂停' : '播放',
                    visualDensity: VisualDensity.compact,
                    onPressed: _togglePlayback,
                    icon: Icon(
                      _playing
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      color: Colors.white,
                    ),
                  ),
                  if (_biliDanmakuEnabled)
                    Observer(
                      builder: (_) {
                        final enabled = _danmakuController.danmakuOn;
                        return IconButton(
                          key: const ValueKey<String>('bili_player_danmaku_toggle'),
                          tooltip: enabled ? '关闭弹幕' : '开启弹幕',
                          visualDensity: VisualDensity.compact,
                          onPressed: _toggleDanmaku,
                          icon: Icon(
                            enabled
                                ? Icons.subtitles_rounded
                                : Icons.subtitles_off_outlined,
                            color: enabled ? Colors.white : Colors.white54,
                            size: 20,
                          ),
                        );
                      },
                    ),
                  const Spacer(),
                  TextButton(
                    key: const ValueKey<String>('bili_player_speed_btn'),
                    onPressed: () => unawaited(_cycleSpeed()),
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.white,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: Text('${_rate}x', style: const TextStyle(fontSize: 12)),
                  ),
                  TextButton(
                    key: const ValueKey<String>('bili_player_quality_btn'),
                    onPressed: () => unawaited(_openQualityPicker()),
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.white,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: Text(
                      qualityLabel,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  if (widget.onToggleFullscreen != null)
                    IconButton(
                      key: const ValueKey<String>('bili_player_fullscreen_btn'),
                      tooltip: widget.isFullscreen ? '退出全屏' : '全屏播放',
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        if (widget.isFullscreen) {
                          unawaited(
                            SystemChrome.setEnabledSystemUIMode(
                              SystemUiMode.edgeToEdge,
                            ),
                          );
                        }
                        widget.onToggleFullscreen!();
                      },
                      icon: Icon(
                        widget.isFullscreen
                            ? Icons.fullscreen_exit_rounded
                            : Icons.fullscreen_rounded,
                        color: Colors.white,
                        size: 20,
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

  Widget _buildDiagnosticOverlay(
    BuildContext context,
    BiliPlaybackDiagnostic diagnostic,
    ColorScheme colors,
  ) {
    final theme = Theme.of(context);
    return ColoredBox(
      color: Colors.black.withValues(alpha: 0.82),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            key: const ValueKey<String>('bili_player_error_panel'),
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.error_outline_rounded,
                color: Colors.amberAccent,
                size: 32,
              ),
              const SizedBox(height: 8),
              Text(
                diagnostic.title,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleSmall?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                diagnostic.message,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: Colors.white70,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    key: const ValueKey<String>('bili_player_retry_btn'),
                    onPressed: () => unawaited(
                      _loadPlayUrl(
                        preferredQn: _selectedQn,
                        startAt: currentPosition,
                        forceRefresh: true,
                      ),
                    ),
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('重试'),
                  ),
                  if (diagnostic.suggestSwitchLine)
                    OutlinedButton.icon(
                      onPressed: () => unawaited(_switchBackupLine()),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Colors.white54),
                      ),
                      icon: const Icon(Icons.swap_horiz_rounded, size: 16),
                      label: const Text('切换线路'),
                    ),
                  if (diagnostic.suggestLogin)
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
