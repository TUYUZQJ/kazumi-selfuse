import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';

/// 将 Jellyfin「继续观看」原始条目按剧集聚合，使同一部剧仅保留最近观看的那一集。
///
/// 聚合规则：
/// 1. 有非空 `seriesId` 的条目按 `seriesId` 分组；`seriesId` 为空（电影/独立单集）时按 `id` 单独成组。
/// 2. 同组内优先选取 `lastPlayedDate` 最大的条目；
///    若 `lastPlayedDate` 缺失，则有时间戳的条目优先于无时间戳的条目；
///    若均缺失 `lastPlayedDate`，则退化为 `playbackPositionTicks > 0` 中排序最靠后的条目。
/// 3. 保留原始 [JellyfinMediaItem] 引用（不丢失真实 episode `id` 与断点 `playbackPositionTicks`）。
/// 4. 聚合后的多组条目按 `lastPlayedDate` 倒序排列；缺失时间戳的组排在后方并保持原有相对顺序。
List<JellyfinMediaItem> aggregateJellyfinResumeItems(
  List<JellyfinMediaItem> items,
) {
  if (items.isEmpty) {
    return const <JellyfinMediaItem>[];
  }
  if (items.length == 1) {
    return List<JellyfinMediaItem>.unmodifiable(items);
  }

  final grouped = <String, _ResumeGroupEntry>{};

  for (var i = 0; i < items.length; i++) {
    final item = items[i];
    final key = _resolveResumeGroupKey(item, fallbackIndex: i);
    final existing = grouped[key];
    if (existing == null) {
      grouped[key] = _ResumeGroupEntry(item: item, firstSeenIndex: i);
      continue;
    }
    if (_shouldReplaceRepresentative(candidate: item, current: existing.item)) {
      existing.item = item;
    }
  }

  final entries = grouped.values.toList(growable: false)
    ..sort(_compareGroupEntries);

  return List<JellyfinMediaItem>.unmodifiable(
    entries.map((entry) => entry.item),
  );
}

String _resolveResumeGroupKey(
  JellyfinMediaItem item, {
  required int fallbackIndex,
}) {
  final seriesId = item.seriesId?.trim() ?? '';
  if (seriesId.isNotEmpty) {
    return 'series:$seriesId';
  }
  final itemId = item.id.trim();
  if (itemId.isNotEmpty) {
    return 'item:$itemId';
  }
  return 'anon:$fallbackIndex';
}

bool _shouldReplaceRepresentative({
  required JellyfinMediaItem candidate,
  required JellyfinMediaItem current,
}) {
  final candidateDate = candidate.lastPlayedDate;
  final currentDate = current.lastPlayedDate;

  if (candidateDate != null && currentDate != null) {
    final dateDiff = candidateDate.compareTo(currentDate);
    if (dateDiff != 0) {
      return dateDiff > 0;
    }
    // 时间戳相同时，优先保留有非零断点的条目。
    final candidateHasProgress = candidate.playbackPositionTicks > 0;
    final currentHasProgress = current.playbackPositionTicks > 0;
    if (candidateHasProgress != currentHasProgress) {
      return candidateHasProgress;
    }
    // 同一集重复出现且时间戳相同时，优先保留进度更大者。
    if (candidate.id == current.id) {
      return candidate.playbackPositionTicks > current.playbackPositionTicks;
    }
    // 不同分集时间戳完全一致时，优先季/集号更靠后的分集。
    final episodeOrderDiff = _compareEpisodeOrder(candidate, current);
    if (episodeOrderDiff != 0) {
      return episodeOrderDiff > 0;
    }
    return false;
  }

  if (candidateDate != null && currentDate == null) {
    return true;
  }
  if (candidateDate == null && currentDate != null) {
    return false;
  }

  // 均缺失 LastPlayedDate：退化为 PlaybackPositionTicks > 0 里排序最靠后的条目。
  final candidateHasProgress = candidate.playbackPositionTicks > 0;
  final currentHasProgress = current.playbackPositionTicks > 0;
  if (candidateHasProgress && !currentHasProgress) {
    return true;
  }
  if (!candidateHasProgress && currentHasProgress) {
    return false;
  }
  return true;
}

int _compareEpisodeOrder(JellyfinMediaItem a, JellyfinMediaItem b) {
  final seasonA = a.seasonNumber ?? -1;
  final seasonB = b.seasonNumber ?? -1;
  if (seasonA != seasonB) {
    return seasonA.compareTo(seasonB);
  }
  final epA = a.episodeNumber ?? -1;
  final epB = b.episodeNumber ?? -1;
  return epA.compareTo(epB);
}

int _compareGroupEntries(_ResumeGroupEntry a, _ResumeGroupEntry b) {
  final dateA = a.item.lastPlayedDate;
  final dateB = b.item.lastPlayedDate;
  if (dateA != null && dateB != null) {
    final diff = dateB.compareTo(dateA);
    if (diff != 0) {
      return diff;
    }
    return a.firstSeenIndex.compareTo(b.firstSeenIndex);
  }
  if (dateA != null && dateB == null) {
    return -1;
  }
  if (dateA == null && dateB != null) {
    return 1;
  }
  return a.firstSeenIndex.compareTo(b.firstSeenIndex);
}

class _ResumeGroupEntry {
  _ResumeGroupEntry({
    required this.item,
    required this.firstSeenIndex,
  });

  JellyfinMediaItem item;
  final int firstSeenIndex;
}
