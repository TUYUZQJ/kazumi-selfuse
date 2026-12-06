import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:kazumi/modules/danmaku/danmaku_episode_response.dart';
import 'package:kazumi/modules/danmaku/danmaku_module.dart';
import 'package:kazumi/modules/danmaku/danmaku_search_response.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/request/apis/danmaku_api.dart';
import 'package:kazumi/request/clients/danmaku_client.dart';
import 'package:kazumi/request/core/network_exception.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/async_serial_queue.dart';

/// Jellyfin 播放条目的弹幕匹配目标元数据。
@immutable
class JellyfinDanmakuTarget {
  const JellyfinDanmakuTarget({
    required this.seriesId,
    required this.itemId,
    required this.seriesTitle,
    required this.episodeTitle,
    required this.seasonNumber,
    required this.episodeNumber,
    this.isMovie = false,
    this.durationSeconds = 0,
    this.productionYear,
  });

  /// 剧集系列 ID（电影或无系列 ID 时回退为条目自身 `itemId`）。
  final String seriesId;

  /// 当前播放的 Jellyfin 条目 ID。
  final String itemId;

  /// 剧名（电影为片名）。
  final String seriesTitle;

  /// 当前分集标题（电影为片名）。
  final String episodeTitle;

  /// 季号（电影固定为 0；特别篇为 0；正片默认 1 起）。
  final int seasonNumber;

  /// 1-based 集号（电影固定为 1）。
  final int episodeNumber;

  /// 是否为电影条目。
  final bool isMovie;

  /// 视频时长（秒），未知时为 0。
  final int durationSeconds;

  /// 制作年份（来自 Jellyfin 元数据或标题末尾年份）。
  final int? productionYear;

  /// 有效年份：优先使用元数据年份，缺失时从原始剧名/片名末尾提取（如 `(2024)`）。
  int? get effectiveYear =>
      productionYear ??
      extractTrailingYear(
        seriesTitle.trim().isNotEmpty ? seriesTitle : episodeTitle,
      );

  /// 单集持久化映射键：`jellyfin:seriesId:season:episode`。
  String get episodeMemoryKey => 'jellyfin:$seriesId:$seasonNumber:$episodeNumber';

  /// 同系列同季映射键：`jellyfin:seriesId:season`（同季切集自动沿用）。
  String get seriesMemoryKey => 'jellyfin:$seriesId:$seasonNumber';

  /// 清洗后的检索关键词（去除末尾年份括号及常见封装标签）。
  String get cleanSearchKeyword => cleanJellyfinTitleForSearch(
        seriesTitle.trim().isNotEmpty ? seriesTitle : episodeTitle,
      );

  /// 从 [JellyfinPlayableItem] 构造弹幕匹配目标。
  factory JellyfinDanmakuTarget.fromPlayableItem(
    JellyfinPlayableItem item, {
    String fallbackSeriesTitle = '',
    String? fallbackSeriesId,
    int fallbackEpisodeIndex = 1,
  }) {
    final effectiveSeriesId = item.isMovie
        ? item.itemId.trim()
        : _firstNonEmpty(<String?>[
            item.seriesId,
            fallbackSeriesId,
            item.itemId,
          ]);
    final effectiveSeriesTitle = item.isMovie
        ? _firstNonEmpty(<String?>[item.title, fallbackSeriesTitle])
        : _firstNonEmpty(<String?>[
            item.seriesName,
            fallbackSeriesTitle,
            item.title,
          ]);
    final effectiveSeason = item.isMovie
        ? 0
        : (item.seasonNumber != null && item.seasonNumber! >= 0
            ? item.seasonNumber!
            : 1);
    final int effectiveEpisode;
    if (item.isMovie) {
      effectiveEpisode = 1;
    } else if (item.episodeNumber != null && item.episodeNumber! > 0) {
      effectiveEpisode = item.episodeNumber!;
    } else {
      final parsed = extractJellyfinEpisodeNumber(item.title);
      effectiveEpisode = parsed > 0
          ? parsed
          : (fallbackEpisodeIndex > 0 ? fallbackEpisodeIndex : 1);
    }

    return JellyfinDanmakuTarget(
      seriesId: effectiveSeriesId,
      itemId: item.itemId.trim(),
      seriesTitle: effectiveSeriesTitle,
      episodeTitle: item.title.trim(),
      seasonNumber: effectiveSeason,
      episodeNumber: effectiveEpisode,
      isMovie: item.isMovie,
      durationSeconds: item.duration.inSeconds,
      productionYear: item.productionYear ??
          extractTrailingYear(effectiveSeriesTitle) ??
          extractTrailingYear(item.title),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is JellyfinDanmakuTarget &&
        other.seriesId == seriesId &&
        other.itemId == itemId &&
        other.seriesTitle == seriesTitle &&
        other.episodeTitle == episodeTitle &&
        other.seasonNumber == seasonNumber &&
        other.episodeNumber == episodeNumber &&
        other.isMovie == isMovie &&
        other.durationSeconds == durationSeconds &&
        other.productionYear == productionYear;
  }

  @override
  int get hashCode => Object.hash(
        seriesId,
        itemId,
        seriesTitle,
        episodeTitle,
        seasonNumber,
        episodeNumber,
        isMovie,
        durationSeconds,
        productionYear,
      );
}

/// 单条 Jellyfin 弹幕匹配记忆。
@immutable
class JellyfinDanmakuMemoryEntry {
  const JellyfinDanmakuMemoryEntry({
    required this.animeId,
    required this.animeTitle,
    required this.episodeId,
    required this.episodeTitle,
    required this.seriesTitle,
    required this.sourceEpisodeNumber,
    required this.playEpisodeNumber,
    required this.updatedAtMs,
  });

  final int animeId;
  final String animeTitle;
  final int episodeId;
  final String episodeTitle;
  final String seriesTitle;
  final int sourceEpisodeNumber;
  final int playEpisodeNumber;
  final int updatedAtMs;

  /// 根据锚点集号偏移计算目标播放集对应的弹幕源集号。
  int resolveSourceEpisode(int targetPlayEpisode) =>
      targetPlayEpisode + (sourceEpisodeNumber - playEpisodeNumber);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'animeId': animeId,
        'animeTitle': animeTitle,
        'episodeId': episodeId,
        'episodeTitle': episodeTitle,
        'seriesTitle': seriesTitle,
        'sourceEpisodeNumber': sourceEpisodeNumber,
        'playEpisodeNumber': playEpisodeNumber,
        'updatedAtMs': updatedAtMs,
      };

