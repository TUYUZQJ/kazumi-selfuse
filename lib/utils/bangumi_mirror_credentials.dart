import 'package:flutter/foundation.dart';

// Bangumi mirror API credentials for the search signature flow.
// Release/PR CI injects them via --dart-define=KAZUMI_APPID / KAZUMI_KEY.
const Map<String, String> _defaultBangumiMirrorCredentials = {
  'id': String.fromEnvironment('KAZUMI_APPID'),
  'value': String.fromEnvironment('KAZUMI_KEY'),
};

typedef BangumiMirrorCredentialsProvider = Map<String, String> Function();

BangumiMirrorCredentialsProvider _bangumiMirrorCredentialsProvider =
    _readDefaultBangumiMirrorCredentials;

Map<String, String> _readDefaultBangumiMirrorCredentials() =>
    _defaultBangumiMirrorCredentials;

/// Active Bangumi mirror API credentials.
///
/// Defaults to compile-time `--dart-define` values (`KAZUMI_APPID` /
/// `KAZUMI_KEY`). Tests may override this provider via
/// [setBangumiMirrorCredentialsProviderForTesting] and restore it via
/// [resetBangumiMirrorCredentialsProviderForTesting].
Map<String, String> get bangumiMirrorCredentials =>
    _bangumiMirrorCredentialsProvider();

/// 是否注入了镜像签名凭据。
///
/// 未注入时（本地或自建 CI 编译）签名必然无效，调用方应跳过签名并改用免签名镜像，
/// 否则镜像会以 401 invalid request signature 拒绝请求，搜索恒为空。
bool get hasBangumiMirrorCredentials =>
    (bangumiMirrorCredentials['id']?.trim() ?? '').isNotEmpty &&
    (bangumiMirrorCredentials['value']?.trim() ?? '').isNotEmpty;

@visibleForTesting
void setBangumiMirrorCredentialsProviderForTesting(
  BangumiMirrorCredentialsProvider provider,
) {
  _bangumiMirrorCredentialsProvider = provider;
}

@visibleForTesting
void resetBangumiMirrorCredentialsProviderForTesting() {
  _bangumiMirrorCredentialsProvider = _readDefaultBangumiMirrorCredentials;
}
