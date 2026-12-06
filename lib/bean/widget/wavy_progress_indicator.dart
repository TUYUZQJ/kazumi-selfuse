import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kazumi/services/storage/feature_flags.dart';
import 'package:kazumi/services/storage/storage.dart';

/// A flowing wavy progress indicator. A null value indicates ongoing work.
class WavyProgressIndicator extends StatefulWidget {
  const WavyProgressIndicator({
    super.key,
    this.value,
    this.color,
    this.trackColor,
    this.height = 10,
    this.semanticsLabel = '加载中',
    this.animate = true,
  }) : assert(height >= 4);

  final double? value;
  final Color? color;
  final Color? trackColor;

  /// Total height of the wave, including its stroke; 10 is the Material default.
  final double height;
  final String semanticsLabel;

  /// Whether the wave animation should run when progress is in the active
  /// amplitude interval. Callers can set this to `false` for paused/idle tasks.
  final bool animate;

  @override
  State<WavyProgressIndicator> createState() => _WavyProgressIndicatorState();
}

class _WavyProgressIndicatorState extends State<WavyProgressIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 4),
  );

  bool get _hasWaveAmplitude {
    final progress = widget.value?.clamp(0.0, 1.0);
    if (progress == null) return true;
    return progress > 0.1 && progress < 0.95;
  }

  void _syncAnimation() {
    final shouldAnimate = widget.animate &&
        _hasWaveAmplitude &&
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    if (!shouldAnimate) {
      if (_controller.isAnimating) {
        _controller.stop();
      }
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant WavyProgressIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value ||
        oldWidget.animate != widget.animate) {
      _syncAnimation();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final progress = widget.value?.clamp(0.0, 1.0);
    return Semantics(
      label: widget.semanticsLabel,
      value: progress == null ? null : '${(progress * 100).round()}%',
      child: SizedBox(
        height: widget.height,
        width: double.infinity,
        // 高频动画波浪条置于独立图层，避免滚动列表中每帧触发整个视口重绘。
        child: RepaintBoundary(
          child: CustomPaint(
            painter: _WavyProgressPainter(
              animation: _controller,
              value: progress,
              color: widget.color ?? colors.primary,
              trackColor: widget.trackColor ?? colors.surfaceContainerHighest,
              textDirection: Directionality.of(context),
              reducedMotion:
                  MediaQuery.disableAnimationsOf(context) || !widget.animate,
            ),
          ),
        ),
      ),
    );
  }
}

class _WavyProgressPainter extends CustomPainter {
  _WavyProgressPainter({
    required this.animation,
    required this.value,
    required this.color,
    required this.trackColor,
    required this.textDirection,
    required this.reducedMotion,
  }) : super(repaint: animation);

  final Animation<double> animation;
  final double? value;
  final Color color;
  final Color trackColor;
  final TextDirection textDirection;
  final bool reducedMotion;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final scale = size.height / 10;
    final strokeWidth = math.min(4.0 * scale, size.width);
    final start = strokeWidth / 2;
    final width = size.width - strokeWidth;
    final center = size.height / 2;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    if (textDirection == TextDirection.rtl) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }
    // Two expanding and contracting segments convey indeterminate progress.
    final double cycle = (animation.value * 2) % 1;
    double transition(double begin, double end) => Curves.fastOutSlowIn
        .transform(((cycle - begin) / (end - begin)).clamp(0.0, 1.0));
    final List<(double, double)> segments = value != null
        ? [(0.0, value!)]
        : reducedMotion
        ? [(0.25, 0.75)]
        : [
            (transition(0.18, 0.75), transition(0, 0.55)),
            (transition(0.60, 1.0), transition(0.42, 0.90)),
          ];
    segments.sort((a, b) => a.$1.compareTo(b.$1));
    final gap = 4.0 * scale;
    void drawTrack(double a, double b) {
      if (b <= a) return;
      canvas.drawLine(
        Offset(start + a, center),
        Offset(start + b, center),
        paint..color = trackColor,
      );
    }

    double trackStart = 0;
    for (final (from, to) in segments) {
      if (to <= from) continue;
      final left = from * width;
      final right = to * width;
      drawTrack(trackStart, math.max(trackStart, left - gap - strokeWidth));
      trackStart = math.max(trackStart, right + gap + strokeWidth);
      final path = Path();
      final amplitude = value != null && (value! <= 0.1 || value! >= 0.95)
          ? 0.0
          : math.max(0.0, (size.height - strokeWidth) / 2);
      final wavelength = (value == null ? 20.0 : 40.0) * scale;
      final phase = animation.value * 4 * 2 * math.pi;
      final length = right - left;
      final stepPx = math.max(2.0, 2.0 * scale);
      final steps = math.max(1, (length / stepPx).ceil());
      for (var i = 0; i <= steps; i++) {
        final px = left + length * i / steps;
        final edge = math.min(
          1.0,
          math.min((px - left) / (8 * scale), (right - px) / (8 * scale)),
        );
        final y =
            center +
            amplitude * edge * math.sin(px * 2 * math.pi / wavelength - phase);
        if (i == 0) {
          path.moveTo(start + px, y);
        } else {
          path.lineTo(start + px, y);
        }
      }
      canvas.drawPath(path, paint..color = color);
    }
    drawTrack(math.min(width, trackStart), width);
    if (value != null && value! < 1) {
      canvas.drawCircle(
        Offset(start + width, center),
        strokeWidth / 2,
        paint
          ..style = PaintingStyle.fill
          ..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(_WavyProgressPainter oldDelegate) =>
      value != oldDelegate.value ||
      color != oldDelegate.color ||
      trackColor != oldDelegate.trackColor ||
      textDirection != oldDelegate.textDirection ||
      animation != oldDelegate.animation ||
      reducedMotion != oldDelegate.reducedMotion;
}

/// Renders [WavyProgressIndicator] when [SettingsKeys.featureWavyProgress] is
/// enabled (or [forceWavy] is true), and falls back to [LinearProgressIndicator]
/// otherwise.
class AdaptiveLinearProgressIndicator extends StatelessWidget {
  const AdaptiveLinearProgressIndicator({
    super.key,
    this.value,
    this.color,
    this.backgroundColor,
    this.minHeight,
    this.borderRadius,
    this.trackGap,
    this.wavyHeight = 10,
    this.semanticsLabel,
    this.forceWavy,
    this.animate = true,
  }) : assert(wavyHeight >= 4);

  final double? value;
  final Color? color;
  final Color? backgroundColor;
  final double? minHeight;
  final BorderRadiusGeometry? borderRadius;
  final double? trackGap;
  final double wavyHeight;
  final String? semanticsLabel;
  final bool? forceWavy;
  final bool animate;

  Widget _buildIndicator(bool useWavy) {
    if (useWavy) {
      return WavyProgressIndicator(
        value: value,
        color: color,
        trackColor: backgroundColor,
        height: wavyHeight,
        semanticsLabel: semanticsLabel ?? '加载中',
        animate: animate,
      );
    }
    return LinearProgressIndicator(
      value: value,
      color: color,
      backgroundColor: backgroundColor,
      minHeight: minHeight,
      borderRadius: borderRadius,
      trackGap: trackGap,
      semanticsLabel: semanticsLabel,
    );
  }

  @override
  Widget build(BuildContext context) {
    final forced = forceWavy;
    if (forced != null) {
      return _buildIndicator(forced);
    }
    return FeatureFlagBuilder(
      featureKey: SettingsKeys.featureWavyProgress,
      builder: (context, enabled, _) => _buildIndicator(enabled),
    );
  }
}
