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
import 'package:flutter/material.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/network/proxy_utils.dart';
import 'package:kazumi/services/network/system_proxy_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/async_serial_queue.dart';
import 'package:kazumi/utils/media.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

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
  final Map<String, String> headers;
  final int effectiveQn;
  final String effectiveQualityLabel;
  final int videoCodecid;
  final String? degradeReason;
  final int? requestedQn;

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

    // 1. 优先选择 DASH 音视频分离流。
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
    this.start = Duration.zero,
    this.autoPlay = true,
    this.isLive = false,
  });

  final String videoUrl;
  final String? audioUrl;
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

  static BiliDashMpvCommandPlan build(BiliPlaybackOpenRequest request) {
    final safeHeaders = BiliPlaybackResolver.sanitizePlaybackHeaders(
      request.headers,
      defaultReferer:
          request.isLive ? BiliClient.liveReferer : BiliClient.defaultReferer,
    );
    final referer = _headerIgnoreCase(safeHeaders, 'referer') ??
        (request.isLive ? BiliClient.liveReferer : BiliClient.defaultReferer);
    final userAgent = _headerIgnoreCase(safeHeaders, 'user-agent') ??
        BiliClient.defaultUserAgent;

    final properties = <String, String>{
      'referrer': referer,
      'user-agent': userAgent,
      'cache': 'yes',
      'cache-secs': request.isLive ? '10' : '90',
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

/// 基于 `media_kit` + `libmpv` 的真实 B 站播放后端（支持 DASH 音视频分离与直播 HLS/FLV）。
class MediaKitBiliPlayerBackend implements BiliMediaPlayerBackend {
  MediaKitBiliPlayerBackend();

  Player? _player;
  VideoController? _videoController;
  Future<Player>? _initFuture;
  final AsyncSerialQueue _openQueue = AsyncSerialQueue();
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
    _videoController = VideoController(
      player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: haEnable,
        enableAndroidSurfaceProducer: false,
        hwdec: haEnable ? hwDecoder : 'no',
        androidAttachSurfaceAfterVideoParameters: false,
      ),
    );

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
      try {
        await platform.setProperty('demuxer-cache-dir', await getPlayerTempPath());
      } catch (_) {}
      if (_disposed) {
        throw StateError('MediaKitBiliPlayerBackend has been disposed');
      }
      try {
        await platform.setProperty('af', 'scaletempo2=max-speed=8');
      } catch (_) {}
      if (_disposed) {
        throw StateError('MediaKitBiliPlayerBackend has been disposed');
      }
      if (Platform.isAndroid) {
        try {
          await platform.setProperty(
            'ao',
            androidOpenSLES ? 'opensles' : 'audiotrack',
          );
        } catch (_) {}
      }
      if (_disposed) {
        throw StateError('MediaKitBiliPlayerBackend has been disposed');
      }
      await _applyProxyIfConfigured(platform);
    }

    if (_disposed) {
      throw StateError('MediaKitBiliPlayerBackend has been disposed');
    }
    await player.setPlaylistMode(PlaylistMode.none);
    if (_disposed) {
      throw StateError('MediaKitBiliPlayerBackend has been disposed');
    }
    if ((_rate - 1.0).abs() > 0.001) {
      try {
        await player.setRate(_rate);
      } catch (_) {}
    }
    if ((_volume - 100.0).abs() > 0.001) {
      try {
        await player.setVolume(_volume);
      } catch (_) {}
    }
    _initialized = true;
    return player;
  }

  Future<void> _applyProxyIfConfigured(NativePlayer platform) async {
    try {
      final proxyEnable = GStorage.tryGetSetting(SettingsKeys.proxyEnable);
      if (proxyEnable) {
        final proxyUrl = GStorage.tryGetSetting(SettingsKeys.proxyUrl);
        final formatted = ProxyUtils.getFormattedProxyUrl(proxyUrl);
        if (formatted != null) {
          await platform.setProperty('http-proxy', formatted);
          return;
        }
      } else if (SystemProxyService.isActive) {
        final proxy = SystemProxyService.proxyFor('https');
        if (proxy != null) {
          await platform.setProperty(
            'http-proxy',
            'http://${proxy.$1}:${proxy.$2}',
          );
        }
      }
    } catch (e) {
      KazumiLogger().w(
        'BiliPlayer: failed to configure http-proxy',
        error: redactBiliSecrets(e.toString()),
      );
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
        for (final entry in plan.properties.entries) {
          if (_disposed || epoch != _openEpoch) return;
          try {
            await platform.setProperty(entry.key, entry.value);
          } catch (e) {
            KazumiLogger().w(
              'BiliPlayer: failed to set mpv property ${entry.key}',
              error: redactBiliSecrets(e.toString()),
            );
          }
        }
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
        // 兜底：若当前 mpv 环境不支持 `change-list audio-files`，使用 `audio-add` 挂载外挂音轨。
        await player.setAudioTrack(
          AudioTrack.uri(
            plan.fallbackAudioTrackUri!,
            title: 'BiliAudio',
            language: 'zh',
          ),
        );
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
  Future<void> setVolume(double volume) async {
    _volume = volume.clamp(0.0, 100.0);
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
    for (final sub in _subs) {
      await sub.cancel();
    }
    _subs.clear();
    final player = _player;
    _player = null;
    _videoController = null;
    if (player != null) {
      try {
        await player.dispose();
      } catch (_) {}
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
    final controller = _videoController;
    if (controller == null) {
      return const ColoredBox(
        color: Colors.black,
        child: Center(
          child: CircularProgressIndicator(),
        ),
      );
    }
    return Video(
      controller: controller,
      controls: NoVideoControls,
      pauseUponEnteringBackgroundMode: false,
      fit: fit,
    );
  }
}
