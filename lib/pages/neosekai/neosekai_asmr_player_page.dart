import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:kazumi/bean/dialog/adaptive_bottom_sheet.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/dialog/material_bottom_sheet.dart';
import 'package:kazumi/bean/widget/image_preview.dart';
import 'package:kazumi/modules/neosekai/neosekai_models.dart';
import 'package:kazumi/modules/neosekai/neosekai_vtt_parser.dart';
import 'package:kazumi/modules/player/playback_memory_models.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/pages/neosekai/neosekai_route_args.dart';
import 'package:kazumi/pages/neosekai/widgets/neosekai_cover_image.dart';
import 'package:kazumi/pages/player/controller/player_audio_preference.dart';
import 'package:kazumi/pages/player/controller/player_subtitle_style.dart';
import 'package:kazumi/pages/player/player_controller.dart';
import 'package:kazumi/pages/player/player_item_surface.dart';
import 'package:kazumi/pages/player/player_track_subtitle_sheet.dart';
import 'package:kazumi/repositories/danmaku_source_memory_repository.dart';
import 'package:kazumi/repositories/playback_memory_repository.dart';
import 'package:kazumi/services/local/local_media_picker_service.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/neosekai/neosekai_exception.dart';
import 'package:kazumi/services/neosekai/neosekai_service.dart';
import 'package:kazumi/services/platform/display_mode_service.dart';
import 'package:kazumi/services/player/audio_controller.dart';
import 'package:kazumi/services/shaders/shader_asset_service.dart';
import 'package:kazumi/services/video_source/video_source_format.dart';
import 'package:media_kit/media_kit.dart';

/// NeoSekai ASMR audio & video player page backed by Kazumi's native
/// [PlayerController] (`media_kit`), [PlayerItemSurface],
/// [showPlayerTrackSubtitleSheet], and [AudioController] background playback.
class NeoSekaiAsmrPlayerPage extends StatefulWidget {
  const NeoSekaiAsmrPlayerPage({
    super.key,
    required this.args,
    required this.service,
    required this.shaderAssetService,
    required this.downloadController,
    required this.audioController,
    required this.playbackMemoryRepository,
    required this.danmakuSourceMemoryRepository,
  });

  final NeoSekaiAsmrPlayerRouteArgs args;
  final NeoSekaiService service;
  final ShaderAssetService shaderAssetService;
  final DownloadController downloadController;
  final AudioController audioController;
  final IPlaybackMemoryRepository playbackMemoryRepository;
  final IDanmakuSourceMemoryRepository danmakuSourceMemoryRepository;

  @override
  State<NeoSekaiAsmrPlayerPage> createState() => _NeoSekaiAsmrPlayerPageState();
}

