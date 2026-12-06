import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/settings/network_mirror_settings.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/pages/settings/service_hosts_page.dart';
import 'package:kazumi/services/network/proxy_manager.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/storage/storage.dart';

class ProxySettingsPage extends StatefulWidget {
  const ProxySettingsPage({super.key});

  @override
  State<ProxySettingsPage> createState() => _ProxySettingsPageState();
}

class _ProxySettingsPageState extends State<ProxySettingsPage> {
  @override
  void initState() {
    super.initState();
    ServiceHostRegistry.instance.addListener(_onServiceHostsChanged);
  }

  @override
  void dispose() {
    ServiceHostRegistry.instance.removeListener(_onServiceHostsChanged);
    super.dispose();
  }

  void _onServiceHostsChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  String _serviceHostsDescription() {
    final hosts = ServiceHostRegistry.instance.hosts;
    if (hosts.isEmpty) {
      return '尚未配置主机，点击管理并供四项自建服务自动派生';
    }
    final enabledCount = hosts.where((item) => item.enabled).length;
    if (enabledCount == hosts.length) {
      return '已配置 ${hosts.length} 台主机（局域网 → Tailscale → 公网优先）';
    }
    return '已配置 ${hosts.length} 台主机（已启用 $enabledCount 台）';
  }

  Future<void> _setProxyEnabled(bool value) async {
    if (value && !GStorage.getSetting(SettingsKeys.proxyConfigured)) {
      KazumiDialog.showToast(message: '请先在代理配置中完成测试');
      return;
    }
    await GStorage.putSetting(SettingsKeys.proxyEnable, value);
    if (value) {
      ProxyManager.applyProxy();
    } else {
      ProxyManager.clearProxy();
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final proxyEnabled = GStorage.getSetting(SettingsKeys.proxyEnable);
    return SettingsDetailScaffold(
      title: const Text('网络设置'),
      body: SettingsList(
        sections: [
          const NetworkMirrorSettings(),
          SettingsSection(
            title: const Text('代理'),
            tiles: [
              SettingsTile.switchTile(
                leading: Icons.vpn_key_rounded,
                onToggle: (value) => _setProxyEnabled(value ?? !proxyEnabled),
                title: const Text('启用代理'),
                description: const Text('启用后网络请求将通过代理服务器'),
                initialValue: proxyEnabled,
              ),
              SettingsTile(
                leading: Icons.tune_rounded,
                onPressed: (_) async {
                  await context.pushNamed('/settings/proxy/editor');
                  if (mounted) setState(() {});
                },
                title: const Text('代理配置'),
                description: const Text('配置代理服务器地址和认证信息'),
              ),
            ],
          ),
          SettingsSection(
            title: const Text('服务主机'),
            tiles: [
              SettingsTile(
                leading: Icons.dns_rounded,
                onPressed: (_) async {
                  await context.pushNamed(ServiceHostsPage.routePath);
                  if (mounted) setState(() {});
                },
                title: const Text('我的服务主机'),
                description: Text(_serviceHostsDescription()),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
