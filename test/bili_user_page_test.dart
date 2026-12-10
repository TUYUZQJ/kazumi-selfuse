import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/pages/bili/bili_user_page.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_user.dart';

const String _accInfoPath = '/x/space/wbi/acc/info';
const String _relationStatPath = '/x/relation/stat';
const String _arcSearchPath = '/x/space/wbi/arc/search';
const String _navPath = '/x/web-interface/nav';
const String _spiPath = '/x/frontend/finger/spi';

class _InMemoryBiliCredentialStore implements BiliCredentialStore {
  _InMemoryBiliCredentialStore({required bool loggedIn})
    : credentials = loggedIn
          ? const BiliCredentials(
              sessdata: 'FAKE_TEST_SESSION',
              biliJct: 'FAKE_TEST_CSRF',
              dedeUserId: '10086',
              buvid3: 'FAKE_TEST_BUVID3',
            )
          : const BiliCredentials(buvid3: 'FAKE_TEST_BUVID3');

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

class _UserSpaceFixture {
  _UserSpaceFixture({bool loggedIn = true})
    : store = _InMemoryBiliCredentialStore(loggedIn: loggedIn) {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests.add(options);
          final path = options.uri.path;
          if (path == _navPath) {
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: <String, Object?>{
                  'code': loggedIn ? 0 : -101,
                  'data': <String, Object?>{
                    'isLogin': loggedIn,
                    'wbi_img': <String, Object?>{
                      'img_url':
                          'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png',
                      'sub_url':
                          'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png',
                    },
                  },
                },
              ),
            );
            return;
          }
          if (path == _spiPath) {
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: const <String, Object?>{
                  'code': 0,
                  'data': <String, Object?>{'b_3': 'FAKE_SPI_BUVID3'},
                },
              ),
            );
            return;
          }
          final payload = responseBuilder(options);
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: 200,
              data: payload,
            ),
          );
        },
      ),
    );
    auth = BiliAuthService(store: store, dio: dio);
    auth.client.updateWbiKeys(
      imgKey: '7cd084941338484aae1ad9425b84077c',
      subKey: '4932caff0ff746eab6f01bf08b70ac45',
    );
    service = BiliUserService(auth.client);
  }

  final _InMemoryBiliCredentialStore store;
  final Dio dio = Dio();
  final List<RequestOptions> requests = <RequestOptions>[];
  late final BiliAuthService auth;
  late final BiliUserService service;
  Map<String, Object?> Function(RequestOptions options) responseBuilder =
      (_) => const <String, Object?>{'code': 0, 'data': <String, Object?>{}};

  void dispose() {
    auth.dispose();
    dio.close();
  }
}

Map<String, Object?> _ok(Object? data) => <String, Object?>{
  'code': 0,
  'message': '0',
  'data': data,
};

Map<String, Object?> _sampleAccInfo({
  int mid = 546195,
  String name = '星海漫游者',
  String face = '',
  String sign = '每周更新动画杂谈与技术分享',
  int level = 6,
  String officialTitle = 'bilibili 知名动画 UP 主',
  bool vip = true,
}) {
  return <String, Object?>{
    'mid': mid,
    'name': name,
    'face': face,
    'sign': sign,
    'level': level,
    'sex': '保密',
    'top_photo': '//i0.hdslb.com/bfs/space/banner.jpg',
    'official': <String, Object?>{
      'title': officialTitle,
      'desc': '动画区优质创作者',
    },
    'vip': <String, Object?>{
      'type': vip ? 2 : 0,
      'status': vip ? 1 : 0,
      'label': <String, Object?>{'text': vip ? '年度大会员' : ''},
    },
    'is_followed': true,
  };
}

