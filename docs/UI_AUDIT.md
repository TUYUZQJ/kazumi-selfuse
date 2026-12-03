# UI 体检报告（2026-12-04）

只读分析，未改动任何 `lib/` 代码。基线：`66caffa fix(storage): resolve MSIX app data through the physical LocalCache path`，Flutter 3.50.1，`lib/` 532 个 dart 文件。

## 概览

- 共发现 **21** 项，其中 **高 6 / 中 9 / 低 6**。
- 设置不是 18 个子页：菜单暴露 **17** 个一级分类（4 组），`/settings` 树内实际注册 **37** 个叶子路由（另有 3 个挂在根级：`/settings/about/license`、`/settings/history`、`/settings/download`）。→ H4
- 媒体库 5 段里前 3 段在宽屏下只做拉伸（列数上限写死 5），第 4 段（远程漫画）用另一套公式能到 7 列。→ H2
- 「本地文件」这一份数据被做成了两个互不相干的界面。→ H1

已检查且良好（不凑数，仅列证据）：

- **媒体库 Jellyfin 段的状态机**：加载/空/错误/陈旧数据四态齐全且互斥，`_errorMessage != null && _groups.isEmpty` 才整页报错、非空时降级为横幅，`_fetchGeneration` 防竞态，`Skeletonizer` 受 `widget.isActive` 门控——`lib/pages/library/library_jellyfin_view.dart:447-459`、`:476-482`、`:807-810`。
- **图片降采样**：四套封面组件都按 tile 宽度传缓存尺寸，`library_jellyfin_view.dart:1255-1256`、`neosekai_work_card.dart` 经 `coverCacheWidth`、`discovery_home_view.dart:736`（`memCacheWidth`）、`jellyfin_series_page.dart:546`/`:842`。
- **滚动/动画性能**：全项目长列表一律 `SliverList.builder`/`SliverGrid.builder`，`shrinkWrap: true` 仅 4 处且都在短固定内容里；无 `Opacity` 包大子树（仅 `download_episode_sheet.dart:175` 一个 0 透明度占位、`adaptive_bottom_sheet.dart:227` 一个拖拽过渡）；唯一常驻循环动画是 `wavy_progress_indicator.dart:58`，且该控件只在进度可见时挂载。
- **海报比例统一**：全站海报 2/3、本地视频缩略图 16/9，没有混用（`library_jellyfin_view.dart:1244`、`library_manga_view.dart:1174`、`library_manga_server_view.dart:930`、`neosekai_work_card.dart:146`、`library_local_view.dart:722`）。
- **大字号适配总体到位**：63 处 `MediaQuery.textScalerOf`，网格 `mainAxisExtent` 按 scale 现算（`library_jellyfin_view.dart:1466`、`library_manga_view.dart:1413-1415`、`my_space_view.dart:352/399`）；大字号场景有专门降级分支（`my_space_view.dart:399`、`timeline_page.dart:80`）。
- **主操作命中区**：常规 `IconButton` 默认 48dp，`history_record_tile.dart:259` 显式 48。低于 48 的只有 M3 列出的 3 处批处理按钮。

---

## 高优先级（建议立刻修）

### H1 同一份「本地文件」数据有两套独立界面，代码逐行重复

- 位置：
  - 入口 A：`lib/pages/my/my_page.dart:63` → `MyDestination.local => '/local/'` → `lib/pages/local/local_page.dart:17`（`LocalPage`）
  - 入口 B：`lib/pages/library/media_library_page.dart:425`（`LibraryLocalView`）→ `lib/pages/library/library_local_view.dart:17`
  - 重复实现：`local_page.dart:214-238` 与 `library_local_view.dart:292-316`（`_formatDuration` + `_formatLastPlayedAt` 逐字节相同，含「今天/昨天/x月x日」四分支）
  - 重复对话框：`local_page.dart:177-205` 与 `library_local_view.dart:255-283`（同一句「清空本地播放记录？」「清空全部」「已清空本地播放记录」）
  - 重复权限横幅：`local_page.dart:299-303` 与 `library_local_view.dart:352-355`（同一句「未授予存储权限，点此授权以自动挂载同名字幕」）
- 现象：两个入口读同一个 `LocalHistoryController.items`，但布局、操作、能力都不同。`LocalPage` 是「Hero 卡 + FAB 选片 + 本地漫画按钮」（`local_page.dart:250-268`）；`LibraryLocalView` 是「动作条 + 列表项左滑消失」（`library_local_view.dart:351`、`:324-328` 的 `_dismissedIds`）。左滑删除只在 B 有，A 没有；A 的「本地漫画」跳转按钮 B 也没有。
- 影响：改一处漏一处的典型结构；用户在「我的」和「媒体库」看到同一列表的两种长相和两种操作；`_dismissedIds` 是状态内存态，切入口后消失的内容会「复活」。
- 建议修法：
  1. 保留 `LibraryLocalView` 作为唯一实现（它已有 `onBusyChanged` 回调、`GeneralEmptyState`、权限横幅），把 `LocalPage` 降级为一个薄壳：`Scaffold(appBar: SysAppBar(title: '本地播放'), body: LibraryLocalView(historyController: ..., pickerService: ...))`，只补 `SysAppBar` 和「本地漫画」按钮。
  2. 把 `_formatDuration` / `_formatLastPlayedAt` 提到 `lib/pages/library/library_tab_state.dart`（该文件已经在放 `formatLocalPathTail` 这类纯函数，并且有测试），两处改为引用。
  3. 清空对话框抽成一个 `Future<bool> confirmClearLocalHistory(BuildContext)`，放 `bean/dialog/`。
  4. 若要保留两套视觉，至少统一「左滑删除」能力，否则同一数据两种行为语义。

