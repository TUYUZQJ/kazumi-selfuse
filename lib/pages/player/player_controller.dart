import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import 'package:media_kit/media_kit.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/services/player/external_playback_launcher.dart';
import 'package:kazumi/pages/player/controller/player_audio_preference.dart';
import 'package:kazumi/pages/player/controller/player_danmaku_controller.dart';
import 'package:kazumi/pages/player/controller/player_debug_controller.dart';
import 'package:kazumi/pages/player/controller/player_decode_mode.dart';
import 'package:kazumi/pages/player/controller/player_models.dart';
import 'package:kazumi/pages/player/controller/player_seek_controller.dart';
import 'package:kazumi/pages/player/controller/player_aspect_ratio.dart';
import 'package:kazumi/pages/player/controller/player_panel_controller.dart';
import 'package:kazumi/pages/player/controller/player_playback_controller.dart';
import 'package:kazumi/pages/player/controller/player_super_resolution.dart';
import 'package:kazumi/pages/player/controller/player_syncplay_controller.dart';
import 'package:kazumi/pages/player/controller/player_screenshot_controller.dart';
import 'package:kazumi/pages/player/controller/player_track_controller.dart';
import 'package:kazumi/repositories/danmaku_source_memory_repository.dart';
import 'package:kazumi/repositories/playback_memory_repository.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/shaders/shader_asset_service.dart';
import 'package:kazumi/services/video_source/video_source_format.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/services/player/audio_controller.dart';
import 'package:kazumi/utils/async_session.dart';
import 'package:kazumi/utils/audio_boost.dart';
import 'package:kazumi/utils/device.dart';

export 'package:kazumi/pages/player/controller/player_models.dart';

class PlayerController implements Disposable {
  PlayerController(
    this.shaderAssetService,
    DownloadController downloadController,
    this.audioController,
    this.playbackMemoryRepository,
    this.danmakuSourceMemoryRepository,
  ) {
    tracks = PlayerTrackController(memoryRepository: playbackMemoryRepository);
    danmaku = PlayerDanmakuController(
      isLocalPlayback: () => isLocalPlayback,
      downloadController: downloadController,
      memoryRepository: danmakuSourceMemoryRepository,
    );
  }

  final ShaderAssetService shaderAssetService;
  final AudioController audioController;
  final IPlaybackMemoryRepository playbackMemoryRepository;
  final IDanmakuSourceMemoryRepository danmakuSourceMemoryRepository;
  final AsyncSessionOwner _initializations = AsyncSessionOwner();
  Future<void>? _shutdownFuture;
  final PlayerPanelController panel = PlayerPanelController();
  final PlayerScreenshotController screenshots = PlayerScreenshotController();
  final PlayerDebugController debug = PlayerDebugController();
  late final PlayerTrackController tracks;
  PlaybackInitParams? _lastInitParams;

  late final PlayerDanmakuController danmaku;
  late final PlayerPlaybackController playback = PlayerPlaybackController(
    shaderAssetService: shaderAssetService,
    debug: debug,
    videoUrl: () => videoUrl,
    isLocalPlayback: () => isLocalPlayback,
  );
  late final PlayerSyncPlayController syncplay = PlayerSyncPlayController(
    bangumiId: () => bangumiId,
    currentEpisode: () => currentEpisode,
    currentRoad: () => currentRoad,
    playing: () => playback.playing,
    currentPosition: () => playback.currentPosition,
    playerPosition: () => playback.playerPosition,
    duration: () => playback.duration,
    pause: pause,
    play: play,
    seek: seek,
  );
  late final PlayerSeekController seeking = PlayerSeekController(
    playback: playback,
    danmaku: danmaku,
    pause: pause,
    play: play,
    onSeekCompleted: _onSeekCompleted,
  );
  late final ExternalPlaybackLauncher externalPlayback =
      ExternalPlaybackLauncher(
    videoUrl: () => videoUrl,
    referer: () => referer,
  );

