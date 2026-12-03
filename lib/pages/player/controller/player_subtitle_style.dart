import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// Viewport dimensions and inset metrics used to position subtitles reliably at
/// the bottom safe area in both portrait and landscape modes.
@immutable
class SubtitleViewportMetrics {
  const SubtitleViewportMetrics({
    this.isLandscape = true,
    this.viewportWidth = 800.0,
    this.viewportHeight = 450.0,
    this.safeBottomInset = 0.0,
    this.controlsVisible = false,
    this.fillsWindow = true,
    this.compactControls = false,
  });

  final bool isLandscape;
  final double viewportWidth;
  final double viewportHeight;

  /// Bottom system gesture bar inset not already consumed by an outer SafeArea.
  final double safeBottomInset;

  /// Whether the bottom transport bar overlay is currently shown.
  final bool controlsVisible;

  /// Whether the player surface fills the viewport (vs top 16:9 box above tabs).
  final bool fillsWindow;

  /// Whether compact controls layout is active (width < 600).
  final bool compactControls;

  bool sameLayoutAs(SubtitleViewportMetrics other) {
    return isLandscape == other.isLandscape &&
        (viewportWidth - other.viewportWidth).abs() < 2.0 &&
        (viewportHeight - other.viewportHeight).abs() < 2.0 &&
        (safeBottomInset - other.safeBottomInset).abs() < 1.0 &&
        fillsWindow == other.fillsWindow;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is SubtitleViewportMetrics &&
        other.isLandscape == isLandscape &&
        other.viewportWidth == viewportWidth &&
        other.viewportHeight == viewportHeight &&
        other.safeBottomInset == safeBottomInset &&
        other.controlsVisible == controlsVisible &&
        other.fillsWindow == fillsWindow &&
        other.compactControls == compactControls;
  }

  @override
  int get hashCode => Object.hash(
        isLandscape,
        viewportWidth,
        viewportHeight,
        safeBottomInset,
        controlsVisible,
        fillsWindow,
        compactControls,
      );
}

@immutable
class PlayerSubtitleStyle {
  const PlayerSubtitleStyle({
    required this.useLibass,
    required this.fontScale,
    required this.bottomMarginPortrait,
    required this.bottomMarginLandscape,
    required this.outlineWidth,
    required this.shadowEnabled,
    required this.backgroundOpacity,
    required this.colorValue,
    required this.bold,
  });

  static const double portraitBaseFontSize = 22.0;
  static const double defaultBottomMarginPortrait = 32.0;
  static const double defaultBottomMarginLandscape = 48.0;
  static const double minFontScale = 0.5;
  static const double maxFontScale = 2.0;
  static const double minBottomMargin = 0.0;
  static const double maxBottomMargin = 120.0;
  static const double minOutlineWidth = 0.0;
  static const double maxOutlineWidth = 4.0;
  static const double minBackgroundOpacity = 0.0;
  static const double maxBackgroundOpacity = 0.85;

  final bool useLibass;

  /// Global or per-video/series font scale multiplier (0.5..2.0).
  final double fontScale;

  /// Bottom margin in dp for portrait orientation (default 32dp).
  final double bottomMarginPortrait;

  /// Bottom margin in dp for landscape orientation (default 48dp).
  final double bottomMarginLandscape;

  /// Outline/stroke width (0.0..4.0, default 2.0).
  final double outlineWidth;

  /// Drop shadow toggle (default true).
  final bool shadowEnabled;

  /// Semi-transparent background bar opacity (0.0..0.85, default 0.35).
  final double backgroundOpacity;

  final int colorValue;
  final bool bold;

  static const List<({String label, int value})> colorPresets = [
    (label: '白色', value: 0xFFFFFFFF),
    (label: '亮黄', value: 0xFFFFEB3B),
    (label: '浅蓝', value: 0xFF80DEEA),
    (label: '浅绿', value: 0xFFA5D6A7),
    (label: '粉色', value: 0xFFF48FB1),
  ];

