import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';

import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/bean/settings/settings_search_highlight.dart';
import 'package:kazumi/bean/widget/content_section.dart';
import 'package:kazumi/bean/widget/split_list_row.dart';
import 'package:kazumi/pages/settings/player_settings.dart';
import 'package:kazumi/pages/settings/settings_search_index.dart';
import 'package:kazumi/utils/constants.dart';
import 'package:kazumi/utils/device.dart';

class _SettingsCategory {
  const _SettingsCategory({
    required this.label,
    required this.description,
    this.mobileDescription,
    required this.icon,
    required this.path,
  });

  final String label;
  final String description;
  final String? mobileDescription;
  final IconData icon;
  final String path;
}

class _SettingsGroup {
  const _SettingsGroup({required this.title, required this.categories});

  final String title;
  final List<_SettingsCategory> categories;
}

const List<_SettingsGroup> _settingsGroups = [
  _SettingsGroup(
    title: '播放',
    categories: [
      _SettingsCategory(
        label: '播放设置',
        description: '解码、渲染与播放行为',
        icon: Icons.display_settings_rounded,
        path: '/settings/player',
      ),
      _SettingsCategory(
        label: '弹幕设置',
        description: '弹幕来源与显示效果',
        icon: Icons.subtitles_rounded,
        path: '/settings/danmaku',
      ),
      _SettingsCategory(
        label: '弹幕服务凭据',
        description: '配置弹弹play 弹幕接口 AppId 与 AppSecret',
        icon: Icons.vpn_key_rounded,
        path: '/settings/dandan-credentials',
      ),
      _SettingsCategory(
        label: '操作设置',
        description: '播放器按键映射',
        icon: Icons.keyboard_rounded,
        path: '/settings/keyboard',
      ),
    ],
  ),
  _SettingsGroup(
    title: '资源',
    categories: [
      _SettingsCategory(
        label: '规则管理',
        description: '番剧资源规则',
        icon: Icons.extension_rounded,
        path: '/settings/plugin',
      ),
      _SettingsCategory(
        label: '下载设置',
        description: '并发数与弹幕缓存',
        icon: Icons.downloading_rounded,
        path: '/settings/download-settings',
      ),
      _SettingsCategory(
        label: 'Jellyfin 服务器',
        description: '配置局域网 Jellyfin 地址与账号',
        icon: Icons.live_tv_rounded,
        path: '/settings/jellyfin',
      ),
      _SettingsCategory(
        label: '漫画服务器',
        description: '配置 Komga / Kavita 自建漫画服务器',
        icon: Icons.library_books_rounded,
        path: '/settings/manga-servers',
      ),
      _SettingsCategory(
        label: 'NeoSekai 源',
        description: '配置 NeoSekai 公开漫画、小说与音声内容源',
        icon: Icons.public_rounded,
        path: '/settings/neosekai',
      ),
      _SettingsCategory(
        label: 'B 站',
        description: 'B 站扫码登录、清晰度上限、弹幕与首页直播入口',
        icon: Icons.ondemand_video_rounded,
        path: '/settings/bili',
      ),
    ],
  ),
  _SettingsGroup(
    title: '应用',
    categories: [
      _SettingsCategory(
        label: '外观设置',
        description: '主题、配色与字体',
        icon: Icons.palette_rounded,
        path: '/settings/theme',
      ),
      _SettingsCategory(
        label: '界面设置',
        description: '启动、窗口行为与展示信息',
        mobileDescription: '启动与展示信息',
        icon: Icons.pages_rounded,
        path: '/settings/interface',
      ),
      _SettingsCategory(
        label: '同步设置',
        description: '追番状态与多设备同步',
        icon: Icons.cloud_rounded,
        path: '/settings/sync',
      ),
      _SettingsCategory(
        label: '网络设置',
        description: '访问加速与代理',
        icon: Icons.language_rounded,
        path: '/settings/proxy',
      ),
      _SettingsCategory(
        label: '我的服务主机',
        description: '统一管理局域网 / Tailscale 主机，供四项服务自动派生',
        mobileDescription: '统一管理局域网 / Tailscale 主机',
        icon: Icons.dns_rounded,
        path: '/settings/service-hosts',
      ),
    ],
  ),
  _SettingsGroup(
    title: '其他',
    categories: [
      _SettingsCategory(
        label: '更新设置',
        description: '软件更新、更新源与自动检查',
        icon: Icons.update_rounded,
        path: '/settings/update',
      ),
      _SettingsCategory(
        label: '存储与日志',
        description: '图片缓存与错误日志',
        icon: Icons.storage_rounded,
        path: '/settings/storage',
      ),
      _SettingsCategory(
        label: '备份与恢复',
        description: '配置导出、恢复与自动快照回滚',
        icon: Icons.backup_rounded,
        path: '/settings/backup',
      ),
      _SettingsCategory(
        label: '关于',
        description: '版本与开源信息',
        icon: Icons.info_outline_rounded,
        path: '/settings/about',
      ),
    ],
  ),
];

