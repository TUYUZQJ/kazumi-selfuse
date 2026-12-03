// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/modules/neosekai/neosekai_models.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/neosekai/neosekai_client.dart';
import 'package:kazumi/services/neosekai/neosekai_service.dart';

/// Settings page for configuring the NeoSekai public content source.
class NeoSekaiSettingsPage extends StatefulWidget {
  const NeoSekaiSettingsPage({
    super.key,
    required this.service,
  });

  final NeoSekaiService service;

  @override
  State<NeoSekaiSettingsPage> createState() => _NeoSekaiSettingsPageState();
}

class _NeoSekaiSettingsPageState extends State<NeoSekaiSettingsPage> {
  final _formKey = GlobalKey<FormState>();
  final _baseUrlFocusNode = FocusNode();
  late final TextEditingController _baseUrlController;

  late String _lastSyncedBaseUrl;
  bool _saving = false;
  bool _testing = false;
  bool _resetting = false;
  NeoSekaiConnectionTestResult? _testResult;
  String? _testedBaseUrl;

  bool get _busy => _saving || _testing || _resetting;

  @override
  void initState() {
    super.initState();
    _lastSyncedBaseUrl = widget.service.baseUrl;
    _baseUrlController = TextEditingController(text: _lastSyncedBaseUrl);
    widget.service.addListener(_handleServiceChanged);
  }

