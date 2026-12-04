import 'package:flutter_test/flutter_test.dart';

// 纯逻辑测试：不依赖 GStorage，直接验证字符串拆分规则
void main() {
  List<String> splitServers(String raw) {
    final parts = raw
        .split(RegExp(r'[\r\n,;]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList(growable: false);
    final seen = <String>{};
    final out = <String>[];
    for (final p in parts) {
      if (seen.add(p)) out.add(p);
    }
    return out;
  }

  group('弹幕多地址解析规则', () {
    test('换行 / 逗号 / 分号都能拆分', () {
      expect(splitServers('a\nb'), ['a', 'b']);
      expect(splitServers('a,b'), ['a', 'b']);
      expect(splitServers('a;b'), ['a', 'b']);
      expect(splitServers('a\n\nb'), ['a', 'b']);
    });

    test('去重且保持顺序', () {
      expect(splitServers('a\nb\na'), ['a', 'b']);
    });

    test('空输入得到空列表', () {
      expect(splitServers(''), isEmpty);
      expect(splitServers('  \n  '), isEmpty);
    });
  });
}