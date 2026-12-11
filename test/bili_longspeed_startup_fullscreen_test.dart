import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/danmaku/danmaku_module.dart';
import 'package:kazumi/pages/bili/bili_player_page.dart';
import 'package:kazumi/pages/bili/bili_video_page.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_fullscreen_controller.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_player_toast.dart';
import 'package:kazumi/pages/player/controller/player_danmaku_controller.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_comment.dart';
import 'package:kazumi/services/bili/bili_danmaku.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_video.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;

  @override
  Future<String?> getTemporaryPath() async => path;
}

class _InMemoryStore implements BiliCredentialStore {
  _InMemoryStore({BiliCredentials? credentials, this.cachedUser})
    : credentials = credentials ?? BiliCredentials.empty;

  BiliCredentials credentials;
  BiliUserInfo? cachedUser;

  @override
  BiliCredentials readCredentials() => credentials;

  @override
  Future<void> writeCredentials(BiliCredentials value) async {
    credentials = value;
  }

  @override
  Future<void> clearAuthKeepBuvid() async {
    credentials = credentials.clearAuthKeepBuvid();
    cachedUser = null;
  }

  @override
  Future<void> writeBuvid3(String buvid3) async {
    credentials = credentials.copyWith(buvid3: buvid3);
  }

  @override
  BiliUserInfo? readCachedUserInfo() => cachedUser;

  @override
  Future<void> writeCachedUserInfo(BiliUserInfo? userInfo) async {
    cachedUser = userInfo;
  }
}

class _CountingBackend
    implements BiliMediaPlayerBackend, BiliWarmablePlayerBackend {
  _CountingBackend({
    this.warmUpDelay = Duration.zero,
    this.openDelay = Duration.zero,
    this.firstFrameDelay = Duration.zero,
  });

  final Duration warmUpDelay;
  final Duration openDelay;
  final Duration firstFrameDelay;

  final List<BiliPlaybackOpenRequest> openRequests =
      <BiliPlaybackOpenRequest>[];
  final List<double> rateHistory = <double>[];
  int warmUpCount = 0;
  int stopCount = 0;
  int disposeCount = 0;
  bool _warmedUp = false;
  Future<void>? _warmUpFuture;

  final StreamController<Duration> _pos =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _dur =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _buf =
      StreamController<Duration>.broadcast();
  final StreamController<bool> _playing = StreamController<bool>.broadcast();
  final StreamController<bool> _buffering = StreamController<bool>.broadcast();
  final StreamController<bool> _completed = StreamController<bool>.broadcast();
  final StreamController<String> _error = StreamController<String>.broadcast();

  Duration _curPos = Duration.zero;
  final Duration _curDur = const Duration(minutes: 4);
  final Duration _curBuf = const Duration(seconds: 40);
  bool _isPlaying = false;
  bool _isBuffering = false;
  double _curRate = 1.0;
  double _curVolume = 100.0;
  bool _disposed = false;

  @override
  bool get isWarmedUp => _warmedUp && !_disposed;

  @override
  Future<void> warmUp() {
    warmUpCount++;
    if (_warmedUp) return Future<void>.value();
    _warmUpFuture ??= () async {
      if (warmUpDelay > Duration.zero) {
        await Future<void>.delayed(warmUpDelay);
      }
      if (!_disposed) {
        _warmedUp = true;
      }
    }();
    return _warmUpFuture!;
  }

  void emitPosition(Duration position) {
    _curPos = position;
    if (!_disposed && !_pos.isClosed) {
      _pos.add(position);
    }
  }

  @override
  Stream<Duration> get positionStream => _pos.stream;
  @override
  Stream<Duration> get durationStream => _dur.stream;
  @override
  Stream<Duration> get bufferStream => _buf.stream;
  @override
  Stream<bool> get playingStream => _playing.stream;
  @override
  Stream<bool> get bufferingStream => _buffering.stream;
  @override
  Stream<bool> get completedStream => _completed.stream;
  @override
  Stream<String> get errorStream => _error.stream;

  @override
  Duration get position => _curPos;
  @override
  Duration get duration => _curDur;
  @override
  Duration get buffer => _curBuf;
  @override
  bool get playing => _isPlaying;
  @override
  bool get buffering => _isBuffering;
  @override
  double get rate => _curRate;
  @override
  double get volume => _curVolume;

  @override
  Future<void> openMedia(BiliPlaybackOpenRequest request) async {
    openRequests.add(request);
    if (!_warmedUp) {
      await (_warmUpFuture ?? warmUp());
    }
    if (openDelay > Duration.zero) {
      await Future<void>.delayed(openDelay);
    }
    _curPos = request.start;
    if (!_dur.isClosed) _dur.add(_curDur);
    if (!_buf.isClosed) _buf.add(_curBuf);
    if (request.autoPlay) {
      await play();
    }
  }

  @override
  Future<void> play() async {
    if (firstFrameDelay > Duration.zero) {
      await Future<void>.delayed(firstFrameDelay);
    }
    _isPlaying = true;
    _isBuffering = false;
    if (!_buffering.isClosed) _buffering.add(false);
    if (!_playing.isClosed) _playing.add(true);
    if (!_pos.isClosed) {
      _pos.add(
        _curPos > Duration.zero ? _curPos : const Duration(milliseconds: 50),
      );
    }
  }

  @override
  Future<void> pause() async {
    _isPlaying = false;
    if (!_playing.isClosed) _playing.add(false);
  }

  @override
  Future<void> playOrPause() => _isPlaying ? pause() : play();

  @override
  Future<void> seek(Duration position) async {
    _curPos = position;
    if (!_pos.isClosed) _pos.add(position);
  }

  @override
  Future<void> setRate(double rate) async {
    _curRate = rate;
    rateHistory.add(rate);
  }

  @override
  Future<void> setVolume(double volume) async {
    _curVolume = volume;
  }

  @override
  Future<void> stop() async {
    stopCount++;
    _isPlaying = false;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    disposeCount++;
    await _pos.close();
    await _dur.close();
    await _buf.close();
    await _playing.close();
    await _buffering.close();
    await _completed.close();
    await _error.close();
  }

  @override
  Widget buildVideoSurface(
    BuildContext context, {
    BoxFit fit = BoxFit.contain,
  }) {
    return const ColoredBox(
      key: ValueKey<String>('counting_video_surface'),
      color: Colors.black,
    );
  }
}

