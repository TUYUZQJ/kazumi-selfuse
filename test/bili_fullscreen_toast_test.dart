import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/pages/bili/bili_player_page.dart';
import 'package:kazumi/pages/bili/bili_video_page.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_fullscreen_controller.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_player_toast.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_quality_sheet.dart';
import 'package:kazumi/pages/player/controller/player_danmaku_controller.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_client.dart';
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

class _FakePlayerBackend implements BiliMediaPlayerBackend {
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
  final Duration _curDur = const Duration(minutes: 3);
  final Duration _curBuf = const Duration(seconds: 30);
  bool _isPlaying = false;
  bool _isBuffering = false;
  double _curRate = 1.0;
  double _curVolume = 100.0;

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
    _curPos = request.start;
    _isPlaying = request.autoPlay;
    _isBuffering = false;
    if (!_dur.isClosed) _dur.add(_curDur);
    if (!_buf.isClosed) _buf.add(_curBuf);
    if (!_pos.isClosed) _pos.add(_curPos);
    if (!_playing.isClosed) _playing.add(_isPlaying);
    if (!_buffering.isClosed) _buffering.add(false);
  }

  @override
  Future<void> play() async {
    _isPlaying = true;
    if (!_playing.isClosed) _playing.add(true);
  }

  @override
  Future<void> pause() async {
    _isPlaying = false;
    if (!_playing.isClosed) _playing.add(false);
  }

  @override
  Future<void> playOrPause() async {
    if (_isPlaying) {
      await pause();
    } else {
      await play();
    }
  }

  @override
  Future<void> seek(Duration position) async {
    _curPos = position;
    if (!_pos.isClosed) _pos.add(position);
  }

  @override
  Future<void> setRate(double rate) async {
    _curRate = rate;
  }

  @override
  Future<void> setVolume(double volume) async {
    _curVolume = volume;
  }

  @override
  Future<void> stop() async {
    _isPlaying = false;
  }

  @override
  Future<void> dispose() async {
    await _pos.close();
    await _dur.close();
    await _buf.close();
    await _playing.close();
    await _buffering.close();
    await _completed.close();
    await _error.close();
  }

  @override
  Widget buildVideoSurface(BuildContext context, {BoxFit fit = BoxFit.contain}) {
    return const ColoredBox(
      key: ValueKey<String>('fake_video_surface'),
      color: Colors.black87,
    );
  }
}

class _FakeVideoService extends BiliVideoService {
  _FakeVideoService(this._client, {super.authService}) : super(_client);

  final BiliClient _client;
  Future<BiliPlayUrlResult> Function({int? preferredQn})? onPlayUrl;

  @override
  Future<BiliVideoDetail> fetchVideoDetail({
    String? bvid,
    int? aid,
    CancelToken? cancelToken,
  }) async {
    return const BiliVideoDetail(
      aid: 1001,
      bvid: 'BV1FullscreenTest',
      cid: 2002,
      title: '全屏与提示测试视频',
      desc: '',
      cover: '',
      duration: 180,
      pubdate: 0,
      tname: '',
      owner: BiliOwner(mid: 1, name: 'UP主'),
      stat: BiliVideoStat(),
      pages: [],
    );
  }

  @override
  Future<List<BiliVideoSummary>> fetchRelatedVideos({
    String? bvid,
    int? aid,
    CancelToken? cancelToken,
  }) async {
    return const <BiliVideoSummary>[];
  }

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
    if (onPlayUrl != null) {
      return onPlayUrl!(preferredQn: preferredQn);
    }
    return BiliPlayUrlResult.fromJson(
      _multiQualityDashJson(quality: preferredQn ?? 80),
      headers: _client.buildPlaybackHeaders(),
      isLoggedIn: true,
      isVip: false,
      requestedQuality: preferredQn,
    );
  }
}

class _FakeDanmakuService extends BiliDanmakuService {
  _FakeDanmakuService(super.client);

  @override
  Future<List<BiliRawDanmaku>> fetchRawDanmaku(
    int cid, {
    CancelToken? cancelToken,
  }) async {
    return const <BiliRawDanmaku>[];
  }
}