  static JellyfinDanmakuMemoryEntry? tryFromJson(dynamic raw) {
    if (raw is! Map) {
      return null;
    }
    final animeId = _readInt(raw['animeId']);
    if (animeId == null || animeId <= 0) {
      return null;
    }
    final episodeId = _readInt(raw['episodeId']) ?? 0;
    final sourceEp = _readInt(raw['sourceEpisodeNumber']) ?? 1;
    final playEp = _readInt(raw['playEpisodeNumber']) ?? 1;
    final updatedAtMs = _readInt(raw['updatedAtMs']) ?? 0;
    return JellyfinDanmakuMemoryEntry(
      animeId: animeId,
      animeTitle: _readTrimmedString(raw['animeTitle']),
      episodeId: episodeId < 0 ? 0 : episodeId,
      episodeTitle: _readTrimmedString(raw['episodeTitle']),
      seriesTitle: _readTrimmedString(raw['seriesTitle']),
      sourceEpisodeNumber: sourceEp > 0 ? sourceEp : 1,
      playEpisodeNumber: playEp > 0 ? playEp : 1,
      updatedAtMs: updatedAtMs < 0 ? 0 : updatedAtMs,
    );
  }
}

/// 记忆查询命中结果。
@immutable
class JellyfinDanmakuMemoryLookup {
  const JellyfinDanmakuMemoryLookup({
    required this.entry,
    required this.isExactEpisode,
    required this.matchedKey,
  });

  final JellyfinDanmakuMemoryEntry entry;
  final bool isExactEpisode;
  final String matchedKey;
}

/// Jellyfin 弹幕匹配记忆持久化仓库。
///
/// 使用 `SettingsKeys.jellyfinDanmakuMatchMemory` 存储 JSON，同时维护：
/// - `episodes`：按 `jellyfin:seriesId:season:episode` 精确记住单集映射；
/// - `series`：按 `jellyfin:seriesId:season` 记住同系列同季选择，切集自动沿用。
class JellyfinDanmakuMemoryStore {
  JellyfinDanmakuMemoryStore({
    String Function()? readRaw,
    Future<void> Function(String value)? writeRaw,
    bool Function()? isPrivateMode,
    int Function()? nowMillis,
    this.maxEpisodeEntries = 300,
    this.maxSeriesEntries = 200,
  })  : _readRaw = readRaw,
        _writeRaw = writeRaw,
        _isPrivateMode = isPrivateMode,
        _nowMillis = nowMillis ?? (() => DateTime.now().millisecondsSinceEpoch);

  static const int currentVersion = 1;

  final String Function()? _readRaw;
  final Future<void> Function(String value)? _writeRaw;
  final bool Function()? _isPrivateMode;
  final int Function() _nowMillis;
  final int maxEpisodeEntries;
  final int maxSeriesEntries;
  final AsyncSerialQueue _writes = AsyncSerialQueue();

  String _loadRaw() {
    final override = _readRaw;
    if (override != null) {
      return override();
    }
    return GStorage.tryGetSetting(SettingsKeys.jellyfinDanmakuMatchMemory);
  }

  Future<void> _saveRaw(String encoded) async {
    final override = _writeRaw;
    if (override != null) {
      await override(encoded);
      return;
    }
    if (!GStorage.isSettingReady) {
      return;
    }
    await GStorage.putSetting(SettingsKeys.jellyfinDanmakuMatchMemory, encoded);
  }

  bool get _privateModeEnabled {
    final override = _isPrivateMode;
    if (override != null) {
      return override();
    }
    return GStorage.tryGetSetting(SettingsKeys.privateMode);
  }

