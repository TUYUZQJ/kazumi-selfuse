// B 站观看进度回写账号服务（普通投稿心跳 + 番剧 PGC 进度上报）。
//
// 接口路径与参数约定参考开源社区文档：
// - SocialSisterYi/bilibili-API-collect：
//   - 普通投稿心跳：POST /x/click-interface/web/heartbeat
//   - 番剧 PGC 上报：POST /pgc/player/web/playtime/report
// - 严格复用现有 BiliClient.postAccountForm（自动注入请求体 csrf 与 Cookie，绝不新建 Dio、绝不打印凭据）。

import 'dart:async';

import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/storage/storage.dart';

/// 触发进度上报的原因分类（用于日志定位与节流/补报策略区分）。
enum BiliProgressReportReason {
  /// 首帧出画初始化上报。
  firstFrame,

  /// 播放中按固定间隔续报。
  heartbeat,

  /// 暂停时补报当前进度。
  pause,

  /// 切分P / 切番剧集数前补报旧集最终进度。
  switchEpisode,

  /// 退出播放页 / 释放播放器前补报最终进度。
  exit,

  /// App 退到后台 / 失去前台焦点时补报当前进度。
  background,

  /// 当前视频/剧集播放完成时补报最终进度。
  completed,
}

/// 单次 B 站播放会话的上下文信息（普通投稿与番剧 PGC 共用）。
class BiliProgressContext {
  const BiliProgressContext({
    this.aid = 0,
    this.bvid = '',
    this.cid = 0,
    this.epId,
    this.seasonId,
    this.isBangumi = false,
    this.isLive = false,
    this.duration = Duration.zero,
  });

  final int aid;
  final String bvid;
  final int cid;
  final int? epId;
  final int? seasonId;
  final bool isBangumi;
  final bool isLive;
  final Duration duration;

  /// 是否具备足够且合法的上报标识：
  /// - 直播流（isLive）没有固定点播进度，绝不上报；
  /// - 番剧（PGC）至少需要有效的 epId；
  /// - 普通投稿（UGC）需要有效 cid 以及 aid 或 bvid。
  bool get canReport {
    if (isLive) {
      return false;
    }
    if (isBangumi) {
      return (epId ?? 0) > 0;
    }
    return cid > 0 && (aid > 0 || bvid.trim().isNotEmpty);
  }

  /// 唯一标识当前播放的分P或番剧单集，用于区分「元数据补全」与「真正切集」。
  String get episodeKey {
    if (isBangumi) {
      return 'pgc:${epId ?? 0}';
    }
    final normalizedBvid = bvid.trim();
    final id = normalizedBvid.isNotEmpty ? normalizedBvid : 'av$aid';
    return 'ugc:$id:$cid';
  }

  BiliProgressContext copyWith({
    int? aid,
    String? bvid,
    int? cid,
    int? epId,
    int? seasonId,
    bool? isBangumi,
    bool? isLive,
    Duration? duration,
  }) {
    return BiliProgressContext(
      aid: aid ?? this.aid,
      bvid: bvid ?? this.bvid,
      cid: cid ?? this.cid,
      epId: epId ?? this.epId,
      seasonId: seasonId ?? this.seasonId,
      isBangumi: isBangumi ?? this.isBangumi,
      isLive: isLive ?? this.isLive,
      duration: duration ?? this.duration,
    );
  }
}

class _BiliReportSnapshot {
  const _BiliReportSnapshot({
    required this.context,
    required this.position,
    required this.duration,
    required this.realtimeSeconds,
    required this.startTs,
    required this.reason,
  });

  final BiliProgressContext context;
  final Duration position;
  final Duration duration;
  final int realtimeSeconds;
  final int startTs;
  final BiliProgressReportReason reason;
}

