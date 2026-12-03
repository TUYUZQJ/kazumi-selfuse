import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_mobx/flutter_mobx.dart';
import 'package:kazumi/pages/player/controller/player_subtitle_style.dart';
import 'package:kazumi/pages/player/player_controller.dart';
import 'package:media_kit_video/media_kit_video.dart';

class PlayerItemSurface extends StatefulWidget {
  const PlayerItemSurface({
    super.key,
    required this.playerController,
    this.fillsWindow = true,
    this.isFullscreen = false,
  });

  final PlayerController playerController;
  final bool fillsWindow;
  final bool isFullscreen;

  @override
  State<PlayerItemSurface> createState() => _PlayerItemSurfaceState();
}

class _PlayerItemSurfaceState extends State<PlayerItemSurface> {
  final GlobalKey<VideoState> _videoKey = GlobalKey<VideoState>();
  VideoController? _boundVideoController;
  EdgeInsets? _lastAppliedSubtitlePadding;
  SubtitleViewportMetrics? _lastReportedMetrics;
  bool _pendingSyncScheduled = false;
  SubtitleViewportMetrics? _queuedMetrics;
  EdgeInsets? _queuedSubtitlePadding;
  bool _queuedEffectiveLibass = false;

  void _scheduleViewportAndPaddingSync({
    required SubtitleViewportMetrics metrics,
    required EdgeInsets subtitlePadding,
    required bool effectiveLibass,
  }) {
    final metricsChanged = _lastReportedMetrics != metrics;
    final paddingChanged =
        !effectiveLibass && _lastAppliedSubtitlePadding != subtitlePadding;
    if (!metricsChanged && !paddingChanged) {
      return;
    }
    _queuedMetrics = metrics;
    _queuedSubtitlePadding = subtitlePadding;
    _queuedEffectiveLibass = effectiveLibass;
    if (_pendingSyncScheduled) {
      return;
    }
    _pendingSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pendingSyncScheduled = false;
      if (!mounted) {
        return;
      }
      final nextMetrics = _queuedMetrics;
      if (nextMetrics != null && _lastReportedMetrics != nextMetrics) {
        _lastReportedMetrics = nextMetrics;
        widget.playerController.tracks.updateViewportMetrics(nextMetrics);
      }
      final nextPadding = _queuedSubtitlePadding;
      if (!_queuedEffectiveLibass &&
          nextPadding != null &&
          _lastAppliedSubtitlePadding != nextPadding) {
        _lastAppliedSubtitlePadding = nextPadding;
        _videoKey.currentState?.setSubtitleViewPadding(
          nextPadding,
          duration: const Duration(milliseconds: 160),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final playerController = widget.playerController;
    return Observer(builder: (context) {
      if (playerController.playback.loading ||
          playerController.playback.videoController == null) {
        _boundVideoController = null;
        _lastAppliedSubtitlePadding = null;
        return Container(
          color: Colors.black,
          child: const Center(
            child: CircularProgressIndicator(),
          ),
        );
      }

      final aspectRatioMode = playerController.panel.aspectRatioMode;
      final videoController = playerController.playback.videoController!;
      if (!identical(_boundVideoController, videoController)) {
        _boundVideoController = videoController;
        _lastAppliedSubtitlePadding = null;
      }
      final controlsVisible = playerController.panel.showVideoController &&
          !playerController.panel.lockPanel;

      final video = LayoutBuilder(
        builder: (context, constraints) {
          final mediaQuery = MediaQuery.of(context);
          final width = constraints.maxWidth.isFinite && constraints.maxWidth > 0
              ? constraints.maxWidth
              : mediaQuery.size.width;
          final height =
              constraints.maxHeight.isFinite && constraints.maxHeight > 0
                  ? constraints.maxHeight
                  : mediaQuery.size.height;
          final isLandscape = width > height;
          final compactControls =
              width < mediaQuery.textScaler.scale(600);
          final safeBottom = widget.fillsWindow &&
                  (isLandscape || widget.isFullscreen)
              ? math.max(mediaQuery.padding.bottom, mediaQuery.viewPadding.bottom)
              : (widget.fillsWindow ? mediaQuery.padding.bottom : 0.0);

          final viewport = SubtitleViewportMetrics(
            isLandscape: isLandscape,
            viewportWidth: width,
            viewportHeight: height,
            safeBottomInset: safeBottom,
            controlsVisible: controlsVisible,
            fillsWindow: widget.fillsWindow,
            compactControls: compactControls,
          );

          return ListenableBuilder(
            listenable: playerController.tracks,
            builder: (context, _) {
              final effectiveLibass = playerController.tracks.effectiveLibass;
              final subtitleConfig = playerController.tracks.subtitleStyle
                  .toSubtitleViewConfiguration(
                effectiveLibass: effectiveLibass,
                viewport: viewport,
              );

              _scheduleViewportAndPaddingSync(
                metrics: viewport,
                subtitlePadding: subtitleConfig.padding,
                effectiveLibass: effectiveLibass,
              );

              return Video(
                key: _videoKey,
                controller: videoController,
                controls: NoVideoControls,
                pauseUponEnteringBackgroundMode: false,
                fit: aspectRatioMode.fit,
                subtitleViewConfiguration: subtitleConfig,
              );
            },
          );
        },
      );

      final frameAspectRatio = aspectRatioMode.frameAspectRatio;
      if (frameAspectRatio == null) {
        return video;
      }
      return AspectRatio(
        aspectRatio: frameAspectRatio,
        child: video,
      );
    });
  }
}
