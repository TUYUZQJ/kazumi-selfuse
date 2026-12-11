// B 站 DASH 音视频分离播放封装、清晰度权限过滤与播放诊断模块。
//
// DASH 外挂音轨方案参考：
// - mpv 手册 `change-list`（https://mpv.io/manual/master/#command-interface-change-list）
// - guozhigq/pilipala（Copyright (c) guozhigq, GPL-3.0）
// - CKopoer/BiliSail（Copyright (c) CKopoer, GPL-3.0）
// - SocialSisterYi/bilibili-API-collect（Web playurl / DASH 规范）

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/network/proxy_utils.dart';
import 'package:kazumi/services/network/system_proxy_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/async_serial_queue.dart';
import 'package:kazumi/utils/audio_boost.dart';
import 'package:kazumi/utils/media.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

// ============================================================================
// 播放启动耗时打点（tapStart → routeReady → playUrlReady → playerOpenStart → firstFrame）
// ============================================================================

/// B 站播放启动阶段打点器（基于单调 [Stopwatch] 量化各阶段耗时与预取/预热命中率）。
class BiliPlaybackStartupTrace {
  BiliPlaybackStartupTrace({
    required this.videoKey,
    Stopwatch? stopwatch,
  }) : _stopwatch = stopwatch ?? (Stopwatch()..start());

  final String videoKey;
  final Stopwatch _stopwatch;

  /// 卡片点击时刻（固定为单调计时起点 `0ms`）。
  final int tapStartMs = 0;

  /// 详情页/播放页首帧渲染完成时刻（`tapStart → routeReady`）。
  int? routeReadyMs;

  int? pageInitMs;
  int? warmUpStartedMs;
  int? playUrlReadyMs;

  /// 开始调用 `backend.openMedia()` 的时刻（`playUrlReady → playerOpenStart`）。
  int? playerOpenStartMs;

  int? openDoneMs;
  int? firstFrameMs;

  bool playUrlCacheHit = false;
  bool playUrlInFlightJoined = false;
  bool detailPrefetchHit = false;
  bool playerWarmedUp = false;
  int? selectedAudioId;
  String selectedAudioCodecs = '';
  int selectedAudioBandwidth = 0;

  /// 全屏切换零重载自检计数器。
  int playUrlRequestCount = 0;
  int openMediaCount = 0;
  int fullscreenToggleCount = 0;

  int get elapsedMs => _stopwatch.elapsedMilliseconds;

  /// 段 1：`tapStart → routeReady`（路由跳转与首帧构建耗时）。
  int? get tapToRouteReadyMs => routeReadyMs;

  /// 段 2：`routeReady → playUrlReady`（页面首帧后等待 playurl 的耗时；预取提前完成时可为 `<= 0`）。
  int? get routeReadyToPlayUrlReadyMs {
    final route = routeReadyMs;
    final playUrl = playUrlReadyMs;
    if (route == null || playUrl == null) return null;
    return playUrl - route;
  }

  /// 段 3：`playUrlReady → playerOpenStart`（解析源与进入 `openMedia` 之前的调度耗时）。
  int? get playUrlReadyToPlayerOpenStartMs {
    final playUrl = playUrlReadyMs;
    final openStart = playerOpenStartMs;
    if (playUrl == null || openStart == null) return null;
    return openStart - playUrl;
  }

  /// 段 4：`playerOpenStart → firstFrame`（`Player.open()`、音轨挂载与首帧出画耗时）。
  int? get playerOpenStartToFirstFrameMs {
    final openStart = playerOpenStartMs;
    final first = firstFrameMs;
    if (openStart == null || first == null) return null;
    return first - openStart;
  }

  void markRouteReady() {
    routeReadyMs ??= _stopwatch.elapsedMilliseconds;
  }

  void markPageInit() {
    pageInitMs ??= _stopwatch.elapsedMilliseconds;
  }

  void markWarmUpStarted() {
    warmUpStartedMs ??= _stopwatch.elapsedMilliseconds;
    playerWarmedUp = true;
  }

  void markPlayUrlReady({
    required bool cacheHit,
    required bool inFlightJoined,
  }) {
    playUrlReadyMs ??= _stopwatch.elapsedMilliseconds;
    playUrlCacheHit = cacheHit;
    playUrlInFlightJoined = inFlightJoined;
  }

  void markPlayerOpenStart() {
    playerOpenStartMs ??= _stopwatch.elapsedMilliseconds;
  }

  void recordPlayUrlRequest() {
    playUrlRequestCount++;
  }

  void recordOpenMedia() {
    openMediaCount++;
  }

  void recordFullscreenToggle() {
    fullscreenToggleCount++;
  }

  void recordSelectedAudio({
    int? audioId,
    String codecs = '',
    int bandwidth = 0,
  }) {
    selectedAudioId = audioId;
    selectedAudioCodecs = codecs;
    selectedAudioBandwidth = bandwidth;
  }

  void markOpenDone() {
    openDoneMs ??= _stopwatch.elapsedMilliseconds;
  }

  /// 记录首帧到达耗时；仅首次生效，返回是否由本次触发完成记录。
  bool markFirstFrame() {
    if (firstFrameMs != null) {
      return false;
    }
    firstFrameMs = _stopwatch.elapsedMilliseconds;
    if (_stopwatch.isRunning) {
      _stopwatch.stop();
    }
    return true;
  }

  /// 输出四段拆分耗时，仅用于在 debug 模式下定位真实启动瓶颈。
  String formatStageBreakdown() {
    return 'BiliPlayer[startup-stages]: key=$videoKey '
        'tap->route=${tapToRouteReadyMs ?? -1}ms '
        'route->playUrl=${routeReadyToPlayUrlReadyMs ?? -1}ms '
        'playUrl->openStart=${playUrlReadyToPlayerOpenStartMs ?? -1}ms '
        'openStart->firstFrame=${playerOpenStartToFirstFrameMs ?? -1}ms '
        'total=${firstFrameMs ?? -1}ms '
        'cacheHit=$playUrlCacheHit inFlightJoined=$playUrlInFlightJoined '
        'detailPrefetchHit=$detailPrefetchHit warmedUp=$playerWarmedUp';
  }

  /// 仅在 debug 模式下输出各段耗时日志（绝不包含 Cookie 或敏感字段）。
  void logDebugStagesIfEnabled() {
    if (!kDebugMode) return;
    KazumiLogger().d(formatStageBreakdown());
  }

