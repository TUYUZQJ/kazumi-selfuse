// B 站动态九宫格图片与评论区配图保存到相册/本地文件服务。

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/utils/device.dart';
import 'package:saver_gallery/saver_gallery.dart';

/// 图片保存操作结果（供 UI 统一展示 SnackBar 提示与权限状态判断）。
class BiliImageSaveResult {
  const BiliImageSaveResult({
    required this.isSuccess,
    required this.message,
    this.errorMessage,
    this.permissionDenied = false,
  });

  final bool isSuccess;
  final String message;
  final String? errorMessage;
  final bool permissionDenied;
}

/// 移动端相册写入函数签名（默认直接复用 [SaverGallery.saveImage]）。
typedef BiliGallerySaveFn = Future<SaveResult> Function(
  Uint8List imageBytes, {
  int quality,
  String? extension,
  required String fileName,
  String? androidRelativePath,
  required bool skipIfExists,
});

/// Android 存储权限申请函数签名。
typedef BiliAndroidPermissionRequester = Future<bool> Function();

/// 桌面端文件另存为函数签名。
typedef BiliDesktopSaveFn = Future<String?> Function({
  required Uint8List bytes,
  required String fileName,
  required String extension,
});

/// 复用 [BiliClient] 下载 B 站图片并保存到系统相册（移动端）或本地文件（桌面端）。
class BiliImageSaver {
  BiliImageSaver(
    BiliClient client, {
    BiliGallerySaveFn? gallerySaver,
    BiliAndroidPermissionRequester? permissionRequester,
    BiliDesktopSaveFn? desktopSaver,
    bool? useDesktopSaveOverride,
    DateTime Function()? nowProvider,
  }) : _client = client,
       _hasExplicitGallerySaver = gallerySaver != null,
       _gallerySaver = gallerySaver ?? SaverGallery.saveImage,
       _permissionRequester = permissionRequester,
       _desktopSaver = desktopSaver ?? _defaultDesktopSave,
       _useDesktopSaveOverride = useDesktopSaveOverride,
       _nowProvider = nowProvider ?? DateTime.now;

  /// Android 相册相对保存目录（MediaStore RELATIVE_PATH）。
  static const String defaultAndroidRelativePath = 'Pictures/Kazumi';

  static const MethodChannel _intentChannel = MethodChannel(
    'com.predidit.kazumi/intent',
  );
  static const MethodChannel _downloadDirectoryChannel = MethodChannel(
    'com.predidit.kazumi/download_directory',
  );

  final BiliClient _client;
  final bool _hasExplicitGallerySaver;
  final BiliGallerySaveFn _gallerySaver;
  final BiliAndroidPermissionRequester? _permissionRequester;
  final BiliDesktopSaveFn _desktopSaver;
  final bool? _useDesktopSaveOverride;
  final DateTime Function() _nowProvider;

  bool get _shouldUseDesktopSave {
    final override = _useDesktopSaveOverride;
    if (override != null) {
      return override;
    }
    if (_hasExplicitGallerySaver) {
      return false;
    }
    return isDesktop();
  }

  /// 默认 Android 存储权限检查与申请逻辑：
  /// - 非 Android 平台直接返回 `true`。
  /// - Android 10 (API 29) 及以上通过 MediaStore 写入相册，无需传统外部存储写权限，直接返回 `true`。
  /// - Android 9 (API < 29) 通过原生通道申请外部存储写权限。
  /// - 若原生通道未注册（[MissingPluginException]），宽容返回 `true` 交由 [SaverGallery] 继续处理。
  static Future<bool> requestAndroidStoragePermission({
    bool? isAndroidOverride,
  }) async {
    final isAndroid = isAndroidOverride ?? (!kIsWeb && Platform.isAndroid);
    if (!isAndroid) {
      return true;
    }
    try {
      final sdkInt = await _intentChannel.invokeMethod<int>(
        'getAndroidSdkVersion',
      );
      if (sdkInt != null && sdkInt < 29) {
        final granted = await _downloadDirectoryChannel.invokeMethod<bool>(
          'requestStorageAccess',
        );
        return granted ?? false;
      }
      return true;
    } on MissingPluginException {
      return true;
    }
  }

  /// 默认桌面端保存逻辑：调用系统另存为对话框写出图片字节。
  static Future<String?> _defaultDesktopSave({
    required Uint8List bytes,
    required String fileName,
    required String extension,
  }) {
    return FilePicker.platform.saveFile(
      dialogTitle: '保存图片',
      fileName: fileName,
      type: FileType.custom,
      allowedExtensions: <String>[extension],
      bytes: bytes,
      lockParentWindow: true,
    );
  }

