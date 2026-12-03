import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:kazumi/services/storage/storage.dart';

/// User-selectable video decoding mode exposed in the player for fixed-source
/// media (local files and Jellyfin).
enum PlayerDecodeMode {
  auto(
    storageValue: 'auto',
    label: '自动',
    buttonLabel: '解码',
    description: '优先使用安全硬解，不支持时自动回退软解',
  ),
  hardware(
    storageValue: 'hardware',
    label: '硬解',
    buttonLabel: '硬解',
    description: '强制尝试硬件解码器',
  ),
  software(
    storageValue: 'software',
    label: '软解',
    buttonLabel: '软解',
    description: '使用 CPU 软件解码 (FFmpeg/lavc)',
  );

  const PlayerDecodeMode({
    required this.storageValue,
    required this.label,
    required this.buttonLabel,
    required this.description,
  });

  final String storageValue;
  final String label;
  final String buttonLabel;
  final String description;

  static PlayerDecodeMode? tryParse(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final mode in PlayerDecodeMode.values) {
      if (mode.storageValue == normalized) {
        return mode;
      }
    }
    return null;
  }

  /// Loads persisted decode mode, falling back to legacy [SettingsKeys.hAenable]
  /// when the new independent key has not been set yet.
  static PlayerDecodeMode fromStorage() {
    try {
      final raw = GStorage.getSetting(SettingsKeys.playerDecodeMode);
      final parsed = tryParse(raw);
      if (parsed != null) {
        return parsed;
      }
      final legacyHa = GStorage.getSetting(SettingsKeys.hAenable);
      return legacyHa ? PlayerDecodeMode.auto : PlayerDecodeMode.software;
    } catch (_) {
      return PlayerDecodeMode.auto;
    }
  }

  static Future<void> saveToStorage(PlayerDecodeMode mode) async {
    await GStorage.putSetting(SettingsKeys.playerDecodeMode, mode.storageValue);
  }

  /// Resolves the libmpv `hwdec` property value for [mode].
  static String resolveMpvHwdec(
    PlayerDecodeMode mode, {
    String? configuredHardwareDecoder,
    String? videoRenderer,
    bool? isAndroid,
    bool? isWindows,
    bool? isMacOS,
    bool? isIOS,
    bool? isLinux,
  }) {
    final configured = (configuredHardwareDecoder ?? '').trim();
    final renderer = (videoRenderer ?? '').trim();
    final android = isAndroid ?? Platform.isAndroid;
    final windows = isWindows ?? Platform.isWindows;
    final macos = isMacOS ?? Platform.isMacOS;
    final ios = isIOS ?? Platform.isIOS;
    final linux = isLinux ?? Platform.isLinux;

    switch (mode) {
      case PlayerDecodeMode.software:
        return 'no';
      case PlayerDecodeMode.auto:
        if (renderer == 'mediacodec_embed') {
          return 'mediacodec';
        }
        if (configured == 'auto' ||
            configured == 'auto-safe' ||
            configured == 'auto-copy') {
          return configured;
        }
        return 'auto-safe';
      case PlayerDecodeMode.hardware:
        if (renderer == 'mediacodec_embed') {
          return 'mediacodec';
        }
        if (configured.isNotEmpty &&
            configured != 'auto' &&
            configured != 'auto-safe' &&
            configured != 'auto-copy' &&
            configured != 'no') {
          return configured;
        }
        if (android) {
          return 'mediacodec,mediacodec-copy';
        }
        if (windows) {
          return 'd3d11va,d3d11va-copy,dxva2-copy';
        }
        if (macos || ios) {
          return 'videotoolbox,videotoolbox-copy';
        }
        if (linux) {
          return 'vaapi,vaapi-copy,nvdec,nvdec-copy';
        }
        return 'yes';
    }
  }
}

/// Formats MPV's live `hwdec-current` and video codec into a concise status
/// string such as `hardware · mediacodec` or `software · h264`.
String formatActualDecoderLabel({
  String? hwdecCurrent,
  String? videoCodec,
  bool hasVideoFrame = false,
}) {
  final hw = (hwdecCurrent ?? '').trim().toLowerCase();
  if (hw.isNotEmpty && hw != 'no' && hw != 'none' && hw != 'null') {
    return 'hardware · $hw';
  }
  final codec = (videoCodec ?? '').trim().toLowerCase();
  if (codec.isNotEmpty && codec != 'null' && codec != 'none') {
    return 'software · $codec';
  }
  if (hasVideoFrame || hw == 'no') {
    return 'software · lavc';
  }
  return '检测中…';
}

@immutable
class PlayerDecodeState {
  const PlayerDecodeState({
    required this.mode,
    required this.actualDecoderLabel,
    this.switching = false,
  });

  final PlayerDecodeMode mode;
  final String actualDecoderLabel;
  final bool switching;

  PlayerDecodeState copyWith({
    PlayerDecodeMode? mode,
    String? actualDecoderLabel,
    bool? switching,
  }) {
    return PlayerDecodeState(
      mode: mode ?? this.mode,
      actualDecoderLabel: actualDecoderLabel ?? this.actualDecoderLabel,
      switching: switching ?? this.switching,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PlayerDecodeState &&
        other.mode == mode &&
        other.actualDecoderLabel == actualDecoderLabel &&
        other.switching == switching;
  }

  @override
  int get hashCode => Object.hash(mode, actualDecoderLabel, switching);
}
