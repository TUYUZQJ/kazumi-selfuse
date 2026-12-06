import 'package:kazumi/modules/collect/collect_module.dart';
import 'package:kazumi/modules/collect/collect_type.dart';

enum CollectSort {
  recentlyChanged('最近变更'),
  title('番剧名称'),
  rating('评分最高'),
  airDate('开播时间');

  const CollectSort(this.label);
  final String label;
}

class CollectLibraryQuery {
  CollectLibraryQuery(Iterable<CollectedBangumi> items, String query)
      : _matches = _match(items, query) {
    for (final entry in _matches) {
      _countsByType[entry.type] = (_countsByType[entry.type] ?? 0) + 1;
    }
  }

  static final RegExp _whitespacePattern = RegExp(r'\s+');

  final List<CollectedBangumi> _matches;
  final Map<int, int> _countsByType = <int, int>{};
  final Map<(CollectType?, CollectSort), List<CollectedBangumi>> _resultsCache =
      <(CollectType?, CollectSort), List<CollectedBangumi>>{};

  static List<CollectedBangumi> _match(
      Iterable<CollectedBangumi> items, String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return items
          .where((entry) => CollectType.fromValue(entry.type).isCollected)
          .toList(growable: false);
    }
    final terms = trimmed.toLowerCase().split(_whitespacePattern);
    return items.where((entry) {
      if (!CollectType.fromValue(entry.type).isCollected) return false;
      final item = entry.bangumiItem;
      final names =
          [item.nameCn, item.name, ...item.alias].join('\n').toLowerCase();
      return terms.every(names.contains);
    }).toList(growable: false);
  }

  int count(CollectType? type) =>
      type == null ? _matches.length : (_countsByType[type.value] ?? 0);

  List<CollectedBangumi> results(CollectType? type, CollectSort sort) {
    final cacheKey = (type, sort);
    final cached = _resultsCache[cacheKey];
    if (cached != null) return cached;

    final result = _matches
        .where((entry) => type == null || entry.type == type.value)
        .toList();

    // 预计算排序键，避免在 O(N log N) 比较器中重复 DateTime.tryParse / toLowerCase。
    switch (sort) {
      case CollectSort.recentlyChanged:
        result.sort((a, b) {
          final byTime = b.time.compareTo(a.time);
          return byTime != 0
              ? byTime
              : a.bangumiItem.id.compareTo(b.bangumiItem.id);
        });
      case CollectSort.title:
        final titleKeys = <int, String>{
          for (final entry in result)
            entry.bangumiItem.id: titleOf(entry).toLowerCase(),
        };
        result.sort((a, b) {
          final comparison =
              titleKeys[a.bangumiItem.id]!.compareTo(titleKeys[b.bangumiItem.id]!);
          if (comparison != 0) return comparison;
          final byTime = b.time.compareTo(a.time);
          return byTime != 0
              ? byTime
              : a.bangumiItem.id.compareTo(b.bangumiItem.id);
        });
      case CollectSort.rating:
        result.sort((a, b) {
          final comparison =
              b.bangumiItem.ratingScore.compareTo(a.bangumiItem.ratingScore);
          if (comparison != 0) return comparison;
          final byTime = b.time.compareTo(a.time);
          return byTime != 0
              ? byTime
              : a.bangumiItem.id.compareTo(b.bangumiItem.id);
        });
      case CollectSort.airDate:
        final airDateKeys = <int, DateTime>{
          for (final entry in result) entry.bangumiItem.id: _airDate(entry),
        };
        result.sort((a, b) {
          final comparison =
              airDateKeys[b.bangumiItem.id]!.compareTo(airDateKeys[a.bangumiItem.id]!);
          if (comparison != 0) return comparison;
          final byTime = b.time.compareTo(a.time);
          return byTime != 0
              ? byTime
              : a.bangumiItem.id.compareTo(b.bangumiItem.id);
        });
    }

    final frozen = List<CollectedBangumi>.unmodifiable(result);
    _resultsCache[cacheKey] = frozen;
    return frozen;
  }

  static String titleOf(CollectedBangumi entry) {
    final item = entry.bangumiItem;
    return item.nameCn.trim().isNotEmpty ? item.nameCn : item.name;
  }

  static final DateTime _epochDate = DateTime(0);

  static DateTime _airDate(CollectedBangumi entry) =>
      DateTime.tryParse(entry.bangumiItem.airDate) ?? _epochDate;
}
