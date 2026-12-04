import 'package:flutter/material.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/services/storage/settings_keys.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/danmaku_server.dart';
import 'package:kazumi/utils/http_headers.dart';
import 'package:dio/dio.dart';
import 'package:kazumi/request/core/dio_factory.dart';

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

  bool _busy = false;
  String? _feedback;
  bool _feedbackError = false;

  @override
  void initState() {
    super.initState();
    _serverController.text =
        GStorage.tryGetSetting(SettingsKeys.danmakuApiServer) ?? '';
    _tokenController.text =
        GStorage.tryGetSetting(SettingsKeys.danmakuApiToken) ?? '';
  }

  @override
  void dispose() {
    _serverController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _feedback = null;
    });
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
    if (!mounted) return;
    setState(() {
      _busy = false;
      _feedback = '已保存';
      _feedbackError = false;
    });
  }

  Future<void> _clear() async {
    setState(() {
      _busy = true;
      _feedback = null;
    });
    await GStorage.putSetting(SettingsKeys.danmakuApiServer, '');
    await GStorage.putSetting(SettingsKeys.danmakuApiToken, '');
    await GStorage.flushSettings();
    _serverController.clear();
    _tokenController.clear();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _feedback = '已恢复为官方弹弹play 服务';
      _feedbackError = false;
    });
  }

  /// 逐个地址测一遍，把每个地址的结果单独展示 —— 
  /// 单一结果无法判断"是局域网地址不通"还是"Tailscale 地址不通"。
  Future<void> _test() async {
    setState(() {
      _busy = true;
      _feedback = '正在测试…';
      _feedbackError = false;
    });
    final raw = _serverController.text.trim();
    final candidates = raw.isEmpty
        ? const [officialDanmakuApiServer]
        : (parseDanmakuServerList(raw).isEmpty
            ? const [officialDanmakuApiServer]
            : parseDanmakuServerList(raw));
    final token = _tokenController.text.trim();
    final lines = <String>[];
    var anyOk = false;
    var okBase = '';

    for (final base in candidates) {
      final url = '$base/api/v2/search/episodes';
      final sw = Stopwatch()..start();
      try {
        final response = await DioFactory.apiDio.get<dynamic>(
          url,
          queryParameters: mergeDanmakuTokenQuery(
            {'anime': '进击的巨人', 'v2': 'true'},
            token,
          ),
          options: Options(
            headers: buildDanmakuRequestHeaders(
              base: base,
              appId: '',
              appSecret: '',
              path: '/api/v2/search/episodes',
              userAgent: getRandomUA(),
            ),
            // 单地址 6 秒：多个地址时总体等待不会太久
            receiveTimeout: const Duration(seconds: 6),
            connectTimeout: const Duration(seconds: 6),
          ),
        );
        sw.stop();
        final data = response.data;
        final animes = (data is Map && data['animes'] is List)
            ? (data['animes'] as List)
            : const <dynamic>[];
        anyOk = true;
        okBase = base;
        lines.add(animes.isEmpty
            ? '✅ $base  ${sw.elapsedMilliseconds}ms（服务可达，但没返回番剧，可能没启用采集源）'
            : '✅ $base  ${sw.elapsedMilliseconds}ms（${animes.length} 部番剧）');
      } on DioException catch (e) {
        sw.stop();
        final code = e.response?.statusCode;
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
            '请求失败 ${e.error ?? ''}（常见原因：该地址被 VPN 的分应用代理排除，或 DNS 解析失败）',
          DioExceptionType.transformTimeout => '解析超时',
        };
        lines.add('❌ $base  ${sw.elapsedMilliseconds}ms  $reasons');
      } catch (e) {
        sw.stop();
        lines.add('❌ $base  ${sw.elapsedMilliseconds}ms  $e');
      }
    }

    if (!mounted) return;
    setState(() {
      _busy = false;
      _feedbackError = !anyOk;
      _feedback = lines.join('\n');
    });
    if (anyOk) {
      // 有可用的地址就自动保存，不需要用户再点一次
      final saved = [...candidates];
      // 把可用的排到最前面，下次请求更快命中
      saved.remove(okBase);
      saved.insert(0, okBase);
      _serverController.text = saved.join('\n');
      await _save();
      if (!mounted) return;
      setState(() {
        _feedback = '${lines.join('\n')}\n已自动保存（可用地址已排到第一行）';
      });
    }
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
                children: [
                  ActionChip(
                    label: const Text('官方弹弹play'),
                    onPressed: () async {
                      setState(() => _serverController.text = '');
                      await _save();
                    },
                  ),
                  ActionChip(
                    label: const Text('自建 danmu_api'),
                    onPressed: () async {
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
              Row(
                children: [
                  FilledButton.icon(
                    onPressed: _busy ? null : _save,
                    icon: const Icon(Icons.save_rounded),
                    label: const Text('保存'),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _test,
                    icon: const Icon(Icons.network_check_rounded),
                    label: const Text('测试连接'),
                  ),
                  const SizedBox(width: 8),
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