  String formatLogLine() {
    final codecLabel =
        selectedAudioCodecs.isEmpty ? 'unknown' : selectedAudioCodecs;
    return 'BiliPlayer[startup]: key=$videoKey '
        'cacheHit=$playUrlCacheHit inFlightJoined=$playUrlInFlightJoined '
        'warmedUp=$playerWarmedUp '
        'routeReady=${routeReadyMs ?? -1}ms '
        'pageInit=${pageInitMs ?? -1}ms '
        'playUrlReady=${playUrlReadyMs ?? -1}ms '
        'playerOpenStart=${playerOpenStartMs ?? -1}ms '
        'openDone=${openDoneMs ?? -1}ms '
        'firstFrame=${firstFrameMs ?? -1}ms '
        'audioId=${selectedAudioId ?? -1} '
        'audioCodecs=$codecLabel '
        'audioBw=$selectedAudioBandwidth';
  }
}

// ============================================================================
// 播放失败可诊断错误分类
// ============================================================================

/// B 站播放链路可诊断错误类型。
enum BiliPlaybackErrorKind {
  /// HTTP 403（防盗链 Referer/UA 校验失败或 CDN 鉴权链接过期）。
  http403,

  /// HTTP 404（分片/稿件不存在或地址已失效）。
  http404,

  /// 需要登录 B 站账号（如 -101 / 401）。
  loginRequired,

  /// 需要 B 站大会员或受地区/会员专享限制（如 -10403）。
  vipRequired,

  /// 当前流线路不可用（无可用 DASH/DURL 流、节点拉流失败）。
  streamUnavailable,

  /// 网络连接或超时错误。
  network,

  /// 其他未知错误（消息严格脱敏，绝不含 Cookie）。
  unknown,
}

/// 面向 UI 展示与测试断言的播放失败诊断结果。
class BiliPlaybackDiagnostic {
  const BiliPlaybackDiagnostic({
    required this.kind,
    required this.title,
    required this.message,
    this.statusCode,
    this.biliCode,
    this.canRetry = true,
    this.suggestLogin = false,
    this.suggestSwitchLine = false,
  });

  final BiliPlaybackErrorKind kind;
  final String title;
  final String message;
  final int? statusCode;
  final int? biliCode;
  final bool canRetry;
  final bool suggestLogin;
  final bool suggestSwitchLine;

  /// 将 B 站业务异常、Dio 异常或 libmpv 错误文本归类为可诊断提示。
  ///
  /// 所有透出文案均经过 [redactBiliSecrets] 脱敏，严禁泄露 Cookie/Token。
  static BiliPlaybackDiagnostic classify(
    Object error, {
    int? statusCode,
    int? biliCode,
    bool isLoggedIn = false,
    bool isVip = false,
    Iterable<String> extraSecrets = const <String>[],
  }) {
    int? resolvedStatus = statusCode;
    int? resolvedCode = biliCode;
    BiliErrorKind? biliKind;
    String rawText = '';

    if (error is BiliPlaybackDiagnostic) {
      return error;
    } else if (error is BiliException) {
      biliKind = error.kind;
      resolvedStatus ??= error.statusCode;
      resolvedCode ??= error.code;
      rawText = error.message;
    } else if (error is DioException) {
      resolvedStatus ??= error.response?.statusCode;
      rawText = error.message ?? error.error?.toString() ?? error.toString();
    } else {
      rawText = error.toString();
    }

    final safeText = redactBiliSecrets(rawText, extraSecrets);
    final lower = safeText.toLowerCase();

    // 1. 优先识别业务码与权限要求：需要大会员 / 需要登录。
    if (resolvedCode == -10403 ||
        lower.contains('大会员') ||
        lower.contains('vip only') ||
        lower.contains('地区限制')) {
      return BiliPlaybackDiagnostic(
        kind: BiliPlaybackErrorKind.vipRequired,
        title: '需要 B 站大会员',
        message: isLoggedIn
            ? '当前内容或清晰度需要 B 站大会员（或受地区版权限制），可尝试切换较低清晰度。'
            : '当前内容需要登录大会员账号，请扫码登录后重试。',
        statusCode: resolvedStatus,
        biliCode: resolvedCode,
        suggestLogin: !isLoggedIn,
      );
    }

    if (resolvedCode == -101 ||
        resolvedStatus == 401 ||
        biliKind == BiliErrorKind.unauthorized ||
        lower.contains('未登录') ||
        lower.contains('登录已过期') ||
        lower.contains('login required')) {
      return BiliPlaybackDiagnostic(
        kind: BiliPlaybackErrorKind.loginRequired,
        title: '需要登录 B 站账号',
        message: '当前内容或清晰度需要登录 B 站账号，请扫码登录后重试。',
        statusCode: resolvedStatus,
        biliCode: resolvedCode,
        suggestLogin: true,
      );
    }

    // 2. HTTP 403 / 404（包含 mpv/ffmpeg 流报错文本中的状态码）。
    if (resolvedStatus == 403 ||
        biliKind == BiliErrorKind.forbidden ||
        lower.contains('http error 403') ||
        lower.contains('403 forbidden') ||
        RegExp(r'\b403\b').hasMatch(lower)) {
      if (lower.contains('大会员') || (isLoggedIn && !isVip && resolvedCode == -403)) {
        return BiliPlaybackDiagnostic(
          kind: BiliPlaybackErrorKind.vipRequired,
          title: '权限不足（需要大会员）',
          message: '当前内容需要更高账号权限或大会员，可尝试降低清晰度。',
          statusCode: resolvedStatus ?? 403,
          biliCode: resolvedCode,
        );
      }
      return BiliPlaybackDiagnostic(
        kind: BiliPlaybackErrorKind.http403,
        title: '播放流被拒绝（403）',
        message: 'B 站 CDN 拒绝了播放请求（403），可能是防盗链校验或链接已过期，请刷新地址或切换备用线路。',
        statusCode: resolvedStatus ?? 403,
        biliCode: resolvedCode,
        suggestSwitchLine: true,
      );
    }

    if (resolvedStatus == 404 ||
        biliKind == BiliErrorKind.notFound ||
        resolvedCode == -404 ||
        resolvedCode == 62002 ||
        resolvedCode == 62004 ||
        lower.contains('http error 404') ||
        lower.contains('404 not found') ||
        RegExp(r'\b404\b').hasMatch(lower)) {
      return BiliPlaybackDiagnostic(
        kind: BiliPlaybackErrorKind.http404,
        title: '视频资源不存在（404）',
        message: '稿件不存在、已下架或播放分片已失效（404），请刷新后重试。',
        statusCode: resolvedStatus ?? 404,
        biliCode: resolvedCode,
      );
    }

    // 3. 线路不可用 / 无可用流 / mpv 打开失败。
    if (lower.contains('no playable') ||
        lower.contains('线路不可用') ||
        lower.contains('无可用') ||
        lower.contains('failed to open') ||
        lower.contains('could not open') ||
        lower.contains('unrecognized file format') ||
        lower.contains('demux') ||
        lower.contains('end of file')) {
      return BiliPlaybackDiagnostic(
        kind: BiliPlaybackErrorKind.streamUnavailable,
        title: '当前播放线路不可用',
        message: '该 CDN 节点或流格式暂时不可用，请尝试切换备用线路或降低清晰度。',
        statusCode: resolvedStatus,
        biliCode: resolvedCode,
        suggestSwitchLine: true,
      );
    }

    // 4. 风控与网络错误。
    if (biliKind == BiliErrorKind.riskControl ||
        resolvedCode == -352 ||
        resolvedCode == -412 ||
        resolvedStatus == 412) {
      return BiliPlaybackDiagnostic(
        kind: BiliPlaybackErrorKind.http403,
        title: '触发 B 站风控校验',
        message: '请求频率受限或需要登录态校验，请稍后重试或扫码登录。',
        statusCode: resolvedStatus,
        biliCode: resolvedCode,
        suggestLogin: !isLoggedIn,
      );
    }

    final isTimeout = (error is DioException &&
            (error.type == DioExceptionType.connectionTimeout ||
                error.type == DioExceptionType.receiveTimeout ||
                error.type == DioExceptionType.sendTimeout)) ||
        lower.contains('timeout') ||
        lower.contains('timed out') ||
        lower.contains('超时');
    if (isTimeout) {
      return BiliPlaybackDiagnostic(
        kind: BiliPlaybackErrorKind.network,
        title: '网络连接超时',
        message: '连接 B 站服务器或拉流超时，请检查当前网络及代理设置后重试。',
        statusCode: resolvedStatus,
        biliCode: resolvedCode,
      );
    }

    if (biliKind == BiliErrorKind.network ||
        lower.contains('socket') ||
        lower.contains('connection') ||
        lower.contains('network') ||
        lower.contains('host lookup') ||
        lower.contains('dns')) {
      return BiliPlaybackDiagnostic(
        kind: BiliPlaybackErrorKind.network,
        title: '网络连接异常',
        message: '无法连接 B 站服务器，请检查网络及代理配置后重试。',
        statusCode: resolvedStatus,
        biliCode: resolvedCode,
      );
    }

    return BiliPlaybackDiagnostic(
      kind: BiliPlaybackErrorKind.unknown,
      title: '播放失败',
      message: safeText.isNotEmpty ? safeText : '播放过程中发生未知异常，请刷新重试。',
      statusCode: resolvedStatus,
      biliCode: resolvedCode,
      suggestSwitchLine: true,
    );
  }
}