### H2 媒体库前 3 段在宽屏下只是拉伸；同页第 4 段又是另一套列数公式

- 位置：
  - 列数上限写死：`lib/pages/library/library_tab_state.dart:17-21`
    ```dart
    int libraryPosterGridColumns(double width) {
      if (width < 400) return 3;
      if (width <= 600) return 4;
      return 5;          // ← 任何 > 600 的宽度都只有 5 列
    }
    ```
  - 消费点（都用整窗宽，无最大内容宽）：`library_jellyfin_view.dart:1456`、`library_manga_view.dart:1403`、`library_neosekai_view.dart:610`（配 `:606-609` 用 `constraints.maxWidth` 直接算 `contentWidth`）
  - 同页第 4 段不走这套公式：`library_manga_server_view.dart:481-488`
    ```dart
    if (constraints.maxWidth < 600) crossAxisCount = 3;
    else if (constraints.maxWidth < 840) crossAxisCount = (contentWidth / 156).floor().clamp(4, 5);
    else crossAxisCount = (contentWidth / 160).floor().clamp(5, 7);   // ← 最多 7 列
    ```
- 现象：1920dp 窗口下，Jellyfin / 本地漫画 / NeoSekai 三段是 5 列，单张海报 ≈ 375dp 宽（`(1920-32-40)/5`）；同一页切到「远程漫画」立刻变成 7 列、单张 ≈ 265dp。用户在同一页里看到两种密度。而 `library_local_view.dart:335`、`history_list_view.dart:100`、`manga_detail_page.dart:137`、`jellyfin_series_page.dart:335-338`、`my_space_view.dart:64`、`search_page.dart:481` 都做了 960/1000/1120 的最大内容宽约束——媒体库这 3 段是全项目唯一没有上限的。
- 影响：桌面/平板横屏（这台工程的主要使用场景里 Windows 是 first-class 目标）海报墙被拉成大卡片，一屏可见条目骤减；5 段之间切换会有明显的密度跳变。
- 建议修法：
  1. 把 `libraryPosterGridColumns` 改成按目标列宽算而不是查表：
     ```dart
     int libraryPosterGridColumns(double width) {
       const minTile = 112.0;
       return (width / minTile).floor().clamp(3, 10);
     }
     ```
  2. 在 `library_tab_state.dart` 里加一个共享的 `const double libraryMaxContentWidth = 1280;`，四段的 `fromConstraints` 都先 `math.min(constraints.maxWidth, libraryMaxContentWidth)` 再算 `horizontalInset`（照 `jellyfin_series_page.dart:335-339` 的写法）。
  3. 让 `library_manga_server_view.dart:481-488` 直接复用改造后的 `libraryPosterGridColumns`，删掉第三套公式。
  4. **必须同步更新测试**：`test/navigation_tabs_test.dart:374-390` 显式断言 `libraryPosterGridColumns(600.1) == 5`、`(774) == 5`、`(1024) == 5`，改公式会红。

### H3 媒体库分段栏在大字号/窄窗下被判成「不需要滚动」，标签被压成省略号

- 位置：
  - `lib/pages/library/media_library_page.dart:306-307`
    ```dart
    final useHorizontalScroll = neosekaiEnabled &&
        (constraints.maxWidth < 480 || textScale > 1.05);
    ```
  - 非滚动分支：`media_library_page.dart:380-404`（`ConstrainedBox maxWidth: neosekaiEnabled ? 680 : 560`）
  - 均分与省略：`lib/bean/widget/connected_button_group.dart:41-56`（`Flexible(flex: 1, fit: tight)` 等分）+ `:183-185`（`maxLines: 1` + `ellipsis`）
