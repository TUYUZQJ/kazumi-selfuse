// ignore_for_file: library_private_types_in_public_api

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/pages/player/controller/player_debug_controller.dart';
import 'package:kazumi/pages/player/controller/player_decode_mode.dart';
import 'package:kazumi/pages/player/controller/player_subtitle_style.dart';
import 'package:kazumi/pages/player/controller/player_super_resolution.dart';
import 'package:kazumi/pages/player/controller/player_track_controller.dart';
import 'package:kazumi/services/shaders/shader_asset_service.dart';
import 'package:kazumi/utils/constants.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/network/proxy_utils.dart';
import 'package:kazumi/services/network/system_proxy_service.dart';
import 'package:kazumi/services/perf/mpv_playback_metrics.dart';
import 'package:kazumi/services/player/playback_cache_policy.dart';
import 'package:kazumi/services/player/player_error_mapper.dart';
import 'package:kazumi/services/player/prebuffer_gate.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/audio_boost.dart';
import 'package:kazumi/services/video_source/video_source_format.dart';
import 'package:kazumi/utils/async_serial_queue.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:mobx/mobx.dart';
import 'package:kazumi/utils/device.dart';
import 'package:kazumi/utils/media.dart';
import 'package:kazumi/services/platform/platform_environment_service.dart';

part 'player_playback_controller.g.dart';

class PlayerPlaybackController = _PlayerPlaybackController
    with _$PlayerPlaybackController;

final class _OwnedPlayer {
  _OwnedPlayer(this.player);

  final Player player;
  Future<void>? _disposeFuture;

  Future<void> dispose() {
    return _disposeFuture ??= _dispose();
  }

  Future<void> _dispose() async {
    try {
      await player.dispose();
    } catch (error, stackTrace) {
      KazumiLogger().e(
        'PlayerPlaybackController: failed to dispose media player',
        error: error,
        stackTrace: stackTrace,
      );
      try {
        await player.stop();
      } catch (_) {}
    }
  }
}

abstract class _PlayerPlaybackController with Store {
  _PlayerPlaybackController({
    required this.shaderAssetService,
    required this.debug,
    required this.videoUrl,
    required this.isLocalPlayback,
  });

  final ShaderAssetService shaderAssetService;
  final PlayerDebugController debug;
  final String Function() videoUrl;
  final bool Function() isLocalPlayback;
  late final PlaybackCachePolicy cachePolicy = PlaybackCachePolicy(
    isLocalPlayback: isLocalPlayback,
    currentPlayer: () => mediaPlayer,
  );
  final PrebufferGate prebuffer = PrebufferGate();

  _OwnedPlayer? _ownedPlayer;
  Player? get mediaPlayer => _ownedPlayer?.player;
  VideoController? videoController;

  final AsyncSerialQueue _prefetchWrites = AsyncSerialQueue();
  final AsyncSerialQueue _decodeWrites = AsyncSerialQueue();
  bool _prefetchSuspendWanted = false;

  final ValueNotifier<PlayerDecodeState> decodeState =
      ValueNotifier<PlayerDecodeState>(
    PlayerDecodeState(
      mode: PlayerDecodeMode.fromStorage(),
      actualDecoderLabel: '检测中…',
    ),
  );

  bool _disposed = false;
  String? _activeVideoRenderer;
  String? _lastHwdecCurrent;
  String? _lastVideoCodec;
  bool _observingHwdecCurrent = false;
  StreamSubscription<Track>? _decodeTrackSub;
  StreamSubscription<VideoParams>? _decodeVideoParamsSub;

  bool hAenable = true;
  late String hardwareDecoder;
  bool androidEnableOpenSLES = true;
  bool autoPlay = true;
  bool playerDebugMode = false;
  int buttonSkipTime = 80;
  int arrowKeySkipTime = 10;
  bool lastEffectiveLibass = false;

  String? get activeVideoRenderer => _activeVideoRenderer;

  /// 历史记录传入的 offset
  int startOffset = 0;

  /// 当前超分辨率模式
  @observable
  SuperResolutionMode superResolutionMode = SuperResolutionMode.off;

  @observable
  double volume = -1;

  /// 手势调节时的精确音量，避免 UI 节流导致累计误差
  double preciseVolume = -1;

