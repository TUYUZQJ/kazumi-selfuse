// B 站播放页轻量状态提示（小圆角半透明胶囊、单行短文本、自动消失、同槽位去重合并）。
//
// 仅承载清晰度/倍速/弹幕开关/线路切换等轻量状态回显；失败与错误类提示仍交由常规 SnackBar
// 或错误诊断面板展示。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kazumi/services/bili/bili_models.dart';

/// B 站播放页轻量提示类别（用于同类型去重合并与测试断言）。
enum BiliPlayerToastCategory {
  quality,
  speed,
  danmaku,
  line,
  playback,
}

/// 当前正在展示的单条轻量提示快照。
class BiliPlayerToastEntry {
  const BiliPlayerToastEntry({
    required this.category,
    required this.message,
    required this.revision,
    this.persistent = false,
  });

  final BiliPlayerToastCategory category;
  final String message;
  final int revision;

  /// 是否为常驻胶囊（如长按临时倍速期间持续展示，直到松手主动关闭）。
  final bool persistent;
}

/// 将清晰度档位格式化为单行短文本（例如「1080P」「720P」「4K」）。
String formatBiliShortQualityLabel(int qn, {String? description}) {
  return switch (qn) {
    BiliQualityOption.qn8k => '8K',
    BiliQualityOption.qnDolby => '杜比视界',
    BiliQualityOption.qnHdr => 'HDR',
    BiliQualityOption.qn4k => '4K',
    BiliQualityOption.qn1080p60 => '1080P60',
    BiliQualityOption.qn1080pPlus => '1080P+',
    BiliQualityOption.qn1080p => '1080P',
    BiliQualityOption.qn720p => '720P',
    BiliQualityOption.qn480p => '480P',
    BiliQualityOption.qn360p => '360P',
    _ => _shortFromDescription(qn, description),
  };
}

String _shortFromDescription(int qn, String? description) {
  final trimmed = description?.trim() ?? '';
  if (trimmed.isNotEmpty) {
    final firstToken = trimmed.split(RegExp(r'\s+')).first;
    if (firstToken.isNotEmpty) {
      return firstToken;
    }
  }
  return '${qn}P';
}

/// 将倍速值格式化为单行短文本（例如「1.5×」「1.25×」「2.0×」）。
String formatBiliShortSpeedLabel(double rate) {
  final rounded = double.parse(rate.toStringAsFixed(2));
  return '$rounded×';
}

/// 将长按临时倍速格式化为顶部常驻胶囊文案（例如「2.0× 倍速播放中」）。
String formatBiliLongPressSpeedLabel(double rate) {
  return '${formatBiliShortSpeedLabel(rate)} 倍速播放中';
}

/// 将弹幕开关状态格式化为单行短文本（例如「弹幕 开」「弹幕 关」）。
String formatBiliDanmakuToggleLabel(bool enabled) {
  return enabled ? '弹幕 开' : '弹幕 关';
}

/// 单槽位轻量提示控制器：
/// - 同一时刻至多展示一条胶囊提示，连续切换时原地更新文本并重置倒计时，不叠加多个提示。
/// - 默认 1.5 秒自动消失（落于 1.2~1.8 秒建议区间）。
class BiliPlayerToastController extends ChangeNotifier {
  BiliPlayerToastController({
    this.defaultDuration = const Duration(milliseconds: 1500),
  });

  final Duration defaultDuration;
  BiliPlayerToastEntry? _current;
  Timer? _dismissTimer;
  int _revision = 0;
  bool _disposed = false;

  BiliPlayerToastEntry? get current => _current;

  /// 显示或更新单条轻量提示；同类型/连续切换均复用唯一槽位并重置自动隐藏计时器。
  ///
  /// 当 [persistent] 为 `true` 时不启动自动隐藏倒计时，由调用方在交互结束时主动关闭
  /// （用于长按临时倍速等按住态提示）。
  void show({
    required BiliPlayerToastCategory category,
    required String message,
    Duration? duration,
    bool persistent = false,
  }) {
    if (_disposed) return;
    final text = message.trim();
    if (text.isEmpty) return;

    _dismissTimer?.cancel();
    _dismissTimer = null;
    _revision++;
    _current = BiliPlayerToastEntry(
      category: category,
      message: text,
      revision: _revision,
      persistent: persistent,
    );
    notifyListeners();

    if (persistent) return;

    _dismissTimer = Timer(duration ?? defaultDuration, () {
      if (_disposed) return;
      _dismissTimer = null;
      if (_current != null) {
        _current = null;
        notifyListeners();
      }
    });
  }

  /// 仅当当前展示的胶囊为常驻提示（且分类匹配，如指定）时将其关闭。
  void dismissPersistent({BiliPlayerToastCategory? category}) {
    final current = _current;
    if (current == null || !current.persistent) return;
    if (category != null && current.category != category) return;
    dismiss();
  }

  /// 立即收起当前轻量提示并取消倒计时。
  void dismiss() {
    _dismissTimer?.cancel();
    _dismissTimer = null;
    if (_current != null && !_disposed) {
      _current = null;
      notifyListeners();
    } else {
      _current = null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _dismissTimer?.cancel();
    _dismissTimer = null;
    _current = null;
    super.dispose();
  }
}

/// B 站播放页顶部靠边轻量胶囊提示浮层。
///
/// 布局约束：
/// - 贴近顶部边缘、水平居中收紧宽度（绝非全宽 SnackBar），不遮挡视频中心区域。
/// - 全屏下距离底部留出充足安全距离（远高于 [subtitleSafeBottomMargin]），绝不压字幕区。
/// - 不使用 `BackdropFilter` 模糊，避免视频表面上触发 Impeller 渲染异常。
class BiliPlayerLightToast extends StatelessWidget {
  const BiliPlayerLightToast({
    super.key,
    required this.entry,
    required this.isFullscreen,
    required this.showControls,
  });

  /// 胶囊容器稳定测试键。
  static const Key toastKey = ValueKey<String>('bili_player_light_toast');

  /// 全屏底部字幕安全区高度（覆盖默认横屏字幕底部边距 48dp 及双行字幕高度）。
  static const double subtitleSafeBottomMargin = 96.0;

  final BiliPlayerToastEntry entry;
  final bool isFullscreen;
  final bool showControls;

  /// 根据全屏态与顶栏显隐状态计算顶部安全偏移，避开顶部控制栏且远离画面中心。
  static double resolveTopInset({
    required bool isFullscreen,
    required bool showControls,
  }) {
    if (isFullscreen) {
      return showControls ? 54.0 : 16.0;
    }
    return showControls ? 48.0 : 10.0;
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Align(
        alignment: Alignment.topCenter,
        child: Container(
          key: toastKey,
          constraints: const BoxConstraints(maxWidth: 220),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.68),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.14),
              width: 0.5,
            ),
          ),
          child: Text(
            entry.message,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w600,
              height: 1.2,
            ),
          ),
        ),
      ),
    );
  }
}