  ({
    Map<String, JellyfinDanmakuMemoryEntry> episodes,
    Map<String, JellyfinDanmakuMemoryEntry> series,
  }) _decodeState() {
    final raw = _loadRaw().trim();
    if (raw.isEmpty) {
      return (episodes: {}, series: {});
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return (episodes: {}, series: {});
      }
      final episodes = <String, JellyfinDanmakuMemoryEntry>{};
      final rawEpisodes = decoded['episodes'];
      if (rawEpisodes is Map) {
        for (final entry in rawEpisodes.entries) {
          final key = entry.key.toString().trim();
          if (key.isEmpty) continue;
          final parsed = JellyfinDanmakuMemoryEntry.tryFromJson(entry.value);
          if (parsed != null) {
            episodes[key] = parsed;
          }
        }
      }
      final series = <String, JellyfinDanmakuMemoryEntry>{};
      final rawSeries = decoded['series'];
      if (rawSeries is Map) {
        for (final entry in rawSeries.entries) {
          final key = entry.key.toString().trim();
          if (key.isEmpty) continue;
          final parsed = JellyfinDanmakuMemoryEntry.tryFromJson(entry.value);
          if (parsed != null) {
            series[key] = parsed;
          }
        }
      }
      return (episodes: episodes, series: series);
    } catch (e) {
      KazumiLogger().w(
        'JellyfinDanmakuMemoryStore: 记忆缓存 JSON 解析失败，按空缓存处理',
        error: e,
      );
      return (episodes: {}, series: {});
    }
  }

  String _encodeState(
    Map<String, JellyfinDanmakuMemoryEntry> episodes,
    Map<String, JellyfinDanmakuMemoryEntry> series,
  ) {
    return jsonEncode(<String, dynamic>{
      'version': currentVersion,
      'episodes': <String, dynamic>{
        for (final entry in episodes.entries) entry.key: entry.value.toJson(),
      },
      'series': <String, dynamic>{
        for (final entry in series.entries) entry.key: entry.value.toJson(),
      },
    });
  }

  /// 查询目标条目的已记忆弹幕映射：优先精确单集键，其次同系列同季键。
  JellyfinDanmakuMemoryLookup? lookup(JellyfinDanmakuTarget target) {
    if (target.seriesId.isEmpty) {
      return null;
    }
    final state = _decodeState();
    final exactKey = target.episodeMemoryKey;
    final exact = state.episodes[exactKey];
    if (exact != null && exact.episodeId > 0) {
      return JellyfinDanmakuMemoryLookup(
        entry: exact,
        isExactEpisode: true,
        matchedKey: exactKey,
      );
    }
    final seriesKey = target.seriesMemoryKey;
    final seriesHit = state.series[seriesKey];
    if (seriesHit != null && seriesHit.animeId > 0) {
      return JellyfinDanmakuMemoryLookup(
        entry: seriesHit,
        isExactEpisode: false,
        matchedKey: seriesKey,
      );
    }
    return null;
  }

  /// 仅按精确键读取（供测试与调试校验 `jellyfin:seriesId:season:episode` 落盘）。
  JellyfinDanmakuMemoryEntry? readExactEpisodeKey(String key) {
    final trimmed = key.trim();
    if (trimmed.isEmpty) return null;
    return _decodeState().episodes[trimmed];
  }

  /// 已记忆的 Jellyfin 弹幕映射条数（按系列/独立条目去重统计）。
  int count() {
    final state = _decodeState();
    final uniqueKeys = <String>{...state.series.keys};
    for (final epKey in state.episodes.keys) {
      final lastColon = epKey.lastIndexOf(':');
      final seriesPrefix = lastColon > 0 ? epKey.substring(0, lastColon) : epKey;
      uniqueKeys.add(seriesPrefix);
    }
    return uniqueKeys.length;
  }

  /// 持久化用户的手动选择（同时写入单集键 `jellyfin:seriesId:season:episode` 与同季系列键）。
  Future<void> rememberSelection({
    required JellyfinDanmakuTarget target,
    required int animeId,
    required String animeTitle,
    required int episodeId,
    required String episodeTitle,
    required int sourceEpisodeNumber,
  }) {
    return _writes.run(() async {
      if (_privateModeEnabled) {
        return;
      }
      if (target.seriesId.isEmpty || animeId <= 0 || episodeId <= 0) {
        return;
      }
      final state = _decodeState();
      final now = _nowMillis();
      final entry = JellyfinDanmakuMemoryEntry(
        animeId: animeId,
        animeTitle: animeTitle.trim(),
        episodeId: episodeId,
        episodeTitle: episodeTitle.trim(),
        seriesTitle: target.seriesTitle.trim(),
        sourceEpisodeNumber: sourceEpisodeNumber > 0 ? sourceEpisodeNumber : 1,
        playEpisodeNumber: target.episodeNumber > 0 ? target.episodeNumber : 1,
        updatedAtMs: now,
      );
      state.episodes[target.episodeMemoryKey] = entry;
      // Season 0 (Specials) 下常混放不同 OVA/剧场版/短片，仅记住精确单集，避免跨集误沿用。
      if (target.isMovie || target.seasonNumber > 0) {
        state.series[target.seriesMemoryKey] = entry;
      }
      _pruneMap(state.episodes, maxEpisodeEntries);
      _pruneMap(state.series, maxSeriesEntries);
      await _saveRaw(_encodeState(state.episodes, state.series));
    });
  }

  /// 清除当前 Jellyfin 系列/季度的全部弹幕匹配记忆。
  Future<void> clearForTarget(JellyfinDanmakuTarget target) {
    return _writes.run(() async {
      if (target.seriesId.isEmpty) {
        return;
      }
      final state = _decodeState();
      final seriesKey = target.seriesMemoryKey;
      final episodePrefix = '$seriesKey:';
      var changed = state.series.remove(seriesKey) != null;
      final removedExact = state.episodes.remove(target.episodeMemoryKey) != null;
      changed = changed || removedExact;
      final keysToRemove = state.episodes.keys
          .where((k) => k.startsWith(episodePrefix))
          .toList(growable: false);
      for (final key in keysToRemove) {
        state.episodes.remove(key);
        changed = true;
      }
      if (changed) {
        await _saveRaw(_encodeState(state.episodes, state.series));
      }
    });
  }

  /// 清除全部 Jellyfin 弹幕匹配记忆。
  Future<void> clearAll() {
    return _writes.run(() async {
      await _saveRaw('');
    });
  }

  void _pruneMap(
    Map<String, JellyfinDanmakuMemoryEntry> map,
    int limit,
  ) {
    if (limit <= 0 || map.length <= limit) {
      return;
    }
    final sorted = map.entries.toList()
      ..sort((a, b) {
        final byTime = a.value.updatedAtMs.compareTo(b.value.updatedAtMs);
        if (byTime != 0) return byTime;
        return a.key.compareTo(b.key);
      });
    final removeCount = map.length - limit;
    for (var i = 0; i < removeCount && i < sorted.length; i++) {
      map.remove(sorted[i].key);
    }
  }
}

/// Jellyfin 弹幕自动匹配结果状态。
enum JellyfinDanmakuMatchStatus {
  /// 匹配并成功加载非空弹幕。
  matched,

  /// 命中多个候选或置信度不足，需用户手动指定。
  needsManual,

  /// 未找到任何匹配番剧或对应分集。
  notFound,

  /// 命中唯一番剧与分集，但该集暂无弹幕。
  empty,

  /// 网络异常或服务端错误（不影响视频正常播放）。
  failed,

  /// 官方弹弹play 凭据缺失。
  missingCredentials,

  /// 请求在切集/退出/手动切换时被主动取消。
  cancelled,
}

/// Jellyfin 弹幕匹配与拉取结果。
@immutable
class JellyfinDanmakuMatchResult {
  const JellyfinDanmakuMatchResult({
    required this.status,
    this.danmakus = const <DanmakuEntry>[],
    this.animeId = 0,
    this.animeTitle = '',
    this.episodeId = 0,
    this.candidates = const <DanmakuSearchAnime>[],
    this.fromMemory = false,
  });

  factory JellyfinDanmakuMatchResult.matched({
    required List<DanmakuEntry> danmakus,
    required int animeId,
    required int episodeId,
    String animeTitle = '',
    bool fromMemory = false,
  }) {
    return JellyfinDanmakuMatchResult(
      status: danmakus.isEmpty
          ? JellyfinDanmakuMatchStatus.empty
          : JellyfinDanmakuMatchStatus.matched,
      danmakus: danmakus,
      animeId: animeId,
      animeTitle: animeTitle,
      episodeId: episodeId,
      fromMemory: fromMemory,
    );
  }

  factory JellyfinDanmakuMatchResult.needsManual({
    List<DanmakuSearchAnime> candidates = const <DanmakuSearchAnime>[],
  }) {
    return JellyfinDanmakuMatchResult(
      status: JellyfinDanmakuMatchStatus.needsManual,
      candidates: candidates,
    );
  }

