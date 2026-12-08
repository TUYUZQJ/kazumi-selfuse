// 纯 Dart 实现的 ISO/IEC 18004 二维码编码与绘制组件（无新增第三方依赖，离线本地绘制，避免向外部图床泄露 qrcode_key）。
//
// 算法结构参考 Project Nayuki `QR-Code-generator`（MIT License，与项目 GPL-3.0 许可兼容）：
// https://github.com/nayuki/QR-Code-generator
//
// Copyright (c) Project Nayuki. (MIT License)
// Permission is hereby granted, free of charge, to any person obtaining a copy of
// this software and associated documentation files (the "Software"), to deal in
// the Software without restriction, including without limitation the rights to
// use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
// the Software, and to permit persons to whom the Software is furnished to do so,
// subject to the following conditions:
// - The above copyright notice and this permission notice shall be included in
//   all copies or substantial portions of the Software.
// - The Software is provided "as is", without warranty of any kind, express or
//   implied, including but not limited to the warranties of merchantability,
//   fitness for a particular purpose and noninfringement. In no event shall the
//   authors or copyright holders be liable for any claim, damages or other
//   liability, whether in an action of contract, tort or otherwise, arising from,
//   out of or in connection with the Software or the use or other dealings in the
//   Software.

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

/// ISO/IEC 18004 二维码矩阵（Model 2，Byte 模式，EC Level M，支持 Version 1–40，最多 2331 字节）。
class BiliQrMatrix {
  const BiliQrMatrix({
    required this.version,
    required this.size,
    required this.mask,
    required this.modules,
  });

  final int version;
  final int size;
  final int mask;

  /// 按行优先展开的 `size * size` 模块矩阵（true 表示深色模块）。
  final List<bool> modules;

  bool isDark(int x, int y) {
    if (x < 0 || y < 0 || x >= size || y >= size) {
      return false;
    }
    return modules[y * size + x];
  }

  /// 使用 Byte 模式与 EC Level M 编码 UTF-8 文本为标准二维码矩阵。
  static BiliQrMatrix encodeText(String text) {
    final bytes = utf8.encode(text);
    return encodeBytes(bytes);
  }

  /// 使用 Byte 模式与 EC Level M 编码字节流为标准二维码矩阵。
  static BiliQrMatrix encodeBytes(List<int> data) {
    final version = _selectVersionForByteLength(data.length);
    final dataCapacity = _numDataCodewords(version);

    // 1. 构造数据比特流（Byte Mode 0100 + 长度指示 + 数据 + 终止符 + 字节对齐 + 0xEC/0x11 填充）。
    final bits = _BitBuffer();
    bits.appendBits(0x4, 4); // Byte mode indicator
    final charCountBits = version <= 9 ? 8 : 16;
    bits.appendBits(data.length, charCountBits);
    for (final byte in data) {
      bits.appendBits(byte & 0xFF, 8);
    }

    final capacityBits = dataCapacity * 8;
    final terminatorLen = math.min(4, capacityBits - bits.length);
    bits.appendBits(0, terminatorLen);
    final padToByte = (8 - (bits.length % 8)) % 8;
    bits.appendBits(0, padToByte);

    var padByte = 0xEC;
    while (bits.length < capacityBits) {
      bits.appendBits(padByte, 8);
      padByte = padByte == 0xEC ? 0x11 : 0xEC;
    }

    final dataCodewords = bits.toBytes();
    final allCodewords = _addEccAndInterleave(version, dataCodewords);

    // 2. 构建功能图形并填入数据码字。
    final size = 17 + 4 * version;
    final baseModules = List<bool>.filled(size * size, false);
    final isFunction = List<bool>.filled(size * size, false);

    _drawFunctionPatterns(version, size, baseModules, isFunction);
    _drawCodewords(size, allCodewords, baseModules, isFunction);

    // 3. 评估 8 种标准掩码，选取罚分最低的最佳掩码。
    var bestMask = 0;
    var bestPenalty = 1 << 30;
    List<bool>? bestModules;

    for (var mask = 0; mask < 8; mask++) {
      final candidate = List<bool>.from(baseModules);
      _applyMask(size, mask, candidate, isFunction);
      _drawFormatBits(size, mask, candidate, isFunction);
      final penalty = _computePenaltyScore(size, candidate);
      if (penalty < bestPenalty) {
        bestPenalty = penalty;
        bestMask = mask;
        bestModules = candidate;
      }
    }

    return BiliQrMatrix(
      version: version,
      size: size,
      mask: bestMask,
      modules: List<bool>.unmodifiable(bestModules!),
    );
  }