class _NeoSekaiAsmrPlayerPageState extends State<NeoSekaiAsmrPlayerPage>
    with WidgetsBindingObserver {
  static const int _itemsPageLimit = 50;
  static const int _initialItemsCap = 200;
  static const List<double> _speedOptions = <double>[
    0.75,
    1.0,
    1.25,
    1.5,
    2.0,
  ];
  static const Duration _seekStep = Duration(seconds: 10);

  late final PlayerController _playerController;
  final LocalMediaPickerService _mediaPicker = const LocalMediaPickerService();
  final ScrollController _subtitleScrollController = ScrollController();
  final Map<int, GlobalKey> _cueItemKeys = <int, GlobalKey>{};

  List<NeoSekaiUnit> _units = const <NeoSekaiUnit>[];
  int _currentUnitIndex = 0;

  // Unit items & pagination state.
  CancelToken? _itemsCancelToken;
  bool _loadingUnit = true;
  bool _loadingMoreItems = false;
  String? _unitError;
  List<NeoSekaiItem> _allItems = const <NeoSekaiItem>[];
  List<NeoSekaiItem> _playableItems = const <NeoSekaiItem>[];
  List<NeoSekaiItem> _bonusImageItems = const <NeoSekaiItem>[];
  List<NeoSekaiItem> _bonusTextItems = const <NeoSekaiItem>[];
  int _totalUnitItems = 0;
  int? _nextItemsStart;
  bool _consumedInitialItemArg = false;

  // Active track & playback state.
  int _currentTrackIndex = 0;
  int _playbackSessionId = 0;
  List<NeoSekaiStreamCandidate> _currentCandidates =
      const <NeoSekaiStreamCandidate>[];
  int _candidateIndex = 0;
  bool _hasRefreshedUrlsForTrack = false;
  bool _isLoadingTrack = false;
  bool _isRecoveringError = false;
  bool _hasStabilizedPlayback = false;
  bool _didHandleCompletion = false;
  String? _playbackError;

  // Player stream mirrored state.
  bool _playing = false;
  bool _buffering = false;
  bool _completed = false;
  Duration _position = Duration.zero;
  Duration _bufferedPosition = Duration.zero;
  Duration _duration = Duration.zero;
  double _playbackSpeed = 1.0;
  double? _userSelectedSpeed;

  // Interactive seek state.
  bool _isSeeking = false;
  Duration _seekPreviewPosition = Duration.zero;

  // Video surface & fullscreen controls state.
  bool _isVideoFullscreen = false;
  bool _showVideoControls = true;
  Timer? _videoControlsHideTimer;

  // Synchronized VTT transcript state (audio & wide mode).
  final Map<String, NeoSekaiSubtitleTrack> _subtitleTrackByUrl =
      <String, NeoSekaiSubtitleTrack>{};
  List<NeoSekaiSubtitleCue> _subtitleCues = const <NeoSekaiSubtitleCue>[];
  int _activeCueIndex = -1;
  String? _loadedSubtitleKey;
  String? _activeSubtitleLabel;
  bool _subtitleLoading = false;
  String? _subtitleError;
  bool _subtitlesDisabled = false;
  bool _userScrollingSubtitles = false;
  Timer? _subtitleUserScrollTimer;
  int _subtitleLoadGeneration = 0;

  // Wide layout right-pane mode: 0 = transcript, 1 = track list.
  int _wideRightTabIndex = 0;

  // Optional audio peaks waveform.
  List<double>? _waveformPeaks;
  int _peaksLoadGeneration = 0;

  // Periodic sync timer (1s audio session sync, 5s progress save).
  Timer? _periodicTimer;
  int _progressSaveTick = 0;
  bool _pickingExternalSubtitle = false;

  // Player stream subscriptions.
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<bool>? _bufferingSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _durationSub;
  StreamSubscription<Duration>? _bufferSub;
  StreamSubscription<bool>? _completedSub;
  StreamSubscription<double>? _rateSub;
  StreamSubscription<String>? _errorSub;

  NeoSekaiUnit? get _currentUnit =>
      (_currentUnitIndex >= 0 && _currentUnitIndex < _units.length)
          ? _units[_currentUnitIndex]
          : null;

  NeoSekaiItem? get _currentItem => (_currentTrackIndex >= 0 &&
          _currentTrackIndex < _playableItems.length)
      ? _playableItems[_currentTrackIndex]
      : null;

  bool get _hasMoreUnitItems =>
      _nextItemsStart != null && _nextItemsStart! < _totalUnitItems;

  bool get _isCurrentVideo => _currentItem?.hasVideo ?? false;

  bool get _isIllustrationOnlyUnit =>
      !_loadingUnit &&
      _unitError == null &&
      _playableItems.isEmpty &&
      _bonusImageItems.isNotEmpty;

  bool get _isTextOnlyUnit =>
      !_loadingUnit &&
      _unitError == null &&
      _playableItems.isEmpty &&
      _bonusImageItems.isEmpty &&
      _bonusTextItems.isNotEmpty;

  String get _artistDisplayName {
    final names = widget.args.work.creators
        .map((c) => c.name.trim())
        .where((name) => name.isNotEmpty)
        .toList(growable: false);
    if (names.isNotEmpty) {
      return names.join(' / ');
    }
    return _currentUnit?.title.trim() ?? '';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _playerController = PlayerController(
      widget.shaderAssetService,
      widget.downloadController,
      widget.audioController,
      widget.playbackMemoryRepository,
      widget.danmakuSourceMemoryRepository,
    );
    _playerController.tracks.addListener(_onPlayerTracksChanged);

    _units = List<NeoSekaiUnit>.from(widget.args.units);
    if (_units.isNotEmpty) {
      _currentUnitIndex =
          widget.args.initialUnitIndex.clamp(0, _units.length - 1);
    }

    _periodicTimer = Timer.periodic(
      const Duration(seconds: 1),
      _onPeriodicTick,
    );

    unawaited(_bootstrapUnitsAndLoad());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    // Intentionally do NOT pause on AppLifecycleState.paused so ASMR playback
    // continues seamlessly in the background with lockscreen / SMTC controls.
    if (state == AppLifecycleState.paused) {
      _saveProgressNow();
    } else if (state == AppLifecycleState.resumed) {
      _playerController.syncPlaybackState();
      _syncAudioServiceState();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _itemsCancelToken?.cancel('disposed');
    _itemsCancelToken = null;
    _periodicTimer?.cancel();
    _periodicTimer = null;
    _videoControlsHideTimer?.cancel();
    _videoControlsHideTimer = null;
    _subtitleUserScrollTimer?.cancel();
    _subtitleUserScrollTimer = null;

    _cancelPlayerSubscriptionsSync();
    _playerController.tracks.removeListener(_onPlayerTracksChanged);

    _saveProgressNow();

    if (_isVideoFullscreen) {
      unawaited(DisplayModeService.applyVideoFullscreen(false));
      unawaited(DisplayModeService.releaseSystemBars(this));
    }

    _subtitleScrollController.dispose();
    _playerController.beginShutdown();
    _playerController.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Unit & items loading (paginated with 200-item cap + on-demand load-more)
  // ---------------------------------------------------------------------------

  Future<void> _bootstrapUnitsAndLoad() async {
    if (_units.isEmpty) {
      setState(() {
        _loadingUnit = true;
        _unitError = null;
      });
      final cancelToken = CancelToken();
      _itemsCancelToken?.cancel('rebootstrap');
      _itemsCancelToken = cancelToken;
      try {
        final fetchedUnits = await widget.service.fetchWorkUnits(
          widget.args.work.id,
          cancelToken: cancelToken,
        );
        if (!mounted || cancelToken.isCancelled) {
          return;
        }
        _units = fetchedUnits;
        if (_units.isEmpty) {
          setState(() {
            _loadingUnit = false;
            _unitError = null;
          });
          return;
        }
        _currentUnitIndex =
            widget.args.initialUnitIndex.clamp(0, _units.length - 1);
      } on DioException catch (e) {
        if (CancelToken.isCancel(e) || !mounted) return;
        setState(() {
          _loadingUnit = false;
          _unitError = '加载分组失败，请检查网络后重试';
        });
        return;
      } on NeoSekaiException catch (e) {
        if (!mounted) return;
        setState(() {
          _loadingUnit = false;
          _unitError = e.message;
        });
        return;
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _loadingUnit = false;
          _unitError = '加载分组失败：$e';
        });
        return;
      }
    }

    await _loadUnit(_currentUnitIndex);
  }

  Future<List<NeoSekaiItem>> _fetchUnitItemsPages(
    int unitId, {
    required CancelToken cancelToken,
    int initialStart = 0,
    int maxItemsToFetch = _initialItemsCap,
    void Function(int total, int? nextStart)? onPageMeta,
  }) async {
    final collected = <NeoSekaiItem>[];
    final seenIds = <int>{};
    var start = initialStart;
    int total = 0;
    int? nextStart;

    while (collected.length < maxItemsToFetch) {
      final page = await widget.service.fetchUnitItems(
        unitId,
        start: start,
        limit: _itemsPageLimit,
        cancelToken: cancelToken,
      );
      if (cancelToken.isCancelled) {
        return collected;
      }

      total = page.total;
      nextStart = page.nextStart;
      for (final item in page.items) {
        if (item.id <= 0 || seenIds.add(item.id)) {
          collected.add(item);
        }
      }

      if (page.items.isEmpty ||
          nextStart == null ||
          nextStart >= total ||
          nextStart <= start) {
        nextStart = null;
        break;
      }
      start = nextStart;
    }

    onPageMeta?.call(total, nextStart);
    return collected;
  }

  void _applyUnitItems(List<NeoSekaiItem> items) {
    _allItems = List<NeoSekaiItem>.unmodifiable(items);
    _playableItems = List<NeoSekaiItem>.unmodifiable(
      items.where((item) => item.hasVideo || item.hasAudio),
    );
    _bonusImageItems = List<NeoSekaiItem>.unmodifiable(
      items.where((item) => item.isImageItem),
    );
    _bonusTextItems = List<NeoSekaiItem>.unmodifiable(
      items.where((item) => item.isTextItem),
    );
  }

  Future<void> _loadUnit(int unitIndex) async {
    if (unitIndex < 0 || unitIndex >= _units.length) {
      return;
    }

    _saveProgressNow();
    if (_isVideoFullscreen) {
      unawaited(_setVideoFullscreen(false));
    }

    _itemsCancelToken?.cancel('switch_unit');
    final cancelToken = CancelToken();
    _itemsCancelToken = cancelToken;

    _playbackSessionId++;
    _cancelPlayerSubscriptionsSync();
    unawaited(_playerController.stop());

    setState(() {
      _currentUnitIndex = unitIndex;
      _loadingUnit = true;
      _loadingMoreItems = false;
      _unitError = null;
      _playbackError = null;
      _allItems = const <NeoSekaiItem>[];
      _playableItems = const <NeoSekaiItem>[];
      _bonusImageItems = const <NeoSekaiItem>[];
      _bonusTextItems = const <NeoSekaiItem>[];
      _totalUnitItems = 0;
      _nextItemsStart = null;
      _currentTrackIndex = 0;
      _playing = false;
      _buffering = false;
      _completed = false;
      _position = Duration.zero;
      _bufferedPosition = Duration.zero;
      _duration = Duration.zero;
      _waveformPeaks = null;
      _subtitleCues = const <NeoSekaiSubtitleCue>[];
      _activeCueIndex = -1;
      _loadedSubtitleKey = null;
      _activeSubtitleLabel = null;
      _subtitleError = null;
      _subtitleLoading = false;
      _subtitlesDisabled = false;
    });

    final unit = _units[unitIndex];
    try {
      int total = 0;
      int? nextStart;
      final fetched = await _fetchUnitItemsPages(
        unit.id,
        cancelToken: cancelToken,
        maxItemsToFetch: _initialItemsCap,
        onPageMeta: (t, next) {
          total = t;
          nextStart = next;
        },
      );
      if (!mounted || cancelToken.isCancelled) {
        return;
      }

      _applyUnitItems(fetched);
      setState(() {
        _totalUnitItems = total;
        _nextItemsStart = nextStart;
        _loadingUnit = false;
      });

      if (_playableItems.isEmpty) {
        return;
      }

      final selection = _resolveInitialTrackAndPosition(unit);
      await _openTrack(
        selection.trackIndex,
        initialPosition: selection.position,
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e) || !mounted) {
        return;
      }
      setState(() {
        _loadingUnit = false;
        _unitError = '加载曲目列表失败，请检查网络连接后重试';
      });
    } on NeoSekaiException catch (e) {
      if (!mounted || cancelToken.isCancelled) {
        return;
      }
      setState(() {
        _loadingUnit = false;
        _unitError = e.message;
      });
    } catch (e) {
      if (!mounted || cancelToken.isCancelled) {
        return;
      }
      setState(() {
        _loadingUnit = false;
        _unitError = '加载曲目列表失败：$e';
      });
    }
  }

  Future<void> _loadMoreUnitItems() async {
    final unit = _currentUnit;
    final start = _nextItemsStart;
    if (unit == null || start == null || _loadingMoreItems) {
      return;
    }

    setState(() {
      _loadingMoreItems = true;
    });

    final cancelToken = CancelToken();
    try {
      int total = _totalUnitItems;
      int? nextStart;
      final extra = await _fetchUnitItemsPages(
        unit.id,
        cancelToken: cancelToken,
        initialStart: start,
        maxItemsToFetch: _itemsPageLimit * 2,
        onPageMeta: (t, next) {
          total = t;
          nextStart = next;
        },
      );
      if (!mounted) return;

      final existingIds = <int>{
        for (final item in _allItems)
          if (item.id > 0) item.id,
      };
      final merged = <NeoSekaiItem>[
        ..._allItems,
        for (final item in extra)
          if (item.id <= 0 || existingIds.add(item.id)) item,
      ];
      _applyUnitItems(merged);
      setState(() {
        _totalUnitItems = total;
        _nextItemsStart = nextStart;
        _loadingMoreItems = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingMoreItems = false;
      });
      KazumiDialog.showToast(
        context: context,
        message: e is NeoSekaiException ? e.message : '加载更多失败，请重试',
      );
    }
  }

  ({int trackIndex, Duration position}) _resolveInitialTrackAndPosition(
    NeoSekaiUnit unit,
  ) {
    final saved = widget.service.getAsmrProgress(widget.args.work.id, unit.id);
    final useExplicitInitialArg = !_consumedInitialItemArg;
    _consumedInitialItemArg = true;

    int chosenIndex = 0;
    if (useExplicitInitialArg && widget.args.initialItemIndex > 0) {
      final byItemIndex = _playableItems.indexWhere(
        (item) => item.index == widget.args.initialItemIndex,
      );
      if (byItemIndex != -1) {
        chosenIndex = byItemIndex;
      } else {
        chosenIndex =
            widget.args.initialItemIndex.clamp(0, _playableItems.length - 1);
      }
    } else if (saved != null) {
      final byItemId = saved.itemId > 0
          ? _playableItems.indexWhere((item) => item.id == saved.itemId)
          : -1;
      if (byItemId != -1) {
        chosenIndex = byItemId;
      } else if (saved.itemIndex >= 0 &&
          saved.itemIndex < _playableItems.length) {
        chosenIndex = saved.itemIndex;
      }
    }

    Duration resumePos = Duration.zero;
    if (saved != null && saved.positionMs > 0) {
      final targetItem = _playableItems[chosenIndex];
      final matchesSaved = (saved.itemId > 0 && saved.itemId == targetItem.id) ||
          saved.itemIndex == chosenIndex;
      if (matchesSaved) {
        final nearEnd = saved.durationMs > 15000 &&
            saved.positionMs >= saved.durationMs - 5000;
        if (!nearEnd) {
          resumePos = Duration(milliseconds: saved.positionMs);
        }
      }
    }
    return (trackIndex: chosenIndex, position: resumePos);
  }

  /// Re-fetches the current unit's loaded item range once to refresh expired
  /// signed URLs, updating local lists and returning the refreshed item for
  /// [targetItemId] (or current track).
  Future<NeoSekaiItem?> _refreshCurrentUnitItemsOnce({
    int? targetItemId,
  }) async {
    final unit = _currentUnit;
    if (unit == null) {
      return null;
    }

    final currentTargetId = targetItemId ?? _currentItem?.id;
    final desiredCount = math.max(_allItems.length, _itemsPageLimit);
    final cancelToken = CancelToken();
    try {
      int total = _totalUnitItems;
      int? nextStart = _nextItemsStart;
      final refreshed = await _fetchUnitItemsPages(
        unit.id,
        cancelToken: cancelToken,
        maxItemsToFetch: desiredCount,
        onPageMeta: (t, next) {
          total = t;
          nextStart = next;
        },
      );
      if (!mounted || refreshed.isEmpty) {
        return null;
      }

      _applyUnitItems(refreshed);
      _totalUnitItems = total;
      _nextItemsStart = nextStart;

      if (currentTargetId != null && currentTargetId > 0) {
        final newPlayableIdx =
            _playableItems.indexWhere((item) => item.id == currentTargetId);
        if (newPlayableIdx != -1) {
          _currentTrackIndex = newPlayableIdx;
          if (mounted) setState(() {});
          return _playableItems[newPlayableIdx];
        }
        for (final item in _allItems) {
          if (item.id == currentTargetId) {
            if (mounted) setState(() {});
            return item;
          }
        }
      }
      if (_playableItems.isNotEmpty) {
        _currentTrackIndex =
            _currentTrackIndex.clamp(0, _playableItems.length - 1);
        if (mounted) setState(() {});
        return _playableItems[_currentTrackIndex];
      }
      if (mounted) setState(() {});
      return null;
    } catch (e) {
      KazumiLogger().w(
        'NeoSekaiAsmrPlayerPage: failed to refresh signed URLs for unit ${unit.id}',
        error: e,
      );
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // Track playback, subtitle registration, fallback & expiry auto-refresh
  // ---------------------------------------------------------------------------

  Future<void> _openTrack(
    int trackIndex, {
    Duration initialPosition = Duration.zero,
    bool forceRefreshUrls = false,
  }) async {
    if (trackIndex < 0 || trackIndex >= _playableItems.length) {
      return;
    }

    if (_currentItem != null && trackIndex != _currentTrackIndex) {
      _saveProgressNow();
    }

    final sessionId = ++_playbackSessionId;
    _cancelPlayerSubscriptionsSync();
    _cueItemKeys.clear();
    _subtitleTrackByUrl.clear();

    var item = _playableItems[trackIndex];
    final estimatedDuration = _estimatedItemDuration(item);

    if (!item.hasVideo && _isVideoFullscreen) {
      unawaited(_setVideoFullscreen(false));
    }

    setState(() {
      _currentTrackIndex = trackIndex;
      _isLoadingTrack = true;
      _isRecoveringError = false;
      _hasStabilizedPlayback = false;
      _didHandleCompletion = false;
      _hasRefreshedUrlsForTrack = false;
      _candidateIndex = 0;
      _playbackError = null;
      _playing = false;
      _buffering = true;
      _completed = false;
      _position = initialPosition;
      _bufferedPosition = Duration.zero;
      _duration = estimatedDuration;
      _waveformPeaks = null;
      _subtitleCues = const <NeoSekaiSubtitleCue>[];
      _activeCueIndex = -1;
      _loadedSubtitleKey = null;
      _activeSubtitleLabel = null;
      _subtitleError = null;
      _subtitleLoading = false;
      _subtitlesDisabled = false;
      _userScrollingSubtitles = false;
    });

    // Proactive expiry check BEFORE opening the stream.
    final isExpired =
        item.hasVideo ? item.video!.isExpired() : item.audio!.isExpired();
    if (isExpired || forceRefreshUrls) {
      _hasRefreshedUrlsForTrack = true;
      final refreshed =
          await _refreshCurrentUnitItemsOnce(targetItemId: item.id);
      if (!mounted || sessionId != _playbackSessionId) {
        return;
      }
      if (refreshed != null && (refreshed.hasVideo || refreshed.hasAudio)) {
        item = refreshed;
      }
    }

    final candidates = item.hasVideo
        ? item.video!.buildPlaybackCandidates()
        : item.audio!.buildPlaybackCandidates();
    _currentCandidates = candidates;

    if (candidates.isEmpty) {
      setState(() {
        _isLoadingTrack = false;
        _buffering = false;
        _playbackError = '当前曲目没有可用的流媒体地址';
      });
      return;
    }

    // Kick off optional waveform peaks download for audio items silently.
    if (!item.hasVideo && item.audio?.peaks != null) {
      unawaited(_loadPeaksForItem(item, sessionId));
    }

    // Prepare subtitles metadata and proactively load VTT transcript for audio.
    final orderedSubs = item.hasVideo
        ? item.video!.orderedSubtitles
        : item.audio!.orderedSubtitles;
    _indexSubtitleTracks(orderedSubs);

    if (!item.hasVideo && orderedSubs.isNotEmpty) {
      final defaultSub = orderedSubs.first;
      unawaited(_loadTranscriptForSubtitleTrack(item, defaultSub, sessionId));
    }

    await _openCandidate(
      sessionId,
      item: item,
      candidateIndex: 0,
      startOffset: initialPosition,
    );
  }

  void _indexSubtitleTracks(List<NeoSekaiSubtitleTrack> tracks) {
    _subtitleTrackByUrl.clear();
    for (final sub in tracks) {
      final vttUrls = sub.vtt?.candidateUrls ?? const <String>[];
      final assUrls = sub.ass?.candidateUrls ?? const <String>[];
      for (final rawUrl in <String>[...vttUrls, ...assUrls]) {
        _subtitleTrackByUrl[rawUrl] = sub;
        _subtitleTrackByUrl[
            SubtitleMemoryRecord.sanitizeExternalSubtitleRef(rawUrl)] = sub;
      }
    }
  }

  ({
    List<String> urls,
    Map<String, String> titles,
    Map<String, ExternalSubtitleMeta> meta,
  }) _buildExternalSubtitleInitPayload(NeoSekaiItem item) {
    final orderedSubs = item.hasVideo
        ? item.video!.orderedSubtitles
        : (item.audio?.orderedSubtitles ?? const <NeoSekaiSubtitleTrack>[]);

    final urls = <String>[];
    final titles = <String, String>{};
    final meta = <String, ExternalSubtitleMeta>{};

    for (var i = 0; i < orderedSubs.length; i++) {
      final sub = orderedSubs[i];
      final preferredFile = sub.vtt ?? sub.ass;
      final candidateUrls = preferredFile?.candidateUrls ?? const <String>[];
      if (candidateUrls.isEmpty) {
        continue;
      }
      final url = candidateUrls.first;
      urls.add(url);
      titles[url] = sub.displayLabel;
      meta[url] = ExternalSubtitleMeta(
        title: sub.displayLabel,
        language: sub.language ?? '',
        codec: sub.vtt != null ? 'vtt' : (sub.ass != null ? 'ass' : ''),
        streamIndex: i,
        isDefault: sub.isDefault,
      );
    }

    return (urls: urls, titles: titles, meta: meta);
  }

  PlaybackMemoryContext? _memoryContextForItem(NeoSekaiItem item) {
    final unit = _currentUnit;
    if (unit == null) return null;
    return PlaybackMemoryContext(
      videoKey: 'video:neosekai:${widget.args.work.id}:${unit.id}:${item.id}',
      seriesKey: 'series:neosekai:${widget.args.work.id}',
    );
  }

  Future<void> _openCandidate(
    int sessionId, {
    required NeoSekaiItem item,
    required int candidateIndex,
    required Duration startOffset,
  }) async {
    if (!mounted || sessionId != _playbackSessionId) {
      return;
    }
    if (candidateIndex < 0 || candidateIndex >= _currentCandidates.length) {
      return;
    }

    _candidateIndex = candidateIndex;
    _cancelPlayerSubscriptionsSync();
    _isRecoveringError = false;

    final candidate = _currentCandidates[candidateIndex];
    final subtitlePayload = _buildExternalSubtitleInitPayload(item);
    final memoryContext = _memoryContextForItem(item);
    final coverUrl = _resolveArtworkUrl(item);

    final rememberedDelay = memoryContext != null
        ? widget.playbackMemoryRepository
            .resolve(memoryContext)
            .videoSubtitle
            ?.delaySeconds
        : null;

    final initialized = await _playerController.init(
      PlaybackInitParams(
        videoUrl: candidate.url,
        offset: startOffset.inSeconds,
        isLocalPlayback: false,
        videoSourceFormat:
            candidate.isHls ? VideoSourceFormat.hls : VideoSourceFormat.auto,
        bangumiId: 0,
        pluginName: 'NeoSekai',
        episode: _currentTrackIndex + 1,
        danmakuEpisodeNumber: 0,
        httpHeaders: const <String, String>{},
        adBlockerEnabled: false,
        episodeTitle: item.displayTitle,
        referer: '',
        currentRoad: _currentUnitIndex,
        coverUrl: coverUrl,
        bangumiName: widget.args.work.title,
        initialExternalSubtitles: subtitlePayload.urls,
        initialExternalSubtitleTitles: subtitlePayload.titles,
        externalSubtitleMeta: subtitlePayload.meta,
        memoryContext: memoryContext,
        bypassProxy: _isLoopbackUrl(candidate.url),
      ),
    );

    if (!mounted || sessionId != _playbackSessionId) {
      return;
    }

    if (!initialized || _playerController.playback.mediaPlayer == null) {
      await _handlePlaybackError(
        sessionId,
        rawError: '播放器初始化失败',
      );
      return;
    }

    final player = _playerController.playback.mediaPlayer!;
    _attachPlayerSubscriptions(player, sessionId);

    // Apply default subtitle offset_ms from NeoSekai metadata when no user
    // per-track delay override is stored yet.
    final orderedSubs = item.hasVideo
        ? item.video!.orderedSubtitles
        : (item.audio?.orderedSubtitles ?? const <NeoSekaiSubtitleTrack>[]);
    if (orderedSubs.isNotEmpty) {
      final defaultSub = orderedSubs.first;
      if (defaultSub.offsetMs != 0 && rememberedDelay == null) {
        await _playerController.tracks.setSubtitleDelay(
          defaultSub.offsetMs / 1000.0,
        );
      }
    }

    if (!mounted || sessionId != _playbackSessionId) {
      return;
    }

    // Preserve user-chosen playback speed across tracks within this session.
    if (_userSelectedSpeed != null &&
        (_userSelectedSpeed! - _playerController.playback.playerSpeed).abs() >
            0.001) {
      await _playerController.setPlaybackSpeed(_userSelectedSpeed!);
    } else {
      _playbackSpeed = _playerController.playback.playerSpeed;
    }

    if (!mounted || sessionId != _playbackSessionId) {
      return;
    }

    setState(() {
      _isLoadingTrack = false;
      _isRecoveringError = false;
      _playbackError = null;
      _playing = player.state.playing;
      _buffering = player.state.buffering;
      if (player.state.duration > Duration.zero) {
        _duration = player.state.duration;
      }
    });

    // Bind audio_service callbacks AFTER PlayerController.init() completes,
    // because PlayerController._releasePlaybackResources() deactivates the
    // previous session during init.
    await _bindAudioServiceForItem(item, sessionId);

    if (item.hasVideo) {
      _scheduleVideoControlsAutoHide();
    }
  }

  void _attachPlayerSubscriptions(Player player, int sessionId) {
    _cancelPlayerSubscriptionsSync();

    _playingSub = player.stream.playing.listen((isPlaying) {
      if (!mounted || sessionId != _playbackSessionId) return;
      final changed = _playing != isPlaying;
      setState(() {
        _playing = isPlaying;
        if (isPlaying) {
          _completed = false;
          _didHandleCompletion = false;
          if (_duration > Duration.zero ||
              _position > const Duration(milliseconds: 300)) {
            _hasStabilizedPlayback = true;
          }
        }
      });
      if (changed) {
        _syncAudioServiceState();
        if (!isPlaying) {
          _saveProgressNow();
        } else if (_isCurrentVideo) {
          _scheduleVideoControlsAutoHide();
        }
      }
    });

    _bufferingSub = player.stream.buffering.listen((isBuffering) {
      if (!mounted || sessionId != _playbackSessionId) return;
      if (_buffering != isBuffering) {
        setState(() {
          _buffering = isBuffering;
        });
        _syncAudioServiceState();
      }
    });

    _positionSub = player.stream.position.listen((pos) {
      if (!mounted || sessionId != _playbackSessionId) return;
      if (pos > const Duration(milliseconds: 400)) {
        _hasStabilizedPlayback = true;
      }
      if (!_isSeeking) {
        final nextCueIdx = _computeActiveCueIndex(pos);
        final cueChanged = nextCueIdx != _activeCueIndex;
        setState(() {
          _position = pos;
          _activeCueIndex = nextCueIdx;
        });
        if (cueChanged && nextCueIdx >= 0 && !_userScrollingSubtitles) {
          _scrollToActiveCue(nextCueIdx);
        }
      }
    });

    _durationSub = player.stream.duration.listen((dur) {
      if (!mounted || sessionId != _playbackSessionId) return;
      if (dur > Duration.zero && dur != _duration) {
        setState(() {
          _duration = dur;
        });
        _syncAudioServiceState();
      }
    });

    _bufferSub = player.stream.buffer.listen((buf) {
      if (!mounted || sessionId != _playbackSessionId) return;
      if (buf != _bufferedPosition) {
        setState(() {
          _bufferedPosition = buf;
        });
      }
    });

    _rateSub = player.stream.rate.listen((rate) {
      if (!mounted || sessionId != _playbackSessionId) return;
      if ((rate - _playbackSpeed).abs() > 0.001) {
        setState(() {
          _playbackSpeed = rate;
        });
        _syncAudioServiceState();
      }
    });

    _completedSub = player.stream.completed.listen((isCompleted) {
      if (!mounted || sessionId != _playbackSessionId) return;
      if (isCompleted && !_didHandleCompletion && !_isLoadingTrack) {
        if (!_hasStabilizedPlayback && _duration <= Duration.zero) {
          unawaited(
            _handlePlaybackError(
              sessionId,
              rawError: '媒体加载失败（未获取到有效音视频流）',
            ),
          );
          return;
        }
        _didHandleCompletion = true;
        setState(() {
          _completed = true;
          _playing = false;
        });
        _saveProgressNow(completed: true);
        if (_currentTrackIndex + 1 < _playableItems.length) {
          unawaited(
            _openTrack(
              _currentTrackIndex + 1,
              initialPosition: Duration.zero,
            ),
          );
        } else {
          _syncAudioServiceState();
        }
      }
    });

    _errorSub = player.stream.error.listen((errorMsg) {
      if (!mounted || sessionId != _playbackSessionId) return;
      if (_isIgnorableSubtitleStreamError(errorMsg, player)) {
        KazumiLogger().w(
          'NeoSekaiAsmrPlayerPage: ignoring non-fatal subtitle error: $errorMsg',
        );
        return;
      }
      unawaited(_handlePlaybackError(sessionId, rawError: errorMsg));
    });
  }

  void _cancelPlayerSubscriptionsSync() {
    final subs = <StreamSubscription<dynamic>?>[
      _playingSub,
      _bufferingSub,
      _positionSub,
      _durationSub,
      _bufferSub,
      _completedSub,
      _rateSub,
      _errorSub,
    ];
    _playingSub = null;
    _bufferingSub = null;
    _positionSub = null;
    _durationSub = null;
    _bufferSub = null;
    _completedSub = null;
    _rateSub = null;
    _errorSub = null;
    for (final sub in subs) {
      if (sub != null) {
        unawaited(sub.cancel());
      }
    }
  }

  bool _isIgnorableSubtitleStreamError(String rawError, Player player) {
    final lower = rawError.toLowerCase();
    final mentionsSubtitle = lower.contains('.vtt') ||
        lower.contains('.ass') ||
        lower.contains('.srt') ||
        lower.contains('sub-add') ||
        lower.contains('subtitle') ||
        lower.contains('subtitles');
    if (!mentionsSubtitle) {
      return false;
    }
    return _hasStabilizedPlayback ||
        player.state.playing ||
        player.state.duration > Duration.zero;
  }

  Future<void> _handlePlaybackError(
    int sessionId, {
    required String rawError,
  }) async {
    if (!mounted || sessionId != _playbackSessionId || _isRecoveringError) {
      return;
    }
    _isRecoveringError = true;

    final resumePos = _position > Duration.zero ? _position : Duration.zero;
    var item = _currentItem;
    if (item == null) {
      _isRecoveringError = false;
      return;
    }

    KazumiLogger().w(
      'NeoSekaiAsmrPlayerPage: playback error on candidate $_candidateIndex/'
      '${_currentCandidates.length}: $rawError',
    );

    // Step 1: Advance to the next mirror URL in fallbacks[].
    if (_candidateIndex + 1 < _currentCandidates.length) {
      final nextIndex = _candidateIndex + 1;
      setState(() {
        _isLoadingTrack = true;
        _buffering = true;
        _playbackError = null;
      });
      await _openCandidate(
        sessionId,
        item: item,
        candidateIndex: nextIndex,
        startOffset: resumePos,
      );
      return;
    }

    // Step 2: All current candidates exhausted — refresh signed URLs ONCE.
    if (!_hasRefreshedUrlsForTrack) {
      _hasRefreshedUrlsForTrack = true;
      setState(() {
        _isLoadingTrack = true;
        _buffering = true;
        _playbackError = null;
      });
      final refreshed =
          await _refreshCurrentUnitItemsOnce(targetItemId: item.id);
      if (!mounted || sessionId != _playbackSessionId) {
        return;
      }
      if (refreshed != null && (refreshed.hasVideo || refreshed.hasAudio)) {
        item = refreshed;
        final freshCandidates = item.hasVideo
            ? item.video!.buildPlaybackCandidates()
            : item.audio!.buildPlaybackCandidates();
        if (freshCandidates.isNotEmpty) {
          _currentCandidates = freshCandidates;
          final orderedSubs = item.hasVideo
              ? item.video!.orderedSubtitles
              : item.audio!.orderedSubtitles;
          _indexSubtitleTracks(orderedSubs);
          await _openCandidate(
            sessionId,
            item: item,
            candidateIndex: 0,
            startOffset: resumePos,
          );
          return;
        }
      }
    }

    // Step 3: All fallbacks AND signed-URL refresh failed — show error banner.
    if (!mounted || sessionId != _playbackSessionId) {
      return;
    }
    setState(() {
      _isLoadingTrack = false;
      _isRecoveringError = false;
      _buffering = false;
      _playing = false;
      _playbackError = _formatPlaybackErrorMessage(rawError);
    });
    _syncAudioServiceState();
  }

  String _formatPlaybackErrorMessage(String rawError) {
    final lower = rawError.toLowerCase();
    if (lower.contains('403') ||
        lower.contains('401') ||
        lower.contains('410') ||
        lower.contains('forbidden') ||
        lower.contains('expired')) {
      return '媒体链接签名已过期或无权访问，请点击重试刷新地址';
    }
    if (lower.contains('404') || lower.contains('not found')) {
      return '媒体文件不存在或已被移除（404）';
    }
    if (lower.contains('timeout') ||
        lower.contains('timed out') ||
        lower.contains('connection') ||
        lower.contains('network') ||
        lower.contains('resolve') ||
        lower.contains('eof')) {
      return '网络连接中断或流媒体加载超时，请检查网络或代理设置后重试';
    }
    return '媒体播放失败，已尝试所有备用线路，请点击重试';
  }

  // ---------------------------------------------------------------------------
  // Kazumi PlayerTrackController <-> Synchronized VTT transcript bridge
  // ---------------------------------------------------------------------------

  void _onPlayerTracksChanged() {
    if (!mounted) return;
    final item = _currentItem;
    if (item == null) return;

    final tracks = _playerController.tracks;
    final currentSub = tracks.currentSubtitleTrack;

    if (currentSub.id == 'no') {
      setState(() {
        _subtitlesDisabled = true;
        _activeCueIndex = -1;
      });
      return;
    }

    _subtitlesDisabled = false;
    final activePath = tracks.activeExternalSubtitlePath;

    // 1. Try matching against NeoSekai subtitle tracks by URL or display title.
    NeoSekaiSubtitleTrack? matchedNeoSekai;
    if (activePath != null && activePath.isNotEmpty) {
      matchedNeoSekai = _subtitleTrackByUrl[activePath] ??
          _subtitleTrackByUrl[
              SubtitleMemoryRecord.sanitizeExternalSubtitleRef(activePath)];
    }
    if (matchedNeoSekai == null &&
        currentSub.id != 'auto' &&
        currentSub.title != null &&
        currentSub.title!.trim().isNotEmpty) {
      final targetTitle = currentSub.title!.trim();
      final subs = item.hasVideo
          ? item.video!.orderedSubtitles
          : (item.audio?.orderedSubtitles ?? const <NeoSekaiSubtitleTrack>[]);
      for (final sub in subs) {
        if (sub.displayLabel == targetTitle) {
          matchedNeoSekai = sub;
          break;
        }
      }
    }

    if (matchedNeoSekai != null) {
      final matchedFile = matchedNeoSekai.vtt ?? matchedNeoSekai.ass;
      final key =
          'neosekai:${item.id}:${matchedNeoSekai.id}:${matchedFile?.url ?? matchedNeoSekai.displayLabel}';
      if (_loadedSubtitleKey != key) {
        unawaited(
          _loadTranscriptForSubtitleTrack(
            item,
            matchedNeoSekai,
            _playbackSessionId,
          ),
        );
      }
    } else if (activePath != null &&
        activePath.isNotEmpty &&
        !activePath.startsWith('http://') &&
        !activePath.startsWith('https://')) {
      // 2. Local external subtitle file picked by the user via Kazumi's sheet.
      final key = 'local:$activePath';
      if (_loadedSubtitleKey != key) {
        unawaited(
          _loadTranscriptFromLocalFile(
            activePath,
            label: tracks.activeExternalSubtitleLabel ?? '外挂字幕',
            sessionId: _playbackSessionId,
          ),
        );
      }
    } else if (currentSub.id == 'auto' &&
        _subtitleCues.isEmpty &&
        !_subtitleLoading) {
      final subs = item.hasVideo
          ? item.video!.orderedSubtitles
          : (item.audio?.orderedSubtitles ?? const <NeoSekaiSubtitleTrack>[]);
      if (subs.isNotEmpty) {
        unawaited(
          _loadTranscriptForSubtitleTrack(
            item,
            subs.first,
            _playbackSessionId,
          ),
        );
      }
    }

    // Recompute active cue immediately so delay/style adjustments in
    // showPlayerTrackSubtitleSheet update the transcript in real time.
    final nextIdx = _computeActiveCueIndex(_position);
    setState(() {
      _activeCueIndex = nextIdx;
    });
    if (nextIdx >= 0 && !_userScrollingSubtitles) {
      _scrollToActiveCue(nextIdx);
    }
  }

  Future<void> _loadTranscriptForSubtitleTrack(
    NeoSekaiItem item,
    NeoSekaiSubtitleTrack sub,
    int sessionId,
  ) async {
    final file = sub.vtt ?? sub.ass;
    final key =
        'neosekai:${item.id}:${sub.id}:${file?.url ?? sub.displayLabel}';
    if (file == null || file.candidateUrls.isEmpty) {
      if (mounted && sessionId == _playbackSessionId) {
        setState(() {
          _loadedSubtitleKey = key;
          _activeSubtitleLabel = sub.displayLabel;
          _subtitleCues = const <NeoSekaiSubtitleCue>[];
          _activeCueIndex = -1;
          _subtitleLoading = false;
          _subtitleError = null;
        });
      }
      return;
    }

    final loadGen = ++_subtitleLoadGeneration;
    if (mounted) {
      setState(() {
        _loadedSubtitleKey = key;
        _activeSubtitleLabel = sub.displayLabel;
        _subtitleLoading = true;
        _subtitleError = null;
      });
    }

    try {
      final rawText = await widget.service.downloadMediaText(
        file,
        onRefreshExpired: () async {
          final refreshedItem =
              await _refreshCurrentUnitItemsOnce(targetItemId: item.id);
          if (refreshedItem == null) {
            return null;
          }
          final freshSubs = refreshedItem.hasVideo
              ? refreshedItem.video!.orderedSubtitles
              : (refreshedItem.audio?.orderedSubtitles ??
                  const <NeoSekaiSubtitleTrack>[]);
          for (final candidate in freshSubs) {
            if ((sub.id.isNotEmpty && candidate.id == sub.id) ||
                candidate.displayLabel == sub.displayLabel) {
              return candidate.vtt ?? candidate.ass;
            }
          }
          return null;
        },
      );
      if (!mounted ||
          sessionId != _playbackSessionId ||
          loadGen != _subtitleLoadGeneration) {
        return;
      }

      var cues = parseNeoSekaiSubtitles(rawText);
      if (cues.isEmpty && sub.ass != null) {
        cues = _parseAssDialogueFallback(rawText);
      }

      _cueItemKeys.clear();
      final nextActive = _computeActiveCueIndex(_position, cuesOverride: cues);
      setState(() {
        _subtitleCues = cues;
        _activeCueIndex = nextActive;
        _subtitleLoading = false;
        _subtitleError = null;
      });
      if (nextActive >= 0) {
        _scrollToActiveCue(nextActive);
      }
    } catch (e) {
      if (!mounted ||
          sessionId != _playbackSessionId ||
          loadGen != _subtitleLoadGeneration) {
        return;
      }
      KazumiLogger().w(
        'NeoSekaiAsmrPlayerPage: failed to load subtitle transcript',
        error: e,
      );
      setState(() {
        _subtitleLoading = false;
        _subtitleError = e is NeoSekaiException ? e.message : '字幕文本加载失败';
      });
    }
  }

  Future<void> _loadTranscriptFromLocalFile(
    String filePath, {
    required String label,
    required int sessionId,
  }) async {
    final loadGen = ++_subtitleLoadGeneration;
    final key = 'local:$filePath';
    setState(() {
      _loadedSubtitleKey = key;
      _activeSubtitleLabel = label;
      _subtitleLoading = true;
      _subtitleError = null;
    });

    try {
      final rawText = await File(filePath).readAsString();
      if (!mounted ||
          sessionId != _playbackSessionId ||
          loadGen != _subtitleLoadGeneration) {
        return;
      }
      var cues = parseNeoSekaiSubtitles(rawText);
      if (cues.isEmpty) {
        cues = _parseAssDialogueFallback(rawText);
      }
      _cueItemKeys.clear();
      final nextActive = _computeActiveCueIndex(_position, cuesOverride: cues);
      setState(() {
        _subtitleCues = cues;
        _activeCueIndex = nextActive;
        _subtitleLoading = false;
        _subtitleError = null;
      });
      if (nextActive >= 0) {
        _scrollToActiveCue(nextActive);
      }
    } catch (e) {
      if (!mounted ||
          sessionId != _playbackSessionId ||
          loadGen != _subtitleLoadGeneration) {
        return;
      }
      setState(() {
        _subtitleLoading = false;
        _subtitleError = '无法解析本地字幕文件';
      });
    }
  }

  int _computeActiveCueIndex(
    Duration playbackPosition, {
    List<NeoSekaiSubtitleCue>? cuesOverride,
  }) {
    final cues = cuesOverride ?? _subtitleCues;
    if (cues.isEmpty || _subtitlesDisabled) {
      return -1;
    }
    // Positive sub-delay shifts subtitles later, so lookup at (pos - delay).
    final delayMs =
        (_playerController.tracks.subtitleDelaySeconds * 1000).round();
    final adjusted = playbackPosition - Duration(milliseconds: delayMs);
    if (adjusted < Duration.zero) {
      return -1;
    }
    return findActiveNeoSekaiCueIndex(cues, adjusted);
  }

  void _scrollToActiveCue(int index) {
    if (index < 0 || index >= _subtitleCues.length) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_subtitleScrollController.hasClients) {
        return;
      }
      final ctx = _cueItemKeys[index]?.currentContext;
      if (ctx != null) {
        unawaited(
          Scrollable.ensureVisible(
            ctx,
            alignment: 0.35,
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
          ),
        );
        return;
      }
      final maxExtent = _subtitleScrollController.position.maxScrollExtent;
      if (maxExtent <= 0 || _subtitleCues.length <= 1) {
        return;
      }
      final approx =
          (index / (_subtitleCues.length - 1)).clamp(0.0, 1.0) * maxExtent;
      _subtitleScrollController.jumpTo(approx);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final builtCtx = _cueItemKeys[index]?.currentContext;
        if (builtCtx != null) {
          unawaited(
            Scrollable.ensureVisible(
              builtCtx,
              alignment: 0.35,
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
            ),
          );
        }
      });
    });
  }

  Future<void> _seekToSubtitleCue(NeoSekaiSubtitleCue cue) async {
    final delayMs =
        (_playerController.tracks.subtitleDelaySeconds * 1000).round();
    final rawTarget = cue.start + Duration(milliseconds: delayMs);
    final clampedTarget = rawTarget < Duration.zero ? Duration.zero : rawTarget;
    _userScrollingSubtitles = false;
    await _handleSeek(clampedTarget);
  }

  // ---------------------------------------------------------------------------
  // Optional peaks.json loading & parsing
  // ---------------------------------------------------------------------------

  Future<void> _loadPeaksForItem(NeoSekaiItem item, int sessionId) async {
    final peaksFile = item.audio?.peaks;
    if (peaksFile == null || peaksFile.candidateUrls.isEmpty) {
      return;
    }
    final gen = ++_peaksLoadGeneration;
    try {
      final raw = await widget.service.downloadMediaText(
        peaksFile,
        onRefreshExpired: () async {
          final refreshed =
              await _refreshCurrentUnitItemsOnce(targetItemId: item.id);
          return refreshed?.audio?.peaks;
        },
      );
      if (!mounted ||
          sessionId != _playbackSessionId ||
          gen != _peaksLoadGeneration) {
        return;
      }
      final parsed = _parseNormalizedPeaks(raw, targetBars: 76);
      if (parsed != null && parsed.isNotEmpty) {
        setState(() {
          _waveformPeaks = parsed;
        });
      }
    } catch (_) {
      // Silently ignore peaks download/parse failures and fall back to Slider.
    }
  }

  static List<double>? _parseNormalizedPeaks(
    String raw, {
    int targetBars = 76,
  }) {
    try {
      final decoded = jsonDecode(raw);
      List<dynamic>? rawList;
      if (decoded is List) {
        rawList = decoded;
      } else if (decoded is Map) {
        for (final key in const <String>[
          'data',
          'peaks',
          'waveform',
          'samples',
          'values',
        ]) {
          final val = decoded[key];
          if (val is List) {
            rawList = val;
            break;
          }
          if (val is Map && val['peaks'] is List) {
            rawList = val['peaks'] as List<dynamic>;
            break;
          }
        }
        if (rawList == null && decoded['channels'] is List) {
          final channels = decoded['channels'] as List<dynamic>;
          if (channels.isNotEmpty && channels.first is List) {
            rawList = channels.first as List<dynamic>;
          }
        }
      }
      if (rawList == null || rawList.isEmpty) {
        return null;
      }

      final magnitudes = <double>[];
      var maxAmp = 0.0;
      for (final entry in rawList) {
        if (entry is num && entry.isFinite) {
          final amp = entry.abs().toDouble();
          magnitudes.add(amp);
          if (amp > maxAmp) {
            maxAmp = amp;
          }
        }
      }
      if (magnitudes.isEmpty || maxAmp <= 0) {
        return null;
      }

      final scale = maxAmp > 1.0 ? maxAmp : 1.0;
      final normalized = <double>[
        for (final amp in magnitudes) (amp / scale).clamp(0.06, 1.0),
      ];

      if (normalized.length <= targetBars) {
        return List<double>.unmodifiable(normalized);
      }

      final bucketSize = normalized.length / targetBars;
      final downsampled = <double>[];
      for (var i = 0; i < targetBars; i++) {
        final start = (i * bucketSize).floor();
        final end = math.min(normalized.length, ((i + 1) * bucketSize).ceil());
        var bucketPeak = 0.06;
        for (var j = start; j < end; j++) {
          if (normalized[j] > bucketPeak) {
            bucketPeak = normalized[j];
          }
        }
        downsampled.add(bucketPeak);
      }
      return List<double>.unmodifiable(downsampled);
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // AudioController (background playback & lockscreen / SMTC integration)
  // ---------------------------------------------------------------------------

  Future<void> _bindAudioServiceForItem(
    NeoSekaiItem item,
    int sessionId,
  ) async {
    try {
      await widget.audioController.bindCallbacks(
        onPlay: _handlePlay,
        onPause: _handlePause,
        onSkipToNext: _handleNextTrack,
        onSkipToPrevious: _handlePreviousTrack,
        onSeek: _handleSeek,
        artworkUrl: _resolveArtworkUrl(item),
      );
      if (!mounted || sessionId != _playbackSessionId) {
        return;
      }
      _syncAudioServiceState();
    } catch (e) {
      KazumiLogger().w(
        'NeoSekaiAsmrPlayerPage: failed to bind AudioController callbacks',
        error: e,
      );
    }
  }

  void _syncAudioServiceState() {
    final item = _currentItem;
    final unit = _currentUnit;
    if (item == null || unit == null) {
      return;
    }

    final effectiveDuration = _duration > Duration.zero
        ? _duration
        : _estimatedItemDuration(item);

    unawaited(
      widget.audioController.updateSession(
        mediaId: 'neosekai_${widget.args.work.id}_${unit.id}_${item.id}',
        title: item.displayTitle,
        album: widget.args.work.title,
        artist: _artistDisplayName,
        duration: effectiveDuration > Duration.zero ? effectiveDuration : null,
        playing: _playing,
        loading: _isLoadingTrack,
        buffering: _buffering,
        completed: _completed,
        updatePosition: _position,
        bufferedPosition: _bufferedPosition,
        speed: _playbackSpeed,
        queueIndex: _currentTrackIndex,
        canSkipToNext: _currentTrackIndex + 1 < _playableItems.length,
        canSkipToPrevious: _currentTrackIndex > 0,
      ),
    );
  }

  void _onPeriodicTick(Timer timer) {
    if (!mounted) return;
    if (_playableItems.isEmpty) return;

    _playerController.syncPlaybackState();
    _syncAudioServiceState();

    if (_playing && !_isLoadingTrack) {
      _progressSaveTick++;
      if (_progressSaveTick >= 5) {
        _progressSaveTick = 0;
        _saveProgressNow();
      }
    }
  }

  void _saveProgressNow({bool completed = false}) {
    final unit = _currentUnit;
    final item = _currentItem;
    if (unit == null || item == null) {
      return;
    }
    final dur = _duration > Duration.zero
        ? _duration
        : _estimatedItemDuration(item);
    final pos = completed ? dur : _position;

    unawaited(
      widget.service.saveAsmrProgress(
        NeoSekaiAsmrProgress(
          workId: widget.args.work.id,
          unitId: unit.id,
          itemId: item.id,
          itemIndex: _currentTrackIndex,
          positionMs: pos.inMilliseconds,
          durationMs: dur.inMilliseconds,
          updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Transport & player actions
  // ---------------------------------------------------------------------------

  Future<void> _handlePlay() async {
    if (_completed) {
      await _playerController.seek(Duration.zero, enableSync: false);
    }
    await _playerController.play(enableSync: false);
    _syncAudioServiceState();
  }

  Future<void> _handlePause() async {
    await _playerController.pause(enableSync: false);
    _saveProgressNow();
    _syncAudioServiceState();
  }

  Future<void> _handlePlayOrPause() async {
    if (_playing) {
      await _handlePause();
    } else {
      await _handlePlay();
    }
  }

  Future<void> _handleSeek(Duration target) async {
    final maxDur = _duration;
    var clamped = target < Duration.zero ? Duration.zero : target;
    if (maxDur > Duration.zero && clamped > maxDur) {
      clamped = maxDur;
    }
    setState(() {
      _position = clamped;
      _activeCueIndex = _computeActiveCueIndex(clamped);
    });
    await _playerController.seek(clamped, enableSync: false);
    _saveProgressNow();
    _syncAudioServiceState();
    if (_activeCueIndex >= 0 && !_userScrollingSubtitles) {
      _scrollToActiveCue(_activeCueIndex);
    }
  }

  Future<void> _handleSkipRelative(Duration delta) async {
    final base = _isSeeking ? _seekPreviewPosition : _position;
    await _handleSeek(base + delta);
  }

  Future<void> _handlePreviousTrack() async {
    if (_currentTrackIndex <= 0) {
      await _handleSeek(Duration.zero);
      return;
    }
    await _openTrack(_currentTrackIndex - 1);
  }

  Future<void> _handleNextTrack() async {
    if (_currentTrackIndex + 1 >= _playableItems.length) {
      return;
    }
    await _openTrack(_currentTrackIndex + 1);
  }

  Future<void> _handleSelectSpeed(double speed) async {
    _userSelectedSpeed = speed;
    await _playerController.setPlaybackSpeed(speed);
    if (!mounted) return;
    setState(() {
      _playbackSpeed = speed;
    });
    _syncAudioServiceState();
  }

  Future<void> _setVideoFullscreen(bool fullscreen) async {
    if (_isVideoFullscreen == fullscreen) {
      return;
    }
    setState(() {
      _isVideoFullscreen = fullscreen;
      _showVideoControls = true;
    });
    _playerController.panel.showVideoController = true;
    await DisplayModeService.applyVideoFullscreen(fullscreen);
    await DisplayModeService.setSystemBarsHidden(
      owner: this,
      hidden: fullscreen,
    );
    if (fullscreen) {
      _scheduleVideoControlsAutoHide();
    } else {
      _videoControlsHideTimer?.cancel();
      _videoControlsHideTimer = null;
    }
  }

  void _toggleVideoControls() {
    final nextVisible = !_showVideoControls;
    setState(() {
      _showVideoControls = nextVisible;
    });
    _playerController.panel.showVideoController = nextVisible;
    if (nextVisible) {
      _scheduleVideoControlsAutoHide();
    } else {
      _videoControlsHideTimer?.cancel();
      _videoControlsHideTimer = null;
    }
  }

  void _scheduleVideoControlsAutoHide() {
    _videoControlsHideTimer?.cancel();
    if (!_playing || !_isCurrentVideo) {
      return;
    }
    _videoControlsHideTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted || !_playing || !_isCurrentVideo) return;
      setState(() {
        _showVideoControls = false;
      });
      _playerController.panel.showVideoController = false;
    });
  }

  // ---------------------------------------------------------------------------
  // Sheets: Subtitle (Kazumi real sheet), Track list, Unit switcher, Bonus
  // ---------------------------------------------------------------------------

  Future<void> _pickExternalSubtitle() async {
    if (_pickingExternalSubtitle) return;
    _pickingExternalSubtitle = true;
    try {
      final picked = await _mediaPicker.pickSubtitle();
      if (!mounted || picked == null) return;
      final ok = await _playerController.loadExternalSubtitle(
        picked.uri,
        title: picked.title,
      );
      if (!mounted) return;
      KazumiDialog.showToast(
        context: context,
        message: ok ? '已加载字幕：${picked.title}' : '外挂字幕加载失败，请检查文件格式',
      );
    } finally {
      _pickingExternalSubtitle = false;
    }
  }

  Future<void> _openSubtitleSheet({int initialTabIndex = 0}) async {
    await showPlayerTrackSubtitleSheet(
      context: context,
      playerController: _playerController,
      onPickExternalSubtitle: _pickExternalSubtitle,
      initialTabIndex: initialTabIndex,
    );
  }

  Future<void> _showTrackListSheet() async {
    await showAdaptiveBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final colors = Theme.of(context).colorScheme;
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                MaterialBottomSheetHeader(
                  title: '播放列表（${_playableItems.length}）',
                  description: _currentUnit?.title,
                  onClose: () => Navigator.of(sheetContext).pop(),
                ),
                Flexible(
                  child: ListView.builder(
                    padding: materialBottomSheetContentPadding,
                    itemCount:
                        _playableItems.length + (_hasMoreUnitItems ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (index >= _playableItems.length) {
                        return Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Center(
                            child: FilledButton.tonal(
                              onPressed: _loadingMoreItems
                                  ? null
                                  : () async {
                                      await _loadMoreUnitItems();
                                      if (sheetContext.mounted) {
                                        setSheetState(() {});
                                      }
                                    },
                              child: Text(
                                _loadingMoreItems ? '加载中…' : '加载更多曲目',
                              ),
                            ),
                          ),
                        );
                      }
                      final track = _playableItems[index];
                      final isSelected = index == _currentTrackIndex;
                      final durLabel = _formatTrackDurationLabel(track);
                      final subCount = track.hasVideo
                          ? track.video!.subtitles.length
                          : (track.audio?.subtitles.length ?? 0);
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Material(
                          color: isSelected
                              ? colors.primaryContainer.withValues(alpha: 0.55)
                              : colors.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(14),
                          clipBehavior: Clip.antiAlias,
                          child: ListTile(
                            leading: CircleAvatar(
                              radius: 16,
                              backgroundColor: isSelected
                                  ? colors.primary
                                  : colors.surfaceContainerHighest,
                              foregroundColor: isSelected
                                  ? colors.onPrimary
                                  : colors.onSurfaceVariant,
                              child: Icon(
                                track.hasVideo
                                    ? Icons.videocam_rounded
                                    : (isSelected && _playing
                                        ? Icons.graphic_eq_rounded
                                        : Icons.headphones_rounded),
                                size: 17,
                              ),
                            ),
                            title: Text(
                              track.displayTitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontWeight: isSelected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: isSelected
                                    ? colors.primary
                                    : colors.onSurface,
                              ),
                            ),
                            subtitle: (durLabel.isNotEmpty || subCount > 0)
                                ? Text(
                                    <String>[
                                      if (track.hasVideo) '视频' else '音频',
                                      if (durLabel.isNotEmpty) durLabel,
                                      if (subCount > 0) '$subCount 字幕',
                                    ].join(' · '),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: colors.onSurfaceVariant,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  )
                                : null,
                            trailing: isSelected
                                ? Icon(
                                    Icons.check_rounded,
                                    color: colors.primary,
                                  )
                                : null,
                            onTap: () {
                              Navigator.of(sheetContext).pop();
                              if (index != _currentTrackIndex) {
                                unawaited(_openTrack(index));
                              }
                            },
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _showUnitSwitcherSheet() async {
    if (_units.isEmpty) return;
    await showAdaptiveBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        final colors = Theme.of(sheetContext).colorScheme;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            MaterialBottomSheetHeader(
              title: '切换分组（${_units.length}）',
              description: widget.args.work.title,
              onClose: () => Navigator.of(sheetContext).pop(),
            ),
            Flexible(
              child: ListView.builder(
                padding: materialBottomSheetContentPadding,
                itemCount: _units.length,
                itemBuilder: (context, index) {
                  final unit = _units[index];
                  final isSelected = index == _currentUnitIndex;
                  final parts = <String>[
                    if (unit.itemCount > 0) '${unit.itemCount} 项',
                    if (unit.formattedDuration.isNotEmpty)
                      unit.formattedDuration,
                  ];
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Material(
                      color: isSelected
                          ? colors.primaryContainer.withValues(alpha: 0.55)
                          : colors.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(14),
                      clipBehavior: Clip.antiAlias,
                      child: ListTile(
                        leading: Icon(
                          Icons.folder_outlined,
                          color: isSelected
                              ? colors.primary
                              : colors.onSurfaceVariant,
                        ),
                        title: Text(
                          unit.title.trim().isEmpty
                              ? '分组 ${index + 1}'
                              : unit.title.trim(),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight:
                                isSelected ? FontWeight.w700 : FontWeight.w500,
                            color: isSelected
                                ? colors.primary
                                : colors.onSurface,
                          ),
                        ),
                        subtitle: parts.isNotEmpty
                            ? Text(
                                parts.join(' · '),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: colors.onSurfaceVariant,
                                ),
                              )
                            : null,
                        trailing: isSelected
                            ? Icon(Icons.check_rounded, color: colors.primary)
                            : null,
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          if (index != _currentUnitIndex) {
                            unawaited(_loadUnit(index));
                          }
                        },
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _openBonusImagesInViewer(int initialIndex) async {
    if (_bonusImageItems.isEmpty) return;

    // Refresh unit URLs once if any illustration URL is expired before opening.
    final anyExpired = _bonusImageItems.any(
      (item) =>
          item.image?.isExpiredFor(NeoSekaiImageStyle.original) ?? false,
    );
    if (anyExpired) {
      await _refreshCurrentUnitItemsOnce();
      if (!mounted) return;
    }

    final urls = <String>[];
    for (final item in _bonusImageItems) {
      final candidates =
          item.image?.candidateUrlsFor(NeoSekaiImageStyle.original) ??
              const <String>[];
      if (candidates.isNotEmpty) {
        urls.add(candidates.first);
      }
    }
    if (urls.isEmpty || !mounted) {
      KazumiDialog.showToast(
        context: context,
        message: '暂无可预览的插画地址',
      );
      return;
    }

    await ImageViewer.show(
      context,
      imageUrls: urls,
      initialIndex: initialIndex.clamp(0, urls.length - 1),
    );
  }

  Future<void> _previewCoverImage() async {
    final cover = _activeCoverMedia;
    if (cover == null) return;
    final candidates = cover.candidateUrlsFor(NeoSekaiImageStyle.original);
    if (candidates.isEmpty) return;
    await ImageViewer.show(context, imageUrls: <String>[candidates.first]);
  }

  Future<void> _showBonusImagesSheet() async {
    if (_bonusImageItems.isEmpty) return;
    await showAdaptiveBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            MaterialBottomSheetHeader(
              title: '特典插画（${_bonusImageItems.length}）',
              description: '点击图片可全屏缩放预览',
              onClose: () => Navigator.of(sheetContext).pop(),
            ),
            Flexible(
              child: _BonusImageGalleryGrid(
                items: _bonusImageItems,
                padding: materialBottomSheetContentPadding,
                onTapImage: (index) {
                  Navigator.of(sheetContext).pop();
                  unawaited(_openBonusImagesInViewer(index));
                },
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _showBonusTextSheet() async {
    if (_bonusTextItems.isEmpty) return;
    await showAdaptiveBottomSheet<void>(
      context: context,
      maxHeightFactor: 0.85,
      builder: (sheetContext) {
        return _BonusTextSheetContent(
          items: _bonusTextItems,
          service: widget.service,
          onRefreshTextFile: (item) async {
            final refreshed =
                await _refreshCurrentUnitItemsOnce(targetItemId: item.id);
            return refreshed?.text?.file;
          },
          onClose: () => Navigator.of(sheetContext).pop(),
        );
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Helper utilities
  // ---------------------------------------------------------------------------

  NeoSekaiImageMedia? get _activeCoverMedia {
    final item = _currentItem;
    return item?.audio?.cover ?? item?.video?.cover ?? widget.args.work.cover;
  }

  String? _resolveArtworkUrl(NeoSekaiItem? item) {
    final cover =
        item?.audio?.cover ?? item?.video?.cover ?? widget.args.work.cover;
    final urls =
        cover?.candidateUrlsFor(NeoSekaiImageStyle.large) ?? const <String>[];
    return urls.isNotEmpty ? urls.first : null;
  }

  static Duration _estimatedItemDuration(NeoSekaiItem item) {
    final seconds = item.hasVideo ? item.video?.duration : item.audio?.duration;
    if (seconds == null || !seconds.isFinite || seconds <= 0) {
      return Duration.zero;
    }
    return Duration(milliseconds: (seconds * 1000).round());
  }

  static String _formatTrackDurationLabel(NeoSekaiItem item) {
    final seconds = item.hasVideo ? item.video?.duration : item.audio?.duration;
    return formatNeoSekaiDuration(seconds);
  }

  static String _formatClock(Duration d) {
    final safe = d < Duration.zero ? Duration.zero : d;
    final totalSeconds = safe.inSeconds;
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final secs = totalSeconds % 60;
    final mm = minutes.toString().padLeft(2, '0');
    final ss = secs.toString().padLeft(2, '0');
    if (hours > 0) {
      return '$hours:$mm:$ss';
    }
    return '$mm:$ss';
  }

  static String _formatSpeed(double speed) {
    if ((speed - speed.roundToDouble()).abs() < 0.01) {
      return '${speed.toStringAsFixed(1)}x';
    }
    final formatted = speed.toStringAsFixed(2);
    return '${formatted.endsWith('0') ? formatted.substring(0, formatted.length - 1) : formatted}x';
  }

  static bool _isLoopbackUrl(String rawUrl) {
    final host = Uri.tryParse(rawUrl)?.host.trim().toLowerCase() ?? '';
    return host == 'localhost' ||
        host == '127.0.0.1' ||
        host == '::1' ||
        host.endsWith('.localhost');
  }

  static List<NeoSekaiSubtitleCue> _parseAssDialogueFallback(String raw) {
    final lines = raw
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n');
    final cues = <NeoSekaiSubtitleCue>[];
    final overrideTags = RegExp(r'\{[^}]*\}');
    for (final line in lines) {
      final trimmed = line.trim();
      if (!trimmed.startsWith('Dialogue:')) {
        continue;
      }
      final body = trimmed.substring('Dialogue:'.length).trim();
      // Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
      final parts = body.split(',');
      if (parts.length < 10) continue;
      final start = _parseAssTimestamp(parts[1].trim());
      final end = _parseAssTimestamp(parts[2].trim());
      if (start == null || end == null) continue;
      final rawText = parts.sublist(9).join(',');
      final cleaned = rawText
          .replaceAll(overrideTags, '')
          .replaceAll(r'\N', '\n')
          .replaceAll(r'\n', '\n')
          .replaceAll(r'\h', ' ')
          .trim();
      if (cleaned.isEmpty) continue;
      cues.add(
        NeoSekaiSubtitleCue(
          start: start,
          end: end < start ? start : end,
          text: cleaned,
        ),
      );
    }
    cues.sort((a, b) => a.start.compareTo(b.start));
    return List<NeoSekaiSubtitleCue>.unmodifiable(cues);
  }

  static Duration? _parseAssTimestamp(String raw) {
    final segments = raw.split(':');
    if (segments.length != 3) return null;
    final hours = int.tryParse(segments[0]);
    final minutes = int.tryParse(segments[1]);
    if (hours == null || minutes == null) return null;
    final secParts = segments[2].split('.');
    final seconds = int.tryParse(secParts[0]);
    if (seconds == null) return null;
    var millis = 0;
    if (secParts.length > 1 && secParts[1].isNotEmpty) {
      final frac = secParts[1].length >= 3
          ? secParts[1].substring(0, 3)
          : secParts[1].padRight(3, '0');
      millis = int.tryParse(frac) ?? 0;
    }
    return Duration(
      hours: hours,
      minutes: minutes,
      seconds: seconds,
      milliseconds: millis,
    );
  }

  // ---------------------------------------------------------------------------
  // Build UI
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_isVideoFullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _isVideoFullscreen) {
          unawaited(_setVideoFullscreen(false));
        }
      },
      child: _isVideoFullscreen
          ? _buildFullscreenVideoScaffold(context)
          : _buildStandardScaffold(context),
    );
  }

  Widget _buildFullscreenVideoScaffold(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: _buildVideoSurfaceWithControls(context, fullscreen: true),
    );
  }

  Widget _buildStandardScaffold(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final unitTitle = _currentUnit?.title.trim() ?? '';

    return Scaffold(
      backgroundColor: colors.surface,
      appBar: AppBar(
        titleSpacing: 0,
        title: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: _units.length > 1 ? _showUnitSwitcherSheet : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.args.work.title.trim().isEmpty
                      ? '音声播放'
                      : widget.args.work.title.trim(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (unitTitle.isNotEmpty)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          unitTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (_units.length > 1)
                        Icon(
                          Icons.arrow_drop_down_rounded,
                          size: 16,
                          color: colors.onSurfaceVariant,
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ),
        actions: [
          if (_bonusImageItems.isNotEmpty && !_isIllustrationOnlyUnit)
            IconButton(
              tooltip: '特典插画（${_bonusImageItems.length}）',
              onPressed: _showBonusImagesSheet,
              icon: Badge.count(
                count: _bonusImageItems.length,
                child: const Icon(Icons.photo_library_outlined),
              ),
            ),
          if (_bonusTextItems.isNotEmpty && !_isTextOnlyUnit)
            IconButton(
              tooltip: '台本（${_bonusTextItems.length}）',
              onPressed: _showBonusTextSheet,
              icon: const Icon(Icons.description_outlined),
            ),
          if (_units.length > 1)
            IconButton(
              tooltip: '切换分组',
              onPressed: _showUnitSwitcherSheet,
              icon: const Icon(Icons.folder_copy_outlined),
            ),
          if (_playableItems.length > 1)
            IconButton(
              tooltip: '播放列表',
              onPressed: _showTrackListSheet,
              icon: const Icon(Icons.queue_music_rounded),
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: _buildBody(context),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loadingUnit) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 16),
            Text('正在加载曲目列表…'),
          ],
        ),
      );
    }

    if (_unitError != null) {
      return _buildErrorState(
        context,
        message: _unitError!,
        onRetry: () {
          if (_units.isEmpty) {
            unawaited(_bootstrapUnitsAndLoad());
          } else {
            unawaited(_loadUnit(_currentUnitIndex));
          }
        },
      );
    }

    if (_isIllustrationOnlyUnit) {
      return _buildIllustrationOnlyBody(context);
    }

    if (_isTextOnlyUnit) {
      return _buildTextOnlyBody(context);
    }

    if (_playableItems.isEmpty) {
      return _buildEmptyUnitState(context);
    }

    if (_isCurrentVideo) {
      return _buildVideoModeBody(context);
    }

    return _buildAudioModeBody(context);
  }

  Widget _buildErrorState(
    BuildContext context, {
    required String message,
    required VoidCallback onRetry,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline_rounded,
                size: 48,
                color: colors.error,
              ),
              const SizedBox(height: 12),
              Text(
                message,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('重试'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyUnitState(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.headphones_outlined,
              size: 48,
              color: colors.onSurfaceVariant.withValues(alpha: 0.7),
            ),
            const SizedBox(height: 12),
            Text(
              '当前分组暂无可播放的内容',
              style: theme.textTheme.titleMedium,
            ),
            if (_units.length > 1) ...[
              const SizedBox(height: 16),
              FilledButton.tonalIcon(
                onPressed: _showUnitSwitcherSheet,
                icon: const Icon(Icons.folder_copy_outlined),
                label: const Text('切换其他分组'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Illustration-only & Text-only graceful views
  // ---------------------------------------------------------------------------

  Widget _buildIllustrationOnlyBody(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Icon(
                Icons.photo_library_outlined,
                size: 20,
                color: colors.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '特典插画（${_bonusImageItems.length} 张）',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (_bonusTextItems.isNotEmpty)
                TextButton.icon(
                  onPressed: _showBonusTextSheet,
                  icon: const Icon(Icons.description_outlined, size: 18),
                  label: const Text('台本'),
                ),
            ],
          ),
        ),
        Expanded(
          child: _BonusImageGalleryGrid(
            items: _bonusImageItems,
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            hasMore: _hasMoreUnitItems,
            loadingMore: _loadingMoreItems,
            onLoadMore: _loadMoreUnitItems,
            onTapImage: (index) => unawaited(_openBonusImagesInViewer(index)),
          ),
        ),
      ],
    );
  }

  Widget _buildTextOnlyBody(BuildContext context) {
    return _BonusTextSheetContent(
      items: _bonusTextItems,
      service: widget.service,
      onRefreshTextFile: (item) async {
        final refreshed =
            await _refreshCurrentUnitItemsOnce(targetItemId: item.id);
        return refreshed?.text?.file;
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Playback error banner
  // ---------------------------------------------------------------------------

  Widget _buildPlaybackErrorBanner(BuildContext context) {
    final error = _playbackError;
    if (error == null) {
      return const SizedBox.shrink();
    }
    final colors = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(
            Icons.warning_amber_rounded,
            color: colors.onErrorContainer,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              error,
              style: TextStyle(
                color: colors.onErrorContainer,
                fontSize: 13,
              ),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton.tonal(
            style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact,
              backgroundColor: colors.error,
              foregroundColor: colors.onError,
            ),
            onPressed: () {
              final resume = _position;
              unawaited(
                _openTrack(
                  _currentTrackIndex,
                  initialPosition: resume,
                  forceRefreshUrls: true,
                ),
              );
            },
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Video Mode UI (uses Kazumi's real PlayerItemSurface & subtitle sheet)
  // ---------------------------------------------------------------------------

  Widget _buildVideoModeBody(BuildContext context) {
    final item = _currentItem!;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final size = MediaQuery.sizeOf(context);
    final maxVideoHeight = math.min(size.height * 0.48, 440.0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxVideoHeight),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: _buildVideoSurfaceWithControls(context, fullscreen: false),
          ),
        ),
        _buildPlaybackErrorBanner(context),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.displayTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (_artistDisplayName.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        _artistDisplayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _buildSpeedPopupButton(context, compact: true),
              const SizedBox(width: 6),
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: _openSubtitleSheet,
                icon: const Icon(Icons.subtitles_outlined, size: 18),
                label: const Text('字幕'),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _buildInlineTrackList(context),
        ),
      ],
    );
  }

  Widget _buildVideoSurfaceWithControls(
    BuildContext context, {
    required bool fullscreen,
  }) {
    final item = _currentItem;
    final totalDur = _duration > Duration.zero
        ? _duration
        : (item != null ? _estimatedItemDuration(item) : Duration.zero);
    final displayPos = _isSeeking ? _seekPreviewPosition : _position;
    final maxMs = totalDur.inMilliseconds > 0
        ? totalDur.inMilliseconds.toDouble()
        : 1.0;
    final currentMs = displayPos.inMilliseconds.toDouble().clamp(0.0, maxMs);
    final bufferedMs =
        _bufferedPosition.inMilliseconds.toDouble().clamp(0.0, maxMs);

    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          PlayerItemSurface(
            playerController: _playerController,
            fillsWindow: fullscreen,
            isFullscreen: fullscreen,
          ),
          GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: _toggleVideoControls,
            onDoubleTap: () => unawaited(_handlePlayOrPause()),
          ),
          if (_isLoadingTrack || _buffering)
            const Center(
              child: CircularProgressIndicator(color: Colors.white),
            ),
          if (_showVideoControls) ...[
            // Top gradient bar (especially useful in fullscreen).
            if (fullscreen)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: <Color>[Colors.black87, Colors.transparent],
                    ),
                  ),
                  child: SafeArea(
                    bottom: false,
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: '退出全屏',
                          onPressed: () => unawaited(_setVideoFullscreen(false)),
                          icon: const Icon(
                            Icons.arrow_back_rounded,
                            color: Colors.white,
                          ),
                        ),
                        Expanded(
                          child: Text(
                            item?.displayTitle ?? '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        _buildSpeedPopupButton(
                          context,
                          compact: true,
                          onDarkOverlay: true,
                        ),
                        IconButton(
                          tooltip: '音轨与字幕',
                          onPressed: _openSubtitleSheet,
                          icon: const Icon(
                            Icons.subtitles_outlined,
                            color: Colors.white,
                          ),
                        ),
                        if (_playableItems.length > 1)
                          IconButton(
                            tooltip: '播放列表',
                            onPressed: _showTrackListSheet,
                            icon: const Icon(
                              Icons.queue_music_rounded,
                              color: Colors.white,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            // Center play/pause button when not buffering.
            if (!_isLoadingTrack && !_buffering)
              Center(
                child: Material(
                  color: Colors.black54,
                  shape: const CircleBorder(),
                  child: IconButton(
                    iconSize: 40,
                    color: Colors.white,
                    tooltip: _playing ? '暂停' : '播放',
                    onPressed: () {
                      unawaited(_handlePlayOrPause());
                      _scheduleVideoControlsAutoHide();
                    },
                    icon: Icon(
                      _playing
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                    ),
                  ),
                ),
              ),
            // Bottom transport overlay.
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: <Color>[Colors.black87, Colors.transparent],
                  ),
                ),
                padding: EdgeInsets.fromLTRB(
                  12,
                  16,
                  12,
                  fullscreen ? MediaQuery.paddingOf(context).bottom + 8 : 6,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Text(
                          _formatClock(displayPos),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                        Expanded(
                          child: SliderTheme(
                            data: SliderTheme.of(context).copyWith(
                              trackHeight: 3,
                              thumbShape: const RoundSliderThumbShape(
                                enabledThumbRadius: 6,
                              ),
                              overlayShape: const RoundSliderOverlayShape(
                                overlayRadius: 14,
                              ),
                              activeTrackColor:
                                  Theme.of(context).colorScheme.primary,
                              inactiveTrackColor: Colors.white30,
                              secondaryActiveTrackColor: Colors.white54,
                              thumbColor: Colors.white,
                            ),
                            child: Slider(
                              value: currentMs,
                              secondaryTrackValue: bufferedMs,
                              min: 0,
                              max: maxMs,
                              onChangeStart: totalDur > Duration.zero
                                  ? (_) {
                                      _videoControlsHideTimer?.cancel();
                                      setState(() {
                                        _isSeeking = true;
                                        _seekPreviewPosition = _position;
                                      });
                                    }
                                  : null,
                              onChanged: totalDur > Duration.zero
                                  ? (value) {
                                      setState(() {
                                        _seekPreviewPosition = Duration(
                                          milliseconds: value.round(),
                                        );
                                      });
                                    }
                                  : null,
                              onChangeEnd: totalDur > Duration.zero
                                  ? (value) {
                                      final target = Duration(
                                        milliseconds: value.round(),
                                      );
                                      setState(() {
                                        _isSeeking = false;
                                      });
                                      unawaited(_handleSeek(target));
                                      _scheduleVideoControlsAutoHide();
                                    }
                                  : null,
                            ),
                          ),
                        ),
                        Text(
                          _formatClock(totalDur),
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                    Row(
                      children: [
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: _playing ? '暂停' : '播放',
                          onPressed: () {
                            unawaited(_handlePlayOrPause());
                            _scheduleVideoControlsAutoHide();
                          },
                          icon: Icon(
                            _playing
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            color: Colors.white,
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: '快退 10 秒',
                          onPressed: () {
                            unawaited(_handleSkipRelative(-_seekStep));
                            _scheduleVideoControlsAutoHide();
                          },
                          icon: const Icon(
                            Icons.replay_10_rounded,
                            color: Colors.white,
                            size: 20,
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: '快进 10 秒',
                          onPressed: () {
                            unawaited(_handleSkipRelative(_seekStep));
                            _scheduleVideoControlsAutoHide();
                          },
                          icon: const Icon(
                            Icons.forward_10_rounded,
                            color: Colors.white,
                            size: 20,
                          ),
                        ),
                        if (_playableItems.length > 1) ...[
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: '上一曲',
                            onPressed: _currentTrackIndex > 0
                                ? () => unawaited(_handlePreviousTrack())
                                : null,
                            icon: Icon(
                              Icons.skip_previous_rounded,
                              color: _currentTrackIndex > 0
                                  ? Colors.white
                                  : Colors.white38,
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: '下一曲',
                            onPressed:
                                _currentTrackIndex + 1 < _playableItems.length
                                    ? () => unawaited(_handleNextTrack())
                                    : null,
                            icon: Icon(
                              Icons.skip_next_rounded,
                              color:
                                  _currentTrackIndex + 1 < _playableItems.length
                                      ? Colors.white
                                      : Colors.white38,
                            ),
                          ),
                        ],
                        const Spacer(),
                        if (!fullscreen)
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: '音轨与字幕',
                            onPressed: _openSubtitleSheet,
                            icon: const Icon(
                              Icons.subtitles_outlined,
                              color: Colors.white,
                              size: 20,
                            ),
                          ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: fullscreen ? '退出全屏' : '全屏播放',
                          onPressed: () =>
                              unawaited(_setVideoFullscreen(!fullscreen)),
                          icon: Icon(
                            fullscreen
                                ? Icons.fullscreen_exit_rounded
                                : Icons.fullscreen_rounded,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildInlineTrackList(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      itemCount: _playableItems.length + (_hasMoreUnitItems ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= _playableItems.length) {
          return Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Center(
              child: FilledButton.tonal(
                onPressed: _loadingMoreItems ? null : _loadMoreUnitItems,
                child: Text(_loadingMoreItems ? '加载中…' : '加载更多曲目'),
              ),
            ),
          );
        }
        final track = _playableItems[index];
        final isSelected = index == _currentTrackIndex;
        final durLabel = _formatTrackDurationLabel(track);
        return Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Material(
            color: isSelected
                ? colors.primaryContainer.withValues(alpha: 0.5)
                : colors.surfaceContainerLow,
            borderRadius: BorderRadius.circular(14),
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              dense: true,
              leading: CircleAvatar(
                radius: 15,
                backgroundColor: isSelected
                    ? colors.primary
                    : colors.surfaceContainerHighest,
                foregroundColor:
                    isSelected ? colors.onPrimary : colors.onSurfaceVariant,
                child: Text(
                  '${index + 1}',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              title: Text(
                track.displayTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                  color: isSelected ? colors.primary : colors.onSurface,
                ),
              ),
              subtitle: durLabel.isNotEmpty
                  ? Text(
                      '${track.hasVideo ? '视频' : '音频'} · $durLabel',
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.onSurfaceVariant,
                      ),
                    )
                  : null,
              trailing: Icon(
                isSelected && _playing
                    ? Icons.graphic_eq_rounded
                    : (track.hasVideo
                        ? Icons.videocam_outlined
                        : Icons.headphones_outlined),
                size: 18,
                color: isSelected ? colors.primary : colors.onSurfaceVariant,
              ),
              onTap: () {
                if (index != _currentTrackIndex) {
                  unawaited(_openTrack(index));
                }
              },
            ),
          ),
        );
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Audio Mode UI (Adaptive Portrait & Wide Two-Pane Layout)
  // ---------------------------------------------------------------------------

  bool get _hasAnySubtitleActivity {
    final item = _currentItem;
    final hasTrackSubtitles = item != null &&
        (item.hasVideo
            ? item.video!.subtitles.isNotEmpty
            : (item.audio?.subtitles.isNotEmpty ?? false));
    return hasTrackSubtitles ||
        _subtitleCues.isNotEmpty ||
        _subtitleLoading ||
        _subtitleError != null ||
        _playerController.tracks.activeExternalSubtitlePath != null;
  }

  Widget _buildAudioModeBody(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 760;
        if (isWide) {
          return _buildAudioWideLayout(context);
        }
        return _buildAudioCompactLayout(context);
      },
    );
  }

  Widget _buildAudioCompactLayout(BuildContext context) {
    final hasSubtitles = _hasAnySubtitleActivity;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPlaybackErrorBanner(context),
        if (hasSubtitles) ...[
          _buildCompactTrackHeader(context),
          Expanded(
            child: _buildSynchronizedTranscriptPane(context),
          ),
        ] else
          Expanded(
            child: _buildAudioShowcasePane(context),
          ),
        _buildAudioControlDeck(context),
      ],
    );
  }

  Widget _buildAudioWideLayout(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final hasSubtitles = _hasAnySubtitleActivity;
    final activeTab = hasSubtitles ? _wideRightTabIndex : 1;

    return Column(
      children: [
        _buildPlaybackErrorBanner(context),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 390,
                child: Column(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(24, 16, 20, 12),
                        child: _buildAudioArtworkAndMetaColumn(
                          context,
                          coverSize: 236,
                        ),
                      ),
                    ),
                    _buildAudioControlDeck(context, inSidePane: true),
                  ],
                ),
              ),
              VerticalDivider(
                width: 1,
                color: colors.outlineVariant.withValues(alpha: 0.5),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (hasSubtitles)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
                        child: Row(
                          children: [
                            SegmentedButton<int>(
                              showSelectedIcon: false,
                              segments: const <ButtonSegment<int>>[
                                ButtonSegment<int>(
                                  value: 0,
                                  icon: Icon(Icons.subtitles_outlined, size: 18),
                                  label: Text('同步字幕'),
                                ),
                                ButtonSegment<int>(
                                  value: 1,
                                  icon: Icon(Icons.queue_music_rounded, size: 18),
                                  label: Text('播放列表'),
                                ),
                              ],
                              selected: <int>{activeTab},
                              onSelectionChanged: (selection) {
                                if (selection.isNotEmpty) {
                                  setState(() {
                                    _wideRightTabIndex = selection.first;
                                  });
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                    Expanded(
                      child: activeTab == 0
                          ? _buildSynchronizedTranscriptPane(context)
                          : _buildInlineTrackList(context),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildCompactTrackHeader(BuildContext context) {
    final item = _currentItem!;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final candidate =
        (_candidateIndex >= 0 && _candidateIndex < _currentCandidates.length)
            ? _currentCandidates[_candidateIndex]
            : null;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      child: Material(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              GestureDetector(
                onTap: _previewCoverImage,
                child: NeoSekaiCoverImage(
                  image: _activeCoverMedia,
                  preferredStyle: NeoSekaiImageStyle.large,
                  width: 72,
                  height: 72,
                  borderRadius: BorderRadius.circular(12),
                  fallbackIcon: Icons.headphones_outlined,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.displayTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (_artistDisplayName.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        _artistDisplayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        _buildInfoChip(
                          context,
                          '${_currentTrackIndex + 1} / ${_playableItems.length}',
                        ),
                        if (candidate != null)
                          _buildInfoChip(
                            context,
                            candidate.isHls ? 'HLS' : (item.audio?.container?.toUpperCase() ?? 'M4A'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAudioShowcasePane(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: _buildAudioArtworkAndMetaColumn(context, coverSize: 224),
        ),
      ),
    );
  }

  Widget _buildAudioArtworkAndMetaColumn(
    BuildContext context, {
    required double coverSize,
  }) {
    final item = _currentItem!;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final candidate =
        (_candidateIndex >= 0 && _candidateIndex < _currentCandidates.length)
            ? _currentCandidates[_candidateIndex]
            : null;
    final tags = widget.args.work.tagHighlights
        .map((t) => t.name.trim())
        .where((s) => s.isNotEmpty)
        .take(5)
        .toList(growable: false);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          onTap: _previewCoverImage,
          child: Container(
            width: coverSize,
            height: coverSize,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              boxShadow: [
                BoxShadow(
                  color: colors.shadow.withValues(alpha: 0.16),
                  blurRadius: 24,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: NeoSekaiCoverImage(
              image: _activeCoverMedia,
              preferredStyle: NeoSekaiImageStyle.large,
              width: coverSize,
              height: coverSize,
              borderRadius: BorderRadius.circular(24),
              fallbackIcon: Icons.headphones_outlined,
            ),
          ),
        ),
        const SizedBox(height: 20),
        Text(
          item.displayTitle,
          textAlign: TextAlign.center,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        if (_artistDisplayName.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            _artistDisplayName,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 10),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 6,
          runSpacing: 6,
          children: [
            _buildInfoChip(
              context,
              '第 ${_currentTrackIndex + 1} / ${_playableItems.length} 轨',
            ),
            if (candidate != null)
              _buildInfoChip(
                context,
                candidate.isHls
                    ? 'HLS 流'
                    : (item.audio?.container?.toUpperCase() ?? 'M4A'),
              ),
            for (final tag in tags) _buildInfoChip(context, tag),
          ],
        ),
      ],
    );
  }

  Widget _buildInfoChip(BuildContext context, String label) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: colors.secondaryContainer.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: colors.onSecondaryContainer,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Synchronized scrolling VTT transcript pane
  // ---------------------------------------------------------------------------

  Widget _buildSynchronizedTranscriptPane(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final tracks = _playerController.tracks;
    final style = tracks.subtitleStyle;
    final delaySec = tracks.subtitleDelaySeconds;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
          child: Row(
            children: [
              Icon(
                Icons.subtitles_outlined,
                size: 16,
                color: colors.primary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  _subtitlesDisabled
                      ? '字幕已关闭'
                      : (_activeSubtitleLabel ?? '字幕'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (delaySec.abs() >= 0.05) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: colors.tertiaryContainer,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '${delaySec >= 0 ? '+' : ''}${delaySec.toStringAsFixed(1)}s',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: colors.onTertiaryContainer,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 4),
              ],
              if (_userScrollingSubtitles && _activeCueIndex >= 0)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: () {
                    setState(() {
                      _userScrollingSubtitles = false;
                    });
                    _scrollToActiveCue(_activeCueIndex);
                  },
                  icon: const Icon(Icons.my_location_rounded, size: 15),
                  label: const Text('定位', style: TextStyle(fontSize: 12)),
                ),
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: _openSubtitleSheet,
                child: const Text('字幕设置', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ),
        Expanded(
          child: _buildTranscriptListContent(context, style),
        ),
      ],
    );
  }

  Widget _buildTranscriptListContent(
    BuildContext context,
    PlayerSubtitleStyle subtitleStyle,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    if (_subtitlesDisabled) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.subtitles_off_outlined,
              size: 40,
              color: colors.onSurfaceVariant.withValues(alpha: 0.6),
            ),
            const SizedBox(height: 10),
            Text(
              '当前已关闭字幕显示',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.tonal(
              onPressed: _openSubtitleSheet,
              child: const Text('选择字幕轨'),
            ),
          ],
        ),
      );
    }

    if (_subtitleLoading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
            SizedBox(height: 10),
            Text('正在加载同步字幕…'),
          ],
        ),
      );
    }

    if (_subtitleError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _subtitleError!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: () {
                  final item = _currentItem;
                  if (item == null) return;
                  final subs = item.hasVideo
                      ? item.video!.orderedSubtitles
                      : (item.audio?.orderedSubtitles ??
                          const <NeoSekaiSubtitleTrack>[]);
                  if (subs.isNotEmpty) {
                    _loadedSubtitleKey = null;
                    unawaited(
                      _loadTranscriptForSubtitleTrack(
                        item,
                        subs.first,
                        _playbackSessionId,
                      ),
                    );
                  }
                },
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('重新加载字幕'),
              ),
            ],
          ),
        ),
      );
    }

    if (_subtitleCues.isEmpty) {
      return Center(
        child: Text(
          '暂无可同步滚动的字幕文本',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
      );
    }

    final baseFontSize = (15.0 * subtitleStyle.fontScale).clamp(12.0, 26.0);
    final activeFontSize = (17.5 * subtitleStyle.fontScale).clamp(14.0, 30.0);
    final customColor = Color(subtitleStyle.colorValue);
    final useCustomColor = subtitleStyle.colorValue != 0xFFFFFFFF &&
        theme.brightness == Brightness.dark;
    final activeTextColor = useCustomColor ? customColor : colors.primary;

    return NotificationListener<UserScrollNotification>(
      onNotification: (_) {
        _subtitleUserScrollTimer?.cancel();
        if (!_userScrollingSubtitles) {
          setState(() {
            _userScrollingSubtitles = true;
          });
        }
        _subtitleUserScrollTimer = Timer(const Duration(seconds: 4), () {
          if (!mounted) return;
          setState(() {
            _userScrollingSubtitles = false;
          });
        });
        return false;
      },
      child: ListView.builder(
        controller: _subtitleScrollController,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        itemCount: _subtitleCues.length,
        itemBuilder: (context, index) {
          final cue = _subtitleCues[index];
          final isActive = index == _activeCueIndex;
          final key = _cueItemKeys.putIfAbsent(index, GlobalKey.new);

          return Padding(
            key: key,
            padding: const EdgeInsets.only(bottom: 6),
            child: Material(
              color: isActive
                  ? colors.primaryContainer.withValues(alpha: 0.45)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(14),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => unawaited(_seekToSubtitleCue(cue)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          _formatClock(cue.start),
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight:
                                isActive ? FontWeight.w700 : FontWeight.w500,
                            color: isActive
                                ? activeTextColor
                                : colors.onSurfaceVariant
                                    .withValues(alpha: 0.7),
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          cue.text,
                          style: TextStyle(
                            fontSize: isActive ? activeFontSize : baseFontSize,
                            height: 1.45,
                            fontWeight: isActive
                                ? FontWeight.w700
                                : (subtitleStyle.bold
                                    ? FontWeight.w600
                                    : FontWeight.w400),
                            color: isActive
                                ? activeTextColor
                                : colors.onSurface.withValues(alpha: 0.78),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Bottom Audio Control Deck (Waveform / Slider + Transport + Utility bar)
  // ---------------------------------------------------------------------------

  Widget _buildAudioControlDeck(
    BuildContext context, {
    bool inSidePane = false,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final item = _currentItem;
    final totalDur = _duration > Duration.zero
        ? _duration
        : (item != null ? _estimatedItemDuration(item) : Duration.zero);
    final displayPos = _isSeeking ? _seekPreviewPosition : _position;
    final hasPrev = _currentTrackIndex > 0;
    final hasNext = _currentTrackIndex + 1 < _playableItems.length;

    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        border: Border(
          top: BorderSide(
            color: colors.outlineVariant.withValues(alpha: 0.45),
          ),
        ),
        borderRadius: inSidePane
            ? null
            : const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.fromLTRB(
        inSidePane ? 20 : 16,
        14,
        inSidePane ? 20 : 16,
        14,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Progress visualizer (peaks waveform if available, else M3 Slider).
          if (_waveformPeaks != null && _waveformPeaks!.isNotEmpty)
            _WaveformProgressBar(
              peaks: _waveformPeaks!,
              position: displayPos,
              buffered: _bufferedPosition,
              duration: totalDur,
              onSeekStart: (pos) {
                setState(() {
                  _isSeeking = true;
                  _seekPreviewPosition = pos;
                });
              },
              onSeekUpdate: (pos) {
                setState(() {
                  _seekPreviewPosition = pos;
                });
              },
              onSeekEnd: (pos) {
                final target = pos ?? _seekPreviewPosition;
                setState(() {
                  _isSeeking = false;
                });
                unawaited(_handleSeek(target));
              },
            )
          else
            _buildMaterialProgressSlider(context, displayPos, totalDur),
          const SizedBox(height: 2),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  _formatClock(displayPos),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                Text(
                  _formatClock(totalDur),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          // Transport buttons row.
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              IconButton(
                tooltip: '上一曲',
                onPressed: hasPrev
                    ? () => unawaited(_handlePreviousTrack())
                    : () => unawaited(_handleSeek(Duration.zero)),
                icon: const Icon(Icons.skip_previous_rounded, size: 28),
              ),
              IconButton(
                tooltip: '快退 10 秒',
                onPressed: () => unawaited(_handleSkipRelative(-_seekStep)),
                icon: const Icon(Icons.replay_10_rounded, size: 26),
              ),
              SizedBox(
                width: 60,
                height: 60,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    shape: const CircleBorder(),
                    padding: EdgeInsets.zero,
                  ),
                  onPressed: _isLoadingTrack
                      ? null
                      : () => unawaited(_handlePlayOrPause()),
                  child: (_isLoadingTrack || _buffering)
                      ? SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.6,
                            color: colors.onPrimary,
                          ),
                        )
                      : Icon(
                          _playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: 32,
                        ),
                ),
              ),
              IconButton(
                tooltip: '快进 10 秒',
                onPressed: () => unawaited(_handleSkipRelative(_seekStep)),
                icon: const Icon(Icons.forward_10_rounded, size: 26),
              ),
              IconButton(
                tooltip: '下一曲',
                onPressed:
                    hasNext ? () => unawaited(_handleNextTrack()) : null,
                icon: const Icon(Icons.skip_next_rounded, size: 28),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // Utility action row: speed, subtitle sheet, track list, bonus items.
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              _buildSpeedPopupButton(context, compact: false),
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: _openSubtitleSheet,
                icon: const Icon(Icons.subtitles_outlined, size: 17),
                label: const Text('字幕'),
              ),
              if (_playableItems.length > 1)
                FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: _showTrackListSheet,
                  icon: const Icon(Icons.queue_music_rounded, size: 17),
                  label: Text(
                    '曲目 ${_currentTrackIndex + 1}/${_playableItems.length}',
                  ),
                ),
              if (_bonusImageItems.isNotEmpty)
                FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: _showBonusImagesSheet,
                  icon: const Icon(Icons.photo_library_outlined, size: 17),
                  label: Text('特典插画 (${_bonusImageItems.length})'),
                ),
              if (_bonusTextItems.isNotEmpty)
                FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: _showBonusTextSheet,
                  icon: const Icon(Icons.description_outlined, size: 17),
                  label: const Text('台本'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMaterialProgressSlider(
    BuildContext context,
    Duration displayPos,
    Duration totalDur,
  ) {
    final maxMs = totalDur.inMilliseconds > 0
        ? totalDur.inMilliseconds.toDouble()
        : 1.0;
    final currentMs = displayPos.inMilliseconds.toDouble().clamp(0.0, maxMs);
    final bufferedMs =
        _bufferedPosition.inMilliseconds.toDouble().clamp(0.0, maxMs);

    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 4,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
      ),
      child: Slider(
        value: currentMs,
        secondaryTrackValue: bufferedMs,
        min: 0,
        max: maxMs,
        onChangeStart: totalDur > Duration.zero
            ? (_) {
                setState(() {
                  _isSeeking = true;
                  _seekPreviewPosition = _position;
                });
              }
            : null,
        onChanged: totalDur > Duration.zero
            ? (value) {
                setState(() {
                  _seekPreviewPosition = Duration(milliseconds: value.round());
                });
              }
            : null,
        onChangeEnd: totalDur > Duration.zero
            ? (value) {
                final target = Duration(milliseconds: value.round());
                setState(() {
                  _isSeeking = false;
                });
                unawaited(_handleSeek(target));
              }
            : null,
      ),
    );
  }

  Widget _buildSpeedPopupButton(
    BuildContext context, {
    required bool compact,
    bool onDarkOverlay = false,
  }) {
    final colors = Theme.of(context).colorScheme;
    final label = _formatSpeed(_playbackSpeed);

    return PopupMenuButton<double>(
      tooltip: '播放倍速',
      initialValue: _playbackSpeed,
      onSelected: (value) => unawaited(_handleSelectSpeed(value)),
      itemBuilder: (context) => <PopupMenuEntry<double>>[
        for (final speed in _speedOptions)
          PopupMenuItem<double>(
            value: speed,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _formatSpeed(speed),
                    style: TextStyle(
                      fontWeight: (speed - _playbackSpeed).abs() < 0.01
                          ? FontWeight.w700
                          : FontWeight.w400,
                      color: (speed - _playbackSpeed).abs() < 0.01
                          ? colors.primary
                          : null,
                    ),
                  ),
                ),
                if ((speed - _playbackSpeed).abs() < 0.01)
                  Icon(Icons.check_rounded, size: 18, color: colors.primary),
              ],
            ),
          ),
      ],
      child: onDarkOverlay
          ? Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            )
          : Container(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 10 : 12,
                vertical: compact ? 6 : 7,
              ),
              decoration: BoxDecoration(
                color: colors.secondaryContainer,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.speed_rounded,
                    size: 16,
                    color: colors.onSecondaryContainer,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: colors.onSecondaryContainer,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

// -----------------------------------------------------------------------------
// Lightweight Peaks Waveform Progress Visualizer
// -----------------------------------------------------------------------------

class _WaveformProgressBar extends StatelessWidget {
  const _WaveformProgressBar({
    required this.peaks,
    required this.position,
    required this.buffered,
    required this.duration,
    required this.onSeekStart,
    required this.onSeekUpdate,
    required this.onSeekEnd,
  });

  final List<double> peaks;
  final Duration position;
  final Duration buffered;
  final Duration duration;
  final ValueChanged<Duration> onSeekStart;
  final ValueChanged<Duration> onSeekUpdate;
  final ValueChanged<Duration?> onSeekEnd;

  Duration _positionFromLocalX(double dx, double width) {
    if (width <= 0 || duration <= Duration.zero) {
      return Duration.zero;
    }
    final ratio = (dx / width).clamp(0.0, 1.0);
    return Duration(milliseconds: (duration.inMilliseconds * ratio).round());
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final totalMs = duration.inMilliseconds;
    final progress = totalMs > 0
        ? (position.inMilliseconds / totalMs).clamp(0.0, 1.0)
        : 0.0;
    final bufferedProgress = totalMs > 0
        ? (buffered.inMilliseconds / totalMs).clamp(0.0, 1.0)
        : 0.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (details) {
            final target = _positionFromLocalX(details.localPosition.dx, width);
            onSeekStart(target);
            onSeekEnd(target);
          },
          onHorizontalDragStart: (details) {
            onSeekStart(_positionFromLocalX(details.localPosition.dx, width));
          },
          onHorizontalDragUpdate: (details) {
            onSeekUpdate(_positionFromLocalX(details.localPosition.dx, width));
          },
          onHorizontalDragEnd: (_) {
            onSeekEnd(null);
          },
          child: SizedBox(
            height: 44,
            width: double.infinity,
            child: CustomPaint(
              painter: _WaveformProgressPainter(
                peaks: peaks,
                progress: progress,
                bufferedProgress: bufferedProgress,
                activeColor: colors.primary,
                bufferedColor: colors.primary.withValues(alpha: 0.32),
                inactiveColor: colors.onSurfaceVariant.withValues(alpha: 0.22),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _WaveformProgressPainter extends CustomPainter {
  const _WaveformProgressPainter({
    required this.peaks,
    required this.progress,
    required this.bufferedProgress,
    required this.activeColor,
    required this.bufferedColor,
    required this.inactiveColor,
  });

  final List<double> peaks;
  final double progress;
  final double bufferedProgress;
  final Color activeColor;
  final Color bufferedColor;
  final Color inactiveColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (peaks.isEmpty || size.width <= 0 || size.height <= 0) {
      return;
    }

    final barCount = peaks.length;
    final slotWidth = size.width / barCount;
    final barWidth = math.max(1.8, slotWidth * 0.58);
    final radius = Radius.circular(barWidth / 2);
    final midY = size.height / 2;
    final maxHalfHeight = (size.height - 6) / 2;

    final activePaint = Paint()..color = activeColor;
    final bufferedPaint = Paint()..color = bufferedColor;
    final inactivePaint = Paint()..color = inactiveColor;

    for (var i = 0; i < barCount; i++) {
      final amp = peaks[i].clamp(0.08, 1.0);
      final halfHeight = math.max(2.0, amp * maxHalfHeight);
      final centerX = (i + 0.5) * slotWidth;
      final barFraction = (i + 0.5) / barCount;

      final Paint paint;
      if (barFraction <= progress) {
        paint = activePaint;
      } else if (barFraction <= bufferedProgress) {
        paint = bufferedPaint;
      } else {
        paint = inactivePaint;
      }

      final rect = RRect.fromLTRBR(
        centerX - barWidth / 2,
        midY - halfHeight,
        centerX + barWidth / 2,
        midY + halfHeight,
        radius,
      );
      canvas.drawRRect(rect, paint);
    }

    // Subtle vertical playhead indicator.
    final headX = (progress * size.width).clamp(1.5, size.width - 1.5);
    final headPaint = Paint()
      ..color = activeColor
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(headX, 2),
      Offset(headX, size.height - 2),
      headPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _WaveformProgressPainter oldDelegate) {
    return oldDelegate.peaks != peaks ||
        (oldDelegate.progress - progress).abs() > 0.0005 ||
        (oldDelegate.bufferedProgress - bufferedProgress).abs() > 0.002 ||
        oldDelegate.activeColor != activeColor ||
        oldDelegate.bufferedColor != bufferedColor ||
        oldDelegate.inactiveColor != inactiveColor;
  }
}

// -----------------------------------------------------------------------------
// Bonus Illustrations Grid (used both for Illustration-only units and sheet)
// -----------------------------------------------------------------------------

class _BonusImageGalleryGrid extends StatelessWidget {
  const _BonusImageGalleryGrid({
    required this.items,
    required this.padding,
    required this.onTapImage,
    this.hasMore = false,
    this.loadingMore = false,
    this.onLoadMore,
  });

  final List<NeoSekaiItem> items;
  final EdgeInsets padding;
  final ValueChanged<int> onTapImage;
  final bool hasMore;
  final bool loadingMore;
  final VoidCallback? onLoadMore;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final crossAxisCount = constraints.maxWidth >= 720
            ? 4
            : (constraints.maxWidth >= 480 ? 3 : 2);
        return CustomScrollView(
          slivers: [
            SliverPadding(
              padding: padding,
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: crossAxisCount,
                  crossAxisSpacing: 10,
                  mainAxisSpacing: 10,
                  childAspectRatio: 0.78,
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final item = items[index];
                    return Material(
                      color: colors.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(14),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => onTapImage(index),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            NeoSekaiCoverImage(
                              image: item.image,
                              preferredStyle: NeoSekaiImageStyle.medium,
                              fallbackIcon: Icons.image_outlined,
                            ),
                            Positioned(
                              left: 0,
                              right: 0,
                              bottom: 0,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 6,
                                ),
                                decoration: const BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.bottomCenter,
                                    end: Alignment.topCenter,
                                    colors: <Color>[
                                      Colors.black87,
                                      Colors.transparent,
                                    ],
                                  ),
                                ),
                                child: Text(
                                  item.displayTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                  childCount: items.length,
                ),
              ),
            ),
            if (hasMore && onLoadMore != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 24),
                  child: Center(
                    child: FilledButton.tonal(
                      onPressed: loadingMore ? null : onLoadMore,
                      child: Text(loadingMore ? '加载中…' : '加载更多插画'),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

// -----------------------------------------------------------------------------
// Bonus Script / Text Viewer Sheet Content
// -----------------------------------------------------------------------------

class _BonusTextSheetContent extends StatefulWidget {
  const _BonusTextSheetContent({
    required this.items,
    required this.service,
    required this.onRefreshTextFile,
    this.onClose,
  });

  final List<NeoSekaiItem> items;
  final NeoSekaiService service;
  final Future<NeoSekaiMediaFile?> Function(NeoSekaiItem item)
      onRefreshTextFile;
  final VoidCallback? onClose;

  @override
  State<_BonusTextSheetContent> createState() => _BonusTextSheetContentState();
}

class _BonusTextSheetContentState extends State<_BonusTextSheetContent> {
  int _selectedIndex = 0;
  final Map<int, String> _loadedTexts = <int, String>{};
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_loadSelectedItem());
  }

  Future<void> _loadSelectedItem() async {
    if (widget.items.isEmpty) return;
    final item = widget.items[_selectedIndex];
    final textMedia = item.text;
    if (textMedia == null) {
      setState(() {
        _loading = false;
        _error = '当前项没有可显示的文本内容';
      });
      return;
    }

    if (textMedia.hasInlineContent) {
      setState(() {
        _loadedTexts[_selectedIndex] = textMedia.content!;
        _loading = false;
        _error = null;
      });
      return;
    }

    if (_loadedTexts.containsKey(_selectedIndex)) {
      setState(() {
        _loading = false;
        _error = null;
      });
      return;
    }

    final file = textMedia.file;
    if (file == null || file.candidateUrls.isEmpty) {
      setState(() {
        _loading = false;
        _error = '文本文件地址为空';
      });
      return;
    }

    final targetIndex = _selectedIndex;
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final downloaded = await widget.service.downloadMediaText(
        file,
        onRefreshExpired: () => widget.onRefreshTextFile(item),
      );
      if (!mounted || targetIndex != _selectedIndex) return;
      setState(() {
        _loadedTexts[targetIndex] = downloaded;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted || targetIndex != _selectedIndex) return;
      setState(() {
        _loading = false;
        _error = e is NeoSekaiException ? e.message : '加载台本失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final currentText = _loadedTexts[_selectedIndex];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.onClose != null)
          MaterialBottomSheetHeader(
            title: '台本与文本（${widget.items.length}）',
            onClose: widget.onClose,
          ),
        if (widget.items.length > 1)
          SizedBox(
            height: 44,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              itemCount: widget.items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final item = widget.items[index];
                return ChoiceChip(
                  label: Text(
                    item.text?.title?.trim().isNotEmpty == true
                        ? item.text!.title!.trim()
                        : item.displayTitle,
                  ),
                  selected: index == _selectedIndex,
                  onSelected: (selected) {
                    if (selected && index != _selectedIndex) {
                      setState(() {
                        _selectedIndex = index;
                      });
                      unawaited(_loadSelectedItem());
                    }
                  },
                );
              },
            ),
          ),
        const SizedBox(height: 8),
        Flexible(
          child: _loading
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(32),
                    child: CircularProgressIndicator(),
                  ),
                )
              : _error != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _error!,
                              textAlign: TextAlign.center,
                              style: TextStyle(color: colors.onSurfaceVariant),
                            ),
                            const SizedBox(height: 12),
                            FilledButton.tonal(
                              onPressed: () => unawaited(_loadSelectedItem()),
                              child: const Text('重试'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(24, 8, 24, 28),
                      child: SelectableText(
                        currentText ?? '',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          height: 1.75,
                          fontSize: 15,
                        ),
                      ),
                    ),
        ),
      ],
    );
  }
}
