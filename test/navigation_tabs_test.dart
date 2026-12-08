import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/pages/library/library_tab_state.dart';
import 'package:kazumi/pages/router.dart';
import 'package:kazumi/services/storage/settings_keys.dart';

void main() {
  group('Default menu definition', () {
    test('defines the 5 default tabs in expected order with labels and paths', () {
      expect(
        menu.menuList.map((item) => item.id).toList(),
        ['bili', 'popular', 'collect', 'library', 'my'],
      );
      expect(
        menu.menuList.map((item) => item.label).toList(),
        ['B 站', '推荐', '追番', '媒体库', '我的'],
      );
      expect(
        menu.menuList.map((item) => item.path).toList(),
        ['/bili', '/popular', '/collect', '/library', '/my'],
      );
      expect(
        menu.menuList.map((item) => item.fullPath).toList(),
        [
          '/tab/bili/',
          '/tab/popular/',
          '/tab/collect/',
          '/tab/library/',
          '/tab/my/',
        ],
      );
      expect(menu.itemForId('timeline'), isNull);
      expect(menu.containsPath('/timeline'), isFalse);
      expect(menu.containsPath('/tab/timeline/'), isFalse);
      expect(menu.itemForId('my')?.canHide, isFalse);
      for (final id in ['bili', 'popular', 'collect', 'library']) {
        expect(menu.itemForId(id)?.canHide, isTrue);
      }
      expect(isDefaultNavigationTabs(defaultNavigationTabPreferences), isTrue);
    });
  });

  group('MenuRoute path and index resolution', () {
    test('resolves all default tab paths and indices', () {
      const expected = <({int index, String path, String fullPath})>[
        (index: 0, path: '/bili', fullPath: '/tab/bili/'),
        (index: 1, path: '/popular', fullPath: '/tab/popular/'),
        (index: 2, path: '/collect', fullPath: '/tab/collect/'),
        (index: 3, path: '/library', fullPath: '/tab/library/'),
        (index: 4, path: '/my', fullPath: '/tab/my/'),
      ];

      for (final entry in expected) {
        expect(menu.exactIndexForPath(entry.fullPath), entry.index);
        expect(menu.indexForPath(entry.fullPath), entry.index);
        expect(menu.containsPath(entry.fullPath), isTrue);
        expect(menu.pathForIndex(entry.index), entry.path);
        expect(menu.getPath(entry.index), entry.path);
        expect(menu.fullPathForIndex(entry.index), entry.fullPath);
      }
    });

    test('resolves deep link forms for default and reordered menus', () {
      const libraryPaths = <String>[
        '/library',
        '/library/',
        '/library/local',
        '/tab/library',
        '/tab/library/',
        '/tab/library/sub',
        '  /tab/library/sub  ',
      ];

      for (final path in libraryPaths) {
        expect(menu.exactIndexForPath(path), 3, reason: 'default menu: $path');
        expect(menu.indexForPath(path), 3, reason: 'default menu: $path');
      }

      final reorderedMenu = resolveMenuRouteFromPreferences(const [
        NavigationTabPreference(id: 'bili', visible: true),
        NavigationTabPreference(id: 'library', visible: true),
        NavigationTabPreference(id: 'popular', visible: true),
        NavigationTabPreference(id: 'collect', visible: true),
        NavigationTabPreference(id: 'my', visible: true),
      ]);

      for (final path in libraryPaths) {
        expect(
          reorderedMenu.exactIndexForPath(path),
          1,
          reason: 'reordered menu: $path',
        );
        expect(
          reorderedMenu.indexForPath(path),
          1,
          reason: 'reordered menu: $path',
        );
      }
    });

    test('clamps out-of-bounds indices safely without throwing RangeError', () {
      expect(menu.pathForIndex(-1), '/bili');
      expect(menu.getPath(-100), '/bili');
      expect(menu.fullPathForIndex(-1), '/tab/bili/');

      expect(menu.pathForIndex(5), '/my');
      expect(menu.getPath(999), '/my');
      expect(menu.fullPathForIndex(999), '/tab/my/');

      const emptyMenu = MenuRoute(<MenuRouteItem>[]);
      expect(emptyMenu.pathForIndex(-1), '/bili');
      expect(emptyMenu.getPath(0), '/bili');
      expect(emptyMenu.fullPathForIndex(3), '/tab/bili/');
    });

    test('returns null from exactIndexForPath and 0 from indexForPath for unknown paths', () {
      const unknownPaths = <String>[
        '',
        '   ',
        '/unknown',
        '/tab/unknown/',
        '/library2',
        '/tab/library2/',
      ];

      for (final path in unknownPaths) {
        expect(menu.exactIndexForPath(path), isNull, reason: 'path: "$path"');
        expect(menu.indexForPath(path), 0, reason: 'path: "$path"');
        expect(menu.containsPath(path), isFalse, reason: 'path: "$path"');
      }
    });
  });

  group('decodeNavigationTabs compatibility and sanitization', () {
    test('falls back to default order with all 5 tabs visible for empty string', () {
      expect(decodeNavigationTabs(''), defaultNavigationTabPreferences);
      expect(decodeNavigationTabs('   '), defaultNavigationTabPreferences);
    });

    test('falls back to default order for invalid or non-list JSON', () {
      const malformedInputs = <String>[
        '{not valid json',
        '{"id": "popular", "visible": true}',
        '123',
        '"popular"',
        'true',
        'null',
        '[]',
        '[null, 123, {}, {"id": ""}]',
      ];

      for (final raw in malformedInputs) {
        expect(
          decodeNavigationTabs(raw),
          defaultNavigationTabPreferences,
          reason: 'input: $raw',
        );
      }
    });

    test('preserves valid custom order and hidden collect tab', () {
      final raw = jsonEncode([
        {'id': 'library', 'visible': true},
        {'id': 'bili', 'visible': true},
        {'id': 'popular', 'visible': true},
        {'id': 'collect', 'visible': false},
        {'id': 'my', 'visible': true},
      ]);

      final decoded = decodeNavigationTabs(raw);
      expect(decoded, const [
        NavigationTabPreference(id: 'library', visible: true),
        NavigationTabPreference(id: 'bili', visible: true),
        NavigationTabPreference(id: 'popular', visible: true),
        NavigationTabPreference(id: 'collect', visible: false),
        NavigationTabPreference(id: 'my', visible: true),
      ]);
      expect(isDefaultNavigationTabs(decoded), isFalse);
    });

    test('migrates legacy default-order preferences with timeline smoothly to bili first', () {
      final legacyDefault = jsonEncode([
        {'id': 'popular', 'visible': true},
        {'id': 'timeline', 'visible': true},
        {'id': 'collect', 'visible': true},
        {'id': 'library', 'visible': true},
        {'id': 'my', 'visible': true},
      ]);
      expect(decodeNavigationTabs(legacyDefault), defaultNavigationTabPreferences);

      final legacyTimelineHidden = jsonEncode([
        {'id': 'popular', 'visible': true},
        {'id': 'timeline', 'visible': false},
        {'id': 'collect', 'visible': true},
        {'id': 'library', 'visible': true},
        {'id': 'my', 'visible': true},
      ]);
      expect(
        decodeNavigationTabs(legacyTimelineHidden),
        defaultNavigationTabPreferences,
      );

      // 保留用户对其他标签的隐藏设置（例如隐藏了追番）
      final legacyWithHiddenCollect = jsonEncode([
        {'id': 'popular', 'visible': true},
        {'id': 'timeline', 'visible': false},
        {'id': 'collect', 'visible': false},
        {'id': 'library', 'visible': true},
        {'id': 'my', 'visible': true},
      ]);
      expect(decodeNavigationTabs(legacyWithHiddenCollect), const [
        NavigationTabPreference(id: 'bili', visible: true),
        NavigationTabPreference(id: 'popular', visible: true),
        NavigationTabPreference(id: 'collect', visible: false),
        NavigationTabPreference(id: 'library', visible: true),
        NavigationTabPreference(id: 'my', visible: true),
      ]);
    });

    test('preserves legacy custom order while dropping timeline and appending bili', () {
      final legacyCustom = jsonEncode([
        {'id': 'library', 'visible': true},
        {'id': 'popular', 'visible': true},
        {'id': 'timeline', 'visible': false},
        {'id': 'collect', 'visible': true},
        {'id': 'my', 'visible': true},
      ]);
      expect(decodeNavigationTabs(legacyCustom), const [
        NavigationTabPreference(id: 'library', visible: true),
        NavigationTabPreference(id: 'popular', visible: true),
        NavigationTabPreference(id: 'collect', visible: true),
        NavigationTabPreference(id: 'my', visible: true),
        NavigationTabPreference(id: 'bili', visible: true),
      ]);
    });

    test('ignores unknown and duplicate IDs and appends missing defaults as visible', () {
      final raw = jsonEncode([
        {'id': 'unknown_tab', 'visible': true},
        {'id': 'library', 'visible': true},
        {'id': 'popular', 'visible': false},
        {'id': 'library', 'visible': false},
        {'id': 'another_unknown', 'visible': false},
        {'id': 'my', 'visible': true},
      ]);

      final decoded = decodeNavigationTabs(raw);
      expect(decoded, const [
        NavigationTabPreference(id: 'library', visible: true),
        NavigationTabPreference(id: 'popular', visible: false),
        NavigationTabPreference(id: 'my', visible: true),
        NavigationTabPreference(id: 'bili', visible: true),
        NavigationTabPreference(id: 'collect', visible: true),
      ]);
    });

    test('sanitizes hiding the non-hideable my tab back to visible', () {
      final raw = jsonEncode([
        {'id': 'bili', 'visible': true},
        {'id': 'popular', 'visible': true},
        {'id': 'collect', 'visible': true},
        {'id': 'library', 'visible': true},
        {'id': 'my', 'visible': false},
      ]);

      final decoded = decodeNavigationTabs(raw);
      final myPref = decoded.firstWhere((pref) => pref.id == 'my');
      expect(myPref.visible, isTrue);
      expect(decoded, defaultNavigationTabPreferences);
    });

    test('enforces at least minVisibleNavigationTabs visible tabs when too many are hidden', () {
      final allHidden = jsonEncode([
        {'id': 'library', 'visible': false},
        {'id': 'collect', 'visible': false},
        {'id': 'bili', 'visible': false},
        {'id': 'popular', 'visible': false},
        {'id': 'my', 'visible': false},
      ]);

      final decodedAllHidden = decodeNavigationTabs(allHidden);
      expect(minVisibleNavigationTabs, 3);
      expect(
        decodedAllHidden.where((pref) => pref.visible).length,
        minVisibleNavigationTabs,
      );
      expect(
        decodedAllHidden.map((pref) => pref.id).toList(),
        ['library', 'collect', 'bili', 'popular', 'my'],
      );
      expect(
        decodedAllHidden.firstWhere((pref) => pref.id == 'my').visible,
        isTrue,
      );

      final twoVisible = jsonEncode([
        {'id': 'bili', 'visible': false},
        {'id': 'popular', 'visible': false},
        {'id': 'collect', 'visible': false},
        {'id': 'library', 'visible': true},
        {'id': 'my', 'visible': true},
      ]);

      final decodedTwoVisible = decodeNavigationTabs(twoVisible);
      expect(
        decodedTwoVisible.where((pref) => pref.visible).length,
        minVisibleNavigationTabs,
      );
      expect(
        decodedTwoVisible.firstWhere((pref) => pref.id == 'bili').visible,
        isTrue,
      );
      expect(
        decodedTwoVisible.firstWhere((pref) => pref.id == 'library').visible,
        isTrue,
      );
      expect(
        decodedTwoVisible.firstWhere((pref) => pref.id == 'my').visible,
        isTrue,
      );
    });
  });

  group('encodeNavigationTabs round-trip', () {
    test('round-trips default and customized preferences identically', () {
      expect(
        decodeNavigationTabs(encodeNavigationTabs(defaultNavigationTabPreferences)),
        defaultNavigationTabPreferences,
      );

      const custom = <NavigationTabPreference>[
        NavigationTabPreference(id: 'collect', visible: true),
        NavigationTabPreference(id: 'library', visible: true),
        NavigationTabPreference(id: 'bili', visible: false),
        NavigationTabPreference(id: 'popular', visible: true),
        NavigationTabPreference(id: 'my', visible: true),
      ];

      final encoded = encodeNavigationTabs(custom);
      final decoded = decodeNavigationTabs(encoded);
      expect(decoded, custom);
      expect(encodeNavigationTabs(decoded), encoded);
    });
  });

  group('resolveMenuRouteFromPreferences and startup route fallback', () {
    test('omits hidden tab and shifts subsequent tab indices accurately', () {
      const prefs = <NavigationTabPreference>[
        NavigationTabPreference(id: 'bili', visible: true),
        NavigationTabPreference(id: 'popular', visible: false),
        NavigationTabPreference(id: 'collect', visible: true),
        NavigationTabPreference(id: 'library', visible: true),
        NavigationTabPreference(id: 'my', visible: true),
      ];

      final activeMenu = resolveMenuRouteFromPreferences(prefs);
      expect(activeMenu.menuList.length, 4);
      expect(
        activeMenu.menuList.map((item) => item.id).toList(),
        ['bili', 'collect', 'library', 'my'],
      );
      expect(activeMenu.indexForPath('/tab/bili/'), 0);
      expect(activeMenu.indexForPath('/tab/collect/'), 1);
      expect(activeMenu.indexForPath('/tab/library/'), 2);
      expect(activeMenu.exactIndexForPath('/tab/library/'), 2);
      expect(activeMenu.indexForPath('/library'), 2);
      expect(activeMenu.indexForPath('/tab/my/'), 3);
      expect(activeMenu.exactIndexForPath('/tab/popular/'), isNull);
      expect(activeMenu.indexForPath('/tab/popular/'), 0);
      expect(activeMenu.exactIndexForPath('/tab/timeline/'), isNull);
      expect(activeMenu.pathForIndex(2), '/library');
      expect(activeMenu.fullPathForIndex(2), '/tab/library/');
    });

    test('resolveStartupRouteForMenu falls back to first visible tab when configured tab is hidden or removed', () {
      final activeMenu = resolveMenuRouteFromPreferences(const [
        NavigationTabPreference(id: 'bili', visible: true),
        NavigationTabPreference(id: 'popular', visible: false),
        NavigationTabPreference(id: 'collect', visible: true),
        NavigationTabPreference(id: 'library', visible: true),
        NavigationTabPreference(id: 'my', visible: true),
      ]);

      expect(
        resolveStartupRouteForMenu('/tab/timeline/', activeMenu),
        '/tab/bili/',
      );
      expect(
        resolveStartupRouteForMenu('/tab/popular/', activeMenu),
        '/tab/bili/',
      );
      expect(
        resolveStartupRouteForMenu('/tab/library/', activeMenu),
        '/tab/library/',
      );
      expect(
        resolveStartupRouteForMenu('/library', activeMenu),
        '/tab/library/',
      );
      expect(
        resolveStartupRouteForMenu('/bili', activeMenu),
        '/tab/bili/',
      );
      expect(
        resolveStartupRouteForMenu('/tab/unknown/', activeMenu),
        '/tab/bili/',
      );

      final reorderedMenu = resolveMenuRouteFromPreferences(const [
        NavigationTabPreference(id: 'library', visible: true),
        NavigationTabPreference(id: 'bili', visible: true),
        NavigationTabPreference(id: 'popular', visible: false),
        NavigationTabPreference(id: 'collect', visible: true),
        NavigationTabPreference(id: 'my', visible: true),
      ]);

      expect(
        resolveStartupRouteForMenu('/tab/timeline/', reorderedMenu),
        '/tab/library/',
      );
      expect(
        resolveStartupRouteForMenu('/tab/collect/', reorderedMenu),
        '/tab/collect/',
      );
    });
  });

  group('SettingsKeys.navigationTabs registration', () {
    test('is registered in SettingsKeys.all under interface group with expected metadata', () {
      expect(SettingsKeys.all, contains(SettingsKeys.navigationTabs));
      expect(
        SettingsKeys.byGroup(SettingGroup.interface),
        contains(SettingsKeys.navigationTabs),
      );
      expect(SettingsKeys.navigationTabs.group, SettingGroup.interface);
      expect(SettingsKeys.navigationTabs.name, 'navigationTabs');
      expect(SettingsKeys.navigationTabs.defaultValue, '');
    });
  });

  group('libraryPosterGridColumns breakpoints', () {
    test('returns 3 columns for content widths strictly below 376dp', () {
      expect(libraryPosterGridColumns(320 - 24), 3);
      expect(libraryPosterGridColumns(393 - 24), 3);
      expect(libraryPosterGridColumns(375.9), 3);
    });

    test('returns 4 columns for content widths in 376..576dp inclusive', () {
      expect(libraryPosterGridColumns(376), 4);
      expect(libraryPosterGridColumns(476), 4);
      expect(libraryPosterGridColumns(576), 4);
    });

    test('spreads wide layouts by target tile width instead of a fixed 5', () {
      expect(libraryPosterGridColumns(600.1 - 32), 4);
      expect(libraryPosterGridColumns(700), 4);
      expect(libraryPosterGridColumns(774 - 32), 4);
      expect(libraryPosterGridColumns(840), 5);
      expect(libraryPosterGridColumns(1024 - 32), 6);
      expect(libraryPosterGridColumns(1120), 7);
      expect(libraryPosterGridColumns(1600), 8, reason: 'hard upper bound');
    });

    test('LibraryPosterLayout centres content and caps it at 1120dp', () {
      final wide = LibraryPosterLayout.fromWidth(1920, wideInset: 16);
      expect(wide.contentWidth, libraryMaxContentWidth);
      expect(libraryMaxContentWidth, 1120);
      expect(wide.horizontalInset, (1920 - 1120) / 2);
      expect(wide.crossAxisCount, 7);

      final compact = LibraryPosterLayout.fromWidth(360, wideInset: 16);
      expect(compact.contentWidth, 336);
      expect(compact.horizontalInset, 12);
      expect(compact.crossAxisCount, 3);
    });
  });

  group('formatLocalPathTail and extractLocalVideoFormatBadge', () {
    test('formatLocalPathTail handles null, empty, deep, and short paths', () {
      expect(formatLocalPathTail(null), '系统文件');
      expect(formatLocalPathTail(''), '系统文件');
      expect(formatLocalPathTail('   '), '系统文件');

      expect(
        formatLocalPathTail('/storage/emulated/0/Anime/Frieren/ep01.mkv'),
        '…/Anime/Frieren',
      );
      expect(
        formatLocalPathTail('/media/videos/Anime/Frieren/ep02.mp4'),
        '…/Anime/Frieren',
      );

      expect(formatLocalPathTail('/Anime/Frieren/ep01.mkv'), 'Anime/Frieren');
      expect(formatLocalPathTail('Anime/Frieren/ep01.mkv'), 'Anime/Frieren');
      expect(formatLocalPathTail('/Anime/ep01.mkv'), 'Anime');
      expect(formatLocalPathTail('ep01.mkv'), 'ep01.mkv');
    });

    test('extractLocalVideoFormatBadge extracts uppercase format badges', () {
      expect(
        extractLocalVideoFormatBadge('/Anime/Frieren/ep01.mkv', 'Frieren EP01'),
        'MKV',
      );
      expect(
        extractLocalVideoFormatBadge('/Anime/Frieren/ep02.mp4', 'Frieren EP02'),
        'MP4',
      );
      expect(
        extractLocalVideoFormatBadge('/Anime/Frieren/ep03.ts', 'Frieren EP03'),
        'TS',
      );
      expect(
        extractLocalVideoFormatBadge('/Anime/Frieren/ep04.Mp4', 'Frieren EP04'),
        'MP4',
      );
      expect(
        extractLocalVideoFormatBadge(null, 'episode01.mkv'),
        'MKV',
      );
      expect(
        extractLocalVideoFormatBadge('   ', 'episode02.ts'),
        'TS',
      );
      expect(
        extractLocalVideoFormatBadge('/Anime/Frieren/ep01', 'Frieren EP01'),
        isNull,
      );
      expect(
        extractLocalVideoFormatBadge(
          '/Anime/Frieren/ep01.longext',
          'Frieren EP01',
        ),
        isNull,
      );
    });
  });
}
