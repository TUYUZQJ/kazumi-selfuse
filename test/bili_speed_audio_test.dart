import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/danmaku/danmaku_module.dart';
import 'package:kazumi/pages/bili/bili_home_page.dart';
import 'package:kazumi/pages/bili/bili_playback_adapter.dart';
import 'package:kazumi/pages/bili/bili_player_page.dart';
import 'package:kazumi/pages/bili/bili_video_page.dart';
import 'package:kazumi/pages/player/controller/player_danmaku_controller.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_comment.dart';
import 'package:kazumi/services/bili/bili_danmaku.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_search.dart';
import 'package:kazumi/services/bili/bili_video.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/audio_boost.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _SpeedTestPathProvider extends PathProviderPlatform {
  _SpeedTestPathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;

  @override
  Future<String?> getTemporaryPath() async => path;
}

class _InMemoryCredentialStore implements BiliCredentialStore {
  _InMemoryCredentialStore({BiliCredentials? credentials})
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

/// 构造含 5 条音轨（64k/132k/192k AAC + 杜比 30250 + Hi-Res FLAC 30251）的 DASH playurl。
BiliPlayUrlResult _buildDashPlayUrl({
  int qn = 80,
  String videoUrl = 'https://upos-sz-mirrorcos.bilivideo.com/v80.m4s',
  String videoBackupUrl = 'https://upos-hz-mirrorakam.akamaized.net/v80b.m4s',
  List<BiliDashStream>? audioStreams,
  int? deadlineSec,
  bool include720 = true,
}) {
  final suffix = deadlineSec != null ? '?deadline=$deadlineSec' : '';
  final defaultAudios = audioStreams ??
      <BiliDashStream>[
        BiliDashStream(
          id: BiliDashStream.audioId64k,
          baseUrl: 'https://upos-sz-mirrorcos.bilivideo.com/a64.m4s$suffix',
          bandwidth: 64000,
          mimeType: 'audio/mp4',
          codecs: 'mp4a.40.2',
        ),
        BiliDashStream(
          id: BiliDashStream.audioId132k,
          baseUrl: 'https://upos-sz-mirrorcos.bilivideo.com/a132.m4s$suffix',
          bandwidth: 132000,
          mimeType: 'audio/mp4',
          codecs: 'mp4a.40.2',
        ),
        BiliDashStream(
          id: BiliDashStream.audioId192k,
          baseUrl: 'https://upos-sz-mirrorcos.bilivideo.com/a192.m4s$suffix',
          bandwidth: 192000,
          mimeType: 'audio/mp4',
          codecs: 'mp4a.40.2',
        ),
        BiliDashStream(
          id: BiliDashStream.audioIdDolby,
          baseUrl: 'https://upos-sz-mirrorcos.bilivideo.com/adolby.m4s$suffix',
          bandwidth: 384000,
          mimeType: 'audio/mp4',
          codecs: 'ec-3',
        ),
        BiliDashStream(
          id: BiliDashStream.audioIdHiResFlac,
          baseUrl: 'https://upos-sz-mirrorcos.bilivideo.com/aflac.m4s$suffix',
          bandwidth: 960000,
          mimeType: 'audio/mp4',
          codecs: 'fLaC',
        ),
      ];

  final videos = <BiliDashStream>[
    BiliDashStream(
      id: qn,
      baseUrl: '$videoUrl$suffix',
      backupUrls: <String>['$videoBackupUrl$suffix'],
      bandwidth: 2200000,
      mimeType: 'video/mp4',
      codecs: 'avc1.640032',
      width: qn >= 80 ? 1920 : 1280,
      height: qn >= 80 ? 1080 : 720,
      codecid: 7,
    ),
    if (include720 && qn != 64)
      BiliDashStream(
        id: 64,
        baseUrl: 'https://upos-sz-mirrorcos.bilivideo.com/v64.m4s$suffix',
        bandwidth: 1200000,
        mimeType: 'video/mp4',
        codecs: 'avc1.640028',
        width: 1280,
        height: 720,
        codecid: 7,
      ),
  ];

  return BiliPlayUrlResult(
    quality: qn,
    format: 'mp4',
    timelengthMs: 180000,
    acceptQuality: const <int>[80, 64, 32],
    acceptDescription: const <String>['1080P 高清', '720P 高清', '480P 清晰'],
    qualityOptions: <BiliQualityOption>[
      BiliQualityOption.forQn(80),
      BiliQualityOption.forQn(64),
      BiliQualityOption.forQn(32),
    ],
    videoStreams: videos,
    audioStreams: defaultAudios,
    durlSegments: const <BiliDurlSegment>[],
    headers: const <String, String>{
      'Referer': BiliClient.defaultReferer,
      'User-Agent': BiliClient.defaultUserAgent,
    },
  );
}

/// 可预热且支持音频增强回调的 Fake 播放后端，用于量化与状态校验。
class _WarmableFakeBackend
    implements
        BiliMediaPlayerBackend,
        BiliWarmablePlayerBackend,
        BiliAudioBoostBackend {
  _WarmableFakeBackend({
    this.warmUpDelay = Duration.zero,
    this.openDelay = Duration.zero,
    this.firstFrameDelay = Duration.zero,
    this.onOpenMedia,
  });

  final Duration warmUpDelay;
  final Duration openDelay;
  final Duration firstFrameDelay;
  final Future<void> Function(BiliPlaybackOpenRequest request)? onOpenMedia;

  final List<BiliPlaybackOpenRequest> openRequests =
      <BiliPlaybackOpenRequest>[];
  final List<String> events = <String>[];
  int warmUpCallCount = 0;
  int applyAudioBoostCallCount = 0;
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
  Duration _curDur = const Duration(minutes: 3);
  Duration _curBuf = const Duration(seconds: 30);
  bool _isPlaying = false;
  bool _isBuffering = false;
  double _curRate = 1.0;
  double _curVolume = 100.0;
  bool disposed = false;

  @override
  bool get isWarmedUp => _warmedUp && !disposed;

  @override
  Future<void> warmUp() {
    warmUpCallCount++;
    events.add('warmUp');
    if (_warmedUp) return Future<void>.value();
    _warmUpFuture ??= () async {
      if (warmUpDelay > Duration.zero) {
        await Future<void>.delayed(warmUpDelay);
      }
      if (!disposed) {
        _warmedUp = true;
        events.add('warmUpDone');
      }
    }();
    return _warmUpFuture!;
  }

  @override
  Future<void> applyAudioBoost() async {
    applyAudioBoostCallCount++;
    events.add('applyAudioBoost');
  }

  void emitError(String error) {
    if (!disposed && !_error.isClosed) {
      _error.add(error);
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
    events.add('openMedia:${request.videoUrl}');
    // 若预热尚未开始（未预热模式），在 openMedia 内部冷启动；若已启动则复用在途预热。
    if (!_warmedUp) {
      await (_warmUpFuture ?? warmUp());
    }
    if (onOpenMedia != null) {
      await onOpenMedia!(request);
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
      _pos.add(_curPos > Duration.zero
          ? _curPos
          : const Duration(milliseconds: 50));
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
    if (disposed) return;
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
      key: ValueKey<String>('fake_warmable_video_surface'),
      color: Colors.black,
    );
  }
}

/// 可统计请求次数与控制延迟的 Fake `BiliVideoService`（保留真实缓存/在途去重逻辑）。
class _ShortTimeoutCountingService extends _CountingBiliVideoService {
  _ShortTimeoutCountingService(
    super.client, {
    super.authService,
    super.prefetchTimeout,
    super.onFetchPlayUrl,
  });
}

class _CountingBiliVideoService extends BiliVideoService {
  _CountingBiliVideoService(
    super.client, {
    super.authService,
    super.playUrlCache,
    super.prefetchTimeout,
    this.onFetchPlayUrl,
    this.onFetchDetail,
  });

  int fetchPlayUrlCalls = 0;
  int fetchBangumiPlayUrlCalls = 0;
  int fetchDetailCalls = 0;
  final List<({String? bvid, int cid, int? qn})> playUrlHistory =
      <({String? bvid, int cid, int? qn})>[];

  Future<BiliPlayUrlResult> Function({
    String? bvid,
    int? aid,
    required int cid,
    int? preferredQn,
    CancelToken? cancelToken,
  })? onFetchPlayUrl;

  Future<BiliVideoDetail> Function({
    String? bvid,
    int? aid,
    CancelToken? cancelToken,
  })? onFetchDetail;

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
    playUrlHistory.add((bvid: bvid, cid: cid, qn: preferredQn));
    if (onFetchPlayUrl != null) {
      return onFetchPlayUrl!(
        bvid: bvid,
        aid: aid,
        cid: cid,
        preferredQn: preferredQn,
        cancelToken: cancelToken,
      );
    }
    return _buildDashPlayUrl(qn: preferredQn ?? 80);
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
    fetchBangumiPlayUrlCalls++;
    return _buildDashPlayUrl(qn: preferredQn ?? 80);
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
      aid: aid ?? 10001,
      bvid: bvid ?? 'BV1SpeedTest01',
      cid: 20001,
      title: '测试视频标题',
      desc: '视频简介',
      cover: '',
      duration: 180,
      pubdate: 1700000000,
      tname: '科技',
      owner: const BiliOwner(mid: 1, name: '测试UP', face: ''),
      stat: const BiliVideoStat(view: 1000, danmaku: 50),
      pages: const <BiliVideoPage>[
        BiliVideoPage(cid: 20001, page: 1, part: 'P1 第一段', duration: 180),
        BiliVideoPage(cid: 20002, page: 2, part: 'P2 第二段', duration: 120),
      ],
    );
  }