  @observable
  bool loading = true;
  @observable
  bool playing = false;
  @observable
  bool isBuffering = true;
  @observable
  bool completed = false;
  @observable
  Duration currentPosition = Duration.zero;
  @observable
  Duration buffer = Duration.zero;
  @observable
  Duration duration = Duration.zero;
  @observable
  double playerSpeed = 1.0;

  bool isCurrentPlayer(Player player) {
    return identical(mediaPlayer, player);
  }

  Future<Player?> _discardIfNotCurrent(_OwnedPlayer candidate) async {
    if (identical(_ownedPlayer, candidate)) {
      return candidate.player;
    }
    await candidate.dispose();
    return null;
  }

  Future<void> _cancelDebugInfo() async {
    try {
      await debug.cancel();
    } catch (_) {}
  }

  @action
  void resetForInit() {
    prebuffer.cancel();
    playing = false;
    loading = true;
    isBuffering = true;
    currentPosition = Duration.zero;
    buffer = Duration.zero;
    duration = Duration.zero;
    completed = false;
    startOffset = 0;
  }

  /// 本次会话是否从距结尾 [nearEndWatchedThreshold] 以内的位置起播。
  /// 这样的"播放完成"并非真正看完，应从头重播而非切下一集
  bool get resumedNearEnd {
    if (startOffset <= 0 || duration <= Duration.zero) {
      return false;
    }
    return Duration(seconds: startOffset) >= duration - nearEndWatchedThreshold;
  }

  /// 从头重播当前视频。[startOffset] 在重播落地后才归零，
  /// 避免自动连播在此期间抢先触发
  Future<void> restartFromBeginning() async {
    final player = mediaPlayer;
    if (player == null) {
      return;
    }
    try {
      await player.seek(Duration.zero);
      if (!isCurrentPlayer(player)) {
        return;
      }
      await player.play();
      startOffset = 0;
    } catch (e) {
      KazumiLogger()
          .w('PlayerController: failed to restart from beginning', error: e);
    }
  }

  bool get playerPlaying {
    try {
      return mediaPlayer?.state.playing ?? false;
    } catch (_) {
      return false;
    }
  }

  bool get playerBuffering {
    try {
      return mediaPlayer?.state.buffering ?? false;
    } catch (_) {
      return false;
    }
  }

  bool get playerCompleted {
    try {
      return mediaPlayer?.state.completed ?? false;
    } catch (_) {
      return false;
    }
  }

  double get playerVolume {
    try {
      return mediaPlayer?.state.volume ?? volume;
    } catch (_) {
      return volume;
    }
  }

  Duration get playerPosition {
    try {
      return mediaPlayer?.state.position ?? currentPosition;
    } catch (_) {
      return currentPosition;
    }
  }

  Duration get playerBuffer {
    try {
      return mediaPlayer?.state.buffer ?? buffer;
    } catch (_) {
      return buffer;
    }
  }

  Duration get playerDuration {
    try {
      return mediaPlayer?.state.duration ?? duration;
    } catch (_) {
      return duration;
    }
  }

  /// Android blocks network access for backgrounded apps; a prefetching
  /// demuxer then burns through ffmpeg's reconnect/segment retries and marks
  /// the stream EOF, leaving playback permanently stuck once foregrounded.
  /// Suspending zeroes the readahead window so no new requests are issued
  /// while buffered data stays available; restore values are mpv defaults,
  /// which media_kit leaves untouched. Writes are serialized and apply the
  /// latest requested state, so rapid lifecycle flips cannot reorder.
  Future<void> setPrefetchSuspended(bool suspended) async {
    if (!Platform.isAndroid) {
      return;
    }
    _prefetchSuspendWanted = suspended;
    await _prefetchWrites.run(() async {
      final wanted = _prefetchSuspendWanted;
      final player = mediaPlayer;
      if (player == null) {
        return;
      }
      try {
        final pp = player.platform as NativePlayer;
        await pp.setProperty('cache-secs', wanted ? '0' : '90');
        if (!isCurrentPlayer(player)) {
          return;
        }
        await pp.setProperty('demuxer-readahead-secs', wanted ? '0' : '1');
      } catch (e) {
        KazumiLogger().w(
          'PlayerController: failed to ${wanted ? 'suspend' : 'resume'} demuxer prefetch',
          error: e,
        );
      }
    });
  }

