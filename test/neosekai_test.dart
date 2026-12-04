import 'dart:convert';
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/core_module.dart';
import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/modules/neosekai/neosekai_models.dart';
import 'package:kazumi/modules/neosekai/neosekai_vtt_parser.dart';
import 'package:kazumi/pages/neosekai/library_neosekai_view.dart';
import 'package:kazumi/pages/neosekai/neosekai_novel_reader_page.dart';
import 'package:kazumi/pages/neosekai/neosekai_route_args.dart';
import 'package:kazumi/pages/neosekai/neosekai_settings_page.dart';
import 'package:kazumi/pages/neosekai/neosekai_work_detail_page.dart';
import 'package:kazumi/pages/search/search_controller.dart';
import 'package:kazumi/pages/search/search_page.dart';
import 'package:kazumi/pages/settings/settings_page.dart';
import 'package:kazumi/repositories/collect_repository.dart';
import 'package:kazumi/repositories/manga_repository.dart';
import 'package:kazumi/repositories/search_history_repository.dart';
import 'package:kazumi/services/neosekai/neosekai_client.dart';
import 'package:kazumi/services/neosekai/neosekai_exception.dart';
import 'package:kazumi/services/neosekai/neosekai_manga_paginator.dart';
import 'package:kazumi/services/neosekai/neosekai_manga_reader_repository.dart';
import 'package:kazumi/services/neosekai/neosekai_rate_limiter.dart';
import 'package:kazumi/services/neosekai/neosekai_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;

  @override
  Future<String?> getTemporaryPath() async => path;
}

/// Minimal valid 1x1 PNG bytes for loopback image server responses.
final List<int> _tinyPngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
);

Map<String, dynamic> _loadFixtureMap(String fileName) {
  final raw = File('test/fixtures/neosekai/$fileName').readAsStringSync();
  return jsonDecode(raw) as Map<String, dynamic>;
}

/// Rewrites external media URLs inside real fixture payloads to a local
/// loopback PNG endpoint with a future `expires_at` so widget tests render
/// real fixtures cleanly without hitting external hosts or disk cache plugins.
dynamic _rewriteFixtureUrlsForLoopback(
  dynamic node,
  String loopbackImageUrl,
) {
  if (node is List) {
    return node
        .map((entry) => _rewriteFixtureUrlsForLoopback(entry, loopbackImageUrl))
        .toList();
  }
  if (node is Map) {
    final result = <String, dynamic>{};
    final isMediaFile =
        node['url'] is String &&
        (node.containsKey('fallbacks') || node.containsKey('expires_at'));
    if (isMediaFile) {
      result['url'] = loopbackImageUrl;
      result['fallbacks'] = <String>[loopbackImageUrl];
      result['expires_at'] = '2099-01-01T00:00:00Z';
      return result;
    }
    node.forEach((key, value) {
      final k = key.toString();
      if (k == 'avatar' && value is String && value.startsWith('http')) {
        result[k] = loopbackImageUrl;
      } else {
        result[k] = _rewriteFixtureUrlsForLoopback(value, loopbackImageUrl);
      }
    });
    return result;
  }
  return node;
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxSteps = 80,
}) async {
  for (var i = 0; i < maxSteps; i++) {
    if (condition()) {
      return;
    }
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    });
    await tester.pump(const Duration(milliseconds: 25));
  }
}