// ============================================================================
// 清晰度权限过滤与标注
// ============================================================================

/// 清晰度选择器单行展示状态。
class BiliQualityChoiceState {
  const BiliQualityChoiceState({
    required this.option,
    required this.available,
    this.requirementLabel,
    this.unavailableReason,
  });

  final BiliQualityOption option;
  final bool available;
  final String? requirementLabel;
  final String? unavailableReason;
}

/// 按登录态与大会员身份过滤/标注清晰度档位。
abstract final class BiliQualityFilter {
  /// 返回去重并按 `qn` 降序排列的清晰度列表，每项带有可用性与不可用原因。
  ///
  /// 若传入正数 [maxQualitySetting]，超出设置上限的档位也会标记为不可用并给出明确原因。
  static List<BiliQualityChoiceState> annotateOptions(
    List<BiliQualityOption> options, {
    required bool isLoggedIn,
    required bool isVip,
    int? maxQualitySetting,
  }) {
    final byQn = <int, BiliQualityOption>{};
    for (final option in options) {
      byQn.putIfAbsent(option.qn, () => option);
    }
    final cap = (maxQualitySetting != null && maxQualitySetting > 0)
        ? maxQualitySetting
        : null;
    final capLabel = cap == null ? null : BiliQualityOption.forQn(cap).description;
    final sorted = byQn.values.toList()..sort((a, b) => b.qn.compareTo(a.qn));
    return sorted
        .map((option) {
          final accountAvailable = option.isAvailableFor(
            isLoggedIn: isLoggedIn,
            isVip: isVip,
          );
          final blockedByCap = accountAvailable && cap != null && option.qn > cap;
          return BiliQualityChoiceState(
            option: option,
            available: accountAvailable && !blockedByCap,
            requirementLabel:
                blockedByCap ? '受上限限制' : option.requirementLabel,
            unavailableReason: blockedByCap
                ? '受设置中清晰度上限（$capLabel）限制，可在设置 → B 站调整'
                : option.unavailableReason(
                    isLoggedIn: isLoggedIn,
                    isVip: isVip,
                  ),
          );
        })
        .toList(growable: false);
  }

  /// 当前账号允许的最高清晰度上限（`null` 表示无账号上限，由视频源决定）。
  static int? accountMaxQn({
    required bool isLoggedIn,
    required bool isVip,
  }) {
    if (!isLoggedIn) {
      return BiliQualityOption.guestMaxQn;
    }
    if (!isVip) {
      return BiliQualityOption.loggedInMaxQn;
    }
    return null;
  }

  /// 在给定档位列表中选出当前账号可用且不超过 [maxQualitySetting] 的最高档 `qn`。
  static int? resolveHighestAvailableQn(
    List<BiliQualityOption> options, {
    required bool isLoggedIn,
    required bool isVip,
    int? maxQualitySetting,
  }) {
    final annotated = annotateOptions(
      options,
      isLoggedIn: isLoggedIn,
      isVip: isVip,
    );
    final available = annotated.where((item) => item.available).toList();
    if (available.isEmpty) {
      return null;
    }
    final cap = (maxQualitySetting != null && maxQualitySetting > 0)
        ? maxQualitySetting
        : null;
    if (cap != null) {
      final underCap = available.where((item) => item.option.qn <= cap).toList();
      if (underCap.isNotEmpty) {
        return underCap.first.option.qn;
      }
      // 当全部可用档位均高于设定上限时，回退至最低可用档位（而非最高档位）。
      return available.last.option.qn;
    }
    return available.first.option.qn;
  }
}

// ============================================================================
// DASH 音视频流解析、封装与 libmpv 命令计划
// ============================================================================

