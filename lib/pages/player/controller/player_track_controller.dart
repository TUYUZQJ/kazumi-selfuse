import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:kazumi/modules/player/playback_memory_models.dart';
import 'package:kazumi/pages/player/controller/player_audio_preference.dart';
import 'package:kazumi/pages/player/controller/player_subtitle_style.dart';
import 'package:kazumi/repositories/playback_memory_repository.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/async_serial_queue.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;

@immutable
class PlayerTrackSnapshot {
  const PlayerTrackSnapshot({
    required this.audioTrack,
    required this.subtitleTrack,
    required this.activeExternalSubtitlePath,
    required this.subtitleDelaySeconds,
    required this.subtitleStyle,
  });

  final AudioTrack audioTrack;
  final SubtitleTrack subtitleTrack;
  final String? activeExternalSubtitlePath;
  final double subtitleDelaySeconds;
  final PlayerSubtitleStyle subtitleStyle;
}

class PlayerTrackController extends ChangeNotifier {
  PlayerTrackController({
    IPlaybackMemoryRepository? memoryRepository,
  })  : _memoryRepository = memoryRepository ?? PlaybackMemoryRepository(),
        _subtitleStyle = _loadStyleFromStorage();

  final IPlaybackMemoryRepository _memoryRepository;

  Player? _player;
  int _sessionId = 0;
  bool _isDisposed = false;
  bool _initialSubtitlesMounted = false;
  bool _autoMountInProgress = false;
  bool _autoMountCancelled = false;
  int _autoMountReadyFailures = 0;

  bool _audioAutoSelectionDone = false;
  bool _audioAutoSelectionInProgress = false;
  bool _userSelectedAudio = false;
  bool _subtitleMemoryRestoreDone = false;
  bool _subtitleMemoryRestoreInProgress = false;
  bool _userSelectedSubtitle = false;

  PlaybackMemoryContext? _memoryContext;
  ResolvedPlaybackMemory? _resolvedMemory;
  AudioSelectionSource? _audioSelectionSource;
  bool _hasFontScaleOverride = false;
  SubtitleViewportMetrics _viewportMetrics = const SubtitleViewportMetrics();

  List<PlayerAudioTrackHint> _audioTrackHints = const [];
  String? _originalLanguage;
  final Map<String, String> _externalTrackPathById = {};
  final Map<String, String> _externalSubtitleTitleByPath = {};
  final Map<String, ExternalSubtitleMeta> _externalSubtitleMetaByPath = {};
  final AsyncSerialQueue _settingsWrites = AsyncSerialQueue();

  StreamSubscription<Tracks>? _tracksSub;
  StreamSubscription<Track>? _trackSub;
  StreamSubscription<Duration>? _durationSub;
  Timer? _subtitleMountTimer;

  List<AudioTrack> _audioTracks = List<AudioTrack>.unmodifiable([
    AudioTrack.auto(),
    AudioTrack.no(),
  ]);
  AudioTrack _currentAudioTrack = AudioTrack.auto();

  List<SubtitleTrack> _subtitleTracks = List<SubtitleTrack>.unmodifiable([
    SubtitleTrack.auto(),
    SubtitleTrack.no(),
  ]);
  SubtitleTrack _currentSubtitleTrack = SubtitleTrack.auto();
  String? _activeSid;

  PlayerSubtitleStyle _subtitleStyle;
  bool _effectiveLibass = false;
  double _subtitleDelaySeconds = 0.0;
  String? _activeExternalSubtitlePath;

  void Function(String? subtitlePath)? onExternalSubtitleChanged;
  void Function(String mountedPath)? onAutoSubtitleMounted;

  List<AudioTrack> get audioTracks => _audioTracks;
  AudioTrack get currentAudioTrack => _currentAudioTrack;
  List<SubtitleTrack> get subtitleTracks => _subtitleTracks;
  SubtitleTrack get currentSubtitleTrack => _currentSubtitleTrack;
  PlayerSubtitleStyle get subtitleStyle => _subtitleStyle;
  SubtitleViewportMetrics get viewportMetrics => _viewportMetrics;
  bool get effectiveLibass => _effectiveLibass;
  double get subtitleDelaySeconds => _subtitleDelaySeconds;
  String? get activeExternalSubtitlePath => _activeExternalSubtitlePath;
  bool get hasFontScaleOverride => _hasFontScaleOverride;
  AudioSelectionSource? get audioSelectionSource => _audioSelectionSource;
  List<PlayerAudioTrackHint> get audioTrackHints => _audioTrackHints;

  /// Resolves the initial [PlayerSubtitleStyle] and delay for [memoryContext]
  /// before the player opens the media, applying:
  /// single-video memory > series memory > global default.
  ({PlayerSubtitleStyle style, double delaySeconds}) resolveInitialSubtitleConfig(
    PlaybackMemoryContext? memoryContext,
  ) {
    final globalStyle = _loadStyleFromStorage();
    if (memoryContext == null) {
      return (style: globalStyle, delaySeconds: 0.0);
    }
    final resolved = _memoryRepository.resolve(memoryContext);
    final fontScale = resolved.effectiveFontScale;
    final style = fontScale != null
        ? globalStyle.copyWith(
            fontScale: fontScale
                .clamp(
                  PlayerSubtitleStyle.minFontScale,
                  PlayerSubtitleStyle.maxFontScale,
                )
                .toDouble(),
          )
        : globalStyle;
    return (style: style, delaySeconds: resolved.effectiveDelaySeconds);
  }

  String labelForExternalSubtitle(String path) {
    final meta = _externalSubtitleMetaByPath[path];
    if (meta != null && meta.title.trim().isNotEmpty) {
      return meta.title.trim();
    }
    final mapped = _externalSubtitleTitleByPath[path];
    if (mapped != null && mapped.trim().isNotEmpty) {
      return mapped.trim();
    }
    final parsed = Uri.tryParse(path);
    if (parsed != null &&
        (parsed.scheme == 'http' || parsed.scheme == 'https')) {
      final lastSeg =
          parsed.pathSegments.isNotEmpty ? parsed.pathSegments.last : '';
      if (lastSeg.isNotEmpty) {
        return lastSeg;
      }
      return '外挂字幕';
    }
    return p.basename(path);
  }

  String? get activeExternalSubtitleLabel {
    final path = _activeExternalSubtitlePath;
    if (path == null || path.isEmpty) {
      return null;
    }
    return labelForExternalSubtitle(path);
  }

  /// Returns the display label for an audio track, enriched with server hints
  /// (e.g. Jellyfin MediaStreams) when MPV metadata is sparse.
  String displayAudioTrackLabel(AudioTrack track, {int? index}) {
    if (track.id == 'auto') {
      return '自动';
    }
    if (track.id == 'no') {
      return '关闭音轨';
    }
    final hint = _hintForAudioTrack(track);
    final title = (track.title?.trim().isNotEmpty == true)
        ? track.title!.trim()
        : (hint?.title.trim() ?? '');
    final language = (track.language?.trim().isNotEmpty == true &&
            track.language!.trim().toLowerCase() != 'und')
        ? track.language!.trim()
        : (hint?.language.trim() ?? track.language?.trim() ?? '');
    final codec = (track.codec?.trim().isNotEmpty == true)
        ? track.codec!.trim()
        : (hint?.codec.trim() ?? '');
    final channels = (track.channels?.trim().isNotEmpty == true)
        ? track.channels!.trim()
        : (hint?.channels.trim() ?? '');

    final parts = <String>[
      if (title.isNotEmpty) title,
      if (language.isNotEmpty &&
          !title.toLowerCase().contains(language.toLowerCase()))
        language,
      if (codec.isNotEmpty &&
          !title.toLowerCase().contains(codec.toLowerCase()))
        codec,
      if (channels.isNotEmpty &&
          !title.toLowerCase().contains(channels.toLowerCase()))
        channels,
    ];
    if (parts.isEmpty) {
      return '音轨 ${index ?? track.id}';
    }
    return parts.join(' · ');
  }

