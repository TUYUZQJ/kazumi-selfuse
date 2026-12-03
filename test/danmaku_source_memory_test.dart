import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/danmaku/danmaku_episode_response.dart';
import 'package:kazumi/modules/danmaku/danmaku_module.dart';
import 'package:kazumi/modules/danmaku/danmaku_source_memory.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/pages/info/info_actions_menu.dart';
import 'package:kazumi/pages/player/controller/player_danmaku_controller.dart';
import 'package:kazumi/pages/player/danmaku_source_sheet.dart';
import 'package:kazumi/pages/settings/danmaku/danmaku_settings.dart';
import 'package:kazumi/repositories/danmaku_source_memory_repository.dart';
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

class _FakeDownloadController implements DownloadController {
  _FakeDownloadController({Map<String, List<DanmakuEntry>>? cached})
      : _cached = cached ?? {};

  final Map<String, List<DanmakuEntry>> _cached;
  final List<
      ({
        int bangumiId,
        String pluginName,
        int episode,
        int danDanId,
        int count,
      })> savedCaches = [];

  @override
  Future<List<DanmakuEntry>?> getCachedDanmakus(
    int bangumiId,
    String pluginName,
    int episodeNumber,
  ) async {
    return _cached['${pluginName}_${bangumiId}_$episodeNumber'];
  }

