import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/widget/network_failure_state.dart';
import 'package:kazumi/pages/bili/bili_home_page.dart';
import 'package:kazumi/pages/bili/bili_login_page.dart';
import 'package:kazumi/pages/bili/bili_search_page.dart';
import 'package:kazumi/pages/bili/bili_settings_page.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_formatters.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_qr_code.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_video_card.dart';
import 'package:kazumi/pages/settings/settings_search_index.dart';
import 'package:kazumi/repositories/bili_search_history_repository.dart';
import 'package:kazumi/repositories/search_history_repository.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_live.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_search.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:logger/logger.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _InMemoryBiliCredentialStore implements BiliCredentialStore {
  BiliCredentials credentials = BiliCredentials.empty;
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

class _FakeBiliSearchHistoryRepository implements BiliSearchHistoryRepository {
  final List<String> _items = [];

  @override
  List<String> getAllHistories() => List.of(_items);

  @override
  Future<void> saveHistory(String keyword) async {
    _items.remove(keyword);
    _items.insert(0, keyword);
  }

  @override
  Future<void> deleteHistory(String keyword) async {
    _items.remove(keyword);
  }

  @override
  Future<void> clearAllHistories() async {
    _items.clear();
  }

}

class _FakeBiliSearchService extends BiliSearchService {
  _FakeBiliSearchService() : super(BiliClient());

  Future<List<BiliVideoSummary>> Function(int page)? onRecommend;
  Future<List<BiliVideoSummary>> Function(int page)? onPopular;
  Future<BiliSearchPage<BiliVideoSummary>> Function(String keyword, int page)?
      onSearchVideos;
  Future<BiliSearchPage<BiliBangumiSummary>> Function(String keyword, int page)?
      onSearchBangumi;
  Future<BiliSearchPage<BiliUserSearchItem>> Function(String keyword, int page)?
      onSearchUsers;
  Future<BiliSearchPage<BiliLiveRoom>> Function(String keyword, int page)?
      onSearchLive;

  int recommendCalls = 0;
  int popularCalls = 0;
  final List<int> recommendPages = <int>[];

  @override
  Future<List<BiliVideoSummary>> fetchRecommendFeed({
    int page = 1,
    int pageSize = 12,
    bool fallbackToPopular = true,
    CancelToken? cancelToken,
  }) async {
    recommendCalls++;
    recommendPages.add(page);
    if (onRecommend != null) {
      return onRecommend!(page);
    }
    return const <BiliVideoSummary>[];
  }

  @override
  Future<List<BiliVideoSummary>> fetchPopularVideos({
    int page = 1,
    int pageSize = 20,
    CancelToken? cancelToken,
  }) async {
    popularCalls++;
    if (onPopular != null) {
      return onPopular!(page);
    }
    return const <BiliVideoSummary>[];
  }

  @override
  Future<BiliSearchPage<BiliVideoSummary>> searchVideos(
    String keyword, {
    int page = 1,
    int pageSize = 20,
    String order = 'totalrank',
    CancelToken? cancelToken,
  }) async {
    if (onSearchVideos != null) {
      return onSearchVideos!(keyword, page);
    }
    return const BiliSearchPage<BiliVideoSummary>(
      items: <BiliVideoSummary>[],
      page: 1,
      pageSize: 20,
      numResults: 0,
      numPages: 0,
    );
  }

  @override
  Future<BiliSearchPage<BiliBangumiSummary>> searchBangumi(
    String keyword, {
    int page = 1,
    int pageSize = 20,
    CancelToken? cancelToken,
  }) async {
    if (onSearchBangumi != null) {
      return onSearchBangumi!(keyword, page);
    }
    return const BiliSearchPage<BiliBangumiSummary>(
      items: <BiliBangumiSummary>[],
      page: 1,
      pageSize: 20,
      numResults: 0,
      numPages: 0,
    );
  }

  @override
  Future<BiliSearchPage<BiliUserSearchItem>> searchUsers(
    String keyword, {
    int page = 1,
    int pageSize = 20,
    CancelToken? cancelToken,
  }) async {
    if (onSearchUsers != null) {
      return onSearchUsers!(keyword, page);
    }
    return const BiliSearchPage<BiliUserSearchItem>(
      items: <BiliUserSearchItem>[],
      page: 1,
      pageSize: 20,
      numResults: 0,
      numPages: 0,
    );
  }

