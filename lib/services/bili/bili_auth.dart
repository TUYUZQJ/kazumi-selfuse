// B 站扫码登录、Cookie 持久化与登录态校验模块（无 UI）。
//
// 扫码登录流程与状态码规范参考以下开源资料（GPL-3.0 / 社区文档）：
// - SocialSisterYi/bilibili-API-collect (`docs/login/login_action/QR.md`)
// - guozhigq/pilipala（Copyright (c) guozhigq, GPL-3.0）
// - CKopoer/BiliSail（Copyright (c) CKopoer, GPL-3.0）

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/storage/storage.dart';

/// B 站凭据与账号缓存存储抽象（默认持久化到本地 Hive `GStorage`，测试可替换内存实现）。
abstract class BiliCredentialStore {
  BiliCredentials readCredentials();
  Future<void> writeCredentials(BiliCredentials credentials);
  Future<void> clearAuthKeepBuvid();
  Future<void> writeBuvid3(String buvid3);

  BiliUserInfo? readCachedUserInfo();
  Future<void> writeCachedUserInfo(BiliUserInfo? userInfo);
}

/// 基于 Kazumi `GStorage` + `SettingsKeys` 的本机凭据存储实现。
///
/// 所有 B 站 Cookie/Token 键均已标记 `sensitive: true`、排除出 `SettingsKeys.all`
/// 并加入 `BackupSchema.deviceLocalSettingKeys`，严格不进入跨设备备份。
class GStorageBiliCredentialStore implements BiliCredentialStore {
  const GStorageBiliCredentialStore();

  @override
  BiliCredentials readCredentials() {
    if (!GStorage.isSettingReady) {
      return BiliCredentials.empty;
    }
    return BiliCredentials(
      sessdata: GStorage.tryGetSetting(SettingsKeys.biliSessdata).trim(),
      biliJct: GStorage.tryGetSetting(SettingsKeys.biliJct).trim(),
      dedeUserId: GStorage.tryGetSetting(SettingsKeys.biliDedeUserId).trim(),
      dedeUserIdCkMd5:
          GStorage.tryGetSetting(SettingsKeys.biliDedeUserIdCkMd5).trim(),
      buvid3: GStorage.tryGetSetting(SettingsKeys.biliBuvid3).trim(),
      refreshToken:
          GStorage.tryGetSetting(SettingsKeys.biliRefreshToken).trim(),
    );
  }

  @override
  Future<void> writeCredentials(BiliCredentials credentials) async {
    if (!GStorage.isSettingReady) {
      return;
    }
    await GStorage.putSetting(
      SettingsKeys.biliSessdata,
      credentials.sessdata.trim(),
    );
    await GStorage.putSetting(
      SettingsKeys.biliJct,
      credentials.biliJct.trim(),
    );
    await GStorage.putSetting(
      SettingsKeys.biliDedeUserId,
      credentials.dedeUserId.trim(),
    );
    await GStorage.putSetting(
      SettingsKeys.biliDedeUserIdCkMd5,
      credentials.dedeUserIdCkMd5.trim(),
    );
    await GStorage.putSetting(
      SettingsKeys.biliBuvid3,
      credentials.buvid3.trim(),
    );
    await GStorage.putSetting(
      SettingsKeys.biliRefreshToken,
      credentials.refreshToken.trim(),
    );
    await GStorage.flushSettings();
  }

  @override
  Future<void> clearAuthKeepBuvid() async {
    if (!GStorage.isSettingReady) {
      return;
    }
    await GStorage.putSetting(SettingsKeys.biliSessdata, '');
    await GStorage.putSetting(SettingsKeys.biliJct, '');
    await GStorage.putSetting(SettingsKeys.biliDedeUserId, '');
    await GStorage.putSetting(SettingsKeys.biliDedeUserIdCkMd5, '');
    await GStorage.putSetting(SettingsKeys.biliRefreshToken, '');
    await GStorage.putSetting(SettingsKeys.biliUserInfoCache, '');
    await GStorage.flushSettings();
  }