- 现象：`useHorizontalScroll` 以 `neosekaiEnabled` 为前提。NeoSekai 默认关闭（`lib/services/storage/feature_flags.dart:6` 注明上游可选特性全部默认关），于是**只有 4 段时永远不滚动**。360dp 宽 + 2.0x 字号下，每段可用宽度 ≈ `(360-24-6)/4 = 82dp`，减去 16dp 内边距和 20dp 图标后文字只剩 ~38dp，而「本地文件」在 2.0x 下需要 ≈112dp → 直接变「本…」。x 轴的 `ConstrainedBox` 上限 560 也不随字号变化。
- 影响：大字号用户（无障碍设置常见 1.5–2.0x）看不出四个分段分别是什么，媒体库主切换器不可读。
- 建议修法：
  1. 判定条件去掉 `neosekaiEnabled`，改成按实测需求：
     ```dart
     final scaledLabelWidth = textScale * 56.0 * segments.length; // 4 字中文的保守估算
     final useHorizontalScroll = scaledLabelWidth + 32 > constraints.maxWidth;
     ```
  2. 或用 `LayoutBuilder` + `IntrinsicWidth` 先量再决定；`ConnectedButtonGroup` 已有 `expanded: false` + `SingleChildScrollView` 的分支（`media_library_page.dart:362-378`），直接复用即可。
  3. 非滚动分支里，字号 > 1.3 时隐藏图标（`showIcons` 加一条 `&& textScale <= 1.3`），把宽度让给文字。

### H4 设置：菜单 17 项 vs 实际 37 个叶子路由，23 个二级页无法直达

- 位置：
  - 菜单定义：`lib/pages/settings/settings_page.dart:40-164`（4 组 17 项：播放 4 / 资源 5 / 应用 4 / 其他 4）
  - 实际路由：`lib/pages/settings/settings_module.dart:50-154` + 子模块（`proxy_module.dart`、`about_module.dart`、`plugin_module.dart`、`danmaku_module.dart`）
  - 典型不可达项：`/settings/danmaku-server`（`settings_module.dart:114-116`）只能从 播放→弹幕设置 里进；`/settings/player/decoder`、`/settings/player/renderer`、`/settings/player/super`、`/settings/player/audio-boost`、`/settings/player/audio-language`（`settings_module.dart:82-106`、`:117-120`）全部藏在「播放设置」里；`/settings/plugin/shop|test|editor`（`plugin_module.dart`）藏在「规则管理」里
  - 排序还错位：`settings_module.dart:117-120` 的 `..route(` 粘在上一行右括号后（`..route('/danmaku-server', ...)          ..route('/player/audio-boost',`），说明这段没跑过 `dart format`
- 现象：点开「设置」看到的 17 个入口里，有 6 个是「目录页」而非配置页（播放设置、弹幕设置、规则管理、同步设置、网络设置、存储与日志）；真正的配置项在其中之二三级。要开「弹幕服务器」得走 设置→播放→弹幕设置→弹幕服务器，而它跟已在菜单里的「弹幕服务凭据」是同一类东西。
- 影响：能找到的是运气，找不到的是常态。唯一的补偿是设置内搜索（`settings_search_index.dart`，65KB 索引），但搜索是「你知道名字才搜得到」——不知道有「弹幕服务器」这页的人不会搜它。
- 建议修法：
  1. 把「弹幕服务凭据」和「弹幕服务器」合成一个「弹幕源」分类（一个页面两条 section），菜单项数不变但语义收口。
  2. 给 6 个目录页在菜单里加二级入口：`_SettingsCategory` 增加 `List<_SettingsSubLink> children`，宽屏在 rail 里展开、窄屏在分类页顶部放一行 `TextButton` 快捷入口。
  3. 或者更省事：把「播放设置」拆成「播放行为」+「解码与渲染」两项，把「弹幕设置」下的 4 个子页（弹幕设置/屏蔽词/服务器/凭据）直接摊平成菜单项——菜单从 17 项到 ~20 项，但一级可见项从「6 个目录」降到 0。
  4. 顺手 `dart format lib/pages/settings/settings_module.dart`。

### H5 三个重点页没有「无网络」状态，断网与服务器故障同文案同图标

- 位置：
  - `lib/pages/library/library_jellyfin_view.dart:183`（`'重新探测并连接 Jellyfin 服务器失败，请检查网络连接或服务器状态'`）、`:374`（`'加载媒体库失败，请检查网络连接或服务器状态'`）、`:697-700`（固定标题「无法连接 Jellyfin 服务器」+ `Icons.cloud_off_rounded`）
  - `lib/pages/neosekai/library_neosekai_view.dart:318`、`:400`
  - `lib/pages/jellyfin/jellyfin_series_page.dart:143`、`:305-309`
  - 现成能力没用上：`lib/request/core/network_error_mapper.dart:93-114`（`_connectionLabel()` 已能区分「未连接到任何网络 / 正在使用移动流量 / wifi / 局域网 / 代理」），`lib/services/network/metered_network_service.dart` 已订阅 `connectivity_plus`
