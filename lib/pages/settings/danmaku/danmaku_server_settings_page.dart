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

  Future<void> _test() async {
    setState(() {
      _busy = true;
      _feedback = '正在测试…';
      _feedbackError = false;
    });
    final base = normalizeDanmakuServerUrl(_serverController.text).isEmpty
        ? officialDanmakuApiServer
        : normalizeDanmakuServerUrl(_serverController.text);
    final token = _tokenController.text.trim();
    final url = '$base/api/v2/search/episodes';
    try {
      final query = mergeDanmakuTokenQuery(
        {'anime': '进击的巨人', 'v2': 'true'},
        token,
      );
      final response = await DioFactory.apiDio.get<dynamic>(
        url,
        queryParameters: query,
        options: Options(
          headers: buildDanmakuRequestHeaders(
            base: base,
            appId: '',
            appSecret: '',
            path: '/api/v2/search/episodes',
            userAgent: getRandomUA(),
          ),
          receiveTimeout: const Duration(seconds: 20),
          connectTimeout: const Duration(seconds: 10),
        ),
      );
      final data = response.data;
      final animes = (data is Map && data['animes'] is List)
          ? (data['animes'] as List)
          : const <dynamic>[];
      if (!mounted) return;
      setState(() {
        _busy = false;
        _feedback = animes.isEmpty
            ? '服务可达，但没有返回番剧结果（可能该服务未启用对应采集源）'
            : '服务可达 ✅  返回 ${animes.length} 部番剧';
        _feedbackError = animes.isEmpty;
      });
      // 连通性通过就自动落盘：测试成功本身说明这个地址可用，
      // 不应该再要求用户回去点一次「保存」。
      if (!_feedbackError) {
        await _save();
        if (!mounted) return;
        setState(() {
          _feedback = '服务可达 ✅ 返回 ${animes.length} 部番剧，已自动保存';
        });
      }
    } on DioException catch (e) {
      final serverError = e.response?.headers.value('x-error-message');
      final body = e.response?.data?.toString() ?? '';
      final hint = switch (e.type) {
        DioExceptionType.connectionTimeout ||
        DioExceptionType.connectionError =>
          '手机到这台服务器不通：确认手机与电脑在同一 Wi-Fi，且地址端口正确（局域网/Tailscale 地址已自动跳过代理）',
        DioExceptionType.receiveTimeout ||
        DioExceptionType.sendTimeout =>
          '连上了但响应太慢：服务可能正在抓取弹幕，稍后重试',
        DioExceptionType.badCertificate => '证书校验失败：自建服务请用 http 而不是 https',
        DioExceptionType.badResponse => (e.response?.statusCode == 401)
            ? '服务端要求 token：把 danmu_api 的 TOKEN 填到下面的「访问令牌」'
            : (e.response?.statusCode == 404)
                ? '路径不存在：确认地址末尾没有多余路径（应形如 http://IP:9321）'
                : '服务端返回错误，见下面的状态码与响应',
        _ => null,
      };
      if (!mounted) return;
      setState(() {
        _busy = false;
        _feedbackError = true;
        _feedback = [
          '连接失败：${e.type.name}',
          if (e.response?.statusCode != null) 'HTTP ${e.response!.statusCode}',
          if (serverError != null) '服务端提示：$serverError',
          if (serverError == null && body.isNotEmpty)
            '响应：${body.substring(0, body.length > 160 ? 160 : body.length)}',
          if (hint != null) '可能原因：$hint',
        ].join('\n');
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _feedbackError = true;
        _feedback = '连接失败：$e';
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
