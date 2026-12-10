import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/widget/image_preview.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_image_grid.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_image_saver.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:saver_gallery/saver_gallery.dart';

const MethodChannel _saverGalleryChannel = MethodChannel(
  'com.fluttercandies/saver_gallery',
);
const MethodChannel _intentChannel = MethodChannel('com.predidit.kazumi/intent');
const MethodChannel _downloadDirectoryChannel = MethodChannel(
  'com.predidit.kazumi/download_directory',
);

const String _fakeSessdata = 'FAKE_SESSDATA_VALUE_987654';
const String _fakeBiliJct = 'FAKE_BILI_JCT_VALUE_123456';
const String _fakeBuvid3 = 'FAKE_BUVID3_DEVICE_000001';

final Uint8List _pngBytes = Uint8List.fromList(const <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00,
]);
final Uint8List _gifBytes = Uint8List.fromList(const <int>[
  0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x01, 0x00,
]);
final Uint8List _jpegBytes = Uint8List.fromList(const <int>[
  0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10,
]);
final Uint8List _webpBytes = Uint8List.fromList(const <int>[
  0x52, 0x49, 0x46, 0x46, 0x24, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50,
]);
final Uint8List _unknownBytes = Uint8List.fromList(const <int>[
  0x01, 0x02, 0x03, 0x04, 0x05,
]);

class _MockClientFixture {
  _MockClientFixture({
    required void Function(
      RequestOptions options,
      RequestInterceptorHandler handler,
    )
    onRequest,
  }) {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests.add(options);
          onRequest(options, handler);
        },
      ),
    );
    client = BiliClient(
      dio: dio,
      credentialsProvider: () => const BiliCredentials(
        sessdata: _fakeSessdata,
        biliJct: _fakeBiliJct,
        buvid3: _fakeBuvid3,
      ),
    );
  }

  final Dio dio = Dio();
  final List<RequestOptions> requests = <RequestOptions>[];
  late final BiliClient client;

  void dispose() {
    dio.close();
  }
}

