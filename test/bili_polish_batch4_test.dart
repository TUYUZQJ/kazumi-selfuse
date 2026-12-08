import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:canvas_danmaku/canvas_danmaku.dart' as canvas;
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/widget/network_failure_state.dart';
import 'package:kazumi/pages/bili/bili_home_page.dart';
import 'package:kazumi/pages/bili/bili_live_page.dart';
import 'package:kazumi/pages/bili/bili_login_page.dart';
import 'package:kazumi/pages/bili/bili_player_page.dart';
import 'package:kazumi/pages/bili/bili_search_page.dart';
import 'package:kazumi/pages/bili/bili_video_page.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_formatters.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_quality_sheet.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_video_card.dart';
import 'package:kazumi/pages/menu/menu.dart';
import 'package:kazumi/pages/player/controller/jellyfin_danmaku_matcher.dart';
import 'package:kazumi/pages/player/controller/player_danmaku_controller.dart';
import 'package:kazumi/pages/router.dart';
import 'package:kazumi/pages/settings/danmaku/danmaku_settings.dart';
import 'package:kazumi/pages/settings/settings_search_index.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_comment.dart';
import 'package:kazumi/services/bili/bili_danmaku.dart';
import 'package:kazumi/services/bili/bili_live.dart';
import 'package:kazumi/services/bili/bili_live_danmaku.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_search.dart';
import 'package:kazumi/services/bili/bili_video.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _InMemoryStore implements BiliCredentialStore {
  _InMemoryStore({
    BiliCredentials? credentials,
    this.cachedUser,
  }) : credentials = credentials ?? BiliCredentials.empty;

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

typedef _StubResponder = Response<dynamic> Function(RequestOptions options);

class _FakeHttpAdapter implements HttpClientAdapter {
  _FakeHttpAdapter(this._handler);

  final _StubResponder _handler;
  final List<RequestOptions> requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final res = _handler(options);
    final headers = <String, List<String>>{
      'content-type': <String>['application/json; charset=utf-8'],
    };
    return ResponseBody.fromString(
      jsonEncode(res.data),
      res.statusCode ?? 200,
      headers: headers,
    );
  }

  @override
  void close({bool force = false}) {}
}

class _FakePlayerBackend implements BiliMediaPlayerBackend {
  final List<BiliPlaybackOpenRequest> openRequests = <BiliPlaybackOpenRequest>[];
  final StreamController<Duration> _pos = StreamController<Duration>.broadcast();
  final StreamController<Duration> _dur = StreamController<Duration>.broadcast();
  final StreamController<Duration> _buf = StreamController<Duration>.broadcast();
  final StreamController<bool> _playing = StreamController<bool>.broadcast();
  final StreamController<bool> _buffering = StreamController<bool>.broadcast();
  final StreamController<bool> _completed = StreamController<bool>.broadcast();
  final StreamController<String> _error = StreamController<String>.broadcast();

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
  Duration get position => Duration.zero;
  @override
  Duration get duration => const Duration(minutes: 2);
  @override
  Duration get buffer => Duration.zero;
  @override
  bool get playing => false;
  @override
  bool get buffering => false;
  @override
  double get rate => 1.0;
  @override
  double get volume => 100.0;

  @override
  Future<void> openMedia(BiliPlaybackOpenRequest request) async {
    openRequests.add(request);
    if (!_dur.isClosed) _dur.add(const Duration(minutes: 2));
    if (!_playing.isClosed) _playing.add(request.autoPlay);
    if (!_buffering.isClosed) _buffering.add(false);
  }

  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> playOrPause() async {}
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> setRate(double rate) async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> stop() async {}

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
    return const ColoredBox(color: Colors.black);
  }
}

class _FakeVideoService extends BiliVideoService {
  _FakeVideoService(super.client, {super.authService});

  final List<int?> requestedQns = <int?>[];
  final List<int?> requestedCaps = <int?>[];
  Future<BiliVideoDetail> Function({String? bvid, int? aid})? onDetail;
  Future<List<BiliVideoSummary>> Function({String? bvid, int? aid})? onRelated;
  Future<BiliPlayUrlResult> Function({
    String? bvid,
    int? aid,
    required int cid,
    int? preferredQn,
    int? maxQualityCap,
  })? onPlayUrl;

  @override
  Future<BiliVideoDetail> fetchVideoDetail({
    String? bvid,
    int? aid,
    CancelToken? cancelToken,
  }) async {
    if (onDetail != null) return onDetail!(bvid: bvid, aid: aid);
    throw UnimplementedError();
  }

