import 'package:kazumi/services/storage/storage.dart';

/// B 站本地搜索历史。按最近使用排序，每次写入整份列表以去重并限制数量。
class BiliSearchHistoryRepository {
  static const storageKey = 'biliSearchHistory';
  static const _maxCount = 10;

  List<String> getAllHistories() =>
      GStorage.getStringListSettingByName(storageKey);

  Future<void> saveHistory(String keyword) {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) return Future<void>.value();

    final remaining = getAllHistories().where((item) => item != trimmed);
    return GStorage.putStringListSettingByName(storageKey, [
      trimmed,
      ...remaining.take(_maxCount - 1),
    ]);
  }

  Future<void> deleteHistory(String keyword) =>
      GStorage.putStringListSettingByName(
        storageKey,
        getAllHistories().where((item) => item != keyword).toList(),
      );

  Future<void> clearAllHistories() =>
      GStorage.putStringListSettingByName(storageKey, []);
}
