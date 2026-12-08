// ignore_for_file: library_private_types_in_public_api

import 'package:canvas_danmaku/canvas_danmaku.dart' as canvas;
import 'package:dio/dio.dart';
import 'package:kazumi/modules/danmaku/danmaku_episode_response.dart';
import 'package:kazumi/modules/danmaku/danmaku_module.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/pages/player/controller/jellyfin_danmaku_matcher.dart';
import 'package:kazumi/repositories/danmaku_source_memory_repository.dart';
import 'package:kazumi/request/apis/danmaku_api.dart';
import 'package:kazumi/request/clients/danmaku_client.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:mobx/mobx.dart';
import 'package:kazumi/utils/danmaku.dart';

part 'player_danmaku_controller.g.dart';

class PlayerDanmakuController extends _PlayerDanmakuController
    with _$PlayerDanmakuController {
  PlayerDanmakuController({
    required super.isLocalPlayback,
    super.downloadController,
    super.memoryRepository,
    super.jellyfinMatcher,
    super.resolveDefaultBangumiId,
    super.fetchByAnimeAndEpisode,
    super.fetchByEpisodeId,
    super.fetchAnimeEpisodes,
    super.isRememberSourceEnabled,
  });

  @override
  Future<bool> getDanDanmakuByEpisodeID(
    int episodeID, {
    int? animeId,
    CancelToken? cancelToken,
  }) {
    return _loadDanDanmakuByEpisodeID(
      episodeID,
      animeId: animeId,
      cancelToken: cancelToken,
    );
  }

  /// Jellyfin 媒体库弹幕记忆仓库（供手动面板与设置页共用）。
  JellyfinDanmakuMemoryStore get jellyfinMemoryStore =>
      _jellyfinMatcher.memoryStore;

  /// 为 Jellyfin 播放条目异步自动匹配并拉取弹幕（可取消，不影响番剧链路）。
  Future<JellyfinDanmakuMatchResult> fetchJellyfinDanmaku(
    JellyfinDanmakuTarget target, {
    CancelToken? cancelToken,
  }) {
    return _jellyfinMatcher.matchAndLoad(target, cancelToken: cancelToken);
  }
}

enum DanmakuLoadStatus {
  success,
  empty,
  failed,
  missingCredentials,
}

enum DanmakuResolvedOrigin {
  defaultSource,
  episodeOverride,
  seriesMemory,
  fallbackToDefault,
}

class DanmakuLoadResult {
  const DanmakuLoadResult({
    required this.danmakus,
    required this.bangumiID,
    required this.status,
    this.origin = DanmakuResolvedOrigin.defaultSource,
    this.fellBackFromMemory = false,
    this.rememberedSourceTitle,
  });

  factory DanmakuLoadResult.success({
    required List<DanmakuEntry> danmakus,
    required int bangumiID,
    DanmakuResolvedOrigin origin = DanmakuResolvedOrigin.defaultSource,
    bool fellBackFromMemory = false,
    String? rememberedSourceTitle,
  }) {
    return DanmakuLoadResult(
      danmakus: danmakus,
      bangumiID: bangumiID,
      status: danmakus.isEmpty
          ? DanmakuLoadStatus.empty
          : DanmakuLoadStatus.success,
      origin: origin,
      fellBackFromMemory: fellBackFromMemory,
      rememberedSourceTitle: rememberedSourceTitle,
    );
  }

  factory DanmakuLoadResult.empty({
    required int bangumiID,
    DanmakuResolvedOrigin origin = DanmakuResolvedOrigin.defaultSource,
    bool fellBackFromMemory = false,
    String? rememberedSourceTitle,
  }) {
    return DanmakuLoadResult(
      danmakus: const [],
      bangumiID: bangumiID,
      status: DanmakuLoadStatus.empty,
      origin: origin,
      fellBackFromMemory: fellBackFromMemory,
      rememberedSourceTitle: rememberedSourceTitle,
    );
  }

