import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/pages/player/player_gesture_policy.dart';

/// 双击左右快进/快退的步长与侧区范围调节组件。
///
/// 同时复用于播放页「播放设置 → 手势设置」二级面板与全局「播放设置」页，
/// 提供：
/// - 实时三区占比可视化预览与即时反馈文案（如「双击左侧 ← 10s / 双击右侧 → 10s」）
/// - 2 ~ 60 秒连续步长滑块 + 5 / 10 / 15 / 30 秒快捷档 + 数值输入框
/// - 30% ~ 45% 左右侧区范围滑块
/// - 一键恢复默认（10 秒 / 侧区 40%）
class DoubleTapSeekRangeControls extends StatefulWidget {
  const DoubleTapSeekRangeControls({
    super.key,
    required this.enabled,
    required this.stepSeconds,
    required this.sideZoneRatio,
    required this.onStepChanged,
    required this.onSideZoneRatioChanged,
    required this.onReset,
  });

  final bool enabled;
  final int stepSeconds;
  final double sideZoneRatio;
  final ValueChanged<int> onStepChanged;
  final ValueChanged<double> onSideZoneRatioChanged;
  final VoidCallback onReset;

  @override
  State<DoubleTapSeekRangeControls> createState() =>
      _DoubleTapSeekRangeControlsState();
}

