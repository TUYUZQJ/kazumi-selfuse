import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/core_module.dart';
import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/modules/manga_server/manga_server_models.dart';
import 'package:kazumi/pages/collect/collect_controller.dart';
import 'package:kazumi/pages/history/history_controller.dart';
import 'package:kazumi/pages/manga/manga_reader_page.dart';
import 'package:kazumi/pages/manga_server/library_manga_server_view.dart';
import 'package:kazumi/pages/manga_server/manga_server_editor_page.dart';
import 'package:kazumi/pages/manga_server/manga_server_reader_page.dart';
import 'package:kazumi/pages/manga_server/manga_server_route_args.dart';
import 'package:kazumi/pages/manga_server/manga_servers_settings_page.dart';
import 'package:kazumi/pages/my/my_controller.dart';
import 'package:kazumi/pages/settings/settings_page.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/repositories/collect_crud_repository.dart';
import 'package:kazumi/repositories/danmaku_shield_repository.dart';
import 'package:kazumi/repositories/download_repository.dart';
import 'package:kazumi/repositories/history_repository.dart';
import 'package:kazumi/repositories/manga_repository.dart';
import 'package:kazumi/services/backup/backup_models.dart';
import 'package:kazumi/services/backup/backup_service.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/manga/manga_archive_service.dart';
import 'package:kazumi/services/manga_server/kavita_client.dart';
import 'package:kazumi/services/manga_server/komga_client.dart';
import 'package:kazumi/services/manga_server/manga_server_exception.dart';
import 'package:kazumi/services/manga_server/manga_server_network_utils.dart';
import 'package:kazumi/services/manga_server/manga_server_probe.dart';
import 'package:kazumi/services/manga_server/manga_server_service.dart';
import 'package:kazumi/services/manga_server/remote_manga_reader_repository.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/sync/webdav.dart';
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

String _buildMockJwt({required int expSeconds}) {
  final header = base64Url.encode(utf8.encode('{"alg":"HS256","typ":"JWT"}'));
  final payload = base64Url.encode(
    utf8.encode(jsonEncode(<String, dynamic>{'sub': 'reader', 'exp': expSeconds})),
  );
  return '$header.$payload.mocksignature';
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxSteps = 40,
}) async {
  for (var i = 0; i < maxSteps; i++) {
    if (condition()) return;
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    });
    await tester.pump(const Duration(milliseconds: 25));
  }
}