BiliPlayUrlResult _sampleDashResult({int qn = 80}) {
  return BiliPlayUrlResult(
    quality: qn,
    format: 'mp4',
    timelengthMs: 240000,
    acceptQuality: const <int>[80, 64, 32],
    acceptDescription: const <String>['1080P 高清', '720P 高清', '480P 清晰'],
    qualityOptions: <BiliQualityOption>[
      BiliQualityOption.forQn(80),
      BiliQualityOption.forQn(64),
      BiliQualityOption.forQn(32),
    ],
    videoStreams: <BiliDashStream>[
      BiliDashStream(
        id: qn,
        baseUrl: 'https://upos-sz-mirrorcos.bilivideo.com/v$qn.m4s',
        bandwidth: 2200000,
        mimeType: 'video/mp4',
        codecs: 'avc1.640032',
        width: 1920,
        height: 1080,
        codecid: 7,
      ),
    ],
    audioStreams: const <BiliDashStream>[
      BiliDashStream(
        id: BiliDashStream.audioId192k,
        baseUrl: 'https://upos-sz-mirrorcos.bilivideo.com/a192.m4s',
        bandwidth: 192000,
        mimeType: 'audio/mp4',
        codecs: 'mp4a.40.2',
      ),
    ],
    durlSegments: const <BiliDurlSegment>[],
    headers: const <String, String>{
      'Referer': BiliClient.defaultReferer,
      'User-Agent': BiliClient.defaultUserAgent,
    },
  );
}

class _CountingVideoService extends BiliVideoService {
  _CountingVideoService(
    super.client, {
    super.authService,
    super.prefetchTimeout,
    this.onFetchPlayUrl,
    this.onFetchDetail,
  });

  int fetchPlayUrlCalls = 0;
  int fetchDetailCalls = 0;

  Future<BiliPlayUrlResult> Function({
    String? bvid,
    int? aid,
    required int cid,
    int? preferredQn,
    CancelToken? cancelToken,
  })?
  onFetchPlayUrl;

  Future<BiliVideoDetail> Function({
    String? bvid,
    int? aid,
    CancelToken? cancelToken,
  })?
  onFetchDetail;

  @override
  Future<BiliPlayUrlResult> fetchPlayUrl({
    String? bvid,
    int? aid,
    required int cid,
    int? preferredQn,
    int? maxQualityCap,
    bool dash = true,
    bool? isLoggedInOverride,
    bool? isVipOverride,
    CancelToken? cancelToken,
  }) async {
    fetchPlayUrlCalls++;
    if (onFetchPlayUrl != null) {
      return onFetchPlayUrl!(
        bvid: bvid,
        aid: aid,
        cid: cid,
        preferredQn: preferredQn,
        cancelToken: cancelToken,
      );
    }
    return _sampleDashResult(qn: preferredQn ?? 80);
  }

  @override
  Future<BiliVideoDetail> fetchVideoDetail({
    String? bvid,
    int? aid,
    CancelToken? cancelToken,
  }) async {
    fetchDetailCalls++;
    if (onFetchDetail != null) {
      return onFetchDetail!(bvid: bvid, aid: aid, cancelToken: cancelToken);
    }
    return BiliVideoDetail(
      aid: aid ?? 1001,
      bvid: bvid ?? 'BV1LongSpeed01',
      cid: 20001,
      title: '测试多P视频',
      desc: '视频简介',
      cover: '',
      duration: 240,
      pubdate: 1700000000,
      tname: '动画',
      owner: const BiliOwner(mid: 1, name: '测试UP', face: ''),
      stat: const BiliVideoStat(view: 1000, danmaku: 100),
      pages: const <BiliVideoPage>[
        BiliVideoPage(cid: 20001, page: 1, part: 'P1 第一集', duration: 240),
        BiliVideoPage(cid: 20002, page: 2, part: 'P2 第二集', duration: 180),
      ],
    );
  }

  @override
  Future<List<BiliVideoSummary>> fetchRelatedVideos({
    String? bvid,
    int? aid,
    CancelToken? cancelToken,
  }) async => const <BiliVideoSummary>[];
}

class _CountingDanmakuService extends BiliDanmakuService {
  _CountingDanmakuService(super.client);

  int fetchCount = 0;