- 现象：设备断网、DNS 挂了、Jellyfin 容器没起、密码过期——用户看到的是同一句「请检查网络连接或服务器状态」和同一个断云图标。`connectivity_plus` 已在 `pubspec.yaml:22`，也已在 request 层和更新检查里使用（`startup_update_check.dart:32-49`、`auto_updater.dart:54`），但 Jellyfin / MangaServer / NeoSekai 三条路径完全没接。
- 影响：这是「错误文案是否指向可操作项」的直接反例。断网时正确动作是开飞行模式/连 wifi（用户自己能修），服务器挂了正确动作是去看容器（用户可能修不了）。两类都指向同一句糊话，等于让用户瞎试。
- 建议修法：
  1. 在 `bean/widget/error_widget.dart` 的 `GeneralErrorWidget` 上加可选 `hint` 插槽，用于放「本次请求未发出：设备当前未连接网络」这类前置判定结论。
  2. 加一个薄封装（放 `lib/services/network/`）：
     ```dart
     Future<String?> offlineHint() async {
       final r = await Connectivity().checkConnectivity();
       if (r.contains(ConnectivityResult.none)) return '设备当前未连接任何网络';
       return null;
     }
     ```
  3. 三处 catch 里，`JellyfinErrorKind.network` / `NeoSekaiErrorKind.network` 时先调 `offlineHint()`，非空则把标题换成「当前无网络」、主按钮换成「打开网络设置」，而不是「重试」。
  4. 断网态不要给「重试」当主按钮——点了必然再失败一次。

### H6 大字号溢出：`SizedBox(height: 32)` 里塞 Text + ChoiceChip，`height: 46` 里塞 TextField

- 位置：`lib/pages/player/danmaku_source_sheet.dart`
  - `:999-1002` — `SizedBox(height: 32, child: Row(children: [Text('集数', style: labelMedium), ...]))`
  - `:1019-1032` — 同一 Row 里横向 `ListView` 装 `_SegmentChip`（`:1052-1074`，内部是 `ChoiceChip`）
  - `:949-950`、`:974-976` — `SizedBox(height: 46)` 包 `TextField`
  - 该文件全文 **0 处** `MediaQuery.textScalerOf`（对照：全项目 63 处，这个 sheet 一个都没有）
- 现象：`ChoiceChip` 的默认最小高度是 48dp（`MaterialTapTargetSize.padded`），被 `SizedBox(height: 32)` 强制约束后，2.0x 字号下 chip 内容 ≈ `labelMedium 12sp → 24sp` + 上下 padding，需要 ≈56dp；`Text('集数')` 单独就 ≈39dp 高。结果是 `RenderFlex overflowed` 黄黑条纹，1.0x 就已经差了 16dp（chip 48 > 容器 32）。`:949` 的 `TextField` 在 2.0x 下 hint + prefixIcon 需要 ≈58dp > 46dp，字符被裁。
- 影响：选集面板是播放器里最高频的弹层之一；大字号用户必然撞上溢出条纹（debug 可见，release 表现为文字被裁）。
- 建议修法：
  1. `:999` 改为可伸缩高度：
     ```dart
     final scaler = MediaQuery.textScalerOf(context);
     SizedBox(height: math.max(32.0, scaler.scale(20) + 20), child: ...)
     ```
     或直接去掉 `SizedBox`，用 `Row` 的自然高度（横向 `ListView` 需要有限高度，用 `IntrinsicHeight` 包一层即可）。
  2. `:949`/`:974` 的 46 改成 `math.max(46.0, scaler.scale(16) + 26)`。
  3. `_SegmentChip`（`:1067`）加 `materialTapTargetSize: MaterialTapTargetSize.shrinkWrap` 之外的方案更稳：给 chip 显式 `labelPadding` 并把外层高度按 scale 算，别依赖默认 48。
  4. 同一个 sheet 里补一处 `textScalerOf` 判定，字号 > 1.3 时把搜索行和分段行改为上下两行（`Column`），而不是挤一行。

---

## 中优先级

### M1 媒体库内部三种加载态写法，同一页切换就有视觉断点

- 位置：
  - Jellyfin 段：骨架屏 `library_jellyfin_view.dart:447-448` → `_buildLoadingSkeleton`（`Skeletonizer.zone` 在 `:476-482`）
  - 本地漫画段：居中转圈 `library_manga_view.dart:1016`
  - 远程漫画段：居中转圈 `library_manga_server_view.dart:537`
  - NeoSekai 段：居中转圈 + 文案 `library_neosekai_view.dart:662-685`
  - 剧集详情页：居中转圈 + 文案 `jellyfin_series_page.dart:280-299`
  - 本地文件段：无加载态（同步读本地，合理，见「不建议改动」）
- 现象：同一个 Tab 内切换 5 次分段，有 1 次出现骨架屏、3 次出现转圈、1 次直接出内容。
- 影响：骨架屏和转圈在「内容将出现在哪」这件事上给出的预期相反——骨架屏承诺布局，转圈不承诺，因此切段时会出现「有布局→无布局→有布局」的跳动感。
- 建议修法：`_PosterGridMetrics` / `_MangaPosterGridMetrics` / NeoSekai 的 `mainAxisExtent` 计算已经具备（`library_jellyfin_view.dart:1450-1476`、`library_manga_view.dart:1397-1424`、`library_neosekai_view.dart:620-622`），照 `_buildSkeletonCard`（`library_jellyfin_view.dart:599-666`）在 3 个转圈处各补一个骨架，复用现有 metrics。剧集详情页用 `SplitListRow` 形状的 3 行骨架即可（行高从 `splitListRowRadius`/`tonalCardRadius` 推）。

