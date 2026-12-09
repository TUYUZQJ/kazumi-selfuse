import 'package:dio/dio.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_models.dart';

typedef BiliCursorPage<T, C> = ({List<T> items, C? next});

/// B 站账号的观看历史、稍后再看和关注动态。
class BiliActivityService {
  const BiliActivityService(this._client);

  static const _base = BiliClient.apiBaseUrl;
  static const _toview = '/x/v2/history/toview';
  final BiliClient _client;

  Future<BiliCursorPage<BiliHistoryEntry, BiliHistoryCursor>> history(
    BiliHistoryCursor? cursor,
    CancelToken cancelToken,
  ) async {
    final data = await _get(
      '/x/web-interface/history/cursor',
      query: {
        'ps': 20,
        'type': 'all',
        if (cursor != null) ...{
          'max': cursor.max,
          'view_at': cursor.viewAt,
          'business': cursor.business,
        },
      },
      cancelToken: cancelToken,
    );
    final rawItems = _items(data, 'list');
    final rawCursor = data['cursor'];
    BiliHistoryCursor? next;
    if (rawItems.isNotEmpty && rawCursor is Map) {
      final max = int.tryParse('${rawCursor['max']}') ?? 0;
      final viewAt = int.tryParse('${rawCursor['view_at']}') ?? 0;
      final business = rawCursor['business']?.toString() ?? '';
      if (max > 0 && viewAt > 0) {
        next = (max: max, viewAt: viewAt, business: business);
      }
    }
    return (
      items: rawItems
          .map(BiliHistoryEntry.fromJson)
          .where((entry) => entry.isVideo)
          .toList(),
      next: next,
    );
  }

  Future<void> deleteHistory(String key) =>
      _client.postAccountForm('/x/v2/history/delete', {'kid': key});

  Future<List<BiliVideoSummary>> toview(CancelToken cancelToken) async {
    final data = await _get(_toview, cancelToken: cancelToken);
    return _items(data, 'list').map(BiliVideoSummary.fromRcmdJson).toList();
  }

  Future<void> addToview(BiliVideoSummary video) => _client.postAccountForm(
    '$_toview/add',
    video.aid > 0 ? {'aid': video.aid} : {'bvid': video.bvid},
  );

  Future<void> removeToview(int aid) =>
      _client.postAccountForm('$_toview/del', {'aid': aid});

  Future<void> clearToview() => _client.postAccountForm('$_toview/clear', {});

  Future<BiliCursorPage<BiliDynamicEntry, String>> dynamics(
    String? offset,
    CancelToken cancelToken,
  ) async {
    final data = await _get(
      '/x/polymer/web-dynamic/v1/feed/all',
      query: {
        'type': 'all',
        'offset': offset ?? '',
        'features': 'itemOpusStyle',
      },
      signWbi: true,
      referer: 'https://t.bilibili.com/',
      cancelToken: cancelToken,
    );
    final next = data['offset']?.toString();
    return (
      items: _items(data, 'items').map(BiliDynamicEntry.fromJson).toList(),
      next: data['has_more'] == true && next != null && next.isNotEmpty
          ? next
          : null,
    );
  }

  Future<Map> _get(
    String path, {
    Map<String, Object?>? query,
    bool signWbi = false,
    String referer = BiliClient.defaultReferer,
    required CancelToken cancelToken,
  }) async {
    if (!_client.currentCredentials.isLoggedIn) {
      throw const BiliException(
        kind: BiliErrorKind.unauthorized,
        message: '请扫码登录后查看',
      );
    }
    final data = await _client.getJson(
      '$_base$path',
      queryParameters: query,
      signWbi: signWbi,
      referer: referer,
      cancelToken: cancelToken,
    );
    if (data is! Map) throw _invalidResponse;
    return data;
  }

  List<Map<String, dynamic>> _items(Map data, String field) {
    final items = data[field];
    // 空列表有时会以 null 下发。
    if (items == null) return [];
    if (items is! List) throw _invalidResponse;
    return items.whereType<Map<String, dynamic>>().toList();
  }

  static const _invalidResponse = BiliException(
    kind: BiliErrorKind.parseError,
    message: 'B 站列表响应格式异常',
  );
}
