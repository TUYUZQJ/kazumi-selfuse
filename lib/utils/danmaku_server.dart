import 'package:kazumi/services/network/service_host.dart';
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
/// - 缺少协议时补 `http://`（官方弹弹play 域名统一使用 `https://`）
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
  final parsed = Uri.tryParse(value);
  final officialHost = Uri.parse(officialDanmakuApiServer).host.toLowerCase();
  if (parsed != null &&
      parsed.host.toLowerCase() == officialHost &&
      parsed.scheme.toLowerCase() == 'http') {
    final customPort =
        parsed.hasPort && parsed.port != 80 && parsed.port != 443
            ? parsed.port
            : null;
    value = Uri(
      scheme: 'https',
      host: parsed.host,
      port: customPort,
      path: parsed.path.isEmpty ? null : parsed.path,
      query: parsed.hasQuery ? parsed.query : null,
    ).toString();
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
  }
  return value;
}

/// 当前生效的弹幕服务基地址（不含 `/api/v2`，结合共享服务主机优先级解析）。
String resolveDanmakuApiBase({ServiceHostRegistry? registry}) {
  final candidates = resolveDanmakuApiCandidates(registry: registry);
  return candidates.isEmpty ? officialDanmakuApiServer : candidates.first;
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

/// 根据显式传入的自定义地址与共享主机注册表，解析完整弹幕服务候选列表。
///
/// - 若自定义地址为空，返回 `[officialDanmakuApiServer]`（完全兼容默认行为）。
/// - 若未启用任何共享主机，保持自定义地址原顺序，并将官方地址作为末尾兜底。
/// - 若启用了共享主机且存在自建地址模板，按「局域网 → Tailscale → 公网」合并派生候选，
///   官方地址始终排在末尾作为最终兜底。
List<String> resolveDanmakuCandidatesFromCustom(
  Iterable<String> customUrls, {
  ServiceHostRegistry? registry,
}) {
  final configured = <String>[];
  final seen = <String>{};
  for (final raw in customUrls) {
    final normalized = normalizeDanmakuServerUrl(raw);
    if (normalized.isNotEmpty && seen.add(normalized)) {
      configured.add(normalized);
    }
  }
  if (configured.isEmpty) {
    return const [officialDanmakuApiServer];
  }
  final effectiveRegistry = registry ?? ServiceHostRegistry.instance;
  final hosts = effectiveRegistry.enabledHosts;
  if (hosts.isEmpty) {
    if (configured.contains(officialDanmakuApiServer)) {
      return configured;
    }
    return [...configured, officialDanmakuApiServer];
  }
  final spec = ServiceEndpointSpec.extractFromUrls(
    configured,
    exclude: isOfficialDanmakuServer,
  );
  if (spec == null) {
    // 用户仅配置了官方地址，不从共享主机派生
    return configured;
  }
  final merged = mergeServiceCandidateUrls(
    customUrls: configured,
    hosts: hosts,
    spec: spec,
    normalizeUrl: (u) {
      final n = normalizeDanmakuServerUrl(u);
      return n.isEmpty ? null : n;
    },
    keepCustomAtEnd: isOfficialDanmakuServer,
  );
  if (merged.contains(officialDanmakuApiServer)) {
    return merged;
  }
  return [...merged, officialDanmakuApiServer];
}

/// 根据已填写的自建地址模板与共享服务主机列表，计算派生出的自建弹幕候选地址（供设置页预览）。
///
/// 若未启用共享主机或不存在自建地址模板，返回空列表。
List<String> deriveDanmakuServerUrlsFromHosts(
  Iterable<String> customUrls, {
  ServiceHostRegistry? registry,
}) {
  final effectiveRegistry = registry ?? ServiceHostRegistry.instance;
  final hosts = effectiveRegistry.enabledHosts;
  if (hosts.isEmpty) {
    return const [];
  }
  final configured = <String>[];
  final seenCustom = <String>{};
  for (final raw in customUrls) {
    final normalized = normalizeDanmakuServerUrl(raw);
    if (normalized.isNotEmpty && seenCustom.add(normalized)) {
      configured.add(normalized);
    }
  }
  final spec = ServiceEndpointSpec.extractFromUrls(
    configured,
    exclude: isOfficialDanmakuServer,
  );
  if (spec == null) {
    return const [];
  }
  final derived = <String>[];
  final seen = <String>{};
  for (final host in hosts) {
    final rawUrl = deriveServiceUrl(
      host: host.host,
      port: spec.port,
      path: spec.path,
      defaultScheme: spec.scheme,
    );
    if (rawUrl == null) {
      continue;
    }
    final normalized = normalizeDanmakuServerUrl(rawUrl);
    if (normalized.isNotEmpty &&
        !isOfficialDanmakuServer(normalized) &&
        !seenCustom.contains(normalized) &&
        seen.add(normalized)) {
      derived.add(normalized);
    }
  }
  return List<String>.unmodifiable(derived);
}

/// 按优先级返回所有可用的弹幕服务基地址。
///
/// 自建地址与共享服务主机派生候选在前，官方地址永远作为最后一个兜底。
List<String> resolveDanmakuApiCandidates({ServiceHostRegistry? registry}) {
  final configured = parseDanmakuServerList(
    GStorage.tryGetSetting(SettingsKeys.danmakuApiServer),
  );
  return resolveDanmakuCandidatesFromCustom(configured, registry: registry);
}

/// 当前生效的弹幕服务 token（自建服务用，官方服务为空）。
String resolveDanmakuApiToken() {
  return GStorage.tryGetSetting(SettingsKeys.danmakuApiToken).trim();
}

/// 是否使用官方弹弹play 服务（需要签名，且仅限 HTTPS 官方域名）。
bool isOfficialDanmakuServer(String base) {
  final normalized = normalizeDanmakuServerUrl(base);
  final effective = normalized.isEmpty ? officialDanmakuApiServer : normalized;
  final uri = Uri.tryParse(effective);
  if (uri == null || uri.scheme.toLowerCase() != 'https') {
    return false;
  }
  return uri.host.toLowerCase() ==
      Uri.parse(officialDanmakuApiServer).host.toLowerCase();
}

/// 构造弹幕请求头：
/// - 官方服务：带 `X-AppId` / `X-Timestamp` / `X-Signature`（绝不附带自建 token）
/// - 自建服务：不签名；若配置了自建 [token]，通过 HTTP Header（`Authorization: Bearer` 与 `X-Token`）传递，
///   不把 token 拼进 URL 查询参数，降低日志/代理泄露风险。
Map<String, dynamic> buildDanmakuRequestHeaders({
  required String base,
  required String appId,
  required String appSecret,
  required String path,
  String token = '',
  int? timestamp,
  String userAgent = 'kazumi',
}) {
  final headers = <String, dynamic>{'user-agent': userAgent, 'referer': ''};
  if (!isOfficialDanmakuServer(base)) {
    final cleanToken = token.trim();
    if (cleanToken.isNotEmpty) {
      headers['Authorization'] = 'Bearer $cleanToken';
      headers['X-Token'] = cleanToken;
    }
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

/// 把 token 合并进查询参数（仅保留旧工具函数以兼容单元测试；线上请求一律改由请求头传递）。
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
  final configured = parseDanmakuServerList(
    GStorage.tryGetSetting(SettingsKeys.danmakuApiServer),
  );
  if (configured.any((url) => !isOfficialDanmakuServer(url))) {
    return true;
  }
  return hasDandanCredentials;
}