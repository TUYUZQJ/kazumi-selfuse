import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:kazumi/services/storage/storage.dart';

/// Minimum number of visible tabs enforced for both bottom bar and rail.
const int minVisibleNavigationTabs = 3;

class MenuRouteItem {
  const MenuRouteItem({
    required this.id,
    required this.path,
    required this.label,
    required this.icon,
    required this.selectedIcon,
    this.canHide = true,
  });

  final String id;
  final String path;
  final String label;
  final IconData icon;
  final IconData selectedIcon;
  final bool canHide;

  String get fullPath => '/tab$path/';

  bool matchesPath(String rawPath) {
    final normalized = rawPath.trim();
    if (normalized.isEmpty) {
      return false;
    }
    final tabPrefix = '/tab$path';
    return normalized == tabPrefix ||
        normalized == '$tabPrefix/' ||
        normalized.startsWith('$tabPrefix/') ||
        normalized == path ||
        normalized == '$path/' ||
        normalized.startsWith('$path/');
  }
}

class MenuRoute {
  const MenuRoute(this.menuList);

  final List<MenuRouteItem> menuList;

  String getPath(int index) {
    if (menuList.isEmpty) {
      return '/popular';
    }
    final safeIndex = index.clamp(0, menuList.length - 1);
    return menuList[safeIndex].path;
  }

  String pathForIndex(int index) => getPath(index);

  String fullPathForIndex(int index) => '/tab${getPath(index)}/';

  int? exactIndexForPath(String path) {
    final index = menuList.indexWhere((item) => item.matchesPath(path));
    return index < 0 ? null : index;
  }

  int indexForPath(String path) => exactIndexForPath(path) ?? 0;

  bool containsPath(String path) => exactIndexForPath(path) != null;

  MenuRouteItem? itemForId(String id) {
    for (final item in menuList) {
      if (item.id == id) {
        return item;
      }
    }
    return null;
  }
}

const MenuRoute menu = MenuRoute([
  MenuRouteItem(
    id: 'popular',
    path: '/popular',
    label: '推荐',
    icon: Icons.home_outlined,
    selectedIcon: Icons.home,
  ),
  MenuRouteItem(
    id: 'timeline',
    path: '/timeline',
    label: '时间表',
    icon: Icons.timeline_outlined,
    selectedIcon: Icons.timeline,
  ),
  MenuRouteItem(
    id: 'collect',
    path: '/collect',
    label: '追番',
    icon: Icons.favorite_border,
    selectedIcon: Icons.favorite,
  ),
  MenuRouteItem(
    id: 'library',
    path: '/library',
    label: '媒体库',
    icon: Icons.video_library_outlined,
    selectedIcon: Icons.video_library,
  ),
  MenuRouteItem(
    id: 'my',
    path: '/my',
    label: '我的',
    icon: Icons.settings_outlined,
    selectedIcon: Icons.settings,
    canHide: false,
  ),
]);

class NavigationTabPreference {
  const NavigationTabPreference({
    required this.id,
    required this.visible,
  });

  final String id;
  final bool visible;