Map<String, Object?> _sampleVideoJson({
  required int aid,
  required String bvid,
  required String title,
  String pic = '',
  Object length = '12:34',
  Object play = 15200,
  int videoReview = 320,
  int comment = 88,
  int mid = 546195,
  String author = '星海漫游者',
}) {
  return <String, Object?>{
    'aid': aid,
    'bvid': bvid,
    'title': title,
    'pic': pic,
    'length': length,
    'created': 1700000000 + aid,
    'description': '投稿简介 $bvid',
    'mid': mid,
    'author': author,
    'play': play,
    'video_review': videoReview,
    'comment': comment,
  };
}

Future<void> _unmount(WidgetTester tester, _UserSpaceFixture fixture) async {
  await tester.pumpWidget(const SizedBox.shrink());
  fixture.dispose();
}

void main() {
  group('1. BiliUserService 单元测试', () {
    test('并发请求 acc/info（带 WBI 签名）与 relation/stat 并完整解析资料', () async {
      final fixture = _UserSpaceFixture(loggedIn: true);
      addTearDown(fixture.dispose);

      fixture.responseBuilder = (options) {
        switch (options.uri.path) {
          case _accInfoPath:
            return _ok(
              _sampleAccInfo(
                mid: 546195,
                face: '//i0.hdslb.com/bfs/face/avatar.jpg',
              ),
            );
          case _relationStatPath:
            return _ok(<String, Object?>{
              'mid': 546195,
              'following': 123,
              'follower': 456000,
            });
          default:
            return _ok(<String, Object?>{});
        }
      };

      final profile = await fixture.service.fetchUserInfo(mid: 546195);

      expect(profile.mid, 546195);
      expect(profile.name, '星海漫游者');
      expect(profile.face, 'https://i0.hdslb.com/bfs/face/avatar.jpg');
      expect(profile.sign, '每周更新动画杂谈与技术分享');
      expect(profile.level, 6);
      expect(profile.sex, '保密');
      expect(profile.topPhoto, 'https://i0.hdslb.com/bfs/space/banner.jpg');
      expect(profile.officialTitle, 'bilibili 知名动画 UP 主');
      expect(profile.officialDesc, '动画区优质创作者');
      expect(profile.isVip, isTrue);
      expect(profile.vipLabel, '年度大会员');
      expect(profile.follower, 456000);
      expect(profile.following, 123);
      expect(profile.isFollowed, isTrue);
      expect(profile.isPartial, isFalse);

      final accReq = fixture.requests.firstWhere(
        (r) => r.uri.path == _accInfoPath,
      );
      expect(accReq.uri.queryParameters['mid'], '546195');
      expect(accReq.uri.queryParameters['w_rid'], isNotEmpty);
      expect(accReq.uri.queryParameters['wts'], isNotEmpty);
      expect(accReq.headers['Referer'], 'https://space.bilibili.com/546195/');

      final statReq = fixture.requests.firstWhere(
        (r) => r.uri.path == _relationStatPath,
      );
      expect(statReq.uri.queryParameters['vmid'], '546195');
    });

    test('未登录且 acc/info 返回 -352 或 -101 而 relation/stat 成功时返回兜底资料', () async {
      for (final errCode in <int>[-352, -101]) {
        final fixture = _UserSpaceFixture(loggedIn: false);
        addTearDown(fixture.dispose);

        fixture.responseBuilder = (options) {
          switch (options.uri.path) {
            case _accInfoPath:
              return <String, Object?>{
                'code': errCode,
                'message': '风控校验或未登录',
              };
            case _relationStatPath:
              return _ok(<String, Object?>{
                'mid': 9527,
                'following': 42,
                'follower': 88000,
              });
            default:
              return _ok(<String, Object?>{});
          }
        };

        final profile = await fixture.service.fetchUserInfo(
          mid: 9527,
          fallbackName: '兜底昵称UP',
          fallbackFace: '//i0.hdslb.com/bfs/face/fallback.jpg',
        );

        expect(profile.isPartial, isTrue);
        expect(profile.mid, 9527);
        expect(profile.name, '兜底昵称UP');
        expect(profile.face, 'https://i0.hdslb.com/bfs/face/fallback.jpg');
        expect(profile.follower, 88000);
        expect(profile.following, 42);

        // 未传 fallbackName 时自动回退为 UID 形式。
        final anonymousProfile = await fixture.service.fetchUserInfo(mid: 9527);
        expect(anonymousProfile.isPartial, isTrue);
        expect(anonymousProfile.name, 'UID 9527');
        expect(anonymousProfile.follower, 88000);
      }
    });

    test('acc/info 与 relation/stat 均因 -404 失败时抛出原始错误', () async {
      final fixture = _UserSpaceFixture(loggedIn: false);
      addTearDown(fixture.dispose);

      fixture.responseBuilder = (_) => const <String, Object?>{
        'code': -404,
        'message': '啥都木有',
      };

      await expectLater(
        () => fixture.service.fetchUserInfo(mid: 40404),
        throwsA(
          isA<BiliException>()
              .having((e) => e.kind, 'kind', BiliErrorKind.notFound)
              .having((e) => e.code, 'code', -404),
        ),
      );
    });

    test('arc/search 携带 WBI 签名并正确解析字符串时长、play=="--" 与 null 列表', () async {
      final fixture = _UserSpaceFixture(loggedIn: false);
      addTearDown(fixture.dispose);

      var returnNullList = false;
      fixture.responseBuilder = (options) {
        if (options.uri.path == _arcSearchPath) {
          if (returnNullList) {
            return _ok(<String, Object?>{
              'list': null,
              'page': <String, Object?>{'pn': 1, 'ps': 20, 'count': 0},
            });
          }
          return _ok(<String, Object?>{
            'list': <String, Object?>{
              'vlist': <Object?>[
                _sampleVideoJson(
                  aid: 1001,
                  bvid: 'BV1ArcTest01',
                  title: '<em>高光</em>时刻 &amp; 测试',
                  pic: 'http://i0.hdslb.com/bfs/archive/v1.jpg',
                  length: '12:34',
                  play: '--',
                  videoReview: 56,
                  comment: 12,
                ),
                _sampleVideoJson(
                  aid: 1002,
                  bvid: 'BV1ArcTest02',
                  title: '整型秒数投稿',
                  pic: '//i0.hdslb.com/bfs/archive/v2.jpg',
                  length: 3665,
                  play: 98765,
                  videoReview: 432,
                  comment: 99,
                ),
              ],
            },
            'page': <String, Object?>{'pn': 1, 'ps': 2, 'count': 5},
          });
        }
        return _ok(<String, Object?>{});
      };

      final page = await fixture.service.fetchUserVideos(
        mid: 546195,
        page: 1,
        pageSize: 2,
        fallbackOwnerFace: '//i0.hdslb.com/bfs/face/owner.jpg',
      );

      expect(page.items.length, 2);
      expect(page.page, 1);
      expect(page.pageSize, 2);
      expect(page.totalCount, 5);
      expect(page.hasMore, isTrue);

      final first = page.items[0];
      expect(first.aid, 1001);
      expect(first.bvid, 'BV1ArcTest01');
      expect(first.title, '高光时刻 & 测试');
      expect(first.cover, 'https://i0.hdslb.com/bfs/archive/v1.jpg');
      expect(first.duration, 12 * 60 + 34);
      expect(first.stat.view, 0);
      expect(first.stat.danmaku, 56);
      expect(first.stat.reply, 12);
      expect(first.owner.face, 'https://i0.hdslb.com/bfs/face/owner.jpg');

      final second = page.items[1];
      expect(second.duration, 3665);
      expect(second.stat.view, 98765);
      expect(second.cover, 'https://i0.hdslb.com/bfs/archive/v2.jpg');

      final arcReq = fixture.requests.firstWhere(
        (r) => r.uri.path == _arcSearchPath,
      );
      expect(arcReq.uri.queryParameters['mid'], '546195');
      expect(arcReq.uri.queryParameters['pn'], '1');
      expect(arcReq.uri.queryParameters['ps'], '2');
      expect(arcReq.uri.queryParameters['order'], 'pubdate');
      expect(arcReq.uri.queryParameters['w_rid'], isNotEmpty);
      expect(arcReq.uri.queryParameters['wts'], isNotEmpty);

      // 兼容 list 为 null 时安全返回空列表且 hasMore 为 false。
      returnNullList = true;
      final emptyPage = await fixture.service.fetchUserVideos(mid: 546195);
      expect(emptyPage.items, isEmpty);
      expect(emptyPage.totalCount, 0);
      expect(emptyPage.hasMore, isFalse);
    });
  });

  group('2. BiliUserPage 组件测试', () {
    testWidgets('完整加载态展示资料与投稿列表，点击加载更多触发第 2 页且去重', (
      tester,
    ) async {
      final fixture = _UserSpaceFixture(loggedIn: true);

      fixture.responseBuilder = (options) {
        switch (options.uri.path) {
          case _accInfoPath:
            return _ok(_sampleAccInfo(mid: 546195));
          case _relationStatPath:
            return _ok(<String, Object?>{
              'mid': 546195,
              'following': 66,
              'follower': 125000,
            });
          case _arcSearchPath:
            final pn = int.tryParse(options.uri.queryParameters['pn'] ?? '1');
            if (pn == 2) {
              return _ok(<String, Object?>{
                'list': <String, Object?>{
                  'vlist': <Object?>[
                    // 与第 1 页重复的稿件，用于验证去重逻辑。
                    _sampleVideoJson(
                      aid: 202,
                      bvid: 'BV1Page1B',
                      title: '第一页第二个视频',
                    ),
                    _sampleVideoJson(
                      aid: 203,
                      bvid: 'BV1Page2C',
                      title: '第二页全新投稿',
                      length: '05:20',
                    ),
                  ],
                },
                'page': <String, Object?>{'pn': 2, 'ps': 2, 'count': 3},
              });
            }
            return _ok(<String, Object?>{
              'list': <String, Object?>{
                'vlist': <Object?>[
                  _sampleVideoJson(
                    aid: 201,
                    bvid: 'BV1Page1A',
                    title: '第一页第一个视频',
                    length: '10:05',
                    play: 25600,
                    videoReview: 880,
                  ),
                  _sampleVideoJson(
                    aid: 202,
                    bvid: 'BV1Page1B',
                    title: '第一页第二个视频',
                    length: '03:15',
                  ),
                ],
              },
              'page': <String, Object?>{'pn': 1, 'ps': 2, 'count': 3},
            });
          default:
            return _ok(<String, Object?>{});
        }
      };

      await tester.pumpWidget(
        MaterialApp(
          home: BiliUserPage(
            args: const BiliUserRouteArgs(mid: 546195),
            authService: fixture.auth,
            userService: fixture.service,
            dynamicsTabBuilder: (_, mid) => Center(child: Text('动态列表 $mid')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 校验头部资料与统计展示。
      expect(find.byType(NetworkImgLayer), findsAtLeastNWidgets(1));
      expect(find.text('星海漫游者'), findsAtLeastNWidgets(1));
      expect(find.text('LV6'), findsOneWidget);
      expect(find.text('年度大会员'), findsOneWidget);
      expect(find.text('bilibili 知名动画 UP 主'), findsOneWidget);
      expect(find.text('每周更新动画杂谈与技术分享'), findsOneWidget);
      expect(find.text('12.5万'), findsOneWidget);
      expect(find.text('66'), findsOneWidget);
      expect(find.text('投稿 3'), findsOneWidget);

      // 校验第 1 页视频列表。
      expect(find.text('第一页第一个视频'), findsOneWidget);
      expect(find.text('第一页第二个视频'), findsOneWidget);
      expect(find.text('10:05'), findsOneWidget);

      // 点击「加载更多」触发第 2 页并验证去重与到底文案。
      final loadMoreFinder = find.byKey(
        const ValueKey<String>('bili_user_videos_load_more'),
      );
      expect(loadMoreFinder, findsOneWidget);
      await tester.ensureVisible(loadMoreFinder);
      await tester.tap(loadMoreFinder);
      await tester.pumpAndSettle();

      final arcCalls = fixture.requests
          .where((r) => r.uri.path == _arcSearchPath)
          .toList();
      expect(arcCalls.length, 2);
      expect(arcCalls.last.uri.queryParameters['pn'], '2');
      await tester.drag(
        find.byKey(const ValueKey<String>('bili_user_videos_list')),
        const Offset(0, -240),
      );
      await tester.pumpAndSettle();
      expect(find.text('第一页第二个视频'), findsOneWidget);
      expect(find.text('第二页全新投稿'), findsOneWidget);
      expect(find.text('已经到底了'), findsOneWidget);

      // 切换到「动态」Tab 验证 dynamicsTabBuilder 扩展点。
      await tester.tap(
        find.byKey(const ValueKey<String>('bili_user_tab_dynamics')),
      );
      await tester.pumpAndSettle();
      expect(find.text('动态列表 546195'), findsOneWidget);

      await _unmount(tester, fixture);
    });

    testWidgets('投稿列表为空时展示「暂无投稿视频」空态', (tester) async {
      final fixture = _UserSpaceFixture(loggedIn: true);

      fixture.responseBuilder = (options) {
        switch (options.uri.path) {
          case _accInfoPath:
            return _ok(_sampleAccInfo(mid: 10001, sign: ''));
          case _relationStatPath:
            return _ok(<String, Object?>{
              'mid': 10001,
              'following': 5,
              'follower': 10,
            });
          case _arcSearchPath:
            return _ok(<String, Object?>{
              'list': <String, Object?>{'vlist': <Object?>[]},
              'page': <String, Object?>{'pn': 1, 'ps': 20, 'count': 0},
            });
          default:
            return _ok(<String, Object?>{});
        }
      };

      await tester.pumpWidget(
        MaterialApp(
          home: BiliUserPage(
            args: const BiliUserRouteArgs(mid: 10001),
            authService: fixture.auth,
            userService: fixture.service,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('这个人很懒，什么都没有写'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('bili_user_videos_empty')),
        findsOneWidget,
      );
      expect(find.text('暂无投稿视频'), findsOneWidget);

      await _unmount(tester, fixture);
    });

    testWidgets('资料和视频加载失败时展示错误视图，点击重试可恢复正常数据', (tester) async {
      final fixture = _UserSpaceFixture(loggedIn: true);
      var shouldFail = true;

      fixture.responseBuilder = (options) {
        if (shouldFail) {
          return const <String, Object?>{
            'code': -500,
            'message': '服务暂时不可用',
          };
        }
        switch (options.uri.path) {
          case _accInfoPath:
            return _ok(_sampleAccInfo(mid: 7788, name: '恢复成功的UP主'));
          case _relationStatPath:
            return _ok(<String, Object?>{
              'mid': 7788,
              'following': 12,
              'follower': 3400,
            });
          case _arcSearchPath:
            return _ok(<String, Object?>{
              'list': <String, Object?>{
                'vlist': <Object?>[
                  _sampleVideoJson(
                    aid: 701,
                    bvid: 'BV1Recovered1',
                    title: '重试后恢复的投稿',
                  ),
                ],
              },
              'page': <String, Object?>{'pn': 1, 'ps': 20, 'count': 1},
            });
          default:
            return _ok(<String, Object?>{});
        }
      };

      await tester.pumpWidget(
        MaterialApp(
          home: BiliUserPage(
            args: const BiliUserRouteArgs(mid: 7788),
            authService: fixture.auth,
            userService: fixture.service,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('bili_user_profile_error')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('bili_user_videos_error')),
        findsOneWidget,
      );

      // 恢复接口响应并点击重试按钮。
      shouldFail = false;
      final retryButton = find.descendant(
        of: find.byKey(const ValueKey<String>('bili_user_videos_error')),
        matching: find.text('重试'),
      );
      expect(retryButton, findsOneWidget);
      await tester.ensureVisible(retryButton);
      await tester.tap(retryButton);
      await tester.pumpAndSettle();

      expect(find.text('恢复成功的UP主'), findsAtLeastNWidgets(1));
      expect(find.text('3400'), findsOneWidget);
      expect(find.text('重试后恢复的投稿'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('bili_user_profile_error')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('bili_user_videos_error')),
        findsNothing,
      );

      await _unmount(tester, fixture);
    });

    testWidgets('未登录且 acc/info 返回 -352 时展示公开粉丝数、兜底昵称、提示条及投稿列表', (
      tester,
    ) async {
      final fixture = _UserSpaceFixture(loggedIn: false);
      var loginOpened = false;

      fixture.responseBuilder = (options) {
        switch (options.uri.path) {
          case _accInfoPath:
            return const <String, Object?>{
              'code': -352,
              'message': '风控校验失败',
            };
          case _relationStatPath:
            return _ok(<String, Object?>{
              'mid': 4242,
              'following': 88,
              'follower': 256000,
            });
          case _arcSearchPath:
            return _ok(<String, Object?>{
              'list': <String, Object?>{
                'vlist': <Object?>[
                  _sampleVideoJson(
                    aid: 4201,
                    bvid: 'BV1GuestOk01',
                    title: '游客可浏览的公开投稿',
                    length: '08:15',
                  ),
                ],
              },
              'page': <String, Object?>{'pn': 1, 'ps': 20, 'count': 1},
            });
          default:
            return _ok(<String, Object?>{});
        }
      };

      await tester.pumpWidget(
        MaterialApp(
          home: BiliUserPage(
            args: const BiliUserRouteArgs(mid: 4242, initialName: '游客可见UP'),
            authService: fixture.auth,
            userService: fixture.service,
            onOpenLogin: () => loginOpened = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('游客可见UP'), findsAtLeastNWidgets(1));
      expect(find.text('25.6万'), findsOneWidget);
      expect(find.text('88'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('bili_user_guest_banner')),
        findsOneWidget,
      );
      expect(find.text('未登录，部分个人资料已省略'), findsOneWidget);
      expect(find.text('游客可浏览的公开投稿'), findsOneWidget);

      await tester.tap(find.text('去登录'));
      await tester.pump();
      expect(loginOpened, isTrue);

      await _unmount(tester, fixture);
    });

    testWidgets('点击投稿视频正确触发跳转回调', (tester) async {
      final fixture = _UserSpaceFixture(loggedIn: true);
      BiliVideoSummary? openedVideo;

      fixture.responseBuilder = (options) {
        switch (options.uri.path) {
          case _accInfoPath:
            return _ok(_sampleAccInfo(mid: 3344));
          case _relationStatPath:
            return _ok(<String, Object?>{
              'mid': 3344,
              'following': 10,
              'follower': 200,
            });
          case _arcSearchPath:
            return _ok(<String, Object?>{
              'list': <String, Object?>{
                'vlist': <Object?>[
                  _sampleVideoJson(
                    aid: 9001,
                    bvid: 'BV1TapTarget1',
                    title: '点击打开目标投稿',
                  ),
                ],
              },
              'page': <String, Object?>{'pn': 1, 'ps': 20, 'count': 1},
            });
          default:
            return _ok(<String, Object?>{});
        }
      };

      await tester.pumpWidget(
        MaterialApp(
          home: BiliUserPage(
            args: const BiliUserRouteArgs(mid: 3344),
            authService: fixture.auth,
            userService: fixture.service,
            onOpenVideo: (video) => openedVideo = video,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('点击打开目标投稿'));
      await tester.pump();

      expect(openedVideo, isNotNull);
      expect(openedVideo!.bvid, 'BV1TapTarget1');
      expect(openedVideo!.aid, 9001);
      expect(openedVideo!.title, '点击打开目标投稿');

      await _unmount(tester, fixture);
    });
  });
}
