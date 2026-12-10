// B 站用户主页跳转入口与整合测试：
// 覆盖视频卡片、视频详情页、关注动态页（含转发原作者）、评论区（含二级回复）与用户主页双 Tab 联动。

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/danmaku/danmaku_module.dart';
import 'package:kazumi/pages/bili/bili_dynamic_page.dart';
import 'package:kazumi/pages/bili/bili_playback_adapter.dart';
import 'package:kazumi/pages/bili/bili_search_page.dart';
import 'package:kazumi/pages/bili/bili_user_page.dart';
import 'package:kazumi/pages/bili/bili_video_page.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_comment_list.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_video_card.dart';
import 'package:kazumi/repositories/bili_search_history_repository.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_comment.dart';
import 'package:kazumi/services/bili/bili_danmaku.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_search.dart';
import 'package:kazumi/services/bili/bili_user.dart';
import 'package:kazumi/services/bili/bili_user_dynamic.dart';
import 'package:kazumi/services/bili/bili_video.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;

  @override
  Future<String?> getTemporaryPath() async => path;
}

class _FakeDanmakuService extends BiliDanmakuService {
  _FakeDanmakuService(super.client);

  @override
  Future<List<DanmakuEntry>> fetchDanmakuEntries(
    int cid, {
    CancelToken? cancelToken,
  }) async => const <DanmakuEntry>[];
}

class _MemoryBiliSearchHistoryRepository implements BiliSearchHistoryRepository {
  final List<String> _items = <String>[];

  @override
  List<String> getAllHistories() => List<String>.unmodifiable(_items);

  @override
  Future<void> saveHistory(String keyword) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) return;
    _items
      ..remove(trimmed)
      ..insert(0, trimmed);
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

class _NavCredentialStore implements BiliCredentialStore {
  _NavCredentialStore({bool loggedIn = true})
    : _credentials = loggedIn
          ? const BiliCredentials(
              sessdata: 'FAKE_NAV_SESSION',
              biliJct: 'FAKE_NAV_CSRF',
              buvid3: 'FAKE_NAV_BUVID3',
            )
          : const BiliCredentials(buvid3: 'FAKE_NAV_BUVID3');

  BiliCredentials _credentials;

  @override
  BiliCredentials readCredentials() => _credentials;

  @override
  Future<void> writeCredentials(BiliCredentials value) async {
    _credentials = value;
  }

  @override
  Future<void> clearAuthKeepBuvid() async {
    _credentials = _credentials.clearAuthKeepBuvid();
  }

  @override
  Future<void> writeBuvid3(String value) async {
    _credentials = _credentials.copyWith(buvid3: value);
  }

  @override
  BiliUserInfo? readCachedUserInfo() => null;

  @override
  Future<void> writeCachedUserInfo(BiliUserInfo? userInfo) async {}
}

class _NoopPlayerBackend implements BiliMediaPlayerBackend {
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
  Duration get position => Duration.zero;

  @override
  Duration get duration => const Duration(minutes: 2);

  @override
  Duration get buffer => Duration.zero;

  @override
  bool get playing => false;

  @override
  bool get buffering => false;

  @override
  double get rate => 1.0;

  @override
  double get volume => 100.0;

  @override
  Future<void> openMedia(BiliPlaybackOpenRequest request) async {}

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> playOrPause() async {}

  @override
  Future<void> seek(Duration position) async {}

  @override
  Future<void> setRate(double rate) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> stop() async {}

  @override
  Widget buildVideoSurface(BuildContext context, {BoxFit fit = BoxFit.contain}) =>
      const ColoredBox(color: Colors.black);

  @override
  Future<void> dispose() async {
    await _pos.close();
    await _dur.close();
    await _buf.close();
    await _playing.close();
    await _buffering.close();
    await _completed.close();
    await _error.close();
  }
}

class _NavFixture {
  _NavFixture({bool loggedIn = true}) {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests.add(options);
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: 200,
              data: responder(options),
            ),
          );
        },
      ),
    );
    auth = BiliAuthService(
      store: _NavCredentialStore(loggedIn: loggedIn),
      dio: dio,
    );
    auth.client.updateWbiKeys(
      imgKey: 'abcdefghijklmnopqrstuvwxyz012345',
      subKey: 'ABCDEFGHIJKLMNOPQRSTUVWXYZ678901',
    );
  }

  final Dio dio = Dio();
  final List<RequestOptions> requests = <RequestOptions>[];
  late final BiliAuthService auth;
  Map<String, Object?> Function(RequestOptions options) responder = (_) =>
      const <String, Object?>{'code': 0, 'data': <String, Object?>{}};

  void dispose() {
    auth.dispose();
    dio.close();
  }
}

