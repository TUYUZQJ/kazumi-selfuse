import 'package:dio/dio.dart';
import 'package:kazumi/modules/danmaku/danmaku_ch_convert.dart';
import 'package:kazumi/modules/danmaku/danmaku_episode_response.dart';
import 'package:kazumi/modules/danmaku/danmaku_module.dart';
import 'package:kazumi/modules/danmaku/danmaku_search_response.dart';
import 'package:kazumi/request/clients/danmaku_client.dart';
import 'package:kazumi/request/config/api_endpoints.dart';
import 'package:kazumi/utils/danmaku_server.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/storage/storage.dart';

class DanmakuApi {
  static final DanmakuClient _client = DanmakuClient.instance;

  /// 按「设置里填写的顺序」依次尝试所有弹幕服务地址。
  ///
  /// 只要有一个成功就返回；全部失败时抛出最后一个错误，便于上层给出具体原因。
  static Future<dynamic> _getPath(
    String path, {
    Map<String, dynamic>? queryParameters,
  }) async {
    final candidates = resolveDanmakuApiCandidates();
    Object? lastError;
    StackTrace? lastStack;
    for (final base in candidates) {
      try {
        return await _client.get('$base$path', queryParameters: queryParameters);
      } catch (error, stack) {
        lastError = error;
        lastStack = stack;
        KazumiLogger().w(
          'Danmaku: $base 请求失败，尝试下一个弹幕服务地址',
          error: error,
        );
      }
    }
    Error.throwWithStackTrace(
      lastError ?? Exception('没有可用的弹幕服务地址'),
      lastStack ?? StackTrace.current,
    );
  }

  static Future<int> getDanDanBangumiIDByBgmBangumiID(int bgmBangumiID) async {
    final path = ApiEndpoints.formatUrl(
      ApiEndpoints.dandanAPIInfoByBgmBangumiId,
      [bgmBangumiID],
    );
    final jsonData = await _getPath(path);
    return DanmakuEpisodeResponse.fromJson(jsonData).bangumiId;
  }

  static Future<DanmakuEpisodeResponse> getDanDanEpisodesByDanDanBangumiID(
    int bangumiID,
  ) async {
    final path = ApiEndpoints.dandanAPIInfo + bangumiID.toString();
    final jsonData = await _getPath(path);
    return DanmakuEpisodeResponse.fromJson(jsonData);
  }

  // v2 episode search avoids the anime search's 25-result cap.
  // Fetch full episode lists separately; search results can truncate them.
  static Future<DanmakuSearchResponse> searchAnimes(String title) async {
    final jsonData = await _getPath(
      ApiEndpoints.dandanAPISearchEpisodes,
      queryParameters: {'anime': title, 'v2': 'true'},
    );
    return DanmakuSearchResponse.fromJson(jsonData);
  }

  static Future<List<DanmakuEntry>> getDanDanmaku(
    int bangumiID,
    int episode,
  ) async {
    if (bangumiID == 0) {
      return [];
    }
    // Automatic matching relies on an undocumented episode ID convention.
    return _getComments('$bangumiID${episode.toString().padLeft(4, '0')}');
  }

  static Future<List<DanmakuEntry>> getDanDanmakuByEpisodeID(int episodeID) =>
      _getComments(episodeID.toString());

  static Future<DandanConnectionTestResult> testCredentials({
    required String appId,
    required String appSecret,
    CancelToken? cancelToken,
  }) =>
      _client.testConnection(
        appId: appId,
        appSecret: appSecret,
        cancelToken: cancelToken,
      );

  static Future<List<DanmakuEntry>> _getComments(String episodeID) async {
    final endPointPath = '${ApiEndpoints.dandanAPIComment}$episodeID';
    final conversion = DanmakuChConvert.fromValue(
      GStorage.getSetting(SettingsKeys.danmakuChConvert),
    );
    final jsonData = await _getPath(
      endPointPath,
      queryParameters: {
        'withRelated': 'true',
        'chConvert': conversion.value.toString(),
      },
    );
    final List<dynamic> comments = jsonData['comments'];
    return [for (final comment in comments) DanmakuEntry.fromJson(comment)];
  }
}
