import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:kazumi/services/backup/backup_models.dart';
import 'package:kazumi/services/backup/backup_service.dart';
import 'package:path/path.dart' as p;

class BackupController {
  BackupController(
    this._service, {
    FilePicker? filePicker,
    bool? isMobileOverride,
    DateTime Function()? nowProvider,
  }) : _filePicker = filePicker,
       _isMobileOverride = isMobileOverride,
       _nowProvider = nowProvider ?? DateTime.now;

  final BackupService _service;
  final FilePicker? _filePicker;
  final bool? _isMobileOverride;
  final DateTime Function() _nowProvider;

  BackupService get service => _service;

  FilePicker get _picker => _filePicker ?? FilePicker.platform;

  bool get _isMobile =>
      _isMobileOverride ?? (Platform.isAndroid || Platform.isIOS);

  BackupCategoryCounts getCurrentLocalCounts() =>
      _service.getCurrentLocalCounts();

  int getCurrentSecretKeyCount() => _service.getCurrentSecretKeyCount();

  Future<List<BackupSnapshotInfo>> listLocalSnapshots() =>
      _service.listLocalSnapshots();

  Future<BackupRestoreResult> restoreBackupBytes(
    Uint8List bytes, {
    required Set<BackupCategory> categories,
    required BackupRestoreMode mode,
    String? secretsPassphrase,
    bool restoreSecrets = false,
    bool createAutoSnapshot = true,
    VoidCallback? onAfterApply,
  }) {
    return _service.restoreBackupBytes(
      bytes,
      categories: categories,
      mode: mode,
      secretsPassphrase: secretsPassphrase,
      restoreSecrets: restoreSecrets,
      createAutoSnapshot: createAutoSnapshot,
      onAfterApply: onAfterApply,
    );
  }

  Future<BackupRestoreResult> rollbackToSnapshot(
    String snapshotId, {
    VoidCallback? onAfterApply,
  }) {
    return _service.rollbackToSnapshot(snapshotId, onAfterApply: onAfterApply);
  }

  Future<void> deleteLocalSnapshot(String snapshotId) {
    return _service.deleteLocalSnapshot(snapshotId);
  }

  /// Generates a backup archive and saves it to a user-picked destination via
  /// platform file dialogs (Android/iOS SAF `saveFile` with bytes; Desktop
  /// `saveFile` path selection + atomic `.tmp` rename).
  ///
  /// Returns `null` if the user cancels the save dialog.
  Future<BackupExportResult?> exportToUserPickedFile(
    BackupExportOptions options,
  ) async {
    final package = await _service.exportBackupPackage(options);
    final suggestedName = _buildBackupFileName(_nowProvider());

    if (_isMobile) {
      final savedUri = await _picker.saveFile(
        dialogTitle: '导出配置备份',
        fileName: suggestedName,
        type: FileType.any,
        bytes: package.bytes,
      );
      if (savedUri == null || savedUri.trim().isEmpty) {
        return null;
      }
      return BackupExportResult(
        savedLocation: savedUri.trim(),
        fileName: suggestedName,
        byteLength: package.bytes.length,
        categories: package.categories,
        counts: package.counts,
        includedEncryptedSecrets: package.includedEncryptedSecrets,
        secretKeyCount: package.secretKeyCount,
      );
    }

    final selectedPath = await _picker.saveFile(
      dialogTitle: '导出配置备份',
      fileName: suggestedName,
      type: FileType.custom,
      allowedExtensions: const ['json'],
      bytes: null,
      lockParentWindow: true,
    );
    if (selectedPath == null || selectedPath.trim().isEmpty) {
      return null;
    }

    var targetPath = selectedPath.trim();
    if (!targetPath.toLowerCase().endsWith('.json')) {
      targetPath = '$targetPath.json';
    }

    await _writeBytesAtomically(File(targetPath), package.bytes);

    return BackupExportResult(
      savedLocation: targetPath,
      fileName: p.basename(targetPath),
      byteLength: package.bytes.length,
      categories: package.categories,
      counts: package.counts,
      includedEncryptedSecrets: package.includedEncryptedSecrets,
      secretKeyCount: package.secretKeyCount,
    );
  }

  /// Lets the user pick a backup file and validates its format, schema version,
  /// and checksum before returning its preview and raw bytes.
  ///
  /// Returns `null` if the user cancels the picker dialog.
  Future<PickedBackupFile?> pickBackupFile() async {
    final result = await _picker.pickFiles(
      dialogTitle: '选择备份文件',
      type: FileType.any,
      withData: true,
      lockParentWindow: true,
    );
    if (result == null || result.files.isEmpty) {
      return null;
    }

    final picked = result.files.first;
    Uint8List? bytes = picked.bytes;
    if ((bytes == null || bytes.isEmpty) &&
        picked.path != null &&
        picked.path!.trim().isNotEmpty) {
      final file = File(picked.path!.trim());
      if (await file.exists()) {
        bytes = await file.readAsBytes();
      }
    }
    if (bytes == null || bytes.isEmpty) {
      throw const BackupFormatException('无法读取所选备份文件，请重新选择');
    }

    final preview = _service.previewBackupBytes(bytes);
    final displayName = picked.name.trim().isNotEmpty
        ? picked.name.trim()
        : (picked.path != null && picked.path!.isNotEmpty
              ? p.basename(picked.path!)
              : 'backup.json');

    return PickedBackupFile(
      bytes: bytes,
      preview: preview,
      displayName: displayName,
    );
  }

  static String _buildBackupFileName(DateTime now) {
    final y = now.year.toString().padLeft(4, '0');
    final m = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    final ss = now.second.toString().padLeft(2, '0');
    return 'kazumi_backup_$y$m${d}_$hh$mm$ss.json';
  }

  static Future<void> _writeBytesAtomically(File target, Uint8List bytes) async {
    await target.parent.create(recursive: true);
    final tempFile = File('${target.path}.tmp');
    try {
      await tempFile.writeAsBytes(bytes, flush: true);
      try {
        await tempFile.rename(target.path);
      } on FileSystemException {
        if (await target.exists()) {
          await target.delete();
        }
        await tempFile.rename(target.path);
      }
    } catch (_) {
      try {
        if (await tempFile.exists()) {
          await tempFile.delete();
        }
      } catch (_) {}
      rethrow;
    }
  }
}