  factory DanmakuLoadResult.failed({
    required int bangumiID,
    DanmakuResolvedOrigin origin = DanmakuResolvedOrigin.defaultSource,
    bool fellBackFromMemory = false,
    String? rememberedSourceTitle,
  }) {
    return DanmakuLoadResult(
      danmakus: const [],
      bangumiID: bangumiID,
      status: DanmakuLoadStatus.failed,
      origin: origin,
      fellBackFromMemory: fellBackFromMemory,
      rememberedSourceTitle: rememberedSourceTitle,
    );
  }

  factory DanmakuLoadResult.missingCredentials({
    required int bangumiID,
    DanmakuResolvedOrigin origin = DanmakuResolvedOrigin.defaultSource,
    bool fellBackFromMemory = false,
    String? rememberedSourceTitle,
  }) {
    return DanmakuLoadResult(
      danmakus: const [],
      bangumiID: bangumiID,
      status: DanmakuLoadStatus.missingCredentials,
      origin: origin,
      fellBackFromMemory: fellBackFromMemory,
      rememberedSourceTitle: rememberedSourceTitle,
    );
  }

  final List<DanmakuEntry> danmakus;
  final int bangumiID;
  final DanmakuLoadStatus status;
  final DanmakuResolvedOrigin origin;
  final bool fellBackFromMemory;
  final String? rememberedSourceTitle;

  bool get hasDanmakus => status == DanmakuLoadStatus.success;

  bool get isFailed => status == DanmakuLoadStatus.failed;

  bool get isMissingCredentials =>
      status == DanmakuLoadStatus.missingCredentials;
}

class DanmakuTimeline {
  static int? resolveSourceSecond(
    Duration playbackPosition,
    double timelineOffsetSeconds,
  ) {
    final sourceMilliseconds = playbackPosition.inMilliseconds -
        (timelineOffsetSeconds * 1000).round();
    if (sourceMilliseconds < 0) {
      return null;
    }
    return Duration(milliseconds: sourceMilliseconds).inSeconds;
  }

  static int staggerDelayMilliseconds({
    required int index,
    required int total,
  }) {
    if (total <= 0) {
      return 0;
    }
    return index * 1000 ~/ total;
  }
}

bool _defaultRememberSourceEnabled() =>
    GStorage.tryGetSetting(SettingsKeys.danmakuRememberSource);

abstract class _PlayerDanmakuController with Store {
  _PlayerDanmakuController({
    required this.isLocalPlayback,
    this.downloadController,
    IDanmakuSourceMemoryRepository? memoryRepository,
    JellyfinDanmakuMatcher? jellyfinMatcher,
    Future<int> Function(int bgmBangumiId)? resolveDefaultBangumiId,
    Future<List<DanmakuEntry>> Function(int animeId, int episode)?
        fetchByAnimeAndEpisode,
    Future<List<DanmakuEntry>> Function(int episodeId)? fetchByEpisodeId,
    Future<DanmakuEpisodeResponse> Function(int animeId)? fetchAnimeEpisodes,
    bool Function()? isRememberSourceEnabled,
  })  : _memoryRepository = memoryRepository ?? DanmakuSourceMemoryRepository(),
        _jellyfinMatcher = jellyfinMatcher ?? JellyfinDanmakuMatcher(),
        _resolveDefaultBangumiId = resolveDefaultBangumiId ??
            DanmakuApi.getDanDanBangumiIDByBgmBangumiID,
        _fetchByAnimeAndEpisode =
            fetchByAnimeAndEpisode ?? DanmakuApi.getDanDanmaku,
        _fetchByEpisodeId =
            fetchByEpisodeId ?? DanmakuApi.getDanDanmakuByEpisodeID,
        _usesDefaultFetchByEpisodeId = fetchByEpisodeId == null,
        _fetchAnimeEpisodes = fetchAnimeEpisodes ??
            DanmakuApi.getDanDanEpisodesByDanDanBangumiID,
        _isRememberSourceEnabled =
            isRememberSourceEnabled ?? _defaultRememberSourceEnabled;

