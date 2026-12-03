import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:kazumi/request/config/api_endpoints.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/request/core/ech_adapter.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/network/bangumi_acceleration.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/bangumi_mirror_credentials.dart';
import 'package:kazumi/utils/constants.dart';
import 'package:kazumi/utils/crypto.dart';

class BangumiClient {
  BangumiClient._();

  static final BangumiClient instance = BangumiClient._();

  static final RegExp _p1CommentsPathPattern = RegExp(
    r'^/p1/(subjects|episodes|characters)/[^/]+/comments/?$',
  );

  static bool isP1CommentsPath(String path) =>
      _p1CommentsPathPattern.hasMatch(path);

  static BangumiAcceleration resolveRoute(
    Uri uri, {
    required bool requiresAuth,
    BangumiAcceleration? currentAcceleration,
  }) {
    if (!ApiEndpoints.bangumiPublicApiHosts.contains(uri.host)) {
      return BangumiAcceleration.direct;
    }
    if (requiresAuth) {
      return BangumiAcceleration.ech;
    }
    if (isP1CommentsPath(uri.path)) {
      return BangumiAcceleration.direct;
    }
    return currentAcceleration ?? BangumiAcceleration.current;
  }

  Future<dynamic> get(
    String url, {
    Map<String, dynamic>? queryParameters,
    bool requiresAuth = false,
    String? accessToken,
    CancelToken? cancelToken,
  }) => _request(
    'GET',
    url,
    queryParameters: queryParameters,
    requiresAuth: requiresAuth,
    accessToken: accessToken,
    cancelToken: cancelToken,
  );

  Future<dynamic> post(
    String url, {
    Object? data,
    Map<String, dynamic>? queryParameters,
    bool requiresAuth = false,
    CancelToken? cancelToken,
  }) => _request(
    'POST',
    url,
    data: data,
    queryParameters: queryParameters,
    requiresAuth: requiresAuth,
    cancelToken: cancelToken,
  );

  /// 发请求，并在「官方域名连不上」时自动降级到免签名镜像重试一次。
  ///
  /// 背景：`api.bgm.tv` 在部分网络下会直接超时（不是慢，是连不上）。
  /// 以往只有「镜像模式」会被改写到镜像，用户一旦把加速设成直连/ECH，
  /// 主页搜索就会永远 0 条，且界面上只显示「没有找到番剧」，看不出是网络问题。
  Future<dynamic> _request(
    String method,
    String url, {
    Object? data,
    Map<String, dynamic>? queryParameters,
    required bool requiresAuth,
    String? accessToken,
    CancelToken? cancelToken,
  }) async {
    final uri = Uri.parse(url);
    final route = _route(uri, requiresAuth);
    try {
      final response = await _send(
        method,
        url,
        uri,
        route: route,
        data: data,
        queryParameters: queryParameters,
        requiresAuth: requiresAuth,
        accessToken: accessToken,
        cancelToken: cancelToken,
      );
      return response.data;
    } on DioException catch (error) {
      final String? fallbackUrl = _fallbackUrlFor(
        error,
        uri,
        route: route,
        requiresAuth: requiresAuth,
        cancelToken: cancelToken,
      );
      if (fallbackUrl == null) {
        throw await NetworkErrorMapper.mapException(error);
      }
      if (route == BangumiAcceleration.mirror) {
        final statusCode = error.response?.statusCode;
        KazumiLogger().w(
          'BangumiClient: 镜像返回 HTTP $statusCode (${uri.path})，自动回退直连 ${uri.host} 重试',
          error: error,
        );
      } else {
        KazumiLogger().w(
          'BangumiClient: ${uri.host} 不可达，降级到免签名镜像重试',
          error: error,
        );
      }
      try {
        final fallbackUri = Uri.parse(fallbackUrl);
        final response = await _send(
          method,
          fallbackUrl,
          fallbackUri,
          route: BangumiAcceleration.direct,
          data: data,
          queryParameters: queryParameters,
          requiresAuth: requiresAuth,
          accessToken: accessToken,
          cancelToken: cancelToken,
        );
        return response.data;
      } on DioException catch (retryError) {
        throw await NetworkErrorMapper.mapException(retryError);
      }
    }
  }

  Future<Response<dynamic>> _send(
    String method,
    String url,
    Uri uri, {
    required BangumiAcceleration route,
    Object? data,
    Map<String, dynamic>? queryParameters,
    required bool requiresAuth,
    String? accessToken,
    CancelToken? cancelToken,
  }) {
    final targetUrl = route == BangumiAcceleration.mirror
        ? _mirrorBaseFor(method, uri.path) +
              uri.path +
              (uri.hasQuery ? '?${uri.query}' : '')
        : url;
    return DioFactory.bangumiDio.request(
      targetUrl,
      data: data,
      queryParameters: queryParameters,
      options: Options(
        method: method,
        headers: _headers(
          route: route,
          requiresAuth: requiresAuth,
          accessToken: accessToken,
          method: method,
          path: uri.path,
          data: data,
        ),
        extra: route == BangumiAcceleration.ech ? echExtra : null,
      ),
      cancelToken: cancelToken,
    );
  }

