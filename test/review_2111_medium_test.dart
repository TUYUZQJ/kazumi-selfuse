import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/pages/bili/bili_player_page.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_comment_list.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_comment.dart';
import 'package:kazumi/services/bili/bili_danmaku.dart';
import 'package:kazumi/services/bili/bili_live_danmaku.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_video.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.rootPath);

  final String rootPath;

  @override
  Future<String?> getApplicationSupportPath() async => rootPath;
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

class _ControllablePlayerBackend implements BiliMediaPlayerBackend {
  final List<BiliPlaybackOpenRequest> openRequests =
      <BiliPlaybackOpenRequest>[];
  final List<String> lifecycleEvents = <String>[];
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

  Future<void> Function(BiliPlaybackOpenRequest request)? onOpenMedia;
  int stopCalls = 0;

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
  Duration buffer = Duration.zero;
  @override
  bool playing = false;
  @override
  bool buffering = false;
  @override
  double rate = 1.0;
  @override
  double volume = 100.0;

  @override
  Future<void> openMedia(BiliPlaybackOpenRequest request) async {
    openRequests.add(request);
    lifecycleEvents.add('open:${request.videoUrl}');
    if (onOpenMedia != null) {
      await onOpenMedia!(request);
    }
    playing = request.autoPlay;
    if (!_playing.isClosed) _playing.add(playing);
    if (!_dur.isClosed) _dur.add(duration);
  }

  @override
  Future<void> play() async {
    playing = true;
    if (!_playing.isClosed) _playing.add(true);
  }

  @override
  Future<void> pause() async {
    playing = false;
    if (!_playing.isClosed) _playing.add(false);
  }

  @override
  Future<void> playOrPause() async => playing ? pause() : play();

  @override
  Future<void> seek(Duration pos) async {
    position = pos;
    if (!_pos.isClosed) _pos.add(pos);
  }

  @override
  Future<void> setRate(double r) async => rate = r;

  @override
  Future<void> setVolume(double v) async => volume = v;

  @override
  Future<void> stop() async {
    stopCalls++;
    lifecycleEvents.add('stop');
    playing = false;
    if (!_playing.isClosed) _playing.add(false);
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

class _ControllableVideoService extends BiliVideoService {
  _ControllableVideoService(super.client, {super.authService});

  Future<BiliPlayUrlResult> Function(int cid, int? preferredQn)? onPlayUrl;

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
      return onPlayUrl!(cid, preferredQn);
    }
    throw UnimplementedError();
  }
}

class _NoopDanmakuService extends BiliDanmakuService {
  _NoopDanmakuService(super.client);

  @override
  Future<List<BiliRawDanmaku>> fetchRawDanmaku(
    int cid, {
    CancelToken? cancelToken,
  }) async => const <BiliRawDanmaku>[];
}

class _ManualLiveSocket implements BiliLiveSocketConnection {
  _ManualLiveSocket({this.autoReplyAuthCode});

  final int? autoReplyAuthCode;
  final StreamController<Uint8List> controller =
      StreamController<Uint8List>.broadcast();
  final List<Uint8List> sent = <Uint8List>[];
  bool closed = false;

  void sendAuthReply(int code) {
    if (!closed && !controller.isClosed) {
      controller.add(
        BiliLiveDanmakuPacketCodec.encodePacket(
          operation: BiliLiveDanmakuPacketCodec.opAuthReply,
          protocolVersion: BiliLiveDanmakuPacketCodec.protoPlainJson,
          body: utf8.encode('{"code":$code}'),
        ),
      );
    }
  }

  Future<void> simulateRemoteDrop() async {
    if (!controller.isClosed) {
      await controller.close();
    }
  }

  @override
  Stream<Uint8List> get stream => controller.stream;

