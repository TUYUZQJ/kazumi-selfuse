// B 站 playurl 短期预取缓存（LRU 容量上限 + TTL + CDN 链接 deadline 过期检测）。

import 'dart:collection';

import 'package:kazumi/services/bili/bili_models.dart';

/// 标识一次 playurl 请求的缓存键（按稿件/番剧标识 + cid + 目标清晰度 + 账号权限层级区分）。
class BiliPlayUrlCacheKey {
  const BiliPlayUrlCacheKey({
    required this.isBangumi,
    required this.contentId,
    required this.cid,
    required this.qn,
    required this.authTier,
    this.userScope = '',
    this.fnval = 0,
    this.dash = true,
  });

  /// 根据稿件/番剧参数构建规范化缓存键。
  ///
  /// - 番剧优先使用 `ep:<epId>`，缺失时回退 `cid:<cid>`；
  /// - 普通稿件优先使用 `bv:<bvid>`，缺失时回退 `av:<aid>`，确保详情加载补全 `aid` 前后命中同一键。
  factory BiliPlayUrlCacheKey.resolve({
    required bool isBangumi,
    String? bvid,
    int? aid,
    int? epId,
    int cid = 0,
    required int qn,
    required bool isLoggedIn,
    required bool isVip,
    String userScope = '',
    int fnval = 0,
    bool dash = true,
  }) {
    final trimmedBvid = (bvid ?? '').trim();
    final String contentId;
    if (isBangumi) {
      contentId = (epId != null && epId > 0) ? 'ep:$epId' : 'cid:$cid';
    } else if (trimmedBvid.isNotEmpty) {
      contentId = 'bv:$trimmedBvid';
    } else {
      contentId = 'av:${aid ?? 0}';
    }
    final authTier = !isLoggedIn ? 0 : (isVip ? 2 : 1);
    return BiliPlayUrlCacheKey(
      isBangumi: isBangumi,
      contentId: contentId,
      cid: isBangumi ? 0 : cid,
      qn: qn,
      authTier: authTier,
      userScope: isLoggedIn ? userScope.trim() : '',
      fnval: fnval,
      dash: dash,
    );
  }

  final bool isBangumi;
  final String contentId;
  final int cid;
  final int qn;

  /// 0=游客, 1=普通登录, 2=大会员（防止登录/退出后误用旧权限等级的缓存流）。
  final int authTier;

  /// 登录态账号隔离标识（如 `dedeUserId`），防止同权限等级切换不同账号时串用缓存。
  final String userScope;

  /// 请求位掩码，防止相同 qn 但不同特性位（如 VIP 自动 4048 vs 4K 限档 2448）碰撞。
  final int fnval;
  final bool dash;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BiliPlayUrlCacheKey &&
        other.isBangumi == isBangumi &&
        other.contentId == contentId &&
        other.cid == cid &&
        other.qn == qn &&
        other.authTier == authTier &&
        other.userScope == userScope &&
        other.fnval == fnval &&
        other.dash == dash;
  }

  @override
  int get hashCode => Object.hash(
        isBangumi,
        contentId,
        cid,
        qn,
        authTier,
        userScope,
        fnval,
        dash,
      );

  @override
  String toString() =>
      'BiliPlayUrlCacheKey(${isBangumi ? 'pgc' : 'ugc'}:$contentId, cid=$cid, qn=$qn, tier=$authTier, fnval=$fnval, dash=$dash)';
}

/// 标记 playurl 结果来源，便于日志打点、性能统计与缓存失效回退。
enum BiliPlayUrlCacheSource {
  network,
  memoryCache,
  inFlightPrefetch,
}

/// 带来源信息的 playurl 获取结果。
class BiliPlayUrlFetchResult {
  const BiliPlayUrlFetchResult({
    required this.result,
    required this.source,
  });

  final BiliPlayUrlResult result;
  final BiliPlayUrlCacheSource source;

  /// 是否来自预取缓存或已发起的在途预取请求。
  bool get fromCache => source != BiliPlayUrlCacheSource.network;
}

class _BiliPlayUrlCacheEntry {
  const _BiliPlayUrlCacheEntry({
    required this.result,
    required this.storedAt,
    required this.earliestDeadlineEpochSec,
  });

  final BiliPlayUrlResult result;
  final DateTime storedAt;
  final int? earliestDeadlineEpochSec;
}

/// 短期内存 LRU 缓存，避免重复请求 playurl，同时严格限制 TTL 与最大条目数防止内存膨胀。
class BiliPlayUrlCache {
  BiliPlayUrlCache({
    this.ttl = defaultTtl,
    this.maxEntries = defaultMaxEntries,
    this.urlDeadlineSafetyMargin = defaultUrlDeadlineSafetyMargin,
    DateTime Function()? now,
  })  : assert(maxEntries > 0, 'maxEntries must be positive'),
        _now = now ?? DateTime.now;