/// 经过清晰度权限裁剪与线路选择后的最终播放源。
class BiliResolvedPlaybackSource {
  const BiliResolvedPlaybackSource({
    required this.isDash,
    required this.videoUrl,
    required this.videoCandidates,
    required this.videoCandidateIndex,
    required this.headers,
    required this.effectiveQn,
    required this.effectiveQualityLabel,
    this.audioUrl,
    this.audioCandidates = const <String>[],
    this.audioCandidateIndex = 0,
    this.audioId,
    this.audioCodecs = '',
    this.audioBandwidth = 0,
    this.videoCodecid = 0,
    this.degradeReason,
    this.requestedQn,
  });

  final bool isDash;
  final String videoUrl;
  final List<String> videoCandidates;
  final int videoCandidateIndex;
  final String? audioUrl;
  final List<String> audioCandidates;
  final int audioCandidateIndex;

  /// 实际选中的 DASH 音轨信息（用于调试日志与自检输出）。
  final int? audioId;
  final String audioCodecs;
  final int audioBandwidth;

  final Map<String, String> headers;
  final int effectiveQn;
  final String effectiveQualityLabel;
  final int videoCodecid;
  final String? degradeReason;
  final int? requestedQn;

  /// 实际选中音轨的调试摘要（id / codec / bandwidth）。
  String get audioDebugSummary {
    final codecText = audioCodecs.isEmpty ? 'unknown' : audioCodecs;
    return 'audioId=${audioId ?? -1} codecs=$codecText bandwidth=$audioBandwidth';
  }

  bool get hasNextBackupLine =>
      videoCandidateIndex + 1 < videoCandidates.length ||
      audioCandidateIndex + 1 < audioCandidates.length;

  /// 切换到下一条备用 CDN 节点（优先轮换视频流节点，再轮换音频流节点）。
  BiliResolvedPlaybackSource? nextBackupLine() {
    if (videoCandidateIndex + 1 < videoCandidates.length) {
      final nextIndex = videoCandidateIndex + 1;
      return BiliResolvedPlaybackSource(
        isDash: isDash,
        videoUrl: videoCandidates[nextIndex],
        videoCandidates: videoCandidates,
        videoCandidateIndex: nextIndex,
        audioUrl: audioUrl,
        audioCandidates: audioCandidates,
        audioCandidateIndex: audioCandidateIndex,
        audioId: audioId,
        audioCodecs: audioCodecs,
        audioBandwidth: audioBandwidth,
        headers: headers,
        effectiveQn: effectiveQn,
        effectiveQualityLabel: effectiveQualityLabel,
        videoCodecid: videoCodecid,
        degradeReason: degradeReason,
        requestedQn: requestedQn,
      );
    }
    if (audioCandidateIndex + 1 < audioCandidates.length) {
      final nextAudioIndex = audioCandidateIndex + 1;
      return BiliResolvedPlaybackSource(
        isDash: isDash,
        videoUrl: videoUrl,
        videoCandidates: videoCandidates,
        videoCandidateIndex: videoCandidateIndex,
        audioUrl: audioCandidates[nextAudioIndex],
        audioCandidates: audioCandidates,
        audioCandidateIndex: nextAudioIndex,
        audioId: audioId,
        audioCodecs: audioCodecs,
        audioBandwidth: audioBandwidth,
        headers: headers,
        effectiveQn: effectiveQn,
        effectiveQualityLabel: effectiveQualityLabel,
        videoCodecid: videoCodecid,
        degradeReason: degradeReason,
        requestedQn: requestedQn,
      );
    }
    return null;
  }

  /// 生成供 [BiliMediaPlayerBackend.openMedia] 使用的请求对象。
  BiliPlaybackOpenRequest toOpenRequest({
    Duration start = Duration.zero,
    bool autoPlay = true,
  }) {
    return BiliPlaybackOpenRequest(
      videoUrl: videoUrl,
      audioUrl: isDash ? audioUrl : null,
      audioId: isDash ? audioId : null,
      audioCodecs: isDash ? audioCodecs : '',
      audioBandwidth: isDash ? audioBandwidth : 0,
      headers: headers,
      start: start,
      autoPlay: autoPlay,
      isLive: false,
    );
  }
}

/// 将 [BiliPlayUrlResult] 解析为可喂给 `media_kit` 的最终音视频源与请求头。
abstract final class BiliPlaybackResolver {
  /// 保证 CDN 播放请求头始终携带 `Referer` 与 `User-Agent`，且严格剔除 `Cookie`。
  static Map<String, String> sanitizePlaybackHeaders(
    Map<String, String> rawHeaders, {
    String defaultReferer = BiliClient.defaultReferer,
  }) {
    final result = <String, String>{};
    for (final entry in rawHeaders.entries) {
      final lowerKey = entry.key.trim().toLowerCase();
      // CDN 音视频流不需要也不允许携带敏感账号 Cookie。
      if (lowerKey == 'cookie' || lowerKey == 'set-cookie') {
        continue;
      }
      if (entry.value.trim().isNotEmpty) {
        result[entry.key] = entry.value.trim();
      }
    }
    final hasReferer = result.keys.any((k) => k.toLowerCase() == 'referer');
    if (!hasReferer) {
      result['Referer'] = defaultReferer;
    }
    final hasUserAgent = result.keys.any((k) => k.toLowerCase() == 'user-agent');
    if (!hasUserAgent) {
      result['User-Agent'] = BiliClient.defaultUserAgent;
    }
    return Map<String, String>.unmodifiable(result);
  }