  NavigationTabPreference copyWith({
    String? id,
    bool? visible,
  }) {
    return NavigationTabPreference(
      id: id ?? this.id,
      visible: visible ?? this.visible,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'visible': visible,
      };

  static NavigationTabPreference? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final rawId = raw['id'];
    if (rawId is! String || rawId.trim().isEmpty) {
      return null;
    }
    final rawVisible = raw['visible'];
    final visible = rawVisible is bool ? rawVisible : true;
    return NavigationTabPreference(
      id: rawId.trim(),
      visible: visible,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is NavigationTabPreference &&
        other.id == id &&
        other.visible == visible;
  }

  @override
  int get hashCode => Object.hash(id, visible);

  @override
  String toString() => 'NavigationTabPreference(id: $id, visible: $visible)';
}

List<NavigationTabPreference> get defaultNavigationTabPreferences =>
    List<NavigationTabPreference>.unmodifiable([
      for (final item in menu.menuList)
        NavigationTabPreference(id: item.id, visible: true),
    ]);

List<NavigationTabPreference> sanitizeNavigationTabPreferences(
  Iterable<NavigationTabPreference> input,
) {
  final knownById = <String, MenuRouteItem>{
    for (final item in menu.menuList) item.id: item,
  };
  final seen = <String>{};
  final result = <NavigationTabPreference>[];

  for (final pref in input) {
    final item = knownById[pref.id];
    if (item == null || !seen.add(pref.id)) {
      continue;
    }
    result.add(
      NavigationTabPreference(
        id: item.id,
        visible: item.canHide ? pref.visible : true,
      ),
    );
  }

  for (final item in menu.menuList) {
    if (seen.add(item.id)) {
      result.add(NavigationTabPreference(id: item.id, visible: true));
    }
  }

  var visibleCount = result.where((pref) => pref.visible).length;
  if (visibleCount < minVisibleNavigationTabs) {
    for (final defaultItem in menu.menuList) {
      if (visibleCount >= minVisibleNavigationTabs) {
        break;
      }
      final idx = result.indexWhere((pref) => pref.id == defaultItem.id);
      if (idx >= 0 && !result[idx].visible) {
        result[idx] = result[idx].copyWith(visible: true);
        visibleCount++;
      }
    }
  }

  return List<NavigationTabPreference>.unmodifiable(result);
}

List<NavigationTabPreference> decodeNavigationTabs(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return defaultNavigationTabPreferences;
  }
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! List) {
      return defaultNavigationTabPreferences;
    }
    final parsed = <NavigationTabPreference>[];
    for (final entry in decoded) {
      final pref = NavigationTabPreference.fromJson(entry);
      if (pref != null) {
        parsed.add(pref);
      }
    }
    if (parsed.isEmpty) {
      return defaultNavigationTabPreferences;
    }
    return sanitizeNavigationTabPreferences(parsed);
  } catch (_) {
    return defaultNavigationTabPreferences;
  }
}

String encodeNavigationTabs(Iterable<NavigationTabPreference> prefs) {
  final sanitized = sanitizeNavigationTabPreferences(prefs);
  return jsonEncode([for (final pref in sanitized) pref.toJson()]);
}

bool isDefaultNavigationTabs(List<NavigationTabPreference> prefs) {
  final defaults = defaultNavigationTabPreferences;
  if (prefs.length != defaults.length) {
    return false;
  }
  for (var i = 0; i < defaults.length; i++) {
    if (prefs[i] != defaults[i]) {
      return false;
    }
  }
  return true;
}

MenuRoute resolveMenuRouteFromPreferences(
  Iterable<NavigationTabPreference> prefs,
) {
  final sanitized = sanitizeNavigationTabPreferences(prefs);
  final visibleItems = <MenuRouteItem>[];
  for (final pref in sanitized) {
    if (!pref.visible) continue;
    final item = menu.itemForId(pref.id);
    if (item != null) {
      visibleItems.add(item);
    }
  }
  if (visibleItems.isEmpty) {
    return menu;
  }
  return MenuRoute(List<MenuRouteItem>.unmodifiable(visibleItems));
}

List<NavigationTabPreference> loadNavigationTabPreferences() {
  return decodeNavigationTabs(GStorage.getSetting(SettingsKeys.navigationTabs));
}

Future<void> saveNavigationTabPreferences(
  Iterable<NavigationTabPreference> prefs,
) async {
  await GStorage.putSetting(
    SettingsKeys.navigationTabs,
    encodeNavigationTabs(prefs),
  );
}

Future<void> resetNavigationTabPreferences() async {
  await GStorage.putSetting(SettingsKeys.navigationTabs, '');
}

MenuRoute resolveActiveMenuRoute() {
  return resolveMenuRouteFromPreferences(loadNavigationTabPreferences());
}

String resolveStartupRouteForMenu(String configuredPath, MenuRoute activeMenu) {
  final exact = activeMenu.exactIndexForPath(configuredPath);
  if (exact != null) {
    return activeMenu.fullPathForIndex(exact);
  }
  return activeMenu.fullPathForIndex(0);
}

String resolveStartupRoute(String configuredPath) {
  return resolveStartupRouteForMenu(configuredPath, resolveActiveMenuRoute());
}