  /// 镜像模式下：需要签名的路径在未注入凭据时会恒返回 401，改走免签名镜像；
  /// 其余未受保护路径（如 /p1/calendar、/p1/subjects/{id}）继续走官方镜像，
  /// 避免打到免签名镜像未实现的 /p1 路径返回 404。
  String _mirrorBaseFor(String method, String path) {
    if (!hasBangumiMirrorCredentials && _isProtectedMirrorPath(method, path)) {
      return ApiEndpoints.bangumiUnsignedMirrorDomain;
    }
    return ApiEndpoints.bangumiMirrorDomain;
  }

  /// 失败回退目标计算：
  /// 1. 镜像模式遇到 HTTP 401/404 时，回退一次到官方原域名直连；
  /// 2. 官方域名（直连 / ECH）遇到网络连通性故障时，降级一次到免签名镜像
  ///    （跳过免签名镜像未实现的 /p1/calendar 和 /p1/*/comments）；
  /// 3. 其余错误原样抛，不做盲目重试。
  @visibleForTesting
  static String? resolveFallbackUrl(
    DioException error,
    Uri uri, {
    required BangumiAcceleration route,
    required bool requiresAuth,
    CancelToken? cancelToken,
  }) {
    if (cancelToken?.isCancelled ?? false) {
      return null;
    }
    // 用户认证接口始终经官方域名（ECH），不把个人 Token 转发到免签名镜像，也不绕过 ECH 回退。
    if (requiresAuth) {
      return null;
    }
    if (!ApiEndpoints.bangumiPublicApiHosts.contains(uri.host)) {
      return null;
    }
    if (route == BangumiAcceleration.mirror) {
      final statusCode = error.response?.statusCode;
      if (error.type == DioExceptionType.badResponse &&
          (statusCode == 401 || statusCode == 404)) {
        return uri.toString();
      }
      return null;
    }
    if (!_isConnectivityFailure(error)) {
      return null;
    }
    // 免签名镜像没有实现 /p1/calendar 和 /p1/*/comments（实测返回 404）。
    // 降级过去只会把「超时」换成「404」，反而更难判断，这里直接放弃降级。
    if (uri.path == ApiEndpoints.bangumiCalendar ||
        isP1CommentsPath(uri.path)) {
      return null;
    }
    final Uri mirror = Uri.parse(ApiEndpoints.bangumiUnsignedMirrorDomain);
    return mirror
        .replace(
          path: uri.path,
          query: uri.hasQuery ? uri.query : null,
        )
        .toString();
  }

  String? _fallbackUrlFor(
    DioException error,
    Uri uri, {
    required BangumiAcceleration route,
    required bool requiresAuth,
    CancelToken? cancelToken,
  }) => resolveFallbackUrl(
    error,
    uri,
    route: route,
    requiresAuth: requiresAuth,
    cancelToken: cancelToken,
  );

  static bool _isConnectivityFailure(DioException error) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.connectionError:
        return true;
      case DioExceptionType.unknown:
        return error.error is SocketException ||
            error.error is HandshakeException;
      case DioExceptionType.transformTimeout:
        return true;
      case DioExceptionType.badCertificate:
      case DioExceptionType.badResponse:
      case DioExceptionType.cancel:
        return false;
    }
  }

  /// User-scoped requests always reach the official API over ECH;
  /// /p1/*/comments always bypass mirror routing and reach next.bgm.tv directly.
  BangumiAcceleration _route(Uri uri, bool requiresAuth) =>
      resolveRoute(uri, requiresAuth: requiresAuth);

  Map<String, dynamic> _headers({
    required BangumiAcceleration route,
    required bool requiresAuth,
    String? accessToken,
    required String method,
    required String path,
    Object? data,
  }) {
    final headers = <String, dynamic>{...bangumiHTTPHeader};
    final bangumiSyncEnable = GStorage.getSetting(
      SettingsKeys.bangumiSyncEnable,
    );
    final token =
        (accessToken ??
                GStorage.getSetting<String>(SettingsKeys.bangumiAccessToken))
            .trim();
    if ((requiresAuth || bangumiSyncEnable) && token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }
    // 没有注入凭据时签名必然无效，交给免签名镜像处理，不要发送空的 X-AppId
    if (route == BangumiAcceleration.mirror &&
        hasBangumiMirrorCredentials &&
        _isProtectedMirrorPath(method, path)) {
      final timestamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final body = data == null ? '' : jsonEncode(data);
      headers['X-AppId'] = bangumiMirrorCredentials['id'];
      headers['X-Timestamp'] = timestamp;
      headers['X-Signature'] = generateBangumiMirrorSearchSignature(
        method: method,
        path: path,
        body: body,
        timestamp: timestamp,
      );
    }
    return headers;
  }

  bool _isProtectedMirrorPath(String method, String path) {
    if (method == 'POST' && path == '/v0/search/subjects') {
      return true;
    }
    if (method != 'GET') {
      return false;
    }
    return isP1CommentsPath(path);
  }
}