  @override
  void add(Uint8List bytes) {
    sent.add(bytes);
    if (autoReplyAuthCode != null &&
        bytes.length >= BiliLiveDanmakuPacketCodec.headerLength) {
      final op = ByteData.sublistView(bytes).getUint32(8, Endian.big);
      if (op == BiliLiveDanmakuPacketCodec.opAuth) {
        scheduleMicrotask(() => sendAuthReply(autoReplyAuthCode!));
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

class _FakeCommentService extends BiliCommentService {
  _FakeCommentService(super.client);

  Future<BiliCommentPage> Function({
    required int oid,
    required int mode,
    required int nextCursor,
    required String nextOffset,
  })? onFetchComments;

  int fetchCalls = 0;

  @override
  Future<BiliCommentPage> fetchComments({
    required int oid,
    int type = BiliCommentService.typeVideo,
    int mode = BiliCommentService.modeHot,
    int nextCursor = 0,
    String nextOffset = '',
    int pageSize = 20,
    CancelToken? cancelToken,
  }) async {
    fetchCalls++;
    if (onFetchComments != null) {
      return onFetchComments!(
        oid: oid,
        mode: mode,
        nextCursor: nextCursor,
        nextOffset: nextOffset,
      );
    }
    return const BiliCommentPage(
      replies: <BiliCommentItem>[],
      topReplies: <BiliCommentItem>[],
      nextCursor: 0,
      nextOffset: '',
      isEnd: true,
      totalCount: 0,
      mode: BiliCommentService.modeHot,
    );
  }
}

BiliCommentItem _makeComment(int rpid, String text) {
  return BiliCommentItem(
    rpid: rpid,
    oid: 1001,
    type: BiliCommentService.typeVideo,
    root: 0,
    parent: 0,
    ctime: 1700000000,
    like: 1,
    rcount: 0,
    message: text,
    member: BiliCommentMember(mid: rpid, uname: '用户$rpid', avatar: ''),
  );
}

BiliPlayUrlResult _makeDashResult(
  String videoUrl, {
  List<String> backupUrls = const <String>[],
  int qn = 64,
}) {
  return BiliPlayUrlResult(
    quality: qn,
    format: 'mp4',
    timelengthMs: 120000,
    acceptQuality: <int>[80, 64, 32],
    acceptDescription: <String>['1080P 高清', '720P 高清', '480P 清晰'],
    qualityOptions: <BiliQualityOption>[
      BiliQualityOption.forQn(80),
      BiliQualityOption.forQn(64),
      BiliQualityOption.forQn(32),
    ],
    videoStreams: <BiliDashStream>[
      BiliDashStream(
        id: qn,
        baseUrl: videoUrl,
        backupUrls: backupUrls,
        bandwidth: 1500000,
        codecid: 7,
      ),
    ],
    audioStreams: <BiliDashStream>[
      const BiliDashStream(
        id: 30280,
        baseUrl: 'https://upos-sz-mirrorcos.bilivideo.com/audio.m4s',
        bandwidth: 192000,
      ),
    ],
    durlSegments: const <BiliDurlSegment>[],
    headers: const <String, String>{
      'Referer': BiliClient.defaultReferer,
      'User-Agent': BiliClient.defaultUserAgent,
    },
  );
}

void main() {
  late Directory tempDir;
  late PathProviderPlatform originalPathProvider;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    tempDir = await Directory.systemTemp.createTemp('kazumi_review_medium_');
    originalPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPathProvider(tempDir.path);
    Hive.init(tempDir.path);
    await GStorage.init();
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPathProvider;
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  // ==========================================================================
  // Item 1: 清晰度权限在请求参数层按「游客 / 普通登录 / 大会员」三态生效
  // ==========================================================================
  group('Item 1: playurl 请求参数三态权限过滤 (qn / fnval / fourk 一致性)', () {
    test('普通稿件与番剧两路按 游客 / 普通登录 / 大会员 三态严格发出匹配的 qn、fnval、fourk', () async {
      await GStorage.putSetting(SettingsKeys.biliMaxQuality, 0);
      await GStorage.flushSettings();

      final captured = <({String path, String? qn, String? fnval, String? fourk})>[];
      final dio = Dio()
        ..httpClientAdapter = _StubAdapter((options) async {
          final path = options.uri.path;
          if (path == '/x/web-interface/nav') {
            return _jsonBody(<String, dynamic>{
              'code': 0,
              'data': <String, dynamic>{
                'wbi_img': <String, dynamic>{
                  'img_url':
                      'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png',
                  'sub_url':
                      'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png',
                },
              },
            });
          }
          if (path == '/x/player/wbi/playurl' ||
              path == '/pgc/player/web/v2/playurl') {
            captured.add((
              path: path,
              qn: options.uri.queryParameters['qn'],
              fnval: options.uri.queryParameters['fnval'],
              fourk: options.uri.queryParameters['fourk'],
            ));
            final payload = <String, dynamic>{
              'quality': 32,
              'accept_quality': <int>[120, 80, 64, 32],
              'accept_description': <String>['4K', '1080P', '720P', '480P'],
              'durl': <Map<String, dynamic>>[
                <String, dynamic>{
                  'order': 1,
                  'length': 60000,
                  'size': 1000,
                  'url': 'https://upos.example/v.mp4',
                },
              ],
            };
            return _jsonBody(<String, dynamic>{
              'code': 0,
              path == '/pgc/player/web/v2/playurl' ? 'result' : 'data': payload,
            });
          }
          return _jsonBody(<String, dynamic>{'code': 0, 'data': <String, dynamic>{}});
        });

      final client = BiliClient(
        dio: dio,
        credentialsProvider: () => const BiliCredentials(buvid3: 'TEST_BUVID'),
      );
      final videoService = BiliVideoService(client);

      // 1. 游客（自动档 + 显式请求 4K）：普通稿件与番剧均 qn=32, fourk=0, fnval=dashFnvalBasic
      await videoService.fetchPlayUrl(
        bvid: 'BV1GuestAuto',
        cid: 1,
        isLoggedInOverride: false,
        isVipOverride: false,
      );
      await videoService.fetchPlayUrl(
        bvid: 'BV1Guest4K',
        cid: 1,
        preferredQn: BiliQualityOption.qn4k,
        isLoggedInOverride: false,
        isVipOverride: true, // 未登录时即使误传 vip=true 也必须按游客处理
      );
      await videoService.fetchBangumiPlayUrl(
        epId: 101,
        isLoggedInOverride: false,
        isVipOverride: false,
      );

      // 2. 普通登录（自动档 + 显式请求 1080P+(112) / 4K(120)）：严格钳制到 qn=80, fourk=0, fnval=dashFnvalBasic
      await videoService.fetchPlayUrl(
        bvid: 'BV1LoginAuto',
        cid: 2,
        isLoggedInOverride: true,
        isVipOverride: false,
      );
      await videoService.fetchPlayUrl(
        bvid: 'BV1Login4K',
        cid: 2,
        preferredQn: BiliQualityOption.qn4k,
        isLoggedInOverride: true,
        isVipOverride: false,
      );
      await videoService.fetchBangumiPlayUrl(
        epId: 102,
        preferredQn: BiliQualityOption.qn1080pPlus,
        isLoggedInOverride: true,
        isVipOverride: false,
      );

      // 3. 大会员（自动档 → 4K全特性；显式 1080P → fourk=0 且不含 4K/8K 位；番剧 8K → 4048+fourk=1）
      await videoService.fetchPlayUrl(
        bvid: 'BV1VipAuto',
        cid: 3,
        isLoggedInOverride: true,
        isVipOverride: true,
      );
      await videoService.fetchPlayUrl(
        bvid: 'BV1Vip1080',
        cid: 3,
        preferredQn: BiliQualityOption.qn1080p,
        isLoggedInOverride: true,
        isVipOverride: true,
      );
      await videoService.fetchBangumiPlayUrl(
        epId: 103,
        preferredQn: BiliQualityOption.qn8k,
        isLoggedInOverride: true,
        isVipOverride: true,
      );

      // 4. 非 DASH (dash=false)：大会员也不应发 fourk=1，fnval=1
      await videoService.fetchPlayUrl(
        bvid: 'BV1VipDurl',
        cid: 4,
        dash: false,
        isLoggedInOverride: true,
        isVipOverride: true,
      );

      expect(captured, hasLength(10));

      // 游客 3 条
      for (var i = 0; i < 3; i++) {
        expect(captured[i].qn, '32');
        expect(captured[i].fourk, '0');
        expect(captured[i].fnval, '${BiliVideoService.dashFnvalBasic}');
      }

      // 普通登录 3 条（最高钳制 80，绝不发 112/120 或 fourk=1）
      for (var i = 3; i < 6; i++) {
        expect(captured[i].qn, '80');
        expect(captured[i].fourk, '0');
        expect(captured[i].fnval, '${BiliVideoService.dashFnvalBasic}');
      }

      // 大会员自动档
      expect(captured[6].qn, '120');
      expect(captured[6].fourk, '1');
      expect(captured[6].fnval, '${BiliVideoService.dashFnvalAll}');

      // 大会员显式 1080P：fourk=0，fnval 不含 4K/HDR/杜比视界/8K
      expect(captured[7].qn, '80');
      expect(captured[7].fourk, '0');
      expect(captured[7].fnval, '${BiliVideoService.dashFnvalVipStandard}');

      // 大会员番剧 8K
      expect(captured[8].qn, '127');
      expect(captured[8].fourk, '1');
      expect(captured[8].fnval, '${BiliVideoService.dashFnvalAll}');

      // 非 DASH
      expect(captured[9].fnval, '1');
      expect(captured[9].fourk, '0');
    });
  });

  // ==========================================================================
  // Item 2: 切分P / 画质 / CDN 的原生 open 代次校验与串行防交错
  // ==========================================================================
  group('Item 2: BiliPlayerView 原生 open 代次校验与串行防交错', () {
    testWidgets('快速连切分P P1→P2→P3 时旧 open 触发 stop 清音频、过期的 P2 原生 open 被跳过、最终只播 P3', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await GStorage.putSetting(SettingsKeys.biliMaxQuality, 0);
        await GStorage.putSetting(SettingsKeys.biliUseDanmaku, false);
        await GStorage.flushSettings();
      });

      final openP1Completer = Completer<void>();
      final backend = _ControllablePlayerBackend()
        ..onOpenMedia = (req) async {
          if (req.videoUrl.contains('p1.m4s')) {
            await openP1Completer.future;
          }
        };

      final auth = BiliAuthService(
        store: _InMemoryStore(
          credentials: const BiliCredentials(
            sessdata: 'LOGGED_IN',
            buvid3: 'TEST_BUVID',
          ),
        ),
      );
      final videoService = _ControllableVideoService(auth.client, authService: auth)
        ..onPlayUrl = (cid, preferredQn) async {
          return _makeDashResult('https://upos-sz-mirrorcos.bilivideo.com/p$cid.m4s');
        };
      final danmakuService = _NoopDanmakuService(auth.client);

      Widget buildWithCid(int cid) {
        return MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 240,
              child: BiliPlayerView(
                bvid: 'BV1RapidPart',
                aid: 100,
                cid: cid,
                useDanmakuOverride: false,
                authService: auth,
                videoService: videoService,
                danmakuService: danmakuService,
                backendFactory: () => backend,
              ),
            ),
          ),
        );
      }

      // 1. 打开 P1，原生 openMedia 挂起在 openP1Completer
      await tester.pumpWidget(buildWithCid(1));
      await tester.pump();
      await tester.pump();
      expect(backend.openRequests.map((r) => r.videoUrl), <String>[
        'https://upos-sz-mirrorcos.bilivideo.com/p1.m4s',
      ]);

      // 2. P1 原生 open 尚未结束时，快速连续切到 P2、再切到 P3
      await tester.pumpWidget(buildWithCid(2));
      await tester.pump();
      await tester.pumpWidget(buildWithCid(3));
      await tester.pump();

      // 此时队列仍在等 P1 完成，P2 和 P3 都不能抢先并发进入原生 open
      expect(backend.openRequests.length, 1);

      // 3. 放行 P1：P1 结束后发现代次已过立即 stop()，排队的 P2 在原生 open 前被代次拦截跳过，最终打开 P3
      openP1Completer.complete();
      await tester.pumpAndSettle();

      expect(backend.stopCalls, greaterThanOrEqualTo(1));
      expect(
        backend.openRequests.map((r) => r.videoUrl).toList(),
        <String>[
          'https://upos-sz-mirrorcos.bilivideo.com/p1.m4s',
          'https://upos-sz-mirrorcos.bilivideo.com/p3.m4s',
        ],
      );
      expect(
        backend.lifecycleEvents,
        containsAllInOrder(<String>[
          'open:https://upos-sz-mirrorcos.bilivideo.com/p1.m4s',
          'stop',
          'open:https://upos-sz-mirrorcos.bilivideo.com/p3.m4s',
        ]),
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      auth.dispose();
    });

    testWidgets('快速连点切换 CDN 线路时，中间过期线路被跳过，最终稳定落在最新线路', (tester) async {
      await tester.runAsync(() async {
        await GStorage.putSetting(SettingsKeys.biliMaxQuality, 0);
        await GStorage.putSetting(SettingsKeys.biliUseDanmaku, false);
        await GStorage.flushSettings();
      });

      final firstSwitchCompleter = Completer<void>();
      var openIndex = 0;
      final backend = _ControllablePlayerBackend()
        ..onOpenMedia = (req) async {
          openIndex++;
          if (openIndex == 2) {
            await firstSwitchCompleter.future;
          }
        };

      final auth = BiliAuthService(
        store: _InMemoryStore(
          credentials: const BiliCredentials(
            sessdata: 'LOGGED_IN',
            buvid3: 'TEST_BUVID',
          ),
        ),
      );
      final videoService = _ControllableVideoService(auth.client, authService: auth)
        ..onPlayUrl = (cid, preferredQn) async {
          return _makeDashResult(
            'https://upos-sz-mirrorcos.bilivideo.com/cdn1.m4s',
            backupUrls: const <String>[
              'https://upos-sz-mirrorhw.bilivideo.com/cdn2.m4s',
              'https://upos-sz-mirrorali.bilivideo.com/cdn3.m4s',
              'https://upos-sz-mirrorbd.bilivideo.com/cdn4.m4s',
            ],
          );
        };
      final danmakuService = _NoopDanmakuService(auth.client);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 240,
              child: BiliPlayerView(
                bvid: 'BV1CdnSwitch',
                aid: 200,
                cid: 10,
                useDanmakuOverride: false,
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
      expect(backend.openRequests.last.videoUrl, contains('cdn1.m4s'));

      // 连续点击切换线路 3 次（cdn2 挂起期间快速切到 cdn3、cdn4）
      final switchBtn = find.byKey(const ValueKey<String>('bili_player_switch_line'));
      await tester.tap(switchBtn);
      await tester.pump();
      await tester.tap(switchBtn);
      await tester.pump();
      await tester.tap(switchBtn);
      await tester.pump();

      firstSwitchCompleter.complete();
      await tester.pumpAndSettle();

      // cdn3 被原生 open 前代次检查直接跳过，最终落点为 cdn4
      final openedUrls = backend.openRequests.map((r) => r.videoUrl).toList();
      expect(openedUrls.any((u) => u.contains('cdn3.m4s')), isFalse);
      expect(openedUrls.last, contains('cdn4.m4s'));

      // 校验 DASH mpv 命令计划总是先清空 audio-files，避免旧音轨残留
      final plan = BiliDashMpvCommandPlan.build(backend.openRequests.last);
      expect(plan.commands.first, <String>['change-list', 'audio-files', 'clr', '']);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      auth.dispose();
    });
  });

