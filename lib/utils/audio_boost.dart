import 'package:kazumi/services/storage/settings_keys.dart';
import 'package:kazumi/services/storage/storage.dart';

/// 音量增强档位。
enum AudioBoostMode {
  off('off', '关闭'),
  light('light', '轻度增强'),
  strong('strong', '强力增强'),
  custom('custom', '自定义增益');

  const AudioBoostMode(this.value, this.label);

  final String value;
  final String label;

  static AudioBoostMode fromValue(String? raw) {
    final normalized = (raw ?? '').trim();
    for (final mode in AudioBoostMode.values) {
      if (mode.value == normalized) {
        return mode;
      }
    }
    return AudioBoostMode.off;
  }
}

/// 自定义增益允许的 dB 范围。
const double kAudioBoostDbMin = 0;
const double kAudioBoostDbMax = 12;

/// mpv `volume-max`：允许音量条推到 100% 以上（默认 130）。
const int kAudioBoostVolumeMaxPercent = 200;

/// 生成 mpv `af` 滤镜串。
///
/// - off：空串（清除滤镜）
/// - light：动态归一化，适合"对白小、音效响"的动画音轨
/// - strong：EBU R128 响度标准化，并带 true-peak 限幅，避免削波
/// - custom：固定增益（dB）
String audioBoostFilterFor(AudioBoostMode mode, double customDb) {
  switch (mode) {
    case AudioBoostMode.off:
      return '';
    case AudioBoostMode.light:
      return 'dynaudnorm=f=200:g=15';
    case AudioBoostMode.strong:
      return 'loudnorm=I=-16:TP=-1.5:LRA=11';
    case AudioBoostMode.custom:
      final safeDb = customDb.isFinite ? customDb : 0.0;
      final db = safeDb.clamp(kAudioBoostDbMin, kAudioBoostDbMax);
      if (db <= 0) {
        return '';
      }
      final text = db == db.roundToDouble()
          ? db.toStringAsFixed(0)
          : db.toStringAsFixed(1);
      return 'volume=${text}dB';
  }
}

/// 读取当前设置的音量增强档位。
AudioBoostMode resolveAudioBoostMode() {
  return AudioBoostMode.fromValue(
    GStorage.tryGetSetting(SettingsKeys.audioBoostMode),
  );
}

/// 读取自定义增益 dB。
double resolveAudioBoostDb() {
  final raw = GStorage.tryGetSetting(SettingsKeys.audioBoostDb);
  if (!raw.isFinite) {
    return 0.0;
  }
  return raw.clamp(kAudioBoostDbMin, kAudioBoostDbMax).toDouble();
}