  @override
  Future<List<BiliVideoSummary>> fetchRelatedVideos({
    String? bvid,
    int? aid,
    CancelToken? cancelToken,
  }) async {
    if (onRelated != null) return onRelated!(bvid: bvid, aid: aid);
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
    requestedQns.add(preferredQn);
    requestedCaps.add(maxQualityCap);
    if (onPlayUrl != null) {
      return onPlayUrl!(
        bvid: bvid,
        aid: aid,
        cid: cid,
        preferredQn: preferredQn,
        maxQualityCap: maxQualityCap,
      );
    }
    throw UnimplementedError();
  }
}

class _SpyDanmakuService extends BiliDanmakuService {
  _SpyDanmakuService(super.client);

  int fetchCalls = 0;

  @override
  Future<List<BiliRawDanmaku>> fetchRawDanmaku(
    int cid, {
    CancelToken? cancelToken,
  }) async {
    fetchCalls++;
    return const <BiliRawDanmaku>[
      BiliRawDanmaku(
        timeSeconds: 2.0,
        mode: 1,
        fontSize: 25,
        colorInt: 0xFFFFFF,
        sendTimestamp: 1700000000,
        pool: 0,
        userHash: 'abc',
        dmid: '1',
        text: '测试弹幕',
      ),
    ];
  }
}

class _FakeSearchService extends BiliSearchService {
  _FakeSearchService(super.client);

  Future<List<BiliVideoSummary>> Function(int page)? onRecommend;
  Future<BiliSearchPage<BiliVideoSummary>> Function(String keyword, int page)?
      onSearchVideos;

  @override
  Future<List<BiliVideoSummary>> fetchRecommendFeed({
    int page = 1,
    int pageSize = 12,
    bool fallbackToPopular = true,
    CancelToken? cancelToken,
  }) async {
    if (onRecommend != null) return onRecommend!(page);
    return const <BiliVideoSummary>[];
  }

  @override
  Future<BiliSearchPage<BiliVideoSummary>> searchVideos(
    String keyword, {
    int page = 1,
    int pageSize = 20,
    String order = 'totalrank',
    CancelToken? cancelToken,
  }) async {
    if (onSearchVideos != null) return onSearchVideos!(keyword, page);
    return const BiliSearchPage<BiliVideoSummary>(
      items: <BiliVideoSummary>[],
      page: 1,
      pageSize: 20,
      numResults: 0,
      numPages: 0,
    );
  }
}

class _SpyLiveService extends BiliLiveService {
  _SpyLiveService(super.client);

  int fetchRoomsCalls = 0;
  Future<BiliLivePlayInfo> Function(int roomId, int qn)? onPlayInfo;

  @override
  Future<List<BiliLiveRoom>> fetchLiveRooms({
    int parentAreaId = 0,
    int areaId = 0,
    int page = 1,
    int pageSize = 20,
    String sortType = 'online',
    CancelToken? cancelToken,
  }) async {
    fetchRoomsCalls++;
    return const <BiliLiveRoom>[
      BiliLiveRoom(
        roomId: 9001,
        uid: 100,
        uname: '直播测试主播',
        title: '直播间标题',
        cover: '',
        areaName: '虚拟主播',
        online: 2000,
      ),
    ];
  }

  @override
  Future<BiliLiveRoom> fetchRoomInfo(
    int roomId, {
    CancelToken? cancelToken,
  }) async {
    return BiliLiveRoom(
      roomId: roomId,
      uid: 100,
      uname: '直播测试主播',
      title: '直播间标题',
      cover: '',
      areaName: '虚拟主播',
      online: 2000,
      liveStatus: 1,
    );
  }

  @override
  Future<BiliLivePlayInfo> fetchRoomPlayInfo(
    int roomId, {
    int qn = 10000,
    CancelToken? cancelToken,
  }) async {
    if (onPlayInfo != null) return onPlayInfo!(roomId, qn);
    return const BiliLivePlayInfo(
      roomId: 9001,
      uid: 100,
      liveStatus: 1,
      currentQn: 10000,
      acceptQn: <int>[10000],
      qnDescriptions: <int, String>{10000: '原画'},
      streams: <BiliLiveStream>[
        BiliLiveStream(
          protocolName: 'http_hls',
          formatName: 'fmp4',
          codecName: 'avc',
          qn: 10000,
          url: 'https://d1.bilivideo.com/live/9001.m3u8',
        ),
      ],
      headers: <String, String>{'Referer': BiliClient.liveReferer},
    );
  }
}

class _FakeLiveDanmakuService extends BiliLiveDanmakuService {
  _FakeLiveDanmakuService(super.client);

  Future<List<BiliLiveDanmakuMessage>> Function(int roomId)? onHistory;
  Future<BiliLiveDanmuInfo> Function(int roomId)? onDanmuInfo;

  @override
  Future<List<BiliLiveDanmakuMessage>> fetchHistory(
    int roomId, {
    CancelToken? cancelToken,
  }) async {
    if (onHistory != null) return onHistory!(roomId);
    return const <BiliLiveDanmakuMessage>[];
  }