  @override
  Future<void> writeBuvid3(String buvid3) async {
    if (!GStorage.isSettingReady) {
      return;
    }
    await GStorage.putSetting(SettingsKeys.biliBuvid3, buvid3.trim());
    await GStorage.flushSettings();
  }

  @override
  BiliUserInfo? readCachedUserInfo() {
    if (!GStorage.isSettingReady) {
      return null;
    }
    final raw = GStorage.tryGetSetting(SettingsKeys.biliUserInfoCache).trim();
    if (raw.isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return BiliUserInfo.fromJson(
          decoded.map((k, v) => MapEntry(k.toString(), v)),
        );
      }
    } catch (_) {}
    return null;
  }

  @override
  Future<void> writeCachedUserInfo(BiliUserInfo? userInfo) async {
    if (!GStorage.isSettingReady) {
      return;
    }
    final encoded = userInfo == null ? '' : jsonEncode(userInfo.toJson());
    await GStorage.putSetting(SettingsKeys.biliUserInfoCache, encoded);
    await GStorage.flushSettings();
  }
}

/// B 站扫码登录与会话管理服务。
///
/// 职责：
/// - 申请网页端登录二维码（`/x/passport-login/web/qrcode/generate`）
/// - 轮询扫码四态（`/x/passport-login/web/qrcode/poll`：86101 / 86090 / 0 / 86038）
/// - 登录成功后落盘 Cookie 并立即拉取 `/x/web-interface/nav` 同步用户信息与 WBI 口令
/// - 启动时校验登录态，失效自动清空凭据并平滑退回游客态
class BiliAuthService extends ChangeNotifier {
  BiliAuthService({
    BiliCredentialStore? store,
    BiliClient? client,
    Dio? dio,
    DateTime Function()? nowProvider,
  }) : _store = store ?? const GStorageBiliCredentialStore(),
       _nowProvider = nowProvider ?? DateTime.now {
    _credentials = _store.readCredentials();
    _currentUser = _credentials.isLoggedIn ? _store.readCachedUserInfo() : null;
    _client =
        client ??
        BiliClient(
          dio: dio,
          credentialsProvider: () => _credentials,
          onBuvid3Updated: saveBuvid3,
          nowProvider: _nowProvider,
        );
  }

  static const String qrGenerateEndpoint =
      '${BiliClient.passportBaseUrl}/x/passport-login/web/qrcode/generate';
  static const String qrPollEndpoint =
      '${BiliClient.passportBaseUrl}/x/passport-login/web/qrcode/poll';
  static const String navEndpoint =
      '${BiliClient.apiBaseUrl}/x/web-interface/nav';

  static const int qrCodeSuccess = 0;
  static const int qrCodeExpired = 86038;
  static const int qrCodeScanned = 86090;
  static const int qrCodeWaiting = 86101;

  static const String sessionExpiredMessage = '登录已过期，请重新扫码';

  final BiliCredentialStore _store;
  final DateTime Function() _nowProvider;
  late final BiliClient _client;

  BiliCredentials _credentials = BiliCredentials.empty;
  BiliUserInfo? _currentUser;
  String? _lastSessionNotice;
  bool _validatingOnStartup = false;
  int _authGeneration = 0;

  /// 关联的共享 B 站 HTTP 客户端（自动注入最新 Cookie 与 buvid3）。
  BiliClient get client => _client;

  BiliCredentials get credentials => _credentials;
  BiliUserInfo? get currentUser => _currentUser;
  bool get isLoggedIn => _credentials.isLoggedIn;
  bool get isVip => _currentUser?.isVip ?? false;

  /// 最近一次会话状态提示（例如启动校验发现过期时的提示文案）。
  String? get lastSessionNotice => _lastSessionNotice;

