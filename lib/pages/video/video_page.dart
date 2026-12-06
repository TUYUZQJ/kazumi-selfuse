import 'dart:async';

import 'package:canvas_danmaku/models/danmaku_content_item.dart';
import 'package:flutter/material.dart';
import 'package:flutter_mobx/flutter_mobx.dart';
import 'package:mobx/mobx.dart' as mobx;
import 'package:path/path.dart' as p;
import 'package:screen_brightness_platform_interface/screen_brightness_platform_interface.dart';
import 'package:window_manager/window_manager.dart';

import 'package:kazumi/bean/appbar/drag_to_move_bar.dart' as dtb;
import 'package:kazumi/bean/dialog/adaptive_bottom_sheet.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/widget/android_caption_bar_padding.dart';
import 'package:kazumi/bean/widget/embedded_native_control_area.dart';
import 'package:kazumi/bean/widget/loading_indicator.dart';
import 'package:kazumi/bean/widget/media_error_widget.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/navigation.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/pages/download/download_episode_sheet.dart';
import 'package:kazumi/pages/history/history_controller.dart';
import 'package:kazumi/pages/local/local_history_controller.dart';
import 'package:kazumi/pages/player/episode_comments_sheet.dart';
import 'package:kazumi/pages/player/player_controller.dart';
import 'package:kazumi/pages/player/player_item.dart';
import 'package:kazumi/pages/video/episode_selection_panel.dart';
import 'package:kazumi/pages/video/player_content_tabs.dart';
import 'package:kazumi/pages/video/video_controller.dart';
import 'package:kazumi/pages/video/video_playback_args.dart';
import 'package:kazumi/pages/video/video_page_layout.dart';
import 'package:kazumi/pages/video/video_side_panel.dart';
import 'package:kazumi/pages/video/video_system_bars.dart';
import 'package:kazumi/services/player/pip_utils.dart';
import 'package:kazumi/services/player/timed_shutdown_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/device.dart';

class VideoPage extends StatefulWidget {
  const VideoPage({
    super.key,
    required this.args,
    required this.playerController,
    required this.videoPageController,
    required this.historyController,
    required this.downloadController,
    required this.localHistoryController,
  });

  final VideoPlaybackArgs args;
  final PlayerController playerController;
  final VideoPageController videoPageController;
  final HistoryController historyController;
  final DownloadController downloadController;
  final LocalHistoryController localHistoryController;

  @override
  State<VideoPage> createState() => _VideoPageState();
}