  final bool Function() isLocalPlayback;
  final DownloadController? downloadController;
  final IDanmakuSourceMemoryRepository _memoryRepository;
  final JellyfinDanmakuMatcher _jellyfinMatcher;
  final Future<int> Function(int bgmBangumiId) _resolveDefaultBangumiId;
  final Future<List<DanmakuEntry>> Function(int animeId, int episode)
      _fetchByAnimeAndEpisode;
  final Future<List<DanmakuEntry>> Function(int episodeId) _fetchByEpisodeId;
  final bool _usesDefaultFetchByEpisodeId;
  final Future<DanmakuEpisodeResponse> Function(int animeId)
      _fetchAnimeEpisodes;
  final bool Function() _isRememberSourceEnabled;

  canvas.DanmakuController? _canvasController;

  bool get hasCanvasController => _canvasController != null;

  canvas.DanmakuController get canvasController => _canvasController!;

  set canvasController(canvas.DanmakuController value) {
    _canvasController = value;
  }

  /// 在弹幕画布卸载前解除绑定，避免后续倍速/设置更新触碰已 dispose 的画布控制器。
  void detachCanvasController([canvas.DanmakuController? controller]) {
    if (controller == null || identical(_canvasController, controller)) {
      _canvasController = null;
    }
  }

  IDanmakuSourceMemoryRepository get sourceMemory => _memoryRepository;

  final Map<int, List<DanmakuEntry>> danDanmakus = {};
  @observable
  bool danmakuOn = false;
  @observable
  bool danmakuLoading = false;

  int bangumiID = 0;
  int _scheduledDanmakuGeneration = 0;
  int _danmakuLoadEpoch = 0;

  int get scheduledDanmakuGeneration => _scheduledDanmakuGeneration;

  double get timelineOffsetSeconds {
    final offset = GStorage.tryGetSetting(SettingsKeys.danmakuTimeOffset);
    return offset;
  }

  int? resolveDanmakuSecond(Duration playbackPosition) {
    return DanmakuTimeline.resolveSourceSecond(
      playbackPosition,
      timelineOffsetSeconds,
    );
  }

  List<DanmakuEntry> danmakusForPlaybackPosition(Duration playbackPosition) {
    final danmakuSecond = resolveDanmakuSecond(playbackPosition);
    if (danmakuSecond == null) {
      return const [];
    }
    return danDanmakus[danmakuSecond] ?? const [];
  }

  @action
  void setDanmakuEnabled(bool value) {
    danmakuOn = value;
  }

  void clearAndInvalidateScheduledDanmakus() {
    _scheduledDanmakuGeneration++;
    _canvasController?.clear();
  }

  // Apply fetched data only after VideoPageController validates the session.
  Future<DanmakuLoadResult> fetchDanmaku(
    int bangumiId,
    String pluginName,
    int episode,
  ) async {
    if (isLocalPlayback()) {
      return await _fetchCachedDanmaku(
        bangumiId,
        pluginName,
        episode,
      );
    }
    return await _fetchDanmakuBySource(
      bangumiId,
      episode,
    );
  }

  @action
  void beginDanmakuLoad() {
    _danmakuLoadEpoch++;
    danDanmakus.clear();
    danmakuLoading = true;
  }

  @action
  void applyDanmakuLoad(
    DanmakuLoadResult result, {
    required bool enableDanmaku,
  }) {
    bangumiID = result.bangumiID;
    addDanmakus(result.danmakus);
    danmakuOn = enableDanmaku;
    danmakuLoading = false;
  }

  @action
  void applyUnavailableDanmakuLoad(DanmakuLoadResult result) {
    bangumiID = result.bangumiID;
    danDanmakus.clear();
    danmakuOn = false;
    danmakuLoading = false;
  }

  @action
  void finishDanmakuLoad({bool disableDanmaku = false}) {
    if (disableDanmaku) {
      danDanmakus.clear();
      danmakuOn = false;
    }
    danmakuLoading = false;
  }