  @override
  Future<BiliSearchPage<BiliLiveRoom>> searchLiveRooms(
    String keyword, {
    int page = 1,
    int pageSize = 20,
    CancelToken? cancelToken,
  }) async {
    if (onSearchLive != null) {
      return onSearchLive!(keyword, page);
    }
    return const BiliSearchPage<BiliLiveRoom>(
      items: <BiliLiveRoom>[],
      page: 1,
      pageSize: 20,
      numResults: 0,
      numPages: 0,
    );
  }
}

class _FakeBiliLiveService extends BiliLiveService {
  _FakeBiliLiveService() : super(BiliClient());

  Future<List<BiliLiveRoom>> Function(int page)? onLiveRooms;
  int liveCalls = 0;

  @override
  Future<List<BiliLiveRoom>> fetchLiveRooms({
    int parentAreaId = 0,
    int areaId = 0,
    int page = 1,
    int pageSize = 20,
    String sortType = 'online',
    CancelToken? cancelToken,
  }) async {
    liveCalls++;
    if (onLiveRooms != null) {
      return onLiveRooms!(page);
    }
    return const <BiliLiveRoom>[];
  }
}

class _FakeBiliAuthService extends BiliAuthService {
  _FakeBiliAuthService({
    required this.memoryStore,
  }) : super(store: memoryStore);

  static const String _qrUrlPrefix =
      'https://passport.bilibili.com/h5-app/passport/login/scan?navhide=1&qrcode_key=';

  final _InMemoryBiliCredentialStore memoryStore;
  final List<BiliQrPollResult> pollScript = <BiliQrPollResult>[];

  int generateCalls = 0;
  int pollCalls = 0;
  bool shouldFailGenerate = false;

  @override
  Future<BiliQrCodeSession> generateQrCode({CancelToken? cancelToken}) async {
    generateCalls++;
    if (shouldFailGenerate) {
      throw const BiliException(
        kind: BiliErrorKind.network,
        message: '网络连接超时，无法获取二维码',
      );
    }
    final key = '0123456789abcdef0123456789abcde$generateCalls';
    return BiliQrCodeSession(
      url: '$_qrUrlPrefix$key&from=',
      qrcodeKey: key,
      createdAt: DateTime(2026, 12, 9),
    );
  }

  @override
  Future<BiliQrPollResult> pollQrCode(
    String qrcodeKey, {
    CancelToken? cancelToken,
  }) async {
    pollCalls++;
    if (pollScript.isEmpty) {
      return const BiliQrPollResult(
        status: BiliQrLoginStatus.waiting,
        code: BiliAuthService.qrCodeWaiting,
        message: '请使用哔哩哔哩 App 扫码登录',
      );
    }
    final next = pollScript.removeAt(0);
    if (next.status == BiliQrLoginStatus.confirmed) {
      final creds = next.credentials ??
          const BiliCredentials(
            sessdata: 'FAKE_SESSDATA_99887766',
            biliJct: 'FAKE_JCT_55443322',
            dedeUserId: '10086001',
            dedeUserIdCkMd5: 'FAKE_CKMD5_11223344',
            buvid3: 'FAKE_BUVID3_AABBCC',
          );
      await memoryStore.writeCredentials(creds);
      if (next.userInfo != null) {
        await memoryStore.writeCachedUserInfo(next.userInfo);
      }
      reloadFromStore();
    }
    return next;
  }
}

BiliVideoSummary _makeVideo(int index, {String prefix = '测试视频'}) {
  return BiliVideoSummary(
    aid: 10000 + index,
    bvid: 'BV1Test000$index',
    title: '$prefix #$index',
    cover: '',
    duration: 125 + index,
    pubdate: 1700000000,
    owner: BiliOwner(mid: 2000 + index, name: 'UP主$index'),
    stat: BiliVideoStat(view: 15000 + index * 100, danmaku: 320 + index),
  );
}

