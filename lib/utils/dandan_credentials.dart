import 'package:flutter/foundation.dart';
import 'package:kazumi/services/storage/storage.dart';

/// Source of the currently active DanDanPlay API credentials.
enum DandanCredentialsSource {
  runtime,
  compileTime,
  none,
}

/// Resolved DanDanPlay API credentials and their origin.
class DandanCredentials {
  const DandanCredentials({
    required this.appId,
    required this.appSecret,
    required this.source,
  });

  static const empty = DandanCredentials(
    appId: '',
    appSecret: '',
    source: DandanCredentialsSource.none,
  );

  final String appId;
  final String appSecret;
  final DandanCredentialsSource source;

  bool get isConfigured => appId.isNotEmpty && appSecret.isNotEmpty;
  bool get isEmpty => !isConfigured;
}

/// Compile-time DanDanPlay credentials injected via
/// `--dart-define=DANDANAPI_APPID` / `--dart-define=DANDANAPI_KEY`.
const String compileTimeDandanAppId = String.fromEnvironment('DANDANAPI_APPID');
const String compileTimeDandanAppSecret =
    String.fromEnvironment('DANDANAPI_KEY');

/// User-facing guidance message when DanDanPlay credentials are missing.
const String dandanCredentialsMissingMessage =
    '未配置弹弹play凭据，弹幕不可用。前往 设置 → 弹幕服务凭据 填写，或在弹弹play开发者中心申请';

typedef DandanCompileTimeCredentialsProvider =
    ({String appId, String appSecret}) Function();

DandanCompileTimeCredentialsProvider _compileTimeDandanCredentialsProvider =
    _readDefaultCompileTimeDandanCredentials;

({String appId, String appSecret}) _readDefaultCompileTimeDandanCredentials() =>
    (
      appId: compileTimeDandanAppId,
      appSecret: compileTimeDandanAppSecret,
    );

@visibleForTesting
void setCompileTimeDandanCredentialsProviderForTesting(
  DandanCompileTimeCredentialsProvider provider,
) {
  _compileTimeDandanCredentialsProvider = provider;
}

@visibleForTesting
void resetCompileTimeDandanCredentialsProviderForTesting() {
  _compileTimeDandanCredentialsProvider =
      _readDefaultCompileTimeDandanCredentials;
}

/// Resolves active DanDanPlay API credentials with priority:
/// 1. Runtime Hive-persisted credentials (both AppId and AppSecret non-empty)
/// 2. Compile-time `--dart-define` credentials (both AppId and AppSecret non-empty)
/// 3. [DandanCredentials.empty]
///
/// Never mixes a runtime AppId with a compile-time AppSecret (or vice versa).
DandanCredentials resolveDandanCredentials({
  String? runtimeAppId,
  String? runtimeAppSecret,
  String? compileTimeAppId,
  String? compileTimeAppSecret,
}) {
  final resolvedRuntimeAppId =
      (runtimeAppId ?? GStorage.tryGetSetting<String>(SettingsKeys.dandanAppId))
          .trim();
  final resolvedRuntimeAppSecret =
      (runtimeAppSecret ??
              GStorage.tryGetSetting<String>(SettingsKeys.dandanAppSecret))
          .trim();
  if (resolvedRuntimeAppId.isNotEmpty && resolvedRuntimeAppSecret.isNotEmpty) {
    return DandanCredentials(
      appId: resolvedRuntimeAppId,
      appSecret: resolvedRuntimeAppSecret,
      source: DandanCredentialsSource.runtime,
    );
  }

  final ({String appId, String appSecret})? defaultCompileTime =
      (compileTimeAppId == null || compileTimeAppSecret == null)
          ? _compileTimeDandanCredentialsProvider()
          : null;
  final resolvedCompileTimeAppId =
      (compileTimeAppId ?? defaultCompileTime!.appId).trim();
  final resolvedCompileTimeAppSecret =
      (compileTimeAppSecret ?? defaultCompileTime!.appSecret).trim();
  if (resolvedCompileTimeAppId.isNotEmpty &&
      resolvedCompileTimeAppSecret.isNotEmpty) {
    return DandanCredentials(
      appId: resolvedCompileTimeAppId,
      appSecret: resolvedCompileTimeAppSecret,
      source: DandanCredentialsSource.compileTime,
    );
  }

  return DandanCredentials.empty;
}

/// Whether valid DanDanPlay API credentials are currently available.
bool get hasDandanCredentials => resolveDandanCredentials().isConfigured;

/// Live active DanDanPlay API credentials map for backwards compatibility.
Map<String, String> get dandanCredentials {
  final resolved = resolveDandanCredentials();
  return {'id': resolved.appId, 'value': resolved.appSecret};
}

/// Reads the raw trimmed runtime DanDanPlay credentials stored in Hive.
({String appId, String appSecret}) readRuntimeDandanCredentials() {
  return (
    appId: GStorage.tryGetSetting(SettingsKeys.dandanAppId).trim(),
    appSecret: GStorage.tryGetSetting(SettingsKeys.dandanAppSecret).trim(),
  );
}

/// Persists trimmed runtime DanDanPlay credentials to Hive and flushes.
Future<void> saveRuntimeDandanCredentials({
  required String appId,
  required String appSecret,
}) async {
  await GStorage.putSetting(SettingsKeys.dandanAppId, appId.trim());
  await GStorage.putSetting(SettingsKeys.dandanAppSecret, appSecret.trim());
  await GStorage.flushSettings();
}

/// Clears runtime DanDanPlay credentials in Hive and flushes.
Future<void> clearRuntimeDandanCredentials() async {
  await GStorage.putSetting(SettingsKeys.dandanAppId, '');
  await GStorage.putSetting(SettingsKeys.dandanAppSecret, '');
  await GStorage.flushSettings();
}