  /// 默认缓存有效期（2 分钟）：远小于 B 站签名链接常规有效期，降低拿到失效链接的概率。
  static const Duration defaultTtl = Duration(minutes: 2);

  /// 默认容量上限：最多保留 16 条 playurl 响应。
  static const int defaultMaxEntries = 16;

  /// CDN 链接 `deadline` 提前失效缓冲（余量不足 15 秒即视作已过期）。
  static const Duration defaultUrlDeadlineSafetyMargin = Duration(seconds: 15);

  final Duration ttl;
  final int maxEntries;
  final Duration urlDeadlineSafetyMargin;
  final DateTime Function() _now;

  final LinkedHashMap<BiliPlayUrlCacheKey, _BiliPlayUrlCacheEntry> _entries =
      LinkedHashMap<BiliPlayUrlCacheKey, _BiliPlayUrlCacheEntry>();

  /// 当前缓存条目数（不触发过期清理）。
  int get length => _entries.length;

  /// 查询有效缓存；若命中则刷新 LRU 顺序，若已过 TTL 或 CDN deadline 则自动淘汰并返回 null。
  BiliPlayUrlResult? get(BiliPlayUrlCacheKey key) {
    final entry = _entries[key];
    if (entry == null) {
      return null;
    }
    if (_isExpired(entry, _now())) {
      _entries.remove(key);
      return null;
    }
    // 命中后移至队尾（最近使用）。
    _entries.remove(key);
    _entries[key] = entry;
    return entry.result;
  }

  /// 写入缓存，超出容量上限时先清理已过期项，再按 LRU 淘汰最久未使用的条目。
  void put(BiliPlayUrlCacheKey key, BiliPlayUrlResult result) {
    if (!result.hasPlayableStream) {
      return;
    }
    final currentTime = _now();
    final deadlineSec = extractEarliestUrlDeadlineSeconds(result);
    final entry = _BiliPlayUrlCacheEntry(
      result: result,
      storedAt: currentTime,
      earliestDeadlineEpochSec: deadlineSec,
    );
    if (_isExpired(entry, currentTime)) {
      _entries.remove(key);
      return;
    }

    _entries.remove(key);
    _entries[key] = entry;

    if (_entries.length > maxEntries) {
      _evictExpired(currentTime);
      while (_entries.length > maxEntries) {
        _entries.remove(_entries.keys.first);
      }
    }
  }

  /// 使指定键失效（例如播放遭遇 403 / 链接失效时调用）。
  bool invalidate(BiliPlayUrlCacheKey key) => _entries.remove(key) != null;

  /// 按条件批量失效缓存条目。
  int invalidateWhere(bool Function(BiliPlayUrlCacheKey key) predicate) {
    final toRemove = <BiliPlayUrlCacheKey>[
      for (final key in _entries.keys)
        if (predicate(key)) key,
    ];
    for (final key in toRemove) {
      _entries.remove(key);
    }
    return toRemove.length;
  }

  /// 清空全部缓存（如账号登录/退出时调用）。
  void clear() => _entries.clear();

  bool _isExpired(_BiliPlayUrlCacheEntry entry, DateTime currentTime) {
    if (currentTime.difference(entry.storedAt) >= ttl) {
      return true;
    }
    final deadlineSec = entry.earliestDeadlineEpochSec;
    if (deadlineSec != null) {
      final safeLimitMs =
          currentTime.add(urlDeadlineSafetyMargin).millisecondsSinceEpoch;
      if (safeLimitMs >= deadlineSec * 1000) {
        return true;
      }
    }
    return false;
  }

  void _evictExpired(DateTime currentTime) {
    final expired = <BiliPlayUrlCacheKey>[
      for (final item in _entries.entries)
        if (_isExpired(item.value, currentTime)) item.key,
    ];
    for (final key in expired) {
      _entries.remove(key);
    }
  }

  /// 从 B 站 CDN 链接中提取最早的 `deadline` 秒级时间戳（无该参数时返回 null）。
  static int? extractEarliestUrlDeadlineSeconds(BiliPlayUrlResult result) {
    int? earliest;

    void inspectUrl(String url) {
      final uri = Uri.tryParse(url);
      if (uri == null) return;
      final raw =
          uri.queryParameters['deadline'] ?? uri.queryParameters['expires'];
      if (raw == null || raw.isEmpty) return;
      final parsed = int.tryParse(raw);
      if (parsed == null || parsed <= 0) return;
      if (earliest == null || parsed < earliest!) {
        earliest = parsed;
      }
    }

    for (final stream in result.videoStreams) {
      if (stream.preferredUrl.isNotEmpty) {
        inspectUrl(stream.preferredUrl);
      }
    }
    for (final stream in result.audioStreams) {
      if (stream.preferredUrl.isNotEmpty) {
        inspectUrl(stream.preferredUrl);
      }
    }
    for (final seg in result.durlSegments) {
      if (seg.url.isNotEmpty) {
        inspectUrl(seg.url);
      }
    }
    return earliest;
  }
}