/// B 站播放进度回写协调器。
///
/// 职责与约束：
/// - 普通稿件走 `POST /x/click-interface/web/heartbeat`（秒级 `played_time`、`realtime`、`start_ts`）
/// - 番剧 PGC 走 `POST /pgc/player/web/playtime/report`（毫秒级 `progress`、`epid`、`sid`）
/// - 首帧后初始化上报，播放中按固定间隔（默认 15s）续报，内部节流最短 10s 避免打爆接口
/// - 暂停 / 切集 / 退出 / App 退后台 / 播完时强制补报最新进度（未到首帧或相同状态不重复发送）
/// - 未登录或「同步观看进度到账号」开关关闭时直接跳过，零网络请求
/// - 上报失败一律静默吞掉异常，仅写入脱敏后的 debug 日志，绝不打断播放或弹窗
class BiliProgressReporter {
  BiliProgressReporter({
    required BiliClient client,
    BiliAuthService? authService,
    Duration minThrottleInterval = defaultMinThrottleInterval,
    Duration heartbeatInterval = defaultHeartbeatInterval,
    DateTime Function()? nowProvider,
    bool Function()? isSyncEnabled,
    bool enablePeriodicTimer = true,
    int maxInFlightRequests = 3,
  }) : _client = client,
       _authService = authService,
       minThrottleInterval = minThrottleInterval,
       heartbeatInterval = heartbeatInterval < minThrottleInterval
           ? minThrottleInterval
           : heartbeatInterval,
       _nowProvider = nowProvider ?? DateTime.now,
       _isSyncEnabled = isSyncEnabled ?? _defaultSyncEnabled,
       _enablePeriodicTimer = enablePeriodicTimer,
       _maxInFlightRequests = maxInFlightRequests < 1 ? 1 : maxInFlightRequests;

  /// 普通投稿心跳接口路径。
  static const String heartbeatPath = '/x/click-interface/web/heartbeat';

  /// 番剧（PGC）进度上报接口路径。
  static const String pgcPlaytimeReportPath =
      '/pgc/player/web/playtime/report';

  /// 内部最短节流间隔（10 秒）。
  static const Duration defaultMinThrottleInterval = Duration(seconds: 10);

  /// 播放中定期续报间隔（15 秒）。
  static const Duration defaultHeartbeatInterval = Duration(seconds: 15);

  final BiliClient _client;
  final BiliAuthService? _authService;
  final Duration minThrottleInterval;
  final Duration heartbeatInterval;
  final DateTime Function() _nowProvider;
  final bool Function() _isSyncEnabled;
  final bool _enablePeriodicTimer;
  final int _maxInFlightRequests;

  BiliProgressContext? _context;
  Duration _latestPosition = Duration.zero;
  Duration _latestDuration = Duration.zero;

  bool _hasFirstFrame = false;
  bool _isPlaying = false;
  bool _sessionClosed = false;
  bool _disposed = false;

  DateTime? _sessionStartedAt;
  DateTime? _playSegmentStartedAt;
  Duration _accumulatedWatchDuration = Duration.zero;
  DateTime? _lastReportDispatchedAt;

  /// 最近一次已成功上报的状态签名（`episodeKey|progressUnit|realtime`），用于避免重复补报。
  String? _lastConfirmedSignature;

  /// 当前正在途中的强制补报签名集合，防止暂停/退后台/退出紧邻触发重复请求。
  final Set<String> _inFlightFlushSignatures = <String>{};

  int _inFlightCount = 0;
  int _inFlightPeriodicCount = 0;
  Timer? _heartbeatTimer;

  static bool _defaultSyncEnabled() {
    if (!GStorage.isSettingReady) {
      return SettingsKeys.biliSyncProgress.defaultValue;
    }
    return GStorage.tryGetSetting<bool>(SettingsKeys.biliSyncProgress);
  }

  /// 当前绑定的播放上下文（供调试与测试观察）。
  BiliProgressContext? get activeContext => _context;

  /// 当前会话是否已完成首帧初始化。
  bool get hasFirstFrame => _hasFirstFrame;

  /// 当前在途上报请求数。
  int get inFlightCount => _inFlightCount;

  /// 当前估算的本次会话已观看秒数（`realtime`）。
  int get currentRealtimeSeconds => _computeRealtimeSeconds(_nowProvider());