  Future<DanmakuLoadResult> _fetchCachedDanmaku(
      int bangumiId, String pluginName, int episode) async {
    KazumiLogger().i(
        'PlayerController: attempting to load cached danmaku for episode $episode');
    final nextBangumiID = bangumiID;
    try {
      final cachedDanmakus = await downloadController?.getCachedDanmakus(
        bangumiId,
        pluginName,
        episode,
      );

      if (cachedDanmakus != null && cachedDanmakus.isNotEmpty) {
        KazumiLogger().i(
            'PlayerController: loaded ${cachedDanmakus.length} cached danmakus');
        return DanmakuLoadResult.success(
          danmakus: cachedDanmakus,
          bangumiID: nextBangumiID,
        );
      }

      KazumiLogger()
          .i('PlayerController: no cached danmaku, attempting online fetch');
      final result = await _fetchDanmakuBySource(bangumiId, episode);
      final dl = downloadController;
      if (result.hasDanmakus && result.bangumiID > 0 && dl != null) {
        KazumiLogger().i(
            'PlayerController: fetched ${result.danmakus.length} danmakus online');
        _saveDanmakuToCache(
          dl,
          bangumiId,
          pluginName,
          episode,
          result.danmakus,
          result.bangumiID,
        );
      }
      return result;
    } on DandanCredentialsMissingException catch (e) {
      KazumiLogger().w(
        'PlayerController: DanDanPlay credentials missing while fetching uncached danmaku',
        error: e,
      );
      return DanmakuLoadResult.missingCredentials(bangumiID: nextBangumiID);
    } catch (e) {
      KazumiLogger()
          .w('PlayerController: failed to load cached danmaku', error: e);
      return DanmakuLoadResult.failed(bangumiID: nextBangumiID);
    }
  }

  void _saveDanmakuToCache(
      DownloadController downloadController,
      int bangumiId,
      String pluginName,
      int episode,
      List<DanmakuEntry> danmakus,
      int danDanID) {
    try {
      downloadController.updateCachedDanmakus(
        bangumiId,
        pluginName,
        episode,
        danmakus,
        danDanID,
      );
      KazumiLogger()
          .i('PlayerController: saved ${danmakus.length} danmakus to cache');
    } catch (e) {
      KazumiLogger()
          .w('PlayerController: failed to save danmaku to cache', error: e);
    }
  }