  void clearSessionNotice() {
    if (_lastSessionNotice != null) {
      _lastSessionNotice = null;
      notifyListeners();
    }
  }

  /// 从本机存储重新同步凭据与缓存用户信息。
  void reloadFromStore() {
    _credentials = _store.readCredentials();
    _currentUser = _credentials.isLoggedIn ? _store.readCachedUserInfo() : null;
    notifyListeners();
  }

  /// 持久化 `buvid3`（即使在游客态也可安全保留，减少风控拦截）。
  Future<void> saveBuvid3(String buvid3) async {
    final trimmed = buvid3.trim();
    if (trimmed.isEmpty || trimmed == _credentials.buvid3) {
      return;
    }
    _credentials = _credentials.copyWith(buvid3: trimmed);
    await _store.writeBuvid3(trimmed);
  }

  /// 申请 B 站网页端登录二维码。
  Future<BiliQrCodeSession> generateQrCode({CancelToken? cancelToken}) async {
    final data = await _client.getJson(
      qrGenerateEndpoint,
      includeCookies: false,
      cancelToken: cancelToken,
    );
    if (data is! Map) {
      throw const BiliException(
        kind: BiliErrorKind.parseError,
        message: '二维码接口返回格式异常',
      );
    }
    final url = (data['url'] ?? '').toString().trim();
    final qrcodeKey = (data['qrcode_key'] ?? '').toString().trim();
    if (url.isEmpty || qrcodeKey.isEmpty) {
      throw const BiliException(
        kind: BiliErrorKind.parseError,
        message: '二维码生成失败，缺少必要字段',
      );
    }
    KazumiLogger().i('BiliAuth: 二维码已生成');
    return BiliQrCodeSession(
      url: url,
      qrcodeKey: qrcodeKey,
      createdAt: _nowProvider(),
    );
  }

  /// 轮询二维码扫码状态，并在确认登录时完成凭据落盘与 `nav` 用户信息拉取。
  Future<BiliQrPollResult> pollQrCode(
    String qrcodeKey, {
    CancelToken? cancelToken,
  }) async {
    final trimmedKey = qrcodeKey.trim();
    if (trimmedKey.isEmpty) {
      return const BiliQrPollResult(
        status: BiliQrLoginStatus.failed,
        code: -400,
        message: '二维码参数无效，请刷新重试',
      );
    }

    final response = await _client.getRawResponse<dynamic>(
      qrPollEndpoint,
      queryParameters: <String, Object?>{'qrcode_key': trimmedKey},
      includeCookies: false,
      cancelToken: cancelToken,
    );

    final envelope = _decodeMap(response.data);
    final outerCode = _toInt(envelope['code'], -1);
    if (outerCode != 0) {
      final msg = redactBiliSecrets(
        (envelope['message'] ?? '二维码状态查询失败').toString(),
        <String>[trimmedKey],
      );
      return BiliQrPollResult(
        status: BiliQrLoginStatus.failed,
        code: outerCode,
        message: msg,
      );
    }

    final data = _decodeMap(envelope['data']);
    final statusCode = _toInt(data['code'], -1);
    final rawMessage = (data['message'] ?? '').toString();

    switch (statusCode) {
      case qrCodeWaiting:
        return const BiliQrPollResult(
          status: BiliQrLoginStatus.waiting,
          code: qrCodeWaiting,
          message: '请使用哔哩哔哩 App 扫码登录',
        );
      case qrCodeScanned:
        return const BiliQrPollResult(
          status: BiliQrLoginStatus.scanned,
          code: qrCodeScanned,
          message: '已扫码，请在手机端确认登录',
        );
      case qrCodeExpired:
        return const BiliQrPollResult(
          status: BiliQrLoginStatus.expired,
          code: qrCodeExpired,
          message: '二维码已过期，请点击刷新',
        );
      case qrCodeSuccess:
        return _completeQrLogin(
          response: response,
          data: data,
          cancelToken: cancelToken,
        );
      default:
        return BiliQrPollResult(
          status: BiliQrLoginStatus.failed,
          code: statusCode,
          message: redactBiliSecrets(
            rawMessage.isNotEmpty ? rawMessage : '扫码登录失败（$statusCode）',
            <String>[trimmedKey],
          ),
        );
    }
  }