  /// 解析 DASH（优先）或 DURL（降级）播放源，并按账号权限计算目标清晰度与降级提示。
  static BiliResolvedPlaybackSource resolve(
    BiliPlayUrlResult playUrl, {
    required bool isLoggedIn,
    required bool isVip,
    int? preferredQn,
    int? maxQualitySetting,
    List<int> codecPriority = const <int>[7, 12, 13],
  }) {
    final headers = sanitizePlaybackHeaders(playUrl.headers);
    final accountCap = BiliQualityFilter.accountMaxQn(
      isLoggedIn: isLoggedIn,
      isVip: isVip,
    );

    // 计算用户期望档位、设置清晰度上限与账号允许上限。
    final settingCap = (maxQualitySetting != null && maxQualitySetting > 0)
        ? maxQualitySetting
        : null;
    int? desiredQn = preferredQn;
    if (desiredQn == null || desiredQn <= 0) {
      desiredQn = settingCap ??
          BiliQualityFilter.resolveHighestAvailableQn(
            playUrl.qualityOptions,
            isLoggedIn: isLoggedIn,
            isVip: isVip,
          );
    }
    if (settingCap != null && desiredQn != null && desiredQn > settingCap) {
      desiredQn = settingCap;
    }

    int? effectiveTargetQn = desiredQn;
    String? degradeReason = playUrl.degradeReason;

    if (accountCap != null &&
        effectiveTargetQn != null &&
        effectiveTargetQn > accountCap) {
      degradeReason ??= BiliQualityOption.forQn(effectiveTargetQn)
              .unavailableReason(isLoggedIn: isLoggedIn, isVip: isVip) ??
          (isLoggedIn
              ? '当前账号最高支持 1080P，已自动降级到可用最高清晰度'
              : '未登录最高仅支持 480P，登录 B 站账号后可解锁 1080P');
      effectiveTargetQn = accountCap;
    }

    // 若账号未登录且视频存在更高清晰度，但尚未生成提示，则补充明确降级说明。
    if (!isLoggedIn &&
        degradeReason == null &&
        playUrl.acceptQuality.any((qn) => qn > BiliQualityOption.guestMaxQn)) {
      degradeReason = '未登录最高仅支持 480P，登录 B 站账号后可解锁 1080P';
    }

    // 1. 优先选择 DASH 音视频分离流（音轨默认按 30280 > 30232 > 30216 挑选标准 AAC）。
    if (playUrl.isDash) {
      final dashSource = playUrl.selectDashMedia(
        preferredQn: effectiveTargetQn,
        codecPriority: codecPriority,
      );
      if (dashSource != null && dashSource.videoUrl.isNotEmpty) {
        final videoCandidates = dashSource.video.preferredUrls;
        final audioCandidates =
            dashSource.audio?.preferredUrls ?? const <String>[];
        final actualQn = dashSource.video.id > 0
            ? dashSource.video.id
            : playUrl.quality;
        final option = _findOption(playUrl.qualityOptions, actualQn);
        return BiliResolvedPlaybackSource(
          isDash: true,
          videoUrl: videoCandidates.first,
          videoCandidates: videoCandidates,
          videoCandidateIndex: 0,
          audioUrl: audioCandidates.isNotEmpty ? audioCandidates.first : null,
          audioCandidates: audioCandidates,
          audioCandidateIndex: 0,
          audioId: dashSource.audio?.id,
          audioCodecs: dashSource.audio?.codecs ?? '',
          audioBandwidth: dashSource.audio?.bandwidth ?? 0,
          headers: headers,
          effectiveQn: actualQn,
          effectiveQualityLabel: option.description,
          videoCodecid: dashSource.video.codecid,
          degradeReason: degradeReason,
          requestedQn: desiredQn,
        );
      }
    }

    // 2. 降级路径：DURL 混合流。
    if (playUrl.durlSegments.isNotEmpty) {
      final first = playUrl.durlSegments.first;
      final candidates = <String>[
        if (first.url.trim().isNotEmpty) first.url.trim(),
        ...first.backupUrls.where((u) => u.trim().isNotEmpty),
      ];
      if (candidates.isNotEmpty) {
        final actualQn = playUrl.quality;
        final option = _findOption(playUrl.qualityOptions, actualQn);
        return BiliResolvedPlaybackSource(
          isDash: false,
          videoUrl: candidates.first,
          videoCandidates: candidates,
          videoCandidateIndex: 0,
          headers: headers,
          effectiveQn: actualQn,
          effectiveQualityLabel: option.description,
          degradeReason: degradeReason,
          requestedQn: desiredQn,
        );
      }
    }

    throw const BiliPlaybackDiagnostic(
      kind: BiliPlaybackErrorKind.streamUnavailable,
      title: '无可用播放流',
      message: '未找到可用的 DASH 或 DURL 播放地址，请尝试切换清晰度或稍后重试。',
      suggestSwitchLine: true,
    );
  }

  static BiliQualityOption _findOption(
    List<BiliQualityOption> options,
    int qn,
  ) {
    for (final item in options) {
      if (item.qn == qn) return item;
    }
    return BiliQualityOption.forQn(qn);
  }
}

/// 打开媒体流的标准化请求参数（视频 DASH/DURL 与直播 HLS/FLV 共用）。
class BiliPlaybackOpenRequest {
  const BiliPlaybackOpenRequest({
    required this.videoUrl,
    required this.headers,
    this.audioUrl,
    this.audioId,
    this.audioCodecs = '',
    this.audioBandwidth = 0,
    this.start = Duration.zero,
    this.autoPlay = true,
    this.isLive = false,
  });

  final String videoUrl;
  final String? audioUrl;
  final int? audioId;
  final String audioCodecs;
  final int audioBandwidth;
  final Map<String, String> headers;
  final Duration start;
  final bool autoPlay;
  final bool isLive;

  bool get hasSeparateAudio =>
      audioUrl != null && audioUrl!.trim().isNotEmpty;
}

/// 面向 libmpv 的 DASH 双轨加载命令计划（纯函数生成，便于单元测试精准断言）。
///
/// 关键设计依据（避免 mpv 字符串列表冒号分隔坑）：
/// - mpv 的 `audio-files` 为字符串列表选项，若直接用 `setProperty('audio-files', url)`
///   或 `change-list audio-files set <url>`，在 Android/Linux 上可能按 `:` 拆分 `https://`。
/// - 因此采用 `change-list audio-files clr ''` + `change-list audio-files append <audioUrl>`，
///   将完整音频 URL 作为单个列表元素注入，再调用 `player.open(Media(videoUrl, httpHeaders: ...))`，
///   让 mpv 在 `on_load` 阶段以同一套 `referrer` / `user-agent` 同步拉取并复用原生音画同步。
/// - 同步强制 `audio-channels=stereo` + `audio-normalize-downmix=yes`，防止多声道（如 5.1）
///   在立体声设备上丢失/衰减环绕或背景声道；并复用全局音量增强滤镜（`audio_boost.dart`）。
class BiliDashMpvCommandPlan {
  const BiliDashMpvCommandPlan({
    required this.properties,
    required this.commands,
    required this.videoUrl,
    required this.httpHeaders,
    this.fallbackAudioTrackUri,
  });

  final Map<String, String> properties;
  final List<List<String>> commands;
  final String videoUrl;
  final Map<String, String> httpHeaders;
  final String? fallbackAudioTrackUri;