Widget _modularHost(
  Widget home, {
  required void Function(BiliUserRouteArgs args) onUserRoute,
}) {
  return ModularApp(
    module: createModule(
      register: (c) {
        c
          ..route('/', child: (_, _) => home)
          ..route(
            '/bili/user',
            child: (_, state) {
              final args = state.arguments as BiliUserRouteArgs;
              onUserRoute(args);
              return Scaffold(
                appBar: AppBar(title: Text('用户空间:${args.mid}')),
                body: Text('已进入:${args.initialName}'),
              );
            },
          );
      },
    ),
    child: Builder(
      builder: (context) =>
          MaterialApp.router(routerConfig: ModularApp.routerConfigOf(context)),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late PathProviderPlatform originalPathProvider;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('kazumi_bili_user_nav_');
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

  testWidgets('视频卡片点击 UP 主名跳转用户主页，点击卡片主体仍打开视频', (tester) async {
    BiliUserRouteArgs? openedUser;
    var openedVideo = false;
    const video = BiliVideoSummary(
      aid: 101,
      bvid: 'BV1card00001',
      title: '测试推荐视频标题',
      cover: '',
      duration: 185,
      pubdate: 1700000000,
      owner: BiliOwner(mid: 8801, name: '卡片UP主', face: ''),
      stat: BiliVideoStat(view: 12000, danmaku: 320),
    );

    await tester.pumpWidget(
      _modularHost(
        Scaffold(
          body: SizedBox(
            width: 220,
            height: 240,
            child: BiliVideoCard(
              video: video,
              onTap: () => openedVideo = true,
            ),
          ),
        ),
        onUserRoute: (args) => openedUser = args,
      ),
    );
    await tester.pumpAndSettle();

    // 点击卡片标题打开视频。
    await tester.tap(find.text('测试推荐视频标题'));
    await tester.pumpAndSettle();
    expect(openedVideo, isTrue);
    expect(openedUser, isNull);

    // 点击 UP 主名进入用户主页。
    await tester.tap(find.byKey(const ValueKey('bili_video_card_owner_BV1card00001_8801')));
    await tester.pumpAndSettle();
    expect(openedUser?.mid, 8801);
    expect(openedUser?.initialName, '卡片UP主');
    expect(find.text('用户空间:8801'), findsOneWidget);
  });

  testWidgets('视频详情页点击 UP 主头像/昵称跳转用户主页', (tester) async {
    final fixture = _NavFixture();
    fixture.responder = (options) {
      switch (options.uri.path) {
        case '/x/web-interface/view':
          return <String, Object?>{
            'code': 0,
            'data': <String, Object?>{
              'aid': 202,
              'bvid': 'BV1detail001',
              'cid': 303,
              'title': '详情测试视频',
              'desc': '视频简介内容',
              'pic': '',
              'duration': 120,
              'pubdate': 1700000000,
              'tname': '动画',
              'owner': <String, Object?>{
                'mid': 9902,
                'name': '详情UP主',
                'face': '',
              },
              'stat': <String, Object?>{'view': 5000, 'danmaku': 60, 'reply': 1},
              'pages': <Object?>[
                <String, Object?>{'cid': 303, 'page': 1, 'part': 'P1', 'duration': 120},
              ],
            },
          };
        case '/x/web-interface/archive/related':
          return const <String, Object?>{'code': 0, 'data': <Object?>[]};
        default:
          return const <String, Object?>{'code': 0, 'data': <String, Object?>{}};
      }
    };

    BiliUserRouteArgs? openedUser;
    final videoService = BiliVideoService(
      fixture.auth.client,
      authService: fixture.auth,
    );
    await tester.pumpWidget(
      _modularHost(
        BiliVideoDetailPage(
          args: const BiliVideoRouteArgs(
            bvid: 'BV1detail001',
            aid: 202,
            cid: 303,
            title: '详情测试视频',
          ),
          authService: fixture.auth,
          videoService: videoService,
          commentService: BiliCommentService(fixture.auth.client),
          danmakuService: _FakeDanmakuService(fixture.auth.client),
          backendFactory: _NoopPlayerBackend.new,
          autoPlay: false,
        ),
        onUserRoute: (args) => openedUser = args,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('详情UP主'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('bili_video_owner_entry')));
    await tester.pumpAndSettle();

    expect(openedUser?.mid, 9902);
    expect(openedUser?.initialName, '详情UP主');
    expect(find.text('用户空间:9902'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    fixture.dispose();
  });

  testWidgets('动态页点击作者与转发原作者均可跳转用户主页', (tester) async {
    final fixture = _NavFixture();
    fixture.responder = (options) {
      if (options.uri.path == '/x/polymer/web-dynamic/v1/feed/all') {
        return <String, Object?>{
          'code': 0,
          'data': <String, Object?>{
            'has_more': false,
            'offset': '',
            'items': <Object?>[
              <String, Object?>{
                'id_str': 'dyn-nav-1',
                'type': 'DYNAMIC_TYPE_FORWARD',
                'modules': <String, Object?>{
                  'module_author': <String, Object?>{
                    'mid': 7701,
                    'name': '转发动态UP',
                    'face': '',
                    'pub_time': '刚刚',
                  },
                  'module_dynamic': <String, Object?>{
                    'desc': <String, Object?>{'text': '转发评论'},
                  },
                },
                'orig': <String, Object?>{
                  'id_str': 'dyn-nav-orig',
                  'type': 'DYNAMIC_TYPE_WORD',
                  'modules': <String, Object?>{
                    'module_author': <String, Object?>{
                      'mid': 7702,
                      'name': '原动态UP',
                      'face': '',
                      'pub_time': '1小时前',
                    },
                    'module_dynamic': <String, Object?>{
                      'desc': <String, Object?>{'text': '原始动态正文'},
                    },
                  },
                },
              },
            ],
          },
        };
      }
      return const <String, Object?>{'code': 0, 'data': <String, Object?>{}};
    };

    final openedUsers = <BiliUserRouteArgs>[];
    await tester.pumpWidget(
      _modularHost(
        BiliDynamicPage(auth: fixture.auth),
        onUserRoute: openedUsers.add,
      ),
    );
    await tester.pumpAndSettle();

    // 点击外层动态作者进入 7701。
    await tester.tap(find.byKey(const ValueKey('bili_dynamic_author_dyn-nav-1_7701')));
    await tester.pumpAndSettle();
    expect(openedUsers.last.mid, 7701);
    expect(openedUsers.last.initialName, '转发动态UP');

    // 返回动态页后点击转发原动态作者进入 7702。
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('bili_dynamic_author_dyn-nav-orig_7702')));
    await tester.pumpAndSettle();
    expect(openedUsers.last.mid, 7702);
    expect(openedUsers.last.initialName, '原动态UP');

    await tester.pumpWidget(const SizedBox.shrink());
    fixture.dispose();
  });

  testWidgets('评论区点击主评论与二级回复头像/用户名跳转用户主页', (tester) async {
    final fixture = _NavFixture();
    fixture.responder = (options) {
      if (options.uri.path == '/x/v2/reply/wbi/main') {
        return <String, Object?>{
          'code': 0,
          'data': <String, Object?>{
            'cursor': <String, Object?>{
              'all_count': 1,
              'is_end': true,
              'mode': 3,
              'next': 0,
            },
            'replies': <Object?>[
              <String, Object?>{
                'rpid': 5001,
                'oid': 202,
                'type': 1,
                'root': 0,
                'parent': 0,
                'ctime': 1700000000,
                'like': 12,
                'rcount': 1,
                'content': <String, Object?>{'message': '主评论内容'},
                'member': <String, Object?>{
                  'mid': '6601',
                  'uname': '评论区路人甲',
                  'avatar': '',
                  'level_info': <String, Object?>{'current_level': 5},
                },
              },
            ],
          },
        };
      }
      if (options.uri.path == '/x/v2/reply/reply') {
        return <String, Object?>{
          'code': 0,
          'data': <String, Object?>{
            'page': <String, Object?>{'num': 1, 'size': 10, 'count': 1},
            'replies': <Object?>[
              <String, Object?>{
                'rpid': 5002,
                'oid': 202,
                'type': 1,
                'root': 5001,
                'parent': 5001,
                'ctime': 1700000100,
                'like': 3,
                'rcount': 0,
                'content': <String, Object?>{'message': '楼中楼回复'},
                'member': <String, Object?>{
                  'mid': '6602',
                  'uname': '楼中楼路人乙',
                  'avatar': '',
                },
              },
            ],
          },
        };
      }
      return const <String, Object?>{'code': 0, 'data': <String, Object?>{}};
    };

    final openedUsers = <BiliUserRouteArgs>[];
    await tester.pumpWidget(
      _modularHost(
        Scaffold(
          body: BiliCommentList(
            oid: 202,
            commentService: BiliCommentService(fixture.auth.client),
          ),
        ),
        onUserRoute: openedUsers.add,
      ),
    );
    await tester.pumpAndSettle();

    // 点击主评论头像跳转。
    await tester.tap(find.byKey(const ValueKey('bili_comment_avatar_5001')));
    await tester.pumpAndSettle();
    expect(openedUsers.last.mid, 6601);
    expect(openedUsers.last.initialName, '评论区路人甲');

    // 返回后点击主评论用户名跳转。
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('bili_comment_user_5001')));
    await tester.pumpAndSettle();
    expect(openedUsers.length, 2);
    expect(openedUsers.last.mid, 6601);

    // 返回后展开二级回复并点击二级回复用户名跳转。
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('bili_sub_reply_toggle_5001')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('bili_sub_reply_user_5002')));
    await tester.pumpAndSettle();
    expect(openedUsers.last.mid, 6602);
    expect(openedUsers.last.initialName, '楼中楼路人乙');

    await tester.pumpWidget(const SizedBox.shrink());
    fixture.dispose();
  });

  testWidgets('搜索页用户结果点击直接跳转用户主页', (tester) async {
    final fixture = _NavFixture();
    fixture.responder = (options) {
      if (options.uri.path == '/x/web-interface/wbi/search/type' &&
          options.uri.queryParameters['search_type'] == 'bili_user') {
        return <String, Object?>{
          'code': 0,
          'data': <String, Object?>{
            'page': 1,
            'pagesize': 20,
            'numResults': 1,
            'numPages': 1,
            'result': <Object?>[
              <String, Object?>{
                'mid': 4401,
                'uname': '搜索命中的UP',
                'upic': '',
                'usign': '个人简介',
                'fans': 12345,
                'videos': 30,
                'level': 6,
              },
            ],
          },
        };
      }
      return const <String, Object?>{
        'code': 0,
        'data': <String, Object?>{
          'page': 1,
          'pagesize': 20,
          'numResults': 0,
          'numPages': 0,
          'result': <Object?>[],
        },
      };
    };

    BiliUserRouteArgs? openedUser;
    await tester.pumpWidget(
      _modularHost(
        BiliSearchScreen(
          authService: fixture.auth,
          searchService: BiliSearchService(fixture.auth.client),
          biliHistoryRepository: _MemoryBiliSearchHistoryRepository(),
          initialQuery: 'UP',
        ),
        onUserRoute: (args) => openedUser = args,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('bili_search_tab_user')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('搜索命中的UP'));
    await tester.pumpAndSettle();

    expect(openedUser?.mid, 4401);
    expect(openedUser?.initialName, '搜索命中的UP');

    await tester.pumpWidget(const SizedBox.shrink());
    fixture.dispose();
  });

  testWidgets('BiliUserPage 默认动态标签页联动加载 space 动态接口', (tester) async {
    final fixture = _NavFixture();
    fixture.responder = (options) {
      switch (options.uri.path) {
        case '/x/space/wbi/acc/info':
          return <String, Object?>{
            'code': 0,
            'data': <String, Object?>{
              'mid': 3301,
              'name': '空间测试UP',
              'face': '',
              'sign': '空间签名',
              'level': 6,
            },
          };
        case '/x/relation/stat':
          return const <String, Object?>{
            'code': 0,
            'data': <String, Object?>{
              'mid': 3301,
              'following': 12,
              'follower': 34500,
            },
          };
        case '/x/space/wbi/arc/search':
          return const <String, Object?>{
            'code': 0,
            'data': <String, Object?>{
              'list': <String, Object?>{'vlist': <Object?>[]},
              'page': <String, Object?>{'pn': 1, 'ps': 20, 'count': 0},
            },
          };
        case '/x/polymer/web-dynamic/v1/feed/space':
          return <String, Object?>{
            'code': 0,
            'data': <String, Object?>{
              'has_more': false,
              'offset': '',
              'items': <Object?>[
                <String, Object?>{
                  'id_str': 'space-dyn-1',
                  'type': 'DYNAMIC_TYPE_WORD',
                  'modules': <String, Object?>{
                    'module_author': <String, Object?>{
                      'mid': 3301,
                      'name': '空间测试UP',
                      'face': '',
                      'pub_time': '5分钟前',
                    },
                    'module_dynamic': <String, Object?>{
                      'desc': <String, Object?>{'text': '这是一条用户空间动态'},
                    },
                  },
                },
              ],
            },
          };
        default:
          return const <String, Object?>{'code': 0, 'data': <String, Object?>{}};
      }
    };

    await tester.pumpWidget(
      MaterialApp(
        home: BiliUserPage(
          args: const BiliUserRouteArgs(mid: 3301),
          authService: fixture.auth,
          userService: BiliUserService(fixture.auth.client),
          userDynamicService: BiliUserDynamicService(fixture.auth.client),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 切换到「动态」标签页，验证直接加载 space 动态。
    await tester.tap(find.byKey(const ValueKey('bili_user_tab_dynamics')));
    await tester.pumpAndSettle();

    expect(find.text('这是一条用户空间动态'), findsOneWidget);
    final spaceReq = fixture.requests.firstWhere(
      (r) => r.uri.path == '/x/polymer/web-dynamic/v1/feed/space',
    );
    expect(spaceReq.uri.queryParameters['host_mid'], '3301');
    expect(spaceReq.uri.queryParameters['w_rid'], matches(r'^[a-f0-9]{32}$'));

    await tester.pumpWidget(const SizedBox.shrink());
    fixture.dispose();
  });
}