  Future<BiliQrPollResult> _completeQrLogin({
    required Response<dynamic> response,
    required Map<String, dynamic> data,
    CancelToken? cancelToken,
  }) async {
    final setCookies =
        response.headers['set-cookie'] ?? const <String>[];
    final fromHeaders = parseCookiesFromSetCookieHeaders(setCookies);
    final fromUrl = parseCookiesFromCrossDomainUrl(
      (data['url'] ?? '').toString(),
    );

    String pickCookie(String name) {
      final headerVal = (fromHeaders[name] ?? '').trim();
      if (headerVal.isNotEmpty) {
        return headerVal;
      }
      return (fromUrl[name] ?? '').trim();
    }

    final sessdata = pickCookie('SESSDATA');
    final biliJct = pickCookie('bili_jct');
    final dedeUserId = pickCookie('DedeUserID');
    final dedeUserIdCkMd5 = pickCookie('DedeUserID__ckMd5');
    var buvid3 = pickCookie('buvid3');
    if (buvid3.isEmpty) {
      buvid3 = _credentials.buvid3.trim();
    }
    final refreshToken = (data['refresh_token'] ?? '').toString().trim();

    if (sessdata.isEmpty) {
      KazumiLogger().w('BiliAuth: 扫码确认成功但响应未携带有效登录 Cookie');
      return const BiliQrPollResult(
        status: BiliQrLoginStatus.failed,
        code: -1,
        message: '登录响应缺少凭据，请刷新二维码重试',
      );
    }

    final newCredentials = BiliCredentials(
      sessdata: sessdata,
      biliJct: biliJct,
      dedeUserId: dedeUserId,
      dedeUserIdCkMd5: dedeUserIdCkMd5,
      buvid3: buvid3,
      refreshToken: refreshToken,
    );

    final gen = ++_authGeneration;
    _credentials = newCredentials;
    await _store.writeCredentials(newCredentials);

    // 若缺少 buvid3，登录成功后立即补全，避免后续搜索接口触发风控。
    if (!_credentials.hasBuvid3) {
      await _client.ensureBuvid3(cancelToken: cancelToken);
    }

    // 立即调用 nav 拉取头像、昵称、等级与大会员状态。
    BiliUserInfo? userInfo;
    try {
      userInfo = await fetchNavUserInfo(cancelToken: cancelToken);
    } catch (e) {
      KazumiLogger().w(
        'BiliAuth: 登录成功但拉取 nav 用户信息失败',
        error: redactBiliSecrets(e.toString(), _credentials.secretValues),
      );
    }

    if (gen != _authGeneration || !_credentials.isLoggedIn) {
      return const BiliQrPollResult(
        status: BiliQrLoginStatus.failed,
        code: -1,
        message: '登录状态已变更，请重试',
      );
    }

    _lastSessionNotice = null;
    KazumiLogger().i(
      'BiliAuth: 登录成功（vip=${userInfo?.isVip ?? false}）',
    );
    notifyListeners();

    return BiliQrPollResult(
      status: BiliQrLoginStatus.confirmed,
      code: qrCodeSuccess,
      message: '登录成功',
      userInfo: userInfo,
      credentials: _credentials,
    );
  }

