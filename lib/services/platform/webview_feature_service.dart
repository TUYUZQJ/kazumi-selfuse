import 'dart:io';

import 'package:flutter_inappwebview_platform_interface/flutter_inappwebview_platform_interface.dart';

class WebViewFeatureService {
  WebViewFeatureService._();

  static bool? _isDocumentStartScriptSupported;
  static Future<void>? _initialization;

  /// Probes platform WebView features once. Startup runs this after the first
  /// frame; until it lands [isDocumentStartScriptSupported] stays `false`, the
  /// conservative path that only changes which controller variant is used.
  static Future<void> initialize() => _initialization ??= _probe();

  static Future<void> _probe() async {
    if (Platform.isAndroid) {
      _isDocumentStartScriptSupported = await PlatformWebViewFeature.static()
          .isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT);
    }
  }

  static bool get isDocumentStartScriptSupported =>
      _isDocumentStartScriptSupported ?? false;
}
