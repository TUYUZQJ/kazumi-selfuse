// B 站视频详情、相关推荐与 playurl（DASH 音视频分离 / DURL）解析服务。
//
// 接口与 fnval=4048 参数规范参考 SocialSisterYi/bilibili-API-collect 及 PiliPala / BiliSail（GPL-3.0）。

import 'dart:async';
import 'dart:collection';

import 'package:dio/dio.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_playurl_cache.dart';
import 'package:kazumi/services/storage/storage.dart';

export 'package:kazumi/services/bili/bili_playurl_cache.dart';

class BiliVideoService {
  BiliVideoService(
    this._client, {
    BiliAuthService? authService,
    BiliPlayUrlCache? playUrlCache,
    this.prefetchTimeout = defaultPrefetchTimeout,
  })  : _authService = authService,
        _playUrlCache = playUrlCache ?? BiliPlayUrlCache();

  /// 弱网下后台预取的默认超时上限（避免卡片预取长期占死在途去重槽位）。
  static const Duration defaultPrefetchTimeout = Duration(seconds: 6);

  static const String viewEndpoint =
      '${BiliClient.apiBaseUrl}/x/web-interface/view';
  static const String relatedEndpoint =
      '${BiliClient.apiBaseUrl}/x/web-interface/archive/related';
  static const String playUrlEndpoint =
      '${BiliClient.apiBaseUrl}/x/player/wbi/playurl';
  static const String pgcPlayUrlEndpoint =
      '${BiliClient.apiBaseUrl}/pgc/player/web/v2/playurl';
  static const String pgcSeasonEndpoint =
      '${BiliClient.apiBaseUrl}/pgc/view/web/season';

  /// DASH + HDR + 4K + 杜比音频/视界 + 8K + AV1 全特性位掩码。
  static const int dashFnvalAll = 4048;

  /// DASH + 杜比音频 + AV1（大会员在 1080P60 及以下使用，不含 HDR/4K/杜比视界/8K）。
  static const int dashFnvalVipStandard = 16 | 256 | 2048;

  /// DASH + AV1 基础位掩码（游客 / 普通登录账号使用，不含 VIP 专属的 HDR/4K/杜比/8K）。
  static const int dashFnvalBasic = 16 | 2048;

  /// 兼容别名：非 4K 标准 DASH 位掩码。
  static const int dashFnvalStandard = dashFnvalBasic;

  final BiliClient _client;
  final BiliAuthService? _authService;
  final BiliPlayUrlCache _playUrlCache;
  final Duration prefetchTimeout;
  final Map<BiliPlayUrlCacheKey, Future<BiliPlayUrlResult>> _inFlightPlayUrl =
      <BiliPlayUrlCacheKey, Future<BiliPlayUrlResult>>{};
  final Map<BiliPlayUrlCacheKey, CancelToken> _inFlightCancelTokens =
      <BiliPlayUrlCacheKey, CancelToken>{};
  final Map<BiliPlayUrlCacheKey, Timer> _inFlightTimeoutTimers =
      <BiliPlayUrlCacheKey, Timer>{};
  final LinkedHashMap<String, ({BiliVideoDetail value, DateTime storedAt})>
      _detailCache =
      LinkedHashMap<String, ({BiliVideoDetail value, DateTime storedAt})>();
  final Map<String, Future<BiliVideoDetail>> _inFlightDetail =
      <String, Future<BiliVideoDetail>>{};
  final LinkedHashMap<int, ({BiliBangumiSeasonDetail value, DateTime storedAt})>
      _seasonDetailCache =
      LinkedHashMap<int, ({BiliBangumiSeasonDetail value, DateTime storedAt})>();
  final Map<int, Future<BiliBangumiSeasonDetail>> _inFlightSeasonDetail =
      <int, Future<BiliBangumiSeasonDetail>>{};
  int _cacheEpoch = 0;

  static const Duration _detailCacheTtl = Duration(minutes: 2);
  static const int _detailCacheMaxEntries = 16;

  /// 短期 playurl 预取缓存（供播放页命中与测试校验）。
  BiliPlayUrlCache get playUrlCache => _playUrlCache;

  /// 当前在途去重的 playurl 预取请求数（供诊断与测试校验）。
  int get inFlightPlayUrlCount => _inFlightPlayUrl.length;

  /// 当前在途去重的视频详情预取请求数（供诊断与测试校验）。
  int get inFlightDetailCount => _inFlightDetail.length;

  static String? _resolveDetailCacheKey({String? bvid, int? aid}) {
    final trimmed = (bvid ?? '').trim();
    if (trimmed.isNotEmpty) return 'bv:$trimmed';
    if (aid != null && aid > 0) return 'av:$aid';
    return null;
  }

