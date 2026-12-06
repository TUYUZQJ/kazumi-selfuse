import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:kazumi/modules/danmaku/danmaku_ch_convert.dart';
import 'package:kazumi/modules/danmaku/danmaku_episode_response.dart';
import 'package:kazumi/modules/danmaku/danmaku_module.dart';
import 'package:kazumi/modules/danmaku/danmaku_search_response.dart';
import 'package:kazumi/request/clients/danmaku_client.dart';
import 'package:kazumi/request/config/api_endpoints.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/network/network_connectivity_monitor.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/danmaku_server.dart';

class DanmakuApi {
  static final DanmakuClient _client = DanmakuClient.instance;

  /// 运行期缓存的最近一次成功命中的自建弹幕服务基地址。
  static String? _activeBaseUrl;
  static int _invalidationGeneration = 0;
  static bool _hooksRegistered = false;

  /// 注册网络切换与共享主机变更监听（幂等），确保切网或修改主机后重新按局域网优先尝试。
  static void _ensureHooksRegistered() {
    if (_hooksRegistered) {
      return;
    }
    _hooksRegistered = true;
    NetworkConnectivityMonitor.instance.registerInvalidationHook(
      invalidateProbeCache,
    );
    ServiceHostRegistry.instance.addListener(invalidateProbeCache);
  }

  /// 清除当前缓存的可用自建弹幕服务地址，下次请求重新按优先级探测。
  static void invalidateProbeCache() {
    _invalidationGeneration++;
    _activeBaseUrl = null;
  }

  @visibleForTesting
  static String? get debugActiveBaseUrl => _activeBaseUrl;

  @visibleForTesting
  static Future<dynamic> getPathForTest(
    String path, {
    Map<String, dynamic>? queryParameters,
    DanmakuClient? client,
    ServiceHostRegistry? registry,
  }) {
    return _getPath(
      path,
      queryParameters: queryParameters,
      client: client,
      registry: registry,
    );
  }

  /// 构建本次请求的候选尝试顺序：
  /// - 若缓存地址仍在候选中，且缓存本身为局域网地址或候选中不存在其他自建局域网地址，则优先复用缓存；
  /// - 否则保持 `candidates` 的「局域网优先」顺序，避免回到局域网后滞留在 Tailscale/公网。
  static List<String> _buildAttemptOrder(
    List<String> candidates, {
    ServiceHostRegistry? registry,
  }) {
    final active = _activeBaseUrl;
    if (active == null || !candidates.contains(active)) {
      return candidates;
    }
    final effectiveRegistry = registry ?? ServiceHostRegistry.instance;
    final activeIsLan =
        effectiveRegistry.effectiveTypeForHost(active) == ServiceHostType.lan;
    final hasSelfHostedLan = candidates.any(
      (c) =>
          !isOfficialDanmakuServer(c) &&
          effectiveRegistry.effectiveTypeForHost(c) == ServiceHostType.lan,
    );
    if (activeIsLan || !hasSelfHostedLan) {
      return <String>[
        active,
        for (final candidate in candidates)
          if (candidate != active) candidate,
      ];
    }
    return candidates;
  }

  /// 按「局域网优先 + 运行期可用缓存」依次尝试所有弹幕服务地址。
  ///
  /// 只要有一个成功就返回；全部失败时抛出最后一个错误，便于上层给出具体原因。
  /// 若用户配置了自建服务但全部连接失败、仅末尾官方兜底报缺凭据，则保留自建网络错误，
  /// 避免误导用户以为必须配置官方弹弹play凭据。
  static Future<dynamic> _getPath(
    String path, {
    Map<String, dynamic>? queryParameters,
    DanmakuClient? client,
    ServiceHostRegistry? registry,
  }) async {
    _ensureHooksRegistered();
    final effectiveClient = client ?? _client;
    final generation = _invalidationGeneration;
    final candidates = resolveDanmakuApiCandidates(registry: registry);
    final ordered = _buildAttemptOrder(candidates, registry: registry);
    Object? lastError;
    StackTrace? lastStack;
    Object? lastSelfHostedError;
    StackTrace? lastSelfHostedStack;
    for (final base in ordered) {
      final official = isOfficialDanmakuServer(base);
      try {
        final response = await effectiveClient.get(
          '$base$path',
          queryParameters: queryParameters,
        );
        if (!official && generation == _invalidationGeneration) {
          _activeBaseUrl = base;
        }
        return response;
      } catch (error, stack) {
        if (generation == _invalidationGeneration && base == _activeBaseUrl) {
          _activeBaseUrl = null;
        }
        lastError = error;
        lastStack = stack;
        if (!official) {
          lastSelfHostedError = error;
          lastSelfHostedStack = stack;
        }
        KazumiLogger().w(
          'Danmaku: $base 请求失败，尝试下一个弹幕服务地址',
          error: error,
        );
      }
    }
    if (lastError is DandanCredentialsMissingException &&
        lastSelfHostedError != null) {
      Error.throwWithStackTrace(
        lastSelfHostedError,
        lastSelfHostedStack ?? StackTrace.current,
      );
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