  @override
  Future<List<BiliVideoSummary>> fetchRelatedVideos({
    String? bvid,
    int? aid,
    CancelToken? cancelToken,
  }) async =>
      const <BiliVideoSummary>[];
}

class _FakeDanmakuService extends BiliDanmakuService {
  _FakeDanmakuService(super.client);

  int fetchCount = 0;

  @override
  Future<List<DanmakuEntry>> fetchDanmakuEntries(
    int cid, {
    CancelToken? cancelToken,
  }) async {
    fetchCount++;
    return <DanmakuEntry>[
      DanmakuEntry(
        time: 1.0,
        type: 1,
        color: Colors.white,
        message: 'cid=$cid 弹幕测试',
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
  }) async =>
      const BiliCommentPage(
        replies: <BiliCommentItem>[],
        topReplies: <BiliCommentItem>[],
        nextCursor: 0,
        nextOffset: '',
        isEnd: true,
        totalCount: 0,
        mode: 3,
      );
}

class _FakeSearchService extends BiliSearchService {
  _FakeSearchService(super.client, this.recommendItems);

  final List<BiliVideoSummary> recommendItems;

  @override
  Future<List<BiliVideoSummary>> fetchRecommendFeed({
    int page = 1,
    int pageSize = 12,
    bool fallbackToPopular = true,
    CancelToken? cancelToken,
  }) async =>
      recommendItems;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('kazumi_bili_speed_audio_');
    PathProviderPlatform.instance = _SpeedTestPathProvider(tempDir.path);
    Hive.init(tempDir.path);
    await GStorage.init();
  });

  setUp(() async {
    await GStorage.putSetting(SettingsKeys.biliMaxQuality, 0);
    await GStorage.putSetting(SettingsKeys.biliUseDanmaku, true);
    await GStorage.putSetting(SettingsKeys.audioBoostMode, 'off');
    await GStorage.putSetting(SettingsKeys.audioBoostDb, 0.0);
  });

  tearDownAll(() async {
    await Hive.close();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  // ==========================================================================
  // 1. 预热缓存单元测试：命中 / 未命中 / TTL 过期 / CDN deadline / 容量淘汰
  // ==========================================================================
  group('1. BiliPlayUrlCache (命中/未命中/TTL/CDN过期/LRU淘汰)', () {
    test('supports hit, miss, TTL expiration, and LRU eviction', () {
      var now = DateTime(2026, 12, 11, 1, 0, 0);
      final cache = BiliPlayUrlCache(
        ttl: const Duration(seconds: 60),
        maxEntries: 2,
        now: () => now,
      );

      final k1 = BiliPlayUrlCacheKey.resolve(
        isBangumi: false,
        bvid: 'BV1One',
        cid: 101,
        qn: 80,
        isLoggedIn: true,
        isVip: false,
      );
      final k2 = BiliPlayUrlCacheKey.resolve(
        isBangumi: false,
        bvid: 'BV1Two',
        cid: 102,
        qn: 80,
        isLoggedIn: true,
        isVip: false,
      );
      final k3 = BiliPlayUrlCacheKey.resolve(
        isBangumi: false,
        bvid: 'BV1Three',
        cid: 103,
        qn: 80,
        isLoggedIn: true,
        isVip: false,
      );

      expect(cache.get(k1), isNull);

      final r1 = _buildDashPlayUrl(qn: 80, videoUrl: 'https://cdn/1.m4s');
      final r2 = _buildDashPlayUrl(qn: 80, videoUrl: 'https://cdn/2.m4s');
      final r3 = _buildDashPlayUrl(qn: 80, videoUrl: 'https://cdn/3.m4s');

      cache.put(k1, r1);
      cache.put(k2, r2);
      expect(cache.length, 2);

      // 访问 k1 使其刷新为最近使用，再写入 k3 应淘汰 k2。
      expect(cache.get(k1), same(r1));
      cache.put(k3, r3);
      expect(cache.length, 2);
      expect(cache.get(k2), isNull);
      expect(cache.get(k1), same(r1));
      expect(cache.get(k3), same(r3));

      // 超过 TTL（60s）后自动淘汰返回 null。
      now = now.add(const Duration(seconds: 61));
      expect(cache.get(k1), isNull);
      expect(cache.get(k3), isNull);
    });

    test('evicts entries whose CDN deadline/expires is within safety margin', () {
      var now = DateTime.fromMillisecondsSinceEpoch(1800000000 * 1000);
      final cache = BiliPlayUrlCache(
        ttl: const Duration(minutes: 5),
        urlDeadlineSafetyMargin: const Duration(seconds: 15),
        now: () => now,
      );

      final key = BiliPlayUrlCacheKey.resolve(
        isBangumi: false,
        bvid: 'BV1Deadline',
        cid: 301,
        qn: 80,
        isLoggedIn: true,
        isVip: false,
      );
      final result = _buildDashPlayUrl(
        qn: 80,
        deadlineSec: 1800000030, // 30 秒后到期
      );
      cache.put(key, result);
      expect(cache.get(key), same(result));

      // 前进 16 秒后，剩余 14 秒 < 15 秒安全余量，直接视作过期。
      now = now.add(const Duration(seconds: 16));
      expect(cache.get(key), isNull);
    });

    test('isolates cache keys by authTier, userScope, fnval, and qn', () {
      final cache = BiliPlayUrlCache();
      final guestKey = BiliPlayUrlCacheKey.resolve(
        isBangumi: false,
        bvid: 'BV1Same',
        cid: 1,
        qn: 32,
        isLoggedIn: false,
        isVip: false,
      );
      final loginUserA = BiliPlayUrlCacheKey.resolve(
        isBangumi: false,
        bvid: 'BV1Same',
        cid: 1,
        qn: 80,
        isLoggedIn: true,
        isVip: false,
        userScope: '1001',
        fnval: BiliVideoService.dashFnvalBasic,
      );
      final loginUserB = BiliPlayUrlCacheKey.resolve(
        isBangumi: false,
        bvid: 'BV1Same',
        cid: 1,
        qn: 80,
        isLoggedIn: true,
        isVip: false,
        userScope: '2002',
        fnval: BiliVideoService.dashFnvalBasic,
      );
      final vipAuto = BiliPlayUrlCacheKey.resolve(
        isBangumi: false,
        bvid: 'BV1Same',
        cid: 1,
        qn: 120,
        isLoggedIn: true,
        isVip: true,
        userScope: '1001',
        fnval: BiliVideoService.dashFnvalAll,
      );
      final vipCapped4k = BiliPlayUrlCacheKey.resolve(
        isBangumi: false,
        bvid: 'BV1Same',
        cid: 1,
        qn: 120,
        isLoggedIn: true,
        isVip: true,
        userScope: '1001',
        fnval: BiliVideoService.dashFnvalVipStandard | 128,
      );

      cache.put(guestKey, _buildDashPlayUrl(qn: 32));
      cache.put(loginUserA, _buildDashPlayUrl(qn: 80));
      cache.put(vipAuto, _buildDashPlayUrl(qn: 120));

      expect(cache.get(guestKey), isNotNull);
      expect(cache.get(loginUserA), isNotNull);
      expect(cache.get(loginUserB), isNull);
      expect(cache.get(vipAuto), isNotNull);
      expect(cache.get(vipCapped4k), isNull);
    });
  });

  // ==========================================================================
  // 2. BiliVideoService 预取、快速连点去重、弱网合并、forceRefresh 防脏回写
  // ==========================================================================
  group('2. BiliVideoService 预取与并发边界', () {
    test('rapid tapping deduplicates in-flight prefetch into a single request',
        () async {
      final completer = Completer<BiliPlayUrlResult>();
      final auth = BiliAuthService(
        store: _InMemoryCredentialStore(
          credentials: const BiliCredentials(sessdata: 's_logged'),
        ),
      );
      addTearDown(auth.dispose);

      final service = _CountingBiliVideoService(
        auth.client,
        authService: auth,
        onFetchPlayUrl: ({bvid, aid, required cid, preferredQn, cancelToken}) {
          return completer.future;
        },
      );

      // 模拟快速连点 10 次同一视频卡片。
      final futures = <Future<BiliPlayUrlResult?>>[
        for (var i = 0; i < 10; i++)
          service.prefetchPlayUrl(bvid: 'BV1Rapid', cid: 555),
      ];
      expect(service.fetchPlayUrlCalls, 1);
      expect(service.inFlightPlayUrlCount, 1);

      // 弱网下预取尚未完成时进入播放页，直接合并到在途请求。
      final pageFetchFuture = service.fetchPlayUrlCached(
        bvid: 'BV1Rapid',
        cid: 555,
      );
      expect(service.fetchPlayUrlCalls, 1);

      final expected = _buildDashPlayUrl(qn: 80);
      completer.complete(expected);

      final prefetched = await Future.wait(futures);
      final pageFetched = await pageFetchFuture;

      expect(prefetched.every((r) => identical(r, expected)), isTrue);
      expect(pageFetched.source, BiliPlayUrlCacheSource.inFlightPrefetch);
      expect(pageFetched.result, same(expected));
      expect(service.inFlightPlayUrlCount, 0);

      // 再次读取命中内存缓存，请求总数仍为 1。
      final second = await service.fetchPlayUrlCached(
        bvid: 'BV1Rapid',
        cid: 555,
      );
      expect(second.source, BiliPlayUrlCacheSource.memoryCache);
      expect(service.fetchPlayUrlCalls, 1);
    });

    test('failed prefetch does not poison cache and forceRefresh prevents stale overwrite',
        () async {
      final auth = BiliAuthService(store: _InMemoryCredentialStore());
      addTearDown(auth.dispose);

      var attempt = 0;
      final staleCompleter = Completer<BiliPlayUrlResult>();
      final freshResult = _buildDashPlayUrl(
        qn: 32,
        videoUrl: 'https://cdn/fresh.m4s',
      );
      final staleResult = _buildDashPlayUrl(
        qn: 32,
        videoUrl: 'https://cdn/stale.m4s',
      );

      final service = _CountingBiliVideoService(
        auth.client,
        authService: auth,
        onFetchPlayUrl: ({bvid, aid, required cid, preferredQn, cancelToken}) {
          attempt++;
          if (attempt == 1) {
            return Future<BiliPlayUrlResult>.error(Exception('weak network'));
          }
          if (attempt == 2) {
            return staleCompleter.future;
          }
          return Future<BiliPlayUrlResult>.value(freshResult);
        },
      );

      // 第 1 次预取失败，静默返回 null 且不污染缓存。
      final failed = await service.prefetchPlayUrl(bvid: 'BV1Weak', cid: 9);
      expect(failed, isNull);
      expect(service.playUrlCache.length, 0);

      // 第 2 次预取挂起在途；此时播放页触发 forceRefresh。
      final slowPrefetch = service.prefetchPlayUrl(bvid: 'BV1Weak', cid: 9);
      final forced = await service.fetchPlayUrlCached(
        bvid: 'BV1Weak',
        cid: 9,
        forceRefresh: true,
      );
      expect(forced.source, BiliPlayUrlCacheSource.network);
      expect(forced.result, same(freshResult));

      // 旧在途预取晚到完成，不得覆盖缓存里的 freshResult。
      staleCompleter.complete(staleResult);
      await slowPrefetch;

      final after = await service.fetchPlayUrlCached(bvid: 'BV1Weak', cid: 9);
      expect(after.source, BiliPlayUrlCacheSource.memoryCache);
      expect(after.result, same(freshResult));
    });

    test('weak-network prefetch timeout cancels stalled request and clears in-flight slot',
        () async {
      final auth = BiliAuthService(store: _InMemoryCredentialStore());
      addTearDown(auth.dispose);

      var attempt = 0;
      final service = _CountingBiliVideoService(
        auth.client,
        authService: auth,
        onFetchPlayUrl: ({bvid, aid, required cid, preferredQn, cancelToken}) {
          attempt++;
          if (attempt == 1) {
            final stalled = Completer<BiliPlayUrlResult>();
            cancelToken?.whenCancel.then((err) {
              if (!stalled.isCompleted) {
                stalled.completeError(err);
              }
            });
            return stalled.future;
          }
          return Future<BiliPlayUrlResult>.value(_buildDashPlayUrl(qn: 32));
        },
      );
      // 构造短超时服务验证弱网预取自动释放槽位。
      final timedService = _CountingBiliVideoService(
        auth.client,
        authService: auth,
        onFetchPlayUrl: service.onFetchPlayUrl,
      );
      final shortTimeoutService = BiliVideoService(
        auth.client,
        authService: auth,
        prefetchTimeout: const Duration(milliseconds: 30),
      );
      expect(timedService.inFlightPlayUrlCount, 0);
      expect(shortTimeoutService.prefetchTimeout, const Duration(milliseconds: 30));

      // 使用子类传入短超时。
      final customTimed = _ShortTimeoutCountingService(
        auth.client,
        authService: auth,
        prefetchTimeout: const Duration(milliseconds: 30),
        onFetchPlayUrl: service.onFetchPlayUrl,
      );
      final first = await customTimed.prefetchPlayUrl(bvid: 'BV1Timeout', cid: 7);
      expect(first, isNull);
      expect(customTimed.inFlightPlayUrlCount, 0);

      // 后续播放页正常请求仍可成功。
      final recovered = await customTimed.fetchPlayUrlCached(
        bvid: 'BV1Timeout',
        cid: 7,
      );
      expect(recovered.source, BiliPlayUrlCacheSource.network);
      expect(customTimed.fetchPlayUrlCalls, 2);
    });
  });

  // ==========================================================================
  // 3. 音轨选择优先级 + 杜比/FLAC 跳过 + 立体声下混与音量增强同步
  // ==========================================================================
  group('3. 音轨选择、立体声下混与全局响度一致性', () {
    test('given 5 audio tracks (64k/132k/192k/Dolby/FLAC), selects 30280 (192k AAC)',
        () {
      final result = _buildDashPlayUrl(qn: 80);
      final selected = result.selectDashMedia(preferredQn: 80)!;

      expect(selected.audio, isNotNull);
      expect(selected.audio!.id, BiliDashStream.audioId192k); // 30280
      expect(selected.audio!.codecs, 'mp4a.40.2');
      expect(selected.audio!.bandwidth, 192000);

      final descriptor = selected.toMediaKitDescriptor();
      expect(descriptor['audioId'], 30280);
      expect(descriptor['audioCodecs'], 'mp4a.40.2');
      expect(descriptor['audioBandwidth'], 192000);
    });

    test('skips Dolby/FLAC and falls back to highest AAC (30232 -> 30216); falls back to FLAC only when no AAC exists',
        () {
      // 无 30280，仅剩杜比/FLAC + 132k/64k AAC → 回退最高 AAC (30232)。
      final without192 = _buildDashPlayUrl(
        audioStreams: const <BiliDashStream>[
          BiliDashStream(
            id: BiliDashStream.audioIdDolby,
            baseUrl: 'https://cdn/dolby.m4s',
            bandwidth: 384000,
            codecs: 'ec-3',
          ),
          BiliDashStream(
            id: BiliDashStream.audioIdHiResFlac,
            baseUrl: 'https://cdn/flac.m4s',
            bandwidth: 960000,
            codecs: 'fLaC',
          ),
          BiliDashStream(
            id: BiliDashStream.audioId64k,
            baseUrl: 'https://cdn/64.m4s',
            bandwidth: 64000,
            codecs: 'mp4a.40.2',
          ),
          BiliDashStream(
            id: BiliDashStream.audioId132k,
            baseUrl: 'https://cdn/132.m4s',
            bandwidth: 132000,
            codecs: 'mp4a.40.2',
          ),
        ],
      );
      expect(without192.selectBestAudioStream()?.id, BiliDashStream.audioId132k);

      // 只有杜比/FLAC + 64k AAC → 仍回退到 64k AAC (30216)。
      final only64AndHighSpec = _buildDashPlayUrl(
        audioStreams: const <BiliDashStream>[
          BiliDashStream(
            id: BiliDashStream.audioIdDolby,
            baseUrl: 'https://cdn/dolby.m4s',
            bandwidth: 384000,
            codecs: 'ec-3',
          ),
          BiliDashStream(
            id: BiliDashStream.audioId64k,
            baseUrl: 'https://cdn/64.m4s',
            bandwidth: 64000,
            codecs: 'mp4a.40.2',
          ),
        ],
      );
      expect(
        only64AndHighSpec.selectBestAudioStream()?.id,
        BiliDashStream.audioId64k,
      );

      // 彻底没有任何 AAC，仅杜比 + FLAC → 兜底选 FLAC (30251)，不静音。
      final onlyDolbyAndFlac = _buildDashPlayUrl(
        audioStreams: const <BiliDashStream>[
          BiliDashStream(
            id: BiliDashStream.audioIdDolby,
            baseUrl: 'https://cdn/dolby.m4s',
            bandwidth: 384000,
            codecs: 'ec-3',
          ),
          BiliDashStream(
            id: BiliDashStream.audioIdHiResFlac,
            baseUrl: 'https://cdn/flac.m4s',
            bandwidth: 960000,
            codecs: 'fLaC',
          ),
        ],
      );
      expect(
        onlyDolbyAndFlac.selectBestAudioStream()?.id,
        BiliDashStream.audioIdHiResFlac,
      );

      // 显式标记支持杜比/FLAC 时允许优先使用。
      final full = _buildDashPlayUrl();
      expect(
        full.selectBestAudioStream(allowFlac: true)?.id,
        BiliDashStream.audioIdHiResFlac,
      );
      expect(
        full.selectBestAudioStream(allowDolby: true)?.id,
        BiliDashStream.audioIdDolby,
      );

      // 空 URL 的 30280 不能遮蔽可播的 30232；全部空 URL 时返回 null。
      final empty30280 = _buildDashPlayUrl(
        audioStreams: const <BiliDashStream>[
          BiliDashStream(
            id: BiliDashStream.audioId192k,
            baseUrl: '',
            bandwidth: 192000,
            codecs: 'mp4a.40.2',
          ),
          BiliDashStream(
            id: BiliDashStream.audioId132k,
            baseUrl: 'https://cdn/132.m4s',
            bandwidth: 132000,
            codecs: 'mp4a.40.2',
          ),
        ],
      );
      expect(empty30280.selectBestAudioStream()?.id, BiliDashStream.audioId132k);

      final allEmpty = _buildDashPlayUrl(
        audioStreams: const <BiliDashStream>[
          BiliDashStream(
            id: BiliDashStream.audioId192k,
            baseUrl: '',
            bandwidth: 192000,
            codecs: 'mp4a.40.2',
          ),
        ],
      );
      expect(allEmpty.selectBestAudioStream(), isNull);
    });

    test('mpv command plan enforces stereo downmix, unity initial volume 100.0, and shared audioBoost filters',
        () async {
      final backend = MediaKitBiliPlayerBackend();
      // 确认播放器初始音量为 100.0（即 1.0 原生响度，不被压低）。
      expect(backend.volume, 100.0);
      await backend.dispose();

      final req = const BiliPlaybackOpenRequest(
        videoUrl: 'https://upos-sz-mirrorcos.bilivideo.com/v80.m4s',
        audioUrl: 'https://upos-sz-mirrorcos.bilivideo.com/a192.m4s',
        audioId: 30280,
        audioCodecs: 'mp4a.40.2',
        audioBandwidth: 192000,
        headers: <String, String>{'Referer': BiliClient.defaultReferer},
      );

      final planOff = BiliDashMpvCommandPlan.build(
        req,
        audioBoostModeOverride: AudioBoostMode.off,
      );
      expect(planOff.properties['audio-channels'], 'stereo');
      expect(planOff.properties['audio-normalize-downmix'], 'yes');
      expect(
        planOff.properties['volume-max'],
        kAudioBoostVolumeMaxPercent.toString(),
      );
      expect(planOff.properties['af'], 'scaletempo2=max-speed=8');

      final planLight = BiliDashMpvCommandPlan.build(
        req,
        audioBoostModeOverride: AudioBoostMode.light,
      );
      expect(
        planLight.properties['af'],
        'scaletempo2=max-speed=8,dynaudnorm=f=200:g=15',
      );

      final planCustom = BiliDashMpvCommandPlan.build(
        req,
        audioBoostModeOverride: AudioBoostMode.custom,
        audioBoostDbOverride: 6.0,
      );
      expect(
        planCustom.properties['af'],
        'scaletempo2=max-speed=8,volume=6dB',
      );
    });
  });

  // ==========================================================================
  // 4. 播放页缓存命中、卡片预取、预热、过期 URL 自动刷新、音量增强联动
  // ==========================================================================
  group('4. BiliPlayerView 预取命中、预热与异常自审场景', () {
    testWidgets(
      'card tap prefetches playurl and BiliPlayerView hits cache with exactly 1 playurl request + self-check output',
      (tester) async {
        final auth = BiliAuthService(
          store: _InMemoryCredentialStore(
            credentials: const BiliCredentials(sessdata: 's_logged'),
          ),
        );
        addTearDown(auth.dispose);

        final videoService = _CountingBiliVideoService(
          auth.client,
          authService: auth,
        );
        final searchService = _FakeSearchService(
          auth.client,
          const <BiliVideoSummary>[
            BiliVideoSummary(
              aid: 8801,
              bvid: 'BV1CardHit01',
              cid: 9901,
              title: '首页预取卡片测试',
              cover: '',
              duration: 180,
              pubdate: 1700000000,
              owner: BiliOwner(mid: 1, name: 'UP', face: ''),
              stat: BiliVideoStat(view: 1234, danmaku: 56),
            ),
          ],
        );

        BiliVideoSummary? tappedVideo;
        await tester.pumpWidget(
          MaterialApp(
            home: BiliHomePage(
              authService: auth,
              searchService: searchService,
              videoService: videoService,
              autoValidateSession: false,
              showLiveEntry: false,
              onVideoTap: (v) => tappedVideo = v,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 点击首页视频卡片 → 立即预取 playurl。
        await tester.tap(find.text('首页预取卡片测试'));
        await tester.pumpAndSettle();

        expect(tappedVideo?.bvid, 'BV1CardHit01');
        expect(videoService.fetchPlayUrlCalls, 1);

        // 进入播放页 → 直接命中内存缓存，不再发起第 2 次 playurl 请求。
        final backend = _WarmableFakeBackend();
        final playerKey = GlobalKey<BiliPlayerViewState>();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BiliPlayerView(
                key: playerKey,
                bvid: 'BV1CardHit01',
                aid: 8801,
                cid: 9901,
                authService: auth,
                videoService: videoService,
                danmakuService: _FakeDanmakuService(auth.client),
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
        expect(playerKey.currentState!.selectedAudioId, 30280);
        expect(backend.warmUpCallCount, greaterThanOrEqualTo(1));
        expect(backend.openRequests.single.audioId, 30280);

        final snapshot = playerKey.currentState!.buildSelfCheckSnapshot();
        expect(snapshot['audioId'], 30280);
        expect(snapshot['audioCodecs'], 'mp4a.40.2');
        expect(snapshot['audioBandwidth'], 192000);
        expect(snapshot['audioChannels'], 'stereo');
        expect(snapshot['volume'], 100.0);
        expect(snapshot['playUrlSource'], 'memoryCache');
        expect(snapshot['warmedUp'], isTrue);
      },
    );

    testWidgets(
      'warms up player immediately in parallel before playurl resolves',
      (tester) async {
        final auth = BiliAuthService(store: _InMemoryCredentialStore());
        addTearDown(auth.dispose);

        final playUrlCompleter = Completer<BiliPlayUrlResult>();
        final videoService = _CountingBiliVideoService(
          auth.client,
          authService: auth,
          onFetchPlayUrl: ({bvid, aid, required cid, preferredQn, cancelToken}) {
            return playUrlCompleter.future;
          },
        );
        final backend = _WarmableFakeBackend();
        final playerKey = GlobalKey<BiliPlayerViewState>();

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BiliPlayerView(
                key: playerKey,
                bvid: 'BV1ParallelWarm',
                cid: 4001,
                authService: auth,
                videoService: videoService,
                danmakuService: _FakeDanmakuService(auth.client),
                backendFactory: () => backend,
              ),
            ),
          ),
        );
        await tester.pump();

        // playurl 尚未返回，但播放器预热已经并行启动并完成。
        expect(backend.warmUpCallCount, 1);
        expect(backend.isWarmedUp, isTrue);
        expect(backend.openRequests, isEmpty);

        playUrlCompleter.complete(_buildDashPlayUrl(qn: 32));
        await tester.pumpAndSettle();

        expect(backend.openRequests.length, 1);
        expect(backend.events.first, 'warmUp');
        expect(playerKey.currentState!.startupTrace!.playerWarmedUp, isTrue);
      },
    );

    testWidgets(
      'stale cached URL returning 403 invalidates cache and automatically refetches fresh playurl once',
      (tester) async {
        final auth = BiliAuthService(
          store: _InMemoryCredentialStore(
            credentials: const BiliCredentials(sessdata: 's_logged'),
          ),
        );
        addTearDown(auth.dispose);

        var fetchCount = 0;
        final videoService = _CountingBiliVideoService(
          auth.client,
          authService: auth,
          onFetchPlayUrl: ({bvid, aid, required cid, preferredQn, cancelToken}) async {
            fetchCount++;
            return _buildDashPlayUrl(
              qn: 80,
              videoUrl: fetchCount == 1
                  ? 'https://upos-sz-mirrorcos.bilivideo.com/expired.m4s'
                  : 'https://upos-sz-mirrorcos.bilivideo.com/fresh.m4s',
            );
          },
        );

        // 先通过预取把旧链接写入缓存。
        await videoService.prefetchPlayUrl(bvid: 'BV1ExpiredCache', cid: 777);
        expect(videoService.fetchPlayUrlCalls, 1);

        final backend = _WarmableFakeBackend(
          onOpenMedia: (req) async {
            if (req.videoUrl.contains('expired.m4s')) {
              throw Exception('HTTP 403 Forbidden: expired signature');
            }
          },
        );
        final playerKey = GlobalKey<BiliPlayerViewState>();

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BiliPlayerView(
                key: playerKey,
                bvid: 'BV1ExpiredCache',
                cid: 777,
                authService: auth,
                videoService: videoService,
                danmakuService: _FakeDanmakuService(auth.client),
                backendFactory: () => backend,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 命中过期缓存遭遇 403 后，自动失效缓存并拉取全新 playurl 成功开播。
        expect(videoService.fetchPlayUrlCalls, 2);
        expect(backend.openRequests.length, 2);
        expect(backend.openRequests.first.videoUrl, contains('expired.m4s'));
        expect(backend.openRequests.last.videoUrl, contains('fresh.m4s'));
        expect(
          playerKey.currentState!.lastPlayUrlSource,
          BiliPlayUrlCacheSource.network,
        );
      },
    );

    testWidgets(
      'async errorStream 403 on cached URL also invalidates cache and refetches fresh playurl once',
      (tester) async {
        final auth = BiliAuthService(
          store: _InMemoryCredentialStore(
            credentials: const BiliCredentials(sessdata: 's_logged'),
          ),
        );
        addTearDown(auth.dispose);

        var fetchCount = 0;
        final videoService = _CountingBiliVideoService(
          auth.client,
          authService: auth,
          onFetchPlayUrl: ({bvid, aid, required cid, preferredQn, cancelToken}) async {
            fetchCount++;
            return _buildDashPlayUrl(
              qn: 80,
              videoUrl: fetchCount == 1
                  ? 'https://upos-sz-mirrorcos.bilivideo.com/async_expired.m4s'
                  : 'https://upos-sz-mirrorcos.bilivideo.com/async_fresh.m4s',
            );
          },
        );

        await videoService.prefetchPlayUrl(bvid: 'BV1Async403', cid: 888);
        final backend = _WarmableFakeBackend();
        final playerKey = GlobalKey<BiliPlayerViewState>();

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BiliPlayerView(
                key: playerKey,
                bvid: 'BV1Async403',
                cid: 888,
                authService: auth,
                videoService: videoService,
                danmakuService: _FakeDanmakuService(auth.client),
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

        // 模拟 media_kit 异步返回 HTTP 403（CDN 链接在缓存命中后失效）。
        backend.emitError('tcp: HTTP error 403 Forbidden');
        await tester.pumpAndSettle();

        expect(videoService.fetchPlayUrlCalls, 2);
        expect(backend.openRequests.last.videoUrl, contains('async_fresh.m4s'));
        expect(
          playerKey.currentState!.lastPlayUrlSource,
          BiliPlayUrlCacheSource.network,
        );
      },
    );

    testWidgets(
      'fast errorStream 403 emitted during openMedia is deferred and still triggers stale-cache refresh',
      (tester) async {
        final auth = BiliAuthService(
          store: _InMemoryCredentialStore(
            credentials: const BiliCredentials(sessdata: 's_logged'),
          ),
        );
        addTearDown(auth.dispose);

        var fetchCount = 0;
        final videoService = _CountingBiliVideoService(
          auth.client,
          authService: auth,
          onFetchPlayUrl: ({bvid, aid, required cid, preferredQn, cancelToken}) async {
            fetchCount++;
            return _buildDashPlayUrl(
              qn: 80,
              videoUrl: fetchCount == 1
                  ? 'https://upos-sz-mirrorcos.bilivideo.com/fast403_expired.m4s'
                  : 'https://upos-sz-mirrorcos.bilivideo.com/fast403_fresh.m4s',
            );
          },
        );

        await videoService.prefetchPlayUrl(bvid: 'BV1Fast403', cid: 889);
        late final _WarmableFakeBackend backend;
        backend = _WarmableFakeBackend(
          onOpenMedia: (req) async {
            if (req.videoUrl.contains('fast403_expired.m4s')) {
              // 模拟 libmpv 在 openMedia 尚未返回时就通过 errorStream 发射 403（不抛异常）。
              backend.emitError('tcp: HTTP error 403 Forbidden');
            }
          },
        );
        final playerKey = GlobalKey<BiliPlayerViewState>();

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BiliPlayerView(
                key: playerKey,
                bvid: 'BV1Fast403',
                cid: 889,
                authService: auth,
                videoService: videoService,
                danmakuService: _FakeDanmakuService(auth.client),
                backendFactory: () => backend,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(videoService.fetchPlayUrlCalls, 2);
        expect(backend.openRequests.last.videoUrl, contains('fast403_fresh.m4s'));
        expect(
          playerKey.currentState!.lastPlayUrlSource,
          BiliPlayUrlCacheSource.network,
        );
      },
    );

    testWidgets(
      'live-syncs global audioBoost setting changes to active BiliPlayerView backend',
      (tester) async {
        final auth = BiliAuthService(store: _InMemoryCredentialStore());
        addTearDown(auth.dispose);

        final videoService = _CountingBiliVideoService(
          auth.client,
          authService: auth,
        );
        final backend = _WarmableFakeBackend();

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BiliPlayerView(
                bvid: 'BV1BoostSync',
                cid: 8001,
                authService: auth,
                videoService: videoService,
                danmakuService: _FakeDanmakuService(auth.client),
                backendFactory: () => backend,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(backend.applyAudioBoostCallCount, 0);

        await tester.runAsync(() async {
          await GStorage.putSetting(SettingsKeys.audioBoostMode, 'strong');
        });
        await tester.pumpAndSettle();
        expect(backend.applyAudioBoostCallCount, 1);

        await tester.runAsync(() async {
          await GStorage.putSetting(SettingsKeys.audioBoostDb, 8.0);
        });
        await tester.pumpAndSettle();
        expect(backend.applyAudioBoostCallCount, 2);
      },
    );
  });

  // ==========================================================================
  // 5. 回归验证：清晰度切换 / 切分P / 续播 / 弹幕 / 详情补全aid不中断播放
  // ==========================================================================
  group('5. 回归验证 (清晰度切换/切P/续播/弹幕)', () {
    testWidgets(
      'preserves resume startAt, quality switching, multi-part switching, danmaku, and aid enrichment',
      (tester) async {
        final auth = BiliAuthService(
          store: _InMemoryCredentialStore(
            credentials: const BiliCredentials(sessdata: 's_logged'),
          ),
        );
        addTearDown(auth.dispose);

        final videoService = _CountingBiliVideoService(
          auth.client,
          authService: auth,
        );
        final danmakuService = _FakeDanmakuService(auth.client);
        final danmakuController = PlayerDanmakuController(
          isLocalPlayback: () => false,
        );
        final backend = _WarmableFakeBackend();

        // 1. 通过详情页进入，携带 cid=20001（未带 aid），初始续播 75 秒。
        await tester.pumpWidget(
          MaterialApp(
            home: BiliVideoDetailPage(
              args: const BiliVideoRouteArgs(
                bvid: 'BV1Regress01',
                cid: 20001,
                title: '回归测试视频',
                initialPosition: Duration(seconds: 75),
              ),
              authService: auth,
              videoService: videoService,
              commentService: _FakeCommentService(auth.client),
              danmakuService: danmakuService,
              danmakuController: danmakuController,
              backendFactory: () => backend,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 详情返回补全 aid=10001 后不应中断重开，总请求次数保持 1，续播进度 75s 准确透传。
        expect(videoService.fetchPlayUrlCalls, 1);
        expect(backend.openRequests.length, 1);
        expect(backend.openRequests.first.start, const Duration(seconds: 75));
        expect(danmakuService.fetchCount, 1);

        // 2. 切分P（P1 -> P2）：请求新 cid=20002，不沿用 P1 的续播位置。
        await tester.tap(find.byKey(const ValueKey<String>('bili_video_part_20002')));
        await tester.pumpAndSettle();
        expect(videoService.fetchPlayUrlCalls, 2);
        expect(backend.openRequests.length, 2);
        expect(backend.openRequests.last.start, Duration.zero);
        expect(danmakuService.fetchCount, 2);

        // 3. 切回 P1：直接命中缓存，playurl 请求数保持 2！
        await tester.tap(find.byKey(const ValueKey<String>('bili_video_part_20001')));
        await tester.pumpAndSettle();
        expect(videoService.fetchPlayUrlCalls, 2);
        expect(backend.openRequests.length, 3);
      },
    );

    testWidgets('quality switch fetches target qn without reusing stale qn cache',
        (tester) async {
      final auth = BiliAuthService(
        store: _InMemoryCredentialStore(
          credentials: const BiliCredentials(sessdata: 's_logged'),
        ),
      );
      addTearDown(auth.dispose);

      final videoService = _CountingBiliVideoService(
        auth.client,
        authService: auth,
      );
      final backend = _WarmableFakeBackend();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BiliPlayerView(
              bvid: 'BV1QualSwitch',
              cid: 30001,
              authService: auth,
              videoService: videoService,
              danmakuService: _FakeDanmakuService(auth.client),
              backendFactory: () => backend,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(videoService.fetchPlayUrlCalls, 1);

      // 打开清晰度面板并切到 720P(64)。
      await tester.tap(find.byKey(const ValueKey<String>('bili_player_quality_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('bili_quality_item_64')));
      await tester.pumpAndSettle();

      expect(videoService.fetchPlayUrlCalls, 2);
      expect(videoService.playUrlHistory.last.qn, 64);
      expect(backend.openRequests.length, 2);
    });
  });

  // ==========================================================================
  // 6. 量化基准对比：改前（无预取+串行） vs 改后（预取+预热并行）点卡片→首帧耗时
  // ==========================================================================
  group('6. 启动耗时量化对比 (点卡片 -> 首帧)', () {
    test('measures measurable speedup from card tap to first frame with real Stopwatch',
        () async {
      const routeTransitionDelay = Duration(milliseconds: 30);
      const playUrlNetworkDelay = Duration(milliseconds: 120);
      const playerColdInitDelay = Duration(milliseconds: 80);
      const firstFrameDecodeDelay = Duration(milliseconds: 20);

      final auth = BiliAuthService(
        store: _InMemoryCredentialStore(
          credentials: const BiliCredentials(sessdata: 's_logged'),
        ),
      );
      addTearDown(auth.dispose);

      final videoService = _CountingBiliVideoService(
        auth.client,
        authService: auth,
        onFetchPlayUrl: ({bvid, aid, required cid, preferredQn, cancelToken}) async {
          await Future<void>.delayed(playUrlNetworkDelay);
          return _buildDashPlayUrl(qn: 80);
        },
      );

      // --- 改前基线：点击卡片 -> 路由进页 -> 串行拉 playurl -> 串行初始化播放器 -> open -> 首帧 ---
      final beforeTrace = BiliPlaybackStartupTrace(videoKey: 'BV1Bench:before');
      await Future<void>.delayed(routeTransitionDelay);
      beforeTrace.markPageInit();
      final beforeRes = await videoService.fetchPlayUrl(
        bvid: 'BV1Bench',
        cid: 1001,
      );
      beforeTrace.markPlayUrlReady(cacheHit: false, inFlightJoined: false);
      final beforeResolved = BiliPlaybackResolver.resolve(
        beforeRes,
        isLoggedIn: true,
        isVip: false,
      );
      beforeTrace.recordSelectedAudio(
        audioId: beforeResolved.audioId,
        codecs: beforeResolved.audioCodecs,
        bandwidth: beforeResolved.audioBandwidth,
      );
      final beforeBackend = _WarmableFakeBackend(
        warmUpDelay: playerColdInitDelay,
        firstFrameDelay: firstFrameDecodeDelay,
      );
      await beforeBackend.openMedia(beforeResolved.toOpenRequest(autoPlay: true));
      beforeTrace.markOpenDone();
      beforeTrace.markFirstFrame();
      await beforeBackend.dispose();

      // --- 改后方案 A（点卡片即预取 + 路由动画后进页并行预热播放器，合并在途预取）---
      final afterInFlightTrace =
          BiliPlaybackStartupTrace(videoKey: 'BV1Bench:after_inflight');
      unawaited(videoService.prefetchPlayUrl(bvid: 'BV1Bench', cid: 1002));
      await Future<void>.delayed(routeTransitionDelay);
      afterInFlightTrace.markPageInit();
      final afterBackendA = _WarmableFakeBackend(
        warmUpDelay: playerColdInitDelay,
        firstFrameDelay: firstFrameDecodeDelay,
      );
      afterInFlightTrace.markWarmUpStarted();
      unawaited(afterBackendA.warmUp());
      final fetchedA = await videoService.fetchPlayUrlCached(
        bvid: 'BV1Bench',
        cid: 1002,
      );
      afterInFlightTrace.markPlayUrlReady(
        cacheHit: fetchedA.source == BiliPlayUrlCacheSource.memoryCache,
        inFlightJoined:
            fetchedA.source == BiliPlayUrlCacheSource.inFlightPrefetch,
      );
      final resolvedA = BiliPlaybackResolver.resolve(
        fetchedA.result,
        isLoggedIn: true,
        isVip: false,
      );
      afterInFlightTrace.recordSelectedAudio(
        audioId: resolvedA.audioId,
        codecs: resolvedA.audioCodecs,
        bandwidth: resolvedA.audioBandwidth,
      );
      await afterBackendA.openMedia(resolvedA.toOpenRequest(autoPlay: true));
      afterInFlightTrace.markOpenDone();
      afterInFlightTrace.markFirstFrame();
      await afterBackendA.dispose();

      // --- 改后方案 B（缓存已命中 + 播放器预热）---
      final afterCacheTrace =
          BiliPlaybackStartupTrace(videoKey: 'BV1Bench:after_cache_hit');
      await Future<void>.delayed(routeTransitionDelay);
      afterCacheTrace.markPageInit();
      final afterBackendB = _WarmableFakeBackend(
        warmUpDelay: playerColdInitDelay,
        firstFrameDelay: firstFrameDecodeDelay,
      );
      afterCacheTrace.markWarmUpStarted();
      unawaited(afterBackendB.warmUp());
      final fetchedB = await videoService.fetchPlayUrlCached(
        bvid: 'BV1Bench',
        cid: 1002,
      );
      afterCacheTrace.markPlayUrlReady(
        cacheHit: fetchedB.source == BiliPlayUrlCacheSource.memoryCache,
        inFlightJoined:
            fetchedB.source == BiliPlayUrlCacheSource.inFlightPrefetch,
      );
      final resolvedB = BiliPlaybackResolver.resolve(
        fetchedB.result,
        isLoggedIn: true,
        isVip: false,
      );
      afterCacheTrace.recordSelectedAudio(
        audioId: resolvedB.audioId,
        codecs: resolvedB.audioCodecs,
        bandwidth: resolvedB.audioBandwidth,
      );
      await afterBackendB.openMedia(resolvedB.toOpenRequest(autoPlay: true));
      afterCacheTrace.markOpenDone();
      afterCacheTrace.markFirstFrame();
      await afterBackendB.dispose();

      // 打印真实打点日志供报告引用。
      // ignore: avoid_print
      print('BENCH_BEFORE: ${beforeTrace.formatLogLine()}');
      // ignore: avoid_print
      print('BENCH_AFTER_INFLIGHT: ${afterInFlightTrace.formatLogLine()}');
      // ignore: avoid_print
      print('BENCH_AFTER_CACHE_HIT: ${afterCacheTrace.formatLogLine()}');

      expect(fetchedA.source, BiliPlayUrlCacheSource.inFlightPrefetch);
      expect(fetchedB.source, BiliPlayUrlCacheSource.memoryCache);
      expect(
        afterInFlightTrace.firstFrameMs!,
        lessThan(beforeTrace.firstFrameMs! - 60),
      );
      expect(
        afterCacheTrace.firstFrameMs!,
        lessThan(beforeTrace.firstFrameMs! - 80),
      );
    });
  });
}