  PlayerAudioTrackHint? _hintForAudioTrack(AudioTrack track) {
    if (_audioTrackHints.isEmpty || track.id == 'auto' || track.id == 'no') {
      return null;
    }
    var realOrder = 0;
    for (final candidate in _audioTracks) {
      if (candidate.id == 'auto' || candidate.id == 'no') {
        continue;
      }
      if (candidate.id == track.id) {
        for (final hint in _audioTrackHints) {
          if (hint.orderIndex == realOrder) {
            return hint;
          }
        }
        return realOrder < _audioTrackHints.length
            ? _audioTrackHints[realOrder]
            : null;
      }
      realOrder++;
    }
    return null;
  }

  static PlayerSubtitleStyle _loadStyleFromStorage() {
    try {
      return PlayerSubtitleStyle.fromStorage();
    } catch (_) {
      return PlayerSubtitleStyle.defaults();
    }
  }

  static List<AudioTrack> _normalizeAudioTracks(List<AudioTrack> raw) {
    final seenIds = <String>{'auto', 'no'};
    final real = <AudioTrack>[];
    for (final track in raw) {
      if (track.id.isEmpty || !seenIds.add(track.id)) {
        continue;
      }
      real.add(track);
    }
    return List<AudioTrack>.unmodifiable([
      AudioTrack.auto(),
      ...real,
      AudioTrack.no(),
    ]);
  }

  static List<SubtitleTrack> _normalizeSubtitleTracks(List<SubtitleTrack> raw) {
    final seenIds = <String>{'auto', 'no'};
    final real = <SubtitleTrack>[];
    for (final track in raw) {
      if (track.id.isEmpty || !seenIds.add(track.id)) {
        continue;
      }
      real.add(track);
    }
    return List<SubtitleTrack>.unmodifiable([
      SubtitleTrack.auto(),
      ...real,
      SubtitleTrack.no(),
    ]);
  }

  static bool _hasRealMediaTracks(Tracks tracks) {
    return tracks.video.any((t) => t.id != 'auto' && t.id != 'no') ||
        tracks.audio.any((t) => t.id != 'auto' && t.id != 'no');
  }

  static bool _hasRealAudioTracks(Tracks tracks) {
    return tracks.audio.any((t) => t.id != 'auto' && t.id != 'no');
  }

  static Future<void> applySubtitleStyleToNativePlayer(
    NativePlayer pp,
    PlayerSubtitleStyle style, {
    SubtitleViewportMetrics viewport = const SubtitleViewportMetrics(),
    double? delaySeconds,
    bool Function()? isValid,
  }) async {
    final properties = style.toMpvProperties(
      viewport: viewport,
      delaySeconds: delaySeconds,
    );

    for (final entry in properties.entries) {
      if (isValid != null && !isValid()) {
        return;
      }
      try {
        await pp.setProperty(entry.key, entry.value);
      } catch (e) {
        KazumiLogger().w(
          'PlayerTrackController: failed to set mpv property ${entry.key}=${entry.value}',
          error: e,
        );
      }
    }
  }

  PlayerTrackSnapshot captureSnapshot() {
    return PlayerTrackSnapshot(
      audioTrack: _currentAudioTrack,
      subtitleTrack: _currentSubtitleTrack,
      activeExternalSubtitlePath: _activeExternalSubtitlePath,
      subtitleDelaySeconds: _subtitleDelaySeconds,
      subtitleStyle: _subtitleStyle,
    );
  }