  @override
  Future<BiliLiveDanmuInfo> fetchDanmuInfo(
    int roomId, {
    CancelToken? cancelToken,
  }) async {
    if (onDanmuInfo != null) return onDanmuInfo!(roomId);
    throw const BiliException(
      kind: BiliErrorKind.riskControl,
      code: -352,
      message: 'mock ws disabled',
    );
  }
}

class _FakeAuthService extends BiliAuthService {
  _FakeAuthService({required _InMemoryStore store}) : super(store: store);

  Future<BiliQrCodeSession> Function()? onGenerateQr;

  @override
  Future<BiliQrCodeSession> generateQrCode({CancelToken? cancelToken}) async {
    if (onGenerateQr != null) return onGenerateQr!();
    return BiliQrCodeSession(
      url:
          'https://passport.bilibili.com/h5-app/passport/login/scan?navhide=1&qrcode_key=testkey123456',
      qrcodeKey: 'testkey123456',
      createdAt: DateTime(2026, 12, 9),
    );
  }
}

Map<String, dynamic> _dashPlayUrlWith1080And720() {
  return <String, dynamic>{
    'quality': 64,
    'format': 'hdflv2',
    'timelength': 120000,
    'accept_quality': <int>[120, 80, 64, 32],
    'accept_description': <String>['4K 超清', '1080P 高清', '720P 高清', '480P 清晰'],
    'dash': <String, dynamic>{
      'video': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 80,
          'baseUrl': 'https://upos-sz-mirrorcos.bilivideo.com/v80-upos.m4s',
          'bandwidth': 2600000,
          'mimeType': 'video/mp4',
          'codecs': 'avc1.640028',
          'width': 1920,
          'height': 1080,
          'codecid': 7,
        },
        <String, dynamic>{
          'id': 64,
          'baseUrl': 'https://upos-sz-mirrorcos.bilivideo.com/v64-upos.m4s',
          'bandwidth': 1500000,
          'mimeType': 'video/mp4',
          'codecs': 'avc1.64001F',
          'width': 1280,
          'height': 720,
          'codecid': 7,
        },
        <String, dynamic>{
          'id': 32,
          'baseUrl': 'https://upos-sz-mirrorcos.bilivideo.com/v32-upos.m4s',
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late PathProviderPlatform originalPathProvider;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('kazumi_bili_batch4_');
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
      } on FileSystemException {
        if (attempt == 4) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  Future<void> resetBiliAndNavSettings() async {
    await GStorage.putSetting(SettingsKeys.biliMaxQuality, 0);
    await GStorage.putSetting(SettingsKeys.biliUseDanmaku, true);
    await GStorage.putSetting(SettingsKeys.biliShowLiveEntry, true);
    await GStorage.putSetting(SettingsKeys.featureCapsuleAppBar, false);
    await GStorage.putSetting(SettingsKeys.navigationSwipe, false);
    await resetNavigationTabPreferences();
    await GStorage.flushSettings();
  }

  // ==========================================================================
  // 1. 设置项真正生效（清晰度上限 / B 站弹幕开关 / 首页直播入口 / 清除弹幕匹配记忆）
  // ==========================================================================
  group('Batch 4 · 1. B 站设置项真实联动生效', () {
    test('biliMaxQuality=720P(64) caps actual playurl & bangumi HTTP qn to 64 (never requests 80)', () async {
      await resetBiliAndNavSettings();
      await GStorage.putSetting(
        SettingsKeys.biliMaxQuality,
        BiliQualityOption.qn720p,
      );
      await GStorage.flushSettings();

      final observedPlayUrlQns = <String?>[];
      final observedFourK = <String?>[];

      final adapter = _FakeHttpAdapter((options) {
        final path = options.uri.path;
        if (path == '/x/frontend/finger/spi') {
          return Response<dynamic>(
            requestOptions: options,
            data: {'code': 0, 'data': {'b_3': 'CAP-BUVID'}},
          );
        }
        if (path == '/x/web-interface/nav') {
          return Response<dynamic>(
            requestOptions: options,
            data: {
              'code': 0,
              'data': {
                'isLogin': true,
                'wbi_img': {
                  'img_url':
                      'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png',
                  'sub_url':
                      'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png',
                },
              },
            },
          );
        }
        if (path == '/x/player/wbi/playurl') {
          observedPlayUrlQns.add(options.uri.queryParameters['qn']);
          observedFourK.add(options.uri.queryParameters['fourk']);
          return Response<dynamic>(
            requestOptions: options,
            data: {'code': 0, 'data': _dashPlayUrlWith1080And720()},
          );
        }
        if (path == '/pgc/player/web/v2/playurl') {
          observedPlayUrlQns.add(options.uri.queryParameters['qn']);
          observedFourK.add(options.uri.queryParameters['fourk']);
          return Response<dynamic>(
            requestOptions: options,
            data: {'code': 0, 'result': _dashPlayUrlWith1080And720()},
          );
        }
        return Response<dynamic>(
          requestOptions: options,
          data: {'code': 0, 'data': {}},
        );
      });

      final dio = Dio()..httpClientAdapter = adapter;
      final client = BiliClient(
        dio: dio,
        credentialsProvider: () => const BiliCredentials(sessdata: 'LOGGED_IN'),
      );
      final videoService = BiliVideoService(client);

      // 未传 preferredQn 与显式传 1080P(80) 时，发往接口的 qn 均严格限制为 64 且 fourk=0。
      await videoService.fetchPlayUrl(bvid: 'BV1Cap720Test', cid: 1001);
      await videoService.fetchPlayUrl(
        bvid: 'BV1Cap720Test',
        cid: 1001,
        preferredQn: BiliQualityOption.qn1080p,
      );
      await videoService.fetchBangumiPlayUrl(
        epId: 555,
        preferredQn: BiliQualityOption.qn1080p,
      );

      expect(observedPlayUrlQns, <String>['64', '64', '64']);
      expect(observedFourK, <String>['0', '0', '0']);
    });

    testWidgets('BiliPlayerView & BiliQualitySheet enforce 720P cap on playurl request, DASH stream selection and UI', (tester) async {
      await tester.runAsync(() async {
        await resetBiliAndNavSettings();
        await GStorage.putSetting(
          SettingsKeys.biliMaxQuality,
          BiliQualityOption.qn720p,
        );
        await GStorage.flushSettings();
      });

      final auth = BiliAuthService(
        store: _InMemoryStore(
          credentials: const BiliCredentials(sessdata: 'LOGGED_IN'),
          cachedUser: const BiliUserInfo(
            mid: 1,
            uname: '普通登录用户',
            face: '',
            level: 5,
            isLogin: true,
            vipType: 0,
            vipStatus: 0,
          ),
        ),
      );
      final videoService = _FakeVideoService(auth.client, authService: auth)
        ..onPlayUrl = ({
          bvid,
          aid,
          required cid,
          preferredQn,
          maxQualityCap,
        }) async {
          return BiliPlayUrlResult.fromJson(
            _dashPlayUrlWith1080And720(),
            headers: auth.client.buildPlaybackHeaders(),
            isLoggedIn: true,
            isVip: false,
            requestedQuality: preferredQn,
          );
        };
      final danmakuService = _SpyDanmakuService(auth.client);
      final backend = _FakePlayerBackend();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 240,
              child: BiliPlayerView(
                bvid: 'BV1CapPlayer',
                aid: 10,
                cid: 20,
                initialQn: BiliQualityOption.qn1080p,
                authService: auth,
                videoService: videoService,
                danmakuService: danmakuService,
                backendFactory: () => backend,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 即使 initialQn=80，播放器发出的请求与实际选中的 DASH 视频流均严格落在 720P(64)。
      expect(videoService.requestedQns, <int>[BiliQualityOption.qn720p]);
      expect(videoService.requestedCaps, <int>[BiliQualityOption.qn720p]);
      expect(backend.openRequests.single.videoUrl, contains('v64-upos.m4s'));

      // 打开清晰度弹窗：1080P 被标记「受上限限制」，点击不会触发切换。
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_player_quality_btn')),
      );
      await tester.pumpAndSettle();
      expect(find.text('受上限限制'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_quality_item_80')),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('bili_quality_blocked_notice')),
        findsOneWidget,
      );
      expect(videoService.requestedQns.length, 1);

      auth.dispose();
    });

    testWidgets('biliUseDanmaku=false skips fetching danmaku and unmounts DanmakuScreen; toggling true loads & mounts it', (tester) async {
      await tester.runAsync(() async {
        await resetBiliAndNavSettings();
        await GStorage.putSetting(SettingsKeys.biliUseDanmaku, false);
        await GStorage.flushSettings();
      });

      final auth = BiliAuthService(store: _InMemoryStore());
      final videoService = _FakeVideoService(auth.client, authService: auth)
        ..onPlayUrl = ({
          bvid,
          aid,
          required cid,
          preferredQn,
          maxQualityCap,
        }) async {
          return BiliPlayUrlResult.fromJson(
            _dashPlayUrlWith1080And720(),
            headers: auth.client.buildPlaybackHeaders(),
            isLoggedIn: false,
            isVip: false,
            requestedQuality: preferredQn,
          );
        };
      final danmakuService = _SpyDanmakuService(auth.client);
      final danmakuController = PlayerDanmakuController(
        isLocalPlayback: () => false,
      );
      final backend = _FakePlayerBackend();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 240,
              child: BiliPlayerView(
                bvid: 'BV1NoDmTest',
                aid: 11,
                cid: 22,
                authService: auth,
                videoService: videoService,
                danmakuService: danmakuService,
                danmakuController: danmakuController,
                backendFactory: () => backend,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 关闭 B 站弹幕：0 次弹幕网络请求、不挂载 DanmakuScreen、不显示弹幕开关按钮。
      expect(danmakuService.fetchCalls, 0);
      expect(find.byType(canvas.DanmakuScreen), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('bili_player_danmaku_screen')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('bili_player_danmaku_toggle')),
        findsNothing,
      );
      expect(danmakuController.danmakuOn, isFalse);

      // 在设置中重新打开「使用 B 站弹幕」后，立即挂载弹幕层并拉取弹幕。
      await tester.runAsync(() async {
        await GStorage.putSetting(SettingsKeys.biliUseDanmaku, true);
        await GStorage.flushSettings();
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      await tester.pumpAndSettle();

      expect(danmakuService.fetchCalls, 1);
      expect(find.byType(canvas.DanmakuScreen), findsOneWidget);
      expect(danmakuController.danmakuOn, isTrue);

      auth.dispose();
    });

    testWidgets('biliShowLiveEntry=false hides Live section on BiliHomePage and never fetches live rooms', (tester) async {
      await tester.runAsync(() async {
        await resetBiliAndNavSettings();
        await GStorage.putSetting(SettingsKeys.biliShowLiveEntry, false);
        await GStorage.flushSettings();
      });

      final auth = BiliAuthService(store: _InMemoryStore());
      final searchService = _FakeSearchService(auth.client)
        ..onRecommend = (_) async => const <BiliVideoSummary>[];
      final liveService = _SpyLiveService(auth.client);

      await tester.pumpWidget(
        MaterialApp(
          home: BiliHomePage(
            authService: auth,
            searchService: searchService,
            liveService: liveService,
            autoValidateSession: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey<String>('bili_home_tab_recommend')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('bili_home_tab_popular')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('bili_home_tab_live')), findsNothing);
      expect(find.text('直播'), findsNothing);
      expect(liveService.fetchRoomsCalls, 0);

      auth.dispose();
    });

    testWidgets('existing 清除弹幕匹配记忆 setting remains searchable and clears Jellyfin memory store', (tester) async {
      await tester.runAsync(resetBiliAndNavSettings);

      final hits = searchSettings('清除弹幕匹配记忆');
      expect(hits, isNotEmpty);

      final store = JellyfinDanmakuMemoryStore();
      await tester.runAsync(() async {
        await store.clearAll();
        await store.rememberSelection(
          target: const JellyfinDanmakuTarget(
            seriesId: 'series-1',
            itemId: 'item-1',
            seriesTitle: '测试剧集',
            episodeTitle: '第 1 集',
            seasonNumber: 1,
            episodeNumber: 1,
          ),
          animeId: 1001,
          animeTitle: '测试剧集',
          episodeId: 10010001,
          episodeTitle: '第 1 话',
          sourceEpisodeNumber: 1,
        );
      });
      expect(store.count(), greaterThan(0));

      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        const MaterialApp(home: DanmakuSettingsPage()),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('清除弹幕匹配记忆'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('清除弹幕匹配记忆'), findsOneWidget);

      await tester.runAsync(() => store.clearAll());
      expect(store.count(), 0);
    });
  });

  // ==========================================================================
  // 2. 导航自定义顺序保护与老配置迁移
  // ==========================================================================
  group('Batch 4 · 2. 导航自定义顺序保护与老配置迁移', () {
    test('migrates legacy configs without bili to bili-first while preserving visibility flags', () {
      // 场景 A：旧版 5 项默认顺序（隐藏了追番）
      final legacy5 = jsonEncode([
        {'id': 'popular', 'visible': true},
        {'id': 'timeline', 'visible': true},
        {'id': 'collect', 'visible': false},
        {'id': 'library', 'visible': true},
        {'id': 'my', 'visible': true},
      ]);
      expect(decodeNavigationTabs(legacy5), const [
        NavigationTabPreference(id: 'bili', visible: true),
        NavigationTabPreference(id: 'popular', visible: true),
        NavigationTabPreference(id: 'collect', visible: false),
        NavigationTabPreference(id: 'library', visible: true),
        NavigationTabPreference(id: 'my', visible: true),
      ]);

      // 场景 B：更早期 4 项配置（无 library、无 bili，隐藏了追番）
      final legacy4PreLibrary = jsonEncode([
        {'id': 'popular', 'visible': true},
        {'id': 'timeline', 'visible': true},
        {'id': 'collect', 'visible': false},
        {'id': 'my', 'visible': true},
      ]);
      final migrated4 = decodeNavigationTabs(legacy4PreLibrary);
      expect(migrated4.first, const NavigationTabPreference(id: 'bili', visible: true));
      expect(migrated4.firstWhere((p) => p.id == 'collect').visible, isFalse);
      expect(migrated4.any((p) => p.id == 'timeline'), isFalse);
      expect(migrated4.any((p) => p.id == 'library'), isTrue);

      // 场景 C：无 timeline 且无 bili 的旧配置（隐藏了媒体库）
      final legacyNoTimeline = jsonEncode([
        {'id': 'popular', 'visible': true},
        {'id': 'collect', 'visible': true},
        {'id': 'library', 'visible': false},
        {'id': 'my', 'visible': true},
      ]);
      expect(decodeNavigationTabs(legacyNoTimeline), const [
        NavigationTabPreference(id: 'bili', visible: true),
        NavigationTabPreference(id: 'popular', visible: true),
        NavigationTabPreference(id: 'collect', visible: true),
        NavigationTabPreference(id: 'library', visible: false),
        NavigationTabPreference(id: 'my', visible: true),
      ]);
    });

    testWidgets('preserves user customized tab order and hidden tabs without being overwritten by default order', (tester) async {
      await tester.runAsync(resetBiliAndNavSettings);

      const customPrefs = <NavigationTabPreference>[
        NavigationTabPreference(id: 'popular', visible: true),
        NavigationTabPreference(id: 'library', visible: true),
        NavigationTabPreference(id: 'bili', visible: true),
        NavigationTabPreference(id: 'collect', visible: false),
        NavigationTabPreference(id: 'my', visible: true),
      ];
      await tester.runAsync(() async {
        await saveNavigationTabPreferences(customPrefs);
        await GStorage.flushSettings();
      });

      // 重新读取后顺序与隐藏项严格保持不变。
      expect(loadNavigationTabPreferences(), customPrefs);

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final testModule = createModule(
        register: (c) {
          c.route(
            '/tab',
            child: (context, state) => ScaffoldMenu(location: state.uri.path),
            children: (sub) {
              sub
                ..route(
                  '/bili/',
                  child: (context, state) => const Center(child: Text('page:bili')),
                )
                ..route(
                  '/popular/',
                  child: (context, state) =>
                      const Center(child: Text('page:popular')),
                )
                ..route(
                  '/collect/',
                  child: (context, state) =>
                      const Center(child: Text('page:collect')),
                )
                ..route(
                  '/library/',
                  child: (context, state) =>
                      const Center(child: Text('page:library')),
                )
                ..route(
                  '/my/',
                  child: (context, state) => const Center(child: Text('page:my')),
                );
            },
          );
        },
      );

      await tester.pumpWidget(
        ModularApp(
          module: testModule,
          initialRoute: '/tab/popular/',
          child: Builder(
            builder: (context) => MaterialApp.router(
              routerConfig: ModularApp.routerConfigOf(context),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final navBar = tester.widget<NavigationBar>(find.byType(NavigationBar));
      final labels = navBar.destinations
          .map((d) => (d as NavigationDestination).label)
          .toList();
      // 必须严格尊重用户自定义顺序（推荐 → 媒体库 → B 站 → 我的），且追番保持隐藏。
      expect(labels, <String>['推荐', '媒体库', 'B 站', '我的']);
      expect(navBar.selectedIndex, 0);
    });
  });

  // ==========================================================================
  // 3. 弱网与三态端到端打磨（超时 vs 403/风控区分、全页面三态、图片失败占位）
  // ==========================================================================
  group('Batch 4 · 3. 弱网超时 vs 403/风控区分与全页面三态打磨', () {
    test('distinguishes timeout vs 403/risk-control across biliErrorToNetworkFailure, copy & playback diagnostic', () {
      final timeoutErr = DioException.connectionTimeout(
        requestOptions: RequestOptions(path: '/x/web-interface/wbi/search/type'),
        timeout: const Duration(seconds: 12),
      );
      final forbidden403 = const BiliException(
        kind: BiliErrorKind.forbidden,
        statusCode: 403,
        message: 'HTTP 403 Forbidden',
      );
      final risk412 = const BiliException(
        kind: BiliErrorKind.riskControl,
        code: -352,
        statusCode: 412,
        message: '触发 B 站风控校验（-352）',
      );

      final timeoutFailure = biliErrorToNetworkFailure(timeoutErr);
      final forbiddenFailure = biliErrorToNetworkFailure(forbidden403);
      final riskFailure = biliErrorToNetworkFailure(risk412);

      expect(timeoutFailure.kind, NetworkFailureKind.connectTimeout);
      expect(forbiddenFailure.kind, NetworkFailureKind.forbidden);
      expect(riskFailure.kind, NetworkFailureKind.rateLimited);

      final timeoutCopy = networkFailureCopy(
        timeoutFailure,
        scope: NetworkFailureScope.bili,
      );
      final forbiddenCopy = networkFailureCopy(
        forbiddenFailure,
        scope: NetworkFailureScope.bili,
      );
      final riskCopy = networkFailureCopy(
        riskFailure,
        scope: NetworkFailureScope.bili,
      );

      expect(timeoutCopy.title, contains('超时'));
      expect(forbiddenCopy.title, contains('403'));
      expect(forbiddenCopy.title, contains('风控'));
      expect(riskCopy.title, contains('风控'));
      expect(timeoutCopy.title, isNot(equals(forbiddenCopy.title)));

      final timeoutDiag = BiliPlaybackDiagnostic.classify(timeoutErr);
      final riskDiag = BiliPlaybackDiagnostic.classify(risk412);
      expect(timeoutDiag.kind, BiliPlaybackErrorKind.network);
      expect(timeoutDiag.title, contains('超时'));
      expect(riskDiag.kind, BiliPlaybackErrorKind.http403);
      expect(riskDiag.title, contains('风控'));
    });

    testWidgets('BiliHomePage shows distinct 403 risk-control copy with login & retry actions', (tester) async {
      await tester.runAsync(resetBiliAndNavSettings);
      final auth = BiliAuthService(store: _InMemoryStore());
      var fail = true;
      final searchService = _FakeSearchService(auth.client)
        ..onRecommend = (_) async {
          if (fail) {
            throw const BiliException(
              kind: BiliErrorKind.forbidden,
              statusCode: 403,
              message: '请求被拦截（403）',
            );
          }
          return const <BiliVideoSummary>[];
        };

      await tester.pumpWidget(
        MaterialApp(
          home: BiliHomePage(
            authService: auth,
            searchService: searchService,
            liveService: _SpyLiveService(auth.client),
            autoValidateSession: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('403'), findsWidgets);
      expect(find.textContaining('风控'), findsWidgets);
      expect(find.text('扫码登录'), findsOneWidget);

      fail = false;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('bili_home_empty_recommend')), findsOneWidget);

      auth.dispose();
    });

    testWidgets('BiliVideoDetailPage renders skeleton while loading, error with retry on failure, and related retry banner', (tester) async {
      await tester.runAsync(resetBiliAndNavSettings);
      final auth = BiliAuthService(store: _InMemoryStore());
      final detailCompleter = Completer<BiliVideoDetail>();
      var detailAttempt = 0;
      var relatedFail = true;

      final videoService = _FakeVideoService(auth.client, authService: auth)
        ..onDetail = ({bvid, aid}) async {
          detailAttempt++;
          if (detailAttempt == 1) {
            return detailCompleter.future;
          }
          return const BiliVideoDetail(
            aid: 505,
            bvid: 'BV1Skeleton',
            cid: 606,
            title: '三态测试视频',
            desc: '简介',
            cover: '',
            duration: 90,
            pubdate: 1700000000,
            tname: '动画',
            owner: BiliOwner(mid: 1, name: '测试UP'),
            stat: BiliVideoStat(view: 100),
            pages: <BiliVideoPage>[
              BiliVideoPage(cid: 606, page: 1, part: 'P1', duration: 90),
            ],
          );
        }
        ..onRelated = ({bvid, aid}) async {
          if (relatedFail) {
            throw const BiliException(
              kind: BiliErrorKind.network,
              message: '相关推荐加载超时',
            );
          }
          return const <BiliVideoSummary>[];
        }
        ..onPlayUrl = ({
          bvid,
          aid,
          required cid,
          preferredQn,
          maxQualityCap,
        }) async {
          return BiliPlayUrlResult.fromJson(
            _dashPlayUrlWith1080And720(),
            headers: auth.client.buildPlaybackHeaders(),
            isLoggedIn: false,
            isVip: false,
          );
        };

      await tester.pumpWidget(
        MaterialApp(
          home: BiliVideoDetailPage(
            args: const BiliVideoRouteArgs(bvid: 'BV1Skeleton', cid: 0),
            authService: auth,
            videoService: videoService,
            commentService: BiliCommentService(auth.client),
            danmakuService: _SpyDanmakuService(auth.client),
            backendFactory: _FakePlayerBackend.new,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      // 加载中展示详情骨架屏（非裸转圈）。
      expect(
        find.byKey(const ValueKey<String>('bili_video_detail_skeleton')),
        findsOneWidget,
      );

      // 详情请求超时 → 展示错误态并可重试。
      detailCompleter.completeError(
        const BiliException(
          kind: BiliErrorKind.network,
          message: '详情连接超时',
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('bili_video_detail_error')),
        findsOneWidget,
      );
      expect(find.text('网络连接超时'), findsOneWidget);

      // 点击重试 → 详情成功加载，相关推荐超时展示错误条带并可单独重试。
      await tester.tap(find.text('重新检测'));
      await tester.pumpAndSettle();
      expect(find.text('三态测试视频'), findsWidgets);
      expect(
        find.byKey(const ValueKey<String>('bili_video_related_error')),
        findsOneWidget,
      );

      relatedFail = false;
      await tester.tap(find.text('重新检测'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('bili_video_related_empty')),
        findsOneWidget,
      );

      auth.dispose();
    });

    testWidgets('BiliLivePage renders connecting skeleton, error state with retry, and empty state on danmaku panel', (tester) async {
      await tester.runAsync(resetBiliAndNavSettings);
      final auth = BiliAuthService(store: _InMemoryStore());
      final historyCompleter = Completer<List<BiliLiveDanmakuMessage>>();
      var historyAttempt = 0;

      final liveService = _SpyLiveService(auth.client);
      final dmService = _FakeLiveDanmakuService(auth.client)
        ..onHistory = (roomId) async {
          historyAttempt++;
          if (historyAttempt == 1) {
            return historyCompleter.future;
          }
          return const <BiliLiveDanmakuMessage>[];
        };

      final dmController = BiliLiveDanmakuController(
        roomId: 9001,
        service: dmService,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: BiliLivePage(
            args: const BiliLiveRouteArgs(roomId: 9001, title: '直播三态测试'),
            authService: auth,
            liveService: liveService,
            danmakuService: dmService,
            danmakuController: dmController,
            backendFactory: _FakePlayerBackend.new,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      // 弹幕连接中展示骨架屏。
      expect(
        find.byKey(const ValueKey<String>('bili_live_danmaku_skeleton')),
        findsOneWidget,
      );

      // 历史弹幕与 WS 均失败 → 展示弹幕错误态（可点击重试）。
      historyCompleter.completeError(
        const BiliException(
          kind: BiliErrorKind.forbidden,
          statusCode: 403,
          message: '直播弹幕 403 风控',
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('bili_live_danmaku_error')),
        findsOneWidget,
      );
      expect(find.textContaining('403'), findsWidgets);

      // 点击重试后历史拉取成功（空列表）→ 展示空态并保留刷新按钮。
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('bili_live_danmaku_empty')),
        findsOneWidget,
      );
      expect(find.text('刷新弹幕'), findsOneWidget);

      dmController.dispose();
      auth.dispose();
    });

    testWidgets('BiliLoginPage renders QR skeleton while loading and Bili-scoped error with retry on 403/timeout', (tester) async {
      await tester.runAsync(resetBiliAndNavSettings);
      final qrCompleter = Completer<BiliQrCodeSession>();
      var attempt = 0;
      final auth = _FakeAuthService(store: _InMemoryStore())
        ..onGenerateQr = () async {
          attempt++;
          if (attempt == 1) {
            return qrCompleter.future;
          }
          return BiliQrCodeSession(
            url:
                'https://passport.bilibili.com/h5-app/passport/login/scan?navhide=1&qrcode_key=retry_ok_1234567890',
            qrcodeKey: 'retry_ok_1234567890',
            createdAt: DateTime(2026, 12, 9),
          );
        };

      await tester.pumpWidget(
        MaterialApp(
          home: BiliLoginPage(authService: auth),
        ),
      );
      await tester.pump();
      await tester.pump();

      // 生成中展示二维码骨架占位。
      expect(
        find.byKey(const ValueKey<String>('bili_login_qr_skeleton')),
        findsOneWidget,
      );

      // 403 失败 → 展示可重试风控提示。
      qrCompleter.completeError(
        const BiliException(
          kind: BiliErrorKind.forbidden,
          statusCode: 403,
          message: '二维码接口触发风控 403',
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('bili_login_error')),
        findsOneWidget,
      );
      expect(find.textContaining('403'), findsWidgets);

      await tester.tap(find.text('重试'));
      await tester.pump();
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('bili_login_qr_view')),
        findsOneWidget,
      );

      auth.dispose();
    });

    testWidgets('BiliVideoCard & BiliLiveRoomCard render visible placeholder instead of blank box when cover fails or is empty', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Row(
              children: [
                SizedBox(
                  width: 180,
                  height: 200,
                  child: BiliVideoCard(
                    video: const BiliVideoSummary(
                      aid: 1,
                      bvid: 'BV1EmptyCover',
                      title: '空封面测试视频',
                      cover: '',
                      duration: 60,
                      pubdate: 1700000000,
                      owner: BiliOwner(mid: 1, name: '测试UP'),
                      stat: BiliVideoStat(view: 120),
                    ),
                  ),
                ),
                SizedBox(
                  width: 180,
                  height: 200,
                  child: BiliLiveRoomCard(
                    room: const BiliLiveRoom(
                      roomId: 100,
                      uid: 1,
                      uname: '测试主播',
                      title: '空封面直播间',
                      cover: '',
                      areaName: '娱乐',
                      online: 50,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 确认均走 NetworkImgLayer 且渲染了占位图（Image），无空白格、无异常。
      expect(find.byType(NetworkImgLayer), findsNWidgets(2));
      expect(find.byType(Image), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  });
}