  /// EC Level M 各版本（1–40）每块纠错码字数（ISO/IEC 18004 Table 9）。
  static const List<int> _eccCodewordsPerBlockM = <int>[
    -1, // 占位（版本从 1 起）
    10, 16, 26, 18, 24, 16, 18, 22, 22, 26,
    30, 22, 22, 24, 24, 28, 28, 26, 26, 26,
    26, 28, 28, 28, 28, 28, 28, 28, 28, 28,
    28, 28, 28, 28, 28, 28, 28, 28, 28, 28,
  ];

  /// EC Level M 各版本（1–40）纠错块数量（ISO/IEC 18004 Table 9）。
  static const List<int> _numErrorCorrectionBlocksM = <int>[
    -1, // 占位（版本从 1 起）
    1, 1, 1, 2, 2, 4, 4, 4, 5, 5,
    5, 8, 9, 9, 10, 10, 11, 13, 14, 16,
    17, 17, 18, 20, 21, 23, 25, 26, 28, 29,
    31, 33, 35, 37, 38, 40, 43, 45, 47, 49,
  ];

  static const int _minVersion = 1;
  static const int _maxVersion = 40;

  /// EC Level M 的 2-bit 格式标识为 `00`。
  static const int _formatBitsEcLevelM = 0;

  static int _selectVersionForByteLength(int byteLength) {
    for (var v = _minVersion; v <= _maxVersion; v++) {
      final charCountBits = v <= 9 ? 8 : 16;
      final requiredBits = 4 + charCountBits + byteLength * 8;
      if (requiredBits <= _numDataCodewords(v) * 8) {
        return v;
      }
    }
    throw ArgumentError.value(
      byteLength,
      'data.length',
      '二维码数据长度超出当前支持的最高版本（Version $_maxVersion）容量',
    );
  }

  /// 版本 v 的原始数据模块总数（比特数）。
  static int _numRawDataModules(int ver) {
    var result = (16 * ver + 128) * ver + 64;
    if (ver >= 2) {
      final numAlign = ver ~/ 7 + 2;
      result -= (25 * numAlign - 10) * numAlign - 55;
      if (ver >= 7) {
        result -= 36;
      }
    }
    return result;
  }

  /// 版本 v 在 EC Level M 下的可用数据码字数。
  static int _numDataCodewords(int ver) {
    final totalCodewords = _numRawDataModules(ver) ~/ 8;
    final eccTotal =
        _eccCodewordsPerBlockM[ver] * _numErrorCorrectionBlocksM[ver];
    return totalCodewords - eccTotal;
  }

  static List<int> _alignmentPatternPositions(int ver) {
    if (ver == 1) {
      return const <int>[];
    }
    final numAlign = ver ~/ 7 + 2;
    final step = ver == 32
        ? 26
        : ((ver * 4 + numAlign * 2 + 1) ~/ (numAlign * 2 - 2)) * 2;
    final result = List<int>.filled(numAlign, 0);
    result[0] = 6;
    var pos = ver * 4 + 10;
    for (var i = numAlign - 1; i >= 1; i--) {
      result[i] = pos;
      pos -= step;
    }
    return result;
  }