  // ==========================================================================
  // Item 3: WBI 初始化与业务请求取消域分离（端到端验证）
  // ==========================================================================
  group('Item 3: WBI 与 buvid3 共享初始化取消域隔离', () {
    test('冷启动并发两个 WBI 业务请求时，取消请求 A 不影响请求 B 正常完成', () async {
      final spiCompleter = Completer<ResponseBody>();
      final navCompleter = Completer<ResponseBody>();
      var navCalls = 0;
      var searchCalls = 0;

      final dio = Dio()
        ..httpClientAdapter = _StubAdapter((options) async {
          final path = options.uri.path;
          if (path == '/x/frontend/finger/spi') {
            return spiCompleter.future;
          }
          if (path == '/x/web-interface/nav') {
            navCalls++;
            return navCompleter.future;
          }
          if (path == '/x/web-interface/wbi/search/type') {
            searchCalls++;
            return _jsonBody(<String, dynamic>{
              'code': 0,
              'data': <String, dynamic>{'keyword': options.uri.queryParameters['keyword']},
            });
          }
          return _jsonBody(<String, dynamic>{'code': 0, 'data': <String, dynamic>{}});
        });

      final client = BiliClient(dio: dio);
      final tokenA = CancelToken();
      final tokenB = CancelToken();

      final reqA = client.getJson(
        '${BiliClient.apiBaseUrl}/x/web-interface/wbi/search/type',
        queryParameters: <String, Object?>{'keyword': 'alpha'},
        signWbi: true,
        cancelToken: tokenA,
      );
      final reqB = client.getJson(
        '${BiliClient.apiBaseUrl}/x/web-interface/wbi/search/type',
        queryParameters: <String, Object?>{'keyword': 'beta'},
        signWbi: true,
        cancelToken: tokenB,
      );

      // 在 spi 阶段取消请求 A
      tokenA.cancel('page_a_closed');
      await expectLater(
        reqA,
        throwsA(
          isA<BiliException>().having(
            (e) => e.kind,
            'kind',
            BiliErrorKind.cancelled,
          ),
        ),
      );

      // 放行共享 spi 与 nav，请求 B 必须顺利拿到签名并完成搜索
      spiCompleter.complete(
        _jsonBody(<String, dynamic>{
          'code': 0,
          'data': <String, dynamic>{'b_3': 'SHARED-BUVID3'},
        }),
      );
      await Future<void>.delayed(Duration.zero);
      navCompleter.complete(
        _jsonBody(<String, dynamic>{
          'code': -101,
          'data': <String, dynamic>{
            'wbi_img': <String, dynamic>{
              'img_url':
                  'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png',
              'sub_url':
                  'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png',
            },
          },
        }),
      );

      final resultB = await reqB;
      expect(resultB, isA<Map<String, dynamic>>());
      expect((resultB as Map<String, dynamic>)['keyword'], 'beta');
      expect(navCalls, 1);
      expect(searchCalls, 1);
    });
  });