  /// 调用 `/x/web-interface/nav` 获取当前登录账号信息，并同步刷新 WBI 口令缓存。
  Future<BiliUserInfo?> fetchNavUserInfo({CancelToken? cancelToken}) async {
    final gen = _authGeneration;
    final envelope = await _client.getRawEnvelope(
      navEndpoint,
      cancelToken: cancelToken,
    );
    final code = _toInt(envelope['code'], -1);
    final data = _decodeMap(envelope['data']);

    final userInfo = data.isEmpty ? null : BiliUserInfo.fromNavJson(data);
    if (userInfo != null &&
        userInfo.wbiImgKey.isNotEmpty &&
        userInfo.wbiSubKey.isNotEmpty) {
      _client.updateWbiKeys(
        imgKey: userInfo.wbiImgKey,
        subKey: userInfo.wbiSubKey,
      );
    }

    if (gen != _authGeneration || !_credentials.isLoggedIn) {
      return null;
    }

    if (code == 0 && userInfo != null && userInfo.isLogin) {
      _currentUser = userInfo;
      await _store.writeCachedUserInfo(userInfo);
      notifyListeners();
      return userInfo;
    }

    return null;
  }

  /// 启动时校验已持久化的登录态。
  ///
  /// - 无登录 Cookie：静默保持游客态
  /// - nav 校验有效：更新用户信息缓存并返回已登录
  /// - nav 返回 `-101` 或 `isLogin=false`：自动清空登录 Cookie 退回游客态，
  ///   记录「登录已过期，请重新扫码」，不抛异常、不陷入重试死循环
  /// - 弱网/断网等传输异常：保留本地凭据，避免离线误踢登录
  Future<BiliLoginValidationResult> validateSessionOnStartup({
    CancelToken? cancelToken,
  }) async {
    if (_validatingOnStartup) {
      return BiliLoginValidationResult(
        isLoggedIn: isLoggedIn,
        expired: false,
        userInfo: _currentUser,
      );
    }
    if (!_credentials.isLoggedIn) {
      return const BiliLoginValidationResult(
        isLoggedIn: false,
        expired: false,
      );
    }

    _validatingOnStartup = true;
    final gen = _authGeneration;
    try {
      final envelope = await _client.getRawEnvelope(
        navEndpoint,
        cancelToken: cancelToken,
      );
      if (gen != _authGeneration) {
        return BiliLoginValidationResult(
          isLoggedIn: isLoggedIn,
          expired: false,
          userInfo: _currentUser,
        );
      }
      final code = _toInt(envelope['code'], -1);
      final data = _decodeMap(envelope['data']);
      final navUser = data.isEmpty ? null : BiliUserInfo.fromNavJson(data);

      if (navUser != null &&
          navUser.wbiImgKey.isNotEmpty &&
          navUser.wbiSubKey.isNotEmpty) {
        _client.updateWbiKeys(
          imgKey: navUser.wbiImgKey,
          subKey: navUser.wbiSubKey,
        );
      }

      if (code == 0 && navUser != null && navUser.isLogin) {
        _currentUser = navUser;
        _lastSessionNotice = null;
        await _store.writeCachedUserInfo(navUser);
        notifyListeners();
        return BiliLoginValidationResult(
          isLoggedIn: true,
          expired: false,
          userInfo: navUser,
        );
      }

      // 仅在接口明确告知未登录（code == -101 或 code == 0 且 isLogin == false）时退回游客态；
      // -352 / -412 等临时风控响应可能带有 data.v_voucher 但不含 isLogin，严禁误清空有效登录态。
      if (code == -101 || (code == 0 && data['isLogin'] == false)) {
        await _expireToGuest();
        return const BiliLoginValidationResult(
          isLoggedIn: false,
          expired: true,
          message: sessionExpiredMessage,
        );
      }

      return BiliLoginValidationResult(
        isLoggedIn: isLoggedIn,
        expired: false,
        userInfo: _currentUser,
      );
    } on BiliException catch (e) {
      if (e.kind == BiliErrorKind.unauthorized || e.code == -101) {
        await _expireToGuest();
        return const BiliLoginValidationResult(
          isLoggedIn: false,
          expired: true,
          message: sessionExpiredMessage,
        );
      }
      // 断网/超时等传输层问题不清空登录态，保持上次缓存的账号状态。
      KazumiLogger().w(
        'BiliAuth: 启动登录态校验因网络原因跳过',
        error: redactBiliSecrets(e.message, _credentials.secretValues),
      );
      return BiliLoginValidationResult(
        isLoggedIn: isLoggedIn,
        expired: false,
        userInfo: _currentUser,
        message: e.message,
      );
    } catch (e) {
      KazumiLogger().w(
        'BiliAuth: 启动登录态校验发生异常，暂保留本地会话',
        error: redactBiliSecrets(e.toString(), _credentials.secretValues),
      );
      return BiliLoginValidationResult(
        isLoggedIn: isLoggedIn,
        expired: false,
        userInfo: _currentUser,
      );
    } finally {
      _validatingOnStartup = false;
    }
  }