  /// 构造与主播放器一致的 mpv `af` 滤镜链（保留 scaletempo2 变速保调，并叠加全局音量增强设置）。
  static String buildAudioFilter({
    AudioBoostMode? modeOverride,
    double? customDbOverride,
  }) {
    final mode = modeOverride ??
        (GStorage.isSettingReady ? resolveAudioBoostMode() : AudioBoostMode.off);
    final customDb = customDbOverride ??
        (GStorage.isSettingReady ? resolveAudioBoostDb() : 0.0);
    final boostFilter = audioBoostFilterFor(mode, customDb);
    return boostFilter.isEmpty
        ? 'scaletempo2=max-speed=8'
        : 'scaletempo2=max-speed=8,$boostFilter';
  }

  static BiliDashMpvCommandPlan build(
    BiliPlaybackOpenRequest request, {
    AudioBoostMode? audioBoostModeOverride,
    double? audioBoostDbOverride,
  }) {
    final safeHeaders = BiliPlaybackResolver.sanitizePlaybackHeaders(
      request.headers,
      defaultReferer:
          request.isLive ? BiliClient.liveReferer : BiliClient.defaultReferer,
    );
    final referer = _headerIgnoreCase(safeHeaders, 'referer') ??
        (request.isLive ? BiliClient.liveReferer : BiliClient.defaultReferer);
    final userAgent = _headerIgnoreCase(safeHeaders, 'user-agent') ??
        BiliClient.defaultUserAgent;

    final audioFilter = buildAudioFilter(
      modeOverride: audioBoostModeOverride,
      customDbOverride: audioBoostDbOverride,
    );

    final properties = <String, String>{
      'referrer': referer,
      'user-agent': userAgent,
      'cache': 'yes',
      'cache-secs': request.isLive ? '10' : '90',
      // 关闭自动扫描外部字幕/音轨，避免 libmpv 首帧前做无意义的远程路径探测。
      'sub-auto': 'no',
      'audio-file-auto': 'no',
      // 统一做立体声下混并归一化，避免 5.1/空间音轨导致背景音/人声比例异常。
      'audio-channels': 'stereo',
      'audio-normalize-downmix': 'yes',
      // 与主播放器共用同一套音量上限与音量增强滤镜，避免 B 站比其他页面小声。
      'volume-max': kAudioBoostVolumeMaxPercent.toString(),
      'af': audioFilter,
    };

    final commands = <List<String>>[
      <String>['change-list', 'audio-files', 'clr', ''],
    ];

    String? fallbackAudioUri;
    if (request.hasSeparateAudio) {
      final audioUrl = request.audioUrl!.trim();
      commands.add(<String>['change-list', 'audio-files', 'append', audioUrl]);
      fallbackAudioUri = audioUrl;
    }

    return BiliDashMpvCommandPlan(
      properties: Map<String, String>.unmodifiable(properties),
      commands: List<List<String>>.unmodifiable(commands),
      videoUrl: request.videoUrl.trim(),
      httpHeaders: safeHeaders,
      fallbackAudioTrackUri: fallbackAudioUri,
    );
  }

  static String? _headerIgnoreCase(Map<String, String> headers, String target) {
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == target) {
        return entry.value;
      }
    }
    return null;
  }
}

// ============================================================================
// 可测试的 media_kit 播放后端抽象与实现
// ============================================================================

/// B 站视频/直播播放器底层抽象（真实环境走 `media_kit`，Widget 测试可替换 Fake 实现）。
abstract class BiliMediaPlayerBackend {
  Stream<Duration> get positionStream;
  Stream<Duration> get durationStream;
  Stream<Duration> get bufferStream;
  Stream<bool> get playingStream;
  Stream<bool> get bufferingStream;
  Stream<bool> get completedStream;
  Stream<String> get errorStream;

  Duration get position;
  Duration get duration;
  Duration get buffer;
  bool get playing;
  bool get buffering;
  double get rate;
  double get volume;

  Future<void> openMedia(BiliPlaybackOpenRequest request);
  Future<void> play();
  Future<void> pause();
  Future<void> playOrPause();
  Future<void> seek(Duration position);
  Future<void> setRate(double rate);
  Future<void> setVolume(double volume);
  Future<void> stop();
  Future<void> dispose();

  Widget buildVideoSurface(BuildContext context, {BoxFit fit = BoxFit.contain});
}

/// 可选播放器预热能力：进入播放页时立即初始化 libmpv 与 VideoController，与 playurl 请求并行。
abstract interface class BiliWarmablePlayerBackend {
  bool get isWarmedUp;
  Future<void> warmUp();
}

/// 可选音频增强实时同步能力：当全局音量增强设置变化时同步更新 mpv `af` 滤镜。
abstract interface class BiliAudioBoostBackend {
  Future<void> applyAudioBoost();
}

