import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/bangumi/bangumi_interest.dart';
import 'package:kazumi/modules/bangumi/episode_item.dart';
import 'package:kazumi/modules/comments/comment_item.dart';
import 'package:kazumi/modules/comments/comment_response.dart';
import 'package:kazumi/pages/info/info_comments_view.dart';
import 'package:kazumi/pages/player/episode_comments_view.dart';
import 'package:kazumi/request/apis/bangumi_api.dart';
import 'package:kazumi/request/clients/bangumi_client.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/request/core/network_exception.dart';
import 'package:kazumi/services/network/bangumi_acceleration.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/bangumi_mirror_credentials.dart';
import 'package:logger/logger.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:skeletonizer/skeletonizer.dart';

void main() {
  group('BangumiClient.isP1CommentsPath and resolveRoute', () {
    test('matches subject, episode, and character p1 comments paths only', () {
      for (final path in [
        '/p1/subjects/1/comments',
        '/p1/subjects/12345/comments/',
        '/p1/episodes/123/comments',
        '/p1/episodes/123/comments/',
        '/p1/characters/456/comments',
        '/p1/characters/456/comments/',
      ]) {
        expect(BangumiClient.isP1CommentsPath(path), isTrue, reason: path);
      }

      for (final path in [
        '/p1/calendar',
        '/p1/subjects/1',
        '/p1/characters/1',
        '/v0/search/subjects',
        '/v0/subjects/1/comments',
        '/p1/subjects/1/comments/replies',
        '/p1/users/1/comments',
        '/p1/subjects//comments',
      ]) {
        expect(BangumiClient.isP1CommentsPath(path), isFalse, reason: path);
      }
    });

    test('p1 comments always resolve to direct regardless of acceleration mode',
        () {
      final commentUris = [
        Uri.parse('https://next.bgm.tv/p1/subjects/1/comments'),
        Uri.parse(
            'https://next.bgm.tv/p1/subjects/1/comments?limit=20&offset=0'),
        Uri.parse('https://next.bgm.tv/p1/episodes/123/comments'),
        Uri.parse('https://next.bgm.tv/p1/episodes/123/comments?foo=bar'),
        Uri.parse('https://next.bgm.tv/p1/characters/456/comments'),
        Uri.parse('https://next.bgm.tv/p1/characters/456/comments?offset=10'),
      ];

      for (final mode in BangumiAcceleration.values) {
        for (final uri in commentUris) {
          expect(
            BangumiClient.resolveRoute(
              uri,
              requiresAuth: false,
              currentAcceleration: mode,
            ),
            BangumiAcceleration.direct,
            reason: 'uri=$uri mode=$mode',
          );
        }
      }
    });

    test('non-comment Bangumi endpoints still follow mirror and ECH modes', () {
      final nonCommentUris = [
        Uri.parse('https://next.bgm.tv/p1/calendar'),
        Uri.parse('https://next.bgm.tv/p1/subjects/1'),
        Uri.parse('https://next.bgm.tv/p1/characters/1'),
        Uri.parse('https://api.bgm.tv/v0/search/subjects?limit=20&offset=0'),
      ];

      for (final uri in nonCommentUris) {
        expect(
          BangumiClient.resolveRoute(
            uri,
            requiresAuth: false,
            currentAcceleration: BangumiAcceleration.mirror,
          ),
          BangumiAcceleration.mirror,
          reason: 'mirror uri=$uri',
        );
        expect(
          BangumiClient.resolveRoute(
            uri,
            requiresAuth: false,
            currentAcceleration: BangumiAcceleration.ech,
          ),
          BangumiAcceleration.ech,
          reason: 'ech uri=$uri',
        );
      }

      expect(
        BangumiClient.resolveRoute(
          Uri.parse('https://api.bgm.tv/v0/me'),
          requiresAuth: true,
          currentAcceleration: BangumiAcceleration.mirror,
        ),
        BangumiAcceleration.ech,
      );

      expect(
        BangumiClient.resolveRoute(
          Uri.parse('https://api.kazumi.fyi/kazumi/v1/popular/subjects'),
          requiresAuth: false,
          currentAcceleration: BangumiAcceleration.mirror,
        ),
        BangumiAcceleration.direct,
      );
    });
  });

  group('BangumiClient & BangumiApi comments routing and fallback', () {
    late Directory directory;
    late PathProviderPlatform originalPathProvider;
    late _MockAdapter adapter;

    setUpAll(() async {
      Logger.level = Level.off;
      directory =
          await Directory.systemTemp.createTemp('kazumi_comments_routing_');
      originalPathProvider = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _TestPaths(directory.path);
      Hive.init(directory.path);
      await GStorage.init();
    });

    setUp(() async {
      resetBangumiMirrorCredentialsProviderForTesting();
      await GStorage.putSetting(SettingsKeys.bangumiAccessToken, '');
      await GStorage.putSetting(SettingsKeys.bangumiSyncEnable, false);
      await GStorage.putSetting(SettingsKeys.bangumiAcceleration, 'mirror');
      await GStorage.putSetting(SettingsKeys.enableBangumiProxy, true);
      DioFactory.reset();
      adapter = _MockAdapter();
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

    for (final withCredentials in [false, true]) {
      test(
        'mirror mode (${withCredentials ? "with" : "without"} credentials) sends all p1 comments directly to next.bgm.tv',
        () async {
          if (withCredentials) {
            setBangumiMirrorCredentialsProviderForTesting(
              () => const <String, String>{
                'id': 'test-app-id',
                'value': 'test-app-key',
              },
            );
          }

          adapter.respond = (request) async {
            if (request.uri.path == '/p1/subjects/1001/comments') {
              return _json({
                'data': [_subjectCommentJson(nickname: 'Alice', text: '不错')],
                'total': 1,
              });
            }
            if (request.uri.path == '/p1/episodes/2002/comments') {
              return _json([_threadCommentJson(nickname: 'Bob', text: '神回')]);
            }
            if (request.uri.path == '/p1/characters/3003/comments') {
              return _json([_threadCommentJson(nickname: 'Carol', text: '可爱')]);
            }
            throw StateError('Unexpected path: ${request.uri}');
          };

          final subjectRes = await BangumiApi.getBangumiCommentsByID(1001);
          final episodeRes =
              await BangumiApi.getBangumiCommentsByEpisodeID(2002);
          final characterRes =
              await BangumiApi.getCharacterCommentsByCharacterID(3003);

          expect(subjectRes.commentList, hasLength(1));
          expect(subjectRes.total, 1);
          expect(episodeRes.commentList, hasLength(1));
          expect(characterRes.commentList, hasLength(1));

          expect(adapter.requests, hasLength(3));
          for (final req in adapter.requests) {
            expect(req.uri.host, 'next.bgm.tv');
            expect(req.headers.containsKey('X-AppId'), isFalse);
            expect(req.headers.containsKey('X-Signature'), isFalse);
            expect(req.extra['ech'], isNull);
          }
          expect(
            adapter.requests[0].uri,
            Uri.parse(
              'https://next.bgm.tv/p1/subjects/1001/comments?limit=20&offset=0',
            ),
          );
          expect(
            adapter.requests[1].uri,
            Uri.parse('https://next.bgm.tv/p1/episodes/2002/comments'),
          );
          expect(
            adapter.requests[2].uri,
            Uri.parse('https://next.bgm.tv/p1/characters/3003/comments'),
          );
        },
      );
    }

    test(
      'direct p1 comments connectivity failure retries api.bgm.tv then api.bgmapi.com',
      () async {
        for (final errorType in [
          DioExceptionType.connectionTimeout,
          DioExceptionType.connectionError,
        ]) {
          adapter.requests.clear();
          adapter.respond = (request) => throw DioException(
                requestOptions: request,
                type: errorType,
              );

          await expectLater(
            BangumiApi.getBangumiCommentsByID(1001),
            throwsA(isA<NetworkException>()),
          );
          // 三个评论域名都要试过，顺序固定：next → api → 免签名镜像
          expect(adapter.requests, hasLength(3));
          expect(
            adapter.requests.map((r) => r.uri.host).toList(),
            ['next.bgm.tv', 'api.bgm.tv', 'api.bgmapi.com'],
          );
        }
      },
    );

    for (final status in [401, 404]) {
      test(
        'mirror HTTP $status on /p1/subjects and /v0/subjects falls back once to direct official host',
        () async {
          setBangumiMirrorCredentialsProviderForTesting(
            () => const <String, String>{
              'id': 'test-app-id',
              'value': 'test-app-key',
            },
          );

          for (final pair in [
            (
              url: 'https://next.bgm.tv/p1/subjects/1',
              expectedHost: 'next.bgm.tv',
            ),
            (
              url: 'https://api.bgm.tv/v0/subjects/1',
              expectedHost: 'api.bgm.tv',
            ),
          ]) {
            adapter.requests.clear();
            adapter.respond = (request) async {
              if (request.uri.host == 'api.kazumi.fyi') {
                return _json({'error': 'mirror-$status'}, status: status);
              }
              return _json({'id': 1, 'name': 'ok'});
            };

            final result = await BangumiClient.instance.get(pair.url);

            expect(result, {'id': 1, 'name': 'ok'});
            expect(adapter.requests, hasLength(2));
            expect(adapter.requests[0].uri.host, 'api.kazumi.fyi');
            expect(adapter.requests[1].uri, Uri.parse(pair.url));
            expect(adapter.requests[1].uri.host, pair.expectedHost);
            expect(adapter.requests[1].headers.containsKey('X-AppId'), isFalse);
            expect(
                adapter.requests[1].headers.containsKey('X-Signature'), isFalse);
            expect(adapter.requests[1].extra['ech'], isNull);
          }
        },
      );

      test(
        'mirror HTTP $status retries only once when direct official host also fails',
        () async {
          adapter.respond = (request) async {
            if (request.uri.host == 'api.kazumi.fyi') {
              return _json({'error': 'mirror-$status'}, status: status);
            }
            return _json({'error': 'direct-503'}, status: 503);
          };

          await expectLater(
            BangumiClient.instance.get('https://api.bgm.tv/v0/subjects/1'),
            throwsA(
              isA<NetworkException>()
                  .having((e) => e.statusCode, 'statusCode', 503),
            ),
          );

          expect(adapter.requests, hasLength(2));
          expect(adapter.requests[0].uri.host, 'api.kazumi.fyi');
          expect(adapter.requests[1].uri.host, 'api.bgm.tv');
        },
      );
    }

    for (final status in [403, 500]) {
      test('mirror HTTP $status does not fall back to direct', () async {
        adapter.respond = (_) async => _json({'error': status}, status: status);

        await expectLater(
          BangumiClient.instance.get('https://next.bgm.tv/p1/subjects/1'),
          throwsA(
            isA<NetworkException>()
                .having((e) => e.statusCode, 'statusCode', status),
          ),
        );

        expect(adapter.requests, hasLength(1));
        expect(adapter.requests.single.uri.host, 'api.kazumi.fyi');
      });
    }

    test(
        'malformed HTTP 200 error body is rejected on every comment host and surfaces a network error',
        () async {
      adapter.respond =
          (_) async => _json({'code': 404, 'error': 'Not Found'}, status: 200);

      // 三个域名都返回「200 + 错误体」时，不应该被当成成功（旧行为会把它当解析失败），
      // 而是统一抛可操作的整体网络错误。
      await expectLater(
        BangumiApi.getBangumiCommentsByID(1001),
        throwsA(isA<NetworkException>()),
      );
      await expectLater(
        BangumiApi.getBangumiCommentsByEpisodeID(2002),
        throwsA(isA<NetworkException>()),
      );
      await expectLater(
        BangumiApi.getCharacterCommentsByCharacterID(3003),
        throwsA(isA<NetworkException>()),
      );
      // 每个接口都把三个域名试满
      expect(adapter.requests.where((r) => r.uri.host == 'next.bgm.tv'),
          isNotEmpty);
      expect(
          adapter.requests.where((r) => r.uri.host == 'api.bgmapi.com'),
          isNotEmpty);
    });

    test('CommentResponse.fromJson distinguishes genuine empty payload from malformed payload',
        () {
      final empty = CommentResponse.fromJson({'data': <dynamic>[], 'total': 0});
      expect(empty.commentList, isEmpty);
      expect(empty.total, 0);

      expect(
        () => CommentResponse.fromJson({'code': 404, 'error': 'Not Found'}),
        throwsFormatException,
      );
      expect(
        () => CommentResponse.fromJson({'data': <dynamic>[]}),
        throwsFormatException,
      );
    });

    test('formatBangumiCommentError produces clear Chinese error messages', () {
      expect(
        formatBangumiCommentError(
          const NetworkException(
            type: NetworkExceptionType.badResponse,
            message: '服务器异常，请稍后重试！',
            statusCode: 404,
          ),
        ),
        contains('HTTP 404'),
      );
      expect(
        formatBangumiCommentError(
          const NetworkException(
            type: NetworkExceptionType.connectionTimeout,
            message: '网络连接超时，请检查网络设置',
          ),
        ),
        contains('超时'),
      );
      expect(
        formatBangumiCommentError(const FormatException('bad payload')),
        contains('格式异常'),
      );
    });
  });

  group('Comment views explicit error states', () {
    testWidgets(
      'InfoCommentsView shows explicit error message and retry button when empty and failed',
      (tester) async {
        var retryCount = 0;
        const errMsg = 'Bangumi 服务请求失败（HTTP 503），请稍后重试。';

        await tester.pumpWidget(
          _wrapInNestedScrollView(
            InfoCommentsView(
              interest: null,
              comments: const [],
              isLoading: false,
              hasLoaded: false,
              hasError: true,
              errorMessage: errMsg,
              onReviewTap: () {},
              onRetry: () => retryCount++,
              onLoadMore: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('评论加载失败'), findsOneWidget);
        expect(find.text(errMsg), findsOneWidget);
        expect(find.text('重试'), findsOneWidget);
        expect(find.byType(Skeletonizer), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);

        await tester.tap(find.text('重试'));
        await tester.pump();
        expect(retryCount, 1);
      },
    );

    testWidgets(
      'InfoCommentsView keeps explicit error message and retry button when ownComment exists',
      (tester) async {
        var retryCount = 0;
        var loadMoreCount = 0;
        const errMsg = '网络连接超时，请检查网络设置';

        final interest = BangumiInterest(
          id: 1,
          rate: 8,
          type: 3,
          comment: '我自己的短评',
          tags: const [],
          epStatus: 1,
          volStatus: 0,
          updatedAt: 1700000000,
          user: _testUser(nickname: '我自己'),
        );

        await tester.pumpWidget(
          _wrapInNestedScrollView(
            InfoCommentsView(
              interest: interest,
              comments: const [],
              isLoading: false,
              hasLoaded: false,
              hasError: true,
              errorMessage: errMsg,
              onReviewTap: () {},
              onRetry: () => retryCount++,
              onLoadMore: () => loadMoreCount++,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('我自己的短评'), findsOneWidget);
        expect(find.text('评论加载失败'), findsOneWidget);
        expect(find.text(errMsg), findsOneWidget);
        expect(find.text('重试'), findsOneWidget);

        await tester.tap(find.text('重试'));
        await tester.pump();
        expect(retryCount, 1);
        expect(loadMoreCount, 0);
      },
    );

    testWidgets(
      'InfoCommentsView shows pagination error card and triggers onLoadMore when comments exist',
      (tester) async {
        var retryCount = 0;
        var loadMoreCount = 0;
        const errMsg = '响应超时，请稍后重试！';

        await tester.pumpWidget(
          _wrapInNestedScrollView(
            InfoCommentsView(
              interest: null,
              comments: [
                CommentItem(
                  user: _testUser(nickname: '路人甲'),
                  comment: Comment(
                    rate: 9,
                    comment: '第一页评论',
                    updatedAt: 1700000000,
                  ),
                ),
              ],
              isLoading: false,
              hasLoaded: true,
              hasError: true,
              errorMessage: errMsg,
              onReviewTap: () {},
              onRetry: () => retryCount++,
              onLoadMore: () => loadMoreCount++,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('第一页评论'), findsOneWidget);
        expect(find.text('更多评论加载失败'), findsOneWidget);
        expect(find.text(errMsg), findsOneWidget);
        expect(find.text('重试'), findsOneWidget);

        await tester.tap(find.text('重试'));
        await tester.pump();
        expect(retryCount, 0);
        expect(loadMoreCount, 1);
      },
    );

    testWidgets(
      'EpisodeCommentsView displays explicit errorMessage on empty failure and refresh banner',
      (tester) async {
        var refreshCount = 0;
        const errMsg = 'Bangumi 评论接口不可用（HTTP 404），请稍后重试。';

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: EpisodeCommentsView(
                episode: 1,
                episodeInfo: EpisodeInfo.fromTemplate(),
                comments: const [],
                isLoading: false,
                hasError: true,
                errorMessage: errMsg,
                isAscending: false,
                onToggleSort: () {},
                onSelectEpisode: () {},
                onRefresh: () => refreshCount++,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('评论暂时未能加载'), findsOneWidget);
        expect(find.text(errMsg), findsOneWidget);
        expect(find.text('重试'), findsOneWidget);

        await tester.tap(find.text('重试'));
        await tester.pump();
        expect(refreshCount, 1);

        // Refresh error with existing comments shows concise error text in banner.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: EpisodeCommentsView(
                episode: 1,
                episodeInfo: EpisodeInfo.fromTemplate(),
                comments: [
                  EpisodeCommentItem(
                    comment: EpisodeComment(
                      user: _testUser(nickname: '观众'),
                      comment: '已有讨论内容',
                      createdAt: 1700000000,
                    ),
                    replies: const [],
                  ),
                ],
                isLoading: false,
                hasError: true,
                errorMessage: errMsg,
                isAscending: false,
                onToggleSort: () {},
                onSelectEpisode: () {},
                onRefresh: () => refreshCount++,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('刷新失败，已保留当前讨论'), findsOneWidget);
        expect(find.text(errMsg), findsOneWidget);

        await tester.tap(find.text('重试'));
        await tester.pump();
        expect(refreshCount, 2);
      },
    );
  });
}

Widget _wrapInNestedScrollView(Widget child) {
  return MaterialApp(
    home: Scaffold(
      body: NestedScrollView(
        headerSliverBuilder: (context, _) => [
          SliverOverlapAbsorber(
            handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
            sliver: const SliverToBoxAdapter(child: SizedBox.shrink()),
          ),
        ],
        body: child,
      ),
    ),
  );
}

User _testUser({required String nickname}) => User(
      id: 42,
      username: 'user42',
      nickname: nickname,
      avatar: UserAvatar(small: '', medium: '', large: ''),
      sign: '',
      joinedAt: 0,
    );

Map<String, dynamic> _subjectCommentJson({
  required String nickname,
  required String text,
}) =>
    {
      'user': {
        'id': 1,
        'username': 'u1',
        'nickname': nickname,
        'avatar': {'small': '', 'medium': '', 'large': ''},
        'sign': '',
        'joinedAt': 0,
      },
      'rate': 8,
      'comment': text,
      'updatedAt': 1700000000,
    };

Map<String, dynamic> _threadCommentJson({
  required String nickname,
  required String text,
}) =>
    {
      'user': {
        'id': 2,
        'username': 'u2',
        'nickname': nickname,
        'avatar': {'small': '', 'medium': '', 'large': ''},
        'sign': '',
        'joinedAt': 0,
      },
      'content': text,
      'createdAt': 1700000000,
      'replies': <dynamic>[],
    };

ResponseBody _json(Object data, {int status = 200}) => ResponseBody.fromString(
      jsonEncode(data),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );

class _MockAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  Future<ResponseBody> Function(RequestOptions) respond =
      (_) async => _json({});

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
