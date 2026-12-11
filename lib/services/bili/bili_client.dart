// B 站网络客户端、WBI 签名器与错误归一封装。
//
// WBI 签名算法与请求头约定参考以下开源项目与规范（GPL-3.0 / 社区文档）：
// - SocialSisterYi/bilibili-API-collect (`docs/misc/sign/wbi.md`)
// - guozhigq/pilipala（Copyright (c) guozhigq, GPL-3.0）
// - CKopoer/BiliSail（Copyright (c) CKopoer, GPL-3.0）

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/request/core/network_config.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/logging/logger.dart';

/// B 站业务/网络错误分类。
enum BiliErrorKind {
  network,
  unauthorized,
  riskControl,
  forbidden,
  notFound,
  badRequest,
  commentsDisabled,
  parseError,
  serverError,
  cancelled,
  unknown,
}

/// B 站 API 统一异常（所有消息均已脱敏，不含任何 Cookie / Token）。
class BiliException implements Exception {
  const BiliException({
    required this.kind,
    required this.message,
    this.code,
    this.statusCode,
    this.networkFailure,
  });

  final BiliErrorKind kind;
  final String message;

  /// B 站 JSON 响应体中的业务错误码（如 `-101` / `-352` / `-412`）。
  final int? code;

  /// HTTP 状态码。
  final int? statusCode;

  /// 底层传输层归类（复用项目现有 [NetworkErrorMapper]）。
  final NetworkFailure? networkFailure;

  @override
  String toString() {
    final codePart = code == null ? '' : ' (code=$code)';
    final statusPart = statusCode == null ? '' : ' (http=$statusCode)';
    return 'BiliException.${kind.name}$codePart$statusPart: $message';
  }
}

/// 将任意敏感凭据掩码为 `前4位***`（长度 ≤ 4 时全部替换为 `***`）。
String maskBiliSecret(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return '';
  }
  if (trimmed.length <= 4) {
    return '***';
  }
  return '${trimmed.substring(0, 4)}***';
}

final RegExp _biliSensitivePairPattern = RegExp(
  r'((?:SESSDATA|bili_jct|DedeUserID|DedeUserID__ckMd5|buvid3|refresh_token|qrcode_key|csrf)"?\s*(?:=|:)\s*"?)([^&\s;,"\]]+)',
  caseSensitive: false,
);

final RegExp _biliCookieHeaderPattern = RegExp(
  r'((?:Set-Cookie|Cookie)\s*:\s*)([^\r\n]+)',
  caseSensitive: false,
);

/// 对日志、异常与诊断文本中的 B 站 Cookie / Token 做严格脱敏。
String redactBiliSecrets(
  String text, [
  Iterable<String> extraSecrets = const <String>[],
]) {
  if (text.isEmpty) {
    return text;
  }
  var result = text;
  final secrets = extraSecrets
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toSet()
      .toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  for (final secret in secrets) {
    final masked = maskBiliSecret(secret);
    result = result.replaceAll(secret, masked);
    final urlEncoded = Uri.encodeComponent(secret);
    if (urlEncoded != secret) {
      result = result.replaceAll(urlEncoded, masked);
    }
    final queryEncoded = Uri.encodeQueryComponent(secret);
    if (queryEncoded != secret && queryEncoded != urlEncoded) {
      result = result.replaceAll(queryEncoded, masked);
    }
  }
  result = result.replaceAllMapped(_biliSensitivePairPattern, (m) {
    final prefix = m.group(1) ?? '';
    final value = m.group(2) ?? '';
    if (value.endsWith('***')) {
      return m.group(0)!;
    }
    return '$prefix${maskBiliSecret(value)}';
  });
  result = result.replaceAllMapped(_biliCookieHeaderPattern, (m) {
    final prefix = m.group(1) ?? '';
    return '$prefix[REDACTED]';
  });
  return result;
}

/// WBI 动态口令缓存项。
class BiliWbiKeys {
  const BiliWbiKeys({
    required this.imgKey,
    required this.subKey,
    required this.fetchedAt,
  });

