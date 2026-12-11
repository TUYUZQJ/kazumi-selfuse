import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:canvas_danmaku/canvas_danmaku.dart' as canvas;
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/widget/image_preview.dart';
import 'package:kazumi/pages/bili/bili_live_page.dart';
import 'package:kazumi/pages/bili/bili_player_page.dart';
import 'package:kazumi/pages/bili/bili_video_page.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_comment_list.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_quality_sheet.dart';
import 'package:kazumi/pages/player/controller/player_danmaku_controller.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_comment.dart';
import 'package:kazumi/services/bili/bili_danmaku.dart';
import 'package:kazumi/services/bili/bili_live.dart';
import 'package:kazumi/services/bili/bili_live_danmaku.dart';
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

// ============================================================================
// Fake 测试替身（不依赖真实网络与本地 libmpv 二进制）
// ============================================================================

class _InMemoryStore implements BiliCredentialStore {
  _InMemoryStore({BiliCredentials? credentials})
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
  final List<BiliPlaybackOpenRequest> openRequests =
      <BiliPlaybackOpenRequest>[];
  final List<String> calls = <String>[];
  Future<void>? openGate;
  Future<void>? disposeGate;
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
  Duration _curDur = const Duration(minutes: 3);
  Duration _curBuf = const Duration(seconds: 30);
  bool _isPlaying = false;
  bool _isBuffering = false;
  double _curRate = 1.0;
  double _curVolume = 100.0;
  bool disposed = false;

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

  void emitError(String message) {
    if (!_error.isClosed) _error.add(message);
  }

  void emitPosition(Duration position) {
    _curPos = position;
    if (!_pos.isClosed) _pos.add(position);
  }

  @override
  Future<void> openMedia(BiliPlaybackOpenRequest request) async {
    calls.add('open');
    openRequests.add(request);
    await openGate;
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
    calls.add('play');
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
    calls.add('stop');
    _isPlaying = false;
  }

  @override
  Future<void> dispose() async {
    calls.add('dispose');
    await disposeGate;
    disposed = true;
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
  _FakeVideoService(super.client, {super.authService});

  Future<BiliVideoDetail> Function({String? bvid, int? aid})? onDetail;
  Future<List<BiliVideoSummary>> Function({String? bvid, int? aid})? onRelated;
  Future<BiliPlayUrlResult> Function({
    String? bvid,
    int? aid,
    required int cid,
    int? preferredQn,
  })? onPlayUrl;

  final List<int> requestedCids = <int>[];
  final List<int?> requestedQns = <int?>[];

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
    requestedCids.add(cid);
    requestedQns.add(preferredQn);
    if (onPlayUrl != null) {
      return onPlayUrl!(
        bvid: bvid,
        aid: aid,
        cid: cid,
        preferredQn: preferredQn,
      );
    }
    throw UnimplementedError();
  }
}

class _FakeDanmakuService extends BiliDanmakuService {
  _FakeDanmakuService(super.client);

  Future<List<BiliRawDanmaku>> Function(int cid)? onFetchRaw;

