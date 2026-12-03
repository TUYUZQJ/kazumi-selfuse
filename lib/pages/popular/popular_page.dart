import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/bean/widget/bangumi_mirror_error_widget.dart';
import 'package:kazumi/bean/widget/kazumi_menu.dart';
import 'package:kazumi/bean/widget/wavy_progress_indicator.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/pages/menu/menu.dart';
import 'package:kazumi/pages/popular/discovery_home_view.dart';
import 'package:kazumi/pages/popular/popular_controller.dart';
import 'package:kazumi/bean/card/bangumi_card.dart';
import 'package:kazumi/services/storage/feature_flags.dart';
import 'package:kazumi/services/storage/settings_keys.dart';
import 'package:kazumi/utils/constants.dart';
import 'package:flutter_mobx/flutter_mobx.dart';
import 'package:window_manager/window_manager.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/platform/desktop_window_config.dart';
import 'package:kazumi/bean/appbar/drag_to_move_bar.dart' as dtb;
import 'package:kazumi/utils/device.dart';

class PopularPage extends StatefulWidget {
  const PopularPage({
    super.key,
    required this.controller,
  });

  final PopularController controller;

  @override
  State<PopularPage> createState() => _PopularPageState();
}

class _PopularPageState extends State<PopularPage> {
  static final List<String> _allTags = ['', ...defaultAnimeTags];

  late final ScrollController scrollController;
  PopularController get popularController => widget.controller;

  @override
  void initState() {
    super.initState();
    scrollController = ScrollController(
      initialScrollOffset: popularController.scrollOffset,
    );
    scrollController.addListener(scrollListener);
    if (popularController.trendList.isEmpty) {
      popularController.queryBangumiByTrend();
    }
  }

  @override
  void dispose() {
    scrollController.removeListener(scrollListener);
    scrollController.dispose();
    super.dispose();
  }