  late int bangumiId;
  late int currentEpisode;
  late int currentDanmakuEpisodeNumber;
  late int currentRoad;
  late String referer;
  String? coverUrl;
  String videoUrl = '';
  String _bangumiName = '';
  String _episodeTitle = '';
  bool isLocalPlayback = false;
  bool isLocalFileMode = false;
  Timer? hideVolumeUITimer;
  Timer? _volumeGestureSyncTimer;
  double? _pendingGestureVolume;

  bool muted = false;
  double _preMuteVolume = 100;

  Future<void> toggleMute() async {
    if (!muted && playback.volume > 0) {
      _preMuteVolume = playback.volume;
      muted = true;
      _persistMuteState();
      await setVolume(0);
    } else {
      muted = false;
      _persistMuteState();
      await setVolume(_preMuteVolume > 0 ? _preMuteVolume : 100);
    }
  }

  void _persistMuteState() {
    if (!isDesktop()) {
      return;
    }
    unawaited(GStorage.putSetting<bool>(SettingsKeys.playerMuted, muted));
  }

  /// 在音量被主动调高（手势 / 按键 / 滚轮）时退出静音状态。
  void _clearMuteIfNeeded(double value) {
    if (muted && value > 0) {
      muted = false;
      _persistMuteState();
    }
  }

  void setVolumeDuringGesture(double value) {
    _pendingGestureVolume = value.clamp(0.0, 100.0);
    playback.updateVolume(_pendingGestureVolume!);
    _volumeGestureSyncTimer?.cancel();
    _volumeGestureSyncTimer = Timer(const Duration(milliseconds: 80), () {
      final vol = _pendingGestureVolume;
      if (vol == null) {
        return;
      }
      unawaited(playback.syncVolumeToDevice(vol));
    });
  }

  Future<void> finishVolumeGesture() async {
    _volumeGestureSyncTimer?.cancel();
    _volumeGestureSyncTimer = null;
    final vol = _pendingGestureVolume;
    _pendingGestureVolume = null;
    if (vol != null) {
      playback.volume = vol;
    }
    playback.invalidatePreciseVolume();
    await playback.syncVolumeToDevice(vol);
    final resolved = vol ?? playback.volume;
    _clearMuteIfNeeded(resolved);
    _persistDesktopVolume(resolved);
  }

  void _persistDesktopVolume(double value) {
    if (!isDesktop()) {
      return;
    }
    if (muted) {
      return;
    }
    final clamped = value.clamp(0.0, 100.0);
    final stored = GStorage.getSetting(SettingsKeys.defaultVolume);
    if (stored.round() == clamped.round()) {
      return;
    }
    unawaited(GStorage.putSetting<double>(SettingsKeys.defaultVolume, clamped));
  }

  /// Describes [videoUrl], not the episode the page may still be resolving.
  String get mediaTitle {
    final episode =
        _episodeTitle.isNotEmpty ? _episodeTitle : '第 $currentEpisode 集';
    return _bangumiName.isEmpty ? episode : '$_bangumiName · $episode';
  }

