import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:path/path.dart' as p;

class PickedLocalMedia {
  const PickedLocalMedia({
    required this.uri,
    required this.title,
    this.filePath,
    this.isContentUri = false,
  });

  final String uri;
  final String title;
  final String? filePath;
  final bool isContentUri;

  @override
  String toString() =>
      'PickedLocalMedia(uri: $uri, title: $title, filePath: $filePath, '
      'isContentUri: $isContentUri)';
}

class LocalMediaPickerService {
  const LocalMediaPickerService();

  static const MethodChannel _channel =
      MethodChannel('com.predidit.kazumi/local_media');

  static const List<String> supportedVideoExtensions = [
    'mkv',
    'mp4',
    'avi',
    'ts',
    'm2ts',
    'mts',
    'mov',
    'flv',
    'webm',
    'wmv',
    'rmvb',
    'm4v',
    '3gp',
    'mpg',
    'mpeg',
    'vob',
  ];

  static const List<String> supportedSubtitleExtensions = [
    'ass',
    'srt',
    'ssa',
    'vtt',
    'sub',
    'idx',
    'smi',
    'lrc',
  ];

  Future<PickedLocalMedia?> pickVideo() async {
    if (Platform.isAndroid) {
      try {
        final raw = await _channel.invokeMapMethod<String, dynamic>('pickVideo');
        if (raw == null) return null;
        return _parsePickedMedia(raw, fallbackTitle: 'video');
      } catch (e) {
        KazumiLogger().w(
          'LocalMediaPickerService: pickVideo failed on Android',
          error: e,
        );
        return null;
      }
    }

    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: supportedVideoExtensions,
      );
      if (result == null || result.files.isEmpty) return null;
      final path = result.files.first.path;
      if (path == null || path.isEmpty) return null;
      return PickedLocalMedia(
        uri: path,
        title: p.basename(path),
        filePath: path,
        isContentUri: false,
      );
    } catch (e) {
      KazumiLogger().w(
        'LocalMediaPickerService: pickVideo failed',
        error: e,
      );
      return null;
    }
  }

  Future<PickedLocalMedia?> pickSubtitle() async {
    if (Platform.isAndroid) {
      try {
        final raw =
            await _channel.invokeMapMethod<String, dynamic>('pickSubtitle');
        if (raw == null) return null;
        final picked = _parsePickedMedia(raw, fallbackTitle: 'subtitle.ass');
        if (picked != null) {
          final ext =
              p.extension(picked.title).replaceFirst('.', '').toLowerCase();
          if (ext.isEmpty || !supportedSubtitleExtensions.contains(ext)) {
            KazumiLogger().w(
              'LocalMediaPickerService: picked subtitle with unknown extension: ${picked.title}',
            );
          }
        }
        return picked;
      } on PlatformException catch (e) {
        if (e.code == 'INVALID_SUBTITLE') {
          KazumiLogger().w(
            'LocalMediaPickerService: invalid subtitle selected: ${e.message}',
          );
          KazumiDialog.showToast(
            message: '请选择 .ass / .srt / .ssa / .vtt 格式的字幕文件',
          );
          return null;
        }
        if (e.code == 'SUBTITLE_TOO_LARGE') {
          KazumiLogger().w(
            'LocalMediaPickerService: subtitle exceeds size limit: ${e.message}',
          );
          KazumiDialog.showToast(
            message: '字幕文件过大（超过 32MB）',
          );
          return null;
        }
        KazumiLogger().w(
          'LocalMediaPickerService: pickSubtitle failed on Android',
          error: e,
        );
        return null;
      } catch (e) {
        KazumiLogger().w(
          'LocalMediaPickerService: pickSubtitle failed on Android',
          error: e,
        );
        return null;
      }
    }

    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: supportedSubtitleExtensions,
      );
      if (result == null || result.files.isEmpty) return null;
      final path = result.files.first.path;
      if (path == null || path.isEmpty) return null;
      return PickedLocalMedia(
        uri: path,
        title: p.basename(path),
        filePath: path,
        isContentUri: false,
      );
    } catch (e) {
      KazumiLogger().w(
        'LocalMediaPickerService: pickSubtitle failed',
        error: e,
      );
      return null;
    }
  }

  Future<bool> isMediaAccessible(String uri, {String? filePath}) async {
    final trimmedUri = uri.trim();
    final trimmedFilePath = filePath?.trim();
    if (trimmedUri.isEmpty &&
        (trimmedFilePath == null || trimmedFilePath.isEmpty)) {
      return false;
    }

    if (Platform.isAndroid) {
      try {
        final accessible = await _channel.invokeMethod<bool>(
          'checkMediaAccessible',
          <String, dynamic>{
            'uri': trimmedUri,
            'filePath': (trimmedFilePath != null && trimmedFilePath.isNotEmpty)
                ? trimmedFilePath
                : null,
          },
        );
        return accessible ?? false;
      } catch (e) {
        KazumiLogger().w(
          'LocalMediaPickerService: isMediaAccessible failed on Android',
          error: e,
        );
        return false;
      }
    }

    try {
      final target = (trimmedFilePath != null && trimmedFilePath.isNotEmpty)
          ? trimmedFilePath
          : trimmedUri;
      final file = target.startsWith('file://')
          ? File.fromUri(Uri.parse(target))
          : File(target);
      return await file.exists();
    } catch (e) {
      KazumiLogger().w(
        'LocalMediaPickerService: isMediaAccessible failed',
        error: e,
      );
      return false;
    }
  }

  Future<bool> hasDirectStorageAccess() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _channel.invokeMethod<bool>('hasStorageAccess') ?? false;
    } catch (e) {
      KazumiLogger().w(
        'LocalMediaPickerService: hasDirectStorageAccess failed',
        error: e,
      );
      return false;
    }
  }

  Future<bool> requestDirectStorageAccess() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _channel.invokeMethod<bool>('requestStorageAccess') ?? false;
    } catch (e) {
      KazumiLogger().w(
        'LocalMediaPickerService: requestDirectStorageAccess failed',
        error: e,
      );
      return false;
    }
  }

  PickedLocalMedia? _parsePickedMedia(
    Map<String, dynamic> raw, {
    required String fallbackTitle,
  }) {
    final uri = (raw['uri'] as String?)?.trim() ?? '';
    if (uri.isEmpty) return null;
    final rawTitle = (raw['title'] as String?)?.trim();
    final rawFilePath = (raw['filePath'] as String?)?.trim();
    final filePath =
        (rawFilePath != null && rawFilePath.isNotEmpty) ? rawFilePath : null;
    final title = (rawTitle != null && rawTitle.isNotEmpty)
        ? rawTitle
        : (filePath != null ? p.basename(filePath) : fallbackTitle);
    final isContentUri =
        raw['isContentUri'] as bool? ?? uri.startsWith('content://');
    return PickedLocalMedia(
      uri: uri,
      title: title,
      filePath: filePath,
      isContentUri: isContentUri,
    );
  }
}