  @override
  Future<List<BiliRawDanmaku>> fetchRawDanmaku(
    int cid, {
    CancelToken? cancelToken,
  }) async {
    if (onFetchRaw != null) return onFetchRaw!(cid);
    return const <BiliRawDanmaku>[];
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

  Future<BiliSubReplyPage> Function({
    required int oid,
    required int rootRpid,
    required int page,
  })? onFetchSubReplies;

  final List<String> requestedOffsets = <String>[];
  final List<(int rootRpid, int page)> subReplyCalls = <(int, int)>[];

  @override
  Future<BiliCommentPage> fetchComments({
    required int oid,
    int type = BiliCommentService.typeVideo,
    int mode = BiliCommentService.modeHot,
    int nextCursor = 0,
    String nextOffset = '',
    CancelToken? cancelToken,
  }) async {
    requestedOffsets.add(nextOffset);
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

  @override
  Future<BiliSubReplyPage> fetchSubReplies({
    required int oid,
    required int rootRpid,
    int type = BiliCommentService.typeVideo,
    int page = 1,
    int pageSize = 10,
    CancelToken? cancelToken,
  }) async {
    subReplyCalls.add((rootRpid, page));
    if (onFetchSubReplies != null) {
      return onFetchSubReplies!(oid: oid, rootRpid: rootRpid, page: page);
    }
    return const BiliSubReplyPage(
      replies: <BiliCommentItem>[],
      page: 1,
      pageSize: 10,
      totalCount: 0,
    );
  }
}

class _FakeLiveService extends BiliLiveService {
  _FakeLiveService(super.client);

  Future<BiliLiveRoom> Function(int roomId)? onRoomInfo;
  Future<BiliLivePlayInfo> Function(int roomId, int qn)? onPlayInfo;

  @override
  Future<BiliLiveRoom> fetchRoomInfo(
    int roomId, {
    CancelToken? cancelToken,
  }) async {
    if (onRoomInfo != null) return onRoomInfo!(roomId);
    return BiliLiveRoom(
      roomId: roomId,
      uid: 100,
      uname: '测试主播',
      title: '测试直播间标题',
      cover: '',
      areaName: '虚拟主播',
      online: 12345,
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
    throw UnimplementedError();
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

class _FakeLiveSocket implements BiliLiveSocketConnection {
  final StreamController<Uint8List> _incoming =
      StreamController<Uint8List>.broadcast();
  final List<Uint8List> sentPackets = <Uint8List>[];
  bool closed = false;

  void pushServerBytes(Uint8List bytes) {
    if (!_incoming.isClosed) _incoming.add(bytes);
  }

  @override
  Stream<Uint8List> get stream => _incoming.stream;

  @override
  void add(Uint8List bytes) {
    sentPackets.add(bytes);
    if (bytes.length >= BiliLiveDanmakuPacketCodec.headerLength) {
      final op = ByteData.sublistView(bytes).getUint32(8, Endian.big);
      if (op == BiliLiveDanmakuPacketCodec.opAuth) {
        scheduleMicrotask(() {
          if (!closed) {
            pushServerBytes(
              BiliLiveDanmakuPacketCodec.encodePacket(
                operation: BiliLiveDanmakuPacketCodec.opAuthReply,
                protocolVersion: BiliLiveDanmakuPacketCodec.protoPlainJson,
                body: utf8.encode('{"code":0}'),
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
    await _incoming.close();
  }
}

Map<String, dynamic> _sampleDashPlayUrlJson() {
  return <String, dynamic>{
    'quality': 80,
    'format': 'hdflv2',
    'timelength': 180000,
    'accept_quality': <int>[120, 112, 80, 64, 32, 16],
    'accept_description': <String>[
      '4K 超清',
      '1080P+ 高码率',
      '1080P 高清',
      '720P 高清',
      '480P 清晰',
      '360P 流畅',
    ],
    'dash': <String, dynamic>{
      'video': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 80,
          'baseUrl': 'https://xy123.mcdn.bilivideo.cn/v80-pcdn.m4s',
          'backupUrl': <String>[
            'https://upos-sz-mirrorcos.bilivideo.com/v80-upos.m4s',
            'https://cn-gd-cdn.bilivideo.com/v80-backup.m4s',
          ],
          'bandwidth': 2800000,
          'mimeType': 'video/mp4',
          'codecs': 'avc1.640028',
          'width': 1920,
          'height': 1080,
          'codecid': 7,
        },
        <String, dynamic>{
          'id': 32,
          'baseUrl': 'https://upos-sz-mirrorcos.bilivideo.com/v32-upos.m4s',
          'backupUrl': <String>[
            'https://cn-sh-cdn.bilivideo.com/v32-backup.m4s',
          ],
          'bandwidth': 900000,
          'mimeType': 'video/mp4',
          'codecs': 'avc1.64001F',
          'width': 852,
          'height': 480,
          'codecid': 7,
        },
      ],
      'audio': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 30216,
          'baseUrl': 'https://upos-sz-mirrorcos.bilivideo.com/a64.m4s',
          'bandwidth': 64000,
          'mimeType': 'audio/mp4',
          'codecs': 'mp4a.40.2',
        },
        <String, dynamic>{
          'id': 30280,
          'baseUrl': 'https://upos-sz-mirrorcos.bilivideo.com/a192.m4s',
          'backupUrl': <String>[
            'https://cn-gd-cdn.bilivideo.com/a192-backup.m4s',
          ],
          'bandwidth': 192000,
          'mimeType': 'audio/mp4',
          'codecs': 'mp4a.40.2',
        },
      ],
    },
  };
}

Map<String, dynamic> _sampleLivePlayInfoJson() {
  return <String, dynamic>{
    'room_id': 777888,
    'uid': 42,
    'live_status': 1,
    'playurl_info': <String, dynamic>{
      'playurl': <String, dynamic>{
        'g_qn_desc': <Map<String, dynamic>>[
          <String, dynamic>{'qn': 10000, 'desc': '原画'},
          <String, dynamic>{'qn': 400, 'desc': '蓝光'},
        ],
        'stream': <Map<String, dynamic>>[
          <String, dynamic>{
            'protocol_name': 'http_stream',
            'format': <Map<String, dynamic>>[
              <String, dynamic>{
                'format_name': 'flv',
                'codec': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'codec_name': 'avc',
                    'current_qn': 10000,
                    'accept_qn': <int>[10000, 400],
                    'base_url': '/live-bvc/777888.flv',
                    'url_info': <Map<String, dynamic>>[
                      <String, dynamic>{
                        'host': 'https://d1--cn-gotcha04.bilivideo.com',
                        'extra': '?expires=999',
                      },
                    ],
                  },
                ],
              },
            ],
          },
          <String, dynamic>{
            'protocol_name': 'http_hls',
            'format': <Map<String, dynamic>>[
              <String, dynamic>{
                'format_name': 'fmp4',
                'codec': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'codec_name': 'avc',
                    'current_qn': 10000,
                    'accept_qn': <int>[10000, 400],
                    'base_url': '/live-bvc/777888/index.m3u8',
                    'url_info': <Map<String, dynamic>>[
                      <String, dynamic>{
                        'host': 'https://d1--cn-gotcha05.bilivideo.com',
                        'extra': '?expires=999',
                      },
                    ],
                  },
                ],
              },
            ],
          },
        ],
      },
    },
  };
}

Widget _wrapMaterial(Widget child) {
  return MaterialApp(
    home: child,
  );
}

_FakeVideoService _playableVideoService(BiliAuthService auth) {
  return _FakeVideoService(auth.client, authService: auth)
    ..onPlayUrl = ({bvid, aid, required cid, preferredQn}) async {
      return BiliPlayUrlResult.fromJson(
        _sampleDashPlayUrlJson(),
        headers: auth.client.buildPlaybackHeaders(),
        isLoggedIn: false,
        isVip: false,
        requestedQuality: preferredQn,
      );
    };
}

void main() {
  late Directory tempDir;
  late PathProviderPlatform originalPathProvider;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('kazumi_bili_batch3b_');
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

  group('B 站视频播放交接', () {
    testWidgets('从详情点相关推荐，旧后端释放后才起播，返回不自动重播旧视频', (tester) async {
      final auth = BiliAuthService(store: _InMemoryStore());
      addTearDown(auth.dispose);
      const related = BiliVideoSummary(
        aid: 2,
        bvid: 'BV_related',
        cid: 102,
        title: '相关推荐测试视频',
        cover: '',
        duration: 60,
        pubdate: 0,
        owner: BiliOwner(mid: 1, name: '测试 UP'),
        stat: BiliVideoStat(),
      );
      final videoService = _playableVideoService(auth)
        ..onDetail = ({bvid, aid}) async {
          return BiliVideoDetail(
            aid: aid!,
            bvid: bvid!,
            cid: aid + 100,
            title: '视频 $aid',
            desc: '',
            cover: '',
            duration: 60,
            pubdate: 0,
            tname: '',
            owner: related.owner,
            stat: related.stat,
            pages: const [],
          );
        }
        ..onRelated = ({bvid, aid}) async => aid == 1 ? [related] : [];
      final firstReleased = Completer<void>();
      final first = _FakePlayerBackend()..disposeGate = firstReleased.future;
      final second = _FakePlayerBackend();
      final firstDanmaku = PlayerDanmakuController(
        isLocalPlayback: () => false,
      );
      final danmaku = _FakeDanmakuService(auth.client)
        ..onFetchRaw = (cid) async => BiliDanmakuService.parseDanmakuXml(
          '<i><d p="3.0,1,25,16777215,0,0,u,1">第一条</d>'
          '<d p="3.0,1,25,16777215,0,0,u,2">第二条</d></i>',
        );
      final module = createModule(
        register: (c) {
          c.route(
            '/bili/video',
            child: (context, state) {
              final args =
                  (state.arguments as BiliVideoRouteArgs?) ??
                  const BiliVideoRouteArgs(bvid: 'BV_first', aid: 1, cid: 101);
              return BiliVideoDetailPage(
                args: args,
                authService: auth,
                videoService: videoService,
                danmakuService: danmaku,
                danmakuController: args.aid == 1 ? firstDanmaku : null,
                backendFactory: () => args.aid == 1 ? first : second,
              );
            },
          );
        },
      );
      await tester.pumpWidget(
        ModularApp(
          module: module,
          initialRoute: '/bili/video',
          child: Builder(
            builder: (context) => MaterialApp.router(
              routerConfig: ModularApp.routerConfigOf(context),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(first.playing, isTrue);
      final firstCanvas = firstDanmaku.canvasController;

      try {
        first.emitPosition(const Duration(seconds: 3));
        await tester.pump();
        await tester.tap(find.text(related.title));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(first.calls, ['open', 'play', 'stop', 'dispose']);
        expect(first.playing, isFalse);
        expect(firstCanvas.isRunning(), isFalse);
        expect(firstDanmaku.hasCanvasController, isFalse);
        expect(firstDanmaku.danDanmakus, isEmpty);
        expect(second.calls, isEmpty);
      } finally {
        firstReleased.complete();
        await tester.pump();
      }

      await tester.pumpAndSettle();
      expect(first.disposed, isTrue);
      expect(second.calls, ['open', 'play']);
      expect(second.playing, isTrue);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(second.calls, ['open', 'play', 'stop', 'dispose']);
      expect(second.disposed, isTrue);
      expect(first.calls, ['open', 'play', 'stop', 'dispose']);
      expect([first, second].where((backend) => backend.playing), isEmpty);
      expect(find.byTooltip('继续播放'), findsOneWidget);
    });

    testWidgets('第一个开流未完成时快速切三次，只有最后一个后端起播', (tester) async {
      final auth = BiliAuthService(store: _InMemoryStore());
      addTearDown(auth.dispose);
      final videoService = _playableVideoService(auth);
      final nav = GlobalKey<NavigatorState>();
      final openGate = Completer<void>();
      final first = _FakePlayerBackend()..openGate = openGate.future;
      final second = _FakePlayerBackend();
      final third = _FakePlayerBackend();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: nav,
          home: const Scaffold(body: Text('上一级')),
        ),
      );

      Future<void> pushPlayer(int id, _FakePlayerBackend backend) async {
        unawaited(
          nav.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => BiliPlayerPage(
                args: BiliPlayerRouteArgs(aid: id, cid: 100 + id),
                authService: auth,
                videoService: videoService,
                danmakuService: _FakeDanmakuService(auth.client),
                backendFactory: () => backend,
              ),
            ),
          ),
        );
        await tester.pump();
      }

      try {
        await pushPlayer(1, first);
        await tester.pump();
        expect(first.calls, ['open']);
        await pushPlayer(2, second);
        await pushPlayer(3, third);
        expect(third.calls, isEmpty);
      } finally {
        openGate.complete();
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(first.calls, ['open', 'stop', 'dispose']);
      expect(second.calls, ['stop', 'dispose']);
      expect(third.calls, ['open', 'play']);
      expect([first, second, third].where((backend) => backend.playing), [
        third,
      ]);

      // 模拟 Android 系统返回键，退出动画结束前即可释放当前播放器。
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(third.calls, ['open', 'play', 'stop', 'dispose']);
      expect(third.disposed, isTrue);
      await tester.pumpAndSettle();
      expect(
        [first, second, third].where((backend) => backend.playing),
        isEmpty,
      );
    });

    testWidgets('全屏进出复用同一后端且不重新 open，保持进度、倍速和暂停状态连续', (tester) async {
      final auth = BiliAuthService(store: _InMemoryStore());
      addTearDown(auth.dispose);
      final sharedBackend = _FakePlayerBackend();
      var createCount = 0;
      await tester.pumpWidget(
        _wrapMaterial(
          BiliVideoDetailPage(
            args: const BiliVideoRouteArgs(
              bvid: 'BV_fullscreen',
              aid: 1,
              cid: 101,
            ),
            authService: auth,
            videoService: _playableVideoService(auth),
            danmakuService: _FakeDanmakuService(auth.client),
            backendFactory: () {
              createCount++;
              return sharedBackend;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(createCount, 1);
      sharedBackend.emitPosition(const Duration(seconds: 12));
      await tester.pump();
      await tester.tap(find.byTooltip('全屏播放'));
      await tester.pumpAndSettle();
      // 进入全屏不销毁/重建后端，不重新 open 媒体。
      expect(createCount, 1);
      expect(sharedBackend.calls, ['open', 'play']);
      expect(sharedBackend.openRequests.length, 1);
      expect(sharedBackend.playing, isTrue);
      expect(sharedBackend.position, const Duration(seconds: 12));

      await tester.tap(find.byKey(const ValueKey('bili_player_speed_btn')));
      await tester.tap(find.byTooltip('暂停'));
      sharedBackend.emitPosition(const Duration(seconds: 34));
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      // 退出全屏仍复用同一后端，无 stop/dispose/重新 open，倍速/暂停/进度完全连续。
      expect(createCount, 1);
      expect(sharedBackend.calls, ['open', 'play']);
      expect(sharedBackend.openRequests.length, 1);
      expect(sharedBackend.disposed, isFalse);
      expect(sharedBackend.playing, isFalse);
      expect(sharedBackend.rate, 1.25);
      expect(sharedBackend.position, const Duration(seconds: 34));
    });
  });

  // ==========================================================================
  // 1. DASH 音视频流的解析、封装、mpv 命令计划与 Headers 校验
  // ==========================================================================
  group('Batch 3B · DASH 解析与 media_kit 封装', () {
    test('picks official UPOS video + highest-bitrate audio with Referer/UA and strips Cookie', () {
      final playUrl = BiliPlayUrlResult.fromJson(
        _sampleDashPlayUrlJson(),
        headers: const <String, String>{
          'Referer': BiliClient.defaultReferer,
          'User-Agent': BiliClient.defaultUserAgent,
          'Cookie': 'SESSDATA=super_secret_should_never_pass_to_cdn',
        },
        isLoggedIn: true,
        isVip: false,
        requestedQuality: 80,
      );

      final resolved = BiliPlaybackResolver.resolve(
        playUrl,
        isLoggedIn: true,
        isVip: false,
        preferredQn: 80,
      );

      expect(resolved.isDash, isTrue);
      expect(resolved.effectiveQn, 80);
      // UPOS 官方节点优先于 PCDN/MCDN。
      expect(
        resolved.videoUrl,
        'https://upos-sz-mirrorcos.bilivideo.com/v80-upos.m4s',
      );
      // 选最高码率音频流（192k > 64k）。
      expect(
        resolved.audioUrl,
        'https://upos-sz-mirrorcos.bilivideo.com/a192.m4s',
      );
      expect(resolved.headers['Referer'], BiliClient.defaultReferer);
      expect(resolved.headers['User-Agent'], BiliClient.defaultUserAgent);
      expect(
        resolved.headers.keys.map((k) => k.toLowerCase()),
        isNot(contains('cookie')),
      );

      // 验证 mpv DASH 外挂音轨命令计划：clr + append 避免 URL 冒号被拆分。
      final plan = BiliDashMpvCommandPlan.build(resolved.toOpenRequest());
      expect(plan.properties['referrer'], BiliClient.defaultReferer);
      expect(plan.properties['user-agent'], BiliClient.defaultUserAgent);
      expect(plan.commands.length, 2);
      expect(plan.commands[0], <String>['change-list', 'audio-files', 'clr', '']);
      expect(plan.commands[1], <String>[
        'change-list',
        'audio-files',
        'append',
        'https://upos-sz-mirrorcos.bilivideo.com/a192.m4s',
      ]);
      expect(plan.videoUrl, resolved.videoUrl);

      // 备用 CDN 节点切换。
      final backup = resolved.nextBackupLine();
      expect(backup, isNotNull);
      expect(backup!.videoUrl, 'https://cn-gd-cdn.bilivideo.com/v80-backup.m4s');
    });

    test('guest requesting 1080P automatically downgrades to 480P with explicit reason', () {
      final playUrl = BiliPlayUrlResult.fromJson(
        _sampleDashPlayUrlJson(),
        headers: const <String, String>{},
        isLoggedIn: false,
        isVip: false,
        requestedQuality: 80,
      );

      final resolved = BiliPlaybackResolver.resolve(
        playUrl,
        isLoggedIn: false,
        isVip: false,
        preferredQn: 80,
      );

      expect(resolved.effectiveQn, BiliQualityOption.qn480p);
      expect(resolved.videoUrl, contains('v32-upos.m4s'));
      expect(resolved.degradeReason, isNotNull);
      expect(resolved.degradeReason, contains('480P'));
      // 空输入 headers 也必须自动补齐 Referer 和 User-Agent。
      expect(resolved.headers['Referer'], BiliClient.defaultReferer);
      expect(resolved.headers['User-Agent'], BiliClient.defaultUserAgent);
    });

    test('falls back to DURL muxed stream when DASH streams are absent', () {
      final durlResult = BiliPlayUrlResult.fromJson(
        <String, dynamic>{
          'quality': 32,
          'format': 'mp4',
          'timelength': 60000,
          'accept_quality': <int>[32],
          'accept_description': <String>['480P 清晰'],
          'durl': <Map<String, dynamic>>[
            <String, dynamic>{
              'order': 1,
              'length': 60000,
              'size': 1024000,
              'url': 'https://upos-sz-mirrorcos.bilivideo.com/muxed480.mp4',
            },
          ],
        },
        headers: const <String, String>{},
        isLoggedIn: false,
        isVip: false,
      );

      final resolved = BiliPlaybackResolver.resolve(
        durlResult,
        isLoggedIn: false,
        isVip: false,
      );
      expect(resolved.isDash, isFalse);
      expect(resolved.audioUrl, isNull);
      expect(
        resolved.videoUrl,
        'https://upos-sz-mirrorcos.bilivideo.com/muxed480.mp4',
      );

      final plan = BiliDashMpvCommandPlan.build(resolved.toOpenRequest());
      expect(plan.commands, <List<String>>[
        <String>['change-list', 'audio-files', 'clr', ''],
      ]);
      expect(plan.fallbackAudioTrackUri, isNull);
    });
  });

  // ==========================================================================
  // 2. 清晰度过滤：未登录 / 普通登录 / 大会员三种身份与选择弹窗
  // ==========================================================================
  group('Batch 3B · 清晰度权限过滤与选择弹窗', () {
    final allOptions = <BiliQualityOption>[
      BiliQualityOption.forQn(BiliQualityOption.qn4k),
      BiliQualityOption.forQn(BiliQualityOption.qn1080pPlus),
      BiliQualityOption.forQn(BiliQualityOption.qn1080p),
      BiliQualityOption.forQn(BiliQualityOption.qn720p),
      BiliQualityOption.forQn(BiliQualityOption.qn480p),
      BiliQualityOption.forQn(BiliQualityOption.qn360p),
    ];

    test('filters available qualities accurately across guest / logged-in / VIP', () {
      final guest = BiliQualityFilter.annotateOptions(
        allOptions,
        isLoggedIn: false,
        isVip: false,
      );
      expect(
        guest.where((c) => c.available).map((c) => c.option.qn).toList(),
        <int>[32, 16],
      );
      expect(
        guest.firstWhere((c) => c.option.qn == 80).requirementLabel,
        '需要登录',
      );
      expect(
        guest.firstWhere((c) => c.option.qn == 120).requirementLabel,
        '需要大会员',
      );
      expect(
        BiliQualityFilter.resolveHighestAvailableQn(
          allOptions,
          isLoggedIn: false,
          isVip: false,
        ),
        32,
      );

      final normal = BiliQualityFilter.annotateOptions(
        allOptions,
        isLoggedIn: true,
        isVip: false,
      );
      expect(
        normal.where((c) => c.available).map((c) => c.option.qn).toList(),
        <int>[80, 64, 32, 16],
      );
      expect(
        normal.firstWhere((c) => c.option.qn == 120).available,
        isFalse,
      );
      expect(
        BiliQualityFilter.resolveHighestAvailableQn(
          allOptions,
          isLoggedIn: true,
          isVip: false,
        ),
        80,
      );

      final vip = BiliQualityFilter.annotateOptions(
        allOptions,
        isLoggedIn: true,
        isVip: true,
      );
      expect(vip.every((c) => c.available), isTrue);
      expect(
        BiliQualityFilter.resolveHighestAvailableQn(
          allOptions,
          isLoggedIn: true,
          isVip: true,
        ),
        120,
      );
    });

    testWidgets('BiliQualitySheet shows lock reason for blocked quality and selects allowed quality', (tester) async {
      int? selected;
      await tester.pumpWidget(
        _wrapMaterial(
          Scaffold(
            body: BiliQualitySheet(
              options: allOptions,
              currentQn: 32,
              isLoggedIn: false,
              isVip: false,
              onSelected: (qn) => selected = qn,
            ),
          ),
        ),
      );

      // 游客点击 1080P：不可选，显示明确原因，不触发 onSelected。
      await tester.tap(find.byKey(const ValueKey<String>('bili_quality_item_80')));
      await tester.pump();
      expect(selected, isNull);
      final noticeFinder =
          find.byKey(const ValueKey<String>('bili_quality_blocked_notice'));
      expect(noticeFinder, findsOneWidget);
      expect(
        find.descendant(
          of: noticeFinder,
          matching: find.textContaining('未登录最高仅支持 480P'),
        ),
        findsOneWidget,
      );

      // 游客点击 360P：可选并触发回调。
      await tester.tap(find.byKey(const ValueKey<String>('bili_quality_item_16')));
      await tester.pump();
      expect(selected, 16);
    });
  });

  // ==========================================================================
  // 3. 播放失败可诊断分类（403 / 404 / 需要登录 / 需要大会员 / 线路不可用 + 脱敏）
  // ==========================================================================
  group('Batch 3B · 播放失败诊断分类与 Cookie 脱敏', () {
    test('maps 403 / 404 / login / VIP / stream unavailable / network accurately', () {
      final err403 = BiliPlaybackDiagnostic.classify(
        'stream: HTTP error 403 Forbidden',
      );
      expect(err403.kind, BiliPlaybackErrorKind.http403);
      expect(err403.title, contains('403'));

      final err404 = BiliPlaybackDiagnostic.classify(
        const BiliException(
          kind: BiliErrorKind.notFound,
          statusCode: 404,
          message: 'Not Found',
        ),
      );
      expect(err404.kind, BiliPlaybackErrorKind.http404);
      expect(err404.title, contains('404'));

      final errLogin = BiliPlaybackDiagnostic.classify(
        const BiliException(
          kind: BiliErrorKind.unauthorized,
          code: -101,
          message: '账号未登录',
        ),
      );
      expect(errLogin.kind, BiliPlaybackErrorKind.loginRequired);
      expect(errLogin.suggestLogin, isTrue);

      final errVip = BiliPlaybackDiagnostic.classify(
        const BiliException(
          kind: BiliErrorKind.forbidden,
          code: -10403,
          message: '抱歉您所在地区不可观看或需要大会员',
        ),
        isLoggedIn: true,
        isVip: false,
      );
      expect(errVip.kind, BiliPlaybackErrorKind.vipRequired);
      expect(errVip.title, contains('大会员'));

      final errStream = BiliPlaybackDiagnostic.classify(
        'cplayer: Failed to open https://cdn.example.com/a.m4s',
      );
      expect(errStream.kind, BiliPlaybackErrorKind.streamUnavailable);

      final errNet = BiliPlaybackDiagnostic.classify(
        'SocketException: Connection timed out',
      );
      expect(errNet.kind, BiliPlaybackErrorKind.network);
    });

    test('redacts Cookie secrets from diagnostic error messages', () {
      const fakeSecret = 'SECRET_COOKIE_VAL_99887766';
      final diag = BiliPlaybackDiagnostic.classify(
        'Unexpected error SESSDATA=$fakeSecret Cookie: SESSDATA=$fakeSecret',
        extraSecrets: const <String>[fakeSecret],
      );
      expect(diag.message, isNot(contains(fakeSecret)));
      expect(diag.title, isNot(contains(fakeSecret)));
    });
  });

  // ==========================================================================
  // 4. 视频弹幕：XML → Kazumi 模型转换 + 复用 PlayerDanmakuController
  // ==========================================================================
  group('Batch 3B · 视频弹幕转换与 PlayerDanmakuController 复用', () {
    test('converts XML danmaku preserving time, color, mode and fontSize', () {
      const xml = '''
<?xml version="1.0" encoding="UTF-8"?>
<i>
  <d p="12.500,1,25,16711680,1700000000,0,abc,1">红色滚动&amp;测试</d>
  <d p="20.000,5,36,65280,1700000001,0,def,2">绿色顶部</d>
  <d p="35.750,4,18,255,1700000002,0,ghi,3">蓝色底部</d>
</i>
''';
      final raw = BiliDanmakuService.parseDanmakuXml(xml);
      expect(raw.length, 3);
      expect(raw[0].timeSeconds, 12.5);
      expect(raw[0].mode, 1);
      expect(raw[0].fontSize, 25);
      expect(raw[0].colorInt, 0xFF0000);
      expect(raw[0].text, '红色滚动&测试');
      expect(raw[1].fontSize, 36);
      expect(raw[2].fontSize, 18);

      final entries = BiliDanmakuService.toKazumiDanmakus(raw);
      expect(entries[0].type, 1);
      expect(entries[0].time, 12.5);
      expect(entries[0].color, const Color(0xFFFF0000));
      expect(entries[0].source, '[BiliBili]');
      expect(entries[1].type, 5);
      expect(entries[1].color, const Color(0xFF00FF00));
      expect(entries[2].type, 4);
      expect(entries[2].color, const Color(0xFF0000FF));
    });

    testWidgets('BiliPlayerView feeds XML danmaku into existing PlayerDanmakuController and mounts DanmakuScreen', (tester) async {
      final auth = BiliAuthService(store: _InMemoryStore());
      final videoService = _FakeVideoService(auth.client, authService: auth)
        ..onPlayUrl = ({bvid, aid, required cid, preferredQn}) async {
          return BiliPlayUrlResult.fromJson(
            _sampleDashPlayUrlJson(),
            headers: auth.client.buildPlaybackHeaders(),
            isLoggedIn: false,
            isVip: false,
            requestedQuality: preferredQn,
          );
        };
      final danmakuService = _FakeDanmakuService(auth.client)
        ..onFetchRaw = (cid) async => BiliDanmakuService.parseDanmakuXml(
          '<i><d p="3.2,1,25,16777215,0,0,u,1">前方高能</d>'
          '<d p="5.0,5,25,16711680,0,0,u,2">顶部打卡</d></i>',
        );
      final danmakuController = PlayerDanmakuController(
        isLocalPlayback: () => false,
      );
      final backend = _FakePlayerBackend();

      await tester.pumpWidget(
        _wrapMaterial(
          Scaffold(
            body: SizedBox(
              height: 240,
              child: BiliPlayerView(
                bvid: 'BV1xx411c7mD',
                aid: 1001,
                cid: 2002,
                title: '弹幕测试视频',
                useDanmakuOverride: true,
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

      // 确认挂载的是现有 canvas_danmaku DanmakuScreen 与 PlayerDanmakuController。
      expect(find.byType(canvas.DanmakuScreen), findsOneWidget);
      expect(danmakuController.danmakuOn, isTrue);
      expect(danmakuController.danDanmakus[3]?.first.message, '前方高能');
      expect(danmakuController.danDanmakus[5]?.first.message, '顶部打卡');

      // 确认后端收到 DASH 视频+音频双流及 Referer/UA。
      expect(backend.openRequests.length, 1);
      expect(backend.openRequests.first.hasSeparateAudio, isTrue);
      expect(
        backend.openRequests.first.headers['Referer'],
        BiliClient.defaultReferer,
      );
      expect(
        backend.openRequests.first.headers['User-Agent'],
        BiliClient.defaultUserAgent,
      );

      // 切换弹幕开关，验证直接驱动 PlayerDanmakuController。
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_player_danmaku_toggle')),
      );
      await tester.pump();
      expect(danmakuController.danmakuOn, isFalse);

      // 模拟 CDN 403：依次自动切视频备用节点与音频备用节点；全部耗尽后展示可诊断错误面板。
      backend.emitError('stream: HTTP error 403 Forbidden');
      await tester.pumpAndSettle();
      expect(backend.openRequests.length, 2);
      expect(
        backend.openRequests.last.videoUrl,
        contains('v32-backup.m4s'),
      );

      backend.emitError('stream: HTTP error 403 Forbidden');
      await tester.pumpAndSettle();
      expect(backend.openRequests.length, 3);
      expect(
        backend.openRequests.last.audioUrl,
        contains('a192-backup.m4s'),
      );

      backend.emitError('stream: HTTP error 403 Forbidden');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('bili_player_error_panel')),
        findsOneWidget,
      );
      expect(find.textContaining('403'), findsWidgets);

      auth.dispose();
    });
  });

  // ==========================================================================
  // 5. 评论区：游标分页、二级回复折叠展开、空态与安全富文本
  // ==========================================================================
  group('Batch 3B · 评论列表组件', () {
    testWidgets('相同游标可以继续翻页，按 rpid 去重并在 is_end 停止', (tester) async {
      final client = BiliClient();
      final idsByPage = [
        [1],
        [1, 2],
        [2],
        [1, 2],
        [2, 3],
        [3, 4],
      ];
      var request = 0;
      final commentService = _FakeCommentService(client)
        ..onFetchComments = ({
          required oid,
          required mode,
          required nextCursor,
          required nextOffset,
        }) async {
          final ids = idsByPage[request++];
          return BiliCommentPage.fromMainJson({
            'cursor': {
              'next': 2,
              'is_end': request == idsByPage.length,
              'pagination_reply': {
                'next_offset': switch (request) {
                  1 || 2 => '重复游标',
                  3 => '过渡游标',
                  _ => '更新游标',
                },
              },
            },
            'replies': [
              for (final id in ids)
                {
                  'rpid': id,
                  'content': {'message': '第 $id 条评论'},
                },
            ],
          });
        };

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: BiliCommentList(oid: 1, commentService: commentService)),
      ));
      await tester.pumpAndSettle();
      final more = find.byKey(const ValueKey<String>('bili_comment_load_more'));
      for (final expectedRequests in [2, 4, 5, 6]) {
        expect(more, findsOneWidget);
        await tester.tap(more);
        await tester.pumpAndSettle();
        expect(request, expectedRequests);
      }
      expect(commentService.requestedOffsets, [
        '',
        '重复游标',
        '重复游标',
        '过渡游标',
        '更新游标',
        '更新游标',
      ]);
      for (var id = 1; id <= 4; id++) {
        expect(find.text('第 $id 条评论', findRichText: true), findsOneWidget);
      }
      expect(more, findsNothing);
      expect(find.text('没有更多评论了'), findsOneWidget);
      await tester.drag(find.byType(ListView), const Offset(0, -320));
      await tester.pumpAndSettle();
      expect(request, 6);
    });

    testWidgets('纯图评论展示缩略图并打开当前图片，表情加载失败时保留文字', (tester) async {
      const images = [
        'https://example.com/first.jpg',
        'https://example.com/second.jpg',
      ];
      final client = BiliClient();
      final commentService = _FakeCommentService(client)
        ..onFetchComments = ({
          required oid,
          required mode,
          required nextCursor,
          required nextOffset,
        }) async => BiliCommentPage.fromMainJson({
          'cursor': {'is_end': true},
          'replies': [
            {
              'rpid': 1,
              'content': {
                'pictures': [for (final url in images) {'img_src': url}],
              },
            },
            {
              'rpid': 2,
              'content': {
                'message': '[笑哭]',
                'emots': {
                  '[笑哭]': {'url': 'https://example.com/emote.png'},
                },
              },
            },
          ],
        });
      ImageViewerRouteArgs? args;
      await tester.pumpWidget(ModularApp(
        module: createModule(register: (module) {
          module
            ..route('/', child: (_, _) => Scaffold(
              body: BiliCommentList(oid: 1, commentService: commentService),
            ))
            ..route(ImageViewer.routePath, child: (_, state) {
              args = state.arguments as ImageViewerRouteArgs;
              return const Scaffold(body: Text('图片预览页'));
            });
        }),
        child: Builder(builder: (context) => MaterialApp.router(
          routerConfig: ModularApp.routerConfigOf(context),
        )),
      ));
      await tester.pumpAndSettle();

      expect(find.text('[笑哭]'), findsOneWidget);
      expect(tester.takeException(), isNull);
      final thumbnails = [
        for (final url in images)
          find.byWidgetPredicate((widget) => widget is NetworkImgLayer && widget.src == url),
      ];
      for (final thumbnail in thumbnails) {
        expect(thumbnail, findsOneWidget);
      }
      expect(tester.getTopLeft(thumbnails.first).dy, tester.getTopLeft(thumbnails.last).dy);
      await tester.tap(thumbnails.last);
      await tester.pumpAndSettle();
      expect(find.text('图片预览页'), findsOneWidget);
      expect(args?.imageUrls, images);
      expect(args?.initialIndex, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    test('parseBiliCommentTokens safely parses emotes, mentions and malformed text', () {
      final tokens = parseBiliCommentTokens('太强了[doge] @UP主 [热词_666] [未闭合');
      expect(
        tokens.where((t) => t.kind == BiliCommentTokenKind.emote).map((t) => t.text),
        <String>['[doge]', '[热词_666]'],
      );
      expect(
        tokens.where((t) => t.kind == BiliCommentTokenKind.mention).map((t) => t.text),
        <String>['@UP主'],
      );
      expect(parseBiliCommentTokens(''), isEmpty);
    });

    testWidgets('supports cursor pagination and folded sub-replies loaded on demand', (tester) async {
      final client = BiliClient();
      final commentService = _FakeCommentService(client)
        ..onFetchComments = ({
          required oid,
          required mode,
          required nextCursor,
          required nextOffset,
        }) async {
          if (nextOffset.isEmpty) {
            return const BiliCommentPage(
              replies: <BiliCommentItem>[
                BiliCommentItem(
                  rpid: 101,
                  oid: 500,
                  type: 1,
                  root: 0,
                  parent: 0,
                  ctime: 1700000000,
                  like: 88,
                  rcount: 3,
                  message: '第一页评论[doge] @测试君',
                  member: BiliCommentMember(
                    mid: 1,
                    uname: '评论作者A',
                    avatar: '',
                    level: 5,
                  ),
                ),
              ],
              topReplies: <BiliCommentItem>[],
              nextCursor: 2,
              nextOffset: '{"offset":"page_2_cursor"}',
              isEnd: false,
              totalCount: 2,
              mode: BiliCommentService.modeHot,
            );
          }
          return const BiliCommentPage(
            replies: <BiliCommentItem>[
              BiliCommentItem(
                rpid: 102,
                oid: 500,
                type: 1,
                root: 0,
                parent: 0,
                ctime: 1700000100,
                like: 12,
                rcount: 0,
                message: '第二页游标评论',
                member: BiliCommentMember(
                  mid: 2,
                  uname: '评论作者B',
                  avatar: '',
                  level: 4,
                ),
              ),
            ],
            topReplies: <BiliCommentItem>[],
            nextCursor: 0,
            nextOffset: '',
            isEnd: true,
            totalCount: 2,
            mode: BiliCommentService.modeHot,
          );
        }
        ..onFetchSubReplies = ({
          required oid,
          required rootRpid,
          required page,
        }) async {
          return const BiliSubReplyPage(
            replies: <BiliCommentItem>[
              BiliCommentItem(
                rpid: 9001,
                oid: 500,
                type: 1,
                root: 101,
                parent: 101,
                ctime: 1700000200,
                like: 5,
                rcount: 0,
                message: '这是一条按需展开的二级回复',
                member: BiliCommentMember(
                  mid: 9,
                  uname: '楼中楼回复者',
                  avatar: '',
                ),
              ),
            ],
            page: 1,
            pageSize: 10,
            totalCount: 1,
          );
        };

      await tester.pumpWidget(
        _wrapMaterial(
          Scaffold(
            body: BiliCommentList(
              oid: 500,
              commentService: commentService,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 首屏渲染第一页，二级回复处于折叠态，未触发二级回复请求。
      expect(find.textContaining('评论作者A'), findsOneWidget);
      expect(find.text('展开全部 3 条回复'), findsOneWidget);
      expect(commentService.subReplyCalls, isEmpty);

      // 点开折叠的二级回复：触发按需请求并展示楼中楼内容。
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_sub_reply_toggle_101')),
      );
      await tester.pumpAndSettle();
      expect(commentService.subReplyCalls, <(int, int)>[(101, 1)]);
      expect(find.textContaining('这是一条按需展开的二级回复'), findsOneWidget);
      expect(find.text('收起回复'), findsOneWidget);

      // 点击收起恢复折叠态。
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_sub_reply_toggle_101')),
      );
      await tester.pump();
      expect(find.textContaining('这是一条按需展开的二级回复'), findsNothing);

      // 点击游标分页「加载更多评论」，透传 nextOffset 并渲染第二页。
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_comment_load_more')),
      );
      await tester.pumpAndSettle();
      expect(
        commentService.requestedOffsets,
        <String>['', '{"offset":"page_2_cursor"}'],
      );
      expect(find.textContaining('第二页游标评论'), findsOneWidget);
    });

    testWidgets('shows empty state when no comments exist', (tester) async {
      final client = BiliClient();
      final commentService = _FakeCommentService(client);

      await tester.pumpWidget(
        _wrapMaterial(
          Scaffold(
            body: BiliCommentList(
              oid: 501,
              commentService: commentService,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('bili_comment_empty')),
        findsOneWidget,
      );
      expect(find.text('暂无评论'), findsOneWidget);
    });

    testWidgets('shows comments-disabled state and supports retry on network error', (tester) async {
      final client = BiliClient();
      var attempts = 0;
      final commentService = _FakeCommentService(client)
        ..onFetchComments = ({
          required oid,
          required mode,
          required nextCursor,
          required nextOffset,
        }) async {
          attempts++;
          if (attempts == 1) {
            throw const BiliException(
              kind: BiliErrorKind.network,
              message: '网络连接超时',
            );
          }
          throw const BiliException(
            kind: BiliErrorKind.commentsDisabled,
            code: 12002,
            message: '评论区已关闭',
          );
        };

      await tester.pumpWidget(
        _wrapMaterial(
          Scaffold(
            body: BiliCommentList(
              oid: 502,
              commentService: commentService,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('bili_comment_error')),
        findsOneWidget,
      );

      await tester.tap(find.text('重新检测'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('bili_comment_disabled')),
        findsOneWidget,
      );
      expect(find.text('评论区已关闭'), findsOneWidget);
    });
  });

  // ==========================================================================
  // 6. 直播间：playurl 解析、二进制弹幕包编解码与弹幕列表增量更新
  // ==========================================================================
  group('Batch 3B · 直播间播放与直播弹幕', () {
    test('encodes auth packet and decodes zlib-compressed multi-frame DANMU_MSG + popularity', () {
      final authPacket = BiliLiveDanmakuPacketCodec.encodeAuthPacket(
        roomId: 777888,
        uid: 0,
        token: 'tok_xyz',
      );
      final header = ByteData.sublistView(authPacket);
      expect(header.getUint32(0, Endian.big), authPacket.length);
      expect(header.getUint16(4, Endian.big), 16);
      expect(header.getUint32(8, Endian.big), BiliLiveDanmakuPacketCodec.opAuth);
      final authJson = jsonDecode(
        utf8.decode(authPacket.sublist(16)),
      ) as Map<String, dynamic>;
      expect(authJson['roomid'], 777888);
      expect(authJson['protover'], BiliLiveDanmakuPacketCodec.protoZlib);

      // 构造 2 条合并在同一个 zlib 压缩包中的 DANMU_MSG。
      final inner1 = BiliLiveDanmakuPacketCodec.encodePacket(
        operation: BiliLiveDanmakuPacketCodec.opMessage,
        protocolVersion: BiliLiveDanmakuPacketCodec.protoPlainJson,
        body: utf8.encode(
          jsonEncode(<String, dynamic>{
            'cmd': 'DANMU_MSG',
            'info': <dynamic>[
              <dynamic>[0, 1, 25, 16777215, 1700000001000],
              '主播好强！',
              <dynamic>[1001, '观众甲'],
              <dynamic>[12, '真爱粉'],
            ],
          }),
        ),
      );
      final inner2 = BiliLiveDanmakuPacketCodec.encodePacket(
        operation: BiliLiveDanmakuPacketCodec.opMessage,
        protocolVersion: BiliLiveDanmakuPacketCodec.protoPlainJson,
        body: utf8.encode(
          jsonEncode(<String, dynamic>{
            'cmd': 'DANMU_MSG:4:0:2:2:2:0',
            'info': <dynamic>[
              <dynamic>[0, 1, 25, 65280, 1700000002000],
              '666666',
              <dynamic>[1002, '观众乙'],
            ],
          }),
        ),
      );
      final combined = Uint8List(inner1.length + inner2.length)
        ..setRange(0, inner1.length, inner1)
        ..setRange(inner1.length, inner1.length + inner2.length, inner2);
      final compressedOuter = BiliLiveDanmakuPacketCodec.encodePacket(
        operation: BiliLiveDanmakuPacketCodec.opMessage,
        protocolVersion: BiliLiveDanmakuPacketCodec.protoZlib,
        body: ZLibEncoder().convert(combined),
      );

      final decoded = BiliLiveDanmakuPacketCodec.decodeFrame(compressedOuter);
      expect(decoded.messages.length, 2);
      expect(decoded.messages[0].uname, '观众甲');
      expect(decoded.messages[0].text, '主播好强！');
      expect(decoded.messages[0].medalName, '真爱粉');
      expect(decoded.messages[0].medalLevel, 12);
      expect(decoded.messages[1].uname, '观众乙');
      expect(decoded.messages[1].text, '666666');

      // 心跳回包人气值解码。
      final popBody = ByteData(4)..setUint32(0, 98765, Endian.big);
      final popPacket = BiliLiveDanmakuPacketCodec.encodePacket(
        operation: BiliLiveDanmakuPacketCodec.opHeartbeatReply,
        protocolVersion: BiliLiveDanmakuPacketCodec.protoInt32,
        body: popBody.buffer.asUint8List(),
      );
      expect(BiliLiveDanmakuPacketCodec.decodeFrame(popPacket).popularity, 98765);
    });

    testWidgets('BiliLivePage opens HLS stream with live Referer and updates danmaku list incrementally', (tester) async {
      final auth = BiliAuthService(store: _InMemoryStore());
      final liveService = _FakeLiveService(auth.client)
        ..onPlayInfo = (roomId, qn) async {
          return BiliLivePlayInfo.fromPlayInfoJson(
            _sampleLivePlayInfoJson(),
            headers: auth.client.buildPlaybackHeaders(
              referer: BiliClient.liveReferer,
            ),
          );
        };
      final dmService = _FakeLiveDanmakuService(auth.client)
        ..onHistory = (roomId) async {
          return const <BiliLiveDanmakuMessage>[
            BiliLiveDanmakuMessage(
              id: 'h1',
              uid: 1,
              uname: '首屏观众',
              text: '前排打卡',
            ),
          ];
        }
        ..onDanmuInfo = (roomId) async {
          return const BiliLiveDanmuInfo(
            token: 'live_tok',
            hostList: <BiliLiveDanmuHost>[
              BiliLiveDanmuHost(host: 'broadcast.chat.bilibili.com', wssPort: 443),
            ],
          );
        };

      final fakeSocket = _FakeLiveSocket();
      final dmController = BiliLiveDanmakuController(
        roomId: 777888,
        service: dmService,
        socketConnector: (url, headers) async => fakeSocket,
      );
      final backend = _FakePlayerBackend();

      await tester.pumpWidget(
        _wrapMaterial(
          BiliLivePage(
            args: const BiliLiveRouteArgs(
              roomId: 777888,
              title: '直播测试房',
              uname: '测试主播',
            ),
            authService: auth,
            liveService: liveService,
            danmakuService: dmService,
            danmakuController: dmController,
            backendFactory: () => backend,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 默认优先选择 HLS fmp4 流并携带 live.bilibili.com Referer。
      expect(backend.openRequests.length, 1);
      expect(backend.openRequests.first.isLive, isTrue);
      expect(backend.openRequests.first.videoUrl, contains('index.m3u8'));
      expect(
        backend.openRequests.first.headers['Referer'],
        BiliClient.liveReferer,
      );

      // 不应挂载视频弹幕画布（直播弹幕使用独立轻量列表）。
      expect(find.byType(canvas.DanmakuScreen), findsNothing);
      expect(find.textContaining('前排打卡'), findsOneWidget);
      expect(find.text('实时弹幕'), findsOneWidget);

      // 模拟 WebSocket 实时推送新弹幕，验证列表增量更新。
      final pushFrame = BiliLiveDanmakuPacketCodec.encodePacket(
        operation: BiliLiveDanmakuPacketCodec.opMessage,
        protocolVersion: BiliLiveDanmakuPacketCodec.protoPlainJson,
        body: utf8.encode(
          jsonEncode(<String, dynamic>{
            'cmd': 'DANMU_MSG',
            'info': <dynamic>[
              <dynamic>[0, 1, 25, 16777215, 1700000010000],
              '实时到达的新弹幕',
              <dynamic>[2002, '实时观众'],
            ],
          }),
        ),
      );
      fakeSocket.pushServerBytes(pushFrame);
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('实时到达的新弹幕'), findsOneWidget);

      // 切换协议 HLS → FLV。
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_live_protocol_btn')),
      );
      await tester.pumpAndSettle();
      expect(backend.openRequests.length, 2);
      expect(backend.openRequests.last.videoUrl, contains('.flv'));

      dmController.dispose();
      auth.dispose();
    });

    test('BiliLiveDanmakuController falls back to polling and deduplicates when WS fails', () async {
      final client = BiliClient();
      var pollCount = 0;
      final dmService = _FakeLiveDanmakuService(client)
        ..onHistory = (roomId) async {
          pollCount++;
          return <BiliLiveDanmakuMessage>[
            const BiliLiveDanmakuMessage(
              id: 'dup1',
              uid: 1,
              uname: '观众A',
              text: '历史弹幕',
            ),
            if (pollCount >= 2)
              const BiliLiveDanmakuMessage(
                id: 'new2',
                uid: 2,
                uname: '观众B',
                text: '轮询新弹幕',
              ),
          ];
        };

      final controller = BiliLiveDanmakuController(
        roomId: 12345,
        service: dmService,
        pollInterval: const Duration(milliseconds: 30),
      );
      await controller.start();
      expect(
        controller.connectionState,
        BiliLiveDanmakuConnectionState.pollingFallback,
      );
      expect(controller.messages.length, 1);

      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(controller.messages.length, 2);
      expect(controller.messages.last.text, '轮询新弹幕');

      controller.dispose();
    });
  });

  // ==========================================================================
  // 7. 视频详情页：详情信息、分P切换、懒加载相关推荐与评论 Tab
  // ==========================================================================
  group('Batch 3B · 视频详情页', () {
    testWidgets('renders detail, switches multi-part cid, lazy-builds related list and opens comments tab', (tester) async {
      final auth = BiliAuthService(store: _InMemoryStore());
      final videoService = _FakeVideoService(auth.client, authService: auth)
        ..onDetail = ({bvid, aid}) async {
          return const BiliVideoDetail(
            aid: 888,
            bvid: 'BV1DetailTest',
            cid: 10001,
            title: '详情页测试视频标题',
            desc: '这是一段详细简介文本',
            cover: '',
            duration: 300,
            pubdate: 1700000000,
            tname: '科技',
            owner: BiliOwner(mid: 7, name: '测试UP主'),
            stat: BiliVideoStat(view: 25000, danmaku: 320, reply: 15, like: 900),
            pages: <BiliVideoPage>[
              BiliVideoPage(cid: 10001, page: 1, part: '上集', duration: 150),
              BiliVideoPage(cid: 10002, page: 2, part: '下集', duration: 150),
            ],
          );
        }
        ..onRelated = ({bvid, aid}) async {
          return List<BiliVideoSummary>.generate(
            40,
            (i) => BiliVideoSummary(
              aid: 2000 + i,
              bvid: 'BV1Rel$i',
              title: '相关推荐视频 #$i',
              cover: '',
              duration: 120,
              pubdate: 1700000000,
              owner: const BiliOwner(mid: 1, name: '推荐UP'),
              stat: const BiliVideoStat(view: 1000),
            ),
          );
        }
        ..onPlayUrl = ({bvid, aid, required cid, preferredQn}) async {
          return BiliPlayUrlResult.fromJson(
            _sampleDashPlayUrlJson(),
            headers: auth.client.buildPlaybackHeaders(),
            isLoggedIn: false,
            isVip: false,
            requestedQuality: preferredQn,
          );
        };
      final commentService = _FakeCommentService(auth.client)
        ..onFetchComments = ({
          required oid,
          required mode,
          required nextCursor,
          required nextOffset,
        }) async {
          return const BiliCommentPage(
            replies: <BiliCommentItem>[
              BiliCommentItem(
                rpid: 301,
                oid: 888,
                type: 1,
                root: 0,
                parent: 0,
                ctime: 1700000000,
                like: 5,
                rcount: 0,
                message: '详情页评论区首条内容',
                member: BiliCommentMember(mid: 3, uname: '热心观众', avatar: ''),
              ),
            ],
            topReplies: <BiliCommentItem>[],
            nextCursor: 0,
            nextOffset: '',
            isEnd: true,
            totalCount: 1,
            mode: BiliCommentService.modeHot,
          );
        };
      final danmakuService = _FakeDanmakuService(auth.client);
      final backend = _FakePlayerBackend();

      await tester.pumpWidget(
        _wrapMaterial(
          BiliVideoDetailPage(
            args: const BiliVideoRouteArgs(
              bvid: 'BV1DetailTest',
              aid: 888,
              cid: 10001,
            ),
            authService: auth,
            videoService: videoService,
            commentService: commentService,
            danmakuService: danmakuService,
            backendFactory: () => backend,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('详情页测试视频标题'), findsWidgets);
      expect(find.text('测试UP主'), findsOneWidget);
      expect(find.text('选集（共 2 P）'), findsOneWidget);

      // 确认相关推荐为懒加载（40 条数据首屏不会全部构建，末尾 #39 尚未挂载）。
      expect(find.text('相关推荐视频 #0'), findsOneWidget);
      expect(find.text('相关推荐视频 #39'), findsNothing);

      // 展开简介查看完整描述。
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_video_desc_toggle')),
      );
      await tester.pump();
      expect(find.text('这是一段详细简介文本'), findsOneWidget);

      // 切换分 P（P2 cid=10002），验证播放器重新请求新 cid 的 playurl。
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_video_part_10002')),
      );
      await tester.pumpAndSettle();
      expect(videoService.requestedCids, containsAllInOrder(<int>[10001, 10002]));

      // 切换到评论 Tab，验证评论列表加载。
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_video_tab_comments')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('详情页评论区首条内容'), findsOneWidget);

      auth.dispose();
    });
  });
}