  void attach(
    Player player, {
    required bool effectiveLibass,
    List<String> initialExternalSubtitles = const [],
    Map<String, String> initialExternalSubtitleTitles = const {},
    Map<String, ExternalSubtitleMeta> externalSubtitleMeta = const {},
    List<PlayerAudioTrackHint> audioTrackHints = const [],
    String? originalLanguage,
    PlaybackMemoryContext? memoryContext,
    PlayerTrackSnapshot? restoreSnapshot,
  }) {
    if (_isDisposed) {
      return;
    }
    final sessionId = ++_sessionId;
    _cancelSubscriptionsSync();

    _player = player;
    _effectiveLibass = effectiveLibass;
    _memoryContext = memoryContext;
    _resolvedMemory = memoryContext != null
        ? _memoryRepository.resolve(memoryContext)
        : null;
    _audioTrackHints = List<PlayerAudioTrackHint>.unmodifiable(audioTrackHints);
    final trimmedOrigLang = originalLanguage?.trim();
    _originalLanguage =
        (trimmedOrigLang != null && trimmedOrigLang.isNotEmpty)
            ? trimmedOrigLang
            : null;
    _audioSelectionSource = null;

    final globalStyle = _loadStyleFromStorage();
    final rememberedFontScale = _resolvedMemory?.effectiveFontScale;
    if (restoreSnapshot != null) {
      _subtitleStyle = restoreSnapshot.subtitleStyle;
      _subtitleDelaySeconds = restoreSnapshot.subtitleDelaySeconds;
      _hasFontScaleOverride =
          (_subtitleStyle.fontScale - globalStyle.fontScale).abs() > 0.001;
    } else if (rememberedFontScale != null) {
      _subtitleStyle = globalStyle.copyWith(
        fontScale: rememberedFontScale
            .clamp(
              PlayerSubtitleStyle.minFontScale,
              PlayerSubtitleStyle.maxFontScale,
            )
            .toDouble(),
      );
      _hasFontScaleOverride = true;
      _subtitleDelaySeconds = _resolvedMemory?.effectiveDelaySeconds ?? 0.0;
    } else {
      _subtitleStyle = globalStyle;
      _hasFontScaleOverride = false;
      _subtitleDelaySeconds = _resolvedMemory?.effectiveDelaySeconds ?? 0.0;
    }

    _activeExternalSubtitlePath = null;
    _activeSid = null;
    _externalTrackPathById.clear();
    _externalSubtitleTitleByPath.clear();
    _externalSubtitleMetaByPath.clear();
    for (final entry in initialExternalSubtitleTitles.entries) {
      final key = entry.key.trim();
      final value = entry.value.trim();
      if (key.isNotEmpty && value.isNotEmpty) {
        _externalSubtitleTitleByPath[key] = value;
      }
    }
    for (final entry in externalSubtitleMeta.entries) {
      final key = entry.key.trim();
      if (key.isNotEmpty) {
        _externalSubtitleMetaByPath[key] = entry.value;
        if (entry.value.title.trim().isNotEmpty) {
          _externalSubtitleTitleByPath[key] = entry.value.title.trim();
        }
      }
    }

    _initialSubtitlesMounted = false;
    _autoMountInProgress = false;
    _autoMountCancelled = false;
    _autoMountReadyFailures = 0;

    _audioAutoSelectionDone = false;
    _audioAutoSelectionInProgress = false;
    _userSelectedAudio = false;
    _subtitleMemoryRestoreDone = false;
    _subtitleMemoryRestoreInProgress = false;
    _userSelectedSubtitle = false;

    final initialTracks = player.state.tracks;
    final initialTrack = player.state.track;
    _audioTracks = _normalizeAudioTracks(initialTracks.audio);
    _subtitleTracks = _normalizeSubtitleTracks(initialTracks.subtitle);
    _currentAudioTrack = initialTrack.audio;
    if (!initialTrack.subtitle.uri && !initialTrack.subtitle.data) {
      _activeSid = initialTrack.subtitle.id;
      _currentSubtitleTrack = _resolveSubtitleTrack(initialTrack.subtitle);
    } else {
      _currentSubtitleTrack = initialTrack.subtitle;
    }

    final preparedInitialSubtitles = _prepareInitialExternalSubtitles(
      initialExternalSubtitles,
      restoreSnapshot: restoreSnapshot,
    );
    final shouldActivateFirstExternal = _shouldActivateFirstExternalSubtitle(
      preparedInitialSubtitles,
      restoreSnapshot: restoreSnapshot,
    );

    unawaited(
      _applyMpvSubtitleProperties(
        player,
        sessionId,
        _subtitleStyle,
        _subtitleDelaySeconds,
      ),
    );

    _tracksSub = player.stream.tracks.listen((tracks) {
      if (sessionId != _sessionId || !identical(_player, player)) {
        return;
      }
      _audioTracks = _normalizeAudioTracks(tracks.audio);
      _subtitleTracks = _normalizeSubtitleTracks(tracks.subtitle);
      _syncCurrentSubtitleTrackFromList();
      _safeNotifyListeners();

      if (_hasRealAudioTracks(tracks) &&
          !_audioAutoSelectionDone &&
          !_audioAutoSelectionInProgress &&
          !_userSelectedAudio) {
        unawaited(
          _tryAutoSelectAudio(
            player,
            sessionId,
            restoreSnapshot: restoreSnapshot,
          ),
        );
      }

      if (preparedInitialSubtitles.isNotEmpty &&
          !_initialSubtitlesMounted &&
          !_autoMountInProgress &&
          !_autoMountCancelled &&
          _hasRealMediaTracks(tracks)) {
        unawaited(
          _tryMountInitialSubtitles(
            player,
            sessionId,
            preparedInitialSubtitles,
            activateFirst: shouldActivateFirstExternal,
            restoreSnapshot: restoreSnapshot,
          ),
        );
      } else if (preparedInitialSubtitles.isEmpty &&
          _hasRealMediaTracks(tracks) &&
          !_subtitleMemoryRestoreDone &&
          !_subtitleMemoryRestoreInProgress &&
          !_userSelectedSubtitle) {
        unawaited(
          _tryRestoreSubtitleTrackMemory(
            player,
            sessionId,
            restoreSnapshot: restoreSnapshot,
          ),
        );
      }
    });

    _trackSub = player.stream.track.listen((track) {
      if (sessionId != _sessionId || !identical(_player, player)) {
        return;
      }
      _currentAudioTrack = track.audio;
      if (!track.subtitle.uri && !track.subtitle.data) {
        _activeSid = track.subtitle.id;
        _currentSubtitleTrack = _resolveSubtitleTrack(track.subtitle);
      } else {
        _syncCurrentSubtitleTrackFromList();
      }
      _safeNotifyListeners();
    });

    if (_hasRealAudioTracks(initialTracks)) {
      unawaited(
        _tryAutoSelectAudio(
          player,
          sessionId,
          restoreSnapshot: restoreSnapshot,
        ),
      );
    }

    if (preparedInitialSubtitles.isNotEmpty) {
      _durationSub = player.stream.duration.listen((duration) {
        if (sessionId != _sessionId || !identical(_player, player)) {
          return;
        }
        if (duration > Duration.zero &&
            !_initialSubtitlesMounted &&
            !_autoMountInProgress &&
            !_autoMountCancelled) {
          unawaited(
            _tryMountInitialSubtitles(
              player,
              sessionId,
              preparedInitialSubtitles,
              activateFirst: shouldActivateFirstExternal,
              restoreSnapshot: restoreSnapshot,
            ),
          );
        }
      });

      if (_hasRealMediaTracks(initialTracks) ||
          player.state.duration > Duration.zero) {
        unawaited(
          _tryMountInitialSubtitles(
            player,
            sessionId,
            preparedInitialSubtitles,
            activateFirst: shouldActivateFirstExternal,
            restoreSnapshot: restoreSnapshot,
          ),
        );
      } else {
        _subtitleMountTimer = Timer(const Duration(milliseconds: 1200), () {
          if (sessionId != _sessionId ||
              !identical(_player, player) ||
              _initialSubtitlesMounted ||
              _autoMountInProgress ||
              _autoMountCancelled) {
            return;
          }
          unawaited(
            _tryMountInitialSubtitles(
              player,
              sessionId,
              preparedInitialSubtitles,
              activateFirst: shouldActivateFirstExternal,
              restoreSnapshot: restoreSnapshot,
              fromFallbackTimer: true,
            ),
          );
        });
      }
    } else if (_hasRealMediaTracks(initialTracks)) {
      unawaited(
        _tryRestoreSubtitleTrackMemory(
          player,
          sessionId,
          restoreSnapshot: restoreSnapshot,
        ),
      );
    }

    _safeNotifyListeners();
  }

  List<String> _prepareInitialExternalSubtitles(
    List<String> rawPaths, {
    PlayerTrackSnapshot? restoreSnapshot,
  }) {
    final cleaned = <String>[];
    final seen = <String>{};
    void addIfValid(String? raw) {
      final trimmed = raw?.trim() ?? '';
      if (trimmed.isEmpty) return;
      final key = SubtitleMemoryRecord.sanitizeExternalSubtitleRef(trimmed);
      if (seen.add(key)) {
        cleaned.add(trimmed);
      }
    }

    if (restoreSnapshot?.activeExternalSubtitlePath != null) {
      addIfValid(restoreSnapshot!.activeExternalSubtitlePath);
    }

    final videoSub = _resolvedMemory?.videoSubtitle;
    if (videoSub != null &&
        videoSub.disabled != true &&
        videoSub.externalPath != null &&
        videoSub.externalPath!.isNotEmpty) {
      final path = videoSub.externalPath!;
      final isHttp =
          path.startsWith('http://') || path.startsWith('https://');
      if (!isHttp && File(path).existsSync()) {
        addIfValid(path);
      }
    }

    for (final raw in rawPaths) {
      addIfValid(raw);
    }

    if (cleaned.length <= 1) {
      return List<String>.unmodifiable(cleaned);
    }

    // Reorder candidates if per-video or series memory matches a specific
    // external subtitle (e.g. Jellyfin streamIndex/title or local language).
    String? preferred;
    if (videoSub != null && videoSub.disabled != true) {
      preferred = SubtitleTrackSelector.matchExternalSubtitlePath(
        cleaned,
        videoSub,
        allowExactPath: true,
        metaByPath: _externalSubtitleMetaByPath,
      );
    }
    final seriesSub = _resolvedMemory?.seriesSubtitle;
    if (preferred == null && seriesSub != null && seriesSub.disabled != true) {
      preferred = SubtitleTrackSelector.matchExternalSubtitlePath(
        cleaned,
        seriesSub,
        allowExactPath: false,
        metaByPath: _externalSubtitleMetaByPath,
      );
    }

    if (preferred != null && cleaned.first != preferred) {
      cleaned.remove(preferred);
      cleaned.insert(0, preferred);
    }
    return List<String>.unmodifiable(cleaned);
  }