Map<String, dynamic> _multiQualityDashJson({int quality = 80}) {
  return <String, dynamic>{
    'quality': quality,
    'format': 'hdflv2',
    'timelength': 180000,
    'accept_quality': <int>[120, 80, 64, 32],
    'accept_description': <String>['4K 超清', '1080P 高清', '720P 高清', '480P 清晰'],
    'dash': <String, dynamic>{
      'video': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 80,
          'baseUrl': 'https://upos-sz-mirrorcos.bilivideo.com/v80.m4s',
          'backupUrl': <String>[
            'https://cn-gd-cdn.bilivideo.com/v80-backup.m4s',
          ],
          'bandwidth': 2600000,
          'mimeType': 'video/mp4',
          'codecs': 'avc1.640028',
          'width': 1920,
          'height': 1080,
          'codecid': 7,
        },
        <String, dynamic>{
          'id': 64,
          'baseUrl': 'https://upos-sz-mirrorcos.bilivideo.com/v64.m4s',
          'bandwidth': 1500000,
          'mimeType': 'video/mp4',
          'codecs': 'avc1.64001F',
          'width': 1280,
          'height': 720,
          'codecid': 7,
        },
        <String, dynamic>{
          'id': 32,
          'baseUrl': 'https://upos-sz-mirrorcos.bilivideo.com/v32.m4s',
          'bandwidth': 800000,
          'mimeType': 'video/mp4',
          'codecs': 'avc1.64001F',
          'width': 852,
          'height': 480,
          'codecid': 7,
        },
      ],
      'audio': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 30280,
          'baseUrl': 'https://upos-sz-mirrorcos.bilivideo.com/a192.m4s',
          'bandwidth': 192000,
          'mimeType': 'audio/mp4',
          'codecs': 'mp4a.40.2',
        },
      ],
    },
  };
}