  const factory JellyfinDanmakuMatchResult.notFound() = _NotFoundMatchResult;
  const factory JellyfinDanmakuMatchResult.failed() = _FailedMatchResult;
  const factory JellyfinDanmakuMatchResult.missingCredentials() =
      _MissingCredentialsMatchResult;
  const factory JellyfinDanmakuMatchResult.cancelled() = _CancelledMatchResult;

  final JellyfinDanmakuMatchStatus status;
  final List<DanmakuEntry> danmakus;
  final int animeId;
  final String animeTitle;
  final int episodeId;
  final List<DanmakuSearchAnime> candidates;
  final bool fromMemory;

  bool get hasDanmakus => status == JellyfinDanmakuMatchStatus.matched;
  bool get isCancelled => status == JellyfinDanmakuMatchStatus.cancelled;
  bool get isNeedsManual => status == JellyfinDanmakuMatchStatus.needsManual;
  bool get isNotFound => status == JellyfinDanmakuMatchStatus.notFound;
  bool get isFailed => status == JellyfinDanmakuMatchStatus.failed;
  bool get isMissingCredentials =>
      status == JellyfinDanmakuMatchStatus.missingCredentials;
}

class _NotFoundMatchResult extends JellyfinDanmakuMatchResult {
  const _NotFoundMatchResult()
      : super(status: JellyfinDanmakuMatchStatus.notFound);
}

class _FailedMatchResult extends JellyfinDanmakuMatchResult {
  const _FailedMatchResult() : super(status: JellyfinDanmakuMatchStatus.failed);
}

class _MissingCredentialsMatchResult extends JellyfinDanmakuMatchResult {
  const _MissingCredentialsMatchResult()
      : super(status: JellyfinDanmakuMatchStatus.missingCredentials);
}

class _CancelledMatchResult extends JellyfinDanmakuMatchResult {
  const _CancelledMatchResult()
      : super(status: JellyfinDanmakuMatchStatus.cancelled);
}

typedef JellyfinSearchAnimesFn = Future<DanmakuSearchResponse> Function(
  String title, {
  CancelToken? cancelToken,
});

typedef JellyfinFetchAnimeEpisodesFn = Future<DanmakuEpisodeResponse> Function(
  int animeId, {
  CancelToken? cancelToken,
});

typedef JellyfinFetchByEpisodeIdFn = Future<List<DanmakuEntry>> Function(
  int episodeId, {
  CancelToken? cancelToken,
});

typedef JellyfinFetchByAnimeAndEpisodeFn = Future<List<DanmakuEntry>> Function(
  int animeId,
  int episode, {
  CancelToken? cancelToken,
});

/// Jellyfin → DanDanPlay 弹幕自动匹配与加载引擎。
///
/// 匹配顺序（自动优先、手动兜底、选择可记忆）：
/// 1. 优先查记忆缓存（先精确单集 `jellyfin:seriesId:season:episode`，再同系列同季 `jellyfin:seriesId:season`）；
/// 2. 无记忆时用清洗后的剧名调用 `/api/v2/search/episodes` 获取候选并按标题+季号+类型打分；
/// 3. 命中唯一高置信度候选 → 解析目标分集 `episodeId` 并拉取弹幕；
/// 4. 命中多个歧义候选 → 返回 [JellyfinDanmakuMatchStatus.needsManual]，不瞎猜；
/// 5. 无命中 / 断网 / 凭据缺失 → 优雅降级返回对应状态，绝不阻塞视频播放。
class JellyfinDanmakuMatcher {
  JellyfinDanmakuMatcher({
    JellyfinDanmakuMemoryStore? memoryStore,
    JellyfinSearchAnimesFn? searchAnimes,
    JellyfinFetchAnimeEpisodesFn? fetchAnimeEpisodes,
    JellyfinFetchByEpisodeIdFn? fetchByEpisodeId,
    JellyfinFetchByAnimeAndEpisodeFn? fetchByAnimeAndEpisode,
  })  : memoryStore = memoryStore ?? JellyfinDanmakuMemoryStore(),
        _searchAnimes = searchAnimes ?? DanmakuApi.searchAnimes,
        _fetchAnimeEpisodes = fetchAnimeEpisodes ??
            DanmakuApi.getDanDanEpisodesByDanDanBangumiID,
        _fetchByEpisodeId =
            fetchByEpisodeId ?? DanmakuApi.getDanDanmakuByEpisodeID,
        _fetchByAnimeAndEpisode =
            fetchByAnimeAndEpisode ?? DanmakuApi.getDanDanmaku;

  /// 使用指定 [DanmakuClient] 构造匹配器，便于用 fake HTTP 端到端验证完整请求链。
  factory JellyfinDanmakuMatcher.withClient({
    required DanmakuClient client,
    ServiceHostRegistry? registry,
    JellyfinDanmakuMemoryStore? memoryStore,
  }) {
    return JellyfinDanmakuMatcher(
      memoryStore: memoryStore,
      searchAnimes: (title, {CancelToken? cancelToken}) =>
          DanmakuApi.searchAnimes(
        title,
        cancelToken: cancelToken,
        client: client,
        registry: registry,
      ),
      fetchAnimeEpisodes: (animeId, {CancelToken? cancelToken}) =>
          DanmakuApi.getDanDanEpisodesByDanDanBangumiID(
        animeId,
        cancelToken: cancelToken,
        client: client,
        registry: registry,
      ),
      fetchByEpisodeId: (episodeId, {CancelToken? cancelToken}) =>
          DanmakuApi.getDanDanmakuByEpisodeID(
        episodeId,
        cancelToken: cancelToken,
        client: client,
        registry: registry,
      ),
      fetchByAnimeAndEpisode: (animeId, episode, {CancelToken? cancelToken}) =>
          DanmakuApi.getDanDanmaku(
        animeId,
        episode,
        cancelToken: cancelToken,
        client: client,
        registry: registry,
      ),
    );
  }

  final JellyfinDanmakuMemoryStore memoryStore;
  final JellyfinSearchAnimesFn _searchAnimes;
  final JellyfinFetchAnimeEpisodesFn _fetchAnimeEpisodes;
  final JellyfinFetchByEpisodeIdFn _fetchByEpisodeId;
  final JellyfinFetchByAnimeAndEpisodeFn _fetchByAnimeAndEpisode;

