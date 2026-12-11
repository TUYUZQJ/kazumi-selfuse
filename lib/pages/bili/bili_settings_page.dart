// B 站设置页（设置 → B 站）：账号信息、扫码登录/退出、清晰度上限与权限提示、B 站弹幕与首页直播入口开关。

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/storage/storage.dart';

/// 设置 → B 站 页面。
class BiliSettingsPage extends StatefulWidget {
  const BiliSettingsPage({
    super.key,
    this.authService,
    this.onOpenLogin,
  });

  final BiliAuthService? authService;
  final VoidCallback? onOpenLogin;

  @override
  State<BiliSettingsPage> createState() => _BiliSettingsPageState();
}

class _BiliSettingsPageState extends State<BiliSettingsPage> {
  static const List<(int qn, String label)> _qualityChoices = <(int, String)>[
    (0, '自动（按账号权限最高）'),
    (BiliQualityOption.qn4k, '4K 超清'),
    (BiliQualityOption.qn1080p, '1080P 高清'),
    (BiliQualityOption.qn720p, '720P 高清'),
    (BiliQualityOption.qn480p, '480P 清晰'),
  ];

  late final BiliAuthService _authService;
  bool _ownsAuthService = false;
  late int _maxQuality;
  late bool _useDanmaku;
  late bool _syncProgress;
  late bool _showLiveEntry;
  bool _loggingOut = false;