  /// 查询并优先复用点击卡片时预取的视频详情（命中短期缓存或合并在途请求）。
  Future<({BiliVideoDetail detail, bool fromPrefetch})> fetchVideoDetailCached({
    String? bvid,
    int? aid,
    bool forceRefresh = false,
    CancelToken? cancelToken,
  }) async {
    final key = _resolveDetailCacheKey(bvid: bvid, aid: aid);
    if (key != null && !forceRefresh) {
      final cached = _readDetailCache(key);
      if (cached != null) {
        return (detail: cached, fromPrefetch: true);
      }
      final inFlight = _inFlightDetail[key];
      if (inFlight != null) {
        try {
          final detail = await _awaitWithCancelToken(inFlight, cancelToken);
          return (detail: detail, fromPrefetch: true);
        } catch (e) {
          if (cancelToken?.isCancelled ?? false) rethrow;
          // 后台预取若因弱网超时/瞬时失败结束，不直接报错，回落正常请求。
        }
      }
    }
    final detail = await fetchVideoDetail(
      bvid: bvid,
      aid: aid,
      cancelToken: cancelToken,
    );
    if (key != null) {
      _putDetailCache(key, detail);
    }
    return (detail: detail, fromPrefetch: false);
  }

  /// 点击无 `cid` 卡片（搜索/动态/用户空间）时立即预取详情，并在拿到 `cid` 后立刻链式预取 playurl。
  Future<BiliVideoDetail?> prefetchVideoDetail({
    String? bvid,
    int? aid,
    bool chainPlayUrl = true,
  }) async {
    final key = _resolveDetailCacheKey(bvid: bvid, aid: aid);
    if (key == null) return null;
    final cached = _readDetailCache(key);
    if (cached != null) {
      if (chainPlayUrl && cached.cid > 0) {
        unawaited(
          prefetchPlayUrl(
            bvid: cached.bvid.isNotEmpty ? cached.bvid : bvid,
            aid: cached.aid > 0 ? cached.aid : aid,
            cid: cached.cid,
          ),
        );
      }
      return cached;
    }
    final existing = _inFlightDetail[key];
    if (existing != null) {
      try {
        return await existing;
      } catch (_) {
        return null;
      }
    }
    final token = CancelToken();
    Timer? timeoutTimer;
    if (prefetchTimeout > Duration.zero) {
      timeoutTimer = Timer(prefetchTimeout, () {
        if (!token.isCancelled) token.cancel('prefetch_timeout');
      });
    }
    late final Future<BiliVideoDetail> pending;
    pending = fetchVideoDetail(
      bvid: bvid,
      aid: aid,
      cancelToken: token,
    ).then((detail) {
      _putDetailCache(key, detail);
      if (chainPlayUrl && detail.cid > 0) {
        unawaited(
          prefetchPlayUrl(
            bvid: detail.bvid.isNotEmpty ? detail.bvid : bvid,
            aid: detail.aid > 0 ? detail.aid : aid,
            cid: detail.cid,
          ),
        );
      }
      return detail;
    });
    _inFlightDetail[key] = pending;
    unawaited(
      pending
          .then<void>((_) {}, onError: (Object _, StackTrace _) {})
          .whenComplete(() {
            timeoutTimer?.cancel();
            if (identical(_inFlightDetail[key], pending)) {
              _inFlightDetail.remove(key);
            }
          }),
    );
    try {
      return await pending;
    } catch (_) {
      return null;
    }
  }

  /// 查询并优先复用点击番剧卡片时预取的番剧剧集详情。
  Future<({BiliBangumiSeasonDetail season, bool fromPrefetch})>
      fetchBangumiSeasonDetailCached({
    required int seasonId,
    bool forceRefresh = false,
    CancelToken? cancelToken,
  }) async {
    if (seasonId > 0 && !forceRefresh) {
      final cached = _readSeasonDetailCache(seasonId);
      if (cached != null) {
        return (season: cached, fromPrefetch: true);
      }
      final inFlight = _inFlightSeasonDetail[seasonId];
      if (inFlight != null) {
        try {
          final season = await _awaitWithCancelToken(inFlight, cancelToken);
          return (season: season, fromPrefetch: true);
        } catch (_) {
          if (cancelToken?.isCancelled ?? false) rethrow;
        }
      }
    }
    final season = await fetchBangumiSeasonDetail(
      seasonId: seasonId,
      cancelToken: cancelToken,
    );
    if (seasonId > 0) {
      _putSeasonDetailCache(seasonId, season);
    }
    return (season: season, fromPrefetch: false);
  }

  /// 点击番剧搜索卡片时立即预取剧集详情，并在返回后链式预取首集 playurl。
  Future<BiliBangumiSeasonDetail?> prefetchBangumiSummary(
    BiliBangumiSummary bangumi,
  ) async {
    final seasonId = bangumi.seasonId;
    if (seasonId <= 0) return null;
    final cached = _readSeasonDetailCache(seasonId);
    if (cached != null) {
      _chainFirstEpisodePlayUrl(cached);
      return cached;
    }
    final existing = _inFlightSeasonDetail[seasonId];
    if (existing != null) {
      try {
        return await existing;
      } catch (_) {
        return null;
      }
    }
    final token = CancelToken();
    Timer? timeoutTimer;
    if (prefetchTimeout > Duration.zero) {
      timeoutTimer = Timer(prefetchTimeout, () {
        if (!token.isCancelled) token.cancel('prefetch_timeout');
      });
    }
    late final Future<BiliBangumiSeasonDetail> pending;
    pending = fetchBangumiSeasonDetail(
      seasonId: seasonId,
      cancelToken: token,
    ).then((season) {
      _putSeasonDetailCache(seasonId, season);
      _chainFirstEpisodePlayUrl(season);
      return season;
    });
    _inFlightSeasonDetail[seasonId] = pending;
    unawaited(
      pending
          .then<void>((_) {}, onError: (Object _, StackTrace _) {})
          .whenComplete(() {
            timeoutTimer?.cancel();
            if (identical(_inFlightSeasonDetail[seasonId], pending)) {
              _inFlightSeasonDetail.remove(seasonId);
            }
          }),
    );
    try {
      return await pending;
    } catch (_) {
      return null;
    }
  }

