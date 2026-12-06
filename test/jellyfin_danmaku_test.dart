import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/danmaku/danmaku_episode_response.dart';
import 'package:kazumi/modules/danmaku/danmaku_module.dart';
import 'package:kazumi/modules/danmaku/danmaku_search_response.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/pages/history/history_controller.dart';
import 'package:kazumi/pages/player/controller/jellyfin_danmaku_matcher.dart';
import 'package:kazumi/pages/player/controller/player_danmaku_controller.dart';
import 'package:kazumi/pages/player/danmaku_source_sheet.dart';
import 'package:kazumi/pages/player/player_controller.dart';
import 'package:kazumi/pages/player/player_item_panel.dart';
import 'package:kazumi/pages/player/player_panel_hold.dart';
import 'package:kazumi/pages/player/player_settings_sheet.dart';
import 'package:kazumi/pages/settings/danmaku/danmaku_settings.dart';
import 'package:kazumi/pages/video/video_controller.dart';
import 'package:kazumi/pages/video/video_playback_args.dart';
import 'package:kazumi/repositories/danmaku_source_memory_repository.dart';
import 'package:kazumi/repositories/download_repository.dart';
import 'package:kazumi/repositories/playback_memory_repository.dart';
import 'package:kazumi/request/apis/danmaku_api.dart';
import 'package:kazumi/request/clients/danmaku_client.dart';
import 'package:kazumi/services/download/download_manager.dart';
import 'package:kazumi/services/jellyfin/jellyfin_playback_reporter.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/player/audio_controller.dart';
import 'package:kazumi/services/shaders/shader_asset_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;

  @override
  Future<String?> getTemporaryPath() async => path;
}

class _RecordedHttpRequest {
  _RecordedHttpRequest({
    required this.uri,
    required this.headers,
  });

  final Uri uri;
  final Map<String, dynamic> headers;
}

typedef _FakeHttpHandler = Future<ResponseBody> Function(
  RequestOptions options,
  Future<void>? cancelFuture,
);

/// 拦截 Dio HTTP 请求的假适配器，完整走通 DanmakuApi -> DanmakuClient -> Dio 链路。
class _FakeDanmakuHttpAdapter implements HttpClientAdapter {
  _FakeDanmakuHttpAdapter(this._handler);

  final _FakeHttpHandler _handler;
  final List<_RecordedHttpRequest> requests = <_RecordedHttpRequest>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(
      _RecordedHttpRequest(
        uri: options.uri,
        headers: Map<String, dynamic>.from(options.headers),
      ),
    );
    return _handler(options, cancelFuture);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonResponse(Map<String, dynamic> body, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: <String, List<String>>{
      Headers.contentTypeHeader: <String>[Headers.jsonContentType],
    },
  );
}

class _FakeDownloadController implements DownloadController {
  @override
  Future<List<DanmakuEntry>?> getCachedDanmakus(
    int bangumiId,
    String pluginName,
    int episodeNumber,
  ) async =>
      null;