  bool _shouldActivateFirstExternalSubtitle(
    List<String> preparedPaths, {
    PlayerTrackSnapshot? restoreSnapshot,
  }) {
    if (preparedPaths.isEmpty) {
      return false;
    }
    if (restoreSnapshot != null) {
      if (restoreSnapshot.subtitleTrack.id == 'no') {
        return false;
      }
      if (restoreSnapshot.activeExternalSubtitlePath != null) {
        return true;
      }
      if (restoreSnapshot.subtitleTrack.id != 'auto') {
        return false;
      }
    }
    final videoSub = _resolvedMemory?.videoSubtitle;
    if (videoSub != null) {
      if (videoSub.disabled == true) {
        return false;
      }
      final wantsEmbedded = videoSub.externalPath == null &&
          videoSub.externalStreamIndex == null &&
          videoSub.externalTitle == null &&
          videoSub.trackId != null &&
          videoSub.trackId!.isNotEmpty;
      if (wantsEmbedded) {
        return false;
      }
    }
    final seriesSub = _resolvedMemory?.seriesSubtitle;
    if (videoSub == null && seriesSub != null && seriesSub.disabled == true) {
      return false;
    }
    return true;
  }

  Future<void> detach() async {
    _sessionId++;
    final tracksSub = _tracksSub;
    final trackSub = _trackSub;
    final durationSub = _durationSub;
    final mountTimer = _subtitleMountTimer;

    _tracksSub = null;
    _trackSub = null;
    _durationSub = null;
    _subtitleMountTimer = null;
    _player = null;
    _effectiveLibass = false;
    _initialSubtitlesMounted = false;
    _autoMountInProgress = false;
    _autoMountCancelled = false;
    _autoMountReadyFailures = 0;
    _audioAutoSelectionDone = false;
    _audioAutoSelectionInProgress = false;
    _userSelectedAudio = false;
    _subtitleMemoryRestoreDone = false;
    _subtitleMemoryRestoreInProgress = false;
    _userSelectedSubtitle = false;
    _memoryContext = null;
    _resolvedMemory = null;
    _audioSelectionSource = null;
    _hasFontScaleOverride = false;
    _audioTrackHints = const [];
    _originalLanguage = null;
    _externalTrackPathById.clear();
    _externalSubtitleTitleByPath.clear();
    _externalSubtitleMetaByPath.clear();
    _activeSid = null;

    mountTimer?.cancel();

    _audioTracks = List<AudioTrack>.unmodifiable([
      AudioTrack.auto(),
      AudioTrack.no(),
    ]);
    _currentAudioTrack = AudioTrack.auto();
    _subtitleTracks = List<SubtitleTrack>.unmodifiable([
      SubtitleTrack.auto(),
      SubtitleTrack.no(),
    ]);
    _currentSubtitleTrack = SubtitleTrack.auto();
    _subtitleDelaySeconds = 0.0;
    _activeExternalSubtitlePath = null;

    await Future.wait([
      tracksSub?.cancel() ?? Future<void>.value(),
      trackSub?.cancel() ?? Future<void>.value(),
      durationSub?.cancel() ?? Future<void>.value(),
    ]);

    _safeNotifyListeners();
  }

  /// Called by [PlayerItemSurface] whenever orientation, size, safe area, or
  /// control visibility changes so libass `MarginV` / `sub-margin-y` stay synced.
  void updateViewportMetrics(SubtitleViewportMetrics next) {
    final layoutChanged = !_viewportMetrics.sameLayoutAs(next);
    final anyChanged = _viewportMetrics != next;
    _viewportMetrics = next;
    if (!anyChanged) {
      return;
    }
    if (layoutChanged) {
      final player = _player;
      final sessionId = _sessionId;
      if (player != null && _effectiveLibass) {
        unawaited(
          _settingsWrites.run(() async {
            if (sessionId != _sessionId || !identical(_player, player)) {
              return;
            }
            await _applyMpvSubtitleProperties(
              player,
              sessionId,
              _subtitleStyle,
              null,
            );
          }),
        );
      }
    }
  }

  Future<void> selectAudioTrack(AudioTrack track) async {
    final player = _player;
    if (player == null) {
      return;
    }
    _userSelectedAudio = true;
    _audioAutoSelectionDone = true;
    final sessionId = _sessionId;
    try {
      await player.setAudioTrack(track);
      if (sessionId != _sessionId || !identical(_player, player)) {
        return;
      }
      _currentAudioTrack = track;
      _audioSelectionSource = null;
      _safeNotifyListeners();

      final memoryContext = _memoryContext;
      if (memoryContext != null && loadRememberManualAudioSelection()) {
        final record = _buildAudioMemoryRecord(track);
        unawaited(
          _memoryRepository.saveAudioSelection(
            memoryContext,
            selection: record,
          ),
        );
      }
    } catch (e) {
      KazumiLogger().w(
        'PlayerTrackController: failed to select audio track ${track.id}',
        error: e,
      );
    }
  }

  AudioMemoryRecord _buildAudioMemoryRecord(AudioTrack track) {
    if (track.id == 'auto') {
      return const AudioMemoryRecord();
    }
    if (track.id == 'no') {
      return const AudioMemoryRecord(disabled: true);
    }
    final hint = _hintForAudioTrack(track);
    final effectiveLang = (track.language?.trim().isNotEmpty == true &&
            track.language!.trim().toLowerCase() != 'und')
        ? track.language!.trim()
        : (hint?.language.trim().isNotEmpty == true
            ? hint!.language.trim()
            : track.language?.trim());
    final effectiveTitle = (track.title?.trim().isNotEmpty == true)
        ? track.title!.trim()
        : (hint?.title.trim().isNotEmpty == true ? hint!.title.trim() : null);
    final effectiveCodec = (track.codec?.trim().isNotEmpty == true)
        ? track.codec!.trim()
        : (hint?.codec.trim().isNotEmpty == true ? hint!.codec.trim() : null);
    return AudioMemoryRecord(
      trackId: track.id,
      trackLanguage: effectiveLang,
      trackTitle: effectiveTitle,
      trackCodec: effectiveCodec,
      jellyfinStreamIndex: hint?.streamIndex,
    );
  }

  Future<void> selectSubtitleTrack(SubtitleTrack track) async {
    final player = _player;
    if (player == null) {
      return;
    }
    _userSelectedSubtitle = true;
    _subtitleMemoryRestoreDone = true;
    _cancelAutoSubtitleMount();
    final sessionId = _sessionId;
    try {
      await player.setSubtitleTrack(track);
      if (sessionId != _sessionId || !identical(_player, player)) {
        return;
      }
      _activeSid = track.id;
      _currentSubtitleTrack = _resolveSubtitleTrack(track);
      final mappedExternalPath = _externalTrackPathById[track.id];
      if (mappedExternalPath != null) {
        _activeExternalSubtitlePath = mappedExternalPath;
        onExternalSubtitleChanged?.call(mappedExternalPath);
      } else if (_activeExternalSubtitlePath != null) {
        _activeExternalSubtitlePath = null;
        onExternalSubtitleChanged?.call(null);
      }
      _safeNotifyListeners();

      final memoryContext = _memoryContext;
      if (memoryContext != null) {
        final record = _buildSubtitleMemoryRecord(
          _currentSubtitleTrack,
          externalPath: mappedExternalPath,
        );
        unawaited(
          _memoryRepository.saveSubtitleSelection(
            memoryContext,
            selection: record,
          ),
        );
      }
    } catch (e) {
      KazumiLogger().w(
        'PlayerTrackController: failed to select subtitle track ${track.id}',
        error: e,
      );
    }
  }