String _normalizePath(String path) =>
    path.endsWith('/') ? path.substring(0, path.length - 1) : path;

bool _isWithinPath(String location, String path) =>
    location == path || location.startsWith('$path/');

String _categoryPath(String location) {
  if (location == '/settings') {
    return '/settings/player';
  }
  if (_isWithinPath(location, '/settings/bangumi') ||
      _isWithinPath(location, '/settings/webdav')) {
    return '/settings/sync';
  }
  for (final group in _settingsGroups) {
    for (final category in group.categories) {
      if (_isWithinPath(location, category.path)) {
        return category.path;
      }
    }
  }
  return location;
}

class _SettingsCategorySelected extends Notification {
  const _SettingsCategorySelected(this.path);

  final String path;
}

class _SettingsSearchResultSelected extends Notification {
  const _SettingsSearchResultSelected(this.entry);

  final SettingsSearchEntry entry;
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.location});

  final String location;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _outletKey = GlobalKey<RouterOutletState>();
  final SettingsSearchHighlightController _searchHighlight =
      SettingsSearchHighlightController();
  final TextEditingController _searchController = TextEditingController();
  Object? _categoryNavigation;
  late String _location = _normalizePath(widget.location);

  String get _selectedCategoryPath => _categoryPath(_location);
  bool get _isSecondaryRoute =>
      _location != '/settings' && _location != _selectedCategoryPath;

  @override
  void dispose() {
    _searchHighlight.dispose();
    _searchController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.location != widget.location) {
      _categoryNavigation = null;
      _location = _normalizePath(widget.location);
    }
  }

  void _replaceCategory(String path) {
    final outlet = _outletKey.currentState!;
    // Nested pushes leave _location unchanged, so check the stack as well.
    if (!outlet.canPop &&
        !_isSecondaryRoute &&
        _selectedCategoryPath == path) {
      return;
    }
    _categoryNavigation = null;
    outlet.navigate(path);
    setState(() => _location = _normalizePath(path));
  }

  Future<void> _pushCategory(String path) async {
    if (_categoryNavigation != null) return;
    final navigation = Object();
    final previousLocation = _location;
    _categoryNavigation = navigation;
    setState(() => _location = _normalizePath(path));
    await _outletKey.currentState!.push<void>(path);
    // Ignore completions from history replaced by a rail selection.
    if (!mounted || _categoryNavigation != navigation) return;
    setState(() {
      _categoryNavigation = null;
      _location = previousLocation;
    });
  }

  Future<void> _openSecondaryInWide(
    String categoryPath,
    String targetRoute,
  ) async {
    final outlet = _outletKey.currentState!;
    final navigation = Object();
    _categoryNavigation = navigation;
    outlet.navigate(categoryPath);
    setState(() => _location = _normalizePath(targetRoute));
    await outlet.push<void>(targetRoute);
    if (!mounted || _categoryNavigation != navigation) return;
    setState(() {
      _categoryNavigation = null;
      _location = _normalizePath(categoryPath);
    });
  }

  void _openSearchResult(SettingsSearchEntry entry, {required bool wide}) {
    final normalizedTarget = _normalizePath(entry.route);
    final normalizedCategory = _normalizePath(entry.categoryPath);
    if (wide) {
      if (normalizedTarget == normalizedCategory) {
        _replaceCategory(entry.route);
      } else {
        unawaited(_openSecondaryInWide(entry.categoryPath, entry.route));
      }
    } else {
      unawaited(_pushCategory(entry.route));
    }

    if (!entry.isPageEntry || entry.highlightLabel != null) {
      _searchHighlight.requestFocus(
        targetRoute: entry.route,
        targetLabel: entry.effectiveHighlightLabel,
        targetSectionTitle:
            entry.sectionTitle.isEmpty ? null : entry.sectionTitle,
      );
    } else {
      _searchHighlight.clear();
    }
  }

  void _goBack() {
    if (_outletKey.currentState?.maybePop() ?? false) return;
    _exitSettings();
  }

  void _exitSettings() {
    if (!context.maybePop()) context.navigate('/tab/my');
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final wide = constraints.maxWidth > LayoutBreakpoint.compact['width']! &&
          constraints.maxHeight >= LayoutBreakpoint.compact['height']!;
      return NavigatorPopHandler<Object?>(
        onPopWithResult: (_) => _goBack(),
        child: Scaffold(
          appBar: wide
              ? SysAppBar(
                  title: const Text('设置'),
                  leading: BackButton(onPressed: _exitSettings),
                )
              : null,
          body: SafeArea(
            top: false,
            bottom: false,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Keep the outlet at the same tree position on resize.
                wide
                    ? SizedBox(
                        width: 280,
                        child: _SettingsMenu(
                          wide: true,
                          selectedPath: _selectedCategoryPath,
                          searchController: _searchController,
                          onSelect: _replaceCategory,
                          onSelectSearchResult: (entry) =>
                              _openSearchResult(entry, wide: true),
                        ),
                      )
                    : const SizedBox.shrink(),
                Expanded(
                  child: SettingsPaneScope(
                    embedded: wide,
                    showBackButton: _isSecondaryRoute,
                    onBack: _goBack,
                    searchHighlight: _searchHighlight,
                    currentRoute: _location == '/settings'
                        ? '/settings/player'
                        : _location,
                    child: NotificationListener<Notification>(
                      onNotification: (notification) {
                        if (notification is _SettingsCategorySelected) {
                          _pushCategory(notification.path);
                          return true;
                        }
                        if (notification is _SettingsSearchResultSelected) {
                          _openSearchResult(notification.entry, wide: false);
                          return true;
                        }
                        return false;
                      },
                      child: Theme(
                        data: Theme.of(context).copyWith(
                          pageTransitionsTheme: settingsPageTransitionsTheme,
                        ),
                        child: RouterOutlet(key: _outletKey),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    });
  }
}

class SettingsIndexPage extends StatelessWidget {
  const SettingsIndexPage({super.key});

  @override
  Widget build(BuildContext context) {
    if (SettingsPaneScope.of(context)?.embedded ?? false) {
      return const PlayerSettingsPage();
    }
    return Scaffold(
      appBar: SysAppBar(
        title: const Text('设置'),
        leading: BackButton(onPressed: () {
          if (!context.maybePop()) context.navigate('/tab/my');
        }),
      ),
      body: _SettingsMenu(
        wide: false,
        onSelect: (path) => _SettingsCategorySelected(path).dispatch(context),
        onSelectSearchResult: (entry) =>
            _SettingsSearchResultSelected(entry).dispatch(context),
      ),
    );
  }
}

class _SettingsMenu extends StatefulWidget {
  const _SettingsMenu({
    required this.wide,
    this.selectedPath,
    this.searchController,
    required this.onSelect,
    required this.onSelectSearchResult,
  });

  final bool wide;
  final String? selectedPath;
  final TextEditingController? searchController;
  final ValueChanged<String> onSelect;
  final ValueChanged<SettingsSearchEntry> onSelectSearchResult;

  @override
  State<_SettingsMenu> createState() => _SettingsMenuState();
}

class _SettingsMenuState extends State<_SettingsMenu> {
  TextEditingController? _ownedController;

  TextEditingController get _controller =>
      widget.searchController ?? (_ownedController ??= TextEditingController());

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onQueryChanged);
  }

  @override
  void didUpdateWidget(covariant _SettingsMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.searchController != widget.searchController) {
      (oldWidget.searchController ?? _ownedController)
          ?.removeListener(_onQueryChanged);
      _controller.addListener(_onQueryChanged);
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onQueryChanged);
    _ownedController?.dispose();
    super.dispose();
  }

  void _onQueryChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _clearQuery() {
    _controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    final bottomPadding = MediaQuery.paddingOf(context).bottom;
    final desktop = isDesktop();
    final query = _controller.text.trim();
    final isSearching = query.isNotEmpty;
    final results =
        isSearching ? searchSettings(query) : const <SettingsSearchResult>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: widget.wide
              ? const EdgeInsets.fromLTRB(12, 8, 12, 8)
              : const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: _SettingsSearchField(
            controller: _controller,
            hasQuery: isSearching,
            onClear: _clearQuery,
          ),
        ),
        Expanded(
          child: ScrollConfiguration(
            behavior:
                ScrollConfiguration.of(context).copyWith(scrollbars: false),
            child: isSearching
                ? _SettingsSearchResultsView(
                    query: query,
                    results: results,
                    wide: widget.wide,
                    bottomPadding: bottomPadding,
                    onSelect: widget.onSelectSearchResult,
                    onClear: _clearQuery,
                  )
                : ListView(
                    padding: widget.wide
                        ? EdgeInsets.fromLTRB(4, 0, 0, 12 + bottomPadding)
                        : EdgeInsets.fromLTRB(16, 8, 16, 24 + bottomPadding),
                    children: [
                      for (var i = 0; i < _settingsGroups.length; i++)
                        if (widget.wide) ...[
                          Padding(
                            padding: const EdgeInsets.fromLTRB(28, 16, 28, 8),
                            child:
                                SectionHeader(title: Text(_settingsGroups[i].title)),
                          ),
                          for (final category in _settingsGroups[i].categories)
                            _RailDestination(
                              category: category,
                              selected: widget.selectedPath == category.path,
                              onTap: () => widget.onSelect(category.path),
                            ),
                        ] else
                          Padding(
                            padding: EdgeInsets.only(top: i == 0 ? 0 : 16),
                            child: ContentSection.group(
                              title: _settingsGroups[i].title,
                              children: [
                                for (final category
                                    in _settingsGroups[i].categories)
                                  SettingsCategoryTile(
                                    icon: category.icon,
                                    title: category.label,
                                    description: desktop
                                        ? category.description
                                        : (category.mobileDescription ??
                                            category.description),
                                    onTap: () => widget.onSelect(category.path),
                                  ),
                              ],
                            ),
                          ),
                    ],
                  ),
          ),
        ),
      ],
    );
  }
}