  Future<bool> init(
    PlaybackInitParams params, {
    String? overrideVideoRenderer,
    PlayerDecodeMode? overrideDecodeMode,
    PlayerTrackSnapshot? restoreTrackSnapshot,
  }) async {
    if (_initializations.isClosed) {
      return false;
    }
    final initialization = _initializations.begin();
    _lastInitParams = params;

    videoUrl = params.videoUrl;
    _bangumiName = params.bangumiName ?? '';
    _episodeTitle = params.episodeTitle.trim();
    isLocalPlayback = params.isLocalPlayback;
    isLocalFileMode = params.isLocalFileMode;
    bangumiId = params.bangumiId;
    currentEpisode = params.episode;
    currentDanmakuEpisodeNumber = params.danmakuEpisodeNumber;
    currentRoad = params.currentRoad;
    referer = params.referer;

    KazumiLogger().i(
        'PlayerController: ${params.isLocalPlayback ? "local" : "online"} playback, url: ${params.videoUrl}');

    playback.resetForInit();
    debug.playerLogLevel = GStorage.getSetting(SettingsKeys.playerLogLevel);
    playback.playerSpeed = GStorage.getSetting(SettingsKeys.defaultPlaySpeed);
    panel.aspectRatioMode = PlayerAspectRatio.fromStorageValue(
      GStorage.getSetting(SettingsKeys.defaultAspectRatioType),
    );

    playback.buttonSkipTime = GStorage.getSetting(SettingsKeys.buttonSkipTime);
    playback.arrowKeySkipTime =
        GStorage.getSetting(SettingsKeys.arrowKeySkipTime);
    try {
      await _releasePlaybackResources();
    } catch (_) {}
    if (initialization.isStale) {
      return false;
    }

    final initialSubtitleConfig = restoreTrackSnapshot != null
        ? (
            style: restoreTrackSnapshot.subtitleStyle,
            delaySeconds: restoreTrackSnapshot.subtitleDelaySeconds,
          )
        : tracks.resolveInitialSubtitleConfig(params.memoryContext);

    final prebufferEnabled =
        GStorage.tryGetSetting<bool>(SettingsKeys.prebufferEnabled);
    final prebufferSeconds =
        GStorage.tryGetSetting<int>(SettingsKeys.prebufferSeconds);

    final Player? player;
    try {
      player = await playback.createVideoController(
        params.httpHeaders,
        params.adBlockerEnabled,
        canInstall: () => initialization.isActive,
        offset: params.offset,
        videoSourceFormat: params.videoSourceFormat,
        isLocalFileMode: params.isLocalFileMode,
        bypassProxy: params.bypassProxy,
        overrideVideoRenderer: overrideVideoRenderer,
        overrideDecodeMode: overrideDecodeMode,
        initialSubtitleStyle: initialSubtitleConfig.style,
        initialSubtitleViewport: tracks.viewportMetrics,
        initialSubtitleDelay: initialSubtitleConfig.delaySeconds,
        prebufferEnabled: prebufferEnabled,
        prebufferSeconds: prebufferSeconds,
        syncPlayActive: syncplay.hasSession,
      );
    } catch (e) {
      if (initialization.isStale) {
        return false;
      }
      playback.loading = false;
      KazumiLogger()
          .e('PlayerController: failed to initialize video', error: e);
      return false;
    }
    if (player == null || !_ownsInitialization(initialization, player)) {
      return false;
    }

    tracks.attach(
      player,
      effectiveLibass: playback.lastEffectiveLibass,
      initialExternalSubtitles: params.initialExternalSubtitles,
      initialExternalSubtitleTitles: params.initialExternalSubtitleTitles,
      externalSubtitleMeta: params.externalSubtitleMeta,
      audioTrackHints: params.audioTrackHints,
      originalLanguage: params.originalLanguage,
      memoryContext: params.memoryContext,
      restoreSnapshot: restoreTrackSnapshot,
    );

    if (isDesktop()) {
      final freshStart = playback.volume == -1;
      if (freshStart) {
        muted = GStorage.getSetting(SettingsKeys.playerMuted);
        final remembered = GStorage.getSetting(SettingsKeys.defaultVolume);
        _preMuteVolume = remembered > 0 ? remembered : 100;
        playback.volume = muted ? 0 : remembered;
      }
      await setVolume(playback.volume);
      if (!_ownsInitialization(initialization, player)) {
        return false;
      }
    } else {
      await FlutterVolumeController.getVolume().then((value) {
        playback.volume = (value ?? 0.0) * 100;
      });
      if (!_ownsInitialization(initialization, player)) {
        return false;
      }

      await FlutterVolumeController.updateShowSystemUI(false);
      if (!_ownsInitialization(initialization, player)) {
        await FlutterVolumeController.updateShowSystemUI(true);
        return false;
      }

      FlutterVolumeController.addListener((volume) {
        if (player == null || !_ownsInitialization(initialization, player)) {
          return;
        }
        if (panel.volumeSeeking) {
          return;
        }
        playback.applyExternalVolume(volume * 100);
        if (!Platform.isAndroid && !panel.volumeSeeking) {
          panel.showVolume = true;
          hideVolumeUITimer?.cancel();
          hideVolumeUITimer = Timer(const Duration(seconds: 1), () {
            panel.showVolume = false;
            hideVolumeUITimer = null;
          });
        }
      }, category: AudioSessionCategory.playback, emitOnStart: false);
      if (!_ownsInitialization(initialization, player)) {
        return false;
      }
    }
    await setPlaybackSpeed(playback.playerSpeed);
    if (!_ownsInitialization(initialization, player)) {
      return false;
    }
    KazumiLogger().i('PlayerController: video initialized');
    playback.loading = false;

    coverUrl = params.coverUrl;

    if (syncplay.syncplayController?.isConnected ?? false) {
      if (syncplay.syncplayController!.currentFileName !=
          "$bangumiId[$currentEpisode]") {
        setSyncPlayPlayingBangumi(
            forceSyncPlaying: true, forceSyncPosition: 0.0);
      }
    }
    return true;
  }