  static Uint8List _addEccAndInterleave(int ver, Uint8List data) {
    final numBlocks = _numErrorCorrectionBlocksM[ver];
    final blockEccLen = _eccCodewordsPerBlockM[ver];
    final rawCodewords = _numRawDataModules(ver) ~/ 8;
    final numShortBlocks = numBlocks - rawCodewords % numBlocks;
    final shortBlockLen = rawCodewords ~/ numBlocks;

    final divisor = _reedSolomonComputeDivisor(blockEccLen);
    final blocks = <Uint8List>[];
    var offset = 0;
    for (var i = 0; i < numBlocks; i++) {
      final dataLen = shortBlockLen - blockEccLen + (i < numShortBlocks ? 0 : 1);
      final chunk = Uint8List.sublistView(data, offset, offset + dataLen);
      offset += dataLen;
      final ecc = _reedSolomonComputeRemainder(chunk, divisor);
      final block = Uint8List(shortBlockLen + 1);
      block.setRange(0, dataLen, chunk);
      if (i < numShortBlocks) {
        block[dataLen] = 0;
        block.setRange(dataLen + 1, shortBlockLen + 1, ecc);
      } else {
        block.setRange(dataLen, shortBlockLen + 1, ecc);
      }
      blocks.add(block);
    }

    final result = Uint8List(rawCodewords);
    var outIdx = 0;
    final maxDataLen = shortBlockLen - blockEccLen + 1;
    for (var i = 0; i < maxDataLen; i++) {
      for (var j = 0; j < blocks.length; j++) {
        if (i == maxDataLen - 1 && j < numShortBlocks) {
          continue;
        }
        result[outIdx++] = blocks[j][i];
      }
    }
    for (var i = 0; i < blockEccLen; i++) {
      for (var j = 0; j < blocks.length; j++) {
        result[outIdx++] = blocks[j][maxDataLen + i];
      }
    }
    return result;
  }

  static Uint8List _reedSolomonComputeDivisor(int degree) {
    final result = Uint8List(degree);
    result[degree - 1] = 1;
    var root = 1;
    for (var i = 0; i < degree; i++) {
      for (var j = 0; j < degree; j++) {
        result[j] = _reedSolomonMultiply(result[j], root);
        if (j + 1 < degree) {
          result[j] ^= result[j + 1];
        }
      }
      root = _reedSolomonMultiply(root, 0x02);
    }
    return result;
  }

  static Uint8List _reedSolomonComputeRemainder(
    Uint8List data,
    Uint8List divisor,
  ) {
    final result = Uint8List(divisor.length);
    for (final byte in data) {
      final factor = byte ^ result[0];
      for (var i = 0; i < result.length - 1; i++) {
        result[i] = result[i + 1];
      }
      result[result.length - 1] = 0;
      for (var i = 0; i < divisor.length; i++) {
        result[i] ^= _reedSolomonMultiply(divisor[i], factor);
      }
    }
    return result;
  }

  static int _reedSolomonMultiply(int x, int y) {
    var z = 0;
    for (var i = 7; i >= 0; i--) {
      z = (z << 1) ^ ((z >> 7) * 0x11D);
      z ^= ((y >> i) & 1) * x;
    }
    return z & 0xFF;
  }

  static void _setFunctionModule(
    int size,
    List<bool> modules,
    List<bool> isFunction,
    int x,
    int y,
    bool isDark,
  ) {
    final idx = y * size + x;
    modules[idx] = isDark;
    isFunction[idx] = true;
  }