class _DoubleTapSeekRangeControlsState
    extends State<DoubleTapSeekRangeControls> {
  late int _draftStep;
  late double _draftRatio;
  late final TextEditingController _inputController;
  final FocusNode _inputFocusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    _draftStep = normalizeDoubleTapSeekSeconds(widget.stepSeconds);
    _draftRatio = normalizeDoubleTapSeekSideZoneRatio(widget.sideZoneRatio);
    _inputController = TextEditingController(text: '$_draftStep');
    _inputFocusNode.addListener(_onInputFocusChange);
  }

  @override
  void didUpdateWidget(covariant DoubleTapSeekRangeControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    final normalizedStep = normalizeDoubleTapSeekSeconds(widget.stepSeconds);
    final oldNormalizedStep =
        normalizeDoubleTapSeekSeconds(oldWidget.stepSeconds);
    final normalizedRatio =
        normalizeDoubleTapSeekSideZoneRatio(widget.sideZoneRatio);
    final oldNormalizedRatio =
        normalizeDoubleTapSeekSideZoneRatio(oldWidget.sideZoneRatio);
    if (normalizedStep != oldNormalizedStep) {
      _draftStep = normalizedStep;
      if (!_inputFocusNode.hasFocus) {
        _syncInputText(_draftStep);
      }
    }
    if (oldWidget.enabled && !widget.enabled) {
      // 关闭双击快进时静默恢复已保存步长，避免失焦时误弹非法输入提示并覆盖用户设置。
      _draftStep = normalizedStep;
      _syncInputText(_draftStep);
    }
    if (normalizedRatio != oldNormalizedRatio) {
      _draftRatio = normalizedRatio;
    }
  }

  @override
  void dispose() {
    _inputFocusNode.removeListener(_onInputFocusChange);
    // 若用户输入了有效数值后未点键盘完成便直接关闭弹层或切换 Tab，
    // 延后到帧尾回调再保存，避免在 finalizeTree 锁定阶段同步触发父级 setState 抛错。
    if (widget.enabled) {
      final parsed = int.tryParse(_inputController.text.trim());
      if (parsed != null &&
          parsed >= kMinDoubleTapSeekSeconds &&
          parsed <= kMaxDoubleTapSeekSeconds &&
          parsed != normalizeDoubleTapSeekSeconds(widget.stepSeconds)) {
        final callback = widget.onStepChanged;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          callback(parsed);
        });
      }
    }
    _inputFocusNode.dispose();
    _inputController.dispose();
    super.dispose();
  }

  void _syncInputText(int value) {
    final nextText = '$value';
    if (_inputController.text == nextText) {
      return;
    }
    _inputController.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextText.length),
    );
  }

  void _onInputFocusChange() {
    if (!_inputFocusNode.hasFocus && widget.enabled) {
      _commitInputText(_inputController.text);
    }
  }

  void _applyStep(int step, {bool notify = true}) {
    final normalized = normalizeDoubleTapSeekSeconds(step);
    setState(() {
      _draftStep = normalized;
    });
    _syncInputText(normalized);
    if (notify) {
      widget.onStepChanged(normalized);
    }
  }

  void _commitInputText(String raw) {
    final trimmed = raw.trim();
    final parsed = int.tryParse(trimmed);
    final isValid = parsed != null &&
        parsed >= kMinDoubleTapSeekSeconds &&
        parsed <= kMaxDoubleTapSeekSeconds;
    final resolved = parseDoubleTapSeekSeconds(trimmed);
    final changed = resolved != _draftStep ||
        resolved != normalizeDoubleTapSeekSeconds(widget.stepSeconds);
    setState(() {
      _draftStep = resolved;
    });
    _syncInputText(resolved);
    if (changed) {
      widget.onStepChanged(resolved);
    }
    if (!isValid) {
      KazumiDialog.showToast(
        message:
            '请输入 $kMinDoubleTapSeekSeconds ~ $kMaxDoubleTapSeekSeconds 之间的整数秒数，已恢复默认 $defaultDoubleTapSeekSeconds 秒',
      );
    }
  }

  void _applyRatio(double ratio, {bool notify = true}) {
    final normalized = normalizeDoubleTapSeekSideZoneRatio(ratio);
    setState(() {
      _draftRatio = normalized;
    });
    if (notify) {
      widget.onSideZoneRatioChanged(normalized);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final sidePercent = (_draftRatio * 100).round();
    final centerPercent = 100 - sidePercent * 2;
    final isDefault = _draftStep == defaultDoubleTapSeekSeconds &&
        sidePercent == (defaultDoubleTapSeekSideZoneRatio * 100).round();

    return Opacity(
      opacity: widget.enabled ? 1.0 : 0.55,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 三区可视化预览与即时反馈文案
          Container(
            key: const Key('double_tap_seek_preview_card'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: colors.surfaceContainerLow,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: colors.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  formatDoubleTapSeekPreview(_draftStep),
                  key: const Key('double_tap_seek_preview_text'),
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: colors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  widget.enabled
                      ? '触发区域：${formatDoubleTapZoneSummary(_draftRatio)}（中间区域保持播放/暂停）'
                      : '开启「双击左右快进快退」后生效（当前预览：${formatDoubleTapZoneSummary(_draftRatio)}）',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: SizedBox(
                    height: 30,
                    child: Row(
                      children: [
                        Expanded(
                          flex: sidePercent,
                          child: Container(
                            color: colors.primaryContainer,
                            alignment: Alignment.center,
                            child: Text(
                              '← ${_draftStep}s',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.onPrimaryContainer,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 2),
                        Expanded(
                          flex: centerPercent,
                          child: Container(
                            color: colors.surfaceContainerHighest,
                            alignment: Alignment.center,
                            child: Icon(
                              Icons.play_arrow_rounded,
                              size: 16,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                        const SizedBox(width: 2),
                        Expanded(
                          flex: sidePercent,
                          child: Container(
                            color: colors.primaryContainer,
                            alignment: Alignment.center,
                            child: Text(
                              '→ ${_draftStep}s',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.onPrimaryContainer,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          // 步长滑块 + 数值输入
          Row(
            children: [
              Expanded(
                child: Text(
                  '双击快进步长（$kMinDoubleTapSeekSeconds ~ $kMaxDoubleTapSeekSeconds 秒）',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              SizedBox(
                width: 96,
                child: TextField(
                  key: const Key('double_tap_seek_step_input'),
                  controller: _inputController,
                  focusNode: _inputFocusNode,
                  enabled: widget.enabled,
                  keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.done,
                  textAlign: TextAlign.center,
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9\-]')),
                    LengthLimitingTextInputFormatter(4),
                  ],
                  decoration: InputDecoration(
                    isDense: true,
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                    suffixText: '秒',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onChanged: (value) {
                    final parsed = int.tryParse(value.trim());
                    if (parsed != null &&
                        parsed >= kMinDoubleTapSeekSeconds &&
                        parsed <= kMaxDoubleTapSeekSeconds &&
                        parsed != _draftStep) {
                      setState(() => _draftStep = parsed);
                    }
                  },
                  onSubmitted: _commitInputText,
                ),
              ),
            ],
          ),
          Slider(
            key: const Key('double_tap_seek_step_slider'),
            value: _draftStep.toDouble(),
            min: kMinDoubleTapSeekSeconds.toDouble(),
            max: kMaxDoubleTapSeekSeconds.toDouble(),
            divisions: kMaxDoubleTapSeekSeconds - kMinDoubleTapSeekSeconds,
            label: '$_draftStep 秒',
            onChanged: widget.enabled
                ? (value) {
                    final rounded = value.round();
                    setState(() => _draftStep = rounded);
                    _syncInputText(rounded);
                  }
                : null,
            onChangeEnd: widget.enabled
                ? (value) => _applyStep(value.round())
                : null,
          ),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final preset in doubleTapSeekStepOptions)
                ChoiceChip(
                  key: Key('double_tap_seek_preset_$preset'),
                  label: Text('$preset 秒'),
                  selected: _draftStep == preset,
                  onSelected: widget.enabled
                      ? (selected) {
                          if (selected) {
                            _applyStep(preset);
                          }
                        }
                      : null,
                ),
            ],
          ),
          const SizedBox(height: 16),
          // 侧区触发比例滑块（30% ~ 45%）
          Row(
            children: [
              Expanded(
                child: Text(
                  '侧区触发范围（左右各占）',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              Text(
                '$sidePercent%',
                key: const Key('double_tap_seek_ratio_value'),
                style: theme.textTheme.labelLarge?.copyWith(
                  color: colors.primary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          Slider(
            key: const Key('double_tap_seek_ratio_slider'),
            value: sidePercent.toDouble(),
            min: (kMinDoubleTapSeekSideZoneRatio * 100).roundToDouble(),
            max: (kMaxDoubleTapSeekSideZoneRatio * 100).roundToDouble(),
            divisions: ((kMaxDoubleTapSeekSideZoneRatio -
                        kMinDoubleTapSeekSideZoneRatio) *
                    100)
                .round(),
            label: '$sidePercent%',
            onChanged: widget.enabled
                ? (value) {
                    setState(() => _draftRatio = value.round() / 100.0);
                  }
                : null,
            onChangeEnd: widget.enabled
                ? (value) => _applyRatio(value.round() / 100.0)
                : null,
          ),
          Row(
            children: [
              Expanded(
                child: Text(
                  '调小可增大中间播放/暂停区，调大方便单手拇指触达',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
              TextButton.icon(
                key: const Key('double_tap_seek_reset_button'),
                onPressed: (!widget.enabled || isDefault)
                    ? null
                    : () {
                        _applyStep(defaultDoubleTapSeekSeconds, notify: false);
                        _applyRatio(
                          defaultDoubleTapSeekSideZoneRatio,
                          notify: false,
                        );
                        widget.onReset();
                      },
                icon: const Icon(Icons.restore_rounded, size: 18),
                label: const Text('恢复默认'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
