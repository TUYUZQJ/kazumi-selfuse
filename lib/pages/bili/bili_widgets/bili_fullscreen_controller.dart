// B 站播放页全屏方向与系统栏协调器。
//
// 设计依据：
// - Flutter `SystemChrome.setPreferredOrientations`：传入 `[landscapeLeft, landscapeRight]`
//   在 Android 映射为 `SCREEN_ORIENTATION_SENSOR_LANDSCAPE`（允许双横屏自由翻转）；
//   退出时先切 `portraitUp` 立即回正竖屏，页面释放后再传空列表 `[]`
//   （`SCREEN_ORIENTATION_UNSPECIFIED`），交还系统自动旋转策略而不锁死竖屏。
// - Android 侧同步 `DisplayModeService.setSystemBarsHidden/releaseSystemBars`，
//   避免弹出底部清晰度菜单或焦点变化触发 `MainActivity.onWindowFocusChanged` 时把系统栏重新拉出来。

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/platform/display_mode_service.dart';
import 'package:kazumi/utils/device.dart';

typedef BiliOrientationSetter = Future<void> Function(
  List<DeviceOrientation> orientations,
);
typedef BiliSystemUiModeSetter = Future<void> Function(SystemUiMode mode);
typedef BiliAndroidSystemBarsSetter = Future<void> Function({
  required Object owner,
  required bool hidden,
});

/// B 站播放页全屏方向与系统栏协调器。
class BiliFullscreenController {
  BiliFullscreenController({
    bool Function()? isDesktopPlatform,
    bool Function()? isAndroidPlatform,
    BiliOrientationSetter? setPreferredOrientations,
    BiliSystemUiModeSetter? setEnabledSystemUIMode,
    BiliAndroidSystemBarsSetter? setAndroidSystemBarsHidden,
  }) : _isDesktopPlatform = isDesktopPlatform ?? isDesktop,
       _isAndroidPlatform = isAndroidPlatform ?? (() => Platform.isAndroid),
       _setPreferredOrientations =
           setPreferredOrientations ?? SystemChrome.setPreferredOrientations,
       _setEnabledSystemUIMode =
           setEnabledSystemUIMode ?? SystemChrome.setEnabledSystemUIMode,
       _setAndroidSystemBarsHidden =
           setAndroidSystemBarsHidden ?? _defaultSetAndroidSystemBarsHidden;

  /// 全局默认单例，供 `BiliPlayerPage` 共享活动全屏页所有权栈。
  static final BiliFullscreenController instance = BiliFullscreenController();

  /// 进入横屏全屏时的目标方向集合（支持左右横屏随传感器翻转）。
  static const List<DeviceOrientation> landscapeOrientations =
      <DeviceOrientation>[
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ];

  /// 退出全屏时立即回正的竖屏方向。
  static const List<DeviceOrientation> portraitOrientations =
      <DeviceOrientation>[DeviceOrientation.portraitUp];

  /// 交回系统默认方向策略（遵循用户设备的系统自动旋转开关）。
  static const List<DeviceOrientation> systemDefaultOrientations =
      <DeviceOrientation>[];

  final bool Function() _isDesktopPlatform;
  final bool Function() _isAndroidPlatform;
  final BiliOrientationSetter _setPreferredOrientations;
  final BiliSystemUiModeSetter _setEnabledSystemUIMode;
  final BiliAndroidSystemBarsSetter _setAndroidSystemBarsHidden;

  final List<Object> _activeOwners = <Object>[];
  bool _systemBarsHidden = false;
  bool _currentlyInLandscapeLock = false;
  bool _needsSystemOrientationRelease = false;
  bool _portraitRestoreRequested = false;
  // 仅在真正重新进入全屏时递增：用于取消旧的退出/释放队列，而不让 dispose 误杀同一次退出里的竖屏回正。
  int _enterGeneration = 0;
  Future<void> _serialQueue = Future<void>.value();

  bool get hasActiveFullscreen => _activeOwners.isNotEmpty;
  bool get isOrientationLockedToLandscape => _currentlyInLandscapeLock;

  static Future<void> _defaultSetAndroidSystemBarsHidden({
    required Object owner,
    required bool hidden,
  }) {
    if (hidden) {
      return DisplayModeService.setSystemBarsHidden(owner: owner, hidden: true);
    }
    return DisplayModeService.releaseSystemBars(owner);
  }

