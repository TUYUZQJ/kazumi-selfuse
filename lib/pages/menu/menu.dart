import 'dart:async';
import 'dart:ui' show SemanticsRole;

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter/services.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/widget/embedded_native_control_area.dart';
import 'package:kazumi/navigation.dart';
import 'package:kazumi/pages/menu/route_visibility.dart';
import 'package:kazumi/pages/menu/tab_swipe_bridge.dart';
import 'package:kazumi/pages/router.dart';
import 'package:kazumi/services/storage/feature_flags.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/constants.dart';

/// 供 [ScaffoldMenu] 在启用左右滑动切换时按标签构建页面内容。
typedef TabPageBuilder = Widget Function(
  BuildContext context,
  MenuRouteItem item,
);

class ScaffoldMenu extends StatefulWidget {
  const ScaffoldMenu({
    super.key,
    required this.location,
    this.tabPageBuilder,
  });

  final String location;
  final TabPageBuilder? tabPageBuilder;

  /// Lets shortcuts inside the outlet use the same tab transition and selection
  /// state as the bottom bar / navigation rail.
  static void selectDestination(BuildContext context, int index) {
    final shell = context.findAncestorStateOfType<_ScaffoldMenu>();
    if (shell != null) {
      shell._selectDestination(index);
    } else {
      final active = resolveActiveMenuRoute();
      context.navigate(active.fullPathForIndex(index));
    }
  }

  /// Navigates to a tab by route path (e.g. `'/timeline'`), respecting custom
  /// tab ordering and visibility. If the target tab is hidden, pushes its
  /// standalone route on the root navigator instead of mutating the tab outlet
  /// out of sync with [_selectedIndex].
  static void selectPath(BuildContext context, String path) {
    final shell = context.findAncestorStateOfType<_ScaffoldMenu>();
    final trimmed = path.trim();
    final barePath = trimmed.startsWith('/tab/')
        ? trimmed.substring('/tab'.length)
        : (trimmed.startsWith('/') ? trimmed : '/$trimmed');
    final standalonePath = barePath.endsWith('/') ? barePath : '$barePath/';
    final tabPath = '/tab$standalonePath';
    if (shell != null) {
      final exact = shell._activeMenu.exactIndexForPath(path);
      if (exact != null) {
        shell._selectDestination(exact);
      } else {
        context.pushNamed(standalonePath);
      }
    } else if (resolveActiveMenuRoute().containsPath(path)) {
      context.navigate(tabPath);
    } else {
      context.pushNamed(standalonePath);
    }
  }

  @override
  State<ScaffoldMenu> createState() => _ScaffoldMenu();
}

class _ScaffoldMenu extends State<ScaffoldMenu> with RouteAware {
  final _outletKey = GlobalKey<RouterOutletState>();
  final _swipeViewportKey = GlobalKey();
  late MenuRoute _activeMenu = resolveActiveMenuRoute();
  late String _currentLocation = widget.location;
  late int _selectedIndex = _activeMenu.indexForPath(widget.location);
  late bool _swipeEnabled =
      GStorage.tryGetSetting(SettingsKeys.navigationSwipe);
  PageController? _pageController;
  int? _animatingTargetIndex;
  bool _pendingPageSync = false;
  final Set<String> _mountedSwipeTabIds = <String>{};
  final Map<String, Widget> _cachedSwipeTabWidgets = <String, Widget>{};
  StreamSubscription<void>? _navSettingsSub;
  DateTime? _lastExitPromptAt;

  /// The shell sits at the bottom of the root stack and stays mounted while
  /// other pages cover it, so it publishes that state for its subtree.
  bool _isCovered = false;

  bool get _useSwipePages => _swipeEnabled && widget.tabPageBuilder != null;

  PageController _ensurePageController() {
    final safeIndex = _selectedIndex.clamp(0, _activeMenu.menuList.length - 1);
    return _pageController ??= PageController(initialPage: safeIndex);
  }

