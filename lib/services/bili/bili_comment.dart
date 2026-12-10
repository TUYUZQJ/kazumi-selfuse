// B 站评论区（主评论游标分页 + 二级楼中楼回复）服务。
//
// 接口规范参考 SocialSisterYi/bilibili-API-collect 及 PiliPala / BiliSail（GPL-3.0）。

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_models.dart';

class BiliCommentService {
  BiliCommentService(this._client);

  static const String mainReplyEndpoint =
      '${BiliClient.apiBaseUrl}/x/v2/reply/wbi/main';
  static const String subReplyEndpoint =
      '${BiliClient.apiBaseUrl}/x/v2/reply/reply';

  /// 评论区类型：1=视频稿件。
  static const int typeVideo = 1;

  /// 排序模式：3=按热度，2=按时间。
  static const int modeHot = 3;
  static const int modeLatest = 2;

  final BiliClient _client;

  /// 获取主评论列表（支持游标分页：`nextOffset` 优先，兼容旧版 `nextCursor`）。
  Future<BiliCommentPage> fetchComments({
    required int oid,
    int type = typeVideo,
    int mode = modeHot,
    int nextCursor = 0,
    String nextOffset = '',
    CancelToken? cancelToken,
  }) async {
    if (oid <= 0) {
      throw const BiliException(
        kind: BiliErrorKind.badRequest,
        message: '评论区 oid 无效',
      );
    }

    final paginationStr = jsonEncode(<String, String>{'offset': nextOffset});
    final query = <String, Object?>{
      'oid': oid,
      'type': type,
      'mode': mode,
      'plat': 1,
      if (nextOffset.isEmpty && nextCursor <= 0) 'seek_rpid': '',
      'web_location': '1315875',
      'pagination_str': paginationStr,
      if (nextOffset.isEmpty && nextCursor > 0) 'next': nextCursor,
    };

    final data = await _client.getJson(
      mainReplyEndpoint,
      queryParameters: query,
      signWbi: true,
      requireBuvid3: true,
      cancelToken: cancelToken,
    );
    if (data is! Map) {
      throw const BiliException(
        kind: BiliErrorKind.parseError,
        message: '评论区响应格式异常',
      );
    }
    return BiliCommentPage.fromMainJson(
      data.map((k, v) => MapEntry(k.toString(), v)),
    );
  }

  /// 获取某条根评论下的二级回复分页列表。
  Future<BiliSubReplyPage> fetchSubReplies({
    required int oid,
    required int rootRpid,
    int type = typeVideo,
    int page = 1,
    int pageSize = 10,
    CancelToken? cancelToken,
  }) async {
    if (oid <= 0 || rootRpid <= 0) {
      throw const BiliException(
        kind: BiliErrorKind.badRequest,
        message: '二级回复请求参数无效',
      );
    }

    final data = await _client.getJson(
      subReplyEndpoint,
      queryParameters: <String, Object?>{
        'oid': oid,
        'type': type,
        'root': rootRpid,
        'pn': page,
        'ps': pageSize,
      },
      requireBuvid3: true,
      cancelToken: cancelToken,
    );
    if (data is! Map) {
      throw const BiliException(
        kind: BiliErrorKind.parseError,
        message: '二级回复响应格式异常',
      );
    }
    return BiliSubReplyPage.fromJson(
      data.map((k, v) => MapEntry(k.toString(), v)),
    );
  }
}
