import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/bean/settings/theme_provider.dart';
import 'package:kazumi/pages/collect/collect_controller.dart';
import 'package:kazumi/pages/history/history_controller.dart';
import 'package:kazumi/pages/my/my_controller.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/repositories/danmaku_shield_repository.dart';
import 'package:kazumi/services/backup/backup_controller.dart';
import 'package:kazumi/services/backup/backup_models.dart';
import 'package:kazumi/services/backup/backup_service.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/sync/webdav.dart';
import 'package:kazumi/utils/constants.dart';
import 'package:kazumi/utils/theme.dart';
import 'package:window_manager/window_manager.dart';

class BackupSettingsPage extends StatefulWidget {
  const BackupSettingsPage({
    super.key,
    this.controller,
  });

  final BackupController? controller;

  @override
  State<BackupSettingsPage> createState() => _BackupSettingsPageState();
}

class _BackupSettingsPageState extends State<BackupSettingsPage> {
  late final BackupController _controller;
  List<BackupSnapshotInfo> _snapshots = const <BackupSnapshotInfo>[];
  bool _loadingSnapshots = true;
  bool _busy = false;
  String? _busyMessage;

  @override
  void initState() {
    super.initState();
    _controller = _resolveController();
    _loadSnapshots(showLoading: false);
  }

  BackupController _resolveController() {
    if (widget.controller != null) {
      return widget.controller!;
    }
    try {
      return inject<BackupController>();
    } catch (_) {
      return BackupController(
        BackupService(
          pluginsController: inject<PluginsController>(),
          collectController: inject<CollectController>(),
          historyController: inject<HistoryController>(),
          myController: inject<MyController>(),
          danmakuShieldRepository: inject<IDanmakuShieldRepository>(),
          jellyfinService: inject<JellyfinService>(),
          webDav: inject<WebDav>(),
        ),
      );
    }
  }

  Future<void> _loadSnapshots({bool showLoading = true}) async {
    if (showLoading && mounted) {
      setState(() => _loadingSnapshots = true);
    }
    try {
      final list = await _controller.listLocalSnapshots();
      if (!mounted) return;
      setState(() {
        _snapshots = list;
        _loadingSnapshots = false;
      });
    } catch (e) {
      KazumiLogger().w('BackupSettingsPage: failed to list snapshots', error: e);
      if (!mounted) return;
      setState(() {
        _snapshots = const <BackupSnapshotInfo>[];
        _loadingSnapshots = false;
      });
    }
  }

  void _showToast(String message) {
    if (!mounted) return;
    KazumiDialog.showToast(context: context, message: message);
  }

