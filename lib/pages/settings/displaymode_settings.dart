import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';

import 'package:kazumi/app_widget.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/widget/loading_indicator.dart';
import 'package:kazumi/services/storage/storage.dart';

class SetDisplayMode extends StatefulWidget {
  const SetDisplayMode({super.key});

  @override
  State<SetDisplayMode> createState() => _SetDisplayModeState();
}

class _SetDisplayModeState extends State<SetDisplayMode> {
  List<DisplayMode> modes = <DisplayMode>[];
  DisplayMode? active;
  DisplayMode? preferred;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadModes();
  }

  Future<void> _loadModes() async {
    try {
      modes = await FlutterDisplayMode.supported;
      if (modes.isEmpty) return;

      try {
        active = await FlutterDisplayMode.active;
      } on PlatformException catch (_) {
        active = null;
      } on MissingPluginException catch (_) {
        active = null;
      }

      // 仅读取当前生效/配置模式用于展示，绝不在打开设置页时覆盖默认高刷或写入持久化配置。
      DisplayMode? currentPreferred;
      try {
        currentPreferred = await FlutterDisplayMode.preferred;
      } on PlatformException catch (_) {
        currentPreferred = null;
      } on MissingPluginException catch (_) {
        currentPreferred = null;
      }

      final storedMode = GStorage.getSetting(SettingsKeys.displayMode);
      final resolved = selectPreferredDisplayMode(
        modes,
        storedMode: storedMode,
        activeMode: active,
      );
      if (storedMode == null || storedMode.trim().isEmpty) {
        preferred = modes.contains(currentPreferred) &&
                currentPreferred != DisplayMode.auto
            ? currentPreferred
            : resolved;
      } else {
        preferred = modes.contains(resolved)
            ? resolved
            : (modes.contains(currentPreferred) ? currentPreferred : modes.first);
      }
    } on PlatformException catch (_) {
      // Device does not support display mode switching.
    } on MissingPluginException catch (_) {
      // Platform does not implement flutter_displaymode.
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> fetchAll({DisplayMode? fallbackPreferred}) async {
    try {
      preferred = await FlutterDisplayMode.preferred;
    } on PlatformException catch (_) {
      preferred = fallbackPreferred ?? preferred;
    } on MissingPluginException catch (_) {
      preferred = fallbackPreferred ?? preferred;
    }
    try {
      active = await FlutterDisplayMode.active;
    } on PlatformException catch (_) {} on MissingPluginException catch (_) {}
    final selected = fallbackPreferred ?? preferred;
    if (selected != null) {
      await GStorage.putSetting(SettingsKeys.displayMode, selected.toString());
    }
    if (!mounted) return;
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return SettingsDetailScaffold(
      title: const Text('屏幕帧率设置'),
      body: _loading
          ? const Center(child: LoadingIndicator())
          : modes.isEmpty
              ? Center(
                  child: Text(
                    '当前设备不支持帧率切换',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color:
                              Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  ),
                )
              : SettingsList(
                  sections: [
                    SettingsRadioSection<DisplayMode>(
                      title: Text('没有生效? 重启app试试'),
                      groupValue: preferred,
                      onChanged: (DisplayMode? newMode) async {
                        if (newMode == null) return;
                        try {
                          await FlutterDisplayMode.setPreferredMode(newMode);
                          await Future<void>.delayed(
                            const Duration(milliseconds: 100),
                          );
                          if (!mounted) return;
                          await fetchAll(fallbackPreferred: newMode);
                        } on PlatformException catch (_) {
                        } on MissingPluginException catch (_) {}
                      },
                      tiles: modes
                          .map((e) => SettingsTile<DisplayMode>.radioTile(
                                radioValue: e,
                                title: e == DisplayMode.auto
                                    ? Text('自动')
                                    : Text(
                                        '$e${e == active ? "  [系统]" : ""}'),
                              ))
                          .toList(),
                    ),
                  ],
                ),
    );
  }
}