  SubtitleMemoryRecord _buildSubtitleMemoryRecord(
    SubtitleTrack track, {
    String? externalPath,
  }) {
    if (track.id == 'no') {
      return const SubtitleMemoryRecord(disabled: true);
    }
    if (track.id == 'auto') {
      return const SubtitleMemoryRecord();
    }
    if (externalPath != null && externalPath.isNotEmpty) {
      final meta = _externalSubtitleMetaByPath[externalPath];
      return SubtitleMemoryRecord(
        disabled: false,
        externalPath: SubtitleMemoryRecord.sanitizeExternalSubtitleRef(
          externalPath,
        ),
        externalTitle: labelForExternalSubtitle(externalPath),
        externalStreamIndex: meta?.streamIndex,
        trackId: track.id,
        trackLanguage: meta?.language.isNotEmpty == true
            ? meta!.language
            : track.language,
        trackTitle: labelForExternalSubtitle(externalPath),
        trackCodec:
            meta?.codec.isNotEmpty == true ? meta!.codec : track.codec,
      );
    }
    return SubtitleMemoryRecord(
      disabled: false,
      trackId: track.id,
      trackLanguage: track.language,
      trackTitle: track.title,
      trackCodec: track.codec,
    );
  }

  Future<bool> loadExternalSubtitle(String filePath, {String? title}) async {
    final trimmedPath = filePath.trim();
    final player = _player;
    if (player == null || trimmedPath.isEmpty) {
      return false;
    }
    _userSelectedSubtitle = true;
    _subtitleMemoryRestoreDone = true;
    _cancelAutoSubtitleMount();
    final sessionId = _sessionId;
    final resolvedTitle = (title != null && title.trim().isNotEmpty)
        ? title.trim()
        : labelForExternalSubtitle(trimmedPath);
    try {
      final beforeIds = _currentSubtitleTrackIds(player);
      final prevSid = await _readActiveSid(player);
      if (sessionId != _sessionId || !identical(_player, player)) {
        return false;
      }

      await player.setSubtitleTrack(
        SubtitleTrack.uri(trimmedPath, title: resolvedTitle),
      );
      if (sessionId != _sessionId || !identical(_player, player)) {
        return false;
      }

      final mountedSid = await _waitForAddedSubtitleSid(
        player,
        sessionId,
        beforeIds: beforeIds,
        prevSid: prevSid,
        maxPolls: 4,
        pollInterval: const Duration(milliseconds: 60),
      );
      if (sessionId != _sessionId || !identical(_player, player)) {
        return false;
      }
      if (!_isValidSid(mountedSid)) {
        KazumiLogger().w(
          'PlayerTrackController: mpv rejected external subtitle $trimmedPath',
        );
        return false;
      }

      final sid = mountedSid!;
      _externalTrackPathById[sid] = trimmedPath;
      _externalSubtitleTitleByPath[trimmedPath] = resolvedTitle;
      _activeSid = sid;
      _activeExternalSubtitlePath = trimmedPath;
      _subtitleTracks = _normalizeSubtitleTracks(player.state.tracks.subtitle);
      _currentSubtitleTrack = _resolveSubtitleTrack(
        SubtitleTrack(sid, resolvedTitle, null),
      );
      onExternalSubtitleChanged?.call(trimmedPath);
      _safeNotifyListeners();

      final memoryContext = _memoryContext;
      if (memoryContext != null) {
        final ext = p.extension(trimmedPath).replaceFirst('.', '').toLowerCase();
        unawaited(
          _memoryRepository.saveSubtitleSelection(
            memoryContext,
            selection: SubtitleMemoryRecord(
              disabled: false,
              externalPath: trimmedPath,
              externalTitle: resolvedTitle,
              trackId: sid,
              trackTitle: resolvedTitle,
              trackCodec: ext.isNotEmpty ? ext : null,
            ),
          ),
        );
      }
      return true;
    } catch (e) {
      KazumiLogger().w(
        'PlayerTrackController: failed to load external subtitle $trimmedPath',
        error: e,
      );
      return false;
    }
  }

  /// Updates the per-video / per-series font scale override without overwriting
  /// the global default setting.
  Future<void> updateVideoFontScale(double fontScale) async {
    final clamped = fontScale
        .clamp(
          PlayerSubtitleStyle.minFontScale,
          PlayerSubtitleStyle.maxFontScale,
        )
        .toDouble();
    _subtitleStyle = _subtitleStyle.copyWith(fontScale: clamped);
    final globalScale = _loadStyleFromStorage().fontScale;
    _hasFontScaleOverride = (clamped - globalScale).abs() > 0.001;
    _safeNotifyListeners();

    final memoryContext = _memoryContext;
    if (memoryContext != null) {
      unawaited(
        _memoryRepository.saveSubtitleFontScale(
          memoryContext,
          fontScale: clamped,
        ),
      );
    }

    await _settingsWrites.run(() async {
      final player = _player;
      final sessionId = _sessionId;
      if (player != null) {
        await _applyMpvSubtitleProperties(
          player,
          sessionId,
          _subtitleStyle,
          null,
        );
      }
    });
  }

  /// Clears per-video / per-series font scale override and reloads global style.
  Future<void> resetFontScaleOverrideToGlobal() async {
    final globalStyle = _loadStyleFromStorage();
    _subtitleStyle = globalStyle;
    _hasFontScaleOverride = false;
    _safeNotifyListeners();

    final memoryContext = _memoryContext;
    if (memoryContext != null) {
      unawaited(
        _memoryRepository.saveSubtitleFontScale(
          memoryContext,
          fontScale: null,
        ),
      );
    }

    await _settingsWrites.run(() async {
      final player = _player;
      final sessionId = _sessionId;
      if (player != null) {
        await _applyMpvSubtitleProperties(
          player,
          sessionId,
          _subtitleStyle,
          null,
        );
      }
    });
  }

