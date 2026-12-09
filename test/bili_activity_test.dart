import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/widget/image_preview.dart';
import 'package:kazumi/pages/bili/bili_dynamic_page.dart';
import 'package:kazumi/pages/bili/bili_history_page.dart';
import 'package:kazumi/pages/bili/bili_toview_page.dart';
import 'package:kazumi/pages/bili/bili_video_page.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_activity_list.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_toview_button.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_video_card.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_toview_store.dart';

const _historyPath = '/x/web-interface/history/cursor';
const _toviewPath = '/x/v2/history/toview';
const _dynamicPath = '/x/polymer/web-dynamic/v1/feed/all';
const _csrf = 'FAKE_FIXTURE_CSRF';

class _CredentialStore implements BiliCredentialStore {
  _CredentialStore(bool loggedIn)
    : credentials = loggedIn
          ? const BiliCredentials(
              sessdata: 'FAKE_FIXTURE_SESSION',
              biliJct: _csrf,
              buvid3: 'FAKE_FIXTURE_DEVICE',
            )
          : BiliCredentials.empty;

  BiliCredentials credentials;
  @override
  BiliCredentials readCredentials() => credentials;
  @override
  BiliUserInfo? readCachedUserInfo() => null;
  @override
  Future<void> clearAuthKeepBuvid() async {
    credentials = credentials.clearAuthKeepBuvid();
  }

  @override
  Future<void> writeCredentials(BiliCredentials value) async {
    credentials = value;
  }

  @override
  Future<void> writeBuvid3(String value) async {
    credentials = credentials.copyWith(buvid3: value);
  }

  @override
  Future<void> writeCachedUserInfo(BiliUserInfo? user) async {}
}

class _Fixture {
  _Fixture({bool loggedIn = true}) : credentials = _CredentialStore(loggedIn) {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests.add(options);
          final path = options.uri.path;
          if (blocked.contains(path)) {
            handler.reject(
              DioException.badResponse(
                statusCode: 403,
                requestOptions: options,
                response: Response(
                  requestOptions: options,
                  statusCode: 403,
                  data: 'Forbidden',
                ),
              ),
            );
            return;
          }
          handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 200,
              data: response(options),
            ),
          );
        },
      ),
    );
    auth = BiliAuthService(store: credentials, dio: dio);
    auth.client.updateWbiKeys(
      imgKey: 'abcdefghijklmnopqrstuvwxyz012345',
      subKey: 'ABCDEFGHIJKLMNOPQRSTUVWXYZ678901',
    );
    toview = BiliToviewStore(auth);
  }

  final _CredentialStore credentials;
  final dio = Dio();
  final requests = <RequestOptions>[];
  final blocked = <String>{};
  late final BiliAuthService auth;
  late final BiliToviewStore toview;
  Map<String, Object?> Function(RequestOptions) response = (_) => _ok({});

  void dispose() {
    toview.dispose();
    auth.dispose();
    dio.close();
  }
}

Map<String, Object?> _ok(Object? data) => {'code': 0, 'data': data};

Map<String, Object> _history(int aid, DateTime date) => {
  'kid': aid,
  'title': '视频 $aid',
  'author_name': 'UP $aid',
  'duration': 120,
  'progress': 38,
  'view_at': date.millisecondsSinceEpoch ~/ 1000,
  'history': {'oid': aid, 'cid': aid + 10, 'business': 'archive'},
};

Widget _withRoutes(
  Widget home, {
  void Function(BiliVideoRouteArgs)? onVideo,
  void Function(ImageViewerRouteArgs)? onPreview,
}) => ModularApp(
  module: createModule(
    register: (module) {
      module
        ..route('/', child: (_, _) => home)
        ..route(
          '/bili/login',
          child: (_, _) => const Scaffold(body: Text('扫码登录页')),
        )
        ..route(
          ImageViewer.routePath,
          child: (_, state) {
            onPreview?.call(state.arguments as ImageViewerRouteArgs);
            return Scaffold(appBar: AppBar(title: const Text('图片预览页')));
          },
        )
        ..route(
          '/bili/video',
          child: (_, state) {
            onVideo?.call(state.arguments as BiliVideoRouteArgs);
            return const Scaffold(body: Text('视频详情页'));
          },
        );
    },
  ),
  child: Builder(
    builder: (context) =>
        MaterialApp.router(routerConfig: ModularApp.routerConfigOf(context)),
  ),
);

Future<void> _unmount(WidgetTester tester, _Fixture fixture) async {
  await tester.pumpWidget(const SizedBox.shrink());
  fixture.dispose();
}

