import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/pages/bili/bili_player_page.dart';
import 'package:kazumi/pages/bili/bili_settings_page.dart';
import 'package:kazumi/pages/settings/settings_search_index.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_danmaku.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_progress_reporter.dart';
import 'package:kazumi/services/bili/bili_video.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

const _fakeSessdata = 'FAKE_TEST_SESSDATA_9988';
const _fakeCsrf = 'FAKE_TEST_CSRF_7766';
const _fakeUid = '12345678';
const _fakeBuvid3 = 'FAKE-TEST-BUVID3-0001';

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _InMemoryCredentialStore implements BiliCredentialStore {
  _InMemoryCredentialStore({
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

class _RecordedRequest {
  const _RecordedRequest({
    required this.method,
    required this.path,
    required this.fields,
    required this.headers,
  });

  final String method;
  final String path;
  final Map<String, dynamic> fields;
  final Map<String, dynamic> headers;
}

typedef _AsyncStubHandler = Future<ResponseBody> Function(RequestOptions options);

class _MockHttpAdapter implements HttpClientAdapter {
  _MockHttpAdapter(this._handler);

  final _AsyncStubHandler _handler;
  final List<_RecordedRequest> requests = <_RecordedRequest>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final fields = <String, dynamic>{};
    final rawData = options.data;
    if (rawData is Map) {
      rawData.forEach((k, v) => fields[k.toString()] = v);
    }
    requests.add(
      _RecordedRequest(
        method: options.method,
        path: options.uri.path,
        fields: Map<String, dynamic>.unmodifiable(fields),
        headers: Map<String, dynamic>.from(options.headers),
      ),
    );
    return _handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonBody(Map<String, Object?> payload, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(payload),
    statusCode,
    headers: const <String, List<String>>{
      'content-type': <String>['application/json; charset=utf-8'],
    },
  );
}

({BiliAuthService auth, _MockHttpAdapter adapter, Dio dio}) _createAuthFixture({
  bool loggedIn = true,
  String? biliJct,
  String? dedeUserId,
  BiliUserInfo? cachedUser,
  _AsyncStubHandler? handler,
}) {
  final creds = loggedIn
      ? BiliCredentials(
          sessdata: _fakeSessdata,
          biliJct: biliJct ?? _fakeCsrf,
          dedeUserId: dedeUserId ?? _fakeUid,
          buvid3: _fakeBuvid3,
        )
      : BiliCredentials.empty;
  final store = _InMemoryCredentialStore(
    credentials: creds,
    cachedUser: cachedUser ??
        (loggedIn
            ? const BiliUserInfo(
                mid: 12345678,
                uname: '测试账号',
                face: '',
                level: 5,
                isLogin: true,
                vipType: 2,
                vipStatus: 1,
              )
            : null),
  );
  final adapter = _MockHttpAdapter(
    handler ?? (_) async => _jsonBody({'code': 0, 'message': '0'}),
  );
  final dio = Dio()..httpClientAdapter = adapter;
  final auth = BiliAuthService(store: store, dio: dio);
  return (auth: auth, adapter: adapter, dio: dio);
}

class _FakePlayerBackend implements BiliMediaPlayerBackend {
  final StreamController<Duration> _pos = StreamController<Duration>.broadcast();
  final StreamController<Duration> _dur = StreamController<Duration>.broadcast();
  final StreamController<Duration> _buf = StreamController<Duration>.broadcast();
  final StreamController<bool> _playing = StreamController<bool>.broadcast();
  final StreamController<bool> _buffering = StreamController<bool>.broadcast();
  final StreamController<bool> _completed = StreamController<bool>.broadcast();
  final StreamController<String> _error = StreamController<String>.broadcast();

  Duration _currentPos = Duration.zero;
  Duration _currentDur = const Duration(minutes: 5);
  bool _isPlaying = false;
  final bool _isBuffering = false;
  double _rate = 1.0;
  double _volume = 100.0;
  int openCount = 0;

  void emitPosition(Duration value) {
    _currentPos = value;
    if (!_pos.isClosed) _pos.add(value);
  }

  void emitDuration(Duration value) {
    _currentDur = value;
    if (!_dur.isClosed) _dur.add(value);
  }

  void emitPlaying(bool value) {
    _isPlaying = value;
    if (!_playing.isClosed) _playing.add(value);
  }

  void emitCompleted() {
    if (!_completed.isClosed) _completed.add(true);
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
  Duration get position => _currentPos;
  @override
  Duration get duration => _currentDur;
  @override
  Duration get buffer => Duration.zero;
  @override
  bool get playing => _isPlaying;
  @override
  bool get buffering => _isBuffering;
  @override
  double get rate => _rate;
  @override
  double get volume => _volume;

  @override
  Future<void> openMedia(BiliPlaybackOpenRequest request) async {
    openCount++;
    _currentPos = request.start;
    if (!_dur.isClosed) _dur.add(_currentDur);
    if (!_buffering.isClosed) _buffering.add(false);
    if (!_playing.isClosed) {
      _isPlaying = request.autoPlay;
      _playing.add(request.autoPlay);
    }
  }

  @override
  Future<void> play() async {
    emitPlaying(true);
  }

  @override
  Future<void> pause() async {
    emitPlaying(false);
  }

  @override
  Future<void> playOrPause() async {
    emitPlaying(!_isPlaying);
  }

  @override
  Future<void> seek(Duration position) async {
    emitPosition(position);
  }

  @override
  Future<void> setRate(double rate) async {
    _rate = rate;
  }

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume;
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
    return const ColoredBox(color: Colors.black);
  }
}

class _StubVideoService extends BiliVideoService {
  _StubVideoService(super.client, {super.authService});

  BiliPlayUrlResult _samplePlayUrl() {
    return BiliPlayUrlResult(
      quality: 80,
      format: 'mp4',
      timelengthMs: 300000,
      acceptQuality: const <int>[80, 64, 32],
      acceptDescription: const <String>['1080P 高清', '720P 高清', '480P 清晰'],
      qualityOptions: <BiliQualityOption>[
        BiliQualityOption.forQn(80),
        BiliQualityOption.forQn(64),
        BiliQualityOption.forQn(32),
      ],
      videoStreams: const <BiliDashStream>[
        BiliDashStream(
          id: 80,
          baseUrl: 'https://upos.example/video_80.m4s',
          backupUrls: <String>[],
          bandwidth: 2000000,
          mimeType: 'video/mp4',
          codecs: 'avc1.640028',
          codecid: 7,
          width: 1920,
          height: 1080,
          frameRate: '30',
        ),
      ],
      audioStreams: const <BiliDashStream>[
        BiliDashStream(
          id: 30280,
          baseUrl: 'https://upos.example/audio_30280.m4s',
          backupUrls: <String>[],
          bandwidth: 192000,
          mimeType: 'audio/mp4',
          codecs: 'mp4a.40.2',
          codecid: 0,
        ),
      ],
      durlSegments: const <BiliDurlSegment>[],
      headers: const <String, String>{
        'Referer': BiliClient.defaultReferer,
        'User-Agent': BiliClient.defaultUserAgent,
      },
    );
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
    return _samplePlayUrl();
  }

  @override
  Future<BiliPlayUrlResult> fetchBangumiPlayUrl({
    int? epId,
    int? cid,
    int? aid,
    int? preferredQn,
    int? maxQualityCap,
    bool dash = true,
    bool? isLoggedInOverride,
    bool? isVipOverride,
    CancelToken? cancelToken,
  }) async {
    return _samplePlayUrl();
  }
}

class _StubDanmakuService extends BiliDanmakuService {
  _StubDanmakuService(super.client);

  @override
  Future<List<BiliRawDanmaku>> fetchRawDanmaku(
    int cid, {
    CancelToken? cancelToken,
  }) async => const <BiliRawDanmaku>[];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late PathProviderPlatform originalPathProvider;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('kazumi_bili_progress_');
    originalPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPathProvider(tempDir.path);
    Hive.init(tempDir.path);
    await GStorage.init();
  });

  setUp(() async {
    await GStorage.putSetting(SettingsKeys.biliSyncProgress, true);
    await GStorage.putSetting(SettingsKeys.biliUseDanmaku, false);
    await GStorage.putSetting(SettingsKeys.biliMaxQuality, 0);
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPathProvider;
    await tempDir.delete(recursive: true);
  });

  group('BiliProgressReporter 核心单元测试', () {
    test('1. 未登录或缺少 csrf 时直接跳过，不产生任何上报请求', () async {
      final guest = _createAuthFixture(loggedIn: false);
      var now = DateTime.fromMillisecondsSinceEpoch(1760000000 * 1000);
      final reporter = BiliProgressReporter(
        client: guest.auth.client,
        authService: guest.auth,
        nowProvider: () => now,
        enablePeriodicTimer: false,
      );

      reporter.startSession(
        const BiliProgressContext(
          aid: 10001,
          bvid: 'BV1xx411c7mD',
          cid: 20001,
          duration: Duration(minutes: 10),
        ),
      );
      expect(await reporter.onFirstFrame(position: Duration.zero), isFalse);
      now = now.add(const Duration(seconds: 15));
      expect(
        await reporter.onPositionChanged(const Duration(seconds: 15)),
        isFalse,
      );
      expect(
        await reporter.onPaused(position: const Duration(seconds: 20)),
        isFalse,
      );
      expect(
        await reporter.onAppBackground(position: const Duration(seconds: 20)),
        isFalse,
      );
      expect(
        await reporter.flushOnExit(position: const Duration(seconds: 25)),
        isFalse,
      );
      expect(guest.adapter.requests, isEmpty);

      // 仅有 SESSDATA 但缺少 bili_jct（csrf）时同样零请求。
      final noCsrf = _createAuthFixture(loggedIn: true, biliJct: '');
      final reporterNoCsrf = BiliProgressReporter(
        client: noCsrf.auth.client,
        authService: noCsrf.auth,
        nowProvider: () => now,
        enablePeriodicTimer: false,
      );
      reporterNoCsrf.startSession(
        const BiliProgressContext(
          aid: 10001,
          bvid: 'BV1xx411c7mD',
          cid: 20001,
          duration: Duration(minutes: 10),
        ),
      );
      expect(await reporterNoCsrf.onFirstFrame(), isFalse);
      expect(
        await reporterNoCsrf.flushOnExit(position: const Duration(seconds: 30)),
        isFalse,
      );
      expect(noCsrf.adapter.requests, isEmpty);

      reporter.dispose();
      reporterNoCsrf.dispose();
      guest.auth.dispose();
      guest.dio.close();
      noCsrf.auth.dispose();
      noCsrf.dio.close();
    });

    test('2. 已登录普通稿件：首帧初始化 + 15 秒间隔续报 + 暂停/退出补报（精准校验次数与参数）', () async {
      final fixture = _createAuthFixture(loggedIn: true);
      var now = DateTime.fromMillisecondsSinceEpoch(1760000100 * 1000);
      final expectedStartTs = now.millisecondsSinceEpoch ~/ 1000;

      final reporter = BiliProgressReporter(
        client: fixture.auth.client,
        authService: fixture.auth,
        nowProvider: () => now,
        enablePeriodicTimer: false,
      );

      reporter.startSession(
        const BiliProgressContext(
          aid: 114514,
          bvid: 'BV1testUGC01',
          cid: 998877,
          duration: Duration(minutes: 5),
        ),
      );

      // 1) 首帧初始化：played_time=0, realtime=0
      expect(await reporter.onFirstFrame(position: Duration.zero), isTrue);

      // 重复触发首帧应幂等跳过。
      expect(await reporter.onFirstFrame(position: Duration.zero), isFalse);

      // 2) 15 秒间隔续报：played_time=15, realtime=15
      now = now.add(const Duration(seconds: 15));
      expect(
        await reporter.onPositionChanged(
          const Duration(seconds: 15),
          isPlaying: true,
        ),
        isTrue,
      );

      // 3) 继续播 5 秒后暂停补报：played_time=20, realtime=20
      now = now.add(const Duration(seconds: 5));
      expect(
        await reporter.onPaused(position: const Duration(seconds: 20)),
        isTrue,
      );

      // 暂停状态停留 30 秒不应计入 realtime，且同位置退出不重复发。
      now = now.add(const Duration(seconds: 30));
      reporter.onResumed(position: const Duration(seconds: 20));
      // 再播 6 秒后退出补报：played_time=26, realtime=26（不含 30s 暂停时长）
      now = now.add(const Duration(seconds: 6));
      expect(
        await reporter.flushOnExit(position: const Duration(seconds: 26)),
        isTrue,
      );

      // 会话已关闭，再次 flushOnExit 零请求。
      expect(
        await reporter.flushOnExit(position: const Duration(seconds: 26)),
        isFalse,
      );

      expect(fixture.adapter.requests.length, 4);
      for (final req in fixture.adapter.requests) {
        expect(req.method, 'POST');
        expect(req.path, BiliProgressReporter.heartbeatPath);
        expect(req.fields['aid'], 114514);
        expect(req.fields['bvid'], 'BV1testUGC01');
        expect(req.fields['cid'], 998877);
        expect(req.fields['mid'], 12345678);
        expect(req.fields['csrf'], _fakeCsrf);
        expect(req.fields['start_ts'], expectedStartTs);
        expect(req.fields['type'], 3);
        expect(req.fields['dt'], 2);
        expect(req.fields['play_type'], 0);
        expect(req.headers['Cookie'].toString(), contains(_fakeSessdata));
      }

      expect(fixture.adapter.requests[0].fields['played_time'], 0);
      expect(fixture.adapter.requests[0].fields['realtime'], 0);

      expect(fixture.adapter.requests[1].fields['played_time'], 15);
      expect(fixture.adapter.requests[1].fields['realtime'], 15);

      expect(fixture.adapter.requests[2].fields['played_time'], 20);
      expect(fixture.adapter.requests[2].fields['realtime'], 20);

      expect(fixture.adapter.requests[3].fields['played_time'], 26);
      expect(fixture.adapter.requests[3].fields['realtime'], 26);

      reporter.dispose();
      fixture.auth.dispose();
      fixture.dio.close();
    });

    test('3. 番剧（PGC）走 /pgc/player/web/playtime/report 且 progress 为毫秒', () async {
      final fixture = _createAuthFixture(loggedIn: true);
      var now = DateTime.fromMillisecondsSinceEpoch(1760000200 * 1000);

      final reporter = BiliProgressReporter(
        client: fixture.auth.client,
        authService: fixture.auth,
        nowProvider: () => now,
        enablePeriodicTimer: false,
      );

      reporter.startSession(
        const BiliProgressContext(
          aid: 556677,
          cid: 889900,
          epId: 700123,
          seasonId: 28228738,
          isBangumi: true,
          duration: Duration(minutes: 24),
        ),
      );

      // 首帧初始化：progress = 0 ms
      expect(await reporter.onFirstFrame(position: Duration.zero), isTrue);

      // 15.4 秒续报：progress = 15400 ms
      now = now.add(const Duration(seconds: 15));
      expect(
        await reporter.onPositionChanged(
          const Duration(milliseconds: 15400),
          isPlaying: true,
        ),
        isTrue,
      );

      // 退出补报：progress = 42750 ms
      now = now.add(const Duration(seconds: 7));
      expect(
        await reporter.flushOnExit(
          position: const Duration(milliseconds: 42750),
        ),
        isTrue,
      );

      expect(fixture.adapter.requests.length, 3);
      for (final req in fixture.adapter.requests) {
        expect(req.method, 'POST');
        expect(req.path, BiliProgressReporter.pgcPlaytimeReportPath);
        expect(req.fields['aid'], 556677);
        expect(req.fields['cid'], 889900);
        expect(req.fields['epid'], 700123);
        expect(req.fields['sid'], 28228738);
        expect(req.fields['mid'], 12345678);
        expect(req.fields['csrf'], _fakeCsrf);
        expect(req.fields['type'], 3);
        expect(req.fields['sub_type'], 0);
        expect(req.fields.containsKey('played_time'), isFalse);
      }

      expect(fixture.adapter.requests[0].fields['progress'], 0);
      expect(fixture.adapter.requests[1].fields['progress'], 15400);
      expect(fixture.adapter.requests[2].fields['progress'], 42750);

      reporter.dispose();
      fixture.auth.dispose();
      fixture.dio.close();
    });

    test('4. 节流：连续进度变化在 10 秒内只发一次', () async {
      final fixture = _createAuthFixture(loggedIn: true);
      var now = DateTime.fromMillisecondsSinceEpoch(1760000300 * 1000);

      final reporter = BiliProgressReporter(
        client: fixture.auth.client,
        authService: fixture.auth,
        nowProvider: () => now,
        enablePeriodicTimer: false,
      );

      reporter.startSession(
        const BiliProgressContext(
          aid: 1001,
          bvid: 'BV1throttle01',
          cid: 2001,
          duration: Duration(minutes: 5),
        ),
      );

      // t=0 首帧触发第 1 次上报。
      expect(await reporter.onFirstFrame(position: Duration.zero), isTrue);

      // t=1s..9s 连续进度变化与主动节流上报全部被 10 秒节流拦截。
      for (var sec = 1; sec <= 9; sec++) {
        now = now.add(const Duration(seconds: 1));
        expect(
          await reporter.onPositionChanged(Duration(seconds: sec)),
          isFalse,
        );
        expect(
          await reporter.reportThrottled(position: Duration(seconds: sec)),
          isFalse,
        );
      }
      expect(fixture.adapter.requests.length, 1);

      // 刚满 10 秒时，reportThrottled 放行第 2 次上报。
      now = now.add(const Duration(seconds: 1));
      expect(
        await reporter.reportThrottled(position: const Duration(seconds: 10)),
        isTrue,
      );
      expect(fixture.adapter.requests.length, 2);

      // 下一个 10 秒窗口内再次拦截。
      now = now.add(const Duration(seconds: 5));
      expect(
        await reporter.reportThrottled(position: const Duration(seconds: 15)),
        isFalse,
      );
      expect(fixture.adapter.requests.length, 2);

      // 超过 15 秒后，onPositionChanged 自动续报第 3 次。
      now = now.add(const Duration(seconds: 10));
      expect(
        await reporter.onPositionChanged(const Duration(seconds: 25)),
        isTrue,
      );
      expect(fixture.adapter.requests.length, 3);
      expect(fixture.adapter.requests.last.fields['played_time'], 25);

      reporter.dispose();
      fixture.auth.dispose();
      fixture.dio.close();
    });

    test('5. 开关关闭（biliSyncProgress=false）→ 零请求', () async {
      await GStorage.putSetting(SettingsKeys.biliSyncProgress, false);
      final fixture = _createAuthFixture(loggedIn: true);
      var now = DateTime.fromMillisecondsSinceEpoch(1760000400 * 1000);

      final reporter = BiliProgressReporter(
        client: fixture.auth.client,
        authService: fixture.auth,
        nowProvider: () => now,
        enablePeriodicTimer: false,
      );

      reporter.startSession(
        const BiliProgressContext(
          aid: 1002,
          bvid: 'BV1off0000001',
          cid: 2002,
          duration: Duration(minutes: 5),
        ),
      );

      expect(await reporter.onFirstFrame(position: Duration.zero), isFalse);
      now = now.add(const Duration(seconds: 15));
      expect(
        await reporter.onPositionChanged(const Duration(seconds: 15)),
        isFalse,
      );
      expect(
        await reporter.onPaused(position: const Duration(seconds: 20)),
        isFalse,
      );
      expect(
        await reporter.flushOnExit(position: const Duration(seconds: 30)),
        isFalse,
      );
      expect(fixture.adapter.requests, isEmpty);

      reporter.dispose();
      fixture.auth.dispose();
      fixture.dio.close();
    });

    test('6. 上报失败静默吞异常（500 / 网络超时 / 业务错误码），且失败后可由后续补报重试', () async {
      var callCount = 0;
      final fixture = _createAuthFixture(
        loggedIn: true,
        handler: (options) async {
          callCount++;
          if (callCount == 1) {
            throw DioException.connectionTimeout(
              timeout: const Duration(seconds: 12),
              requestOptions: options,
            );
          }
          if (callCount == 2) {
            return _jsonBody({'code': -352, 'message': '风控校验'}, statusCode: 200);
          }
          if (callCount == 3) {
            return _jsonBody({'code': -500, 'message': 'server error'}, statusCode: 500);
          }
          return _jsonBody({'code': 0, 'message': '0'});
        },
      );
      var now = DateTime.fromMillisecondsSinceEpoch(1760000500 * 1000);
      final reporter = BiliProgressReporter(
        client: fixture.auth.client,
        authService: fixture.auth,
        nowProvider: () => now,
        enablePeriodicTimer: false,
      );

      reporter.startSession(
        const BiliProgressContext(
          aid: 1003,
          bvid: 'BV1fail000001',
          cid: 2003,
          duration: Duration(minutes: 5),
        ),
      );

      // 连续三次不同类型失败：均静默返回 false、不抛异常。
      expect(await reporter.onFirstFrame(position: Duration.zero), isFalse);
      now = now.add(const Duration(seconds: 15));
      expect(
        await reporter.onPositionChanged(const Duration(seconds: 15)),
        isFalse,
      );
      expect(
        await reporter.onPaused(position: const Duration(seconds: 15)),
        isFalse,
      );

      // 因为上一次在 15s 的暂停补报失败，未记为已确认签名，退出时在同 15s 位置应重试并成功！
      expect(
        await reporter.flushOnExit(position: const Duration(seconds: 15)),
        isTrue,
      );
      expect(fixture.adapter.requests.length, 4);

      reporter.dispose();
      fixture.auth.dispose();
      fixture.dio.close();
    });
  });

  group('自审边界场景（弱网 / 切集过快 / 时长未知）', () {
    test('自审 1 · 弱网：在途定期心跳不堆积，退出补报不阻塞且不崩溃', () async {
      final pendingCompleters = <Completer<ResponseBody>>[];
      Completer<void>? nextArrived;
      Future<void> waitForNextRequest() {
        if (pendingCompleters.isNotEmpty) return Future<void>.value();
        nextArrived = Completer<void>();
        return nextArrived!.future;
      }

      final fixture = _createAuthFixture(
        loggedIn: true,
        handler: (_) {
          final c = Completer<ResponseBody>();
          pendingCompleters.add(c);
          if (nextArrived != null && !nextArrived!.isCompleted) {
            nextArrived!.complete();
          }
          return c.future;
        },
      );
      var now = DateTime.fromMillisecondsSinceEpoch(1760000600 * 1000);
      final reporter = BiliProgressReporter(
        client: fixture.auth.client,
        authService: fixture.auth,
        nowProvider: () => now,
        enablePeriodicTimer: false,
      );

      reporter.startSession(
        const BiliProgressContext(
          aid: 2001,
          bvid: 'BV1slowNet001',
          cid: 3001,
          duration: Duration(minutes: 10),
        ),
      );

      // 首帧先成功完成，再模拟后续弱网挂起。
      final firstFrameFuture = reporter.onFirstFrame(position: Duration.zero);
      await waitForNextRequest();
      pendingCompleters.removeAt(0).complete(_jsonBody({'code': 0}));
      expect(await firstFrameFuture, isTrue);

      // t=15s 发出定期心跳，但弱网迟迟未回包。
      now = now.add(const Duration(seconds: 15));
      final hangingHeartbeat = reporter.onPositionChanged(
        const Duration(seconds: 15),
      );
      await waitForNextRequest();
      expect(reporter.inFlightCount, 1);

      // t=30s / t=45s 定期心跳继续到来 → 因已有在途定期心跳，必须跳过防止堆积！
      now = now.add(const Duration(seconds: 15));
      expect(
        await reporter.onPositionChanged(const Duration(seconds: 30)),
        isFalse,
      );
      now = now.add(const Duration(seconds: 15));
      expect(
        await reporter.onPositionChanged(const Duration(seconds: 45)),
        isFalse,
      );
      expect(fixture.adapter.requests.length, 2); // 首帧 + 仅 1 个在途心跳

      // 此时用户退出播放页：强制退出补报应立即发出 50s 最终进度，不被挂起的心跳阻塞。
      now = now.add(const Duration(seconds: 5));
      nextArrived = Completer<void>();
      final exitFuture = reporter.flushOnExit(
        position: const Duration(seconds: 50),
      );
      await nextArrived!.future;
      expect(fixture.adapter.requests.length, 3);
      expect(fixture.adapter.requests.last.fields['played_time'], 50);

      // 先 dispose 再回包/失败，绝不抛异常。
      reporter.dispose();
      for (final c in pendingCompleters) {
        c.complete(_jsonBody({'code': 0}));
      }
      expect(await hangingHeartbeat, isTrue);
      expect(await exitFuture, isTrue);
      expect(reporter.inFlightCount, 0);

      fixture.auth.dispose();
      fixture.dio.close();
    });

    test('自审 2 · 切集过快：P1 补报旧集快照，未出首帧被跳过的 P2 零请求，P3 独立初始化不串集', () async {
      final fixture = _createAuthFixture(loggedIn: true);
      var now = DateTime.fromMillisecondsSinceEpoch(1760000700 * 1000);
      final reporter = BiliProgressReporter(
        client: fixture.auth.client,
        authService: fixture.auth,
        nowProvider: () => now,
        enablePeriodicTimer: false,
      );

      // P1 正常起播到 32 秒。
      reporter.startSession(
        const BiliProgressContext(
          aid: 3001,
          bvid: 'BV1multiPart1',
          cid: 300101,
          duration: Duration(minutes: 5),
        ),
      );
      expect(await reporter.onFirstFrame(position: Duration.zero), isTrue);
      now = now.add(const Duration(seconds: 8));
      await reporter.onPositionChanged(const Duration(seconds: 32));

      // 快速切 P1 → P2：补报 P1=32s，然后进入 P2。
      expect(
        await reporter.flushOnSwitch(position: const Duration(seconds: 32)),
        isTrue,
      );
      reporter.startSession(
        const BiliProgressContext(
          aid: 3001,
          bvid: 'BV1multiPart1',
          cid: 300102,
          duration: Duration(minutes: 5),
        ),
      );

      // 200ms 后 P2 还没出首帧就立刻切到 P3：P2 绝不产生伪 0 秒上报！
      now = now.add(const Duration(milliseconds: 200));
      expect(await reporter.flushOnSwitch(position: Duration.zero), isFalse);
      reporter.startSession(
        const BiliProgressContext(
          aid: 3001,
          bvid: 'BV1multiPart1',
          cid: 300103,
          duration: Duration(minutes: 5),
        ),
      );

      // P3 正常出首帧。
      now = now.add(const Duration(milliseconds: 300));
      expect(await reporter.onFirstFrame(position: Duration.zero), isTrue);

      expect(fixture.adapter.requests.length, 3);
      // #1: P1 首帧
      expect(fixture.adapter.requests[0].fields['cid'], 300101);
      expect(fixture.adapter.requests[0].fields['played_time'], 0);
      // #2: P1 切集补报（精准 32s，不被 P2 污染）
      expect(fixture.adapter.requests[1].fields['cid'], 300101);
      expect(fixture.adapter.requests[1].fields['played_time'], 32);
      // #3: P3 首帧（P2 零请求）
      expect(fixture.adapter.requests[2].fields['cid'], 300103);
      expect(fixture.adapter.requests[2].fields['played_time'], 0);

      reporter.dispose();
      fixture.auth.dispose();
      fixture.dio.close();
    });

    test('自审 3 · 时长未知：直播零上报、未加载完退出零上报、点播未知时长不误清零且已知后正常裁剪', () async {
      final fixture = _createAuthFixture(loggedIn: true);
      var now = DateTime.fromMillisecondsSinceEpoch(1760000800 * 1000);
      final reporter = BiliProgressReporter(
        client: fixture.auth.client,
        authService: fixture.auth,
        nowProvider: () => now,
        enablePeriodicTimer: false,
      );

      // 3a. 直播流（isLive=true）：全流程零上报。
      reporter.startSession(
        const BiliProgressContext(
          aid: 0,
          cid: 4001,
          isLive: true,
          duration: Duration.zero,
        ),
      );
      expect(await reporter.onFirstFrame(position: Duration.zero), isFalse);
      now = now.add(const Duration(seconds: 20));
      expect(
        await reporter.onPositionChanged(const Duration(seconds: 20)),
        isFalse,
      );
      expect(
        await reporter.flushOnExit(position: const Duration(seconds: 25)),
        isFalse,
      );
      expect(fixture.adapter.requests, isEmpty);

      // 3b. 普通视频尚未出首帧（加载中退出）：零上报，不覆盖历史进度。
      reporter.startSession(
        const BiliProgressContext(
          aid: 4002,
          bvid: 'BV1loading001',
          cid: 400201,
          duration: Duration.zero,
        ),
      );
      expect(await reporter.flushOnExit(position: Duration.zero), isFalse);
      expect(fixture.adapter.requests, isEmpty);

      // 3c. 点播已出首帧但总时长暂为 0：保留正进度不误清零；后续拿到总时长 60s 后裁剪越界位置。
      reporter.startSession(
        const BiliProgressContext(
          aid: 4003,
          bvid: 'BV1unknownDur',
          cid: 400301,
          duration: Duration.zero,
        ),
      );
      expect(await reporter.onFirstFrame(position: Duration.zero), isTrue);
      now = now.add(const Duration(seconds: 15));
      expect(
        await reporter.onPositionChanged(const Duration(seconds: 45)),
        isTrue,
      );
      expect(fixture.adapter.requests.last.fields['played_time'], 45);

      reporter.updateDuration(const Duration(seconds: 60));
      now = now.add(const Duration(seconds: 5));
      expect(
        await reporter.flushOnExit(position: const Duration(seconds: 75)),
        isTrue,
      );
      expect(fixture.adapter.requests.last.fields['played_time'], 60);

      reporter.dispose();
      fixture.auth.dispose();
      fixture.dio.close();
    });

    test('BiliHistoryEntry 正确解析 PGC 的 seasonId 供历史页续播上报使用', () {
      final entry = BiliHistoryEntry.fromJson(<String, dynamic>{
        'kid': 28228738,
        'title': '测试番剧',
        'author_name': '番剧',
        'duration': 1440,
        'progress': 320,
        'view_at': 1760000000,
        'history': <String, dynamic>{
          'oid': 28228738,
          'epid': 700123,
          'cid': 889900,
          'business': 'pgc',
        },
      });
      expect(entry.business, 'pgc');
      expect(entry.seasonId, 28228738);
      expect(entry.episodeId, 700123);
    });
  });

  group('播放器与设置页 Widget 集成测试', () {
    testWidgets('BiliPlayerView 全生命周期集成：首帧 / 间隔 / 暂停 / 退后台 / 切集 / 退出 + 失败不影响播放', (
      tester,
    ) async {
      var failHeartbeat = false;
      final fixture = _createAuthFixture(
        loggedIn: true,
        handler: (options) async {
          if (failHeartbeat) {
            return _jsonBody({'code': -500, 'message': 'err'}, statusCode: 500);
          }
          return _jsonBody({'code': 0});
        },
      );
      var now = DateTime.fromMillisecondsSinceEpoch(1760001000 * 1000);
      final reporter = BiliProgressReporter(
        client: fixture.auth.client,
        authService: fixture.auth,
        nowProvider: () => now,
        enablePeriodicTimer: false,
      );
      final backend = _FakePlayerBackend();
      final videoService = _StubVideoService(
        fixture.auth.client,
        authService: fixture.auth,
      );
      final danmakuService = _StubDanmakuService(fixture.auth.client);

      var activeCid = 10101;
      late StateSetter outerSetState;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                outerSetState = setState;
                return SizedBox(
                  width: 360,
                  height: 220,
                  child: BiliPlayerView(
                    aid: 9001,
                    bvid: 'BV1playerInt1',
                    cid: activeCid,
                    authService: fixture.auth,
                    videoService: videoService,
                    danmakuService: danmakuService,
                    progressReporter: reporter,
                    backendFactory: () => backend,
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) 首帧初始化已自动发出。
      expect(fixture.adapter.requests.length, 1);
      expect(fixture.adapter.requests[0].path, BiliProgressReporter.heartbeatPath);
      expect(fixture.adapter.requests[0].fields['cid'], 10101);
      expect(fixture.adapter.requests[0].fields['played_time'], 0);

      // 2) 播放推进 15 秒触发间隔续报。
      now = now.add(const Duration(seconds: 15));
      backend.emitPosition(const Duration(seconds: 15));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(fixture.adapter.requests.length, 2);
      expect(fixture.adapter.requests[1].fields['played_time'], 15);

      // 3) 暂停触发补报。
      now = now.add(const Duration(seconds: 5));
      backend.emitPosition(const Duration(seconds: 20));
      await tester.pump();
      backend.emitPlaying(false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(fixture.adapter.requests.length, 3);
      expect(fixture.adapter.requests[2].fields['played_time'], 20);

      // 4) 恢复播放并退到后台触发补报。
      backend.emitPlaying(true);
      await tester.pump();
      now = now.add(const Duration(seconds: 6));
      backend.emitPosition(const Duration(seconds: 26));
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(fixture.adapter.requests.length, 4);
      expect(fixture.adapter.requests[3].fields['played_time'], 26);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();

      // 5) 模拟上报接口 500 失败：播放界面无错误遮罩，播放不受打断。
      failHeartbeat = true;
      now = now.add(const Duration(seconds: 16));
      backend.emitPosition(const Duration(seconds: 42));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(
        find.byKey(const ValueKey<String>('bili_player_error_panel')),
        findsNothing,
      );
      failHeartbeat = false;

      // 6) 切换分P（10101 -> 10102）：先补报旧分P 42s，再对新分P发首帧 0s。
      outerSetState(() => activeCid = 10102);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 20));
      final cid10101Requests = fixture.adapter.requests
          .where((r) => r.fields['cid'] == 10101)
          .toList();
      final cid10102Requests = fixture.adapter.requests
          .where((r) => r.fields['cid'] == 10102)
          .toList();
      expect(cid10101Requests.last.fields['played_time'], 42);
      expect(cid10102Requests.first.fields['played_time'], 0);

      // 7) 新分P播到 12 秒后退出播放页：补报 10102 = 12s。
      now = now.add(const Duration(seconds: 12));
      backend.emitPosition(const Duration(seconds: 12));
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 20));

      final final10102 = fixture.adapter.requests
          .where((r) => r.fields['cid'] == 10102)
          .toList();
      expect(final10102.length, 2);
      expect(final10102.last.fields['played_time'], 12);

      reporter.dispose();
      fixture.auth.dispose();
      fixture.dio.close();
    });

    testWidgets('BiliPlayerView 番剧（PGC）携带 epid 与 seasonId 走 playtime/report（毫秒）', (
      tester,
    ) async {
      final fixture = _createAuthFixture(loggedIn: true);
      var now = DateTime.fromMillisecondsSinceEpoch(1760002000 * 1000);
      final reporter = BiliProgressReporter(
        client: fixture.auth.client,
        authService: fixture.auth,
        nowProvider: () => now,
        enablePeriodicTimer: false,
      );
      final backend = _FakePlayerBackend();
      final videoService = _StubVideoService(
        fixture.auth.client,
        authService: fixture.auth,
      );
      final danmakuService = _StubDanmakuService(fixture.auth.client);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 360,
              height: 220,
              child: BiliPlayerView(
                aid: 6001,
                cid: 7001,
                epId: 8001,
                seasonId: 9001,
                isBangumi: true,
                authService: fixture.auth,
                videoService: videoService,
                danmakuService: danmakuService,
                progressReporter: reporter,
                backendFactory: () => backend,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      now = now.add(const Duration(seconds: 16));
      backend.emitPosition(const Duration(milliseconds: 16250));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 20));

      expect(fixture.adapter.requests.length, greaterThanOrEqualTo(2));
      for (final req in fixture.adapter.requests) {
        expect(req.path, BiliProgressReporter.pgcPlaytimeReportPath);
        expect(req.fields['epid'], 8001);
        expect(req.fields['sid'], 9001);
        expect(req.fields['type'], 3);
        expect(req.fields['sub_type'], 0);
      }
      expect(fixture.adapter.requests[0].fields['progress'], 0);
      expect(fixture.adapter.requests[1].fields['progress'], 16250);

      reporter.dispose();
      fixture.auth.dispose();
      fixture.dio.close();
    });

    testWidgets('设置页「同步观看进度到账号」开关默认开启、可持久化切换且可被设置搜索命中', (
      tester,
    ) async {
      final fixture = _createAuthFixture(loggedIn: true);

      await tester.pumpWidget(
        MaterialApp(
          home: BiliSettingsPage(authService: fixture.auth),
        ),
      );
      await tester.pumpAndSettle();

      final switchTile = find.byKey(
        const ValueKey<String>('bili_settings_sync_progress_switch'),
      );
      expect(switchTile, findsOneWidget);
      expect(find.text('同步观看进度到账号'), findsOneWidget);
      expect(GStorage.getSetting(SettingsKeys.biliSyncProgress), isTrue);

      final switchInkWell = tester.widget<InkWell>(
        find.descendant(of: switchTile, matching: find.byType(InkWell)),
      );
      await tester.runAsync(() async {
        switchInkWell.onTap!();
        await Future<void>.delayed(const Duration(milliseconds: 40));
      });
      await tester.pumpAndSettle();
      expect(GStorage.getSetting(SettingsKeys.biliSyncProgress), isFalse);

      // 校验全局设置搜索索引可命中该开关。
      for (final query in <String>['同步观看进度', 'tbjd', '历史同步']) {
        final hits = searchSettings(query);
        expect(
          hits.any((r) => r.entry.id == 'bili.sync_progress'),
          isTrue,
          reason: 'query "$query" should match bili.sync_progress',
        );
      }

      await tester.pumpWidget(const SizedBox.shrink());
      fixture.auth.dispose();
      fixture.dio.close();
    });
  });
}