  static void _drawFunctionPatterns(
    int ver,
    int size,
    List<bool> modules,
    List<bool> isFunction,
  ) {
    // 定时图形
    for (var i = 0; i < size; i++) {
      _setFunctionModule(size, modules, isFunction, 6, i, i.isEven);
      _setFunctionModule(size, modules, isFunction, i, 6, i.isEven);
    }

    // 三个定位图形（7×7 + 1px 白色分隔符）
    _drawFinderPattern(size, modules, isFunction, 3, 3);
    _drawFinderPattern(size, modules, isFunction, size - 4, 3);
    _drawFinderPattern(size, modules, isFunction, 3, size - 4);

    // 校正图形（5×5）
    final alignPos = _alignmentPatternPositions(ver);
    final numAlign = alignPos.length;
    for (var i = 0; i < numAlign; i++) {
      for (var j = 0; j < numAlign; j++) {
        final isCorner = (i == 0 && j == 0) ||
            (i == 0 && j == numAlign - 1) ||
            (i == numAlign - 1 && j == 0);
        if (!isCorner) {
          _drawAlignmentPattern(
            size,
            modules,
            isFunction,
            alignPos[i],
            alignPos[j],
          );
        }
      }
    }

    // 占位格式信息（后续在选定掩码时写入真实比特）
    _drawFormatBits(size, 0, modules, isFunction);

    // 版本信息（Version ≥ 7）
    if (ver >= 7) {
      _drawVersionBits(ver, size, modules, isFunction);
    }
  }

  static void _drawFinderPattern(
    int size,
    List<bool> modules,
    List<bool> isFunction,
    int cx,
    int cy,
  ) {
    for (var dy = -4; dy <= 4; dy++) {
      for (var dx = -4; dx <= 4; dx++) {
        final xx = cx + dx;
        final yy = cy + dy;
        if (xx >= 0 && xx < size && yy >= 0 && yy < size) {
          final dist = math.max(dx.abs(), dy.abs());
          _setFunctionModule(
            size,
            modules,
            isFunction,
            xx,
            yy,
            dist != 2 && dist != 4,
          );
        }
      }
    }
  }

  static void _drawAlignmentPattern(
    int size,
    List<bool> modules,
    List<bool> isFunction,
    int cx,
    int cy,
  ) {
    for (var dy = -2; dy <= 2; dy++) {
      for (var dx = -2; dx <= 2; dx++) {
        final dist = math.max(dx.abs(), dy.abs());
        _setFunctionModule(
          size,
          modules,
          isFunction,
          cx + dx,
          cy + dy,
          dist != 1,
        );
      }
    }
  }

  static void _drawFormatBits(
    int size,
    int mask,
    List<bool> modules,
    List<bool> isFunction,
  ) {
    final data = (_formatBitsEcLevelM << 3) | mask;
    var rem = data;
    for (var i = 0; i < 10; i++) {
      rem = (rem << 1) ^ ((rem >> 9) * 0x537);
    }
    final bits = ((data << 10) | rem) ^ 0x5412;

    // 左上定位图形周围
    for (var i = 0; i <= 5; i++) {
      _setFunctionModule(size, modules, isFunction, 8, i, ((bits >> i) & 1) != 0);
    }
    _setFunctionModule(size, modules, isFunction, 8, 7, ((bits >> 6) & 1) != 0);
    _setFunctionModule(size, modules, isFunction, 8, 8, ((bits >> 7) & 1) != 0);
    _setFunctionModule(size, modules, isFunction, 7, 8, ((bits >> 8) & 1) != 0);
    for (var i = 9; i < 15; i++) {
      _setFunctionModule(
        size,
        modules,
        isFunction,
        14 - i,
        8,
        ((bits >> i) & 1) != 0,
      );
    }

    // 右上与左下副本
    for (var i = 0; i < 8; i++) {
      _setFunctionModule(
        size,
        modules,
        isFunction,
        size - 1 - i,
        8,
        ((bits >> i) & 1) != 0,
      );
    }
    for (var i = 8; i < 15; i++) {
      _setFunctionModule(
        size,
        modules,
        isFunction,
        8,
        size - 15 + i,
        ((bits >> i) & 1) != 0,
      );
    }
    // 固定深色模块
    _setFunctionModule(size, modules, isFunction, 8, size - 8, true);
  }