  /// Saves current style (including active fontScale) as the global default
  /// and clears any per-video/series fontScale divergence.
  Future<void> updateSubtitleStyle(PlayerSubtitleStyle newStyle) async {
    _subtitleStyle = newStyle;
    final memoryContext = _memoryContext;
    if (memoryContext != null && _hasFontScaleOverride) {
      final globalScale = _loadStyleFromStorage().fontScale;
      if ((newStyle.fontScale - globalScale).abs() < 0.001) {
        _hasFontScaleOverride = false;
      }
    }
    _safeNotifyListeners();

    await _settingsWrites.run(() async {
      final latestStyle = _subtitleStyle;
      try {
        await Future.wait([
          GStorage.putSetting(
            SettingsKeys.subtitleUseLibass,
            latestStyle.useLibass,
          ),
          if (!_hasFontScaleOverride)
            GStorage.putSetting(
              SettingsKeys.subtitleFontScale,
              latestStyle.fontScale,
            ),
          GStorage.putSetting(
            SettingsKeys.subtitleBottomMarginPortrait,
            latestStyle.bottomMarginPortrait,
          ),
          GStorage.putSetting(
            SettingsKeys.subtitleBottomMarginLandscape,
            latestStyle.bottomMarginLandscape,
          ),
          GStorage.putSetting(
            SettingsKeys.subtitleOutlineWidth,
            latestStyle.outlineWidth,
          ),
          GStorage.putSetting(
            SettingsKeys.subtitleShadowEnabled,
            latestStyle.shadowEnabled,
          ),
          GStorage.putSetting(
            SettingsKeys.subtitleBackgroundOpacity,
            latestStyle.backgroundOpacity,
          ),
          GStorage.putSetting(
            SettingsKeys.subtitleColor,
            latestStyle.colorValue,
          ),
          GStorage.putSetting(
            SettingsKeys.subtitleBold,
            latestStyle.bold,
          ),
        ]);
      } catch (e) {
        KazumiLogger().w(
          'PlayerTrackController: failed to persist subtitle style',
          error: e,
        );
      }

      final player = _player;
      final sessionId = _sessionId;
      if (player != null) {
        await _applyMpvSubtitleProperties(player, sessionId, latestStyle, null);
      }
    });
  }

  Future<void> saveCurrentStyleAsGlobalDefault() async {
    _hasFontScaleOverride = false;
    final memoryContext = _memoryContext;
    if (memoryContext != null) {
      unawaited(
        _memoryRepository.saveSubtitleFontScale(
          memoryContext,
          fontScale: null,
        ),
      );
    }
    await updateSubtitleStyle(_subtitleStyle);
  }

  Future<void> setSubtitleDelay(double seconds) async {
    final clamped = seconds.clamp(-10.0, 10.0).toDouble();
    final normalized = clamped.abs() < 0.001 ? 0.0 : clamped;
    _subtitleDelaySeconds = normalized;
    _safeNotifyListeners();

    final memoryContext = _memoryContext;
    if (memoryContext != null) {
      unawaited(
        _memoryRepository.saveSubtitleDelay(
          memoryContext,
          delaySeconds: normalized,
        ),
      );
    }

    final player = _player;
    final sessionId = _sessionId;
    if (player == null) {
      return;
    }

    await _settingsWrites.run(() async {
      if (sessionId != _sessionId || !identical(_player, player)) {
        return;
      }
      final platform = player.platform;
      if (platform is! NativePlayer) {
        return;
      }
      final latestDelay = _subtitleDelaySeconds;
      try {
        await platform.setProperty(
          'sub-delay',
          latestDelay.toStringAsFixed(2),
        );
      } catch (e) {
        KazumiLogger().w(
          'PlayerTrackController: failed to set sub-delay=$latestDelay',
          error: e,
        );
      }
    });
  }

  static String formatAudioTrackLabel(AudioTrack track, {int? index}) {
    if (track.id == 'auto') {
      return '自动';
    }
    if (track.id == 'no') {
      return '关闭音轨';
    }
    final parts = <String>[
      if (track.title != null && track.title!.trim().isNotEmpty)
        track.title!.trim(),
      if (track.language != null && track.language!.trim().isNotEmpty)
        track.language!.trim(),
      if (track.codec != null && track.codec!.trim().isNotEmpty)
        track.codec!.trim(),
      if (track.channels != null && track.channels!.trim().isNotEmpty)
        track.channels!.trim(),
    ];
    if (parts.isEmpty) {
      return '音轨 ${index ?? track.id}';
    }
    return parts.join(' · ');
  }

  static String formatSubtitleTrackLabel(SubtitleTrack track, {int? index}) {
    if (track.id == 'auto') {
      return '自动';
    }
    if (track.id == 'no') {
      return '关闭字幕';
    }
    final parts = <String>[
      if (track.title != null && track.title!.trim().isNotEmpty)
        track.title!.trim(),
      if (track.language != null && track.language!.trim().isNotEmpty)
        track.language!.trim(),
      if (track.codec != null && track.codec!.trim().isNotEmpty)
        track.codec!.trim(),
    ];
    if (parts.isEmpty) {
      return '字幕 ${index ?? track.id}';
    }
    return parts.join(' · ');
  }

  Future<void> _tryAutoSelectAudio(
    Player player,
    int sessionId, {
    PlayerTrackSnapshot? restoreSnapshot,
  }) async {
    if (_audioAutoSelectionDone ||
        _audioAutoSelectionInProgress ||
        _userSelectedAudio ||
        sessionId != _sessionId ||
        !identical(_player, player)) {
      return;
    }
    _audioAutoSelectionInProgress = true;
    try {
      final mpvDispositions = await _readMpvAudioTrackDispositions(player);
      if (sessionId != _sessionId ||
          !identical(_player, player) ||
          _userSelectedAudio) {
        return;
      }

      if (restoreSnapshot != null && restoreSnapshot.audioTrack.id != 'auto') {
        final target = restoreSnapshot.audioTrack;
        if (target.id == 'no' ||
            _audioTracks.any((track) => track.id == target.id)) {
          await player.setAudioTrack(target);
          if (sessionId == _sessionId && identical(_player, player)) {
            _currentAudioTrack = target;
            _audioAutoSelectionDone = true;
            _safeNotifyListeners();
          }
          return;
        }
      }

      final candidates = AudioTrackSelector.buildCandidates(
        _audioTracks,
        hints: _audioTrackHints,
        mpvDispositions: mpvDispositions,
      );
      if (candidates.isEmpty) {
        return;
      }

      final mode = loadAudioSelectionMode();
      final preferences = loadAudioLanguagePreferences();
      final rememberManual = loadRememberManualAudioSelection();
      final decision = AudioTrackSelector.select(
        candidates: candidates,
        mode: mode,
        preferences: preferences,
        originalLanguage: _originalLanguage,
        memory: _resolvedMemory,
        rememberManualSelection: rememberManual,
      );
      _audioAutoSelectionDone = true;
      if (decision == null) {
        return;
      }

      if (decision.track.id != _currentAudioTrack.id) {
        await player.setAudioTrack(decision.track);
        if (sessionId != _sessionId || !identical(_player, player)) {
          return;
        }
        _currentAudioTrack = decision.track;
      }
      _audioSelectionSource = decision.source;
      _safeNotifyListeners();
      KazumiLogger().i(
        'PlayerTrackController: auto-selected audio track ${decision.track.id} '
        'via ${decision.source.name}',
      );
    } catch (e) {
      KazumiLogger().w(
        'PlayerTrackController: failed auto-selecting audio track',
        error: e,
      );
    } finally {
      if (sessionId == _sessionId) {
        _audioAutoSelectionInProgress = false;
      }
    }
  }

  Future<Map<String, MpvAudioTrackDisposition>>
      _readMpvAudioTrackDispositions(Player player) async {
    final platform = player.platform;
    if (platform is! NativePlayer) {
      return const {};
    }
    try {
      final raw = await platform.getProperty('track-list');
      return AudioTrackSelector.parseMpvTrackListDispositions(raw);
    } catch (_) {
      return const {};
    }
  }

