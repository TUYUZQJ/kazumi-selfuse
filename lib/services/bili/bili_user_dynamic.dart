// B 站指定用户空间动态服务（支持 WBI 签名、游标分页与游客态访问）。
//
// 接口规范参考 SocialSisterYi/bilibili-API-collect 及 PiliPala / BiliSail（GPL-3.0）。

import 'package:dio/dio.dart';
import 'package:kazumi/services/bili/bili_activity.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_models.dart';

/// B 站指定用户的空间动态列表服务。
class BiliUserDynamicService {
  const BiliUserDynamicService(this._client);

  static const String spaceDynamicEndpoint =
      '${BiliClient.apiBaseUrl}/x/polymer/web-dynamic/v1/feed/space';

  static const BiliException _invalidResponse = BiliException(
    kind: BiliErrorKind.parseError,
    message: '用户动态响应格式异常',
  );

  final BiliClient _client;

  /// 获取指定用户（[hostMid]）的空间动态游标分页列表。
  ///
  /// 允许未登录游客态直接发起请求；若服务端返回 `-101` / `-352` 等业务码，
  /// 由 [BiliClient.getJson] 统一映射并抛出 [BiliException]。
  Future<BiliCursorPage<BiliDynamicEntry, String>> fetchUserDynamics({
    required int hostMid,
    String? offset,
    CancelToken? cancelToken,
  }) async {
    if (hostMid <= 0) {
      throw const BiliException(
        kind: BiliErrorKind.badRequest,
        message: '用户 UID 无效',
      );
    }

    final data = await _client.getJson(
      spaceDynamicEndpoint,
      queryParameters: <String, Object?>{
        'host_mid': hostMid,
        'offset': offset ?? '',
        'features': 'itemOpusStyle',
        'timezone_offset': -480,
      },
      signWbi: true,
      requireBuvid3: true,
      referer: 'https://space.bilibili.com/$hostMid/dynamic',
      cancelToken: cancelToken,
    );

    if (data is! Map) {
      throw _invalidResponse;
    }

    final rawItems = data['items'];
    final items = <BiliDynamicEntry>[];
    if (rawItems != null) {
      if (rawItems is! List) {
        throw _invalidResponse;
      }
      for (final rawItem in rawItems) {
        if (rawItem is Map<String, dynamic>) {
          items.add(BiliDynamicEntry.fromJson(rawItem));
        } else if (rawItem is Map) {
          items.add(
            BiliDynamicEntry.fromJson(
              rawItem.map((key, value) => MapEntry(key.toString(), value)),
            ),
          );
        }
      }
    }

    final next = data['offset']?.toString();
    final hasNext =
        data['has_more'] == true && next != null && next.isNotEmpty;

    return (items: items, next: hasNext ? next : null);
  }
}
