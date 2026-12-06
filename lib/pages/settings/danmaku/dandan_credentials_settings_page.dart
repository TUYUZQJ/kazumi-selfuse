import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/pages/settings/sync/sync_settings_widgets.dart';
import 'package:kazumi/request/apis/danmaku_api.dart';
import 'package:kazumi/request/clients/danmaku_client.dart';
import 'package:kazumi/request/config/api_endpoints.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/utils/dandan_credentials.dart';

typedef DandanCredentialsTester = Future<DandanConnectionTestResult> Function({
  required String appId,
  required String appSecret,
});

class DandanCredentialsSettingsPage extends StatefulWidget {
  const DandanCredentialsSettingsPage({
    super.key,
    this.testConnectionOverride,
  });

  static const String routePath = '/settings/dandan-credentials';

  final DandanCredentialsTester? testConnectionOverride;

  @override
  State<DandanCredentialsSettingsPage> createState() =>
      _DandanCredentialsSettingsPageState();
}

class _DandanCredentialsSettingsPageState
    extends State<DandanCredentialsSettingsPage> {
  final _appIdController = TextEditingController();
  final _appSecretController = TextEditingController();

  bool _hasAppIdText = false;
  bool _secretVisible = false;
  bool _busy = false;
  bool _testing = false;
  String? _feedbackMessage;
  bool _feedbackError = false;
  DandanConnectionTestResult? _testResult;

  @override
  void initState() {
    super.initState();
    final runtime = readRuntimeDandanCredentials();
    _appIdController.text = runtime.appId;
    _appSecretController.text = runtime.appSecret;
    _hasAppIdText = runtime.appId.isNotEmpty;
    _appIdController.addListener(_onAppIdChanged);
  }

  @override
  void dispose() {
    _appIdController.removeListener(_onAppIdChanged);
    _appIdController.dispose();
    _appSecretController.dispose();
    super.dispose();
  }

  void _onAppIdChanged() {
    final hasText = _appIdController.text.isNotEmpty;
    if (hasText != _hasAppIdText && mounted) {
      setState(() => _hasAppIdText = hasText);
    }
  }

  void _clearTransientFeedback() {
    if (!_busy && _feedbackMessage != null) {
      setState(() {
        _feedbackMessage = null;
        _feedbackError = false;
      });
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    final appId = _appIdController.text.trim();
    final appSecret = _appSecretController.text.trim();
    if (appId.isEmpty || appSecret.isEmpty) {
      setState(() {
        _feedbackMessage = '请填写完整的 AppId 与 AppSecret；如需移除请点击「清除」';
        _feedbackError = true;
      });
      return;
    }

    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _busy = true;
      _feedbackMessage = null;
      _feedbackError = false;
    });
    try {
      await saveRuntimeDandanCredentials(
        appId: appId,
        appSecret: appSecret,
      );
      if (!mounted) return;
      if (_appIdController.text != appId) {
        _appIdController.text = appId;
      }
      if (_appSecretController.text != appSecret) {
        _appSecretController.text = appSecret;
      }
      setState(() {
        _feedbackMessage = '凭据已保存，下次加载弹幕立即生效（无需重启）';
        _feedbackError = false;
      });
    } catch (e) {
      final safeError = redactSecretsInText(e.toString(), [appId, appSecret]);
      KazumiLogger().w(
        'Failed to save DanDanPlay credentials (appId=${maskSecretValue(appId)}): $safeError',
      );
      if (!mounted) return;
      setState(() {
        _feedbackMessage = '保存凭据失败，请稍后重试';
        _feedbackError = true;
      });
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _testConnection() async {
    if (_busy) return;
    final appId = _appIdController.text.trim();
    final appSecret = _appSecretController.text.trim();
    if (appId.isEmpty || appSecret.isEmpty) {
      setState(() {
        _testResult = null;
        _feedbackMessage = '请先填写完整的 AppId 与 AppSecret 后再测试连接';
        _feedbackError = true;
      });
      return;
    }

    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _busy = true;
      _testing = true;
      _testResult = null;
      _feedbackMessage = '正在测试连接…';
      _feedbackError = false;
    });
    try {
      final tester = widget.testConnectionOverride ??
          ({required String appId, required String appSecret}) =>
              DanmakuApi.testCredentials(
                appId: appId,
                appSecret: appSecret,
              );
      final result = await tester(appId: appId, appSecret: appSecret);
      if (!mounted) return;
      setState(() {
        _testResult = result;
        _feedbackMessage = null;
        _feedbackError = false;
      });
    } catch (e) {
      final safeError = redactSecretsInText(e.toString(), [appId, appSecret]);
      KazumiLogger().w(
        'DanDanPlay connection test threw unexpectedly (appId=${maskSecretValue(appId)}): $safeError',
      );
      if (!mounted) return;
      setState(() {
        _testResult = DandanConnectionTestResult(
          success: false,
          summary: '连接失败：$safeError',
        );
        _feedbackMessage = null;
        _feedbackError = false;
      });
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _testing = false;
        });
      }
    }
  }

  Future<void> _clear() async {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _busy = true;
      _testResult = null;
      _feedbackMessage = null;
      _feedbackError = false;
    });
    try {
      await clearRuntimeDandanCredentials();
      if (!mounted) return;
      _appIdController.clear();
      _appSecretController.clear();
      final resolved = resolveDandanCredentials();
      setState(() {
        _feedbackMessage =
            resolved.source == DandanCredentialsSource.compileTime
                ? '已清除运行时凭据，当前将使用编译期内置凭据'
                : '已清除弹弹play 凭据';
        _feedbackError = false;
      });
    } catch (e) {
      final safeError = redactSecretsInText(
        e.toString(),
        [_appIdController.text, _appSecretController.text],
      );
      KazumiLogger().w('Failed to clear DanDanPlay credentials: $safeError');
      if (!mounted) return;
      setState(() {
        _feedbackMessage = '清除凭据失败，请稍后重试';
        _feedbackError = true;
      });
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _openDevCenter() async {
    bool opened;
    try {
      opened = await launchUrl(
        Uri.parse(ApiEndpoints.dandanDevCenter),
        mode: LaunchMode.externalApplication,
      );
    } catch (e) {
      KazumiLogger().w('Failed to open DanDanPlay dev center', error: e);
      opened = false;
    }
    if (!opened && mounted) {
      setState(() {
        _feedbackMessage = '无法打开浏览器，请手动访问 ${ApiEndpoints.dandanDevCenter}';
        _feedbackError = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeCredentials = resolveDandanCredentials();
    return PopScope(
      canPop: !_busy,
      child: SettingsDetailScaffold(
        title: const Text('弹幕服务凭据'),
        body: SyncPageBody(
          maxWidth: 680,
          children: [
            const SyncPageIntro(
              icon: Icons.vpn_key_rounded,
              title: '弹弹play 弹幕服务',
              description: '配置用于请求弹弹play 开放平台接口的 AppId 与 AppSecret，保存后无需重启立即生效。',
            ),
            _CredentialsStatusBanner(source: activeCredentials.source),
            TonalCard(
              padding: const EdgeInsets.all(20),
              child: Form(
                onChanged: _clearTransientFeedback,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 20,
                  children: [
                    TextFormField(
                      key: const ValueKey<String>('dandan_app_id_input'),
                      controller: _appIdController,
                      enabled: !_busy,
                      autocorrect: false,
                      enableSuggestions: false,
                      textInputAction: TextInputAction.next,
                      decoration: InputDecoration(
                        labelText: 'AppId',
                        hintText: '在弹弹play 开发者中心申请的 AppId',
                        border: const OutlineInputBorder(),
                        suffixIcon: _hasAppIdText
                            ? IconButton(
                                tooltip: '清空 AppId',
                                onPressed: _busy
                                    ? null
                                    : () {
                                        _appIdController.clear();
                                        _clearTransientFeedback();
                                      },
                                icon: const Icon(Icons.close_rounded),
                              )
                            : null,
                      ),
                    ),
                    TextFormField(
                      key: const ValueKey<String>('dandan_app_secret_input'),
                      controller: _appSecretController,
                      enabled: !_busy,
                      obscureText: !_secretVisible,
                      autocorrect: false,
                      enableSuggestions: false,
                      textInputAction: TextInputAction.done,
                      decoration: InputDecoration(
                        labelText: 'AppSecret',
                        hintText: '在弹弹play 开发者中心申请的 AppSecret',
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          key: const ValueKey<String>(
                            'dandan_secret_visibility_toggle',
                          ),
                          tooltip:
                              _secretVisible ? '隐藏 AppSecret' : '显示 AppSecret',
                          onPressed: () => setState(
                            () => _secretVisible = !_secretVisible,
                          ),
                          icon: Icon(
                            _secretVisible
                                ? Icons.visibility_off_rounded
                                : Icons.visibility_rounded,
                          ),
                        ),
                      ),
                    ),
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        StateActionButton(
                          onPressed: _busy ? null : _save,
                          text: '保存',
                          icon: Icons.save_rounded,
                        ),
                        StateActionButton.tonal(
                          onPressed: _busy ? null : _testConnection,
                          text: '测试连接',
                          icon: Icons.network_check_rounded,
                        ),
                        OutlinedButton.icon(
                          onPressed: _busy ? null : _clear,
                          style: StateActionButton.styleOf(context),
                          icon: const Icon(
                            Icons.delete_outline_rounded,
                            size: 20,
                          ),
                          label: const Text('清除'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (_feedbackMessage != null)
              SyncFeedback(
                message: _feedbackMessage!,
                error: _feedbackError,
                busy: _testing,
              ),
            if (_testResult != null)
              _ConnectionTestResultCard(result: _testResult!),
            _CredentialsFooterCard(
              busy: _busy,
              onOpenDevCenter: _openDevCenter,
            ),
          ],
        ),
      ),
    );
  }
}

class _CredentialsStatusBanner extends StatelessWidget {
  const _CredentialsStatusBanner({required this.source});

  final DandanCredentialsSource source;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (label, icon, background, foreground) = switch (source) {
      DandanCredentialsSource.runtime => (
          '当前生效：运行时配置（已保存在本地）',
          Icons.check_circle_outline_rounded,
          colors.primaryContainer,
          colors.onPrimaryContainer,
        ),
      DandanCredentialsSource.compileTime => (
          '当前生效：编译期内置凭据（--dart-define）',
          Icons.verified_outlined,
          colors.secondaryContainer,
          colors.onSecondaryContainer,
        ),
      DandanCredentialsSource.none => (
          '当前状态：未配置凭据（弹幕功能不可用）',
          Icons.warning_amber_rounded,
          colors.errorContainer,
          colors.onErrorContainer,
        ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: foreground),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: foreground,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ConnectionTestResultCard extends StatelessWidget {
  const _ConnectionTestResultCard({required this.result});

  final DandanConnectionTestResult result;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final background =
        result.success ? colors.primaryContainer : colors.errorContainer;
    final foreground =
        result.success ? colors.onPrimaryContainer : colors.onErrorContainer;
    final serverError = result.serverErrorMessage;
    final hasServerError = serverError != null && serverError.isNotEmpty;
    final detail = result.detail;
    final showDetail =
        detail != null && detail.isNotEmpty && detail != result.summary;
    final showAuthTip =
        !result.success && (result.statusCode == 403 || hasServerError);

    return Semantics(
      liveRegion: true,
      child: Container(
        key: const ValueKey<String>('dandan_connection_test_result'),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  result.success
                      ? Icons.check_circle_outline_rounded
                      : Icons.error_outline_rounded,
                  size: 20,
                  color: foreground,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    result.summary,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: foreground,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            if (!result.success && hasServerError)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: colors.surface.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: SelectableText(
                  'X-Error-Message: $serverError',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSurface,
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            if (!result.success && showDetail)
              SelectableText(
                detail,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: foreground,
                ),
              ),
            if (showAuthTip)
              Text(
                '提示：请核对 AppId / AppSecret 是否有多余空格，或在弹弹play 开发者中心确认应用是否已通过审核。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: foreground.withValues(alpha: 0.9),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _CredentialsFooterCard extends StatelessWidget {
  const _CredentialsFooterCard({
    required this.busy,
    required this.onOpenDevCenter,
  });

  final bool busy;
  final VoidCallback onOpenDevCenter;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return TonalCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          Row(
            children: [
              Icon(
                Icons.info_outline_rounded,
                size: 20,
                color: colors.primary,
              ),
              const SizedBox(width: 8),
              Text(
                '说明与安全提示',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          Text(
            '生效优先级：此处填写的运行时凭据 > 编译期内置凭据 > 空',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          Text(
            '安全说明：凭据仅保存在本地 Hive 数据库，默认不随普通备份明文导出，仅在手动启用加密备份时包含。',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: busy ? null : onOpenDevCenter,
              icon: const Icon(Icons.open_in_new_rounded, size: 18),
              label: const Text('前往弹弹play 开发者中心'),
            ),
          ),
        ],
      ),
    );
  }
}