  Future<void> _tryRestoreSubtitleTrackMemory(
    Player player,
    int sessionId, {
    PlayerTrackSnapshot? restoreSnapshot,
  }) async {
    if (_subtitleMemoryRestoreDone ||
        _subtitleMemoryRestoreInProgress ||
        _userSelectedSubtitle ||
        sessionId != _sessionId ||
        !identical(_player, player)) {
      return;
    }
    _subtitleMemoryRestoreInProgress = true;
    try {
      if (restoreSnapshot != null &&
          restoreSnapshot.activeExternalSubtitlePath == null &&
          restoreSnapshot.subtitleTrack.id != 'auto') {
        final target = restoreSnapshot.subtitleTrack;
        if (target.id == 'no' ||
            _subtitleTracks.any((track) => track.id == target.id)) {
          await player.setSubtitleTrack(target);
          if (sessionId == _sessionId && identical(_player, player)) {
            _activeSid = target.id;
            _currentSubtitleTrack = _resolveSubtitleTrack(target);
            _subtitleMemoryRestoreDone = true;
            _safeNotifyListeners();
          }
          return;
        }
      }

      final memory = _resolvedMemory;
      if (memory == null) {
        _subtitleMemoryRestoreDone = true;
        return;
      }

      SubtitleTrack? matched;
      final videoSub = memory.videoSubtitle;
      if (videoSub != null && videoSub.hasTrackSelection) {
        matched = SubtitleTrackSelector.matchTrack(
          _subtitleTracks,
          videoSub,
          allowExactTrackId: true,
          externalPathByTrackId: _externalTrackPathById,
          externalMetaByPath: _externalSubtitleMetaByPath,
        );
      }
      final seriesSub = memory.seriesSubtitle;
      if (matched == null &&
          seriesSub != null &&
          seriesSub.hasTrackSelection) {
        matched = SubtitleTrackSelector.matchTrack(
          _subtitleTracks,
          seriesSub,
          allowExactTrackId: false,
          externalPathByTrackId: _externalTrackPathById,
          externalMetaByPath: _externalSubtitleMetaByPath,
        );
      }

      _subtitleMemoryRestoreDone = true;
      if (matched == null) {
        return;
      }

      if (matched.id != _currentSubtitleTrack.id) {
        await player.setSubtitleTrack(matched);
        if (sessionId != _sessionId || !identical(_player, player)) {
          return;
        }
        _activeSid = matched.id;
        _currentSubtitleTrack = _resolveSubtitleTrack(matched);
        _activeExternalSubtitlePath = _externalTrackPathById[matched.id];
        _safeNotifyListeners();
      }
    } catch (e) {
      KazumiLogger().w(
        'PlayerTrackController: failed restoring subtitle memory',
        error: e,
      );
    } finally {
      if (sessionId == _sessionId) {
        _subtitleMemoryRestoreInProgress = false;
      }
    }
  }

  static bool _isValidSid(String? sid) {
    if (sid == null) {
      return false;
    }
    final trimmed = sid.trim();
    if (trimmed.isEmpty ||
        trimmed == 'no' ||
        trimmed == 'auto' ||
        trimmed == 'false' ||
        trimmed == 'yes') {
      return false;
    }
    final parsed = int.tryParse(trimmed);
    return parsed != null && parsed > 0;
  }

  static bool _isNewlyAddedSid(
    String? sid, {
    required Set<String> beforeIds,
    required String? prevSid,
  }) {
    if (!_isValidSid(sid)) {
      return false;
    }
    if (!beforeIds.contains(sid)) {
      return true;
    }
    return prevSid != null && _isValidSid(prevSid) && sid != prevSid;
  }

  Set<String> _currentSubtitleTrackIds(Player player) {
    return <String>{
      for (final track in _subtitleTracks)
        if (track.id != 'auto' && track.id != 'no') track.id,
      for (final track in player.state.tracks.subtitle)
        if (track.id != 'auto' && track.id != 'no') track.id,
      ..._externalTrackPathById.keys,
    };
  }

  SubtitleTrack _resolveSubtitleTrack(SubtitleTrack fallback) {
    for (final track in _subtitleTracks) {
      if (track.id == fallback.id && !track.uri && !track.data) {
        return track;
      }
    }
    return fallback;
  }

  void _syncCurrentSubtitleTrackFromList() {
    final activeSid = _activeSid;
    if (activeSid == null || activeSid.isEmpty) {
      return;
    }
    for (final track in _subtitleTracks) {
      if (track.id == activeSid) {
        _currentSubtitleTrack = track;
        return;
      }
    }
  }

  Future<String?> _readActiveSid(Player player) async {
    final platform = player.platform;
    if (platform is! NativePlayer) {
      return null;
    }
    try {
      final raw = await platform.getProperty('sid');
      final trimmed = raw.trim();
      return trimmed.isEmpty ? null : trimmed;
    } catch (e) {
      KazumiLogger().w(
        'PlayerTrackController: failed to read mpv sid property',
        error: e,
      );
      return null;
    }
  }

