import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:kazumi/app_module.dart';
import 'package:kazumi/app_widget.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/settings/theme_provider.dart';
import 'package:path_provider/path_provider.dart';
import 'package:kazumi/services/deep_links/app_deep_links.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/download/download_directory_service.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:kazumi/services/network/metered_network_service.dart';
import 'package:kazumi/services/network/network_connectivity_monitor.dart';
import 'package:kazumi/services/bili/bili_licenses.dart';
import 'package:kazumi/services/network/ech_http_licenses.dart';
import 'package:kazumi/services/network/proxy_manager.dart';
import 'package:kazumi/services/network/service_host_migration.dart';
import 'package:kazumi/services/network/system_proxy_service.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';
import 'package:kazumi/pages/error/storage_error_page.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:kazumi/utils/device.dart';
import 'package:kazumi/services/platform/desktop_window_config.dart';
import 'package:kazumi/services/platform/msix_path_provider.dart';
import 'package:kazumi/services/platform/webview_feature_service.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/navigation.dart';

/// Queues the disk/SAF and platform-channel probes that the first frame does
/// not need, and runs them once the first frame is on screen, at idle
/// priority, so a slow disk or storage grant cannot delay startup.
///
/// Anything settings, theme or the first screen reads from stays in [main]
/// before `runApp`; see [_restoreDownloadDirectoryAccess] and
/// [_initializeWebViewFeatures] for why these two are safe to defer.
void _scheduleStartupDeferredWork() {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    SchedulerBinding.instance.scheduleTask(() {
      unawaited(_restoreDownloadDirectoryAccess());
      unawaited(_initializeWebViewFeatures());
    }, Priority.idle);
  });
}

/// Restores sandbox access to a custom downloads directory (macOS secure
/// bookmarks). Nothing on the first screen reads downloads, and
/// `DownloadDirectoryService.getDownloadDirectory` awaits the same future, so
/// the first download still observes the restored grant.
Future<void> _restoreDownloadDirectoryAccess() async {
  try {
    await DownloadDirectoryService().restoreAccess();
  } catch (e, stackTrace) {
    KazumiLogger().e(
      'Startup: failed to restore download directory access',
      error: e,
      stackTrace: stackTrace,
    );
  }
}

/// Probes Android WebView feature support. Only affects which WebView
/// controller variant a later video parse uses, and the getter falls back to
/// `false` (the conservative path) until the probe lands.
Future<void> _initializeWebViewFeatures() async {
  if (!Platform.isAndroid) {
    return;
  }
  try {
    await WebViewFeatureService.initialize();
  } catch (e, stackTrace) {
    KazumiLogger().e(
      'Startup: failed to probe WebView features',
      error: e,
      stackTrace: stackTrace,
    );
  }
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerMsixPathProvider();
  AppDeepLinks().start();
  registerEchHttpLicenses();
  registerBiliThirdPartyLicenses();
  MediaKit.ensureInitialized();
  if (Platform.isAndroid || Platform.isIOS) {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      statusBarColor: Colors.transparent,
    ));
  }

  try {
    final hivePath = '${(await getApplicationSupportDirectory()).path}/hive';
    await Hive.initFlutter(hivePath);
    await GStorage.init();
  } catch (e) {
    debugPrint('Storage initialization failed: $e');

    if (isDesktop()) {
      await windowManager.ensureInitialized();
      windowManager.waitUntilReadyToShow(null, () async {
        // window_manager controls desktop visibility to avoid startup flicker.
        await windowManager.show();
        await windowManager.focus();
      });
    }
    runApp(MaterialApp(
        title: '初始化失败',
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const [
          Locale.fromSubtags(
              languageCode: 'zh', scriptCode: 'Hans', countryCode: "CN")
        ],
        locale: const Locale.fromSubtags(
            languageCode: 'zh', scriptCode: 'Hans', countryCode: "CN"),
        builder: (context, child) {
          return const StorageErrorPage();
        }));
    return;
  }
  // 首次启动时从现有服务配置只读提取共享服务主机，避免影响启动。
  try {
    await migrateServiceHostsIfNeeded();
  } catch (e) {
    KazumiLogger().w('ServiceHost: startup migration failed', error: e);
  }
  final showWindowButton = DesktopWindowConfig.showWindowButton;
  if (isDesktop()) {
    await windowManager.ensureInitialized();
    final lowResolution = await isLowResolution();
    final windowOptions = WindowOptions(
      size: lowResolution ? const Size(840, 600) : const Size(1280, 860),
      center: true,
      skipTaskbar: false,
      // macOS embeds native buttons in the Flutter view.
      titleBarStyle: (Platform.isMacOS || !showWindowButton)
          ? TitleBarStyle.hidden
          : TitleBarStyle.normal,
      windowButtonVisibility: showWindowButton,
      title: 'Kazumi',
    );
    // Hidden title bar resizes twice here; a frame rasterized in between can
    // pin the Windows swap chain to a stale size, stretching every later frame.
    if (Platform.isWindows) WidgetsBinding.instance.deferFirstFrame();
    windowManager.waitUntilReadyToShow(windowOptions, () async {
      if (Platform.isWindows) WidgetsBinding.instance.allowFirstFrame();
      // window_manager controls desktop visibility to avoid startup flicker.
      await windowManager.show();
      await windowManager.focus();
    });
  }
  if (Platform.isWindows) {
    SystemProxyService.init();
  }
  await MeteredNetworkService.refresh();
  NetworkConnectivityMonitor.instance.start();
  ProxyManager.applyProxy();
  // Registered before the first frame is produced so it fires right after it.
  _scheduleStartupDeferredWork();
  runApp(
    ModularApp(
      module: appModule,
      navigatorKey: rootNavigatorKey,
      navigatorObservers: [KazumiDialog.observer, rootRouteObserver],
      defaultTransition: TransitionType.material,
      provide: (scoped) {
        scoped.addChangeNotifier<ThemeProvider>(ThemeProvider.new);
      },
      child: const AppWidget(),
    ),
  );
}