  // ==========================================================================
  // Item 4: 直播弹幕按鉴权结果码连通、断线指数退避重连、退页清理与越界不崩
  // ==========================================================================
  group('Item 4: 直播弹幕鉴权确认、指数退避重连、清理与越界防护', () {
    test('未收到 opAuthReply(code=0) 前保持 connecting；鉴权拒绝不进入 connectedWs', () async {
      final sockets = <_ManualLiveSocket>[];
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
                  'img_url':
                      'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png',
                  'sub_url':
                      'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png',
                },
              },
            });
          }
          return _jsonBody(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              'token': 'LIVE_TOK',
              'host_list': <Map<String, dynamic>>[
                <String, dynamic>{'host': 'h1.live.bilibili.com', 'wss_port': 443},
                <String, dynamic>{'host': 'h2.live.bilibili.com', 'wss_port': 443},
              ],
            },
          });
        });

      final client = BiliClient(
        dio: dio,
        credentialsProvider: () => const BiliCredentials(buvid3: 'BUVID_LIVE'),
      );
      final service = BiliLiveDanmakuService(client);
      final controller = BiliLiveDanmakuController(
        roomId: 8888,
        service: service,
        authTimeout: const Duration(milliseconds: 200),
        initialReconnectDelay: const Duration(seconds: 10),
        socketConnector: (url, headers) async {
          final s = _ManualLiveSocket();
          sockets.add(s);
          return s;
        },
      );

      final startFuture = controller.start();
      // 等待 h1 连接并发送 auth 包
      for (var i = 0; i < 20 && sockets.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(sockets, hasLength(1));
      expect(sockets[0].sent, hasLength(1));
      // 尚未收到 opAuthReply 前，绝不能提前显示 connectedWs！
      expect(controller.connectionState, BiliLiveDanmakuConnectionState.connecting);

      // h1 返回鉴权失败 code=-101 → 关闭 h1 并尝试 h2，依然保持 connecting
      sockets[0].sendAuthReply(-101);
      for (var i = 0; i < 20 && sockets.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(sockets[0].closed, isTrue);
      expect(sockets, hasLength(2));
      expect(controller.connectionState, BiliLiveDanmakuConnectionState.connecting);

      // h2 返回鉴权成功 code=0 → 此时才真正进入 connectedWs
      sockets[1].sendAuthReply(0);
      await startFuture;
      expect(controller.connectionState, BiliLiveDanmakuConnectionState.connectedWs);

      await controller.stop();
      controller.dispose();
    });

    test('断线后按指数退避自动 WSS 重连恢复 connectedWs，退出 stop/dispose 后彻底停止不再重连', () async {
      final sockets = <_ManualLiveSocket>[];
      var connectAttempts = 0;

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
                  'img_url':
                      'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png',
                  'sub_url':
                      'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png',
                },
              },
            });
          }
          return _jsonBody(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              'token': 'LIVE_TOK_$connectAttempts',
              'host_list': <Map<String, dynamic>>[
                <String, dynamic>{'host': 'ws.live.bilibili.com', 'wss_port': 443},
              ],
            },
          });
        });

      final client = BiliClient(
        dio: dio,
        credentialsProvider: () => const BiliCredentials(buvid3: 'BUVID_RECONN'),
      );
      final service = BiliLiveDanmakuService(client);
      final controller = BiliLiveDanmakuController(
        roomId: 9999,
        service: service,
        pollInterval: const Duration(seconds: 5),
        authTimeout: const Duration(milliseconds: 200),
        initialReconnectDelay: const Duration(milliseconds: 25),
        maxReconnectDelay: const Duration(milliseconds: 200),
        maxReconnectAttempts: 5,
        socketConnector: (url, headers) async {
          connectAttempts++;
          if (connectAttempts == 2) {
            // 首次重连模拟失败，验证指数退避继续调度第 2 次重连
            throw const SocketException('transient disconnect');
          }
          final s = _ManualLiveSocket(autoReplyAuthCode: 0);
          sockets.add(s);
          return s;
        },
      );

      // 校验指数退避曲线（25ms -> 50ms -> 100ms -> 200ms -> 200ms 封顶）
      expect(controller.computeReconnectDelay(0), const Duration(milliseconds: 25));
      expect(controller.computeReconnectDelay(1), const Duration(milliseconds: 50));
      expect(controller.computeReconnectDelay(2), const Duration(milliseconds: 100));
      expect(controller.computeReconnectDelay(3), const Duration(milliseconds: 200));
      expect(controller.computeReconnectDelay(4), const Duration(milliseconds: 200));

      await controller.start();
      expect(controller.connectionState, BiliLiveDanmakuConnectionState.connectedWs);
      expect(connectAttempts, 1);

      // 模拟服务端断线：立刻切入轮询保底并调度退避重连
      await sockets.first.simulateRemoteDrop();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(
        controller.connectionState,
        BiliLiveDanmakuConnectionState.pollingFallback,
      );

      // 等待第 1 次重连（25ms，抛异常）+ 第 2 次重连（50ms，成功）
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (controller.connectionState !=
              BiliLiveDanmakuConnectionState.connectedWs &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      expect(controller.connectionState, BiliLiveDanmakuConnectionState.connectedWs);
      expect(connectAttempts, 3);
      expect(controller.reconnectAttempts, 0);

      // 再次断线后立即退出（stop + dispose），确认彻底清理且后续不再发起重连
      final attemptsBeforeDispose = connectAttempts;
      await sockets.last.simulateRemoteDrop();
      await controller.stop();
      controller.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(connectAttempts, attemptsBeforeDispose);
      expect(sockets.every((s) => s.closed), isTrue);
    });

    test('decodeFrame 面对越界/截断/畸形二进制帧与异常 JSON 均安全返回不崩溃', () {
      // 1. 短于 16 字节头
      expect(
        BiliLiveDanmakuPacketCodec.decodeFrame(Uint8List.fromList(<int>[1, 2, 3])).messages,
        isEmpty,
      );

      // 2. packetLength 越界 (0xFFFFFFFF)
      final hugeLen = ByteData(16)
        ..setUint32(0, 0xFFFFFFFF, Endian.big)
        ..setUint16(4, 16, Endian.big)
        ..setUint16(6, 0, Endian.big)
        ..setUint32(8, 5, Endian.big);
      expect(
        BiliLiveDanmakuPacketCodec.decodeFrame(hugeLen.buffer.asUint8List()).messages,
        isEmpty,
      );

      // 3. hdrLen > packetLength 且 hdrLen = 0
      final badHdr1 = ByteData(20)
        ..setUint32(0, 20, Endian.big)
        ..setUint16(4, 32, Endian.big)
        ..setUint16(6, 0, Endian.big)
        ..setUint32(8, 5, Endian.big);
      expect(
        BiliLiveDanmakuPacketCodec.decodeFrame(badHdr1.buffer.asUint8List()).messages,
        isEmpty,
      );
      final badHdr2 = ByteData(20)
        ..setUint32(0, 20, Endian.big)
        ..setUint16(4, 0, Endian.big)
        ..setUint16(6, 0, Endian.big)
        ..setUint32(8, 5, Endian.big);
      expect(
        BiliLiveDanmakuPacketCodec.decodeFrame(badHdr2.buffer.asUint8List()).messages,
        isEmpty,
      );

      // 4. 截断心跳包 (body < 4 bytes) & 畸形 authReply JSON
      final shortPop = BiliLiveDanmakuPacketCodec.encodePacket(
        operation: BiliLiveDanmakuPacketCodec.opHeartbeatReply,
        body: const <int>[1, 2],
      );
      expect(BiliLiveDanmakuPacketCodec.decodeFrame(shortPop).popularity, isNull);

      final badAuth = BiliLiveDanmakuPacketCodec.encodePacket(
        operation: BiliLiveDanmakuPacketCodec.opAuthReply,
        protocolVersion: BiliLiveDanmakuPacketCodec.protoPlainJson,
        body: utf8.encode('{broken_json'),
      );
      final decodedAuth = BiliLiveDanmakuPacketCodec.decodeFrame(badAuth);
      expect(decodedAuth.isAuthReply, isTrue);
      expect(decodedAuth.authReplyCode, isNull);
    });
  });

  // ==========================================================================
  // Item 5: 主评论重复页自动推进游标或停止并给出提示
  // ==========================================================================
  group('Item 5: BiliCommentList 重复页防卡死与自动推进', () {
    testWidgets('连续 N=2 页游标推进但均无新增评论时自动停止分页并展示提示', (tester) async {
      final client = BiliClient();
      final service = _FakeCommentService(client)
        ..onFetchComments = ({
          required int oid,
          required int mode,
          required int nextCursor,
          required String nextOffset,
        }) async {
          if (nextOffset.isEmpty) {
            return BiliCommentPage(
              replies: <BiliCommentItem>[_makeComment(1, '第一页评论')],
              topReplies: const <BiliCommentItem>[],
              nextCursor: 1,
              nextOffset: 'cursor_1',
              isEnd: false,
              totalCount: 50,
              mode: mode,
            );
          }
          // 即使服务端不断更换 cursor，但始终返回已存在的 rpid=1
          final nextStep = nextCursor + 1;
          return BiliCommentPage(
            replies: <BiliCommentItem>[_makeComment(1, '第一页评论')],
            topReplies: const <BiliCommentItem>[],
            nextCursor: nextStep,
            nextOffset: 'cursor_$nextStep',
            isEnd: false,
            totalCount: 50,
            mode: mode,
          );
        };

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BiliCommentList(oid: 1001, commentService: service),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('第一页评论'), findsOneWidget);
      final loadMoreBtn = find.byKey(const ValueKey<String>('bili_comment_load_more'));
      expect(loadMoreBtn, findsOneWidget);

      await tester.tap(loadMoreBtn);
      await tester.pumpAndSettle();

      // 连续 2 页无新增后自动停止分页：隐藏「加载更多评论」，显示提示文案
      expect(find.byKey(const ValueKey<String>('bili_comment_load_more')), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('bili_comment_pagination_notice')),
        findsOneWidget,
      );
      expect(find.text('连续多页无新评论，已停止继续加载'), findsOneWidget);
      // 1 次首屏 + 2 次连续空页探测即止
      expect(service.fetchCalls, 3);
    });

    testWidgets('第 1 次加载更多全重复但游标推进、第 2 页有新评论时自动推进并展示新评论', (
      tester,
    ) async {
      final client = BiliClient();
      final service = _FakeCommentService(client)
        ..onFetchComments = ({
          required int oid,
          required int mode,
          required int nextCursor,
          required String nextOffset,
        }) async {
          if (nextOffset.isEmpty) {
            return BiliCommentPage(
              replies: <BiliCommentItem>[_makeComment(10, '首屏评论')],
              topReplies: const <BiliCommentItem>[],
              nextCursor: 1,
              nextOffset: 'offset_1',
              isEnd: false,
              totalCount: 20,
              mode: mode,
            );
          }
          if (nextOffset == 'offset_1') {
            return BiliCommentPage(
              replies: <BiliCommentItem>[_makeComment(10, '首屏评论')],
              topReplies: const <BiliCommentItem>[],
              nextCursor: 2,
              nextOffset: 'offset_2',
              isEnd: false,
              totalCount: 20,
              mode: mode,
            );
          }
          return BiliCommentPage(
            replies: <BiliCommentItem>[_makeComment(20, '自动推进后的新评论')],
            topReplies: const <BiliCommentItem>[],
            nextCursor: 3,
            nextOffset: 'offset_3',
            isEnd: true,
            totalCount: 20,
            mode: mode,
          );
        };

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BiliCommentList(oid: 1001, commentService: service),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey<String>('bili_comment_load_more')));
      await tester.pumpAndSettle();

      expect(find.text('首屏评论'), findsOneWidget);
      expect(find.text('自动推进后的新评论'), findsOneWidget);
      expect(service.fetchCalls, 3);
    });

    testWidgets('游标卡死返回重复页时立即停止并提示', (tester) async {
      final client = BiliClient();
      final service = _FakeCommentService(client)
        ..onFetchComments = ({
          required int oid,
          required int mode,
          required int nextCursor,
          required String nextOffset,
        }) async {
          return BiliCommentPage(
            replies: <BiliCommentItem>[_makeComment(1, '卡死评论')],
            topReplies: const <BiliCommentItem>[],
            nextCursor: 1,
            nextOffset: 'stuck_offset',
            isEnd: false,
            totalCount: 10,
            mode: mode,
          );
        };

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BiliCommentList(oid: 1001, commentService: service),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey<String>('bili_comment_load_more')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey<String>('bili_comment_load_more')), findsNothing);
      expect(find.text('评论游标未更新，已停止继续加载'), findsOneWidget);
      expect(service.fetchCalls, 2);
    });
  });

  // ==========================================================================
  // Item 6: Jellyfin 续播选集支持「已看后又重看」的各类组合场景
  // ==========================================================================
  group('Item 6: Jellyfin 续播选集支持已看后重看', () {
    test('无 resumeItems 时仅凭 LastPlayedDate + PlaybackPositionTicks 选中重看中的已看分集', () {
      final episodes = <JellyfinMediaItem>[
        JellyfinMediaItem(
          id: 'ep-1',
          name: '第 1 集',
          type: 'Episode',
          played: true,
          playbackPositionTicks: 420 * jellyfinTicksPerSecond,
          lastPlayedDate: DateTime.utc(2026, 12, 9, 10),
        ),
        JellyfinMediaItem(
          id: 'ep-2',
          name: '第 2 集',
          type: 'Episode',
          played: false,
          playbackPositionTicks: 180 * jellyfinTicksPerSecond,
          lastPlayedDate: DateTime.utc(2026, 12, 7, 10),
        ),
        const JellyfinMediaItem(
          id: 'ep-3',
          name: '第 3 集',
          type: 'Episode',
          played: false,
        ),
      ];

      final target = pickJellyfinSeriesTargetEpisode(episodes);
      expect(target?.id, 'ep-1');
    });

    test('resumeItems 含重看断点而 episodes 中断点为 0 时仍选中并保留最新断点与时间', () {
      final episodes = <JellyfinMediaItem>[
        JellyfinMediaItem(
          id: 'ep-1',
          name: '第 1 集',
          type: 'Episode',
          played: true,
          playbackPositionTicks: 0,
          lastPlayedDate: DateTime.utc(2026, 11, 1),
        ),
        JellyfinMediaItem(
          id: 'ep-2',
          name: '第 2 集',
          type: 'Episode',
          played: true,
          playbackPositionTicks: 0,
          lastPlayedDate: DateTime.utc(2026, 11, 2),
        ),
      ];
      final resumeItems = <JellyfinMediaItem>[
        JellyfinMediaItem(
          id: 'ep-2',
          name: '第 2 集',
          type: 'Episode',
          played: true,
          playbackPositionTicks: 500 * jellyfinTicksPerSecond,
          lastPlayedDate: DateTime.utc(2026, 12, 9, 12),
        ),
      ];

      final target = pickJellyfinSeriesTargetEpisode(
        episodes,
        resumeItems: resumeItems,
      );
      expect(target?.id, 'ep-2');
      expect(target?.playbackPositionTicks, 500 * jellyfinTicksPerSecond);
      expect(target?.lastPlayedDate, DateTime.utc(2026, 12, 9, 12));
    });

    test('全剧已看完且刚重看完第 2 集时，推进到第 3 集而非退回第 1 集；重看完末集才回第 1 集', () {
      final episodes = <JellyfinMediaItem>[
        JellyfinMediaItem(
          id: 'ep-1',
          name: '第 1 集',
          type: 'Episode',
          played: true,
          lastPlayedDate: DateTime.utc(2026, 11, 1),
        ),
        JellyfinMediaItem(
          id: 'ep-2',
          name: '第 2 集',
          type: 'Episode',
          played: true,
          lastPlayedDate: DateTime.utc(2026, 12, 9, 8),
        ),
        JellyfinMediaItem(
          id: 'ep-3',
          name: '第 3 集',
          type: 'Episode',
          played: true,
          lastPlayedDate: DateTime.utc(2026, 11, 3),
        ),
      ];

      expect(pickJellyfinSeriesTargetEpisode(episodes)?.id, 'ep-3');

      // 若存在旧的未完成断点（12月1日），但 12月9日刚重看完第 2 集，仍应推进到第 3 集
      final withStaleInProgress = <JellyfinMediaItem>[
        episodes[0].copyWith(
          playbackPositionTicks: 300 * jellyfinTicksPerSecond,
          lastPlayedDate: DateTime.utc(2026, 12, 1),
        ),
        episodes[1],
        episodes[2],
      ];
      expect(pickJellyfinSeriesTargetEpisode(withStaleInProgress)?.id, 'ep-3');

      // 若刚重看完最后一集（第 3 集），则回退第 1 集
      final finishedLast = <JellyfinMediaItem>[
        episodes[0],
        episodes[1],
        episodes[2].copyWith(lastPlayedDate: DateTime.utc(2026, 12, 9, 15)),
      ];
      expect(pickJellyfinSeriesTargetEpisode(finishedLast)?.id, 'ep-1');
    });
  });
}