  void _chainFirstEpisodePlayUrl(BiliBangumiSeasonDetail season) {
    if (season.episodes.isEmpty) return;
    final ep = season.episodes.first;
    if (ep.epId > 0 || ep.cid > 0) {
      unawaited(
        prefetchBangumiPlayUrl(
          epId: ep.epId > 0 ? ep.epId : null,
          cid: ep.cid > 0 ? ep.cid : null,
          aid: ep.aid > 0 ? ep.aid : null,
        ),
      );
    }
  }

  BiliVideoDetail? _readDetailCache(String key) {
    final entry = _detailCache[key];
    if (entry == null) return null;
    if (DateTime.now().difference(entry.storedAt) >= _detailCacheTtl) {
      _detailCache.remove(key);
      return null;
    }
    _detailCache.remove(key);
    _detailCache[key] = entry;
    return entry.value;
  }

  void _putDetailCache(String key, BiliVideoDetail detail) {
    _detailCache.remove(key);
    _detailCache[key] = (value: detail, storedAt: DateTime.now());
    while (_detailCache.length > _detailCacheMaxEntries) {
      _detailCache.remove(_detailCache.keys.first);
    }
  }

  BiliBangumiSeasonDetail? _readSeasonDetailCache(int seasonId) {
    final entry = _seasonDetailCache[seasonId];
    if (entry == null) return null;
    if (DateTime.now().difference(entry.storedAt) >= _detailCacheTtl) {
      _seasonDetailCache.remove(seasonId);
      return null;
    }
    _seasonDetailCache.remove(seasonId);
    _seasonDetailCache[seasonId] = entry;
    return entry.value;
  }

  void _putSeasonDetailCache(int seasonId, BiliBangumiSeasonDetail season) {
    _seasonDetailCache.remove(seasonId);
    _seasonDetailCache[seasonId] = (value: season, storedAt: DateTime.now());
    while (_seasonDetailCache.length > 8) {
      _seasonDetailCache.remove(_seasonDetailCache.keys.first);
    }
  }

  bool get _isLoggedIn =>
      _authService?.isLoggedIn ?? _client.currentCredentials.isLoggedIn;

  bool get _isVip => _authService?.isVip ?? false;

  /// 读取当前生效的 B 站清晰度上限设置（`0` 表示自动，不额外限制）。
  static int readConfiguredMaxQuality() {
    if (!GStorage.isSettingReady) {
      return 0;
    }
    return GStorage.tryGetSetting<int>(SettingsKeys.biliMaxQuality);
  }

  /// 按用户设置的清晰度上限与账号三态权限（游客 / 普通登录 / 大会员）计算实际发往 B 站 `playurl` 的 `qn`。
  ///
  /// - 游客（`!isLoggedIn`）：最高受限为 480P（`32`）；
  /// - 普通登录（`isLoggedIn && !isVip`）：最高受限为 1080P（`80`）；
  /// - 大会员（`isLoggedIn && isVip`）：无账号上限，自动档默认请求 4K（`120`），按显式 `preferredQn` / 设置上限裁剪；
  /// - 若用户设置了 `biliMaxQuality` 上限（例如 720P=`64`），任何身份都会严格收窄到 `<= cap`。
  static int resolveEffectiveRequestQn({
    int? preferredQn,
    required bool isLoggedIn,
    bool isVip = false,
    int? maxQualityCap,
  }) {
    final effectiveVip = isLoggedIn && isVip;
    final cap = maxQualityCap ?? readConfiguredMaxQuality();
    var target = (preferredQn != null && preferredQn > 0)
        ? preferredQn
        : (cap > 0
            ? cap
            : (!isLoggedIn
                ? BiliQualityOption.qn480p
                : (effectiveVip
                    ? BiliQualityOption.qn4k
                    : BiliQualityOption.qn1080p)));
    if (cap > 0 && target > cap) {
      target = cap;
    }
    if (!isLoggedIn && target > BiliQualityOption.guestMaxQn) {
      target = BiliQualityOption.guestMaxQn;
    } else if (isLoggedIn &&
        !effectiveVip &&
        target > BiliQualityOption.loggedInMaxQn) {
      target = BiliQualityOption.loggedInMaxQn;
    }
    return target;
  }