  Future<void> _showErrorDialog(String title, String message) async {
    if (!mounted) return;
    await KazumiDialog.show<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: Icon(
          Icons.error_outline_rounded,
          color: Theme.of(dialogContext).colorScheme.error,
        ),
        title: Text(title),
        content: Text(message),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Future<void> _startExportFlow() async {
    if (_busy) return;
    final counts = _controller.getCurrentLocalCounts();
    final secretCount = _controller.getCurrentSecretKeyCount();

    final options = await KazumiDialog.show<BackupExportOptions>(
      context: context,
      builder: (_) => _ExportBackupDialog(
        counts: counts,
        secretKeyCount: secretCount,
      ),
    );
    if (options == null || !mounted) return;

    setState(() {
      _busy = true;
      _busyMessage = '正在导出配置备份…';
    });
    try {
      final result = await _controller.exportToUserPickedFile(options);
      if (!mounted) return;
      if (result == null) {
        return;
      }
      _showToast('备份已导出');
      await _showExportSuccessDialog(result);
    } on BackupFormatException catch (e) {
      await _showErrorDialog('导出失败', e.message);
    } on BackupCryptoException catch (e) {
      await _showErrorDialog('加密失败', e.message);
    } catch (e, stackTrace) {
      KazumiLogger().e(
        'BackupSettingsPage: export failed',
        error: e,
        stackTrace: stackTrace,
      );
      await _showErrorDialog('导出失败', '保存备份文件时发生错误，请检查存储权限或路径后重试。');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyMessage = null;
        });
      }
    }
  }

  Future<void> _showExportSuccessDialog(BackupExportResult result) async {
    if (!mounted) return;
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final categorySummary = _formatCategoryCountsSummary(
      result.categories,
      result.counts,
    );
    final secretsSummary = result.includedEncryptedSecrets
        ? '已使用密码加密包含 ${result.secretKeyCount} 项敏感凭据'
        : '未包含敏感凭据（隐私安全模式）';

    await KazumiDialog.show<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: Icon(
          Icons.check_circle_outline_rounded,
          color: colorScheme.primary,
        ),
        title: const Text('备份已导出'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '保存位置',
                  style: textTheme.labelMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: SelectableText(
                    result.savedLocation,
                    style: textTheme.bodySmall,
                  ),
                ),
                const SizedBox(height: 12),
                Text('文件大小：${_formatBytes(result.byteLength)}'),
                const SizedBox(height: 4),
                Text('导出内容：$categorySummary'),
                const SizedBox(height: 4),
                Text('敏感凭据：$secretsSummary'),
              ],
            ),
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(
                ClipboardData(text: result.savedLocation),
              );
              if (!mounted) return;
              _showToast('已复制保存路径');
            },
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: const Text('复制路径'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('完成'),
          ),
        ],
      ),
    );
  }

  Future<void> _startRestoreFlow() async {
    if (_busy) return;

    PickedBackupFile? picked;
    setState(() {
      _busy = true;
      _busyMessage = '正在读取备份文件…';
    });
    try {
      picked = await _controller.pickBackupFile();
    } on BackupCompatibilityException catch (e) {
      await _showErrorDialog('备份版本不兼容', e.message);
      return;
    } on BackupFormatException catch (e) {
      await _showErrorDialog('备份文件无效', e.message);
      return;
    } catch (e, stackTrace) {
      KazumiLogger().e(
        'BackupSettingsPage: pickBackupFile failed',
        error: e,
        stackTrace: stackTrace,
      );
      await _showErrorDialog('读取失败', '无法读取所选备份文件，请重试。');
      return;
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyMessage = null;
        });
      }
    }

    if (picked == null || !mounted) return;
    await _runRestoreOptionsDialog(picked);
  }

  Future<void> _runRestoreOptionsDialog(PickedBackupFile picked) async {
    var keepPrompting = true;
    String? inlineCryptoError;

    while (keepPrompting) {
      if (!mounted) return;
      keepPrompting = false;
      final choice = await KazumiDialog.show<_RestoreChoice>(
        context: context,
        builder: (_) => _RestoreBackupDialog(
          picked: picked,
          initialErrorMessage: inlineCryptoError,
        ),
      );
      if (choice == null || !mounted) return;

      setState(() {
        _busy = true;
        _busyMessage = '正在创建快照并恢复备份…';
      });
      try {
        final result = await _controller.restoreBackupBytes(
          picked.bytes,
          categories: choice.categories,
          mode: choice.mode,
          secretsPassphrase: choice.passphrase,
          restoreSecrets: choice.restoreSecrets,
          createAutoSnapshot: true,
        );
        if (!mounted) return;
        _refreshLiveTheme();
        await _loadSnapshots();
        if (!mounted) return;
        final modeLabel = result.mode == BackupRestoreMode.merge
            ? '合并恢复'
            : '覆盖恢复';
        _showToast('恢复完成（$modeLabel）');
        await _showRestoreSuccessDialog(result);
      } on BackupCryptoException catch (e) {
        inlineCryptoError = e.message;
        keepPrompting = true;
      } on BackupCompatibilityException catch (e) {
        await _showErrorDialog('备份版本不兼容', e.message);
      } on BackupFormatException catch (e) {
        await _showErrorDialog('恢复失败', e.message);
      } catch (e, stackTrace) {
        KazumiLogger().e(
          'BackupSettingsPage: restore failed',
          error: e,
          stackTrace: stackTrace,
        );
        await _showErrorDialog('恢复失败', '应用备份数据时发生错误，如数据异常可使用下方自动快照回滚。');
      } finally {
        if (mounted) {
          setState(() {
            _busy = false;
            _busyMessage = null;
          });
        }
      }
    }
  }

  Future<void> _showRestoreSuccessDialog(BackupRestoreResult result) async {
    if (!mounted) return;
    final colorScheme = Theme.of(context).colorScheme;
    final modeLabel = result.mode == BackupRestoreMode.merge ? '合并恢复' : '覆盖恢复';
    final summary = _formatCategoryCountsSummary(
      result.restoredCategories,
      result.restoredCounts,
    );
    final secretLine = result.secretsRestored
        ? '已解密并恢复 ${result.restoredSecretCount} 项敏感凭据'
        : '未更改本机敏感凭据';

    await KazumiDialog.show<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: Icon(
          Icons.check_circle_outline_rounded,
          color: colorScheme.primary,
        ),
        title: const Text('恢复完成'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('恢复方式：$modeLabel'),
            const SizedBox(height: 4),
            Text('恢复内容：$summary'),
            const SizedBox(height: 4),
            Text('敏感凭据：$secretLine'),
            if (result.snapshotId != null) ...[
              const SizedBox(height: 8),
              Text(
                '已在恢复前自动保存本地快照，如效果不符合预期可随时一键回滚。',
                style: Theme.of(dialogContext).textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('完成'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmRollback(BackupSnapshotInfo snapshot) async {
    if (_busy) return;
    final confirmed = await KazumiDialog.show<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.restore_rounded),
        title: const Text('回滚到此快照？'),
        content: Text(
          '将使用 ${_formatTimestamp(snapshot.createdAt)} 保存的本地快照'
          '覆盖恢复全部设置、播放记忆、规则、追番、观看历史及当时的凭据状态。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('一键回滚'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _busy = true;
      _busyMessage = '正在回滚至恢复前状态…';
    });
    try {
      await _controller.rollbackToSnapshot(snapshot.id);
      if (!mounted) return;
      _refreshLiveTheme();
      await _loadSnapshots();
      if (!mounted) return;
      _showToast('已回滚至恢复前状态');
    } on BackupCryptoException catch (e) {
      await _showErrorDialog('回滚失败', e.message);
    } on BackupFormatException catch (e) {
      await _showErrorDialog('回滚失败', e.message);
    } catch (e, stackTrace) {
      KazumiLogger().e(
        'BackupSettingsPage: rollback failed',
        error: e,
        stackTrace: stackTrace,
      );
      await _showErrorDialog('回滚失败', '回滚本地快照时发生错误，请稍后重试。');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyMessage = null;
        });
      }
    }
  }

  Future<void> _confirmDeleteSnapshot(BackupSnapshotInfo snapshot) async {
    if (_busy) return;
    final confirmed = await KazumiDialog.show<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.delete_outline_rounded),
        title: const Text('删除该本地快照？'),
        content: Text(
          '删除 ${_formatTimestamp(snapshot.createdAt)} 的快照后将无法再回滚到该时间点，'
          '当前应用数据不受影响。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await _controller.deleteLocalSnapshot(snapshot.id);
      if (!mounted) return;
      _showToast('已删除快照');
      await _loadSnapshots();
    } catch (e) {
      KazumiLogger().w('BackupSettingsPage: delete snapshot failed', error: e);
      _showToast('删除快照失败');
    }
  }

  void _refreshLiveTheme() {
    ThemeProvider? themeProvider;
    try {
      themeProvider = context.read<ThemeProvider>();
    } catch (_) {
      return;
    }

    final mode = switch (GStorage.getSetting(SettingsKeys.themeMode)) {
      'dark' => ThemeMode.dark,
      'light' => ThemeMode.light,
      _ => ThemeMode.system,
    };
    final useDynamic = GStorage.getSetting(SettingsKeys.useDynamicColor);
    final useSystemFont = GStorage.getSetting(SettingsKeys.useSystemFont);
    final oledEnhance = GStorage.getSetting(SettingsKeys.oledEnhance);
    final rawColor = GStorage.getSetting(SettingsKeys.themeColor);
    Color seedColor = Colors.green;
    if (rawColor != 'default' && rawColor.isNotEmpty) {
      final parsed = int.tryParse(rawColor, radix: 16);
      if (parsed != null) {
        seedColor = Color(parsed);
      }
    }

    themeProvider.setThemeMode(mode, notify: false);
    themeProvider.setDynamic(useDynamic, notify: false);
    themeProvider.setFontFamily(useSystemFont, notify: false);

    final defaultDarkTheme = ThemeData(
      useMaterial3: true,
      fontFamily: themeProvider.currentFontFamily,
      brightness: Brightness.dark,
      colorSchemeSeed: seedColor,
      progressIndicatorTheme: progressIndicatorTheme2024,
      sliderTheme: sliderTheme2024,
      pageTransitionsTheme: pageTransitionsTheme2024,
    );
    final lightTheme = ThemeData(
      useMaterial3: true,
      fontFamily: themeProvider.currentFontFamily,
      brightness: Brightness.light,
      colorSchemeSeed: seedColor,
      progressIndicatorTheme: progressIndicatorTheme2024,
      sliderTheme: sliderTheme2024,
      pageTransitionsTheme: pageTransitionsTheme2024,
    );
    themeProvider.setTheme(
      lightTheme,
      oledEnhance ? oledDarkTheme(defaultDarkTheme) : defaultDarkTheme,
      notify: true,
    );

    if (Platform.isWindows) {
      windowManager
          .setBrightness(
            themeProvider.isEffectiveDark() ? Brightness.dark : Brightness.light,
          )
          .catchError((_) {});
    }
  }

  List<Widget> _buildSnapshotTiles() {
    if (_loadingSnapshots) {
      return const [
        SettingsTile(
          leading: Icons.history_rounded,
          title: Text('正在加载本地快照…'),
          enabled: false,
        ),
      ];
    }

    if (_snapshots.isEmpty) {
      return const [
        SettingsTile(
          leading: Icons.history_toggle_off_rounded,
          title: Text('暂无自动快照'),
          description: Text('每次执行恢复前会自动在此创建可回滚快照'),
          enabled: false,
        ),
      ];
    }

    return [
      for (final snapshot in _snapshots)
        SettingsTile(
          leading: Icons.restore_rounded,
          title: Text(_formatTimestamp(snapshot.createdAt)),
          description: Text(_formatSnapshotDescription(snapshot)),
          enabled: !_busy,
          onPressed: (_) => _confirmRollback(snapshot),
          trailing: IconButton(
            tooltip: '删除快照',
            onPressed: _busy ? null : () => _confirmDeleteSnapshot(snapshot),
            icon: const Icon(Icons.delete_outline_rounded),
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final busyIndicator = const SizedBox(
      width: 18,
      height: 18,
      child: CircularProgressIndicator(strokeWidth: 2),
    );

    return SettingsDetailScaffold(
      title: const Text('备份与恢复'),
      body: SettingsList(
        sections: [
          SettingsSection(
            title: const Text('备份与恢复'),
            bottomInfo: _busyMessage != null ? Text(_busyMessage!) : null,
            tiles: [
              SettingsTile(
                leading: Icons.file_upload_outlined,
                title: const Text('导出配置备份'),
                description: const Text('将设置、播放记忆、规则、追番与观看历史导出为 JSON 文件'),
                enabled: !_busy,
                trailing: _busy
                    ? busyIndicator
                    : const Icon(Icons.chevron_right_rounded),
                onPressed: (_) => _startExportFlow(),
              ),
              SettingsTile(
                leading: Icons.file_download_outlined,
                title: const Text('从备份文件恢复'),
                description: const Text('支持合并或覆盖恢复，恢复前自动创建可回滚快照'),
                enabled: !_busy,
                trailing: _busy
                    ? busyIndicator
                    : const Icon(Icons.chevron_right_rounded),
                onPressed: (_) => _startRestoreFlow(),
              ),
            ],
          ),
          SettingsSection(
            title: const Text('恢复前自动快照（可回滚）'),
            bottomInfo: const Text(
              '每次执行恢复前会自动保存一份本地加密快照（最多保留 5 份），点按任意快照即可一键回滚。',
            ),
            tiles: _buildSnapshotTiles(),
          ),
          const SettingsSection(
            title: Text('导出范围与隐私说明'),
            tiles: [
              SettingsTile(
                leading: Icons.check_circle_outline_rounded,
                title: Text('可导出内容'),
                description: Text(
                  '界面设置、5项特性开关、导航栏顺序、音轨偏好、字幕样式、播放器/弹幕设置、'
                  '快捷键、弹幕屏蔽词、播放记忆、弹幕源记忆、Jellyfin 多地址与账号名、'
                  '规则源列表、追番列表、观看历史与搜索历史',
                ),
              ),
              SettingsTile(
                leading: Icons.shield_outlined,
                title: Text('默认不导出（可选密码加密）'),
                description: Text(
                  'Jellyfin 密码与令牌、Bangumi 令牌、WebDAV 账号与密码默认不导出；'
                  '如开启导出则必须设置备份密码加密保护，绝不以明文写入',
                ),
              ),
              SettingsTile(
                leading: Icons.devices_outlined,
                title: Text('不导出（设备专属 / 大文件）'),
                description: Text(
                  '离线下载视频文件、本地文件路径历史、图片缓存、错误日志、'
                  '设备同步 ID 与屏幕刷新率模式不会包含在备份中',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ExportBackupDialog extends StatefulWidget {
  const _ExportBackupDialog({
    required this.counts,
    required this.secretKeyCount,
  });

  final BackupCategoryCounts counts;
  final int secretKeyCount;

  @override
  State<_ExportBackupDialog> createState() => _ExportBackupDialogState();
}

class _ExportBackupDialogState extends State<_ExportBackupDialog> {
  final Set<BackupCategory> _selected = BackupCategory.values.toSet();
  bool _includeEncryptedSecrets = false;
  bool _obscurePassphrase = true;
  final TextEditingController _passphraseController = TextEditingController();
  final TextEditingController _confirmController = TextEditingController();

  @override
  void dispose() {
    _passphraseController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  String? _validatePassphrase() {
    if (!_includeEncryptedSecrets) {
      return null;
    }
    final pwd = _passphraseController.text;
    final confirm = _confirmController.text;
    if (pwd.isEmpty) {
      return '请输入备份密码（至少 ${BackupSchema.minPassphraseLength} 位）';
    }
    if (pwd.length < BackupSchema.minPassphraseLength) {
      return '备份密码长度至少为 ${BackupSchema.minPassphraseLength} 位';
    }
    if (confirm != pwd) {
      return '两次输入的备份密码不一致';
    }
    return null;
  }

  bool get _canSubmit =>
      _selected.isNotEmpty && _validatePassphrase() == null;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final validationError = _validatePassphrase();

    return AlertDialog(
      title: const Text('导出配置备份'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '选择要导出的分类',
                style: textTheme.labelLarge?.copyWith(
                  color: colorScheme.primary,
                ),
              ),
              const SizedBox(height: 4),
              for (final category in BackupCategory.values)
                CheckboxListTile(
                  value: _selected.contains(category),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(
                    '${category.title}（${widget.counts.countFor(category)} 项）',
                  ),
                  subtitle: Text(
                    category.description,
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  onChanged: (checked) {
                    setState(() {
                      if (checked == true) {
                        _selected.add(category);
                      } else {
                        _selected.remove(category);
                      }
                    });
                  },
                ),
              const Divider(height: 20),
              SwitchListTile(
                value: _includeEncryptedSecrets,
                contentPadding: EdgeInsets.zero,
                title: const Text('包含敏感凭据（加密保护）'),
                subtitle: Text(
                  widget.secretKeyCount > 0
                      ? '当前检测到 ${widget.secretKeyCount} 项已保存凭据'
                      : '当前未检测到已保存的账号密码或令牌',
                  style: textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                onChanged: (value) {
                  setState(() => _includeEncryptedSecrets = value);
                },
              ),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '默认不导出 Jellyfin 密码/令牌、Bangumi 令牌与 WebDAV 凭据；'
                  '开启后必须设置备份密码加密保存，绝不以明文写入。',
                  style: textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              if (_includeEncryptedSecrets) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _passphraseController,
                  obscureText: _obscurePassphrase,
                  decoration: InputDecoration(
                    labelText: '备份密码（至少 ${BackupSchema.minPassphraseLength} 位）',
                    border: const OutlineInputBorder(),
                    isDense: true,
                    suffixIcon: IconButton(
                      tooltip: _obscurePassphrase ? '显示密码' : '隐藏密码',
                      icon: Icon(
                        _obscurePassphrase
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                      ),
                      onPressed: () {
                        setState(() => _obscurePassphrase = !_obscurePassphrase);
                      },
                    ),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _confirmController,
                  obscureText: _obscurePassphrase,
                  decoration: const InputDecoration(
                    labelText: '确认备份密码',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                if (validationError != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    validationError,
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.error,
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _canSubmit
              ? () {
                  Navigator.of(context).pop(
                    BackupExportOptions(
                      categories: Set<BackupCategory>.of(_selected),
                      includeEncryptedSecrets: _includeEncryptedSecrets,
                      passphrase: _includeEncryptedSecrets
                          ? _passphraseController.text
                          : null,
                    ),
                  );
                }
              : null,
          child: const Text('导出'),
        ),
      ],
    );
  }
}

class _RestoreChoice {
  const _RestoreChoice({
    required this.categories,
    required this.mode,
    required this.restoreSecrets,
    this.passphrase,
  });

  final Set<BackupCategory> categories;
  final BackupRestoreMode mode;
  final bool restoreSecrets;
  final String? passphrase;
}

class _RestoreBackupDialog extends StatefulWidget {
  const _RestoreBackupDialog({
    required this.picked,
    this.initialErrorMessage,
  });

  final PickedBackupFile picked;
  final String? initialErrorMessage;

  @override
  State<_RestoreBackupDialog> createState() => _RestoreBackupDialogState();
}

class _RestoreBackupDialogState extends State<_RestoreBackupDialog> {
  late final Set<BackupCategory> _selected;
  BackupRestoreMode _mode = BackupRestoreMode.merge;
  late bool _restoreSecrets;
  bool _obscurePassphrase = true;
  final TextEditingController _passphraseController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _selected = Set<BackupCategory>.of(
      widget.picked.preview.availableCategories,
    );
    _restoreSecrets = widget.picked.preview.containsEncryptedSecrets;
  }

  @override
  void dispose() {
    _passphraseController.dispose();
    super.dispose();
  }

  bool get _canSubmit {
    final hasAnyTarget =
        _selected.isNotEmpty ||
        (_restoreSecrets && widget.picked.preview.containsEncryptedSecrets);
    if (!hasAnyTarget) {
      return false;
    }
    if (_restoreSecrets &&
        widget.picked.preview.containsEncryptedSecrets &&
        _passphraseController.text.isEmpty) {
      return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final preview = widget.picked.preview;
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return AlertDialog(
      title: const Text('从备份文件恢复'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.picked.displayName,
                      style: textTheme.titleSmall,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '备份格式 v${preview.schemaVersion} · 应用 ${preview.appVersion} · '
                      '${_formatBytes(preview.byteLength)}',
                      style: textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    Text(
                      '导出时间：${_formatTimestamp(preview.createdAt.toLocal())}',
                      style: textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Text(
                '选择要恢复的分类',
                style: textTheme.labelLarge?.copyWith(
                  color: colorScheme.primary,
                ),
              ),
              const SizedBox(height: 4),
              for (final category in BackupCategory.values)
                if (preview.availableCategories.contains(category))
                  CheckboxListTile(
                    value: _selected.contains(category),
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(
                      '${category.title}（${preview.counts.countFor(category)} 项）',
                    ),
                    onChanged: (checked) {
                      setState(() {
                        if (checked == true) {
                          _selected.add(category);
                        } else {
                          _selected.remove(category);
                        }
                      });
                    },
                  ),
              const Divider(height: 20),
              Text(
                '恢复策略',
                style: textTheme.labelLarge?.copyWith(
                  color: colorScheme.primary,
                ),
              ),
              const SizedBox(height: 4),
              RadioGroup<BackupRestoreMode>(
                groupValue: _mode,
                onChanged: (value) {
                  if (value != null) {
                    setState(() => _mode = value);
                  }
                },
                child: Column(
                  children: [
                    for (final mode in BackupRestoreMode.values)
                      InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => setState(() => _mode = mode),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Radio<BackupRestoreMode>(
                                value: mode,
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      mode.title,
                                      style: textTheme.bodyMedium?.copyWith(
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                    Text(
                                      mode.description,
                                      style: textTheme.bodySmall?.copyWith(
                                        color: colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (preview.containsEncryptedSecrets) ...[
                const Divider(height: 20),
                SwitchListTile(
                  value: _restoreSecrets,
                  contentPadding: EdgeInsets.zero,
                  title: Text('同时恢复加密的敏感凭据（${preview.secretKeyCount} 项）'),
                  subtitle: Text(
                    '关闭可跳过凭据恢复，仅恢复其余配置并保留本机现有账号凭据',
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  onChanged: (value) {
                    setState(() => _restoreSecrets = value);
                  },
                ),
                if (_restoreSecrets) ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: _passphraseController,
                    obscureText: _obscurePassphrase,
                    decoration: InputDecoration(
                      labelText: '输入备份密码以解密凭据',
                      border: const OutlineInputBorder(),
                      isDense: true,
                      errorText: widget.initialErrorMessage,
                      suffixIcon: IconButton(
                        tooltip: _obscurePassphrase ? '显示密码' : '隐藏密码',
                        icon: Icon(
                          _obscurePassphrase
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                        ),
                        onPressed: () {
                          setState(
                            () => _obscurePassphrase = !_obscurePassphrase,
                          );
                        },
                      ),
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                ],
              ],
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: colorScheme.secondaryContainer.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      size: 18,
                      color: colorScheme.onSecondaryContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '恢复前将自动保存一份本地快照，可随时一键回滚。',
                        style: textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSecondaryContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _canSubmit
              ? () {
                  Navigator.of(context).pop(
                    _RestoreChoice(
                      categories: Set<BackupCategory>.of(_selected),
                      mode: _mode,
                      restoreSecrets:
                          _restoreSecrets && preview.containsEncryptedSecrets,
                      passphrase:
                          _restoreSecrets && preview.containsEncryptedSecrets
                          ? _passphraseController.text
                          : null,
                    ),
                  );
                }
              : null,
          child: const Text('开始恢复'),
        ),
      ],
    );
  }
}

String _formatTimestamp(DateTime dateTime) {
  final local = dateTime.toLocal();
  final y = local.year.toString().padLeft(4, '0');
  final m = local.month.toString().padLeft(2, '0');
  final d = local.day.toString().padLeft(2, '0');
  final hh = local.hour.toString().padLeft(2, '0');
  final mm = local.minute.toString().padLeft(2, '0');
  final ss = local.second.toString().padLeft(2, '0');
  return '$y-$m-$d $hh:$mm:$ss';
}

String _formatBytes(int bytes) {
  if (bytes < 1024) {
    return '$bytes B';
  }
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
}

String _formatCategoryCountsSummary(
  Set<BackupCategory> categories,
  BackupCategoryCounts counts,
) {
  final parts = <String>[
    for (final category in BackupCategory.values)
      if (categories.contains(category))
        '${category.title} ${counts.countFor(category)} 项',
  ];
  return parts.isEmpty ? '无' : parts.join('、');
}

String _formatSnapshotDescription(BackupSnapshotInfo snapshot) {
  final c = snapshot.counts;
  return '${snapshot.reason} · 设置 ${c.settingsTotalCount} / 记忆 '
      '${c.playbackMemoryTotalCount} / 规则 ${c.pluginsCount} / 追番 '
      '${c.collectiblesCount} / 历史 ${c.historiesTotalCount} · '
      '${_formatBytes(snapshot.byteLength)}';
}