Future<void> _drainWidgetTreeAndHive(
  WidgetTester tester, {
  Duration pumpAfterUnmount = const Duration(seconds: 35),
}) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 50));
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  if (pumpAfterUnmount > Duration.zero) {
    await tester.pump(pumpAfterUnmount);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.runAsync(() async {
    await GStorage.flushSettings();
  });
  await tester.pump(const Duration(milliseconds: 50));
  PaintingBinding.instance.imageCache.clear();
  PaintingBinding.instance.imageCache.clearLiveImages();
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 20)),
  );
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory rootDir;
  late PathProviderPlatform originalPaths;
  HttpOverrides? originalHttpOverrides;

  Future<void> clearSettings() async {
    final entries = GStorage.exportSettingEntries();
    for (final key in entries.keys) {
      await GStorage.deleteRawSettingByName(key);
    }
    await GStorage.flushSettings();
  }

  setUpAll(() async {
    originalHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    rootDir = await Directory.systemTemp.createTemp('kazumi_neosekai_test_');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(rootDir.path);
    Hive.init(p.join(rootDir.path, 'hive'));
    await GStorage.init();
  });

  setUp(() async {
    await clearSettings();
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    HttpOverrides.global = originalHttpOverrides;
    if (await rootDir.exists()) {
      await rootDir.delete(recursive: true);
    }
  });

  // ===========================================================================
  // 1. Real Fixture JSON Parsing (ALL 11 real fixtures + synthetic variants)
  // ===========================================================================
  group('1. Real fixture JSON parsing', () {
    test('works_list.json parses 3 works, cursor, covers, tags, creators, stats & latest', () {
      final page = NeoSekaiWorksPage.fromJson(
        _loadFixtureMap('works_list.json'),
      );

      expect(page.items, hasLength(3));
      expect(
        page.nextCursor,
        'eyJmIjoiNzNkNGZiZTBiOGJiNmM1MiIsInYiOjIsImsxIjoxNzk2Mjg0MDI5Mjc5MjcwLCJpIjoyMzI2MTZ9',
      );
      expect(page.hasMore, isTrue);

      // 1) ASMR work (id 232626)
      final asmr = page.items[0];
      expect(asmr.id, 232626);
      expect(asmr.contentType, NeoSekaiContentType.asmr);
      expect(asmr.category?.code, 'music');
      expect(asmr.category?.name, '音乐');
      expect(asmr.rating, 'all');
      expect(asmr.title, 'TV动画《魔法姐妹露露与莉莉》原声带');
      expect(asmr.unitCount, 2);
      expect(asmr.itemCount, 54);
      expect(asmr.itemCounts['track'], 54);
      expect(asmr.duration, closeTo(6594.626, 0.001));
      expect(asmr.creators, hasLength(4));
      expect(asmr.creators.first.name, 'ILLIT');
      expect(asmr.creators.first.roles, contains('author'));
      expect(asmr.tagHighlights, hasLength(1));
      expect(asmr.tagHighlights.first.name, 'OST');
      expect(asmr.stats, isNotNull);
      expect(asmr.stats!.plays, 0);
      expect(asmr.latest?.unitId, 653408);
      expect(asmr.latest?.title, 'Disc 2');
      expect(asmr.cover, isNotNull);
      expect(
        asmr.cover!.styles.map((s) => s.name).toList(),
        equals(<String>['thumb', 'medium', 'large']),
      );
      expect(asmr.cover!.original, isNotNull);
      expect(asmr.cover!.original!.width, 2560);
      expect(asmr.cover!.original!.height, 2560);
      expect(asmr.cover!.placeholder?.color, '#d0c8e0');

      // 2) Manga work (id 232583, 1713 pages)
      final manga = page.items[1];
      expect(manga.id, 232583);
      expect(manga.contentType, NeoSekaiContentType.manga);
      expect(manga.rating, 'r18');
      expect(manga.itemCount, 1713);
      expect(manga.itemCounts['page'], 1713);
      expect(manga.tagHighlights, hasLength(12));
      expect(manga.tagHighlights.first.namespace, 'parody');
      expect(manga.tagHighlights.first.name, '英雄联盟');
      expect(manga.stats?.views, 8);
      expect(manga.latest?.unitId, 653429);

      // 3) Novel work (id 232616, 563718 words)
      final novel = page.items[2];
      expect(novel.id, 232616);
      expect(novel.contentType, NeoSekaiContentType.novel);
      expect(novel.category?.code, 'light_novel');
      expect(novel.title, '新世纪福音战士ANIMA');
      expect(novel.unitCount, 5);
      expect(novel.itemCount, 56);
      expect(novel.itemCounts['chapter'], 56);
      expect(novel.wordCount, 563718);
      expect(novel.creators.map((c) => c.name), containsAll(<String>['山下いくと', 'khara']));
      expect(novel.latest?.unitId, 653426);
      expect(novel.latest?.itemId, 28747071);
      expect(novel.latest?.title, '制作人员');
    });

    test('work_detail.json parses aliases, titles, grouped tags, viewer & size_bytes', () {
      final work = NeoSekaiWork.fromJson(_loadFixtureMap('work_detail.json'));

      expect(work.id, 232583);
      expect(work.contentType, NeoSekaiContentType.manga);
      expect(work.status, 'published');
      expect(work.aliases, equals(<String>['Starpery Doll 2023.2.7 [starperydollus.com]']));
      expect(work.titles, hasLength(1));
      expect(work.titles.first.text, 'Starpery Doll 2023.2.7');
      expect(work.titles.first.lang, 'ja-Latn');
      expect(work.titles.first.original, isTrue);

      expect(
        work.tags.map((g) => g.namespaceCode).toList(),
        equals(<String>['parody', 'character', 'female', 'other']),
      );
      expect(
        work.tags.map((g) => g.namespaceName).toList(),
        equals(<String>['原作', '角色', '女性', '其他']),
      );
      expect(work.tags[0].entries.single.name, '英雄联盟');
      expect(work.tags[1].entries.single.name, '萨勒芬妮（星籁歌姬）');
      expect(work.tags[2].entries, hasLength(12));
      expect(work.tags[2].entries.any((e) => e.id == 1 && e.name == '巨乳'), isTrue);
      expect(work.tags[3].entries.single.name, '无修正');

      expect(work.viewer, isNotNull);
      expect(work.viewer!.canRead, isTrue);
      expect(work.viewer!.readBlockReason, isNull);
      expect(work.viewer!.price, 200);
      expect(work.sizeBytes, 10720177906);
    });

    test('work_units.json & work_asmr_units.json parse unit sort, item_count, duration & multi-unit structure', () {
      final mangaUnitsData =
          _loadFixtureMap('work_units.json')['data'] as Map<String, dynamic>;
      final mangaUnits = (mangaUnitsData['items'] as List<dynamic>)
          .map((e) => NeoSekaiUnit.fromJson(e as Map<String, dynamic>))
          .toList();

      expect(mangaUnits, hasLength(1));
      expect(mangaUnits.first.id, 653429);
      expect(mangaUnits.first.workId, 232583);
      expect(mangaUnits.first.sort, 0);
      expect(mangaUnits.first.itemCount, 1713);
      expect(mangaUnits.first.duration, isNull);

      final asmrUnitsData =
          _loadFixtureMap('work_asmr_units.json')['data'] as Map<String, dynamic>;
      final asmrUnits = (asmrUnitsData['items'] as List<dynamic>)
          .map((e) => NeoSekaiUnit.fromJson(e as Map<String, dynamic>))
          .toList();

      expect(asmrUnits, hasLength(6));
      expect(asmrUnits.map((u) => u.sort).toList(), equals(<int>[0, 1, 2, 3, 4, 5]));
      expect(asmrUnits[0].id, 429292);
      expect(asmrUnits[0].itemCount, 2);
      expect(asmrUnits[0].duration, closeTo(894.167, 0.001));
      expect(asmrUnits[1].title, 'mp3');
      expect(asmrUnits[1].itemCount, 4);
      expect(asmrUnits[1].duration, closeTo(4890.788, 0.001));
      expect(asmrUnits[5].id, 429297);
      expect(asmrUnits[5].title, 'イラスト');
      expect(asmrUnits[5].itemCount, 4);
      expect(asmrUnits[5].duration, isNull);
    });

    test('unit_detail.json parses unit, work, null prev/next and non-null prev/next pointers', () {
      final detail = NeoSekaiUnitDetail.fromJson(
        _loadFixtureMap('unit_detail.json'),
      );

      expect(detail.unit.id, 653429);
      expect(detail.unit.workId, 232583);
      expect(detail.unit.itemCount, 1713);
      expect(detail.work, isNotNull);
      expect(detail.work!.id, 232583);
      expect(detail.work!.contentType, NeoSekaiContentType.manga);
      expect(detail.prev, isNull);
      expect(detail.next, isNull);

      final withNeighbors = NeoSekaiUnitDetail.fromJson(<String, dynamic>{
        'code': 0,
        'message': 'success',
        'data': <String, dynamic>{
          'unit': <String, dynamic>{
            'id': 200,
            'work_id': 99,
            'sort': 1,
            'title': '第二章',
            'item_count': 12,
          },
          'work': <String, dynamic>{
            'id': 99,
            'content_type': 'novel',
            'title': '测试轻小说',
          },
          'prev': <String, dynamic>{
            'id': 199,
            'work_id': 99,
            'sort': 0,
            'title': '第一章',
            'item_count': 10,
          },
          'next': <String, dynamic>{
            'id': 201,
            'work_id': 99,
            'sort': 2,
            'title': '第三章',
            'item_count': 15,
          },
        },
      });
      expect(withNeighbors.prev?.id, 199);
      expect(withNeighbors.prev?.title, '第一章');
      expect(withNeighbors.next?.id, 201);
      expect(withNeighbors.next?.title, '第三章');
    });

    test('unit_items.json parses manga items and selects large/thumb styles with 3 candidate URLs', () {
      final page = NeoSekaiUnitItemsPage.fromJson(
        _loadFixtureMap('unit_items.json'),
      );

      expect(page.items, hasLength(2));
      expect(page.total, 1713);
      expect(page.nextStart, 2);
      expect(page.hasMore, isTrue);

      final first = page.items.first;
      expect(first.id, 28747467);
      expect(first.unitId, 653429);
      expect(first.index, 0);
      expect(first.kind, NeoSekaiItemKind.image);
      expect(first.role, 'page');
      expect(first.isImageItem, isTrue);
      expect(first.image, isNotNull);

      final largeVariant = first.image!.selectVariant(NeoSekaiImageStyle.large);
      expect(largeVariant, isNotNull);
      expect(largeVariant!.name, 'large');
      expect(largeVariant.width, 1280);
      expect(largeVariant.height, 1920);
      final largeFile = first.image!.selectFile(NeoSekaiImageStyle.large)!;
      expect(largeFile.url, endsWith('/v1/large.webp'));
      expect(largeFile.url, isNot(contains('original-')));
      expect(largeFile.candidateUrls, hasLength(3));
      expect(largeFile.fallbacks, hasLength(2));

      final thumbVariant = first.image!.selectVariant(NeoSekaiImageStyle.thumb);
      expect(thumbVariant, isNotNull);
      expect(thumbVariant!.name, 'thumb');
      expect(thumbVariant.width, 213);
      expect(thumbVariant.height, 320);
      final thumbFile = first.image!.selectFile(NeoSekaiImageStyle.thumb)!;
      expect(thumbFile.url, endsWith('/v1/thumb.webp'));
      expect(thumbFile.candidateUrls, hasLength(3));

      final originalVariant = first.image!.selectVariant(NeoSekaiImageStyle.original);
      expect(originalVariant?.width, 4000);
      expect(originalVariant?.height, 6000);
      expect(originalVariant?.file.url, contains('original-qv6pzhcbux5b44gk.jpg'));
    });

    test('search.json & search_video.json parse query echo, items, cursor, total & flags', () {
      final search = NeoSekaiSearchPage.fromJson(_loadFixtureMap('search.json'));
      expect(search.query?.q, '巨乳');
      expect(search.query?.termTexts, equals(<String>['巨乳']));
      expect(search.items, hasLength(3));
      expect(search.items.first.id, 225811);
      expect(search.nextCursor, 'eyJmIjoiMDVkODljM2RmYmI1MzE5ZSIsIm8iOjN9');
      expect(search.hasMore, isTrue);
      expect(search.total, 972);
      expect(search.totalExact, isFalse);
      expect(search.degraded, isFalse);

      final videoSearch = NeoSekaiSearchPage.fromJson(
        _loadFixtureMap('search_video.json'),
      );
      expect(videoSearch.query?.q, '動画付');
      expect(videoSearch.query?.termTexts, equals(<String>['動画付']));
      expect(videoSearch.items, hasLength(3));
      expect(videoSearch.items.first.id, 191793);
      expect(videoSearch.nextCursor, 'eyJmIjoiMDVkODljM2RmYmI1MzE5ZSIsIm8iOjN9');
      expect(videoSearch.total, 85);
      expect(videoSearch.totalExact, isTrue);
      expect(videoSearch.degraded, isFalse);
    });

    test('facets.json parses 30 tags, all release years, and 5 languages with exact counts', () {
      final facets = NeoSekaiFacets.fromJson(_loadFixtureMap('facets.json'));

      expect(facets.tags, hasLength(30));
      expect(facets.tags.first.id, 3068);
      expect(facets.tags.first.name, '内射/中出');
      expect(facets.tags.first.count, 22120);

      // Fixture contains 1967..2027 (61 contiguous years) plus 1963 = 62 entries.
      expect(facets.years, hasLength(62));
      expect(facets.years.first.year, 2027);
      expect(facets.years.first.count, 47);
      expect(facets.years.last.year, 1963);
      expect(facets.years.last.count, 1);

      expect(facets.languages, hasLength(5));
      final langCounts = <String, int>{
        for (final lang in facets.languages) lang.code: lang.count,
      };
      expect(langCounts['zh'], 92285);
      expect(langCounts['ja'], 78353);
      expect(langCounts['en'], 3825);
      expect(langCounts['ko'], 411);
      expect(langCounts['other'], 1214);
    });

    test('work_asmr_video.json parses description, codes, links & circle/cv creators', () {
      final work = NeoSekaiWork.fromJson(
        _loadFixtureMap('work_asmr_video.json'),
      );

      expect(work.id, 191793);
      expect(work.contentType, NeoSekaiContentType.asmr);
      expect(work.description, contains('飛鳥ユイ'));
      expect(work.description, contains('肉便器業務'));
      expect(work.codes, hasLength(1));
      expect(work.codes.first.kind, 'rj');
      expect(work.codes.first.value, 'RJ358630');
      expect(work.links, hasLength(1));
      expect(work.links.first.kind, 'store');
      expect(work.links.first.title, 'DLsite');
      expect(work.links.first.url, contains('RJ358630.html'));
      expect(work.releasedOn, '2021-11-28');

      expect(work.creators, hasLength(2));
      expect(work.creators[0].name, 'ゆうとぴゅあ');
      expect(work.creators[0].roles, equals(<String>['circle']));
      expect(work.creators[1].name, '葉月ゆう');
      expect(work.creators[1].roles, equals(<String>['cv']));

      final tagByCode = <String, NeoSekaiTagGroup>{
        for (final g in work.tags) g.namespaceCode: g,
      };
      expect(tagByCode.keys, containsAll(<String>['genre', 'circle', 'cv']));
      expect(tagByCode['circle']!.entries.single.kind, 'creator');
      expect(tagByCode['circle']!.entries.single.name, 'ゆうとぴゅあ');
      expect(tagByCode['cv']!.entries.single.kind, 'creator');
      expect(tagByCode['cv']!.entries.single.name, '葉月ゆう');
    });

    test('unit_asmr_video_items.json parses mixed audio track & illustration image', () {
      final page = NeoSekaiUnitItemsPage.fromJson(
        _loadFixtureMap('unit_asmr_video_items.json'),
      );

      expect(page.items, hasLength(2));
      expect(page.total, 2);
      expect(page.nextStart, isNull);
      expect(page.hasMore, isFalse);

      final track = page.items[0];
      expect(track.id, 17070597);
      expect(track.kind, NeoSekaiItemKind.audio);
      expect(track.role, 'track');
      expect(track.title, 'トラック１.wav');
      expect(track.hasAudio, isTrue);
      expect(track.audio, isNotNull);
      expect(track.audio!.m4a, isNotNull);
      expect(track.audio!.m4a!.url, endsWith('/v1/audio.m4a'));
      expect(track.audio!.m4a!.fallbacks, hasLength(2));
      expect(
        track.audio!.m4a!.expiresAt,
        DateTime.parse('2026-12-03T21:56:00.000+08:00'),
      );
      expect(track.audio!.peaks, isNotNull);
      expect(track.audio!.peaks!.url, endsWith('/v1/peaks.json'));
      expect(track.audio!.hls, isNull);
      expect(track.audio!.prefersHls, isFalse);
      final candidates = track.audio!.buildPlaybackCandidates();
      expect(candidates, hasLength(3));
      expect(candidates.every((c) => !c.isHls), isTrue);

      final illustration = page.items[1];
      expect(illustration.id, 17071403);
      expect(illustration.kind, NeoSekaiItemKind.image);
      expect(illustration.role, 'illustration');
      expect(illustration.isImageItem, isTrue);
      expect(illustration.image?.width, 7016);
      expect(illustration.image?.height, 4961);
    });

    test('parses audio with HLS + subtitles, video items, and novel text variants', () {
      // 1) Audio with HLS + M4A + subtitles[]
      final hlsAudioItem = NeoSekaiItem.fromJson(<String, dynamic>{
        'id': 9001,
        'unit_id': 501,
        'index': 0,
        'kind': 'audio',
        'role': 'track',
        'title': 'Track with HLS & Subtitles',
        'audio': <String, dynamic>{
          'uid': 'audio_hls_1',
          'duration': 320.5,
          'hls': <String, dynamic>{
            'url': 'https://cdn1.example/a/master.m3u8',
            'fallbacks': <String>['https://cdn2.example/a/master.m3u8'],
            'expires_at': '2099-01-01T00:00:00Z',
          },
          'm4a': <String, dynamic>{
            'url': 'https://cdn1.example/a/audio.m4a',
            'fallbacks': <String>[],
            'expires_at': '2099-01-01T00:00:00Z',
          },
          'subtitles': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'sub_ja',
              'language': 'ja',
              'label': '日本語',
              'default': false,
              'offset_ms': 0,
              'vtt': <String, dynamic>{
                'url': 'https://cdn1.example/a/ja.vtt',
                'fallbacks': <String>['https://cdn2.example/a/ja.vtt'],
              },
            },
            <String, dynamic>{
              'id': 'sub_zh',
              'language': 'zh',
              'label': '双语字幕',
              'default': true,
              'offset_ms': -250,
              'vtt': <String, dynamic>{
                'url': 'https://cdn1.example/a/zh.vtt',
                'fallbacks': <String>[
                  'https://cdn2.example/a/zh.vtt',
                  'https://cdn3.example/a/zh.vtt',
                ],
                'expires_at': '2099-01-01T00:00:00Z',
              },
            },
          ],
        },
      });
      expect(hlsAudioItem.hasAudio, isTrue);
      expect(hlsAudioItem.audio!.prefersHls, isTrue);
      final audioCandidates = hlsAudioItem.audio!.buildPlaybackCandidates();
      expect(audioCandidates, hasLength(3));
      expect(audioCandidates[0].isHls, isTrue);
      expect(audioCandidates[0].url, 'https://cdn1.example/a/master.m3u8');
      expect(audioCandidates[1].isHls, isTrue);
      expect(audioCandidates[2].isHls, isFalse);
      expect(audioCandidates[2].url, 'https://cdn1.example/a/audio.m4a');

      final orderedSubs = hlsAudioItem.audio!.orderedSubtitles;
      expect(orderedSubs, hasLength(2));
      expect(orderedSubs.first.id, 'sub_zh');
      expect(orderedSubs.first.isDefault, isTrue);
      expect(orderedSubs.first.offsetMs, -250);
      expect(orderedSubs.first.vttCandidateUrls, hasLength(3));

      // 2) Video item with HLS, MP4 & subtitles
      final videoItem = NeoSekaiItem.fromJson(<String, dynamic>{
        'id': 9002,
        'unit_id': 501,
        'index': 1,
        'kind': 'video',
        'title': 'ASMR 動画版',
        'video': <String, dynamic>{
          'uid': 'video_1',
          'width': 1920,
          'height': 1080,
          'duration': 612.0,
          'hls': <String, dynamic>{
            'url': 'https://cdn1.example/v/index.m3u8',
            'fallbacks': <String>['https://cdn2.example/v/index.m3u8'],
          },
          'mp4': <String, dynamic>{
            'url': 'https://cdn1.example/v/video.mp4',
            'fallbacks': <String>[],
          },
          'subtitles': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'vsub_zh',
              'language': 'zh',
              'label': '中文',
              'default': true,
              'vtt': <String, dynamic>{
                'url': 'https://cdn1.example/v/zh.vtt',
              },
            },
          ],
        },
      });
      expect(videoItem.hasVideo, isTrue);
      expect(videoItem.video!.prefersHls, isTrue);
      expect(videoItem.video!.width, 1920);
      expect(videoItem.video!.height, 1080);
      final videoCandidates = videoItem.video!.buildPlaybackCandidates();
      expect(videoCandidates, hasLength(3));
      expect(videoCandidates[0].isHls, isTrue);
      expect(videoCandidates[2].isHls, isFalse);
      expect(videoCandidates[2].url, 'https://cdn1.example/v/video.mp4');
      expect(videoItem.video!.subtitles.single.displayLabel, '中文');

      // 3) Novel text items: inline string, inline map, and remote file URL
      final inlineStringItem = NeoSekaiItem.fromJson(<String, dynamic>{
        'id': 9003,
        'unit_id': 601,
        'index': 0,
        'kind': 'text',
        'text': '这是直接内联的小说正文。',
      });
      expect(inlineStringItem.isTextItem, isTrue);
      expect(inlineStringItem.text!.hasInlineContent, isTrue);
      expect(inlineStringItem.text!.hasRemoteFile, isFalse);
      expect(inlineStringItem.text!.content, '这是直接内联的小说正文。');

      final inlineMapItem = NeoSekaiItem.fromJson(<String, dynamic>{
        'id': 9004,
        'unit_id': 601,
        'index': 1,
        'kind': 'text',
        'text': <String, dynamic>{
          'title': '第一节',
          'content': '第一段正文\n\n第二段正文',
          'word_count': 240,
          'format': 'plain',
        },
      });
      expect(inlineMapItem.isTextItem, isTrue);
      expect(inlineMapItem.text!.hasInlineContent, isTrue);
      expect(inlineMapItem.text!.title, '第一节');
      expect(inlineMapItem.text!.wordCount, 240);
      expect(inlineMapItem.text!.content, '第一段正文\n\n第二段正文');

      final remoteFileItem = NeoSekaiItem.fromJson(<String, dynamic>{
        'id': 9005,
        'unit_id': 601,
        'index': 2,
        'kind': 'text',
        'text': <String, dynamic>{
          'file': <String, dynamic>{
            'url': 'https://cdn1.example/novel/ch1.txt',
            'fallbacks': <String>['https://cdn2.example/novel/ch1.txt'],
            'expires_at': '2099-01-01T00:00:00Z',
          },
        },
      });
      expect(remoteFileItem.isTextItem, isTrue);
      expect(remoteFileItem.text!.hasInlineContent, isFalse);
      expect(remoteFileItem.text!.hasRemoteFile, isTrue);
      expect(remoteFileItem.text!.file!.candidateUrls, hasLength(2));
    });
  });

  // ===========================================================================
  // 2. WebVTT / SRT / LRC Subtitle Parser
  // ===========================================================================
  group('2. WebVTT / SRT / LRC subtitle parser', () {
    test('parses WebVTT with headers, NOTE, STYLE, tags, entities, bilingual lines, offsetMs & binary search', () {
      const sampleVtt = '\uFEFFWEBVTT - ASMR Bilingual Track\r\n'
          'Kind: captions\r\n'
          '\r\n'
          'NOTE\r\n'
          'This comment block must be ignored\r\n'
          '\r\n'
          'STYLE\r\n'
          '::cue { color: white; }\r\n'
          '\r\n'
          'cue-1\r\n'
          '00:01.200 --> 00:03.500 align:center\r\n'
          '<v 葉月ゆう><i>Welcome &amp; &lt;listen&gt;</i></v>\r\n'
          '\r\n'
          '01:02:03.400 --> 01:02:06.900\r\n'
          'おやすみなさい\r\n'
          '晚安&nbsp;&quot;朋友&quot;&#39;s\r\n';

      final cues = parseNeoSekaiSubtitles(sampleVtt, offsetMs: 500);
      expect(cues, hasLength(2));

      expect(cues[0].start, const Duration(milliseconds: 1700));
      expect(cues[0].end, const Duration(milliseconds: 4000));
      expect(cues[0].text, 'Welcome & <listen>');

      expect(
        cues[1].start,
        const Duration(hours: 1, minutes: 2, seconds: 3, milliseconds: 900),
      );
      expect(
        cues[1].end,
        const Duration(hours: 1, minutes: 2, seconds: 7, milliseconds: 400),
      );
      expect(cues[1].text, 'おやすみなさい\n晚安 "朋友"\'s');

      // Active cue lookup including boundaries and gaps.
      expect(findActiveNeoSekaiCueIndex(cues, const Duration(milliseconds: 1699)), -1);
      expect(findActiveNeoSekaiCueIndex(cues, const Duration(milliseconds: 1700)), 0);
      expect(findActiveNeoSekaiCueIndex(cues, const Duration(milliseconds: 2800)), 0);
      expect(findActiveNeoSekaiCueIndex(cues, const Duration(milliseconds: 4000)), 0);
      expect(findActiveNeoSekaiCueIndex(cues, const Duration(seconds: 10)), -1);
      expect(
        findActiveNeoSekaiCueIndex(
          cues,
          const Duration(hours: 1, minutes: 2, seconds: 5),
        ),
        1,
      );
      expect(
        findActiveNeoSekaiCueIndex(
          cues,
          const Duration(hours: 1, minutes: 3),
        ),
        -1,
      );

      // Negative offset clamps start to Duration.zero.
      final clamped = parseNeoSekaiSubtitles(sampleVtt, offsetMs: -2000);
      expect(clamped[0].start, Duration.zero);
      expect(clamped[0].end, const Duration(milliseconds: 1500));
    });

    test('parses SRT and LRC formats accurately', () {
      const sampleSrt = '1\r\n'
          '00:00:01,500 --> 00:00:04,250\r\n'
          '<b>第一句</b>\r\n'
          'Second line\r\n'
          '\r\n'
          '2\r\n'
          '00:00:05,000 --> 00:00:08,000\r\n'
          '第三句 &amp; 结束\r\n';

      final srtCues = parseNeoSekaiSubtitles(sampleSrt);
      expect(srtCues, hasLength(2));
      expect(srtCues[0].start, const Duration(milliseconds: 1500));
      expect(srtCues[0].end, const Duration(milliseconds: 4250));
      expect(srtCues[0].text, '第一句\nSecond line');
      expect(srtCues[1].text, '第三句 & 结束');

      const sampleLrc = '[ti:ASMR Track]\n'
          '[ar:CV]\n'
          '[00:02.50]慢慢放松\n'
          '[00:06.00][00:14.00]深呼吸\n'
          '[00:10.00]闭上眼睛\n';

      final lrcCues = parseNeoSekaiSubtitles(sampleLrc);
      expect(lrcCues, hasLength(4));
      expect(lrcCues[0].start, const Duration(milliseconds: 2500));
      expect(lrcCues[0].end, const Duration(seconds: 6));
      expect(lrcCues[0].text, '慢慢放松');

      expect(lrcCues[1].start, const Duration(seconds: 6));
      expect(lrcCues[1].end, const Duration(seconds: 10));
      expect(lrcCues[1].text, '深呼吸');

      expect(lrcCues[2].start, const Duration(seconds: 10));
      expect(lrcCues[2].end, const Duration(seconds: 14));
      expect(lrcCues[2].text, '闭上眼睛');

      expect(lrcCues[3].start, const Duration(seconds: 14));
      expect(lrcCues[3].end, const Duration(seconds: 19));
      expect(lrcCues[3].text, '深呼吸');
    });
  });

  // ===========================================================================
  // 3. Rate Limiter (<= 5 req/s) & Exponential Backoff Retry (max 2 retries)
  // ===========================================================================
  group('3. Rate limiter (<= 5 req/s) & exponential backoff retry', () {
    test('12 concurrent acquire() calls never exceed 5 acquisitions in any 1000ms sliding window', () async {
      var fakeNow = DateTime.utc(2026, 12, 3, 10, 0, 0);
      final limiter = NeoSekaiRateLimiter(
        maxRequestsPerWindow: 5,
        window: const Duration(seconds: 1),
        now: () => fakeNow,
        wait: (duration) async {
          fakeNow = fakeNow.add(duration);
        },
      );

      final acquiredAt = <DateTime>[];
      await Future.wait(
        List<Future<void>>.generate(12, (_) async {
          await limiter.acquire();
          acquiredAt.add(fakeNow);
        }),
      );

      expect(acquiredAt, hasLength(12));
      for (final windowStart in acquiredAt) {
        final windowEnd = windowStart.add(const Duration(seconds: 1));
        final countInWindow = acquiredAt
            .where((ts) => !ts.isBefore(windowStart) && ts.isBefore(windowEnd))
            .length;
        expect(
          countInWindow,
          lessThanOrEqualTo(5),
          reason: 'Exceeded 5 req/s in window starting at $windowStart',
        );
      }

      // 12 requests at 5 req/s require at least 2 full 1000ms windows of wait.
      expect(
        acquiredAt.last.difference(acquiredAt.first),
        greaterThanOrEqualTo(const Duration(seconds: 2)),
      );
    });

    test('API headers, 503 exponential backoff retry, persistent 500 cap, and fail-fast 403/404', () async {
      final facetsRaw = File('test/fixtures/neosekai/facets.json').readAsStringSync();
      var mode = 'ok';
      var attemptCount = 0;
      final seenHeaders = <Map<String, String?>>[];

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        attemptCount++;
        seenHeaders.add(<String, String?>{
          'user-agent': req.headers.value(HttpHeaders.userAgentHeader),
          'accept': req.headers.value(HttpHeaders.acceptHeader),
          'authorization': req.headers.value(HttpHeaders.authorizationHeader),
        });

        if (mode == '503_twice_then_200') {
          if (attemptCount <= 2) {
            req.response
              ..statusCode = HttpStatus.serviceUnavailable
              ..write('Service Unavailable');
          } else {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(facetsRaw);
          }
        } else if (mode == '500_always') {
          req.response
            ..statusCode = HttpStatus.internalServerError
            ..write('Internal Error');
        } else if (mode == '403_cloudflare') {
          req.response
            ..statusCode = HttpStatus.forbidden
            ..write('<html>Just a moment...</html>');
        } else if (mode == '404_missing') {
          req.response
            ..statusCode = HttpStatus.notFound
            ..write('{"code":404,"message":"not found"}');
        } else {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(facetsRaw);
        }
        await req.response.close();
      });

      final recordedDelays = <Duration>[];
      final client = NeoSekaiClient(
        baseUrlProvider: () => 'http://127.0.0.1:${server.port}/api/v1',
        rateLimiter: NeoSekaiRateLimiter(maxRequestsPerWindow: 1000),
        maxRetries: 2,
        initialRetryDelay: const Duration(milliseconds: 400),
        retryWait: (delay) async => recordedDelays.add(delay),
      );
      addTearDown(client.close);

      // 1) Transient HTTP 503 twice then 200 -> succeeds on 3rd attempt with [400ms, 800ms]
      mode = '503_twice_then_200';
      attemptCount = 0;
      recordedDelays.clear();
      seenHeaders.clear();

      final facets = await client.fetchFacets();
      expect(facets.tags, hasLength(30));
      expect(attemptCount, 3);
      expect(
        recordedDelays,
        equals(<Duration>[
          const Duration(milliseconds: 400),
          const Duration(milliseconds: 800),
        ]),
      );
      // Verify exact public API headers & absence of Authorization header.
      for (final h in seenHeaders) {
        expect(h['user-agent'], kNeoSekaiUserAgent);
        expect(h['accept'], 'application/json');
        expect(h['authorization'], isNull);
      }

      // 2) Persistent HTTP 500 -> stops after 2 retries (3 attempts total)
      mode = '500_always';
      attemptCount = 0;
      recordedDelays.clear();

      await expectLater(
        client.fetchFacets(),
        throwsA(
          isA<NeoSekaiException>()
              .having((e) => e.kind, 'kind', NeoSekaiErrorKind.serverError)
              .having((e) => e.statusCode, 'statusCode', 500),
        ),
      );
      expect(attemptCount, 3);
      expect(
        recordedDelays,
        equals(<Duration>[
          const Duration(milliseconds: 400),
          const Duration(milliseconds: 800),
        ]),
      );

      // 3) HTTP 403 (Cloudflare) -> fail-fast on attempt 1 with NO retry
      mode = '403_cloudflare';
      attemptCount = 0;
      recordedDelays.clear();

      await expectLater(
        client.fetchFacets(),
        throwsA(
          isA<NeoSekaiException>()
              .having((e) => e.kind, 'kind', NeoSekaiErrorKind.blocked403)
              .having((e) => e.statusCode, 'statusCode', 403)
              .having((e) => e.message, 'message', contains('Cloudflare'))
              .having((e) => e.message, 'message', contains('机房')),
        ),
      );
      expect(attemptCount, 1);
      expect(recordedDelays, isEmpty);

      // 4) HTTP 404 -> fail-fast on attempt 1 with NO retry
      mode = '404_missing';
      attemptCount = 0;
      recordedDelays.clear();

      await expectLater(
        client.fetchWorkDetail(999999),
        throwsA(
          isA<NeoSekaiException>()
              .having((e) => e.kind, 'kind', NeoSekaiErrorKind.notFound404)
              .having((e) => e.statusCode, 'statusCode', 404)
              .having((e) => e.message, 'message', contains('不存在')),
        ),
      );
      expect(attemptCount, 1);
      expect(recordedDelays, isEmpty);
    });
  });

  // ===========================================================================
  // 4. Media URL Fallback & expires_at Auto-Refresh
  // ===========================================================================
  group('4. Media URL fallback & expires_at auto-refresh', () {
    test('falls back sequentially across mirrors without sending NeoSekai API headers', () async {
      final expectedBytes = utf8.encode('NEOSEKAI_FALLBACK_2_BYTES');
      final requestLog = <({String path, String? ua, String? accept, String? auth})>[];

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        requestLog.add((
          path: req.uri.path,
          ua: req.headers.value(HttpHeaders.userAgentHeader),
          accept: req.headers.value(HttpHeaders.acceptHeader),
          auth: req.headers.value(HttpHeaders.authorizationHeader),
        ));

        switch (req.uri.path) {
          case '/primary':
            req.response.statusCode = HttpStatus.badGateway;
          case '/fallback0':
            req.response.statusCode = HttpStatus.internalServerError;
          case '/fallback1':
            req.response
              ..statusCode = HttpStatus.ok
              ..add(expectedBytes);
          default:
            req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final client = NeoSekaiClient();
      addTearDown(client.close);

      final base = 'http://127.0.0.1:${server.port}';
      final file = NeoSekaiMediaFile(
        url: '$base/primary',
        fallbacks: <String>['$base/fallback0', '$base/fallback1'],
      );

      final result = await client.fetchMediaBytesWithFallback(file);

      expect(result.bytes, equals(expectedBytes));
      expect(result.resolvedUrl, '$base/fallback1');
      expect(result.attemptCount, 3);
      expect(result.refreshed, isFalse);
      expect(
        requestLog.map((e) => e.path).toList(),
        equals(<String>['/primary', '/fallback0', '/fallback1']),
      );
      for (final entry in requestLog) {
        expect(entry.ua, isNot(kNeoSekaiUserAgent));
        expect(entry.accept, isNot('application/json'));
        expect(entry.auth, isNull);
      }
    });

    test('proactively refreshes already-expired expires_at before downloading', () async {
      final freshBytes = utf8.encode('PROACTIVE_REFRESH_BYTES');
      final hitPaths = <String>[];

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        hitPaths.add(req.uri.path);
        if (req.uri.path == '/fresh') {
          req.response
            ..statusCode = HttpStatus.ok
            ..add(freshBytes);
        } else {
          req.response.statusCode = HttpStatus.forbidden;
        }
        await req.response.close();
      });

      final fixedNow = DateTime.utc(2026, 12, 3, 12, 0, 0);
      final client = NeoSekaiClient(now: () => fixedNow);
      addTearDown(client.close);

      final base = 'http://127.0.0.1:${server.port}';
      final staleFile = NeoSekaiMediaFile(
        url: '$base/stale',
        expiresAt: fixedNow.subtract(const Duration(minutes: 5)),
      );

      var refreshCount = 0;
      final result = await client.fetchMediaBytesWithFallback(
        staleFile,
        onRefreshExpired: () async {
          refreshCount++;
          return NeoSekaiMediaFile(
            url: '$base/fresh',
            expiresAt: fixedNow.add(const Duration(hours: 1)),
          );
        },
      );

      expect(refreshCount, 1);
      expect(hitPaths, equals(<String>['/fresh']));
      expect(result.bytes, equals(freshBytes));
      expect(result.resolvedUrl, '$base/fresh');
      expect(result.attemptCount, 1);
      expect(result.refreshed, isTrue);
    });

    test('refreshes once on 403/410 across all mirrors and stops cleanly without infinite loop if refresh also 403s', () async {
      final freshBytes = utf8.encode('RECOVERED_AFTER_403_410');
      final hitPaths = <String>[];

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        hitPaths.add(req.uri.path);
        switch (req.uri.path) {
          case '/expired-403':
          case '/still-403':
            req.response.statusCode = HttpStatus.forbidden;
          case '/expired-410':
            req.response.statusCode = HttpStatus.gone;
          case '/refreshed-ok':
            req.response
              ..statusCode = HttpStatus.ok
              ..add(freshBytes);
          default:
            req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final client = NeoSekaiClient();
      addTearDown(client.close);

      final base = 'http://127.0.0.1:${server.port}';
      final expiredMirrors = NeoSekaiMediaFile(
        url: '$base/expired-403',
        fallbacks: <String>['$base/expired-410'],
      );

      // Case A: All initial URLs return 403/410 -> refresh ONCE -> succeeds.
      var refreshCalls = 0;
      final recovered = await client.fetchMediaBytesWithFallback(
        expiredMirrors,
        onRefreshExpired: () async {
          refreshCalls++;
          return NeoSekaiMediaFile(url: '$base/refreshed-ok');
        },
      );
      expect(refreshCalls, 1);
      expect(recovered.refreshed, isTrue);
      expect(recovered.resolvedUrl, '$base/refreshed-ok');
      expect(recovered.bytes, equals(freshBytes));
      expect(recovered.attemptCount, 3);
      expect(
        hitPaths,
        equals(<String>['/expired-403', '/expired-410', '/refreshed-ok']),
      );

      // Case B: Refreshed URL ALSO returns 403 -> stops after 1 refresh & throws urlExpired.
      hitPaths.clear();
      refreshCalls = 0;
      await expectLater(
        client.fetchMediaBytesWithFallback(
          expiredMirrors,
          onRefreshExpired: () async {
            refreshCalls++;
            return NeoSekaiMediaFile(url: '$base/still-403');
          },
        ),
        throwsA(
          isA<NeoSekaiException>()
              .having((e) => e.kind, 'kind', NeoSekaiErrorKind.urlExpired)
              .having((e) => e.statusCode, 'statusCode', 403),
        ),
      );
      expect(refreshCalls, 1);
      expect(
        hitPaths,
        equals(<String>['/expired-403', '/expired-410', '/still-403']),
      );
    });
  });

  // ===========================================================================
  // 5. Large-Chapter Lazy Pagination (NeoSekaiUnitItemPaginator)
  // ===========================================================================
  group('5. Large-chapter lazy pagination (NeoSekaiUnitItemPaginator)', () {
    test('loads only single 40-item chunks on demand, coalesces concurrent calls, clears & auto-refreshes expired URLs', () async {
      const totalItems = 1713;
      const unitId = 653429;
      var signedVersion = 1;
      var expiresAtIso = '2026-12-03T12:05:00.000Z';
      final requestedChunks = <({int start, int limit})>[];

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        if (req.uri.path == '/api/v1/units/$unitId/items') {
          final start = int.parse(req.uri.queryParameters['start'] ?? '0');
          final limit = int.parse(req.uri.queryParameters['limit'] ?? '40');
          requestedChunks.add((start: start, limit: limit));

          final end = (start + limit) > totalItems ? totalItems : (start + limit);
          final items = <Map<String, dynamic>>[
            for (var idx = start; idx < end; idx++)
              <String, dynamic>{
                'id': 100000 + idx,
                'unit_id': unitId,
                'index': idx,
                'kind': 'image',
                'role': 'page',
                'image': <String, dynamic>{
                  'uid': 'img_$idx',
                  'width': 1280,
                  'height': 1920,
                  'styles': <Map<String, dynamic>>[
                    <String, dynamic>{
                      'name': 'large',
                      'width': 1280,
                      'height': 1920,
                      'file': <String, dynamic>{
                        'url':
                            'http://127.0.0.1:${server.port}/img/v$signedVersion/$idx.webp',
                        'fallbacks': <String>[],
                        'expires_at': expiresAtIso,
                      },
                    },
                  ],
                },
              },
          ];
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, dynamic>{
                'code': 0,
                'message': 'success',
                'data': <String, dynamic>{
                  'items': items,
                  'total': totalItems,
                  'next_start': end < totalItems ? end : null,
                },
              }),
            );
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      var fakeNow = DateTime.utc(2026, 12, 3, 12, 0, 0);
      final client = NeoSekaiClient(
        baseUrlProvider: () => 'http://127.0.0.1:${server.port}/api/v1',
        rateLimiter: NeoSekaiRateLimiter(maxRequestsPerWindow: 1000),
      );
      final service = NeoSekaiService(client: client);
      addTearDown(() {
        service.dispose();
        client.close();
      });

      final paginator = NeoSekaiUnitItemPaginator(
        unitId: unitId,
        service: service,
        chunkSize: 40,
        now: () => fakeNow,
      );

      // 1) loadInitialChunk sends ONLY 1 request (start=0&limit=40).
      final reportedTotal = await paginator.loadInitialChunk(startPage: 0);
      expect(reportedTotal, totalItems);
      expect(paginator.total, totalItems);
      expect(paginator.loadedItemCount, 40);
      expect(requestedChunks, equals(<({int start, int limit})>[(start: 0, limit: 40)]));

      // 2) Concurrent getItem(0, 1, 2) triggers 0 additional requests.
      final firstThree = await Future.wait(<Future<NeoSekaiItem?>>[
        paginator.getItem(0),
        paginator.getItem(1),
        paginator.getItem(2),
      ]);
      expect(firstThree.map((i) => i?.index).toList(), equals(<int>[0, 1, 2]));
      expect(requestedChunks, hasLength(1));

      // 3) Jumping to page 850 fetches ONLY start=840&limit=40.
      final page850 = await paginator.getItem(850);
      expect(page850?.index, 850);
      expect(
        requestedChunks,
        equals(<({int start, int limit})>[
          (start: 0, limit: 40),
          (start: 840, limit: 40),
        ]),
      );

      // 4) clear() wipes in-memory signed URLs so subsequent getItem(0) re-fetches.
      signedVersion = 2;
      paginator.clear();
      expect(paginator.loadedItemCount, 0);

      final refetched0 = await paginator.getItem(0);
      expect(
        refetched0?.image?.selectFile(NeoSekaiImageStyle.large)?.url,
        contains('/img/v2/0.webp'),
      );
      expect(requestedChunks.last, (start: 0, limit: 40));

      // 5) Expired item (expires_at in the past) triggers automatic chunk refresh.
      signedVersion = 3;
      expiresAtIso = '2026-12-03T13:00:00.000Z';
      fakeNow = DateTime.utc(2026, 12, 3, 12, 10, 0);

      final refreshed0 = await paginator.getItem(0);
      expect(
        refreshed0?.image?.selectFile(NeoSekaiImageStyle.large)?.url,
        contains('/img/v3/0.webp'),
      );
      expect(requestedChunks, hasLength(4));
      expect(requestedChunks.last, (start: 0, limit: 40));
    });
  });

  // ===========================================================================
  // 6. SettingsKeys, Service Persistence, Progress & MangaReaderRepository
  // ===========================================================================
  group('6. SettingsKeys, service persistence & progress', () {
    test('registers all 6 neosekai keys cleanly without altering manga or mangaServer groups', () {
      expect(SettingsKeys.byGroup(SettingGroup.manga), hasLength(8));
      expect(SettingsKeys.byGroup(SettingGroup.mangaServer), hasLength(3));

      final expectedKeys = <SettingKey<Object?>>{
        SettingsKeys.neosekaiEnabled,
        SettingsKeys.neosekaiBaseUrl,
        SettingsKeys.neosekaiMangaProgressMap,
        SettingsKeys.neosekaiNovelProgressMap,
        SettingsKeys.neosekaiNovelReaderPrefs,
        SettingsKeys.neosekaiAsmrProgressMap,
      };
      expect(SettingsKeys.byGroup(SettingGroup.neosekai).toSet(), equals(expectedKeys));
      expect(SettingsKeys.all, containsAll(expectedKeys));
    });

    test('NeoSekaiService persists config, validates URLs, and round-trips all progress & reader prefs', () async {
      final service = NeoSekaiService();
      addTearDown(service.dispose);

      expect(service.enabled, isTrue);
      expect(service.baseUrl, kNeoSekaiDefaultBaseUrl);

      await service.setEnabled(false);
      expect(service.enabled, isFalse);
      await service.setEnabled(true);
      expect(service.enabled, isTrue);

      await service.setBaseUrl('https://user:secret@mirror.neosek.ai/api/v1///');
      expect(service.baseUrl, 'https://mirror.neosek.ai/api/v1');

      await service.resetBaseUrl();
      expect(service.baseUrl, kNeoSekaiDefaultBaseUrl);

      for (final invalid in <String>[
        '',
        '   ',
        'ftp://api.neosek.ai/api/v1',
        'https://api.neosek.ai/api/v1?foo=bar',
        'https://api.neosek.ai/api/v1#section',
        'https://api.neosek.ai/api v1',
      ]) {
        await expectLater(
          service.setBaseUrl(invalid),
          throwsArgumentError,
          reason: 'Expected ArgumentError for "$invalid"',
        );
      }

      // Manga progress round-trip
      const mangaProg = NeoSekaiMangaProgress(
        workId: 232583,
        unitId: 653429,
        unitIndex: 0,
        unitTitle: 'Starpery Doll 2023.2.7',
        pageIndex: 42,
        totalPages: 1713,
        updatedAtMs: 1733200000000,
      );
      await service.saveMangaProgress(mangaProg);
      expect(service.getMangaProgress(232583), mangaProg);

      // Novel progress round-trip
      const novelProg = NeoSekaiNovelProgress(
        workId: 232616,
        unitId: 653426,
        unitIndex: 2,
        unitTitle: '第三卷',
        itemIndex: 4,
        scrollOffset: 1280.5,
        updatedAtMs: 1733200001000,
      );
      await service.saveNovelProgress(novelProg);
      expect(service.getNovelProgress(232616), novelProg);

      // Novel reader prefs round-trip
      const prefs = NeoSekaiNovelReaderPrefs(
        fontSize: 21.0,
        lineHeight: 1.9,
        theme: NeoSekaiNovelTheme.green,
        horizontalPadding: 28.0,
      );
      await service.saveNovelReaderPrefs(prefs);
      expect(service.getNovelReaderPrefs(), prefs);

      // ASMR progress round-trip
      const asmrProg = NeoSekaiAsmrProgress(
        workId: 191793,
        unitId: 429292,
        itemId: 17070597,
        itemIndex: 0,
        positionMs: 123450,
        durationMs: 894167,
        updatedAtMs: 1733200002000,
      );
      await service.saveAsmrProgress(asmrProg);
      expect(service.getAsmrProgress(191793, 429292), asmrProg);
      expect(service.getAsmrProgress(191793, 429293), isNull);

      // NeoSekaiMangaReaderRepository integrates cleanly with MangaRepository + NeoSekaiService
      final repo = NeoSekaiMangaReaderRepository(
        workId: 232583,
        units: const <NeoSekaiUnit>[
          NeoSekaiUnit(
            id: 653429,
            workId: 232583,
            sort: 0,
            title: 'Starpery Doll 2023.2.7',
            itemCount: 1713,
          ),
        ],
        service: service,
        delegate: MangaRepository(),
      );
      final readProgress = repo.getProgress('neosekai://232583');
      expect(readProgress?.chapterIndex, 0);
      expect(readProgress?.pageIndex, 42);
      expect(readProgress?.totalPages, 1713);

      await repo.saveProgress(
        'neosekai://232583',
        const MangaReadingProgress(
          chapterIndex: 0,
          pageIndex: 99,
          chapterTitle: 'Starpery Doll 2023.2.7',
          totalPages: 1713,
          updatedAtMs: 1733200005000,
        ),
      );
      expect(service.getMangaProgress(232583)?.pageIndex, 99);
    });
  });

  // ===========================================================================
  // 7. Widget Tests (loopback HTTP server serving real fixture JSONs)
  // ===========================================================================
  group('7. Widget integration', () {
    testWidgets('SettingsIndexPage renders NeoSekai 源 and coreModule resolves NeoSekaiService', (tester) async {
      tester.view.physicalSize = const Size(500, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ModularApp(
          module: coreModule,
          child: const MaterialApp(home: SettingsIndexPage()),
        ),
      );
      await tester.pumpAndSettle();

      final resolvedService = inject<NeoSekaiService>();
      addTearDown(resolvedService.dispose);
      expect(resolvedService, isNotNull);

      await tester.scrollUntilVisible(
        find.text('NeoSekai 源'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('NeoSekai 源'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _drainWidgetTreeAndHive(tester);
    });

    testWidgets('NeoSekaiSettingsPage toggles enabled, saves Base URL, tests connection & resets default', (tester) async {
      tester.view.physicalSize = const Size(640, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final facetsRaw = File('test/fixtures/neosekai/facets.json').readAsStringSync();
      String? lastUserAgent;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        lastUserAgent = req.headers.value(HttpHeaders.userAgentHeader);
        if (req.uri.path == '/api/v1/works/facets') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(facetsRaw);
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final service = NeoSekaiService();
      addTearDown(() async {
        service.dispose();
        await server.close(force: true);
      });

      await tester.pumpWidget(
        MaterialApp(home: NeoSekaiSettingsPage(service: service)),
      );
      await tester.pumpAndSettle();

      // 1) Toggle enabled switch off -> on
      expect(service.enabled, isTrue);
      await tester.tap(find.byType(Switch));
      await _pumpUntil(
        tester,
        () =>
            !service.enabled &&
            find.text('请先开启上方开关后再打开书库').evaluate().isNotEmpty,
      );
      expect(service.enabled, isFalse);
      expect(find.text('请先开启上方开关后再打开书库'), findsOneWidget);

      await tester.tap(find.byType(Switch));
      await _pumpUntil(
        tester,
        () =>
            service.enabled &&
            find.text('立即浏览 NeoSekai 漫画、小说与音声作品库').evaluate().isNotEmpty,
      );
      expect(service.enabled, isTrue);

      // 2) Enter custom Base URL & save
      final customUrl = 'http://127.0.0.1:${server.port}/api/v1';
      await tester.enterText(find.byType(TextFormField), customUrl);
      await tester.pump();
      await tester.tap(find.text('保存地址'));
      await _pumpUntil(
        tester,
        () =>
            service.baseUrl == customUrl &&
            find.text('保存地址').evaluate().isNotEmpty &&
            find.text('已保存 NeoSekai 接口地址').evaluate().isNotEmpty,
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(service.baseUrl, customUrl);

      // 3) Run connection test against loopback server
      await tester.tap(find.widgetWithText(FilledButton, '测试连接'));
      await _pumpUntil(
        tester,
        () => find.textContaining('30 个标签 / 5 种语言').evaluate().isNotEmpty,
      );
      expect(find.textContaining('可连接'), findsOneWidget);
      expect(find.textContaining(' ms'), findsOneWidget);
      expect(find.textContaining('30 个标签 / 5 种语言'), findsOneWidget);
      expect(lastUserAgent, kNeoSekaiUserAgent);

      // 4) Reset default URL
      await tester.tap(find.widgetWithText(OutlinedButton, '恢复默认'));
      await _pumpUntil(
        tester,
        () =>
            service.baseUrl == kNeoSekaiDefaultBaseUrl &&
            find.text('恢复默认').evaluate().isNotEmpty &&
            find.text(kNeoSekaiDefaultBaseUrl).evaluate().isNotEmpty,
      );
      expect(service.baseUrl, kNeoSekaiDefaultBaseUrl);
      expect(find.text(kNeoSekaiDefaultBaseUrl), findsOneWidget);
      expect(tester.takeException(), isNull);

      await _drainWidgetTreeAndHive(tester);
    });

    testWidgets('LibraryNeoSekaiView renders works_list, opens facets sheet & shows Cloudflare 403 error with Retry', (tester) async {
      tester.view.physicalSize = const Size(800, 1100);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var force403 = false;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final tinyImgUrl = 'http://127.0.0.1:${server.port}/media/tiny.png';
      final worksJson = jsonEncode(
        _rewriteFixtureUrlsForLoopback(
          _loadFixtureMap('works_list.json'),
          tinyImgUrl,
        ),
      );
      final facetsRaw = File('test/fixtures/neosekai/facets.json').readAsStringSync();

      server.listen((req) async {
        if (req.uri.path == '/media/tiny.png') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType('image', 'png')
            ..add(_tinyPngBytes);
          await req.response.close();
          return;
        }
        if (force403) {
          req.response
            ..statusCode = HttpStatus.forbidden
            ..write('<html>Cloudflare 403</html>');
          await req.response.close();
          return;
        }
        if (req.uri.path == '/api/v1/works') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(worksJson);
        } else if (req.uri.path == '/api/v1/works/facets') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(facetsRaw);
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final service = NeoSekaiService();
      addTearDown(() async {
        service.dispose();
        await server.close(force: true);
      });

      await tester.runAsync(() async {
        await service.setBaseUrl('http://127.0.0.1:${server.port}/api/v1');
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: LibraryNeoSekaiView(service: service)),
        ),
      );

      // 1) Works from works_list.json render cleanly.
      await _pumpUntil(
        tester,
        () =>
            find.text('TV动画《魔法姐妹露露与莉莉》原声带').evaluate().isNotEmpty &&
            find.text('Starpery Doll 2023.2.7').evaluate().isNotEmpty &&
            find.text('新世纪福音战士ANIMA').evaluate().isNotEmpty,
      );
      expect(find.text('TV动画《魔法姐妹露露与莉莉》原声带'), findsOneWidget);
      expect(find.text('Starpery Doll 2023.2.7'), findsOneWidget);
      expect(find.text('新世纪福音战士ANIMA'), findsOneWidget);

      // 2) Open facets filter sheet from facets.json.
      await tester.tap(find.widgetWithText(FilterChip, '筛选'));
      await _pumpUntil(
        tester,
        () =>
            find.text('筛选条件').evaluate().isNotEmpty &&
            find.text('中文 (92285)').evaluate().isNotEmpty,
      );
      // Let the adaptive bottom sheet post-frame callback & spring entrance
      // animation settle completely so bottom actions are on-screen.
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('筛选条件'), findsOneWidget);
      expect(find.text('中文 (92285)'), findsOneWidget);
      expect(find.text('日语 (78353)'), findsOneWidget);
      expect(find.text('内射/中出 (22120)'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, '应用'));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('筛选条件'), findsNothing);

      // 3) Return 403 and switch type chip to verify explicit Cloudflare 403 UI + Retry.
      force403 = true;
      await tester.tap(find.widgetWithText(ChoiceChip, '漫画'));
      await _pumpUntil(
        tester,
        () => find.textContaining('Cloudflare').evaluate().isNotEmpty,
      );
      expect(find.textContaining('Cloudflare'), findsOneWidget);
      // H5：403 现在按「未授权 / 无访问权限」状态渲染，状态码只出现在标题里，
      // 原始报文（含 HTTP 403）保留在正文详情行，因此 403 字样会出现两次。
      expect(find.text('无访问权限（403）'), findsOneWidget);
      expect(find.textContaining('403'), findsAtLeastNWidgets(1));
      expect(find.text('重试'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await _drainWidgetTreeAndHive(tester);
    });

    testWidgets('NeoSekaiWorkDetailPage renders work_detail.json & work_units.json metadata, tags & CTA', (tester) async {
      tester.view.physicalSize = const Size(900, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final tinyImgUrl = 'http://127.0.0.1:${server.port}/media/tiny.png';
      final workDetailJson = jsonEncode(
        _rewriteFixtureUrlsForLoopback(
          _loadFixtureMap('work_detail.json'),
          tinyImgUrl,
        ),
      );
      final workUnitsRaw =
          File('test/fixtures/neosekai/work_units.json').readAsStringSync();

      server.listen((req) async {
        if (req.uri.path == '/media/tiny.png') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType('image', 'png')
            ..add(_tinyPngBytes);
        } else if (req.uri.path == '/api/v1/works/232583') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(workDetailJson);
        } else if (req.uri.path == '/api/v1/works/232583/units') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(workUnitsRaw);
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final service = NeoSekaiService();
      addTearDown(() async {
        service.dispose();
        await server.close(force: true);
      });

      await tester.runAsync(() async {
        await service.setBaseUrl('http://127.0.0.1:${server.port}/api/v1');
      });

      await tester.pumpWidget(
        MaterialApp(
          home: NeoSekaiWorkDetailPage(
            args: const NeoSekaiWorkRouteArgs(workId: 232583),
            service: service,
          ),
        ),
      );

      await _pumpUntil(
        tester,
        () =>
            find.text('开始阅读').evaluate().isNotEmpty &&
            find.text('英雄联盟').evaluate().isNotEmpty,
      );

      expect(find.text('Starpery Doll 2023.2.7'), findsWidgets);
      expect(
        find.text('别名：Starpery Doll 2023.2.7 [starperydollus.com]'),
        findsOneWidget,
      );
      expect(find.text('原作'), findsOneWidget);
      expect(find.text('角色'), findsOneWidget);
      expect(find.text('女性'), findsOneWidget);
      expect(find.text('英雄联盟'), findsOneWidget);
      expect(find.text('萨勒芬妮（星籁歌姬）'), findsOneWidget);
      expect(find.text('1713 页'), findsWidgets);
      expect(find.text('开始阅读'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await _drainWidgetTreeAndHive(tester);
    });

    testWidgets('NeoSekaiNovelReaderPage renders text, switches theme to 护眼浅绿, adjusts font size & switches chapters', (tester) async {
      tester.view.physicalSize = const Size(700, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final base = 'http://127.0.0.1:${server.port}';

      server.listen((req) async {
        if (req.uri.path == '/api/v1/units/901') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, dynamic>{
                'code': 0,
                'message': 'success',
                'data': <String, dynamic>{
                  'unit': <String, dynamic>{
                    'id': 901,
                    'work_id': 232616,
                    'sort': 0,
                    'title': '第一章 启程',
                    'item_count': 2,
                  },
                  'prev': null,
                  'next': <String, dynamic>{
                    'id': 902,
                    'work_id': 232616,
                    'sort': 1,
                    'title': '第二章 归途',
                    'item_count': 1,
                  },
                },
              }),
            );
        } else if (req.uri.path == '/api/v1/units/901/items') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, dynamic>{
                'code': 0,
                'message': 'success',
                'data': <String, dynamic>{
                  'items': <Map<String, dynamic>>[
                    <String, dynamic>{
                      'id': 9101,
                      'unit_id': 901,
                      'index': 0,
                      'kind': 'text',
                      'text': '第一章内联正文第一段。',
                    },
                    <String, dynamic>{
                      'id': 9102,
                      'unit_id': 901,
                      'index': 1,
                      'kind': 'text',
                      'text': <String, dynamic>{
                        'file': <String, dynamic>{
                          'url': '$base/media/ch1_remote.txt',
                          'fallbacks': <String>[],
                          'expires_at': '2099-01-01T00:00:00Z',
                        },
                      },
                    },
                  ],
                  'total': 2,
                  'next_start': null,
                },
              }),
            );
        } else if (req.uri.path == '/media/ch1_remote.txt') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.text
            ..add(utf8.encode('第一章远程文本段落内容。'));
        } else if (req.uri.path == '/api/v1/units/902') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, dynamic>{
                'code': 0,
                'message': 'success',
                'data': <String, dynamic>{
                  'unit': <String, dynamic>{
                    'id': 902,
                    'work_id': 232616,
                    'sort': 1,
                    'title': '第二章 归途',
                    'item_count': 1,
                  },
                  'prev': <String, dynamic>{
                    'id': 901,
                    'work_id': 232616,
                    'sort': 0,
                    'title': '第一章 启程',
                    'item_count': 2,
                  },
                  'next': null,
                },
              }),
            );
        } else if (req.uri.path == '/api/v1/units/902/items') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, dynamic>{
                'code': 0,
                'message': 'success',
                'data': <String, dynamic>{
                  'items': <Map<String, dynamic>>[
                    <String, dynamic>{
                      'id': 9201,
                      'unit_id': 902,
                      'index': 0,
                      'kind': 'text',
                      'text': '第二章的全新篇章已经展开。',
                    },
                  ],
                  'total': 1,
                  'next_start': null,
                },
              }),
            );
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final service = NeoSekaiService();
      addTearDown(() async {
        service.dispose();
        await server.close(force: true);
      });

      await tester.runAsync(() async {
        await service.setBaseUrl('$base/api/v1');
      });

      const work = NeoSekaiWork(
        id: 232616,
        contentType: NeoSekaiContentType.novel,
        title: '新世纪福音战士ANIMA',
      );
      const units = <NeoSekaiUnit>[
        NeoSekaiUnit(id: 901, workId: 232616, sort: 0, title: '第一章 启程', itemCount: 2),
        NeoSekaiUnit(id: 902, workId: 232616, sort: 1, title: '第二章 归途', itemCount: 1),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: NeoSekaiNovelReaderPage(
            args: const NeoSekaiNovelReaderRouteArgs(
              work: work,
              units: units,
              initialUnitIndex: 0,
            ),
            service: service,
          ),
        ),
      );

      // 1) Both inline and remote novel items render.
      await _pumpUntil(
        tester,
        () =>
            find.text('第一章内联正文第一段。').evaluate().isNotEmpty &&
            find.text('第一章远程文本段落内容。').evaluate().isNotEmpty,
      );
      expect(find.text('第一章内联正文第一段。'), findsOneWidget);
      expect(find.text('第一章远程文本段落内容。'), findsOneWidget);

      // 2) Open typography settings, switch theme to 护眼浅绿 & increase font size.
      await tester.tap(find.byTooltip('排版与主题设置'));
      await tester.pumpAndSettle();
      expect(find.text('阅读排版与主题'), findsOneWidget);

      await tester.tap(find.text('护眼浅绿'));
      await _pumpUntil(
        tester,
        () => service.getNovelReaderPrefs().theme == NeoSekaiNovelTheme.green,
      );
      expect(service.getNovelReaderPrefs().theme, NeoSekaiNovelTheme.green);

      await tester.tap(find.text('A+'));
      await tester.pump();
      await tester.tap(find.text('A+'));
      await _pumpUntil(
        tester,
        () => service.getNovelReaderPrefs().fontSize == 20.0,
      );
      expect(find.text('20 pt'), findsOneWidget);
      expect(service.getNovelReaderPrefs().fontSize, 20.0);

      // Close typography sheet cleanly.
      Navigator.of(tester.element(find.text('阅读排版与主题'))).pop();
      await tester.pumpAndSettle();

      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.backgroundColor, const Color(0xFFE3EDCD));

      // 3) Switch to next chapter cleanly.
      await tester.tap(find.text('下一章').last);
      await _pumpUntil(
        tester,
        () => find.text('第二章的全新篇章已经展开。').evaluate().isNotEmpty,
      );
      expect(find.text('第二章的全新篇章已经展开。'), findsOneWidget);
      expect(find.text('第 2 / 2 章'), findsWidgets);
      expect(tester.takeException(), isNull);

      await _drainWidgetTreeAndHive(tester);
    });

    testWidgets('SearchPage with neosekaiService switches to NeoSekai source and displays search.json results', (tester) async {
      tester.view.physicalSize = const Size(900, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      String? receivedQuery;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final tinyImgUrl = 'http://127.0.0.1:${server.port}/media/tiny.png';
      final searchJson = jsonEncode(
        _rewriteFixtureUrlsForLoopback(
          _loadFixtureMap('search.json'),
          tinyImgUrl,
        ),
      );

      server.listen((req) async {
        if (req.uri.path == '/media/tiny.png') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType('image', 'png')
            ..add(_tinyPngBytes);
        } else if (req.uri.path == '/api/v1/search') {
          receivedQuery = req.uri.queryParameters['q'];
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(searchJson);
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final service = NeoSekaiService();
      addTearDown(() async {
        service.dispose();
        await server.close(force: true);
      });

      await tester.runAsync(() async {
        await service.setBaseUrl('http://127.0.0.1:${server.port}/api/v1');
      });

      final searchController = SearchPageController(
        CollectRepository(),
        SearchHistoryRepository(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: SearchPage(
            controller: searchController,
            neosekaiService: service,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch source to NeoSekai.
      expect(find.text('番剧'), findsOneWidget);
      expect(find.text('NeoSekai'), findsOneWidget);
      await tester.tap(find.text('NeoSekai'));
      await tester.pumpAndSettle();
      expect(find.text('输入关键词搜索 NeoSekai 漫画、小说与音声'), findsOneWidget);

      // Submit search query and verify search.json results display.
      await tester.enterText(find.byType(TextField), '巨乳');
      await tester.pump();
      await tester.tap(find.byTooltip('搜索'));

      await _pumpUntil(
        tester,
        () =>
            find.text('约 972 条结果').evaluate().isNotEmpty &&
            find
                .text(
                  '巨乳女戦士・土下座催眠「ちくしょうっ……アタシはお前の思い通りになんか、ならないからな……!」',
                )
                .evaluate()
                .isNotEmpty,
      );

      expect(receivedQuery, '巨乳');
      expect(find.text('约 972 条结果'), findsOneWidget);
      expect(
        find.text(
          '巨乳女戦士・土下座催眠「ちくしょうっ……アタシはお前の思い通りになんか、ならないからな……!」',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          '絶対に巨乳になれる育乳エステ〜AカップJKがおじさんチンポで性を知る話～【中出し/処女/ラブラブ】',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await _drainWidgetTreeAndHive(tester);
    });
  });
}