  Future<DanmakuLoadResult> _fetchDanmakuBySource(
    int bgmBangumiID,
    int episode,
  ) async {
    KazumiLogger().i(
      'PlayerController: attempting to get danmaku [BgmBangumiID] $bgmBangumiID ep=$episode',
    );
    var fellBackFromMemory = false;
    String? rememberedTitle;

    if (_isRememberSourceEnabled() && bgmBangumiID > 0) {
      final memory = _memoryRepository.readForBangumi(bgmBangumiID);
      if (memory != null) {
        // Priority 1: explicit per-episode override for this played episode.
        final episodeOverride = memory.overrideForEpisode(episode);
        if (episodeOverride != null && episodeOverride.episodeId > 0) {
          try {
            final overrideDanmakus =
                await _fetchByEpisodeId(episodeOverride.episodeId);
            if (overrideDanmakus.isNotEmpty) {
              return DanmakuLoadResult.success(
                danmakus: overrideDanmakus,
                bangumiID: episodeOverride.animeId,
                origin: DanmakuResolvedOrigin.episodeOverride,
                rememberedSourceTitle: episodeOverride.animeTitle,
              );
            }
            KazumiLogger().w(
              'PlayerController: episode override returned empty danmaku '
              '[episodeId=${episodeOverride.episodeId}], falling through to series memory',
            );
          } on DandanCredentialsMissingException catch (e) {
            KazumiLogger().w(
              'PlayerController: DanDanPlay credentials missing during episode override fetch '
              '[episodeId=${episodeOverride.episodeId}]',
              error: e,
            );
            return DanmakuLoadResult.missingCredentials(
              bangumiID: bangumiID,
              origin: DanmakuResolvedOrigin.episodeOverride,
              rememberedSourceTitle: episodeOverride.animeTitle,
            );
          } catch (e) {
            KazumiLogger().w(
              'PlayerController: episode override fetch failed '
              '[episodeId=${episodeOverride.episodeId}], falling through to series memory',
              error: e,
            );
          }
        }

        // Priority 2: series-level remembered source with episode offset.
        final targetEp = memory.resolveSourceEpisode(episode);
        if (memory.animeId > 0 && targetEp > 0) {
          var seriesDanmakus = const <DanmakuEntry>[];
          try {
            seriesDanmakus =
                await _fetchByAnimeAndEpisode(memory.animeId, targetEp);
          } on DandanCredentialsMissingException catch (e) {
            KazumiLogger().w(
              'PlayerController: DanDanPlay credentials missing during remembered source fetch '
              '[animeId=${memory.animeId}, targetEp=$targetEp]',
              error: e,
            );
            return DanmakuLoadResult.missingCredentials(
              bangumiID: bangumiID,
              origin: DanmakuResolvedOrigin.seriesMemory,
              rememberedSourceTitle: memory.animeTitle,
            );
          } catch (e) {
            KazumiLogger().w(
              'PlayerController: remembered source fetch failed '
              '[animeId=${memory.animeId}, targetEp=$targetEp]',
              error: e,
            );
          }
          if (seriesDanmakus.isNotEmpty) {
            return DanmakuLoadResult.success(
              danmakus: seriesDanmakus,
              bangumiID: memory.animeId,
              origin: DanmakuResolvedOrigin.seriesMemory,
              rememberedSourceTitle: memory.animeTitle,
            );
          }

          // Fallback to exact episode ID from DanDanPlay episode list for
          // non-standard episode numbering / IDs.
          try {
            final response = await _fetchAnimeEpisodes(memory.animeId);
            if (targetEp >= 1 && targetEp <= response.episodes.length) {
              final exactEpisodeId = response.episodes[targetEp - 1].episodeId;
              final standardEpisodeId = int.tryParse(
                '${memory.animeId}${targetEp.toString().padLeft(4, '0')}',
              );
              if (exactEpisodeId > 0 && exactEpisodeId != standardEpisodeId) {
                final exactDanmakus = await _fetchByEpisodeId(exactEpisodeId);
                if (exactDanmakus.isNotEmpty) {
                  return DanmakuLoadResult.success(
                    danmakus: exactDanmakus,
                    bangumiID: memory.animeId,
                    origin: DanmakuResolvedOrigin.seriesMemory,
                    rememberedSourceTitle: memory.animeTitle,
                  );
                }
              }
            }
          } on DandanCredentialsMissingException catch (e) {
            KazumiLogger().w(
              'PlayerController: DanDanPlay credentials missing during remembered source episode lookup '
              '[animeId=${memory.animeId}, targetEp=$targetEp]',
              error: e,
            );
            return DanmakuLoadResult.missingCredentials(
              bangumiID: bangumiID,
              origin: DanmakuResolvedOrigin.seriesMemory,
              rememberedSourceTitle: memory.animeTitle,
            );
          } catch (e) {
            KazumiLogger().w(
              'PlayerController: remembered source episode lookup failed '
              '[animeId=${memory.animeId}, targetEp=$targetEp]',
              error: e,
            );
          }
        }

        fellBackFromMemory = true;
        rememberedTitle = memory.animeTitle;
        KazumiLogger().w(
          'PlayerController: remembered danmaku source unavailable for '
          '[BgmBangumiID=$bgmBangumiID, ep=$episode, targetEp=$targetEp], '
          'falling back to default source',
        );
      }
    }

    // Priority 3: default source resolved from Bangumi subject ID.
    final resolvedOrigin = fellBackFromMemory
        ? DanmakuResolvedOrigin.fallbackToDefault
        : DanmakuResolvedOrigin.defaultSource;
    if (bgmBangumiID <= 0) {
      return DanmakuLoadResult.empty(
        bangumiID: 0,
        origin: resolvedOrigin,
        fellBackFromMemory: fellBackFromMemory,
        rememberedSourceTitle: rememberedTitle,
      );
    }

    var nextBangumiID = bangumiID;
    try {
      nextBangumiID = await _resolveDefaultBangumiId(bgmBangumiID);
      if (nextBangumiID == 0) {
        return DanmakuLoadResult.empty(
          bangumiID: nextBangumiID,
          origin: resolvedOrigin,
          fellBackFromMemory: fellBackFromMemory,
          rememberedSourceTitle: rememberedTitle,
        );
      }
      final res = await _fetchByAnimeAndEpisode(nextBangumiID, episode);
      return DanmakuLoadResult.success(
        danmakus: res,
        bangumiID: nextBangumiID,
        origin: resolvedOrigin,
        fellBackFromMemory: fellBackFromMemory,
        rememberedSourceTitle: rememberedTitle,
      );
    } on DandanCredentialsMissingException catch (e) {
      KazumiLogger().w(
        'PlayerController: DanDanPlay credentials missing [BgmBangumiID] $bgmBangumiID',
        error: e,
      );
      return DanmakuLoadResult.missingCredentials(
        bangumiID: nextBangumiID,
        origin: resolvedOrigin,
        fellBackFromMemory: fellBackFromMemory,
        rememberedSourceTitle: rememberedTitle,
      );
    } catch (e) {
      KazumiLogger().w(
        'PlayerController: failed to get danmaku [BgmBangumiID] $bgmBangumiID',
        error: e,
      );
    }
    return DanmakuLoadResult.failed(
      bangumiID: nextBangumiID,
      origin: resolvedOrigin,
      fellBackFromMemory: fellBackFromMemory,
      rememberedSourceTitle: rememberedTitle,
    );
  }

