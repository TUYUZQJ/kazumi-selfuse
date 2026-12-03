import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/pages/router.dart';

class NavigationSettingsPage extends StatefulWidget {
  const NavigationSettingsPage({super.key});

  @override
  State<NavigationSettingsPage> createState() => _NavigationSettingsPageState();
}

class _NavigationSettingsPageState extends State<NavigationSettingsPage> {
  late List<NavigationTabPreference> _items;

  @override
  void initState() {
    super.initState();
    _items = List<NavigationTabPreference>.from(loadNavigationTabPreferences());
  }

  int get _visibleCount => _items.where((pref) => pref.visible).length;

  bool get _isDefault => isDefaultNavigationTabs(_items);

  void _resetToDefault() {
    setState(() {
      _items = List<NavigationTabPreference>.from(
        defaultNavigationTabPreferences,
      );
    });
    unawaited(resetNavigationTabPreferences());
    KazumiDialog.showToast(
      context: context,
      message: '已恢复默认导航栏配置',
    );
  }

  void _handleReorderItem(int oldIndex, int newIndex) {
    if (oldIndex == newIndex ||
        oldIndex < 0 ||
        oldIndex >= _items.length ||
        newIndex < 0 ||
        newIndex >= _items.length) {
      return;
    }
    setState(() {
      final moved = _items.removeAt(oldIndex);
      _items.insert(newIndex, moved);
    });
    unawaited(saveNavigationTabPreferences(_items));
  }

  void _toggleVisibility(int index, bool nextVisible) {
    final pref = _items[index];
    final item = menu.itemForId(pref.id);
    if (item == null) {
      return;
    }
    if (!item.canHide) {
      KazumiDialog.showToast(
        context: context,
        message: '「${item.label}」包含设置入口，不可隐藏',
      );
      return;
    }
    if (!nextVisible && _visibleCount <= minVisibleNavigationTabs) {
      KazumiDialog.showToast(
        context: context,
        message: '至少需要保留 $minVisibleNavigationTabs 个可见标签',
      );
      return;
    }
    if (pref.visible == nextVisible) {
      return;
    }
    setState(() {
      _items[index] = pref.copyWith(visible: nextVisible);
    });
    unawaited(saveNavigationTabPreferences(_items));
  }

  Widget _buildProxyDecorator(
    Widget child,
    int index,
    Animation<double> animation,
  ) {
    return AnimatedBuilder(
      animation: animation,
      builder: (context, child) {
        final progress = Curves.easeInOut.transform(animation.value);
        return _DragProxyStyle(
          progress: progress,
          child: Material(
            type: MaterialType.transparency,
            child: child,
          ),
        );
      },
      child: child,
    );
  }

  Widget _buildHeader(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final visibleItems = <MenuRouteItem>[
      for (final pref in _items)
        if (pref.visible) ?menu.itemForId(pref.id),
    ];

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '已显示 $_visibleCount / ${_items.length} 个标签',
                style: textTheme.titleSmall?.copyWith(
                  color: colors.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '长按或拖动右侧手柄调整顺序，至少保留 $minVisibleNavigationTabs 个',
                style: textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              if (visibleItems.isNotEmpty) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final item in visibleItems)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: colors.secondaryContainer,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              item.selectedIcon,
                              size: 15,
                              color: colors.onSecondaryContainer,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              item.label,
                              style: textTheme.labelMedium?.copyWith(
                                color: colors.onSecondaryContainer,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomPadding = MediaQuery.paddingOf(context).bottom;

    return SettingsDetailScaffold(
      title: const Text('导航栏'),
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: TextButton(
            onPressed: _isDefault ? null : _resetToDefault,
            child: const Text('恢复默认'),
          ),
        ),
      ],
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1000),
          child: ReorderableListView.builder(
            header: _buildHeader(context),
            padding: EdgeInsets.fromLTRB(16, 12, 16, 24 + bottomPadding),
            buildDefaultDragHandles: false,
            onReorderItem: _handleReorderItem,
            proxyDecorator: _buildProxyDecorator,
            itemCount: _items.length,
            itemBuilder: (context, index) {
              final pref = _items[index];
              final item = menu.itemForId(pref.id)!;
              return ReorderableDelayedDragStartListener(
                key: ValueKey('nav-tab-${pref.id}'),
                index: index,
                child: _NavigationTabCard(
                  index: index,
                  item: item,
                  visible: pref.visible,
                  onToggleVisibility: (value) => _toggleVisibility(index, value),
                  onLockedTap: () => KazumiDialog.showToast(
                    context: context,
                    message: '「${item.label}」包含设置入口，不可隐藏',
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _DragProxyStyle extends InheritedWidget {
  const _DragProxyStyle({
    required this.progress,
    required super.child,
  });

  final double progress;

  static double progressOf(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<_DragProxyStyle>()
            ?.progress ??
        0.0;
  }

  @override
  bool updateShouldNotify(_DragProxyStyle oldWidget) {
    return progress != oldWidget.progress;
  }
}

class _NavigationTabCard extends StatelessWidget {
  const _NavigationTabCard({
    required this.index,
    required this.item,
    required this.visible,
    required this.onToggleVisibility,
    required this.onLockedTap,
  });

  final int index;
  final MenuRouteItem item;
  final bool visible;
  final ValueChanged<bool> onToggleVisibility;
  final VoidCallback onLockedTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final dragProgress = _DragProxyStyle.progressOf(context);
    final elevation = lerpDouble(0, 4, dragProgress) ?? 0;
    final cardColor = dragProgress == 0
        ? colors.surfaceContainerLow
        : Color.lerp(
            colors.surfaceContainerLow,
            colors.surfaceContainerHigh,
            dragProgress,
          )!;

    final subtitle = !item.canHide
        ? '包含设置入口，始终显示'
        : visible
            ? '已在导航栏显示'
            : '已隐藏';

    final Widget visibilitySwitch = !item.canHide
        ? GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onLockedTap,
            child: const Switch(
              value: true,
              onChanged: null,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          )
        : Switch(
            value: visible,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            onChanged: onToggleVisibility,
          );

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        elevation: elevation,
        shadowColor: colors.shadow,
        color: cardColor,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: visible
                      ? colors.secondaryContainer
                      : colors.surfaceContainerHighest,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  visible ? item.selectedIcon : item.icon,
                  size: 20,
                  color: visible
                      ? colors.onSecondaryContainer
                      : colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      item.label,
                      style: textTheme.bodyLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: visible
                            ? colors.onSurface
                            : colors.onSurface.withValues(alpha: 0.6),
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              visibilitySwitch,
              const SizedBox(width: 4),
              ReorderableDragStartListener(
                index: index,
                child: Tooltip(
                  message: '拖动排序',
                  child: MouseRegion(
                    cursor: SystemMouseCursors.grab,
                    child: SizedBox(
                      width: 40,
                      height: 48,
                      child: Icon(
                        Icons.drag_handle_rounded,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
