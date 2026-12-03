import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:kazumi/services/storage/feature_flags.dart';

class AndroidCaptionBar {
  static const MethodChannel _channel =
      MethodChannel('com.predidit.kazumi/caption_bar');

  static final ValueNotifier<double> topInset = ValueNotifier<double>(0);

  static bool _initialized = false;
  static bool _handlerAttached = false;

  static bool get isEnabled => FeatureFlags.immersiveBars;

  static void _attachHandlerIfNeeded() {
    if (_handlerAttached || !Platform.isAndroid) {
      return;
    }
    _handlerAttached = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onCaptionBarTopInsetChanged') {
        if (!isEnabled) {
          _setTopInset(0);
          return;
        }
        final Object? value = call.arguments is Map
            ? (call.arguments as Map)['topInset']
            : call.arguments;
        _setTopInset(value);
      }
    });
  }

  static void ensureInitialized() {
    if (!isEnabled || _initialized || !Platform.isAndroid) {
      return;
    }
    _initialized = true;
    _attachHandlerIfNeeded();
    unawaited(refresh());
  }

  static Future<void> setEnabled(bool enabled) async {
    if (!enabled) {
      _initialized = false;
      _setTopInset(0);
      if (!Platform.isAndroid) {
        return;
      }
      try {
        await _channel.invokeMethod<void>(
          'setImmersiveCaptionBarEnabled',
          {'enabled': false},
        );
      } catch (_) {}
      return;
    }

    if (!Platform.isAndroid) {
      return;
    }
    _attachHandlerIfNeeded();
    _initialized = true;
    try {
      await _channel.invokeMethod<void>(
        'setImmersiveCaptionBarEnabled',
        {'enabled': true},
      );
    } catch (_) {}
    await refresh();
  }

  static Future<void> syncFromSettings() async {
    if (isEnabled) {
      await setEnabled(true);
    }
  }

  static Future<void> refresh() async {
    if (!Platform.isAndroid || !isEnabled) {
      _setTopInset(0);
      return;
    }
    try {
      final double inset =
          (await _channel.invokeMethod<num>('getCaptionBarTopInset'))
                  ?.toDouble() ??
              0;
      _setTopInset(inset);
    } catch (_) {
      _setTopInset(0);
    }
  }

  @visibleForTesting
  static void setTopInsetForTest(double inset) {
    topInset.value = inset;
  }

  static void _setTopInset(Object? value) {
    final double inset = value is num ? value.toDouble() : 0;
    if (topInset.value == inset) {
      return;
    }
    topInset.value = inset;
  }
}