  /// 统一计算 `playurl`（普通稿件与番剧共用）请求参数三元组 `(qn, fnval, fourk)`，
  /// 确保在请求参数层按「游客 / 普通登录 / 大会员」三态严格生效且三者语义一致。
  static ({int qn, int fnval, int fourk}) resolvePlayUrlRequestParams({
    int? preferredQn,
    required bool isLoggedIn,
    required bool isVip,
    int? maxQualityCap,
    bool dash = true,
  }) {
    final effectiveVip = isLoggedIn && isVip;
    final cap = maxQualityCap ?? readConfiguredMaxQuality();
    final effectiveQn = resolveEffectiveRequestQn(
      preferredQn: preferredQn,
      isLoggedIn: isLoggedIn,
      isVip: effectiveVip,
      maxQualityCap: cap,
    );
    if (!dash) {
      return (qn: effectiveQn, fnval: 1, fourk: 0);
    }
    if (!effectiveVip) {
      // 游客与普通登录账号均无 4K / HDR / 杜比 / 8K 权限，统一发基础 DASH + AV1 且 fourk=0。
      return (qn: effectiveQn, fnval: dashFnvalBasic, fourk: 0);
    }
    final allowFourK = effectiveQn >= BiliQualityOption.qn4k;
    if (!allowFourK) {
      // 大会员主动选择或受上限限制在 1080P60 及以下时，不开启 4K/HDR/杜比视界/8K 标志位。
      return (qn: effectiveQn, fnval: dashFnvalVipStandard, fourk: 0);
    }
    final isAutoHighest =
        (preferredQn == null || preferredQn <= 0) && cap <= 0;
    if (isAutoHighest || effectiveQn >= BiliQualityOption.qn8k) {
      return (qn: effectiveQn, fnval: dashFnvalAll, fourk: 1);
    }
    var fnval = dashFnvalVipStandard | 128; // 4K
    if (effectiveQn >= BiliQualityOption.qnHdr) {
      fnval |= 64; // HDR
    }
    if (effectiveQn >= BiliQualityOption.qnDolby) {
      fnval |= 512; // 杜比视界
    }
    return (qn: effectiveQn, fnval: fnval, fourk: 1);
  }

  /// 获取普通视频稿件详情（含分 P 列表与 cid）。
  Future<BiliVideoDetail> fetchVideoDetail({
    String? bvid,
    int? aid,
    CancelToken? cancelToken,
  }) async {
    final query = _buildVideoIdParams(bvid: bvid, aid: aid);
    final data = await _client.getJson(
      viewEndpoint,
      queryParameters: query,
      cancelToken: cancelToken,
    );
    if (data is! Map) {
      throw const BiliException(
        kind: BiliErrorKind.parseError,
        message: '视频详情响应格式异常',
      );
    }
    return BiliVideoDetail.fromViewJson(
      data.map((k, v) => MapEntry(k.toString(), v)),
    );
  }

  /// 获取相关推荐视频列表。
  Future<List<BiliVideoSummary>> fetchRelatedVideos({
    String? bvid,
    int? aid,
    CancelToken? cancelToken,
  }) async {
    final query = _buildVideoIdParams(bvid: bvid, aid: aid);
    final data = await _client.getJson(
      relatedEndpoint,
      queryParameters: query,
      cancelToken: cancelToken,
    );
    if (data is! List) {
      return const <BiliVideoSummary>[];
    }
    return [
      for (final item in data)
        if (item is Map)
          BiliVideoSummary.fromRcmdJson(
            item.map((k, v) => MapEntry(k.toString(), v)),
          ),
    ];
  }

  /// 解析普通稿件播放地址（默认请求 `fnval=4048` 返回 DASH 音视频分离流）。
  ///
  /// 游客态降级策略：
  /// - 未登录时允许正常获取 480P（`qn=32`）及以下可播流
  /// - 若请求高于 480P 或响应清晰度受限，会在 [BiliPlayUrlResult.degradeReason]
  ///   给出明确原因提示，而不是静默失败。
  Future<BiliPlayUrlResult> fetchPlayUrl({
    String? bvid,
    int? aid,
    required int cid,
    int? preferredQn,
    int? maxQualityCap,
    bool dash = true,
    bool? isLoggedInOverride,
    bool? isVipOverride,
    CancelToken? cancelToken,
  }) async {
    final loggedIn = isLoggedInOverride ?? _isLoggedIn;
    final vip = loggedIn && (isVipOverride ?? _isVip);
    final cap = maxQualityCap ?? readConfiguredMaxQuality();
    final requestedQn = (preferredQn != null && preferredQn > 0)
        ? (cap > 0 && preferredQn > cap ? cap : preferredQn)
        : (cap > 0
            ? cap
            : (!loggedIn
                ? BiliQualityOption.qn480p
                : (vip
                    ? BiliQualityOption.qn4k
                    : BiliQualityOption.qn1080p)));
    // 向接口发出的 qn/fnval/fourk 按「游客 / 普通登录 / 大会员」三态与设置上限严格收窄。
    final reqParams = resolvePlayUrlRequestParams(
      preferredQn: preferredQn,
      isLoggedIn: loggedIn,
      isVip: vip,
      maxQualityCap: cap,
      dash: dash,
    );

    final query = <String, Object?>{
      ..._buildVideoIdParams(bvid: bvid, aid: aid, useAvidKey: true),
      'cid': cid,
      'qn': reqParams.qn,
      'fnver': 0,
      'fnval': reqParams.fnval,
      'fourk': reqParams.fourk,
    };

    final data = await _client.getJson(
      playUrlEndpoint,
      queryParameters: query,
      signWbi: true,
      requireBuvid3: true,
      cancelToken: cancelToken,
    );
    if (data is! Map) {
      throw const BiliException(
        kind: BiliErrorKind.parseError,
        message: 'playurl 响应格式异常',
      );
    }

    return BiliPlayUrlResult.fromJson(
      data.map((k, v) => MapEntry(k.toString(), v)),
      headers: _client.buildPlaybackHeaders(),
      isLoggedIn: loggedIn,
      isVip: vip,
      requestedQuality: requestedQn,
    );
  }