  bool _ownsInitialization(AsyncSession initialization, Player player) {
    return initialization.isActive && playback.isCurrentPlayer(player);
  }

  Future<void> setShader(SuperResolutionMode mode, {Player? player}) async {
    await playback.setShader(
      mode,
      player: player,
    );
  }

  /// Switches video decoding mode (`自动 / 硬解 / 软解`).
  /// Prefers instant runtime `hwdec` property switching on libmpv; falls back
  /// to a seamless position/track-preserving rebuild only when the active
  /// renderer (e.g. Android `mediacodec_embed`) cannot accept software frames.
  Future<PlayerDecodeState> setDecodeMode(PlayerDecodeMode mode) async {
    final appliedInPlace = await playback.setDecodeModeRuntime(mode);
    if (appliedInPlace) {
      return playback.decodeState.value;
    }

    final lastParams = _lastInitParams;
    if (lastParams == null) {
      return playback.decodeState.value;
    }

    final savedPosition = playback.playerPosition;
    final wasPlaying = playback.playerPlaying;
    final savedRate = playback.playerSpeed;
    final trackSnapshot = tracks.captureSnapshot();

    final rebuilt = await init(
      lastParams.copyWith(offset: savedPosition.inSeconds),
      overrideVideoRenderer:
          mode == PlayerDecodeMode.software ? 'gpu' : null,
      overrideDecodeMode: mode,
      restoreTrackSnapshot: trackSnapshot,
    );
    if (rebuilt) {
      if ((savedRate - playback.playerSpeed).abs() > 0.001) {
        await setPlaybackSpeed(savedRate);
      }
      if (!wasPlaying && (playback.playerPlaying || playback.prebuffer.active)) {
        await pause(enableSync: false);
      }
    }
    return playback.decodeState.value;
  }

