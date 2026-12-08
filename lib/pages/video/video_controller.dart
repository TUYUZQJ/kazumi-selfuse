import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/modules/player/playback_memory_models.dart';
import 'package:kazumi/modules/roads/road_module.dart';
import 'package:kazumi/pages/player/controller/jellyfin_danmaku_matcher.dart';
import 'package:kazumi/pages/player/controller/player_audio_preference.dart';
import 'package:kazumi/pages/player/controller/player_danmaku_controller.dart';
import 'package:kazumi/pages/video/video_playback_args.dart';
import 'package:kazumi/plugins/plugins.dart';
import 'package:kazumi/pages/history/history_controller.dart';
import 'package:kazumi/pages/player/player_controller.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/modules/history/history_module.dart';
import 'package:kazumi/repositories/download_repository.dart';
import 'package:kazumi/services/download/download_manager.dart';
import 'package:kazumi/services/jellyfin/jellyfin_exception.dart';
import 'package:kazumi/services/jellyfin/jellyfin_playback_reporter.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/local/local_subtitle_service.dart';
import 'package:kazumi/services/video_source/services.dart';
import 'package:kazumi/services/video_source/video_source_format.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:mobx/mobx.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/modules/bangumi/episode_item.dart';
import 'package:kazumi/modules/comments/comment_item.dart';
import 'package:kazumi/modules/comments/comment_response.dart';
import 'package:kazumi/navigation.dart';
import 'package:kazumi/request/apis/bangumi_api.dart';
import 'package:kazumi/request/clients/danmaku_client.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/dandan_credentials.dart';
import 'package:kazumi/utils/episode_url.dart';
import 'package:kazumi/utils/http_headers.dart';
import 'package:kazumi/utils/media.dart';
import 'package:kazumi/utils/async_session.dart';
import 'package:kazumi/services/platform/display_mode_service.dart';
import 'package:kazumi/pages/video/video_fullscreen_controller.dart';

part 'video_controller.g.dart';

class VideoPageController = _VideoPageController with _$VideoPageController;

class JellyfinTranscodeState {
  const JellyfinTranscodeState({
    this.isTranscoding = false,
    this.quality = JellyfinTranscodeQuality.auto,
    this.switching = false,
  });

  final bool isTranscoding;
  final JellyfinTranscodeQuality quality;
  final bool switching;

  JellyfinTranscodeState copyWith({
    bool? isTranscoding,
    JellyfinTranscodeQuality? quality,
    bool? switching,
  }) {
    return JellyfinTranscodeState(
      isTranscoding: isTranscoding ?? this.isTranscoding,
      quality: quality ?? this.quality,
      switching: switching ?? this.switching,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is JellyfinTranscodeState &&
        other.isTranscoding == isTranscoding &&
        other.quality == quality &&
        other.switching == switching;
  }

  @override
  int get hashCode => Object.hash(isTranscoding, quality, switching);
}

class VideoEpisodeSelection {
  const VideoEpisodeSelection({
    required this.episode,
    required this.road,
  });

  final int episode;
  final int road;

  @override
  bool operator ==(Object other) {
    return other is VideoEpisodeSelection &&
        other.episode == episode &&
        other.road == road;
  }

  @override
  int get hashCode => Object.hash(episode, road);

  @override
  String toString() {
    return 'VideoEpisodeSelection(episode: $episode, road: $road)';
  }
}

abstract class _VideoPageController with Store implements Disposable {
  _VideoPageController(
    this.historyController,
    this.downloadRepository,
    this.downloadManager,
    this.jellyfinService,
    this.jellyfinPlaybackReporter,
  );

  late BangumiItem bangumiItem;
  EpisodeInfo episodeInfo = EpisodeInfo.fromTemplate();

  @observable
  var episodeCommentsList = ObservableList<EpisodeCommentItem>();

  // Resolution state machine: [_beginEpisodeSwitch] enters the loading state;
  // [_finishLoading] and [_failLoading] are the only terminal transitions.
  // [_errorMessage] is non-null only in the failed state.
  @readonly
  bool _loading = true;

  @readonly
  String? _errorMessage;

  @observable
  VideoEpisodeSelection selectedEpisode =
      const VideoEpisodeSelection(episode: 1, road: 0);

  @observable
  VideoEpisodeSelection? playingEpisode;

  @observable
  int commentsEpisode = 1;

  @action
  void resetEpisodeState({int episode = 1, int road = 0}) {
    final selection = VideoEpisodeSelection(episode: episode, road: road);
    selectedEpisode = selection;
    playingEpisode = null;
    commentsEpisode = commentEpisodeForSelection(selection);
  }

  VideoEpisodeSelection get playbackEpisode =>
      playingEpisode ?? selectedEpisode;

  final fullscreen = VideoFullscreenController(
    applyFullscreen: DisplayModeService.applyVideoFullscreen,
  );

  bool get isFullscreen => fullscreen.isFullscreen;

  @observable
  bool isCommentsAscending = false;

  // Playback, automatic danmaku loading, and comment loading have separate
  // owners. Manual danmaku selection can cancel auto danmaku without touching
  // playback; comment refreshes never cancel playback.
  final AsyncSessionOwner _playbackSessions = AsyncSessionOwner();
  final AsyncSessionOwner _danmakuSessions = AsyncSessionOwner();
  final AsyncSessionOwner _commentSessions = AsyncSessionOwner();
  CancelToken? _danmakuCancelToken;

  @observable
  bool isPip = false;

  @observable
  int historyOffset = 0;

  @observable
  bool isOfflineMode = false;

  bool isLocalFileMode = false;
  LocalFileVideoPlaybackArgs? _localFileArgs;

  bool isJellyfinMode = false;
  JellyfinVideoPlaybackArgs? _jellyfinArgs;
  JellyfinPlaybackSession? _activeJellyfinSession;
  bool _jellyfinHasObservedPlaybackPosition = false;
  bool _jellyfinExplicitSeekOccurred = false;
  Duration? _pendingJellyfinSeekTarget;

  final ValueNotifier<JellyfinTranscodeState> jellyfinTranscodeState =
      ValueNotifier<JellyfinTranscodeState>(const JellyfinTranscodeState());

  JellyfinPlaybackSession? get activeJellyfinSession => _activeJellyfinSession;

  bool get isJellyfinTranscoding =>
      isJellyfinMode && jellyfinTranscodeState.value.isTranscoding;

  JellyfinTranscodeQuality get jellyfinTranscodeQuality =>
      jellyfinTranscodeState.value.quality;

  JellyfinPlayableItem? get currentJellyfinItem {
    final episodes = _jellyfinArgs?.episodes;
    if (episodes == null || episodes.isEmpty) {
      return null;
    }
    final index = selectedEpisode.episode - 1;
    if (index < 0 || index >= episodes.length) {
      return null;
    }
    return episodes[index];
  }

  bool get hasBangumiContext => !isLocalFileMode && !isJellyfinMode;

  /// 是否支持弹幕能力（在线番剧、离线番剧及 Jellyfin 均支持，纯本地文件除外）。
  bool get supportsDanmaku => !isLocalFileMode;

  /// 当前正在播放的 Jellyfin 弹幕匹配目标元数据。
  JellyfinDanmakuTarget? get currentJellyfinDanmakuTarget {
    if (!isJellyfinMode) {
      return null;
    }
    final item = currentJellyfinItem;
    if (item == null) {
      return null;
    }
    return JellyfinDanmakuTarget.fromPlayableItem(
      item,
      fallbackSeriesTitle: title,
      fallbackSeriesId: _jellyfinArgs?.seriesId,
      fallbackEpisodeIndex: selectedEpisode.episode,
    );
  }
  bool get hasNextOrPrevEpisode => !isLocalFileMode && roadList.isNotEmpty;
  String? get localFileUri => _localFileArgs?.uri;
  String? get localFilePath => _localFileArgs?.filePath;
  bool get localFileIsContentUri => _localFileArgs?.isContentUri ?? false;
  String? get localPreferredSubtitlePath =>
      _localFileArgs?.preferredSubtitlePath;

