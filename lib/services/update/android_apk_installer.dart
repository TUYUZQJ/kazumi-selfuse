import 'dart:io';

import 'package:flutter/services.dart';

enum ApkInstallStatus {
  launched,
  permissionRequired,
  unsupportedPlatform,
  fileNotFound,
  noInstaller,
  failed,
}

class ApkInstallResult {
  const ApkInstallResult({
    required this.status,
    this.message,
  });

  final ApkInstallStatus status;
  final String? message;

  bool get isSuccess => status == ApkInstallStatus.launched;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ApkInstallResult &&
          runtimeType == other.runtimeType &&
          status == other.status &&
          message == other.message;

  @override
  int get hashCode => Object.hash(status, message);

  @override
  String toString() =>
      'ApkInstallResult(status: $status, message: $message)';
}

/// Bridges Flutter to the Android native `AppUpdateInstallerHandler` channel
/// for Android 8+ unknown-source permission checks and FileProvider APK installs.
class AndroidApkInstaller {
  static const String channelName = 'com.predidit.kazumi/app_update_installer';
  static const MethodChannel _defaultChannel = MethodChannel(channelName);

  AndroidApkInstaller({
    MethodChannel? channel,
    bool Function()? isAndroidOverride,
  })  : _channel = channel ?? _defaultChannel,
        _isAndroid = isAndroidOverride ?? _defaultIsAndroid;

  final MethodChannel _channel;
  final bool Function() _isAndroid;

  static bool _defaultIsAndroid() => Platform.isAndroid;

  Future<bool> canRequestPackageInstalls() async {
    if (!_isAndroid()) return false;
    try {
      return await _channel.invokeMethod<bool>('canRequestPackageInstalls') ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openUnknownSourcesSettings() async {
    if (!_isAndroid()) return false;
    try {
      return await _channel.invokeMethod<bool>('openUnknownSourcesSettings') ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<ApkInstallResult> installApk(String filePath) async {
    if (!_isAndroid()) {
      return const ApkInstallResult(
        status: ApkInstallStatus.unsupportedPlatform,
        message: '仅 Android 平台支持安装 APK 安装包',
      );
    }

    final normalizedPath = filePath.trim();
    if (normalizedPath.isEmpty) {
      return const ApkInstallResult(
        status: ApkInstallStatus.fileNotFound,
        message: '找不到安装包文件，请重新下载',
      );
    }

    try {
      final launched = await _channel.invokeMethod<bool>(
        'installApk',
        <String, dynamic>{'filePath': normalizedPath},
      );
      if (launched == true) {
        return const ApkInstallResult(status: ApkInstallStatus.launched);
      }
      return const ApkInstallResult(
        status: ApkInstallStatus.failed,
        message: '未能启动系统安装程序',
      );
    } on PlatformException catch (e) {
      return _mapPlatformException(e);
    } on MissingPluginException {
      return const ApkInstallResult(
        status: ApkInstallStatus.failed,
        message: '系统安装接口不可用，请重启应用后重试',
      );
    } catch (e) {
      return ApkInstallResult(
        status: ApkInstallStatus.failed,
        message: '启动安装程序失败: $e',
      );
    }
  }

  ApkInstallResult _mapPlatformException(PlatformException error) {
    final detail = error.message?.trim();
    switch (error.code) {
      case 'PERMISSION_REQUIRED':
        return const ApkInstallResult(
          status: ApkInstallStatus.permissionRequired,
          message: '请先在系统设置中允许安装未知来源应用',
        );
      case 'FILE_NOT_FOUND':
      case 'INVALID_ARGUMENT':
        return const ApkInstallResult(
          status: ApkInstallStatus.fileNotFound,
          message: '找不到安装包文件，请重新下载',
        );
      case 'NO_INSTALLER':
        return const ApkInstallResult(
          status: ApkInstallStatus.noInstaller,
          message: '未找到可用的系统应用安装程序',
        );
      case 'ACTIVITY_CLOSED':
        return const ApkInstallResult(
          status: ApkInstallStatus.failed,
          message: '页面已关闭，请返回应用后重试安装',
        );
      case 'INSTALL_FAILED':
      default:
        return ApkInstallResult(
          status: ApkInstallStatus.failed,
          message: (detail != null && detail.isNotEmpty)
              ? '启动安装程序失败: $detail'
              : '启动安装程序失败，请稍后重试',
        );
    }
  }
}