  /// 解析番剧（PGC）播放地址（`/pgc/player/web/v2/playurl`）。
  Future<BiliPlayUrlResult> fetchBangumiPlayUrl({
    int? epId,
    int? cid,
    int? aid,
    int? preferredQn,
    int? maxQualityCap,
    bool dash = true,
    bool? isLoggedInOverride,
    bool? isVipOverride,
    CancelToken? cancelToken,
  }) async {
    if (epId == null && cid == null) {
      throw const BiliException(
        kind: BiliErrorKind.badRequest,
        message: '请求番剧播放地址至少需要提供 epId 或 cid',
      );
    }
    final loggedIn = isLoggedInOverride ?? _isLoggedIn;
    final vip = loggedIn && (isVipOverride ?? _isVip);
    final cap = maxQualityCap ?? readConfiguredMaxQuality();
    final requestedQn = (preferredQn != null && preferredQn > 0)
        ? (cap > 0 && preferredQn > cap ? cap : preferredQn)
        : (cap > 0
            ? cap
            : (!loggedIn
                ? BiliQualityOption.qn480p
                : (vip
                    ? BiliQualityOption.qn4k
                    : BiliQualityOption.qn1080p)));
    final reqParams = resolvePlayUrlRequestParams(
      preferredQn: preferredQn,
      isLoggedIn: loggedIn,
      isVip: vip,
      maxQualityCap: cap,
      dash: dash,
    );

    final query = <String, Object?>{
      'ep_id': ?epId,
      'cid': ?cid,
      'avid': ?aid,
      'qn': reqParams.qn,
      'fnver': 0,
      'fnval': reqParams.fnval,
      'fourk': reqParams.fourk,
    };

    final rawResult = await _client.getJson(
      pgcPlayUrlEndpoint,
      queryParameters: query,
      dataField: 'result',
      requireBuvid3: true,
      cancelToken: cancelToken,
    );
    if (rawResult is! Map) {
      throw const BiliException(
        kind: BiliErrorKind.parseError,
        message: '番剧播放地址响应格式异常',
      );
    }

    final resultMap = rawResult.map((k, v) => MapEntry(k.toString(), v));
    final videoInfoRaw = resultMap['video_info'];
    final payload = videoInfoRaw is Map
        ? videoInfoRaw.map((k, v) => MapEntry(k.toString(), v))
        : resultMap;

    final parsed = BiliPlayUrlResult.fromJson(
      payload,
      headers: _client.buildPlaybackHeaders(),
      isLoggedIn: loggedIn,
      isVip: vip,
      requestedQuality: requestedQn,
    );

    final isPreview = resultMap['is_preview'] == 1 || payload['is_preview'] == 1;
    if (isPreview) {
      final previewNotice = loggedIn
          ? '当前番剧需要大会员权限，仅提供试看片段'
          : '当前番剧需要登录（或大会员）才能完整观看，未登录仅提供试看片段';
      final existingReason = parsed.degradeReason?.trim() ?? '';
      final mergedReason = existingReason.isEmpty ||
              existingReason.contains('试看')
          ? previewNotice
          : '$previewNotice（$existingReason）';
      return BiliPlayUrlResult(
        quality: parsed.quality,
        format: parsed.format,
        timelengthMs: parsed.timelengthMs,
        acceptQuality: parsed.acceptQuality,
        acceptDescription: parsed.acceptDescription,
        qualityOptions: parsed.qualityOptions,
        videoStreams: parsed.videoStreams,
        audioStreams: parsed.audioStreams,
        durlSegments: parsed.durlSegments,
        headers: parsed.headers,
        requestedQuality: parsed.requestedQuality,
        isGuestDegraded: true,
        degradeReason: mergedReason,
      );
    }
    return parsed;
  }

  /// 计算某次 playurl 请求对应的短期缓存键（统一按账号权限层级与有效 qn 归并）。
  BiliPlayUrlCacheKey resolvePlayUrlCacheKey({
    required bool isBangumi,
    String? bvid,
    int? aid,
    int? epId,
    int cid = 0,
    int? preferredQn,
    int? maxQualityCap,
    bool dash = true,
    bool? isLoggedInOverride,
    bool? isVipOverride,
  }) {
    final loggedIn = isLoggedInOverride ?? _isLoggedIn;
    final vip = loggedIn && (isVipOverride ?? _isVip);
    final reqParams = resolvePlayUrlRequestParams(
      preferredQn: preferredQn,
      isLoggedIn: loggedIn,
      isVip: vip,
      maxQualityCap: maxQualityCap,
      dash: dash,
    );
    return BiliPlayUrlCacheKey.resolve(
      isBangumi: isBangumi,
      bvid: bvid,
      aid: aid,
      epId: epId,
      cid: cid,
      qn: reqParams.qn,
      isLoggedIn: loggedIn,
      isVip: vip,
      userScope: _client.currentCredentials.dedeUserId,
      fnval: reqParams.fnval,
      dash: dash,
    );
  }

