import 'package:flutter/material.dart';
import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/bean/settings/settings_search_highlight.dart';

class SettingsPaneScope extends InheritedWidget {
  const SettingsPaneScope({
    super.key,
    required this.embedded,
    required this.showBackButton,
    required this.onBack,
    this.searchHighlight,
    this.currentRoute,
    required super.child,
  });

  final bool embedded;
  final bool showBackButton;
  final VoidCallback onBack;
  final SettingsSearchHighlightController? searchHighlight;
  final String? currentRoute;

  static SettingsPaneScope? of(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<SettingsPaneScope>();
  }

  @override
  bool updateShouldNotify(SettingsPaneScope oldWidget) {
    return embedded != oldWidget.embedded ||
        showBackButton != oldWidget.showBackButton ||
        onBack != oldWidget.onBack ||
        searchHighlight != oldWidget.searchHighlight ||
        currentRoute != oldWidget.currentRoute;
  }
}

class SettingsDetailScaffold extends StatelessWidget {
  const SettingsDetailScaffold({
    super.key,
    required this.title,
    required this.body,
    this.actions,
    this.leading,
    this.floatingActionButton,
    this.bottomNavigationBar,
  });

  final Widget title;
  final Widget body;
  final List<Widget>? actions;
  final Widget? leading;
  final Widget? floatingActionButton;
  final Widget? bottomNavigationBar;

  @override
  Widget build(BuildContext context) {
    final scope = SettingsPaneScope.of(context);
    final PreferredSizeWidget appBar;

    if (scope != null && scope.embedded) {
      final paneLeading =
          leading ??
          ((scope.showBackButton ||
                  (ModalRoute.of(context)?.impliesAppBarDismissal ?? false))
              ? BackButton(onPressed: scope.onBack)
              : null);
      appBar = AppBar(
        backgroundColor: Colors.transparent,
        scrolledUnderElevation: 0,
        automaticallyImplyLeading: false,
        toolbarHeight: 64,
        titleSpacing: paneLeading == null
            ? 24
            : NavigationToolbar.kMiddleSpacing,
        leading: paneLeading,
        title: title,
        titleTextStyle: Theme.of(context).textTheme.headlineSmall,
        actions: actions,
      );
    } else {
      appBar = SysAppBar(
        title: title,
        actions: actions,
        leading:
            leading ??
            (scope == null ? null : BackButton(onPressed: scope.onBack)),
      );
    }

    // Keep routed panes opaque during transitions.
    //
    // 底部留白：外壳在 `extendBody: true` + 浮动胶囊底栏下会盖住页面最后一段内容
    // （典型症状：设置页最下方的说明小字被圆角气泡压掉一截）。
    // 这里统一给 body 补一份"胶囊底栏 + 系统手势区"的安全边距，所有设置子页继承。
    return Scaffold(
      appBar: appBar,
      body: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewPaddingOf(context).bottom + 88,
        ),
        child: body,
      ),
      floatingActionButton: floatingActionButton,
      bottomNavigationBar: bottomNavigationBar,
    );
  }
}