BiliLiveRoom _makeLiveRoom(int index) {
  return BiliLiveRoom(
    roomId: 9000 + index,
    uid: 5000 + index,
    uname: '主播$index',
    title: '直播间标题 #$index',
    cover: '',
    areaName: '虚拟主播',
    online: 24500 + index * 10,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late PathProviderPlatform originalPathProvider;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('kazumi_bili_batch3a_');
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
      } on FileSystemException {
        if (attempt == 4) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  setUp(() async {
    await GStorage.putSetting(SettingsKeys.featureCapsuleAppBar, false);
    await GStorage.putSetting(SettingsKeys.biliShowLiveEntry, true);
    await GStorage.putSetting(SettingsKeys.biliMaxQuality, 0);
    await GStorage.putSetting(SettingsKeys.biliUseDanmaku, true);
    await GStorage.putSetting(SettingsKeys.privateMode, false);
  });

  group('1. Pure-Dart QR encoder & formatters', () {
    test('encodes Bilibili login URL into valid ISO/IEC 18004 QR matrix', () {
      const sampleUrl =
          'https://passport.bilibili.com/h5-app/passport/login/scan?navhide=1&qrcode_key=0123456789abcdef0123456789abcdef&from=';
      final matrix = BiliQrMatrix.encodeText(sampleUrl);

      expect(matrix.version, inInclusiveRange(5, 8));
      expect(matrix.size, 17 + 4 * matrix.version);
      expect(matrix.modules.length, matrix.size * matrix.size);

      // 三个 7x7 定位图形角点与中心均为深色，且与数据区有 1 模块白边。
      expect(matrix.isDark(0, 0), isTrue);
      expect(matrix.isDark(3, 3), isTrue);
      expect(matrix.isDark(1, 1), isFalse);
      expect(matrix.isDark(matrix.size - 1, 0), isTrue);
      expect(matrix.isDark(0, matrix.size - 1), isTrue);
      expect(matrix.isDark(7, 0), isFalse);
      expect(matrix.isDark(0, 7), isFalse);

      // 第 6 行/列定时图形黑白交替，固定深色模块 (8, size - 8) 为深色。
      for (var i = 8; i < matrix.size - 8; i++) {
        expect(matrix.isDark(i, 6), i.isEven);
        expect(matrix.isDark(6, i), i.isEven);
      }
      expect(matrix.isDark(8, matrix.size - 8), isTrue);
    });

    test('formats Bili counts and durations cleanly', () {
      expect(formatBiliCount(999), '999');
      expect(formatBiliCount(12500), '1.3万');
      expect(formatBiliCount(150000000), '1.5亿');
      expect(formatBiliDuration(65), '01:05');
      expect(formatBiliDuration(3661), '1:01:01');
    });
  });

  group('2. BiliHomePage widget tests', () {
    for (final loggedIn in [false, true]) {
      for (final topInset in [0.0, 44.0]) {
        testWidgets(
          'capsule home lays out session, shortcuts and feed at 360dp/1.3x '
          '(loggedIn: $loggedIn, topInset: $topInset)',
          (tester) async {
            await tester.runAsync(() async {
              await GStorage.putSetting(
                SettingsKeys.featureCapsuleAppBar,
                true,
              );
            });
            tester.view.physicalSize = const Size(360, 800);
            tester.view.devicePixelRatio = 1;
            tester.view.padding = FakeViewPadding(top: topInset);
            tester.view.viewPadding = FakeViewPadding(top: topInset);
            tester.platformDispatcher.textScaleFactorTestValue = 1.3;
            addTearDown(tester.view.reset);
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );

            final store = _InMemoryBiliCredentialStore();
            if (loggedIn) {
              store.credentials = const BiliCredentials(
                sessdata: 'test-session',
                biliJct: 'test-csrf',
                dedeUserId: '123',
              );
              store.cachedUser = const BiliUserInfo(
                mid: 123,
                uname: 'TEPPER · 很长的测试账号名称 · 很长的测试账号名称',
                face: '',
                level: 6,
                isLogin: true,
                vipType: 2,
                vipStatus: 1,
                vipLabel: '年度大会员',
              );
            }
            final auth = _FakeBiliAuthService(memoryStore: store);
            addTearDown(auth.dispose);
            await tester.pumpWidget(
              MaterialApp(
                home: BiliHomePage(
                  authService: auth,
                  searchService: _FakeBiliSearchService()
                    ..onRecommend = (_) async => [_makeVideo(1)],
                  liveService: _FakeBiliLiveService(),
                  autoValidateSession: false,
                  showLiveEntry: true,
                ),
              ),
            );
            await tester.pumpAndSettle();

            final toolbar = tester.getRect(find.byType(SysAppBar));
            final card = tester.getRect(
              find.byKey(
                ValueKey(
                  loggedIn ? 'bili_home_account_bar' : 'bili_home_login_prompt',
                ),
              ),
            );
            final grid = tester.getRect(find.byType(BiliVideoCard));
            expect(find.byType(CapsuleAppBar), findsOneWidget);
            expect(toolbar.top, topInset > 0 ? topInset : 16);
            expect(card.top, greaterThan(toolbar.bottom));
            for (final label in ['历史', '稍后再看', '动态']) {
              final shortcut = tester.getRect(
                find.widgetWithText(TextButton, label),
              );
              expect(shortcut.top, greaterThanOrEqualTo(card.bottom));
              for (final tab in ['推荐', '热门', '直播', 'B 站设置']) {
                final section = tester.getRect(
                  tab == 'B 站设置'
                      ? find.byKey(const ValueKey('bili_home_settings_chip'))
                      : find.widgetWithText(ChoiceChip, tab),
                );
                expect(section.top, greaterThanOrEqualTo(shortcut.bottom));
                expect(section.bottom, lessThanOrEqualTo(grid.top));
                expect(section.right, lessThanOrEqualTo(360));
              }
            }
            await tester.pumpWidget(const SizedBox.shrink());
          },
        );
      }
    }

    testWidgets(
      'shows skeleton while loading, renders video cards using NetworkImgLayer, and shows guest login prompt',
      (tester) async {
        tester.view.physicalSize = const Size(420, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final completer = Completer<List<BiliVideoSummary>>();
        final searchService = _FakeBiliSearchService()
          ..onRecommend = (_) => completer.future;
        final liveService = _FakeBiliLiveService();
        final authService = _FakeBiliAuthService(
          memoryStore: _InMemoryBiliCredentialStore(),
        );
        var loginTapped = false;
        var settingsTapped = false;

        await tester.pumpWidget(
          MaterialApp(
            home: BiliHomePage(
              authService: authService,
              searchService: searchService,
              liveService: liveService,
              autoValidateSession: false,
              onOpenLogin: () => loginTapped = true,
              onOpenSettings: () => settingsTapped = true,
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(
          find.byKey(const ValueKey<String>('bili_home_skeleton_recommend')),
          findsOneWidget,
        );
        expect(find.text('未登录 · 去登录'), findsOneWidget);

        completer.complete([_makeVideo(1), _makeVideo(2)]);
        await tester.pumpAndSettle();

        expect(find.byType(BiliVideoCard), findsNWidgets(2));
        expect(find.byType(NetworkImgLayer), findsNWidgets(2));
        expect(find.text('测试视频 #1'), findsOneWidget);
        expect(find.text('UP主1'), findsOneWidget);

        await tester.tap(find.text('未登录 · 去登录'));
        await tester.pump();
        expect(loginTapped, isTrue);

        await tester.tap(
          find.byKey(const ValueKey<String>('bili_home_settings_chip')),
        );
        await tester.pump();
        expect(settingsTapped, isTrue);
      },
    );

    testWidgets('shows empty state when feed returns empty list', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(420, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final searchService = _FakeBiliSearchService()
        ..onRecommend = (_) async => const <BiliVideoSummary>[];
      final authService = _FakeBiliAuthService(
        memoryStore: _InMemoryBiliCredentialStore(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: BiliHomePage(
            authService: authService,
            searchService: searchService,
            liveService: _FakeBiliLiveService(),
            autoValidateSession: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('bili_home_empty_recommend')),
        findsOneWidget,
      );
      expect(find.byType(NetworkEmptyState), findsOneWidget);
      expect(find.text('暂无视频内容'), findsOneWidget);
    });

    testWidgets('shows error state and recovers after tapping retry', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(420, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var shouldFail = true;
      final searchService = _FakeBiliSearchService()
        ..onRecommend = (_) async {
          if (shouldFail) {
            throw const BiliException(
              kind: BiliErrorKind.network,
              message: '弱网连接超时',
            );
          }
          return [_makeVideo(7, prefix: '重试成功视频')];
        };
      final authService = _FakeBiliAuthService(
        memoryStore: _InMemoryBiliCredentialStore(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: BiliHomePage(
            authService: authService,
            searchService: searchService,
            liveService: _FakeBiliLiveService(),
            autoValidateSession: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(NetworkFailureView), findsOneWidget);
      expect(searchService.recommendCalls, 1);

      shouldFail = false;
      await tester.tap(find.text('重新检测'));
      await tester.pumpAndSettle();

      expect(searchService.recommendCalls, 2);
      expect(find.text('重试成功视频 #7'), findsOneWidget);
    });

    testWidgets(
      'triggers load-more once on reaching bottom and switches sections + hides live when disabled',
      (tester) async {
        tester.view.physicalSize = const Size(420, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final searchService = _FakeBiliSearchService()
          ..onRecommend = (page) async {
            if (page == 1) {
              return List<BiliVideoSummary>.generate(
                10,
                (i) => _makeVideo(i + 1),
              );
            }
            return List<BiliVideoSummary>.generate(
              4,
              (i) => _makeVideo(100 + i, prefix: '第二页视频'),
            );
          }
          ..onPopular = (_) async => [_makeVideo(901, prefix: '热门视频')];
        final liveService = _FakeBiliLiveService()
          ..onLiveRooms = (_) async => [_makeLiveRoom(1)];
        final authService = _FakeBiliAuthService(
          memoryStore: _InMemoryBiliCredentialStore(),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: BiliHomePage(
              authService: authService,
              searchService: searchService,
              liveService: liveService,
              autoValidateSession: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(searchService.recommendPages, [1]);

        // 滑动到底部应仅触发一次下一页加载（page=2）。
        final scrollable = find.byKey(
          const ValueKey<String>('bili_home_scroll_recommend'),
        );
        await tester.drag(scrollable, const Offset(0, -1400));
        await tester.pumpAndSettle();

        expect(searchService.recommendPages, [1, 2]);
        expect(find.text('第二页视频 #100'), findsOneWidget);

        // 切到「热门」与「直播」。
        await tester.tap(
          find.byKey(const ValueKey<String>('bili_home_tab_popular')),
        );
        await tester.pumpAndSettle();
        expect(searchService.popularCalls, 1);
        expect(find.text('热门视频 #901'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey<String>('bili_home_tab_live')),
        );
        await tester.pumpAndSettle();
        expect(liveService.liveCalls, 1);
        expect(find.byType(BiliLiveRoomCard), findsOneWidget);

        // 关闭首页直播入口后，「直播」分区应隐藏。
        await tester.runAsync(() async {
          await GStorage.putSetting(SettingsKeys.biliShowLiveEntry, false);
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('bili_home_tab_live')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'lazy list performance: first screen builds strictly fewer cards than total items',
      (tester) async {
        tester.view.physicalSize = const Size(420, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const totalItems = 80;
        final searchService = _FakeBiliSearchService()
          ..onRecommend = (_) async => List<BiliVideoSummary>.generate(
                totalItems,
                (i) => _makeVideo(i + 1),
              );
        final authService = _FakeBiliAuthService(
          memoryStore: _InMemoryBiliCredentialStore(),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: BiliHomePage(
              authService: authService,
              searchService: searchService,
              liveService: _FakeBiliLiveService(),
              autoValidateSession: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final builtCount = tester.widgetList(find.byType(BiliVideoCard)).length;
        expect(builtCount, greaterThan(0));
        expect(builtCount, lessThan(totalItems));
      },
    );
  });

  group('3. BiliSearchPage widget tests', () {
    test('B 站历史独立读写、去重及清空，保留原共用历史', () async {
      final bangumi = SearchHistoryRepository();
      final bili = BiliSearchHistoryRepository();
      await bangumi.clearAllHistories();
      await bili.clearAllHistories();
      addTearDown(bangumi.clearAllHistories);
      addTearDown(bili.clearAllHistories);

      await bangumi.saveHistory('旧共用历史');
      expect(bili.getAllHistories(), isEmpty);

      await bili.saveHistory('B站历史');
      await bili.saveHistory('第二条');
      await bili.saveHistory(' B站历史 ');
      expect(GStorage.getStringListSettingByName('biliSearchHistory'), [
        'B站历史',
        '第二条',
      ]);
      expect(bangumi.getAllHistories().map((history) => history.keyword), [
        '旧共用历史',
      ]);

      await bili.deleteHistory('第二条');
      expect(bili.getAllHistories(), ['B站历史']);
      await bili.clearAllHistories();
      expect(bili.getAllHistories(), isEmpty);
      expect(bangumi.getAllHistories().single.keyword, '旧共用历史');

      await bili.saveHistory('仍在B站');
      await bangumi.clearAllHistories();
      expect(bili.getAllHistories(), ['仍在B站']);
    });

    testWidgets(
      'submits keyword, saves & clicks history, switches all 4 tabs, and handles lazy rendering',
      (tester) async {
        tester.view.physicalSize = const Size(420, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final historyRepo = _FakeBiliSearchHistoryRepository();
        await historyRepo.saveHistory('旧历史关键词');

        final videoQueries = <String>[];
        final searchService = _FakeBiliSearchService()
          ..onSearchVideos = (kw, page) async {
            videoQueries.add(kw);
            return BiliSearchPage<BiliVideoSummary>(
              items: List<BiliVideoSummary>.generate(
                40,
                (i) => _makeVideo(i + 1, prefix: '$kw-视频'),
              ),
              page: page,
              pageSize: 40,
              numResults: 40,
              numPages: 1,
            );
          }
          ..onSearchBangumi = (kw, page) async {
            return BiliSearchPage<BiliBangumiSummary>(
              items: [
                BiliBangumiSummary(
                  seasonId: 3001,
                  mediaId: 3001,
                  title: '$kw-番剧结果',
                  cover: '',
                  areas: '日本',
                  styles: '奇幻',
                  score: 9.8,
                  indexShow: '全12话',
                ),
              ],
              page: 1,
              pageSize: 20,
              numResults: 1,
              numPages: 1,
            );
          }
          ..onSearchUsers = (kw, page) async {
            return BiliSearchPage<BiliUserSearchItem>(
              items: [
                BiliUserSearchItem(
                  mid: 888,
                  uname: '$kw-UP主',
                  face: '',
                  fans: 52000,
                  videos: 42,
                  level: 6,
                ),
              ],
              page: 1,
              pageSize: 20,
              numResults: 1,
              numPages: 1,
            );
          }
          ..onSearchLive = (kw, page) async {
            return BiliSearchPage<BiliLiveRoom>(
              items: [_makeLiveRoom(8)],
              page: 1,
              pageSize: 20,
              numResults: 1,
              numPages: 1,
            );
          };

        final authService = _FakeBiliAuthService(
          memoryStore: _InMemoryBiliCredentialStore(),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: BiliSearchScreen(
              authService: authService,
              searchService: searchService,
              biliHistoryRepository: historyRepo,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final input = find.byKey(const ValueKey<String>('bili_search_input'));
        expect(tester.widget<TextField>(input).focusNode!.hasFocus, isTrue);
        expect(tester.testTextInput.isVisible, isTrue);
        expect(videoQueries, isEmpty);
        expect(find.text('旧历史关键词'), findsOneWidget);

        await tester.enterText(input, '孤独摇滚');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(videoQueries, ['孤独摇滚']);
        expect(find.text('孤独摇滚-视频 #1'), findsOneWidget);

        // 重复提交同一个词仍会搜索，历史里只保留一条。
        await tester.tap(
          find.byKey(const ValueKey<String>('bili_search_submit')),
        );
        await tester.pumpAndSettle();

        expect(videoQueries, ['孤独摇滚', '孤独摇滚']);
        expect(historyRepo.getAllHistories(), ['孤独摇滚', '旧历史关键词']);
        expect(find.text('孤独摇滚-视频 #1'), findsOneWidget);

        // 性能断言：40 条搜索结果首屏懒加载，不一次构建全部条目。
        final builtTiles = tester.widgetList(find.byType(NetworkImgLayer)).length;
        expect(builtTiles, greaterThan(0));
        expect(builtTiles, lessThan(40));

        // 切换番剧 / 用户 / 直播 Tab
        await tester.tap(
          find.byKey(const ValueKey<String>('bili_search_tab_bangumi')),
        );
        await tester.pumpAndSettle();
        expect(find.text('孤独摇滚-番剧结果'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey<String>('bili_search_tab_user')),
        );
        await tester.pumpAndSettle();
        expect(find.text('孤独摇滚-UP主'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey<String>('bili_search_tab_live')),
        );
        await tester.pumpAndSettle();
        expect(find.text('直播间标题 #8'), findsOneWidget);

        // 清空输入框回到历史页，点击历史记录重新搜索
        await tester.tap(
          find.byKey(const ValueKey<String>('bili_search_clear')),
        );
        await tester.pumpAndSettle();
        expect(find.text('旧历史关键词'), findsOneWidget);

        await tester.tap(find.text('旧历史关键词'));
        await tester.pumpAndSettle();
        expect(find.text('直播间标题 #8'), findsOneWidget);
      },
    );

    testWidgets('search error state supports retry and empty state renders cleanly', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(420, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var failFirst = true;
      final queries = <String>[];
      final searchService = _FakeBiliSearchService()
        ..onSearchVideos = (kw, page) async {
          queries.add(kw);
          if (failFirst) {
            throw const BiliException(
              kind: BiliErrorKind.network,
              message: '搜索超时',
            );
          }
          return const BiliSearchPage<BiliVideoSummary>(
            items: <BiliVideoSummary>[],
            page: 1,
            pageSize: 20,
            numResults: 0,
            numPages: 0,
          );
        };

      await tester.pumpWidget(
        MaterialApp(
          home: BiliSearchScreen(
            authService: _FakeBiliAuthService(
              memoryStore: _InMemoryBiliCredentialStore(),
            ),
            searchService: searchService,
            biliHistoryRepository: _FakeBiliSearchHistoryRepository(),
            initialQuery: ' 初始关键词 ',
          ),
        ),
      );
      await tester.pumpAndSettle();

      final input = tester.widget<TextField>(
        find.byKey(const ValueKey<String>('bili_search_input')),
      );
      expect(input.controller!.text, '初始关键词');
      expect(input.focusNode!.hasFocus, isTrue);
      expect(queries, ['初始关键词']);
      expect(find.byType(NetworkFailureView), findsOneWidget);

      failFirst = false;
      await tester.tap(find.text('重新检测'));
      await tester.pumpAndSettle();

      expect(find.byType(NetworkEmptyState), findsOneWidget);
      expect(find.text('未找到相关视频'), findsOneWidget);
    });
  });

  group('4. BiliLoginPage 4-state machine, persistence, logout & secret hygiene', () {
    testWidgets(
      'transitions waiting -> scanned -> confirmed, writes cookies, displays VIP profile, and logs out cleanly',
      (tester) async {
        tester.view.physicalSize = const Size(420, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final capturedLogs = <String>[];
        void logListener(OutputEvent event) {
          capturedLogs.addAll(event.lines);
        }
        Logger.addOutputListener(logListener);
        addTearDown(() => Logger.removeOutputListener(logListener));

        final store = _InMemoryBiliCredentialStore();
        final authService = _FakeBiliAuthService(memoryStore: store);
        const testUser = BiliUserInfo(
          mid: 10086001,
          uname: '阿B测试号',
          face: '',
          level: 6,
          isLogin: true,
          vipType: 2,
          vipStatus: 1,
          vipLabel: '年度大会员',
        );
        authService.pollScript.addAll([
          const BiliQrPollResult(
            status: BiliQrLoginStatus.scanned,
            code: BiliAuthService.qrCodeScanned,
            message: '已扫码，请在手机端确认登录',
          ),
          const BiliQrPollResult(
            status: BiliQrLoginStatus.confirmed,
            code: BiliAuthService.qrCodeSuccess,
            message: '登录成功',
            userInfo: testUser,
          ),
        ]);

        await tester.pumpWidget(
          MaterialApp(
            home: BiliLoginPage(
              authService: authService,
              pollInterval: const Duration(milliseconds: 50),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        // 1. 等待扫码 + 渲染二维码
        expect(find.text('等待扫码'), findsOneWidget);
        expect(find.byType(BiliQrCodeView), findsOneWidget);

        // 2. 轮询一次 → 已扫码待确认
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.text('已扫码待确认'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('bili_login_scanned_overlay')),
          findsOneWidget,
        );

        // 3. 再轮询一次 → 登录成功，写入凭据并展示头像、昵称、大会员标识
        await tester.pump(const Duration(milliseconds: 60));
        await tester.pumpAndSettle();

        expect(store.credentials.isLoggedIn, isTrue);
        expect(store.credentials.sessdata, 'FAKE_SESSDATA_99887766');
        expect(find.text('登录成功'), findsOneWidget);
        expect(find.text('阿B测试号'), findsOneWidget);
        expect(find.text('年度大会员'), findsOneWidget);
        expect(find.byType(NetworkImgLayer), findsOneWidget);

        // 4. 退出登录 → 清理凭据并回到未登录扫码态
        await tester.tap(
          find.byKey(const ValueKey<String>('bili_login_logout_button')),
        );
        await tester.pump();
        await tester.pump();

        expect(authService.isLoggedIn, isFalse);
        expect(store.credentials.sessdata, isEmpty);
        expect(find.text('等待扫码'), findsOneWidget);

        // 5. 安全断言：日志绝不泄露任何 Cookie 原文
        final allLogs = capturedLogs.join('\n');
        expect(allLogs, isNot(contains('FAKE_SESSDATA_99887766')));
        expect(allLogs, isNot(contains('FAKE_JCT_55443322')));
        expect(allLogs, isNot(contains('FAKE_CKMD5_11223344')));
        // 同时确认 KazumiLogger 可正常写入而不泄露敏感字段
        KazumiLogger().i('BiliBatch3A test done');
      },
    );

    testWidgets('expired QR state stops polling and clicking refresh restarts waiting state', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = _InMemoryBiliCredentialStore();
      final authService = _FakeBiliAuthService(memoryStore: store);
      authService.pollScript.add(
        const BiliQrPollResult(
          status: BiliQrLoginStatus.expired,
          code: BiliAuthService.qrCodeExpired,
          message: '二维码已过期，请点击刷新',
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: BiliLoginPage(
            authService: authService,
            pollInterval: const Duration(milliseconds: 50),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(authService.generateCalls, 1);

      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('二维码已过期'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('bili_login_expired_overlay')),
        findsOneWidget,
      );

      final pollsAfterExpired = authService.pollCalls;
      await tester.pump(const Duration(milliseconds: 150));
      expect(authService.pollCalls, pollsAfterExpired);

      // 点击遮罩刷新二维码 → 重新申请二维码并回到等待扫码
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_login_expired_overlay')),
      );
      await tester.pump();
      await tester.pump();

      expect(authService.generateCalls, 2);
      expect(find.text('等待扫码'), findsOneWidget);
    });
  });

  group('5. BiliSettingsPage controls & quality gate', () {
    testWidgets('toggles live entry / danmaku and enforces guest quality restrictions', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = _InMemoryBiliCredentialStore();
      final authService = _FakeBiliAuthService(memoryStore: store);
      var openedLogin = false;

      await tester.pumpWidget(
        MaterialApp(
          home: BiliSettingsPage(
            authService: authService,
            onOpenLogin: () => openedLogin = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('未登录'), findsOneWidget);
      expect(find.text('扫码登录'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey<String>('bili_settings_login_tile')),
      );
      await tester.pump();
      expect(openedLogin, isTrue);

      // 切换「在首页显示直播入口」开关并持久化（在真实异步区触发 Hive 写入，避免 FakeAsync 锁住 Hive.close）
      final liveTileFinder = find.byKey(
        const ValueKey<String>('bili_settings_live_switch'),
      );
      final liveInkWell = tester.widget<InkWell>(
        find.descendant(of: liveTileFinder, matching: find.byType(InkWell)),
      );
      await tester.runAsync(() async {
        liveInkWell.onTap!();
        await Future<void>.delayed(const Duration(milliseconds: 40));
      });
      await tester.pumpAndSettle();
      expect(GStorage.getSetting(SettingsKeys.biliShowLiveEntry), isFalse);

      // 打开清晰度上限选择器：游客态下 1080P 标记「需要登录」，点击不覆盖为 1080P；480P 可选中
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_settings_quality_tile')),
      );
      await tester.pumpAndSettle();

      expect(find.text('需要登录'), findsWidgets);
      expect(find.text('需要大会员'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey<String>('bili_quality_option_80')));
      await tester.pumpAndSettle();
      expect(GStorage.getSetting(SettingsKeys.biliMaxQuality), 0);

      final q32Tile = tester.widget<ListTile>(
        find.byKey(const ValueKey<String>('bili_quality_option_32')),
      );
      await tester.runAsync(() async {
        q32Tile.onTap!();
        await Future<void>.delayed(const Duration(milliseconds: 40));
      });
      await tester.pumpAndSettle();
      expect(GStorage.getSetting(SettingsKeys.biliMaxQuality), 32);

      // 设置页全局搜索可检索到「B 站」入口
      final searchHits = searchSettings('bili');
      expect(searchHits.any((r) => r.entry.id == 'page.bili'), isTrue);
    });
  });
}