  String get displayBarTitle {
    if (isLocalFileMode) {
      return title.isNotEmpty ? ' $title' : ' 本地视频';
    }
    if (isJellyfinMode) {
      final item = currentJellyfinItem;
      if (item != null && item.displayBarTitle.isNotEmpty) {
        return ' ${item.displayBarTitle}';
      }
      return title.isNotEmpty ? ' $title' : ' Jellyfin';
    }
    if (roadList.isNotEmpty &&
        selectedEpisode.road >= 0 &&
        selectedEpisode.road < roadList.length &&
        selectedEpisode.episode > 0 &&
        selectedEpisode.episode <=
            roadList[selectedEpisode.road].identifier.length) {
      return ' $title [${roadList[selectedEpisode.road].identifier[selectedEpisode.episode - 1]}]';
    }
    return ' $title';
  }

  PlaybackHistoryIdentity? _playbackHistoryIdentity;
  final Map<int, DownloadEpisode> _offlineEpisodesByNumber = {};
  final Map<int, int> _offlineDisplayRoadToOriginalRoad = {};
  final Map<int, int> _offlineOriginalRoadToDisplayRoad = {};

  /// Title reported by the video source; may differ from [bangumiItem]'s.
  String title = '';

  String src = '';

  @observable
  var roadList = ObservableList<Road>();

  late Plugin currentPlugin;

  String _offlinePluginName = '';

  final HistoryController historyController;
  final IDownloadRepository downloadRepository;
  final IDownloadManager downloadManager;
  final JellyfinService jellyfinService;
  final JellyfinPlaybackReporter jellyfinPlaybackReporter;

  WebViewVideoSourceService? _videoSourceService;

  final StreamController<String> _logStreamController =
      StreamController<String>.broadcast();

  Stream<String> get logStream => _logStreamController.stream;

  StreamSubscription<String>? _logSubscription;

  /// Applies the route arguments exactly once, from [VideoPage.initState].
  @action
  void applyPlaybackArgs(VideoPlaybackArgs args) {
    switch (args) {
      case OnlineVideoPlaybackArgs():
        bangumiItem = args.bangumiItem;
        currentPlugin = args.plugin;
        title = args.title;
        src = args.src;
        roadList.clear();
        roadList.addAll(args.roads);
      case OfflineVideoPlaybackArgs():
        _initForOfflinePlayback(
          bangumiItem: args.bangumiItem,
          pluginName: args.pluginName,
          episodeNumber: args.episodeNumber,
          road: args.road,
          downloadedEpisodes: args.downloadedEpisodes,
        );
      case LocalFileVideoPlaybackArgs():
        _initForLocalFilePlayback(args);
      case JellyfinVideoPlaybackArgs():
        _initForJellyfinPlayback(args);
    }
  }

  void _initForJellyfinPlayback(JellyfinVideoPlaybackArgs args) {
    isJellyfinMode = true;
    isLocalFileMode = false;
    isOfflineMode = false;
    _jellyfinArgs = args;
    _activeJellyfinSession = null;
    _jellyfinHasObservedPlaybackPosition = false;
    _jellyfinExplicitSeekOccurred = false;
    _pendingJellyfinSeekTarget = null;
    jellyfinTranscodeState.value = const JellyfinTranscodeState();
    title = args.seriesTitle;
    src = '';
    _loading = true;
    _errorMessage = null;
    roadList.clear();
    if (args.episodes.length > 1) {
      roadList.add(
        Road(
          name: 'Jellyfin',
          data: args.episodes.map((e) => e.itemId).toList(growable: false),
          identifier:
              args.episodes.map((e) => e.episodeLabel).toList(growable: false),
        ),
      );
    }
    final initialIndex = args.episodes.isEmpty
        ? 0
        : args.initialEpisodeIndex.clamp(0, args.episodes.length - 1);
    selectedEpisode = VideoEpisodeSelection(
      episode: initialIndex + 1,
      road: 0,
    );
    playingEpisode = null;
    commentsEpisode = 1;
    _playbackHistoryIdentity = null;
    historyOffset = 0;
    KazumiLogger().i(
      'VideoPageController: initialized for Jellyfin playback, title=${args.seriesTitle}, episodes=${args.episodes.length}, initialIndex=$initialIndex',
    );
  }

  void _initForLocalFilePlayback(LocalFileVideoPlaybackArgs args) {
    isLocalFileMode = true;
    isOfflineMode = false;
    _localFileArgs = args;
    title = args.title;
    src = args.uri;
    _loading = false;
    _errorMessage = null;
    roadList.clear();
    selectedEpisode = const VideoEpisodeSelection(episode: 1, road: 0);
    playingEpisode = null;
    commentsEpisode = 1;
    _playbackHistoryIdentity = null;
    historyOffset = args.initialOffset;
    KazumiLogger().i(
      'VideoPageController: initialized for local file playback, title=${args.title}, uri=${args.uri}',
    );
  }

  @action
  void _initForOfflinePlayback({
    required BangumiItem bangumiItem,
    required String pluginName,
    required int episodeNumber,
    required int road,
    required List<DownloadEpisode> downloadedEpisodes,
  }) {
    this.bangumiItem = bangumiItem;
    _offlinePluginName = pluginName;
    title =
        bangumiItem.nameCn.isNotEmpty ? bangumiItem.nameCn : bangumiItem.name;
    isOfflineMode = true;
    _loading = false;

    _buildOfflineRoadList(downloadedEpisodes);

    final target = _findOfflineEpisodeByNumber(
      episodeNumber,
      preferredOriginalRoad: road,
    );
    final selected = VideoEpisodeSelection(
      episode: target?.listIndex ?? 1,
      road: target?.roadIndex ?? 0,
    );
    selectedEpisode = selected;
    playingEpisode = null;
    commentsEpisode = commentEpisodeForSelection(selected);
    final resolvedEpisode = _resolveOfflineEpisode(
      selected.episode,
      road: selected.road,
    );
    if (resolvedEpisode != null) {
      _setOfflineHistoryIdentity(resolvedEpisode);
    } else {
      _playbackHistoryIdentity = null;
    }
    KazumiLogger().i(
        'VideoPageController: initialized for offline playback, episode $episodeNumber (position: ${selected.episode})');
  }

  void _buildOfflineRoadList(List<DownloadEpisode> episodes) {
    final snapshot = buildOfflineRoadListSnapshot(episodes);
    roadList.clear();
    roadList.addAll(snapshot.roads);
    _offlineEpisodesByNumber.clear();
    _offlineEpisodesByNumber.addAll(snapshot.episodesByNumber);
    _offlineDisplayRoadToOriginalRoad.clear();
    _offlineDisplayRoadToOriginalRoad
        .addAll(snapshot.displayRoadToOriginalRoad);
    _offlineOriginalRoadToDisplayRoad.clear();
    _offlineOriginalRoadToDisplayRoad
        .addAll(snapshot.originalRoadToDisplayRoad);
  }

  String get offlinePluginName => _offlinePluginName;

  PlaybackHistoryIdentity? get currentHistoryIdentity =>
      _playbackHistoryIdentity;