/// 基于 `media_kit` + `libmpv` 的真实 B 站播放后端（支持 DASH 音视频分离、立体声下混、音量增强与预热）。
class MediaKitBiliPlayerBackend
    implements
        BiliMediaPlayerBackend,
        BiliWarmablePlayerBackend,
        BiliAudioBoostBackend {
  MediaKitBiliPlayerBackend();

  /// 进程级缓存播放器临时目录，避免每次新建播放器都跨 MethodChannel 重复查询。
  static Future<String?>? _cachedTempPathFuture;

  static Future<String?> _resolveTempPath() {
    return _cachedTempPathFuture ??= () async {
      try {
        final path = await getPlayerTempPath();
        return path.isNotEmpty ? path : null;
      } catch (_) {
        return null;
      }
    }();
  }

  Player? _player;
  VideoController? _videoController;
  final ValueNotifier<VideoController?> _videoControllerNotifier =
      ValueNotifier<VideoController?>(null);
  Future<Player>? _initFuture;
  final AsyncSerialQueue _openQueue = AsyncSerialQueue();
  final Map<String, String> _appliedProperties = <String, String>{};
  int _openEpoch = 0;
  bool _disposed = false;
  bool _initialized = false;

  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _durationController =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _bufferController =
      StreamController<Duration>.broadcast();
  final StreamController<bool> _playingController =
      StreamController<bool>.broadcast();
  final StreamController<bool> _bufferingController =
      StreamController<bool>.broadcast();
  final StreamController<bool> _completedController =
      StreamController<bool>.broadcast();
  final StreamController<String> _errorController =
      StreamController<String>.broadcast();

  final List<StreamSubscription<dynamic>> _subs =
      <StreamSubscription<dynamic>>[];

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration _buffer = Duration.zero;
  bool _playing = false;
  bool _buffering = true;
  double _rate = 1.0;
  double _volume = 100.0;

  @override
  Stream<Duration> get positionStream => _positionController.stream;
  @override
  Stream<Duration> get durationStream => _durationController.stream;
  @override
  Stream<Duration> get bufferStream => _bufferController.stream;
  @override
  Stream<bool> get playingStream => _playingController.stream;
  @override
  Stream<bool> get bufferingStream => _bufferingController.stream;
  @override
  Stream<bool> get completedStream => _completedController.stream;
  @override
  Stream<String> get errorStream => _errorController.stream;

  @override
  Duration get position => _position;
  @override
  Duration get duration => _duration;
  @override
  Duration get buffer => _buffer;
  @override
  bool get playing => _playing;
  @override
  bool get buffering => _buffering;
  @override
  double get rate => _rate;
  @override
  double get volume => _volume;

  @override
  bool get isWarmedUp => _initialized && !_disposed;

  /// 进入播放页时提前初始化 Player + VideoController + mpv 音频配置，与 playurl 请求并行。
  @override
  Future<void> warmUp() async {
    if (_disposed) return;
    try {
      await _ensurePlayer();
    } catch (e) {
      if (!_disposed) {
        KazumiLogger().w(
          'BiliPlayer: player warm-up failed',
          error: redactBiliSecrets(e.toString()),
        );
      }
    }
  }

  Future<Player> _ensurePlayer() {
    if (_disposed) {
      return Future<Player>.error(
        StateError('MediaKitBiliPlayerBackend has been disposed'),
      );
    }
    if (_player != null && _initialized) {
      return Future<Player>.value(_player!);
    }
    final inFlight = _initFuture;
    if (inFlight != null) {
      return inFlight;
    }
    final future = _createAndInitPlayer();
    _initFuture = future;
    unawaited(
      future
          .then<void>((_) {}, onError: (Object _, StackTrace _) {})
          .whenComplete(() {
            if (identical(_initFuture, future)) {
              _initFuture = null;
            }
          }),
    );
    return future;
  }

  Future<Player> _createAndInitPlayer() async {
    final haEnable = GStorage.tryGetSetting(SettingsKeys.hAenable);
    final hwDecoder = GStorage.tryGetSetting(SettingsKeys.hardwareDecoder);
    final androidOpenSLES =
        GStorage.tryGetSetting(SettingsKeys.androidEnableOpenSLES);

    final player = Player(
      configuration: const PlayerConfiguration(
        osc: false,
        bufferSize: 64 * 1024 * 1024,
      ),
    );
    if (_disposed) {
      try {
        await player.dispose();
      } catch (_) {}
      throw StateError('MediaKitBiliPlayerBackend has been disposed');
    }
    _player = player;
    final videoController = VideoController(
      player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: haEnable,
        enableAndroidSurfaceProducer: false,
        hwdec: haEnable ? hwDecoder : 'no',
        androidAttachSurfaceAfterVideoParameters: false,
      ),
    );
    _videoController = videoController;
    if (!_disposed) {
      _videoControllerNotifier.value = videoController;
    }

    _subs
      ..add(
        player.stream.position.listen((v) {
          _position = v;
          if (!_positionController.isClosed) _positionController.add(v);
        }),
      )
      ..add(
        player.stream.duration.listen((v) {
          _duration = v;
          if (!_durationController.isClosed) _durationController.add(v);
        }),
      )
      ..add(
        player.stream.buffer.listen((v) {
          _buffer = v;
          if (!_bufferController.isClosed) _bufferController.add(v);
        }),
      )
      ..add(
        player.stream.playing.listen((v) {
          _playing = v;
          if (!_playingController.isClosed) _playingController.add(v);
        }),
      )
      ..add(
        player.stream.buffering.listen((v) {
          _buffering = v;
          if (!_bufferingController.isClosed) _bufferingController.add(v);
        }),
      )
      ..add(
        player.stream.completed.listen((v) {
          if (!_completedController.isClosed) _completedController.add(v);
        }),
      )
      ..add(
        player.stream.error.listen((v) {
          final safe = redactBiliSecrets(v);
          KazumiLogger().w('BiliPlayer: media_kit stream error: $safe');
          if (!_errorController.isClosed) _errorController.add(safe);
        }),
      );

    final platform = player.platform;
    if (platform is NativePlayer) {
      final tempPath = await _resolveTempPath();
      if (_disposed) {
        throw StateError('MediaKitBiliPlayerBackend has been disposed');
      }
      final initProps = <String, String>{
        if (tempPath != null && tempPath.isNotEmpty)
          'demuxer-cache-dir': tempPath,
        'sub-auto': 'no',
        'audio-file-auto': 'no',
        'audio-channels': 'stereo',
        'audio-normalize-downmix': 'yes',
        'volume-max': kAudioBoostVolumeMaxPercent.toString(),
        'af': BiliDashMpvCommandPlan.buildAudioFilter(),
        if (Platform.isAndroid)
          'ao': androidOpenSLES ? 'opensles' : 'audiotrack',
      };
      final proxyUrl = _resolveConfiguredProxyUrl();
      if (proxyUrl != null) {
        initProps['http-proxy'] = proxyUrl;
      }
      // 并发下发独立 mpv 初始属性，消除 8+ 次串行 FFI/IPC 往返阻塞预热。
      await _setNativePropertiesBatch(platform, initProps);
    }

    if (_disposed) {
      throw StateError('MediaKitBiliPlayerBackend has been disposed');
    }
    await Future.wait<void>(<Future<void>>[
      player.setPlaylistMode(PlaylistMode.none),
      if ((_rate - 1.0).abs() > 0.001)
        player.setRate(_rate).catchError((Object _) {}),
      // 明确确保初始播放音量为 100.0（即 1.0 原生响度，不被压低）。
      player.setVolume(_volume).catchError((Object _) {}),
    ]);
    if (_disposed) {
      throw StateError('MediaKitBiliPlayerBackend has been disposed');
    }
    _initialized = true;
    return player;
  }

  String? _resolveConfiguredProxyUrl() {
    try {
      final proxyEnable = GStorage.tryGetSetting(SettingsKeys.proxyEnable);
      if (proxyEnable) {
        final proxyUrl = GStorage.tryGetSetting(SettingsKeys.proxyUrl);
        return ProxyUtils.getFormattedProxyUrl(proxyUrl);
      } else if (SystemProxyService.isActive) {
        final proxy = SystemProxyService.proxyFor('https');
        if (proxy != null) {
          return 'http://${proxy.$1}:${proxy.$2}';
        }
      }
    } catch (e) {
      KazumiLogger().w(
        'BiliPlayer: failed to configure http-proxy',
        error: redactBiliSecrets(e.toString()),
      );
    }
    return null;
  }

  Future<void> _setNativePropertiesBatch(
    NativePlayer platform,
    Map<String, String> properties, {
    bool skipUnchanged = false,
  }) async {
    final futures = <Future<void>>[];
    for (final entry in properties.entries) {
      if (skipUnchanged && _appliedProperties[entry.key] == entry.value) {
        continue;
      }
      futures.add(() async {
        if (_disposed) return;
        try {
          await platform.setProperty(entry.key, entry.value);
          _appliedProperties[entry.key] = entry.value;
        } catch (e) {
          KazumiLogger().w(
            'BiliPlayer: failed to set mpv property ${entry.key}',
            error: redactBiliSecrets(e.toString()),
          );
        }
      }());
    }
    if (futures.isNotEmpty) {
      await Future.wait<void>(futures);
    }
  }

  @override
  Future<void> openMedia(BiliPlaybackOpenRequest request) {
    final epoch = ++_openEpoch;
    return _openQueue.run(() async {
      if (_disposed || epoch != _openEpoch) return;
      final player = await _ensurePlayer();
      if (_disposed || epoch != _openEpoch) return;

      final plan = BiliDashMpvCommandPlan.build(request);
      final platform = player.platform;
      var attachedViaAudioFiles = false;

      if (platform is NativePlayer) {
        // 跳过与初始化完全一致的静态属性，其余属性并行下发，避免首帧前串行 IPC 堆积。
        await _setNativePropertiesBatch(
          platform,
          plan.properties,
          skipUnchanged: true,
        );
        if (_disposed || epoch != _openEpoch) return;
        try {
          for (final cmd in plan.commands) {
            if (_disposed || epoch != _openEpoch) return;
            await platform.command(cmd);
          }
          attachedViaAudioFiles = plan.fallbackAudioTrackUri != null;
        } catch (e) {
          KazumiLogger().w(
            'BiliPlayer: change-list audio-files failed, will fallback to AudioTrack.uri',
            error: redactBiliSecrets(e.toString()),
          );
        }
      }

      if (request.hasSeparateAudio) {
        final codecLabel =
            request.audioCodecs.isEmpty ? 'unknown' : request.audioCodecs;
        KazumiLogger().i(
          'BiliPlayer: opening DASH stream with audio '
          'id=${request.audioId ?? -1} codecs=$codecLabel '
          'bandwidth=${request.audioBandwidth}',
        );
      }

      if (_disposed || epoch != _openEpoch) return;
      await player.open(
        Media(
          plan.videoUrl,
          start: request.start > Duration.zero ? request.start : null,
          httpHeaders: plan.httpHeaders,
        ),
        play: request.autoPlay,
      );

      if (_disposed || epoch != _openEpoch) return;
      if (plan.fallbackAudioTrackUri != null && !attachedViaAudioFiles) {
        // 兜底：若当前 mpv 环境不支持 `change-list audio-files`，使用 `audio-add` 挂载外挂音轨；
        // 异步挂载不阻塞视频首帧起播。
        unawaited(
          player
              .setAudioTrack(
                AudioTrack.uri(
                  plan.fallbackAudioTrackUri!,
                  title: 'BiliAudio',
                  language: 'zh',
                ),
              )
              .catchError((Object _) {}),
        );
      }

      // 异步校验滤镜链与音量（不阻塞 openMedia 返回与 play() 首帧渲染）。
      if (platform is NativePlayer) {
        final postOpenProps = <String, String>{
          for (final key in const <String>[
            'audio-channels',
            'audio-normalize-downmix',
            'volume-max',
            'af',
          ])
            if (plan.properties[key] != null) key: plan.properties[key]!,
        };
        unawaited(() async {
          if (_disposed || epoch != _openEpoch) return;
          await _setNativePropertiesBatch(platform, postOpenProps);
          if (_disposed || epoch != _openEpoch) return;
          try {
            await player.setVolume(_volume);
          } catch (_) {}
        }());
      }
    });
  }

  @override
  Future<void> play() async {
    await _player?.play();
  }

  @override
  Future<void> pause() async {
    await _player?.pause();
  }

  @override
  Future<void> playOrPause() async {
    await _player?.playOrPause();
  }

  @override
  Future<void> seek(Duration position) async {
    await _player?.seek(position);
  }

  @override
  Future<void> setRate(double rate) async {
    _rate = rate;
    await _player?.setRate(rate);
  }

  @override
  Future<void> applyAudioBoost() async {
    if (_disposed) return;
    final player = _player;
    if (player == null) return;
    final platform = player.platform;
    if (platform is! NativePlayer) return;
    final maxVol = kAudioBoostVolumeMaxPercent.toString();
    final filter = BiliDashMpvCommandPlan.buildAudioFilter();
    await _setNativePropertiesBatch(
      platform,
      <String, String>{
        'volume-max': maxVol,
        'af': filter,
      },
    );
  }

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume.clamp(0.0, kAudioBoostVolumeMaxPercent.toDouble());
    await _player?.setVolume(_volume);
  }

  @override
  Future<void> stop() async {
    await _player?.stop();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    // 若预热初始化仍在途，先等待其感知 _disposed 后安全退出，避免原生 FFI 与 player.dispose() 竞态。
    final pendingInit = _initFuture;
    if (pendingInit != null) {
      try {
        await pendingInit;
      } catch (_) {}
    }
    for (final sub in _subs) {
      await sub.cancel();
    }
    _subs.clear();
    final player = _player;
    _player = null;
    _videoController = null;
    _videoControllerNotifier.value = null;
    if (player != null) {
      try {
        await player.dispose();
      } catch (_) {}
    }
    // 若 ValueListenableBuilder 尚未在下一帧卸载，避免提前 dispose 触发 used-after-disposed。
    if (!_videoControllerNotifier.hasListeners) {
      _videoControllerNotifier.dispose();
    }
    await _positionController.close();
    await _durationController.close();
    await _bufferController.close();
    await _playingController.close();
    await _bufferingController.close();
    await _completedController.close();
    await _errorController.close();
  }

  @override
  Widget buildVideoSurface(BuildContext context, {BoxFit fit = BoxFit.contain}) {
    return ValueListenableBuilder<VideoController?>(
      valueListenable: _videoControllerNotifier,
      builder: (context, controller, _) {
        if (controller == null) {
          return const ColoredBox(color: Colors.black);
        }
        return Video(
          controller: controller,
          controls: NoVideoControls,
          pauseUponEnteringBackgroundMode: false,
          fit: fit,
        );
      },
    );
  }
}
