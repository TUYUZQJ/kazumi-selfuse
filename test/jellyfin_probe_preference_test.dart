import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/services/jellyfin/jellyfin_probe.dart';

void main() {
  group('orderJellyfinCandidatesByPreference', () {
    test('局域网地址排在 Tailscale / 公网之前', () {
      final ordered = orderJellyfinCandidatesByPreference([
        'http://100.64.1.2:8096',
        'https://jellyfin.example.com',
        'http://192.168.1.10:8096',
        'http://127.0.0.1:8096',
      ]);
      expect(ordered.first, 'http://192.168.1.10:8096');
      expect(ordered[1], 'http://127.0.0.1:8096');
      expect(ordered.sublist(2), containsAll(<String>[
        'http://100.64.1.2:8096',
        'https://jellyfin.example.com',
      ]));
    });

    test('全是远程地址时保持原有顺序', () {
      final ordered = orderJellyfinCandidatesByPreference([
        'http://100.64.1.2:8096',
        'http://100.64.1.3:8096',
      ]);
      expect(ordered, [
        'http://100.64.1.2:8096',
        'http://100.64.1.3:8096',
      ]);
    });
  });

  group('shouldPreferCachedJellyfinUrl', () {
    test('缓存是局域网地址时优先', () {
      expect(
        shouldPreferCachedJellyfinUrl('http://192.168.1.10:8096', [
          'http://192.168.1.10:8096',
          'http://100.64.1.2:8096',
        ]),
        isTrue,
      );
    });

    test('缓存是远程地址且存在局域网候选时不优先', () {
      expect(
        shouldPreferCachedJellyfinUrl('http://100.64.1.2:8096', [
          'http://192.168.1.10:8096',
          'http://100.64.1.2:8096',
        ]),
        isFalse,
      );
    });

    test('缓存是远程地址且没有局域网候选时仍优先', () {
      expect(
        shouldPreferCachedJellyfinUrl('http://100.64.1.2:8096', [
          'http://100.64.1.2:8096',
          'https://jellyfin.example.com',
        ]),
        isTrue,
      );
    });

    test('空缓存不优先', () {
      expect(shouldPreferCachedJellyfinUrl(null, ['http://192.168.1.1:8096']),
          isFalse);
      expect(shouldPreferCachedJellyfinUrl('  ', ['http://192.168.1.1:8096']),
          isFalse);
    });
  });

  group('探测超时常量', () {
    test('常规 3 秒、兜底 15 秒', () {
      expect(jellyfinProbeTimeout, const Duration(seconds: 3));
      expect(jellyfinSlowProbeTimeout, const Duration(seconds: 15));
    });
  });
}