  ({int listIndex, int roadIndex})? _findOfflineEpisodeByNumber(
    int episodeNumber, {
    required int preferredOriginalRoad,
  }) {
    if (episodeNumber <= 0 || roadList.isEmpty) {
      return null;
    }
    final preferredDisplayRoad =
        _offlineOriginalRoadToDisplayRoad[preferredOriginalRoad];
    final roadIndices = <int>[
      if (preferredDisplayRoad != null) preferredDisplayRoad,
      for (var i = 0; i < roadList.length; i++)
        if (i != preferredDisplayRoad) i,
    ];
    for (final roadIndex in roadIndices) {
      final match = _findOfflineEpisodeInDisplayRoad(episodeNumber, roadIndex);
      if (match != null) {
        return match;
      }
    }
    return null;
  }

  ({int listIndex, int roadIndex})? _findOfflineEpisodeInDisplayRoad(
    int episodeNumber,
    int roadIndex,
  ) {
    if (roadIndex < 0 || roadIndex >= roadList.length) {
      return null;
    }
    final index = roadList[roadIndex].data.indexOf(episodeNumber.toString());
    if (index < 0) {
      return null;
    }
    return (listIndex: index + 1, roadIndex: roadIndex);
  }

  int getHistoryOffsetFor(PlaybackHistoryIdentity identity) {
    final playResume = GStorage.getSetting(SettingsKeys.playResume);
    if (playResume != true) {
      return 0;
    }
    return historyController
            .findProgress(
              identity.bangumiItem,
              identity.pluginName,
              identity.episodeNumber,
              entryKind: identity.entryKind,
            )
            ?.progress
            .inSeconds ??
        0;
  }

  void _setOnlineHistoryIdentity(EpisodeRef episode) {
    _playbackHistoryIdentity = PlaybackHistoryIdentity.online(
      bangumiItem: bangumiItem,
      pluginName: currentPlugin.name,
      episodeNumber: episode.historyEpisodeNumber,
      episodeTitle: episode.displayTitle,
      road: episode.originalRoadIndex,
      onlineBangumiSrc: src,
      episodePageUrl: episode.pageUrl,
    );
  }

  void _setOfflineHistoryIdentity(EpisodeRef episode) {
    _playbackHistoryIdentity = PlaybackHistoryIdentity.offline(
      bangumiItem: bangumiItem,
      pluginName: _offlinePluginName,
      episodeNumber: episode.historyEpisodeNumber,
      episodeTitle: episode.displayTitle,
      road: episode.originalRoadIndex,
      episodePageUrl: episode.pageUrl,
    );
  }

  EpisodeRef? _resolveOnlineEpisode(int episode, {int? road}) {
    final targetRoad = road ?? selectedEpisode.road;
    if (roadList.isEmpty || targetRoad < 0 || targetRoad >= roadList.length) {
      return null;
    }
    final roadData = roadList[targetRoad];
    final index = episode - 1;
    if (index < 0 ||
        index >= roadData.data.length ||
        index >= roadData.identifier.length) {
      return null;
    }
    final displayTitle = roadData.identifier[index];
    return EpisodeRef.online(
      listIndex: episode,
      roadIndex: targetRoad,
      displayTitle: displayTitle,
      pageUrl: roadData.data[index],
    );
  }

  EpisodeRef? _resolveOfflineEpisode(int episode, {int? road}) {
    final targetRoad = road ?? selectedEpisode.road;
    if (roadList.isEmpty || targetRoad < 0 || targetRoad >= roadList.length) {
      return null;
    }
    final roadData = roadList[targetRoad];
    final index = episode - 1;
    if (index < 0 ||
        index >= roadData.data.length ||
        index >= roadData.identifier.length) {
      return null;
    }
    final episodeNumber = int.tryParse(roadData.data[index]);
    if (episodeNumber == null) {
      return null;
    }
    final downloadEpisode = _offlineEpisodesByNumber[episodeNumber];
    final titleFromRoad = roadData.identifier[index];
    final episodeTitle = downloadEpisode?.episodeName.isNotEmpty == true
        ? downloadEpisode!.episodeName
        : (titleFromRoad.isNotEmpty ? titleFromRoad : '第$episodeNumber集');
    return EpisodeRef.offline(
      listIndex: episode,
      roadIndex: targetRoad,
      displayTitle: episodeTitle,
      pageUrl: downloadEpisode?.episodePageUrl ?? '',
      episodeNumber: episodeNumber,
      originalRoadIndex: downloadEpisode?.road ??
          _offlineDisplayRoadToOriginalRoad[targetRoad] ??
          targetRoad,
    );
  }

  EpisodeRef? resolveEpisode(VideoEpisodeSelection selection) {
    if (isLocalFileMode) {
      return null;
    }
    if (isJellyfinMode) {
      final args = _jellyfinArgs;
      if (args == null) {
        return null;
      }
      final index = selection.episode - 1;
      if (index < 0 || index >= args.episodes.length) {
        return null;
      }
      final item = args.episodes[index];
      return EpisodeRef(
        listIndex: selection.episode,
        roadIndex: 0,
        displayTitle: item.episodeLabel,
        pageUrl: item.itemId,
        sortNumber: item.episodeNumber ?? selection.episode,
        historyEpisodeNumber: selection.episode,
        danmakuEpisodeNumber: 0,
        originalRoadIndex: 0,
      );
    }
    return isOfflineMode
        ? _resolveOfflineEpisode(selection.episode, road: selection.road)
        : _resolveOnlineEpisode(selection.episode, road: selection.road);
  }

  void markJellyfinPlaybackPositionObserved(Duration position) {
    if (!isJellyfinMode) {
      return;
    }
    final pendingTarget = _pendingJellyfinSeekTarget;
    if (pendingTarget != null) {
      if ((position - pendingTarget).abs() <= const Duration(seconds: 2)) {
        _pendingJellyfinSeekTarget = null;
      }
    }
    if (position <= Duration.zero) {
      return;
    }
    _jellyfinHasObservedPlaybackPosition = true;
  }

  void markJellyfinExplicitSeek({required Duration targetPosition}) {
    if (!isJellyfinMode) {
      return;
    }
    _jellyfinExplicitSeekOccurred = true;
    _pendingJellyfinSeekTarget =
        targetPosition < Duration.zero ? Duration.zero : targetPosition;
    if (targetPosition <= Duration.zero) {
      historyOffset = 0;
    }
  }

  /// 计算上报 `/Sessions/Playing/Stopped` 时应使用的安全位置：
  /// - 若刚发生显式 seek 且底层播放器位置尚未追上目标（如拖回 0:00 后立刻退出），优先使用目标位置；
  /// - 若当前播放器位置 > 0，直接使用当前位置；
  /// - 若用户显式 seek（包括手动拖回 0:00 / 从头重播）或本次会话已推进过进度，则如实上报 0 以覆盖旧断点；
  /// - 仅在首播初始 seek 尚未落地就退出/切集时，回退至 [historyOffset] 避免误清服务端断点。
  Duration resolveJellyfinStopPosition(Duration currentPosition) {
    final pendingTarget = _pendingJellyfinSeekTarget;
    if (pendingTarget != null &&
        (currentPosition - pendingTarget).abs() > const Duration(seconds: 3)) {
      return pendingTarget;
    }
    if (currentPosition > Duration.zero) {
      return currentPosition;
    }
    if (_jellyfinExplicitSeekOccurred || _jellyfinHasObservedPlaybackPosition) {
      return Duration.zero;
    }
    if (historyOffset > 0) {
      return Duration(seconds: historyOffset);
    }
    return Duration.zero;
  }

