import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/services/logging/logger.dart';

/// Exception thrown when picking a manga directory or archive fails or lacks
/// storage permission.
class MangaPickerException implements Exception {
  const MangaPickerException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Cross-platform picker for local manga directories and CBZ/ZIP archives.
///
/// On Android, reuses Kazumi's existing `download_directory` and `local_media`
/// platform channels with no native changes required.
class MangaPickerService {
  const MangaPickerService();

  static const MethodChannel _downloadDirectoryChannel = MethodChannel(
    'com.predidit.kazumi/download_directory',
  );

  static const MethodChannel _localMediaChannel = MethodChannel(
    'com.predidit.kazumi/local_media',
  );

  /// Returns whether direct filesystem storage access is currently granted.
  /// Always returns `true` on non-Android platforms.
  Future<bool> hasDirectStorageAccess() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _localMediaChannel.invokeMethod<bool>('hasStorageAccess') ??
          false;
    } catch (e) {
      KazumiLogger().w(
        'MangaPickerService: hasDirectStorageAccess failed',
        error: e,
      );
      return false;
    }
  }

  /// Requests direct filesystem storage access on Android.
  /// Always returns `true` on non-Android platforms.
  Future<bool> requestDirectStorageAccess() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _localMediaChannel.invokeMethod<bool>(
            'requestStorageAccess',
          ) ??
          false;
    } catch (e) {
      KazumiLogger().w(
        'MangaPickerService: requestDirectStorageAccess failed',
        error: e,
      );
      return false;
    }
  }

  /// Picks a local directory containing manga folders, images, or archives.
  ///
  /// Returns the normalized directory path, or `null` if cancelled by the user.
  /// Throws [MangaPickerException] if storage access is denied or picking fails.
  Future<String?> pickDirectory({String? initialDirectory}) async {
    if (Platform.isAndroid) {
      try {
        final granted =
            await _downloadDirectoryChannel.invokeMethod<bool>(
              'requestStorageAccess',
            ) ??
            false;
        if (!granted) {
          throw const MangaPickerException('未授予存储访问权限，无法扫描本地漫画目录');
        }
        final selected = await _downloadDirectoryChannel.invokeMethod<String>(
          'pickDirectory',
          <String, dynamic>{'initialDirectory': initialDirectory},
        );
        if (selected == null || selected.trim().isEmpty) {
          return null;
        }
        final normalized = normalizeMangaPath(selected);
        return normalized.isEmpty ? null : normalized;
      } on MangaPickerException {
        rethrow;
      } on PlatformException catch (e) {
        KazumiLogger().w(
          'MangaPickerService: pickDirectory failed on Android (${e.code})',
          error: e,
        );
        throw MangaPickerException(switch (e.code) {
          'UNSUPPORTED_DIRECTORY' => '请选择内部存储或 SD 卡中的本地文件夹',
          'STORAGE_ACCESS_DENIED' => '未授予存储访问权限，无法扫描本地漫画目录',
          'DIRECTORY_BUSY' => '正在选择目录，请稍后再试',
          _ => '选择漫画目录失败，请重试',
        });
      } catch (e) {
        KazumiLogger().w(
          'MangaPickerService: pickDirectory unexpected error on Android',
          error: e,
        );
        throw const MangaPickerException('选择漫画目录失败，请重试');
      }
    }

    try {
      final selected = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择漫画目录',
        initialDirectory: initialDirectory,
      );
      if (selected == null || selected.trim().isEmpty) {
        return null;
      }
      final normalized = normalizeMangaPath(selected);
      return normalized.isEmpty ? null : normalized;
    } catch (e) {
      KazumiLogger().w(
        'MangaPickerService: pickDirectory failed',
        error: e,
      );
      throw const MangaPickerException('选择漫画目录失败，请重试');
    }
  }

  /// Picks a standalone `.cbz` or `.zip` manga archive file.
  ///
  /// Returns the normalized archive path, or `null` if cancelled by the user.
  /// Throws [MangaPickerException] if an unsupported file type is selected or
  /// the picker fails.
  Future<String?> pickArchive() async {
    try {
      final FilePickerResult? result;
      if (Platform.isAndroid) {
        // Use FileType.any on Android so OEM pickers do not gray out .cbz files.
        result = await FilePicker.platform.pickFiles(type: FileType.any);
      } else {
        result = await FilePicker.platform.pickFiles(
          dialogTitle: '选择 CBZ / ZIP 漫画',
          type: FileType.custom,
          allowedExtensions: const <String>['cbz', 'zip'],
        );
      }

      if (result == null || result.files.isEmpty) {
        return null;
      }

      final path = result.files.first.path;
      if (path == null || path.trim().isEmpty) {
        throw const MangaPickerException('无法读取所选漫画文件，请尝试从本地存储选择');
      }

      if (!isSupportedMangaArchive(path)) {
        throw const MangaPickerException('请选择 .cbz 或 .zip 格式的漫画压缩包');
      }

      final normalized = normalizeMangaPath(path);
      return normalized.isEmpty ? null : normalized;
    } on MangaPickerException {
      rethrow;
    } catch (e) {
      KazumiLogger().w(
        'MangaPickerService: pickArchive failed',
        error: e,
      );
      throw const MangaPickerException('选择漫画压缩包失败，请重试');
    }
  }
}