  /// 绑定一个新的播放会话（进入视频/切换分P/切换番剧集数后调用）。
  ///
  /// 注意：切集前若需补报旧集最终进度，请先调用 [flushOnSwitch] 再调用本方法。
  void startSession(
    BiliProgressContext context, {
    Duration initialPosition = Duration.zero,
  }) {
    if (_disposed) return;
    _stopHeartbeatTimer();
    _context = context;
    _latestPosition =
        initialPosition < Duration.zero ? Duration.zero : initialPosition;
    _latestDuration =
        context.duration > Duration.zero ? context.duration : Duration.zero;
    _hasFirstFrame = false;
    _isPlaying = false;
    _sessionClosed = false;
    _sessionStartedAt = null;
    _playSegmentStartedAt = null;
    _accumulatedWatchDuration = Duration.zero;
    _lastReportDispatchedAt = null;
    _lastConfirmedSignature = null;
  }

  /// 在不重置当前会话的前提下补全同一视频的元数据（例如详情接口异步返回 `aid`/`cid`/`seasonId`/`duration`）。
  void updateContext(BiliProgressContext updated) {
    if (_disposed) return;
    final current = _context;
    if (current == null) {
      startSession(updated);
      return;
    }
    final mergedDuration = updated.duration > Duration.zero
        ? updated.duration
        : (_latestDuration > Duration.zero
              ? _latestDuration
              : current.duration);
    _context = current.copyWith(
      aid: updated.aid > 0 ? updated.aid : current.aid,
      bvid: updated.bvid.trim().isNotEmpty ? updated.bvid.trim() : current.bvid,
      cid: updated.cid > 0 ? updated.cid : current.cid,
      epId: (updated.epId ?? 0) > 0 ? updated.epId : current.epId,
      seasonId:
          (updated.seasonId ?? 0) > 0 ? updated.seasonId : current.seasonId,
      isBangumi: updated.isBangumi,
      isLive: updated.isLive,
      duration: mergedDuration,
    );
    if (mergedDuration > Duration.zero) {
      _latestDuration = mergedDuration;
    }
  }

  /// 更新已知的视频总时长（仅接受正时长，避免加载瞬态的 0 覆盖已知时长）。
  void updateDuration(Duration duration) {
    if (_disposed || duration <= Duration.zero) return;
    _latestDuration = duration;
    final current = _context;
    if (current != null && current.duration != duration) {
      _context = current.copyWith(duration: duration);
    }
  }

  /// 首帧出画初始化上报（同一会话仅触发一次）。
  ///
  /// 正常从头播放时 `position` 为 `Duration.zero`，上报 `played_time=0` / `progress=0`；
  /// 从历史记录续播时携带实际起播位置，避免把原有进度误清零。
  Future<bool> onFirstFrame({
    Duration? position,
    Duration? duration,
    bool isPlaying = true,
  }) async {
    if (_disposed || _sessionClosed) return false;
    final context = _context;
    if (context == null || !context.canReport) return false;
    if (_hasFirstFrame) return false;

    final now = _nowProvider();
    if (duration != null && duration > Duration.zero) {
      updateDuration(duration);
    }
    if (position != null) {
      _latestPosition = position < Duration.zero ? Duration.zero : position;
    }

    _hasFirstFrame = true;
    _sessionStartedAt = now;
    _accumulatedWatchDuration = Duration.zero;
    _isPlaying = isPlaying;
    _playSegmentStartedAt = isPlaying ? now : null;

    if (isPlaying) {
      _ensureHeartbeatTimer();
    }

    final snapshot = _captureSnapshot(
      reason: BiliProgressReportReason.firstFrame,
      now: now,
      realtimeOverride: 0,
    );
    if (snapshot == null) return false;

    return _dispatchSnapshot(snapshot, force: true);
  }

  /// 播放进度更新通知：缓存最新位置，并在满足固定续报与 10 秒节流间隔时自动触发续报。
  Future<bool> onPositionChanged(
    Duration position, {
    Duration? duration,
    bool? isPlaying,
  }) async {
    if (_disposed || _sessionClosed) return false;
    if (duration != null && duration > Duration.zero) {
      updateDuration(duration);
    }
    _latestPosition = position < Duration.zero ? Duration.zero : position;

    final now = _nowProvider();
    if (isPlaying != null) {
      _setPlayingState(isPlaying, now);
    }

    if (!_hasFirstFrame || !_isPlaying) {
      return false;
    }

    // 播放中连续进度回调按 heartbeatInterval（默认 15s）且不短于 minThrottleInterval（10s）节流。
    final lastSent = _lastReportDispatchedAt;
    if (lastSent != null) {
      final elapsed = now.difference(lastSent);
      if (elapsed < minThrottleInterval || elapsed < heartbeatInterval) {
        return false;
      }
    }

    return _sendPeriodicHeartbeat(now: now);
  }