  @override
  void didUpdateWidget(covariant NeoSekaiSettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      oldWidget.service.removeListener(_handleServiceChanged);
      widget.service.addListener(_handleServiceChanged);
      _syncBaseUrlFromService(force: true, notifyState: false);
    }
  }

  @override
  void dispose() {
    widget.service.removeListener(_handleServiceChanged);
    _baseUrlFocusNode.dispose();
    _baseUrlController.dispose();
    super.dispose();
  }

  void _handleServiceChanged() {
    if (!mounted) {
      return;
    }
    _syncBaseUrlFromService();
  }

  void _syncBaseUrlFromService({
    bool force = false,
    bool notifyState = true,
  }) {
    final currentBaseUrl = widget.service.baseUrl;
    final previousSynced = _lastSyncedBaseUrl;
    if (!force && currentBaseUrl == previousSynced) {
      return;
    }
    _lastSyncedBaseUrl = currentBaseUrl;

    final editorText = _baseUrlController.text.trim();
    final editorMatchesPrevious = editorText == previousSynced ||
        normalizeNeoSekaiBaseUrl(editorText) == previousSynced;

    if (force || !_baseUrlFocusNode.hasFocus || editorMatchesPrevious) {
      if (_baseUrlController.text != currentBaseUrl) {
        _baseUrlController.value = TextEditingValue(
          text: currentBaseUrl,
          selection: TextSelection.collapsed(offset: currentBaseUrl.length),
        );
      }
      if (_testResult != null && _testedBaseUrl != currentBaseUrl) {
        if (notifyState) {
          setState(() {
            _testResult = null;
            _testedBaseUrl = null;
          });
        } else {
          _testResult = null;
          _testedBaseUrl = null;
        }
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _formKey.currentState?.validate();
        }
      });
    }
  }

  void _showToast(String message) {
    if (!mounted) {
      return;
    }
    KazumiDialog.showToast(context: context, message: message);
  }

  String? _validateBaseUrl(String? rawValue) {
    final raw = rawValue ?? '';
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return '请输入 NeoSekai 接口地址';
    }
    if (trimmed.contains(RegExp(r'\s'))) {
      return '接口地址不能包含空格或换行符';
    }

    final uri = Uri.tryParse(trimmed);
    if (uri == null) {
      return '接口地址格式无效，请检查后重试';
    }
    if (!uri.hasScheme || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return '接口地址必须以 http:// 或 https:// 开头';
    }
    if (!uri.hasAuthority || uri.host.trim().isEmpty) {
      return '接口地址缺少有效的主机名或域名';
    }
    if (uri.hasQuery) {
      return '接口地址不能包含查询参数（?）';
    }
    if (uri.hasFragment) {
      return '接口地址不能包含片段标识（#）';
    }
    if (normalizeNeoSekaiBaseUrl(trimmed) == null) {
      return '接口地址格式无效，请输入完整的 http:// 或 https:// 地址';
    }
    return null;
  }

  void _handleBaseUrlTextChanged(String value) {
    final normalized = normalizeNeoSekaiBaseUrl(value);
    final shouldClearResult =
        _testResult != null && normalized != _testedBaseUrl;
    setState(() {
      if (shouldClearResult) {
        _testResult = null;
        _testedBaseUrl = null;
      }
    });
  }

  void _clearBaseUrlInput() {
    if (_busy) {
      return;
    }
    _baseUrlController.clear();
    _handleBaseUrlTextChanged('');
  }

  Future<void> _toggleEnabled(bool value) async {
    try {
      await widget.service.setEnabled(value);
    } catch (e, stackTrace) {
      KazumiLogger().w(
        'NeoSekaiSettingsPage: failed to toggle enabled state',
        error: e,
        stackTrace: stackTrace,
      );
      if (mounted) {
        _showToast('更新启用状态失败：$e');
      }
    }
  }

  void _openLibrary() {
    if (!widget.service.enabled) {
      return;
    }
    context.pushNamed('/neosekai/');
  }

  Future<void> _saveBaseUrl() async {
    if (_busy) {
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }

    final normalized = normalizeNeoSekaiBaseUrl(_baseUrlController.text);
    if (normalized == null) {
      return;
    }

    setState(() => _saving = true);
    try {
      await widget.service.setBaseUrl(normalized);
      if (!mounted) {
        return;
      }
      _lastSyncedBaseUrl = normalized;
      if (_baseUrlController.text != normalized) {
        _baseUrlController.value = TextEditingValue(
          text: normalized,
          selection: TextSelection.collapsed(offset: normalized.length),
        );
      }
      if (_testedBaseUrl != null && _testedBaseUrl != normalized) {
        _testResult = null;
        _testedBaseUrl = null;
      }
      _showToast('已保存 NeoSekai 接口地址');
    } catch (e, stackTrace) {
      KazumiLogger().w(
        'NeoSekaiSettingsPage: failed to save base URL',
        error: e,
        stackTrace: stackTrace,
      );
      if (mounted) {
        _showToast('保存接口地址失败：$e');
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  Future<void> _testConnection() async {
    if (_busy) {
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }

    final normalized = normalizeNeoSekaiBaseUrl(_baseUrlController.text);
    if (normalized == null) {
      return;
    }

    setState(() {
      _testing = true;
      _testResult = null;
      _testedBaseUrl = normalized;
    });

    try {
      final result = await widget.service.testConnection(
        overrideBaseUrl: normalized,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _testResult = result;
        _testedBaseUrl = normalized;
      });
    } catch (e, stackTrace) {
      KazumiLogger().w(
        'NeoSekaiSettingsPage: connection test failed unexpectedly',
        error: e,
        stackTrace: stackTrace,
      );
      if (mounted) {
        setState(() {
          _testResult = NeoSekaiConnectionTestResult(
            success: false,
            latencyMs: 0,
            message: '连接测试失败：$e',
          );
          _testedBaseUrl = normalized;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _testing = false);
      }
    }
  }

  Future<void> _resetBaseUrl() async {
    if (_busy) {
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();

    setState(() => _resetting = true);
    try {
      await widget.service.resetBaseUrl();
      if (!mounted) {
        return;
      }
      _lastSyncedBaseUrl = kNeoSekaiDefaultBaseUrl;
      _baseUrlController.value = const TextEditingValue(
        text: kNeoSekaiDefaultBaseUrl,
        selection: TextSelection.collapsed(
          offset: kNeoSekaiDefaultBaseUrl.length,
        ),
      );
      _formKey.currentState?.validate();
      if (_testedBaseUrl != kNeoSekaiDefaultBaseUrl) {
        _testResult = null;
        _testedBaseUrl = null;
      }
      _showToast('已恢复默认接口地址');
    } catch (e, stackTrace) {
      KazumiLogger().w(
        'NeoSekaiSettingsPage: failed to reset base URL',
        error: e,
        stackTrace: stackTrace,
      );
      if (mounted) {
        _showToast('恢复默认地址失败：$e');
      }
    } finally {
      if (mounted) {
        setState(() => _resetting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return SettingsDetailScaffold(
      title: const Text('NeoSekai 源'),
      body: ListenableBuilder(
        listenable: widget.service,
        builder: (context, _) {
          final enabled = widget.service.enabled;
          final savedBaseUrl = widget.service.baseUrl;
          final normalizedInput =
              normalizeNeoSekaiBaseUrl(_baseUrlController.text);
          final hasUnsavedChanges = normalizedInput != savedBaseUrl;

          return SettingsList(
            sections: [
              SettingsSection(
                title: const Text('状态与入口'),
                tiles: [
                  SettingsTile.switchTile(
                    leading: Icons.auto_awesome_rounded,
                    title: const Text('启用 NeoSekai 内容源'),
                    description: const Text(
                      '开启后可在媒体库与全局搜索中浏览漫画、小说与音声（公开 REST 接口，无需登录）',
                    ),
                    initialValue: enabled,
                    onToggle: (value) => _toggleEnabled(value ?? !enabled),
                  ),
                  SettingsTile(
                    leading: Icons.library_books_rounded,
                    title: const Text('打开 NeoSekai 书库'),
                    description: Text(
                      enabled
                          ? '立即浏览 NeoSekai 漫画、小说与音声作品库'
                          : '请先开启上方开关后再打开书库',
                    ),
                    enabled: enabled,
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onPressed: enabled ? (_) => _openLibrary() : null,
                  ),
                ],
              ),
              SettingsSection(
                title: const Text('接口地址（Base URL）'),
                tiles: [
                  Form(
                    key: _formKey,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 14,
                        children: [
                          TextFormField(
                            controller: _baseUrlController,
                            focusNode: _baseUrlFocusNode,
                            enabled: !_busy,
                            keyboardType: TextInputType.url,
                            textInputAction: TextInputAction.done,
                            autocorrect: false,
                            enableSuggestions: false,
                            autovalidateMode:
                                AutovalidateMode.onUserInteraction,
                            validator: _validateBaseUrl,
                            onChanged: _handleBaseUrlTextChanged,
                            onFieldSubmitted: (_) => _saveBaseUrl(),
                            decoration: InputDecoration(
                              labelText: 'API 接口地址',
                              hintText: kNeoSekaiDefaultBaseUrl,
                              helperText: '默认地址：$kNeoSekaiDefaultBaseUrl',
                              helperMaxLines: 2,
                              errorMaxLines: 3,
                              prefixIcon: const Icon(Icons.link_rounded),
                              border: const OutlineInputBorder(),
                              suffixIcon:
                                  _baseUrlController.text.isNotEmpty && !_busy
                                      ? IconButton(
                                          tooltip: '清空输入',
                                          onPressed: _clearBaseUrlInput,
                                          icon: const Icon(Icons.clear_rounded),
                                        )
                                      : null,
                            ),
                          ),
                          if (hasUnsavedChanges)
                            Row(
                              children: [
                                Icon(
                                  Icons.edit_note_rounded,
                                  size: 16,
                                  color: colors.primary,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    '接口地址已修改，点击「保存地址」后生效',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: colors.primary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          Wrap(
                            spacing: 10,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              FilledButton.icon(
                                onPressed: _busy ? null : _saveBaseUrl,
                                icon: _saving
                                    ? const _ButtonSpinner()
                                    : const Icon(Icons.save_rounded, size: 18),
                                label: Text(_saving ? '保存中…' : '保存地址'),
                              ),
                              FilledButton.tonalIcon(
                                onPressed: _busy ? null : _testConnection,
                                icon: _testing
                                    ? const _ButtonSpinner()
                                    : const Icon(
                                        Icons.wifi_tethering_rounded,
                                        size: 18,
                                      ),
                                label: Text(_testing ? '测试中…' : '测试连接'),
                              ),
                              OutlinedButton.icon(
                                onPressed: _busy ? null : _resetBaseUrl,
                                icon: _resetting
                                    ? const _ButtonSpinner()
                                    : const Icon(
                                        Icons.restore_rounded,
                                        size: 18,
                                      ),
                                label: Text(_resetting ? '恢复中…' : '恢复默认'),
                              ),
                            ],
                          ),
                          if (_testing || _testResult != null)
                            _ConnectionTestStatusCard(
                              testing: _testing,
                              result: _testResult,
                              isUnsavedEndpoint: _testedBaseUrl != null &&
                                  _testedBaseUrl != savedBaseUrl,
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SettingsSection(
                title: Text('源特性说明'),
                tiles: [
                  Padding(
                    padding: EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 10,
                      children: [
                        _FeatureInfoItem(
                          icon: Icons.lock_open_rounded,
                          text:
                              '无需登录、无需 Token（公开 REST 接口，请求头仅附带 User-Agent: $kNeoSekaiUserAgent）。',
                        ),
                        _FeatureInfoItem(
                          icon: Icons.speed_rounded,
                          text: '内置 ≤ 5 req/s 限流与最多 2 次指数退避重试，避免触发服务端频率限制。',
                        ),
                        _FeatureInfoItem(
                          icon: Icons.autorenew_rounded,
                          text: '媒体签名链接不持久缓存，失效时自动回退镜像并重新拉取。',
                        ),
                        _FeatureInfoItem(
                          icon: Icons.shield_outlined,
                          text: '若遇 HTTP 403，多为机房 IP 被 Cloudflare 拦截，建议切换家宽或移动网络。',
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

class _ButtonSpinner extends StatelessWidget {
  const _ButtonSpinner();

  @override
  Widget build(BuildContext context) {
    final color = IconTheme.of(context).color;
    return SizedBox(
      width: 16,
      height: 16,
      child: CircularProgressIndicator(
        strokeWidth: 2,
        color: color,
      ),
    );
  }
}

class _ConnectionTestStatusCard extends StatelessWidget {
  const _ConnectionTestStatusCard({
    required this.testing,
    required this.result,
    required this.isUnsavedEndpoint,
  });

  final bool testing;
  final NeoSekaiConnectionTestResult? result;
  final bool isUnsavedEndpoint;

  String _formatSuccessSummary(NeoSekaiConnectionTestResult value) {
    final parts = <String>['可连接', '${value.latencyMs} ms'];
    final tagCount = value.tagCount;
    final languageCount = value.languageCount;
    if (tagCount != null && languageCount != null) {
      parts.add('$tagCount 个标签 / $languageCount 种语言');
    } else if (tagCount != null) {
      parts.add('$tagCount 个标签');
    } else if (languageCount != null) {
      parts.add('$languageCount 种语言');
    }
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    if (testing) {
      return Semantics(
        liveRegion: true,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: colors.secondaryContainer.withValues(alpha: 0.7),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: colors.onSecondaryContainer,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '正在测试连接（GET /works/facets）…',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSecondaryContainer,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final testResult = result;
    if (testResult == null) {
      return const SizedBox.shrink();
    }

    if (testResult.success) {
      final successColor =
          isDark ? const Color(0xFF81C995) : const Color(0xFF137333);
      return Semantics(
        liveRegion: true,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: successColor.withValues(alpha: isDark ? 0.16 : 0.10),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: successColor.withValues(alpha: 0.35),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  Icons.check_circle_rounded,
                  size: 20,
                  color: successColor,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    Text(
                      _formatSuccessSummary(testResult),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: successColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (isUnsavedEndpoint)
                      Text(
                        '该测试地址尚未保存，请点击「保存地址」以应用更改。',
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
      );
    }

    final failureTitle = testResult.latencyMs > 0
        ? '连接失败 · ${testResult.latencyMs} ms'
        : '连接失败';
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: colors.errorContainer,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: colors.error.withValues(alpha: 0.35),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(
                Icons.error_outline_rounded,
                size: 20,
                color: colors.onErrorContainer,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 4,
                children: [
                  Text(
                    failureTitle,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onErrorContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    testResult.message,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onErrorContainer,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FeatureInfoItem extends StatelessWidget {
  const _FeatureInfoItem({
    required this.icon,
    required this.text,
  });

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(
            icon,
            size: 16,
            color: colors.primary,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
              height: 1.4,
            ),
          ),
        ),
      ],
    );
  }
}