  Future<void> _expireToGuest() async {
    _authGeneration++;
    _credentials = _credentials.clearAuthKeepBuvid();
    _currentUser = null;
    _lastSessionNotice = sessionExpiredMessage;
    await _store.clearAuthKeepBuvid();
    KazumiLogger().i('BiliAuth: 登录态已过期，已自动退回游客态');
    notifyListeners();
  }

  /// 退出登录：清除全部登录 Cookie 与账号缓存，保留 `buvid3` 并退回游客态。
  Future<void> logout() async {
    _authGeneration++;
    _credentials = _credentials.clearAuthKeepBuvid();
    _currentUser = null;
    _lastSessionNotice = null;
    await _store.clearAuthKeepBuvid();
    KazumiLogger().i('BiliAuth: 已退出登录，切换为游客态');
    notifyListeners();
  }

  /// 从 HTTP `Set-Cookie` 响应头列表提取 `name=value` 映射。
  static Map<String, String> parseCookiesFromSetCookieHeaders(
    List<String> setCookieHeaders,
  ) {
    final result = <String, String>{};
    for (final header in setCookieHeaders) {
      final firstSegment = header.split(';').first.trim();
      final eqIndex = firstSegment.indexOf('=');
      if (eqIndex <= 0) {
        continue;
      }
      final name = firstSegment.substring(0, eqIndex).trim();
      final value = firstSegment.substring(eqIndex + 1).trim();
      if (name.isNotEmpty && value.isNotEmpty) {
        result[name] = value;
      }
    }
    return result;
  }

  /// 从 B 站扫码确认返回的跨域跳转 `url` 查询参数中提取登录 Cookie。
  static Map<String, String> parseCookiesFromCrossDomainUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) {
      return const <String, String>{};
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.queryParameters.isEmpty) {
      return const <String, String>{};
    }
    const targetNames = <String>{
      'SESSDATA',
      'bili_jct',
      'DedeUserID',
      'DedeUserID__ckMd5',
      'buvid3',
    };
    final result = <String, String>{};
    uri.queryParameters.forEach((key, value) {
      if (targetNames.contains(key) && value.trim().isNotEmpty) {
        result[key] = value.trim();
      }
    });
    return result;
  }

  Map<String, dynamic> _decodeMap(dynamic raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) {
      return raw.map((k, v) => MapEntry(k.toString(), v));
    }
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return decoded.map((k, v) => MapEntry(k.toString(), v));
        }
      } catch (_) {}
    }
    return const <String, dynamic>{};
  }

  int _toInt(dynamic value, [int fallback = 0]) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? fallback;
    return fallback;
  }
}

/// 纯逻辑扫码状态机控制器（无 UI 依赖，供第 3 批扫码页直接复用并支持单测驱动四态）。
class BiliQrLoginController extends ChangeNotifier {
  BiliQrLoginController(this._authService);

  final BiliAuthService _authService;

  BiliQrCodeSession? _session;
  BiliQrLoginStatus _status = BiliQrLoginStatus.waiting;
  String _statusMessage = '正在获取二维码...';
  BiliUserInfo? _loggedInUser;
  Object? _lastError;
  bool _isBusy = false;
  bool _disposed = false;
  int _generation = 0;