  void scrollListener() {
    popularController.scrollOffset = scrollController.offset;
    if (scrollController.position.pixels >=
            scrollController.position.maxScrollExtent - 200 &&
        !popularController.isLoadingMore) {
      KazumiLogger()
          .i('PopularPageController: Fetching next recommendation batch');
      if (popularController.currentTag != '') {
        popularController.queryBangumiByTag();
      } else {
        popularController.queryBangumiByTrend();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return MultiFeatureFlagBuilder(
      featureKeys: const [
        SettingsKeys.featureNewHome,
        SettingsKeys.featureCapsuleAppBar,
        SettingsKeys.featureWavyProgress,
      ],
      builder: (context) {
        final newHome = FeatureFlags.newHome;
        final capsuleStyle = FeatureFlags.capsuleAppBar;
        final wavyProgress = FeatureFlags.wavyProgress;

        if (newHome) {
          return DiscoveryHomeView(
            controller: popularController,
            capsuleStyle: capsuleStyle,
            onOpenTimeline: () => ScaffoldMenu.selectPath(context, '/timeline'),
          );
        }

        final isLandscape =
            MediaQuery.orientationOf(context) == Orientation.landscape;
        final safe = MediaQuery.paddingOf(context);
        final gridPadding = capsuleStyle
            ? (isLandscape
                ? EdgeInsets.fromLTRB(
                    0,
                    8,
                    safe.right > 0 ? safe.right : 16,
                    88 + safe.bottom,
                  )
                : EdgeInsets.fromLTRB(12, 8, 12, 88 + safe.bottom))
            : EdgeInsets.fromLTRB(12, 8, 12, 88 + safe.bottom);

        return Scaffold(
          body: CustomScrollView(
            controller: scrollController,
            slivers: [
              buildSliverAppBar(capsuleStyle: capsuleStyle),
              SliverToBoxAdapter(
                child: Observer(
                  builder: (_) => AnimatedOpacity(
                    opacity: popularController.isLoadingMore ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 300),
                    child: popularController.isLoadingMore
                        ? (wavyProgress
                            ? const WavyProgressIndicator()
                            : const LinearProgressIndicator(minHeight: 4))
                        : const SizedBox(height: 4),
                  ),
                ),
              ),
              SliverPadding(
                padding: gridPadding,
                sliver: Observer(builder: (_) {
                  if (popularController.isTimeOut) {
                    return SliverToBoxAdapter(
                      child: SizedBox(
                        height: 400,
                        child: BangumiMirrorErrorWidget(
                          onRetry: () {
                            if (popularController.trendList.isEmpty) {
                              popularController.queryBangumiByTrend();
                            } else {
                              popularController.queryBangumiByTag();
                            }
                          },
                          onSettingsReturned: () {
                            if (mounted) {
                              setState(() {});
                            }
                          },
                        ),
                      ),
                    );
                  }
                  return contentGrid(
                    (popularController.currentTag == '')
                        ? popularController.trendList
                        : popularController.bangumiList,
                  );
                }),
              ),
            ],
          ),
          floatingActionButtonLocation: capsuleStyle
              ? _ScrollToTopLocation(safe.bottom)
              : null,
          floatingActionButton: FloatingActionButton(
            onPressed: () => scrollController.animateTo(0,
                duration: const Duration(milliseconds: 350),
                curve: Curves.easeOut),
            child: const Icon(Icons.arrow_upward),
          ),
        );
      },
    );
  }

  Widget contentGrid(List<BangumiItem> bangumiList) {
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final crossAxisExtent = constraints.crossAxisExtent;
        final int crossCount = crossAxisExtent <= 560
            ? 3
            : crossAxisExtent <= 800
                ? 5
                : 6;
        const double crossAxisSpacing = StyleString.cardSpace;
        const double mainAxisSpacing = StyleString.cardSpace;
        final double cardWidth =
            ((crossAxisExtent - crossAxisSpacing * (crossCount - 1)) /
                    crossCount)
                .clamp(0.0, double.infinity);
        final double mainAxisExtent =
            cardWidth / 0.65 + MediaQuery.textScalerOf(context).scale(42.0);
        return SliverGrid(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            // 行间距
            mainAxisSpacing: mainAxisSpacing,
            // 列间距
            crossAxisSpacing: crossAxisSpacing,
            // 列数
            crossAxisCount: crossCount,
            mainAxisExtent: mainAxisExtent,
          ),
          delegate: SliverChildBuilderDelegate(
            (BuildContext context, int index) {
              return bangumiList.isNotEmpty
                  ? BangumiCardV(bangumiItem: bangumiList[index])
                  : null;
            },
            childCount: bangumiList.isNotEmpty ? bangumiList.length : 10,
          ),
        );
      },
    );
  }

  Widget buildSliverAppBar({required bool capsuleStyle}) {
    final theme = Theme.of(context);
    if (capsuleStyle) {
      final collapsedHeight = CapsuleAppBar.extentOf(context);
      final expandedHeight = collapsedHeight + 24;
      return SliverAppBar(
        pinned: true,
        stretch: true,
        toolbarHeight: collapsedHeight,
        expandedHeight: expandedHeight,
        forceMaterialTransparency: true,
        elevation: 0,
        scrolledUnderElevation: 0,
        automaticallyImplyLeading: false,
        flexibleSpace: LayoutBuilder(
          builder: (context, constraints) {
            final available =
                constraints.maxHeight - MediaQuery.paddingOf(context).top;
            final expansion =
                ((available - collapsedHeight) /
                        (expandedHeight - collapsedHeight))
                    .clamp(0.0, 1.0);
            final fontSize = lerpDouble(20, 28, expansion)!;
            final fontWeight =
                expansion > .5 ? FontWeight.w700 : FontWeight.w500;
            return CapsuleAppBar(
              context,
              actions: buildActions(capsuleStyle: true),
              title: Observer(
                builder: (_) {
                  final currentTag = popularController.currentTag;
                  final isTrend = currentTag.isEmpty;
                  return KazumiMenuButton(
                    animated: true,
                    style: const MenuStyle(
                      maximumSize: WidgetStatePropertyAll(Size(240, 350)),
                    ),
                    menuChildren: [
                      for (final tag in _allTags)
                        KazumiMenuItem(
                          label: tag.isEmpty ? '热门番组' : tag,
                          selected: tag == currentTag,
                          onPressed: () => _selectTag(tag),
                        ),
                    ],
                    builder: (context, toggle) => InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: toggle,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              isTrend ? '热门番组' : currentTag,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.headlineMedium!.copyWith(
                                fontWeight: fontWeight,
                                fontSize: fontSize,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.keyboard_arrow_down,
                            size: fontSize,
                            color: theme.iconTheme.color,
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            );
          },
        ),
      );
    }

    return SliverAppBar(
      pinned: true,
      stretch: true,
      expandedHeight: 96,
      elevation: 0,
      titleSpacing: 0,
      centerTitle: false,
      backgroundColor: theme.colorScheme.surface,
      actions: buildActions(capsuleStyle: false),
      title: null,
      flexibleSpace: SafeArea(
        child: dtb.DragToMoveArea(
          child: Observer(
            builder: (_) {
              final currentTag = popularController.currentTag;
              final bool isTrend = currentTag.isEmpty;
              final menuChildren = [
                for (final tag in _allTags)
                  KazumiMenuItem(
                    label: tag.isEmpty ? '热门番组' : tag,
                    selected: tag == currentTag,
                    onPressed: () => _selectTag(tag),
                  ),
              ];
              return LayoutBuilder(
                builder: (context, constraints) {
                  const double maxExtent = 96;
                  const double minExtent = kToolbarHeight;
                  final t = (1 -
                      ((constraints.maxHeight - minExtent) /
                              (maxExtent - minExtent))
                          .clamp(0.0, 1.0));
                  // 字重收缩后为 w500，展开时为 w700
                  final fontWeight = t < 0.5 ? FontWeight.w700 : FontWeight.w500;
                  final fontSize = lerpDouble(28, 20, t)!;
                  return Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 104, 4),
                      child: SizedBox(
                        height: 44,
                        child: KazumiMenuButton(
                          animated: true,
                          style: const MenuStyle(
                            maximumSize: WidgetStatePropertyAll(Size(240, 350)),
                          ),
                          menuChildren: menuChildren,
                          builder: (context, toggle) => InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: toggle,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    isTrend ? '热门番组' : currentTag,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style:
                                        theme.textTheme.headlineMedium!.copyWith(
                                      fontWeight: fontWeight,
                                      fontSize: fontSize,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Icon(Icons.keyboard_arrow_down,
                                    size: fontSize, color: theme.iconTheme.color),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  List<Widget> buildActions({required bool capsuleStyle}) {
    return <Widget>[
      if (MediaQuery.orientationOf(context) == Orientation.portrait)
        IconButton(
          tooltip: '搜索',
          onPressed: () => context.pushNamed('/search/'),
          icon: const Icon(Icons.search),
        ),
      IconButton(
        tooltip: '历史记录',
        onPressed: () => context.pushNamed('/settings/history/'),
        icon: const Icon(Icons.history),
      ),
      if (!capsuleStyle && isDesktop() && !DesktopWindowConfig.showWindowButton)
        IconButton(
          tooltip: '退出',
          onPressed: () => windowManager.close(),
          icon: const Icon(Icons.close),
        ),
    ];
  }

  Future<void> _selectTag(String selected) async {
    if (!mounted || selected == popularController.currentTag) return;
    scrollController.animateTo(0,
        duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    popularController.setCurrentTag(selected);
    if (selected.isEmpty) {
      popularController.clearBangumiList();
      if (popularController.trendList.isEmpty) {
        await popularController.queryBangumiByTrend();
      }
    } else {
      await popularController.queryBangumiByTag(type: 'init');
    }
  }
}

/// The navigation shell exposes its overlaid bottom bar through MediaQuery.padding.
class _ScrollToTopLocation extends FloatingActionButtonLocation {
  const _ScrollToTopLocation(this.bottomInset);

  final double bottomInset;

  @override
  bool operator ==(Object other) =>
      other is _ScrollToTopLocation && other.bottomInset == bottomInset;

  @override
  int get hashCode => bottomInset.hashCode;

  @override
  Offset getOffset(ScaffoldPrelayoutGeometry geometry) {
    final offset = FloatingActionButtonLocation.endFloat.getOffset(geometry);
    final maxY = geometry.scaffoldSize.height -
        bottomInset -
        kFloatingActionButtonMargin -
        geometry.floatingActionButtonSize.height;
    return Offset(offset.dx, math.min(offset.dy, maxY));
  }
}