  void reportJellyfinProgress({
    required Duration position,
    required bool isPaused,
    bool isMuted = false,
    String eventName = 'TimeUpdate',
  }) {
    if (!isJellyfinMode || _activeJellyfinSession == null) {
      return;
    }
    var effectivePosition = position;
    // 首播初始续播 seek 尚未落地前（例如预缓冲暂停态退后台或慢网起播缓冲），
    // 禁止上报 0 进度覆盖服务端原有续播断点。
    final beforeInitialResumeSettled = effectivePosition <= Duration.zero &&
        !_jellyfinExplicitSeekOccurred &&
        !_jellyfinHasObservedPlaybackPosition &&
        historyOffset > 0;
    if (beforeInitialResumeSettled) {
      if (eventName == 'TimeUpdate') {
        return;
      }
      effectivePosition = Duration(seconds: historyOffset);
    } else if (effectivePosition > Duration.zero) {
      _jellyfinHasObservedPlaybackPosition = true;
    }
    jellyfinPlaybackReporter.reportProgress(
      position: effectivePosition,
      isPaused: isPaused,
      isMuted: isMuted,
      eventName: eventName,
    );
  }

  void flushJellyfinStopped({required Duration position}) {
    if (!isJellyfinMode || _activeJellyfinSession == null) {
      return;
    }
    _activeJellyfinSession = null;
    _jellyfinHasObservedPlaybackPosition = false;
    _jellyfinExplicitSeekOccurred = false;
    _pendingJellyfinSeekTarget = null;
    jellyfinPlaybackReporter.stopSession(position: position);
  }

  int commentEpisodeForSelection(VideoEpisodeSelection selection) {
    final resolvedEpisode = resolveEpisode(selection);
    return resolvedEpisode?.danmakuEpisodeNumber ?? selection.episode;
  }

  /// Resets pre-switch state as a single transaction so observers see one
  /// notification instead of one per field.
  @action
  void _beginEpisodeSwitch(VideoEpisodeSelection selection) {
    final targetCommentsEpisode = commentEpisodeForSelection(selection);
    selectedEpisode = selection;
    playingEpisode = null;
    // The comments sheet only re-queries when [commentsEpisode] changes, so
    // resetting comment state here without changing it would blank the sheet
    // permanently.
    if (targetCommentsEpisode != commentsEpisode) {
      commentsEpisode = targetCommentsEpisode;
      _resetEpisodeComments();
    }
    _loading = true;
    _errorMessage = null;
  }

  @action
  void _applyResolvedSelection(EpisodeRef resolvedEpisode) {
    selectedEpisode = VideoEpisodeSelection(
      episode: resolvedEpisode.listIndex,
      road: resolvedEpisode.roadIndex,
    );
    commentsEpisode = commentEpisodeForSelection(selectedEpisode);
  }

  @action
  void _finishLoading() {
    _loading = false;
  }

  @action
  void _failLoading(String message) {
    _loading = false;
    _errorMessage = message;
  }

  Future<void> changeEpisode(
    int episode, {
    int currentRoad = 0,
    int offset = 0,
    required PlayerController playerController,
  }) async {
    final session = _playbackSessions.begin();
    final selection = VideoEpisodeSelection(
      episode: episode,
      road: currentRoad,
    );
    _beginEpisodeSwitch(selection);
    _cancelDanmakuRequest();
    playerController.danmaku.finishDanmakuLoad();
    _videoSourceService?.cancel();

    if (isJellyfinMode && _activeJellyfinSession != null) {
      flushJellyfinStopped(
        position: resolveJellyfinStopPosition(
          playerController.playback.playerPosition,
        ),
      );
    }

    await playerController.stop();
    if (session.isStale) {
      return;
    }

    if (isLocalFileMode) {
      await _changeLocalFile(
        offset,
        session: session,
        playerController: playerController,
      );
      return;
    }

    if (isJellyfinMode) {
      await _changeJellyfinEpisode(
        episode,
        offset,
        session: session,
        playerController: playerController,
      );
      return;
    }

    if (isOfflineMode) {
      await _changeOfflineEpisode(
        selection,
        offset,
        session: session,
        playerController: playerController,
      );
      return;
    }

    final resolvedEpisode = _resolveOnlineEpisode(episode, road: currentRoad);
    if (resolvedEpisode == null) {
      KazumiLogger().e(
          'VideoPageController: failed to resolve online episode. road=$currentRoad, episode=$episode');
      _failLoading('集数解析失败');
      return;
    }

    _applyResolvedSelection(resolvedEpisode);
    _setOnlineHistoryIdentity(resolvedEpisode);

    KazumiLogger()
        .i('VideoPageController: changed to ${resolvedEpisode.displayTitle}');
    final urlItem = normalizeEpisodeUrl(
      currentPlugin.baseUrl,
      resolvedEpisode.pageUrl,
    );

    await _resolveWithVideoSourceService(
      urlItem,
      offset,
      resolvedEpisode: resolvedEpisode,
      session: session,
      playerController: playerController,
    );
  }

  Future<void> _changeLocalFile(
    int offset, {
    required AsyncSession session,
    required PlayerController playerController,
  }) async {
    final localArgs = _localFileArgs;
    if (localArgs == null) {
      _failLoading('本地视频参数无效');
      return;
    }

    final memoryContext = PlaybackMemoryContext.forLocalFile(
      uri: localArgs.uri,
      filePath: localArgs.filePath,
    );
    final rememberedSubtitle =
        playerController.playbackMemoryRepository.resolve(memoryContext).videoSubtitle;
    final effectivePreferredSubtitle =
        (rememberedSubtitle != null &&
                rememberedSubtitle.disabled != true &&
                rememberedSubtitle.externalPath != null &&
                rememberedSubtitle.externalPath!.isNotEmpty)
            ? rememberedSubtitle.externalPath
            : localArgs.preferredSubtitlePath;

    final externalSubtitles =
        await LocalSubtitleService.resolveAutoMountSubtitles(
      videoFilePath: localArgs.filePath,
      preferredSubtitlePath: effectivePreferredSubtitle,
    );
    if (session.isStale) {
      return;
    }

    _finishLoading();
    KazumiLogger().i(
      'VideoPageController: local file playback starting, uri=${localArgs.uri}, offset=$offset, externalSubtitles=${externalSubtitles.length}',
    );

    final params = PlaybackInitParams(
      videoUrl: localArgs.uri,
      offset: offset,
      isLocalPlayback: true,
      isLocalFileMode: true,
      initialExternalSubtitles: externalSubtitles,
      memoryContext: memoryContext,
      bangumiId: 0,
      pluginName: '',
      episode: 1,
      danmakuEpisodeNumber: 0,
      httpHeaders: const {},
      adBlockerEnabled: false,
      episodeTitle: localArgs.title,
      referer: '',
      currentRoad: 0,
      bangumiName: '',
    );

    final initialized = await playerController.init(params);
    if (session.isActive && initialized) {
      playingEpisode = const VideoEpisodeSelection(episode: 1, road: 0);
    } else if (session.isActive) {
      _playbackSessions.cancel();
      _failLoading('本地视频无法播放，请确认文件存在且格式受支持');
    }
  }