Widget _withPreviewRoute(
  Widget home, {
  void Function(ImageViewerRouteArgs args)? onPreview,
}) {
  return ModularApp(
    module: createModule(
      register: (module) {
        module
          ..route('/', child: (_, _) => home)
          ..route(
            ImageViewer.routePath,
            child: (_, state) {
              onPreview?.call(state.arguments as ImageViewerRouteArgs);
              return Scaffold(appBar: AppBar(title: const Text('图片预览页')));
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

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('BiliImageSaver', () {
    test('通过 SaverGallery 通道保存并校验参数、Referer 且不携带 Cookie', () async {
      final fixedTime = DateTime.utc(2026, 12, 10, 12, 0, 0);
      final fixture = _MockClientFixture(
        onRequest: (options, handler) {
          handler.resolve(
            Response<List<int>>(
              requestOptions: options,
              statusCode: 200,
              data: _pngBytes,
            ),
          );
        },
      );
      addTearDown(fixture.dispose);

      MethodCall? capturedCall;
      messenger.setMockMethodCallHandler(_saverGalleryChannel, (call) async {
        capturedCall = call;
        return <String, dynamic>{'isSuccess': true, 'errorMessage': null};
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(_saverGalleryChannel, null),
      );

      final saver = BiliImageSaver(
        fixture.client,
        useDesktopSaveOverride: false,
        nowProvider: () => fixedTime,
      );

      final BiliImageSaveResult result = await saver.saveImageUrl(
        '//i0.hdslb.com/bfs/new_dyn/demo_picture.png',
      );

      expect(result.isSuccess, isTrue);
      expect(result.permissionDenied, isFalse);
      expect(result.message, '图片已保存到相册');

      // 校验下载请求携带 Referer、ResponseType.bytes，且严禁附带 Cookie。
      expect(fixture.requests, hasLength(1));
      final req = fixture.requests.single;
      expect(
        req.uri.toString(),
        'https://i0.hdslb.com/bfs/new_dyn/demo_picture.png',
      );
      expect(req.responseType, ResponseType.bytes);
      expect(req.headers['Referer'], BiliClient.defaultReferer);
      final hasCookieHeader = req.headers.keys.any(
        (key) => key.toLowerCase() == 'cookie',
      );
      expect(hasCookieHeader, isFalse);

      // 校验真实调用 SaverGallery.saveImage 传给原生 MethodChannel 的参数。
      expect(capturedCall, isNotNull);
      expect(capturedCall!.method, 'saveImageToGallery');
      final args = Map<String, dynamic>.from(capturedCall!.arguments as Map);
      expect(args['image'], equals(_pngBytes));
      expect(args['quality'], 100);
      expect(args['extension'], 'png');
      expect(args['relativePath'], 'Pictures/Kazumi');
      expect(args['skipIfExists'], isFalse);
      final fileName = args['fileName'] as String;
      expect(
        fileName,
        startsWith('bili_${fixedTime.millisecondsSinceEpoch}_'),
      );
      expect(fileName, endsWith('.png'));
    });

    test('按字节魔数与去缩略参数后的 URL 正确推断 PNG/GIF/JPEG/WebP 扩展名', () async {
      final cases = <(String, Uint8List, String)>[
        ('https://i0.hdslb.com/bfs/new_dyn/a.bin', _pngBytes, 'png'),
        ('https://i0.hdslb.com/bfs/new_dyn/b.bin', _gifBytes, 'gif'),
        ('https://i0.hdslb.com/bfs/new_dyn/c.bin', _jpegBytes, 'jpg'),
        ('https://i0.hdslb.com/bfs/new_dyn/d.webp', _webpBytes, 'jpg'),
        (
          'https://i0.hdslb.com/bfs/new_dyn/e.png@600w_600h.webp',
          _webpBytes,
          'jpg',
        ),
        (
          'https://i0.hdslb.com/bfs/new_dyn/f.png@600w_600h.webp',
          _unknownBytes,
          'png',
        ),
        ('https://i0.hdslb.com/bfs/new_dyn/g.gif@1e_1c.webp', _unknownBytes, 'gif'),
        ('https://i0.hdslb.com/bfs/new_dyn/h.jpeg', _unknownBytes, 'jpg'),
        ('https://i0.hdslb.com/bfs/new_dyn/i.webp', _unknownBytes, 'jpg'),
        ('https://i0.hdslb.com/bfs/new_dyn/noext', _unknownBytes, 'jpg'),
      ];

      for (final (url, bytes, expectedExt) in cases) {
        final fixture = _MockClientFixture(
          onRequest: (options, handler) {
            handler.resolve(
              Response<List<int>>(
                requestOptions: options,
                statusCode: 200,
                data: bytes,
              ),
            );
          },
        );
        String? savedExtension;
        String? savedFileName;
        final saver = BiliImageSaver(
          fixture.client,
          gallerySaver: (
            imageBytes, {
            int quality = 100,
            String? extension,
            required String fileName,
            String? androidRelativePath,
            required bool skipIfExists,
          }) async {
            savedExtension = extension;
            savedFileName = fileName;
            return SaveResult(true, null);
          },
        );

        final result = await saver.saveImageUrl(url);
        fixture.dispose();

        expect(result.isSuccess, isTrue, reason: 'URL=$url');
        expect(savedExtension, expectedExt, reason: 'URL=$url');
        expect(savedFileName, endsWith('.$expectedExt'), reason: 'URL=$url');
      }
    });

    test('Android API < 29 申请存储权限且拒绝时中止保存、不发起下载也不调用相册', () async {
      var sdkCalls = 0;
      var permissionCalls = 0;
      var galleryCalls = 0;

      messenger.setMockMethodCallHandler(_intentChannel, (call) async {
        if (call.method == 'getAndroidSdkVersion') {
          sdkCalls++;
          return 28;
        }
        return null;
      });
      messenger.setMockMethodCallHandler(_downloadDirectoryChannel, (call) async {
        if (call.method == 'requestStorageAccess') {
          permissionCalls++;
          return false;
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(_intentChannel, null);
        messenger.setMockMethodCallHandler(_downloadDirectoryChannel, null);
      });

      final fixture = _MockClientFixture(
        onRequest: (options, handler) {
          handler.resolve(
            Response<List<int>>(
              requestOptions: options,
              statusCode: 200,
              data: _jpegBytes,
            ),
          );
        },
      );
      addTearDown(fixture.dispose);

      final saver = BiliImageSaver(
        fixture.client,
        useDesktopSaveOverride: false,
        permissionRequester: () =>
            BiliImageSaver.requestAndroidStoragePermission(
              isAndroidOverride: true,
            ),
        gallerySaver: (
          imageBytes, {
          int quality = 100,
          String? extension,
          required String fileName,
          String? androidRelativePath,
          required bool skipIfExists,
        }) async {
          galleryCalls++;
          return SaveResult(true, null);
        },
      );

      final result = await saver.saveImageUrl(
        'https://i0.hdslb.com/bfs/new_dyn/legacy.jpg',
      );

      expect(result.isSuccess, isFalse);
      expect(result.permissionDenied, isTrue);
      expect(result.message, contains('权限'));
      expect(sdkCalls, 1);
      expect(permissionCalls, 1);
      expect(fixture.requests, isEmpty);
      expect(galleryCalls, 0);
    });

    test('Android API >= 29 跳过传统存储权限直接保存', () async {
      var sdkCalls = 0;
      var permissionCalls = 0;
      var galleryCalls = 0;

      messenger.setMockMethodCallHandler(_intentChannel, (call) async {
        if (call.method == 'getAndroidSdkVersion') {
          sdkCalls++;
          return 33;
        }
        return null;
      });
      messenger.setMockMethodCallHandler(_downloadDirectoryChannel, (call) async {
        if (call.method == 'requestStorageAccess') {
          permissionCalls++;
          return false;
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(_intentChannel, null);
        messenger.setMockMethodCallHandler(_downloadDirectoryChannel, null);
      });

      final fixture = _MockClientFixture(
        onRequest: (options, handler) {
          handler.resolve(
            Response<List<int>>(
              requestOptions: options,
              statusCode: 200,
              data: _jpegBytes,
            ),
          );
        },
      );
      addTearDown(fixture.dispose);

      final saver = BiliImageSaver(
        fixture.client,
        useDesktopSaveOverride: false,
        permissionRequester: () =>
            BiliImageSaver.requestAndroidStoragePermission(
              isAndroidOverride: true,
            ),
        gallerySaver: (
          imageBytes, {
          int quality = 100,
          String? extension,
          required String fileName,
          String? androidRelativePath,
          required bool skipIfExists,
        }) async {
          galleryCalls++;
          return SaveResult(true, null);
        },
      );

      final result = await saver.saveImageUrl(
        'https://i0.hdslb.com/bfs/new_dyn/scoped.jpg',
      );

      expect(result.isSuccess, isTrue);
      expect(result.permissionDenied, isFalse);
      expect(sdkCalls, 1);
      expect(permissionCalls, 0);
      expect(fixture.requests, hasLength(1));
      expect(galleryCalls, 1);
    });

    test('原生权限通道未注册（MissingPluginException）时宽容放行并继续保存', () async {
      messenger.setMockMethodCallHandler(_intentChannel, null);
      messenger.setMockMethodCallHandler(_downloadDirectoryChannel, null);

      final granted = await BiliImageSaver.requestAndroidStoragePermission(
        isAndroidOverride: true,
      );
      expect(granted, isTrue);
    });

    test('无效地址、HTTP 403、网络异常、空字节与相册失败均返回脱敏错误', () async {
      // 1. 无效 URL
      final emptyFixture = _MockClientFixture(
        onRequest: (options, handler) {
          handler.resolve(
            Response<List<int>>(
              requestOptions: options,
              statusCode: 200,
              data: <int>[],
            ),
          );
        },
      );
      addTearDown(emptyFixture.dispose);

      var galleryCalls = 0;
      final emptySaver = BiliImageSaver(
        emptyFixture.client,
        gallerySaver: (
          imageBytes, {
          int quality = 100,
          String? extension,
          required String fileName,
          String? androidRelativePath,
          required bool skipIfExists,
        }) async {
          galleryCalls++;
          return SaveResult(true, null);
        },
      );

      final invalidRes = await emptySaver.saveImageUrl('ftp://example.invalid/a.jpg');
      expect(invalidRes.isSuccess, isFalse);
      expect(invalidRes.message, '图片地址无效');
      expect(emptyFixture.requests, isEmpty);

      // 2. 空字节响应
      final emptyBytesRes = await emptySaver.saveImageUrl(
        'https://i0.hdslb.com/bfs/new_dyn/empty.jpg',
      );
      expect(emptyBytesRes.isSuccess, isFalse);
      expect(emptyBytesRes.errorMessage, 'empty_bytes');
      expect(galleryCalls, 0);

      // 3. HTTP 403
      final forbiddenFixture = _MockClientFixture(
        onRequest: (options, handler) {
          handler.reject(
            DioException.badResponse(
              statusCode: 403,
              requestOptions: options,
              response: Response<List<int>>(
                requestOptions: options,
                statusCode: 403,
                data: <int>[],
              ),
            ),
          );
        },
      );
      addTearDown(forbiddenFixture.dispose);

      final forbiddenSaver = BiliImageSaver(
        forbiddenFixture.client,
        gallerySaver: (
          imageBytes, {
          int quality = 100,
          String? extension,
          required String fileName,
          String? androidRelativePath,
          required bool skipIfExists,
        }) async => SaveResult(true, null),
      );
      final forbiddenRes = await forbiddenSaver.saveImageUrl(
        'https://i0.hdslb.com/bfs/new_dyn/blocked.jpg',
      );
      expect(forbiddenRes.isSuccess, isFalse);
      expect(forbiddenRes.message, contains('403'));
      expect(forbiddenRes.message, isNot(contains(_fakeSessdata)));
      expect(forbiddenRes.message, isNot(contains(_fakeBiliJct)));

      // 4. 底层网络异常包含敏感信息时必须脱敏
      final errorFixture = _MockClientFixture(
        onRequest: (options, handler) {
          handler.reject(
            DioException(
              requestOptions: options,
              type: DioExceptionType.unknown,
              error: 'boom Cookie: SESSDATA=$_fakeSessdata; bili_jct=$_fakeBiliJct',
              message: 'failed with SESSDATA=$_fakeSessdata',
            ),
          );
        },
      );
      addTearDown(errorFixture.dispose);

      final errorSaver = BiliImageSaver(
        errorFixture.client,
        gallerySaver: (
          imageBytes, {
          int quality = 100,
          String? extension,
          required String fileName,
          String? androidRelativePath,
          required bool skipIfExists,
        }) async => SaveResult(true, null),
      );
      final netErrorRes = await errorSaver.saveImageUrl(
        'https://i0.hdslb.com/bfs/new_dyn/err.jpg',
      );
      expect(netErrorRes.isSuccess, isFalse);
      expect(netErrorRes.message, isNot(contains(_fakeSessdata)));
      expect(netErrorRes.message, isNot(contains(_fakeBiliJct)));
      expect(netErrorRes.errorMessage ?? '', isNot(contains(_fakeSessdata)));

      // 5. SaverGallery 返回 isSuccess: false 且含敏感串时脱敏
      final failGalleryFixture = _MockClientFixture(
        onRequest: (options, handler) {
          handler.resolve(
            Response<List<int>>(
              requestOptions: options,
              statusCode: 200,
              data: _pngBytes,
            ),
          );
        },
      );
      addTearDown(failGalleryFixture.dispose);

      final failGallerySaver = BiliImageSaver(
        failGalleryFixture.client,
        gallerySaver: (
          imageBytes, {
          int quality = 100,
          String? extension,
          required String fileName,
          String? androidRelativePath,
          required bool skipIfExists,
        }) async => SaveResult(false, 'write failed SESSDATA=$_fakeSessdata'),
      );
      final galleryFailRes = await failGallerySaver.saveImageUrl(
        'https://i0.hdslb.com/bfs/new_dyn/fail.png',
      );
      expect(galleryFailRes.isSuccess, isFalse);
      expect(galleryFailRes.message, contains('保存图片失败'));
      expect(galleryFailRes.message, isNot(contains(_fakeSessdata)));
      expect(galleryFailRes.errorMessage, isNot(contains(_fakeSessdata)));

      // 6. SaverGallery 抛出未捕获异常且含敏感串时同样脱敏
      final throwGallerySaver = BiliImageSaver(
        failGalleryFixture.client,
        gallerySaver: (
          imageBytes, {
          int quality = 100,
          String? extension,
          required String fileName,
          String? androidRelativePath,
          required bool skipIfExists,
        }) async {
          throw StateError('io crash Cookie: SESSDATA=$_fakeSessdata');
        },
      );
      final throwRes = await throwGallerySaver.saveImageUrl(
        'https://i0.hdslb.com/bfs/new_dyn/throw.png',
      );
      expect(throwRes.isSuccess, isFalse);
      expect(throwRes.message, contains('保存图片失败'));
      expect(throwRes.message, isNot(contains(_fakeSessdata)));
      expect(throwRes.errorMessage, isNot(contains(_fakeSessdata)));
    });

    test('桌面端保存分支支持保存成功与取消保存提示', () async {
      final fixture = _MockClientFixture(
        onRequest: (options, handler) {
          handler.resolve(
            Response<List<int>>(
              requestOptions: options,
              statusCode: 200,
              data: _pngBytes,
            ),
          );
        },
      );
      addTearDown(fixture.dispose);

      String? capturedExt;
      final okSaver = BiliImageSaver(
        fixture.client,
        useDesktopSaveOverride: true,
        desktopSaver: ({
          required Uint8List bytes,
          required String fileName,
          required String extension,
        }) async {
          capturedExt = extension;
          return 'C:/Pictures/$fileName';
        },
      );
      final okResult = await okSaver.saveImageUrl(
        'https://i0.hdslb.com/bfs/new_dyn/desktop.png',
      );
      expect(okResult.isSuccess, isTrue);
      expect(okResult.message, '图片已保存');
      expect(capturedExt, 'png');

      final cancelSaver = BiliImageSaver(
        fixture.client,
        useDesktopSaveOverride: true,
        desktopSaver: ({
          required Uint8List bytes,
          required String fileName,
          required String extension,
        }) async => null,
      );
      final cancelResult = await cancelSaver.saveImageUrl(
        'https://i0.hdslb.com/bfs/new_dyn/desktop.png',
      );
      expect(cancelResult.isSuccess, isFalse);
      expect(cancelResult.message, '已取消保存');
    });
  });

  group('BiliImageGrid 交互与保存反馈', () {
    const sampleUrls = <String>[
      'https://example.invalid/image-0.png',
      'https://example.invalid/image-1.jpg',
      'https://example.invalid/image-2.gif',
    ];

    testWidgets('长按图片弹出保存菜单，点击保存图片后显示成功 SnackBar', (tester) async {
      final savedUrls = <String>[];
      final fixture = _MockClientFixture(
        onRequest: (options, handler) {
          savedUrls.add(options.uri.toString());
          handler.resolve(
            Response<List<int>>(
              requestOptions: options,
              statusCode: 200,
              data: _pngBytes,
            ),
          );
        },
      );
      addTearDown(fixture.dispose);

      final saver = BiliImageSaver(
        fixture.client,
        gallerySaver: (
          imageBytes, {
          int quality = 100,
          String? extension,
          required String fileName,
          String? androidRelativePath,
          required bool skipIfExists,
        }) async => SaveResult(true, null),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: BiliImageGrid(images: sampleUrls, imageSaver: saver),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final thumbnails = find.byType(NetworkImgLayer);
      expect(thumbnails, findsNWidgets(3));

      await tester.longPress(thumbnails.at(0));
      await tester.pumpAndSettle();

      expect(find.text('保存图片'), findsOneWidget);
      expect(find.text('查看原图'), findsOneWidget);

      await tester.tap(find.text('保存图片'));
      await tester.pumpAndSettle();

      expect(savedUrls, <String>[sampleUrls[0]]);
      expect(find.text('图片已保存到相册'), findsOneWidget);
    });

    testWidgets('点击右下角角标按钮触发保存，防重复点击，成功与失败均有 SnackBar', (
      tester,
    ) async {
      var saveCount = 0;
      var shouldFail = false;
      Completer<SaveResult>? pendingSave;

      final fixture = _MockClientFixture(
        onRequest: (options, handler) {
          handler.resolve(
            Response<List<int>>(
              requestOptions: options,
              statusCode: 200,
              data: _jpegBytes,
            ),
          );
        },
      );
      addTearDown(fixture.dispose);

      final saver = BiliImageSaver(
        fixture.client,
        gallerySaver: (
          imageBytes, {
          int quality = 100,
          String? extension,
          required String fileName,
          String? androidRelativePath,
          required bool skipIfExists,
        }) {
          saveCount++;
          final completer = pendingSave;
          if (completer != null) {
            return completer.future;
          }
          if (shouldFail) {
            return Future<SaveResult>.value(SaveResult(false, '存储空间不足'));
          }
          return Future<SaveResult>.value(SaveResult(true, null));
        },
      );

      ImageViewerRouteArgs? previewArgs;
      await tester.pumpWidget(
        _withPreviewRoute(
          Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: BiliImageGrid(images: sampleUrls, imageSaver: saver),
            ),
          ),
          onPreview: (args) => previewArgs = args,
        ),
      );
      await tester.pumpAndSettle();

      // 1. 进行中展示进度条且重复点击不会并发重入，也不会误打开预览。
      final activeCompleter = Completer<SaveResult>();
      pendingSave = activeCompleter;
      final badge1 = find.byKey(const ValueKey<String>('bili_image_save_btn_1'));
      expect(badge1, findsOneWidget);

      await tester.tap(badge1);
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(saveCount, 1);

      await tester.tap(badge1);
      await tester.pump();
      expect(saveCount, 1);
      expect(previewArgs, isNull);

      activeCompleter.complete(SaveResult(true, null));
      pendingSave = null;
      await tester.pumpAndSettle();

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('图片已保存到相册'), findsOneWidget);
      expect(previewArgs, isNull);

      // 2. 保存失败时展示明确失败 SnackBar。
      shouldFail = true;
      await tester.tap(badge1);
      await tester.pumpAndSettle();

      expect(saveCount, 2);
      expect(find.text('保存图片失败：存储空间不足'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('单击缩略图中心仍正常打开 ImageViewer（不与角标冲突）', (tester) async {
      tester.view.physicalSize = const Size(480, 920);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      ImageViewerRouteArgs? previewArgs;
      await tester.pumpWidget(
        _withPreviewRoute(
          const Scaffold(
            body: Padding(
              padding: EdgeInsets.all(16),
              child: BiliImageGrid(images: sampleUrls),
            ),
          ),
          onPreview: (args) => previewArgs = args,
        ),
      );
      await tester.pumpAndSettle();

      final thumbnails = find.byType(NetworkImgLayer);
      await tester.tap(thumbnails.at(1));
      await tester.pumpAndSettle();

      expect(previewArgs, isNotNull);
      expect(previewArgs!.initialIndex, 1);
      expect(previewArgs!.imageUrls, sampleUrls);
      expect(find.text('图片预览页'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