class _VideoPageState extends State<VideoPage>
    with SingleTickerProviderStateMixin, WindowListener {
  PlayerController get playerController => widget.playerController;
  VideoPageController get videoPageController => widget.videoPageController;
  bool _didInitializePlayback = false;
  bool _isExiting = false;
  bool _didFlushLocalHistory = false;
  bool _didFlushJellyfinStopped = false;
  HistoryController get historyController => widget.historyController;
  DownloadController get downloadController => widget.downloadController;
  LocalHistoryController get localHistoryController =>
      widget.localHistoryController;
  late bool playResume;
  bool showDebugLog = false;
  List<String> webviewLogLines = [];
  StreamSubscription<String>? _logSubscription;
  final FocusNode keyboardFocus =
      FocusNode(debugLabel: 'Video player shortcut scope');

  final _episodePanelKey = GlobalKey<EpisodeSelectionPanelState>();
  final _sidePanelKey = GlobalKey<VideoSidePanelState>();
  late TabController tabController;

  late final bool disableAnimations;

  StreamSubscription<SyncPlayChatMessage>? _syncChatSubscription;
  late final mobx.ReactionDisposer _pipModeListener;
  LocalHistoryEntry? _desktopPipEntry;
  late ModalRoute<Object?> _route;
  VoidCallback? _cancelPendingRouteInit;

  static const Duration _offlinePlayerInitDelay = Duration(milliseconds: 400);

  /// 等待路由推入转场动画结束后再启动原生播放器初始化，避免 300ms 滑动/淡入
  /// 动画与 libmpv/Texture 初始化争抢 UI 线程导致掉帧，同时保留 [minDelay] 下限
  /// 避免与播放器首帧/桌面端 SMTC 初始化竞态。
  void _runAfterRouteTransition(
    Future<void> Function() action, {
    Duration minDelay = Duration.zero,
  }) {
    final startedAt = DateTime.now();
    final animation = _route.animation;
    var cancelled = false;
    Timer? delayTimer;
    Timer? fallbackTimer;
    AnimationStatusListener? statusListener;

    void scheduleAction() {
      if (cancelled || !mounted || _isExiting) return;
      final currentStatus = animation?.status;
      if (currentStatus == AnimationStatus.reverse ||
          currentStatus == AnimationStatus.dismissed) {
        return;
      }
      final remaining = minDelay - DateTime.now().difference(startedAt);
      if (remaining > Duration.zero) {
        delayTimer = Timer(remaining, () {
          if (cancelled || !mounted || _isExiting) return;
          final status = animation?.status;
          if (status == AnimationStatus.reverse ||
              status == AnimationStatus.dismissed) {
            return;
          }
          _cancelPendingRouteInit = null;
          unawaited(action());
        });
      } else {
        _cancelPendingRouteInit = null;
        unawaited(action());
      }
    }

    void cancelAll() {
      cancelled = true;
      delayTimer?.cancel();
      fallbackTimer?.cancel();
      if (statusListener != null && animation != null) {
        animation.removeStatusListener(statusListener);
      }
    }

    _cancelPendingRouteInit = cancelAll;

    if (animation == null || animation.isCompleted) {
      WidgetsBinding.instance.addPostFrameCallback((_) => scheduleAction());
      return;
    }

    var triggered = false;
    void trigger() {
      if (triggered || cancelled) return;
      triggered = true;
      fallbackTimer?.cancel();
      if (statusListener != null) {
        animation.removeStatusListener(statusListener);
      }
      scheduleAction();
    }

    statusListener = (AnimationStatus status) {
      if (status == AnimationStatus.completed) {
        trigger();
      }
    };
    animation.addStatusListener(statusListener);
    fallbackTimer = Timer(const Duration(milliseconds: 350), trigger);
  }

  @override
  void initState() {
    super.initState();
    videoPageController.applyPlaybackArgs(widget.args);
    windowManager.addListener(this);

    tabController = TabController(length: 2, vsync: this);

    playResume = GStorage.getSetting(SettingsKeys.playResume);
    disableAnimations =
        GStorage.getSetting(SettingsKeys.playerDisableAnimations);
    _pipModeListener = mobx.reaction<bool>(
      (_) => videoPageController.isPip,
      _syncDesktopPipHistory,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInitializePlayback) {
      return;
    }
    _didInitializePlayback = true;
    _route = ModalRoute.of(context)!;
    closeOnExternalNavigation(_route);
    videoPageController.fullscreen.attach(_route);
    if (isDesktop()) {
      unawaited(videoPageController.fullscreen
          .initializeDesktop(windowManager.isFullScreen));
    }
    _initializePlayback();
  }

  void _initializePlayback() {
    if (videoPageController.isLocalFileMode) {
      _initLocalFileMode();
      return;
    }
    if (videoPageController.isJellyfinMode) {
      _initJellyfinMode();
      return;
    }
    if (videoPageController.isOfflineMode) {
      _initOfflineMode();
    } else {
      _initOnlineMode();
    }

    _syncChatSubscription =
        playerController.syncplay.chatStream.listen((event) {
      final localUsername =
          playerController.syncplay.syncplayController?.username ?? '';
      final String displayText = '${event.username}：${event.message}';

      if (playerController.danmaku.danmakuOn &&
          event.username != localUsername &&
          event.fromRemote) {
        playerController.danmaku.canvasController.addDanmaku(
          DanmakuContentItem(
            displayText,
            color: Colors.orange,
            isColorful: true,
            type: DanmakuItemType.bottom,
            extra: DateTime.now().millisecondsSinceEpoch,
          ),
        );
      }
    });
  }

  void _initLocalFileMode() {
    final uri = videoPageController.localFileUri;
    final filePath = videoPageController.localFilePath;
    final existing = (uri != null && uri.isNotEmpty)
        ? localHistoryController.findBySource(uri, filePath: filePath)
        : null;
    var offset = videoPageController.historyOffset;
    if (offset == 0 && playResume && existing != null) {
      offset = existing.lastPosition.inSeconds;
    }
    videoPageController.historyOffset = offset;

    playerController.tracks.onExternalSubtitleChanged = (subtitlePath) {
      final currentUri = videoPageController.localFileUri;
      if (currentUri == null || currentUri.isEmpty) {
        return;
      }
      unawaited(localHistoryController.updateLastSubtitle(
        uri: currentUri,
        filePath: videoPageController.localFilePath,
        subtitlePath: subtitlePath,
      ));
    };
    playerController.tracks.onAutoSubtitleMounted = (mountedPath) {
      if (!mounted) return;
      KazumiDialog.showToast(
        message: '已自动挂载字幕：${p.basename(mountedPath)}',
      );
    };

    if (uri != null && uri.isNotEmpty) {
      unawaited(localHistoryController.recordPlayback(
        uri: uri,
        title: videoPageController.title,
        filePath: filePath,
        isContentUri: videoPageController.localFileIsContentUri,
        position: existing != null
            ? existing.lastPosition
            : Duration(seconds: videoPageController.historyOffset),
        duration: existing?.duration ?? Duration.zero,
      ));
    }

    _runAfterRouteTransition(
      () async {
        await changeEpisode(
          1,
          currentRoad: 0,
          offset: videoPageController.historyOffset,
        );
      },
      minDelay: const Duration(milliseconds: 200),
    );
  }

  void _flushLocalHistory() {
    if (_didFlushLocalHistory || !videoPageController.isLocalFileMode) {
      return;
    }
    _didFlushLocalHistory = true;
    final uri = videoPageController.localFileUri;
    if (uri == null || uri.isEmpty) {
      return;
    }
    final position = playerController.playback.playerPosition;
    final duration = playerController.playback.playerDuration;
    if (duration <= Duration.zero && position <= Duration.zero) {
      return;
    }
    final effectivePosition =
        position <= Duration.zero && videoPageController.historyOffset > 0
            ? Duration(seconds: videoPageController.historyOffset)
            : position;
    final activeSubtitle = playerController.tracks.activeExternalSubtitlePath;
    unawaited(localHistoryController.recordPlayback(
      uri: uri,
      title: videoPageController.title,
      filePath: videoPageController.localFilePath,
      isContentUri: videoPageController.localFileIsContentUri,
      position: effectivePosition,
      duration: duration,
      lastSubtitlePath: activeSubtitle,
      updateSubtitlePath: activeSubtitle != null,
    ));
  }

  void _initJellyfinMode() {
    playerController.tracks.onAutoSubtitleMounted = (mountedPath) {
      if (!mounted) return;
      final label =
          playerController.tracks.labelForExternalSubtitle(mountedPath);
      KazumiDialog.showToast(
        message: '已自动挂载字幕：$label',
      );
    };
    if (videoPageController.roadList.isNotEmpty) {
      _revealCurrentEpisode();
    }

    _runAfterRouteTransition(
      () async {
        await changeEpisode(
          videoPageController.selectedEpisode.episode,
          currentRoad: 0,
          offset: -1,
        );
      },
      minDelay: const Duration(milliseconds: 150),
    );
  }

  void _flushJellyfinStopped() {
    if (_didFlushJellyfinStopped || !videoPageController.isJellyfinMode) {
      return;
    }
    _didFlushJellyfinStopped = true;
    final position = playerController.playback.playerPosition;
    final effectivePosition =
        position <= Duration.zero && videoPageController.historyOffset > 0
            ? Duration(seconds: videoPageController.historyOffset)
            : position;
    videoPageController.flushJellyfinStopped(position: effectivePosition);
  }

  void _initOfflineMode() {
    final identity = videoPageController.currentHistoryIdentity;
    videoPageController.historyOffset = identity == null
        ? 0
        : videoPageController.getHistoryOffsetFor(identity);
    _revealCurrentEpisode();

    final initialEpisode = videoPageController.selectedEpisode.episode;
    final initialRoad = videoPageController.selectedEpisode.road;
    final initialOffset = videoPageController.historyOffset;

    _runAfterRouteTransition(
      () => changeEpisode(
        initialEpisode,
        currentRoad: initialRoad,
        offset: initialOffset,
      ),
      minDelay: _offlinePlayerInitDelay,
    );
  }

  void _initOnlineMode() {
    videoPageController.historyOffset = 0;

    var progress = historyController.lastWatching(
        videoPageController.bangumiItem,
        videoPageController.currentPlugin.name);
    if (progress != null) {
      if (videoPageController.roadList.length > progress.road) {
        if (videoPageController.roadList[progress.road].data.length >=
            progress.episode) {
          videoPageController.resetEpisodeState(
            episode: progress.episode,
            road: progress.road,
          );
          if (playResume) {
            videoPageController.historyOffset = progress.progress.inSeconds;
          }
        }
      }
    }
    _revealCurrentEpisode();

    _logSubscription = videoPageController.logStream.listen((log) {
      if (!mounted) return;
      webviewLogLines.add(log);
      if (webviewLogLines.length > 100) {
        webviewLogLines.removeAt(0);
      }
      // 调试日志面板未打开时只缓存不触发整页 setState 重建。
      if (showDebugLog) {
        setState(() {});
      }
    });

    final initialEpisode = videoPageController.selectedEpisode.episode;
    final initialRoad = videoPageController.selectedEpisode.road;
    final initialOffset = videoPageController.historyOffset;

    _runAfterRouteTransition(() async {
      await changeEpisode(
        initialEpisode,
        currentRoad: initialRoad,
        offset: initialOffset,
      );
    });
  }

  @override
  void dispose() {
    _cancelPendingRouteInit?.call();
    _cancelPendingRouteInit = null;
    _flushLocalHistory();
    _flushJellyfinStopped();
    playerController.tracks.onExternalSubtitleChanged = null;
    playerController.tracks.onAutoSubtitleMounted = null;
    clearExternalNavigationMark(_route);
    try {
      windowManager.removeListener(this);
    } catch (_) {}
    try {
      _syncChatSubscription?.cancel();
    } catch (_) {}
    try {
      _logSubscription?.cancel();
    } catch (_) {}
    _pipModeListener();
    _desktopPipEntry?.remove();
    _desktopPipEntry = null;
    if (!isDesktop()) {
      try {
        ScreenBrightnessPlatform.instance.resetApplicationScreenBrightness();
      } catch (_) {}
    }
    unawaited(videoPageController.fullscreen.close());
    keyboardFocus.dispose();
    tabController.dispose();
    TimedShutdownService().cancel();
    super.dispose();
  }

  @override
  void onWindowEnterFullScreen() {
    videoPageController.fullscreen.onDesktopFullscreenChanged(true);
  }

  @override
  void onWindowLeaveFullScreen() {
    videoPageController.fullscreen.onDesktopFullscreenChanged(false);
  }

  void _toggleDebugConsole() {
    setState(() {
      showDebugLog = !showDebugLog;
    });
  }

  Future<void> changeEpisode(int episode,
      {int currentRoad = 0, int offset = 0}) async {
    _cancelPendingRouteInit?.call();
    _cancelPendingRouteInit = null;
    if (!mounted || _isExiting) {
      return;
    }
    setState(() {
      webviewLogLines.clear();
      showDebugLog = false;
    });
    await videoPageController.changeEpisode(episode,
        currentRoad: currentRoad,
        offset: offset,
        playerController: playerController);
  }

  void _revealCurrentEpisode() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _episodePanelKey.currentState?.revealCurrentEpisode();
    });
  }

  void _toggleSidePanel() => _sidePanelKey.currentState?.toggle();

  void _closeSidePanel() => _sidePanelKey.currentState?.close();

  // Only desktop PiP participates in local navigation.
  void _syncDesktopPipHistory(bool isPip) {
    if (!isDesktop()) return;
    if (isPip && _desktopPipEntry == null) {
      _desktopPipEntry = LocalHistoryEntry(
        impliesAppBarDismissal: false,
        onRemove: () {
          _desktopPipEntry = null;
          if (videoPageController.isPip) {
            videoPageController.isPip = false;
            unawaited(PipUtils.exitDesktopPIPWindow());
          }
        },
      );
      ModalRoute.of(context)!.addLocalHistoryEntry(_desktopPipEntry!);
    } else if (!isPip) {
      _desktopPipEntry?.remove();
      _desktopPipEntry = null;
    }
  }

  void _onBackPressed() {
    unawaited(Navigator.of(context).maybePop());
  }

  void pauseForTimedShutdown() {
    if (playerController.playback.playing) {
      playerController.pause();
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) {
          _cancelPendingRouteInit?.call();
          _cancelPendingRouteInit = null;
          videoPageController.cancelAutomaticDanmakuLoad();
          _flushLocalHistory();
          _flushJellyfinStopped();
          setState(() => _isExiting = true);
          playerController.beginShutdown();
        }
      },
      child: Observer(builder: (context) {
        final bool isPip = videoPageController.isPip;
        final bool hidePanels = videoPageController.isLocalFileMode ||
            (videoPageController.isJellyfinMode &&
                videoPageController.roadList.isEmpty);
        return VideoSystemBars(
          fullscreen: videoPageController.isFullscreen,
          isPip: isPip,
          child: Scaffold(
            body: VideoPageLayout(
              fullscreen: videoPageController.isFullscreen,
              isPip: isPip,
              playerBuilder: (context, layout) => ColoredBox(
                color: Colors.black,
                child: Focus(
                  focusNode: keyboardFocus,
                  autofocus: true,
                  // Cleanup resets loading while the route is still visible.
                  child: _isExiting
                      ? const SizedBox.expand()
                      : Observer(builder: (_) => _buildPlayerBody(layout)),
                ),
              ),
              tabsBuilder: hidePanels
                  ? null
                  : (_) => videoPageController.isJellyfinMode
                      ? _buildJellyfinPanelBody()
                      : _buildTabBody(),
              sidePanelBuilder: hidePanels
                  ? null
                  : (_) => VideoSidePanel(
                      key: _sidePanelKey,
                      fullscreen: videoPageController.isFullscreen,
                      disableAnimations: disableAnimations,
                      onOpened: _revealCurrentEpisode,
                      onClosed: keyboardFocus.requestFocus,
                      child: videoPageController.isJellyfinMode
                          ? _buildJellyfinPanelBody(onClose: _closeSidePanel)
                          : _buildTabBody(onClose: _closeSidePanel),
                    ),
            ),
          ),
        );
      }),
    );
  }

  Widget _buildPlayerBody(VideoPlayerLayout layout) {
    final bool playerLoading = playerController.playback.loading;
    final bool isLoading = videoPageController.loading || playerLoading;
    final String? errorMessage = videoPageController.errorMessage;
    final bool showFallbackOverlay = isLoading || errorMessage != null;
    return Stack(
      children: [
        if (showFallbackOverlay)
          Positioned.fill(
            child: Stack(
              children: [
                Positioned.fill(
                  child: (isLoading && showDebugLog)
                      ? ColoredBox(
                          color: Colors.black,
                          child: ListView.builder(
                            padding: const EdgeInsets.fromLTRB(16, 48, 16, 12),
                            itemCount: webviewLogLines.length,
                            itemBuilder: (context, index) {
                              return Text(
                                webviewLogLines[index],
                                style: const TextStyle(
                                  color: Colors.white,
                                ),
                                textAlign: TextAlign.center,
                              );
                            },
                          ),
                        )
                      : ColoredBox(
                          color: Colors.black,
                          child: errorMessage != null
                              ? MediaErrorWidget(
                                  title: '暂时无法播放',
                                  errMsg: errorMessage,
                                  icon: Icons.videocam_off_outlined,
                                )
                              : Center(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      LoadingIndicator(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .tertiaryContainer,
                                      ),
                                      const SizedBox(height: 10),
                                      Text(
                                        videoPageController.isLocalFileMode
                                            ? '本地视频加载中'
                                            : videoPageController.isJellyfinMode
                                                ? (videoPageController.loading
                                                    ? 'Jellyfin 媒体信息加载中'
                                                    : '媒体连接成功，播放器加载中')
                                                : (videoPageController.loading
                                                    ? '视频资源解析中'
                                                    : '视频资源解析成功, 播放器加载中'),
                                        style: const TextStyle(
                                          color: Colors.white,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                        ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: AndroidCaptionBarTopPadding(
                    enabled: videoPageController.isFullscreen &&
                        !videoPageController.isPip,
                    child: EmbeddedNativeControlArea(
                      requireOffset: !videoPageController.isFullscreen,
                      child: Row(
                        children: [
                          IconButton(
                            icon: const Icon(Icons.arrow_back,
                                color: Colors.white),
                            onPressed: _onBackPressed,
                          ),
                          const Expanded(
                              child: dtb.DragToMoveArea(
                                  child: SizedBox(height: 40))),
                          IconButton(
                            icon: const Icon(Icons.refresh_outlined,
                                color: Colors.white),
                            onPressed: () {
                              changeEpisode(
                                videoPageController.selectedEpisode.episode,
                                currentRoad:
                                    videoPageController.selectedEpisode.road,
                                offset: videoPageController.isLocalFileMode
                                    ? videoPageController.historyOffset
                                    : (videoPageController.isJellyfinMode
                                        ? playerController
                                            .playback.playerPosition.inSeconds
                                        : 0),
                              );
                            },
                          ),
                          if (layout.hasSidePanel)
                            IconButton(
                              onPressed: _toggleSidePanel,
                              icon: const Icon(
                                Icons.menu_open_rounded,
                                color: Colors.white,
                              ),
                            ),
                          if (videoPageController.hasBangumiContext)
                            IconButton(
                              icon: Icon(
                                  showDebugLog
                                      ? Icons.bug_report
                                      : Icons.bug_report_outlined,
                                  color: Colors.white),
                              onPressed: _toggleDebugConsole,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        Positioned.fill(
          child: (playerLoading || errorMessage != null)
              ? const SizedBox.shrink()
              : PlayerItem(
                  fillsWindow: layout.fillsWindow,
                  playerController: playerController,
                  videoPageController: videoPageController,
                  onToggleSidePanel:
                      layout.hasSidePanel ? _toggleSidePanel : null,
                  changeEpisode: changeEpisode,
                  onBackPressed: _onBackPressed,
                  keyboardFocus: keyboardFocus,
                  disableAnimations: disableAnimations,
                  pauseForTimedShutdown: pauseForTimedShutdown,
                ),
        ),
      ],
    );
  }

  Widget get episodePanel => Observer(builder: (context) {
        final downloads = <String, DownloadEpisode>{};
        if (!videoPageController.isOfflineMode &&
            videoPageController.hasBangumiContext) {
          for (final record in downloadController.records) {
            if (record.bangumiId != videoPageController.bangumiItem.id ||
                record.pluginName != videoPageController.currentPlugin.name) {
              continue;
            }
            for (final episode in record.episodes.values) {
              if (episode.episodePageUrl.isNotEmpty) {
                downloads[episode.episodePageUrl] = episode;
              } else if (episode.road >= 0 &&
                  episode.road < videoPageController.roadList.length) {
                // Older records have no URL; only match within their own road.
                final urls = videoPageController.roadList[episode.road].data;
                if (episode.episodeNumber > 0 &&
                    episode.episodeNumber <= urls.length) {
                  downloads[urls[episode.episodeNumber - 1]] = episode;
                }
              }
            }
          }
        }
        return EpisodeSelectionPanel(
          key: _episodePanelKey,
          title: videoPageController.title,
          roads: videoPageController.roadList,
          selectedRoad: videoPageController.selectedEpisode.road,
          selectedEpisode: videoPageController.selectedEpisode.episode,
          downloads: downloads,
          isOffline: videoPageController.isOfflineMode,
          onEpisodeSelected: (episode, road) {
            if (episode == videoPageController.selectedEpisode.episode &&
                road == videoPageController.selectedEpisode.road) {
              return;
            }
            _closeSidePanel();
            changeEpisode(
              episode,
              currentRoad: road,
              offset: videoPageController.isJellyfinMode ? -1 : 0,
            );
          },
          onDownload: videoPageController.hasBangumiContext
              ? (road) => showAdaptiveBottomSheet<void>(
                    context: context,
                    builder: (context) => DownloadEpisodeSheet(
                      road: road,
                      videoPageController: videoPageController,
                    ),
                  )
              : null,
        );
      });

  Widget _buildJellyfinPanelBody({VoidCallback? onClose}) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    Widget body = ColoredBox(
      color: colors.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (onClose != null)
            Material(
              color: colors.surface,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 12, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '分集列表',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: colors.onSurface,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filledTonal(
                      tooltip: '关闭面板',
                      onPressed: onClose,
                      style: IconButton.styleFrom(
                        minimumSize: const Size(40, 40),
                        tapTargetSize: MaterialTapTargetSize.padded,
                        backgroundColor: colors.surfaceContainer,
                        foregroundColor: colors.onSurfaceVariant,
                      ),
                      icon: const Icon(Icons.close_rounded, size: 20),
                    ),
                  ],
                ),
              ),
            ),
          Expanded(child: episodePanel),
        ],
      ),
    );
    if (disableAnimations) {
      final child = body;
      body = Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child,
        ),
      );
    }
    return body;
  }

  Widget _buildTabBody({VoidCallback? onClose}) {
    final colors = Theme.of(context).colorScheme;

    Widget body = ColoredBox(
      color: colors.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PlayerContentTabs(
            controller: tabController,
            onEpisodesSelected: _revealCurrentEpisode,
            onClose: onClose,
          ),
          Expanded(
            child: TabBarView(
              controller: tabController,
              children: [
                episodePanel,
                Observer(
                  builder: (_) => EpisodeCommentsSheet(
                    episode: videoPageController.commentsEpisode,
                    selection: videoPageController.selectedEpisode,
                    videoPageController: videoPageController,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    if (disableAnimations) {
      final child = body;
      body = Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child,
        ),
      );
    }
    return body;
  }
}