  static T? _tryInject<T extends Object>() {
    try {
      return inject<T>();
    } catch (_) {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    final injected = widget.authService ?? _tryInject<BiliAuthService>();
    if (injected != null) {
      _authService = injected;
    } else {
      _authService = BiliAuthService();
      _ownsAuthService = true;
    }
    _authService.addListener(_onAuthChanged);
    _maxQuality = GStorage.tryGetSetting(SettingsKeys.biliMaxQuality);
    _useDanmaku = GStorage.tryGetSetting(SettingsKeys.biliUseDanmaku);
    _syncProgress = GStorage.tryGetSetting(SettingsKeys.biliSyncProgress);
    _showLiveEntry = GStorage.tryGetSetting(SettingsKeys.biliShowLiveEntry);
  }

  @override
  void dispose() {
    _authService.removeListener(_onAuthChanged);
    if (_ownsAuthService) {
      _authService.dispose();
    }
    super.dispose();
  }

  void _onAuthChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _openLogin() {
    if (widget.onOpenLogin != null) {
      widget.onOpenLogin!();
      return;
    }
    context.pushNamed('/bili/login');
  }

  Future<void> _logout() async {
    if (_loggingOut) return;
    setState(() => _loggingOut = true);
    try {
      await _authService.logout();
      if (mounted) {
        KazumiDialog.showToast(context: context, message: '已退出 B 站账号，切换为游客态');
      }
    } finally {
      if (mounted) {
        setState(() => _loggingOut = false);
      }
    }
  }

  String _qualitySummaryLabel(int qn) {
    for (final (value, label) in _qualityChoices) {
      if (value == qn) return label;
    }
    return BiliQualityOption.forQn(qn).description;
  }

  Future<void> _pickQuality() async {
    final isLoggedIn = _authService.isLoggedIn;
    final isVip = _authService.isVip;

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final colors = theme.colorScheme;
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
            children: [
              Text(
                'B 站清晰度上限',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                isLoggedIn
                    ? (isVip
                        ? '当前已登录大会员账号，可选择全部清晰度档位。'
                        : '当前已登录普通账号，最高可用 1080P，4K 等档位需要大会员。')
                    : '当前为游客模式，最高可用 480P；登录账号可解锁 1080P。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              for (final (qn, label) in _qualityChoices)
                Builder(
                  builder: (context) {
                    final option = qn == 0 ? null : BiliQualityOption.forQn(qn);
                    final available = option == null ||
                        option.isAvailableFor(
                          isLoggedIn: isLoggedIn,
                          isVip: isVip,
                        );
                    final reqLabel = option?.requirementLabel;
                    final selected = _maxQuality == qn;

                    return ListTile(
                      key: ValueKey<String>('bili_quality_option_$qn'),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      selected: selected,
                      leading: Icon(
                        selected
                            ? Icons.radio_button_checked_rounded
                            : (available
                                ? Icons.radio_button_unchecked_rounded
                                : Icons.lock_outline_rounded),
                        color: available
                            ? (selected
                                ? colors.primary
                                : colors.onSurfaceVariant)
                            : colors.outline,
                      ),
                      title: Text(
                        label,
                        style: TextStyle(
                          color: available
                              ? colors.onSurface
                              : colors.onSurfaceVariant,
                        ),
                      ),
                      trailing: reqLabel == null
                          ? null
                          : Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: available
                                    ? colors.secondaryContainer
                                    : colors.surfaceContainerHighest,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                reqLabel,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: available
                                      ? colors.onSecondaryContainer
                                      : colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                      onTap: () async {
                        if (!available) {
                          final reason = option.unavailableReason(
                                isLoggedIn: isLoggedIn,
                                isVip: isVip,
                              ) ??
                              '当前账号暂不支持该清晰度';
                          KazumiDialog.showToast(
                            context: sheetContext,
                            message: reason,
                          );
                          return;
                        }
                        if (GStorage.isSettingReady) {
                          await GStorage.putSetting(
                            SettingsKeys.biliMaxQuality,
                            qn,
                          );
                        }
                        if (mounted) {
                          setState(() => _maxQuality = qn);
                        }
                        if (sheetContext.mounted) {
                          Navigator.of(sheetContext).pop();
                        }
                      },
                    );
                  },
                ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _setUseDanmaku(bool value) async {
    setState(() => _useDanmaku = value);
    if (GStorage.isSettingReady) {
      await GStorage.putSetting(SettingsKeys.biliUseDanmaku, value);
    }
  }

  Future<void> _setSyncProgress(bool value) async {
    setState(() => _syncProgress = value);
    if (GStorage.isSettingReady) {
      await GStorage.putSetting(SettingsKeys.biliSyncProgress, value);
    }
  }

  Future<void> _setShowLiveEntry(bool value) async {
    setState(() => _showLiveEntry = value);
    if (GStorage.isSettingReady) {
      await GStorage.putSetting(SettingsKeys.biliShowLiveEntry, value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isLoggedIn = _authService.isLoggedIn;
    final user = _authService.currentUser;
    final isVip = user?.isVip ?? false;

    return SettingsDetailScaffold(
      title: const Text('B 站'),
      body: SettingsList(
        sections: [
          SettingsSection(
            title: const Text('账号'),
            tiles: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    if (isLoggedIn)
                      NetworkImgLayer(
                        src: user?.face ?? '',
                        width: 48,
                        height: 48,
                        type: 'avatar',
                      )
                    else
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: colors.surfaceContainerHighest,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.person_outline_rounded,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  isLoggedIn
                                      ? ((user?.uname.isNotEmpty ?? false)
                                          ? user!.uname
                                          : 'B 站已登录账号')
                                      : '未登录',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              if (isLoggedIn && isVip) ...[
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: colors.tertiaryContainer,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    (user?.vipLabel.isNotEmpty ?? false)
                                        ? user!.vipLabel
                                        : '大会员',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: colors.onTertiaryContainer,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            isLoggedIn
                                ? '已登录（凭据仅存本机，不进跨设备备份）'
                                : '游客模式：可搜索与刷推荐，最高 480P',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              SettingsTile(
                key: const ValueKey<String>('bili_settings_login_tile'),
                leading: Icons.qr_code_scanner_rounded,
                title: Text(isLoggedIn ? '账号详情 / 重新扫码' : '扫码登录'),
                description: Text(
                  isLoggedIn
                      ? '查看当前 B 站账号状态与会员权益'
                      : '使用哔哩哔哩 App 扫码登录，解锁 1080P 与番剧',
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onPressed: (_) => _openLogin(),
              ),
              if (isLoggedIn)
                SettingsTile(
                  key: const ValueKey<String>('bili_settings_logout_tile'),
                  leading: Icons.logout_rounded,
                  title: const Text('退出登录'),
                  description: const Text('清除本机 B 站登录 Cookie 并退回游客态'),
                  enabled: !_loggingOut,
                  onPressed: (_) => _logout(),
                ),
            ],
          ),
          SettingsSection(
            title: const Text('播放与展示'),
            tiles: [
              SettingsTile(
                key: const ValueKey<String>('bili_settings_quality_tile'),
                leading: Icons.high_quality_rounded,
                title: const Text('清晰度上限'),
                description: Text(
                  '当前：${_qualitySummaryLabel(_maxQuality)}',
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onPressed: (_) => _pickQuality(),
              ),
              SettingsTile.switchTile(
                key: const ValueKey<String>('bili_settings_danmaku_switch'),
                leading: Icons.subtitles_outlined,
                title: const Text('使用 B 站弹幕'),
                description: const Text('播放 B 站视频时优先加载 B 站 XML 弹幕并接入现有渲染层'),
                initialValue: _useDanmaku,
                onToggle: (value) => _setUseDanmaku(value ?? !_useDanmaku),
              ),
              SettingsTile.switchTile(
                key: const ValueKey<String>(
                  'bili_settings_sync_progress_switch',
                ),
                leading: Icons.history_rounded,
                title: const Text('同步观看进度到账号'),
                description: const Text('播放 B 站视频与番剧时自动将观看进度回写到当前登录账号'),
                initialValue: _syncProgress,
                onToggle: (value) => _setSyncProgress(value ?? !_syncProgress),
              ),
              SettingsTile.switchTile(
                key: const ValueKey<String>('bili_settings_live_switch'),
                leading: Icons.live_tv_rounded,
                title: const Text('在首页显示直播入口'),
                description: const Text('关闭后 B 站首页仅保留「推荐」与「热门」分区'),
                initialValue: _showLiveEntry,
                onToggle: (value) => _setShowLiveEntry(value ?? !_showLiveEntry),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
