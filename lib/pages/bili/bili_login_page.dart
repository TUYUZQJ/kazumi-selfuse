// B 站扫码登录与账号状态页（批次 3A）。
//
// 使用第 2 批 `BiliAuthService` 与 `BiliQrLoginController` 驱动四态机：
// 等待扫码（86101）→ 已扫码待确认（86090）→ 登录成功（0）→ 二维码已过期（86038，可点刷新）。
// 二维码通过本地纯 Dart `BiliQrCodeView` 绘制，绝不向第三方服务泄露 `qrcode_key`，
// 亦不在日志或界面中输出任何 Cookie/Token。

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/widget/network_failure_state.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_formatters.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_qr_code.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:skeletonizer/skeletonizer.dart';

/// B 站扫码登录与已登录账号信息页。
class BiliLoginPage extends StatefulWidget {
  const BiliLoginPage({
    super.key,
    this.authService,
    this.qrController,
    this.pollInterval = const Duration(seconds: 2),
    this.autoStart = true,
    this.onLoginSuccess,
  });

  final BiliAuthService? authService;
  final BiliQrLoginController? qrController;

  /// 扫码状态轮询间隔（默认 2 秒，测试可传入更短间隔驱动四态机）。
  final Duration pollInterval;
  final bool autoStart;
  final ValueChanged<BiliUserInfo?>? onLoginSuccess;

  @override
  State<BiliLoginPage> createState() => _BiliLoginPageState();
}

class _BiliLoginPageState extends State<BiliLoginPage> {
  late final BiliAuthService _authService;
  late final BiliQrLoginController _qrController;
  bool _ownsAuthService = false;
  bool _ownsQrController = false;

  Timer? _pollTimer;
  CancelToken? _activeCancelToken;
  bool _pollInFlight = false;
  bool _refreshingUser = false;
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
    final injectedAuth = widget.authService ?? _tryInject<BiliAuthService>();
    if (injectedAuth != null) {
      _authService = injectedAuth;
    } else {
      _authService = BiliAuthService();
      _ownsAuthService = true;
    }

    if (widget.qrController != null) {
      _qrController = widget.qrController!;
    } else {
      _qrController = BiliQrLoginController(_authService);
      _ownsQrController = true;
    }

    _authService.addListener(_onStateChanged);
    _qrController.addListener(_onStateChanged);

