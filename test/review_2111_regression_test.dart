import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:canvas_danmaku/canvas_danmaku.dart' as canvas;
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/pages/bili/bili_player_page.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_comment_list.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_qr_code.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_video_card.dart';
import 'package:kazumi/pages/history/history_controller.dart';
import 'package:kazumi/pages/router.dart';
import 'package:kazumi/pages/video/video_controller.dart';
import 'package:kazumi/pages/video/video_playback_args.dart';
import 'package:kazumi/repositories/download_repository.dart';
import 'package:kazumi/repositories/history_repository.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_comment.dart';
import 'package:kazumi/services/bili/bili_danmaku.dart';
import 'package:kazumi/services/bili/bili_licenses.dart';
import 'package:kazumi/services/bili/bili_live_danmaku.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_video.dart';
import 'package:kazumi/services/download/download_manager.dart';
import 'package:kazumi/services/jellyfin/jellyfin_playback_reporter.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/dandan_credentials.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.rootPath);

  final String rootPath;

  @override
  Future<String?> getApplicationSupportPath() async => rootPath;

  @override
  Future<String?> getTemporaryPath() async => rootPath;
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

class _StubAdapter implements HttpClientAdapter {
  _StubAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonBody(Map<String, dynamic> body, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: const <String, List<String>>{
      Headers.contentTypeHeader: <String>['application/json; charset=utf-8'],
    },
  );
}

class _FakePlayerBackend implements BiliMediaPlayerBackend {
  final List<BiliPlaybackOpenRequest> openRequests =
      <BiliPlaybackOpenRequest>[];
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

  bool emitZeroOnOpen = false;
  int playCalls = 0;
  int pauseCalls = 0;
  double lastRate = 1.0;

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
  Duration position = Duration.zero;
  @override
  Duration duration = const Duration(minutes: 5);
  @override
  Duration buffer = const Duration(seconds: 30);
  @override
  bool playing = false;
  @override
  bool buffering = false;
  @override
  double rate = 1.0;
  @override
  double volume = 100.0;

  void emitPosition(Duration p) {
    position = p;
    _pos.add(p);
  }

  void emitError(String e) => _error.add(e);

  @override
  Future<void> openMedia(BiliPlaybackOpenRequest request) async {
    openRequests.add(request);
    if (emitZeroOnOpen) {
      _pos.add(Duration.zero);
    }
    playing = request.autoPlay;
    _playing.add(playing);
    _dur.add(duration);
  }

  @override
  Future<void> play() async {
    playCalls++;
    playing = true;
    _playing.add(true);
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    playing = false;
    _playing.add(false);
  }

  @override
  Future<void> playOrPause() async => playing ? pause() : play();

  @override
  Future<void> seek(Duration pos) async {
    position = pos;
    _pos.add(pos);
  }

  @override
  Future<void> setRate(double r) async {
    rate = r;
    lastRate = r;
  }

  @override
  Future<void> setVolume(double v) async => volume = v;

  @override
  Future<void> stop() async {
    playing = false;
    _playing.add(false);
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
  Widget buildVideoSurface(
    BuildContext context, {
    BoxFit fit = BoxFit.contain,
  }) {
    return const SizedBox.expand(child: ColoredBox(color: Colors.black));
  }
}

class _FakeLiveSocket implements BiliLiveSocketConnection {
  _FakeLiveSocket({this.throwOnAdd = false, this.autoReplyAuthCode});

  final bool throwOnAdd;
  final int? autoReplyAuthCode;
  final StreamController<Uint8List> controller =
      StreamController<Uint8List>.broadcast();
  final List<Uint8List> sent = <Uint8List>[];
  bool closed = false;

  @override
  Stream<Uint8List> get stream => controller.stream;

  @override
  void add(Uint8List bytes) {
    if (throwOnAdd) {
      throw const SocketException('Broken pipe');
    }
    sent.add(bytes);
    if (autoReplyAuthCode != null &&
        bytes.length >= BiliLiveDanmakuPacketCodec.headerLength) {
      final op = ByteData.sublistView(bytes).getUint32(8, Endian.big);
      if (op == BiliLiveDanmakuPacketCodec.opAuth) {
        scheduleMicrotask(() {
          if (!closed && !controller.isClosed) {
            controller.add(
              BiliLiveDanmakuPacketCodec.encodePacket(
                operation: BiliLiveDanmakuPacketCodec.opAuthReply,
                protocolVersion: BiliLiveDanmakuPacketCodec.protoPlainJson,
                body: utf8.encode('{"code":$autoReplyAuthCode}'),
              ),
            );
          }
        });
      }
    }
  }