  @action
  Future<bool> getDanDanmakuByEpisodeID(int episodeID) {
    return _loadDanDanmakuByEpisodeID(episodeID);
  }

  Future<bool> _loadDanDanmakuByEpisodeID(
    int episodeID, {
    int? animeId,
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled ?? false) {
      return false;
    }
    final epoch = ++_danmakuLoadEpoch;
    KazumiLogger().i('PlayerController: attempting to get danmaku $episodeID');
    runInAction(() => danmakuLoading = true);
    try {
      clearAndInvalidateScheduledDanmakus();
      danDanmakus.clear();
      final res = _usesDefaultFetchByEpisodeId
          ? await DanmakuApi.getDanDanmakuByEpisodeID(
              episodeID,
              cancelToken: cancelToken,
            )
          : await _fetchByEpisodeId(episodeID);
      if ((cancelToken?.isCancelled ?? false) || epoch != _danmakuLoadEpoch) {
        return false;
      }
      if (animeId != null && animeId > 0) {
        bangumiID = animeId;
      }
      addDanmakus(res);
      return res.isNotEmpty;
    } catch (e) {
      if ((cancelToken?.isCancelled ?? false) || epoch != _danmakuLoadEpoch) {
        return false;
      }
      KazumiLogger().w('PlayerController: failed to get danmaku', error: e);
      rethrow;
    } finally {
      if (epoch == _danmakuLoadEpoch) {
        runInAction(() => danmakuLoading = false);
      }
    }
  }

  void addDanmakus(List<DanmakuEntry> danmakus) {
    final bool danmakuDeduplicationEnable =
        GStorage.tryGetSetting(SettingsKeys.danmakuDeduplication);

    final List<DanmakuEntry> listToAdd = danmakuDeduplicationEnable
        ? mergeDuplicateDanmakus(danmakus, timeWindowSeconds: 5)
        : danmakus;

    for (final element in listToAdd) {
      final danmakuSecond = element.time.toInt();
      (danDanmakus[danmakuSecond] ??= <DanmakuEntry>[]).add(element);
    }
  }

  void updateDanmakuSpeed(double playerSpeed) {
    final baseDuration = GStorage.tryGetSetting(SettingsKeys.danmakuDuration);
    final followSpeed = GStorage.tryGetSetting(SettingsKeys.danmakuFollowSpeed);

    final duration = followSpeed ? (baseDuration / playerSpeed) : baseDuration;
    _canvasController?.updateOption(
      _canvasController!.option.copyWith(duration: duration),
    );
  }
}