void main() {
  test('历史按本地日历分组，跨月和午夜仍正确', () {
    final now = DateTime(2026, 12, 1, 0, 15);
    expect(biliHistoryDay(DateTime(2026, 12, 1), now), '今天');
    expect(biliHistoryDay(DateTime(2026, 11, 30, 23, 59), now), '昨天');
    expect(biliHistoryDay(DateTime(2026, 11, 29, 23, 59), now), '更早');
  });

  testWidgets('历史推进完整游标、去重、分组，并传递分 P 与进度', (tester) async {
    final fixture = _Fixture();
    final now = DateTime.now();
    final today = _history(11, now);
    final yesterday = _history(12, DateTime(now.year, now.month, now.day - 1));
    final older = _history(13, DateTime(now.year, now.month, now.day - 2));
    final cursor = {
      'max': 12,
      'view_at': yesterday['view_at'],
      'business': 'archive',
    };
    fixture.response = (request) {
      if (request.uri.path == _toviewPath) return _ok({'list': []});
      if (request.method == 'POST') return _ok(null);
      return _ok({
        'list': request.uri.queryParameters.containsKey('max')
            ? [yesterday, older]
            : [today, yesterday],
        'cursor': cursor,
      });
    };
    BiliVideoRouteArgs? opened;
    await tester.pumpWidget(
      _withRoutes(
        BiliHistoryPage(toview: fixture.toview),
        onVideo: (arguments) => opened = arguments,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('今天'), findsOneWidget);
    expect(find.text('昨天'), findsOneWidget);
    expect(find.text('UP 11\n00:38 / 02:00'), findsOneWidget);

    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();
    final pages = fixture.requests.where(
      (request) => request.uri.path == _historyPath,
    );
    expect(pages.length, 2);
    expect(pages.last.uri.queryParameters, {
      'type': 'all',
      'ps': '20',
      ...cursor.map((key, value) => MapEntry(key, value.toString())),
    });
    expect(find.text('视频 12'), findsOneWidget);
    expect(find.text('更早'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);

    await tester.tap(find.byTooltip('删除历史记录').first);
    await tester.pumpAndSettle();
    expect(find.text('视频 11'), findsNothing);
    final deletion = fixture.requests.last;
    expect(deletion.uri.path, '/x/v2/history/delete');
    expect(deletion.data, {'kid': 'archive_11', 'csrf': _csrf});

    await tester.tap(find.text('视频 12'));
    await tester.pumpAndSettle();
    expect(opened?.cid, 22);
    expect(opened?.initialPosition, const Duration(seconds: 38));
    await _unmount(tester, fixture);
  });

  testWidgets('稍后再看加入、移除、清空，按钮共享服务端确认后的状态', (tester) async {
    final fixture = _Fixture();
    final saved = {'aid': 7, 'title': '原有视频'};
    final candidate = BiliVideoSummary.fromRcmdJson({'aid': 8, 'title': '新视频'});
    final queue = <Map<String, Object>>[saved];
    fixture.response = (request) {
      switch (request.uri.path) {
        case _toviewPath:
          return _ok({'list': queue.toList()});
        case '$_toviewPath/add':
          queue.add({'aid': 8, 'title': '新视频'});
        case '$_toviewPath/del':
          queue.removeWhere((item) => item['aid'] == request.data['aid']);
        case '$_toviewPath/clear':
          queue.clear();
      }
      return _ok(null);
    };
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              BiliToviewButton(
                store: fixture.toview,
                video: candidate,
                onLogin: () {},
              ),
              Expanded(child: BiliToviewPage(store: fixture.toview)),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    fixture.blocked.add('$_toviewPath/add');
    await tester.tap(find.byTooltip('加入稍后再看'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('加入稍后再看'), findsOneWidget);
    expect(find.text('新视频'), findsNothing);
    expect(queue, [saved]);
    fixture.blocked.clear();

    await tester.tap(find.byTooltip('加入稍后再看'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('已加入稍后再看'), findsOneWidget);
    expect(find.text('新视频'), findsOneWidget);
    await tester.tap(find.byTooltip('移除').first);
    await tester.pumpAndSettle();
    expect(find.byTooltip('加入稍后再看'), findsOneWidget);
    expect(find.text('新视频'), findsNothing);
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(queue, [saved]);
    await tester.tap(find.widgetWithText(FilledButton, '清空'));
    await tester.pumpAndSettle();
    expect(find.text('还没有记录'), findsOneWidget);
    final writes = fixture.requests
        .where((request) => request.method == 'POST')
        .skip(1)
        .toList();
    expect(writes.map((request) => request.uri.path), [
      '$_toviewPath/add',
      '$_toviewPath/del',
      '$_toviewPath/clear',
    ]);
    expect(writes.map((request) => request.data), [
      {'aid': 8, 'csrf': _csrf},
      {'aid': 8, 'csrf': _csrf},
      {'csrf': _csrf},
    ]);
    for (final request in writes) {
      expect(request.contentType, Headers.formUrlEncodedContentType);
      expect(request.uri.queryParameters, isEmpty);
      expect(
        request.headers.keys.map((key) => key.toLowerCase()),
        contains('cookie'),
      );
    }
    await _unmount(tester, fixture);
  });

  testWidgets('动态渲染九宫格、转发和视频卡片，并带签名推进 offset', (tester) async {
    final fixture = _Fixture();
    final pictures = List.generate(
      9,
      (i) => {'url': 'https://example.invalid/image-$i.jpg'},
    );
    final forward = {
      'id_str': '1',
      'type': 'DYNAMIC_TYPE_FORWARD',
      'modules': {
        'module_author': {'name': '转发者', 'pub_time': '刚刚'},
        'module_dynamic': {
          'major': {
            'opus': {
              'summary': {'text': '动态正文'},
              'pics': pictures,
            },
          },
        },
      },
      'orig': {
        'id_str': '2',
        'modules': {
          'module_author': {'name': '原作者'},
          'module_dynamic': {
            'major': {
              'archive': {'aid': '19', 'title': '投稿视频'},
            },
          },
        },
      },
    };
    final parsed = BiliDynamicEntry.fromJson(forward);
    expect(parsed.images, pictures.map((item) => item['url']));
    expect(
      BiliDynamicEntry.fromJson({
        'modules': {
          'module_dynamic': {
            'major': {
              'draw': {
                'items': [
                  {'src': '//example.invalid/legacy.jpg'},
                  {'src': ''},
                ],
              },
            },
          },
        },
      }).images,
      ['https://example.invalid/legacy.jpg'],
    );

    fixture.response = (request) => _ok(
      request.uri.queryParameters['offset']!.isEmpty
          ? {
              'items': [forward],
              'offset': 'opaque-123',
              'has_more': true,
            }
          : {
              'items': [
                forward,
                {'id_str': '4', 'type': 'DYNAMIC_TYPE_FORWARD'},
              ],
              'has_more': false,
            },
    );
    BiliVideoRouteArgs? opened;
    ImageViewerRouteArgs? preview;
    tester.view.physicalSize = const Size(480, 920);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      _withRoutes(
        BiliDynamicPage(auth: fixture.auth),
        onVideo: (args) => opened = args,
        onPreview: (args) => preview = args,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('刚刚'), findsOneWidget);
    expect(find.text('动态正文'), findsOneWidget);
    expect(find.text('原作者'), findsOneWidget);
    expect(find.text('转发动态'), findsOneWidget);
    expect(find.byType(BiliActivityVideoTile), findsOneWidget);
    final thumbnails = find.byWidgetPredicate(
      (widget) =>
          widget is NetworkImgLayer &&
          (widget.src?.contains('image-') ?? false),
    );
    expect(thumbnails, findsNWidgets(9));
    expect(
      tester.getTopLeft(thumbnails.at(0)).dy,
      tester.getTopLeft(thumbnails.at(2)).dy,
    );
    expect(
      tester.getTopLeft(thumbnails.at(3)).dy,
      greaterThan(tester.getTopLeft(thumbnails.at(0)).dy),
    );
    await tester.tap(thumbnails.at(4));
    await tester.pumpAndSettle();
    expect(preview?.initialIndex, 4);
    expect(preview?.imageUrls, parsed.images);
    await tester.pageBack();
    await tester.pumpAndSettle();

    tester.view.physicalSize = const Size(480, 660);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -530));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('原动态不可见'), 100);
    expect(find.text('原动态不可见'), findsOneWidget);
    expect(
      fixture.requests.map((request) => request.uri.queryParameters['offset']),
      ['', 'opaque-123'],
    );
    for (final request in fixture.requests) {
      expect(request.uri.path, _dynamicPath);
      expect(request.uri.queryParameters['w_rid'], matches(r'^[a-f0-9]{32}$'));
      expect(request.uri.queryParameters['wts'], isNotEmpty);
    }
    await tester.ensureVisible(find.text('投稿视频'));
    await tester.tap(find.text('投稿视频'));
    await tester.pumpAndSettle();
    expect(opened?.aid, 19);
    await _unmount(tester, fixture);
  });

  final pages = <(String, String, Widget Function(_Fixture))>[
    (
      '观看历史',
      _historyPath,
      (fixture) => BiliHistoryPage(toview: fixture.toview),
    ),
    ('稍后再看', _toviewPath, (fixture) => BiliToviewPage(store: fixture.toview)),
    ('动态', _dynamicPath, (fixture) => BiliDynamicPage(auth: fixture.auth)),
  ];
  for (final (title, path, page) in pages) {
    testWidgets('$title 未登录时打开扫码页且不请求账号接口', (tester) async {
      final fixture = _Fixture(loggedIn: false);
      await tester.pumpWidget(_withRoutes(page(fixture)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('登录后查看$title'));
      await tester.pumpAndSettle();
      expect(find.text('扫码登录页'), findsOneWidget);
      expect(fixture.requests, isEmpty);
      await _unmount(tester, fixture);
    });

    testWidgets('$title 骨架、HTTP 403 后重试与空态', (tester) async {
      final fixture = _Fixture()..blocked.add(path);
      await tester.pumpWidget(MaterialApp(home: page(fixture)));
      expect(find.byType(BiliListSkeleton), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('访问受限或触发风控（403）'), findsOneWidget);
      fixture.blocked.clear();
      fixture.response = (_) => _ok({'list': [], 'items': []});
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('还没有记录'), findsOneWidget);
      expect(
        fixture.requests.where((request) => request.uri.path == path).length,
        2,
      );
      await _unmount(tester, fixture);
    });
  }
}