  @override
  Future<void> updateCachedDanmakus(
    int bangumiId,
    String pluginName,
    int episodeNumber,
    List<DanmakuEntry> danmakus,
    int danDanBangumiID,
  ) async {
    savedCaches.add((
      bangumiId: bangumiId,
      pluginName: pluginName,
      episode: episodeNumber,
      danDanId: danDanBangumiID,
      count: danmakus.length,
    ));
    _cached['${pluginName}_${bangumiId}_$episodeNumber'] = danmakus;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

DanmakuEntry _entry(String text, {double time = 10.0}) {
  return DanmakuEntry(
    message: text,
    time: time,
    type: 1,
    color: Colors.white,
    source: '[DanDan]',
  );
}

BangumiItem _bangumiItem(int id, {String nameCn = '测试番剧'}) {
  return BangumiItem(
    id: id,
    type: 2,
    name: 'Test Anime $id',
    nameCn: nameCn,
    summary: '',
    airDate: '2026-04-01',
    airWeekday: 1,
    rank: 1,
    images: const {},
    tags: const [],
    alias: const [],
    ratingScore: 8.5,
    votes: 100,
    votesCount: const [],
    info: '',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory gStorageDir;
  late PathProviderPlatform originalPaths;

  setUpAll(() async {
    gStorageDir =
        await Directory.systemTemp.createTemp('kazumi_danmaku_mem_gstorage_');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(gStorageDir.path);
    Hive.init(gStorageDir.path);
    await GStorage.init();
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    if (await gStorageDir.exists()) {
      await gStorageDir.delete(recursive: true);
    }
  });

  group('DanmakuSourceMemory models & offset math', () {
    test('round-trips JSON serialization and preserves episode overrides', () {
      const override3 = DanmakuEpisodeSourceOverride(
        animeId: 9999,
        animeTitle: '特别篇源',
        episodeId: 99990088,
        episodeTitle: '第3集 特别版',
        updatedAtMs: 1700000003000,
      );
      final memory = DanmakuSeriesSourceMemory(
        seriesKey: DanmakuSeriesSourceMemory.bangumiSeriesKey(12345),
        seriesTitle: '葬送的芙莉莲',
        animeId: 7777,
        animeTitle: '葬送的芙莉莲 (弹弹)',
        sourceEpisodeNumber: 4,
        playEpisodeNumber: 4,
        updatedAtMs: 1700000004000,
        episodeOverrides: const {3: override3},
      );

      final encoded = memory.encode();
      final decoded = DanmakuSeriesSourceMemory.tryDecode(encoded);
      expect(decoded, isNotNull);
      expect(decoded, equals(memory));
      expect(decoded!.version, DanmakuSeriesSourceMemory.currentVersion);
      expect(decoded.bangumiId, 12345);
      expect(decoded.overrideForEpisode(3), override3);
      expect(decoded.overrideForEpisode(4), isNull);

      final jsonMap = memory.toJson();
      expect((jsonMap['episodeOverrides'] as Map).containsKey('3'), isTrue);
    });

    test('resolveSourceEpisode handles offset 0, +12 cour-2 split, and -1 prologue', () {
      final zeroOffset = DanmakuSeriesSourceMemory(
        seriesKey: DanmakuSeriesSourceMemory.bangumiSeriesKey(100),
        seriesTitle: 'Zero',
        animeId: 200,
        animeTitle: 'Zero Source',
        sourceEpisodeNumber: 5,
        playEpisodeNumber: 5,
        updatedAtMs: 1000,
      );
      expect(zeroOffset.episodeOffset, 0);
      expect(zeroOffset.resolveSourceEpisode(1), 1);
      expect(zeroOffset.resolveSourceEpisode(8), 8);

      final cour2Offset = zeroOffset.copyWith(
        sourceEpisodeNumber: 13,
        playEpisodeNumber: 1,
      );
      expect(cour2Offset.episodeOffset, 12);
      expect(cour2Offset.resolveSourceEpisode(1), 13);
      expect(cour2Offset.resolveSourceEpisode(2), 14);
      expect(cour2Offset.resolveSourceEpisode(12), 24);

      final prologueOffset = zeroOffset.copyWith(
        sourceEpisodeNumber: 1,
        playEpisodeNumber: 2,
      );
      expect(prologueOffset.episodeOffset, -1);
      expect(prologueOffset.resolveSourceEpisode(3), 2);
      expect(prologueOffset.resolveSourceEpisode(2), 1);
      expect(prologueOffset.resolveSourceEpisode(1), 0);
    });

    test('returns null on corrupt/invalid JSON and filters corrupt overrides', () {
      expect(DanmakuSeriesSourceMemory.tryDecode(null), isNull);
      expect(DanmakuSeriesSourceMemory.tryDecode(''), isNull);
      expect(DanmakuSeriesSourceMemory.tryDecode('{not valid json'), isNull);
      expect(DanmakuSeriesSourceMemory.tryFromJson('string'), isNull);
      expect(DanmakuSeriesSourceMemory.tryFromJson(<String, dynamic>{}), isNull);
      expect(
        DanmakuSeriesSourceMemory.tryFromJson(<String, dynamic>{
          'version': 0,
          'seriesKey': 'bangumi:1',
          'animeId': 10,
          'sourceEpisodeNumber': 1,
          'playEpisodeNumber': 1,
        }),
        isNull,
      );
      expect(
        DanmakuSeriesSourceMemory.tryFromJson(<String, dynamic>{
          'seriesKey': 'bangumi:1',
          'animeId': 0,
          'sourceEpisodeNumber': 1,
          'playEpisodeNumber': 1,
        }),
        isNull,
      );
      expect(DanmakuEpisodeSourceOverride.tryFromJson(null), isNull);
      expect(
        DanmakuEpisodeSourceOverride.tryFromJson(<String, dynamic>{
          'animeId': 10,
          'episodeId': 0,
        }),
        isNull,
      );

      final partial = DanmakuSeriesSourceMemory.tryFromJson(<String, dynamic>{
        'seriesKey': 'bangumi:42',
        'seriesTitle': 'Partial',
        'animeId': 77,
        'animeTitle': 'Source 77',
        'sourceEpisodeNumber': 2,
        'playEpisodeNumber': 2,
        'updatedAtMs': 5000,
        'episodeOverrides': <String, dynamic>{
          'not-a-number': <String, dynamic>{
            'animeId': 77,
            'episodeId': 770001,
          },
          '2': <String, dynamic>{
            'animeId': 77,
            'animeTitle': 'Source 77',
            'episodeId': 770002,
            'episodeTitle': 'EP 2',
            'updatedAtMs': 5000,
          },
          '3': <String, dynamic>{
            'animeId': 77,
            'episodeId': -1,
          },
        },
      });
      expect(partial, isNotNull);
      expect(partial!.episodeOverrides.keys, [2]);
      expect(partial.overrideForEpisode(2)?.episodeId, 770002);
    });

    test('withEpisodeOverride enforces per-series override cap by oldest timestamp', () {
      var memory = DanmakuSeriesSourceMemory(
        seriesKey: DanmakuSeriesSourceMemory.bangumiSeriesKey(1),
        seriesTitle: 'Cap Test',
        animeId: 100,
        animeTitle: 'Source',
        sourceEpisodeNumber: 1,
        playEpisodeNumber: 1,
        updatedAtMs: 1000,
      );
      for (var ep = 1; ep <= 4; ep++) {
        memory = memory.withEpisodeOverride(
          ep,
          DanmakuEpisodeSourceOverride(
            animeId: 100,
            animeTitle: 'Source',
            episodeId: 1000000 + ep,
            episodeTitle: 'EP $ep',
            updatedAtMs: ep * 100,
          ),
          maxOverridesPerSeries: 2,
        );
      }
      expect(memory.episodeOverrides.length, 2);
      expect(memory.overrideForEpisode(1), isNull);
      expect(memory.overrideForEpisode(2), isNull);
      expect(memory.overrideForEpisode(3)?.episodeId, 1000003);
      expect(memory.overrideForEpisode(4)?.episodeId, 1000004);
    });
  });

  group('DanmakuSourceMemoryRepository CRUD, LRU, isolation & private mode', () {
    late Box<String> testBox;
    var nowMs = 1000;

    setUp(() async {
      testBox = await Hive.openBox<String>('danmaku_source_mem_repo_test');
      await testBox.clear();
      nowMs = 1000;
    });

    tearDown(() async {
      await testBox.close();
      await Hive.deleteBoxFromDisk('danmaku_source_mem_repo_test');
    });

    test('rememberSelection, readForBangumi, cross-series isolation, clearForBangumi, clearAll', () async {
      final repo = DanmakuSourceMemoryRepository(
        box: testBox,
        isPrivateMode: () => false,
        nowMillis: () => nowMs += 100,
      );

      // Series A: select Ep 3 from anime 9999, then Ep 4 from anime 7777.
      await repo.rememberSelection(
        bangumiId: 1001,
        seriesTitle: '番剧 A',
        animeId: 9999,
        animeTitle: '源 A1',
        episodeId: 99990088,
        episodeTitle: '第 3 集',
        sourceEpisodeNumber: 3,
        playEpisodeNumber: 3,
      );
      await repo.rememberSelection(
        bangumiId: 1001,
        seriesTitle: '', // should preserve existing '番剧 A'
        animeId: 7777,
        animeTitle: '源 A2',
        episodeId: 77770004,
        episodeTitle: '第 4 集',
        sourceEpisodeNumber: 4,
        playEpisodeNumber: 4,
      );

      // Series B: independent series.
      await repo.rememberSelection(
        bangumiId: 2002,
        seriesTitle: '番剧 B',
        animeId: 8888,
        animeTitle: '源 B1',
        episodeId: 88880013,
        episodeTitle: '第 13 集',
        sourceEpisodeNumber: 13,
        playEpisodeNumber: 1,
      );

      expect(repo.count(), 2);
      final all = repo.listAll();
      expect(all.map((e) => e.bangumiId).toList(), [2002, 1001]);

      final seriesA = repo.readForBangumi(1001);
      expect(seriesA, isNotNull);
      expect(seriesA!.seriesTitle, '番剧 A');
      expect(seriesA.animeId, 7777);
      expect(seriesA.animeTitle, '源 A2');
      expect(seriesA.overrideForEpisode(3)?.episodeId, 99990088);
      expect(seriesA.overrideForEpisode(4)?.episodeId, 77770004);

      final seriesB = repo.readForBangumi(2002);
      expect(seriesB, isNotNull);
      expect(seriesB!.animeId, 8888);
      expect(seriesB.resolveSourceEpisode(2), 14);
      expect(seriesB.overrideForEpisode(3), isNull);

      // Clearing Series A removes both series & episode overrides without affecting B.
      await repo.clearForBangumi(1001);
      expect(repo.readForBangumi(1001), isNull);
      expect(repo.readForBangumi(2002), isNotNull);
      expect(repo.count(), 1);

      // clearAll removes everything.
      await repo.clearAll();
      expect(repo.count(), 0);
      expect(repo.readForBangumi(2002), isNull);
    });

    test('enforces LRU cap and skips writes in privateMode', () async {
      var privateMode = true;
      final repo = DanmakuSourceMemoryRepository(
        box: testBox,
        isPrivateMode: () => privateMode,
        nowMillis: () => nowMs += 100,
        maxSeriesEntries: 2,
      );

      await repo.rememberSelection(
        bangumiId: 1,
        seriesTitle: 'Private Series',
        animeId: 10,
        animeTitle: 'Private Source',
        episodeId: 100001,
        episodeTitle: 'EP 1',
        sourceEpisodeNumber: 1,
        playEpisodeNumber: 1,
      );
      expect(repo.count(), 0);
      expect(repo.readForBangumi(1), isNull);

      privateMode = false;
      for (var id = 1; id <= 3; id++) {
        await repo.rememberSelection(
          bangumiId: id,
          seriesTitle: 'Series $id',
          animeId: id * 100,
          animeTitle: 'Source $id',
          episodeId: id * 1000000 + 1,
          episodeTitle: 'EP 1',
          sourceEpisodeNumber: 1,
          playEpisodeNumber: 1,
        );
      }

      expect(repo.count(), 2);
      expect(repo.readForBangumi(1), isNull);
      expect(repo.readForBangumi(2), isNotNull);
      expect(repo.readForBangumi(3), isNotNull);
    });
  });

  group('PlayerDanmakuController source memory priority & fallback', () {
    late Box<String> testBox;
    late DanmakuSourceMemoryRepository repo;
    var nowMs = 5000;

    setUp(() async {
      testBox = await Hive.openBox<String>('danmaku_ctrl_mem_test');
      await testBox.clear();
      nowMs = 5000;
      repo = DanmakuSourceMemoryRepository(
        box: testBox,
        isPrivateMode: () => false,
        nowMillis: () => nowMs += 100,
      );
    });

    tearDown(() async {
      await testBox.close();
      await Hive.deleteBoxFromDisk('danmaku_ctrl_mem_test');
    });

    test('Priority 1 (episode override) beats Priority 2 (series memory) beats Priority 3 (default)', () async {
      const bgmId = 50001;
      await repo.rememberSelection(
        bangumiId: bgmId,
        seriesTitle: '测试番',
        animeId: 9999,
        animeTitle: '特别弹幕源',
        episodeId: 99990088,
        episodeTitle: '第3集 特别',
        sourceEpisodeNumber: 3,
        playEpisodeNumber: 3,
      );
      await repo.rememberSelection(
        bangumiId: bgmId,
        seriesTitle: '测试番',
        animeId: 7777,
        animeTitle: '常规记忆源',
        episodeId: 77770004,
        episodeTitle: '第4集',
        sourceEpisodeNumber: 4,
        playEpisodeNumber: 4,
      );

      final fetchedByEpisodeId = <int>[];
      final fetchedByAnimeEp = <(int, int)>[];
      var defaultResolveCalls = 0;

      final controller = PlayerDanmakuController(
        isLocalPlayback: () => false,
        downloadController: _FakeDownloadController(),
        memoryRepository: repo,
        isRememberSourceEnabled: () => true,
        resolveDefaultBangumiId: (_) async {
          defaultResolveCalls++;
          return 1111;
        },
        fetchByEpisodeId: (episodeId) async {
          fetchedByEpisodeId.add(episodeId);
          if (episodeId == 99990088) {
            return [_entry('from override 99990088')];
          }
          return const [];
        },
        fetchByAnimeAndEpisode: (animeId, episode) async {
          fetchedByAnimeEp.add((animeId, episode));
          if (animeId == 7777 && episode == 5) {
            return [_entry('from series memory 7777 ep5')];
          }
          if (animeId == 1111) {
            return [_entry('from default 1111')];
          }
          return const [];
        },
        fetchAnimeEpisodes: (_) async => DanmakuEpisodeResponse.fromTemplate(),
      );

      // Switching back to Ep 3 hits Priority 1 (episode override).
      final ep3Result = await controller.fetchDanmaku(bgmId, 'demo', 3);
      expect(ep3Result.hasDanmakus, isTrue);
      expect(ep3Result.origin, DanmakuResolvedOrigin.episodeOverride);
      expect(ep3Result.fellBackFromMemory, isFalse);
      expect(ep3Result.bangumiID, 9999);
      expect(ep3Result.rememberedSourceTitle, '特别弹幕源');
      expect(ep3Result.danmakus.single.message, 'from override 99990088');
      expect(fetchedByEpisodeId, [99990088]);
      expect(defaultResolveCalls, 0);

      // Switching to Ep 5 hits Priority 2 (series memory).
      final ep5Result = await controller.fetchDanmaku(bgmId, 'demo', 5);
      expect(ep5Result.hasDanmakus, isTrue);
      expect(ep5Result.origin, DanmakuResolvedOrigin.seriesMemory);
      expect(ep5Result.fellBackFromMemory, isFalse);
      expect(ep5Result.bangumiID, 7777);
      expect(ep5Result.rememberedSourceTitle, '常规记忆源');
      expect(ep5Result.danmakus.single.message, 'from series memory 7777 ep5');
      expect(fetchedByAnimeEp, [(7777, 5)]);
      expect(defaultResolveCalls, 0);
    });

    test('Priority 2 resolves non-standard episodeId via fetchAnimeEpisodes when standard fetch returns empty', () async {
      const bgmId = 50002;
      await repo.rememberSelection(
        bangumiId: bgmId,
        seriesTitle: '非标准集号番',
        animeId: 7777,
        animeTitle: '非标准源',
        episodeId: 77779004,
        episodeTitle: '第4集',
        sourceEpisodeNumber: 4,
        playEpisodeNumber: 4,
      );

      final episodeIdLookups = <int>[];
      final controller = PlayerDanmakuController(
        isLocalPlayback: () => false,
        downloadController: _FakeDownloadController(),
        memoryRepository: repo,
        isRememberSourceEnabled: () => true,
        resolveDefaultBangumiId: (_) async => 1111,
        fetchByAnimeAndEpisode: (animeId, episode) async => const [],
        fetchAnimeEpisodes: (animeId) async {
          expect(animeId, 7777);
          return DanmakuEpisodeResponse(
            bangumiId: 7777,
            episodes: [
              DanmakuEpisode(episodeId: 77779001, episodeTitle: 'EP 1'),
              DanmakuEpisode(episodeId: 77779002, episodeTitle: 'EP 2'),
              DanmakuEpisode(episodeId: 77779003, episodeTitle: 'EP 3'),
              DanmakuEpisode(episodeId: 77779004, episodeTitle: 'EP 4'),
              DanmakuEpisode(episodeId: 77779005, episodeTitle: 'EP 5'),
            ],
            errorCode: 0,
            success: true,
            errorMessage: '',
          );
        },
        fetchByEpisodeId: (episodeId) async {
          episodeIdLookups.add(episodeId);
          if (episodeId == 77779005) {
            return [_entry('non-standard ep5')];
          }
          return const [];
        },
      );

      final result = await controller.fetchDanmaku(bgmId, 'demo', 5);
      expect(result.hasDanmakus, isTrue);
      expect(result.origin, DanmakuResolvedOrigin.seriesMemory);
      expect(result.fellBackFromMemory, isFalse);
      expect(result.bangumiID, 7777);
      expect(result.danmakus.single.message, 'non-standard ep5');
      expect(episodeIdLookups, [77779005]);
    });

    test('falls back to default source on empty remembered source, network error, or non-positive offset episode', () async {
      const bgmIdEmpty = 50003;
      await repo.rememberSelection(
        bangumiId: bgmIdEmpty,
        seriesTitle: '回退测试-空',
        animeId: 7001,
        animeTitle: '无弹幕记忆源',
        episodeId: 70010001,
        episodeTitle: '第1集',
        sourceEpisodeNumber: 1,
        playEpisodeNumber: 1,
      );

      const bgmIdError = 50004;
      await repo.rememberSelection(
        bangumiId: bgmIdError,
        seriesTitle: '回退测试-异常',
        animeId: 7002,
        animeTitle: '异常记忆源',
        episodeId: 70020001,
        episodeTitle: '第1集',
        sourceEpisodeNumber: 1,
        playEpisodeNumber: 1,
      );

      const bgmIdNegativeOffset = 50005;
      await repo.rememberSelection(
        bangumiId: bgmIdNegativeOffset,
        seriesTitle: '回退测试-负偏移',
        animeId: 7003,
        animeTitle: '负偏移记忆源',
        episodeId: 70030001,
        episodeTitle: '第1集',
        sourceEpisodeNumber: 1,
        playEpisodeNumber: 3, // target play ep 1 -> source ep -1 <= 0
      );

      final controller = PlayerDanmakuController(
        isLocalPlayback: () => false,
        downloadController: _FakeDownloadController(),
        memoryRepository: repo,
        isRememberSourceEnabled: () => true,
        resolveDefaultBangumiId: (bgmId) async => 30000 + bgmId,
        fetchByEpisodeId: (_) async => const [],
        fetchByAnimeAndEpisode: (animeId, episode) async {
          if (animeId == 7001) return const [];
          if (animeId == 7002) throw Exception('network timeout');
          if (animeId >= 30000) return [_entry('default for $animeId ep$episode')];
          return const [];
        },
        fetchAnimeEpisodes: (animeId) async {
          if (animeId == 7002) throw Exception('network timeout');
          return DanmakuEpisodeResponse.fromTemplate();
        },
      );

      final emptyFallback = await controller.fetchDanmaku(bgmIdEmpty, 'demo', 2);
      expect(emptyFallback.hasDanmakus, isTrue);
      expect(emptyFallback.fellBackFromMemory, isTrue);
      expect(emptyFallback.origin, DanmakuResolvedOrigin.fallbackToDefault);
      expect(emptyFallback.rememberedSourceTitle, '无弹幕记忆源');
      expect(emptyFallback.bangumiID, 30000 + bgmIdEmpty);

      final errorFallback = await controller.fetchDanmaku(bgmIdError, 'demo', 2);
      expect(errorFallback.hasDanmakus, isTrue);
      expect(errorFallback.fellBackFromMemory, isTrue);
      expect(errorFallback.origin, DanmakuResolvedOrigin.fallbackToDefault);
      expect(errorFallback.rememberedSourceTitle, '异常记忆源');
      expect(errorFallback.bangumiID, 30000 + bgmIdError);

      final offsetFallback =
          await controller.fetchDanmaku(bgmIdNegativeOffset, 'demo', 1);
      expect(offsetFallback.hasDanmakus, isTrue);
      expect(offsetFallback.fellBackFromMemory, isTrue);
      expect(offsetFallback.origin, DanmakuResolvedOrigin.fallbackToDefault);
      expect(offsetFallback.rememberedSourceTitle, '负偏移记忆源');
      expect(offsetFallback.bangumiID, 30000 + bgmIdNegativeOffset);
    });

    test('skips remembered source completely when toggle is OFF', () async {
      const bgmId = 50006;
      await repo.rememberSelection(
        bangumiId: bgmId,
        seriesTitle: '开关关闭测试',
        animeId: 7777,
        animeTitle: '不应被使用的源',
        episodeId: 77770001,
        episodeTitle: '第1集',
        sourceEpisodeNumber: 1,
        playEpisodeNumber: 1,
      );

      final requestedAnimeIds = <int>[];
      var episodeIdCalls = 0;

      final controller = PlayerDanmakuController(
        isLocalPlayback: () => false,
        downloadController: _FakeDownloadController(),
        memoryRepository: repo,
        isRememberSourceEnabled: () => false,
        resolveDefaultBangumiId: (_) async => 2222,
        fetchByEpisodeId: (_) async {
          episodeIdCalls++;
          return [_entry('should not happen')];
        },
        fetchByAnimeAndEpisode: (animeId, episode) async {
          requestedAnimeIds.add(animeId);
          return [_entry('default 2222')];
        },
        fetchAnimeEpisodes: (_) async => DanmakuEpisodeResponse.fromTemplate(),
      );

      final result = await controller.fetchDanmaku(bgmId, 'demo', 1);
      expect(result.hasDanmakus, isTrue);
      expect(result.origin, DanmakuResolvedOrigin.defaultSource);
      expect(result.fellBackFromMemory, isFalse);
      expect(result.bangumiID, 2222);
      expect(episodeIdCalls, 0);
      expect(requestedAnimeIds, [2222]);
    });

    test('manual getDanDanmakuByEpisodeID updates bangumiID and invalidates scheduled generation safely', () async {
      final controller = PlayerDanmakuController(
        isLocalPlayback: () => false,
        downloadController: _FakeDownloadController(),
        memoryRepository: repo,
        fetchByEpisodeId: (episodeId) async {
          expect(episodeId, 88880002);
          return [_entry('manual switch', time: 12.0)];
        },
      );

      final genBefore = controller.scheduledDanmakuGeneration;
      final loaded =
          await controller.getDanDanmakuByEpisodeID(88880002, animeId: 8888);
      expect(loaded, isTrue);
      expect(controller.bangumiID, 8888);
      expect(controller.danmakuLoading, isFalse);
      expect(controller.scheduledDanmakuGeneration, genBefore + 1);
      expect(controller.danDanmakus[12]?.single.message, 'manual switch');
    });

    test('offline local playback uses cached danmaku first, else delegates to priority resolution and caches result', () async {
      const bgmId = 50007;
      await repo.rememberSelection(
        bangumiId: bgmId,
        seriesTitle: '离线番剧',
        animeId: 6666,
        animeTitle: '离线记忆源',
        episodeId: 66660001,
        episodeTitle: '第1集',
        sourceEpisodeNumber: 1,
        playEpisodeNumber: 1,
      );

      final downloads = _FakeDownloadController(
        cached: {
          'demo_${bgmId}_1': [_entry('cached ep1')],
        },
      );
      var onlineCalls = 0;

      final controller = PlayerDanmakuController(
        isLocalPlayback: () => true,
        downloadController: downloads,
        memoryRepository: repo,
        isRememberSourceEnabled: () => true,
        resolveDefaultBangumiId: (_) async => 1111,
        fetchByEpisodeId: (_) async {
          onlineCalls++;
          return const [];
        },
        fetchByAnimeAndEpisode: (animeId, episode) async {
          onlineCalls++;
          if (animeId == 6666 && episode == 2) {
            return [_entry('online remembered ep2')];
          }
          return const [];
        },
        fetchAnimeEpisodes: (_) async => DanmakuEpisodeResponse.fromTemplate(),
      );

      // Ep 1 is cached -> returns cached danmaku without online calls.
      final cachedRes = await controller.fetchDanmaku(bgmId, 'demo', 1);
      expect(cachedRes.hasDanmakus, isTrue);
      expect(cachedRes.danmakus.single.message, 'cached ep1');
      expect(onlineCalls, 0);

      // Ep 2 is not cached -> uses series memory (6666 ep2) and saves to cache.
      final fetchedRes = await controller.fetchDanmaku(bgmId, 'demo', 2);
      expect(fetchedRes.hasDanmakus, isTrue);
      expect(fetchedRes.origin, DanmakuResolvedOrigin.seriesMemory);
      expect(fetchedRes.bangumiID, 6666);
      expect(fetchedRes.danmakus.single.message, 'online remembered ep2');
      expect(onlineCalls, 1);
      expect(downloads.savedCaches.length, 1);
      expect(downloads.savedCaches.single.danDanId, 6666);
      expect(downloads.savedCaches.single.episode, 2);
    });
  });

  group('GStorage integration & UI entry points', () {
    setUp(() async {
      await GStorage.danmakuSourceMemory.clear();
      await GStorage.putSetting(SettingsKeys.danmakuRememberSource, true);
      await GStorage.putSetting(SettingsKeys.privateMode, false);
    });

    test('GStorage settings default and reset preserve remembered series memory', () async {
      expect(GStorage.getSetting(SettingsKeys.danmakuRememberSource), isTrue);

      final repo = DanmakuSourceMemoryRepository();
      await repo.rememberSelection(
        bangumiId: 9001,
        seriesTitle: '保留番剧',
        animeId: 4001,
        animeTitle: '保留源',
        episodeId: 40010001,
        episodeTitle: '第1集',
        sourceEpisodeNumber: 1,
        playEpisodeNumber: 1,
      );
      await GStorage.putSetting(SettingsKeys.danmakuRememberSource, false);
      expect(GStorage.getSetting(SettingsKeys.danmakuRememberSource), isFalse);

      await GStorage.resetDanmakuSettings();
      expect(GStorage.getSetting(SettingsKeys.danmakuRememberSource), isTrue);
      expect(repo.readForBangumi(9001)?.animeId, 4001);
    });

    Future<void> tapAndDrainHive(
      WidgetTester tester,
      Finder target, {
      required bool Function() until,
      bool rebindRootLockWithClear = false,
    }) async {
      await tester.tap(target);
      await tester.pump();
      // Hive VM storage chains ReadWriteSync completers on Zone.current.
      // Alternate real-async turns and FakeAsync pumps until the UI reflects
      // the completed write, then issue a final Hive op in Zone.root while
      // FakeAsync is still alive so ReadWriteSync locks belong to Zone.root
      // before testWidgets tears down FakeAsync.
      final stopwatch = Stopwatch()..start();
      while (!until() && stopwatch.elapsed < const Duration(seconds: 5)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      var rootDone = false;
      final rootOp = Zone.root
          .run(
            () => rebindRootLockWithClear
                ? GStorage.danmakuSourceMemory.clear()
                : GStorage.danmakuSourceMemory.flush(),
          )
          .whenComplete(() {
        rootDone = true;
      });
      while (!rootDone && stopwatch.elapsed < const Duration(seconds: 5)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await rootOp;
      await tester.pumpAndSettle();
    }

    testWidgets('DanmakuSettingsPage shows toggle and clears remembered sources in dialog', (tester) async {
      final repo = DanmakuSourceMemoryRepository();
      await tester.runAsync(() async {
        await repo.rememberSelection(
          bangumiId: 9101,
          seriesTitle: '番剧甲',
          animeId: 5101,
          animeTitle: '弹幕源甲',
          episodeId: 51010001,
          episodeTitle: '第1集',
          sourceEpisodeNumber: 1,
          playEpisodeNumber: 1,
        );
        await repo.rememberSelection(
          bangumiId: 9102,
          seriesTitle: '番剧乙',
          animeId: 5102,
          animeTitle: '弹幕源乙',
          episodeId: 51020001,
          episodeTitle: '第1集',
          sourceEpisodeNumber: 1,
          playEpisodeNumber: 1,
        );
      });

      await tester.pumpWidget(
        const MaterialApp(home: DanmakuSettingsPage()),
      );
      await tester.pumpAndSettle();

      expect(find.text('自动沿用手动弹幕源'), findsOneWidget);
      expect(find.text('已记忆的弹幕源'), findsOneWidget);
      expect(find.text('已记忆 2 部番剧，可单独或全部清除'), findsOneWidget);

      await tester.tap(find.text('已记忆的弹幕源'));
      await tester.pumpAndSettle();

      expect(find.text('番剧甲'), findsOneWidget);
      expect(find.text('弹幕源甲'), findsOneWidget);
      expect(find.text('番剧乙'), findsOneWidget);
      expect(find.text('全部清除'), findsOneWidget);

      // Clear one entry individually.
      await tapAndDrainHive(
        tester,
        find.byIcon(Icons.delete_outline_rounded).first,
        until: () =>
            find.byIcon(Icons.delete_outline_rounded).evaluate().length == 1,
      );
      expect(repo.count(), 1);

      // Clear remaining entries via "全部清除".
      await tapAndDrainHive(
        tester,
        find.text('全部清除'),
        until: () => find.text('全部清除').evaluate().isEmpty,
        rebindRootLockWithClear: true,
      );

      expect(repo.count(), 0);
      expect(find.text('暂无已记忆的番剧弹幕源'), findsAtLeastNWidgets(1));

      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();

      expect(find.text('暂无已记忆的番剧弹幕源'), findsOneWidget);
    });

    testWidgets('InfoActionsMenu shows and executes clear danmaku source memory when present', (tester) async {
      final repo = DanmakuSourceMemoryRepository();
      final item = _bangumiItem(9201, nameCn: '详情页测试番');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(child: InfoActionsMenu(bangumiItem: item)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      expect(find.text('清除弹幕源记忆'), findsNothing);

      // Close menu and save a remembered source.
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      await tester.runAsync(() async {
        await repo.rememberSelection(
          bangumiId: item.id,
          seriesTitle: item.nameCn,
          animeId: 6201,
          animeTitle: '详情页记忆源',
          episodeId: 62010001,
          episodeTitle: '第1集',
          sourceEpisodeNumber: 1,
          playEpisodeNumber: 1,
        );
      });
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      expect(find.text('清除弹幕源记忆'), findsOneWidget);

      await tapAndDrainHive(
        tester,
        find.text('清除弹幕源记忆'),
        until: () => find.text('已清除该番的弹幕源记忆').evaluate().isNotEmpty,
      );

      expect(repo.readForBangumi(item.id), isNull);
    });

    testWidgets('DanmakuSourceSheet shows remembered source banner and clears memory', (tester) async {
      final repo = DanmakuSourceMemoryRepository();
      const bangumiId = 9301;
      await tester.runAsync(() async {
        await repo.rememberSelection(
          bangumiId: bangumiId,
          seriesTitle: '测试番剧',
          animeId: 7301,
          animeTitle: '手动选定弹幕源',
          episodeId: 73010002,
          episodeTitle: '第2集',
          sourceEpisodeNumber: 2,
          playEpisodeNumber: 2,
        );
      });

      final controller = PlayerDanmakuController(
        isLocalPlayback: () => false,
        downloadController: _FakeDownloadController(),
        memoryRepository: repo,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showDanmakuSourceSheet(
                    context,
                    bangumiId: bangumiId,
                    initialKeyword: '测试番剧',
                    currentEpisodeNumber: 2,
                    seriesTitle: '测试番剧',
                    danmakuController: controller,
                    onBeforeApply: () {},
                  );
                },
                child: const Text('打开弹幕源'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开弹幕源'));
      await tester.pumpAndSettle();

      expect(find.text('当前番剧已记忆弹幕源'), findsOneWidget);
      expect(find.text('手动选定弹幕源'), findsOneWidget);
      expect(find.text('清除记忆'), findsOneWidget);

      await tapAndDrainHive(
        tester,
        find.text('清除记忆'),
        until: () => find.text('当前番剧已记忆弹幕源').evaluate().isEmpty,
      );

      expect(repo.readForBangumi(bangumiId), isNull);
      expect(find.text('当前番剧已记忆弹幕源'), findsNothing);
    });
  });
}
