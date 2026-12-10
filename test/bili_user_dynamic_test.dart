import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/widget/network_failure_state.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_activity_list.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_user_dynamic_list.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_user_dynamic.dart';

const _spaceDynamicPath = '/x/polymer/web-dynamic/v1/feed/space';
const _navPath = '/x/web-interface/nav';
const _spiPath = '/x/frontend/finger/spi';

class _DynamicFixture {
  _DynamicFixture({bool loggedIn = true, bool presetWbi = true}) {
    credentials = loggedIn
        ? const BiliCredentials(
            sessdata: 'FAKE_FIXTURE_SESSION',
            biliJct: 'FAKE_FIXTURE_CSRF',
            dedeUserId: '10086',
            buvid3: 'FAKE_FIXTURE_BUVID3_0001infoc',
          )
        : BiliCredentials.empty;

    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          requests.add(options);
          final path = options.uri.path;

          if (path == _spiPath) {
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: <String, Object?>{
                  'code': 0,
                  'data': <String, Object?>{
                    'b_3': 'FAKE_FIXTURE_GUEST_BUVID3infoc',
                  },
                },
              ),
            );
            return;
          }

          if (path == _navPath) {
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: <String, Object?>{
                  'code': loggedIn ? 0 : -101,
                  'data': <String, Object?>{
                    'wbi_img': <String, Object?>{
                      'img_url':
                          'https://i0.hdslb.com/bfs/wbi/abcdefghijklmnopqrstuvwxyz012345.png',
                      'sub_url':
                          'https://i0.hdslb.com/bfs/wbi/ABCDEFGHIJKLMNOPQRSTUVWXYZ678901.png',
                    },
                  },
                },
              ),
            );
            return;
          }

          if (onSpaceRequest != null) {
            await onSpaceRequest!(options, handler);
            return;
          }

          if (statusCodeOverride != null) {
            final status = statusCodeOverride!;
            handler.reject(
              DioException.badResponse(
                statusCode: status,
                requestOptions: options,
                response: Response<dynamic>(
                  requestOptions: options,
                  statusCode: status,
                  data: 'HTTP $status',
                ),
              ),
            );
            return;
          }

          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: 200,
              data: spaceResponse(options),
            ),
          );
        },
      ),
    );

    client = BiliClient(
      dio: dio,
      credentialsProvider: () => credentials,
      nowProvider: () => DateTime(2026, 12, 10, 12),
    );
    if (presetWbi) {
      client.updateWbiKeys(
        imgKey: 'abcdefghijklmnopqrstuvwxyz012345',
        subKey: 'ABCDEFGHIJKLMNOPQRSTUVWXYZ678901',
      );
    }
    service = BiliUserDynamicService(client);
  }

  late BiliCredentials credentials;
  final Dio dio = Dio();
  final List<RequestOptions> requests = <RequestOptions>[];
  late final BiliClient client;
  late final BiliUserDynamicService service;

  int? statusCodeOverride;
  Future<void> Function(RequestOptions options, RequestInterceptorHandler handler)?
      onSpaceRequest;
  Object? Function(RequestOptions options) spaceResponse =
      (_) => _ok(<String, Object?>{'items': <Object>[], 'has_more': false});

  Iterable<RequestOptions> get spaceRequests =>
      requests.where((request) => request.uri.path == _spaceDynamicPath);

  void dispose() {
    dio.close(force: true);
  }
}

Map<String, Object?> _ok(Object? data) => <String, Object?>{
  'code': 0,
  'data': data,
};

Map<String, Object?> _textDynamic({
  required String id,
  int mid = 1001,
  String name = '测试UP',
  String avatar = 'https://example.invalid/avatar-1.jpg',
  String pubTime = '1小时前',
  String title = '',
  String body = '这是一条测试动态',
  List<String> images = const <String>[],
  Map<String, Object?>? archive,
  Map<String, Object?>? orig,
  bool isForward = false,
}) {
  final major = <String, Object?>{};
  if (title.isNotEmpty || images.isNotEmpty) {
    major['opus'] = <String, Object?>{
      if (title.isNotEmpty) 'title': title,
      'summary': <String, Object?>{'text': body},
      if (images.isNotEmpty)
        'pics': <Map<String, Object?>>[
          for (final url in images) <String, Object?>{'url': url},
        ],
    };
  }
  if (archive != null) {
    major['archive'] = archive;
  }

  return <String, Object?>{
    'id_str': id,
    'type': isForward || orig != null
        ? 'DYNAMIC_TYPE_FORWARD'
        : 'DYNAMIC_TYPE_WORD',
    'modules': <String, Object?>{
      'module_author': <String, Object?>{
        'mid': mid,
        'name': name,
        'face': avatar,
        'pub_time': pubTime,
      },
      'module_dynamic': <String, Object?>{
        'desc': <String, Object?>{'text': body},
        if (major.isNotEmpty) 'major': major,
      },
    },
    if (orig != null) 'orig': orig,
  };
}

