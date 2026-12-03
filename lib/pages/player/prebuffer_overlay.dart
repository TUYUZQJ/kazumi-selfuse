import 'package:flutter/material.dart';
import 'package:flutter_mobx/flutter_mobx.dart';
import 'package:kazumi/services/player/prebuffer_gate.dart';

/// Non-intrusive centered startup prebuffering indicator.
///
/// Renders only while [gate.active] is `true`, uses zero `BackdropFilter` and
/// zero permanent `AnimationController`, and sizes tightly around the card so
/// surrounding player gestures and controls remain unobstructed.
class PrebufferOverlay extends StatelessWidget {
  const PrebufferOverlay({
    super.key,
    required this.gate,
  });

  final PrebufferGate gate;

  static String _formatDurationSeconds(Duration value) {
    final totalMs = value.inMilliseconds;
    if (totalMs <= 0) {
      return '0s';
    }
    if (totalMs % 1000 == 0) {
      return '${totalMs ~/ 1000}s';
    }
    return '${(totalMs / 1000).toStringAsFixed(1)}s';
  }

  static String? _formatSpeed(double? bytesPerSecond) {
    if (bytesPerSecond == null ||
        !bytesPerSecond.isFinite ||
        bytesPerSecond <= 0) {
      return null;
    }
    if (bytesPerSecond < 1024) {
      return '${bytesPerSecond.toStringAsFixed(0)} B/s';
    }
    final kib = bytesPerSecond / 1024;
    if (kib < 1024) {
      return '${kib.toStringAsFixed(1)} KB/s';
    }
    final mib = kib / 1024;
    return '${mib.toStringAsFixed(2)} MB/s';
  }

  @override
  Widget build(BuildContext context) {
    return Observer(
      builder: (context) {
        if (!gate.active) {
          return const SizedBox.shrink();
        }
        final target = gate.target;
        final ahead = target > Duration.zero && gate.ahead > target
            ? target
            : gate.ahead;
        final progress = gate.progress;
        final percent = (progress * 100).round().clamp(0, 100);
        final aheadText = _formatDurationSeconds(ahead);
        final targetText = _formatDurationSeconds(target);
        final speedText = _formatSpeed(gate.bytesPerSecond);

        return Center(
          child: Material(
            color: Colors.transparent,
            child: Container(
              constraints: const BoxConstraints(minWidth: 188, maxWidth: 260),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.white12),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 48,
                    height: 48,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        SizedBox.expand(
                          child: CircularProgressIndicator(
                            value: progress,
                            strokeWidth: 3.5,
                            backgroundColor: Colors.white24,
                            color: Colors.white,
                          ),
                        ),
                        Text(
                          '$percent%',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '起播缓冲中 $aheadText / $targetText',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                  if (speedText != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      speedText,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 11,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  TextButton.icon(
                    onPressed: gate.skip,
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.white,
                      backgroundColor: Colors.white12,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                    ),
                    icon: const Icon(Icons.play_arrow_rounded, size: 16),
                    label: const Text(
                      '立即播放',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