  /// 恢复播放：继续累计本次会话观看时长并重启定期续报定时器。
  void onResumed({Duration? position, Duration? duration}) {
    if (_disposed || _sessionClosed) return;
    if (duration != null && duration > Duration.zero) {
      updateDuration(duration);
    }
    if (position != null) {
      _latestPosition = position < Duration.zero ? Duration.zero : position;
    }
    final now = _nowProvider();
    _setPlayingState(true, now);
    if (_hasFirstFrame) {
      _ensureHeartbeatTimer();
    }
  }

  /// 主动触发一次受 10 秒节流保护的常规进度上报（例如拖拽进度条松手后按需上报）。
  Future<bool> reportThrottled({Duration? position, Duration? duration}) async {
    if (_disposed || _sessionClosed || !_hasFirstFrame) return false;
    if (duration != null && duration > Duration.zero) {
      updateDuration(duration);
    }
    if (position != null) {
      _latestPosition = position < Duration.zero ? Duration.zero : position;
    }
    final now = _nowProvider();
    final lastSent = _lastReportDispatchedAt;
    if (lastSent != null && now.difference(lastSent) < minThrottleInterval) {
      return false;
    }
    return _sendPeriodicHeartbeat(now: now);
  }

  /// 暂停时补报一次当前进度并暂停会话计时。
  Future<bool> onPaused({Duration? position, Duration? duration}) {
    return _flush(
      reason: BiliProgressReportReason.pause,
      position: position,
      duration: duration,
      closeSession: false,
    );
  }

  /// App 退后台 / 失去焦点时补报一次当前进度。
  Future<bool> onAppBackground({Duration? position, Duration? duration}) {
    return _flush(
      reason: BiliProgressReportReason.background,
      position: position,
      duration: duration,
      closeSession: false,
    );
  }

  /// 当前视频/分集播放完成时补报最终进度。
  Future<bool> onCompleted({Duration? position, Duration? duration}) {
    final effectiveDuration = (duration != null && duration > Duration.zero)
        ? duration
        : _latestDuration;
    final finalPosition = position ??
        (effectiveDuration > Duration.zero ? effectiveDuration : _latestPosition);
    return _flush(
      reason: BiliProgressReportReason.completed,
      position: finalPosition,
      duration: effectiveDuration,
      closeSession: false,
    );
  }

  /// 切集 / 切分P 前必须补报旧集最终进度并关闭旧会话（同步冻结旧集快照，防止串集）。
  Future<bool> flushOnSwitch({Duration? position, Duration? duration}) {
    return _flush(
      reason: BiliProgressReportReason.switchEpisode,
      position: position,
      duration: duration,
      closeSession: true,
    );
  }

  /// 退出播放页 / 释放播放器前补报最终进度并关闭会话。
  Future<bool> flushOnExit({Duration? position, Duration? duration}) {
    return _flush(
      reason: BiliProgressReportReason.exit,
      position: position,
      duration: duration,
      closeSession: true,
    );
  }

  /// 释放定时器并标记不再接收新事件（已发出的退出补报异步完成，不被强杀）。
  void dispose() {
    _disposed = true;
    _sessionClosed = true;
    _stopHeartbeatTimer();
  }

  Future<bool> _sendPeriodicHeartbeat({DateTime? now}) async {
    if (_disposed || _sessionClosed || !_hasFirstFrame || !_isPlaying) {
      return false;
    }
    // 弱网防堆积：若已有定期心跳在途，本轮跳过，避免堆积陈旧心跳包。
    if (_inFlightPeriodicCount > 0) {
      return false;
    }
    final ts = now ?? _nowProvider();
    final lastSent = _lastReportDispatchedAt;
    if (lastSent != null && ts.difference(lastSent) < minThrottleInterval) {
      return false;
    }
    final snapshot = _captureSnapshot(
      reason: BiliProgressReportReason.heartbeat,
      now: ts,
    );
    if (snapshot == null) return false;
    return _dispatchSnapshot(snapshot, force: false);
  }