  final String imgKey;
  final String subKey;
  final DateTime fetchedAt;

  bool get isValid => imgKey.isNotEmpty && subKey.isNotEmpty;

  String get mixinKey => BiliWbiSigner.getMixinKey(imgKey + subKey);

  bool isExpired(DateTime now, {Duration ttl = const Duration(hours: 6)}) {
    if (!isValid) {
      return true;
    }
    // B 站 WBI 口令按自然日轮换，跨日或超过 TTL 时刷新。
    if (now.year != fetchedAt.year ||
        now.month != fetchedAt.month ||
        now.day != fetchedAt.day) {
      return true;
    }
    return now.difference(fetchedAt) >= ttl;
  }
}

/// WBI 签名产物（包含签名参数字典及按 JS `encodeURIComponent` 规范编码的查询串）。
class BiliSignedQuery {
  const BiliSignedQuery({
    required this.params,
    required this.queryString,
    required this.wts,
    required this.wRid,
  });

  final Map<String, String> params;
  final String queryString;
  final int wts;
  final String wRid;
}

/// B 站 Web 端 WBI 签名实现（严格对齐 `bilibili-API-collect/docs/misc/sign/wbi.md`）。
abstract final class BiliWbiSigner {
  /// 官方 64 位字符重排映射表。
  static const List<int> mixinKeyEncTab = <int>[
    46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
    27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
    37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
    22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52,
  ];

  static final RegExp _chrFilter = RegExp(r"[!'()*]");

  /// 从 `img_url` / `sub_url` 提取文件名主体（不含扩展名）。
  static String extractKeyFromUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) {
      return '';
    }
    final lastSlash = trimmed.lastIndexOf('/');
    final fileName = lastSlash >= 0 ? trimmed.substring(lastSlash + 1) : trimmed;
    final dotIndex = fileName.indexOf('.');
    return dotIndex >= 0 ? fileName.substring(0, dotIndex) : fileName;
  }

  /// 对拼接后的 `imgKey + subKey` 做重排并截取前 32 位，生成 `mixin_key`。
  static String getMixinKey(String orig) {
    final buffer = StringBuffer();
    for (final index in mixinKeyEncTab) {
      if (index < orig.length) {
        buffer.write(orig[index]);
      }
      if (buffer.length == 32) {
        break;
      }
    }
    return buffer.toString();
  }

  /// 过滤参数值中的特殊字符 `!'()*`。
  static String filterValue(String value) {
    return value.replaceAll(_chrFilter, '');
  }

  /// 按 WBI 要求进行百分号编码：空格编码为 `%20`（绝非 `+`），大写十六进制。
  static String encodeComponent(String value) {
    return Uri.encodeComponent(value)
        .replaceAll('!', '%21')
        .replaceAll("'", '%27')
        .replaceAll('(', '%28')
        .replaceAll(')', '%29')
        .replaceAll('*', '%2A');
  }

  /// 对参数字典执行 WBI 签名并返回规范化参数与查询字符串。
  static BiliSignedQuery sign(
    Map<String, Object?> rawParams, {
    required String imgKey,
    required String subKey,
    int? wts,
  }) {
    final mixinKey = getMixinKey(imgKey + subKey);
    final timestamp = wts ?? (DateTime.now().millisecondsSinceEpoch ~/ 1000);

    final normalized = <String, String>{};
    rawParams.forEach((key, value) {
      if (value == null || key == 'w_rid' || key == 'wts') {
        return;
      }
      normalized[key] = filterValue(value.toString());
    });
    normalized['wts'] = timestamp.toString();

    final sortedKeys = normalized.keys.toList()..sort();
    final encodedPairs = <String>[
      for (final key in sortedKeys)
        '${encodeComponent(key)}=${encodeComponent(normalized[key]!)}',
    ];
    final baseQuery = encodedPairs.join('&');
    final wRid = md5.convert(utf8.encode('$baseQuery$mixinKey')).toString();

    final signedParams = <String, String>{
      for (final key in sortedKeys) key: normalized[key]!,
      'w_rid': wRid,
    };
    final fullQuery = '$baseQuery&w_rid=$wRid';
    return BiliSignedQuery(
      params: Map<String, String>.unmodifiable(signedParams),
      queryString: fullQuery,
      wts: timestamp,
      wRid: wRid,
    );
  }
}