  Future<Player?> createVideoController(
    Map<String, String> httpHeaders,
    bool adBlockerEnabled, {
    required bool Function() canInstall,
    int offset = 0,
    VideoSourceFormat videoSourceFormat = VideoSourceFormat.auto,
    bool isLocalFileMode = false,
    bool bypassProxy = false,
    String? overrideVideoRenderer,
    PlayerDecodeMode? overrideDecodeMode,
    PlayerSubtitleStyle? initialSubtitleStyle,
    SubtitleViewportMetrics initialSubtitleViewport =
        const SubtitleViewportMetrics(),
    double initialSubtitleDelay = 0.0,
    bool prebufferEnabled = false,
    int prebufferSeconds = 0,
    bool syncPlayActive = false,
  }) async {
    prebuffer.cancel();
    startOffset = offset;
    superResolutionMode = SuperResolutionMode.fromStorageValue(
      GStorage.getSetting(SettingsKeys.defaultSuperResolutionMode),
    );
    hAenable = GStorage.getSetting(SettingsKeys.hAenable);
    androidEnableOpenSLES =
        GStorage.getSetting(SettingsKeys.androidEnableOpenSLES);
    hardwareDecoder = GStorage.getSetting(SettingsKeys.hardwareDecoder);
    autoPlay = GStorage.getSetting(SettingsKeys.autoPlay);
    playerDebugMode = GStorage.getSetting(SettingsKeys.playerDebugMode);

    final PlayerDecodeMode resolvedDecodeMode =
        overrideDecodeMode ?? PlayerDecodeMode.fromStorage();

    if (!canInstall()) {
      return null;
    }

    String? videoRenderer = overrideVideoRenderer;
    if (videoRenderer == null && Platform.isAndroid) {
      final String androidVideoRenderer =
          GStorage.getSetting(SettingsKeys.androidVideoRenderer);

      if (androidVideoRenderer == 'auto') {
        // Android 14 及以上使用基于 Vulkan 的 MPV GPU-NEXT 视频输出，着色器性能更好
        // GPU-NEXT 需要 Vulkan 1.2 支持
        // 避免 Android 13 及以下设备上部分机型 Vulkan 支持不佳导致的黑屏问题
        final int androidSdkVersion =
            await PlatformEnvironmentService.getAndroidSdkVersion();
        if (!canInstall()) {
          return null;
        }
        if (androidSdkVersion >= 34) {
          videoRenderer = 'gpu-next';
        } else {
          videoRenderer = 'gpu';
        }
      } else {
        videoRenderer = androidVideoRenderer;
      }
    }

    // mediacodec_embed cannot display software-decoded frames; switch to gpu
    // automatically when software decode is explicitly selected.
    if (videoRenderer == 'mediacodec_embed' &&
        resolvedDecodeMode == PlayerDecodeMode.software) {
      videoRenderer = 'gpu';
    }

    if (videoRenderer == 'mediacodec_embed') {
      hAenable = true;
      hardwareDecoder = 'mediacodec';
      superResolutionMode = SuperResolutionMode.off;
    }

    _activeVideoRenderer = videoRenderer;
    _lastHwdecCurrent = null;
    _lastVideoCodec = null;
    _setDecodeState(
      PlayerDecodeState(
        mode: resolvedDecodeMode,
        actualDecoderLabel: '检测中…',
      ),
    );

    final effectiveHwdec = PlayerDecodeMode.resolveMpvHwdec(
      resolvedDecodeMode,
      configuredHardwareDecoder: hardwareDecoder,
      videoRenderer: videoRenderer,
    );
    final effectiveHaEnabled = resolvedDecodeMode != PlayerDecodeMode.software;

    final bool useLibassSetting =
        GStorage.getSetting(SettingsKeys.subtitleUseLibass);
    final bool effectiveLibass =
        useLibassSetting && videoRenderer != 'mediacodec_embed';
    lastEffectiveLibass = effectiveLibass;

    if (!canInstall()) {
      return null;
    }
    final candidate = _OwnedPlayer(
      Player(
        configuration: PlayerConfiguration(
          bufferSize: cachePolicy.bufferSize,
          osc: false,
          libass: effectiveLibass,
          libassAndroidFont:
              effectiveLibass ? 'assets/fonts/MiSans-Regular.ttf' : null,
          libassAndroidFontName: effectiveLibass ? 'MiSans' : null,
          logLevel: MPVLogLevel.values[debug.playerLogLevel],
          adBlocker: adBlockerEnabled,
        ),
      ),
    );
    final player = candidate.player;
    if (!canInstall()) {
      await candidate.dispose();
      return null;
    }
    _ownedPlayer = candidate;
    // Published for out-of-route diagnostics (mpv counters read on demand).
    ActivePlayerRegistry.attach(player);
    cachePolicy.startWatching();

    try {
      debug.playerLog.clear();
      await debug.setup(
        player,
        isCurrentPlayer: isCurrentPlayer,
        playerDebugMode: playerDebugMode,
      );
      if (!isCurrentPlayer(player)) {
        return await _discardIfNotCurrent(candidate);
      }

      var pp = player.platform as NativePlayer;
      // media-kit 默认启用硬盘作为双重缓存，这可以维持大缓存的前提下减轻内存压力
      // media-kit 内部硬盘缓存目录按照 Linux 配置，这导致该功能在其他平台上被损坏
      // 该设置可以在所有平台上正确启用双重缓存
      await pp.setProperty("demuxer-cache-dir", await getPlayerTempPath());
      if (!isCurrentPlayer(player)) {
        return await _discardIfNotCurrent(candidate);
      }
      await cachePolicy.apply();
      if (!isCurrentPlayer(player)) {
        return await _discardIfNotCurrent(candidate);
      }
      await pp.setProperty("af", "scaletempo2=max-speed=8");
      if (!isCurrentPlayer(player)) {
        return await _discardIfNotCurrent(candidate);
      }
      if (Platform.isAndroid) {
        await pp.setProperty("volume-max", "100");
        if (!isCurrentPlayer(player)) {
          return await _discardIfNotCurrent(candidate);
        }
        if (androidEnableOpenSLES) {
          await pp.setProperty("ao", "opensles");
        } else {
          await pp.setProperty("ao", "audiotrack");
        }
        if (!isCurrentPlayer(player)) {
          return await _discardIfNotCurrent(candidate);
        }
      }

      if (!bypassProxy) {
        final bool proxyEnable = GStorage.getSetting(SettingsKeys.proxyEnable);
        if (proxyEnable) {
          final String proxyUrl = GStorage.getSetting(SettingsKeys.proxyUrl);
          final formattedProxy = ProxyUtils.getFormattedProxyUrl(proxyUrl);
          if (formattedProxy != null) {
            await pp.setProperty("http-proxy", formattedProxy);
            if (!isCurrentPlayer(player)) {
              return await _discardIfNotCurrent(candidate);
            }
            KazumiLogger().i('Player: HTTP 代理设置成功 $formattedProxy');
          }
        } else if (SystemProxyService.isActive) {
          final proxy = SystemProxyService.proxyFor('https');
          if (proxy != null) {
            await pp.setProperty("http-proxy", 'http://${proxy.$1}:${proxy.$2}');
            if (!isCurrentPlayer(player)) {
              return await _discardIfNotCurrent(candidate);
            }
            KazumiLogger().i('Player: 跟随系统代理 http://${proxy.$1}:${proxy.$2}');
          }
        }
      } else {
        KazumiLogger().i('Player: 局域网媒体直连，跳过 HTTP 代理');
      }

      await player.setAudioTrack(
        AudioTrack.auto(),
      );
      if (!isCurrentPlayer(player)) {
        return await _discardIfNotCurrent(candidate);
      }

      videoController ??= VideoController(
        player,
        configuration: VideoControllerConfiguration(
          vo: videoRenderer,
          enableHardwareAcceleration: effectiveHaEnabled,
          enableAndroidSurfaceProducer: false,
          hwdec: effectiveHwdec,
          androidAttachSurfaceAfterVideoParameters: false,
        ),
      );
      player.setPlaylistMode(PlaylistMode.none);
      if (!isCurrentPlayer(player)) {
        return await _discardIfNotCurrent(candidate);
      }

      bool showPlayerError = GStorage.getSetting(SettingsKeys.showPlayerError);
      player.stream.error.listen((event) {
        if (isCurrentPlayer(player)) {
          final actionableMessage = PlayerErrorMapper.toActionableMessage(
            event,
            isBuffering: playerBuffering,
          );
          if (actionableMessage != null) {
            KazumiDialog.showToast(
                message: actionableMessage, showActionButton: true);
          } else if (showPlayerError) {
            KazumiDialog.showToast(
                message: '播放器内部错误 ${event.toString()} ${videoUrl()}',
                duration: const Duration(seconds: 5),
                showActionButton: true);
          }
        }
        KazumiLogger().e('PlayerController: Player intent error ${videoUrl()}',
            error: event);
      });

      if (superResolutionMode != SuperResolutionMode.off) {
        await setShader(superResolutionMode, player: player);
        if (!isCurrentPlayer(player)) {
          return await _discardIfNotCurrent(candidate);
        }
      }

      if (videoSourceFormat == VideoSourceFormat.hls) {
        await pp.setProperty('demuxer-lavf-format', 'hls');
        if (!isCurrentPlayer(player)) {
          return await _discardIfNotCurrent(candidate);
        }
      }

      if (isLocalFileMode) {
        try {
          await pp.setProperty('sub-auto', 'no');
        } catch (e) {
          KazumiLogger().w(
            'PlayerController: failed to set sub-auto=no',
            error: e,
          );
        }
        if (!isCurrentPlayer(player)) {
          return await _discardIfNotCurrent(candidate);
        }
      }

      try {
        final subtitleStyle =
            initialSubtitleStyle ?? PlayerSubtitleStyle.fromStorage();
        await PlayerTrackController.applySubtitleStyleToNativePlayer(
          pp,
          subtitleStyle,
          viewport: initialSubtitleViewport,
          delaySeconds: initialSubtitleDelay,
          isValid: () => isCurrentPlayer(player),
        );
      } catch (e) {
        KazumiLogger().w(
          'PlayerController: failed to apply initial subtitle style',
          error: e,
        );
      }
      if (!isCurrentPlayer(player)) {
        return await _discardIfNotCurrent(candidate);
      }

      await _attachDecoderObservers(player, pp);
      if (!isCurrentPlayer(player)) {
        return await _discardIfNotCurrent(candidate);
      }

      final bool gateStart = PrebufferGate.shouldGate(
        enabled: prebufferEnabled,
        targetSeconds: prebufferSeconds,
        isLocalPlayback: isLocalPlayback(),
        autoPlay: autoPlay,
        cacheBufferSizeBytes: cachePolicy.bufferSize,
        syncPlayActive: syncPlayActive,
      );

      if (gateStart) {
        try {
          await pp.setProperty('cache', 'yes');
        } catch (e) {
          KazumiLogger().w(
            'PlayerController: failed to enable cache for prebuffer',
            error: e,
          );
        }
        if (!isCurrentPlayer(player)) {
          return await _discardIfNotCurrent(candidate);
        }
        try {
          await pp.setProperty('cache-secs', '90');
        } catch (e) {
          KazumiLogger().w(
            'PlayerController: failed to set cache-secs for prebuffer',
            error: e,
          );
        }
        if (!isCurrentPlayer(player)) {
          return await _discardIfNotCurrent(candidate);
        }
      }

      await player.open(
        Media(videoUrl(),
            start: Duration(seconds: offset), httpHeaders: httpHeaders),
        play: autoPlay && !gateStart,
      );
      if (!isCurrentPlayer(player)) {
        return await _discardIfNotCurrent(candidate);
      }

      // 音量增强：读取设置并在播放开始时应用 mpv 音频滤镜，同时保留 scaletempo2 变速保调滤镜。
      try {
        final platform = player.platform as NativePlayer;
        final boostMode = resolveAudioBoostMode();
        final boostFilter =
            audioBoostFilterFor(boostMode, resolveAudioBoostDb());
        final combinedFilter = boostFilter.isEmpty
            ? 'scaletempo2=max-speed=8'
            : 'scaletempo2=max-speed=8,$boostFilter';
        await platform.setProperty(
          'volume-max',
          kAudioBoostVolumeMaxPercent.toString(),
        );
        if (!isCurrentPlayer(player)) {
          return await _discardIfNotCurrent(candidate);
        }
        await platform.setProperty('af', combinedFilter);
      } catch (e) {
        KazumiLogger().w(
          'PlayerController: failed to apply audio boost',
          error: e,
        );
      }
      if (!isCurrentPlayer(player)) {
        return await _discardIfNotCurrent(candidate);
      }

      if (gateStart) {
        prebuffer.start(
          MediaKitPrebufferAdapter(player),
          target: Duration(seconds: prebufferSeconds),
          start: Duration(seconds: offset),
          onReleased: (reason) {
            if (!isCurrentPlayer(player) ||
                reason == PrebufferReleaseReason.cancelled) {
              return;
            }
            syncPlaybackState();
            runInAction(() {
              playing = true;
              isBuffering = false;
            });
            if (reason == PrebufferReleaseReason.hardTimeout) {
              KazumiDialog.showToast(message: '缓冲超时，已直接起播');
            }
          },
        );
      }

      unawaited(_refreshActualDecoderInfo(player));

      if (cachePolicy.networkAutomatic) {
        KazumiDialog.showToast(message: '移动数据下已自动开启低内存模式，可在播放设置中改为始终关闭');
      }

      return player;
    } catch (error, stackTrace) {
      if (identical(_ownedPlayer, candidate)) {
        prebuffer.cancel();
        cachePolicy.stopWatching();
        _ownedPlayer = null;
        videoController = null;
      }
      await candidate.dispose();
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Future<void> setShader(SuperResolutionMode mode, {Player? player}) async {
    final currentPlayer = player ?? mediaPlayer;
    if (currentPlayer == null) return;
    try {
      var pp = currentPlayer.platform as NativePlayer;
      await pp.waitForPlayerInitialization;
      await pp.waitForVideoControllerInitializationIfAttached;
      if (!identical(mediaPlayer, currentPlayer)) {
        return;
      }
      switch (mode) {
        case SuperResolutionMode.efficiency:
          await pp.command([
            'change-list',
            'glsl-shaders',
            'set',
            buildShadersAbsolutePath(
              shaderAssetService.shadersDirectory.path,
              mpvAnime4KShadersLite,
            ),
          ]);
          break;
        case SuperResolutionMode.quality:
          await pp.command([
            'change-list',
            'glsl-shaders',
            'set',
            buildShadersAbsolutePath(
              shaderAssetService.shadersDirectory.path,
              mpvAnime4KShaders,
            ),
          ]);
          break;
        case SuperResolutionMode.off:
          await pp.command(['change-list', 'glsl-shaders', 'clr', '']);
          break;
      }
      superResolutionMode = mode;
    } catch (e) {
      KazumiLogger().w('PlayerController: failed to set shader', error: e);
    }
  }

  Future<void> setPlaybackSpeed(double playerSpeed) async {
    this.playerSpeed = playerSpeed;
    try {
      mediaPlayer!.setRate(playerSpeed);
    } catch (e) {
      KazumiLogger()
          .e('PlayerController: failed to set playback speed', error: e);
    }
  }

  Future<void> setVolume(double value) async {
    updateVolume(value);
    await syncVolumeToDevice(preciseVolume >= 0 ? preciseVolume : volume);
  }

  /// 将音量增强设置实时应用到当前 mpv 实例的 `af` 滤镜（保留 scaletempo2 变速保调）；
  /// 若播放器尚未初始化则安全跳过。返回 `true` 表示已即时应用，`false` 表示将于下次起播时生效。
  Future<bool> applyAudioBoost({
    AudioBoostMode? mode,
    double? customDb,
  }) async {
    final player = mediaPlayer;
    if (player == null) {
      return false;
    }
    try {
      final platform = player.platform as NativePlayer;
      final resolvedMode = mode ?? resolveAudioBoostMode();
      final resolvedDb = customDb ?? resolveAudioBoostDb();
      final boostFilter = audioBoostFilterFor(resolvedMode, resolvedDb);
      final combinedFilter = boostFilter.isEmpty
          ? 'scaletempo2=max-speed=8'
          : 'scaletempo2=max-speed=8,$boostFilter';
      await platform.setProperty(
        'volume-max',
        kAudioBoostVolumeMaxPercent.toString(),
      );
      if (!isCurrentPlayer(player)) {
        return false;
      }
      await platform.setProperty('af', combinedFilter);
      return true;
    } catch (e) {
      KazumiLogger().w(
        'PlayerController: failed to apply audio boost at runtime',
        error: e,
      );
      return false;
    }
  }

  @action
  void updateVolume(double value) {
    value = value.clamp(0.0, 100.0);
    preciseVolume = value;
    if (volume.toInt() == value.toInt()) {
      return;
    }
    volume = value;
  }

  /// 外部来源（硬件键、系统面板等）变更音量时同步，并清除手势缓存
  @action
  void applyExternalVolume(double value) {
    value = value.clamp(0.0, 100.0);
    preciseVolume = -1;
    volume = value;
  }

  void invalidatePreciseVolume() {
    preciseVolume = -1;
  }

  Future<void> syncVolumeToDevice([double? value]) async {
    final vol = (value ?? volume).clamp(0.0, 100.0);
    try {
      if (isDesktop()) {
        await mediaPlayer!.setVolume(vol);
      } else {
        await FlutterVolumeController.setVolume(vol / 100);
      }
    } catch (_) {}
  }

  @action
  void syncPlaybackState() {
    final player = mediaPlayer;
    if (player == null) return;

    final PlayerState state;
    try {
      state = player.state;
    } catch (_) {
      return;
    }
    if (playing != state.playing) {
      playing = state.playing;
    }
    if (isBuffering != state.buffering) {
      isBuffering = state.buffering;
    }
    if (currentPosition != state.position) {
      currentPosition = state.position;
    }
    if (buffer != state.buffer) {
      buffer = state.buffer;
    }
    if (duration != state.duration) {
      duration = state.duration;
    }
    if (completed != state.completed) {
      completed = state.completed;
    }
  }

  Future<void> playOrPause({
    required Future<void> Function() pause,
    required Future<void> Function() play,
  }) async {
    if (playerPlaying) {
      await pause();
    } else {
      await play();
    }
  }

  Future<void> _attachDecoderObservers(Player player, NativePlayer pp) async {
    await _detachDecoderObservers(player: null);
    if (!isCurrentPlayer(player)) {
      return;
    }
    try {
      await pp.observeProperty('hwdec-current', (value) async {
        if (!isCurrentPlayer(player)) {
          return;
        }
        _lastHwdecCurrent = value;
        _updateDecodeLabelFromCache();
      });
      _observingHwdecCurrent = true;
    } catch (e) {
      KazumiLogger().w(
        'PlayerPlaybackController: failed to observe hwdec-current',
        error: e,
      );
    }

    _decodeTrackSub = player.stream.track.listen((track) {
      if (!isCurrentPlayer(player)) {
        return;
      }
      final codec = track.video.codec?.trim();
      if (codec != null && codec.isNotEmpty) {
        _lastVideoCodec = codec;
        _updateDecodeLabelFromCache();
      }
    });

    _decodeVideoParamsSub = player.stream.videoParams.listen((params) {
      if (!isCurrentPlayer(player)) {
        return;
      }
      if ((params.w ?? 0) > 0 && (params.h ?? 0) > 0) {
        unawaited(_refreshActualDecoderInfo(player));
      }
    });
  }

  Future<void> _detachDecoderObservers({Player? player}) async {
    final trackSub = _decodeTrackSub;
    final paramsSub = _decodeVideoParamsSub;
    _decodeTrackSub = null;
    _decodeVideoParamsSub = null;
    await trackSub?.cancel();
    await paramsSub?.cancel();

    if (_observingHwdecCurrent && player != null) {
      _observingHwdecCurrent = false;
      final platform = player.platform;
      if (platform is NativePlayer) {
        try {
          await platform.unobserveProperty('hwdec-current');
        } catch (_) {}
      }
    } else {
      _observingHwdecCurrent = false;
    }
  }

  void _setDecodeState(PlayerDecodeState next) {
    if (!_disposed && decodeState.value != next) {
      decodeState.value = next;
    }
  }

  void _updateDecodeLabelFromCache() {
    final hasFrame = debug.playerWidth > 0 && debug.playerHeight > 0;
    final label = formatActualDecoderLabel(
      hwdecCurrent: _lastHwdecCurrent,
      videoCodec: _lastVideoCodec,
      hasVideoFrame: hasFrame,
    );
    _setDecodeState(decodeState.value.copyWith(actualDecoderLabel: label));
  }

  Future<void> _refreshActualDecoderInfo(Player player) async {
    if (!isCurrentPlayer(player)) {
      return;
    }
    final platform = player.platform;
    if (platform is! NativePlayer) {
      return;
    }
    try {
      final hw = await platform.getProperty('hwdec-current');
      if (!isCurrentPlayer(player)) {
        return;
      }
      _lastHwdecCurrent = hw;
      var codec = player.state.track.video.codec?.trim() ?? '';
      if (codec.isEmpty) {
        codec = (await platform.getProperty('video-format')).trim();
      }
      if (!isCurrentPlayer(player)) {
        return;
      }
      if (codec.isNotEmpty) {
        _lastVideoCodec = codec;
      }
      _updateDecodeLabelFromCache();
    } catch (_) {}
  }

  /// Applies [mode] at runtime without recreating [Player].
  /// Returns `true` when applied in-place, or `false` when caller must perform
  /// a seamless rebuild (e.g. Android `mediacodec_embed` -> software).
  Future<bool> setDecodeModeRuntime(PlayerDecodeMode mode) async {
    await PlayerDecodeMode.saveToStorage(mode);
    final player = mediaPlayer;
    if (player == null) {
      _setDecodeState(decodeState.value.copyWith(mode: mode));
      return true;
    }

    if (Platform.isAndroid &&
        _activeVideoRenderer == 'mediacodec_embed' &&
        mode == PlayerDecodeMode.software) {
      _setDecodeState(decodeState.value.copyWith(mode: mode));
      return false;
    }

    var applied = false;
    await _decodeWrites.run(() async {
      if (!isCurrentPlayer(player)) {
        return;
      }
      final platform = player.platform;
      if (platform is! NativePlayer) {
        return;
      }
      _setDecodeState(
        decodeState.value.copyWith(
          mode: mode,
          switching: true,
        ),
      );
      final targetHwdec = PlayerDecodeMode.resolveMpvHwdec(
        mode,
        configuredHardwareDecoder: hardwareDecoder,
        videoRenderer: _activeVideoRenderer,
      );
      try {
        await platform.setProperty('hwdec', targetHwdec);
        applied = true;
        await Future<void>.delayed(const Duration(milliseconds: 220));
        if (isCurrentPlayer(player)) {
          await _refreshActualDecoderInfo(player);
        }
      } catch (e) {
        KazumiLogger().w(
          'PlayerPlaybackController: runtime hwdec switch to $targetHwdec failed',
          error: e,
        );
        applied = false;
      } finally {
        if (isCurrentPlayer(player)) {
          _setDecodeState(
            decodeState.value.copyWith(
              mode: mode,
              switching: false,
            ),
          );
        }
      }
    });
    return applied;
  }

  /// Replaces the playing media source on the existing [Player] instance
  /// without tearing down [Player] or [VideoController].
  Future<bool> switchMediaInPlace({
    required String mediaUrl,
    required Map<String, String> httpHeaders,
    required Duration position,
    required bool play,
    VideoSourceFormat videoSourceFormat = VideoSourceFormat.auto,
  }) async {
    prebuffer.cancel();
    final player = mediaPlayer;
    if (player == null) {
      return false;
    }
    try {
      final platform = player.platform;
      if (platform is NativePlayer) {
        await platform.setProperty(
          'demuxer-lavf-format',
          videoSourceFormat == VideoSourceFormat.hls ? 'hls' : '',
        );
      }
      if (!isCurrentPlayer(player)) {
        return false;
      }
      await player.open(
        Media(
          mediaUrl,
          start: position > Duration.zero ? position : null,
          httpHeaders: httpHeaders,
        ),
        play: play,
      );
      if (!isCurrentPlayer(player)) {
        return false;
      }
      unawaited(_refreshActualDecoderInfo(player));
      return true;
    } catch (e) {
      KazumiLogger().w(
        'PlayerPlaybackController: in-place media switch failed',
        error: e,
      );
      return false;
    }
  }

  Future<void> stop() async {
    prebuffer.cancel();
    cachePolicy.stopWatching();
    final ownedPlayer = _ownedPlayer;
    await _detachDecoderObservers(player: ownedPlayer?.player);
    if (ownedPlayer != null) {
      ActivePlayerRegistry.detach(ownedPlayer.player);
    }
    _ownedPlayer = null;
    videoController = null;
    _activeVideoRenderer = null;
    _lastHwdecCurrent = null;
    _lastVideoCodec = null;
    playing = false;
    loading = true;
    // media_kit stops playback as part of disposal before releasing native
    // resources. Debug subscriptions can be cancelled concurrently.
    await Future.wait([
      ownedPlayer?.dispose() ?? Future<void>.value(),
      _cancelDebugInfo(),
    ]);
  }

  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    prebuffer.cancel();
    decodeState.dispose();
  }

  Future<Uint8List?> screenshotPng() async {
    final player = mediaPlayer;
    if (player == null) {
      return null;
    }
    // Encode the captured frame natively; PlayerState dimensions may be stale.
    return player.safeScreenshot(format: 'image/png');
  }
}