  /// 按视频摘要触发默认清晰度预取：
  /// - 摘要已带有效 `cid` 时直接预取 playurl；
  /// - 摘要缺失 `cid`（搜索/动态/用户空间等入口）时立即预取视频详情并在返回后链式预取 playurl，
  ///   让跳转动画与网络请求完全并行。
  Future<BiliPlayUrlResult?> prefetchVideoSummary(BiliVideoSummary video) async {
    final bvid = video.bvid.isNotEmpty ? video.bvid : null;
    final aid = video.aid > 0 ? video.aid : null;
    if (video.cid > 0) {
      return prefetchPlayUrl(bvid: bvid, aid: aid, cid: video.cid);
    }
    if (bvid == null && aid == null) {
      return null;
    }
    final detail = await prefetchVideoDetail(
      bvid: bvid,
      aid: aid,
      chainPlayUrl: true,
    );
    if (detail == null || detail.cid <= 0) {
      return null;
    }
    return prefetchPlayUrl(
      bvid: detail.bvid.isNotEmpty ? detail.bvid : bvid,
      aid: detail.aid > 0 ? detail.aid : aid,
      cid: detail.cid,
    );
  }

  /// 预取普通稿件默认清晰度 playurl（视频卡片点击时 / 详情页 onLoad 时调用）。
  ///
  /// - 命中有效缓存时直接返回，不重复发起网络请求；
  /// - 同键已有在途预取请求时自动合并去重（避免快速连点打出多条请求）；
  /// - 预取失败静默返回 null 且不污染缓存，由播放页后续按正常错误流处理。
  Future<BiliPlayUrlResult?> prefetchPlayUrl({
    String? bvid,
    int? aid,
    required int cid,
    int? preferredQn,
    int? maxQualityCap,
    bool dash = true,
    bool? isLoggedInOverride,
    bool? isVipOverride,
  }) async {
    final hasId = (bvid ?? '').trim().isNotEmpty || (aid ?? 0) > 0;
    if (!hasId || cid <= 0) {
      return null;
    }
    final key = resolvePlayUrlCacheKey(
      isBangumi: false,
      bvid: bvid,
      aid: aid,
      cid: cid,
      preferredQn: preferredQn,
      maxQualityCap: maxQualityCap,
      dash: dash,
      isLoggedInOverride: isLoggedInOverride,
      isVipOverride: isVipOverride,
    );
    final cached = _playUrlCache.get(key);
    if (cached != null) {
      return cached;
    }
    final existing = _inFlightPlayUrl[key];
    if (existing != null) {
      try {
        return await existing;
      } catch (_) {
        return null;
      }
    }
    final pending = _startAndCacheInFlight(
      key,
      (prefetchToken) => fetchPlayUrl(
        bvid: bvid,
        aid: aid,
        cid: cid,
        preferredQn: preferredQn,
        maxQualityCap: maxQualityCap,
        dash: dash,
        isLoggedInOverride: isLoggedInOverride,
        isVipOverride: isVipOverride,
        cancelToken: prefetchToken,
      ),
    );
    try {
      return await pending;
    } catch (_) {
      return null;
    }
  }

  /// 预取番剧（PGC）默认清晰度 playurl。
  Future<BiliPlayUrlResult?> prefetchBangumiPlayUrl({
    int? epId,
    int? cid,
    int? aid,
    int? preferredQn,
    int? maxQualityCap,
    bool dash = true,
    bool? isLoggedInOverride,
    bool? isVipOverride,
  }) async {
    if ((epId ?? 0) <= 0 && (cid ?? 0) <= 0) {
      return null;
    }
    final key = resolvePlayUrlCacheKey(
      isBangumi: true,
      epId: epId,
      cid: cid ?? 0,
      aid: aid,
      preferredQn: preferredQn,
      maxQualityCap: maxQualityCap,
      dash: dash,
      isLoggedInOverride: isLoggedInOverride,
      isVipOverride: isVipOverride,
    );
    final cached = _playUrlCache.get(key);
    if (cached != null) {
      return cached;
    }
    final existing = _inFlightPlayUrl[key];
    if (existing != null) {
      try {
        return await existing;
      } catch (_) {
        return null;
      }
    }
    final pending = _startAndCacheInFlight(
      key,
      (prefetchToken) => fetchBangumiPlayUrl(
        epId: epId,
        cid: cid,
        aid: aid,
        preferredQn: preferredQn,
        maxQualityCap: maxQualityCap,
        dash: dash,
        isLoggedInOverride: isLoggedInOverride,
        isVipOverride: isVipOverride,
        cancelToken: prefetchToken,
      ),
    );
    try {
      return await pending;
    } catch (_) {
      return null;
    }
  }

