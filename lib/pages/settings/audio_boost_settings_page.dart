import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/services/storage/settings_keys.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/audio_boost.dart';

/// 音量增强设置页：四档 + 自定义增益。
class AudioBoostSettingsPage extends StatefulWidget {
  const AudioBoostSettingsPage({super.key});

  static const String routePath = '/settings/player/audio-boost';

  @override
  State<AudioBoostSettingsPage> createState() => _AudioBoostSettingsPageState();
}

class _AudioBoostSettingsPageState extends State<AudioBoostSettingsPage> {
  late AudioBoostMode _mode;
  late double _customDb;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _mode = resolveAudioBoostMode();
    _customDb = resolveAudioBoostDb();
  }

  Future<void> _persist() async {
    setState(() => _saving = true);
    await GStorage.putSetting(SettingsKeys.audioBoostMode, _mode.value);
    await GStorage.putSetting(SettingsKeys.audioBoostDb, _customDb);
    await GStorage.flushSettings();
    if (!mounted) return;
    setState(() => _saving = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SettingsDetailScaffold(
      title: const Text('音量增强'),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          TonalCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('档位', style: theme.textTheme.titleMedium),
                const SizedBox(height: 4),
                for (final mode in AudioBoostMode.values)
                  RadioListTile<AudioBoostMode>(
                    value: mode,
                    groupValue: _mode,
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(mode.label),
                    subtitle: Text(_describe(mode)),
                    onChanged: _saving
                        ? null
                        : (value) async {
                            if (value == null) return;
                            setState(() => _mode = value);
                            await _persist();
                          },
                  ),
                if (_mode == AudioBoostMode.custom) ...[
                  const SizedBox(height: 8),
                  Text(
                    '自定义增益：${_customDb.toStringAsFixed(0)} dB',
                    style: theme.textTheme.bodyMedium,
                  ),
                  Slider(
                    value: _customDb.clamp(
                      kAudioBoostDbMin,
                      kAudioBoostDbMax,
                    ),
                    min: kAudioBoostDbMin,
                    max: kAudioBoostDbMax,
                    divisions: (kAudioBoostDbMax - kAudioBoostDbMin).round(),
                    label: '${_customDb.toStringAsFixed(0)} dB',
                    onChanged: _saving
                        ? null
                        : (value) => setState(() => _customDb = value),
                    onChangeEnd: (_) => _persist(),
                  ),
                  Text(
                    '建议 3–6 dB；超过 9 dB 容易削波失真',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Text(
                  '下次开始播放时生效（无需重启 App）',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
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
                  '• 轻度增强：动态归一化，把小的对白抬上来、大的音效压下去，最适合动画\n'
                  '• 强力增强：EBU R128 响度标准化（带真峰值限幅），整体抬升\n'
                  '• 自定义：固定增益，数值越大越响，也越容易失真\n'
                  '• 同时把系统音量上限放宽到 200%，音量条可推到 100% 以上',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _describe(AudioBoostMode mode) {
    switch (mode) {
      case AudioBoostMode.off:
        return '保持原样，不做任何处理';
      case AudioBoostMode.light:
        return 'dynaudnorm：对白不再小声、音效不再震耳';
      case AudioBoostMode.strong:
        return 'loudnorm：整体响度抬升，带防削波';
      case AudioBoostMode.custom:
        return '固定增益 ${_customDb.toStringAsFixed(0)} dB';
    }
  }
}
