import 'package:flutter/material.dart';

typedef VideoPlayerLayout = ({bool fillsWindow, bool hasSidePanel});

/// Fullscreen fills the available window; rotation belongs to the OS.
class VideoPageLayout extends StatelessWidget {
  const VideoPageLayout({
    super.key,
    required this.fullscreen,
    required this.isPip,
    required this.playerBuilder,
    this.tabs,
    this.sidePanel,
    this.tabsBuilder,
    this.sidePanelBuilder,
  });

  final bool fullscreen;
  final bool isPip;
  final Widget Function(BuildContext context, VideoPlayerLayout layout)
      playerBuilder;
  final Widget? tabs;
  final Widget? sidePanel;
  final WidgetBuilder? tabsBuilder;
  final WidgetBuilder? sidePanelBuilder;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final bool hasTabs = tabs != null || tabsBuilder != null;
      final bool hasSidePanelSource =
          sidePanel != null || sidePanelBuilder != null;
      final bool systemBarsHidden =
          fullscreen || isPip || constraints.maxWidth > constraints.maxHeight;
      final bool fillsWindow = !hasTabs || systemBarsHidden;
      final bool hasSidePanel =
          fillsWindow && !isPip && hasSidePanelSource;
      return SafeArea(
        top: !systemBarsHidden,
        bottom: !systemBarsHidden && fillsWindow,
        left: !systemBarsHidden,
        right: !systemBarsHidden,
        child: Stack(
          alignment: Alignment.centerRight,
          children: [
            Column(
              children: [
                Flexible(
                  flex: fillsWindow ? 1 : 0,
                  child: SizedBox(
                    height: fillsWindow ? double.infinity : null,
                    width: double.infinity,
                    child: AspectRatio(
                      aspectRatio: 16 / 9,
                      child: Builder(
                          builder: (context) => playerBuilder(context, (
                                fillsWindow: fillsWindow,
                                hasSidePanel: hasSidePanel
                              ))),
                    ),
                  ),
                ),
                if (!fillsWindow)
                  Expanded(child: tabs ?? tabsBuilder!(context)),
              ],
            ),
            if (hasSidePanel) sidePanel ?? sidePanelBuilder!(context),
          ],
        ),
      );
    });
  }
}