  Future<void> _changeJellyfinEpisode(
    int episode,
    int offset, {
    required AsyncSession session,
    required PlayerController playerController,
  }) async {
    final episodes = _jellyfinArgs?.episodes;
    final index = episode - 1;
    if (episodes == null || index < 0 || index >= episodes.length) {
      _failLoading('Jellyfin 播放参数无效');
      return;
    }
    final item = episodes[index];

    final JellyfinResolvedPlayback resolved;
    try {
      resolved = await jellyfinService.resolvePlayback(
        item,
        useResumeOffset: offset < 0,
      );
    } on JellyfinException catch (e) {
      if (session.isActive) {
        _failLoading(e.message);
      }
      return;
    } catch (e) {
      if (session.isActive) {
        _failLoading('无法获取 Jellyfin 播放地址：$e');
      }
      return;
    }

    if (session.isStale) {
      return;
    }

    final effectiveOffset = offset >= 0 ? offset : resolved.resumeOffsetSeconds;
    historyOffset = effectiveOffset;
    _jellyfinHasObservedPlaybackPosition = false;
    _jellyfinExplicitSeekOccurred = false;
    _pendingJellyfinSeekTarget = null;

    final externalSubtitleUrls = resolved.externalSubtitles
        .map((s) => s.url)
        .toList(growable: false);
    final externalSubtitleTitles = <String, String>{
      for (final s in resolved.externalSubtitles) s.url: s.title,
    };
    final externalSubtitleMeta = <String, ExternalSubtitleMeta>{
      for (final s in resolved.externalSubtitles)
        s.url: ExternalSubtitleMeta(
          title: s.title,
          language: s.language,
          codec: s.codec,
          streamIndex: s.streamIndex,
          isDefault: s.isDefault,
        ),
    };
    final audioTrackHints = resolved.audioStreams
        .map(
          (a) => PlayerAudioTrackHint(
            orderIndex: a.orderIndex,
            streamIndex: a.index,
            language: a.language,
            title: a.title,
            rawTitle: a.rawTitle,
            codec: a.codec,
            channels: a.channels,
            isDefault: a.isDefault,
          ),
        )
        .toList(growable: false);
    final memoryContext = PlaybackMemoryContext.forJellyfin(
      itemId: item.itemId,
      seriesId: item.seriesId ?? _jellyfinArgs?.seriesId,
      seriesTitle: title,
      isMovie: item.isMovie,
    );
    final jellyfinDanmakuTarget = JellyfinDanmakuTarget.fromPlayableItem(
      item,
      fallbackSeriesTitle: title,
      fallbackSeriesId: _jellyfinArgs?.seriesId,
      fallbackEpisodeIndex: episode,
    );

    jellyfinTranscodeState.value = jellyfinTranscodeState.value.copyWith(
      isTranscoding: false,
      switching: false,
    );

    _finishLoading();
    KazumiLogger().i(
      'VideoPageController: Jellyfin playback starting, itemId=${resolved.itemId}, '
      'directPlay=${resolved.primaryIsDirectPlay}, offset=$effectiveOffset, '
      'externalSubtitles=${externalSubtitleUrls.length}, audioStreams=${audioTrackHints.length}, '
      'bypassProxy=${resolved.bypassProxy}',
    );

    final primaryParams = PlaybackInitParams(
      videoUrl: resolved.primaryUrl,
      offset: effectiveOffset,
      isLocalPlayback: false,
      isLocalFileMode: false,
      bypassProxy: resolved.bypassProxy,
      videoSourceFormat: resolved.primaryIsDirectPlay
          ? VideoSourceFormat.auto
          : VideoSourceFormat.hls,
      initialExternalSubtitles: externalSubtitleUrls,
      initialExternalSubtitleTitles: externalSubtitleTitles,
      externalSubtitleMeta: externalSubtitleMeta,
      audioTrackHints: audioTrackHints,
      originalLanguage: resolved.originalLanguage,
      memoryContext: memoryContext,
      bangumiId: 0,
      pluginName: '',
      episode: episode,
      danmakuEpisodeNumber: jellyfinDanmakuTarget.episodeNumber,
      httpHeaders: resolved.httpHeaders,
      adBlockerEnabled: false,
      episodeTitle: item.episodeLabel,
      referer: '',
      currentRoad: 0,
      coverUrl: resolved.coverUrl ?? item.coverUrl,
      bangumiName: item.isMovie ? '' : title,
    );

    var initialized = await playerController.init(primaryParams);
    var usedDirectPlay = resolved.primaryIsDirectPlay;
    var usedUrl = resolved.primaryUrl;

    if (!initialized &&
        session.isActive &&
        resolved.fallbackTranscodeUrl != null &&
        resolved.fallbackTranscodeUrl!.isNotEmpty) {
      KazumiLogger().w(
        'VideoPageController: Jellyfin direct stream failed, falling back to HLS transcode',
      );
      final fallbackParams = PlaybackInitParams(
        videoUrl: resolved.fallbackTranscodeUrl!,
        offset: effectiveOffset,
        isLocalPlayback: false,
        isLocalFileMode: false,
        bypassProxy: resolved.bypassProxy,
        videoSourceFormat: VideoSourceFormat.hls,
        initialExternalSubtitles: externalSubtitleUrls,
        initialExternalSubtitleTitles: externalSubtitleTitles,
        externalSubtitleMeta: externalSubtitleMeta,
        audioTrackHints: audioTrackHints,
        originalLanguage: resolved.originalLanguage,
        memoryContext: memoryContext,
        bangumiId: 0,
        pluginName: '',
        episode: episode,
        danmakuEpisodeNumber: jellyfinDanmakuTarget.episodeNumber,
        httpHeaders: resolved.httpHeaders,
        adBlockerEnabled: false,
        episodeTitle: item.episodeLabel,
        referer: '',
        currentRoad: 0,
        coverUrl: resolved.coverUrl ?? item.coverUrl,
        bangumiName: item.isMovie ? '' : title,
      );
      initialized = await playerController.init(fallbackParams);
      if (initialized) {
        usedDirectPlay = false;
        usedUrl = resolved.fallbackTranscodeUrl!;
      }
    }

    if (session.isActive && initialized) {
      src = usedUrl;
      playingEpisode = VideoEpisodeSelection(episode: episode, road: 0);
      jellyfinTranscodeState.value = jellyfinTranscodeState.value.copyWith(
        isTranscoding: !usedDirectPlay,
        switching: false,
      );
      final jfSession = JellyfinPlaybackSession(
        itemId: resolved.itemId,
        mediaSourceId: resolved.mediaSourceId,
        playSessionId: resolved.playSessionId,
        playMethod: usedDirectPlay ? 'DirectPlay' : 'Transcode',
        runTimeTicks: resolved.runTimeTicks,
        isDirectPlay: usedDirectPlay,
      );
      _activeJellyfinSession = jfSession;
      jellyfinPlaybackReporter.startSession(
        jfSession,
        position: Duration(seconds: effectiveOffset),
        isPaused: !playerController.playback.autoPlay,
      );
      // 异步匹配并加载弹幕：匹配失败或断网绝不影响视频正常播放。
      unawaited(
        _loadJellyfinDanmaku(
          playerController,
          jellyfinDanmakuTarget,
          session,
        ),
      );
    } else if (session.isActive) {
      _playbackSessions.cancel();
      _failLoading('Jellyfin 视频无法播放，请确认服务器在线且网络畅通');
    }
  }