  Future<bool> _flush({
    required BiliProgressReportReason reason,
    Duration? position,
    Duration? duration,
    required bool closeSession,
  }) async {
    if (_disposed || _sessionClosed) return false;

    final now = _nowProvider();
    if (duration != null && duration > Duration.zero) {
      updateDuration(duration);
    }
    if (position != null) {
      _latestPosition = position < Duration.zero ? Duration.zero : position;
    }

    _setPlayingState(false, now);
    _stopHeartbeatTimer();

    // 若视频从未达到首帧（例如加载中退出或切集过快跳过旧集），绝不上报伪 0 秒进度污染历史。
    if (!_hasFirstFrame) {
      if (closeSession) {
        _sessionClosed = true;
      }
      return false;
    }

    final snapshot = _captureSnapshot(reason: reason, now: now);
    if (closeSession) {
      _sessionClosed = true;
    }
    if (snapshot == null) return false;

    return _dispatchSnapshot(snapshot, force: true);
  }

  void _setPlayingState(bool playing, DateTime now) {
    if (_isPlaying == playing) return;
    if (playing) {
      _isPlaying = true;
      _playSegmentStartedAt = now;
    } else {
      final startedAt = _playSegmentStartedAt;
      if (startedAt != null && now.isAfter(startedAt)) {
        _accumulatedWatchDuration += now.difference(startedAt);
      }
      _playSegmentStartedAt = null;
      _isPlaying = false;
    }
  }

  int _computeRealtimeSeconds(DateTime now) {
    var total = _accumulatedWatchDuration;
    final startedAt = _playSegmentStartedAt;
    if (_isPlaying && startedAt != null && now.isAfter(startedAt)) {
      total += now.difference(startedAt);
    }
    final seconds = total.inSeconds;
    return seconds < 0 ? 0 : seconds;
  }

  void _ensureHeartbeatTimer() {
    if (!_enablePeriodicTimer || _disposed || _sessionClosed) return;
    if (_heartbeatTimer != null && _heartbeatTimer!.isActive) return;
    _heartbeatTimer = Timer.periodic(heartbeatInterval, (_) {
      if (_disposed || _sessionClosed || !_isPlaying) {
        _stopHeartbeatTimer();
        return;
      }
      unawaited(_sendPeriodicHeartbeat());
    });
  }