  /// 异步且可取消地为 Jellyfin 条目匹配并拉取弹幕。
  Future<JellyfinDanmakuMatchResult> matchAndLoad(
    JellyfinDanmakuTarget target, {
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled ?? false) {
      return const JellyfinDanmakuMatchResult.cancelled();
    }

    try {
      // 步骤 1：优先使用已记忆的匹配映射。
      final remembered = memoryStore.lookup(target);
      if (remembered != null) {
        final memoryResult = await _loadFromMemory(
          target,
          remembered,
          cancelToken: cancelToken,
        );
        if (memoryResult != null) {
          return memoryResult;
        }
        if (cancelToken?.isCancelled ?? false) {
          return const JellyfinDanmakuMatchResult.cancelled();
        }
      }

      // 步骤 2：根据剧名与季号检索 DanDanPlay 候选。
      final keyword = target.cleanSearchKeyword;
      if (keyword.isEmpty) {
        return const JellyfinDanmakuMatchResult.notFound();
      }

      final primaryResponse = await _searchAnimes(
        keyword,
        cancelToken: cancelToken,
      );
      if (cancelToken?.isCancelled ?? false) {
        return const JellyfinDanmakuMatchResult.cancelled();
      }

      var candidates = List<DanmakuSearchAnime>.of(primaryResponse.animes);
      var hasMore = primaryResponse.hasMore;

      // 多季剧集（第 2 季及以上）若主检索未命中明确季号，补充一次带季号的检索。
      if (!target.isMovie &&
          target.seasonNumber >= 2 &&
          extractSeasonFromTitle(keyword) != target.seasonNumber) {
        final hasSeasonCandidate = candidates.any(
          (anime) => extractSeasonFromTitle(anime.animeTitle) == target.seasonNumber,
        );
        if (!hasSeasonCandidate) {
          final seasonQuery = '$keyword 第${target.seasonNumber}季';
          try {
            final seasonResponse = await _searchAnimes(
              seasonQuery,
              cancelToken: cancelToken,
            );
            if (cancelToken?.isCancelled ?? false) {
              return const JellyfinDanmakuMatchResult.cancelled();
            }
            if (seasonResponse.animes.isNotEmpty) {
              final existingIds = candidates.map((a) => a.animeId).toSet();
              for (final anime in seasonResponse.animes) {
                if (existingIds.add(anime.animeId)) {
                  candidates.add(anime);
                }
              }
              hasMore = hasMore || seasonResponse.hasMore;
            }
          } catch (error) {
            if (_isCancellationError(error, cancelToken)) {
              return const JellyfinDanmakuMatchResult.cancelled();
            }
            if (error is DandanCredentialsMissingException) {
              rethrow;
            }
            // 补充检索失败时继续评估主检索结果。
          }
        }
      }

      if (candidates.isEmpty) {
        return const JellyfinDanmakuMatchResult.notFound();
      }

      // 步骤 3：置信度评估。
      final decision = evaluateCandidates(
        candidates: candidates,
        target: target,
        hasMore: hasMore,
      );
      if (decision.winner == null) {
        if (decision.ambiguous) {
          return JellyfinDanmakuMatchResult.needsManual(
            candidates: candidates,
          );
        }
        return const JellyfinDanmakuMatchResult.notFound();
      }

      // 步骤 4：唯一高置信度命中 → 解析分集 ID 并加载弹幕。
      final winner = decision.winner!;
      return await _loadForAnime(
        animeId: winner.animeId,
        animeTitle: winner.animeTitle,
        embeddedEpisodes: winner.episodes,
        targetEpisodeNumber: target.isMovie ? 1 : target.episodeNumber,
        isMovie: target.isMovie,
        fromMemory: false,
        cancelToken: cancelToken,
      );
    } on DandanCredentialsMissingException {
      return const JellyfinDanmakuMatchResult.missingCredentials();
    } catch (error) {
      if (_isCancellationError(error, cancelToken)) {
        return const JellyfinDanmakuMatchResult.cancelled();
      }
      KazumiLogger().w(
        'JellyfinDanmakuMatcher: 匹配或加载弹幕失败 '
        '[series=${target.seriesTitle}, S${target.seasonNumber}E${target.episodeNumber}]',
        error: error,
      );
      return const JellyfinDanmakuMatchResult.failed();
    }
  }

  Future<JellyfinDanmakuMatchResult?> _loadFromMemory(
    JellyfinDanmakuTarget target,
    JellyfinDanmakuMemoryLookup lookup, {
    CancelToken? cancelToken,
  }) async {
    final entry = lookup.entry;
    if (lookup.isExactEpisode && entry.episodeId > 0) {
      final danmakus = await _fetchByEpisodeId(
        entry.episodeId,
        cancelToken: cancelToken,
      );
      if (cancelToken?.isCancelled ?? false) {
        return const JellyfinDanmakuMatchResult.cancelled();
      }
      return JellyfinDanmakuMatchResult.matched(
        danmakus: danmakus,
        animeId: entry.animeId,
        animeTitle: entry.animeTitle,
        episodeId: entry.episodeId,
        fromMemory: true,
      );
    }

    final targetEp = target.isMovie
        ? 1
        : entry.resolveSourceEpisode(target.episodeNumber);
    if (targetEp <= 0) {
      return null;
    }

    return _loadForAnime(
      animeId: entry.animeId,
      animeTitle: entry.animeTitle,
      embeddedEpisodes: const <DanmakuEpisode>[],
      targetEpisodeNumber: targetEp,
      isMovie: target.isMovie,
      fromMemory: true,
      cancelToken: cancelToken,
    );
  }