### M2 「远程漫画」段的圆角与其余三段不一致（16/14 vs 12/10）

- 位置：
  - 卡片容器：`library_jellyfin_view.dart:1236` = **12**、`library_manga_view.dart:1165` = **12**、`neosekai_work_card.dart:110` = **12**、`library_manga_server_view.dart:922` = **16**
  - 同页工具条：`library_manga_server_view.dart:704`、`:738`、`:870` = **14**，`:772`、`:997` = **10**；而 `library_manga_view.dart:477` = **14**、`library_jellyfin_view.dart:1035`（错误横幅）= **12**
  - 全站既有 token：`tonal_card.dart:3` `tonalCardRadius = 16`、`split_list_row.dart:9-11` `splitListRowGap = 2 / _innerRadius = 4`
- 现象：同一屏的海报卡，3 段是 12、1 段是 16。
- 影响：切到「远程漫画」时圆角「变胖」，是高性价比的一致性修复点。
- 建议修法：把 4 段海报卡统一到 `tonalCardRadius`（16）或统一到 12 并把这个值写进 `utils/constants.dart`（`StyleString` 里已有 `mdRadius = 10`，但全项目仅 5 处引用，见 M5）。工具条统一 12。

### M3 三处批处理图标按钮命中区 36dp，低于 48dp

- 位置（三份完全相同的实现）：
  - `lib/pages/jellyfin/jellyfin_server_url_list.dart:401-411`
  - `lib/pages/manga_server/manga_server_url_list.dart:391-401`
  - `lib/pages/settings/update_source_url_list.dart:412-422`
  ```dart
  IconButton(
    icon: Icon(icon, size: 18),
    visualDensity: VisualDensity.compact,
    padding: EdgeInsets.zero,
    constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
    style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
  )
  ```
- 现象：`shrinkWrap` 主动放弃了 48dp 的最小命中区保证，变成 36×36（图标本身 18dp）。
- 影响：这三个按钮是「删除这条服务器地址」一类不可逆操作，又偏偏是小命中区——误触概率和操作代价不成比例。触屏 + 单手时 36dp 基本等于「点不准」。
- 建议修法：`constraints` 改 `minWidth: 44, minHeight: 44`（Material 允许的紧凑下限）并把 `tapTargetSize` 去掉，或保持 36 的视觉但用 `SizedBox(width: 48, height: 48)` 外面包一层透明命中区。三处抽成 `bean/widget/compact_icon_button.dart` 一份。

### M4 `CapsuleAppBar` 只在 5 个 Tab 生效，所有推进页回落到 `SysAppBar`

- 位置：
  - 生效处（有 capsule 分支）：`media_library_page.dart:274-287`、`my_page.dart:93-106`、`collect_page.dart`、`timeline_page.dart`、`popular_page.dart:218-243`
  - 未覆盖处（只有 `SysAppBar`）：`jellyfin_series_page.dart:254`、`jellyfin_library_page.dart`、`local_page.dart:250`、`history_page.dart`、`download_page.dart`、`search_page.dart:473`、`manga_library_page.dart`、`manga_server_series_page.dart:219`、`image_search_page.dart`
  - 还有一个裸 `AppBar`：`lib/pages/neosekai/neosekai_asmr_player_page.dart`
- 现象：开了 `featureCapsuleAppBar` 的用户，Tab 页是内嵌胶囊条，点进剧集详情后立刻变成贴边平条。
- 影响：每次下钻都是一次视觉跳变；这个 flag 目前只对「第一层」有效，而用户 90% 时间在第二层。
- 建议修法：把 `FeatureFlagBuilder` + `CapsuleAppBar/SysAppBar` 的二选一抽成 `bean/appbar/adaptive_app_bar.dart`，内部自己读 flag，各页把 `appBar: SysAppBar(...)` 换成 `appBar: adaptiveAppBar(context, title: ..., actions: ...)`。`neosekai_asmr_player_page.dart` 的裸 `AppBar` 一并收编。

### M5 圆角/字号没有 token 体系：20 种圆角、19 种字号，`StyleString` 仅 5 处引用

- 位置：`lib/utils/constants.dart:5-11`
  ```dart
  static const double cardSpace = 8;
  static const double safeSpace = 12;
  static BorderRadius mdRadius = BorderRadius.circular(10);
  static const Radius imgRadius = Radius.circular(12);
  ```
  全项目 `StyleString.` 引用仅 **5** 处。
- 实测分布（`lib/` 全量统计）：
  - `BorderRadius.circular(n)`：`2,3,4,5,6,7,8,9,10,12,13,14,16,18,20,24,28,30,32,999` 共 20 个不同值、306 处；出现最多的前三：12（65 次）、16（46 次）、8（35 次）
  - `fontSize:` 字面量：`9, 9.5, 10, 10.5, 11, 11.5, 12, 12.5, 13, 13.5, 14, 15, 16, 17, 18, 20, 22, 27, 29` 共 19 个不同值、98 处