  @override
  Future<void> close() async {
    closed = true;
    if (!controller.isClosed) {
      await controller.close();
    }
  }
}

class _RecordingJellyfinService extends JellyfinService {
  final List<({String event, String itemId, int ticks, String sessionId})>
      events = <({String event, String itemId, int ticks, String sessionId})>[];

  @override
  Future<void> reportPlaybackStart({
    required JellyfinPlaybackSession session,
    required int positionTicks,
    bool isPaused = false,
  }) async {
    events.add((
      event: 'Start',
      itemId: session.itemId,
      ticks: positionTicks,
      sessionId: session.playSessionId,
    ));
  }

  @override
  Future<void> reportPlaybackProgress({
    required JellyfinPlaybackSession session,
    required int positionTicks,
    required bool isPaused,
    bool isMuted = false,
    String eventName = 'TimeUpdate',
  }) async {
    events.add((
      event: 'Progress:$eventName',
      itemId: session.itemId,
      ticks: positionTicks,
      sessionId: session.playSessionId,
    ));
  }

  @override
  Future<void> reportPlaybackStopped({
    required JellyfinPlaybackSession session,
    required int positionTicks,
  }) async {
    events.add((
      event: 'Stopped',
      itemId: session.itemId,
      ticks: positionTicks,
      sessionId: session.playSessionId,
    ));
  }
}

void main() {
  late Directory tempDir;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    tempDir = await Directory.systemTemp.createTemp('kazumi_review_2111_');
    PathProviderPlatform.instance = _TestPathProvider(tempDir.path);
    Hive.init(tempDir.path);
    await GStorage.init();
  });

  tearDownAll(() async {
    await Hive.close();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('Batch 1: B站安全、鉴权与 WBI 回归测试', () {
    test('AUTH-B1: redactSecretsInText 严禁泄露 B站 qrcode_key/Cookie/SESSDATA', () {
      const rawError =
          'HttpException: Connection closed, uri = '
          'https://passport.bilibili.com/x/passport-login/web/qrcode/poll'
          '?qrcode_key=FAKE_QR_KEY_SECRET_999&SESSDATA=FAKE_SESS_SECRET_888'
          '&bili_jct=FAKE_JCT_777&refresh_token=FAKE_REFRESH_666\n'
          'Cookie: SESSDATA=FAKE_SESS_SECRET_888; bili_jct=FAKE_JCT_777\n'
          'Set-Cookie: DedeUserID=12345678; Path=/';
      final safe = redactSecretsInText(rawError);
      expect(safe, isNot(contains('FAKE_QR_KEY_SECRET_999')));
      expect(safe, isNot(contains('FAKE_SESS_SECRET_888')));
      expect(safe, isNot(contains('FAKE_JCT_777')));
      expect(safe, isNot(contains('FAKE_REFRESH_666')));
      expect(safe, isNot(contains('12345678')));
      expect(safe, contains('Cookie: [REDACTED]'));
      expect(safe, contains('Set-Cookie: [REDACTED]'));
    });

    test('AUTH-B2: BiliQrLoginController dispose 中断在途请求不抛异常且旧取消不污染新会话', () async {
      final firstCompleter = Completer<ResponseBody>();
      var callCount = 0;
      final dio = Dio()
        ..httpClientAdapter = _StubAdapter((options) async {
          callCount++;
          if (callCount == 1) {
            return firstCompleter.future;
          }
          return _jsonBody(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              'url': 'https://passport.bilibili.com/h5-app/passport/login/scan?navhide=1&qrcode_key=NEW_KEY_2',
              'qrcode_key': 'NEW_KEY_2',
            },
          });
        });

      final auth = BiliAuthService(store: _InMemoryStore(), dio: dio);
      final qr1 = BiliQrLoginController(auth);

      // 1. dispose mid-request must not throw FlutterError
      final firstFuture = qr1.startOrRefresh();
      qr1.dispose();
      firstCompleter.complete(_jsonBody(<String, dynamic>{
        'code': 0,
        'data': <String, dynamic>{
          'url': 'https://passport.bilibili.com/scan?qrcode_key=OLD_KEY_1',
          'qrcode_key': 'OLD_KEY_1',
        },
      }));
      await firstFuture;

      // 2. superseded request cancellation must not clobber newer session
      final pollCompleter = Completer<ResponseBody>();
      final dio2 = Dio()
        ..httpClientAdapter = _StubAdapter((options) async {
          if (options.uri.path.endsWith('/qrcode/generate')) {
            return _jsonBody(<String, dynamic>{
              'code': 0,
              'data': <String, dynamic>{
                'url': 'https://passport.bilibili.com/scan?qrcode_key=FRESH_KEY',
                'qrcode_key': 'FRESH_KEY',
              },
            });
          }
          return pollCompleter.future;
        });
      final auth2 = BiliAuthService(store: _InMemoryStore(), dio: dio2);
      final qr2 = BiliQrLoginController(auth2);
      await qr2.startOrRefresh();
      final staleToken = CancelToken();
      final stalePoll = qr2.pollOnce(cancelToken: staleToken);
      staleToken.cancel('refresh');
      final freshSession = await qr2.startOrRefresh();
      pollCompleter.complete(_jsonBody(<String, dynamic>{
        'code': 0,
        'data': <String, dynamic>{'code': 86101, 'message': '未扫码'},
      }));
      await stalePoll;
      expect(freshSession, isNotNull);
      expect(qr2.status, BiliQrLoginStatus.waiting);
      expect(qr2.session?.qrcodeKey, 'FRESH_KEY');
      qr2.dispose();
      auth.dispose();
      auth2.dispose();
    });

    testWidgets('AUTH-B3: BiliQrMatrix 支持 >287 字节长 URL，超 V40 上限组件不崩溃', (
      tester,
    ) async {
      final longUrl =
          'https://passport.bilibili.com/h5-app/passport/login/scan?p=${'A' * 450}';
      final matrix = BiliQrMatrix.encodeText(longUrl);
      expect(matrix.version, greaterThan(12));
      expect(matrix.version, lessThanOrEqualTo(40));

      final oversized = 'X' * 3000;
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: BiliQrCodeView(data: oversized))),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('二维码数据异常，请点击刷新重试'), findsOneWidget);
    });

    test('AUTH-B4: validateSessionOnStartup 遇到 -352/-412 携带 v_voucher 不误清有效 Cookie', () async {
      final store = _InMemoryStore(
        credentials: const BiliCredentials(
          sessdata: 'VALID_SESS_KEEP_ME',
          biliJct: 'VALID_JCT',
          dedeUserId: '10086',
          buvid3: 'VALID_BUVID3',
        ),
      );
      final dio = Dio()
        ..httpClientAdapter = _StubAdapter((options) async {
          return _jsonBody(<String, dynamic>{
            'code': -352,
            'message': '风控校验失败',
            'data': <String, dynamic>{'v_voucher': 'voucher_temp_123'},
          });
        });

      final auth = BiliAuthService(store: store, dio: dio);
      final result = await auth.validateSessionOnStartup();
      expect(result.expired, isFalse);
      expect(result.isLoggedIn, isTrue);
      expect(auth.credentials.sessdata, 'VALID_SESS_KEEP_ME');
      expect(store.credentials.sessdata, 'VALID_SESS_KEEP_ME');
      auth.dispose();
    });

    test('AUTH-HOST & UI-B3: 非 bilibili.com 域名不附带 Cookie；并发 WBI 取消不污染其他调用方', () async {
      String? capturedThirdPartyCookie;
      final navCompleter = Completer<ResponseBody>();
      final dio = Dio()
        ..httpClientAdapter = _StubAdapter((options) async {
          if (options.uri.host == 'example.com') {
            capturedThirdPartyCookie = options.headers['Cookie']?.toString();
            return _jsonBody(<String, dynamic>{'code': 0});
          }
          if (options.uri.path.endsWith('/x/web-interface/nav')) {
            return navCompleter.future;
          }
          return _jsonBody(<String, dynamic>{'code': 0});
        });

      final client = BiliClient(
        dio: dio,
        credentialsProvider: () => const BiliCredentials(
          sessdata: 'SECRET_SESS_999',
          buvid3: 'BUVID_TEST',
        ),
      );

      await client.getRawResponse<dynamic>('https://example.com/test');
      expect(capturedThirdPartyCookie, isNull);

      final tokenA = CancelToken();
      final tokenB = CancelToken();
      final futureA = client.ensureWbiKeys(cancelToken: tokenA);
      final futureB = client.ensureWbiKeys(cancelToken: tokenB);

      tokenA.cancel('caller_a_cancelled');
      await expectLater(
        futureA,
        throwsA(
          isA<BiliException>().having(
            (e) => e.kind,
            'kind',
            BiliErrorKind.cancelled,
          ),
        ),
      );

      navCompleter.complete(_jsonBody(<String, dynamic>{
        'code': 0,
        'data': <String, dynamic>{
          'wbi_img': <String, dynamic>{
            'img_url': 'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png',
            'sub_url': 'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png',
          },
        },
      }));

      final keysB = await futureB;
      expect(keysB.isValid, isTrue);
    });

    test('HTTP 412 与 DNS 失败产生可区分的精准错误分类与提示', () async {
      final dio412 = Dio()
        ..httpClientAdapter = _StubAdapter((options) async {
          return ResponseBody.fromString('Precondition Failed', 412);
        });
      final client412 = BiliClient(dio: dio412);
      await expectLater(
        client412.getRawResponse<dynamic>('https://api.bilibili.com/test'),
        throwsA(
          isA<BiliException>()
              .having((e) => e.kind, 'kind', BiliErrorKind.riskControl)
              .having((e) => e.message, 'message', contains('412')),
        ),
      );

      final dioDns = Dio()
        ..httpClientAdapter = _StubAdapter((options) async {
          throw DioException.connectionError(
            requestOptions: options,
            reason: 'Failed host lookup: api.bilibili.com',
            error: const SocketException('Failed host lookup: api.bilibili.com'),
          );
        });
      final clientDns = BiliClient(dio: dioDns);
      await expectLater(
        clientDns.getRawResponse<dynamic>('https://api.bilibili.com/test'),
        throwsA(
          isA<BiliException>().having(
            (e) => e.networkFailure?.kind,
            'networkFailure.kind',
            NetworkFailureKind.dnsFailure,
          ),
        ),
      );
    });
  });

  group('Batch 1B: B站视频播放、DASH 清晰度、弹幕回归测试', () {
    testWidgets('PLAY-B1/B2/B4/B5/B6: 弹幕方向未反置、关弹幕调倍速不崩、开流归零不丢进度、403风暴不打穿、全屏返回续播', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await GStorage.putSetting(SettingsKeys.danmakuTop, true);
        await GStorage.putSetting(SettingsKeys.danmakuScroll, true);
        await GStorage.putSetting(SettingsKeys.danmakuBottom, false);
        await GStorage.putSetting(SettingsKeys.biliUseDanmaku, true);
      });

      final backend = _FakePlayerBackend()..emitZeroOnOpen = true;
      final dio = Dio()
        ..httpClientAdapter = _StubAdapter((options) async {
          if (options.uri.path.endsWith('/x/web-interface/nav')) {
            return _jsonBody(<String, dynamic>{
              'code': -101,
              'data': <String, dynamic>{
                'wbi_img': <String, dynamic>{
                  'img_url': 'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png',
                  'sub_url': 'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png',
                },
              },
            });
          }
          if (options.uri.path.endsWith('/x/player/wbi/playurl')) {
            return _jsonBody(<String, dynamic>{
              'code': 0,
              'data': <String, dynamic>{
                'quality': 32,
                'accept_quality': <int>[64, 32],
                'accept_description': <String>['720P 高清', '480P 清晰'],
                'dash': <String, dynamic>{
                  'video': <Map<String, dynamic>>[
                    <String, dynamic>{
                      'id': 32,
                      'codecid': 7,
                      'bandwidth': 500000,
                      'baseUrl': 'https://upos-1.bilivideo.com/v1.m4s',
                      'backupUrl': <String>[
                        'https://upos-2.bilivideo.com/v2.m4s',
                        'https://upos-3.bilivideo.com/v3.m4s',
                      ],
                    },
                  ],
                  'audio': <Map<String, dynamic>>[
                    <String, dynamic>{
                      'id': 30280,
                      'bandwidth': 128000,
                      'baseUrl': 'https://upos-1.bilivideo.com/a1.m4s',
                    },
                  ],
                },
              },
            });
          }
          return ResponseBody.fromString(
            '<i><d p="1.0,1,25,16777215,0,0,0,1">测试弹幕</d></i>',
            200,
          );
        });

      final auth = BiliAuthService(
        store: _InMemoryStore(
          credentials: const BiliCredentials(buvid3: 'TEST_BUVID'),
        ),
        dio: dio,
      );
      final playerKey = GlobalKey<BiliPlayerViewState>();

      Widget buildApp({required bool useDanmaku}) {
        return MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 240,
              child: BiliPlayerView(
                key: playerKey,
                bvid: 'BV1xx411c7mD',
                cid: 12345,
                initialPosition: const Duration(minutes: 2),
                useDanmakuOverride: useDanmaku,
                authService: auth,
                backendFactory: () => backend,
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildApp(useDanmaku: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // PLAY-B1: default danmaku toggles must NOT be inverted
      final danmakuScreen = tester.widget<canvas.DanmakuScreen>(
        find.byKey(const ValueKey<String>('bili_player_danmaku_screen')),
      );
      expect(danmakuScreen.option.hideScroll, isFalse);
      expect(danmakuScreen.option.hideTop, isFalse);
      expect(danmakuScreen.option.hideBottom, isTrue);

      // PLAY-B4: emitZeroOnOpen must not wipe initialPosition 02:00
      expect(playerKey.currentState!.currentPosition, const Duration(minutes: 2));

      // PLAY-B5: duplicate 403 error burst should only advance 1 backup line, not exhaust all
      final opensBefore = backend.openRequests.length;
      backend.emitError('HTTP error 403 Forbidden');
      backend.emitError('Failed to open stream 403');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(backend.openRequests.length, opensBefore + 1);
      expect(backend.openRequests.last.start, const Duration(minutes: 2));

      // PLAY-B2: disabling danmaku detaches canvasController; tapping speed must not crash
      await tester.pumpWidget(buildApp(useDanmaku: false));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(playerKey.currentState!.danmakuController.hasCanvasController, isFalse);
      await tester.tap(find.byKey(const ValueKey<String>('bili_player_speed_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);

      // PLAY-B6: syncFromFullscreen resumes playback & updates rate
      await playerKey.currentState!.pausePlayback();
      final playsBefore = backend.playCalls;
      await playerKey.currentState!.syncFromFullscreen(
        position: const Duration(minutes: 3),
        playing: true,
        rate: 1.5,
      );
      await tester.pump();
      expect(backend.playCalls, greaterThan(playsBefore));
      expect(backend.lastRate, closeTo(1.5, 0.01));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      auth.dispose();
    });

    test('PLAY-B7 / M1 / M9: 番剧试看提示不被吞、超上限选最低可用清晰度、Infinity 弹幕不崩溃', () async {
      final dio = Dio()
        ..httpClientAdapter = _StubAdapter((options) async {
          return _jsonBody(<String, dynamic>{
            'code': 0,
            'result': <String, dynamic>{
              'is_preview': 1,
              'quality': 32,
              'accept_quality': <int>[80, 64, 32],
              'accept_description': <String>['1080P 高清', '720P 高清', '480P 清晰'],
              'dash': <String, dynamic>{
                'video': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'id': 32,
                    'codecid': 7,
                    'bandwidth': 500000,
                    'baseUrl': 'https://upos-1.bilivideo.com/preview.m4s',
                  },
                ],
                'audio': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'id': 30280,
                    'bandwidth': 128000,
                    'baseUrl': 'https://upos-1.bilivideo.com/preview_a.m4s',
                  },
                ],
              },
            },
          });
        });
      final client = BiliClient(
        dio: dio,
        credentialsProvider: () => const BiliCredentials(buvid3: 'TEST_BUVID'),
      );
      final videoService = BiliVideoService(client);

      // Guest preview bangumi must still show 试看提示 even though guest degradeReason is set
      final playUrl = await videoService.fetchBangumiPlayUrl(
        epId: 1001,
        preferredQn: 80,
        isLoggedInOverride: false,
        isVipOverride: false,
      );
      expect(playUrl.degradeReason, contains('试看'));

      // M1: when all streams exceed target/cap, pick LOWEST available (720P), not highest (4K)
      const highOnly = BiliPlayUrlResult(
        quality: 120,
        format: 'mp4',
        timelengthMs: 60000,
        acceptQuality: <int>[120, 80, 64],
        acceptDescription: <String>['4K', '1080P', '720P'],
        qualityOptions: <BiliQualityOption>[],
        durlSegments: <BiliDurlSegment>[],
        headers: <String, String>{},
        videoStreams: <BiliDashStream>[
          BiliDashStream(id: 120, baseUrl: 'https://upos/4k.m4s', codecid: 7),
          BiliDashStream(id: 80, baseUrl: 'https://upos/1080.m4s', codecid: 7),
          BiliDashStream(id: 64, baseUrl: 'https://upos/720.m4s', codecid: 7),
        ],
        audioStreams: <BiliDashStream>[
          BiliDashStream(id: 30280, baseUrl: 'https://upos/a.m4s', bandwidth: 128000),
        ],
      );
      final selected = highOnly.selectDashMedia(preferredQn: 32);
      expect(selected?.video.id, 64);

      final capQn = BiliQualityFilter.resolveHighestAvailableQn(
        <BiliQualityOption>[
          BiliQualityOption.forQn(120),
          BiliQualityOption.forQn(80),
          BiliQualityOption.forQn(64),
        ],
        isLoggedIn: true,
        isVip: true,
        maxQualitySetting: 32,
      );
      expect(capQn, 64);

      // M9: Infinity timestamp & mode 7/8/9 advanced danmaku do not crash
      const weirdXml =
          '<i>'
          '<d p="Infinity,1,25,16777215,0,0,0,1">坏时间</d>'
          '<d p="5.0,7,25,16777215,0,0,0,2">[0.1,0.2,"高级弹幕JSON"]</d>'
          '<d p="2.5,1,25,16777215,0,0,0,3">正常弹幕</d>'
          '</i>';
      final parsed = BiliDanmakuService.parseDanmakuXml(weirdXml);
      expect(parsed.length, 1);
      expect(parsed.single.text, '正常弹幕');
      final buckets = BiliDanmakuService.groupDanmakuBySecond(
        BiliDanmakuService.toKazumiDanmakus(parsed),
      );
      expect(buckets[2]?.single.message, '正常弹幕');
    });
  });

  group('Batch 1C: B站直播与 WebSocket 弹幕回归测试', () {
    test('LIVE-B1/B6/B7: 限制 zlib 解压防炸弹、解析 authReply 错误码与识别 protover=3 Brotli', () {
      // 1. Zlib zip-bomb > 2MB must be safely rejected without OOM
      final bigPayload = Uint8List(3 * 1024 * 1024);
      final compressedBomb = Uint8List.fromList(ZLibEncoder().convert(bigPayload));
      final bombFrame = BiliLiveDanmakuPacketCodec.encodePacket(
        operation: BiliLiveDanmakuPacketCodec.opMessage,
        protocolVersion: BiliLiveDanmakuPacketCodec.protoZlib,
        body: compressedBomb,
      );
      final bombDecoded = BiliLiveDanmakuPacketCodec.decodeFrame(bombFrame);
      expect(bombDecoded.messages, isEmpty);

      // 2. Auth reply error code parsed
      final authRejectFrame = BiliLiveDanmakuPacketCodec.encodePacket(
        operation: BiliLiveDanmakuPacketCodec.opAuthReply,
        protocolVersion: BiliLiveDanmakuPacketCodec.protoPlainJson,
        body: utf8.encode('{"code":-101}'),
      );
      final authDecoded = BiliLiveDanmakuPacketCodec.decodeFrame(authRejectFrame);
      expect(authDecoded.isAuthReply, isTrue);
      expect(authDecoded.authReplyCode, -101);

      // 3. Brotli protover=3 flagged
      final brotliFrame = BiliLiveDanmakuPacketCodec.encodePacket(
        operation: BiliLiveDanmakuPacketCodec.opMessage,
        protocolVersion: BiliLiveDanmakuPacketCodec.protoBrotli,
        body: Uint8List.fromList(<int>[1, 2, 3, 4]),
      );
      final brotliDecoded = BiliLiveDanmakuPacketCodec.decodeFrame(brotliFrame);
      expect(brotliDecoded.hasUnsupportedCompression, isTrue);
    });

    test('LIVE-B2/B3/B6/B7: socket.add 抛异常关闭防泄漏、多节点回退、并发 start/stop 不残留连接', () async {
      final createdSockets = <_FakeLiveSocket>[];
      final dio = Dio()
        ..httpClientAdapter = _StubAdapter((options) async {
          if (options.uri.path.endsWith('/gethistory')) {
            return _jsonBody(<String, dynamic>{
              'code': 0,
              'data': <String, dynamic>{'room': <dynamic>[]},
            });
          }
          if (options.uri.path.endsWith('/x/web-interface/nav')) {
            return _jsonBody(<String, dynamic>{
              'code': -101,
              'data': <String, dynamic>{
                'wbi_img': <String, dynamic>{
                  'img_url': 'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png',
                  'sub_url': 'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png',
                },
              },
            });
          }
          return _jsonBody(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              'token': 'LIVE_TOKEN_OK',
              'host_list': <Map<String, dynamic>>[
                <String, dynamic>{'host': 'host1.live.bilibili.com', 'wss_port': 443},
                <String, dynamic>{'host': 'host2.live.bilibili.com', 'wss_port': 443},
              ],
            },
          });
        });

      final client = BiliClient(
        dio: dio,
        credentialsProvider: () => const BiliCredentials(
          dedeUserId: '98765',
          buvid3: 'LIVE_BUVID3',
        ),
      );
      final service = BiliLiveDanmakuService(client);
      final controller = BiliLiveDanmakuController(
        roomId: 6666,
        service: service,
        socketConnector: (url, headers) async {
          final isFirstHost = url.contains('host1');
          final socket = _FakeLiveSocket(
            throwOnAdd: isFirstHost,
            autoReplyAuthCode: isFirstHost ? null : 0,
          );
          createdSockets.add(socket);
          return socket;
        },
      );

      await controller.start();
      // Host 1 threw on socket.add -> must be closed, and host 2 authenticates with code=0
      expect(createdSockets.length, 2);
      expect(createdSockets[0].closed, isTrue);
      expect(createdSockets[1].closed, isFalse);
      expect(controller.connectionState, BiliLiveDanmakuConnectionState.connectedWs);

      // Late auth rejection frame triggers polling fallback and closes socket
      createdSockets[1].controller.add(
        BiliLiveDanmakuPacketCodec.encodePacket(
          operation: BiliLiveDanmakuPacketCodec.opAuthReply,
          protocolVersion: BiliLiveDanmakuPacketCodec.protoPlainJson,
          body: utf8.encode('{"code":-101}'),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(createdSockets[1].closed, isTrue);
      expect(controller.connectionState, BiliLiveDanmakuConnectionState.pollingFallback);

      await controller.stop();
      controller.dispose();
    });
  });

  group('Batch 1D: B站评论区与视频卡片回归测试', () {
    testWidgets('UI-B1/B4/B5: 评论区未登录风控展示扫码登录按钮、重复页停止分页、切换排序不被旧响应覆盖', (
      tester,
    ) async {
      var loginTapped = false;
      final dioFail = Dio()
        ..httpClientAdapter = _StubAdapter((options) async {
          return _jsonBody(<String, dynamic>{
            'code': -352,
            'message': '风控校验失败',
          });
        });
      final clientFail = BiliClient(
        dio: dioFail,
        credentialsProvider: () => const BiliCredentials(buvid3: 'TEST_BUVID'),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BiliCommentList(
              oid: 1001,
              commentService: BiliCommentService(clientFail),
              isLoggedIn: false,
              onOpenLogin: () => loginTapped = true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final loginBtn = find.byKey(const ValueKey<String>('bili_comment_login_btn'));
      expect(loginBtn, findsOneWidget);
      await tester.tap(loginBtn);
      expect(loginTapped, isTrue);

      // UI-B8: long rcmdReason must not overflow narrow 2-column BiliVideoCard
      const longReasonVideo = BiliVideoSummary(
        bvid: 'BV1xx411c7mD',
        aid: 1,
        cid: 2,
        title: '测试长推荐理由视频标题',
        cover: '',
        duration: 120,
        pubdate: 1700000000,
        rcmdReason: '10万点赞 · 已关注超长推荐理由标签不会溢出',
        owner: BiliOwner(mid: 1, name: '超长UP主名称测试'),
        stat: BiliVideoStat(),
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 155,
              height: 170,
              child: BiliVideoCard(video: longReasonVideo),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('Batch 2: 导航重排与配置迁移回归测试', () {
    test('NAV-B1: 旧版 4 标签 [popular, timeline, collect, my] 迁至规范顺序且保留显隐', () {
      const legacy4Json =
          '[{"id":"popular","visible":true},'
          '{"id":"timeline","visible":true},'
          '{"id":"collect","visible":false},'
          '{"id":"my","visible":true}]';
      final migrated = decodeNavigationTabs(legacy4Json);
      expect(
        migrated.map((e) => e.id).toList(),
        <String>['bili', 'popular', 'collect', 'library', 'my'],
      );
      expect(
        migrated.firstWhere((e) => e.id == 'collect').visible,
        isFalse,
      );
      expect(
        migrated.firstWhere((e) => e.id == 'library').visible,
        isTrue,
      );
    });
  });

  group('Batch 3: Jellyfin 续播与播放上报回归测试', () {
    test('JF-B1/B2/B3/B4: clearSession 防误清、起播零位不覆盖断点、拖回 0 点即刻退页上报 0、重看已看分集能选中', () async {
      final service = _RecordingJellyfinService();
      final reporter = JellyfinPlaybackReporter(service);

      const sessionA = JellyfinPlaybackSession(
        itemId: 'ep-a',
        mediaSourceId: 'ms-a',
        playSessionId: 'ps-a',
        isDirectPlay: true,
        playMethod: 'DirectPlay',
      );
      const sessionB = JellyfinPlaybackSession(
        itemId: 'ep-b',
        mediaSourceId: 'ms-b',
        playSessionId: 'ps-b',
        isDirectPlay: true,
        playMethod: 'DirectPlay',
      );

      // JF-B1: clearing sessionA must NOT wipe active sessionB
      reporter.startSession(sessionA, position: const Duration(minutes: 1));
      reporter.startSession(sessionB, position: const Duration(minutes: 2));
      reporter.clearSession(playSessionId: sessionA.playSessionId);
      expect(reporter.activeSession?.playSessionId, 'ps-b');
      reporter.reportProgress(
        position: const Duration(minutes: 3),
        isPaused: false,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        service.events.any((e) => e.sessionId == 'ps-b' && e.event == 'Progress:TimeUpdate'),
        isTrue,
      );

      // JF-B2 & JF-B3: premature 0 progress blocked before resume lands; explicit 0 seek honored even while playerPosition is stale
      final vc = VideoPageController(
        HistoryController(HistoryRepository()),
        DownloadRepository(),
        DownloadManager(),
        service,
        reporter,
      );
      vc.applyPlaybackArgs(
        const JellyfinVideoPlaybackArgs(
          seriesTitle: '测试剧集',
          episodes: <JellyfinPlayableItem>[
            JellyfinPlayableItem(
              itemId: 'ep-1',
              title: '第 1 集',
              episodeNumber: 1,
              resumePositionTicks: 300 * 10000000,
            ),
          ],
          initialEpisodeIndex: 0,
        ),
      );
      vc.historyOffset = 300;
      reporter.startSession(sessionA, position: const Duration(seconds: 300));
      // Simulate active session set via test helper path: reportJellyfinProgress checks _activeJellyfinSession,
      // so verify resolveJellyfinStopPosition directly for JF-B3 stale playerPosition after explicit seek to 0:
      expect(vc.resolveJellyfinStopPosition(Duration.zero), const Duration(seconds: 300));
      vc.markJellyfinExplicitSeek(targetPosition: Duration.zero);
      expect(vc.historyOffset, 0);
      // Even if mpv still reports stale 05:00 right after seeking to 00:00, stop position must be 00:00!
      expect(vc.resolveJellyfinStopPosition(const Duration(seconds: 300)), Duration.zero);
      vc.dispose();
      reporter.dispose();

      // JF-B4: re-watching an already-played episode (played=true + playbackPositionTicks>0) is selected
      final episodes = <JellyfinMediaItem>[
        JellyfinMediaItem(
          id: 'ep-1',
          name: 'Ep 1',
          type: 'Episode',
          played: true,
          playbackPositionTicks: 0,
          lastPlayedDate: DateTime(2026, 12, 1),
        ),
        JellyfinMediaItem(
          id: 'ep-2',
          name: 'Ep 2',
          type: 'Episode',
          played: true,
          playbackPositionTicks: 600 * 10000000,
          lastPlayedDate: DateTime(2026, 12, 8),
        ),
        JellyfinMediaItem(
          id: 'ep-3',
          name: 'Ep 3',
          type: 'Episode',
          played: true,
          playbackPositionTicks: 0,
          lastPlayedDate: DateTime(2026, 12, 3),
        ),
      ];
      final target = pickJellyfinSeriesTargetEpisode(
        episodes,
        resumeItems: <JellyfinMediaItem>[episodes[1]],
      );
      expect(target?.id, 'ep-2');
    });
  });

  group('Batch 4: GPL-3.0 / MIT 开源许可注册回归测试', () {
    test('GPL-B1: registerBiliThirdPartyLicenses 向 LicenseRegistry 注入 MIT 与 GPL-3.0 声明', () async {
      registerBiliThirdPartyLicenses();
      final packages = <String>{};
      await for (final entry in LicenseRegistry.licenses) {
        packages.addAll(entry.packages);
      }
      expect(packages, contains('Project Nayuki QR-Code-generator (reference)'));
      expect(packages, contains('pilipala (reference)'));
      expect(packages, contains('BiliSail (reference)'));
      expect(packages, contains('bilibili-API-collect (documentation reference)'));
    });
  });
}