Widget _wrapWidget(Widget child) {
  return MaterialApp(home: Scaffold(body: child));
}

void main() {
  group('BiliUserDynamicService', () {
    test('请求路径、host_mid、WBI 签名与 Referer 正确且支持分页推进', () async {
      final fixture = _DynamicFixture();
      addTearDown(fixture.dispose);

      fixture.spaceResponse = (options) {
        final offset = options.uri.queryParameters['offset'] ?? '';
        if (offset.isEmpty) {
          return _ok(<String, Object?>{
            'items': <Object>[
              _textDynamic(id: 'dyn_1', mid: 42001, body: '第一页动态'),
            ],
            'offset': 'cursor_2',
            'has_more': true,
          });
        }
        return _ok(<String, Object?>{
          'items': <Object>[
            _textDynamic(id: 'dyn_2', mid: 42001, body: '第二页动态'),
          ],
          'offset': 'cursor_ignored_when_done',
          'has_more': false,
        });
      };

      final page1 = await fixture.service.fetchUserDynamics(hostMid: 42001);
      expect(page1.items.length, 1);
      expect(page1.items.first.id, 'dyn_1');
      expect(page1.items.first.mid, 42001);
      expect(page1.next, 'cursor_2');

      final page2 = await fixture.service.fetchUserDynamics(
        hostMid: 42001,
        offset: page1.next,
      );
      expect(page2.items.length, 1);
      expect(page2.items.first.id, 'dyn_2');
      expect(page2.next, isNull);

      final calls = fixture.spaceRequests.toList();
      expect(calls.length, 2);

      for (final req in calls) {
        expect(req.uri.path, _spaceDynamicPath);
        expect(req.uri.queryParameters['host_mid'], '42001');
        expect(req.uri.queryParameters['features'], 'itemOpusStyle');
        expect(req.uri.queryParameters['timezone_offset'], '-480');
        expect(req.uri.queryParameters['w_rid'], matches(r'^[a-f0-9]{32}$'));
        expect(req.uri.queryParameters['wts'], isNotEmpty);
        expect(
          req.headers['Referer'],
          'https://space.bilibili.com/42001/dynamic',
        );
      }
      expect(calls[0].uri.queryParameters['offset'], '');
      expect(calls[1].uri.queryParameters['offset'], 'cursor_2');
    });

    test('items 为空列表或 null 时均返回空列表且 next 为 null', () async {
      final fixture = _DynamicFixture();
      addTearDown(fixture.dispose);

      fixture.spaceResponse = (_) => _ok(<String, Object?>{
        'items': <Object>[],
        'offset': '',
        'has_more': false,
      });
      final emptyListPage = await fixture.service.fetchUserDynamics(
        hostMid: 1001,
      );
      expect(emptyListPage.items, isEmpty);
      expect(emptyListPage.next, isNull);

      fixture.spaceResponse = (_) => _ok(<String, Object?>{
        'items': null,
        'offset': 'cursor_unused',
        'has_more': false,
      });
      final nullItemsPage = await fixture.service.fetchUserDynamics(
        hostMid: 1001,
      );
      expect(nullItemsPage.items, isEmpty);
      expect(nullItemsPage.next, isNull);
    });

    test('非法 hostMid <= 0 抛出 badRequest 且不发请求', () async {
      final fixture = _DynamicFixture();
      addTearDown(fixture.dispose);

      for (final invalidMid in <int>[0, -1, -999]) {
        await expectLater(
          fixture.service.fetchUserDynamics(hostMid: invalidMid),
          throwsA(
            isA<BiliException>().having(
              (e) => e.kind,
              'kind',
              BiliErrorKind.badRequest,
            ),
          ),
        );
      }
      expect(fixture.requests, isEmpty);
    });

    test('未登录游客态同样可直接发起请求，风控 -352 正常映射', () async {
      final fixture = _DynamicFixture(loggedIn: false, presetWbi: false);
      addTearDown(fixture.dispose);

      fixture.spaceResponse = (_) => _ok(<String, Object?>{
        'items': <Object>[
          _textDynamic(id: 'guest_1', mid: 777, body: '游客可见动态'),
        ],
        'has_more': false,
      });

      final guestPage = await fixture.service.fetchUserDynamics(hostMid: 777);
      expect(guestPage.items.length, 1);
      expect(guestPage.items.first.body, '游客可见动态');
      expect(fixture.spaceRequests.length, 1);

      // 服务端返回 -352 时，客户端会刷新一次 WBI 后抛出 riskControl。
      fixture.spaceResponse = (_) => <String, Object?>{
        'code': -352,
        'message': '风控校验失败',
      };
      await expectLater(
        fixture.service.fetchUserDynamics(hostMid: 777),
        throwsA(
          isA<BiliException>().having(
            (e) => e.kind,
            'kind',
            BiliErrorKind.riskControl,
          ),
        ),
      );
    });

    test('响应体结构非法时抛出 parseError', () async {
      final fixture = _DynamicFixture();
      addTearDown(fixture.dispose);

      fixture.spaceResponse = (_) => _ok('not_a_map');
      await expectLater(
        fixture.service.fetchUserDynamics(hostMid: 1001),
        throwsA(
          isA<BiliException>().having(
            (e) => e.kind,
            'kind',
            BiliErrorKind.parseError,
          ),
        ),
      );
    });
  });

  group('BiliUserDynamicList', () {
    testWidgets('渲染骨架、普通动态、九宫格图片、附带视频、转发动态及回调事件', (tester) async {
      final fixture = _DynamicFixture();
      addTearDown(fixture.dispose);

      tester.view.physicalSize = const Size(480, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final firstPageGate = Completer<void>();
      final nineImages = List<String>.generate(
        9,
        (i) => 'https://example.invalid/pic-$i.jpg',
      );
      final forwardEntry = _textDynamic(
        id: 'dyn_100',
        mid: 5566,
        name: '空间主UP',
        avatar: 'https://example.invalid/host.jpg',
        pubTime: '刚刚',
        title: '动态标题测试',
        body: '转发评语正文',
        images: nineImages,
        orig: _textDynamic(
          id: 'dyn_orig_200',
          mid: 8899,
          name: '被转发原作者',
          avatar: 'https://example.invalid/orig.jpg',
          pubTime: '昨天',
          body: '原动态正文',
          archive: <String, Object?>{
            'aid': '9001',
            'bvid': 'BV1xx411c7mD',
            'title': '附带投稿视频',
            'cover': 'https://example.invalid/video-cover.jpg',
            'duration_text': '03:20',
          },
        ),
      );

      fixture.onSpaceRequest = (options, handler) async {
        await firstPageGate.future;
        handler.resolve(
          Response<dynamic>(
            requestOptions: options,
            statusCode: 200,
            data: _ok(<String, Object?>{
              'items': <Object>[forwardEntry],
              'has_more': false,
            }),
          ),
        );
      };

      final tappedAuthors = <(int, String, String)>[];
      BiliVideoSummary? tappedVideo;

      await tester.pumpWidget(
        _wrapWidget(
          BiliUserDynamicList(
            hostMid: 5566,
            dynamicService: fixture.service,
            onOpenUser: (mid, name, avatar) {
              tappedAuthors.add((mid, name, avatar));
            },
            onOpenVideo: (video) => tappedVideo = video,
          ),
        ),
      );

      // 首次加载期间展示骨架屏。
      expect(
        find.byKey(const ValueKey<String>('bili_user_dynamic_skeleton')),
        findsOneWidget,
      );

      firstPageGate.complete();
      await tester.pumpAndSettle();

      // 验证 host_mid 参数传递正确。
      expect(fixture.spaceRequests.length, 1);
      expect(
        fixture.spaceRequests.first.uri.queryParameters['host_mid'],
        '5566',
      );

      expect(
        find.byKey(const ValueKey<String>('bili_dynamic_card_dyn_100')),
        findsOneWidget,
      );
      expect(find.text('空间主UP'), findsOneWidget);
      expect(find.text('动态标题测试'), findsOneWidget);
      expect(find.text('转发评语正文'), findsOneWidget);
      expect(find.text('转发动态'), findsOneWidget);
      expect(find.text('被转发原作者'), findsOneWidget);
      expect(find.text('原动态正文'), findsOneWidget);
      expect(find.byType(BiliActivityVideoTile), findsOneWidget);
      expect(find.text('附带投稿视频'), findsOneWidget);
      expect(find.text('没有更多动态了'), findsOneWidget);

      // 验证九宫格 9 张缩略图渲染。
      final gridImages = find.byWidgetPredicate(
        (widget) =>
            widget is NetworkImgLayer &&
            (widget.src?.contains('pic-') ?? false),
      );
      expect(gridImages, findsNWidgets(9));

      // 点击外层作者区域。
      final hostAuthorFinder = find.byKey(
        const ValueKey<String>('bili_dynamic_author_dyn_100_5566'),
      );
      await tester.ensureVisible(hostAuthorFinder);
      await tester.tap(hostAuthorFinder);
      await tester.pumpAndSettle();

      // 点击转发原动态作者区域。
      final origAuthorFinder = find.byKey(
        const ValueKey<String>('bili_dynamic_author_dyn_orig_200_8899'),
      );
      await tester.ensureVisible(origAuthorFinder);
      await tester.tap(origAuthorFinder);
      await tester.pumpAndSettle();

      expect(tappedAuthors, <(int, String, String)>[
        (5566, '空间主UP', 'https://example.invalid/host.jpg'),
        (8899, '被转发原作者', 'https://example.invalid/orig.jpg'),
      ]);

      // 点击附带视频卡片。
      await tester.ensureVisible(find.text('附带投稿视频'));
      await tester.tap(find.text('附带投稿视频'));
      await tester.pumpAndSettle();
      expect(tappedVideo?.aid, 9001);
      expect(tappedVideo?.bvid, 'BV1xx411c7mD');

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('分页加载更多、按 id 去重，结束后显示没有更多动态了', (tester) async {
      final fixture = _DynamicFixture();
      addTearDown(fixture.dispose);

      fixture.spaceResponse = (options) {
        final offset = options.uri.queryParameters['offset'] ?? '';
        if (offset.isEmpty) {
          return _ok(<String, Object?>{
            'items': <Object>[
              _textDynamic(id: 'd1', mid: 1001, body: '第1条动态'),
              _textDynamic(id: 'd2', mid: 1001, body: '第2条动态'),
            ],
            'offset': 'cursor_page_2',
            'has_more': true,
          });
        }
        return _ok(<String, Object?>{
          'items': <Object>[
            // 与第 1 页重复的条目应被去重。
            _textDynamic(id: 'd2', mid: 1001, body: '第2条动态'),
            _textDynamic(id: 'd3', mid: 1001, body: '第3条动态'),
            _textDynamic(
              id: 'd4',
              mid: 1001,
              body: '转发已删动态',
              isForward: true,
            ),
          ],
          'offset': '',
          'has_more': false,
        });
      };

      await tester.pumpWidget(
        _wrapWidget(
          BiliUserDynamicList(
            hostMid: 1001,
            dynamicService: fixture.service,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('第1条动态'), findsOneWidget);
      expect(find.text('第2条动态'), findsOneWidget);
      final loadMoreBtn = find.byKey(
        const ValueKey<String>('bili_user_dynamic_load_more'),
      );
      expect(loadMoreBtn, findsOneWidget);

      await tester.ensureVisible(loadMoreBtn);
      await tester.tap(loadMoreBtn);
      await tester.pumpAndSettle();

      expect(fixture.spaceRequests.length, 2);
      expect(
        fixture.spaceRequests.last.uri.queryParameters['offset'],
        'cursor_page_2',
      );
      // d2 仅展示 1 次，去重生效。
      expect(find.text('第2条动态'), findsOneWidget);
      expect(find.text('第3条动态'), findsOneWidget);
      expect(find.text('原动态不可见'), findsOneWidget);
      expect(find.text('没有更多动态了'), findsOneWidget);
      expect(loadMoreBtn, findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('空态展示暂无动态并支持刷新', (tester) async {
      final fixture = _DynamicFixture();
      addTearDown(fixture.dispose);

      fixture.spaceResponse = (_) => _ok(<String, Object?>{
        'items': <Object>[],
        'has_more': false,
      });

      await tester.pumpWidget(
        _wrapWidget(
          BiliUserDynamicList(
            hostMid: 2026,
            dynamicService: fixture.service,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('bili_user_dynamic_empty')),
        findsOneWidget,
      );
      expect(find.text('暂无动态'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('未登录遇 -352 风控或 HTTP 403 展示扫码登录按钮，重试后正常加载', (
      tester,
    ) async {
      final fixture = _DynamicFixture(loggedIn: false);
      addTearDown(fixture.dispose);

      // 阶段 1：模拟 -352 风控错误。
      fixture.spaceResponse = (_) => <String, Object?>{
        'code': -352,
        'message': '风控校验失败',
      };

      var loginTappedCount = 0;

      await tester.pumpWidget(
        _wrapWidget(
          BiliUserDynamicList(
            hostMid: 3003,
            dynamicService: fixture.service,
            isLoggedIn: false,
            onOpenLogin: () => loginTappedCount++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('bili_user_dynamic_error')),
        findsOneWidget,
      );
      final loginBtn = find.byKey(
        const ValueKey<String>('bili_user_dynamic_login_btn'),
      );
      expect(loginBtn, findsOneWidget);
      expect(find.text('扫码登录'), findsOneWidget);

      await tester.tap(loginBtn);
      await tester.pumpAndSettle();
      expect(loginTappedCount, 1);

      // 阶段 2：改为 HTTP 403，点击重试仍展示错误与扫码登录按钮。
      fixture.statusCodeOverride = 403;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('bili_user_dynamic_error')),
        findsOneWidget,
      );
      expect(loginBtn, findsOneWidget);

      // 阶段 3：恢复正常响应，点击重试后加载成功。
      fixture.statusCodeOverride = null;
      fixture.spaceResponse = (_) => _ok(<String, Object?>{
        'items': <Object>[
          _textDynamic(id: 'recover_1', mid: 3003, body: '重试恢复成功'),
        ],
        'has_more': false,
      });

      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('bili_user_dynamic_error')),
        findsNothing,
      );
      expect(find.text('重试恢复成功'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('加载更多失败时底部展示错误横幅并支持重试继续加载', (tester) async {
      final fixture = _DynamicFixture();
      addTearDown(fixture.dispose);

      var failSecondPage = true;
      fixture.spaceResponse = (options) {
        final offset = options.uri.queryParameters['offset'] ?? '';
        if (offset.isEmpty) {
          return _ok(<String, Object?>{
            'items': <Object>[
              _textDynamic(id: 'p1', mid: 4004, body: '首页正常动态'),
            ],
            'offset': 'cursor_fail_then_ok',
            'has_more': true,
          });
        }
        if (failSecondPage) {
          return <String, Object?>{'code': -352, 'message': '风控拦截'};
        }
        return _ok(<String, Object?>{
          'items': <Object>[
            _textDynamic(id: 'p2', mid: 4004, body: '重试后的第二页动态'),
          ],
          'has_more': false,
        });
      };

      await tester.pumpWidget(
        _wrapWidget(
          BiliUserDynamicList(
            hostMid: 4004,
            dynamicService: fixture.service,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey<String>('bili_user_dynamic_load_more')),
      );
      await tester.pumpAndSettle();

      // 保留首屏内容，底部展示 NetworkFailureBanner。
      expect(find.text('首页正常动态'), findsOneWidget);
      expect(find.byType(NetworkFailureBanner), findsOneWidget);

      failSecondPage = false;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();

      expect(find.byType(NetworkFailureBanner), findsNothing);
      expect(find.text('重试后的第二页动态'), findsOneWidget);
      expect(find.text('没有更多动态了'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('切换 hostMid 时清空旧数据并重新拉取新用户动态', (tester) async {
      final fixture = _DynamicFixture();
      addTearDown(fixture.dispose);

      fixture.spaceResponse = (options) {
        final mid = options.uri.queryParameters['host_mid'] ?? '';
        return _ok(<String, Object?>{
          'items': <Object>[
            _textDynamic(
              id: 'dyn_of_$mid',
              mid: int.tryParse(mid) ?? 0,
              body: '用户 $mid 的动态',
            ),
          ],
          'has_more': false,
        });
      };

      await tester.pumpWidget(
        _wrapWidget(
          BiliUserDynamicList(
            hostMid: 111,
            dynamicService: fixture.service,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('用户 111 的动态'), findsOneWidget);

      await tester.pumpWidget(
        _wrapWidget(
          BiliUserDynamicList(
            hostMid: 222,
            dynamicService: fixture.service,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('用户 111 的动态'), findsNothing);
      expect(find.text('用户 222 的动态'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