  void _stopHeartbeatTimer() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
  }

  _BiliReportSnapshot? _captureSnapshot({
    required BiliProgressReportReason reason,
    required DateTime now,
    int? realtimeOverride,
  }) {
    final context = _context;
    if (context == null || !context.canReport) {
      return null;
    }
    final effectiveDuration = _latestDuration > Duration.zero
        ? _latestDuration
        : context.duration;
    final clampedPos = _clampPosition(_latestPosition, effectiveDuration);
    final startedAt = _sessionStartedAt ?? now;
    final realtime = realtimeOverride ?? _computeRealtimeSeconds(now);
    return _BiliReportSnapshot(
      context: context.copyWith(duration: effectiveDuration),
      position: clampedPos,
      duration: effectiveDuration,
      realtimeSeconds: realtime < 0 ? 0 : realtime,
      startTs: startedAt.millisecondsSinceEpoch ~/ 1000,
      reason: reason,
    );
  }

  static Duration _clampPosition(Duration position, Duration duration) {
    if (position < Duration.zero) {
      return Duration.zero;
    }
    // 仅当总时长已知（> 0）时做上限裁剪；时长未知时保留当前正进度，不误清零。
    if (duration > Duration.zero && position > duration) {
      return duration;
    }
    return position;
  }

  /// 构造请求路径与表单字段（不含 `csrf`，由 `BiliClient.postAccountForm` 自动注入）。
  (String path, Map<String, Object> fields) _buildPayload(
    _BiliReportSnapshot snapshot, {
    required int mid,
  }) {
    final ctx = snapshot.context;
    if (ctx.isBangumi) {
      return (
        pgcPlaytimeReportPath,
        <String, Object>{
          'aid': ctx.aid,
          'cid': ctx.cid,
          'epid': ctx.epId ?? 0,
          'sid': ctx.seasonId ?? 0,
          'mid': mid,
          'progress': snapshot.position.inMilliseconds,
          'type': 3,
          'sub_type': 0,
        },
      );
    }

    final fields = <String, Object>{
      if (ctx.aid > 0) 'aid': ctx.aid,
      if (ctx.bvid.trim().isNotEmpty) 'bvid': ctx.bvid.trim(),
      'cid': ctx.cid,
      'mid': mid,
      'played_time': snapshot.position.inSeconds,
      'realtime': snapshot.realtimeSeconds,
      'start_ts': snapshot.startTs,
      'type': 3,
      'dt': 2,
      'play_type': 0,
    };
    return (heartbeatPath, fields);
  }

  String _signatureFor(_BiliReportSnapshot snapshot) {
    final ctx = snapshot.context;
    final progressUnit = ctx.isBangumi
        ? snapshot.position.inMilliseconds
        : snapshot.position.inSeconds;
    return '${ctx.episodeKey}|$progressUnit|${snapshot.realtimeSeconds}';
  }

  int _resolveMid() {
    final userMid = _authService?.currentUser?.mid ?? 0;
    if (userMid > 0) return userMid;
    final rawUid = _client.currentCredentials.dedeUserId.trim();
    return int.tryParse(rawUid) ?? 0;
  }

  Future<bool> _dispatchSnapshot(
    _BiliReportSnapshot snapshot, {
    required bool force,
  }) async {
    // 1. 开关关闭 → 零请求。
    if (!_isSyncEnabled()) {
      return false;
    }

    // 2. 未登录或缺少 CSRF（bili_jct）→ 直接跳过，零请求。
    final credentials = _client.currentCredentials;
    if (!credentials.isLoggedIn || credentials.biliJct.trim().isEmpty) {
      return false;
    }

    // 3. 弱网在途请求上限保护，防止极端断网下反复暂停/切后台占满连接池。
    if (_inFlightCount >= _maxInFlightRequests) {
      KazumiLogger().d(
        'BiliProgressReporter: 在途上报已达上限($_maxInFlightRequests)，跳过本次上报 '
        '(${snapshot.reason.name}, ${snapshot.context.episodeKey})',
      );
      return false;
    }

    final signature = _signatureFor(snapshot);
    final isFirstFrame = snapshot.reason == BiliProgressReportReason.firstFrame;
    // 4. 补报去重：同一会话在无新进度且已成功上报（或相同补报已在途）时跳过重复发送。
    //    首帧初始化不受去重拦截。
    if (force && !isFirstFrame) {
      if (_lastConfirmedSignature == signature ||
          _inFlightFlushSignatures.contains(signature)) {
        return false;
      }
    }

    final isPeriodic = !force;
    final dispatchNow = _nowProvider();
    _lastReportDispatchedAt = dispatchNow;
    _inFlightCount++;
    if (isPeriodic) {
      _inFlightPeriodicCount++;
    } else {
      _inFlightFlushSignatures.add(signature);
    }

    final mid = _resolveMid();
    final (path, fields) = _buildPayload(snapshot, mid: mid);

    try {
      await _client.postAccountForm(path, fields);
      // 仅在仍属于同一会话时记录确认签名，避免切集后旧请求回包覆盖新会话状态。
      if (_context?.episodeKey == snapshot.context.episodeKey) {
        _lastConfirmedSignature = signature;
      }
      return true;
    } catch (e) {
      // 失败严格静默：不抛异常、不弹窗、不打断播放，仅写入脱敏 debug 日志。
      final safeReason = redactBiliSecrets(
        e.toString(),
        _client.currentCredentials.secretValues,
      );
      KazumiLogger().d(
        'BiliProgressReporter: 上报观看进度失败 '
        '(${snapshot.reason.name}, ${snapshot.context.episodeKey}) | $safeReason',
      );
      return false;
    } finally {
      _inFlightCount = _inFlightCount > 0 ? _inFlightCount - 1 : 0;
      if (isPeriodic) {
        _inFlightPeriodicCount =
            _inFlightPeriodicCount > 0 ? _inFlightPeriodicCount - 1 : 0;
      } else {
        _inFlightFlushSignatures.remove(signature);
      }
    }
  }
}
