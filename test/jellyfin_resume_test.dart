import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/modules/roads/road_module.dart';
import 'package:kazumi/pages/history/history_controller.dart';
import 'package:kazumi/pages/jellyfin/jellyfin_continue_watching_section.dart';
import 'package:kazumi/pages/jellyfin/jellyfin_poster_image.dart';
import 'package:kazumi/pages/jellyfin/jellyfin_series_page.dart';
import 'package:kazumi/pages/library/library_jellyfin_view.dart';
import 'package:kazumi/pages/library/library_tab_state.dart';
import 'package:kazumi/pages/video/video_controller.dart';
import 'package:kazumi/pages/video/video_playback_args.dart';
import 'package:kazumi/plugins/plugins.dart';
import 'package:kazumi/repositories/download_repository.dart';
import 'package:kazumi/repositories/history_repository.dart';
import 'package:kazumi/services/download/download_manager.dart';
import 'package:kazumi/services/jellyfin/jellyfin_exception.dart';
import 'package:kazumi/services/jellyfin/jellyfin_playback_reporter.dart';
import 'package:kazumi/services/jellyfin/jellyfin_resume_aggregator.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.rootPath);

  final String rootPath;

  @override
  Future<String?> getApplicationSupportPath() async => rootPath;

  @override
  Future<String?> getTemporaryPath() async => rootPath;
}

class _RealHttpOverrides extends HttpOverrides {}

class _RecordedHttpRequest {
  const _RecordedHttpRequest({
    required this.method,
    required this.path,
    required this.queryParameters,
    this.body,
  });

  final String method;
  final String path;
  final Map<String, String> queryParameters;
  final Map<String, dynamic>? body;
}

class _FakeJellyfinService extends JellyfinService {
  _FakeJellyfinService({
    required this.groupsProvider,
    required this.resumeProvider,
    this.episodesProvider,
    this.failReporting = false,
  });

  List<JellyfinLibraryGroup> Function() groupsProvider;
  List<JellyfinMediaItem> Function() resumeProvider;
  List<JellyfinMediaItem> Function(String seriesId)? episodesProvider;
  bool failReporting;

  final List<String> reportingCalls = <String>[];

  @override
  Future<List<JellyfinLibraryGroup>> fetchLibraryGroups({
    bool probeServer = true,
  }) async {
    return groupsProvider();
  }

  @override
  Future<List<JellyfinMediaItem>> fetchResumeItems({
    int limit = 20,
    bool probeServer = false,
  }) async {
    return resumeProvider();
  }

  @override
  Future<List<JellyfinMediaItem>> fetchSeriesEpisodes(String seriesId) async {
    return episodesProvider?.call(seriesId) ?? const <JellyfinMediaItem>[];
  }

  @override
  Future<void> reportPlaybackStart({
    required JellyfinPlaybackSession session,
    required int positionTicks,
    bool isPaused = false,
  }) async {
    reportingCalls.add('start:${session.itemId}:$positionTicks');
    if (failReporting) {
      throw const JellyfinException(
        '模拟服务端离线',
        kind: JellyfinErrorKind.network,
      );
    }
  }

  @override
  Future<void> reportPlaybackProgress({
    required JellyfinPlaybackSession session,
    required int positionTicks,
    required bool isPaused,
    bool isMuted = false,
    String eventName = 'TimeUpdate',
  }) async {
    reportingCalls.add('progress:${session.itemId}:$positionTicks:$eventName');
    if (failReporting) {
      throw const JellyfinException(
        '模拟服务端超时',
        kind: JellyfinErrorKind.timeout,
      );
    }
  }

  @override
  Future<void> reportPlaybackStopped({
    required JellyfinPlaybackSession session,
    required int positionTicks,
  }) async {
    reportingCalls.add('stopped:${session.itemId}:$positionTicks');
    if (failReporting) {
      throw const JellyfinException(
        '模拟服务端 500',
        kind: JellyfinErrorKind.serverError,
        statusCode: 500,
      );
    }
  }
}