  BiliQrCodeSession? get session => _session;
  BiliQrLoginStatus get status => _status;
  String get statusMessage => _statusMessage;
  BiliUserInfo? get loggedInUser => _loggedInUser;
  Object? get lastError => _lastError;
  bool get isBusy => _isBusy;

  /// 是否应继续轮询（等待扫码 / 已扫码待确认期间返回 true）。
  bool get shouldContinuePolling =>
      !_disposed &&
      _session != null &&
      (_status == BiliQrLoginStatus.waiting ||
          _status == BiliQrLoginStatus.scanned);

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }

  /// 申请或刷新二维码，将状态重置为 `waiting`。
  Future<BiliQrCodeSession?> startOrRefresh({CancelToken? cancelToken}) async {
    if (_disposed) return null;
    final gen = ++_generation;
    _isBusy = true;
    _status = BiliQrLoginStatus.waiting;
    _statusMessage = '正在生成二维码...';
    _loggedInUser = null;
    _lastError = null;
    _safeNotify();

    try {
      final created = await _authService.generateQrCode(
        cancelToken: cancelToken,
      );
      if (_disposed || gen != _generation) return null;
      _session = created;
      _status = BiliQrLoginStatus.waiting;
      _statusMessage = '请使用哔哩哔哩 App 扫码登录';
      _lastError = null;
      _isBusy = false;
      _safeNotify();
      return created;
    } on BiliException catch (e) {
      if (_disposed || gen != _generation || e.kind == BiliErrorKind.cancelled) {
        return null;
      }
      _session = null;
      _status = BiliQrLoginStatus.failed;
      _statusMessage = e.message;
      _lastError = e;
      _isBusy = false;
      _safeNotify();
      return null;
    } catch (e) {
      if (_disposed || gen != _generation) return null;
      _session = null;
      _status = BiliQrLoginStatus.failed;
      _statusMessage = redactBiliSecrets(e.toString());
      _lastError = e;
      _isBusy = false;
      _safeNotify();
      return null;
    }
  }

  /// 执行一次扫码轮询并推进状态机。
  Future<BiliQrPollResult> pollOnce({CancelToken? cancelToken}) async {
    if (_disposed) {
      return const BiliQrPollResult(
        status: BiliQrLoginStatus.failed,
        code: -1,
        message: '登录页面已关闭',
      );
    }
    final gen = _generation;
    final current = _session;
    if (current == null) {
      const result = BiliQrPollResult(
        status: BiliQrLoginStatus.failed,
        code: -400,
        message: '尚未生成二维码',
      );
      _status = result.status;
      _statusMessage = result.message;
      _safeNotify();
      return result;
    }

    try {
      final result = await _authService.pollQrCode(
        current.qrcodeKey,
        cancelToken: cancelToken,
      );
      if (_disposed || gen != _generation) return result;
      _status = result.status;
      _statusMessage = result.message;
      _lastError = null;
      if (result.status == BiliQrLoginStatus.confirmed) {
        _loggedInUser = result.userInfo ?? _authService.currentUser;
      }
      _safeNotify();
      return result;
    } on BiliException catch (e) {
      final result = BiliQrPollResult(
        status: BiliQrLoginStatus.failed,
        code: e.code ?? -1,
        message: e.message,
      );
      if (_disposed || gen != _generation || e.kind == BiliErrorKind.cancelled) {
        return result;
      }
      _status = result.status;
      _statusMessage = result.message;
      _lastError = e;
      _safeNotify();
      return result;
    } catch (e) {
      final msg = redactBiliSecrets(e.toString());
      final result = BiliQrPollResult(
        status: BiliQrLoginStatus.failed,
        code: -1,
        message: msg,
      );
      if (_disposed || gen != _generation) return result;
      _status = result.status;
      _statusMessage = msg;
      _lastError = e;
      _safeNotify();
      return result;
    }
  }
}