  static PlayerSubtitleStyle defaults() {
    return PlayerSubtitleStyle(
      useLibass: SettingsKeys.subtitleUseLibass.defaultValue,
      fontScale: SettingsKeys.subtitleFontScale.defaultValue,
      bottomMarginPortrait:
          SettingsKeys.subtitleBottomMarginPortrait.defaultValue,
      bottomMarginLandscape:
          SettingsKeys.subtitleBottomMarginLandscape.defaultValue,
      outlineWidth: SettingsKeys.subtitleOutlineWidth.defaultValue,
      shadowEnabled: SettingsKeys.subtitleShadowEnabled.defaultValue,
      backgroundOpacity: SettingsKeys.subtitleBackgroundOpacity.defaultValue,
      colorValue: SettingsKeys.subtitleColor.defaultValue,
      bold: SettingsKeys.subtitleBold.defaultValue,
    );
  }

  static PlayerSubtitleStyle fromStorage() {
    return PlayerSubtitleStyle(
      useLibass: GStorage.getSetting(SettingsKeys.subtitleUseLibass),
      fontScale: GStorage.getSetting(SettingsKeys.subtitleFontScale)
          .clamp(minFontScale, maxFontScale)
          .toDouble(),
      bottomMarginPortrait:
          GStorage.getSetting(SettingsKeys.subtitleBottomMarginPortrait)
              .clamp(minBottomMargin, maxBottomMargin)
              .toDouble(),
      bottomMarginLandscape:
          GStorage.getSetting(SettingsKeys.subtitleBottomMarginLandscape)
              .clamp(minBottomMargin, maxBottomMargin)
              .toDouble(),
      outlineWidth: GStorage.getSetting(SettingsKeys.subtitleOutlineWidth)
          .clamp(minOutlineWidth, maxOutlineWidth)
          .toDouble(),
      shadowEnabled: GStorage.getSetting(SettingsKeys.subtitleShadowEnabled),
      backgroundOpacity:
          GStorage.getSetting(SettingsKeys.subtitleBackgroundOpacity)
              .clamp(minBackgroundOpacity, maxBackgroundOpacity)
              .toDouble(),
      colorValue: GStorage.getSetting(SettingsKeys.subtitleColor),
      bold: GStorage.getSetting(SettingsKeys.subtitleBold),
    );
  }

  PlayerSubtitleStyle copyWith({
    bool? useLibass,
    double? fontScale,
    double? bottomMarginPortrait,
    double? bottomMarginLandscape,
    double? outlineWidth,
    bool? shadowEnabled,
    double? backgroundOpacity,
    int? colorValue,
    bool? bold,
  }) {
    return PlayerSubtitleStyle(
      useLibass: useLibass ?? this.useLibass,
      fontScale: fontScale ?? this.fontScale,
      bottomMarginPortrait: bottomMarginPortrait ?? this.bottomMarginPortrait,
      bottomMarginLandscape:
          bottomMarginLandscape ?? this.bottomMarginLandscape,
      outlineWidth: outlineWidth ?? this.outlineWidth,
      shadowEnabled: shadowEnabled ?? this.shadowEnabled,
      backgroundOpacity: backgroundOpacity ?? this.backgroundOpacity,
      colorValue: colorValue ?? this.colorValue,
      bold: bold ?? this.bold,
    );
  }

  double bottomMarginForOrientation({required bool isLandscape}) {
    return (isLandscape ? bottomMarginLandscape : bottomMarginPortrait)
        .clamp(minBottomMargin, maxBottomMargin)
        .toDouble();
  }

  /// Effective logical font size for Flutter [SubtitleView]:
  /// - Portrait: 22sp equivalent * [fontScale]
  /// - Landscape: proportional to viewport height (6% clamped 20..42) * [fontScale]
  double effectiveFontSizeFor(SubtitleViewportMetrics viewport) {
    final scale = fontScale.clamp(minFontScale, maxFontScale);
    if (!viewport.isLandscape) {
      return (portraitBaseFontSize * scale).clamp(12.0, 64.0).toDouble();
    }
    final baseLandscape =
        (viewport.viewportHeight * 0.06).clamp(20.0, 42.0).toDouble();
    return (baseLandscape * scale).clamp(14.0, 72.0).toDouble();
  }