  void _disposePageControllerDeferred(PageController? controller) {
    if (controller == null) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      controller.dispose();
    });
  }

  void _reconcilePageSelection() {
    if (!mounted || !_useSwipePages) {
      return;
    }
    final activeController = _pageController;
    if (activeController == null ||
        activeController.positions.length != 1 ||
        !activeController.position.hasPixels) {
      return;
    }
    final page = activeController.page;
    if (page == null) {
      return;
    }
    final settledIndex = page.round().clamp(0, _activeMenu.menuList.length - 1);
    final settledPath = _activeMenu.fullPathForIndex(settledIndex);
    if (settledIndex != _selectedIndex || _currentLocation != settledPath) {
      setState(() {
        _selectedIndex = settledIndex;
        _currentLocation = settledPath;
      });
    }
  }

  void _scheduleSyncPageController() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_useSwipePages) {
        _pendingPageSync = false;
        return;
      }
      var didJump = false;
      final activeController = _pageController;
      if (activeController != null && activeController.positions.length == 1) {
        final target = _selectedIndex.clamp(0, _activeMenu.menuList.length - 1);
        final currentPage = activeController.page;
        final needsJump =
            currentPage == null ||
            (currentPage - target).abs() > 1e-4 ||
            activeController.position.isScrollingNotifier.value;
        if (needsJump) {
          activeController.jumpToPage(target);
          didJump = true;
        }
      }
      if (_pendingPageSync) {
        if (didJump) {
          // 等待 jumpToPage 触发下一帧布局回收旧索引占位后，再解除同步锁，
          // 防止旧索引上的未访问重页面在回收前被 build 实例化。
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || !_pendingPageSync) {
              return;
            }
            setState(() {
              _pendingPageSync = false;
            });
          });
        } else {
          setState(() {
            _pendingPageSync = false;
          });
        }
      }
    });
  }

  @override
  void initState() {
    super.initState();
    if (_useSwipePages) {
      _ensurePageController();
    }
    _navSettingsSub = GStorage.tryWatchSettings([
      SettingsKeys.navigationTabs,
      SettingsKeys.navigationSwipe,
    ]).listen((_) => _onNavigationSettingsChanged());
    if (_activeMenu.exactIndexForPath(_currentLocation) == null) {
      _scheduleFallbackToFirstTab();
    }
  }

  @override
  void didUpdateWidget(covariant ScaffoldMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tabPageBuilder != widget.tabPageBuilder) {
      _cachedSwipeTabWidgets.clear();
      if (_useSwipePages) {
        _ensurePageController();
      } else {
        final oldController = _pageController;
        _pageController = null;
        _animatingTargetIndex = null;
        _pendingPageSync = false;
        _mountedSwipeTabIds.clear();
        _disposePageControllerDeferred(oldController);
      }
    }
    if (oldWidget.location != widget.location) {
      _animatingTargetIndex = null;
      _currentLocation = widget.location;
      final exact = _activeMenu.exactIndexForPath(widget.location);
      if (exact != null) {
        _selectedIndex = exact;
        if (_useSwipePages) {
          _scheduleSyncPageController();
        }
      } else {
        _selectedIndex = 0;
        _scheduleFallbackToFirstTab();
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute<void>) {
      rootRouteObserver.subscribe(this, route);
    }
  }

  @override
  void dispose() {
    _navSettingsSub?.cancel();
    _pageController?.dispose();
    _pageController = null;
    rootRouteObserver.unsubscribe(this);
    super.dispose();
  }

  void _scheduleFallbackToFirstTab() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      if (_activeMenu.exactIndexForPath(_currentLocation) != null) {
        return;
      }
      final fallbackPath = _activeMenu.fullPathForIndex(0);
      if (_useSwipePages) {
        _scheduleSyncPageController();
      } else {
        _outletKey.currentState?.navigate(fallbackPath);
      }
      setState(() {
        _selectedIndex = 0;
        _currentLocation = fallbackPath;
      });
    });
  }

  void _onNavigationSettingsChanged() {
    if (!mounted) {
      return;
    }
    final nextMenu = resolveActiveMenuRoute();
    final nextSwipe = GStorage.tryGetSetting(SettingsKeys.navigationSwipe);
    final wasUsingSwipe = _useSwipePages;
    final willUseSwipe = nextSwipe && widget.tabPageBuilder != null;
    final nextIndex = nextMenu.exactIndexForPath(_currentLocation);
    final targetIndex = nextIndex ?? 0;
    final targetPath = nextIndex != null
        ? _currentLocation
        : nextMenu.fullPathForIndex(0);

    _animatingTargetIndex = null;
    PageController? controllerToDispose;
    if (wasUsingSwipe && !willUseSwipe) {
      controllerToDispose = _pageController;
      _pageController = null;
      _pendingPageSync = false;
      _mountedSwipeTabIds.clear();
      _cachedSwipeTabWidgets.clear();
    } else if (!wasUsingSwipe && willUseSwipe) {
      _pageController = PageController(initialPage: targetIndex);
      _pendingPageSync = false;
    } else if (wasUsingSwipe && willUseSwipe) {
      // 标签增删/重排时延后一帧跳转 PageController，期间避免在旧偏移位误建未访问的重页面。
      _pendingPageSync = true;
      final activeIds = nextMenu.menuList.map((item) => item.id).toSet();
      _mountedSwipeTabIds.removeWhere((id) => !activeIds.contains(id));
      _cachedSwipeTabWidgets.removeWhere((id, _) => !activeIds.contains(id));
    }

    setState(() {
      _activeMenu = nextMenu;
      _swipeEnabled = nextSwipe;
      _selectedIndex = targetIndex;
      _currentLocation = targetPath;
    });
    _disposePageControllerDeferred(controllerToDispose);

    if (willUseSwipe) {
      // 延后到下一帧同步 PageController，确保 PageView 已按新的 childCount 与
      // maxScrollExtent 完成布局，避免增删/重排标签后 jumpToPage 越界回弹。
      _scheduleSyncPageController();
    } else if (wasUsingSwipe || nextIndex == null) {
      // 从滑屏模式切回 RouterOutlet 或当前标签被隐藏时，同步 RouterOutlet 路由。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _useSwipePages) {
          return;
        }
        _outletKey.currentState?.navigate(_currentLocation);
      });
    }
  }

  @override
  void didPushNext() => _setCovered(true);

  @override
  void didPopNext() => _setCovered(false);

  void _setCovered(bool value) {
    if (!mounted || _isCovered == value) {
      return;
    }
    setState(() => _isCovered = value);
  }

  void _onSwipePageChanged(int index) {
    if (index < 0 || index >= _activeMenu.menuList.length) {
      return;
    }
    if (_animatingTargetIndex != null && index != _animatingTargetIndex) {
      return;
    }
    final targetPath = _activeMenu.fullPathForIndex(index);
    if (index == _selectedIndex && _currentLocation == targetPath) {
      return;
    }
    _lastExitPromptAt = null;
    setState(() {
      _selectedIndex = index;
      _currentLocation = targetPath;
    });
  }

  void _selectDestination(int index) {
    _lastExitPromptAt = null;
    if (index < 0 || index >= _activeMenu.menuList.length) {
      return;
    }

    // 从全屏页面（如 NeoSekai 作品详情、阅读器）返回后，根导航栈里可能残留
    // 路由，导致 RouterOutlet 的实际显示与 _selectedIndex 不一致：底栏指示器
    // 有动画但内容不切换。切 Tab 前先把残留路由清干净。
    final rootNavigator = Navigator.of(context);
    if (rootNavigator.canPop()) {
      rootNavigator.popUntil((route) => route.isFirst);
    }

    final targetPath = _activeMenu.fullPathForIndex(index);
    if (_useSwipePages) {
      final previousIndex = _selectedIndex;
      final controller = _ensurePageController();
      setState(() {
        _selectedIndex = index;
        _currentLocation = targetPath;
      });
      if (controller.hasClients) {
        final disableAnimations = MediaQuery.disableAnimationsOf(context);
        // 相邻 Tab 使用平滑滑动过渡；跨多页点击直接跳转，避免把中间未访问的重页面全部初始化。
        if (!disableAnimations && (index - previousIndex).abs() == 1) {
          _animatingTargetIndex = index;
          unawaited(
            controller
                .animateToPage(
                  index,
                  duration: const Duration(milliseconds: 240),
                  curve: Curves.easeOutCubic,
                )
                .whenComplete(() {
                  if (!mounted) {
                    return;
                  }
                  if (_animatingTargetIndex == index) {
                    _animatingTargetIndex = null;
                    if (controller.positions.length == 1 &&
                        !controller.position.isScrollingNotifier.value) {
                      _reconcilePageSelection();
                    }
                  }
                }),
          );
        } else {
          _animatingTargetIndex = null;
          controller.jumpToPage(index);
        }
      }
      return;
    }

    final outlet = _outletKey.currentState;
    if (outlet == null) return;

    outlet.navigate(targetPath);
    setState(() {
      _selectedIndex = index;
      _currentLocation = targetPath;
    });
  }

  void _handleSystemBack(BuildContext context) {
    if (_outletKey.currentState?.maybePop() ?? false) {
      _lastExitPromptAt = null;
      return;
    }

    if (_selectedIndex != 0) {
      _selectDestination(0);
      return;
    }

    final now = DateTime.now();
    final lastPromptAt = _lastExitPromptAt;
    if (lastPromptAt == null ||
        now.difference(lastPromptAt) > const Duration(seconds: 2)) {
      _lastExitPromptAt = now;
      KazumiDialog.showToast(message: '再按一次退出应用', context: context);
      return;
    }

    _lastExitPromptAt = null;
    SystemNavigator.pop();
  }

  static const _homeBackground = Color(0xFF101827);
  static const _homePanel = Color(0xFF1B2737);
  static const _homeIndicator = Color(0xFF2A384A);
  static const _homeAccent = Color(0xFFFFB66B);
  static const _homeMuted = Color(0xFF9BA9B7);

  @override
  Widget build(BuildContext context) {
    return MultiFeatureFlagBuilder(
      featureKeys: const [
        SettingsKeys.featureNewHome,
        SettingsKeys.featureCapsuleAppBar,
      ],
      builder: (context) {
        final newHome = FeatureFlags.newHome;
        final capsule = FeatureFlags.capsuleAppBar;
        final safeIndex = _selectedIndex.clamp(
          0,
          _activeMenu.menuList.length - 1,
        );
        final onNewHome =
            newHome && _activeMenu.pathForIndex(safeIndex) == '/popular';
        return RouteVisibility(
          isCovered: _isCovered,
          child: PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) {
                _handleSystemBack(context);
              }
            },
            child: LayoutBuilder(
              builder: (context, constraints) {
                return OrientationBuilder(
                  builder: (context, orientation) {
                    final useSideMenu =
                        orientation == Orientation.landscape &&
                        constraints.maxWidth >=
                            LayoutBreakpoint.compact['width']!;
                    return useSideMenu
                        ? _sideMenu(
                            context,
                            safeIndex,
                            constraints,
                            capsule: capsule,
                            onNewHome: onNewHome,
                          )
                        : _bottomMenu(
                            context,
                            safeIndex,
                            capsule: capsule,
                            onNewHome: onNewHome,
                          );
                  },
                );
              },
            ),
          ),
        );
      },
    );
  }

  Widget _outlet(
    BuildContext context, {
    BorderRadius? borderRadius,
    bool allowSwipeGesture = true,
  }) {
    final Widget child = _useSwipePages
        ? _buildSwipeViewport(context, allowSwipeGesture: allowSwipeGesture)
        : NotificationListener<NavigationNotification>(
            // A non-poppable outlet must not override the shell's PopScope state.
            onNotification: (notification) => !notification.canHandlePop,
            child: RouterOutlet(key: _outletKey),
          );
    if (borderRadius == null) {
      return child;
    }
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.primaryContainer,
        borderRadius: borderRadius,
      ),
      child: ClipRRect(borderRadius: borderRadius, child: child),
    );
  }

  Widget _buildSwipeViewport(
    BuildContext context, {
    required bool allowSwipeGesture,
  }) {
    final controller = _ensurePageController();
    final items = _activeMenu.menuList;
    final safeIndex = _selectedIndex.clamp(0, items.length - 1);
    final pageBuilder = widget.tabPageBuilder!;

    final pageView = NotificationListener<ScrollEndNotification>(
      onNotification: (notification) {
        if (notification.depth == 0) {
          _animatingTargetIndex = null;
          _reconcilePageSelection();
        }
        return false;
      },
      child: PageView.custom(
        controller: controller,
        physics: allowSwipeGesture
            ? const ClampingScrollPhysics()
            : const NeverScrollableScrollPhysics(),
        onPageChanged: _onSwipePageChanged,
        childrenDelegate: SliverChildBuilderDelegate(
          (context, index) {
            final item = items[index];
            final isActiveTab = index == safeIndex;
            if (_pendingPageSync &&
                !isActiveTab &&
                !_mountedSwipeTabIds.contains(item.id)) {
              return SizedBox.shrink(
                key: ValueKey<String>('nav-tab-placeholder-${item.id}'),
              );
            }
            _mountedSwipeTabIds.add(item.id);
            // 缓存已构建的标签页 Widget 实例，避免切换标签或覆盖路由触发 setState 时
            // 级联重建所有已挂载的常驻标签子树。
            final tabChild = _cachedSwipeTabWidgets.putIfAbsent(
              item.id,
              () => pageBuilder(context, item),
            );
            return _KeepAliveTabPage(
              key: ValueKey<String>('nav-tab-page-${item.id}'),
              isCovered: _isCovered || !isActiveTab,
              isActiveTab: isActiveTab,
              child: tabChild,
            );
          },
          childCount: items.length,
          findChildIndexCallback: (key) {
            if (key is ValueKey<String>) {
              if (key.value.startsWith('nav-tab-page-')) {
                final id = key.value.substring('nav-tab-page-'.length);
                final idx = items.indexWhere((item) => item.id == id);
                return idx >= 0 ? idx : null;
              }
              if (key.value.startsWith('nav-tab-placeholder-')) {
                final id = key.value.substring('nav-tab-placeholder-'.length);
                final idx = items.indexWhere((item) => item.id == id);
                return idx >= 0 ? idx : null;
              }
            }
            return null;
          },
        ),
      ),
    );

    return KeyedSubtree(
      key: _swipeViewportKey,
      child: TabSwipeHost(
        controller: controller,
        pageCount: items.length,
        enabled: allowSwipeGesture,
        // 采用 ClampingScrollPhysics：首尾页不循环越界，与内层横向 Scrollable
        // 通过 GestureArena 协作（内层优先），全屏内层 TabBarView 仅在首尾边界交接。
        child: pageView,
      ),
    );
  }

  Widget _capsule(
    BuildContext context,
    Widget child, {
    required bool onNewHome,
  }) => Material(
    color: onNewHome
        ? _homePanel
        : Theme.of(context).colorScheme.surfaceContainerHigh,
    borderRadius: BorderRadius.circular(28),
    clipBehavior: Clip.antiAlias,
    child: child,
  );

  Widget _bottomDestinations(int selectedIndex, {required bool onNewHome}) {
    final items = _activeMenu.menuList;
    final count = items.length;
    final safeIndex = selectedIndex.clamp(0, count - 1);
    final height =
        40 +
        MediaQuery.textScalerOf(context).scale(12).clamp(16.0, double.infinity);
    return SizedBox(
      height: height,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth / count;
          final rtl = Directionality.of(context) == TextDirection.rtl;
          final position = (rtl ? count - 1 - safeIndex : safeIndex).toDouble();
          return TweenAnimationBuilder<Rect>(
            tween: _ElasticIndicatorTween(
              end: Rect.fromLTWH(position, 0, 1, 1),
            ),
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : kTabScrollDuration,
            builder: (context, bounds, child) => Stack(
              fit: StackFit.expand,
              children: [
                Positioned(
                  left: bounds.left * width,
                  width: bounds.width * width,
                  top: 0,
                  bottom: 0,
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: onNewHome
                          ? _homeIndicator
                          : Theme.of(context).colorScheme.secondaryContainer,
                      shape: const StadiumBorder(),
                    ),
                  ),
                ),
                child!,
              ],
            ),
            child: Semantics(
              role: SemanticsRole.tabBar,
              container: true,
              explicitChildNodes: true,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < count; i++)
                    Expanded(
                      child: _bottomDestination(
                        i,
                        safeIndex,
                        onNewHome: onNewHome,
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _bottomDestination(
    int index,
    int selectedIndex, {
    required bool onNewHome,
  }) {
    final items = _activeMenu.menuList;
    final destination = items[index];
    final selected = index == selectedIndex;
    final positionLabel = MaterialLocalizations.of(
      context,
    ).tabLabel(tabIndex: index + 1, tabCount: items.length);
    final colors = Theme.of(context).colorScheme;
    final foreground = onNewHome
        ? (selected ? _homeAccent : _homeMuted)
        : (selected ? colors.onSecondaryContainer : colors.onSurfaceVariant);
    final icon = Icon(
      selected ? destination.selectedIcon : destination.icon,
      color: foreground,
      size: 24,
    );
    final label = Padding(
      padding: const EdgeInsets.only(top: 2),
      child: ExcludeSemantics(
        child: Text(
          destination.label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(
            context,
          ).textTheme.labelMedium?.copyWith(color: foreground),
        ),
      ),
    );
    final content = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [icon, label],
    );
    return MergeSemantics(
      child: Semantics(
        role: SemanticsRole.tab,
        selected: selected,
        label: '${destination.label}\n$positionLabel',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _selectDestination(index),
          child: content,
        ),
      ),
    );
  }

  Widget _bottomMenu(
    BuildContext context,
    int selectedIndex, {
    required bool capsule,
    required bool onNewHome,
  }) {
    if (capsule) {
      final safe = MediaQuery.paddingOf(context);
      final scrimBase = onNewHome
          ? _homeBackground
          : Theme.of(context).colorScheme.surface;
      return Scaffold(
        extendBody: true,
        body: _outlet(context),
        bottomNavigationBar: Stack(
          children: [
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.bottomCenter,
                      end: Alignment.topCenter,
                      colors: [
                        scrimBase.withValues(alpha: .90),
                        scrimBase.withValues(alpha: 0),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            SafeArea(
              top: false,
              minimum: EdgeInsets.fromLTRB(
                safe.left > 0 ? 0 : 12,
                4,
                safe.right > 0 ? 0 : 12,
                safe.bottom > 0 ? 0 : 8,
              ),
              child: _capsule(
                context,
                Padding(
                  padding: const EdgeInsets.all(4),
                  child: _bottomDestinations(
                    selectedIndex,
                    onNewHome: onNewHome,
                  ),
                ),
                onNewHome: onNewHome,
              ),
            ),
          ],
        ),
      );
    }

    final navBar = NavigationBar(
      height: 68,
      backgroundColor: onNewHome ? _homeBackground : null,
      indicatorColor: onNewHome ? _homeIndicator : null,
      destinations: [
        for (final item in _activeMenu.menuList)
          NavigationDestination(
            selectedIcon: Icon(item.selectedIcon),
            icon: Icon(item.icon),
            label: item.label,
          ),
      ],
      selectedIndex: selectedIndex.clamp(0, _activeMenu.menuList.length - 1),
      onDestinationSelected: _selectDestination,
    );

    return Scaffold(
      body: _outlet(context),
      bottomNavigationBar: onNewHome
          ? NavigationBarTheme(
              data: NavigationBarThemeData(
                iconTheme: WidgetStateProperty.resolveWith(
                  (states) => IconThemeData(
                    color: states.contains(WidgetState.selected)
                        ? _homeAccent
                        : _homeMuted,
                  ),
                ),
                labelTextStyle: WidgetStateProperty.resolveWith(
                  (states) => TextStyle(
                    color: states.contains(WidgetState.selected)
                        ? _homeAccent
                        : _homeMuted,
                  ),
                ),
              ),
              child: navBar,
            )
          : navBar,
    );
  }

  Widget _sideMenu(
    BuildContext context,
    int selectedIndex,
    BoxConstraints constraints, {
    required bool capsule,
    required bool onNewHome,
  }) {
    if (capsule) {
      final safe = MediaQuery.paddingOf(context);
      return Scaffold(
        backgroundColor: onNewHome ? _homeBackground : null,
        body: Row(
          children: [
            EmbeddedNativeControlArea(
              child: SafeArea(
                right: false,
                minimum: EdgeInsets.fromLTRB(
                  safe.left > 0 ? 0 : 12,
                  safe.top > 0 ? 0 : 12,
                  8,
                  safe.bottom > 0 ? 0 : 8,
                ),
                child: _capsule(
                  context,
                  NavigationRail(
                    backgroundColor: Colors.transparent,
                    indicatorColor: onNewHome ? _homeIndicator : null,
                    selectedIconTheme: onNewHome
                        ? const IconThemeData(color: _homeAccent)
                        : null,
                    unselectedIconTheme: onNewHome
                        ? const IconThemeData(color: _homeMuted)
                        : null,
                    selectedLabelTextStyle: onNewHome
                        ? const TextStyle(color: _homeAccent)
                        : null,
                    groupAlignment: 1,
                    scrollable: true,
                    labelType: NavigationRailLabelType.selected,
                    leading: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: FloatingActionButton(
                        elevation: 0,
                        heroTag: null,
                        tooltip: '搜索',
                        backgroundColor: onNewHome ? _homeIndicator : null,
                        foregroundColor: onNewHome ? _homeAccent : null,
                        onPressed: () => context.pushNamed('/search/'),
                        child: const Icon(Icons.search),
                      ),
                    ),
                    trailingAtBottom: true,
                    trailing: const SizedBox(height: 8.0),
                    destinations: [
                      for (final item in _activeMenu.menuList)
                        NavigationRailDestination(
                          icon: Semantics(
                            role: SemanticsRole.tab,
                            child: Icon(item.icon),
                          ),
                          selectedIcon: Semantics(
                            role: SemanticsRole.tab,
                            child: Icon(item.selectedIcon),
                          ),
                          label: Text(item.label),
                        ),
                    ],
                    selectedIndex: selectedIndex.clamp(
                      0,
                      _activeMenu.menuList.length - 1,
                    ),
                    onDestinationSelected: _selectDestination,
                  ),
                  onNewHome: onNewHome,
                ),
              ),
            ),
            Expanded(
              child: MediaQuery.removePadding(
                context: context,
                removeLeft: true,
                child: _outlet(context, allowSwipeGesture: false),
              ),
            ),
          ],
        ),
      );
    }

    const borderRadius = BorderRadius.only(
      topLeft: Radius.circular(16),
      bottomLeft: Radius.circular(16),
    );
    final isCompactHeight =
        constraints.maxHeight < LayoutBreakpoint.compact['height']!;
    final leadingButton = isCompactHeight
        ? FloatingActionButton.small(
            elevation: 0,
            heroTag: null,
            backgroundColor: onNewHome ? _homeIndicator : null,
            foregroundColor: onNewHome ? _homeAccent : null,
            onPressed: () => context.pushNamed('/search/'),
            child: const Icon(Icons.search),
          )
        : FloatingActionButton(
            elevation: 0,
            heroTag: null,
            backgroundColor: onNewHome ? _homeIndicator : null,
            foregroundColor: onNewHome ? _homeAccent : null,
            onPressed: () => context.pushNamed('/search/'),
            child: const Icon(Icons.search),
          );
    return Scaffold(
      backgroundColor: onNewHome
          ? _homeBackground
          : Theme.of(context).colorScheme.surfaceContainer,
      body: Row(
        children: [
          EmbeddedNativeControlArea(
            child: LayoutBuilder(
              builder: (context, railConstraints) {
                return SingleChildScrollView(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: railConstraints.hasBoundedHeight
                          ? railConstraints.maxHeight
                          : 0,
                    ),
                    child: IntrinsicHeight(
                      child: NavigationRail(
                        backgroundColor: onNewHome
                            ? _homeBackground
                            : Theme.of(context).colorScheme.surfaceContainer,
                        indicatorColor: onNewHome ? _homeIndicator : null,
                        selectedIconTheme: onNewHome
                            ? const IconThemeData(color: _homeAccent)
                            : null,
                        unselectedIconTheme: onNewHome
                            ? const IconThemeData(color: _homeMuted)
                            : null,
                        selectedLabelTextStyle: onNewHome
                            ? const TextStyle(color: _homeAccent)
                            : null,
                        groupAlignment: 1,
                        leading: leadingButton,
                        labelType: NavigationRailLabelType.selected,
                        destinations: [
                          for (final item in _activeMenu.menuList)
                            NavigationRailDestination(
                              selectedIcon: Icon(item.selectedIcon),
                              icon: Icon(item.icon),
                              label: Text(item.label),
                            ),
                        ],
                        selectedIndex: selectedIndex.clamp(
                          0,
                          _activeMenu.menuList.length - 1,
                        ),
                        onDestinationSelected: _selectDestination,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          Expanded(
            child: MediaQuery.removePadding(
              context: context,
              removeLeft: true,
              child: _outlet(
                context,
                borderRadius: borderRadius,
                allowSwipeGesture: false,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _KeepAliveTabPage extends StatefulWidget {
  const _KeepAliveTabPage({
    super.key,
    required this.isCovered,
    required this.isActiveTab,
    required this.child,
  });

  final bool isCovered;
  final bool isActiveTab;
  final Widget child;

  @override
  State<_KeepAliveTabPage> createState() => _KeepAliveTabPageState();
}

class _KeepAliveTabPageState extends State<_KeepAliveTabPage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    // 非当前页向下发布 isCovered = true（停用媒体库骨架屏与我的页后台订阅）、
    // 关闭后台 Ticker（避免离屏常驻标签内的加载动画持续 60/120fps 空转）、
    // 禁用 Hero（避免多 Tab 同番剧 ID 冲突）并屏蔽后台焦点快捷键抢占。
    return RouteVisibility(
      isCovered: widget.isCovered,
      child: TickerMode(
        enabled: !widget.isCovered,
        child: HeroMode(
          enabled: widget.isActiveTab,
          child: ExcludeFocus(
            excluding: !widget.isActiveTab,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

class _ElasticIndicatorTween extends Tween<Rect> {
  _ElasticIndicatorTween({required Rect end}) : super(end: end);

  @override
  Rect lerp(double t) {
    final from = begin!;
    final to = end!;
    final fast = Curves.easeOutSine.transform(t);
    final slow = Curves.easeInSine.transform(t);
    final movingRight = to.center.dx > from.center.dx;
    return Rect.fromLTRB(
      from.left + (to.left - from.left) * (movingRight ? slow : fast),
      0,
      from.right + (to.right - from.right) * (movingRight ? fast : slow),
      1,
    );
  }
}