  @override
  Future<List<DanmakuEntry>> fetchDanmakuEntries(
    int cid, {
    CancelToken? cancelToken,
  }) async {
    fetchCount++;
    return <DanmakuEntry>[
      DanmakuEntry(
        time: 2.0,
        type: 1,
        color: Colors.white,
        message: 'cid=$cid 弹幕',
        source: 'BiliBili',
      ),
    ];
  }
}

class _FakeCommentService extends BiliCommentService {
  _FakeCommentService(super.client);

  @override
  Future<BiliCommentPage> fetchComments({
    required int oid,
    int type = 1,
    int mode = 3,
    int nextCursor = 0,
    String nextOffset = '',
    CancelToken? cancelToken,
  }) async => const BiliCommentPage(
    replies: <BiliCommentItem>[],
    topReplies: <BiliCommentItem>[],
    nextCursor: 0,
    nextOffset: '',
    isEnd: true,
    totalCount: 0,
    mode: 3,
  );
}

BiliAuthService _loggedInAuth() {
  return BiliAuthService(
    store: _InMemoryStore(
      credentials: const BiliCredentials(sessdata: 'S_TEST_LOGGED'),
      cachedUser: const BiliUserInfo(
        mid: 777,
        uname: '测试账号',
        face: '',
        level: 6,
        isLogin: true,
        vipType: 0,
        vipStatus: 0,
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late PathProviderPlatform originalPathProvider;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('kazumi_bili_lsf_');
    originalPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPathProvider(tempDir.path);
    Hive.init(tempDir.path);
    await GStorage.init();
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPathProvider;
    for (var i = 0; i < 5; i++) {
      if (!await tempDir.exists()) break;
      try {
        await tempDir.delete(recursive: true);
        break;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  setUp(() async {
    await GStorage.putSetting(SettingsKeys.biliMaxQuality, 0);
    await GStorage.putSetting(SettingsKeys.biliUseDanmaku, true);
    await GStorage.putSetting(
      SettingsKeys.defaultShortcutForwardPlaySpeed,
      2.0,
    );
    await GStorage.flushSettings();
  });

  // ==========================================================================
  // 1. 长按临时倍速 + 手势无冲突 + 滑出屏幕/取消恢复 + 切集复位
  // ==========================================================================
  group('1. B 站播放页长按临时倍速', () {
    testWidgets('长按进入临时 2.0× 倍速并常驻胶囊，松手立刻恢复原倍速；遵守用户长按倍速设置', (tester) async {
      final auth = _loggedInAuth();
      addTearDown(auth.dispose);
      final backend = _CountingBackend();
      final playerKey = GlobalKey<BiliPlayerViewState>();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 240,
              child: BiliPlayerView(
                key: playerKey,
                bvid: 'BV1LongPress01',
                aid: 1001,
                cid: 20001,
                authService: auth,
                videoService: _CountingVideoService(
                  auth.client,
                  authService: auth,
                ),
                danmakuService: _CountingDanmakuService(auth.client),
                backendFactory: () => backend,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 先手动切到 1.25×，再验证长按松手后恢复到 1.25× 而不是写死 1.0×。
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_player_speed_btn')),
      );
      await tester.pumpAndSettle();
      expect(backend.rate, 1.25);

      // 隐藏自动消失的 1.25× 胶囊。
      await tester.pump(const Duration(milliseconds: 1600));
      expect(find.byKey(BiliPlayerLightToast.toastKey), findsNothing);

      final gestureFinder = find.byKey(
        const ValueKey<String>('bili_player_gesture_layer'),
      );
      final center = tester.getCenter(gestureFinder);

      // 开始长按（> 500ms）进入 2.0× 临时倍速。
      final gesture = await tester.startGesture(center);
      await tester.pump(const Duration(milliseconds: 600));

      expect(playerKey.currentState!.isLongPressSpeedActive, isTrue);
      expect(playerKey.currentState!.currentRate, 2.0);
      expect(backend.rate, 2.0);
      expect(find.byKey(BiliPlayerLightToast.toastKey), findsOneWidget);
      expect(find.text('2.0× 倍速播放中'), findsOneWidget);

      // 持续按住 2 秒（超过 1.5s 默认提示时长）胶囊仍常驻不消失。
      await tester.pump(const Duration(seconds: 2));
      expect(playerKey.currentState!.isLongPressSpeedActive, isTrue);
      expect(find.text('2.0× 倍速播放中'), findsOneWidget);

      // 松手立刻恢复长按前的 1.25× 并收起胶囊。
      await gesture.up();
      await tester.pump();
      expect(playerKey.currentState!.isLongPressSpeedActive, isFalse);
      expect(playerKey.currentState!.currentRate, 1.25);
      expect(backend.rate, 1.25);
      expect(find.byKey(BiliPlayerLightToast.toastKey), findsNothing);

      // 修改用户「长按倍速」设置为 3.0×，再次长按应生效 3.0×。
      await tester.runAsync(() async {
        await GStorage.putSetting(
          SettingsKeys.defaultShortcutForwardPlaySpeed,
          3.0,
        );
      });
      final gesture3x = await tester.startGesture(center);
      await tester.pump(const Duration(milliseconds: 600));
      expect(backend.rate, 3.0);
      expect(find.text('3.0× 倍速播放中'), findsOneWidget);

      await gesture3x.up();
      await tester.pump();
      expect(backend.rate, 1.25);
      expect(find.byKey(BiliPlayerLightToast.toastKey), findsNothing);
    });

    testWidgets('手势不冲突：单击/双击/水平滑动/垂直滑动均不误触长按倍速', (tester) async {
      final auth = _loggedInAuth();
      addTearDown(auth.dispose);
      final backend = _CountingBackend();
      final playerKey = GlobalKey<BiliPlayerViewState>();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 240,
              child: BiliPlayerView(
                key: playerKey,
                bvid: 'BV1GestureConflict',
                aid: 1002,
                cid: 20002,
                authService: auth,
                videoService: _CountingVideoService(
                  auth.client,
                  authService: auth,
                ),
                danmakuService: _CountingDanmakuService(auth.client),
                backendFactory: () => backend,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final center = tester.getCenter(
        find.byKey(const ValueKey<String>('bili_player_gesture_layer')),
      );

      // 1) 单击显隐控制条，不触发长按。
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 350));
      expect(playerKey.currentState!.isLongPressSpeedActive, isFalse);
      expect(backend.rate, 1.0);

      // 2) 双击播放/暂停，优先级高于长按且不触发倍速。
      expect(backend.playing, isTrue);
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 100));
      expect(backend.playing, isFalse);
      expect(playerKey.currentState!.isLongPressSpeedActive, isFalse);
      expect(backend.rate, 1.0);

      // 3) 水平滑动（快速超过 kTouchSlop 后停留 > 500ms）不触发长按倍速。
      final hDrag = await tester.startGesture(center);
      await tester.pump(const Duration(milliseconds: 50));
      await hDrag.moveBy(const Offset(80, 0));
      await tester.pump(const Duration(milliseconds: 600));
      expect(playerKey.currentState!.isLongPressSpeedActive, isFalse);
      expect(backend.rate, 1.0);
      await hDrag.up();
      await tester.pump();

      // 4) 垂直滑动不触发长按倍速。
      final vDrag = await tester.startGesture(center);
      await tester.pump(const Duration(milliseconds: 50));
      await vDrag.moveBy(const Offset(0, -60));
      await tester.pump(const Duration(milliseconds: 600));
      expect(playerKey.currentState!.isLongPressSpeedActive, isFalse);
      expect(backend.rate, 1.0);
      await vDrag.up();
      await tester.pump();
    });

    testWidgets('自审1：长按中途滑出屏幕边界或被系统取消时立刻恢复原倍速；切集后倍速已复位', (tester) async {
      final auth = _loggedInAuth();
      addTearDown(auth.dispose);
      final backend = _CountingBackend();

      await tester.pumpWidget(
        MaterialApp(
          home: BiliVideoDetailPage(
            args: const BiliVideoRouteArgs(
              bvid: 'BV1SlideOut01',
              aid: 1001,
              cid: 20001,
              title: '长按自审视频',
            ),
            authService: auth,
            videoService: _CountingVideoService(auth.client, authService: auth),
            commentService: _FakeCommentService(auth.client),
            danmakuService: _CountingDanmakuService(auth.client),
            backendFactory: () => backend,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final gestureFinder = find.byKey(
        const ValueKey<String>('bili_player_gesture_layer'),
      );
      final rect = tester.getRect(gestureFinder);

      // A) 长按中途滑出画面外（模拟滑出屏幕边缘）。
      final slideOut = await tester.startGesture(rect.center);
      await tester.pump(const Duration(milliseconds: 600));
      expect(backend.rate, 2.0);
      expect(find.text('2.0× 倍速播放中'), findsOneWidget);

      await slideOut.moveTo(Offset(rect.right + 40, rect.center.dy));
      await tester.pump();
      expect(backend.rate, 1.0);
      expect(find.byKey(BiliPlayerLightToast.toastKey), findsNothing);
      await slideOut.up();
      await tester.pump();

      // B) 长按中途收到系统 PointerCancel（如系统手势抢占）。
      final cancelled = await tester.startGesture(rect.center);
      await tester.pump(const Duration(milliseconds: 600));
      expect(backend.rate, 2.0);
      await cancelled.cancel();
      await tester.pump();
      expect(backend.rate, 1.0);
      expect(find.byKey(BiliPlayerLightToast.toastKey), findsNothing);

      // C) 切到倍速后再切换分P（P1 -> P2），切集后倍速已复位为 1.0×。
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_player_speed_btn')),
      );
      await tester.pumpAndSettle();
      expect(backend.rate, 1.25);

      await tester.tap(
        find.byKey(const ValueKey<String>('bili_video_part_20002')),
      );
      await tester.pumpAndSettle();
      expect(backend.rate, 1.0);
    });
  });

  // ==========================================================================
  // 2. 启动耗时打点、无 cid 入口预取命中、弱网在途预取接管与四段基准对比
  // ==========================================================================
  group('2. 启动打点、预取命中与弱网自审', () {
    testWidgets('缓存命中不再发 playurl 请求，且五节点四段打点字段齐全', (tester) async {
      final auth = _loggedInAuth();
      addTearDown(auth.dispose);
      final videoService = _CountingVideoService(
        auth.client,
        authService: auth,
      );
      final backend = _CountingBackend();
      final trace = BiliPlaybackStartupTrace(videoKey: 'BV1TraceHit:20001');

      // 点击卡片瞬间预取 playurl。
      await videoService.prefetchPlayUrl(bvid: 'BV1TraceHit', cid: 20001);
      expect(videoService.fetchPlayUrlCalls, 1);

      final playerKey = GlobalKey<BiliPlayerViewState>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BiliPlayerView(
              key: playerKey,
              bvid: 'BV1TraceHit',
              aid: 1001,
              cid: 20001,
              startupTrace: trace,
              authService: auth,
              videoService: videoService,
              danmakuService: _CountingDanmakuService(auth.client),
              backendFactory: () => backend,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(videoService.fetchPlayUrlCalls, 1);
      expect(
        playerKey.currentState!.lastPlayUrlSource,
        BiliPlayUrlCacheSource.memoryCache,
      );
      expect(playerKey.currentState!.playUrlRequestCount, 0);
      expect(trace.tapStartMs, 0);
      expect(trace.routeReadyMs, isNotNull);
      expect(trace.playUrlReadyMs, isNotNull);
      expect(trace.playerOpenStartMs, isNotNull);
      expect(trace.firstFrameMs, isNotNull);
      expect(trace.tapToRouteReadyMs, isNotNull);
      expect(trace.routeReadyToPlayUrlReadyMs, isNotNull);
      expect(trace.playUrlReadyToPlayerOpenStartMs, isNotNull);
      expect(trace.playerOpenStartToFirstFrameMs, isNotNull);
      expect(trace.formatStageBreakdown(), contains('tap->route='));
      expect(trace.formatStageBreakdown(), contains('openStart->firstFrame='));
    });

    testWidgets('无 cid 入口（搜索/动态/用户空间）点击卡片即链式预取详情与 playurl，进页零重复请求', (
      tester,
    ) async {
      final auth = _loggedInAuth();
      addTearDown(auth.dispose);
      final videoService = _CountingVideoService(
        auth.client,
        authService: auth,
      );
      final backend = _CountingBackend();
      final trace = BiliPlaybackStartupTrace(videoKey: 'BV1NoCid:0');

      const summaryWithoutCid = BiliVideoSummary(
        aid: 1001,
        bvid: 'BV1NoCid',
        cid: 0,
        title: '搜索结果无cid视频',
        cover: '',
        duration: 240,
        pubdate: 1700000000,
        owner: BiliOwner(mid: 1, name: 'UP'),
        stat: BiliVideoStat(),
      );

      // 模拟点击卡片瞬间预取（无 cid 时自动预取 detail + 链式 playurl）。
      await videoService.prefetchVideoSummary(summaryWithoutCid);
      expect(videoService.fetchDetailCalls, 1);
      expect(videoService.fetchPlayUrlCalls, 1);

      await tester.pumpWidget(
        MaterialApp(
          home: BiliVideoDetailPage(
            args: BiliVideoRouteArgs.fromSummary(
              summaryWithoutCid,
              startupTrace: trace,
            ),
            authService: auth,
            videoService: videoService,
            commentService: _FakeCommentService(auth.client),
            danmakuService: _CountingDanmakuService(auth.client),
            backendFactory: () => backend,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 进页后详情与 playurl 全部命中缓存，总网络请求仍各为 1 次。
      expect(videoService.fetchDetailCalls, 1);
      expect(videoService.fetchPlayUrlCalls, 1);
      expect(trace.detailPrefetchHit, isTrue);
      expect(trace.playUrlCacheHit, isTrue);
      expect(backend.playing, isTrue);
    });

    testWidgets('自审3：弱网下预取未完成就点播放，接管在途预取且不被后台短超时掐断，瞬时失败自动回落重拉', (tester) async {
      final auth = _loggedInAuth();
      addTearDown(auth.dispose);

      // A) 弱网慢请求：后台 prefetchTimeout=40ms，但播放页在 10ms 时就接管在途请求，
      // 请求 90ms 后才返回 → 不应被 40ms 后台超时掐断，且总请求数保持 1。
      final slowCompleter = Completer<BiliPlayUrlResult>();
      final slowService = _CountingVideoService(
        auth.client,
        authService: auth,
        prefetchTimeout: const Duration(milliseconds: 40),
        onFetchPlayUrl: ({bvid, aid, required cid, preferredQn, cancelToken}) {
          final result = Completer<BiliPlayUrlResult>();
          cancelToken?.whenCancel.then((err) {
            if (!result.isCompleted) result.completeError(err);
          });
          slowCompleter.future.then((value) {
            if (!result.isCompleted) result.complete(value);
          });
          return result.future;
        },
      );

      // 点击卡片启动弱网预取（未完成）。
      unawaited(slowService.prefetchPlayUrl(bvid: 'BV1WeakNet', cid: 30001));
      expect(slowService.fetchPlayUrlCalls, 1);
      expect(slowService.inFlightPlayUrlCount, 1);

      final backend = _CountingBackend();
      final playerKey = GlobalKey<BiliPlayerViewState>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BiliPlayerView(
              key: playerKey,
              bvid: 'BV1WeakNet',
              aid: 3001,
              cid: 30001,
              authService: auth,
              videoService: slowService,
              danmakuService: _CountingDanmakuService(auth.client),
              backendFactory: () => backend,
            ),
          ),
        ),
      );
      // 等待超过原 40ms 后台超时，证明播放页接管后已撤销后台短超时。
      await tester.pump(const Duration(milliseconds: 80));
      slowCompleter.complete(_sampleDashResult(qn: 80));
      await tester.pumpAndSettle();

      expect(slowService.fetchPlayUrlCalls, 1);
      expect(
        playerKey.currentState!.lastPlayUrlSource,
        BiliPlayUrlCacheSource.inFlightPrefetch,
      );
      expect(backend.playing, isTrue);

      // B) 若后台在途预取瞬时抛错，播放页接管后无缝回落发起一次正常请求并成功起播。
      var attempt = 0;
      final failCompleter = Completer<BiliPlayUrlResult>();
      final fallbackService = _CountingVideoService(
        auth.client,
        authService: auth,
        onFetchPlayUrl:
            ({bvid, aid, required cid, preferredQn, cancelToken}) async {
              attempt++;
              if (attempt == 1) {
                return failCompleter.future;
              }
              return _sampleDashResult(qn: 80);
            },
      );
      unawaited(
        fallbackService.prefetchPlayUrl(bvid: 'BV1Fallback', cid: 30002),
      );
      final joinedFuture = fallbackService.fetchPlayUrlCached(
        bvid: 'BV1Fallback',
        cid: 30002,
      );
      failCompleter.completeError(
        DioException.connectionTimeout(
          timeout: const Duration(seconds: 3),
          requestOptions: RequestOptions(path: '/playurl'),
        ),
      );
      final recovered = await joinedFuture;
      expect(fallbackService.fetchPlayUrlCalls, 2);
      expect(recovered.source, BiliPlayUrlCacheSource.network);
      expect(recovered.result.hasPlayableStream, isTrue);
    });

    test('四段启动耗时基准对比（改前无预取/无cid/串行开流 vs 改后点击预取/并行初始化）', () async {
      const routeDelay = Duration(milliseconds: 35);
      const detailDelay = Duration(milliseconds: 90);
      const playUrlDelay = Duration(milliseconds: 120);
      const coldInitDelay = Duration(milliseconds: 60);
      const serialPostOpenIpcDelay = Duration(milliseconds: 30);
      const firstFrameDelay = Duration(milliseconds: 20);

      final auth = _loggedInAuth();
      addTearDown(auth.dispose);

      final videoService = _CountingVideoService(
        auth.client,
        authService: auth,
        onFetchDetail: ({bvid, aid, cancelToken}) async {
          await Future<void>.delayed(detailDelay);
          return BiliVideoDetail(
            aid: aid ?? 9001,
            bvid: bvid ?? 'BV1StageBench',
            cid: 90001,
            title: '基准视频',
            desc: '',
            cover: '',
            duration: 180,
            pubdate: 0,
            tname: '',
            owner: const BiliOwner(mid: 1, name: 'UP'),
            stat: const BiliVideoStat(),
            pages: const <BiliVideoPage>[
              BiliVideoPage(cid: 90001, page: 1, part: 'P1', duration: 180),
            ],
          );
        },
        onFetchPlayUrl:
            ({bvid, aid, required cid, preferredQn, cancelToken}) async {
              await Future<void>.delayed(playUrlDelay);
              return _sampleDashResult(qn: 80);
            },
      );

      // 改前（以搜索/动态等无 cid 入口为例：进页后串行 detail -> playurl -> 串行 mpv 初始化+post-open -> 首帧）
      final beforeTrace = BiliPlaybackStartupTrace(videoKey: 'bench:before');
      await Future<void>.delayed(routeDelay);
      beforeTrace.markRouteReady();
      final detailBefore = await videoService.fetchVideoDetail(
        bvid: 'BV1StageBench',
      );
      final playUrlBefore = await videoService.fetchPlayUrl(
        bvid: 'BV1StageBench',
        cid: detailBefore.cid,
      );
      beforeTrace.markPlayUrlReady(cacheHit: false, inFlightJoined: false);
      final resolvedBefore = BiliPlaybackResolver.resolve(
        playUrlBefore,
        isLoggedIn: true,
        isVip: false,
      );
      final backendBefore = _CountingBackend(
        warmUpDelay: coldInitDelay,
        openDelay: serialPostOpenIpcDelay,
        firstFrameDelay: firstFrameDelay,
      );
      beforeTrace.markPlayerOpenStart();
      await backendBefore.openMedia(resolvedBefore.toOpenRequest());
      beforeTrace.markOpenDone();
      beforeTrace.markFirstFrame();
      await backendBefore.dispose();

      // 改后场景 A（无 cid 入口：点击即链式预取 detail->playurl，进页并行 warmUp，去除 post-open 串行阻塞）
      final afterNoCidTrace = BiliPlaybackStartupTrace(
        videoKey: 'bench:after_nocid',
      );
      const summaryNoCid = BiliVideoSummary(
        aid: 9002,
        bvid: 'BV1StageBench2',
        cid: 0,
        title: '无cid入口',
        cover: '',
        duration: 180,
        pubdate: 0,
        owner: BiliOwner(mid: 1, name: 'UP'),
        stat: BiliVideoStat(),
      );
      unawaited(videoService.prefetchVideoSummary(summaryNoCid));
      await Future<void>.delayed(routeDelay);
      afterNoCidTrace.markRouteReady();
      final backendAfterA = _CountingBackend(
        warmUpDelay: coldInitDelay,
        openDelay: Duration.zero,
        firstFrameDelay: firstFrameDelay,
      );
      afterNoCidTrace.markWarmUpStarted();
      unawaited(backendAfterA.warmUp());
      final detailA = await videoService.fetchVideoDetailCached(
        bvid: 'BV1StageBench2',
      );
      afterNoCidTrace.detailPrefetchHit = detailA.fromPrefetch;
      final fetchedA = await videoService.fetchPlayUrlCached(
        bvid: 'BV1StageBench2',
        cid: detailA.detail.cid,
      );
      afterNoCidTrace.markPlayUrlReady(
        cacheHit: fetchedA.source == BiliPlayUrlCacheSource.memoryCache,
        inFlightJoined:
            fetchedA.source == BiliPlayUrlCacheSource.inFlightPrefetch,
      );
      final resolvedA = BiliPlaybackResolver.resolve(
        fetchedA.result,
        isLoggedIn: true,
        isVip: false,
      );
      afterNoCidTrace.markPlayerOpenStart();
      await backendAfterA.openMedia(resolvedA.toOpenRequest());
      afterNoCidTrace.markOpenDone();
      afterNoCidTrace.markFirstFrame();
      await backendAfterA.dispose();

      // 改后场景 B（有 cid 入口命中缓存 + 并发初始化 + 无 post-open 阻塞）
      final afterHitTrace = BiliPlaybackStartupTrace(
        videoKey: 'bench:after_cache_hit',
      );
      await Future<void>.delayed(routeDelay);
      afterHitTrace.markRouteReady();
      final backendAfterB = _CountingBackend(
        warmUpDelay: Duration.zero,
        openDelay: Duration.zero,
        firstFrameDelay: firstFrameDelay,
      );
      afterHitTrace.markWarmUpStarted();
      unawaited(backendAfterB.warmUp());
      final fetchedB = await videoService.fetchPlayUrlCached(
        bvid: 'BV1StageBench2',
        cid: 90001,
      );
      afterHitTrace.markPlayUrlReady(
        cacheHit: fetchedB.source == BiliPlayUrlCacheSource.memoryCache,
        inFlightJoined:
            fetchedB.source == BiliPlayUrlCacheSource.inFlightPrefetch,
      );
      final resolvedB = BiliPlaybackResolver.resolve(
        fetchedB.result,
        isLoggedIn: true,
        isVip: false,
      );
      afterHitTrace.markPlayerOpenStart();
      await backendAfterB.openMedia(resolvedB.toOpenRequest());
      afterHitTrace.markOpenDone();
      afterHitTrace.markFirstFrame();
      await backendAfterB.dispose();

      // ignore: avoid_print
      print('STAGE_BENCH_BEFORE: ${beforeTrace.formatStageBreakdown()}');
      // ignore: avoid_print
      print(
        'STAGE_BENCH_AFTER_NOCID: ${afterNoCidTrace.formatStageBreakdown()}',
      );
      // ignore: avoid_print
      print(
        'STAGE_BENCH_AFTER_CACHE: ${afterHitTrace.formatStageBreakdown()}',
      );

      expect(
        afterNoCidTrace.firstFrameMs!,
        lessThan(beforeTrace.firstFrameMs! - 100),
      );
      expect(
        afterHitTrace.firstFrameMs!,
        lessThan(beforeTrace.firstFrameMs! - 200),
      );
      expect(
        afterNoCidTrace.playerOpenStartToFirstFrameMs!,
        lessThan(beforeTrace.playerOpenStartToFirstFrameMs!),
      );
    });
  });

  // ==========================================================================
  // 3. 全屏进出不重新 open（单次 + 自审2往返3次）
  // ==========================================================================
  group('3. 全屏切换零重载与往返 3 次自审', () {
    testWidgets('全屏进出各一次与往返 3 次：同一播放器实例 id、零新 playurl、零重新 open、位置/倍速/音轨/弹幕连续', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final orientationCalls = <List<DeviceOrientation>>[];
      final fullscreenController = BiliFullscreenController(
        isDesktopPlatform: () => false,
        isAndroidPlatform: () => false,
        setPreferredOrientations: (list) async => orientationCalls.add(list),
        setEnabledSystemUIMode: (_) async {},
      );

      final auth = _loggedInAuth();
      addTearDown(auth.dispose);
      final videoService = _CountingVideoService(
        auth.client,
        authService: auth,
      );
      final danmakuService = _CountingDanmakuService(auth.client);
      final danmakuController = PlayerDanmakuController(
        isLocalPlayback: () => false,
      );
      final backend = _CountingBackend();
      var backendCreatedCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: BiliVideoDetailPage(
            args: const BiliVideoRouteArgs(
              bvid: 'BV1ZeroReopen',
              aid: 2001,
              cid: 20001,
              title: '全屏零重载测试',
            ),
            authService: auth,
            videoService: videoService,
            commentService: _FakeCommentService(auth.client),
            danmakuService: danmakuService,
            danmakuController: danmakuController,
            backendFactory: () {
              backendCreatedCount++;
              return backend;
            },
            fullscreenController: fullscreenController,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final playerState = tester.state<BiliPlayerViewState>(
        find.byType(BiliPlayerView),
      );
      final initialBackendId = playerState.backendInstanceId;
      final initialCanvasController = danmakuController.canvasController;
      expect(backendCreatedCount, 1);
      expect(initialBackendId, greaterThan(0));
      expect(playerState.openMediaCount, 1);
      expect(backend.openRequests.length, 1);
      expect(videoService.fetchPlayUrlCalls, 1);
      expect(danmakuService.fetchCount, 1);
      expect(playerState.selectedAudioId, BiliDashStream.audioId192k);

      // 设置倍速为 1.25× 并推进播放位置到 15s。
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_player_speed_btn')),
      );
      await tester.pumpAndSettle();
      backend.emitPosition(const Duration(seconds: 15));
      await tester.pump();

      // 往返全屏 3 次（第 1、3 次点退出按钮，第 2 次走系统返回键）。
      for (var round = 1; round <= 3; round++) {
        // 进入全屏
        await tester.tap(
          find.byKey(const ValueKey<String>('bili_player_fullscreen_btn')),
        );
        await tester.pumpAndSettle();
        expect(find.byTooltip('退出全屏'), findsOneWidget);

        // 全屏中推进播放位置
        final posInFs = Duration(seconds: 15 + round * 10);
        backend.emitPosition(posInFs);
        await tester.pump();

        // 断言同一实例、无新 playurl、无新 open、状态与弹幕层完全连续
        expect(backendCreatedCount, 1);
        expect(playerState.backendInstanceId, initialBackendId);
        expect(playerState.openMediaCount, 1);
        expect(backend.openRequests.length, 1);
        expect(backend.stopCount, 0);
        expect(backend.disposeCount, 0);
        expect(videoService.fetchPlayUrlCalls, 1);
        expect(danmakuService.fetchCount, 1);
        expect(playerState.currentPosition, posInFs);
        expect(playerState.currentRate, 1.25);
        expect(playerState.selectedAudioId, BiliDashStream.audioId192k);
        expect(
          identical(
            danmakuController.canvasController,
            initialCanvasController,
          ),
          isTrue,
        );

        // 退出全屏
        if (round == 2) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.tap(
            find.byKey(const ValueKey<String>('bili_player_fullscreen_btn')),
          );
        }
        await tester.pumpAndSettle();
        expect(find.byTooltip('全屏播放'), findsOneWidget);

        // 退出后依然同一实例、零重新 open、位置/倍速/音轨/弹幕完全连续
        expect(backendCreatedCount, 1);
        expect(playerState.backendInstanceId, initialBackendId);
        expect(playerState.openMediaCount, 1);
        expect(backend.openRequests.length, 1);
        expect(videoService.fetchPlayUrlCalls, 1);
        expect(danmakuService.fetchCount, 1);
        expect(playerState.currentPosition, posInFs);
        expect(playerState.currentRate, 1.25);
        expect(playerState.selectedAudioId, BiliDashStream.audioId192k);
        expect(
          identical(
            danmakuController.canvasController,
            initialCanvasController,
          ),
          isTrue,
        );
      }

      expect(playerState.fullscreenToggleCount, 6);
      expect(orientationCalls.last, isEmpty);
      expect(fullscreenController.hasActiveFullscreen, isFalse);
    });
  });

  // ==========================================================================
  // 4. BiliClient 冷启动预热并发验证（buvid3 与 WBI 并行）
  // ==========================================================================
  group('4. BiliClient 并发预热验证', () {
    test('WBI 签名请求并发拉取 buvid3(/spi) 与 WBI(/nav) 而不串行等待', () async {
      var activePreflight = 0;
      var maxConcurrentPreflight = 0;

      final dio = Dio();
      dio.httpClientAdapter = _ParallelPreflightAdapter(
        onRequest: (uri) async {
          if (uri.path.endsWith('/x/frontend/finger/spi')) {
            activePreflight++;
            if (activePreflight > maxConcurrentPreflight) {
              maxConcurrentPreflight = activePreflight;
            }
            await Future<void>.delayed(const Duration(milliseconds: 50));
            activePreflight--;
            return <String, dynamic>{
              'code': 0,
              'data': <String, dynamic>{'b_3': 'TEST-BUVID3-PARALLEL'},
            };
          }
          if (uri.path.endsWith('/x/web-interface/nav')) {
            activePreflight++;
            if (activePreflight > maxConcurrentPreflight) {
              maxConcurrentPreflight = activePreflight;
            }
            await Future<void>.delayed(const Duration(milliseconds: 50));
            activePreflight--;
            return <String, dynamic>{
              'code': -101,
              'data': <String, dynamic>{
                'wbi_img': <String, dynamic>{
                  'img_url':
                      'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png',
                  'sub_url':
                      'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png',
                },
              },
            };
          }
          return <String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{'ok': true},
          };
        },
      );

      final client = BiliClient(dio: dio);
      final data = await client.getJson(
        '${BiliClient.apiBaseUrl}/x/player/wbi/playurl',
        queryParameters: const <String, Object?>{'bvid': 'BV1Par', 'cid': 1},
        signWbi: true,
        requireBuvid3: true,
      );

      expect(data, isA<Map<dynamic, dynamic>>());
      // /spi 与 /nav 必须发生真实并发重叠（maxConcurrentPreflight == 2）。
      expect(maxConcurrentPreflight, 2);
    });
  });
}

class _ParallelPreflightAdapter implements HttpClientAdapter {
  _ParallelPreflightAdapter({required this.onRequest});

  final Future<Map<String, dynamic>> Function(Uri uri) onRequest;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final body = await onRequest(options.uri);
    return ResponseBody.fromString(
      jsonEncode(body),
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