  /// Effective bottom padding in dp for Flutter [SubtitleView].
  /// Keeps subtitles cleanly above the gesture safe area and bottom controls,
  /// never floating into the middle of the frame.
  double effectiveBottomPaddingDp(SubtitleViewportMetrics viewport) {
    final configured = bottomMarginForOrientation(
      isLandscape: viewport.isLandscape,
    );
    final safeBottom = viewport.safeBottomInset.clamp(0.0, 48.0).toDouble();
    var target = configured + safeBottom;

    if (viewport.controlsVisible) {
      final controlClearance =
          (viewport.compactControls ? 56.0 : 88.0) + safeBottom;
      target = math.max(target, controlClearance);
    }

    final maxAllowed = viewport.viewportHeight > 0
        ? math.max(configured, viewport.viewportHeight * 0.35)
        : 168.0;
    return target.clamp(0.0, maxAllowed).toDouble();
  }

  /// Builds media_kit_video [SubtitleViewConfiguration] for SRT/text overlay mode.
  /// When [effectiveLibass] is true, disables Flutter overlay to prevent double subtitles.
  SubtitleViewConfiguration toSubtitleViewConfiguration({
    required bool effectiveLibass,
    SubtitleViewportMetrics viewport = const SubtitleViewportMetrics(),
  }) {
    if (effectiveLibass) {
      return const SubtitleViewConfiguration(visible: false);
    }

    final shadows = <Shadow>[];
    final clampedOutline = outlineWidth.clamp(minOutlineWidth, maxOutlineWidth);
    if (clampedOutline > 0.01) {
      final offset = (clampedOutline * 0.65).clamp(0.5, 2.8);
      final blur = (clampedOutline * 1.1).clamp(0.8, 4.5);
      shadows.addAll([
        Shadow(
          offset: Offset(offset, offset),
          blurRadius: blur,
          color: Colors.black,
        ),
        Shadow(
          offset: Offset(-offset, -offset),
          blurRadius: blur,
          color: Colors.black,
        ),
        Shadow(
          offset: Offset(offset, -offset),
          blurRadius: blur,
          color: Colors.black,
        ),
        Shadow(
          offset: Offset(-offset, offset),
          blurRadius: blur,
          color: Colors.black,
        ),
      ]);
    }
    if (shadowEnabled) {
      shadows.add(
        const Shadow(
          offset: Offset(0.0, 2.0),
          blurRadius: 5.0,
          color: Color(0xDD000000),
        ),
      );
    }

    final clampedBg =
        backgroundOpacity.clamp(minBackgroundOpacity, maxBackgroundOpacity);
    final bgColor = clampedBg > 0.005
        ? Colors.black.withValues(alpha: clampedBg)
        : Colors.transparent;

    return SubtitleViewConfiguration(
      visible: true,
      textScaler: TextScaler.noScaling,
      style: TextStyle(
        height: 1.38,
        color: Color(colorValue),
        fontSize: effectiveFontSizeFor(viewport),
        backgroundColor: bgColor,
        decoration: TextDecoration.none,
        fontWeight: bold ? FontWeight.bold : FontWeight.w500,
        shadows: shadows,
      ),
      textAlign: TextAlign.center,
      padding: EdgeInsets.fromLTRB(
        20.0,
        12.0,
        20.0,
        effectiveBottomPaddingDp(viewport),
      ),
    );
  }

  /// Computes libmpv `sub-margin-y` (in 720p virtual pixels) for plain text/SRT
  /// subtitles rendered via libass.
  int toMpvSubMarginY(SubtitleViewportMetrics viewport) {
    final configured = bottomMarginForOrientation(
      isLandscape: viewport.isLandscape,
    );
    final safeBottom = viewport.isLandscape
        ? viewport.safeBottomInset.clamp(0.0, 36.0).toDouble()
        : 0.0;
    if (configured <= 0 && safeBottom <= 0) {
      return 0;
    }

    // In portrait fillsWindow mode (e.g. local movie), the 16:9 texture is
    // centered vertically with large black bars below, so keep the in-frame
    // margin compact to avoid covering faces inside the 16:9 frame.
    if (!viewport.isLandscape &&
        viewport.fillsWindow &&
        viewport.viewportHeight > viewport.viewportWidth * 1.15) {
      return configured.round().clamp(0, 88);
    }

    final effectiveHeight = viewport.isLandscape
        ? math.max(viewport.viewportHeight, 240.0)
        : math.max(
            math.min(viewport.viewportHeight, viewport.viewportWidth * 9 / 16),
            200.0,
          );
    final ratio = ((configured + safeBottom) / effectiveHeight).clamp(0.0, 0.22);
    return (ratio * 720.0).round().clamp(0, 160);
  }