    if (widget.autoStart) {
      if (!_authService.isLoggedIn) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_authService.isLoggedIn) {
            unawaited(_startOrRefreshQr());
          }
        });
      } else if (_authService.currentUser == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _authService.isLoggedIn) {
            unawaited(_refreshUserInfo());
          }
        });
      }
    }
  }

  @override
  void dispose() {
    _stopPolling();
    _cancelActiveRequest('disposed');
    _authService.removeListener(_onStateChanged);
    _qrController.removeListener(_onStateChanged);
    if (_ownsQrController) {
      _qrController.dispose();
    }
    if (_ownsAuthService) {
      _authService.dispose();
    }
    super.dispose();
  }

  void _onStateChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  void _cancelActiveRequest(String reason) {
    final token = _activeCancelToken;
    if (token != null && !token.isCancelled) {
      token.cancel(reason);
    }
    _activeCancelToken = null;
  }

  Future<void> _startOrRefreshQr() async {
    _stopPolling();
    _cancelActiveRequest('refresh_qr');
    _pollInFlight = false;
    final token = CancelToken();
    _activeCancelToken = token;

    final session = await _qrController.startOrRefresh(cancelToken: token);
    if (!mounted || token.isCancelled) return;
    if (session != null && _qrController.shouldContinuePolling) {
      _schedulePolling();
    }
  }

  void _schedulePolling() {
    _stopPolling();
    _pollTimer = Timer.periodic(widget.pollInterval, (_) {
      unawaited(_pollOnce());
    });
  }

  Future<void> _pollOnce() async {
    if (!mounted || _pollInFlight || !_qrController.shouldContinuePolling) {
      if (!_qrController.shouldContinuePolling) {
        _stopPolling();
      }
      return;
    }
    _pollInFlight = true;
    final token = _activeCancelToken ?? CancelToken();
    _activeCancelToken = token;

    try {
      final result = await _qrController.pollOnce(cancelToken: token);
      if (!mounted || token.isCancelled) return;
      if (!_qrController.shouldContinuePolling) {
        _stopPolling();
      }
      if (result.status == BiliQrLoginStatus.confirmed) {
        widget.onLoginSuccess?.call(result.userInfo ?? _authService.currentUser);
      }
    } finally {
      if (identical(_activeCancelToken, token)) {
        _pollInFlight = false;
      }
    }
  }

  Future<void> _refreshUserInfo() async {
    if (_refreshingUser || !_authService.isLoggedIn) return;
    setState(() => _refreshingUser = true);
    try {
      final user = await _authService.fetchNavUserInfo();
      if (!mounted) return;
      if (user == null) {
        await _authService.validateSessionOnStartup();
      }
    } catch (_) {
      if (mounted) {
        KazumiDialog.showToast(context: context, message: '刷新账号信息失败，请稍后重试');
      }
    } finally {
      if (mounted) {
        setState(() => _refreshingUser = false);
      }
    }
  }

  Future<void> _logout() async {
    if (_loggingOut) return;
    setState(() => _loggingOut = true);
    _stopPolling();
    _cancelActiveRequest('logout');
    try {
      await _authService.logout();
      if (!mounted) return;
      if (widget.autoStart) {
        unawaited(_startOrRefreshQr());
      }
    } finally {
      if (mounted) {
        setState(() => _loggingOut = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isLoggedIn = _authService.isLoggedIn;
    final loggedInUser = isLoggedIn
        ? (_authService.currentUser ?? _qrController.loggedInUser)
        : null;

    return Scaffold(
      appBar: SysAppBar(
        needTopOffset: false,
        title: Text(isLoggedIn ? 'B 站账号' : 'B 站扫码登录'),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (isLoggedIn)
                    _buildLoggedInCard(context, loggedInUser)
                  else
                    _buildQrLoginCard(context),
                  const SizedBox(height: 16),
                  _buildCapabilityCard(context, loggedInUser),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLoggedInCard(BuildContext context, BiliUserInfo? user) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final displayName =
        (user?.uname.isNotEmpty ?? false) ? user!.uname : 'B 站已登录账号';
    final isVip = user?.isVip ?? false;
    final vipText = isVip
        ? ((user?.vipLabel.isNotEmpty ?? false) ? user!.vipLabel : '大会员')
        : '普通用户';

    return Card(
      key: const ValueKey<String>('bili_login_profile_card'),
      margin: EdgeInsets.zero,
      elevation: 0,
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: colors.primaryContainer,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.verified_rounded,
                    size: 16,
                    color: colors.onPrimaryContainer,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '登录成功',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.onPrimaryContainer,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            NetworkImgLayer(
              src: user?.face ?? '',
              width: 76,
              height: 76,
              type: 'avatar',
            ),
            const SizedBox(height: 12),
            Text(
              displayName,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 6,
              children: [
                if ((user?.level ?? 0) > 0)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text('LV${user!.level}'),
                  ),
                Chip(
                  key: const ValueKey<String>('bili_login_vip_badge'),
                  visualDensity: VisualDensity.compact,
                  backgroundColor: isVip
                      ? colors.tertiaryContainer
                      : colors.surfaceContainerHighest,
                  label: Text(
                    vipText,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: isVip
                          ? colors.onTertiaryContainer
                          : colors.onSurfaceVariant,
                      fontWeight: isVip ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
            if ((user?.mid ?? 0) > 0) ...[
              const SizedBox(height: 6),
              Text(
                'UID: ${user!.mid}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 20),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 10,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  key: const ValueKey<String>('bili_login_refresh_profile'),
                  onPressed: _refreshingUser ? null : _refreshUserInfo,
                  icon: _refreshingUser
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(_refreshingUser ? '刷新中…' : '刷新账号状态'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey<String>('bili_login_logout_button'),
                  onPressed: _loggingOut ? null : _logout,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: colors.error,
                    side: BorderSide(color: colors.error.withValues(alpha: 0.5)),
                  ),
                  icon: const Icon(Icons.logout_rounded, size: 18),
                  label: Text(_loggingOut ? '退出中…' : '退出登录'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQrLoginCard(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final status = _qrController.status;
    final session = _qrController.session;
    final isBusy = _qrController.isBusy;

    if (!isBusy && status == BiliQrLoginStatus.failed && session == null) {
      final failure = _qrController.lastError != null
          ? biliErrorToNetworkFailure(_qrController.lastError!)
          : NetworkFailure(
              kind: NetworkFailureKind.unknown,
              message: _qrController.statusMessage,
            );
      return Card(
        key: const ValueKey<String>('bili_login_error_card'),
        margin: EdgeInsets.zero,
        elevation: 0,
        color: colors.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.5)),
        ),
        child: NetworkFailureView(
          key: const ValueKey<String>('bili_login_error'),
          failure: failure,
          scope: NetworkFailureScope.bili,
          compact: true,
          onRetry: _startOrRefreshQr,
        ),
      );
    }

    final (statusLabel, statusIcon, badgeBg, badgeFg) = switch (status) {
      BiliQrLoginStatus.waiting => (
          '等待扫码',
          Icons.qr_code_scanner_rounded,
          colors.secondaryContainer,
          colors.onSecondaryContainer,
        ),
      BiliQrLoginStatus.scanned => (
          '已扫码待确认',
          Icons.phone_android_rounded,
          colors.primaryContainer,
          colors.onPrimaryContainer,
        ),
      BiliQrLoginStatus.confirmed => (
          '登录成功',
          Icons.check_circle_rounded,
          colors.primaryContainer,
          colors.onPrimaryContainer,
        ),
      BiliQrLoginStatus.expired => (
          '二维码已过期',
          Icons.timer_off_outlined,
          colors.errorContainer,
          colors.onErrorContainer,
        ),
      BiliQrLoginStatus.failed => (
          '扫码状态异常',
          Icons.error_outline_rounded,
          colors.errorContainer,
          colors.onErrorContainer,
        ),
    };

    return Card(
      key: const ValueKey<String>('bili_login_qr_card'),
      margin: EdgeInsets.zero,
      elevation: 0,
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Container(
              key: const ValueKey<String>('bili_login_status_badge'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: badgeBg,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(statusIcon, size: 16, color: badgeFg),
                  const SizedBox(width: 6),
                  Text(
                    statusLabel,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: badgeFg,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: 224,
              height: 224,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  if (isBusy || session == null)
                    const Skeletonizer.zone(
                      key: ValueKey<String>('bili_login_qr_skeleton'),
                      child: Bone(
                        width: 224,
                        height: 224,
                        uniRadius: 16,
                      ),
                    )
                  else
                    BiliQrCodeView(
                      key: const ValueKey<String>('bili_login_qr_view'),
                      data: session.url,
                      size: 224,
                    ),
                  if (!isBusy &&
                      session != null &&
                      status == BiliQrLoginStatus.scanned)
                    _QrStateOverlay(
                      key: const ValueKey<String>('bili_login_scanned_overlay'),
                      icon: Icons.check_circle_outline_rounded,
                      label: '已扫码\n请在手机端确认',
                      accentColor: colors.primary,
                    ),
                  if (!isBusy &&
                      session != null &&
                      (status == BiliQrLoginStatus.expired ||
                          status == BiliQrLoginStatus.failed))
                    _QrStateOverlay(
                      key: const ValueKey<String>('bili_login_expired_overlay'),
                      icon: Icons.refresh_rounded,
                      label: status == BiliQrLoginStatus.expired
                          ? '二维码已过期\n点击刷新'
                          : '状态查询失败\n点击刷新',
                      accentColor: colors.error,
                      onTap: isBusy ? null : _startOrRefreshQr,
                    ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Text(
              _qrController.statusMessage,
              key: const ValueKey<String>('bili_login_status_message'),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 14),
            FilledButton.tonalIcon(
              key: const ValueKey<String>('bili_login_refresh_qr_button'),
              onPressed: isBusy ? null : _startOrRefreshQr,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: Text(
                status == BiliQrLoginStatus.expired ? '刷新二维码' : '重新生成二维码',
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '凭据仅保存在本机，不会参与跨设备备份或日志输出。',
              textAlign: TextAlign.center,
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCapabilityCard(BuildContext context, BiliUserInfo? user) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isLoggedIn = _authService.isLoggedIn;
    final isVip = isLoggedIn && (user?.isVip ?? false);

    Widget row(String title, String detail, bool unlocked) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          children: [
            Icon(
              unlocked
                  ? Icons.check_circle_rounded
                  : Icons.lock_outline_rounded,
              size: 16,
              color: unlocked ? colors.primary : colors.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Text(
              detail,
              style: theme.textTheme.labelMedium?.copyWith(
                color: unlocked ? colors.primary : colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }

    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.45)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '账号权限说明',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            row('推荐流 / 热门 / 搜索', '免登录可用', true),
            row('1080P 高清视频', isLoggedIn ? '已解锁' : '需要登录', isLoggedIn),
            row('B 站番剧播放', isLoggedIn ? '已解锁（会员番需大会员）' : '需要登录', isLoggedIn),
            row('4K / HDR / 1080P60', isVip ? '已解锁' : '需要大会员', isVip),
          ],
        ),
      ),
    );
  }
}

class _QrStateOverlay extends StatelessWidget {
  const _QrStateOverlay({
    super.key,
    required this.icon,
    required this.label,
    required this.accentColor,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final Color accentColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final child = Container(
      width: 224,
      height: 224,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 40, color: accentColor),
          const SizedBox(height: 8),
          Text(
            label,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleSmall?.copyWith(
              color: Colors.black87,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );

    if (onTap == null) {
      return child;
    }
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: child,
      ),
    );
  }
}
