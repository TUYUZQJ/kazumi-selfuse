import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';

const startupUpdateCheckDelay = Duration(milliseconds: 500);

/// Runs the startup update check independently from the page that scheduled it.
///
/// Startup pages are normally disposed as soon as they navigate to the app
/// shell, so this work must not depend on their [State.mounted] value.
Future<void> runStartupUpdateCheck({
  required bool Function() isEnabled,
  required Future<void> Function() checkForUpdate,
  Duration delay = startupUpdateCheckDelay,
}) async {
  await Future<void>.delayed(delay);
  if (!isEnabled()) {
    return;
  }
  await checkForUpdate();
}

/// Evaluates whether the active connectivity transports satisfy the Wi-Fi-only
/// automatic update check policy.
///
/// Wi-Fi and Ethernet (including alongside a VPN such as Tailscale) are always
/// allowed; cellular connections (including `[mobile, vpn]`) are blocked. On
/// desktop platforms, `other` and `vpn` are permitted when neither `mobile` nor
/// `none` is reported.
bool isWifiAllowedForAutoUpdate(
  List<ConnectivityResult> results, {
  bool? isDesktopOverride,
}) {
  if (results.contains(ConnectivityResult.wifi) ||
      results.contains(ConnectivityResult.ethernet)) {
    return true;
  }
  if (results.contains(ConnectivityResult.mobile)) {
    return false;
  }
  if (results.isEmpty || results.contains(ConnectivityResult.none)) {
    return false;
  }
  final isDesktopPlatform = isDesktopOverride ??
      (Platform.isWindows || Platform.isMacOS || Platform.isLinux);
  if (isDesktopPlatform) {
    return results.contains(ConnectivityResult.other) ||
        results.contains(ConnectivityResult.vpn);
  }
  return false;
}

/// Queries current network connectivity and evaluates
/// [isWifiAllowedForAutoUpdate].
///
/// Falls back to `true` on desktop and `false` on mobile if connectivity cannot
/// be queried within 3 seconds.
Future<bool> checkWifiAllowedForAutoUpdate({
  Future<List<ConnectivityResult>> Function()? connectivityChecker,
  bool? isDesktopOverride,
}) async {
  final isDesktopPlatform = isDesktopOverride ??
      (Platform.isWindows || Platform.isMacOS || Platform.isLinux);
  try {
    final checker =
        connectivityChecker ?? () => Connectivity().checkConnectivity();
    final results = await checker().timeout(const Duration(seconds: 3));
    return isWifiAllowedForAutoUpdate(
      results,
      isDesktopOverride: isDesktopPlatform,
    );
  } catch (_) {
    return isDesktopPlatform;
  }
}