typedef BiliCredentialsProvider = BiliCredentials Function();
typedef BiliBuvid3Persister = Future<void> Function(String buvid3);

/// B 站公共 HTTP 客户端（复用项目 [NetworkConfig] 代理旁路与 [NetworkErrorMapper] 错误映射）。
class BiliClient {
  BiliClient({
    Dio? dio,
    BiliCredentialsProvider? credentialsProvider,
    BiliBuvid3Persister? onBuvid3Updated,
    DateTime Function()? nowProvider,
  }) : _dioOverride = dio,
       _credentialsProvider = credentialsProvider ?? (() => BiliCredentials.empty),
       _onBuvid3Updated = onBuvid3Updated,
       _nowProvider = nowProvider ?? DateTime.now;

  static const String apiBaseUrl = 'https://api.bilibili.com';
  static const String passportBaseUrl = 'https://passport.bilibili.com';
  static const String liveApiBaseUrl = 'https://api.live.bilibili.com';
  static const String commentBaseUrl = 'https://comment.bilibili.com';

  static const String defaultReferer = 'https://www.bilibili.com/';
  static const String liveReferer = 'https://live.bilibili.com/';
  static const String defaultOrigin = 'https://www.bilibili.com';

  /// B 站 Web 接口稳定的桌面浏览器 UA。
  static const String defaultUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  final Dio? _dioOverride;
  Dio? _ownedDio;
  final BiliCredentialsProvider _credentialsProvider;
  final BiliBuvid3Persister? _onBuvid3Updated;
  final DateTime Function() _nowProvider;

  BiliWbiKeys? _cachedWbiKeys;
  Future<BiliWbiKeys>? _inFlightWbiFetch;
  String? _inMemoryBuvid3;
  Future<String>? _inFlightBuvidFetch;

  Dio get _dio => _dioOverride ?? (_ownedDio ??= _createDefaultDio());

  static Dio _createDefaultDio() {
    // 复用项目统一的 NetworkConfig（含局域网/Tailscale 旁路、系统代理与日志脱敏拦截器）。
    return DioFactory.createForConfig(
      NetworkConfig.fromSettings(
        connectTimeout: const Duration(seconds: 12),
        receiveTimeout: const Duration(seconds: 15),
      ),
    );
  }

  /// 释放自建 Dio 实例（切换代理配置时可调用重建）。
  void resetHttpClient() {
    _ownedDio?.close();
    _ownedDio = null;
  }

  BiliCredentials get currentCredentials {
    final creds = _credentialsProvider();
    if (!creds.hasBuvid3 && (_inMemoryBuvid3?.isNotEmpty ?? false)) {
      return creds.copyWith(buvid3: _inMemoryBuvid3);
    }
    return creds;
  }

  BiliWbiKeys? get cachedWbiKeys => _cachedWbiKeys;

  /// 手动写入或刷新缓存的 WBI 口令（例如在登录成功调用 nav 后同步注入）。
  void updateWbiKeys({required String imgKey, required String subKey}) {
    if (imgKey.trim().isEmpty || subKey.trim().isEmpty) {
      return;
    }
    _cachedWbiKeys = BiliWbiKeys(
      imgKey: imgKey.trim(),
      subKey: subKey.trim(),
      fetchedAt: _nowProvider(),
    );
  }

  void clearWbiKeysCache() {
    _cachedWbiKeys = null;
  }

