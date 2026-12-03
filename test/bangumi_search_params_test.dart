import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/collect/collect_type.dart';
import 'package:kazumi/modules/search/search_history_module.dart';
import 'package:kazumi/pages/search/search_controller.dart';
import 'package:kazumi/pages/search/search_page.dart';
import 'package:kazumi/repositories/collect_repository.dart';
import 'package:kazumi/repositories/search_history_repository.dart';
import 'package:kazumi/request/apis/bangumi_api.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/bangumi_mirror_credentials.dart';
import 'package:kazumi/utils/search_parser.dart';
import 'package:logger/logger.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

void main() {
  group('BangumiApi.buildBangumiSearchParams', () {
    test('keeps default search params compatible', () {
      final params = BangumiApi.buildBangumiSearchParams('frieren');
      final filter = params['filter'] as Map<String, dynamic>;

      expect(params['keyword'], 'frieren');
      expect(params['sort'], 'heat');
      expect(filter['type'], [2]);
      expect(filter['tag'], isEmpty);
      expect(filter['rank'], [">=0", "<=99999"]);
      expect(filter['nsfw'], isFalse);
    });

    test('builds advanced filter params', () {
      final params = BangumiApi.buildBangumiSearchParams(
        'bocchi',
        tags: ['音乐', '漫画改'],
        sort: 'score',
        dateRange: const SearchDateRange(
          start: '2022-09-01',
          end: '2022-12-01',
        ),
        rankRange: const SearchIntRange(min: 1, max: 1000),
        scoreRange: const SearchDoubleRange(min: 8.0, max: 10.0),
        weekdays: const [6, 1],
      );
      final filter = params['filter'] as Map<String, dynamic>;

      expect(params['keyword'], 'bocchi');
      expect(params['sort'], 'score');
      expect(filter['tag'], ['音乐', '漫画改']);
      expect(filter['air_date'], [">=2022-09-01", "<2022-12-01"]);
      expect(filter['rank'], [">=1", "<=1000"]);
      expect(filter['rating'], [">=8.0", "<=10.0"]);
      expect(filter['air_weekday'], [1, 6]);
      expect(filter['nsfw'], isFalse);
    });
  });

  group('Bangumi search results and empty/error states', () {
    late Directory directory;
    late PathProviderPlatform originalPathProvider;
    late _MockSearchAdapter adapter;

    setUpAll(() async {
      Logger.level = Level.off;
      directory = await Directory.systemTemp.createTemp('kazumi_search_test_');
      originalPathProvider = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _TestPaths(directory.path);
      Hive.init(directory.path);
      await GStorage.init();
    });

    setUp(() async {
      resetBangumiMirrorCredentialsProviderForTesting();
      await GStorage.putSetting(SettingsKeys.bangumiAcceleration, 'direct');
      await GStorage.putSetting(SettingsKeys.enableBangumiProxy, false);
      await GStorage.putSetting(SettingsKeys.showRating, true);
      DioFactory.reset();
      adapter = _MockSearchAdapter();
      DioFactory.bangumiDio.httpClientAdapter.close();
      DioFactory.bangumiDio.httpClientAdapter = adapter;
    });

    tearDown(() {
      resetBangumiMirrorCredentialsProviderForTesting();
    });

    tearDownAll(() async {
      DioFactory.bangumiDio.close(force: true);
      DioFactory.reset();
      await Hive.close();
      PathProviderPlatform.instance = originalPathProvider;
      await directory.delete(recursive: true);
    });

    test('retains search results whose nameCn is empty when original name exists',
        () async {
      adapter.respond = (_) async => _jsonResponse({
            'data': [
              _subjectJson(id: 101, name: 'Raw Seasonal Anime', nameCn: ''),
              _subjectJson(id: 102, name: 'Bocchi the Rock!', nameCn: '孤独摇滚！'),
              _subjectJson(id: 103, name: '', nameCn: ''),
            ],
            'total': 3,
          });

      final page = await BangumiApi.bangumiSearch('raw');

      expect(page, isNotNull);
      expect(page!.rawCount, 3);
      expect(page.items.map((e) => e.id).toList(), [101, 102]);
      expect(page.items.first.name, 'Raw Seasonal Anime');
      expect(page.items.first.nameCn, 'Raw Seasonal Anime');
    });

    test('distinguishes genuine empty search results from request failure',
        () async {
      final controller = SearchPageController(
        _FakeCollectRepository(),
        _FakeSearchHistoryRepository(),
      );

      // Genuine empty result: API returns HTTP 200 with empty list.
      adapter.respond = (_) async => _jsonResponse({'data': [], 'total': 0});
      await controller.searchBangumi('不存在的冷门关键词', type: 'init');

      expect(controller.bangumiList, isEmpty);
      expect(controller.isLoading, isFalse);
      expect(controller.isTimeOut, isFalse);

      // Request failure: official API and unsigned mirror both fail.
      adapter.respond = (request) => throw DioException(
            requestOptions: request,
            type: DioExceptionType.connectionTimeout,
          );
      await controller.searchBangumi('网络异常关键词', type: 'init');

      expect(controller.bangumiList, isEmpty);
      expect(controller.isLoading, isFalse);
      expect(controller.isTimeOut, isTrue);
    });

    testWidgets(
      'SearchPage renders original name when nameCn is empty',
      (tester) async {
        final controller = SearchPageController(
          _FakeCollectRepository(),
          _FakeSearchHistoryRepository(),
        );
        adapter.respond = (_) async => _jsonResponse({
              'data': [
                _subjectJson(
                  id: 201,
                  name: 'Original Title Only',
                  nameCn: '',
                ),
              ],
              'total': 1,
            });

        await tester.pumpWidget(
          MaterialApp(
            home: SearchPage(
              controller: controller,
              initialQuery: 'Original',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Original Title Only'), findsOneWidget);

        // Also verify direct rendering if an item has empty nameCn in memory.
        controller.bangumiList
          ..clear()
          ..add(
            BangumiItem(
              id: 202,
              type: 2,
              name: 'Fallback Raw Title',
              nameCn: '',
              summary: '',
              airDate: '2026-10-01',
              airWeekday: 4,
              rank: 0,
              images: const {'large': ''},
              tags: const [],
              alias: const [],
              ratingScore: 0.0,
              votes: 0,
              votesCount: const [],
              info: '',
            ),
          );
        await tester.pump();

        expect(find.text('Fallback Raw Title'), findsOneWidget);
      },
    );

    testWidgets(
      'SearchPage shows empty state on genuine empty results and retry button on failure',
      (tester) async {
        final controller = SearchPageController(
          _FakeCollectRepository(),
          _FakeSearchHistoryRepository(),
        );

        // 1. Genuine empty result -> shows '没有找到番剧' without retry button.
        adapter.respond = (_) async => _jsonResponse({'data': [], 'total': 0});
        await tester.pumpWidget(
          MaterialApp(
            home: SearchPage(
              controller: controller,
              initialQuery: '完全没有结果的词',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('没有找到番剧'), findsOneWidget);
        expect(find.text('搜索失败，番剧条目接口没有响应'), findsNothing);
        expect(find.text('重试'), findsNothing);

        // 2. Network failure -> shows failure state with retry button, and tapping retry recovers.
        var shouldFail = true;
        adapter.respond = (request) async {
          if (shouldFail) {
            throw DioException(
              requestOptions: request,
              type: DioExceptionType.connectionTimeout,
            );
          }
          return _jsonResponse({
            'data': [
              _subjectJson(id: 301, name: 'Recovered Anime', nameCn: '重试成功番剧'),
            ],
            'total': 1,
          });
        };

        await tester.enterText(find.byType(SearchBar), '重试测试');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();

        expect(find.text('搜索失败，番剧条目接口没有响应'), findsOneWidget);
        expect(find.text('重试'), findsOneWidget);
        expect(find.text('没有找到番剧'), findsNothing);

        shouldFail = false;
        await tester.tap(find.text('重试'));
        await tester.pumpAndSettle();

        expect(find.text('重试成功番剧'), findsOneWidget);
        expect(find.text('搜索失败，番剧条目接口没有响应'), findsNothing);
      },
    );
  });
}

Map<String, dynamic> _subjectJson({
  required int id,
  required String name,
  required String nameCn,
}) =>
    {
      'id': id,
      'type': 2,
      'name': name,
      'name_cn': nameCn,
      'summary': '',
      'date': '2026-10-01',
      'rating': {'rank': 0, 'score': 8.2, 'total': 100},
      'images': {'large': ''},
      'tags': <dynamic>[],
    };

ResponseBody _jsonResponse(Object data, {int status = 200}) =>
    ResponseBody.fromString(
      jsonEncode(data),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );

class _MockSearchAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  Future<ResponseBody> Function(RequestOptions) respond =
      (_) async => _jsonResponse({'data': [], 'total': 0});

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requests.add(options);
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _FakeCollectRepository implements ICollectRepository {
  @override
  Set<int> getBangumiIdsByType(CollectType type) => <int>{};

  @override
  Set<int> getBangumiIdsByTypes(List<CollectType> types) => <int>{};

  @override
  bool getPrivateMode() => true;

  @override
  bool getTimelineNotShowAbandonedBangumis() => false;

  @override
  bool getTimelineNotShowWatchedBangumis() => false;

  @override
  bool getTimelineOnlyShowWatchingBangumis() => false;

  @override
  Future<void> updateTimelineNotShowAbandonedBangumis(bool value) async {}

  @override
  Future<void> updateTimelineNotShowWatchedBangumis(bool value) async {}

  @override
  Future<void> updateTimelineOnlyShowWatchingBangumis(bool value) async {}
}

class _FakeSearchHistoryRepository implements ISearchHistoryRepository {
  @override
  Future<void> clearAllHistories() async {}

  @override
  Future<void> deleteDuplicates(String keyword) async {}

  @override
  Future<void> deleteHistory(SearchHistory history) async {}

  @override
  Future<void> deleteOldest() async {}

  @override
  List<SearchHistory> getAllHistories() => <SearchHistory>[];

  @override
  bool isHistoryFull(int maxCount) => false;

  @override
  Future<bool> saveHistory(String keyword) async => true;
}
