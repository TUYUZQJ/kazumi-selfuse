// B 站视频详情、相关推荐与 playurl（DASH 音视频分离 / DURL）解析服务。
//
// 接口与 fnval=4048 参数规范参考 SocialSisterYi/bilibili-API-collect 及 PiliPala / BiliSail（GPL-3.0）。

import 'package:dio/dio.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/storage/storage.dart';

class BiliVideoService {
  BiliVideoService(
    this._client, {
    BiliAuthService? authService,
  }) : _authService = authService;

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