  Future<String?> _readPlayerPath(Player player) async {
    final platform = player.platform;
    if (platform is! NativePlayer) {
      return null;
    }
    try {
      final raw = await platform.getProperty('path');
      final trimmed = raw.trim();
      return trimmed.isEmpty ? null : trimmed;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _waitForAddedSubtitleSid(
    Player player,
    int sessionId, {
    required Set<String> beforeIds,
    required String? prevSid,
    required int maxPolls,
    required Duration pollInterval,
  }) async {
    String? candidateSid;
    for (var attempt = 0; attempt <= maxPolls; attempt++) {
      if (sessionId != _sessionId || !identical(_player, player)) {
        return null;
      }
      final sid = await _readActiveSid(player);
      if (sessionId != _sessionId || !identical(_player, player)) {
        return null;
      }
      if (_isNewlyAddedSid(sid, beforeIds: beforeIds, prevSid: prevSid)) {
        candidateSid = sid;
        final inTrackList = player.state.tracks.subtitle
            .any((track) => track.id == sid);
        if (inTrackList) {
          return sid;
        }
      }
      if (attempt < maxPolls) {
        await Future<void>.delayed(pollInterval);
      }
    }
    return candidateSid;
  }

  Future<String?> _waitForNewSiblingSubtitleId(
    Player player,
    int sessionId, {
    required Set<String> beforeIds,
    required String expectedTitle,
  }) async {
    for (var attempt = 0; attempt <= 3; attempt++) {
      if (sessionId != _sessionId || !identical(_player, player)) {
        return null;
      }
      final newTracks = player.state.tracks.subtitle
          .where(
            (track) =>
                track.id != 'auto' &&
                track.id != 'no' &&
                !beforeIds.contains(track.id),
          )
          .toList(growable: false);
      if (newTracks.isNotEmpty) {
        for (final track in newTracks) {
          if (track.title == expectedTitle) {
            return track.id;
          }
        }
        return newTracks.last.id;
      }
      if (attempt < 3) {
        await Future<void>.delayed(const Duration(milliseconds: 60));
      }
    }
    return null;
  }

  void _finishAutoMountListeners() {
    _subtitleMountTimer?.cancel();
    _subtitleMountTimer = null;
    final durationSub = _durationSub;
    _durationSub = null;
    if (durationSub != null) {
      unawaited(durationSub.cancel());
    }
  }

  void _cancelAutoSubtitleMount() {
    _initialSubtitlesMounted = true;
    _autoMountCancelled = true;
    _finishAutoMountListeners();
  }

  Future<void> _tryMountInitialSubtitles(
    Player player,
    int sessionId,
    List<String> paths, {
    required bool activateFirst,
    PlayerTrackSnapshot? restoreSnapshot,
    bool fromFallbackTimer = false,
  }) async {
    if (paths.isEmpty ||
        _initialSubtitlesMounted ||
        _autoMountInProgress ||
        _autoMountCancelled ||
        sessionId != _sessionId ||
        !identical(_player, player)) {
      return;
    }

    _autoMountInProgress = true;
    try {
      final platform = player.platform;
      if (platform is NativePlayer) {
        try {
          await platform.waitForPlayerInitialization;
        } catch (e) {
          KazumiLogger().w(
            'PlayerTrackController: failed waiting for player init before mounting subtitles',
            error: e,
          );
          return;
        }
      }

      if (sessionId != _sessionId ||
          !identical(_player, player) ||
          _autoMountCancelled) {
        return;
      }

      final hasRealMedia = _hasRealMediaTracks(player.state.tracks) ||
          player.state.duration > Duration.zero;
      if (fromFallbackTimer && !hasRealMedia) {
        final loadedPath = await _readPlayerPath(player);
        if (sessionId != _sessionId ||
            !identical(_player, player) ||
            _autoMountCancelled) {
          return;
        }
        if (loadedPath == null || loadedPath.isEmpty) {
          return;
        }
      }

      if (activateFirst) {
        final firstPath = paths.first;
        final firstTitle = labelForExternalSubtitle(firstPath);
        final beforeIds = _currentSubtitleTrackIds(player);
        final prevSid = await _readActiveSid(player);
        if (sessionId != _sessionId ||
            !identical(_player, player) ||
            _autoMountCancelled) {
          return;
        }

        String? mountedSid;
        try {
          await player.setSubtitleTrack(
            SubtitleTrack.uri(firstPath, title: firstTitle),
          );
          if (sessionId != _sessionId ||
              !identical(_player, player) ||
              _autoMountCancelled) {
            return;
          }
          mountedSid = await _waitForAddedSubtitleSid(
            player,
            sessionId,
            beforeIds: beforeIds,
            prevSid: prevSid,
            maxPolls: 3,
            pollInterval: const Duration(milliseconds: 80),
          );
        } catch (e) {
          KazumiLogger().w(
            'PlayerTrackController: failed to mount initial external subtitle $firstPath',
            error: e,
          );
        }

        if (sessionId != _sessionId ||
            !identical(_player, player) ||
            _autoMountCancelled) {
          return;
        }

        if (!_isValidSid(mountedSid)) {
          if (hasRealMedia) {
            _autoMountReadyFailures++;
            if (_autoMountReadyFailures >= 2) {
              _initialSubtitlesMounted = true;
              _finishAutoMountListeners();
            }
          }
          return;
        }

        final sid = mountedSid!;
        _initialSubtitlesMounted = true;
        _finishAutoMountListeners();

        _externalTrackPathById[sid] = firstPath;
        _activeSid = sid;
        _activeExternalSubtitlePath = firstPath;
        _subtitleTracks =
            _normalizeSubtitleTracks(player.state.tracks.subtitle);
        _currentSubtitleTrack = _resolveSubtitleTrack(
          SubtitleTrack(sid, firstTitle, null),
        );
        _subtitleMemoryRestoreDone = true;
        _safeNotifyListeners();
        if (restoreSnapshot == null) {
          onAutoSubtitleMounted?.call(firstPath);
        }
      } else {
        _initialSubtitlesMounted = true;
        _finishAutoMountListeners();
      }

      final extraPaths = activateFirst ? paths.skip(1) : paths;
      if (platform is NativePlayer) {
        for (final otherPath in extraPaths) {
          if (sessionId != _sessionId ||
              !identical(_player, player) ||
              _autoMountCancelled) {
            return;
          }
          final siblingBeforeIds = _currentSubtitleTrackIds(player);
          final siblingTitle = labelForExternalSubtitle(otherPath);
          try {
            await platform.command([
              'sub-add',
              otherPath,
              'auto',
              siblingTitle,
            ]);
            if (sessionId != _sessionId ||
                !identical(_player, player) ||
                _autoMountCancelled) {
              return;
            }
            final newId = await _waitForNewSiblingSubtitleId(
              player,
              sessionId,
              beforeIds: siblingBeforeIds,
              expectedTitle: siblingTitle,
            );
            if (sessionId != _sessionId ||
                !identical(_player, player) ||
                _autoMountCancelled) {
              return;
            }
            if (_isValidSid(newId)) {
              _externalTrackPathById[newId!] = otherPath;
            }
          } catch (e) {
            KazumiLogger().w(
              'PlayerTrackController: failed to mount additional external subtitle $otherPath',
              error: e,
            );
          }
        }
      }

      if (sessionId == _sessionId && identical(_player, player)) {
        _subtitleTracks = _normalizeSubtitleTracks(player.state.tracks.subtitle);
        if (!activateFirst &&
            !_subtitleMemoryRestoreDone &&
            !_userSelectedSubtitle) {
          await _tryRestoreSubtitleTrackMemory(
            player,
            sessionId,
            restoreSnapshot: restoreSnapshot,
          );
        }
        _syncCurrentSubtitleTrackFromList();
        _safeNotifyListeners();
      }
    } finally {
      if (sessionId == _sessionId) {
        _autoMountInProgress = false;
      }
    }
  }

  Future<void> _applyMpvSubtitleProperties(
    Player player,
    int sessionId,
    PlayerSubtitleStyle style,
    double? delaySeconds,
  ) async {
    final platform = player.platform;
    if (platform is! NativePlayer) {
      return;
    }
    await applySubtitleStyleToNativePlayer(
      platform,
      style,
      viewport: _viewportMetrics,
      delaySeconds: delaySeconds,
      isValid: () => sessionId == _sessionId && identical(_player, player),
    );
  }

  void _cancelSubscriptionsSync() {
    final tracksSub = _tracksSub;
    final trackSub = _trackSub;
    final durationSub = _durationSub;
    final mountTimer = _subtitleMountTimer;

    _tracksSub = null;
    _trackSub = null;
    _durationSub = null;
    _subtitleMountTimer = null;

    mountTimer?.cancel();
    if (tracksSub != null) {
      unawaited(tracksSub.cancel());
    }
    if (trackSub != null) {
      unawaited(trackSub.cancel());
    }
    if (durationSub != null) {
      unawaited(durationSub.cancel());
    }
  }

  void _safeNotifyListeners() {
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  @override
  void addListener(VoidCallback listener) {
    if (_isDisposed) {
      return;
    }
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    if (_isDisposed) {
      return;
    }
    super.removeListener(listener);
  }

  @override
  void notifyListeners() {
    if (_isDisposed) {
      return;
    }
    super.notifyListeners();
  }

  @override
  void dispose() {
    if (_isDisposed) {
      return;
    }
    _isDisposed = true;
    _sessionId++;
    _cancelSubscriptionsSync();
    _player = null;
    _externalTrackPathById.clear();
    _externalSubtitleTitleByPath.clear();
    _externalSubtitleMetaByPath.clear();
    _activeSid = null;
    _activeExternalSubtitlePath = null;
    _initialSubtitlesMounted = false;
    _autoMountInProgress = false;
    _autoMountCancelled = true;
    onExternalSubtitleChanged = null;
    onAutoSubtitleMounted = null;
    super.dispose();
  }
}