  /// 播放页优先读取短期缓存 / 在途预取的普通稿件 playurl；未命中或强制刷新时走网络并回填缓存。
  Future<BiliPlayUrlFetchResult> fetchPlayUrlCached({
    String? bvid,
    int? aid,
    required int cid,
    int? preferredQn,
    int? maxQualityCap,
    bool dash = true,
    bool? isLoggedInOverride,
    bool? isVipOverride,
    bool forceRefresh = false,
    CancelToken? cancelToken,
  }) async {
    final key = resolvePlayUrlCacheKey(
      isBangumi: false,
      bvid: bvid,
      aid: aid,
      cid: cid,
      preferredQn: preferredQn,
      maxQualityCap: maxQualityCap,
      dash: dash,
      isLoggedInOverride: isLoggedInOverride,
      isVipOverride: isVipOverride,
    );
    if (forceRefresh) {
      _cacheEpoch++;
      _playUrlCache.invalidate(key);
      _cancelAndRemoveInFlight(key, 'force_refresh');
    } else {
      final cached = _playUrlCache.get(key);
      if (cached != null) {
        return BiliPlayUrlFetchResult(
          result: cached,
          source: BiliPlayUrlCacheSource.memoryCache,
        );
      }
      final inFlight = _inFlightPlayUrl[key];
      if (inFlight != null) {
        // 播放页已主动接管在途预取：撤销后台短超时定时器，避免弱网下把用户正在等的请求中途掐断。
        _inFlightTimeoutTimers.remove(key)?.cancel();
        try {
          final result = await _awaitWithCancelToken(inFlight, cancelToken);
          return BiliPlayUrlFetchResult(
            result: result,
            source: BiliPlayUrlCacheSource.inFlightPrefetch,
          );
        } catch (e) {
          // 若调用方自己取消则直接透传；若是后台预取超时或瞬时失败，则无缝回落重新拉取一次。
          if (cancelToken?.isCancelled ?? false) {
            rethrow;
          }
        }
      }
    }

    final startEpoch = _cacheEpoch;
    final result = await fetchPlayUrl(
      bvid: bvid,
      aid: aid,
      cid: cid,
      preferredQn: preferredQn,
      maxQualityCap: maxQualityCap,
      dash: dash,
      isLoggedInOverride: isLoggedInOverride,
      isVipOverride: isVipOverride,
      cancelToken: cancelToken,
    );
    if (_cacheEpoch == startEpoch) {
      _playUrlCache.put(key, result);
    }
    return BiliPlayUrlFetchResult(
      result: result,
      source: BiliPlayUrlCacheSource.network,
    );
  }

  /// 播放页优先读取短期缓存 / 在途预取的番剧（PGC）playurl；未命中或强制刷新时走网络并回填缓存。
  Future<BiliPlayUrlFetchResult> fetchBangumiPlayUrlCached({
    int? epId,
    int? cid,
    int? aid,
    int? preferredQn,
    int? maxQualityCap,
    bool dash = true,
    bool? isLoggedInOverride,
    bool? isVipOverride,
    bool forceRefresh = false,
    CancelToken? cancelToken,
  }) async {
    final key = resolvePlayUrlCacheKey(
      isBangumi: true,
      epId: epId,
      cid: cid ?? 0,
      aid: aid,
      preferredQn: preferredQn,
      maxQualityCap: maxQualityCap,
      dash: dash,
      isLoggedInOverride: isLoggedInOverride,
      isVipOverride: isVipOverride,
    );
    if (forceRefresh) {
      _cacheEpoch++;
      _playUrlCache.invalidate(key);
      _cancelAndRemoveInFlight(key, 'force_refresh');
    } else {
      final cached = _playUrlCache.get(key);
      if (cached != null) {
        return BiliPlayUrlFetchResult(
          result: cached,
          source: BiliPlayUrlCacheSource.memoryCache,
        );
      }
      final inFlight = _inFlightPlayUrl[key];
      if (inFlight != null) {
        // 播放页已主动接管在途预取：撤销后台短超时定时器，避免弱网下把用户正在等的请求中途掐断。
        _inFlightTimeoutTimers.remove(key)?.cancel();
        try {
          final result = await _awaitWithCancelToken(inFlight, cancelToken);
          return BiliPlayUrlFetchResult(
            result: result,
            source: BiliPlayUrlCacheSource.inFlightPrefetch,
          );
        } catch (e) {
          // 若调用方自己取消则直接透传；若是后台预取超时或瞬时失败，则无缝回落重新拉取一次。
          if (cancelToken?.isCancelled ?? false) {
            rethrow;
          }
        }
      }
    }

    final startEpoch = _cacheEpoch;
    final result = await fetchBangumiPlayUrl(
      epId: epId,
      cid: cid,
      aid: aid,
      preferredQn: preferredQn,
      maxQualityCap: maxQualityCap,
      dash: dash,
      isLoggedInOverride: isLoggedInOverride,
      isVipOverride: isVipOverride,
      cancelToken: cancelToken,
    );
    if (_cacheEpoch == startEpoch) {
      _playUrlCache.put(key, result);
    }
    return BiliPlayUrlFetchResult(
      result: result,
      source: BiliPlayUrlCacheSource.network,
    );
  }

  /// 失效指定稿件或番剧的 playurl 缓存（遭遇 403/链接失效时调用）。
  void invalidatePlayUrlCache({
    required bool isBangumi,
    String? bvid,
    int? aid,
    int? epId,
    int cid = 0,
    int? qn,
  }) {
    final trimmedBvid = (bvid ?? '').trim();
    final String contentId;
    if (isBangumi) {
      contentId = (epId != null && epId > 0) ? 'ep:$epId' : 'cid:$cid';
    } else if (trimmedBvid.isNotEmpty) {
      contentId = 'bv:$trimmedBvid';
    } else {
      contentId = 'av:${aid ?? 0}';
    }
    bool matches(BiliPlayUrlCacheKey key) {
      if (key.isBangumi != isBangumi || key.contentId != contentId) {
        return false;
      }
      if (!isBangumi && cid > 0 && key.cid != cid) {
        return false;
      }
      if (qn != null && qn > 0 && key.qn != qn) {
        return false;
      }
      return true;
    }

    _cacheEpoch++;
    _playUrlCache.invalidateWhere(matches);
    final keysToCancel = _inFlightPlayUrl.keys.where(matches).toList();
    for (final key in keysToCancel) {
      _cancelAndRemoveInFlight(key, 'invalidated');
    }
  }

