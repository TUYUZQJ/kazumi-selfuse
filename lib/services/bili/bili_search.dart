// B 站搜索（视频 / 番剧 / 用户 / 直播）与首页推荐流服务。
//
// 接口路径与参数参考 SocialSisterYi/bilibili-API-collect 及 PiliPala / BiliSail（GPL-3.0）。

import 'package:dio/dio.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_models.dart';

class BiliSearchService {
  BiliSearchService(this._client);

  static const String searchTypeEndpoint =
      '${BiliClient.apiBaseUrl}/x/web-interface/wbi/search/type';
  static const String rcmdFeedEndpoint =
      '${BiliClient.apiBaseUrl}/x/web-interface/wbi/index/top/feed/rcmd';
  static const String popularEndpoint =
      '${BiliClient.apiBaseUrl}/x/web-interface/popular';

  final BiliClient _client;

  /// 按关键词搜索视频（支持游客态，自动补齐 `buvid3` 并加 WBI 签名）。
  Future<BiliSearchPage<BiliVideoSummary>> searchVideos(
    String keyword, {
    int page = 1,
    int pageSize = 20,
    String order = 'totalrank',
    CancelToken? cancelToken,
  }) async {
    return _searchByType<BiliVideoSummary>(
      keyword: keyword,
      searchType: BiliSearchType.video,
      page: page,
      pageSize: pageSize,
      extraParams: <String, Object?>{'order': order},
      itemParser: BiliVideoSummary.fromSearchVideoJson,
      cancelToken: cancelToken,
    );
  }

  /// 按关键词搜索番剧。
  Future<BiliSearchPage<BiliBangumiSummary>> searchBangumi(
    String keyword, {
    int page = 1,
    int pageSize = 20,
    CancelToken? cancelToken,
  }) async {
    return _searchByType<BiliBangumiSummary>(
      keyword: keyword,
      searchType: BiliSearchType.mediaBangumi,
      page: page,
      pageSize: pageSize,
      itemParser: BiliBangumiSummary.fromSearchJson,
      cancelToken: cancelToken,
    );
  }

  /// 按关键词搜索 UP 主 / 用户。
  Future<BiliSearchPage<BiliUserSearchItem>> searchUsers(
    String keyword, {
    int page = 1,
    int pageSize = 20,
    CancelToken? cancelToken,
  }) async {
    return _searchByType<BiliUserSearchItem>(
      keyword: keyword,
      searchType: BiliSearchType.biliUser,
      page: page,
      pageSize: pageSize,
      itemParser: BiliUserSearchItem.fromSearchJson,
      cancelToken: cancelToken,
    );
  }

  /// 按关键词搜索直播间。
  Future<BiliSearchPage<BiliLiveRoom>> searchLiveRooms(
    String keyword, {
    int page = 1,
    int pageSize = 20,
    CancelToken? cancelToken,
  }) async {
    return _searchByType<BiliLiveRoom>(
      keyword: keyword,
      searchType: BiliSearchType.liveRoom,
      page: page,
      pageSize: pageSize,
      itemParser: BiliLiveRoom.fromListJson,
      cancelToken: cancelToken,
    );
  }

  /// 拉取首页推荐视频流（游客态若推荐接口为空或受限时，自动回退热门榜）。
  Future<List<BiliVideoSummary>> fetchRecommendFeed({
    int page = 1,
    int pageSize = 12,
    bool fallbackToPopular = true,
    CancelToken? cancelToken,
  }) async {
    try {
      final data = await _client.getJson(
        rcmdFeedEndpoint,
        queryParameters: <String, Object?>{
          'fresh_type': 4,
          'feed_version': 'V8',
          'ps': pageSize,
          'fresh_idx': page,
          'fresh_idx_1h': page,
        },
        signWbi: true,
        requireBuvid3: true,
        cancelToken: cancelToken,
      );
      if (data is Map) {
        final rawItems = data['item'];
        if (rawItems is List && rawItems.isNotEmpty) {
          return [
            for (final raw in rawItems)
              if (raw is Map)
                BiliVideoSummary.fromRcmdJson(
                  raw.map((k, v) => MapEntry(k.toString(), v)),
                ),
          ].where((item) => item.bvid.isNotEmpty).toList(growable: false);
        }
      }
    } on BiliException catch (e) {
      if (!fallbackToPopular || e.kind == BiliErrorKind.cancelled) {
        rethrow;
      }
    }

    if (!fallbackToPopular) {
      return const <BiliVideoSummary>[];
    }
    return fetchPopularVideos(
      page: page,
      pageSize: pageSize,
      cancelToken: cancelToken,
    );
  }

  /// 拉取全站热门视频列表（免登录可用）。
  Future<List<BiliVideoSummary>> fetchPopularVideos({
    int page = 1,
    int pageSize = 20,
    CancelToken? cancelToken,
  }) async {
    final data = await _client.getJson(
      popularEndpoint,
      queryParameters: <String, Object?>{
        'pn': page,
        'ps': pageSize,
      },
      requireBuvid3: true,
      cancelToken: cancelToken,
    );
    if (data is! Map) {
      return const <BiliVideoSummary>[];
    }
    final list = data['list'];
    if (list is! List) {
      return const <BiliVideoSummary>[];
    }
    return [
      for (final raw in list)
        if (raw is Map)
          BiliVideoSummary.fromRcmdJson(
            raw.map((k, v) => MapEntry(k.toString(), v)),
          ),
    ];
  }

  Future<BiliSearchPage<T>> _searchByType<T>({
    required String keyword,
    required BiliSearchType searchType,
    required int page,
    required int pageSize,
    required T Function(Map<String, dynamic>) itemParser,
    Map<String, Object?> extraParams = const <String, Object?>{},
    CancelToken? cancelToken,
  }) async {
    final trimmedKeyword = keyword.trim();
    if (trimmedKeyword.isEmpty) {
      return BiliSearchPage<T>(
        items: const [],
        page: page,
        pageSize: pageSize,
        numResults: 0,
        numPages: 0,
      );
    }

    final data = await _client.getJson(
      searchTypeEndpoint,
      queryParameters: <String, Object?>{
        'search_type': searchType.apiValue,
        'keyword': trimmedKeyword,
        'page': page,
        'page_size': pageSize,
        ...extraParams,
      },
      signWbi: true,
      requireBuvid3: true,
      cancelToken: cancelToken,
    );
    if (data is! Map) {
      return BiliSearchPage<T>(
        items: const [],
        page: page,
        pageSize: pageSize,
        numResults: 0,
        numPages: 0,
      );
    }

    final rawResult = data['result'];
    List<dynamic> rawList;
    if (rawResult is List) {
      rawList = rawResult;
    } else if (rawResult is Map) {
      // 直播搜索有时将结果包在 result.live_room 字段内。
      final nested = rawResult['live_room'];
      rawList = nested is List ? nested : const <dynamic>[];
    } else {
      rawList = const <dynamic>[];
    }

    final items = <T>[
      for (final entry in rawList)
        if (entry is Map)
          itemParser(entry.map((k, v) => MapEntry(k.toString(), v))),
    ];

    final numResults = _asInt(data['numResults'], items.length);
    final numPages = _asInt(
      data['numPages'],
      items.isEmpty ? 0 : page,
    );
    return BiliSearchPage<T>(
      items: items,
      page: _asInt(data['page'], page),
      pageSize: _asInt(data['pagesize'], pageSize),
      numResults: numResults,
      numPages: numPages,
    );
  }

  int _asInt(dynamic value, int fallback) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? fallback;
    return fallback;
  }
}