  Future<JellyfinDanmakuMatchResult> _loadForAnime({
    required int animeId,
    required String animeTitle,
    required List<DanmakuEpisode> embeddedEpisodes,
    required int targetEpisodeNumber,
    required bool isMovie,
    required bool fromMemory,
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled ?? false) {
      return const JellyfinDanmakuMatchResult.cancelled();
    }

    // 优先尝试搜索结果中内嵌的分集列表，减少一次网络往返；未命中或为空时再查完整分集列表。
    int? resolvedEpisodeId = _resolveEpisodeIdFromList(
      embeddedEpisodes,
      targetEpisodeNumber: targetEpisodeNumber,
      isMovie: isMovie,
      preferIndexOrder: fromMemory,
    );

    if (resolvedEpisodeId == null) {
      try {
        final episodeResponse = await _fetchAnimeEpisodes(
          animeId,
          cancelToken: cancelToken,
        );
        if (cancelToken?.isCancelled ?? false) {
          return const JellyfinDanmakuMatchResult.cancelled();
        }
        resolvedEpisodeId = _resolveEpisodeIdFromList(
          episodeResponse.episodes,
          targetEpisodeNumber: targetEpisodeNumber,
          isMovie: isMovie,
          preferIndexOrder: fromMemory,
        );
      } catch (error) {
        if (_isCancellationError(error, cancelToken)) {
          return const JellyfinDanmakuMatchResult.cancelled();
        }
        if (error is DandanCredentialsMissingException) {
          rethrow;
        }
        KazumiLogger().w(
          'JellyfinDanmakuMatcher: 获取番剧分集列表失败 [animeId=$animeId]，尝试标准集号回退',
          error: error,
        );
      }
    }

    if (cancelToken?.isCancelled ?? false) {
      return const JellyfinDanmakuMatchResult.cancelled();
    }

    if (resolvedEpisodeId != null && resolvedEpisodeId > 0) {
      final danmakus = await _fetchByEpisodeId(
        resolvedEpisodeId,
        cancelToken: cancelToken,
      );
      if (cancelToken?.isCancelled ?? false) {
        return const JellyfinDanmakuMatchResult.cancelled();
      }
      return JellyfinDanmakuMatchResult.matched(
        danmakus: danmakus,
        animeId: animeId,
        animeTitle: animeTitle,
        episodeId: resolvedEpisodeId,
        fromMemory: fromMemory,
      );
    }

    // 分集列表未返回目标集时，回退到标准 `{animeId}{ep.padLeft(4, '0')}` 规则尝试。
    if (targetEpisodeNumber > 0) {
      final danmakus = await _fetchByAnimeAndEpisode(
        animeId,
        targetEpisodeNumber,
        cancelToken: cancelToken,
      );
      if (cancelToken?.isCancelled ?? false) {
        return const JellyfinDanmakuMatchResult.cancelled();
      }
      if (danmakus.isNotEmpty) {
        final fallbackEpisodeId = int.tryParse(
              '$animeId${targetEpisodeNumber.toString().padLeft(4, '0')}',
            ) ??
            0;
        return JellyfinDanmakuMatchResult.matched(
          danmakus: danmakus,
          animeId: animeId,
          animeTitle: animeTitle,
          episodeId: fallbackEpisodeId,
          fromMemory: fromMemory,
        );
      }
    }

    return const JellyfinDanmakuMatchResult.notFound();
  }

  /// 对候选番剧列表进行置信度评分，决定是唯一自动命中、歧义需手动还是无匹配。
  @visibleForTesting
  static ({DanmakuSearchAnime? winner, bool ambiguous}) evaluateCandidates({
    required List<DanmakuSearchAnime> candidates,
    required JellyfinDanmakuTarget target,
    bool hasMore = false,
  }) {
    if (candidates.isEmpty) {
      return (winner: null, ambiguous: false);
    }

    final cleanQuery = target.cleanSearchKeyword;
    final querySeason = extractSeasonFromTitle(cleanQuery);
    final effectiveSeason = (!target.isMovie && target.seasonNumber == 1)
        ? (querySeason ?? 1)
        : target.seasonNumber;
    final normalizedQueryFull = normalizeTitleForMatch(cleanQuery);
    final normalizedQueryBase =
        normalizeTitleForMatch(stripSeasonMarker(cleanQuery));
    if (normalizedQueryFull.isEmpty) {
      return (winner: null, ambiguous: false);
    }

    final targetYear = target.effectiveYear;
    final hasYearMatchedCandidate = targetYear != null &&
        candidates.any(
          (anime) => extractTrailingYear(anime.animeTitle) == targetYear,
        );

    final scored = <({DanmakuSearchAnime anime, int score})>[];
    for (final anime in candidates) {
      final score = _scoreCandidate(
        anime: anime,
        normalizedQueryFull: normalizedQueryFull,
        normalizedQueryBase: normalizedQueryBase,
        effectiveSeason: effectiveSeason,
        targetYear: targetYear,
        hasYearMatchedCandidate: hasYearMatchedCandidate,
        target: target,
      );
      if (score > 0) {
        scored.add((anime: anime, score: score));
      }
    }

    if (scored.isEmpty) {
      // 有候选返回但全部无法确认置信度（如多季冲突/仅模糊匹配）→ 交给用户手动选择。
      return (winner: null, ambiguous: true);
    }

    scored.sort((a, b) => b.score.compareTo(a.score));
    final best = scored.first;
    final secondScore = scored.length > 1 ? scored[1].score : 0;

    // 仅当最高分达到高置信阈值（>= 90）且显著领先第二候选（分差 >= 15）时自动命中。
    // 若结果集被截断（hasMore == true），至少需达到精确标题满分（>= 100）才允许自动命中。
    final minThreshold = hasMore ? 100 : 90;
    if (best.score >= minThreshold &&
        (scored.length == 1 || best.score - secondScore >= 15)) {
      return (winner: best.anime, ambiguous: false);
    }

    return (winner: null, ambiguous: true);
  }