  /// 构造 API 请求头（Cookie 仅放入请求头且限定 B 站域名，严禁日志输出）。
  Map<String, String> buildRequestHeaders({
    String referer = defaultReferer,
    bool includeCookies = true,
    Map<String, String> extraHeaders = const <String, String>{},
  }) {
    final headers = <String, String>{
      'User-Agent': defaultUserAgent,
      'Referer': referer,
      'Origin': referer.startsWith(liveReferer)
          ? 'https://live.bilibili.com'
          : defaultOrigin,
      'Accept': 'application/json, text/plain, */*',
      'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
    };
    if (includeCookies) {
      final cookieHeader = currentCredentials.toCookieHeader();
      if (cookieHeader.isNotEmpty) {
        headers['Cookie'] = cookieHeader;
      }
    }
    if (extraHeaders.isNotEmpty) {
      headers.addAll(extraHeaders);
    }
    return headers;
  }

  /// 构造供 `media_kit` 播放 B 站音视频流/直播流所需的 HTTP 请求头（默认不含敏感 Cookie）。
  Map<String, String> buildPlaybackHeaders({
    String referer = defaultReferer,
  }) {
    return <String, String>{
      'User-Agent': defaultUserAgent,
      'Referer': referer,
    };
  }

  static bool _isAllowedCookieHost(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    return host == 'bilibili.com' || host.endsWith('.bilibili.com');
  }