  static void _drawVersionBits(
    int ver,
    int size,
    List<bool> modules,
    List<bool> isFunction,
  ) {
    var rem = ver;
    for (var i = 0; i < 12; i++) {
      rem = (rem << 1) ^ ((rem >> 11) * 0x1F25);
    }
    final bits = (ver << 12) | rem;
    for (var i = 0; i < 18; i++) {
      final bit = ((bits >> i) & 1) != 0;
      final a = size - 11 + i % 3;
      final b = i ~/ 3;
      _setFunctionModule(size, modules, isFunction, a, b, bit);
      _setFunctionModule(size, modules, isFunction, b, a, bit);
    }
  }

  static void _drawCodewords(
    int size,
    Uint8List codewords,
    List<bool> modules,
    List<bool> isFunction,
  ) {
    var bitIndex = 0;
    final totalBits = codewords.length * 8;
    for (var right = size - 1; right >= 1; right -= 2) {
      if (right == 6) {
        right = 5;
      }
      for (var vert = 0; vert < size; vert++) {
        for (var j = 0; j < 2; j++) {
          final x = right - j;
          final upward = ((right + 1) & 2) == 0;
          final y = upward ? size - 1 - vert : vert;
          final idx = y * size + x;
          if (!isFunction[idx] && bitIndex < totalBits) {
            modules[idx] =
                ((codewords[bitIndex >> 3] >> (7 - (bitIndex & 7))) & 1) != 0;
            bitIndex++;
          }
        }
      }
    }
  }

  static void _applyMask(
    int size,
    int mask,
    List<bool> modules,
    List<bool> isFunction,
  ) {
    for (var y = 0; y < size; y++) {
      for (var x = 0; x < size; x++) {
        final idx = y * size + x;
        if (isFunction[idx]) {
          continue;
        }
        final invert = switch (mask) {
          0 => (x + y) % 2 == 0,
          1 => y % 2 == 0,
          2 => x % 3 == 0,
          3 => (x + y) % 3 == 0,
          4 => (x ~/ 3 + y ~/ 2) % 2 == 0,
          5 => (x * y) % 2 + (x * y) % 3 == 0,
          6 => ((x * y) % 2 + (x * y) % 3) % 2 == 0,
          7 => ((x + y) % 2 + (x * y) % 3) % 2 == 0,
          _ => false,
        };
        if (invert) {
          modules[idx] = !modules[idx];
        }
      }
    }
  }

  static int _computePenaltyScore(int size, List<bool> modules) {
    var penalty = 0;

    // 规则 1：同色连续 5 个及以上模块
    for (var y = 0; y < size; y++) {
      var runColor = false;
      var runLen = 0;
      for (var x = 0; x < size; x++) {
        final color = modules[y * size + x];
        if (color == runColor) {
          runLen++;
          if (runLen == 5) {
            penalty += 3;
          } else if (runLen > 5) {
            penalty += 1;
          }
        } else {
          runColor = color;
          runLen = 1;
        }
      }
    }
    for (var x = 0; x < size; x++) {
      var runColor = false;
      var runLen = 0;
      for (var y = 0; y < size; y++) {
        final color = modules[y * size + x];
        if (color == runColor) {
          runLen++;
          if (runLen == 5) {
            penalty += 3;
          } else if (runLen > 5) {
            penalty += 1;
          }
        } else {
          runColor = color;
          runLen = 1;
        }
      }
    }

    // 规则 2：2×2 同色块
    for (var y = 0; y < size - 1; y++) {
      for (var x = 0; x < size - 1; x++) {
        final c = modules[y * size + x];
        if (c == modules[y * size + x + 1] &&
            c == modules[(y + 1) * size + x] &&
            c == modules[(y + 1) * size + x + 1]) {
          penalty += 3;
        }
      }
    }

    // 规则 4：深色占比偏离 50%
    var darkCount = 0;
    for (final m in modules) {
      if (m) darkCount++;
    }
    final total = size * size;
    final k = ((darkCount * 20 - total * 10).abs() + total - 1) ~/ total - 1;
    if (k > 0) {
      penalty += k * 10;
    }

    return penalty;
  }
}

class _BitBuffer {
  final List<int> _bytes = <int>[];
  int _bitLength = 0;

