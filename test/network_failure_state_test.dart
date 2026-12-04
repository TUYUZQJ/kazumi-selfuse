import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/bean/widget/network_failure_state.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/services/jellyfin/jellyfin_exception.dart';
import 'package:kazumi/services/neosekai/neosekai_exception.dart';

/// Pure-function coverage for the four error states the UI audit (H5) asked
/// for: offline, server unreachable, unauthorized and empty-but-successful.
void main() {
  group('H5 无网络状态分类', () {
    test('离线：设备无网络时归入「无网络」并提示检查手机网络', () {
      expect(
        NetworkErrorMapper.isOfflineConnectivity(
          const <ConnectivityResult>[ConnectivityResult.none],
        ),
        isTrue,
      );
      expect(
        NetworkErrorMapper.isOfflineConnectivity(
          const <ConnectivityResult>[],
        ),
        isTrue,
      );
      expect(
        NetworkErrorMapper.isOfflineConnectivity(
          const <ConnectivityResult>[
            ConnectivityResult.wifi,
            ConnectivityResult.none,
          ],
        ),
        isFalse,
      );

      // 连接被拒 + 设备离线 => 结论是离线，不是服务器故障。
      final kind = NetworkErrorMapper.refineTransportKind(
        NetworkFailureKind.refused,
        offline: true,
      );
      expect(kind, NetworkFailureKind.offline);
      expect(networkFailureStateOf(kind), NetworkFailureState.offline);

      final copy = networkFailureCopy(
        const NetworkFailure(kind: NetworkFailureKind.offline, message: 'x'),
        scope: NetworkFailureScope.jellyfin,
      );
      expect(copy.title, '当前无网络');
      expect(copy.hint, contains('检查手机网络'));
      expect(copy.retryLabel, '重新检测');
    });

    test('超时：连接超时归入「无网络」，响应超时归入「服务器不可达」', () {
      expect(
        NetworkErrorMapper.kindForDioType(DioExceptionType.connectionTimeout),
        NetworkFailureKind.connectTimeout,
      );
      expect(
        networkFailureStateOf(NetworkFailureKind.connectTimeout),
        NetworkFailureState.offline,
      );
      final connectTimeoutCopy = networkFailureCopy(
        const NetworkFailure(
          kind: NetworkFailureKind.connectTimeout,
          message: 'Connection timed out',
        ),
      );
      expect(connectTimeoutCopy.hint, contains('检查手机网络'));

      expect(
        networkFailureStateOf(NetworkFailureKind.receiveTimeout),
        NetworkFailureState.serverUnreachable,
      );
      final receiveTimeoutCopy = networkFailureCopy(
        const NetworkFailure(
          kind: NetworkFailureKind.receiveTimeout,
          message: 'Receive timed out',
        ),
      );
      expect(receiveTimeoutCopy.hint, contains('检查服务器'));
    });

    test('5xx：服务器不可达，Jellyfin 额外给出局域网地址提示', () {
      expect(
        NetworkErrorMapper.kindForStatusCode(500),
        NetworkFailureKind.serverError,
      );
      expect(
        NetworkErrorMapper.kindForStatusCode(503),
        NetworkFailureKind.serverError,
      );
      expect(
        networkFailureStateOf(NetworkFailureKind.serverError),
        NetworkFailureState.serverUnreachable,
      );

      final jellyfinCopy = networkFailureCopy(
        const NetworkFailure(
          kind: NetworkFailureKind.serverError,
          message: 'Jellyfin 服务器返回 503',
        ),
        scope: NetworkFailureScope.jellyfin,
      );
      expect(jellyfinCopy.state, NetworkFailureState.serverUnreachable);
      expect(jellyfinCopy.hint, contains('检查服务器是否'));
      expect(jellyfinCopy.hint, contains('局域网地址'));

      final genericCopy = networkFailureCopy(
        const NetworkFailure(
          kind: NetworkFailureKind.serverError,
          message: 'Jellyfin 服务器返回 503',
        ),
      );
      expect(genericCopy.hint, contains('检查服务器是否'));
      expect(genericCopy.hint, isNot(contains('局域网地址')));
      // 原始报文保留在详情行，不吞掉排查信息。
      expect(genericCopy.body, contains('Jellyfin 服务器返回 503'));
    });

    test('401/403：未授权，提示去设置里更新凭据', () {
      expect(
        NetworkErrorMapper.kindForStatusCode(401),
        NetworkFailureKind.unauthorized,
      );
      expect(
        NetworkErrorMapper.kindForStatusCode(403),
        NetworkFailureKind.forbidden,
      );
      expect(
        networkFailureStateOf(NetworkFailureKind.unauthorized),
        NetworkFailureState.unauthorized,
      );
      expect(
        networkFailureStateOf(NetworkFailureKind.forbidden),
        NetworkFailureState.unauthorized,
      );

      final copy = networkFailureCopy(
        const NetworkFailure(
          kind: NetworkFailureKind.unauthorized,
          message: '接口访问未授权（HTTP 401）',
        ),
      );
      expect(copy.state, NetworkFailureState.unauthorized);
      expect(copy.hint, contains('去设置里更新'));
      expect(copy.title, contains('401'));
    });

    test('DNS 失败单独识别，且离线优先于 DNS', () {
      expect(
        NetworkErrorMapper.looksLikeDnsFailure(
          'SocketException: Failed host lookup: \'demo.example\'',
        ),
        isTrue,
      );
      expect(
        NetworkErrorMapper.looksLikeDnsFailure('Connection refused'),
        isFalse,
      );
      expect(
        NetworkErrorMapper.refineTransportKind(
          NetworkFailureKind.unknown,
          offline: false,
          rawMessage: 'Failed host lookup: demo.example',
        ),
        NetworkFailureKind.dnsFailure,
      );
      expect(
        NetworkErrorMapper.refineTransportKind(
          NetworkFailureKind.dnsFailure,
          offline: true,
          rawMessage: 'Failed host lookup: demo.example',
        ),
        NetworkFailureKind.offline,
      );
      expect(
        networkFailureStateOf(NetworkFailureKind.dnsFailure),
        NetworkFailureState.offline,
      );
    });

    test('域名类异常保留自身分类，不被状态码覆盖', () {
      expect(
        networkFailureKindOfJellyfin(JellyfinErrorKind.unauthorized),
        NetworkFailureKind.unauthorized,
      );
      expect(
        networkFailureKindOfJellyfin(JellyfinErrorKind.timeout),
        NetworkFailureKind.connectTimeout,
      );
      expect(
        networkFailureKindOfNeoSekai(NeoSekaiErrorKind.blocked403),
        NetworkFailureKind.forbidden,
      );
      expect(
        networkFailureKindOfNeoSekai(NeoSekaiErrorKind.rateLimited),
        NetworkFailureKind.rateLimited,
      );
    });
  });

  group('NetworkErrorMapper.resolve', () {
    test('DioException.badResponse 用状态码细化，且不触发平台连通性查询', () async {
      final failure = await NetworkErrorMapper.resolve(
        error: DioException(
          requestOptions: RequestOptions(path: '/Items'),
          response: Response<dynamic>(
            requestOptions: RequestOptions(path: '/Items'),
            statusCode: 503,
          ),
          type: DioExceptionType.badResponse,
          message: 'server error',
        ),
        checkConnectivity: false,
      );

      expect(failure.kind, NetworkFailureKind.serverError);
      expect(failure.statusCode, 503);
      expect(failure.message, 'server error');
      expect(networkFailureStateOf(failure.kind),
          NetworkFailureState.serverUnreachable);
    });

    test('域名异常自带的 message 与 statusCode 会被保留', () async {
      final failure = await NetworkErrorMapper.resolve(
        statusCode: 401,
        message: '账号或密码错误（HTTP 401）',
        kind: networkFailureKindOfJellyfin(JellyfinErrorKind.unauthorized),
        checkConnectivity: false,
      );

      expect(failure.kind, NetworkFailureKind.unauthorized);
      expect(failure.statusCode, 401);
      final copy = networkFailureCopyFor(failure, NetworkFailureScope.jellyfin);
      expect(copy.body, contains('账号或密码错误'));
      expect(copy.hint, contains('去设置里更新'));
    });
  });
}
