import 'package:kazumi/services/storage/settings_keys.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/crypto.dart';
import 'package:kazumi/utils/dandan_credentials.dart';

/// 官方弹弹play 服务地址（需要 AppId / AppSecret 签名）。
const String officialDanmakuApiServer = 'https://api.dandanplay.net';

/// 官方服务的基础路径后缀；自定义服务允许带或不带。
const String _apiV2Suffix = '/api/v2';

/// 归一化弹幕服务地址：
/// - 去掉首尾空白
/// - 缺少协议时补 `http://`
/// - 去掉结尾的 `/`
/// - 去掉结尾的 `/api/v2`（后续拼接路径时统一补上）
///
/// 返回空串表示使用官方默认地址。
String normalizeDanmakuServerUrl(String raw) {
  var value = raw.trim();
  if (value.isEmpty) {
    return '';
  }
  if (!value.contains('://')) {
    value = 'http://$value';
  }
  while (value.endsWith('/')) {
    value = value.substring(0, value.length - 1);
  }
  if (value.toLowerCase().endsWith(_apiV2Suffix)) {
    value = value.substring(0, value.length - _apiV2Suffix.length);
  }
  while (value.endsWith('/')) {
    value = value.substring(0, value.length - 1);
  }
  return value;
}

/// 当前生效的弹幕服务基地址（不含 `/api/v2`）。
String resolveDanmakuApiBase() {
  final normalized = normalizeDanmakuServerUrl(
    GStorage.tryGetSetting(SettingsKeys.danmakuApiServer),
  );
  return normalized.isEmpty ? officialDanmakuApiServer : normalized;
}

/// 把设置里的地址拆成多个候选（支持换行、逗号、分号分隔）。
///
/// 场景：同一台自建 danmu_api 在家里走局域网、在外面走 Tailscale，
/// 两个地址只有一个能用。按顺序都试一遍，谁通用谁，比让用户手动改地址可靠。
List<String> parseDanmakuServerList(String raw) {
  final parts = raw
      .split(RegExp(r'[\r\n,;]+'))
      .map((e) => normalizeDanmakuServerUrl(e))
      .where((e) => e.isNotEmpty)
      .toList(growable: false);
  // 去重，保持顺序
  final seen = <String>{};
  final result = <String>[];
  for (final p in parts) {
    if (seen.add(p)) result.add(p);
  }
  return result;
}

/// 按优先级返回所有可用的弹幕服务基地址。
///
/// 自建地址按用户填写顺序在前，官方地址永远作为最后一个兜底。
List<String> resolveDanmakuApiCandidates() {
  final configured = parseDanmakuServerList(
    GStorage.tryGetSetting(SettingsKeys.danmakuApiServer) ?? '',
  );
  if (configured.isEmpty) {
    return const [officialDanmakuApiServer];
  }
  if (configured.contains(officialDanmakuApiServer)) {
    return configured;
  }
  return [...configured, officialDanmakuApiServer];
}

/// 当前生效的弹幕服务 token（自建服务用，官方服务为空）。
String resolveDanmakuApiToken() {
  return GStorage.tryGetSetting(SettingsKeys.danmakuApiToken).trim();
}

/// 是否使用官方弹弹play 服务（需要签名）。
bool isOfficialDanmakuServer(String base) {
  final normalized = normalizeDanmakuServerUrl(base);
  final effective = normalized.isEmpty ? officialDanmakuApiServer : normalized;
  return Uri.tryParse(effective)?.host.toLowerCase() ==
      Uri.parse(officialDanmakuApiServer).host.toLowerCase();
}

/// 构造弹幕请求头：
/// - 官方服务：带 `X-AppId` / `X-Timestamp` / `X-Signature`
/// - 自建服务：只带基础头（不签名）
Map<String, dynamic> buildDanmakuRequestHeaders({
  required String base,
  required String appId,
  required String appSecret,
  required String path,
  int? timestamp,
  String userAgent = 'kazumi',
}) {
  final headers = <String, dynamic>{'user-agent': userAgent, 'referer': ''};
  if (!isOfficialDanmakuServer(base)) {
    return headers;
  }
  final ts = timestamp ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
  headers.addAll(<String, dynamic>{
    'X-Auth': 1,
    'X-AppId': appId,
    'X-Timestamp': ts,
    'X-Signature': generateDandanSignature(
      path,
      ts,
      appId: appId,
      appSecret: appSecret,
    ),
  });
  return headers;
}

/// 把 token 合并进查询参数（自建服务）。
Map<String, dynamic> mergeDanmakuTokenQuery(
  Map<String, dynamic>? query,
  String token,
) {
  final merged = <String, dynamic>{...?query};
  if (token.isNotEmpty) {
    merged['token'] = token;
  }
  return merged;
}

/// 弹幕服务是否可用。
///
/// - 自建服务（非官方地址）→ 只要地址填了就算可用，不需要弹弹play 凭据
/// - 官方服务 → 需要 AppId + AppSecret
///
/// 之前各处 UI 直接用 `hasDandanCredentials` 判断，导致"配了自建服务仍提示缺凭据"。
bool get isDanmakuServiceReady {
  if (!isOfficialDanmakuServer(resolveDanmakuApiBase())) {
    return true;
  }
  return hasDandanCredentials;
}