class _SettingsSearchField extends StatelessWidget {
  const _SettingsSearchField({
    required this.controller,
    required this.hasQuery,
    required this.onClear,
  });

  final TextEditingController controller;
  final bool hasQuery;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return TextField(
      key: const ValueKey<String>('settings_search_input'),
      controller: controller,
      textInputAction: TextInputAction.search,
      style: textTheme.bodyMedium,
      decoration: InputDecoration(
        hintText: '搜索设置、英文或拼音…',
        hintStyle: textTheme.bodyMedium?.copyWith(
          color: colorScheme.onSurfaceVariant,
        ),
        prefixIcon: Icon(
          Icons.search_rounded,
          size: 20,
          color: colorScheme.onSurfaceVariant,
        ),
        suffixIcon: hasQuery
            ? IconButton(
                tooltip: '清空搜索',
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: onClear,
              )
            : null,
        filled: true,
        fillColor: colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: BorderSide.none,
        ),
      ),
    );
  }
}

class _SettingsSearchResultsView extends StatelessWidget {
  const _SettingsSearchResultsView({
    required this.query,
    required this.results,
    required this.wide,
    required this.bottomPadding,
    required this.onSelect,
    required this.onClear,
  });

  final String query;
  final List<SettingsSearchResult> results;
  final bool wide;
  final double bottomPadding;
  final ValueChanged<SettingsSearchEntry> onSelect;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    if (results.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.search_off_rounded,
                size: 40,
                color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
              ),
              const SizedBox(height: 12),
              Text(
                '未找到与「$query」相关的设置项',
                textAlign: TextAlign.center,
                style: textTheme.titleSmall?.copyWith(
                  color: colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '试试其他关键词、英文名或拼音首字母（如 yl、dm、proxy）',
                textAlign: TextAlign.center,
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              TextButton(
                onPressed: onClear,
                child: const Text('清空搜索'),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.separated(
      padding: wide
          ? EdgeInsets.fromLTRB(12, 4, 12, 16 + bottomPadding)
          : EdgeInsets.fromLTRB(16, 4, 16, 24 + bottomPadding),
      itemCount: results.length,
      separatorBuilder: (_, _) => const SizedBox(height: splitListRowGap),
      itemBuilder: (context, index) {
        final entry = results[index].entry;
        return SplitListRow(
          first: index == 0,
          last: index == results.length - 1,
          onTap: () => onSelect(entry),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Icon(
                  entry.icon,
                  size: 20,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        entry.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurface,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        entry.breadcrumb,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.labelSmall?.copyWith(
                          color: colorScheme.primary,
                        ),
                      ),
                      if (entry.description.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          entry.description,
                          maxLines: wide ? 1 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _RailDestination extends StatelessWidget {
  const _RailDestination({
    required this.category,
    required this.selected,
    required this.onTap,
  });

  final _SettingsCategory category;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final foreground = selected
        ? colorScheme.onSecondaryContainer
        : colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      child: Material(
        color: selected ? colorScheme.secondaryContainer : Colors.transparent,
        borderRadius: BorderRadius.circular(28),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            height: 56,
            child: Row(
              children: [
                const SizedBox(width: 16),
                Icon(category.icon, size: 24, color: foreground),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    category.label,
                    style: textTheme.labelLarge?.copyWith(color: foreground),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
