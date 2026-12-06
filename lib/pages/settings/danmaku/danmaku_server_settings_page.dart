import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/request/apis/danmaku_api.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/request/core/dio_logger_interceptor.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/storage/settings_keys.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/dandan_credentials.dart';
import 'package:kazumi/utils/danmaku_server.dart';
import 'package:kazumi/utils/http_headers.dart';

/// 弹幕服务设置：官方弹弹play 或自建 danmu_api 等兼容服务。
class DanmakuServerSettingsPage extends StatefulWidget {
  const DanmakuServerSettingsPage({super.key});

  static const String routePath = '/settings/danmaku-server';

  @override
  State<DanmakuServerSettingsPage> createState() =>
      _DanmakuServerSettingsPageState();
}

class _DanmakuServerSettingsPageState extends State<DanmakuServerSettingsPage> {
  final _serverController = TextEditingController();
  final _tokenController = TextEditingController();
  CancelToken? _testCancelToken;

  bool _busy = false;
  String? _feedback;
  bool _feedbackError = false;

  @override
  void initState() {
    super.initState();
    _serverController.text =
        GStorage.tryGetSetting(SettingsKeys.danmakuApiServer);
    _tokenController.text =
        GStorage.tryGetSetting(SettingsKeys.danmakuApiToken);
    ServiceHostRegistry.instance.addListener(_onSharedHostsOrInputChanged);
    _serverController.addListener(_onSharedHostsOrInputChanged);
  }