  /// Computes ASS `MarginV` passed to libass via `sub-ass-force-style` /
  /// `sub-ass-style-overrides`. Anchors ASS lines cleanly above the bottom safe
  /// area without shifting them into the middle of the picture.
  int toLibassMarginV(SubtitleViewportMetrics viewport) {
    final configured = bottomMarginForOrientation(
      isLandscape: viewport.isLandscape,
    );
    final safeBottom = viewport.isLandscape
        ? viewport.safeBottomInset.clamp(0.0, 32.0).toDouble()
        : 0.0;
    if (configured <= 0 && safeBottom <= 0) {
      return 0;
    }
    return (configured + safeBottom).round().clamp(0, 120);
  }

  /// Builds the libass `force_style` / `style-overrides` clause.
  String toMpvAssForceStyle(SubtitleViewportMetrics viewport) {
    return 'MarginV=${toLibassMarginV(viewport)}';
  }

  /// Formats [colorValue] as MPV hex color `#RRGGBB`.
  String toMpvSubColor() {
    final rgb = colorValue & 0x00FFFFFF;
    return '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }

  /// Formats [backgroundOpacity] as MPV `#AARRGGBB` black backing strip color.
  String toMpvSubBackColor() {
    final clamped =
        backgroundOpacity.clamp(minBackgroundOpacity, maxBackgroundOpacity);
    final alpha = (clamped * 255).round().clamp(0, 255);
    return '#${alpha.toRadixString(16).padLeft(2, '0').toUpperCase()}000000';
  }

  /// Full MPV subtitle property map for libass native rendering.
  Map<String, String> toMpvProperties({
    SubtitleViewportMetrics viewport = const SubtitleViewportMetrics(),
    double? delaySeconds,
  }) {
    final forceStyle = toMpvAssForceStyle(viewport);
    final clampedOutline =
        outlineWidth.clamp(minOutlineWidth, maxOutlineWidth).toDouble();
    final hasBg = backgroundOpacity > 0.01;

    return <String, String>{
      'sub-scale': fontScale.clamp(minFontScale, maxFontScale).toStringAsFixed(2),
      'sub-font-size': viewport.isLandscape ? '44' : '48',
      // Always anchor to the bottom edge so subtitles never float in mid-frame.
      'sub-pos': '100',
      'sub-margin-y': toMpvSubMarginY(viewport).toString(),
      'sub-ass-override': 'yes',
      'sub-ass-force-margins': 'yes',
      'sub-ass-force-style': forceStyle,
      'sub-ass-style-overrides': forceStyle,
      'sub-color': toMpvSubColor(),
      'sub-bold': bold ? 'yes' : 'no',
      'sub-border-size': clampedOutline.toStringAsFixed(1),
      'sub-border-color': '#FF000000',
      'sub-shadow-offset': shadowEnabled ? '1.5' : '0',
      'sub-shadow-color': '#99000000',
      'sub-back-color': toMpvSubBackColor(),
      'sub-border-style': hasBg ? 'background-box' : 'outline-and-shadow',
      if (delaySeconds != null) 'sub-delay': delaySeconds.toStringAsFixed(2),
    };
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is PlayerSubtitleStyle &&
        other.useLibass == useLibass &&
        other.fontScale == fontScale &&
        other.bottomMarginPortrait == bottomMarginPortrait &&
        other.bottomMarginLandscape == bottomMarginLandscape &&
        other.outlineWidth == outlineWidth &&
        other.shadowEnabled == shadowEnabled &&
        other.backgroundOpacity == backgroundOpacity &&
        other.colorValue == colorValue &&
        other.bold == bold;
  }

  @override
  int get hashCode => Object.hash(
        useLibass,
        fontScale,
        bottomMarginPortrait,
        bottomMarginLandscape,
        outlineWidth,
        shadowEnabled,
        backgroundOpacity,
        colorValue,
        bold,
      );
}