  /// 清空全部 playurl 预取缓存与在途映射（例如账号登录态变化后调用）。
  void clearPlayUrlCache() {
    _cacheEpoch++;
    _playUrlCache.clear();
    final keysToCancel = _inFlightPlayUrl.keys.toList();
    for (final key in keysToCancel) {
      _cancelAndRemoveInFlight(key, 'cache_cleared');
    }
  }

  void _cancelAndRemoveInFlight(BiliPlayUrlCacheKey key, String reason) {
    _inFlightTimeoutTimers.remove(key)?.cancel();
    _inFlightPlayUrl.remove(key);
    final token = _inFlightCancelTokens.remove(key);
    if (token != null && !token.isCancelled) {
      token.cancel(reason);
    }
  }

  Future<BiliPlayUrlResult> _startAndCacheInFlight(
    BiliPlayUrlCacheKey key,
    Future<BiliPlayUrlResult> Function(CancelToken prefetchToken) loader,
  ) {
    final startEpoch = _cacheEpoch;
    final prefetchToken = CancelToken();
    Timer? timeoutTimer;
    if (prefetchTimeout > Duration.zero) {
      timeoutTimer = Timer(prefetchTimeout, () {
        if (!prefetchToken.isCancelled) {
          prefetchToken.cancel('prefetch_timeout');
        }
      });
    }
    late final Future<BiliPlayUrlResult> pending;
    pending = loader(prefetchToken).then((result) {
      // 仅当本次在途预取未被失效/覆盖时才回填缓存，防止旧请求回写过期数据。
      if (_cacheEpoch == startEpoch &&
          identical(_inFlightPlayUrl[key], pending)) {
        _playUrlCache.put(key, result);
      }
      return result;
    });
    _inFlightPlayUrl[key] = pending;
    _inFlightCancelTokens[key] = prefetchToken;
    if (timeoutTimer != null) {
      _inFlightTimeoutTimers[key] = timeoutTimer;
    }
    // 确保无论成功、失败或超时都清理定时器与在途槽位，不残留失败态也不阻断下次重试。
    unawaited(
      pending
          .then<void>((_) {}, onError: (Object _, StackTrace _) {})
          .whenComplete(() {
            timeoutTimer?.cancel();
            if (identical(_inFlightTimeoutTimers[key], timeoutTimer)) {
              _inFlightTimeoutTimers.remove(key);
            }
            if (identical(_inFlightPlayUrl[key], pending)) {
              _inFlightPlayUrl.remove(key);
            }
            if (identical(_inFlightCancelTokens[key], prefetchToken)) {
              _inFlightCancelTokens.remove(key);
            }
          }),
    );
    return pending;
  }

  Future<T> _awaitWithCancelToken<T>(
    Future<T> future,
    CancelToken? cancelToken,
  ) {
    if (cancelToken == null) {
      return future;
    }
    if (cancelToken.isCancelled) {
      return Future<T>.error(
        cancelToken.cancelError ??
            DioException.requestCancelled(
              requestOptions: RequestOptions(path: ''),
              reason: 'cancelled',
            ),
      );
    }
    final completer = Completer<T>();
    future.then(
      (value) {
        if (!completer.isCompleted) {
          completer.complete(value);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
    );
    unawaited(
      cancelToken.whenCancel.then((error) {
        if (!completer.isCompleted) {
          completer.completeError(error);
        }
      }),
    );
    return completer.future;
  }

  /// 获取番剧（PGC）剧集详情与分集列表（`/pgc/view/web/season`）。
  Future<BiliBangumiSeasonDetail> fetchBangumiSeasonDetail({
    required int seasonId,
    CancelToken? cancelToken,
  }) async {
    if (seasonId <= 0) {
      throw const BiliException(
        kind: BiliErrorKind.badRequest,
        message: '番剧 seasonId 无效',
      );
    }
    final data = await _client.getJson(
      pgcSeasonEndpoint,
      queryParameters: <String, Object?>{'season_id': seasonId},
      dataField: 'result',
      requireBuvid3: true,
      cancelToken: cancelToken,
    );
    if (data is! Map) {
      throw const BiliException(
        kind: BiliErrorKind.parseError,
        message: '番剧剧集响应格式异常',
      );
    }
    return BiliBangumiSeasonDetail.fromSeasonJson(
      data.map((k, v) => MapEntry(k.toString(), v)),
    );
  }

  Map<String, Object?> _buildVideoIdParams({
    String? bvid,
    int? aid,
    bool useAvidKey = false,
  }) {
    final trimmedBvid = (bvid ?? '').trim();
    if (trimmedBvid.isNotEmpty) {
      return <String, Object?>{'bvid': trimmedBvid};
    }
    if (aid != null && aid > 0) {
      return <String, Object?>{useAvidKey ? 'avid' : 'aid': aid};
    }
    throw const BiliException(
      kind: BiliErrorKind.badRequest,
      message: '请提供有效的 bvid 或 aid',
    );
  }
}