  /// 依据字节魔数优先推断图片扩展名，其次回退到去掉 B 站 `@...` 缩略参数后的 URL 路径后缀。
  ///
  /// 注意：`saver_gallery` 在 Android 上对非 `gif`/`png` 图片会按 JPEG 压缩写入，
  /// 因此 `webp` 与未知格式统一归为 `jpg`，保证文件名后缀与落盘内容一致。
  static String inferExtension(Uint8List bytes, Uri uri) {
    // GIF: 47 49 46 38 ("GIF8")
    if (bytes.length >= 4 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38) {
      return 'gif';
    }
    // PNG: 89 50 4E 47
    if (bytes.length >= 4 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'png';
    }
    // JPEG: FF D8 FF
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'jpg';
    }
    // WebP: RIFF....WEBP -> 统一存为 jpg 匹配 Android SaverGallery 行为
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'jpg';
    }

    if (uri.pathSegments.isNotEmpty) {
      final lastSegment = uri.pathSegments.last;
      final atIndex = lastSegment.indexOf('@');
      final cleanSegment =
          atIndex >= 0 ? lastSegment.substring(0, atIndex) : lastSegment;
      final dotIndex = cleanSegment.lastIndexOf('.');
      if (dotIndex >= 0 && dotIndex < cleanSegment.length - 1) {
        final rawExt = cleanSegment.substring(dotIndex + 1).toLowerCase();
        switch (rawExt) {
          case 'gif':
            return 'gif';
          case 'png':
            return 'png';
          case 'jpg':
          case 'jpeg':
            return 'jpg';
          default:
            return 'jpg';
        }
      }
    }
    return 'jpg';
  }

  /// 生成安全且不易冲突的图片文件名：`bili_<timestampMs>_<shortHash>.<ext>`。
  static String buildFileName({
    required String normalizedUrl,
    required String extension,
    required DateTime now,
  }) {
    final timestampMs = now.millisecondsSinceEpoch;
    final shortHash = md5
        .convert(utf8.encode(normalizedUrl))
        .toString()
        .substring(0, 8);
    return 'bili_${timestampMs}_$shortHash.$extension';
  }

  /// 下载并保存单张 B 站图片，返回可供 UI 直接展示的结果对象。
  Future<BiliImageSaveResult> saveImageUrl(
    String rawUrl, {
    CancelToken? cancelToken,
  }) async {
    final normalizedUrl = normalizeBiliImageUrl(rawUrl);
    final uri = Uri.tryParse(normalizedUrl);
    if (normalizedUrl.isEmpty ||
        uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return const BiliImageSaveResult(
        isSuccess: false,
        message: '图片地址无效',
        errorMessage: 'invalid_url',
      );
    }

    final useDesktop = _shouldUseDesktopSave;
    try {
      // 移动端写入相册前先校验权限，避免拒绝后仍消耗下载流量。
      if (!useDesktop) {
        final hasPermission =
            await (_permissionRequester ?? requestAndroidStoragePermission)();
        if (!hasPermission) {
          return const BiliImageSaveResult(
            isSuccess: false,
            message: '未获得存储权限，无法保存图片',
            errorMessage: 'permission_denied',
            permissionDenied: true,
          );
        }
      }

      // 复用 BiliClient 下载原图字节，携带 Referer 且严禁附带 Cookie。
      final response = await _client.getRawResponse<List<int>>(
        normalizedUrl,
        referer: BiliClient.defaultReferer,
        includeCookies: false,
        responseType: ResponseType.bytes,
        cancelToken: cancelToken,
      );
      final rawBytes = response.data;
      if (rawBytes == null || rawBytes.isEmpty) {
        return const BiliImageSaveResult(
          isSuccess: false,
          message: '保存图片失败：未获取到图片数据',
          errorMessage: 'empty_bytes',
        );
      }
      final bytes =
          rawBytes is Uint8List ? rawBytes : Uint8List.fromList(rawBytes);

      final extension = inferExtension(bytes, uri);
      final fileName = buildFileName(
        normalizedUrl: normalizedUrl,
        extension: extension,
        now: _nowProvider(),
      );

      if (useDesktop) {
        final savedPath = await _desktopSaver(
          bytes: bytes,
          fileName: fileName,
          extension: extension,
        );
        if (savedPath == null || savedPath.trim().isEmpty) {
          return const BiliImageSaveResult(
            isSuccess: false,
            message: '已取消保存',
          );
        }
        return const BiliImageSaveResult(
          isSuccess: true,
          message: '图片已保存',
        );
      }

      final saveResult = await _gallerySaver(
        bytes,
        quality: 100,
        extension: extension,
        fileName: fileName,
        androidRelativePath: defaultAndroidRelativePath,
        skipIfExists: false,
      );
      if (!saveResult.isSuccess) {
        final safeError = redactBiliSecrets(
          (saveResult.errorMessage ?? '').trim(),
          _client.currentCredentials.secretValues,
        );
        KazumiLogger().w(
          'BiliImageSaver: 保存图片到相册失败',
          error: safeError.isEmpty ? 'unknown' : safeError,
        );
        return BiliImageSaveResult(
          isSuccess: false,
          message: safeError.isNotEmpty
              ? '保存图片失败：$safeError'
              : '保存图片失败，请重试',
          errorMessage:
              safeError.isNotEmpty ? safeError : 'gallery_save_failed',
        );
      }
      return const BiliImageSaveResult(
        isSuccess: true,
        message: '图片已保存到相册',
      );
    } on BiliException catch (error) {
      if (error.kind == BiliErrorKind.cancelled) {
        return const BiliImageSaveResult(
          isSuccess: false,
          message: '已取消保存',
          errorMessage: 'cancelled',
        );
      }
      final safeError = redactBiliSecrets(
        error.message,
        _client.currentCredentials.secretValues,
      );
      KazumiLogger().w('BiliImageSaver: 下载图片失败', error: safeError);
      return BiliImageSaveResult(
        isSuccess: false,
        message: '保存图片失败：$safeError',
        errorMessage: safeError,
      );
    } catch (error) {
      final safeError = redactBiliSecrets(
        error.toString(),
        _client.currentCredentials.secretValues,
      );
      KazumiLogger().w('BiliImageSaver: 保存图片异常', error: safeError);
      return BiliImageSaveResult(
        isSuccess: false,
        message: '保存图片失败：$safeError',
        errorMessage: safeError,
      );
    }
  }
}