  /// Switches Jellyfin transcode bitrate/resolution tier in-place without
  /// rebuilding the [Player] instance. Only active when Jellyfin is transcoding.
  Future<bool> switchJellyfinTranscodeQuality(
    JellyfinTranscodeQuality quality, {
    required PlayerController playerController,
  }) async {
    if (!isJellyfinMode ||
        !isJellyfinTranscoding ||
        jellyfinTranscodeState.value.switching) {
      return false;
    }
    final item = currentJellyfinItem;
    if (item == null) {
      return false;
    }

    jellyfinTranscodeState.value = jellyfinTranscodeState.value.copyWith(
      switching: true,
    );
    try {
      final resolved = await jellyfinService.resolvePlayback(
        item,
        useResumeOffset: false,
        maxStreamingBitrate: quality.maxBitrate,
        maxVideoHeight: quality.maxHeight,
        forceTranscode: true,
      );
      final nextUrl = (resolved.transcodeHlsUrl != null &&
              resolved.transcodeHlsUrl!.isNotEmpty)
          ? resolved.transcodeHlsUrl!
          : resolved.primaryUrl;
      if (nextUrl.isEmpty) {
        jellyfinTranscodeState.value = jellyfinTranscodeState.value.copyWith(
          switching: false,
        );
        return false;
      }

      final externalSubtitleUrls = resolved.externalSubtitles
          .map((s) => s.url)
          .toList(growable: false);
      final externalSubtitleTitles = <String, String>{
        for (final s in resolved.externalSubtitles) s.url: s.title,
      };
      final externalSubtitleMeta = <String, ExternalSubtitleMeta>{
        for (final s in resolved.externalSubtitles)
          s.url: ExternalSubtitleMeta(
            title: s.title,
            language: s.language,
            codec: s.codec,
            streamIndex: s.streamIndex,
            isDefault: s.isDefault,
          ),
      };
      final audioTrackHints = resolved.audioStreams
          .map(
            (a) => PlayerAudioTrackHint(
              orderIndex: a.orderIndex,
              streamIndex: a.index,
              language: a.language,
              title: a.title,
              rawTitle: a.rawTitle,
              codec: a.codec,
              channels: a.channels,
              isDefault: a.isDefault,
            ),
          )
          .toList(growable: false);

      final currentPosition = playerController.playback.playerPosition;
      final wasPlaying = playerController.playback.playerPlaying;

      final switched = await playerController.switchMediaInPlace(
        nextVideoUrl: nextUrl,
        httpHeaders: resolved.httpHeaders,
        videoSourceFormat: VideoSourceFormat.hls,
        externalSubtitles: externalSubtitleUrls,
        externalSubtitleTitles: externalSubtitleTitles,
        externalSubtitleMeta: externalSubtitleMeta,
        audioTrackHints: audioTrackHints,
        originalLanguage: resolved.originalLanguage,
      );
      if (!switched) {
        jellyfinTranscodeState.value = jellyfinTranscodeState.value.copyWith(
          switching: false,
        );
        return false;
      }

      if (_activeJellyfinSession != null) {
        jellyfinPlaybackReporter.stopSession(position: currentPosition);
      }
      src = nextUrl;
      final nextSession = JellyfinPlaybackSession(
        itemId: resolved.itemId,
        mediaSourceId: resolved.mediaSourceId,
        playSessionId: resolved.playSessionId,
        playMethod: 'Transcode',
        runTimeTicks: resolved.runTimeTicks,
        isDirectPlay: false,
      );
      _activeJellyfinSession = nextSession;
      jellyfinPlaybackReporter.startSession(
        nextSession,
        position: currentPosition,
        isPaused: !wasPlaying,
      );

      jellyfinTranscodeState.value = JellyfinTranscodeState(
        isTranscoding: true,
        quality: quality,
        switching: false,
      );
      return true;
    } catch (e) {
      KazumiLogger().w(
        'VideoPageController: failed switching Jellyfin transcode quality to ${quality.label}',
        error: e,
      );
      jellyfinTranscodeState.value = jellyfinTranscodeState.value.copyWith(
        switching: false,
      );
      return false;
    }
  }

  Future<void> _changeOfflineEpisode(
    VideoEpisodeSelection selection,
    int offset, {
    required AsyncSession session,
    required PlayerController playerController,
  }) async {
    final resolvedEpisode =
        _resolveOfflineEpisode(selection.episode, road: selection.road);
    if (resolvedEpisode == null) {
      KazumiLogger().e(
          'VideoPageController: failed to resolve offline episode. road=${selection.road}, episode=${selection.episode}');
      _failLoading('集数解析失败');
      return;
    }

    final localPath = _getLocalVideoPath(
      bangumiItem.id,
      _offlinePluginName,
      resolvedEpisode.historyEpisodeNumber,
    );
    if (localPath == null) {
      _failLoading('该集数未下载');
      return;
    }
    _applyResolvedSelection(resolvedEpisode);
    _setOfflineHistoryIdentity(resolvedEpisode);
    if (session.isStale) {
      return;
    }
    _finishLoading();
    final resolvedOffset =
        offset > 0 ? offset : getHistoryOffsetFor(_playbackHistoryIdentity!);

    KazumiLogger().i(
        'VideoPageController: offline episode changed to ${resolvedEpisode.historyEpisodeNumber} (index: ${selection.episode}), path: $localPath');

    final params = PlaybackInitParams(
      videoUrl: localPath,
      offset: resolvedOffset,
      isLocalPlayback: true,
      bangumiId: bangumiItem.id,
      pluginName: _offlinePluginName,
      episode: resolvedEpisode.listIndex,
      danmakuEpisodeNumber: resolvedEpisode.danmakuEpisodeNumber,
      pageUrl: resolvedEpisode.pageUrl,
      sortNumber: resolvedEpisode.sortNumber,
      httpHeaders: {},
      adBlockerEnabled: false,
      episodeTitle: resolvedEpisode.displayTitle,
      referer: '',
      currentRoad: resolvedEpisode.roadIndex,
      coverUrl: bangumiItem.images['large'],
      bangumiName:
          bangumiItem.nameCn.isNotEmpty ? bangumiItem.nameCn : bangumiItem.name,
      memoryContext: PlaybackMemoryContext.forBangumi(
        bangumiId: bangumiItem.id,
        road: resolvedEpisode.originalRoadIndex,
        episode: resolvedEpisode.historyEpisodeNumber,
      ),
    );

    final initialized = await playerController.init(params);
    if (session.isActive && initialized) {
      playingEpisode = selection;
      unawaited(_loadPlaybackDanmaku(playerController, params, session));
    } else if (session.isActive) {
      _playbackSessions.cancel();
    }
  }

  Future<void> _loadPlaybackDanmaku(
    PlayerController playerController,
    PlaybackInitParams params,
    AsyncSession session,
  ) async {
    final danmakuSession = _danmakuSessions.begin();
    playerController.danmaku.beginDanmakuLoad();
    try {
      final result = await playerController.danmaku.fetchDanmaku(
        params.bangumiId,
        params.pluginName,
        params.danmakuEpisodeNumber,
      );
      if (session.isActive && danmakuSession.isActive) {
        if (result.hasDanmakus) {
          final bool enableDanmaku =
              GStorage.getSetting(SettingsKeys.danmakuEnabledByDefault);
          playerController.danmaku.applyDanmakuLoad(
            result,
            enableDanmaku: enableDanmaku,
          );
          if (result.fellBackFromMemory) {
            KazumiDialog.showToast(
              message: '记忆的弹幕源暂无本集弹幕，已自动回退默认源',
            );
          }
        } else {
          playerController.danmaku.applyUnavailableDanmakuLoad(result);
          if (result.isMissingCredentials) {
            _showMissingDandanCredentialsToast();
          } else if (result.isFailed) {
            KazumiDialog.showToast(message: '弹幕加载失败，可手动检索');
          } else if (result.fellBackFromMemory) {
            KazumiDialog.showToast(
              message: '记忆的弹幕源暂无本集弹幕，默认源亦暂无弹幕',
            );
          }
        }
      }
    } catch (e) {
      if (session.isActive && danmakuSession.isActive) {
        playerController.danmaku.finishDanmakuLoad(disableDanmaku: true);
        if (e is DandanCredentialsMissingException) {
          _showMissingDandanCredentialsToast();
        } else {
          KazumiDialog.showToast(message: '弹幕加载失败，可手动检索');
        }
      }
      KazumiLogger().w('VideoPageController: failed to load danmaku', error: e);
    }
  }