Future<void> _drainWidgetTreeAndHive(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump();
  }
  await tester.runAsync(() => GStorage.flushSettings());
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory hiveRootDir;
  late PathProviderPlatform originalPaths;

  Future<void> clearSettings() async {
    final entries = GStorage.exportSettingEntries();
    for (final key in entries.keys) {
      await GStorage.deleteRawSettingByName(key);
    }
    await GStorage.flushSettings();
  }

  Future<void> seedConfiguredJellyfin({
    required String baseUrl,
    String username = 'demo',
    String userId = 'user-1',
    String accessToken = 'token-1',
  }) async {
    await GStorage.putSetting(SettingsKeys.jellyfinServerUrl, baseUrl);
    await GStorage.putSetting(
      SettingsKeys.jellyfinServerUrls,
      jsonEncode(<String>[baseUrl]),
    );
    await GStorage.putSetting(SettingsKeys.jellyfinActiveServerUrl, baseUrl);
    await GStorage.putSetting(SettingsKeys.jellyfinUsername, username);
    await GStorage.putSetting(SettingsKeys.jellyfinPassword, 'secret');
    await GStorage.putSetting(SettingsKeys.jellyfinUserId, userId);
    await GStorage.putSetting(SettingsKeys.jellyfinAccessToken, accessToken);
    await GStorage.putSetting(SettingsKeys.jellyfinServerName, 'MockJellyfin');
    await GStorage.putSetting(SettingsKeys.privateMode, false);
    await GStorage.putSetting(SettingsKeys.playResume, true);
  }

  setUpAll(() async {
    hiveRootDir = await Directory.systemTemp.createTemp('kazumi_jf_resume_');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPathProvider(hiveRootDir.path);
    Hive.init(p.join(hiveRootDir.path, 'hive'));
    await GStorage.init();
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    if (await hiveRootDir.exists()) {
      try {
        await hiveRootDir.delete(recursive: true);
      } catch (_) {}
    }
  });

  setUp(() async {
    await clearSettings();
  });

  group('Jellyfin 续播上报与 HTTP 契约', () {
    test('切集上报使用真实 episode id（而非 series id），且 Stopped 保留实际 PositionTicks', () async {
      final recorded = <_RecordedHttpRequest>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        final rawBody = await utf8.decoder.bind(request).join();
        Map<String, dynamic>? decodedBody;
        if (rawBody.trim().isNotEmpty) {
          final parsed = jsonDecode(rawBody);
          if (parsed is Map<String, dynamic>) {
            decodedBody = parsed;
          }
        }
        recorded.add(
          _RecordedHttpRequest(
            method: request.method,
            path: request.uri.path,
            queryParameters: request.uri.queryParameters,
            body: decodedBody,
          ),
        );
        if (request.uri.path.startsWith('/Sessions/Playing')) {
          request.response.statusCode = HttpStatus.noContent;
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });
      addTearDown(() => server.close(force: true));

      final baseUrl = 'http://127.0.0.1:${server.port}';
      await seedConfiguredJellyfin(baseUrl: baseUrl);

      final service = JellyfinService();
      final reporter = JellyfinPlaybackReporter(service);
      addTearDown(() {
        reporter.dispose();
        service.dispose();
      });

      const seriesId = 'series-A';
      const ep3Session = JellyfinPlaybackSession(
        itemId: 'ep-A-3',
        mediaSourceId: 'ms-A-3',
        playSessionId: 'ps-ep3',
        playMethod: 'DirectPlay',
        runTimeTicks: 1500 * jellyfinTicksPerSecond,
        isDirectPlay: true,
      );
      const ep5Session = JellyfinPlaybackSession(
        itemId: 'ep-A-5',
        mediaSourceId: 'ms-A-5',
        playSessionId: 'ps-ep5',
        playMethod: 'DirectPlay',
        runTimeTicks: 1500 * jellyfinTicksPerSecond,
        isDirectPlay: true,
      );

      await HttpOverrides.runWithHttpOverrides(() async {
        // 第 3 集播放到 5 分钟并切集停止
        reporter.startSession(ep3Session, position: Duration.zero);
        reporter.reportProgress(
          position: const Duration(minutes: 5),
          isPaused: false,
          eventName: 'TimeUpdate',
        );
        final revBeforeStop1 = reporter.progressRevision.value;
        reporter.stopSession(position: const Duration(minutes: 5));

        // 切换到第 5 集播放到 2 分钟后停止
        reporter.startSession(ep5Session, position: Duration.zero);
        reporter.reportProgress(
          position: const Duration(minutes: 2),
          isPaused: false,
          eventName: 'TimeUpdate',
        );
        reporter.stopSession(position: const Duration(minutes: 2));

        // 等待串行队列全部落盘
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (reporter.progressRevision.value < revBeforeStop1 + 2 &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }, _RealHttpOverrides());

      expect(recorded, hasLength(6));

      // 校验第 3 集：Start -> Progress(5m) -> Stopped(5m)，均携带 ep-A-3 而非 series-A
      expect(recorded[0].path, '/Sessions/Playing');
      expect(recorded[0].body?['ItemId'], 'ep-A-3');
      expect(recorded[0].body?['ItemId'], isNot(seriesId));

      expect(recorded[1].path, '/Sessions/Playing/Progress');
      expect(recorded[1].body?['ItemId'], 'ep-A-3');
      expect(
        recorded[1].body?['PositionTicks'],
        5 * 60 * jellyfinTicksPerSecond,
      );

      expect(recorded[2].path, '/Sessions/Playing/Stopped');
      expect(recorded[2].body?['ItemId'], 'ep-A-3');
      expect(
        recorded[2].body?['PositionTicks'],
        5 * 60 * jellyfinTicksPerSecond,
      );

      // 校验切到第 5 集：Start -> Progress(2m) -> Stopped(2m)，全部切换为 ep-A-5
      expect(recorded[3].path, '/Sessions/Playing');
      expect(recorded[3].body?['ItemId'], 'ep-A-5');
      expect(recorded[3].body?['ItemId'], isNot(seriesId));

      expect(recorded[4].path, '/Sessions/Playing/Progress');
      expect(recorded[4].body?['ItemId'], 'ep-A-5');
      expect(
        recorded[4].body?['PositionTicks'],
        2 * 60 * jellyfinTicksPerSecond,
      );

      expect(recorded[5].path, '/Sessions/Playing/Stopped');
      expect(recorded[5].body?['ItemId'], 'ep-A-5');
      expect(
        recorded[5].body?['PositionTicks'],
        2 * 60 * jellyfinTicksPerSecond,
      );
    });

    test('位置 0 重播可覆盖旧断点：显式 seek 到 0 不会回退到旧 historyOffset，并发送 PositionTicks=0', () async {
      final recorded = <_RecordedHttpRequest>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        final rawBody = await utf8.decoder.bind(request).join();
        final decodedBody = rawBody.trim().isNotEmpty
            ? jsonDecode(rawBody) as Map<String, dynamic>
            : null;
        recorded.add(
          _RecordedHttpRequest(
            method: request.method,
            path: request.uri.path,
            queryParameters: request.uri.queryParameters,
            body: decodedBody,
          ),
        );
        request.response.statusCode = HttpStatus.noContent;
        await request.response.close();
      });
      addTearDown(() => server.close(force: true));

      final baseUrl = 'http://127.0.0.1:${server.port}';
      await seedConfiguredJellyfin(baseUrl: baseUrl);

      final service = JellyfinService();
      final reporter = JellyfinPlaybackReporter(service);
      final historyController = HistoryController(HistoryRepository());
      final downloadRepo = DownloadRepository();
      final downloadMgr = DownloadManager();
      final videoController = VideoPageController(
        historyController,
        downloadRepo,
        downloadMgr,
        service,
        reporter,
      );
      addTearDown(() {
        videoController.dispose();
        reporter.dispose();
        service.dispose();
      });

      videoController.applyPlaybackArgs(
        const JellyfinVideoPlaybackArgs(
          seriesTitle: '剧集 A',
          seriesId: 'series-A',
          episodes: <JellyfinPlayableItem>[
            JellyfinPlayableItem(
              itemId: 'ep-A-5',
              title: '第 5 集',
              seriesId: 'series-A',
              resumePositionTicks: 300 * jellyfinTicksPerSecond,
            ),
          ],
          initialEpisodeIndex: 0,
        ),
      );
      // 模拟起播时从服务端拿到 300s 旧断点
      videoController.historyOffset = 300;

      // 场景 A：刚点开尚未起播落地（位置仍为 0 且未发生任何交互）就退出 -> 保底返回 300s 防止误清断点
      expect(
        videoController.resolveJellyfinStopPosition(Duration.zero),
        const Duration(seconds: 300),
      );

      // 场景 B：用户手动拖回 0:00（显式从头播）-> 必须返回 Duration.zero 覆盖旧断点
      videoController.markJellyfinExplicitSeek(targetPosition: Duration.zero);
      expect(
        videoController.resolveJellyfinStopPosition(Duration.zero),
        Duration.zero,
      );

      // 校验通过 HTTP 上报 Stopped 时 PositionTicks 确实为 0
      const session = JellyfinPlaybackSession(
        itemId: 'ep-A-5',
        mediaSourceId: 'ms-A-5',
        playSessionId: 'ps-zero',
        playMethod: 'DirectPlay',
        isDirectPlay: true,
      );
      await HttpOverrides.runWithHttpOverrides(() async {
        reporter.startSession(session, position: const Duration(seconds: 300));
        reporter.reportProgress(
          position: Duration.zero,
          isPaused: false,
          eventName: 'TimeUpdate',
        );
        final rev = reporter.progressRevision.value;
        reporter.stopSession(position: Duration.zero);
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (reporter.progressRevision.value <= rev &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }, _RealHttpOverrides());

      final stopReq = recorded.lastWhere(
        (r) => r.path == '/Sessions/Playing/Stopped',
      );
      expect(stopReq.body?['ItemId'], 'ep-A-5');
      expect(stopReq.body?['PositionTicks'], 0);
    });

    test('上报失败被吞掉且不影响后续播放与队列推进', () async {
      await seedConfiguredJellyfin(baseUrl: 'http://192.168.1.10:8096');
      final service = _FakeJellyfinService(
        groupsProvider: () => const <JellyfinLibraryGroup>[],
        resumeProvider: () => const <JellyfinMediaItem>[],
        failReporting: true,
      );
      final reporter = JellyfinPlaybackReporter(service);
      addTearDown(() {
        reporter.dispose();
        service.dispose();
      });

      const session = JellyfinPlaybackSession(
        itemId: 'ep-fail-1',
        mediaSourceId: 'ms-1',
        playSessionId: 'ps-fail',
        playMethod: 'DirectPlay',
        isDirectPlay: true,
      );

      // 所有方法均不抛未捕获异常
      expect(
        () => reporter.startSession(session, position: Duration.zero),
        returnsNormally,
      );
      expect(
        () => reporter.reportProgress(
          position: const Duration(seconds: 90),
          isPaused: false,
        ),
        returnsNormally,
      );
      final revBefore = reporter.progressRevision.value;
      expect(
        () => reporter.stopSession(position: const Duration(seconds: 90)),
        returnsNormally,
      );

      // 即使网络失败，progressRevision 仍正常递进，队列保持健康
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (reporter.progressRevision.value <= revBefore &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(reporter.progressRevision.value, revBefore + 1);
      expect(service.reportingCalls, <String>[
        'start:ep-fail-1:0',
        'progress:ep-fail-1:${90 * jellyfinTicksPerSecond}:TimeUpdate',
        'stopped:ep-fail-1:${90 * jellyfinTicksPerSecond}',
      ]);
    });

    test('fetchResumeItems 请求 /Users/{userId}/Items/Resume 并按剧集聚合保留最近观看集与多剧集顺序', () async {
      _RecordedHttpRequest? resumeReq;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        if (request.uri.path == '/Users/user-1/Items/Resume') {
          resumeReq = _RecordedHttpRequest(
            method: request.method,
            path: request.uri.path,
            queryParameters: request.uri.queryParameters,
          );
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, dynamic>{
                'Items': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'Id': 'ep-A-5',
                    'Name': '第五集标题',
                    'Type': 'Episode',
                    'SeriesId': 'series-A',
                    'SeriesName': '剧集 A',
                    'ParentIndexNumber': 1,
                    'IndexNumber': 5,
                    'SeriesPrimaryImageTag': 'series-tag-a',
                    'RunTimeTicks': 1500 * jellyfinTicksPerSecond,
                    'UserData': <String, dynamic>{
                      'PlaybackPositionTicks': 120 * jellyfinTicksPerSecond,
                      'Played': false,
                      'LastPlayedDate': '2026-12-08T08:00:00.000Z',
                    },
                  },
                  <String, dynamic>{
                    'Id': 'ep-B-1',
                    'Name': '另一部剧集第一集',
                    'Type': 'Episode',
                    'SeriesId': 'series-B',
                    'SeriesName': '剧集 B',
                    'ParentIndexNumber': 1,
                    'IndexNumber': 1,
                    'RunTimeTicks': 2400 * jellyfinTicksPerSecond,
                    'UserData': <String, dynamic>{
                      'PlaybackPositionTicks': 600 * jellyfinTicksPerSecond,
                      'Played': false,
                      'LastPlayedDate': '2026-12-08T07:00:00.000Z',
                    },
                  },
                  <String, dynamic>{
                    'Id': 'ep-A-3',
                    'Name': '第三集标题',
                    'Type': 'Episode',
                    'SeriesId': 'series-A',
                    'SeriesName': '剧集 A',
                    'ParentIndexNumber': 1,
                    'IndexNumber': 3,
                    'RunTimeTicks': 1500 * jellyfinTicksPerSecond,
                    'UserData': <String, dynamic>{
                      'PlaybackPositionTicks': 300 * jellyfinTicksPerSecond,
                      'Played': false,
                      'LastPlayedDate': '2026-12-07T12:00:00.000Z',
                    },
                  },
                ],
              }),
            );
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });
      addTearDown(() => server.close(force: true));

      final baseUrl = 'http://127.0.0.1:${server.port}';
      await seedConfiguredJellyfin(baseUrl: baseUrl);

      final service = JellyfinService();
      addTearDown(service.dispose);

      final items = await HttpOverrides.runWithHttpOverrides(
        () => service.fetchResumeItems(limit: 20),
        _RealHttpOverrides(),
      );

      expect(resumeReq, isNotNull);
      expect(resumeReq!.path, '/Users/user-1/Items/Resume');
      expect(resumeReq!.queryParameters['MediaTypes'], 'Video');
      expect(resumeReq!.queryParameters['Recursive'], 'true');

      // 同剧集 ep-A-5 与 ep-A-3 聚合为最近观看的 ep-A-5，同时保留剧集 B 并按最近观看时间倒序
      expect(items.map((e) => e.id).toList(), <String>[
        'ep-A-5',
        'ep-B-1',
      ]);
      expect(items.first.playbackPositionTicks, 120 * jellyfinTicksPerSecond);
      expect(
        items.first.lastPlayedDate,
        DateTime.utc(2026, 12, 8, 8, 0, 0),
      );
      expect(items.first.seriesPrimaryImageTag, 'series-tag-a');
    });
  });

  group('继续观看按剧集聚合（aggregateJellyfinResumeItems）', () {
    test('三条同剧不同集聚合为 1 条，且保留最近观看那一集的原始引用与断点', () {
      final ep9 = JellyfinMediaItem(
        id: 'ep-sbr-9',
        name: '骇人恶兽 其一',
        type: 'Episode',
        seriesId: 'series-sbr',
        seriesName: '飙马野郎',
        seasonNumber: 1,
        episodeNumber: 9,
        primaryImageTag: 'ep-tag-9',
        seriesPrimaryImageTag: 'series-tag-sbr',
        runTimeTicks: 1500 * jellyfinTicksPerSecond,
        playbackPositionTicks: 1320 * jellyfinTicksPerSecond,
        lastPlayedDate: DateTime.utc(2026, 12, 8, 10, 0),
      );
      final ep11 = JellyfinMediaItem(
        id: 'ep-sbr-11',
        name: '骇人恶兽 其三',
        type: 'Episode',
        seriesId: 'series-sbr',
        seriesName: '飙马野郎',
        seasonNumber: 1,
        episodeNumber: 11,
        primaryImageTag: 'ep-tag-11',
        seriesPrimaryImageTag: 'series-tag-sbr',
        runTimeTicks: 1500 * jellyfinTicksPerSecond,
        playbackPositionTicks: 1294 * jellyfinTicksPerSecond,
        lastPlayedDate: DateTime.utc(2026, 12, 9, 21, 30),
      );
      final ep10 = JellyfinMediaItem(
        id: 'ep-sbr-10',
        name: '骇人恶兽 其二',
        type: 'Episode',
        seriesId: 'series-sbr',
        seriesName: '飙马野郎',
        seasonNumber: 1,
        episodeNumber: 10,
        primaryImageTag: 'ep-tag-10',
        seriesPrimaryImageTag: 'series-tag-sbr',
        runTimeTicks: 1500 * jellyfinTicksPerSecond,
        playbackPositionTicks: 800 * jellyfinTicksPerSecond,
        lastPlayedDate: DateTime.utc(2026, 12, 9, 12, 0),
      );

      final result = aggregateJellyfinResumeItems(<JellyfinMediaItem>[
        ep9,
        ep11,
        ep10,
      ]);

      expect(result, hasLength(1));
      expect(identical(result.first, ep11), isTrue);
      expect(result.first.id, 'ep-sbr-11');
      expect(result.first.playbackPositionTicks, 1294 * jellyfinTicksPerSecond);
      expect(result.first.seriesId, 'series-sbr');
      expect(result.first.seriesPrimaryImageTag, 'series-tag-sbr');
    });

    test('两部剧各两条聚合后为 2 条，并按最近观看时间倒序排列', () {
      final items = <JellyfinMediaItem>[
        JellyfinMediaItem(
          id: 'ep-A-1',
          name: '第 1 集',
          type: 'Episode',
          seriesId: 'series-A',
          seriesName: '剧集 A',
          seasonNumber: 1,
          episodeNumber: 1,
          playbackPositionTicks: 100 * jellyfinTicksPerSecond,
          lastPlayedDate: DateTime.utc(2026, 12, 6, 8, 0),
        ),
        JellyfinMediaItem(
          id: 'ep-B-2',
          name: '第 2 集',
          type: 'Episode',
          seriesId: 'series-B',
          seriesName: '剧集 B',
          seasonNumber: 1,
          episodeNumber: 2,
          playbackPositionTicks: 240 * jellyfinTicksPerSecond,
          lastPlayedDate: DateTime.utc(2026, 12, 9, 15, 0),
        ),
        JellyfinMediaItem(
          id: 'ep-A-4',
          name: '第 4 集',
          type: 'Episode',
          seriesId: 'series-A',
          seriesName: '剧集 A',
          seasonNumber: 1,
          episodeNumber: 4,
          playbackPositionTicks: 420 * jellyfinTicksPerSecond,
          lastPlayedDate: DateTime.utc(2026, 12, 8, 20, 0),
        ),
        JellyfinMediaItem(
          id: 'ep-B-1',
          name: '第 1 集',
          type: 'Episode',
          seriesId: 'series-B',
          seriesName: '剧集 B',
          seasonNumber: 1,
          episodeNumber: 1,
          playbackPositionTicks: 600 * jellyfinTicksPerSecond,
          lastPlayedDate: DateTime.utc(2026, 12, 7, 10, 0),
        ),
      ];

      final result = aggregateJellyfinResumeItems(items);

      expect(result, hasLength(2));
      expect(result.map((e) => e.id).toList(), <String>['ep-B-2', 'ep-A-4']);
    });

    test('电影（无 SeriesId 或空串）多条各自独立，不被误合并', () {
      final movie1 = JellyfinMediaItem(
        id: 'movie-1',
        name: '千与千寻',
        type: 'Movie',
        seriesId: null,
        playbackPositionTicks: 1800 * jellyfinTicksPerSecond,
        lastPlayedDate: DateTime.utc(2026, 12, 8, 20, 0),
      );
      final movie2 = JellyfinMediaItem(
        id: 'movie-2',
        name: '红猪',
        type: 'Movie',
        seriesId: '   ',
        playbackPositionTicks: 900 * jellyfinTicksPerSecond,
        lastPlayedDate: DateTime.utc(2026, 12, 9, 22, 0),
      );
      final movie3 = JellyfinMediaItem(
        id: 'movie-3',
        name: '幽灵公主',
        type: 'Movie',
        playbackPositionTicks: 1200 * jellyfinTicksPerSecond,
        lastPlayedDate: DateTime.utc(2026, 12, 7, 18, 0),
      );

      final result = aggregateJellyfinResumeItems(<JellyfinMediaItem>[
        movie1,
        movie2,
        movie3,
      ]);

      expect(result, hasLength(3));
      expect(
        result.map((e) => e.id).toList(),
        <String>['movie-2', 'movie-1', 'movie-3'],
      );
    });

    test('LastPlayedDate 缺失时退化为 PlaybackPositionTicks > 0 中排序最靠后的条目', () {
      const ep1 = JellyfinMediaItem(
        id: 'ep-1',
        name: '第 1 集',
        type: 'Episode',
        seriesId: 'series-nodate',
        seriesName: '无时间剧集',
        playbackPositionTicks: 300 * jellyfinTicksPerSecond,
      );
      const ep2 = JellyfinMediaItem(
        id: 'ep-2',
        name: '第 2 集',
        type: 'Episode',
        seriesId: 'series-nodate',
        seriesName: '无时间剧集',
        playbackPositionTicks: 120 * jellyfinTicksPerSecond,
      );
      const ep3 = JellyfinMediaItem(
        id: 'ep-3',
        name: '第 3 集',
        type: 'Episode',
        seriesId: 'series-nodate',
        seriesName: '无时间剧集',
        playbackPositionTicks: 0,
      );

      final result = aggregateJellyfinResumeItems(const <JellyfinMediaItem>[
        ep1,
        ep2,
        ep3,
      ]);

      expect(result, hasLength(1));
      expect(result.first.id, 'ep-2');
    });

    test('同一集重复出现与长时间未看的老剧均正确处理', () {
      final dupOld = JellyfinMediaItem(
        id: 'ep-A-5',
        name: '第 5 集',
        type: 'Episode',
        seriesId: 'series-A',
        seriesName: '剧集 A',
        playbackPositionTicks: 100 * jellyfinTicksPerSecond,
        lastPlayedDate: DateTime.utc(2026, 12, 10, 9, 0),
      );
      final dupNew = JellyfinMediaItem(
        id: 'ep-A-5',
        name: '第 5 集',
        type: 'Episode',
        seriesId: 'series-A',
        seriesName: '剧集 A',
        playbackPositionTicks: 420 * jellyfinTicksPerSecond,
        lastPlayedDate: DateTime.utc(2026, 12, 10, 9, 0),
      );
      final longAgoEp1 = JellyfinMediaItem(
        id: 'ep-old-1',
        name: '第 1 集',
        type: 'Episode',
        seriesId: 'series-old',
        seriesName: '两年前的老剧',
        playbackPositionTicks: 200 * jellyfinTicksPerSecond,
        lastPlayedDate: DateTime.utc(2024, 1, 15, 20, 0),
      );
      final longAgoEp2 = JellyfinMediaItem(
        id: 'ep-old-2',
        name: '第 2 集',
        type: 'Episode',
        seriesId: 'series-old',
        seriesName: '两年前的老剧',
        playbackPositionTicks: 500 * jellyfinTicksPerSecond,
        lastPlayedDate: DateTime.utc(2024, 1, 16, 20, 0),
      );
      final dupMovieA = JellyfinMediaItem(
        id: 'movie-dup',
        name: '重复电影',
        type: 'Movie',
        playbackPositionTicks: 300 * jellyfinTicksPerSecond,
        lastPlayedDate: DateTime.utc(2026, 12, 9, 8, 0),
      );
      final dupMovieB = JellyfinMediaItem(
        id: 'movie-dup',
        name: '重复电影',
        type: 'Movie',
        playbackPositionTicks: 600 * jellyfinTicksPerSecond,
        lastPlayedDate: DateTime.utc(2026, 12, 9, 9, 0),
      );

      final result = aggregateJellyfinResumeItems(<JellyfinMediaItem>[
        longAgoEp1,
        dupOld,
        dupMovieA,
        dupNew,
        longAgoEp2,
        dupMovieB,
      ]);

      expect(result, hasLength(3));
      expect(
        result.map((e) => e.id).toList(),
        <String>['ep-A-5', 'movie-dup', 'ep-old-2'],
      );
      expect(result[0].playbackPositionTicks, 420 * jellyfinTicksPerSecond);
      expect(result[1].playbackPositionTicks, 600 * jellyfinTicksPerSecond);
      expect(result[2].lastPlayedDate, DateTime.utc(2024, 1, 16, 20, 0));
    });

    test('空列表与单条列表行为不变', () {
      expect(
        aggregateJellyfinResumeItems(const <JellyfinMediaItem>[]),
        isEmpty,
      );

      const single = JellyfinMediaItem(
        id: 'ep-only',
        name: '唯一集',
        type: 'Episode',
        seriesId: 'series-only',
        seriesName: '单剧集',
        playbackPositionTicks: 60 * jellyfinTicksPerSecond,
      );
      final singleResult = aggregateJellyfinResumeItems(
        const <JellyfinMediaItem>[single],
      );
      expect(singleResult, hasLength(1));
      expect(identical(singleResult.first, single), isTrue);
    });

    test('buildResumeCardImageUrl 剧集分集优先使用剧集海报而非单集缩略图', () async {
      await seedConfiguredJellyfin(baseUrl: 'http://192.168.1.10:8096');
      final service = JellyfinService();
      addTearDown(service.dispose);

      const episode = JellyfinMediaItem(
        id: 'ep-sbr-11',
        name: '骇人恶兽 其三',
        type: 'Episode',
        seriesId: 'series-sbr',
        seriesName: '飙马野郎',
        primaryImageTag: 'ep-thumb-tag',
        seriesPrimaryImageTag: 'series-poster-tag',
      );
      const movie = JellyfinMediaItem(
        id: 'movie-1',
        name: '千与千寻',
        type: 'Movie',
        primaryImageTag: 'movie-poster-tag',
      );

      final epCardUrl = service.buildResumeCardImageUrl(episode);
      expect(epCardUrl, contains('/Items/series-sbr/Images/Primary'));
      expect(epCardUrl, contains('tag=series-poster-tag'));
      expect(epCardUrl, isNot(contains('/Items/ep-sbr-11/')));

      final movieCardUrl = service.buildResumeCardImageUrl(movie);
      expect(movieCardUrl, contains('/Items/movie-1/Images/Primary'));
      expect(movieCardUrl, contains('tag=movie-poster-tag'));
    });

    test('buildJellyfinResumePlaybackArgs 点击聚合代表集时传递最近一集的 episode id 与断点', () async {
      await seedConfiguredJellyfin(baseUrl: 'http://192.168.1.10:8096');

      final ep9 = JellyfinMediaItem(
        id: 'ep-sbr-9',
        name: '骇人恶兽 其一',
        type: 'Episode',
        seriesId: 'series-sbr',
        seriesName: '飙马野郎',
        seasonNumber: 1,
        episodeNumber: 9,
        playbackPositionTicks: 1320 * jellyfinTicksPerSecond,
        lastPlayedDate: DateTime.utc(2026, 12, 8, 10, 0),
      );
      final ep11 = JellyfinMediaItem(
        id: 'ep-sbr-11',
        name: '骇人恶兽 其三',
        type: 'Episode',
        seriesId: 'series-sbr',
        seriesName: '飙马野郎',
        seasonNumber: 1,
        episodeNumber: 11,
        seriesPrimaryImageTag: 'series-poster-tag',
        runTimeTicks: 1500 * jellyfinTicksPerSecond,
        playbackPositionTicks: 1294 * jellyfinTicksPerSecond,
        lastPlayedDate: DateTime.utc(2026, 12, 9, 21, 30),
      );

      final aggregated = aggregateJellyfinResumeItems(<JellyfinMediaItem>[
        ep9,
        ep11,
      ]);
      expect(aggregated, hasLength(1));

      // 场景 1：完整分集拉取成功，定位到最近一集并保留其断点（即便分集列表断点为 0 也回填）
      final serviceWithEpisodes = _FakeJellyfinService(
        groupsProvider: () => const <JellyfinLibraryGroup>[],
        resumeProvider: () => aggregated,
        episodesProvider: (_) => <JellyfinMediaItem>[
          ep9,
          ep11.copyWith(playbackPositionTicks: 0),
        ],
      );
      addTearDown(serviceWithEpisodes.dispose);

      final args = await buildJellyfinResumePlaybackArgs(
        jellyfinService: serviceWithEpisodes,
        item: aggregated.first,
      );
      expect(args.seriesTitle, '飙马野郎');
      expect(args.seriesId, 'series-sbr');
      expect(args.initialEpisodeIndex, 1);
      expect(args.episodes[args.initialEpisodeIndex].itemId, 'ep-sbr-11');
      expect(
        args.episodes[args.initialEpisodeIndex].resumePositionTicks,
        1294 * jellyfinTicksPerSecond,
      );

      // 场景 2：分集拉取为空时安全回退单集播放，仍携带真实 episode id 与断点
      final serviceFallback = _FakeJellyfinService(
        groupsProvider: () => const <JellyfinLibraryGroup>[],
        resumeProvider: () => aggregated,
        episodesProvider: (_) => const <JellyfinMediaItem>[],
      );
      addTearDown(serviceFallback.dispose);

      final fallbackArgs = await buildJellyfinResumePlaybackArgs(
        jellyfinService: serviceFallback,
        item: aggregated.first,
      );
      expect(fallbackArgs.episodes, hasLength(1));
      expect(fallbackArgs.initialEpisodeIndex, 0);
      expect(fallbackArgs.episodes.first.itemId, 'ep-sbr-11');
      expect(
        fallbackArgs.episodes.first.resumePositionTicks,
        1294 * jellyfinTicksPerSecond,
      );
    });
  });

  group('选集目标与缓存快照', () {
    test('pickJellyfinSeriesTargetEpisode 永远跟随最近观看的分集而非列表里最早的旧断点', () {
      final episodes = <JellyfinMediaItem>[
        JellyfinMediaItem(
          id: 'ep-1',
          name: '第 1 集',
          type: 'Episode',
          seriesId: 'series-A',
          seasonNumber: 1,
          episodeNumber: 1,
          played: true,
          lastPlayedDate: DateTime.utc(2026, 12, 5, 10),
        ),
        JellyfinMediaItem(
          id: 'ep-3',
          name: '第 3 集',
          type: 'Episode',
          seriesId: 'series-A',
          seasonNumber: 1,
          episodeNumber: 3,
          playbackPositionTicks: 300 * jellyfinTicksPerSecond,
          runTimeTicks: 1500 * jellyfinTicksPerSecond,
          played: false,
          lastPlayedDate: DateTime.utc(2026, 12, 7, 14),
        ),
        JellyfinMediaItem(
          id: 'ep-5',
          name: '第 5 集',
          type: 'Episode',
          seriesId: 'series-A',
          seasonNumber: 1,
          episodeNumber: 5,
          playbackPositionTicks: 120 * jellyfinTicksPerSecond,
          runTimeTicks: 1500 * jellyfinTicksPerSecond,
          played: false,
          lastPlayedDate: DateTime.utc(2026, 12, 8, 7),
        ),
        const JellyfinMediaItem(
          id: 'ep-6',
          name: '第 6 集',
          type: 'Episode',
          seriesId: 'series-A',
          seasonNumber: 1,
          episodeNumber: 6,
          played: false,
        ),
      ];

      // 即使不传 resumeItems，仅靠 UserData.LastPlayedDate 也必须选中 ep-5
      final pickedByDate = pickJellyfinSeriesTargetEpisode(episodes);
      expect(pickedByDate?.id, 'ep-5');

      // 若 ep-5 看完（played=true 且时间更新），则自动推进到下一集 ep-6
      final episodesAfterFinish = <JellyfinMediaItem>[
        episodes[0],
        episodes[1],
        episodes[2].copyWith(
          playbackPositionTicks: 0,
          played: true,
          lastPlayedDate: DateTime.utc(2026, 12, 8, 9),
        ),
        episodes[3],
      ];
      final pickedAfterFinish = pickJellyfinSeriesTargetEpisode(
        episodesAfterFinish,
      );
      expect(pickedAfterFinish?.id, 'ep-6');
    });

    test('JellyfinLibraryCacheSnapshot 序列化保留 resumeItems 并兼容无 resumeItems 旧缓存', () {
      const config = JellyfinConfig(
        serverUrls: <String>['http://192.168.1.10:8096'],
        username: 'demo',
        userId: 'user-1',
      );
      final now = DateTime.utc(2026, 12, 8, 8);
      final snapshot = JellyfinLibraryCacheSnapshot(
        scope: JellyfinLibraryCacheSnapshot.buildScope(config),
        savedAtMs: now.millisecondsSinceEpoch,
        groups: const <JellyfinLibraryGroup>[
          JellyfinLibraryGroup(
            view: JellyfinLibraryView(id: 'v1', name: '剧集'),
            items: <JellyfinMediaItem>[
              JellyfinMediaItem(id: 'series-A', name: '剧集 A', type: 'Series'),
            ],
          ),
        ],
        resumeItems: <JellyfinMediaItem>[
          JellyfinMediaItem(
            id: 'ep-A-5',
            name: '第 5 集',
            type: 'Episode',
            seriesId: 'series-A',
            seriesName: '剧集 A',
            seasonNumber: 1,
            episodeNumber: 5,
            seriesPrimaryImageTag: 'stag',
            runTimeTicks: 1500 * jellyfinTicksPerSecond,
            playbackPositionTicks: 120 * jellyfinTicksPerSecond,
            lastPlayedDate: DateTime.utc(2026, 12, 8, 7, 50),
          ),
        ],
      );

      final decoded = JellyfinLibraryCacheSnapshot.tryDecode(
        snapshot.encode(),
        expectedScope: JellyfinLibraryCacheSnapshot.buildScope(config),
        now: now,
      );
      expect(decoded, isNotNull);
      expect(decoded!.resumeItems, hasLength(1));
      expect(decoded.resumeItems.first.id, 'ep-A-5');
      expect(decoded.resumeItems.first.seriesId, 'series-A');
      expect(decoded.resumeItems.first.seasonNumber, 1);
      expect(decoded.resumeItems.first.episodeNumber, 5);
      expect(decoded.resumeItems.first.seriesPrimaryImageTag, 'stag');
      expect(
        decoded.resumeItems.first.lastPlayedDate,
        DateTime.utc(2026, 12, 8, 7, 50),
      );
    });
  });

  group('UI 集成：Resume 刷新与多剧集继续观看', () {
    testWidgets('LibraryJellyfinView 刷新 Resume 后「继续观看」指向最新剧集并保留多剧集场景', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(900, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.runAsync(
        () => seedConfiguredJellyfin(baseUrl: 'http://192.168.1.10:8096'),
      );

      var resumeList = <JellyfinMediaItem>[
        JellyfinMediaItem(
          id: 'ep-A-3',
          name: '第三集',
          type: 'Episode',
          seriesId: 'series-A',
          seriesName: '剧集 A',
          seasonNumber: 1,
          episodeNumber: 3,
          runTimeTicks: 1500 * jellyfinTicksPerSecond,
          playbackPositionTicks: 300 * jellyfinTicksPerSecond,
          lastPlayedDate: DateTime.utc(2026, 12, 8, 7, 0),
        ),
      ];

      final service = _FakeJellyfinService(
        groupsProvider: () => const <JellyfinLibraryGroup>[
          JellyfinLibraryGroup(
            view: JellyfinLibraryView(
              id: 'v1',
              name: '剧集',
              collectionType: 'tvshows',
            ),
            items: <JellyfinMediaItem>[
              JellyfinMediaItem(id: 'series-A', name: '剧集 A', type: 'Series'),
              JellyfinMediaItem(id: 'series-B', name: '剧集 B', type: 'Series'),
            ],
          ),
        ],
        resumeProvider: () => resumeList,
      );
      final reporter = JellyfinPlaybackReporter(service);
      final tabState = MediaLibraryTabState();
      addTearDown(() {
        service.dispose();
        reporter.dispose();
        tabState.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LibraryJellyfinView(
              jellyfinService: service,
              playbackReporter: reporter,
              tabState: tabState,
              isActive: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 首次拉取：继续观看展示 S01E03 与 05:00
      expect(find.text('继续观看'), findsOneWidget);
      expect(find.text('S01E03'), findsOneWidget);
      expect(find.textContaining('看到 05:00'), findsOneWidget);

      // 模拟用户观看剧集 A 第 5 集到 2 分钟 + 剧集 B 第 1 集到 10 分钟后服务端 Resume 更新
      resumeList = <JellyfinMediaItem>[
        JellyfinMediaItem(
          id: 'ep-A-5',
          name: '第五集',
          type: 'Episode',
          seriesId: 'series-A',
          seriesName: '剧集 A',
          seasonNumber: 1,
          episodeNumber: 5,
          runTimeTicks: 1500 * jellyfinTicksPerSecond,
          playbackPositionTicks: 120 * jellyfinTicksPerSecond,
          lastPlayedDate: DateTime.utc(2026, 12, 8, 8, 0),
        ),
        JellyfinMediaItem(
          id: 'ep-B-1',
          name: '初章',
          type: 'Episode',
          seriesId: 'series-B',
          seriesName: '剧集 B',
          seasonNumber: 1,
          episodeNumber: 1,
          runTimeTicks: 2400 * jellyfinTicksPerSecond,
          playbackPositionTicks: 600 * jellyfinTicksPerSecond,
          lastPlayedDate: DateTime.utc(2026, 12, 8, 7, 30),
        ),
      ];

      reporter.progressRevision.value++;
      await tester.pumpAndSettle();

      // 刷新后「继续观看」指向最新 S01E05（02:00），且同时保留剧集 B 的 S01E01（10:00）
      expect(find.text('S01E05'), findsOneWidget);
      expect(find.textContaining('看到 02:00'), findsOneWidget);
      expect(find.text('S01E01'), findsOneWidget);
      expect(find.textContaining('看到 10:00'), findsOneWidget);

      await _drainWidgetTreeAndHive(tester);
    });

    testWidgets('JellyfinContinueWatchingSection 同剧多集仅显示 1 张剧集海报卡，计数更新且点击传出最近一集', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(900, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.runAsync(
        () => seedConfiguredJellyfin(baseUrl: 'http://192.168.1.10:8096'),
      );

      final service = _FakeJellyfinService(
        groupsProvider: () => const <JellyfinLibraryGroup>[],
        resumeProvider: () => const <JellyfinMediaItem>[],
      );
      addTearDown(service.dispose);

      final ep9 = JellyfinMediaItem(
        id: 'ep-sbr-9',
        name: '骇人恶兽 其一',
        type: 'Episode',
        seriesId: 'series-sbr',
        seriesName: '飙马野郎',
        seasonNumber: 1,
        episodeNumber: 9,
        primaryImageTag: 'ep-thumb-9',
        seriesPrimaryImageTag: 'series-poster-sbr',
        runTimeTicks: 1500 * jellyfinTicksPerSecond,
        playbackPositionTicks: 1320 * jellyfinTicksPerSecond,
        lastPlayedDate: DateTime.utc(2026, 12, 8, 22, 0),
      );
      final ep11 = JellyfinMediaItem(
        id: 'ep-sbr-11',
        name: '骇人恶兽 其三',
        type: 'Episode',
        seriesId: 'series-sbr',
        seriesName: '飙马野郎',
        seasonNumber: 1,
        episodeNumber: 11,
        primaryImageTag: 'ep-thumb-11',
        seriesPrimaryImageTag: 'series-poster-sbr',
        runTimeTicks: 1500 * jellyfinTicksPerSecond,
        playbackPositionTicks: (21 * 60 + 34) * jellyfinTicksPerSecond,
        lastPlayedDate: DateTime.utc(2026, 12, 9, 21, 34),
      );
      final movie = JellyfinMediaItem(
        id: 'movie-1',
        name: '千与千寻',
        type: 'Movie',
        primaryImageTag: 'movie-poster-1',
        runTimeTicks: 7500 * jellyfinTicksPerSecond,
        playbackPositionTicks: 45 * 60 * jellyfinTicksPerSecond,
        lastPlayedDate: DateTime.utc(2026, 12, 9, 10, 0),
      );

      JellyfinMediaItem? tapped;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: JellyfinContinueWatchingSection(
              items: <JellyfinMediaItem>[ep9, ep11, movie],
              jellyfinService: service,
              authHeaders: const <String, String>{},
              horizontalInset: 12,
              isCompact: true,
              onTapItem: (item) => tapped = item,
            ),
          ),
        ),
      );
      await tester.pump();

      // 3 条原始条目（同剧 2 集 + 1 电影）聚合后显示「2 项」
      expect(find.text('继续观看'), findsOneWidget);
      expect(find.text('2 项'), findsOneWidget);
      expect(find.text('飙马野郎'), findsOneWidget);
      expect(find.text('S01E11 骇人恶兽 其三 · 看到 21:34'), findsOneWidget);
      expect(find.textContaining('S01E09'), findsNothing);
      expect(find.text('千与千寻'), findsOneWidget);

      // 校验封面 URL 使用剧集海报（series-sbr）而非单集缩略图（ep-sbr-11）
      final posters = tester
          .widgetList<JellyfinPosterImage>(find.byType(JellyfinPosterImage))
          .toList();
      expect(posters, hasLength(2));
      expect(posters.first.imageUrl, contains('/Items/series-sbr/Images/Primary'));
      expect(posters.first.imageUrl, contains('tag=series-poster-sbr'));
      expect(posters.last.imageUrl, contains('/Items/movie-1/Images/Primary'));

      // 点击聚合后的剧集卡片，必须传出最近观看的那一集（ep-sbr-11）及其断点
      await tester.tap(find.text('飙马野郎'));
      await tester.pump();
      expect(tapped, isNotNull);
      expect(tapped!.id, 'ep-sbr-11');
      expect(
        tapped!.playbackPositionTicks,
        (21 * 60 + 34) * jellyfinTicksPerSecond,
      );

      await _drainWidgetTreeAndHive(tester);
      // 触发 CachedNetworkImage 内部 CacheStore 10s 清理定时器，避免 FakeAsync 残留计时器。
      await tester.pump(const Duration(seconds: 11));
    });

    testWidgets('LibraryJellyfinView 聚合多集继续观看时不影响媒体库原有电影/剧集分组与计数', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(900, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.runAsync(
        () => seedConfiguredJellyfin(baseUrl: 'http://192.168.1.10:8096'),
      );

      final service = _FakeJellyfinService(
        groupsProvider: () => const <JellyfinLibraryGroup>[
          JellyfinLibraryGroup(
            view: JellyfinLibraryView(
              id: 'v-tv',
              name: '追番剧集',
              collectionType: 'tvshows',
            ),
            items: <JellyfinMediaItem>[
              JellyfinMediaItem(id: 'series-sbr', name: '飙马野郎', type: 'Series'),
              JellyfinMediaItem(id: 'series-b', name: '剧集 B', type: 'Series'),
            ],
          ),
          JellyfinLibraryGroup(
            view: JellyfinLibraryView(
              id: 'v-mv',
              name: '剧场电影',
              collectionType: 'movies',
            ),
            items: <JellyfinMediaItem>[
              JellyfinMediaItem(id: 'movie-1', name: '千与千寻', type: 'Movie'),
            ],
          ),
        ],
        // 故意传入同一剧集 3 集，验证继续观看栏仅展示 1 项且下面媒体库分组不受影响
        resumeProvider: () => <JellyfinMediaItem>[
          JellyfinMediaItem(
            id: 'ep-sbr-9',
            name: '骇人恶兽 其一',
            type: 'Episode',
            seriesId: 'series-sbr',
            seriesName: '飙马野郎',
            seasonNumber: 1,
            episodeNumber: 9,
            runTimeTicks: 1500 * jellyfinTicksPerSecond,
            playbackPositionTicks: 1320 * jellyfinTicksPerSecond,
            lastPlayedDate: DateTime.utc(2026, 12, 8, 10, 0),
          ),
          JellyfinMediaItem(
            id: 'ep-sbr-11',
            name: '骇人恶兽 其三',
            type: 'Episode',
            seriesId: 'series-sbr',
            seriesName: '飙马野郎',
            seasonNumber: 1,
            episodeNumber: 11,
            runTimeTicks: 1500 * jellyfinTicksPerSecond,
            playbackPositionTicks: (21 * 60 + 34) * jellyfinTicksPerSecond,
            lastPlayedDate: DateTime.utc(2026, 12, 9, 21, 34),
          ),
          JellyfinMediaItem(
            id: 'ep-sbr-10',
            name: '骇人恶兽 其二',
            type: 'Episode',
            seriesId: 'series-sbr',
            seriesName: '飙马野郎',
            seasonNumber: 1,
            episodeNumber: 10,
            runTimeTicks: 1500 * jellyfinTicksPerSecond,
            playbackPositionTicks: 600 * jellyfinTicksPerSecond,
            lastPlayedDate: DateTime.utc(2026, 12, 9, 10, 0),
          ),
        ],
      );
      final reporter = JellyfinPlaybackReporter(service);
      final tabState = MediaLibraryTabState();
      addTearDown(() {
        service.dispose();
        reporter.dispose();
        tabState.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LibraryJellyfinView(
              jellyfinService: service,
              playbackReporter: reporter,
              tabState: tabState,
              isActive: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 继续观看聚合为 1 项且指向 S01E11
      final continueWatchingFinder = find.byType(
        JellyfinContinueWatchingSection,
      );
      expect(continueWatchingFinder, findsOneWidget);
      expect(
        find.descendant(
          of: continueWatchingFinder,
          matching: find.text('1 项'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: continueWatchingFinder,
          matching: find.text('S01E11 骇人恶兽 其三 · 看到 21:34'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: continueWatchingFinder,
          matching: find.textContaining('S01E09'),
        ),
        findsNothing,
      );

      // 媒体库原有分组（追番剧集 / 剧场电影）均完整保留
      expect(find.text('追番剧集'), findsOneWidget);
      expect(find.text('剧场电影'), findsOneWidget);
      expect(find.text('追番剧集 (2)'), findsOneWidget);
      expect(find.text('剧场电影 (1)'), findsOneWidget);

      await _drainWidgetTreeAndHive(tester);
    });

    testWidgets('JellyfinSeriesPage 头部继续观看按钮跟随最近观看的 S01E05 而非更早的 S01E03', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(500, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.runAsync(
        () => seedConfiguredJellyfin(baseUrl: 'http://192.168.1.10:8096'),
      );

      final ep3 = JellyfinMediaItem(
        id: 'ep-A-3',
        name: '第三集',
        type: 'Episode',
        seriesId: 'series-A',
        seasonNumber: 1,
        episodeNumber: 3,
        runTimeTicks: 1500 * jellyfinTicksPerSecond,
        playbackPositionTicks: 300 * jellyfinTicksPerSecond,
        played: false,
        lastPlayedDate: DateTime.utc(2026, 12, 8, 7, 0),
      );
      final ep5 = JellyfinMediaItem(
        id: 'ep-A-5',
        name: '第五集',
        type: 'Episode',
        seriesId: 'series-A',
        seasonNumber: 1,
        episodeNumber: 5,
        runTimeTicks: 1500 * jellyfinTicksPerSecond,
        playbackPositionTicks: 120 * jellyfinTicksPerSecond,
        played: false,
        lastPlayedDate: DateTime.utc(2026, 12, 8, 8, 0),
      );

      final service = _FakeJellyfinService(
        groupsProvider: () => const <JellyfinLibraryGroup>[],
        resumeProvider: () => <JellyfinMediaItem>[ep5, ep3],
        episodesProvider: (_) => <JellyfinMediaItem>[ep3, ep5],
      );
      final reporter = JellyfinPlaybackReporter(service);
      addTearDown(() {
        service.dispose();
        reporter.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: JellyfinSeriesPage(
            series: const JellyfinMediaItem(
              id: 'series-A',
              name: '剧集 A',
              type: 'Series',
            ),
            jellyfinService: service,
            playbackReporter: reporter,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('继续观看 S01E05'), findsOneWidget);
      expect(find.text('继续观看 S01E03'), findsNothing);

      await _drainWidgetTreeAndHive(tester);
    });
  });

  group('回归：非 Jellyfin 番剧播放路径不受影响', () {
    test('OnlineVideoPlaybackArgs 保持 hasBangumiContext=true 且 Jellyfin 上报方法为 no-op', () {
      final service = _FakeJellyfinService(
        groupsProvider: () => const <JellyfinLibraryGroup>[],
        resumeProvider: () => const <JellyfinMediaItem>[],
      );
      final reporter = JellyfinPlaybackReporter(service);
      final historyController = HistoryController(HistoryRepository());
      final downloadRepo = DownloadRepository();
      final downloadMgr = DownloadManager();
      final controller = VideoPageController(
        historyController,
        downloadRepo,
        downloadMgr,
        service,
        reporter,
      );
      addTearDown(() {
        controller.dispose();
        reporter.dispose();
        service.dispose();
      });

      controller.applyPlaybackArgs(
        OnlineVideoPlaybackArgs(
          bangumiItem: BangumiItem(
            id: 42,
            type: 2,
            name: 'Test Anime',
            nameCn: '测试番剧',
            summary: '',
            airDate: '2026-01-01',
            airWeekday: 1,
            rank: 1,
            images: const <String, String>{},
            tags: const [],
            alias: const [],
            ratingScore: 8.5,
            votes: 100,
            votesCount: const [],
            info: '',
          ),
          plugin: Plugin.fromTemplate(),
          title: '测试番剧',
          src: 'https://example.com/anime/1',
          roads: <Road>[
            Road(
              name: '线路 1',
              data: <String>['https://example.com/ep1'],
              identifier: <String>['第 1 话'],
            ),
          ],
        ),
      );

      expect(controller.isJellyfinMode, isFalse);
      expect(controller.hasBangumiContext, isTrue);
      expect(controller.activeJellyfinSession, isNull);

      controller.markJellyfinPlaybackPositionObserved(
        const Duration(minutes: 3),
      );
      controller.markJellyfinExplicitSeek(targetPosition: Duration.zero);
      controller.reportJellyfinProgress(
        position: const Duration(minutes: 3),
        isPaused: false,
      );
      controller.flushJellyfinStopped(position: const Duration(minutes: 3));

      expect(service.reportingCalls, isEmpty);
      expect(reporter.progressRevision.value, 0);
    });
  });
}