  @override
  Future<void> updateCachedDanmakus(
    int bangumiId,
    String pluginName,
    int episodeNumber,
    List<DanmakuEntry> danmakus,
    int danDanBangumiID,
  ) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHistoryController implements HistoryController {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDownloadRepository implements IDownloadRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDownloadManager implements IDownloadManager {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAudioController implements AudioController {
  @override
  Future<void> deactivate() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlaybackMemoryRepository implements IPlaybackMemoryRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDanmakuSourceMemoryRepository
    implements IDanmakuSourceMemoryRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

DanmakuEntry _entry(String text, {double time = 12.0}) {
  return DanmakuEntry(
    message: text,
    time: time,
    type: 1,
    color: Colors.white,
    source: '[DanDan]',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late PathProviderPlatform originalPaths;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('kazumi_jf_danmaku_test_');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(tempDir.path);
    Hive.init(tempDir.path);
    await GStorage.init();
  });

  setUp(() async {
    DanmakuApi.invalidateProbeCache();
    await GStorage.putSetting(SettingsKeys.danmakuApiServer, '');
    await GStorage.putSetting(SettingsKeys.danmakuApiToken, '');
    await GStorage.putSetting(SettingsKeys.dandanAppId, 'test_app_id');
    await GStorage.putSetting(SettingsKeys.dandanAppSecret, 'test_app_secret');
    await GStorage.putSetting(SettingsKeys.jellyfinDanmakuMatchMemory, '');
    await GStorage.putSetting(SettingsKeys.privateMode, false);
    await GStorage.putSetting(SettingsKeys.danmakuEnabledByDefault, true);
    await GStorage.putSetting(SettingsKeys.danmakuChConvert, 0);
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('1. 自动匹配（fake HTTP，验证凭据签名与置信度）', () {
    test('给定剧名+第1季+第3集，命中唯一候选时正确加载弹幕且复用官方签名头', () async {
      final adapter = _FakeDanmakuHttpAdapter((options, _) async {
        final path = options.uri.path;
        if (path == '/api/v2/search/episodes') {
          expect(options.uri.queryParameters['anime'], '葬送的芙莉莲');
          return _jsonResponse(<String, dynamic>{
            'hasMore': false,
            'animes': <Map<String, dynamic>>[
              <String, dynamic>{
                'animeId': 17914,
                'animeTitle': '葬送的芙莉莲',
                'typeDescription': 'TV动画',
              },
              <String, dynamic>{
                'animeId': 17915,
                'animeTitle': '葬送的芙莉莲 迷你动画',
                'typeDescription': 'WEB',
              },
            ],
          });
        }
        if (path == '/api/v2/bangumi/17914') {
          return _jsonResponse(<String, dynamic>{
            'errorCode': 0,
            'success': true,
            'errorMessage': '',
            'bangumi': <String, dynamic>{
              'animeId': 17914,
              'episodes': <Map<String, dynamic>>[
                {'episodeId': 179140001, 'episodeTitle': '第1话 冒险的终点'},
                {'episodeId': 179140002, 'episodeTitle': '第2话 没必要是魔法'},
                {'episodeId': 179140003, 'episodeTitle': '第3话 杀人魔法'},
              ],
            },
          });
        }
        if (path == '/api/v2/comment/179140003') {
          return _jsonResponse(<String, dynamic>{
            'comments': <Map<String, dynamic>>[
              {'p': '10.5,1,16777215,[BiliBili]', 'm': '名场面打卡'},
              {'p': '22.0,5,16711680,[DanDan]', 'm': '芙莉莲太帅了'},
            ],
          });
        }
        fail('未预期的 HTTP 请求: ${options.uri}');
      });

      final dio = Dio()..httpClientAdapter = adapter;
      final client = DanmakuClient.forTesting(dio: dio);
      final emptyRegistry = ServiceHostRegistry.forTest();
      final matcher = JellyfinDanmakuMatcher.withClient(
        client: client,
        registry: emptyRegistry,
        memoryStore: JellyfinDanmakuMemoryStore(),
      );

      final target = JellyfinDanmakuTarget.fromPlayableItem(
        const JellyfinPlayableItem(
          itemId: 'ep-3',
          title: '杀人魔法',
          seriesId: 'series-frieren',
          seriesName: '葬送的芙莉莲 (2023)',
          seasonNumber: 1,
          episodeNumber: 3,
        ),
      );

      final result = await matcher.matchAndLoad(target);
      expect(result.status, JellyfinDanmakuMatchStatus.matched);
      expect(result.hasDanmakus, isTrue);
      expect(result.animeId, 17914);
      expect(result.episodeId, 179140003);
      expect(result.fromMemory, isFalse);
      expect(result.danmakus.length, 2);
      expect(result.danmakus.first.message, '名场面打卡');

      // 确认全部 3 次请求都复用了 DanmakuClient 的官方签名头，未绕过凭据逻辑。
      expect(adapter.requests.length, 3);
      for (final req in adapter.requests) {
        expect(req.headers['X-AppId'], 'test_app_id');
        expect((req.headers['X-Signature'] as String).isNotEmpty, isTrue);
        expect(req.headers['X-Timestamp'], isNotNull);
      }
    });

    test('第2季剧集按季号消歧，且兼容自建弹幕服务（192.168.1.10）带令牌不签名', () async {
      await GStorage.putSetting(
        SettingsKeys.danmakuApiServer,
        'http://192.168.1.10:9321',
      );
      await GStorage.putSetting(SettingsKeys.danmakuApiToken, 'demo-token');
      await GStorage.putSetting(SettingsKeys.dandanAppId, '');
      await GStorage.putSetting(SettingsKeys.dandanAppSecret, '');

      final adapter = _FakeDanmakuHttpAdapter((options, _) async {
        final path = options.uri.path;
        if (path == '/api/v2/search/episodes') {
          return _jsonResponse(<String, dynamic>{
            'hasMore': false,
            'animes': <Map<String, dynamic>>[
              <String, dynamic>{
                'animeId': 20001,
                'animeTitle': '间谍过家家',
                'typeDescription': 'TV动画',
              },
              <String, dynamic>{
                'animeId': 20002,
                'animeTitle': '间谍过家家 第二季',
                'typeDescription': 'TV动画',
                'episodes': <Map<String, dynamic>>[
                  {'episodeId': 200020001, 'episodeTitle': '第1话'},
                  {'episodeId': 200020002, 'episodeTitle': '第2话'},
                ],
              },
            ],
          });
        }
        if (path == '/api/v2/comment/200020002') {
          return _jsonResponse(<String, dynamic>{
            'comments': <Map<String, dynamic>>[
              {'p': '5.0,1,16777215,[DanDan]', 'm': '第二季第2集弹幕'},
            ],
          });
        }
        fail('未预期的 HTTP 请求: ${options.uri}');
      });

      final dio = Dio()..httpClientAdapter = adapter;
      final client = DanmakuClient.forTesting(dio: dio);
      final emptyRegistry = ServiceHostRegistry.forTest();
      final matcher = JellyfinDanmakuMatcher.withClient(
        client: client,
        registry: emptyRegistry,
      );

      final target = JellyfinDanmakuTarget.fromPlayableItem(
        const JellyfinPlayableItem(
          itemId: 'spy-s2-e2',
          title: 'S02E02',
          seriesId: 'series-spy',
          seriesName: '间谍过家家',
          seasonNumber: 2,
          episodeNumber: 2,
        ),
      );

      final result = await matcher.matchAndLoad(target);
      expect(result.status, JellyfinDanmakuMatchStatus.matched);
      expect(result.animeId, 20002);
      expect(result.episodeId, 200020002);
      expect(result.danmakus.single.message, '第二季第2集弹幕');

      // 自建服务通过 Header 传令牌，不发官方签名头。
      expect(adapter.requests.first.uri.host, '192.168.1.10');
      expect(adapter.requests.first.headers['X-Token'], 'demo-token');
      expect(adapter.requests.first.headers.containsKey('X-Signature'), isFalse);
    });

    test('电影条目自动匹配优先选择剧场版/电影并生成 jellyfin:itemId:0:1 键', () async {
      final adapter = _FakeDanmakuHttpAdapter((options, _) async {
        final path = options.uri.path;
        if (path == '/api/v2/search/episodes') {
          return _jsonResponse(<String, dynamic>{
            'hasMore': false,
            'animes': <Map<String, dynamic>>[
              <String, dynamic>{
                'animeId': 61001,
                'animeTitle': '你的名字。',
                'typeDescription': '剧场版',
                'episodes': <Map<String, dynamic>>[
                  {'episodeId': 610010001, 'episodeTitle': '剧场版'},
                ],
              },
              <String, dynamic>{
                'animeId': 61002,
                'animeTitle': '你的名字。 特别篇',
                'typeDescription': 'OVA',
              },
            ],
          });
        }
        if (path == '/api/v2/comment/610010001') {
          return _jsonResponse(<String, dynamic>{
            'comments': <Map<String, dynamic>>[
              {'p': '30.0,1,16777215,[DanDan]', 'm': '黄昏之时'},
            ],
          });
        }
        fail('未预期的 HTTP 请求: ${options.uri}');
      });

      final dio = Dio()..httpClientAdapter = adapter;
      final matcher = JellyfinDanmakuMatcher.withClient(
        client: DanmakuClient.forTesting(dio: dio),
        registry: ServiceHostRegistry.forTest(),
      );

      final target = JellyfinDanmakuTarget.fromPlayableItem(
        const JellyfinPlayableItem(
          itemId: 'movie-your-name',
          title: '你的名字。 (2016)',
          isMovie: true,
        ),
      );
      expect(target.episodeMemoryKey, 'jellyfin:movie-your-name:0:1');

      final result = await matcher.matchAndLoad(target);
      expect(result.status, JellyfinDanmakuMatchStatus.matched);
      expect(result.animeId, 61001);
      expect(result.episodeId, 610010001);
      expect(result.danmakus.single.message, '黄昏之时');
    });

    test('完全未命中返回 notFound；断网/异常返回 failed 且不抛未捕获异常', () async {
      final notFoundAdapter = _FakeDanmakuHttpAdapter((options, _) async {
        return _jsonResponse(<String, dynamic>{
          'hasMore': false,
          'animes': <Map<String, dynamic>>[],
        });
      });
      final notFoundDio = Dio()..httpClientAdapter = notFoundAdapter;
      final notFoundMatcher = JellyfinDanmakuMatcher.withClient(
        client: DanmakuClient.forTesting(dio: notFoundDio),
        registry: ServiceHostRegistry.forTest(),
      );

      const target = JellyfinDanmakuTarget(
        seriesId: 'jf-none',
        itemId: 'jf-none-1',
        seriesTitle: '根本搜不到的神秘冷门剧',
        episodeTitle: '第1集',
        seasonNumber: 1,
        episodeNumber: 1,
      );
      final notFoundResult = await notFoundMatcher.matchAndLoad(target);
      expect(notFoundResult.status, JellyfinDanmakuMatchStatus.notFound);
      expect(notFoundResult.hasDanmakus, isFalse);

      final offlineAdapter = _FakeDanmakuHttpAdapter((options, _) async {
        throw DioException.connectionError(
          requestOptions: options,
          reason: 'network unreachable',
        );
      });
      final offlineDio = Dio()..httpClientAdapter = offlineAdapter;
      final offlineMatcher = JellyfinDanmakuMatcher.withClient(
        client: DanmakuClient.forTesting(dio: offlineDio),
        registry: ServiceHostRegistry.forTest(),
      );
      final failedResult = await offlineMatcher.matchAndLoad(target);
      expect(failedResult.status, JellyfinDanmakuMatchStatus.failed);
      expect(failedResult.hasDanmakus, isFalse);
    });
  });

  group('2. 命中多个歧义候选：无记忆返回需手动，有记忆自动套用', () {
    test('多个候选无记忆时不自动加载返回 needsManual；记住选择后同集与同季切集均自动命中', () async {
      final requestedPaths = <String>[];
      final adapter = _FakeDanmakuHttpAdapter((options, _) async {
        final path = options.uri.path;
        requestedPaths.add(path);
        if (path == '/api/v2/search/episodes') {
          return _jsonResponse(<String, dynamic>{
            'hasMore': false,
            'animes': <Map<String, dynamic>>[
              <String, dynamic>{
                'animeId': 30001,
                'animeTitle': '钢之炼金术师 (2003)',
                'typeDescription': 'TV动画',
              },
              <String, dynamic>{
                'animeId': 30002,
                'animeTitle': '钢之炼金术师 (2009)',
                'typeDescription': 'TV动画',
              },
            ],
          });
        }
        if (path == '/api/v2/bangumi/30002') {
          return _jsonResponse(<String, dynamic>{
            'errorCode': 0,
            'success': true,
            'errorMessage': '',
            'bangumi': <String, dynamic>{
              'animeId': 30002,
              'episodes': <Map<String, dynamic>>[
                {'episodeId': 300020001, 'episodeTitle': '第1话 钢之炼金术师'},
                {'episodeId': 300020002, 'episodeTitle': '第2话 起始之日'},
              ],
            },
          });
        }
        if (path == '/api/v2/comment/300020001') {
          return _jsonResponse(<String, dynamic>{
            'comments': <Map<String, dynamic>>[
              {'p': '8.0,1,16777215,[DanDan]', 'm': '09版第1话弹幕'},
            ],
          });
        }
        if (path == '/api/v2/comment/300020002') {
          return _jsonResponse(<String, dynamic>{
            'comments': <Map<String, dynamic>>[
              {'p': '9.0,1,16777215,[DanDan]', 'm': '09版第2话弹幕'},
            ],
          });
        }
        fail('未预期的请求: ${options.uri}');
      });

      final memoryStore = JellyfinDanmakuMemoryStore();
      final dio = Dio()..httpClientAdapter = adapter;
      final matcher = JellyfinDanmakuMatcher.withClient(
        client: DanmakuClient.forTesting(dio: dio),
        registry: ServiceHostRegistry.forTest(),
        memoryStore: memoryStore,
      );

      const ep1 = JellyfinDanmakuTarget(
        seriesId: 'jf-fma',
        itemId: 'jf-fma-ep1',
        seriesTitle: '钢之炼金术师',
        episodeTitle: '第1集',
        seasonNumber: 1,
        episodeNumber: 1,
      );
      const ep2 = JellyfinDanmakuTarget(
        seriesId: 'jf-fma',
        itemId: 'jf-fma-ep2',
        seriesTitle: '钢之炼金术师',
        episodeTitle: '第2集',
        seasonNumber: 1,
        episodeNumber: 2,
      );

      // 无记忆 → 返回 needsManual，绝不瞎猜拉取弹幕。
      final ambiguousResult = await matcher.matchAndLoad(ep1);
      expect(ambiguousResult.status, JellyfinDanmakuMatchStatus.needsManual);
      expect(ambiguousResult.hasDanmakus, isFalse);
      expect(ambiguousResult.candidates.length, 2);
      expect(requestedPaths, <String>['/api/v2/search/episodes']);

      // 记住用户手动选择的 2009 版第 1 话。
      await memoryStore.rememberSelection(
        target: ep1,
        animeId: 30002,
        animeTitle: '钢之炼金术师 (2009)',
        episodeId: 300020001,
        episodeTitle: '第1话 钢之炼金术师',
        sourceEpisodeNumber: 1,
      );
      expect(
        memoryStore.readExactEpisodeKey('jellyfin:jf-fma:1:1')?.episodeId,
        300020001,
      );

      // 再次播放第 1 话 → 直接命中精确单集键加载。
      requestedPaths.clear();
      final ep1FromMemory = await matcher.matchAndLoad(ep1);
      expect(ep1FromMemory.status, JellyfinDanmakuMatchStatus.matched);
      expect(ep1FromMemory.fromMemory, isTrue);
      expect(ep1FromMemory.animeId, 30002);
      expect(ep1FromMemory.episodeId, 300020001);
      expect(ep1FromMemory.danmakus.single.message, '09版第1话弹幕');
      expect(requestedPaths, <String>['/api/v2/comment/300020001']);

      // 切到同系列同季第 2 话 → 自动沿用已记忆的 2009 版加载第 2 话。
      requestedPaths.clear();
      final ep2FromMemory = await matcher.matchAndLoad(ep2);
      expect(ep2FromMemory.status, JellyfinDanmakuMatchStatus.matched);
      expect(ep2FromMemory.fromMemory, isTrue);
      expect(ep2FromMemory.animeId, 30002);
      expect(ep2FromMemory.episodeId, 300020002);
      expect(ep2FromMemory.danmakus.single.message, '09版第2话弹幕');
    });
  });

  Future<void> tapAndDrainSettingHive(
    WidgetTester tester,
    Finder target, {
    required bool Function() until,
  }) async {
    await tester.tap(target);
    await tester.pump();
    // Hive VM storage chains ReadWriteSync completers on Zone.current.
    // 交替驱动真实异步与 FakeAsync 帧，并在退出 FakeAsync 前把锁重新绑定回 Zone.root。
    final stopwatch = Stopwatch()..start();
    while (!until() && stopwatch.elapsed < const Duration(seconds: 5)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    var rootDone = false;
    final rootOp = Zone.root
        .run(() => GStorage.flushSettings())
        .whenComplete(() => rootDone = true);
    while (!rootDone && stopwatch.elapsed < const Duration(seconds: 5)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await rootOp;
    await tester.pumpAndSettle();
  }

  group('3. 手动指定（DanmakuSourceSheet 搜索 -> 选番 -> 选集 -> 持久化）', () {
    testWidgets('Jellyfin 播放打开弹幕来源面板，完成手动指定并按 jellyfin:seriesId:season:episode 持久化',
        (tester) async {
      final memoryStore = JellyfinDanmakuMemoryStore();
      var beforeApplyCalls = 0;
      final fetchedEpisodeIds = <int>[];

      final danmakuController = PlayerDanmakuController(
        isLocalPlayback: () => false,
        downloadController: _FakeDownloadController(),
        jellyfinMatcher: JellyfinDanmakuMatcher(memoryStore: memoryStore),
        fetchByEpisodeId: (episodeId) async {
          fetchedEpisodeIds.add(episodeId);
          return <DanmakuEntry>[_entry('手动选定的第3集弹幕', time: 15.0)];
        },
      );

      const target = JellyfinDanmakuTarget(
        seriesId: 'jf-manual-01',
        itemId: 'jf-manual-ep3',
        seriesTitle: '测试番剧',
        episodeTitle: '第3集',
        seasonNumber: 1,
        episodeNumber: 3,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showDanmakuSourceSheet(
                    context,
                    bangumiId: 0,
                    initialKeyword: target.cleanSearchKeyword,
                    currentEpisodeNumber: target.episodeNumber,
                    seriesTitle: target.seriesTitle,
                    danmakuController: danmakuController,
                    onBeforeApply: () => beforeApplyCalls++,
                    jellyfinTarget: target,
                    jellyfinMemoryStore: memoryStore,
                    searchAnimes: (keyword, {CancelToken? cancelToken}) async {
                      expect(keyword, '测试番剧');
                      return const DanmakuSearchResponse(
                        animes: <DanmakuSearchAnime>[
                          DanmakuSearchAnime(
                            animeId: 41001,
                            animeTitle: '测试番剧 TV版',
                            typeDescription: 'TV动画',
                          ),
                        ],
                        hasMore: false,
                      );
                    },
                    fetchEpisodes: (animeId, {CancelToken? cancelToken}) async {
                      expect(animeId, 41001);
                      return DanmakuEpisodeResponse(
                        bangumiId: 41001,
                        episodes: <DanmakuEpisode>[
                          DanmakuEpisode(
                            episodeId: 410010001,
                            episodeTitle: '第1话',
                          ),
                          DanmakuEpisode(
                            episodeId: 410010002,
                            episodeTitle: '第2话',
                          ),
                          DanmakuEpisode(
                            episodeId: 410010003,
                            episodeTitle: '第3话 关键回',
                          ),
                        ],
                        errorCode: 0,
                        success: true,
                        errorMessage: '',
                      );
                    },
                  );
                },
                child: const Text('打开弹幕来源'),
              ),
            ),
          ),
        ),
      );

      // 1. 打开面板并点击「搜索」（_searchAnime 会把最近搜索词写入 GStorage.setting）
      await tester.tap(find.text('打开弹幕来源'));
      await tester.pumpAndSettle();
      await tapAndDrainSettingHive(
        tester,
        find.text('搜索'),
        until: () => find.text('测试番剧 TV版').evaluate().isNotEmpty,
      );

      // 2. 选择搜索到的番剧
      expect(find.text('测试番剧 TV版'), findsOneWidget);
      await tester.tap(find.text('测试番剧 TV版'));
      await tester.pumpAndSettle();

      // 3. 选择第 3 话并等待弹幕加载与记忆落盘
      expect(find.text('第3话 关键回'), findsOneWidget);
      await tapAndDrainSettingHive(
        tester,
        find.text('第3话 关键回'),
        until: () =>
            memoryStore.readExactEpisodeKey('jellyfin:jf-manual-01:1:3') != null,
      );

      expect(beforeApplyCalls, 1);
      expect(fetchedEpisodeIds, <int>[410010003]);
      expect(danmakuController.danmakuOn, isTrue);
      expect(danmakuController.bangumiID, 41001);
      expect(danmakuController.danDanmakus[15]?.single.message, '手动选定的第3集弹幕');

      // 校验按 jellyfin:seriesId:season:episode 持久化成功。
      final persisted =
          memoryStore.readExactEpisodeKey('jellyfin:jf-manual-01:1:3');
      expect(persisted, isNotNull);
      expect(persisted!.animeId, 41001);
      expect(persisted.episodeId, 410010003);
      expect(persisted.animeTitle, '测试番剧 TV版');

      // 4. 再次打开面板时应展示已记忆横幅，并支持一键清除当前条目记忆。
      await tester.tap(find.text('打开弹幕来源'));
      await tester.pumpAndSettle();
      expect(find.text('当前条目已记忆弹幕匹配'), findsOneWidget);
      expect(find.text('测试番剧 TV版'), findsOneWidget);

      await tapAndDrainSettingHive(
        tester,
        find.text('清除记忆'),
        until: () => find.text('当前条目已记忆弹幕匹配').evaluate().isEmpty,
      );
      expect(
        memoryStore.readExactEpisodeKey('jellyfin:jf-manual-01:1:3'),
        isNull,
      );
    });
  });

  group('4. 清除记忆：弹幕设置页入口可用，清除后回到需手动状态', () {
    testWidgets('DanmakuSettingsPage 提供「清除弹幕匹配记忆」入口，清除后多候选重新回到 needsManual',
        (tester) async {
      final memoryStore = JellyfinDanmakuMemoryStore();
      const target = JellyfinDanmakuTarget(
        seriesId: 'jf-clear-01',
        itemId: 'jf-clear-ep1',
        seriesTitle: '全职猎人',
        episodeTitle: '第1集',
        seasonNumber: 1,
        episodeNumber: 1,
      );

      await tester.runAsync(() async {
        await memoryStore.rememberSelection(
          target: target,
          animeId: 52002,
          animeTitle: '全职猎人 (2011)',
          episodeId: 520020001,
          episodeTitle: '第1话',
          sourceEpisodeNumber: 1,
        );
      });
      expect(memoryStore.count(), 1);

      await tester.pumpWidget(const MaterialApp(home: DanmakuSettingsPage()));
      await tester.pumpAndSettle();

      final tileFinder =
          find.byKey(const Key('clear_jellyfin_danmaku_memory_tile'));
      await tester.scrollUntilVisible(tileFinder, 150);
      await tester.ensureVisible(find.text('清除弹幕匹配记忆'));
      await tester.pumpAndSettle();
      expect(find.text('清除弹幕匹配记忆'), findsOneWidget);
      expect(find.text('已记忆 1 条 Jellyfin 弹幕匹配，点击清除'), findsOneWidget);

      await tester.tap(find.text('清除弹幕匹配记忆'));
      await tester.pumpAndSettle();
      expect(find.text('清除'), findsOneWidget);

      await tapAndDrainSettingHive(
        tester,
        find.text('清除'),
        until: () => memoryStore.count() == 0,
      );

      expect(memoryStore.count(), 0);
      expect(find.text('暂无 Jellyfin 媒体库弹幕匹配记忆'), findsOneWidget);

      // 清除后再走自动匹配，多候选必须重新回到 needsManual。
      final matcher = JellyfinDanmakuMatcher(
        memoryStore: memoryStore,
        searchAnimes: (_, {CancelToken? cancelToken}) async =>
            const DanmakuSearchResponse(
          animes: <DanmakuSearchAnime>[
            DanmakuSearchAnime(
              animeId: 52001,
              animeTitle: '全职猎人 (1999)',
              typeDescription: 'TV动画',
            ),
            DanmakuSearchAnime(
              animeId: 52002,
              animeTitle: '全职猎人 (2011)',
              typeDescription: 'TV动画',
            ),
          ],
          hasMore: false,
        ),
        fetchByEpisodeId: (_, {CancelToken? cancelToken}) async =>
            <DanmakuEntry>[_entry('不应加载')],
      );
      final resultAfterClear = await matcher.matchAndLoad(target);
      expect(resultAfterClear.status, JellyfinDanmakuMatchStatus.needsManual);
      expect(resultAfterClear.hasDanmakus, isFalse);
    });
  });

  group('5. 取消：切集/退出时在途请求被取消，无残留回调', () {
    test('CancelToken 取消时立刻中止在途 HTTP 请求且不再触发后续接口', () async {
      final requestStarted = Completer<void>();
      var cancelObservedByAdapter = false;
      var requestCount = 0;

      final adapter = _FakeDanmakuHttpAdapter((options, cancelFuture) async {
        requestCount++;
        if (!requestStarted.isCompleted) {
          requestStarted.complete();
        }
        final hang = Completer<ResponseBody>();
        cancelFuture?.then((_) {
          cancelObservedByAdapter = true;
          if (!hang.isCompleted) {
            hang.completeError(
              DioException.requestCancelled(
                requestOptions: options,
                reason: 'aborted',
              ),
            );
          }
        });
        return hang.future;
      });

      final dio = Dio()..httpClientAdapter = adapter;
      final matcher = JellyfinDanmakuMatcher.withClient(
        client: DanmakuClient.forTesting(dio: dio),
        registry: ServiceHostRegistry.forTest(),
      );

      final cancelToken = CancelToken();
      const target = JellyfinDanmakuTarget(
        seriesId: 'jf-cancel-01',
        itemId: 'jf-cancel-ep1',
        seriesTitle: '葬送的芙莉莲',
        episodeTitle: '第1集',
        seasonNumber: 1,
        episodeNumber: 1,
      );

      final future = matcher.matchAndLoad(target, cancelToken: cancelToken);
      await requestStarted.future;

      cancelToken.cancel('user switched episode');
      final result = await future;

      expect(cancelObservedByAdapter, isTrue);
      expect(result.status, JellyfinDanmakuMatchStatus.cancelled);
      expect(result.isCancelled, isTrue);
      expect(result.hasDanmakus, isFalse);
      expect(requestCount, 1);
    });

    test('VideoPageController 退出/切集取消后，延迟返回的旧请求不会污染弹幕状态', () async {
      final gate = Completer<DanmakuSearchResponse>();
      CancelToken? capturedToken;
      var tokenCancelled = false;

      final matcher = JellyfinDanmakuMatcher(
        memoryStore: JellyfinDanmakuMemoryStore(),
        searchAnimes: (_, {CancelToken? cancelToken}) {
          capturedToken = cancelToken;
          cancelToken?.whenCancel.then((_) => tokenCancelled = true);
          return gate.future;
        },
        fetchAnimeEpisodes: (_, {CancelToken? cancelToken}) async =>
            DanmakuEpisodeResponse.fromTemplate(),
        fetchByEpisodeId: (_, {CancelToken? cancelToken}) async =>
            <DanmakuEntry>[_entry('过期弹幕不应写入')],
      );

      final playerController = PlayerController(
        ShaderAssetService(),
        _FakeDownloadController(),
        _FakeAudioController(),
        _FakePlaybackMemoryRepository(),
        _FakeDanmakuSourceMemoryRepository(),
      );
      // 替换为注入受控 matcher 的 PlayerDanmakuController 进行测试。
      final controlledDanmaku = PlayerDanmakuController(
        isLocalPlayback: () => false,
        downloadController: _FakeDownloadController(),
        jellyfinMatcher: matcher,
      );
      final jellyfinService = JellyfinService();
      final reporter = JellyfinPlaybackReporter(jellyfinService);
      final videoController = VideoPageController(
        _FakeHistoryController(),
        _FakeDownloadRepository(),
        _FakeDownloadManager(),
        jellyfinService,
        reporter,
      );

      // 直接验证 VideoPageController 的取消链路（覆盖切集与退出路径）。
      final testPlayer = _TestDanmakuPlayerController(
        controlledDanmaku,
        playerController,
      );
      const target = JellyfinDanmakuTarget(
        seriesId: 'jf-stale-01',
        itemId: 'jf-stale-ep1',
        seriesTitle: '延迟剧集',
        episodeTitle: '第1集',
        seasonNumber: 1,
        episodeNumber: 1,
      );

      final loadFuture = videoController.triggerJellyfinDanmakuLoadForTest(
        testPlayer,
        target,
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // 模拟退出播放/切集取消。
      videoController.cancelAutomaticDanmakuLoad();
      expect(capturedToken?.isCancelled, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(tokenCancelled, isTrue);

      // 即使迟到的网络响应随后完成，也绝不能写入 danDanmakus 或打开 danmakuOn。
      gate.complete(
        const DanmakuSearchResponse(
          animes: <DanmakuSearchAnime>[
            DanmakuSearchAnime(
              animeId: 77777,
              animeTitle: '延迟剧集',
              typeDescription: 'TV动画',
            ),
          ],
          hasMore: false,
        ),
      );
      await loadFuture;

      expect(controlledDanmaku.danDanmakus, isEmpty);
      expect(controlledDanmaku.danmakuOn, isFalse);

      videoController.dispose();
      playerController.dispose();
      jellyfinService.dispose();
    });
  });

  group('6. 回归与 UI 入口验证（番剧链路不变 + Jellyfin 面板双端可用）', () {
    test('番剧链路 fetchDanmaku 完全不受 Jellyfin 改造影响', () async {
      var resolveCalls = 0;
      final controller = PlayerDanmakuController(
        isLocalPlayback: () => false,
        downloadController: _FakeDownloadController(),
        isRememberSourceEnabled: () => false,
        resolveDefaultBangumiId: (bgmId) async {
          resolveCalls++;
          expect(bgmId, 123456);
          return 88888;
        },
        fetchByAnimeAndEpisode: (animeId, ep) async {
          expect(animeId, 88888);
          expect(ep, 2);
          return <DanmakuEntry>[_entry('番剧原有弹幕')];
        },
      );

      final res = await controller.fetchDanmaku(123456, 'demo_plugin', 2);
      expect(resolveCalls, 1);
      expect(res.hasDanmakus, isTrue);
      expect(res.bangumiID, 88888);
      expect(res.danmakus.single.message, '番剧原有弹幕');
    });

    testWidgets('Jellyfin 播放设置面板展示「弹幕设置」与「弹幕切换」但不展示「一起看」', (tester) async {
      tester.view.physicalSize = const Size(960, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final jellyfinService = JellyfinService();
      final reporter = JellyfinPlaybackReporter(jellyfinService);
      final videoController = VideoPageController(
        _FakeHistoryController(),
        _FakeDownloadRepository(),
        _FakeDownloadManager(),
        jellyfinService,
        reporter,
      );
      videoController.applyPlaybackArgs(
        const JellyfinVideoPlaybackArgs(
          seriesTitle: '葬送的芙莉莲',
          seriesId: 'series-frieren',
          episodes: <JellyfinPlayableItem>[
            JellyfinPlayableItem(
              itemId: 'ep-1',
              title: '冒险的终点',
              seriesId: 'series-frieren',
              seriesName: '葬送的芙莉莲',
              seasonNumber: 1,
              episodeNumber: 1,
            ),
          ],
        ),
      );
      final playerController = PlayerController(
        ShaderAssetService(),
        _FakeDownloadController(),
        _FakeAudioController(),
        _FakePlaybackMemoryRepository(),
        _FakeDanmakuSourceMemoryRepository(),
      );
      addTearDown(() {
        videoController.dispose();
        playerController.dispose();
        jellyfinService.dispose();
      });

      expect(videoController.isJellyfinMode, isTrue);
      expect(videoController.hasBangumiContext, isFalse);
      expect(videoController.supportsDanmaku, isTrue);
      expect(
        videoController.currentJellyfinDanmakuTarget?.episodeMemoryKey,
        'jellyfin:series-frieren:1:1',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlayerSettingsSheet(
              playerController: playerController,
              videoPageController: videoController,
              setPlaybackSpeed: (_) async {},
              handleSuperResolutionChange: (_) async {},
              handleDecodeModeChange: (_) async {},
              handleJellyfinTranscodeQualityChange: (_) async {},
              pauseForTimedShutdown: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('player_settings_action_danmaku_settings')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('player_settings_action_danmaku_switch')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('player_settings_action_syncplay')),
        findsNothing,
      );
    });

    testWidgets('Jellyfin 播放控制栏在宽屏(桌面)与窄屏(移动)均提供单击弹幕入口，不依赖长按',
        (tester) async {
      final jellyfinService = JellyfinService();
      final reporter = JellyfinPlaybackReporter(jellyfinService);
      final videoController = VideoPageController(
        _FakeHistoryController(),
        _FakeDownloadRepository(),
        _FakeDownloadManager(),
        jellyfinService,
        reporter,
      );
      videoController.applyPlaybackArgs(
        const JellyfinVideoPlaybackArgs(
          seriesTitle: '葬送的芙莉莲',
          seriesId: 'series-frieren',
          episodes: <JellyfinPlayableItem>[
            JellyfinPlayableItem(
              itemId: 'ep-1',
              title: '冒险的终点',
              seriesId: 'series-frieren',
              seriesName: '葬送的芙莉莲',
              seasonNumber: 1,
              episodeNumber: 1,
            ),
          ],
        ),
      );
      final playerController = PlayerController(
        ShaderAssetService(),
        _FakeDownloadController(),
        _FakeAudioController(),
        _FakePlaybackMemoryRepository(),
        _FakeDanmakuSourceMemoryRepository(),
      );
      playerController.playback.volume = 75;
      playerController.playback.duration = const Duration(minutes: 24);
      playerController.panel.showVideoController = true;
      addTearDown(() {
        videoController.dispose();
        playerController.dispose();
        jellyfinService.dispose();
      });

      var danmakuTaps = 0;
      var switchOpens = 0;

      // 1. 桌面宽屏尺寸：控制栏直接呈现单击弹幕按钮，设置面板呈现「弹幕切换」。
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: _JellyfinPanelTestHost(
              playerController: playerController,
              videoPageController: videoController,
              onHandleDanmaku: () => danmakuTaps++,
              onShowDanmakuSwitch: () => switchOpens++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('打开弹幕'));
      await tester.pump();
      expect(danmakuTaps, 1);

      await tester.tap(find.byKey(const Key('player_settings_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('player_settings_action_danmaku_switch')));
      await tester.pumpAndSettle();
      expect(switchOpens, 1);

      // 2. 移动端窄屏竖屏尺寸：顶栏直接呈现单击弹幕按钮。
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('打开弹幕'));
      await tester.pump();
      expect(danmakuTaps, 2);
    });
  });

  group('7. 对抗审查回归（防误配 / SP 错位 / 番剧零回归 / 手动取消防护）', () {
    test('同名重制版、单候选子串、电影 vs TV、Season 0 特别篇绝不误自动命中', () {
      // 1) 重制版带年份：命中 2024 版而非无年份的 2008 原版；无年份时判歧义。
      const remakeCandidates = <DanmakuSearchAnime>[
        DanmakuSearchAnime(
          animeId: 8001,
          animeTitle: '狼与香辛料',
          typeDescription: 'TV动画',
        ),
        DanmakuSearchAnime(
          animeId: 8002,
          animeTitle: '狼与香辛料 (2024)',
          typeDescription: 'TV动画',
        ),
      ];
      final withYear = JellyfinDanmakuMatcher.evaluateCandidates(
        candidates: remakeCandidates,
        target: const JellyfinDanmakuTarget(
          seriesId: 's-spice',
          itemId: 'e-spice-1',
          seriesTitle: '狼与香辛料 (2024)',
          episodeTitle: '第1集',
          seasonNumber: 1,
          episodeNumber: 1,
        ),
      );
      expect(withYear.winner?.animeId, 8002);

      final withoutYear = JellyfinDanmakuMatcher.evaluateCandidates(
        candidates: remakeCandidates,
        target: const JellyfinDanmakuTarget(
          seriesId: 's-spice',
          itemId: 'e-spice-1',
          seriesTitle: '狼与香辛料',
          episodeTitle: '第1集',
          seasonNumber: 1,
          episodeNumber: 1,
        ),
      );
      expect(withoutYear.winner, isNull);
      expect(withoutYear.ambiguous, isTrue);

      // 明确年份冲突（2011 vs 唯一候选 1999）必须拒绝自动命中。
      final wrongYearOnly = JellyfinDanmakuMatcher.evaluateCandidates(
        candidates: const <DanmakuSearchAnime>[
          DanmakuSearchAnime(
            animeId: 8003,
            animeTitle: '全职猎人 (1999)',
            typeDescription: 'TV动画',
          ),
        ],
        target: const JellyfinDanmakuTarget(
          seriesId: 's-hxh',
          itemId: 'e-hxh-1',
          seriesTitle: '全职猎人 (2011)',
          episodeTitle: '第1集',
          seasonNumber: 1,
          episodeNumber: 1,
        ),
      );
      expect(wrongYearOnly.winner, isNull);
      expect(wrongYearOnly.ambiguous, isTrue);

      // 2) 单候选子串（Fate -> Fate/Zero）绝不达到自动命中阈值。
      final singleSubstring = JellyfinDanmakuMatcher.evaluateCandidates(
        candidates: const <DanmakuSearchAnime>[
          DanmakuSearchAnime(
            animeId: 8004,
            animeTitle: 'Fate/Zero',
            typeDescription: 'TV动画',
          ),
        ],
        target: const JellyfinDanmakuTarget(
          seriesId: 's-fate',
          itemId: 'e-fate-1',
          seriesTitle: 'Fate',
          episodeTitle: '第1集',
          seasonNumber: 1,
          episodeNumber: 1,
        ),
      );
      expect(singleSubstring.winner, isNull);
      expect(singleSubstring.ambiguous, isTrue);

      // 3) 电影绝不自动命中 TV 动画。
      final movieVsTv = JellyfinDanmakuMatcher.evaluateCandidates(
        candidates: const <DanmakuSearchAnime>[
          DanmakuSearchAnime(
            animeId: 8005,
            animeTitle: '名侦探柯南',
            typeDescription: 'TV动画',
          ),
          DanmakuSearchAnime(
            animeId: 8006,
            animeTitle: '名侦探柯南：百万美元的五棱星',
            typeDescription: '剧场版',
          ),
        ],
        target: const JellyfinDanmakuTarget(
          seriesId: 'm-conan',
          itemId: 'm-conan',
          seriesTitle: '名侦探柯南',
          episodeTitle: '名侦探柯南',
          seasonNumber: 0,
          episodeNumber: 1,
          isMovie: true,
        ),
      );
      expect(movieVsTv.winner, isNull);
      expect(movieVsTv.ambiguous, isTrue);

      // 4) Season 0（特别篇）绝不自动命中主线 TV 第 1 季。
      final seasonZeroVsTv = JellyfinDanmakuMatcher.evaluateCandidates(
        candidates: const <DanmakuSearchAnime>[
          DanmakuSearchAnime(
            animeId: 8007,
            animeTitle: '葬送的芙莉莲',
            typeDescription: 'TV动画',
          ),
        ],
        target: const JellyfinDanmakuTarget(
          seriesId: 's-frieren',
          itemId: 's-frieren-sp1',
          seriesTitle: '葬送的芙莉莲',
          episodeTitle: 'SP1',
          seasonNumber: 0,
          episodeNumber: 1,
        ),
      );
      expect(seasonZeroVsTv.winner, isNull);
      expect(seasonZeroVsTv.ambiguous, isTrue);

      // 5) 副标题保留 & 集号正则防误判。
      expect(
        cleanJellyfinTitleForSearch('Fate/stay night [Unlimited Blade Works]'),
        'Fate/stay night [Unlimited Blade Works]',
      );
      expect(
        cleanJellyfinTitleForSearch('[VCB-Studio] 葬送的芙莉莲 [1080p][CHS] (2023)'),
        '葬送的芙莉莲',
      );
      expect(extractJellyfinEpisodeNumber('3月的狮子'), 0);
      expect(extractJellyfinEpisodeNumber('12.5 回顾'), 0);
      expect(extractJellyfinEpisodeNumber('03 杀人魔法'), 3);
    });

    test('带前置 SP0 的番剧手动记忆切集按 1-based 下标精确沿用，不错位 +1；Season 0 不写季度记忆', () async {
      final adapter = _FakeDanmakuHttpAdapter((options, _) async {
        final path = options.uri.path;
        if (path == '/api/v2/bangumi/50001') {
          return _jsonResponse(<String, dynamic>{
            'errorCode': 0,
            'success': true,
            'errorMessage': '',
            'bangumi': <String, dynamic>{
              'animeId': 50001,
              'episodes': <Map<String, dynamic>>[
                {'episodeId': 500010000, 'episodeTitle': 'SP0 序章'},
                {'episodeId': 500010001, 'episodeTitle': '第1话 起点'},
                {'episodeId': 500010002, 'episodeTitle': '第2话 交错'},
                {'episodeId': 500010003, 'episodeTitle': '第3话 危机'},
              ],
            },
          });
        }
        if (path == '/api/v2/comment/500010002') {
          return _jsonResponse(<String, dynamic>{
            'comments': <Map<String, dynamic>>[
              {'p': '5.0,1,16777215,[DanDan]', 'm': '正确的第2话弹幕'},
            ],
          });
        }
        fail('未预期的请求（若请求 500010003 说明发生了 SP 错位 +1）: ${options.uri}');
      });

      final memoryStore = JellyfinDanmakuMemoryStore();
      final dio = Dio()..httpClientAdapter = adapter;
      final matcher = JellyfinDanmakuMatcher.withClient(
        client: DanmakuClient.forTesting(dio: dio),
        registry: ServiceHostRegistry.forTest(),
        memoryStore: memoryStore,
      );

      const s1e1 = JellyfinDanmakuTarget(
        seriesId: 'jf-sp-offset',
        itemId: 'jf-sp-e1',
        seriesTitle: '测试带SP番剧',
        episodeTitle: '第1集',
        seasonNumber: 1,
        episodeNumber: 1,
      );
      const s1e2 = JellyfinDanmakuTarget(
        seriesId: 'jf-sp-offset',
        itemId: 'jf-sp-e2',
        seriesTitle: '测试带SP番剧',
        episodeTitle: '第2集',
        seasonNumber: 1,
        episodeNumber: 2,
      );

      // DanmakuSourceSheet 中第1话位于数组索引 1 -> entry.number = 2。
      await memoryStore.rememberSelection(
        target: s1e1,
        animeId: 50001,
        animeTitle: '测试带SP番剧',
        episodeId: 500010001,
        episodeTitle: '第1话 起点',
        sourceEpisodeNumber: 2,
      );

      final ep2Result = await matcher.matchAndLoad(s1e2);
      expect(ep2Result.status, JellyfinDanmakuMatchStatus.matched);
      expect(ep2Result.episodeId, 500010002);
      expect(ep2Result.danmakus.single.message, '正确的第2话弹幕');

      // Season 0 只写单集键，不写季度键，避免 SP1 记忆误沿用到 SP2。
      const sp1 = JellyfinDanmakuTarget(
        seriesId: 'jf-sp-offset',
        itemId: 'jf-sp-01',
        seriesTitle: '测试带SP番剧',
        episodeTitle: 'OVA1',
        seasonNumber: 0,
        episodeNumber: 1,
      );
      const sp2 = JellyfinDanmakuTarget(
        seriesId: 'jf-sp-offset',
        itemId: 'jf-sp-02',
        seriesTitle: '测试带SP番剧',
        episodeTitle: 'OVA2',
        seasonNumber: 0,
        episodeNumber: 2,
      );
      await memoryStore.rememberSelection(
        target: sp1,
        animeId: 50009,
        animeTitle: 'OVA1',
        episodeId: 500090001,
        episodeTitle: 'OVA1',
        sourceEpisodeNumber: 1,
      );
      expect(memoryStore.lookup(sp1)?.isExactEpisode, isTrue);
      expect(memoryStore.lookup(sp2), isNull);
    });

    test('DanmakuSearchAnime.fromJson 对畸形/空字段 episodes 容错，不破坏番剧手动搜索', () {
      final response = DanmakuSearchResponse.fromJson(<String, dynamic>{
        'hasMore': false,
        'animes': <dynamic>[
          <String, dynamic>{
            'animeId': 9001,
            'animeTitle': '测试番剧',
            'typeDescription': null,
            'episodes': <dynamic>[
              <String, dynamic>{'episodeId': 90010001, 'episodeTitle': null},
              <String, dynamic>{'episodeId': '90010002', 'episodeTitle': '第2话'},
              <String, dynamic>{'episodeId': 'bad', 'episodeTitle': '非法集'},
              'not-a-map',
            ],
          },
          'ignored-non-map',
        ],
      });
      expect(response.animes.length, 1);
      expect(response.animes.single.episodes.length, 2);
      expect(response.animes.single.episodes[0].episodeTitle, '');
      expect(response.animes.single.episodes[1].episodeId, 90010002);
    });

    test('PlayerDanmakuController.getDanDanmakuByEpisodeID 取消/切集后旧结果不污染新集弹幕', () async {
      final slowCompleter = Completer<List<DanmakuEntry>>();
      final controller = PlayerDanmakuController(
        isLocalPlayback: () => false,
        downloadController: _FakeDownloadController(),
        fetchByEpisodeId: (episodeId) => slowCompleter.future,
      );

      final cancelToken = CancelToken();
      final pending = controller.getDanDanmakuByEpisodeID(
        700010001,
        animeId: 70001,
        cancelToken: cancelToken,
      );
      // 模拟切集开始新一轮弹幕加载并取消旧请求。
      cancelToken.cancel('switched episode');
      controller.beginDanmakuLoad();
      controller.applyDanmakuLoad(
        DanmakuLoadResult.success(
          danmakus: <DanmakuEntry>[_entry('第2集新弹幕', time: 20.0)],
          bangumiID: 70002,
        ),
        enableDanmaku: true,
      );

      // 旧请求延迟返回，不应污染第2集弹幕或覆盖 bangumiID。
      slowCompleter.complete(<DanmakuEntry>[_entry('过期第1集弹幕', time: 5.0)]);
      final staleOk = await pending;
      expect(staleOk, isFalse);
      expect(controller.bangumiID, 70002);
      expect(controller.danDanmakus[5], isNull);
      expect(controller.danDanmakus[20]?.single.message, '第2集新弹幕');
    });
  });
}

class _JellyfinPanelTestHost extends StatefulWidget {
  const _JellyfinPanelTestHost({
    required this.playerController,
    required this.videoPageController,
    required this.onHandleDanmaku,
    required this.onShowDanmakuSwitch,
  });

  final PlayerController playerController;
  final VideoPageController videoPageController;
  final VoidCallback onHandleDanmaku;
  final VoidCallback onShowDanmakuSwitch;

  @override
  State<_JellyfinPanelTestHost> createState() => _JellyfinPanelTestHostState();
}

class _JellyfinPanelTestHostState extends State<_JellyfinPanelTestHost>
    with SingleTickerProviderStateMixin {
  late final AnimationController _visibility = AnimationController(
    vsync: this,
    value: 1.0,
    duration: Duration.zero,
  );
  final FocusNode _focusNode = FocusNode();

  @override
  void dispose() {
    _visibility.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PlayerItemPanel(
      playerController: widget.playerController,
      videoPageController: widget.videoPageController,
      fillsWindow: true,
      onBackPressed: () {},
      setPlaybackSpeed: (_) async {},
      showDanmakuSwitch: widget.onShowDanmakuSwitch,
      handleFullscreen: () {},
      enterAndroidPictureInPicture: () async {},
      handleScreenShot: () {},
      showScreenshotCandidates: () {},
      onNextEpisode: () {},
      handleProgressBarDragStart: () {},
      handleProgressBarDragEnd: (_) {},
      handleSuperResolutionChange: (_) async {},
      handleDecodeModeChange: (_) async {},
      handleJellyfinTranscodeQualityChange: (_) async {},
      panelVisibilityController: _visibility,
      keyboardFocus: _focusNode,
      acquirePlayerPanelHold: () => PlayerPanelHold(onRelease: () {}),
      onMenuVisibilityChanged: (_) {},
      handleDanmaku: widget.onHandleDanmaku,
      skipOP: () {},
      showVideoInfo: () {},
      showSyncPlayPanel: () {},
      pauseForTimedShutdown: () {},
      showTrackSubtitleSheet: ({int initialTabIndex = 0}) {},
      pickExternalSubtitle: () async {},
      disableAnimations: true,
    );
  }
}

/// 轻量包装器：向 VideoPageController 暴露测试专用的 PlayerDanmakuController。
class _TestDanmakuPlayerController implements PlayerController {
  _TestDanmakuPlayerController(this._danmaku, this._delegate);

  final PlayerDanmakuController _danmaku;
  final PlayerController _delegate;

  @override
  PlayerDanmakuController get danmaku => _danmaku;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      _delegate.noSuchMethod(invocation);
}