  void _onSharedHostsOrInputChanged() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void dispose() {
    final activeToken = _testCancelToken;
    _testCancelToken = null;
    if (activeToken != null && !activeToken.isCancelled) {
      activeToken.cancel('page_disposed');
    }
    ServiceHostRegistry.instance.removeListener(_onSharedHostsOrInputChanged);
    _serverController.removeListener(_onSharedHostsOrInputChanged);
    _serverController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _feedback = null;
    });
    try {
      final servers = parseDanmakuServerList(_serverController.text);
      await GStorage.putSetting(
        SettingsKeys.danmakuApiServer,
        servers.join('\n'),
      );
      await GStorage.putSetting(
        SettingsKeys.danmakuApiToken,
        _tokenController.text.trim(),
      );
      await GStorage.flushSettings();
      DanmakuApi.invalidateProbeCache();
      if (!mounted) return;
      setState(() {
        _feedback = '已保存';
        _feedbackError = false;
      });
    } catch (e) {
      if (!mounted) return;
      final safeErr = redactSecretsInText(e.toString(), [_tokenController.text]);
      setState(() {
        _feedback = '保存失败：$safeErr';
        _feedbackError = true;
      });
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _clear() async {
    setState(() {
      _busy = true;
      _feedback = null;
    });
    try {
      await GStorage.putSetting(SettingsKeys.danmakuApiServer, '');
      await GStorage.putSetting(SettingsKeys.danmakuApiToken, '');
      await GStorage.flushSettings();
      DanmakuApi.invalidateProbeCache();
      if (!mounted) return;
      _serverController.clear();
      _tokenController.clear();
      setState(() {
        _feedback = '已恢复为官方弹弹play 服务';
        _feedbackError = false;
      });
    } catch (e) {
      if (!mounted) return;
      final safeErr = redactSecretsInText(e.toString(), [_tokenController.text]);
      setState(() {
        _feedback = '恢复官方失败：$safeErr';
        _feedbackError = true;
      });
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  /// 逐个有效候选地址测一遍（含共享服务主机派生出的自建候选），把每个地址的结果单独展示 ——
  /// 单一结果无法判断"是局域网地址不通"还是"Tailscale 地址不通"。
  Future<void> _test() async {
    setState(() {
      _busy = true;
      _feedback = '正在测试…';
      _feedbackError = false;
    });
    final customUrls = parseDanmakuServerList(_serverController.text);
    final userIncludedOfficial = customUrls.any(isOfficialDanmakuServer);
    final allCandidates = resolveDanmakuCandidatesFromCustom(customUrls);
    final candidates = customUrls.isEmpty || userIncludedOfficial
        ? allCandidates
        : allCandidates
            .where((url) => !isOfficialDanmakuServer(url))
            .toList(growable: false);
    final customSet = customUrls.toSet();
    final token = _tokenController.text.trim();
    final lines = <String>[];
    var anyOk = false;
    String? firstWorkingCustomBase;

    final prevCancel = _testCancelToken;
    if (prevCancel != null && !prevCancel.isCancelled) {
      prevCancel.cancel('superseded');
    }
    final cancelToken = CancelToken();
    _testCancelToken = cancelToken;

    try {
      for (final base in candidates) {
        if (cancelToken.isCancelled || !mounted) {
          return;
        }
        final official = isOfficialDanmakuServer(base);
        final isDerivedHost = !official && !customSet.contains(base);
        final sourceTag = isDerivedHost ? ' [共享主机]' : '';

        final safeBase = redactSecretsInText(
          DioLoggerInterceptor.redactUri(Uri.tryParse(base) ?? Uri(path: base)),
          <String>[token],
        );
        String appId = '';
        String appSecret = '';
        if (official) {
          final creds = resolveDandanCredentials();
          if (!creds.isConfigured) {
            lines.add('❌ $safeBase  未配置弹弹play凭据（请前往「弹幕服务凭据」配置）');
            continue;
          }
          appId = creds.appId;
          appSecret = creds.appSecret;
        }

        final secretsToRedact = <String>[token, appId, appSecret];
        final url = '$base/api/v2/search/episodes';
        // 自建 token 一律走 HTTP Header（Authorization / X-Token），不拼进 URL query。
        const queryParams = <String, dynamic>{'anime': '进击的巨人', 'v2': 'true'};
        final sw = Stopwatch()..start();
        try {
          final response = await DioFactory.apiDio.get<dynamic>(
            url,
            queryParameters: queryParams,
            cancelToken: cancelToken,
            options: Options(
              headers: buildDanmakuRequestHeaders(
                base: base,
                appId: appId,
                appSecret: appSecret,
                path: '/api/v2/search/episodes',
                token: official ? '' : token,
                userAgent: getRandomUA(),
              ),
              // 单地址 6 秒：多个地址时总体等待不会太久
              receiveTimeout: const Duration(seconds: 6),
              connectTimeout: const Duration(seconds: 6),
            ),
          );
          sw.stop();
          final data = response.data;
          if (data is Map && data['success'] == false) {
            final rawErr = (data['errorMessage'] ?? '服务端返回失败').toString();
            final safeErr = redactSecretsInText(rawErr, secretsToRedact);
            lines.add('❌ $safeBase$sourceTag  ${sw.elapsedMilliseconds}ms  $safeErr');
            continue;
          }
          final animes = (data is Map && data['animes'] is List)
              ? (data['animes'] as List)
              : const <dynamic>[];
          anyOk = true;
          // 记录首个可用的自定义地址，避免被后续可用地址覆盖，也不把派生候选写回输入框
          if (firstWorkingCustomBase == null && customSet.contains(base)) {
            firstWorkingCustomBase = base;
          }
          lines.add(animes.isEmpty
              ? '✅ $safeBase$sourceTag  ${sw.elapsedMilliseconds}ms（服务可达，但没返回番剧，可能没启用采集源）'
              : '✅ $safeBase$sourceTag  ${sw.elapsedMilliseconds}ms（${animes.length} 部番剧）');
        } on DioException catch (e) {
          sw.stop();
          final code = e.response?.statusCode;
          final safeInnerError = redactSecretsInText(
            '${e.error ?? ''}',
            secretsToRedact,
          );
          final reasons = switch (e.type) {
            DioExceptionType.connectionTimeout => '连接超时（手机到该地址不通）',
            DioExceptionType.connectionError => '连不上（不在同一网络 / 端口没开 / 被 VPN 排除）',
            DioExceptionType.receiveTimeout || DioExceptionType.sendTimeout =>
              '响应超时（连上了但服务太慢）',
            DioExceptionType.badResponse => code == 401
                ? 'HTTP 401（需要 token）'
                : code == 404
                    ? 'HTTP 404（地址路径不对）'
                    : 'HTTP $code',
            DioExceptionType.badCertificate => '证书错误（自建服务请用 http）',
            DioExceptionType.cancel => '已取消',
            DioExceptionType.unknown =>
              '请求失败 $safeInnerError（常见原因：该地址被 VPN 的分应用代理排除，或 DNS 解析失败）',
            DioExceptionType.transformTimeout => '解析超时',
          };
          lines.add('❌ $safeBase$sourceTag  ${sw.elapsedMilliseconds}ms  $reasons');
        } catch (e) {
          sw.stop();
          final safeError = redactSecretsInText(e.toString(), secretsToRedact);
          lines.add('❌ $safeBase$sourceTag  ${sw.elapsedMilliseconds}ms  $safeError');
        }
      }

      if (!mounted || cancelToken.isCancelled) return;
      setState(() {
        _feedbackError = !anyOk;
        _feedback = lines.join('\n');
      });
      if (anyOk) {
        // 有可用的地址就自动保存，不需要用户再点一次；
        // 仅置顶首个可用的自定义地址，避免把共享主机派生候选污染写回输入框。
        if (customUrls.isNotEmpty) {
          final saved = List<String>.of(customUrls);
          if (firstWorkingCustomBase != null) {
            saved.remove(firstWorkingCustomBase);
            saved.insert(0, firstWorkingCustomBase);
          }
          _serverController.text = saved.join('\n');
        }
        await _save();
        if (!mounted || cancelToken.isCancelled) return;
        final saveNote = firstWorkingCustomBase != null
            ? '已自动保存（首个可用自定义地址已排到第一行）'
            : '已自动保存';
        setState(() {
          _feedback = '${lines.join('\n')}\n$saveNote';
        });
      }
    } finally {
      if (identical(_testCancelToken, cancelToken)) {
        _testCancelToken = null;
      }
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Widget _buildSharedHostsCard(ThemeData theme) {
    final customUrls = parseDanmakuServerList(_serverController.text);
    final enabledHosts = ServiceHostRegistry.instance.enabledHosts;
    final derivedUrls = deriveDanmakuServerUrlsFromHosts(customUrls);
    final hasSelfHosted =
        customUrls.any((url) => !isOfficialDanmakuServer(url));
    final colorScheme = theme.colorScheme;

    if (hasSelfHosted && enabledHosts.isNotEmpty && derivedUrls.isNotEmpty) {
      return TonalCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.hub_outlined,
                  size: 18,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '共享服务主机派生候选',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: () =>
                      context.pushNamed('/settings/service-hosts'),
                  icon: const Icon(Icons.tune_rounded, size: 16),
                  label: const Text('管理主机'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '已结合「我的服务主机」自动派生候选（局域网优先，无需重复填写）：',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            for (final url in derivedUrls)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: colorScheme.secondaryContainer,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        ServiceHostRegistry.instance
                            .effectiveTypeForHost(url)
                            .displayName,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colorScheme.onSecondaryContainer,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        url,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFamily: 'monospace',
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      );
    }

    final subtitle = enabledHosts.isEmpty
        ? '统一维护局域网 / Tailscale 主机，自建服务自动派生候选地址'
        : '填写自建弹幕地址后，将自动结合已启用的 ${enabledHosts.length} 台共享主机派生候选';
    return TonalCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          Icon(
            Icons.hub_outlined,
            size: 18,
            color: colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '管理我的服务主机',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () => context.pushNamed('/settings/service-hosts'),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
            ),
            child: const Text('管理主机'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SettingsDetailScaffold(
      title: const Text('弹幕服务'),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
        TonalCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('服务地址', style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              TextField(
                controller: _serverController,
                keyboardType: TextInputType.multiline,
                maxLines: 3,
                minLines: 1,
                decoration: const InputDecoration(
                  hintText: 'http://192.168.1.10:9321',
                  helperText: '留空使用官方弹弹play（需要 AppId / AppSecret）。可填多个地址，换行分隔，按顺序尝试（如局域网 + Tailscale）',
                  helperMaxLines: 3,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ActionChip(
                    label: const Text('官方弹弹play'),
                    onPressed: _busy
                        ? null
                        : () async {
                            setState(() => _serverController.text = '');
                            await _save();
                          },
                  ),
                  ActionChip(
                    label: const Text('自建 danmu_api'),
                    onPressed: _busy
                        ? null
                        : () async {
                            setState(() => _serverController.text =
                                'http://192.168.1.10:9321');
                            // 选中预设即保存，避免"选了但没点保存 → 仍然提示缺凭据"
                            await _save();
                          },
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text('访问令牌 Token', style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              TextField(
                controller: _tokenController,
                decoration: const InputDecoration(
                  hintText: '自建服务的 token，可留空',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _busy ? null : _save,
                    icon: const Icon(Icons.save_rounded),
                    label: const Text('保存'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _test,
                    icon: const Icon(Icons.network_check_rounded),
                    label: const Text('测试连接'),
                  ),
                  TextButton(
                    onPressed: _busy ? null : _clear,
                    child: const Text('恢复官方'),
                  ),
                ],
              ),
              if (_feedback != null) ...[
                const SizedBox(height: 12),
                Text(
                  _feedback!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: _feedbackError
                        ? theme.colorScheme.error
                        : theme.colorScheme.primary,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        _buildSharedHostsCard(theme),
        const SizedBox(height: 12),
        TonalCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('说明', style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              Text(
                '• 官方弹弹play：需要 AppId / AppSecret（见「弹幕服务凭据」）\n'
                '• 自建服务：部署 danmu_api 后填地址即可，无需凭据，兼容弹弹play 接口\n'
                '• 局域网填 192.168.x.x，外出可用 Tailscale 的 100.x.x.x\n'
                '• 修改后立即生效，无需重启 App',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
        ],
      ),
    );
  }
}