- 现象：既有 `tonalCardRadius = 16` 这种真 token，也有 `mdRadius = 10` 这种写了没人用、还有大量就地取值的 13/14/18/9.5。
- 影响：不是「难看」，是「改不动」——想把全站圆角从 12 调到 14，得改 65 处且不知道哪处属于「卡片」哪处属于「徽章」。
- 建议修法：在 `constants.dart` 建 4 个语义 token（`radiusBadge = 6`、`radiusControl = 10`、`radiusCard = tonalCardRadius`、`radiusSheet = 28`）和 5 个字号 token（`caption/body/title/headline/display`），先只改媒体库 5 段 + 设置页 3 个文件做样板，其余不动——避免一次性大 diff。`StyleString.mdRadius` 要么用起来要么删掉。

### M6 设置分组语义混乱：登录凭据被拆到两组，服务配置混在「资源」里

- 位置：`lib/pages/settings/settings_page.dart:40-104`
  - 「播放」组含 `弹幕服务凭据`（`:56-61`，description 是「配置弹弹play 弹幕接口 AppId 与 AppSecret」）—— 这是凭据管理，不是播放行为
  - 「资源」组含 `Jellyfin 服务器`（`:85-90`）、`漫画服务器`（`:91-96`）、`NeoSekai 源`（`:97-102`）—— 三个都是「填服务器地址 + 账号」，与 `规则管理`（`:73-78`）、`下载设置`（`:79-84`）不是一类
  - 而 `弹幕服务器`（`settings_module.dart:114-116`）根本不在任何组里
- 现象：4 个组名（播放/资源/应用/其他）没有一个是「服务与账号」。「其他」组里放的是 更新/存储与日志/备份与恢复/关于——这四项本身也不成组（两个是运维，一个是数据，一个是信息页）。
- 影响：分组不承载信息，只是视觉分节线；用户找「Jellyfin 密码在哪改」时，「资源」这个词完全没提示。
- 建议修法：改成 5 组 —— 播放（播放/弹幕/键位）、内容源（Jellyfin/漫画服务器/NeoSekai/规则管理/弹幕服务器/凭据）、外观与交互（外观/界面/导航）、数据（下载/存储与日志/备份恢复/同步）、关于与更新（更新/关于）。组名改成用户能用来定位的名词。

### M7 「推荐」页强制深色：唯一不跟随主题的页面，且调色板在两处重复定义

- 位置：
  - `lib/pages/popular/discovery_home_view.dart:34-37` 定义 `background/panel/accent/muted` 四个常量，`:110-122` 用 `ColorScheme.fromSeed(brightness: Brightness.dark)` + `textTheme.apply(bodyColor: Colors.white)` 整页覆盖
  - `lib/pages/menu/menu.dart:214-218` 又定义一遍同样的 4 个色值（`0xFF101827 / 0xFF1B2737 / 0xFF2A384A / 0xFFFFB66B / 0xFF9BA9B7`），`:499-519` 仅在该 Tab 把 `NavigationBar` 换成这套色
- 现象：浅色主题用户打开 App 第一个页面是深色；OLED 优化、动态取色（`app_widget.dart:264-284` 的 `DynamicColorBuilder`）在这一页全部失效；同一个色值写两份，改色要改两个文件。
- 影响：主题系统在最显眼的页面上被绕过；两份常量已经开始各自演化（`menu.dart` 多出一个 `_homeIndicator = 0xFF2A384A`，`discovery_home_view` 没有）。
- 建议修法：
  1. 抽 `lib/utils/home_palette.dart`，导出 `class HomePalette { static const background = ...; }`，两处引用。
  2. 若「深色首页」是产品决定，就把它做成显式选项（`SettingsKeys.featureNewHomeDark`），默认跟随主题；`discovery_home_view.dart:110` 的 `Theme(...)` 包一层条件：
     ```dart
     final dark = Theme.of(context).brightness == Brightness.dark;
     final scheme = ColorScheme.fromSeed(seedColor: HomePalette.accent,
         brightness: dark ? Brightness.dark : Brightness.light);
     ```
  3. `menu.dart:499-519` 的 `onNewHome` 分支随之只在深色下生效。

### M8 溯源帧图未降采样：`Image.network` 缺 `cacheWidth`

- 位置：`lib/pages/search/image_search_widgets.dart:375-380`
  ```dart
  : Image.network(source,
      fit: BoxFit.contain,
      semanticLabel: '${_title(result)}的匹配画面',
      errorBuilder: ..., loadingBuilder: ...)
  ```
  渲染位置在 `:213` 与 `:303`，外层是 `AspectRatio(16/9)`（`:369-370`）