  /// 等待共享的异步任务完成，但若调用方自身 [cancelToken] 被取消则立即提前中止，
  /// 避免单个调用方取消污染其他并发共享方。
  Future<T> _awaitWithCancelToken<T>(
    Future<T> future,
    CancelToken? cancelToken,
  ) {
    if (cancelToken == null) {
      return future;
    }
    if (cancelToken.isCancelled) {
      return Future<T>.error(
        const BiliException(
          kind: BiliErrorKind.cancelled,
          message: '请求已取消',
        ),
      );
    }
    final completer = Completer<T>();
    future.then(
      (value) {
        if (!completer.isCompleted) {
          completer.complete(value);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
    );
    cancelToken.whenCancel.then((_) {
      if (!completer.isCompleted) {
        completer.completeError(
          const BiliException(
            kind: BiliErrorKind.cancelled,
            message: '请求已取消',
          ),
        );
      }
    });
    return completer.future;
  }

  /// 确保已获取 `buvid3`（游客搜索/推荐接口缺少 `buvid3` 易触发 `-412` 风控）。
  Future<String> ensureBuvid3({CancelToken? cancelToken}) async {
    final existing = currentCredentials.buvid3.trim();
    if (existing.isNotEmpty) {
      _inMemoryBuvid3 = existing;
      return existing;
    }
    var future = _inFlightBuvidFetch;
    if (future == null) {
      // 共享请求不绑定单个调用方的 CancelToken，避免某一页面取消连带污染其他并发页面。
      final created = _fetchOrGenerateBuvid3();
      _inFlightBuvidFetch = created;
      future = created;
      unawaited(
        created
            .then<void>((_) {}, onError: (Object _, StackTrace _) {})
            .whenComplete(() {
              if (identical(_inFlightBuvidFetch, created)) {
                _inFlightBuvidFetch = null;
              }
            }),
      );
    }
    return _awaitWithCancelToken(future, cancelToken);
  }

  Future<String> _fetchOrGenerateBuvid3({CancelToken? cancelToken}) async {
    try {
      final response = await _dio.get<dynamic>(
        '$apiBaseUrl/x/frontend/finger/spi',
        options: Options(
          headers: buildRequestHeaders(includeCookies: false),
        ),
        cancelToken: cancelToken,
      );
      final map = _decodeJsonMap(response.data);
      final data = map['data'];
      if (map['code'] == 0 && data is Map) {
        final b3 = (data['b_3'] ?? '').toString().trim();
        if (b3.isNotEmpty) {
          _inMemoryBuvid3 = b3;
          await _onBuvid3Updated?.call(b3);
          return b3;
        }
      }
    } catch (e) {
      KazumiLogger().w(
        'BiliClient: spi 获取 buvid3 失败，回退本地随机标识',
        error: redactBiliSecrets(e.toString(), currentCredentials.secretValues),
      );
    }

    // spi 不可用时生成符合格式要求的本地随机 buvid3，防止请求直接因缺字段被拦。
    final fallback = _generateFallbackBuvid3();
    _inMemoryBuvid3 = fallback;
    await _onBuvid3Updated?.call(fallback);
    return fallback;
  }

  static String _generateFallbackBuvid3() {
    final rand = Random.secure();
    String hex(int length) {
      final buf = StringBuffer();
      for (var i = 0; i < length; i++) {
        buf.write(rand.nextInt(16).toRadixString(16).toUpperCase());
      }
      return buf.toString();
    }

    final suffix = rand.nextInt(90000) + 10000;
    return '${hex(8)}-${hex(4)}-${hex(4)}-${hex(4)}-${hex(12)}${suffix}infoc';
  }

  /// 获取或复用缓存的 WBI 动态口令（来自 `/x/web-interface/nav`）。
  Future<BiliWbiKeys> ensureWbiKeys({
    bool forceRefresh = false,
    CancelToken? cancelToken,
  }) async {
    final cached = _cachedWbiKeys;
    if (!forceRefresh && cached != null && !cached.isExpired(_nowProvider())) {
      return cached;
    }
    var future = forceRefresh ? null : _inFlightWbiFetch;
    if (future == null) {
      // 共享 WBI 抓取不绑定单个调用方的 CancelToken，避免某一页取消拖垮其它页并发加载。
      final created = _fetchWbiKeysFromNav();
      _inFlightWbiFetch = created;
      future = created;
      unawaited(
        created
            .then<void>((_) {}, onError: (Object _, StackTrace _) {})
            .whenComplete(() {
              if (identical(_inFlightWbiFetch, created)) {
                _inFlightWbiFetch = null;
              }
            }),
      );
    }
    return _awaitWithCancelToken(future, cancelToken);
  }

  Future<BiliWbiKeys> _fetchWbiKeysFromNav({CancelToken? cancelToken}) async {
    final raw = await getRawEnvelope(
      '$apiBaseUrl/x/web-interface/nav',
      cancelToken: cancelToken,
    );
    // 注意：未登录时 nav 的 code 为 -101，但 data.wbi_img 依然会正常下发！
    final data = raw['data'];
    final wbiImg = data is Map ? data['wbi_img'] : null;
    if (wbiImg is! Map) {
      final code = _readIntCode(raw['code']);
      if (code != 0 && code != -101 && code != -1) {
        throw mapBusinessError(
          code: code,
          rawMessage: (raw['message'] ?? raw['msg'] ?? '').toString(),
        );
      }
      throw const BiliException(
        kind: BiliErrorKind.parseError,
        message: 'B 站导航响应缺少 wbi_img 字段',
      );
    }
    final imgKey = BiliWbiSigner.extractKeyFromUrl(
      (wbiImg['img_url'] ?? '').toString(),
    );
    final subKey = BiliWbiSigner.extractKeyFromUrl(
      (wbiImg['sub_url'] ?? '').toString(),
    );
    if (imgKey.isEmpty || subKey.isEmpty) {
      throw const BiliException(
        kind: BiliErrorKind.parseError,
        message: 'B 站 WBI 口令为空',
      );
    }
    final keys = BiliWbiKeys(
      imgKey: imgKey,
      subKey: subKey,
      fetchedAt: _nowProvider(),
    );
    _cachedWbiKeys = keys;
    return keys;
  }

  /// 发起 GET 请求并返回完整 JSON 外壳（不检查 `code == 0`，供 nav/扫码轮询等需要读取特定码的接口使用）。
  Future<Map<String, dynamic>> getRawEnvelope(
    String url, {
    Map<String, Object?>? queryParameters,
    bool signWbi = false,
    bool requireBuvid3 = false,
    String referer = defaultReferer,
    bool includeCookies = true,
    CancelToken? cancelToken,
  }) async {
    final response = await getRawResponse<dynamic>(
      url,
      queryParameters: queryParameters,
      signWbi: signWbi,
      requireBuvid3: requireBuvid3,
      referer: referer,
      includeCookies: includeCookies,
      cancelToken: cancelToken,
    );
    return _decodeJsonMap(response.data);
  }

  /// 发起 GET 请求并解包 B 站 JSON 响应体（默认校验 `code == 0` 并返回 `data` 或 `result`）。
  Future<dynamic> getJson(
    String url, {
    Map<String, Object?>? queryParameters,
    bool signWbi = false,
    bool requireBuvid3 = false,
    String referer = defaultReferer,
    bool includeCookies = true,
    String dataField = 'data',
    CancelToken? cancelToken,
  }) async {
    Future<Map<String, dynamic>> execute({bool forceRefreshWbi = false}) async {
      if (forceRefreshWbi && signWbi) {
        await ensureWbiKeys(forceRefresh: true, cancelToken: cancelToken);
      }
      return getRawEnvelope(
        url,
        queryParameters: queryParameters,
        signWbi: signWbi,
        requireBuvid3: requireBuvid3,
        referer: referer,
        includeCookies: includeCookies,
        cancelToken: cancelToken,
      );
    }

    var envelope = await execute();
    var code = _readIntCode(envelope['code']);

    // 若携带 WBI 签名返回 -352/-403，强制刷新一次 WBI 口令并重试。
    if (signWbi && (code == -352 || code == -403)) {
      envelope = await execute(forceRefreshWbi: true);
      code = _readIntCode(envelope['code']);
    }

    if (code != 0) {
      throw mapBusinessError(
        code: code,
        rawMessage: (envelope['message'] ?? envelope['msg'] ?? '').toString(),
      );
    }

    if (envelope.containsKey(dataField)) {
      return envelope[dataField];
    }
    if (envelope.containsKey('result')) {
      return envelope['result'];
    }
    return envelope;
  }

  /// 提交当前登录账号的表单，CSRF 只放在请求体中。
  Future<void> postAccountForm(String path, Map<String, Object> fields) async {
    final credentials = currentCredentials;
    if (!credentials.isLoggedIn || credentials.biliJct.trim().isEmpty) {
      throw const BiliException(
        kind: BiliErrorKind.unauthorized,
        message: '登录凭据不完整，请重新扫码登录',
      );
    }
    final url = Uri.parse(apiBaseUrl).replace(path: path).toString();
    try {
      final response = await _dio.post<dynamic>(
        url,
        data: {...fields, 'csrf': credentials.biliJct.trim()},
        options: Options(
          headers: buildRequestHeaders(),
          contentType: Headers.formUrlEncodedContentType,
          followRedirects: false,
        ),
      );
      final envelope = _decodeJsonMap(response.data);
      final code = _readIntCode(envelope['code']);
      if (code != 0) {
        throw mapBusinessError(
          code: code,
          rawMessage: redactBiliSecrets(
            (envelope['message'] ?? envelope['msg'] ?? '').toString(),
            credentials.secretValues,
          ),
        );
      }
    } on DioException catch (error) {
      throw await _mapDioException(error);
    }
  }

  /// 发起底层 GET 请求并返回原始 Dio [Response]（支持自定义响应类型如字节流、读取 Set-Cookie）。
  Future<Response<T>> getRawResponse<T>(
    String url, {
    Map<String, Object?>? queryParameters,
    bool signWbi = false,
    bool requireBuvid3 = false,
    String referer = defaultReferer,
    bool includeCookies = true,
    ResponseType? responseType,
    Map<String, String> extraHeaders = const <String, String>{},
    CancelToken? cancelToken,
  }) async {
    BiliWbiKeys? wbiKeys;
    if (signWbi) {
      // 并行预热 buvid3 与 WBI 口令，消除冷启动 playurl 首帧前的一次串行 RTT。
      final preflight = await Future.wait<Object?>(<Future<Object?>>[
        ensureBuvid3(cancelToken: cancelToken),
        ensureWbiKeys(cancelToken: cancelToken),
      ]);
      wbiKeys = preflight[1]! as BiliWbiKeys;
    } else if (requireBuvid3) {
      await ensureBuvid3(cancelToken: cancelToken);
    }

    var effectiveUrl = url;
    Map<String, dynamic>? effectiveQuery;
    if (signWbi) {
      final keys = wbiKeys!;
      final signed = BiliWbiSigner.sign(
        queryParameters ?? const <String, Object?>{},
        imgKey: keys.imgKey,
        subKey: keys.subKey,
        wts: _nowProvider().millisecondsSinceEpoch ~/ 1000,
      );
      // 直接拼入规范 `%20` 编码的查询串，避免 Dio 二次将空格转成 `+` 破坏 WBI 签名。
      final separator = effectiveUrl.contains('?') ? '&' : '?';
      effectiveUrl = '$effectiveUrl$separator${signed.queryString}';
      effectiveQuery = null;
    } else if (queryParameters != null && queryParameters.isNotEmpty) {
      effectiveQuery = <String, dynamic>{
        for (final entry in queryParameters.entries)
          if (entry.value != null) entry.key: entry.value,
      };
    }

    final effectiveIncludeCookies =
        includeCookies && _isAllowedCookieHost(effectiveUrl);
    final headers = buildRequestHeaders(
      referer: referer,
      includeCookies: effectiveIncludeCookies,
      extraHeaders: extraHeaders,
    );

    try {
      return await _dio.get<T>(
        effectiveUrl,
        queryParameters: effectiveQuery,
        options: Options(
          headers: headers,
          responseType: responseType,
        ),
        cancelToken: cancelToken,
      );
    } on DioException catch (e) {
      throw await _mapDioException(e);
    }
  }

  /// 将 B 站业务错误码归一为 [BiliException]。
  BiliException mapBusinessError({
    required int code,
    required String rawMessage,
  }) {
    final safeRaw = redactBiliSecrets(rawMessage, currentCredentials.secretValues);
    switch (code) {
      case -101:
        return BiliException(
          kind: BiliErrorKind.unauthorized,
          code: code,
          message: safeRaw.isNotEmpty ? safeRaw : '未登录或登录已过期，请重新扫码登录',
        );
      case -352:
      case -412:
        return BiliException(
          kind: BiliErrorKind.riskControl,
          code: code,
          message: '触发 B 站风控校验（$code），请稍后重试或扫码登录',
        );
      case -400:
        return BiliException(
          kind: BiliErrorKind.badRequest,
          code: code,
          message: safeRaw.isNotEmpty ? safeRaw : '请求参数无效',
        );
      case -403:
        return BiliException(
          kind: BiliErrorKind.forbidden,
          code: code,
          message: safeRaw.isNotEmpty ? safeRaw : '访问权限不足，可能需要登录或大会员',
        );
      case -404:
      case 62002:
      case 62004:
        return BiliException(
          kind: BiliErrorKind.notFound,
          code: code,
          message: safeRaw.isNotEmpty ? safeRaw : '内容不存在或不可见',
        );
      case 12002:
      case 12061:
        return BiliException(
          kind: BiliErrorKind.commentsDisabled,
          code: code,
          message: safeRaw.isNotEmpty ? safeRaw : '评论区已关闭',
        );
      case -10403:
        return BiliException(
          kind: BiliErrorKind.forbidden,
          code: code,
          message: safeRaw.isNotEmpty ? safeRaw : '该番剧受地区或大会员权限限制',
        );
      default:
        return BiliException(
          kind: BiliErrorKind.serverError,
          code: code,
          message: safeRaw.isNotEmpty ? safeRaw : 'B 站接口返回异常（$code）',
        );
    }
  }

  Future<BiliException> _mapDioException(DioException error) async {
    final statusCode = error.response?.statusCode;
    // 若 HTTP 401/403/412 响应体带有 B 站业务错误码，优先归一到精准业务提示。
    if (error.type == DioExceptionType.badResponse &&
        error.response?.data != null) {
      try {
        final bodyMap = _decodeJsonMap(error.response!.data);
        final bodyCode = _readIntCode(bodyMap['code']);
        if (bodyCode != 0 && bodyCode != -1) {
          final business = mapBusinessError(
            code: bodyCode,
            rawMessage: (bodyMap['message'] ?? bodyMap['msg'] ?? '').toString(),
          );
          final failure = await NetworkErrorMapper.resolve(
            error: error,
            statusCode: statusCode,
            message: business.message,
            checkConnectivity: false,
          );
          return BiliException(
            kind: business.kind,
            code: business.code,
            statusCode: statusCode,
            message: business.message,
            networkFailure: failure,
          );
        }
      } catch (_) {}
    }

    final mapped = await NetworkErrorMapper.mapException(error);
    final shouldCheckConnectivity = error.type != DioExceptionType.cancel &&
        error.type != DioExceptionType.badResponse;
    var failure = await NetworkErrorMapper.resolve(
      error: error,
      statusCode: statusCode,
      message: mapped.message,
      checkConnectivity: shouldCheckConnectivity,
    );
    // 即使离线检测未命中，仍补判 DNS 解析错误避免误标为自建服务器不可达。
    final rawDiag = '${error.error ?? ''} ${error.message ?? ''}'.toLowerCase();
    if (failure.kind == NetworkFailureKind.refused &&
        (rawDiag.contains('failed host lookup') ||
            rawDiag.contains('no address associated') ||
            rawDiag.contains('name or service not known') ||
            rawDiag.contains('nodename nor servname'))) {
      failure = NetworkFailure(
        kind: NetworkFailureKind.dnsFailure,
        message: '域名解析失败，请检查网络或 DNS 设置',
        statusCode: statusCode,
      );
    }

    final kind = switch (error.type) {
      DioExceptionType.cancel => BiliErrorKind.cancelled,
      DioExceptionType.badResponse => switch (statusCode) {
        401 => BiliErrorKind.unauthorized,
        403 => BiliErrorKind.forbidden,
        404 => BiliErrorKind.notFound,
        412 => BiliErrorKind.riskControl,
        _ => BiliErrorKind.serverError,
      },
      _ => BiliErrorKind.network,
    };

    final tailoredMessage = switch (kind) {
      BiliErrorKind.unauthorized => '未登录或登录已过期（HTTP 401），请重新扫码登录',
      BiliErrorKind.forbidden => 'B 站拒绝访问（HTTP 403），请尝试扫码登录或切换网络后重试',
      BiliErrorKind.notFound => '目标内容不存在或已下架（HTTP 404）',
      BiliErrorKind.riskControl => '请求触发 B 站风控拦截（HTTP 412），请稍后重试或扫码登录',
      _ => failure.kind == NetworkFailureKind.offline
          ? '当前无网络连接，请检查网络设置后重试'
          : (failure.kind == NetworkFailureKind.dnsFailure
              ? '域名解析失败，请检查网络或代理设置后重试'
              : mapped.message),
    };
    final safeMessage = redactBiliSecrets(
      tailoredMessage,
      currentCredentials.secretValues,
    );
    return BiliException(
      kind: kind,
      message: safeMessage,
      statusCode: statusCode,
      networkFailure: NetworkFailure(
        kind: failure.kind,
        message: safeMessage,
        statusCode: statusCode,
      ),
    );
  }

  Map<String, dynamic> _decodeJsonMap(dynamic raw) {
    if (raw is Map<String, dynamic>) {
      return raw;
    }
    if (raw is Map) {
      return raw.map((k, v) => MapEntry(k.toString(), v));
    }
    if (raw is String) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          return decoded;
        }
        if (decoded is Map) {
          return decoded.map((k, v) => MapEntry(k.toString(), v));
        }
      } catch (_) {}
    }
    throw const BiliException(
      kind: BiliErrorKind.parseError,
      message: 'B 站响应格式无效，无法解析 JSON',
    );
  }

  int _readIntCode(dynamic raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw.trim()) ?? -1;
    return -1;
  }
}