BiliAuthService _loggedInAuth() {
  return BiliAuthService(
    store: _InMemoryStore(
      credentials: const BiliCredentials(sessdata: 'LOGGED_IN_TEST'),
      cachedUser: const BiliUserInfo(
        mid: 123,
        uname: '测试用户',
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
    tempDir = await Directory.systemTemp.createTemp('kazumi_bili_fs_toast_');
    originalPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPathProvider(tempDir.path);
    Hive.init(tempDir.path);
    await GStorage.init();
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPathProvider;
    for (var attempt = 0; attempt < 5; attempt++) {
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
    await GStorage.flushSettings();
  });

  // ==========================================================================
  // 1. 全屏方向控制（竖屏进横屏 / 退出回正并释放系统自动旋转 / 横屏不重复切 / 桌面不切换）
  // ==========================================================================
  group('B 站全屏方向与系统栏控制', () {
    testWidgets('竖屏进入全屏请求横屏，退出先恢复竖屏并在销毁后交回系统自动旋转', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final orientationCalls = <List<DeviceOrientation>>[];
      final uiModeCalls = <SystemUiMode>[];
      final androidBarCalls = <bool>[];
      final controller = BiliFullscreenController(
        isDesktopPlatform: () => false,
        isAndroidPlatform: () => true,
        setPreferredOrientations: (list) async => orientationCalls.add(list),
        setEnabledSystemUIMode: (mode) async => uiModeCalls.add(mode),
        setAndroidSystemBarsHidden: ({required owner, required hidden}) async {
          androidBarCalls.add(hidden);
        },
      );

      final auth = _loggedInAuth();
      addTearDown(auth.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: BiliVideoDetailPage(
            args: const BiliVideoRouteArgs(
              bvid: 'BV1FullscreenTest',
              aid: 1001,
              cid: 2002,
              title: '全屏测试',
            ),
            authService: auth,
            videoService: _FakeVideoService(auth.client, authService: auth),
            danmakuService: _FakeDanmakuService(auth.client),
            backendFactory: _FakePlayerBackend.new,
            fullscreenController: controller,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 未进全屏前不触发方向切换。
      expect(orientationCalls, isEmpty);

      // 点击全屏按钮进入 BiliPlayerPage。
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_player_fullscreen_btn')),
      );
      await tester.pumpAndSettle();

      expect(orientationCalls, <List<DeviceOrientation>>[
        <DeviceOrientation>[
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ],
      ]);
      expect(uiModeCalls, <SystemUiMode>[SystemUiMode.immersiveSticky]);
      expect(androidBarCalls, <bool>[true]);

      // 模拟全屏播放中旋转设备（窗口尺寸从竖屏变为横屏再微调）：不应重复触发 enterFullscreen。
      tester.view.physicalSize = const Size(844, 390);
      await tester.pump();
      expect(orientationCalls.length, 1);

      // 点击退出全屏按钮：立即恢复 portraitUp 与 edgeToEdge，路由退场 dispose 后再交回 []（系统自动旋转）。
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_player_fullscreen_btn')),
      );
      await tester.pump();
      expect(orientationCalls.length, 2);
      expect(orientationCalls[1], <DeviceOrientation>[
        DeviceOrientation.portraitUp,
      ]);
      expect(uiModeCalls, <SystemUiMode>[
        SystemUiMode.immersiveSticky,
        SystemUiMode.edgeToEdge,
      ]);
      expect(androidBarCalls, <bool>[true, false]);

      // 退场动画结束、BiliPlayerPage dispose 后，释放方向锁定交还系统默认策略（不写死锁竖屏）。
      await tester.pumpAndSettle();
      expect(orientationCalls, <List<DeviceOrientation>>[
        <DeviceOrientation>[
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ],
        <DeviceOrientation>[DeviceOrientation.portraitUp],
        <DeviceOrientation>[],
      ]);
    });

    testWidgets('已在横屏状态进入全屏时不重复请求方向切换，避免闪烁', (tester) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final orientationCalls = <List<DeviceOrientation>>[];
      final uiModeCalls = <SystemUiMode>[];
      final controller = BiliFullscreenController(
        isDesktopPlatform: () => false,
        isAndroidPlatform: () => false,
        setPreferredOrientations: (list) async => orientationCalls.add(list),
        setEnabledSystemUIMode: (mode) async => uiModeCalls.add(mode),
      );

      final auth = _loggedInAuth();
      addTearDown(auth.dispose);
      final navKey = GlobalKey<NavigatorState>();

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: const Scaffold(body: Text('入口')),
        ),
      );

      unawaited(
        navKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => BiliPlayerPage(
              args: const BiliPlayerRouteArgs(
                bvid: 'BV1AlreadyLandscape',
                aid: 1002,
                cid: 2003,
              ),
              authService: auth,
              videoService: _FakeVideoService(auth.client, authService: auth),
              danmakuService: _FakeDanmakuService(auth.client),
              backendFactory: _FakePlayerBackend.new,
              fullscreenController: controller,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 已在横屏：仅隐藏系统栏，不重复调用 setPreferredOrientations。
      expect(orientationCalls, isEmpty);
      expect(uiModeCalls, <SystemUiMode>[SystemUiMode.immersiveSticky]);

      // 退出全屏：恢复系统栏，不强行制造多余翻转。
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(orientationCalls, isEmpty);
      expect(uiModeCalls, <SystemUiMode>[
        SystemUiMode.immersiveSticky,
        SystemUiMode.edgeToEdge,
      ]);
    });

    testWidgets('桌面端进入/退出全屏不触发屏幕方向切换', (tester) async {
      tester.view.physicalSize = const Size(500, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final orientationCalls = <List<DeviceOrientation>>[];
      final uiModeCalls = <SystemUiMode>[];
      final controller = BiliFullscreenController(
        isDesktopPlatform: () => true,
        isAndroidPlatform: () => false,
        setPreferredOrientations: (list) async => orientationCalls.add(list),
        setEnabledSystemUIMode: (mode) async => uiModeCalls.add(mode),
      );

      final auth = _loggedInAuth();
      addTearDown(auth.dispose);
      final navKey = GlobalKey<NavigatorState>();

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: const Scaffold(body: Text('桌面入口')),
        ),
      );

      unawaited(
        navKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => BiliPlayerPage(
              args: const BiliPlayerRouteArgs(
                bvid: 'BV1DesktopTest',
                aid: 1003,
                cid: 2004,
              ),
              authService: auth,
              videoService: _FakeVideoService(auth.client, authService: auth),
              danmakuService: _FakeDanmakuService(auth.client),
              backendFactory: _FakePlayerBackend.new,
              fullscreenController: controller,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(orientationCalls, isEmpty);
      expect(uiModeCalls, isEmpty);
    });

    testWidgets('全屏页通过真实 SystemChannels.platform 下发横屏与竖屏恢复指令', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final platformCalls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            platformCalls.add(call);
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final controller = BiliFullscreenController(
        isDesktopPlatform: () => false,
        isAndroidPlatform: () => false,
      );
      final auth = _loggedInAuth();
      addTearDown(auth.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: BiliPlayerPage(
            args: const BiliPlayerRouteArgs(
              bvid: 'BV1ChannelTest',
              aid: 1004,
              cid: 2005,
            ),
            authService: auth,
            videoService: _FakeVideoService(auth.client, authService: auth),
            danmakuService: _FakeDanmakuService(auth.client),
            backendFactory: _FakePlayerBackend.new,
            fullscreenController: controller,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 直接卸载（模拟异常退出）：releaseOnDispose 兜底先切竖屏再交回系统默认。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      final orientationArgs = platformCalls
          .where((c) => c.method == 'SystemChrome.setPreferredOrientations')
          .map((c) => List<String>.from(c.arguments as List<dynamic>))
          .toList();

      expect(orientationArgs, <List<String>>[
        <String>[
          'DeviceOrientation.landscapeLeft',
          'DeviceOrientation.landscapeRight',
        ],
        <String>['DeviceOrientation.portraitUp'],
        <String>[],
      ]);
    });

    test('快速退出后立刻再次进入全屏时，旧页面 dispose 不会冲掉新页面的横屏锁定', () async {
      final orientationCalls = <List<DeviceOrientation>>[];
      final controller = BiliFullscreenController(
        isDesktopPlatform: () => false,
        isAndroidPlatform: () => false,
        setPreferredOrientations: (list) async => orientationCalls.add(list),
        setEnabledSystemUIMode: (_) async {},
      );

      final page1 = Object();
      final page2 = Object();

      await controller.enterFullscreen(
        owner: page1,
        currentOrientation: Orientation.portrait,
      );
      await controller.exitFullscreen(owner: page1);
      // 旧页退场动画未结束（尚未 dispose）时，用户立刻再次进入全屏（哪怕屏幕仍处于横屏过渡中）。
      await controller.enterFullscreen(
        owner: page2,
        currentOrientation: Orientation.landscape,
      );
      // 旧页随后 dispose：因 page2 仍处于活动状态，不得释放横屏锁定。
      await controller.releaseOnDispose(owner: page1);

      expect(controller.hasActiveFullscreen, isTrue);
      expect(controller.isOrientationLockedToLandscape, isTrue);
      expect(orientationCalls, <List<DeviceOrientation>>[
        <DeviceOrientation>[
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ],
        <DeviceOrientation>[DeviceOrientation.portraitUp],
        <DeviceOrientation>[
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ],
      ]);

      // 直到 page2 也退出并销毁，才真正恢复 portraitUp 并交回系统默认。
      await controller.exitFullscreen(owner: page2);
      await controller.releaseOnDispose(owner: page2);
      expect(orientationCalls.last, isEmpty);
      expect(controller.hasActiveFullscreen, isFalse);
    });
  });

  // ==========================================================================
  // 2. 轻量设置提示（单行短文本、自动消失、去重合并、不用大 SnackBar、不压全屏字幕安全区）
  // ==========================================================================
  group('B 站播放页轻量设置提示', () {
    test('短文本格式化与单槽位控制器去重合并', () async {
      expect(formatBiliShortQualityLabel(BiliQualityOption.qn1080p), '1080P');
      expect(formatBiliShortQualityLabel(BiliQualityOption.qn720p), '720P');
      expect(formatBiliShortQualityLabel(BiliQualityOption.qn4k), '4K');
      expect(formatBiliShortSpeedLabel(1.5), '1.5×');
      expect(formatBiliShortSpeedLabel(1.25), '1.25×');
      expect(formatBiliDanmakuToggleLabel(false), '弹幕 关');
      expect(formatBiliDanmakuToggleLabel(true), '弹幕 开');

      final controller = BiliPlayerToastController(
        defaultDuration: const Duration(milliseconds: 50),
      );
      addTearDown(controller.dispose);

      controller.show(category: BiliPlayerToastCategory.speed, message: '1.25×');
      final firstRevision = controller.current!.revision;
      controller.show(category: BiliPlayerToastCategory.speed, message: '1.5×');
      expect(controller.current!.message, '1.5×');
      expect(controller.current!.revision, greaterThan(firstRevision));

      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(controller.current, isNull);
    });

    testWidgets('切换清晰度/倍速/弹幕各出现单个轻量胶囊且文本正确，连续快速切换不叠加且不弹大 SnackBar', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final auth = _loggedInAuth();
      addTearDown(auth.dispose);
      final videoService = _FakeVideoService(auth.client, authService: auth);
      final danmakuController = PlayerDanmakuController(
        isLocalPlayback: () => false,
      );
      final backend = _FakePlayerBackend();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BiliPlayerView(
              bvid: 'BV1ToastTest',
              aid: 1001,
              cid: 2002,
              isFullscreen: true,
              useDanmakuOverride: true,
              authService: auth,
              videoService: videoService,
              danmakuService: _FakeDanmakuService(auth.client),
              danmakuController: danmakuController,
              backendFactory: () => backend,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final toastFinder = find.byKey(BiliPlayerLightToast.toastKey);
      expect(toastFinder, findsNothing);
      expect(find.byType(SnackBar), findsNothing);

      // 1) 切换清晰度（1080P -> 720P）：只出现一个轻量胶囊「720P」，无 SnackBar。
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_player_quality_btn')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('bili_quality_item_64')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(toastFinder, findsOneWidget);
      expect(
        find.descendant(of: toastFinder, matching: find.text('720P')),
        findsOneWidget,
      );
      expect(find.byType(SnackBar), findsNothing);

      // 2) 连续快速切换倍速 3 次（1.0 -> 1.25 -> 1.5 -> 2.0）：只保留一个胶囊且原地更新为「2.0×」。
      final speedBtn = find.byKey(const ValueKey<String>('bili_player_speed_btn'));
      await tester.tap(speedBtn);
      await tester.pump(const Duration(milliseconds: 100));
      expect(toastFinder, findsOneWidget);
      expect(
        find.descendant(of: toastFinder, matching: find.text('1.25×')),
        findsOneWidget,
      );

      await tester.tap(speedBtn);
      await tester.pump(const Duration(milliseconds: 100));
      expect(toastFinder, findsOneWidget);
      expect(
        find.descendant(of: toastFinder, matching: find.text('1.5×')),
        findsOneWidget,
      );

      await tester.tap(speedBtn);
      await tester.pump(const Duration(milliseconds: 100));
      expect(toastFinder, findsOneWidget);
      expect(
        find.descendant(of: toastFinder, matching: find.text('2.0×')),
        findsOneWidget,
      );
      expect(find.byType(SnackBar), findsNothing);

      // 3) 切换弹幕开关（开 -> 关 -> 开）：单槽位原地更新「弹幕 关」/「弹幕 开」，无 SnackBar。
      final danmakuBtn = find.byKey(
        const ValueKey<String>('bili_player_danmaku_toggle'),
      );
      await tester.tap(danmakuBtn);
      await tester.pump(const Duration(milliseconds: 100));
      expect(toastFinder, findsOneWidget);
      expect(
        find.descendant(of: toastFinder, matching: find.text('弹幕 关')),
        findsOneWidget,
      );
      expect(find.byType(SnackBar), findsNothing);

      await tester.tap(danmakuBtn);
      await tester.pump(const Duration(milliseconds: 100));
      expect(toastFinder, findsOneWidget);
      expect(
        find.descendant(of: toastFinder, matching: find.text('弹幕 开')),
        findsOneWidget,
      );

      // 4) 1.5 秒自动消失。
      await tester.pump(const Duration(milliseconds: 1600));
      expect(toastFinder, findsNothing);

      // 5) 在清晰度面板点击受限档位（4K 需要大会员）：只展示面板内提示条，不再额外弹大 SnackBar。
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_player_quality_btn')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_quality_item_120')),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('bili_quality_blocked_notice')),
        findsOneWidget,
      );
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('全屏状态下轻量提示靠边且不覆盖画面中心与底部字幕安全区', (tester) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final auth = _loggedInAuth();
      addTearDown(auth.dispose);
      final playerKey = GlobalKey<BiliPlayerViewState>();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BiliPlayerView(
              key: playerKey,
              bvid: 'BV1SafeZone',
              aid: 1005,
              cid: 2006,
              isFullscreen: true,
              useDanmakuOverride: true,
              authService: auth,
              videoService: _FakeVideoService(auth.client, authService: auth),
              danmakuService: _FakeDanmakuService(auth.client),
              backendFactory: _FakePlayerBackend.new,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 控制栏可见时触发倍速切换。
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_player_speed_btn')),
      );
      await tester.pump();

      final playerRect = tester.getRect(find.byType(BiliPlayerView));
      final toastFinder = find.byKey(BiliPlayerLightToast.toastKey);
      expect(toastFinder, findsOneWidget);
      final toastRectWithControls = tester.getRect(toastFinder);

      // 非全宽小胶囊，单行高度紧凑。
      expect(toastRectWithControls.width, lessThan(playerRect.width * 0.4));
      expect(toastRectWithControls.height, lessThan(40));
      // 不覆盖画面中心。
      expect(toastRectWithControls.bottom, lessThan(playerRect.center.dy - 40));
      // 距离底部严格大于全屏字幕安全区（>= 96dp），不压字幕区。
      final subtitleSafeZoneTop =
          playerRect.bottom - BiliPlayerLightToast.subtitleSafeBottomMargin;
      expect(toastRectWithControls.bottom, lessThan(subtitleSafeZoneTop));

      // 单击画面隐藏控制栏（需等待 GestureDetector 的双击判别超时 300ms）后，
      // 提示靠顶部边缘贴合且同样不压中心与字幕安全区。
      await tester.tapAt(playerRect.center);
      await tester.pump(const Duration(milliseconds: 350));
      final toastRectHiddenControls = tester.getRect(toastFinder);
      expect(toastRectHiddenControls.top, lessThan(toastRectWithControls.top));
      expect(toastRectHiddenControls.bottom, lessThan(playerRect.center.dy - 40));
      expect(toastRectHiddenControls.bottom, lessThan(subtitleSafeZoneTop));

      // 清理计时器。
      await tester.pump(const Duration(milliseconds: 1600));
      expect(toastFinder, findsNothing);
    });

    testWidgets('手动切换线路弹轻量胶囊且无 SnackBar', (tester) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final auth = _loggedInAuth();
      addTearDown(auth.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BiliPlayerView(
              bvid: 'BV1SwitchLineToast',
              aid: 1006,
              cid: 2007,
              isFullscreen: true,
              useDanmakuOverride: true,
              authService: auth,
              videoService: _FakeVideoService(auth.client, authService: auth),
              danmakuService: _FakeDanmakuService(auth.client),
              backendFactory: _FakePlayerBackend.new,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey<String>('bili_player_switch_line')),
      );
      await tester.pump();

      final toastFinder = find.byKey(BiliPlayerLightToast.toastKey);
      expect(toastFinder, findsOneWidget);
      expect(
        find.descendant(of: toastFinder, matching: find.text('切换线路')),
        findsOneWidget,
      );
      expect(find.byType(SnackBar), findsNothing);

      await tester.pump(const Duration(milliseconds: 1600));
      expect(toastFinder, findsNothing);
    });

    testWidgets('BiliQualitySheet 直接点击受限清晰度仅展示内联提示不弹 SnackBar', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BiliQualitySheet(
              options: <BiliQualityOption>[
                BiliQualityOption.forQn(BiliQualityOption.qn1080p),
                BiliQualityOption.forQn(BiliQualityOption.qn480p),
              ],
              currentQn: BiliQualityOption.qn480p,
              isLoggedIn: false,
              isVip: false,
              onSelected: (_) {},
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey<String>('bili_quality_item_80')));
      await tester.pump();

      expect(
        find.byKey(const ValueKey<String>('bili_quality_blocked_notice')),
        findsOneWidget,
      );
      expect(find.byType(SnackBar), findsNothing);
    });
  });
}