- 现象：trace.moe 返回的帧图通常是 480×270 或更大，这里按原始分辨率解码进内存，再缩到格子大小绘制。同项目的其它图片路径都做了降采样（见「概览·已检查且良好」），只有这一处漏了。
- 影响：图片搜索一次出 10+ 条结果、每条一帧，2 倍图未降采样时解码内存约为显示所需的 4 倍；低内存设备在搜索结果页容易掉帧或 OOM（工程里有 `low_memory_mode_settings.dart`，说明这是被关心的问题）。
- 建议修法：加 `cacheWidth: (width * dpr).round()`。格子宽度可以从布局推，最省事的是固定 `cacheWidth: 480`（帧图上限）或包一层 `LayoutBuilder` 取实际宽 × `MediaQuery.devicePixelRatioOf(context)`。

### M9 错误态用的组件不统一，同一语义三种长相

- 位置：
  - `GeneralErrorWidget`：`library_jellyfin_view.dart:696-708`、`jellyfin_series_page.dart:304-309`、`image_search_widgets.dart:91-93`
  - `GeneralEmptyState` 顶替错误态：`lib/pages/search/search_page.dart:404-415`（`failed` 时用 `GeneralEmptyState` + `Icons.cloud_off_rounded` + 「搜索失败，番剧条目接口没有响应」）、`library_neosekai_view.dart:686-705`（`_facetsError` 用 `GeneralEmptyState`）
  - 只有 toast：`library_manga_view.dart:117`、`:142-148`、`:163-170`（本地扫描/打开失败）
- 现象：三个组件（`bean/widget/error_widget.dart:5`、`bean/widget/empty_state_widget.dart:5`、`bean/widget/state_presentation.dart:53`）都能表示「出错了」，选择靠随手。
- 影响：`GeneralErrorWidget` 带 `errMsg` 明细和独立的重试按钮样式，`GeneralEmptyState` 只有标题+actions——用它表达错误会丢掉可显示的原始错误信息，排障时用户/开发者都少一层线索。
- 建议修法：定一条规则写进 `docs/`：**有错误对象→`GeneralErrorWidget`；无数据→`GeneralEmptyState`；一次性的局部失败→toast**。然后把 `search_page.dart:404-415`、`library_neosekai_view.dart:1246-1259`（facets 失败）换成 `GeneralErrorWidget`。

---

## 低优先级

### L1 `shrinkWrap: true` 4 处，都不致命但可顺手收

- 位置：`lib/pages/neosekai/library_neosekai_view.dart:1278-1282`（筛选 sheet，最多 120 个 tag chip 全量构建）、`lib/pages/video/episode_road_picker.dart:33`、`lib/pages/info/source_alias_dialog.dart:124`、`lib/pages/search/search_filter_sheet.dart:203`
- 影响：`library_neosekai_view.dart` 那处会在筛选面板打开时一次性布局全部 tag（`_showAllTags` 最多 120 个 `ChoiceChip`），中低端机上打开筛选有 ~100ms 级卡顿。
- 建议修法：`ListView` 换成 `CustomScrollView` + `SliverList`，或给 `_visibleTags` 加 `itemExtent`（chip 高度随字号变，用 `textScaler.scale(20) + 20` 算，可参考 `connected_button_group.dart:111-114`）。其余 3 处内容固定且短，保留。

### L2 两套首页实现同时存在

- 位置：`lib/pages/popular/popular_page.dart:85-99`（`FeatureFlags.newHome` 二选一）→ `popular_page.dart`（旧，列表 + SliverAppBar）与 `discovery_home_view.dart`（新，深色卡片流）
- 影响：两套都要跟着改（`SettingsKeys.showRating` 两边各订阅一次、分页逻辑各写一份 `_onScroll`/`queryBangumiByTrend`），且旧版没有深色适配问题、新版有（M7）。长期是维护翻倍。
- 建议修法：定一个版本号后删掉旧实现，或把旧实现标 `@Deprecated` 并在下一个 minor 移除。当前 `feature_flags.dart:6` 说「全部默认关」，说明两个都是未定稿状态——先决定留哪个。

### L3 `/timeline/` 双重注册，会造出两个 `TimelineController`

- 位置：`lib/pages/tab` 子路由里一份（`index_module.dart:74` → `timelineModule`），根级又一份 `index_module.dart:117-124`（`provide: (scoped) => scoped.add<TimelineController>(TimelineController.new)`）
- 影响：从 Tab 进和从别处 deep-link 进拿到的不是同一个 controller 实例，周选择器等状态不共享。
- 建议修法：根级那条改成 guard 重定向到 `/tab/timeline/`，照 `library` 的写法（`index_module.dart:126-130`）。

### L4 小组件复制粘贴（`_StatusPill` / 图标按钮 / 日期格式化）

- 位置：`library_local_view.dart:455-491` 的 `_buildStatusPill` 与 `jellyfin_server_url_list.dart:415+` 的 `_StatusPill` 是同一件东西的两个副本；`_IconButton36` 三份（M3 已列）
- 建议修法：抽 `bean/widget/status_pill.dart` 与 `bean/widget/compact_icon_button.dart`，各留一份。

### L5 设置宽屏 rail 行高固定 56，标题单行省略

