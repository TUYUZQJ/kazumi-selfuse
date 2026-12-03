import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/utils/audio_boost.dart';

void main() {
  group('audioBoostFilterFor', () {
    test('关闭档返回空串（清除滤镜）', () {
      expect(audioBoostFilterFor(AudioBoostMode.off, 6), '');
    });

    test('轻度档使用 dynaudnorm', () {
      expect(
        audioBoostFilterFor(AudioBoostMode.light, 6),
        'dynaudnorm=f=200:g=15',
      );
    });

    test('强力档使用 loudnorm 且带真峰值限幅', () {
      final filter = audioBoostFilterFor(AudioBoostMode.strong, 6);
      expect(filter, contains('loudnorm'));
      expect(filter, contains('TP=-1.5'));
    });

    test('自定义档输出 dB 增益', () {
      expect(
        audioBoostFilterFor(AudioBoostMode.custom, 6),
        'volume=6dB',
      );
      expect(
        audioBoostFilterFor(AudioBoostMode.custom, 3.5),
        'volume=3.5dB',
      );
    });

    test('自定义档越界被夹紧，0 dB 视为关闭', () {
      expect(audioBoostFilterFor(AudioBoostMode.custom, 99), 'volume=12dB');
      expect(audioBoostFilterFor(AudioBoostMode.custom, -5), '');
      expect(audioBoostFilterFor(AudioBoostMode.custom, 0), '');
    });
  });

  group('AudioBoostMode.fromValue', () {
    test('已知值解析正确', () {
      expect(AudioBoostMode.fromValue('off'), AudioBoostMode.off);
      expect(AudioBoostMode.fromValue('light'), AudioBoostMode.light);
      expect(AudioBoostMode.fromValue('strong'), AudioBoostMode.strong);
      expect(AudioBoostMode.fromValue('custom'), AudioBoostMode.custom);
    });

    test('未知值与空值退化为关闭', () {
      expect(AudioBoostMode.fromValue('nope'), AudioBoostMode.off);
      expect(AudioBoostMode.fromValue(null), AudioBoostMode.off);
      expect(AudioBoostMode.fromValue('  '), AudioBoostMode.off);
    });
  });

  test('音量上限放宽到 200%', () {
    expect(kAudioBoostVolumeMaxPercent, 200);
  });
}