  int get length => _bitLength;

  void appendBits(int value, int count) {
    for (var i = count - 1; i >= 0; i--) {
      final bit = (value >> i) & 1;
      if (_bitLength % 8 == 0) {
        _bytes.add(0);
      }
      if (bit != 0) {
        _bytes[_bitLength >> 3] |= 1 << (7 - (_bitLength & 7));
      }
      _bitLength++;
    }
  }

  Uint8List toBytes() => Uint8List.fromList(_bytes);
}

/// B 站扫码登录专用二维码绘制组件（离线本地渲染，始终保持高对比白底与 4 模块静区）。
class BiliQrCodeView extends StatelessWidget {
  const BiliQrCodeView({
    super.key,
    required this.data,
    this.size = 216,
    this.foregroundColor = Colors.black,
    this.backgroundColor = Colors.white,
    this.quietZoneModules = 4,
  });

  final String data;
  final double size;
  final Color foregroundColor;
  final Color backgroundColor;
  final int quietZoneModules;

  @override
  Widget build(BuildContext context) {
    BiliQrMatrix? matrix;
    try {
      matrix = BiliQrMatrix.encodeText(data);
    } catch (_) {
      matrix = null;
    }
    if (matrix == null) {
      final colors = Theme.of(context).colorScheme;
      return Container(
        width: size,
        height: size,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.qr_code_2_rounded, size: 36, color: colors.error),
            const SizedBox(height: 8),
            Text(
              '二维码数据异常，请点击刷新重试',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }
    return Semantics(
      label: 'B 站扫码登录二维码',
      image: true,
      child: RepaintBoundary(
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: backgroundColor,
            borderRadius: BorderRadius.circular(16),
          ),
          clipBehavior: Clip.antiAlias,
          child: CustomPaint(
            size: Size.square(size),
            painter: _BiliQrPainter(
              matrix: matrix,
              foregroundColor: foregroundColor,
              backgroundColor: backgroundColor,
              quietZoneModules: quietZoneModules,
            ),
          ),
        ),
      ),
    );
  }
}

class _BiliQrPainter extends CustomPainter {
  const _BiliQrPainter({
    required this.matrix,
    required this.foregroundColor,
    required this.backgroundColor,
    required this.quietZoneModules,
  });

  final BiliQrMatrix matrix;
  final Color foregroundColor;
  final Color backgroundColor;
  final int quietZoneModules;

  @override
  void paint(Canvas canvas, Size size) {
    final bgPaint = Paint()..color = backgroundColor;
    canvas.drawRect(Offset.zero & size, bgPaint);

    final totalModules = matrix.size + quietZoneModules * 2;
    final moduleSize = math.min(size.width, size.height) / totalModules;
    final offsetX = (size.width - moduleSize * totalModules) / 2;
    final offsetY = (size.height - moduleSize * totalModules) / 2;

    final fgPaint = Paint()
      ..color = foregroundColor
      ..isAntiAlias = false;

    for (var y = 0; y < matrix.size; y++) {
      for (var x = 0; x < matrix.size; x++) {
        if (!matrix.isDark(x, y)) continue;
        final left = offsetX + (x + quietZoneModules) * moduleSize;
        final top = offsetY + (y + quietZoneModules) * moduleSize;
        // 轻微重叠 0.2px 消除高分屏亚像素缝隙，提高手机相机识别率。
        canvas.drawRect(
          Rect.fromLTWH(left, top, moduleSize + 0.2, moduleSize + 0.2),
          fgPaint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _BiliQrPainter oldDelegate) {
    return oldDelegate.matrix.version != matrix.version ||
        oldDelegate.matrix.mask != matrix.mask ||
        oldDelegate.matrix.modules != matrix.modules ||
        oldDelegate.foregroundColor != foregroundColor ||
        oldDelegate.backgroundColor != backgroundColor ||
        oldDelegate.quietZoneModules != quietZoneModules;
  }
}