- 位置：`lib/pages/settings/settings_page.dart:767-781`（`SizedBox(height: 56)` + `maxLines: 1` + `ellipsis`）
- 影响：1.0x 下 56dp 容 `labelLarge` 绰绰有余；2.0x 下 `labelLarge`(14sp→28sp, 行高 ≈39dp) 仍放得下，所以不会溢出——但分类名一旦变长（M6 建议会改组名/项名）就只剩省略号。属于「现在没问题、改完会出问题」的隐患。
- 建议修法：改成 `ConstrainedBox(constraints: BoxConstraints(minHeight: 56))` + `Text` 不限行，让行高跟随字号自然增长。

### L6 媒体库 `SafeArea` 右侧留白只在 capsule 样式下生效

- 位置：`lib/pages/library/media_library_page.dart:288-294`
  ```dart
  final isLandscape = capsuleStyle && MediaQuery.orientationOf(context) == Orientation.landscape;
  SafeArea(minimum: isLandscape && ... ? const EdgeInsets.only(right: 16) : EdgeInsets.zero, ...)
  ```
  对照 `my_page.dart:107-113` 是同一份逻辑的复制。
- 影响：横屏非 capsule 模式下，内容贴到右侧导航/系统手势区边缘，无留白。
- 建议修法：`isLandscape` 去掉 `capsuleStyle &&` 前置条件；两页抽成一个 `EdgeInsets landscapeSafeInsets(BuildContext)`。

---

## 不建议改动的地方（附理由）

1. **`library_jellyfin_view.dart` 的整体状态机与骨架屏**（`:40-460` 全部）。带 `_fetchGeneration` 的竞态防护、`_pendingSilentRefresh` 折叠、`_lastConfigSignature` 变更检测、骨架受 `isActive` 门控——这是全项目质量最高的一个页面状态实现，改列数（H2）时只碰 `_PosterGridMetrics.fromConstraints`（`:1450-1476`），别碰上半部分。

2. **`Colors.white` / `Colors.black` 在播放器与阅读器里的用法**（`player_item_panel.dart` 60 余处、`manga_reader_page.dart` 40 余处、`neosekai_asmr_player_page.dart` 30 余处）。这些颜色压在视频/漫画画面上，必须与媒体内容无关地保持恒定对比，跟随主题反而会在浅色画面下失去可读性。M7 只针对「推荐」这种纯 UI 页面，不适用于媒体呈现层。

3. **漫画/小说阅读器画布背景硬编码**（`manga_reader_page.dart:41`、`manga_server_reader_page.dart:38`、`neosekai_manga_reader_page.dart:42` 都是 `Color(0xFF0B0B0E)`；`neosekai_novel_reader_page.dart:2713-2744` 三套主题色板）。阅读区背景必须固定：跟着 OLED/动态取色变化会改变图像判断和阅读疲劳基线。`neosekai_novel_reader_page.dart` 那三套是阅读器自己的主题体系，也不该被全局主题覆盖。

4. **`libraryPosterGridColumns` 之外的纯函数与测试**（`library_tab_state.dart:24-59` 的 `formatLocalPathTail` / `extractLocalVideoFormatBadge`，测试在 `navigation_tabs_test.dart:394-412`）。改 H2 时不要顺手改这两个，它们有 11 处断言。

5. **`shrinkWrap: true` 的 3 处短列表**（`episode_road_picker.dart:33`、`source_alias_dialog.dart:124`、`search_filter_sheet.dart:203`）。内容分别是剧集路线、别名列表、搜索筛选，都是 <20 项固定集合，换成 sliver 只是增加复杂度。只改 L1 里点名的 NeoSekai 筛选面板。

6. **`connected_button_group.dart` 的 `SpringBuilder` 动画**（`:119-128`）。`ExpressiveMotion.fastSpatial` 在这个组件里只驱动圆角插值，开销可忽略；不要为了「性能」把它换成静态圆角——那是这个控件的全部视觉特征。

7. **`wavy_progress_indicator.dart:58` 的 `_controller.repeat()`**。它是唯一常驻循环动画，但只在进度指示器可见时挂载（出现在 video/prebuffer 等有限位置），不是列表项内的常驻动画。不需要加 `TickerMode` 门控。

8. **媒体库 5 段用 `IndexedStack` 保活**（`media_library_page.dart:408-448`）。5 个 StatefulWidget 全部常驻，看起来「浪费」，但配合各段自己的 `_fetchGeneration` 与缓存（`tabState.cachedGroups`）才能做到切段零重建、不重发请求。改成 `PageView` + 懒加载会引入重新拉取的闪烁，代价大于收益。

9. **`/local`、`/manga`、`/manga-server`、`/neosekai`、`/jellyfin` 五条根级路由保留**（`index_module.dart:150-154`）。它们除了做深链入口，还被 `MyPage`（`my_page.dart:55-68`）当作快捷跳板。H1 的修法是让 `/local/` 内部复用 `LibraryLocalView`，不是删路由。

10. **海报 2/3、本地视频 16/9 的比例分配**。全站一致，且 `manga_cover_image.dart:89` 把 2/3 收在组件里。不要因为某一种内容的封面比例不同去破这层统一。