  /// Switches the active media stream (e.g. Jellyfin transcode tier) while
  /// reusing the existing [Player] and [VideoController] instance.
  Future<bool> switchMediaInPlace({
    required String nextVideoUrl,
    required Map<String, String> httpHeaders,
    VideoSourceFormat videoSourceFormat = VideoSourceFormat.auto,
    List<String>? externalSubtitles,
    Map<String, String>? externalSubtitleTitles,
    Map<String, ExternalSubtitleMeta>? externalSubtitleMeta,
    List<PlayerAudioTrackHint>? audioTrackHints,
    String? originalLanguage,
  }) async {
    final player = playback.mediaPlayer;
    if (player == null) {
      return false;
    }
    final savedPosition = playback.playerPosition;
    final wasPlaying = playback.playerPlaying;
    final savedRate = playback.playerSpeed;
    final snapshot = tracks.captureSnapshot();
    final lastParams = _lastInitParams;

    videoUrl = nextVideoUrl;
    if (lastParams != null) {
      _lastInitParams = lastParams.copyWith(
        videoUrl: nextVideoUrl,
        offset: savedPosition.inSeconds,
        videoSourceFormat: videoSourceFormat,
        httpHeaders: httpHeaders,
        initialExternalSubtitles: externalSubtitles,
        initialExternalSubtitleTitles: externalSubtitleTitles,
        externalSubtitleMeta: externalSubtitleMeta,
        audioTrackHints: audioTrackHints,
        originalLanguage: originalLanguage,
      );
    }

    final ok = await playback.switchMediaInPlace(
      mediaUrl: nextVideoUrl,
      httpHeaders: httpHeaders,
      position: savedPosition,
      play: wasPlaying,
      videoSourceFormat: videoSourceFormat,
    );
    if (!ok || !playback.isCurrentPlayer(player)) {
      return false;
    }

    tracks.attach(
      player,
      effectiveLibass: playback.lastEffectiveLibass,
      initialExternalSubtitles:
          externalSubtitles ?? lastParams?.initialExternalSubtitles ?? const [],
      initialExternalSubtitleTitles: externalSubtitleTitles ??
          lastParams?.initialExternalSubtitleTitles ??
          const {},
      externalSubtitleMeta:
          externalSubtitleMeta ?? lastParams?.externalSubtitleMeta ?? const {},
      audioTrackHints:
          audioTrackHints ?? lastParams?.audioTrackHints ?? const [],
      originalLanguage: originalLanguage ?? lastParams?.originalLanguage,
      memoryContext: lastParams?.memoryContext,
      restoreSnapshot: snapshot,
    );

    if ((savedRate - 1.0).abs() > 0.001) {
      await setPlaybackSpeed(savedRate);
    }
    return true;
  }

  Future<void> setPlaybackSpeed(double playerSpeed) async {
    await playback.setPlaybackSpeed(playerSpeed);
    try {
      updateDanmakuSpeed();
    } catch (_) {}
  }

  void updateDanmakuSpeed() {
    danmaku.updateDanmakuSpeed(playback.playerSpeed);
  }

  Future<void> setVolume(double value) async {
    await playback.setVolume(value);
    _clearMuteIfNeeded(value);
    _persistDesktopVolume(value);
  }

  /// 将音量增强档位及增益实时应用到当前播放实例（未起播时安全回退为下次播放生效）。
  Future<bool> applyAudioBoost({
    AudioBoostMode? mode,
    double? customDb,
  }) =>
      playback.applyAudioBoost(mode: mode, customDb: customDb);

  void syncPlaybackState() {
    playback.syncPlaybackState();
  }

  Future<void> playOrPause() async {
    await playback.playOrPause(pause: pause, play: play);
  }

  Future<void> seek(Duration duration, {bool enableSync = true}) {
    if (playback.prebuffer.active) {
      playback.prebuffer.cancel();
    }
    return seeking.seekTo(duration, enableSync: enableSync);
  }

  Future<void> seekBy(Duration offset, {bool enableSync = true}) {
    if (playback.prebuffer.active) {
      playback.prebuffer.cancel();
    }
    return seeking.seekBy(offset, enableSync: enableSync);
  }

  Future<void> _onSeekCompleted(bool enableSync) async {
    if (syncplay.hasSession) {
      setSyncPlayCurrentPosition();
      if (enableSync) {
        await requestSyncPlaySync(doSeek: true);
      }
    }
  }

  Future<void> pause({bool enableSync = true}) async {
    if (playback.prebuffer.active) {
      playback.prebuffer.cancel();
    }
    final player = playback.mediaPlayer;
    if (player == null) return;
    danmaku.canvasController.pause();
    try {
      await player.pause();
    } catch (_) {
      return;
    }
    playback.playing = false;
    if (syncplay.hasSession) {
      setSyncPlayCurrentPosition();
      if (enableSync) {
        await requestSyncPlaySync();
      }
    }
  }

