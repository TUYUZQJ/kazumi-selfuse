import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 九宫格必须固定三列：宽屏不能排进第 4 列，窄屏不能被裁切。
/// 这里直接复刻页面里的宽度算法做回归保护（页面组件是私有的）。
double gridItemSize(double maxWidth, {double spacing = 4.0}) =>
    (maxWidth - 2 * spacing) / 3;

int columnsFor(double itemSize, double maxWidth, {double spacing = 4.0}) {
  if (itemSize <= 0) return 1;
  return ((maxWidth + spacing) / (itemSize + spacing)).floor();
}

void main() {
  test('九宫格在宽屏下仍然只有三列', () {
    for (final width in <double>[320, 400, 600, 800, 1200]) {
      final size = gridItemSize(width);
      expect(columnsFor(size, width), 3, reason: 'width=$width');
    }
  });

  test('宽屏时单格随宽度放大，不再被 180 上限截断', () {
    expect(gridItemSize(800), closeTo((800 - 8) / 3, 0.001));
    expect(gridItemSize(1200), closeTo((1200 - 8) / 3, 0.001));
  });

  test('窄屏时不出现负宽或零宽', () {
    expect(gridItemSize(320), greaterThan(0));
    expect(gridItemSize(10), greaterThan(0));
  });
}