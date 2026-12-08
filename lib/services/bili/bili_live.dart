// B 站直播分区、直播间列表与直播流地址（HLS / FLV）解析服务。
//
// 接口规范参考 SocialSisterYi/bilibili-API-collect 及 PiliPala / BiliSail（GPL-3.0）。

import 'package:dio/dio.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_models.dart';

class BiliLiveService {
  BiliLiveService(this._client);

  static const String areaListEndpoint =
      '${BiliClient.liveApiBaseUrl}/room/v1/Area/getList';
  static const String roomListEndpoint =
      '${BiliClient.liveApiBaseUrl}/xlive/web-interface/v1/second/getList';
  static const String webMainRecListEndpoint =
      '${BiliClient.liveApiBaseUrl}/xlive/web-interface/v1/webMain/getMoreRecList';
  static const String roomInfoEndpoint =
      '${BiliClient.liveApiBaseUrl}/room/v1/Room/get_info';
  static const String roomPlayInfoEndpoint =
      '${BiliClient.liveApiBaseUrl}/xlive/web-room/v2/index/getRoomPlayInfo';

  final BiliClient _client;

  /// 获取直播全部分区与子分区列表。
  Future<List<BiliLiveArea>> fetchLiveAreas({CancelToken? cancelToken}) async {
    final data = await _client.getJson(
      areaListEndpoint,
      referer: BiliClient.liveReferer,
      cancelToken: cancelToken,
    );
    if (data is! List) {
      return const <BiliLiveArea>[];
    }
    final areas = <BiliLiveArea>[];
    for (final parentRaw in data) {
      if (parentRaw is! Map) continue;
      final parent = parentRaw.map((k, v) => MapEntry(k.toString(), v));
      final parentId = _asInt(parent['id']);
      final parentName = (parent['name'] ?? '').toString();
      final subList = parent['list'];
      if (subList is List && subList.isNotEmpty) {
        for (final subRaw in subList) {
          if (subRaw is! Map) continue;
          areas.add(
            BiliLiveArea.fromJson(
              subRaw.map((k, v) => MapEntry(k.toString(), v)),
              fallbackParentId: parentId,
              fallbackParentName: parentName,
            ),
          );
        }
      } else {
        areas.add(
          BiliLiveArea(
            id: 0,
            parentId: parentId,
            name: parentName,
            parentName: parentName,
          ),
        );
      }
    }
    return areas;
  }

  /// 获取直播间列表（默认全站按在线人气排序，支持按父/子分区筛选）。
  ///
  /// 注意：B 站 `second/getList` 已启用 WBI 签名校验；若全站推荐请求触发风控，
  /// 自动回退至 `webMain/getMoreRecList`。
  Future<List<BiliLiveRoom>> fetchLiveRooms({
    int parentAreaId = 0,
    int areaId = 0,
    int page = 1,
    int pageSize = 20,
    String sortType = 'online',
    CancelToken? cancelToken,
  }) async {
    try {
      final data = await _client.getJson(
        roomListEndpoint,
        queryParameters: <String, Object?>{
          'platform': 'web',
          'parent_area_id': parentAreaId,
          'area_id': areaId,
          'sort_type': sortType,
          'page': page,
          'page_size': pageSize,
          'web_location': '444.253',
        },
        referer: BiliClient.liveReferer,
        signWbi: true,
        requireBuvid3: true,
        cancelToken: cancelToken,
      );
      if (data is Map) {
        final list = data['list'];
        if (list is List && list.isNotEmpty) {
          return [
            for (final raw in list)
              if (raw is Map)
                BiliLiveRoom.fromListJson(
                  raw.map((k, v) => MapEntry(k.toString(), v)),
                ),
          ];
        }
      }
    } on BiliException catch (e) {
      if (e.kind == BiliErrorKind.cancelled ||
          parentAreaId != 0 ||
          areaId != 0) {
        rethrow;
      }
    }

    if (parentAreaId != 0 || areaId != 0) {
      return const <BiliLiveRoom>[];
    }

    // 全站列表兜底：调用 webMain/getMoreRecList。
    final fallbackData = await _client.getJson(
      webMainRecListEndpoint,
      queryParameters: <String, Object?>{
        'platform': 'web',
        'web_location': '444.7',
      },
      referer: BiliClient.liveReferer,
      requireBuvid3: true,
      cancelToken: cancelToken,
    );
    if (fallbackData is! Map) {
      return const <BiliLiveRoom>[];
    }
    final recList = fallbackData['recommend_room_list'];
    if (recList is! List) {
      return const <BiliLiveRoom>[];
    }
    return [
      for (final raw in recList)
        if (raw is Map)
          BiliLiveRoom.fromListJson(
            raw.map((k, v) => MapEntry(k.toString(), v)),
          ),
    ];
  }

  /// 获取单个直播间基础信息（支持短号与真实房间号）。
  Future<BiliLiveRoom> fetchRoomInfo(
    int roomId, {
    CancelToken? cancelToken,
  }) async {
    final data = await _client.getJson(
      roomInfoEndpoint,
      queryParameters: <String, Object?>{'room_id': roomId},
      referer: BiliClient.liveReferer,
      cancelToken: cancelToken,
    );
    if (data is! Map) {
      throw const BiliException(
        kind: BiliErrorKind.parseError,
        message: '直播间信息响应格式异常',
      );
    }
    return BiliLiveRoom.fromListJson(
      data.map((k, v) => MapEntry(k.toString(), v)),
    );
  }

  /// 获取直播间播放流（同时拉取 HTTP-FLV 与 HLS fmp4/ts 协议流）。
  Future<BiliLivePlayInfo> fetchRoomPlayInfo(
    int roomId, {
    int qn = 10000,
    CancelToken? cancelToken,
  }) async {
    if (roomId <= 0) {
      throw const BiliException(
        kind: BiliErrorKind.badRequest,
        message: '直播间号无效',
      );
    }
    final data = await _client.getJson(
      roomPlayInfoEndpoint,
      queryParameters: <String, Object?>{
        'room_id': roomId,
        'protocol': '0,1',
        'format': '0,1,2',
        'codec': '0,1',
        'qn': qn,
        'platform': 'web',
        'ptype': 8,
      },
      referer: BiliClient.liveReferer,
      requireBuvid3: true,
      cancelToken: cancelToken,
    );
    if (data is! Map) {
      throw const BiliException(
        kind: BiliErrorKind.parseError,
        message: '直播流响应格式异常',
      );
    }
    return BiliLivePlayInfo.fromPlayInfoJson(
      data.map((k, v) => MapEntry(k.toString(), v)),
      headers: _client.buildPlaybackHeaders(referer: BiliClient.liveReferer),
    );
  }

  int _asInt(dynamic value, [int fallback = 0]) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? fallback;
    return fallback;
  }
}