  /// 进入全屏播放页。
  ///
  /// - 桌面端不干预屏幕方向，保持原有全屏路由行为。
  /// - 移动端隐藏状态栏/导航栏；若当前不在横屏（或正处于上次退出的回正竖屏过渡中），
  ///   强制切换为横屏；若已在横屏则跳过重复的方向请求以避免闪烁。
  Future<void> enterFullscreen({
    required Object owner,
    required Orientation currentOrientation,
  }) {
    if (_isDesktopPlatform()) {
      return Future<void>.value();
    }
    if (!_activeOwners.contains(owner)) {
      _activeOwners.add(owner);
    }
    final shouldHideBars = !_systemBarsHidden;
    final shouldLockLandscape =
        !_currentlyInLandscapeLock &&
        (currentOrientation != Orientation.landscape ||
            _portraitRestoreRequested);
    if (!shouldHideBars && !shouldLockLandscape) {
      return _serialQueue;
    }

    final enterGeneration = ++_enterGeneration;
    if (shouldHideBars) {
      _systemBarsHidden = true;
    }
    if (shouldLockLandscape) {
      _currentlyInLandscapeLock = true;
      _needsSystemOrientationRelease = true;
    }
    _portraitRestoreRequested = false;

    return _enqueue(() async {
      if (enterGeneration != _enterGeneration) return;
      if (shouldHideBars) {
        await _applySystemBars(hidden: true);
      }
      if (enterGeneration != _enterGeneration) return;
      if (shouldLockLandscape) {
        await _attempt(
          () => _setPreferredOrientations(landscapeOrientations),
        );
      }
    });
  }

  /// 主动退出全屏（点击退出全屏按钮或系统返回键，在路由弹出前调用）。
  ///
  /// 仅当最后一个活动全屏页退出时恢复系统栏与竖屏；若由前一次进入强制锁定了横屏，
  /// 先立即请求 `portraitUp`，待页面 `dispose` 时再释放为系统默认方向策略 `[]`。
  Future<void> exitFullscreen({required Object owner}) {
    if (_isDesktopPlatform()) {
      return Future<void>.value();
    }
    _activeOwners.remove(owner);
    if (_activeOwners.isNotEmpty) {
      return Future<void>.value();
    }

    final shouldShowBars = _systemBarsHidden;
    final shouldRestorePortrait = _currentlyInLandscapeLock;
    if (!shouldShowBars && !shouldRestorePortrait) {
      return _serialQueue;
    }

    final exitGeneration = _enterGeneration;
    if (shouldShowBars) {
      _systemBarsHidden = false;
    }
    if (shouldRestorePortrait) {
      _currentlyInLandscapeLock = false;
      _portraitRestoreRequested = true;
    }

    return _enqueue(() async {
      if (exitGeneration != _enterGeneration) return;
      if (shouldShowBars) {
        await _applySystemBars(hidden: false);
      }
      if (exitGeneration != _enterGeneration) return;
      if (shouldRestorePortrait) {
        await _attempt(
          () => _setPreferredOrientations(portraitOrientations),
        );
      }
    });
  }

  /// 全屏页 `dispose` 时的兜底释放。
  ///
  /// - 正常退出路径下（`exitFullscreen` 已回正 `portraitUp`），此时路由退场动画已结束，
  ///   将方向限制释放为 `[]`，恢复设备原有的系统自动旋转能力。
  /// - 异常移除路径下（未经过 `exitFullscreen` 直接销毁），依次回正 `portraitUp` 并释放为 `[]`，
  ///   同时确保系统栏恢复显示，绝不把应用卡死在横屏或沉浸态。
  Future<void> releaseOnDispose({required Object owner}) {
    if (_isDesktopPlatform()) {
      return Future<void>.value();
    }
    _activeOwners.remove(owner);
    if (_activeOwners.isNotEmpty) {
      return Future<void>.value();
    }

    final shouldShowBars = _systemBarsHidden;
    final needsPortraitFirst = _currentlyInLandscapeLock;
    final needsSystemRelease = _needsSystemOrientationRelease;
    if (!shouldShowBars && !needsPortraitFirst && !needsSystemRelease) {
      return Future<void>.value();
    }

    final disposeGeneration = _enterGeneration;
    _systemBarsHidden = false;
    _currentlyInLandscapeLock = false;
    _needsSystemOrientationRelease = false;
    _portraitRestoreRequested = false;

    return _enqueue(() async {
      if (disposeGeneration != _enterGeneration) return;
      if (shouldShowBars) {
        await _applySystemBars(hidden: false);
      }
      if (disposeGeneration != _enterGeneration) return;
      if (needsPortraitFirst) {
        await _attempt(
          () => _setPreferredOrientations(portraitOrientations),
        );
      }
      if (disposeGeneration != _enterGeneration) return;
      if (needsSystemRelease) {
        await _attempt(
          () => _setPreferredOrientations(systemDefaultOrientations),
        );
      }
    });
  }

  Future<void> _applySystemBars({
    required bool hidden,
  }) async {
    await _attempt(
      () => _setEnabledSystemUIMode(
        hidden ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      ),
    );
    if (_isAndroidPlatform()) {
      // 使用协调器自身作为 DisplayModeService 所有者，避免多个全屏页交替时所有权错配。
      await _attempt(
        () => _setAndroidSystemBarsHidden(owner: this, hidden: hidden),
      );
    }
  }

  Future<void> _enqueue(Future<void> Function() task) {
    return _serialQueue = _serialQueue.then((_) => task());
  }

  Future<void> _attempt(Future<void> Function() operation) async {
    try {
      await operation();
    } catch (error, stackTrace) {
      KazumiLogger().w(
        'BiliPlayer: fullscreen orientation/system UI update failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}