Future<void> _drainWidgetTreeAndHive(
  WidgetTester tester, {
  Duration pumpAfterUnmount = Duration.zero,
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
  late Directory snapshotsDir;
  late PathProviderPlatform originalPaths;
  HttpOverrides? originalHttpOverrides;
  late PluginsController pluginsController;
  late CollectController collectController;
  late HistoryController historyController;
  late MyController myController;
  late DanmakuShieldRepository shieldRepository;
  late JellyfinService jellyfinService;
  late WebDav webDav;
  late BackupService backupService;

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
    rootDir = await Directory.systemTemp.createTemp('kazumi_manga_server_test_');
    snapshotsDir = Directory(p.join(rootDir.path, 'snapshots'));
    await snapshotsDir.create(recursive: true);
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(rootDir.path);
    Hive.init(p.join(rootDir.path, 'hive'));
    await GStorage.init();

    pluginsController = PluginsController();
    await pluginsController.init();
    collectController = CollectController(CollectCrudRepository());
    final historyRepo = HistoryRepository(
      progressSyncAppender: ({
        required history,
        required episode,
        required road,
        required progressMs,
        required updatedAt,
      }) async {},
      deleteSyncAppender: (_) async {},
      clearSyncAppender: () async {},
    );
    historyController = HistoryController(historyRepo);
    shieldRepository = DanmakuShieldRepository();
    myController = MyController(
      historyRepo,
      DownloadRepository(),
      shieldRepository,
    );
    jellyfinService = JellyfinService();
    webDav = WebDav();
    backupService = BackupService(
      pluginsController: pluginsController,
      collectController: collectController,
      historyController: historyController,
      myController: myController,
      danmakuShieldRepository: shieldRepository,
      jellyfinService: jellyfinService,
      webDav: webDav,
      snapshotDirectoryProvider: () => snapshotsDir,
      kdfIterations: 2000,
      appVersionProvider: () => '2.4.9-test',
      platformProvider: () => 'windows',
    );
  });

  setUp(() async {
    await clearSettings();
  });

  tearDownAll(() async {
    await shieldRepository.dispose();
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    HttpOverrides.global = originalHttpOverrides;
    if (await rootDir.exists()) {
      await rootDir.delete(recursive: true);
    }
  });

  // ===========================================================================
  // 1. Komga Parsing, Auth Headers & Page URL Construction
  // ===========================================================================
  group('1. Komga parsing, auth headers & URL construction', () {
    test('builds Basic Auth and X-API-Key headers correctly', () {
      const basicCreds = MangaServerCredentials(
        username: 'reader@example.com',
        password: 'p@ss:word',
      );
      final basicHeaders = KomgaClient.buildAuthHeaders(
        authMode: MangaServerAuthMode.basic,
        credentials: basicCreds,
      );
      expect(
        basicHeaders['Authorization'],
        'Basic ${base64Encode(utf8.encode('reader@example.com:p@ss:word'))}',
      );
      expect(basicHeaders.containsKey('X-API-Key'), isFalse);

      const apiKeyCreds = MangaServerCredentials(apiKey: 'komga_key_abc123');
      final apiKeyHeaders = KomgaClient.buildAuthHeaders(
        authMode: MangaServerAuthMode.apiKey,
        credentials: apiKeyCreds,
      );
      expect(apiKeyHeaders['X-API-Key'], 'komga_key_abc123');
      expect(apiKeyHeaders.containsKey('Authorization'), isFalse);
    });

    test('constructs Komga thumbnail & page URLs preserving reverse-proxy subpaths and TIFF conversion', () {
      const baseWithSubpath = 'https://nas.example.com/komga/';
      expect(
        KomgaClient.buildSeriesThumbnailUrl(baseWithSubpath, '0ABC 123'),
        'https://nas.example.com/komga/api/v1/series/0ABC%20123/thumbnail',
      );
      expect(
        KomgaClient.buildBookThumbnailUrl(baseWithSubpath, 'book-42'),
        'https://nas.example.com/komga/api/v1/books/book-42/thumbnail',
      );
      expect(
        KomgaClient.buildPageImageUrl(
          baseWithSubpath,
          'book-42',
          3,
          mediaType: 'image/jpeg',
        ),
        'https://nas.example.com/komga/api/v1/books/book-42/pages/3',
      );
      expect(
        KomgaClient.buildPageImageUrl(
          baseWithSubpath,
          'book-42',
          4,
          mediaType: 'image/tiff',
        ),
        'https://nas.example.com/komga/api/v1/books/book-42/pages/4?convert=png',
      );
      expect(
        KomgaClient.buildPageImageUrl(
          'http://192.168.1.50:25600',
          'b1',
          1,
          mediaType: 'image/jxl',
        ),
        'http://192.168.1.50:25600/api/v1/books/b1/pages/1?convert=png',
      );
    });

    test('parses Komga libraries, series page DTO, books with readProgress, and pages', () {
      final libs = KomgaClient.parseLibrariesResponse(
        const [
          {'id': 'lib-1', 'name': '日漫', 'unavailable': false},
          {'id': 'lib-2', 'name': '离线盘', 'unavailable': true},
        ],
        serverId: 'srv-1',
      );
      expect(libs.length, 2);
      expect(libs[0].id, 'lib-1');
      expect(libs[0].name, '日漫');
      expect(libs[1].unavailable, isTrue);

      final seriesPage = KomgaClient.parseSeriesPageResponse(
        const {
          'content': [
            {
              'id': 'ser-1',
              'libraryId': 'lib-1',
              'name': 'frieren-folder',
              'lastModified': '2026-11-20T12:30:00Z',
              'booksCount': 12,
              'booksReadCount': 5,
              'booksUnreadCount': 6,
              'booksInProgressCount': 1,
              'metadata': {
                'title': '葬送的芙莉莲',
                'titleSort': 'Frieren',
                'summary': '勇者一行打倒魔王之后的故事。',
                'status': 'ONGOING',
                'tags': ['奇幻', '冒险'],
              },
              'booksMetadata': {
                'authors': [
                  {'name': '山田钟人', 'role': 'writer'},
                  {'name': '阿部司', 'role': 'penciller'},
                ],
              },
            },
          ],
          'number': 0,
          'totalPages': 3,
          'totalElements': 90,
          'last': false,
        },
        serverId: 'srv-1',
      );
      expect(seriesPage.items.length, 1);
      expect(seriesPage.hasMore, isTrue);
      expect(seriesPage.totalElements, 90);
      final ser = seriesPage.items.first;
      expect(ser.title, '葬送的芙莉莲');
      expect(ser.booksCount, 12);
      expect(ser.booksReadCount, 5);
      expect(ser.authors, ['山田钟人', '阿部司']);
      expect(ser.tags, ['奇幻', '冒险']);
      expect(ser.lastUpdatedAt, DateTime.utc(2026, 11, 20, 12, 30, 0));

      final books = KomgaClient.parseBooksResponse(
        const {
          'content': [
            {
              'id': 'bk-1',
              'seriesId': 'ser-1',
              'libraryId': 'lib-1',
              'name': 'Vol.01',
              'number': 1,
              'size': '45.2 MiB',
              'metadata': {
                'title': '第 1 卷',
                'number': '1',
                'numberSort': 1.0,
              },
              'media': {
                'status': 'READY',
                'mediaProfile': 'DIVINA',
                'pagesCount': 180,
              },
              'readProgress': {
                'page': 42,
                'completed': false,
                'lastModified': '2026-12-01T10:00:00Z',
              },
            },
            {
              'id': 'bk-epub',
              'seriesId': 'ser-1',
              'libraryId': 'lib-1',
              'name': 'Novel.epub',
              'number': 2,
              'metadata': {'title': '外传小说', 'number': '2', 'numberSort': 2.0},
              'media': {
                'status': 'READY',
                'mediaProfile': 'EPUB',
                'epubDivinaCompatible': false,
                'pagesCount': 0,
              },
            },
          ],
        },
        serverId: 'srv-1',
        seriesId: 'ser-1',
      );
      expect(books.length, 2);
      // Komga 1-based page 42 -> Kazumi 0-based index 41.
      expect(books[0].remoteReadPageIndex, 41);
      expect(books[0].remoteCompleted, isFalse);
      expect(books[0].isReadableAsImages, isTrue);
      expect(books[0].pagesCount, 180);
      expect(books[0].sizeLabel, '45.2 MiB');
      expect(
        books[0].remoteReadProgressUpdatedAt,
        DateTime.utc(2026, 12, 1, 10, 0, 0),
      );
      expect(books[1].isReadableAsImages, isFalse);

      final pages = KomgaClient.parsePagesResponse(
        const [
          {
            'number': 1,
            'fileName': '001.jpg',
            'mediaType': 'image/jpeg',
            'width': 1200,
            'height': 1800,
          },
          {
            'number': 2,
            'fileName': '002.tif',
            'mediaType': 'image/tiff',
            'width': 1200,
            'height': 1800,
          },
        ],
        baseUrl: 'http://192.168.1.10:25600',
        bookId: 'bk-1',
      );
      expect(pages.length, 2);
      expect(pages[0].index, 0);
      expect(pages[0].serverPageNumber, 1);
      expect(
        pages[0].imageUrl,
        'http://192.168.1.10:25600/api/v1/books/bk-1/pages/1',
      );
      expect(
        pages[1].imageUrl,
        'http://192.168.1.10:25600/api/v1/books/bk-1/pages/2?convert=png',
      );
    });
  });

  // ===========================================================================
  // 2. Kavita Parsing, JWT Flow & Page URL Construction
  // ===========================================================================
  group('2. Kavita parsing, JWT auth flow & URL construction', () {
    test('constructs Kavita cover & page URLs and redacts apiKey for display', () {
      const base = 'https://comics.example.com/kavita/';
      final coverUrl = KavitaClient.buildSeriesCoverUrl(
        base,
        '42',
        apiKey: 'secret_kavita_key',
      );
      expect(
        coverUrl,
        'https://comics.example.com/kavita/api/Image/series-cover?seriesId=42&apiKey=secret_kavita_key',
      );

      final pageUrl = KavitaClient.buildPageImageUrl(
        base,
        '99',
        7,
        apiKey: 'secret_kavita_key',
      );
      expect(
        pageUrl,
        'https://comics.example.com/kavita/api/Reader/image?chapterId=99&page=7&apiKey=secret_kavita_key&extractPdf=true',
      );

      final redacted = redactMangaServerUrlForDisplay(pageUrl);
      expect(redacted, isNot(contains('secret_kavita_key')));
      expect(redacted, contains('chapterId=99'));
      expect(redacted, contains('page=7'));
    });

    test('parses Kavita volumes/chapters (normal, loose-leaf, specials, epub) and JWT exp', () {
      final jwt = _buildMockJwt(expSeconds: 1900000000);
      expect(tryDecodeJwtExpiryMs(jwt), 1900000000000);
      expect(tryDecodeJwtExpiryMs('not-a-jwt'), isNull);

      final chapters = KavitaClient.parseVolumesChaptersResponse(
        const [
          {
            'id': 30,
            'name': '100000',
            'number': 100000,
            'minNumber': 100000,
            'chapters': [
              {
                'id': 301,
                'volumeId': 30,
                'range': '番外篇 Omake',
                'number': '100000',
                'isSpecial': true,
                'pages': 12,
                'pagesRead': 12,
                'sortOrder': 1,
                'files': [
                  {'format': 1},
                ],
              },
            ],
          },
          {
            'id': 20,
            'name': '-100000',
            'number': -100000,
            'minNumber': -100000,
            'chapters': [
              {
                'id': 201,
                'volumeId': 20,
                'range': '15',
                'number': '15',
                'titleName': '第 15 话 决战',
                'pages': 24,
                'pagesRead': 8,
                'sortOrder': 15,
                'files': [
                  {'format': 1},
                ],
              },
            ],
          },
          {
            'id': 10,
            'name': '1',
            'number': 1,
            'minNumber': 1,
            'chapters': [
              {
                'id': 101,
                'volumeId': 10,
                'range': '1',
                'number': '1',
                'title': 'Vol.1',
                'pages': 180,
                'pagesRead': 0,
                'sortOrder': 1,
                'files': [
                  {'format': 3}, // EPUB
                ],
              },
            ],
          },
        ],
        serverId: 'kv-1',
        seriesId: '7',
        libraryId: '2',
      );

      // Sorted: Normal volumes (rank 0) -> Loose-leaf (rank 1) -> Specials (rank 2).
      expect(chapters.length, 3);
      expect(chapters[0].id, '101');
      expect(chapters[0].volumeLabel, '第 1 卷');
      expect(chapters[0].isReadableAsImages, isFalse);
      expect(chapters[0].mediaProfile, 'EPUB');

      expect(chapters[1].id, '201');
      expect(chapters[1].volumeLabel, '连载章节');
      expect(chapters[1].title, '第 15 话 决战');
      expect(chapters[1].remoteReadPageIndex, 8);
      expect(chapters[1].remoteCompleted, isFalse);

      expect(chapters[2].id, '301');
      expect(chapters[2].volumeLabel, '番外篇');
      expect(chapters[2].remoteCompleted, isTrue);
      expect(chapters[2].remoteReadPageIndex, 11);
    });

    test('Kavita live loopback JWT exchange, Bearer calls, 401 auto-refresh, and invalid API Key failure', () async {
      const validApiKey = 'kv_live_api_key_999';
      final staleJwt = _buildMockJwt(expSeconds: 2500000000);
      final freshJwt = _buildMockJwt(expSeconds: 2600000000);
      var authCalls = 0;
      var rejectedStaleOnce = false;
      String? lastSeriesBody;
      String? lastProgressBody;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        final path = request.uri.path;
        if (path == '/api/Plugin/authenticate' && request.method == 'POST') {
          authCalls++;
          final suppliedKey = request.uri.queryParameters['apiKey'] ??
              request.headers.value('x-api-key');
          if (suppliedKey != validApiKey) {
            request.response.statusCode = HttpStatus.unauthorized;
            await request.response.close();
            return;
          }
          final issuedToken = authCalls == 1 ? staleJwt : freshJwt;
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, dynamic>{
                'token': issuedToken,
                'username': 'kavitaUser',
                'kavitaVersion': '0.8.7',
              }),
            );
          await request.response.close();
          return;
        }

        final authHeader = request.headers.value(HttpHeaders.authorizationHeader);
        if (path == '/api/Library/libraries') {
          if (authHeader == null) {
            // Probe without token gets 401 -> confirms endpoint alive.
            request.response.statusCode = HttpStatus.unauthorized;
            await request.response.close();
            return;
          }
          if (authHeader != 'Bearer $staleJwt' &&
              authHeader != 'Bearer $freshJwt') {
            request.response.statusCode = HttpStatus.unauthorized;
            await request.response.close();
            return;
          }
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode([
                {'id': 5, 'name': 'Manga Lib', 'type': 0},
              ]),
            );
          await request.response.close();
          return;
        }

        if (path == '/api/Series/all-v2' && request.method == 'POST') {
          if (authHeader == 'Bearer $staleJwt' && !rejectedStaleOnce) {
            rejectedStaleOnce = true;
            request.response.statusCode = HttpStatus.unauthorized;
            await request.response.close();
            return;
          }
          if (authHeader != 'Bearer $freshJwt') {
            request.response.statusCode = HttpStatus.unauthorized;
            await request.response.close();
            return;
          }
          lastSeriesBody = await utf8.decoder.bind(request).join();
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..headers.set(
              'Pagination',
              jsonEncode({
                'currentPage': 1,
                'itemsPerPage': 40,
                'totalItems': 1,
                'totalPages': 1,
              }),
            )
            ..write(
              jsonEncode([
                {
                  'id': 77,
                  'libraryId': 5,
                  'name': '迷宫饭',
                  'sortName': 'Dungeon Meshi',
                  'pages': 300,
                  'pagesRead': 40,
                  'lastChapterAddedUtc': '2026-12-01T08:00:00Z',
                },
              ]),
            );
          await request.response.close();
          return;
        }

        if (path == '/api/Series/volumes') {
          if (authHeader != 'Bearer $freshJwt') {
            request.response.statusCode = HttpStatus.unauthorized;
            await request.response.close();
            return;
          }
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode([
                {
                  'id': 11,
                  'name': '1',
                  'number': 1,
                  'minNumber': 1,
                  'chapters': [
                    {
                      'id': 501,
                      'volumeId': 11,
                      'number': '1',
                      'titleName': '第 1 话 水炊锅',
                      'pages': 16,
                      'pagesRead': 3,
                      'sortOrder': 1,
                      'files': [
                        {'format': 1},
                      ],
                    },
                  ],
                },
              ]),
            );
          await request.response.close();
          return;
        }

        if (path == '/api/Reader/progress' && request.method == 'POST') {
          if (authHeader != 'Bearer $freshJwt') {
            request.response.statusCode = HttpStatus.unauthorized;
            await request.response.close();
            return;
          }
          lastProgressBody = await utf8.decoder.bind(request).join();
          request.response.statusCode = HttpStatus.ok;
          await request.response.close();
          return;
        }

        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      });

      final service = MangaServerService();
      addTearDown(() async {
        service.dispose();
        await server.close(force: true);
      });

      final baseUrl = 'http://127.0.0.1:${server.port}';

      // 1. Invalid API key must throw MangaServerException(unauthorized).
      await expectLater(
        service.testAndSaveServer(
          type: MangaServerType.kavita,
          name: 'Bad Kavita',
          serverUrls: [baseUrl],
          authMode: MangaServerAuthMode.apiKey,
          credentials: const MangaServerCredentials(apiKey: 'wrong_key'),
          allowInsecureTls: false,
        ),
        throwsA(
          isA<MangaServerException>().having(
            (e) => e.kind,
            'kind',
            MangaServerErrorKind.unauthorized,
          ),
        ),
      );
      expect(service.loadProfiles(), isEmpty);

      // 2. Valid API key exchanges for JWT and saves server.
      authCalls = 0;
      final saved = await service.testAndSaveServer(
        type: MangaServerType.kavita,
        name: 'Home Kavita',
        serverUrls: [baseUrl],
        authMode: MangaServerAuthMode.apiKey,
        credentials: const MangaServerCredentials(apiKey: validApiKey),
        allowInsecureTls: false,
      );
      expect(authCalls, 1);
      expect(saved.result.accountLabel, 'kavitaUser');
      expect(saved.result.libraryCount, 1);
      expect(service.getCredentials(saved.profile.id).jwtToken, staleJwt);

      // 3. Subsequent series call hits 401 with staleJwt -> auto refreshes to freshJwt!
      final seriesPage = await service.fetchSeries(
        saved.profile.id,
        libraryId: '5',
        searchQuery: '迷宫',
        sortOrder: MangaServerSortOrder.recentlyUpdated,
      );
      expect(rejectedStaleOnce, isTrue);
      expect(authCalls, 2);
      expect(service.getCredentials(saved.profile.id).jwtToken, freshJwt);
      expect(seriesPage.items.length, 1);
      expect(seriesPage.items.first.title, '迷宫饭');
      expect(seriesPage.hasMore, isFalse);

      final sentFilter = jsonDecode(lastSeriesBody!) as Map<String, dynamic>;
      expect((sentFilter['sortOptions'] as Map)['sortField'], 4);
      expect((sentFilter['sortOptions'] as Map)['isAscending'], isFalse);

      // 4. Chapters & pages & progress sync.
      final chapters = await service.fetchSeriesChapters(
        saved.profile.id,
        seriesPage.items.first,
      );
      expect(chapters.length, 1);
      final fetchedPages = await service.fetchChapterPages(
        saved.profile.id,
        chapters.first,
      );
      expect(fetchedPages.pages.length, 16);
      expect(
        fetchedPages.pages[0].imageUrl,
        '$baseUrl/api/Reader/image?chapterId=501&page=0&apiKey=$validApiKey&extractPdf=true',
      );

      final synced = await service.syncProgressToServer(
        saved.profile.id,
        chapters.first,
        pageIndex: 10,
        totalPages: 16,
        completed: false,
      );
      expect(synced, isTrue);
      final sentProgress = jsonDecode(lastProgressBody!) as Map<String, dynamic>;
      expect(sentProgress['chapterId'], 501);
      expect(sentProgress['pageNum'], 10);
    });
  });

  // ===========================================================================
  // 3. Multi-Address Probing, URL Normalization & Failover
  // ===========================================================================
  group('3. Multi-address probing, URL normalization & failover', () {
    test('normalizes URLs, strips embedded userinfo, preserves subpaths, detects private hosts', () {
      expect(
        normalizeMangaServerBaseUrl('https://user:pass@home.example.com/komga///'),
        'https://home.example.com/komga',
      );
      expect(
        normalizeMangaServerBaseUrl('http://192.168.1.10:25600/'),
        'http://192.168.1.10:25600',
      );
      expect(normalizeMangaServerBaseUrl('ftp://192.168.1.10'), isNull);
      expect(normalizeMangaServerBaseUrl('http://host?a=1'), isNull);

      expect(isMangaServerPrivateOrLoopbackHost('192.168.1.10'), isTrue);
      expect(isMangaServerPrivateOrLoopbackHost('100.64.10.20'), isTrue);
      expect(isMangaServerPrivateOrLoopbackHost('nas.tailnet.ts.net'), isTrue);
      expect(isMangaServerPrivateOrLoopbackHost('comics.example.com'), isFalse);
    });

    test('priority-preserving concurrent probe, cache-first hit/miss, and TLS failure hint', () async {
      const u0 = 'http://192.168.1.10:25600';
      const u1 = 'http://100.64.1.10:25600';
      const u2 = 'https://komga.example.com';

      // Priority preserved even if u0 is slower than u1.
      final priorityProber = MangaServerEndpointProber(
        probeOverride: (
          url, {
          required serverType,
          required allowInsecureTls,
          required timeout,
          cancelToken,
        }) async {
          if (url == u0) {
            await Future<void>.delayed(const Duration(milliseconds: 60));
            return const MangaServerEndpointProbeResult(
              url: u0,
              status: MangaServerEndpointStatus.reachable,
              statusCode: 200,
              reason: '可连接',
            );
          }
          if (url == u1) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            return const MangaServerEndpointProbeResult(
              url: u1,
              status: MangaServerEndpointStatus.reachable,
              statusCode: 200,
              reason: '可连接',
            );
          }
          return const MangaServerEndpointProbeResult(
            url: u2,
            status: MangaServerEndpointStatus.timeout,
            reason: '超时',
          );
        },
      );
      final report = await priorityProber.probeCandidates(
        const [u0, u1, u2],
        serverType: MangaServerType.komga,
        useCacheFirst: false,
      );
      expect(report.selectedUrl, u0);

      // Cache-first hit probes only cached URL.
      final probed = <String>[];
      final cacheProber = MangaServerEndpointProber(
        probeOverride: (
          url, {
          required serverType,
          required allowInsecureTls,
          required timeout,
          cancelToken,
        }) async {
          probed.add(url);
          return MangaServerEndpointProbeResult(
            url: url,
            status: MangaServerEndpointStatus.reachable,
            statusCode: 401,
            reason: '可连接',
          );
        },
      );
      final cachedReport = await cacheProber.probeCandidates(
        const [u0, u1],
        serverType: MangaServerType.komga,
        preferredCachedUrl: u1,
        useCacheFirst: true,
      );
      expect(cachedReport.selectedUrl, u1);
      expect(cachedReport.usedCachedUrl, isTrue);
      expect(probed, [u1]);

      // All-fail with certificate error includes allowInsecureTls hint.
      final certProber = MangaServerEndpointProber(
        probeOverride: (
          url, {
          required serverType,
          required allowInsecureTls,
          required timeout,
          cancelToken,
        }) async {
          return MangaServerEndpointProbeResult(
            url: url,
            status: MangaServerEndpointStatus.certificateError,
            reason: '证书错误',
          );
        },
      );
      final certReport = await certProber.probeCandidates(
        const [u2],
        serverType: MangaServerType.komga,
        allowInsecureTls: false,
        waitForAll: true,
      );
      expect(certReport.hasReachable, isFalse);
      expect(certReport.toErrorKind(), MangaServerErrorKind.tlsCertificate);
      final msg = certReport.formatFailureMessage(
        serverType: MangaServerType.komga,
        allowInsecureTls: false,
      );
      expect(msg, contains('允许不安全 TLS'));
    });

    test('real loopback probe distinguishes 200, 401 (reachable API), 500, timeout, and connection refused', () async {
      final okServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      okServer.listen((req) {
        req.response.statusCode = req.uri.path == '/api/v1/libraries'
            ? HttpStatus.unauthorized
            : HttpStatus.notFound;
        unawaited(req.response.close());
      });

      final errServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      errServer.listen((req) {
        req.response.statusCode = HttpStatus.internalServerError;
        unawaited(req.response.close());
      });

      final slowServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final slowDone = Completer<void>();
      slowServer.listen((req) async {
        await slowDone.future;
        try {
          req.response.statusCode = HttpStatus.ok;
          await req.response.close();
        } catch (_) {}
      });

      final closed = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final closedPort = closed.port;
      await closed.close(force: true);

      try {
        final prober = MangaServerEndpointProber();
        final okUrl = 'http://127.0.0.1:${okServer.port}';
        final errUrl = 'http://127.0.0.1:${errServer.port}';
        final slowUrl = 'http://127.0.0.1:${slowServer.port}';
        final refusedUrl = 'http://127.0.0.1:$closedPort';

        final report = await prober.probeCandidates(
          [refusedUrl, errUrl, slowUrl, okUrl],
          serverType: MangaServerType.komga,
          useCacheFirst: false,
          waitForAll: true,
          timeout: const Duration(milliseconds: 400),
        );

        expect(report.selectedUrl, okUrl);
        expect(report.resultFor(okUrl)?.isReachable, isTrue);
        expect(report.resultFor(okUrl)?.statusCode, 401);
        expect(
          report.resultFor(errUrl)?.status,
          MangaServerEndpointStatus.httpError,
        );
        expect(
          report.resultFor(slowUrl)?.status,
          MangaServerEndpointStatus.timeout,
        );
      } finally {
        slowDone.complete();
        await okServer.close(force: true);
        await errServer.close(force: true);
        await slowServer.close(force: true);
      }
    });
  });

  // ===========================================================================
  // 4. Komga Live Auth (Basic & API Key), Progress Sync & Conflict Resolution
  // ===========================================================================
  group('4. Komga live auth, read-progress sync & conflict strategy', () {
    test('resolveReadingProgressConflict implements LWW + 2s skew tie-breaker + offline dirty priority', () {
      // 1. Local newer beyond 2s skew wins and triggers upstream push.
      final r1 = resolveReadingProgressConflict(
        local: const RemoteReadingProgressRecord(
          pageIndex: 15,
          totalPages: 50,
          updatedAtMs: 20000,
          dirty: true,
        ),
        remotePageIndex: 10,
        remoteCompleted: false,
        remoteUpdatedAtMs: 10000,
        totalPages: 50,
      );
      expect(r1.pageIndex, 15);
      expect(r1.source, ProgressResolutionSource.local);
      expect(r1.shouldPushLocalToRemote, isTrue);

      // 2. Remote newer beyond 2s skew wins.
      final r2 = resolveReadingProgressConflict(
        local: const RemoteReadingProgressRecord(
          pageIndex: 15,
          totalPages: 50,
          updatedAtMs: 10000,
        ),
        remotePageIndex: 28,
        remoteCompleted: false,
        remoteUpdatedAtMs: 25000,
        totalPages: 50,
      );
      expect(r2.pageIndex, 28);
      expect(r2.source, ProgressResolutionSource.remote);
      expect(r2.shouldPushLocalToRemote, isFalse);

      // 3. Within 2s skew -> prefers completed, then higher pageIndex.
      final r3 = resolveReadingProgressConflict(
        local: const RemoteReadingProgressRecord(
          pageIndex: 30,
          totalPages: 50,
          updatedAtMs: 10500,
        ),
        remotePageIndex: 20,
        remoteCompleted: false,
        remoteUpdatedAtMs: 10000,
        totalPages: 50,
      );
      expect(r3.pageIndex, 30);
      expect(r3.source, ProgressResolutionSource.tieBreakerLocal);
      expect(r3.shouldPushLocalToRemote, isTrue);

      // 4. Remote timestamp missing + local dirty (offline read) -> local wins.
      final r4 = resolveReadingProgressConflict(
        local: const RemoteReadingProgressRecord(
          pageIndex: 12,
          totalPages: 50,
          updatedAtMs: 5000,
          dirty: true,
        ),
        remotePageIndex: 18,
        remoteCompleted: false,
        remoteUpdatedAtMs: 0,
        totalPages: 50,
      );
      expect(r4.pageIndex, 12);
      expect(r4.source, ProgressResolutionSource.local);
      expect(r4.shouldPushLocalToRemote, isTrue);
    });

    test('Komga live loopback supports Basic Auth, X-API-Key, auth failure, and PATCH read-progress', () async {
      const expectedUser = 'alice@komga.local';
      const expectedPass = 'secret123';
      const expectedApiKey = 'komga_api_key_777';
      final expectedBasic =
          'Basic ${base64Encode(utf8.encode('$expectedUser:$expectedPass'))}';

      Map<String, dynamic>? lastPatchBody;
      String? lastAuthHeaderUsed;
      String? lastApiKeyUsed;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        final auth = request.headers.value(HttpHeaders.authorizationHeader);
        final apiKey = request.headers.value('x-api-key');
        final authed = auth == expectedBasic || apiKey == expectedApiKey;

        if (!authed) {
          request.response.statusCode = HttpStatus.unauthorized;
          await request.response.close();
          return;
        }
        lastAuthHeaderUsed = auth;
        lastApiKeyUsed = apiKey;

        final path = request.uri.path;
        if (path == '/api/v2/users/me') {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'id': 'u1', 'email': expectedUser}));
        } else if (path == '/api/v1/libraries') {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode([
                {'id': 'lib1', 'name': 'Komga 漫画库', 'unavailable': false},
              ]),
            );
        } else if (path == '/api/v1/series') {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'content': [
                  {
                    'id': 'ser1',
                    'libraryId': 'lib1',
                    'name': '电锯人',
                    'booksCount': 1,
                    'booksReadCount': 0,
                    'booksUnreadCount': 1,
                    'lastModified': '2026-12-02T10:00:00Z',
                    'metadata': {'title': '电锯人', 'titleSort': 'Chainsaw Man'},
                  },
                ],
                'number': 0,
                'totalPages': 1,
                'totalElements': 1,
                'last': true,
              }),
            );
        } else if (path == '/api/v1/series/ser1/books') {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'content': [
                  {
                    'id': 'bk1',
                    'seriesId': 'ser1',
                    'libraryId': 'lib1',
                    'name': 'Vol.1',
                    'number': 1,
                    'metadata': {'title': '第 1 卷', 'number': '1', 'numberSort': 1},
                    'media': {
                      'status': 'READY',
                      'mediaProfile': 'DIVINA',
                      'pagesCount': 3,
                    },
                  },
                ],
              }),
            );
        } else if (path == '/api/v1/books/bk1') {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'id': 'bk1',
                'seriesId': 'ser1',
                'libraryId': 'lib1',
                'name': 'Vol.1',
                'metadata': {'title': '第 1 卷', 'number': '1', 'numberSort': 1},
                'media': {
                  'status': 'READY',
                  'mediaProfile': 'DIVINA',
                  'pagesCount': 3,
                },
              }),
            );
        } else if (path == '/api/v1/books/bk1/pages') {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode([
                {'number': 1, 'fileName': '001.png', 'mediaType': 'image/png'},
                {'number': 2, 'fileName': '002.png', 'mediaType': 'image/png'},
                {'number': 3, 'fileName': '003.png', 'mediaType': 'image/png'},
              ]),
            );
        } else if (path.startsWith('/api/v1/books/bk1/pages/')) {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType('image', 'png')
            ..add(_tinyPngBytes);
        } else if (path == '/api/v1/books/bk1/read-progress' &&
            request.method == 'PATCH') {
          final bodyText = await utf8.decoder.bind(request).join();
          lastPatchBody = jsonDecode(bodyText) as Map<String, dynamic>;
          request.response.statusCode = HttpStatus.noContent;
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });

      final service = MangaServerService();
      addTearDown(() async {
        service.dispose();
        await server.close(force: true);
      });
      final baseUrl = 'http://127.0.0.1:${server.port}';

      // Wrong password fails with unauthorized.
      await expectLater(
        service.testAndSaveServer(
          type: MangaServerType.komga,
          name: 'Bad Basic',
          serverUrls: [baseUrl],
          authMode: MangaServerAuthMode.basic,
          credentials: const MangaServerCredentials(
            username: expectedUser,
            password: 'wrong',
          ),
          allowInsecureTls: false,
        ),
        throwsA(
          isA<MangaServerException>().having(
            (e) => e.kind,
            'kind',
            MangaServerErrorKind.unauthorized,
          ),
        ),
      );

      // Basic Auth succeeds.
      final basicSaved = await service.testAndSaveServer(
        type: MangaServerType.komga,
        name: 'Komga Basic',
        serverUrls: [baseUrl],
        authMode: MangaServerAuthMode.basic,
        credentials: const MangaServerCredentials(
          username: expectedUser,
          password: expectedPass,
        ),
        allowInsecureTls: false,
      );
      expect(basicSaved.result.accountLabel, expectedUser);
      expect(lastAuthHeaderUsed, expectedBasic);

      // API Key succeeds too.
      final keySaved = await service.testAndSaveServer(
        type: MangaServerType.komga,
        name: 'Komga API Key',
        serverUrls: [baseUrl],
        authMode: MangaServerAuthMode.apiKey,
        credentials: const MangaServerCredentials(apiKey: expectedApiKey),
        allowInsecureTls: false,
      );
      expect(lastApiKeyUsed, expectedApiKey);
      expect(service.loadProfiles().length, 2);

      // Fetch series -> books -> pages -> sync progress via RemoteMangaReaderRepository.
      final seriesPage = await service.fetchSeries(keySaved.profile.id);
      final books = await service.fetchSeriesChapters(
        keySaved.profile.id,
        seriesPage.items.first,
      );
      final fetched = await service.fetchChapterPages(
        keySaved.profile.id,
        books.first,
      );
      expect(fetched.pages.length, 3);

      final readerRepo = RemoteMangaReaderRepository(
        serverId: keySaved.profile.id,
        chapters: books,
        service: service,
        delegate: MangaRepository(),
        remoteSyncDebounce: Duration.zero,
      );
      addTearDown(readerRepo.dispose);

      // Save 0-based page 2 (last page of 3) -> Komga receives 1-based page 3 & completed: true.
      await readerRepo.saveProgress(
        'remote_manga/${keySaved.profile.id}/ser1',
        const MangaReadingProgress(chapterIndex: 0, pageIndex: 2, totalPages: 3),
      );
      expect(lastPatchBody, isNotNull);
      expect(lastPatchBody!['page'], 3);
      expect(lastPatchBody!['completed'], isTrue);
      expect(
        service.getLocalProgress(keySaved.profile.id, 'bk1')?.dirty,
        isFalse,
      );
    });
  });

  // ===========================================================================
  // 5. Storage Keys, Multi-Server Persistence & Backup Protection
  // ===========================================================================
  group('5. Hive persistence & BackupService sensitive credential protection', () {
    test('registers mangaServer keys without altering SettingGroup.manga', () {
      expect(
        SettingsKeys.byGroup(SettingGroup.manga),
        hasLength(8),
      );
      expect(
        SettingsKeys.byGroup(SettingGroup.mangaServer).toSet(),
        equals({
          SettingsKeys.mangaServers,
          SettingsKeys.mangaServerCredentials,
          SettingsKeys.mangaServerProgressMap,
        }),
      );
      expect(
        BackupSchema.sensitiveSettingKeys,
        contains(SettingsKeys.mangaServerCredentials.name),
      );
    });

    test('default backup omits manga server secrets; encrypted backup round-trips profiles & credentials', () async {
      final service = MangaServerService();
      addTearDown(service.dispose);

      const komgaPass = 'KOMGA_ULTRA_SECRET_PASS';
      const kavitaKey = 'KAVITA_ULTRA_SECRET_API_KEY';

      final komga = await service.saveServer(
        type: MangaServerType.komga,
        name: '家里 Komga',
        serverUrls: const ['http://user:leak@192.168.1.10:25600/', 'https://komga.example.com'],
        authMode: MangaServerAuthMode.basic,
        credentials: const MangaServerCredentials(
          username: 'komgaAdmin',
          password: komgaPass,
        ),
        allowInsecureTls: true,
      );
      final kavita = await service.saveServer(
        type: MangaServerType.kavita,
        name: 'NAS Kavita',
        serverUrls: const ['http://192.168.1.11:5000'],
        authMode: MangaServerAuthMode.apiKey,
        credentials: const MangaServerCredentials(
          apiKey: kavitaKey,
          jwtToken: 'KAVITA_SECRET_JWT',
        ),
        allowInsecureTls: false,
      );

      // 1. Default export MUST NOT contain any secret or scrubbed URL userinfo.
      final plainJson = await backupService.exportBackupJson(
        BackupExportOptions(),
      );
      expect(plainJson, contains('家里 Komga'));
      expect(plainJson, contains('NAS Kavita'));
      expect(plainJson, isNot(contains(komgaPass)));
      expect(plainJson, isNot(contains(kavitaKey)));
      expect(plainJson, isNot(contains('KAVITA_SECRET_JWT')));
      expect(plainJson, isNot(contains('user:leak')));

      // 2. Encrypted export hides plaintext and restores full credentials cleanly.
      final encryptedBytes = await backupService.exportBackupBytes(
        BackupExportOptions(
          includeEncryptedSecrets: true,
          passphrase: 'MangaBackup!2026',
        ),
      );
      final encryptedText = utf8.decode(encryptedBytes);
      expect(encryptedText, isNot(contains(komgaPass)));
      expect(encryptedText, isNot(contains(kavitaKey)));
      expect(encryptedText, isNot(contains('KAVITA_SECRET_JWT')));

      // Wipe Hive completely.
      await clearSettings();
      expect(service.loadProfiles(), isEmpty);
      expect(service.loadAllCredentials(), isEmpty);

      // Restore with passphrase.
      final restored = await backupService.restoreBackupBytes(
        encryptedBytes,
        categories: {BackupCategory.settings},
        mode: BackupRestoreMode.overwrite,
        restoreSecrets: true,
        secretsPassphrase: 'MangaBackup!2026',
        createAutoSnapshot: false,
      );
      expect(restored.secretsRestored, isTrue);

      final profiles = service.loadProfiles();
      expect(profiles.length, 2);
      expect(service.getProfileById(komga.id)?.allowInsecureTls, isTrue);
      expect(service.getCredentials(komga.id).password, komgaPass);
      expect(service.getCredentials(kavita.id).apiKey, kavitaKey);
    });
  });

  // ===========================================================================
  // 6. Widget Tests (Settings, Editor, Library Error States & Reader Reuse)
  // ===========================================================================
  group('6. Widget integration (settings, editor, library, error handling & reader)', () {
    testWidgets('SettingsIndexPage includes 漫画服务器 and coreModule resolves MangaServerService', (tester) async {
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

      final resolvedService = inject<MangaServerService>();
      addTearDown(resolvedService.dispose);
      expect(resolvedService, isNotNull);
      await tester.scrollUntilVisible(
        find.text('漫画服务器'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('漫画服务器'), findsOneWidget);
      await _drainWidgetTreeAndHive(tester);
    });

    testWidgets('MangaServersSettingsPage & MangaServerEditorPage support multi-server, auth modes and insecure TLS', (tester) async {
      tester.view.physicalSize = const Size(640, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final service = MangaServerService();
      addTearDown(service.dispose);

      await tester.runAsync(() async {
        await service.saveServer(
          type: MangaServerType.komga,
          name: '家里 Komga',
          serverUrls: const ['http://192.168.1.10:25600'],
          authMode: MangaServerAuthMode.basic,
          credentials: const MangaServerCredentials(
            username: 'u',
            password: 'p',
          ),
          allowInsecureTls: true,
        );
        await service.saveServer(
          type: MangaServerType.kavita,
          name: '云端 Kavita',
          serverUrls: const ['https://kavita.example.com'],
          authMode: MangaServerAuthMode.apiKey,
          credentials: const MangaServerCredentials(apiKey: 'k'),
          allowInsecureTls: false,
        );
      });

      await tester.pumpWidget(
        MaterialApp(
          home: MangaServersSettingsPage(mangaServerService: service),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('家里 Komga'), findsOneWidget);
      expect(find.text('云端 Kavita'), findsOneWidget);
      expect(find.text('添加更多服务器'), findsOneWidget);
      expect(find.text('已允许不安全 TLS（自签证书）'), findsOneWidget);

      // Editor page: Komga Basic <-> API Key <-> Kavita + Allow Insecure TLS toggle.
      await tester.pumpWidget(
        MaterialApp(
          home: MangaServerEditorPage(mangaServerService: service),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Komga 认证方式'), findsOneWidget);
      expect(find.text('允许不安全 TLS'), findsOneWidget);

      await tester.tap(find.text('API Key'));
      await tester.pumpAndSettle();
      expect(find.text('Komga API Key（X-API-Key）'), findsOneWidget);

      await tester.tap(find.text('Kavita'));
      await tester.pumpAndSettle();
      expect(find.text('Kavita API Key'), findsOneWidget);
      await _drainWidgetTreeAndHive(tester);
    });

    testWidgets('LibraryMangaServerView shows clear auth error (no white screen) on 401 and mounts MangaReaderPage on valid Komga book', (tester) async {
      tester.view.physicalSize = const Size(640, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var rejectAuth = true;
      var servedPages = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final apiKey = req.headers.value('x-api-key');
        if (rejectAuth || apiKey != 'valid_key') {
          req.response.statusCode = HttpStatus.unauthorized;
          await req.response.close();
          return;
        }
        if (req.uri.path == '/api/v1/libraries') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(jsonEncode([{'id': 'l1', 'name': '主库'}]));
        } else if (req.uri.path == '/api/v1/series') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'content': [
                  {
                    'id': 's1',
                    'libraryId': 'l1',
                    'name': '海贼王',
                    'booksCount': 1,
                    'metadata': {'title': '海贼王'},
                  },
                ],
                'last': true,
              }),
            );
        } else if (req.uri.path == '/api/v1/books/b1/pages') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode([
                {'number': 1, 'fileName': '001.png', 'mediaType': 'image/png'},
                {'number': 2, 'fileName': '002.png', 'mediaType': 'image/png'},
              ]),
            );
        } else if (req.uri.path == '/api/v1/books/b1') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'id': 'b1',
                'seriesId': 's1',
                'libraryId': 'l1',
                'name': '第 1 卷',
                'media': {'status': 'READY', 'mediaProfile': 'DIVINA', 'pagesCount': 2},
              }),
            );
        } else if (req.uri.path.startsWith('/api/v1/books/b1/pages/')) {
          servedPages++;
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType('image', 'png')
            ..add(_tinyPngBytes);
        } else if (req.uri.path == '/api/v1/books/b1/read-progress' &&
            req.method == 'PATCH') {
          await req.drain<void>();
          req.response.statusCode = HttpStatus.noContent;
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final service = MangaServerService();
      addTearDown(() async {
        service.dispose();
        await server.close(force: true);
      });

      late MangaServerProfile saved;
      await tester.runAsync(() async {
        saved = await service.saveServer(
          type: MangaServerType.komga,
          name: 'Test Komga',
          serverUrls: ['http://127.0.0.1:${server.port}'],
          authMode: MangaServerAuthMode.apiKey,
          credentials: const MangaServerCredentials(apiKey: 'valid_key'),
          allowInsecureTls: false,
        );
      });

      // 1. Auth failure renders explicit error UI, never white screen.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LibraryMangaServerView(mangaServerService: service),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find.text('认证失败或凭据已过期').evaluate().isNotEmpty,
      );
      expect(find.text('认证失败或凭据已过期'), findsOneWidget);
      expect(find.text('修改凭据'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 2. When server accepts auth, MangaServerReaderPage loads /pages and
      // mounts the unmodified MangaReaderPage.
      rejectAuth = false;
      final series = MangaServerSeries(
        id: 's1',
        serverId: saved.id,
        serverType: MangaServerType.komga,
        libraryId: 'l1',
        title: '海贼王',
      );
      const chapter = MangaServerChapter(
        id: 'b1',
        serverId: 's',
        serverType: MangaServerType.komga,
        seriesId: 's1',
        libraryId: 'l1',
        title: '第 1 卷',
        pagesCount: 2,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: MangaServerReaderPage(
            args: MangaServerReaderRouteArgs(
              serverId: saved.id,
              series: series,
              chapters: const [chapter],
              initialChapterIndex: 0,
            ),
            mangaServerService: service,
            localMangaRepository: MangaRepository(),
            archiveService: MangaArchiveService(),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () =>
            find.byType(MangaReaderPage).evaluate().isNotEmpty &&
            servedPages >= 2,
      );
      expect(find.byType(MangaReaderPage), findsOneWidget);
      expect(servedPages, greaterThanOrEqualTo(2));
      expect(tester.takeException(), isNull);

      // Flush in-flight loopback PNG fetches & progress save before unmount,
      // then drain Hive writes started inside MangaReaderPage.dispose().
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 150));
      });
      await tester.pump();
      await _drainWidgetTreeAndHive(
        tester,
        pumpAfterUnmount: const Duration(seconds: 35),
      );
    });
  });
}