  static int _scoreCandidate({
    required DanmakuSearchAnime anime,
    required String normalizedQueryFull,
    required String normalizedQueryBase,
    required int effectiveSeason,
    required int? targetYear,
    required bool hasYearMatchedCandidate,
    required JellyfinDanmakuTarget target,
  }) {
    final rawTitle = anime.animeTitle.trim();
    if (rawTitle.isEmpty) {
      return 0;
    }

    final candidateYear = extractTrailingYear(rawTitle);
    // 明确年份冲突（如 2011 重制版 vs 1999 旧版）直接淘汰，防止误挂旧作弹幕。
    if (targetYear != null &&
        candidateYear != null &&
        candidateYear != targetYear) {
      return 0;
    }

    final titleWithoutYear = stripTrailingYear(rawTitle);
    final candidateSeason = extractSeasonFromTitle(titleWithoutYear);
    final baseCandidateTitle = stripSeasonMarker(titleWithoutYear);
    final normalizedFull = normalizeTitleForMatch(titleWithoutYear);
    final normalizedBase = normalizeTitleForMatch(baseCandidateTitle);
    final typeDesc = anime.typeDescription.trim().toLowerCase();

    final isCandidateMovie = typeDesc.contains('剧场版') ||
        typeDesc.contains('电影') ||
        typeDesc.contains('movie');
    final isCandidateSpecial = typeDesc.contains('ova') ||
        typeDesc.contains('oad') ||
        typeDesc.contains('sp') ||
        typeDesc.contains('特别') ||
        rawTitle.contains('总集篇') ||
        rawTitle.contains('迷你');

    // 季号强校验：
    // - 多季剧集（season >= 2）：必须显式匹配对应季号，避免把第 1 季弹幕错挂到第 2 季；
    // - 第 1 季（season == 1）：拒绝显式标注第 2 季及以上的候选。
    if (!target.isMovie && effectiveSeason >= 2) {
      if (candidateSeason != effectiveSeason) {
        return 0;
      }
    } else if (!target.isMovie && effectiveSeason == 1) {
      if (candidateSeason != null && candidateSeason != 1) {
        return 0;
      }
    }

    // 计算标题精确匹配程度（同时去掉候选末尾年份，避免“原版无年份 vs 重制版带年份”把原版误判为唯一精确命中）。
    final bool exactTitleMatch;
    if (!target.isMovie && effectiveSeason >= 2) {
      exactTitleMatch =
          (normalizedBase == normalizedQueryFull ||
              (normalizedQueryBase.isNotEmpty &&
                  normalizedBase == normalizedQueryBase)) &&
          candidateSeason == effectiveSeason;
    } else if (!target.isMovie && effectiveSeason == 1) {
      exactTitleMatch = normalizedFull == normalizedQueryFull ||
          (normalizedBase == normalizedQueryFull &&
              (candidateSeason == null || candidateSeason == 1));
    } else {
      exactTitleMatch = normalizedFull == normalizedQueryFull ||
          normalizedBase == normalizedQueryFull;
    }

    var score = 0;
    if (exactTitleMatch) {
      score = 100;
    } else if (normalizedFull.contains(normalizedQueryFull) ||
        normalizedQueryFull.contains(normalizedFull) ||
        (normalizedBase.isNotEmpty &&
            (normalizedBase.contains(normalizedQueryFull) ||
                normalizedQueryFull.contains(normalizedBase)))) {
      // 仅子串匹配绝不达到自动命中阈值（90），避免单候选时把“Fate”错配给“Fate/Zero”。
      score = 65;
    } else {
      return 0;
    }

    // 年份消歧：存在匹配年份的候选时，对无年份的同名旧作降权，让正确年份版本胜出。
    if (targetYear != null) {
      if (candidateYear == targetYear) {
        score += 5;
      } else if (candidateYear == null && hasYearMatchedCandidate) {
        score -= 15;
      }
    }

    // 媒体类型与衍生条目加权/降权。
    if (target.isMovie) {
      if (isCandidateMovie) {
        score += 5;
      } else {
        // 电影目标对非剧场版/非电影候选（含 TV 动画与特别篇）统一降权，杜绝误挂 TV 第 1 集。
        score -= 25;
      }
    } else if (target.seasonNumber == 0) {
      if (isCandidateSpecial) {
        score += 5;
      } else {
        // Season 0（特别篇）不得自动命中正片 TV，避免把第 1 季第 1 集弹幕挂到 SP。
        score -= 25;
      }
    } else {
      if (isCandidateMovie) {
        score -= 25;
      } else if (isCandidateSpecial) {
        score -= 20;
      }
    }

    return score < 0 ? 0 : score;
  }

  static int? _resolveEpisodeIdFromList(
    List<DanmakuEpisode> episodes, {
    required int targetEpisodeNumber,
    required bool isMovie,
    bool preferIndexOrder = false,
  }) {
    if (episodes.isEmpty) {
      return null;
    }
    if (isMovie) {
      final firstId = episodes.first.episodeId;
      return firstId > 0 ? firstId : null;
    }
    if (targetEpisodeNumber <= 0) {
      return null;
    }

    // 手动记忆记录的是分集列表 1-based 序号（与 DanmakuSourceSheet.entry.number 一致），
    // 直接按 1-based 下标解析，避免列表中前置 SP/OVA 导致集号整体错位 +1。
    if (preferIndexOrder) {
      if (targetEpisodeNumber >= 1 && targetEpisodeNumber <= episodes.length) {
        final candidate = episodes[targetEpisodeNumber - 1];
        if (candidate.episodeId > 0) {
          return candidate.episodeId;
        }
      }
      return null;
    }

    // 1. 自动匹配时优先从分集标题中解析精确集号（跳过 SP/OVA 误匹配）。
    for (final ep in episodes) {
      if (_isSpecialEpisodeTitle(ep.episodeTitle)) {
        continue;
      }
      final parsed = extractJellyfinEpisodeNumber(ep.episodeTitle);
      if (parsed == targetEpisodeNumber && ep.episodeId > 0) {
        return ep.episodeId;
      }
    }

    // 2. 回退为 1-based 下标匹配。
    if (targetEpisodeNumber >= 1 && targetEpisodeNumber <= episodes.length) {
      final candidate = episodes[targetEpisodeNumber - 1];
      if (candidate.episodeId > 0) {
        return candidate.episodeId;
      }
    }
    return null;
  }

  static bool _isSpecialEpisodeTitle(String title) {
    final lower = title.trim().toLowerCase();
    return _specialEpisodePrefixPattern.hasMatch(lower) ||
        lower.contains('特别篇') ||
        lower.contains('番外');
  }

  static bool _isCancellationError(Object error, CancelToken? cancelToken) {
    if (cancelToken?.isCancelled ?? false) {
      return true;
    }
    if (error is DioException && error.type == DioExceptionType.cancel) {
      return true;
    }
    if (error is NetworkException && error.type == NetworkExceptionType.cancel) {
      return true;
    }
    return false;
  }
}

final RegExp _trailingYearPattern =
    RegExp(r'\s*[\(（]\s*((?:19|20)\d{2})\s*[\)）]\s*$');
final RegExp _leadingFansubBracketPattern = RegExp(r'^\s*\[[^\]]+\]\s*');
final RegExp _releaseBracketTagPattern = RegExp(
  r'\[[^\]]*(?:480p|720p|1080p|2160p|4k|bdrip|webrip|web-dl|bluray|hevc|x264|x265|h264|h265|10bit|8bit|aac|flac|chs|cht|gb|big5|简繁|简体|繁体|字幕|内嵌|内封|外挂|完结|合集|bd|remux|hdr|dv)[^\]]*\]',
  caseSensitive: false,
);
final RegExp _specialEpisodePrefixPattern =
    RegExp(r'^(?:sp|ova|oad)(?:\b|\d|[\s\-_.:：])');