  void _showMissingDandanCredentialsToast() {
    KazumiDialog.showToast(
      message: dandanCredentialsMissingMessage,
      showActionButton: true,
      actionLabel: '前往配置',
      duration: const Duration(seconds: 6),
      onActionPressed: () {
        try {
          final ctx = rootNavigatorKey.currentContext;
          if (ctx != null && ctx.mounted) {
            ctx.pushNamed('/settings/dandan-credentials');
          }
        } catch (e) {
          KazumiLogger().w(
            'VideoPageController: failed to open DanDanPlay credentials settings',
            error: e,
          );
        }
      },
    );
  }

  /// 异步且可取消地加载 Jellyfin 播放弹幕，切集、退出或手动选源时立即中止在途请求。
  Future<void> _loadJellyfinDanmaku(
    PlayerController playerController,
    JellyfinDanmakuTarget target,
    AsyncSession session,
  ) async {
    _cancelDanmakuRequest();
    final danmakuSession = _danmakuSessions.begin();
    final cancelToken = CancelToken();
    _danmakuCancelToken = cancelToken;
    playerController.danmaku.beginDanmakuLoad();
    try {
      final result = await playerController.danmaku.fetchJellyfinDanmaku(
        target,
        cancelToken: cancelToken,
      );
      if (session.isStale ||
          danmakuSession.isStale ||
          cancelToken.isCancelled ||
          result.isCancelled) {
        return;
      }
      switch (result.status) {
        case JellyfinDanmakuMatchStatus.matched:
          final bool enableDanmaku =
              GStorage.tryGetSetting(SettingsKeys.danmakuEnabledByDefault);
          playerController.danmaku.applyDanmakuLoad(
            DanmakuLoadResult.success(
              danmakus: result.danmakus,
              bangumiID: result.animeId,
            ),
            enableDanmaku: enableDanmaku,
          );
          break;
        case JellyfinDanmakuMatchStatus.empty:
          playerController.danmaku.applyUnavailableDanmakuLoad(
            DanmakuLoadResult.empty(bangumiID: result.animeId),
          );
          break;
        case JellyfinDanmakuMatchStatus.needsManual:
          playerController.danmaku.applyUnavailableDanmakuLoad(
            DanmakuLoadResult.empty(bangumiID: 0),
          );
          KazumiDialog.showToast(message: '匹配到多个弹幕候选，可手动选择');
          break;
        case JellyfinDanmakuMatchStatus.notFound:
          playerController.danmaku.applyUnavailableDanmakuLoad(
            DanmakuLoadResult.empty(bangumiID: 0),
          );
          KazumiDialog.showToast(message: '未匹配到弹幕，可手动选择');
          break;
        case JellyfinDanmakuMatchStatus.missingCredentials:
          playerController.danmaku.applyUnavailableDanmakuLoad(
            DanmakuLoadResult.missingCredentials(bangumiID: 0),
          );
          _showMissingDandanCredentialsToast();
          break;
        case JellyfinDanmakuMatchStatus.failed:
          playerController.danmaku.applyUnavailableDanmakuLoad(
            DanmakuLoadResult.failed(bangumiID: 0),
          );
          KazumiDialog.showToast(message: '弹幕加载失败，可手动选择');
          break;
        case JellyfinDanmakuMatchStatus.cancelled:
          break;
      }
    } catch (e) {
      if (session.isActive &&
          danmakuSession.isActive &&
          !cancelToken.isCancelled) {
        playerController.danmaku.finishDanmakuLoad(disableDanmaku: true);
        if (e is DandanCredentialsMissingException) {
          _showMissingDandanCredentialsToast();
        } else {
          KazumiDialog.showToast(message: '弹幕加载失败，可手动选择');
        }
      }
      KazumiLogger().w(
        'VideoPageController: Jellyfin 弹幕加载异常',
        error: e,
      );
    } finally {
      if (identical(_danmakuCancelToken, cancelToken)) {
        _danmakuCancelToken = null;
      }
    }
  }

  /// 仅供测试验证 Jellyfin 弹幕加载与取消生命周期。
  @visibleForTesting
  Future<void> triggerJellyfinDanmakuLoadForTest(
    PlayerController playerController,
    JellyfinDanmakuTarget target,
  ) {
    final session = _playbackSessions.begin();
    return _loadJellyfinDanmaku(playerController, target, session);
  }

  void _cancelDanmakuRequest() {
    _danmakuSessions.cancel();
    final token = _danmakuCancelToken;
    _danmakuCancelToken = null;
    if (token != null && !token.isCancelled) {
      token.cancel('danmaku load cancelled');
    }
  }

  void cancelAutomaticDanmakuLoad() {
    _cancelDanmakuRequest();
  }

  String? _getLocalVideoPath(
      int bangumiId, String pluginName, int episodeNumber) {
    final episode =
        downloadRepository.getEpisode(bangumiId, pluginName, episodeNumber);
    return downloadManager.getLocalVideoPath(episode);
  }

  Future<void> _resolveWithVideoSourceService(
    String url,
    int offset, {
    required EpisodeRef resolvedEpisode,
    required AsyncSession session,
    required PlayerController playerController,
  }) async {
    _videoSourceService ??= WebViewVideoSourceService();

    await _logSubscription?.cancel();
    _logSubscription = _videoSourceService!.onLog.listen((log) {
      if (!_logStreamController.isClosed) {
        _logStreamController.add(log);
      }
    });

    try {
      final source = await _videoSourceService!.resolve(
        url,
        useLegacyParser: currentPlugin.useLegacyParser,
        offset: offset,
      );

      if (session.isStale) {
        return;
      }
      _finishLoading();
      KazumiLogger()
          .i('VideoPageController: resolved video URL: ${source.url}');

      final bool forceAdBlocker =
          GStorage.getSetting(SettingsKeys.forceAdBlocker);

      final params = PlaybackInitParams(
        videoUrl: source.url,
        offset: source.offset,
        isLocalPlayback: false,
        videoSourceFormat: source.format,
        bangumiId: bangumiItem.id,
        pluginName: currentPlugin.name,
        episode: resolvedEpisode.listIndex,
        danmakuEpisodeNumber: resolvedEpisode.danmakuEpisodeNumber,
        pageUrl: resolvedEpisode.pageUrl,
        sortNumber: resolvedEpisode.sortNumber,
        httpHeaders: {
          'user-agent': currentPlugin.userAgent.isEmpty
              ? getRandomUA()
              : currentPlugin.userAgent,
          if (currentPlugin.referer.isNotEmpty)
            'referer': currentPlugin.referer,
        },
        adBlockerEnabled: forceAdBlocker || currentPlugin.adBlocker,
        episodeTitle: resolvedEpisode.displayTitle,
        referer: currentPlugin.referer,
        currentRoad: resolvedEpisode.roadIndex,
        coverUrl: bangumiItem.images['large'],
        bangumiName: bangumiItem.nameCn.isNotEmpty
            ? bangumiItem.nameCn
            : bangumiItem.name,
        memoryContext: PlaybackMemoryContext.forBangumi(
          bangumiId: bangumiItem.id,
          road: resolvedEpisode.originalRoadIndex,
          episode: resolvedEpisode.historyEpisodeNumber,
        ),
      );

      final initialized = await playerController.init(params);
      if (session.isActive && initialized) {
        playingEpisode = VideoEpisodeSelection(
          episode: resolvedEpisode.listIndex,
          road: resolvedEpisode.roadIndex,
        );
        unawaited(_loadPlaybackDanmaku(playerController, params, session));
      } else if (session.isActive) {
        _playbackSessions.cancel();
      }
    } on VideoSourceTimeoutException {
      if (session.isStale) {
        return;
      }
      _failLoading('视频解析超时，请重试');
    } on VideoSourceCancelledException {
      KazumiLogger().i('VideoPageController: video URL resolution cancelled');
    } catch (e) {
      if (session.isStale) {
        return;
      }
      _failLoading('视频解析失败：${e.toString()}');
    }
  }

