import 'dart:math' as math;

import 'package:flutter/material.dart';

enum PlayerTimeLabelPlacement {
  aboveProgress,
  besideProgress,
  afterPlaybackButtons;

  static PlayerTimeLabelPlacement forViewport(Size viewport,
      {required bool desktop}) {
    if (desktop) return afterPlaybackButtons;
    final hasRoomForSideLabels = viewport.shortestSide >= 600 &&
        viewport.shortestSide / viewport.longestSide >= 9 / 16;
    return hasRoomForSideLabels ? besideProgress : aboveProgress;
  }
}

class PlayerTransportBar extends StatelessWidget {
  const PlayerTransportBar({
    super.key,
    required this.compact,
    required this.playPause,
    required this.nextEpisode,
    required this.progressBuilder,
    required this.timeLabel,
    required this.timePlacement,
    required this.controls,
    required this.fullscreen,
    this.compactTrailing,
  });

  final bool compact;
  final Widget playPause;
  final Widget nextEpisode;
  final Widget Function({required bool sideLabels}) progressBuilder;
  final Widget timeLabel;
  final PlayerTimeLabelPlacement timePlacement;
  final Widget controls;
  final Widget fullscreen;
  final Widget? compactTrailing;

  @override
  Widget build(BuildContext context) {
    if (compact) {
      // 紧凑竖屏单行底栏限制时间与倍速标签的字号放大上限，并按可用宽度约束时间标签最大占位，
      // 避免长片（>=1h）或大字号（1.5x~2.0x）下挤扁进度条或触发水平溢出。
      final clampedScaler = MediaQuery.textScalerOf(context).clamp(
        minScaleFactor: 1.0,
        maxScaleFactor: 1.25,
      );
      return MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: clampedScaler),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final maxTimeWidth = math.max(
              72.0,
              math.min(124.0, constraints.maxWidth * 0.34),
            );
            return Row(children: [
              playPause,
              Expanded(child: progressBuilder(sideLabels: false)),
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxTimeWidth),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: timeLabel,
                ),
              ),
              if (compactTrailing != null) compactTrailing!,
              fullscreen,
            ]);
          },
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (timePlacement == PlayerTimeLabelPlacement.aboveProgress)
          Padding(
            padding: const EdgeInsets.only(left: 10, bottom: 2),
            child: timeLabel,
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: progressBuilder(
            sideLabels:
                timePlacement == PlayerTimeLabelPlacement.besideProgress,
          ),
        ),
        Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(children: [
              playPause,
              nextEpisode,
              if (timePlacement ==
                  PlayerTimeLabelPlacement.afterPlaybackButtons)
                Padding(
                    padding: const EdgeInsets.only(left: 10),
                    child: timeLabel),
              Expanded(child: controls),
              fullscreen,
            ])),
        if (timePlacement != PlayerTimeLabelPlacement.aboveProgress)
          const SizedBox(height: 6),
      ],
    );
  }
}