final RegExp _punctuationPattern = RegExp(
  r'''[\s\-—_·・:：!！?？。、，,./\\'"“”‘’「」『』()（）\[\]【】~～]+''',
);
final RegExp _cnSeasonPattern = RegExp(r'第\s*([一二三四五六七八九十\d]+)\s*[季部期]');
final RegExp _enSeasonPattern = RegExp(
  r'(?:^|[\s\-:：])(?:season|s)\s*0?(\d+)\b',
  caseSensitive: false,
);
final RegExp _romanSeasonPattern = RegExp(r'(?:^|\s)(II|III|IV|Ⅱ|Ⅲ|Ⅳ)\s*$');
final RegExp _sxeEpisodePattern = RegExp(r'S\d+\s*E(\d+)', caseSensitive: false);
final RegExp _explicitEpisodePattern = RegExp(
  r'(?:第\s*(\d+)\s*[话話集回]|(?:^|\b)(?:EP?|Episode)\s*0?(\d+)\b)',
  caseSensitive: false,
);
final RegExp _leadingEpisodePattern =
    RegExp(r'^\s*0?(\d+)(?!\.\d)(?:$|[\s、\-:：]|\.(?!\d))');

/// 从标题末尾括号中提取年份（如 `狼与香辛料 (2024)` → `2024`）。
int? extractTrailingYear(String raw) {
  final match = _trailingYearPattern.firstMatch(raw.trim());
  if (match == null) return null;
  return int.tryParse(match.group(1)!);
}

/// 移除标题末尾年份括号（如 `狼与香辛料 (2024)` → `狼与香辛料`）。
String stripTrailingYear(String raw) {
  return raw.trim().replaceAll(_trailingYearPattern, '').trim();
}

/// 清洗 Jellyfin 剧名以便用于 DanDanPlay 搜索。
///
/// 仅去除开头的字幕组方括号及常见封装/分辨率/语言标签，保留如
/// `Fate/stay night [Unlimited Blade Works]` 中的正式副标题。
String cleanJellyfinTitleForSearch(String raw) {
  var cleaned = raw.trim();
  if (cleaned.isEmpty) return '';
  // 若开头方括号后仍有正文，则视为字幕组前缀并去除；避免整个标题被清空。
  while (true) {
    final match = _leadingFansubBracketPattern.firstMatch(cleaned);
    if (match == null) break;
    final rest = cleaned.substring(match.end).trim();
    if (rest.isEmpty) break;
    cleaned = rest;
  }
  cleaned = cleaned.replaceAll(_releaseBracketTagPattern, ' ');
  cleaned = cleaned.replaceAll(_trailingYearPattern, '');
  cleaned = cleaned.replaceAll(RegExp(r'\s+'), ' ').trim();
  return cleaned;
}

/// 归一化标题用于等价/包含比对（忽略空白与常见标点、统一小写）。
String normalizeTitleForMatch(String raw) {
  return raw
      .trim()
      .toLowerCase()
      .replaceAll(_punctuationPattern, '');
}

/// 从番剧标题中提取显式季号（未标注时返回 null）。
int? extractSeasonFromTitle(String title) {
  final trimmed = title.trim();
  if (trimmed.isEmpty) return null;

  final cnMatch = _cnSeasonPattern.firstMatch(trimmed);
  if (cnMatch != null) {
    final parsed = _parseChineseOrArabicInt(cnMatch.group(1)!);
    if (parsed != null && parsed > 0) {
      return parsed;
    }
  }

  final enMatch = _enSeasonPattern.firstMatch(trimmed);
  if (enMatch != null) {
    final parsed = int.tryParse(enMatch.group(1)!);
    if (parsed != null && parsed > 0) {
      return parsed;
    }
  }

  final romanMatch = _romanSeasonPattern.firstMatch(trimmed);
  if (romanMatch != null) {
    return switch (romanMatch.group(1)) {
      'II' || 'Ⅱ' => 2,
      'III' || 'Ⅲ' => 3,
      'IV' || 'Ⅳ' => 4,
      _ => null,
    };
  }

  return null;
}

/// 移除标题中的显式季号标记，提取核心剧名。
String stripSeasonMarker(String title) {
  return title
      .replaceAll(_cnSeasonPattern, ' ')
      .replaceAll(_enSeasonPattern, ' ')
      .replaceAll(_romanSeasonPattern, ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// 从 Jellyfin 或 DanDanPlay 分集标题中提取集号（解析失败返回 0）。
int extractJellyfinEpisodeNumber(String title) {
  final trimmed = title.trim();
  if (trimmed.isEmpty) return 0;

  final sxe = _sxeEpisodePattern.firstMatch(trimmed);
  if (sxe != null) {
    return int.tryParse(sxe.group(1)!) ?? 0;
  }

  final explicit = _explicitEpisodePattern.firstMatch(trimmed);
  if (explicit != null) {
    final raw = explicit.group(1) ?? explicit.group(2);
    if (raw != null) {
      return int.tryParse(raw) ?? 0;
    }
  }

  final leading = _leadingEpisodePattern.firstMatch(trimmed);
  if (leading != null) {
    return int.tryParse(leading.group(1)!) ?? 0;
  }

  return 0;
}

int? _parseChineseOrArabicInt(String raw) {
  final trimmed = raw.trim();
  final arabic = int.tryParse(trimmed);
  if (arabic != null) return arabic;
  const digits = <String, int>{
    '一': 1,
    '二': 2,
    '三': 3,
    '四': 4,
    '五': 5,
    '六': 6,
    '七': 7,
    '八': 8,
    '九': 9,
    '十': 10,
  };
  if (digits.containsKey(trimmed)) {
    return digits[trimmed];
  }
  if (trimmed.startsWith('十') && trimmed.length == 2) {
    final unit = digits[trimmed[1]];
    if (unit != null) return 10 + unit;
  }
  return null;
}

String _firstNonEmpty(List<String?> candidates) {
  for (final value in candidates) {
    if (value != null) {
      final trimmed = value.trim();
      if (trimmed.isNotEmpty) return trimmed;
    }
  }
  return '';
}

String _readTrimmedString(Object? value) {
  if (value is String) {
    return value.trim();
  }
  return '';
}

int? _readInt(Object? value) {
  if (value is int) return value;
  if (value is num) {
    if (!value.isFinite) return null;
    return value.toInt();
  }
  if (value is String) return int.tryParse(value.trim());
  return null;
}