  void _resetEpisodeComments() {
    _commentSessions.cancel();
    episodeInfo.reset();
    episodeCommentsList.clear();
  }

  Future<bool> queryBangumiEpisodeCommentsByID(int id, int episode) async {
    final session = _commentSessions.begin();
    final EpisodeInfo latestEpisodeInfo;
    try {
      latestEpisodeInfo = await BangumiApi.getBangumiEpisodeByID(id, episode);
    } catch (_) {
      if (session.isStale) {
        return false;
      }
      rethrow;
    }
    if (session.isStale) {
      return false;
    }
    final EpisodeCommentResponse value;
    try {
      value =
          await BangumiApi.getBangumiCommentsByEpisodeID(latestEpisodeInfo.id);
    } catch (_) {
      if (session.isStale) {
        return false;
      }
      rethrow;
    }
    if (session.isStale) {
      return false;
    }
    final commentsList = value.commentList;
    if (!isCommentsAscending) {
      commentsList
          .sort((a, b) => b.comment.createdAt.compareTo(a.comment.createdAt));
    } else {
      commentsList
          .sort((a, b) => a.comment.createdAt.compareTo(b.comment.createdAt));
    }
    _applyEpisodeComments(episode, latestEpisodeInfo, commentsList);
    KazumiLogger().i(
        'VideoPageController: loaded comments list length ${episodeCommentsList.length}');
    return true;
  }

  @action
  void _applyEpisodeComments(
    int episode,
    EpisodeInfo info,
    List<EpisodeCommentItem> comments,
  ) {
    commentsEpisode = episode;
    episodeInfo = info;
    episodeCommentsList = ObservableList.of(comments);
  }

  @action
  void toggleSortOrder() {
    isCommentsAscending = !isCommentsAscending;
    episodeCommentsList.sort(
      (a, b) => isCommentsAscending
          ? a.comment.createdAt.compareTo(b.comment.createdAt)
          : b.comment.createdAt.compareTo(a.comment.createdAt),
    );
  }

  /// Called by Modular when the '/video' route scope is disposed.
  @override
  void dispose() {
    if (isJellyfinMode) {
      final session = _activeJellyfinSession;
      _activeJellyfinSession = null;
      _pendingJellyfinSeekTarget = null;
      if (session != null) {
        jellyfinPlaybackReporter.clearSession(
          playSessionId: session.playSessionId,
        );
      }
    }
    jellyfinTranscodeState.dispose();
    unawaited(fullscreen.close());
    _playbackSessions.cancel();
    _cancelDanmakuRequest();
    _commentSessions.cancel();
    _logSubscription?.cancel();
    _logSubscription = null;
    if (!_logStreamController.isClosed) {
      _logStreamController.close();
    }
    final videoSourceService = _videoSourceService;
    _videoSourceService = null;
    if (videoSourceService != null) {
      unawaited(videoSourceService.dispose());
    }
  }
}

class OfflineRoadListSnapshot {
  const OfflineRoadListSnapshot({
    required this.roads,
    required this.episodesByNumber,
    required this.displayRoadToOriginalRoad,
    required this.originalRoadToDisplayRoad,
  });

  final List<Road> roads;
  final Map<int, DownloadEpisode> episodesByNumber;
  final Map<int, int> displayRoadToOriginalRoad;
  final Map<int, int> originalRoadToDisplayRoad;
}

OfflineRoadListSnapshot buildOfflineRoadListSnapshot(
  List<DownloadEpisode> episodes,
) {
  final groupedEpisodes = <int, List<DownloadEpisode>>{};
  final episodesByNumber = <int, DownloadEpisode>{};

  for (final episode in episodes) {
    episodesByNumber[episode.episodeNumber] = episode;
    groupedEpisodes.putIfAbsent(episode.road, () => []).add(episode);
  }

  final originalRoads = groupedEpisodes.keys.toList()..sort();
  final roads = <Road>[];
  final displayRoadToOriginalRoad = <int, int>{};
  final originalRoadToDisplayRoad = <int, int>{};

  for (final originalRoad in originalRoads) {
    final roadEpisodes = groupedEpisodes[originalRoad]!
      ..sort((a, b) => a.episodeNumber.compareTo(b.episodeNumber));
    final displayRoad = roads.length;
    displayRoadToOriginalRoad[displayRoad] = originalRoad;
    originalRoadToDisplayRoad[originalRoad] = displayRoad;
    roads.add(Road(
      name: originalRoad >= 0
          ? '播放列表${originalRoad + 1}'
          : '播放列表${displayRoad + 1}',
      data: roadEpisodes.map((e) => e.episodeNumber.toString()).toList(),
      identifier: roadEpisodes
          .map((e) =>
              e.episodeName.isNotEmpty ? e.episodeName : '第${e.episodeNumber}集')
          .toList(),
    ));
  }

  return OfflineRoadListSnapshot(
    roads: roads,
    episodesByNumber: episodesByNumber,
    displayRoadToOriginalRoad: displayRoadToOriginalRoad,
    originalRoadToDisplayRoad: originalRoadToDisplayRoad,
  );
}

class EpisodeRef {
  const EpisodeRef({
    required this.listIndex,
    required this.roadIndex,
    required this.displayTitle,
    required this.pageUrl,
    required this.sortNumber,
    required this.historyEpisodeNumber,
    required this.danmakuEpisodeNumber,
    required this.originalRoadIndex,
  });

  final int listIndex;
  final int roadIndex;
  final String displayTitle;
  final String pageUrl;

  /// Episode sort number.
  /// - Online: parsed from [displayTitle] via [extractEpisodeNumber];
  ///   null when unparsable.
  /// - Offline: always the download record's episodeNumber.
  final int? sortNumber;
  final int historyEpisodeNumber;
  final int danmakuEpisodeNumber;
  final int originalRoadIndex;

  factory EpisodeRef.online({
    required int listIndex,
    required int roadIndex,
    required String displayTitle,
    required String pageUrl,
  }) {
    final parsedEpisodeNumber = extractEpisodeNumber(displayTitle);
    return EpisodeRef(
      listIndex: listIndex,
      roadIndex: roadIndex,
      displayTitle: displayTitle,
      pageUrl: pageUrl,
      sortNumber: parsedEpisodeNumber > 0 ? parsedEpisodeNumber : null,
      historyEpisodeNumber: listIndex,
      danmakuEpisodeNumber:
          parsedEpisodeNumber > 0 ? parsedEpisodeNumber : listIndex,
      originalRoadIndex: roadIndex,
    );
  }

  const factory EpisodeRef.offline({
    required int listIndex,
    required int roadIndex,
    required String displayTitle,
    required String pageUrl,
    required int episodeNumber,
    required int originalRoadIndex,
  }) = _OfflineEpisodeRef;
}

class _OfflineEpisodeRef extends EpisodeRef {
  const _OfflineEpisodeRef({
    required super.listIndex,
    required super.roadIndex,
    required super.displayTitle,
    required super.pageUrl,
    required int episodeNumber,
    required super.originalRoadIndex,
  }) : super(
          sortNumber: episodeNumber,
          historyEpisodeNumber: episodeNumber,
          danmakuEpisodeNumber: episodeNumber,
        );
}