  Future<void> play({bool enableSync = true}) async {
    final player = playback.mediaPlayer;
    if (player == null) return;
    if (playback.prebuffer.active) {
      playback.prebuffer.cancel();
    }
    danmaku.canvasController.resume();
    try {
      await player.play();
    } catch (_) {
      return;
    }
    playback.playing = true;
    if (syncplay.hasSession) {
      setSyncPlayCurrentPosition();
      if (enableSync) {
        await requestSyncPlaySync();
      }
    }
  }

  @override
  void dispose() {
    beginShutdown();
    tracks.dispose();
    playback.dispose();
  }

  /// Starts the idempotent player shutdown without blocking route navigation.
  ///
  /// Native media and audio-session cleanup may finish after the route is
  /// removed. Immediate ownership detachment happens synchronously before this
  /// method returns.
  void beginShutdown() {
    _initializations.close();
    if (_shutdownFuture != null) {
      return;
    }
    screenshots.dispose();
    final shutdown = _shutdownResources();
    _shutdownFuture = shutdown;
    unawaited(
      shutdown.catchError((Object error, StackTrace stackTrace) {
        KazumiLogger().e(
          'PlayerController: failed to dispose asynchronously',
          error: error,
          stackTrace: stackTrace,
        );
      }),
    );
  }

  Future<void> _shutdownResources() async {
    await Future.wait([
      _releasePlaybackResources(),
      syncplay.dispose(),
    ]);
  }

  Future<void> _releasePlaybackResources() async {
    hideVolumeUITimer?.cancel();
    _volumeGestureSyncTimer?.cancel();
    FlutterVolumeController.removeListener();
    await Future.wait([
      audioController.deactivate(),
      tracks.detach(),
      playback.stop(),
      _restoreSystemVolumeUi(),
    ]);
  }

  Future<void> _restoreSystemVolumeUi() async {
    try {
      await FlutterVolumeController.updateShowSystemUI(true);
    } catch (error, stackTrace) {
      KazumiLogger().w(
        'PlayerController: failed to restore the system volume UI',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> stop() async {
    _initializations.cancel();
    await _releasePlaybackResources();
  }

  Future<Uint8List?> screenshotPng() => playback.screenshotPng();

  Future<bool> loadExternalSubtitle(String filePath, {String? title}) =>
      tracks.loadExternalSubtitle(filePath, title: title);

  void setButtonForwardTime(int time) {
    playback.buttonSkipTime = time;
    GStorage.putSetting(SettingsKeys.buttonSkipTime, time);
  }

  void setArrowKeyForwardTime(int time) {
    playback.arrowKeySkipTime = time;
    GStorage.putSetting(SettingsKeys.arrowKeySkipTime, time);
  }

  Future<void> launchExternalPlayer() async {
    await externalPlayback.launch();
  }

  Future<void> createSyncPlayRoom(
      String room,
      String username,
      Future<void> Function(int episode, {int currentRoad, int offset})
          changeEpisode) async {
    await syncplay.createRoom(
      room,
      username,
      changeEpisode,
    );
  }

  void setSyncPlayCurrentPosition(
      {bool? forceSyncPlaying, double? forceSyncPosition}) {
    syncplay.setCurrentPosition(
      forceSyncPlaying: forceSyncPlaying,
      forceSyncPosition: forceSyncPosition,
    );
  }

  Future<void> setSyncPlayPlayingBangumi(
      {bool? forceSyncPlaying, double? forceSyncPosition}) async {
    await syncplay.setPlayingBangumi(
      forceSyncPlaying: forceSyncPlaying,
      forceSyncPosition: forceSyncPosition,
    );
  }

  Future<void> requestSyncPlaySync({bool? doSeek}) async {
    await syncplay.requestSync(doSeek: doSeek);
  }

  Future<void> sendSyncPlayChatMessage(String message) async {
    await syncplay.sendChatMessage(message);
  }

  Future<void> exitSyncPlayRoom() async {
    await syncplay.exitRoom();
  }
}
