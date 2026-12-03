# Kazumi 底部导航「媒体库」、媒体库界面重做与导航栏自定义改造文档

> 工程基线：`66caffa` + 本地播放（[LOCAL_PLAYBACK.md](LOCAL_PLAYBACK.md)）+ Jellyfin 多地址媒体库（[JELLYFIN_INTEGRATION.md](JELLYFIN_INTEGRATION.md)）+ 6.9″ 布局微调与搜索镜像回退修复（[LAYOUT_TUNING.md](LAYOUT_TUNING.md)）  
> 设计约束：严格保持 Kazumi 原生设计语言（配色、字体、圆角体系、Material 3 与动态取色均未改动），不改动既有播放、弹幕、字幕、SyncPlay、WebDAV、Jellyfin 多地址探测与本地播放业务逻辑，并保留 `/local/` 与 `/jellyfin/` 原有路由向后兼容。

---

## 1. 改动清单

### 1.1 新增文件（共 8 个）

| 文件路径 | 职责说明 |
|---|---|
| `lib/pages/library/library_tab_state.dart` | 媒体库 Tab 级状态容器（`MediaLibraryTabState`：保存分段选择与 Jellyfin 列表缓存，切换底部 Tab 不丢失），以及纯函数断点/路径工具（`libraryPosterGridColumns`、`formatLocalPathTail`、`extractLocalVideoFormatBadge`）。 |
| `lib/pages/library/media_library_page.dart` | 统一「媒体库」根页面：原生 `SysAppBar`（按分段动态显示刷新/设置/清空操作）+ 顶部 40dp Material 3 `ConnectedButtonGroup` 双段切换器（`Jellyfin` / `本地文件`）+ `IndexedStack` 承载两段内容，并联动 `RouteVisibility` 停用后台动画。 |
| `lib/pages/library/library_jellyfin_view.dart` | 媒体库 Jellyfin 分段视图：40dp（≤ 44dp）多地址探测状态条（服务器名 + 当前生效地址 + 延迟 + 一键重连）+ 吸顶库筛选条 + 自适应 3/4/5 列海报墙 + 骨架屏加载态（`Skeletonizer.zone`，无转圈）+ 下拉刷新 + 统一空态/错误态（含「去设置里填服务器地址」按钮）。 |
| `lib/pages/library/library_local_view.dart` | 媒体库本地文件分段视图：顶部「选择视频」主按钮 + Android 存储授权状态提示（未授权时高亮单行可点去授权，已授权显示状态徽章）+ `ListView.builder` 单列紧凑历史列表（96dp 宽 16:9 缩略图 + 标题/路径尾部/时长 + 删除按钮）+ 侧滑与长按删除前确认弹窗 + 统一空态。 |
| `lib/pages/library/library_module.dart` | 媒体库 Tab 路由模块（`path: '/library'`，挂载在 `/tab` 下，完整路径 `/tab/library/`）。 |
| `lib/pages/settings/navigation_settings_page.dart` | 「界面 → 导航栏」自定义配置页：`ReorderableListView.builder` 拖拽排序（支持长按与右侧拖拽手柄）、逐项显示/隐藏开关、实时顺序预览、最少保留 3 个可见标签保护、`我的` 不可隐藏防锁死保护、一键「恢复默认」与即时生效持久化。 |
| `test/navigation_tabs_test.dart` | 导航配置模型、JSON 编解码与老用户兼容/容错、深链接路径换算、隐藏回落、媒体库网格列数断点与本地路径/格式徽章提取单元测试。 |
| `docs/NAV_AND_LIBRARY.md` | 本文档。 |

### 1.2 修改文件（共 8 个）

| 文件路径 | 变更摘要 |
|---|---|
| `lib/services/storage/settings_keys.dart` | 在 `SettingGroup.interface` 下新增独立设置键 `SettingsKeys.navigationTabs`（键名 `navigationTabs`，默认 `''`）并加入 `SettingsKeys.all`；未修改任何既有键。 |
| `lib/pages/router.dart` | 将默认 `menu` 扩展为 5 项（新增 `library` / `/library` / `媒体库`，线性图标 `Icons.video_library_outlined` / 选中 `Icons.video_library`）；提供边界安全的 `pathForIndex` / `getPath` / `fullPathForIndex` / `indexForPath` / `exactIndexForPath`（兼容 `/tab/library/` 与直接 `/library` 深链接）；新增 `NavigationTabPreference` 序列化、校验（≥3 可见 + `my` 常显）、存储读写与 `resolveStartupRoute`。 |
| `lib/pages/menu/menu.dart` | 订阅 `GStorage.watchSettings([SettingsKeys.navigationTabs])` 实现即时生效；竖屏 `NavigationBar(height: 68)` 与横屏 `NavigationRail` 动态渲染可见标签与自定义顺序；若当前选中 Tab 被隐藏，自动回落至第一个可见 Tab；深链接打开 `/library` 或 `/tab/library/` 精确高亮对应下标。 |
| `lib/pages/index_module.dart` | 在 `tabModule` 注册 `MediaLibraryTabState` 单例并挂载 `libraryModule`；`tabModule` 根守卫改用 `resolveStartupRoute`；在 `indexModule` 新增 `/library` 直达重定向路由（→ `/tab/library/`）；完整保留既有 `/local/` 与 `/jellyfin/` 路由。 |
| `lib/pages/init_page.dart` | 启动页跳转改用 `resolveStartupRoute(GStorage.getSetting(SettingsKeys.defaultStartupPage))`，防止默认启动页被隐藏后落入不可见 Tab。 |
| `lib/pages/onboarding/onboarding_page.dart` | 引导完成跳转同步改用 `resolveStartupRoute(...)`。 |
| `lib/pages/settings/interface_settings.dart` | 在「界面设置」中新增「导航栏」入口项（跳转 `/settings/interface/navigation` 并显示当前已启用数量），同时将「媒体库」（`/tab/library/`）加入启动页面可选项。 |
| `lib/pages/settings/settings_module.dart` | 在 `/settings` 子路由树下注册 `/interface/navigation` → `NavigationSettingsPage`。 |

---

## 2. 导航存储键与数据结构说明

- **存储键**：`SettingsKeys.navigationTabs`
  - **Hive 键名**：`'navigationTabs'`
  - **分组**：`SettingGroup.interface`
  - **存储类型**：`String`（UTF-8 JSON 数组字符串；默认值 `''`）
- **JSON 结构示例**：
  ```json
  [
    {"id": "popular", "visible": true},
    {"id": "timeline", "visible": true},
    {"id": "collect", "visible": true},
    {"id": "library", "visible": true},
    {"id": "my", "visible": true}
  ]
  ```
- **Tab 标识与默认顺序**：

| 默认顺序 | `id` | 标签名 | 相对路由 / Tab 全路径 | 未选中图标 / 选中图标 | 允许隐藏 |
|---|---|---|---|---|---|
| 1 | `popular` | 推荐 | `/popular` → `/tab/popular/` | `Icons.home_outlined` / `Icons.home` | 是 |
| 2 | `timeline` | 时间表 | `/timeline` → `/tab/timeline/` | `Icons.timeline_outlined` / `Icons.timeline` | 是 |
| 3 | `collect` | 追番 | `/collect` → `/tab/collect/` | `Icons.favorite_border` / `Icons.favorite` | 是 |
| 4 | `library` | 媒体库 | `/library` → `/tab/library/` | `Icons.video_library_outlined` / `Icons.video_library` | 是 |
| 5 | `my` | 我的 | `/my` → `/tab/my/` | `Icons.settings_outlined` / `Icons.settings` | 否（包含设置入口） |

- **兼容与兜底规则**：
  1. 老用户升级无此键（存储值为空串 `''`）或 JSON 异常时，自动回落为默认 5 项顺序且全部可见：`推荐、时间表、追番、媒体库、我的`。
  2. 过滤未知 `id` 与重复 `id`，缺失的已知标签自动按默认顺序追加并设为可见。
  3. 强制保证至少 **3 个可见 Tab**（`minVisibleNavigationTabs = 3`）；配置页尝试关闭至 3 个以下时阻止切换并弹出 Toast 提示。
  4. `my`（我的）包含唯一设置主入口，可自由拖动排序但始终保持可见，避免误隐藏后无法重新进入设置页。
  5. 修改保存后通过 `GStorage.watchSettings([SettingsKeys.navigationTabs])` 立即生效；若当前所在 Tab 被隐藏，`ScaffoldMenu` 自动切换并导航到当前顺序下的第一个可见 Tab。
  6. 深链接支持：直接访问 `/library`（或 `/library/`）由根路由守卫重定向至 `/tab/library/`，`MenuRoute.indexForPath` / `exactIndexForPath` 同时匹配 `/tab/library*` 与 `/library*` 并按当前可见顺序精确高亮「媒体库」Tab。

---

## 3. 媒体库界面布局规格

### 3.1 顶部框架与双段切换器
- **标题栏**：原生 `SysAppBar`（`toolbarHeight: kToolbarHeight` = 56dp），标题「媒体库」，右侧按当前分段动态展示操作按钮（Jellyfin 段：刷新 + 服务器设置；本地文件段：有记录时显示清空记录）。
- **双段切换器**：复刻 Kazumi 原生 Material 3 Expressive `ConnectedButtonGroup<MediaLibrarySegment>`（`Jellyfin` / `本地文件`），默认高度 **40dp**（位于 36–40dp 区间），外侧全圆角、内侧 8dp 圆角、间距 2dp，窄屏（`< 600dp`）全宽居中（水平边距 12dp），宽屏（`>= 600dp`）左对齐限宽 `360dp`（水平边距 16dp）。

### 3.2 Jellyfin 分段规格
- **多地址探测状态条**：
  - 高度：标准字号下固定 **40dp**（严格 ≤ 44dp，`24 + textScaler.scale(16)`），圆角 12dp，`surfaceContainerLow` 底色。
  - 内容：服务器名 + 当前生效地址 authority + 探测延迟徽章（如 `18ms`，来源 `JellyfinService.lastProbeResults`，等宽数字）+ 右侧「重连」按钮（触发 `probeAndSelectServer(preferCached: false)` + 刷新库，探测中显示「探测中」无转圈）。
- **自适应海报墙列数断点**（`libraryPosterGridColumns(width)`）：

| 容器宽度 `constraints.maxWidth` | 列数 | 横向间距 | 纵向间距 | 左右外边距 |
|---|---|---|---|---|
| `< 400dp`（如 393dp 手机竖屏） | **3 列** | `8dp` | `10dp` | `12dp` |
| `400dp – 600dp`（大屏竖屏 / 折叠屏半屏） | **4 列** | `10dp` | `10dp` | `12dp` |
| `> 600dp`（手机横屏 / 平板 / 桌面） | **5 列** | `10dp` | `10dp` | `16dp` |

- **海报卡片规格**：
  - 外层单层 `Material(borderRadius: 12, clipBehavior: Clip.antiAlias)`，内层 `JellyfinPosterImage` 关闭重复裁切（`clipBehavior: Clip.none`）并按实际列宽传入 `cacheWidth: tileWidth` / `cacheHeight: tileWidth * 1.5`。
  - 海报区锁死 `2:3` 比例，叠加左上角类型徽章（剧集/电影）、右上角未看集数或已看勾标、底部 3dp 播放进度条。
  - 信息区：最多 2 行标题（`12.5sp`）+ 单行副标题（年份 + 剧集余集/电影时长 + 分辨率或评分规格徽章），`mainAxisExtent = tileWidth * 1.5 + 19 + textScaler.scale(53)` 保证同行齐底无溢出。
- **状态与交互**：
  - 加载态：`Skeletonizer.zone` 骨架屏（匹配状态条 + 自适应 3/4/5 列海报卡片骨架，无转圈，且仅在当前分段可见且未被覆盖时启用）。
  - 未配置空态：`GeneralEmptyState` + 可点按钮「去设置里填服务器地址」。
  - 刷新：沿用 `RefreshIndicator` 下拉刷新；多媒体库视图保留吸顶 `ChoiceChip` 筛选条；底部留白 `24dp + MediaQuery.paddingOf(context).bottom`。

### 3.3 本地文件分段规格
- **顶部操作区**：
  - 左侧「选择视频」主按钮（`FilledButton.icon`，最小高度 44dp），右侧记录数与 Android 已授权状态徽章。
  - Android 未授予直接存储访问权限时，下方展示高亮单行可点击提示条（`tertiaryContainer` 底色、圆角 12dp、点击直达系统存储授权）。
- **单列紧凑历史列表**：
  - 基于 `Expanded + ListView.builder` 虚拟化构建（零 `shrinkWrap`），底部留白 `24dp + MediaQuery.paddingOf(context).bottom`。
  - 行布局：左侧 **96dp × 54dp（16:9）** 缩略图卡片（含格式扩展名徽章、总时长徽章、底部 3dp 进度条）+ 中间标题（最多 2 行）、路径尾部（最多末 2 级目录 `…/目录A/目录B`）、时长进度/最近播放时间与外挂字幕徽章 + 右侧删除图标按钮。
  - 删除交互：支持点击删除按钮、**长按行**与**右向左滑动（`Dismissible`）**，所有删除路径均先弹出确认对话框，确认后再移除记录（不删除原视频文件）。

### 3.4 性能与功耗约束核查
- 全量新增/修改文件复检：`BackdropFilter` = **0**、`ImageFilter.blur` = **0**、`ShaderMask` = **0**、列表 `shrinkWrap: true` = **0**、常驻 `AnimationController` = **0**、`CircularProgressIndicator` / `LoadingIndicator` = **0**。
- 图片解码：`JellyfinPosterImage` 严格按 `tileWidth × (tileWidth * 1.5)` × `devicePixelRatio` 解码。
- 骨架屏仅在加载且页面可见时挂载，加载完成或切换分段/路由覆盖时即刻停止或卸载。

---

## 4. 验证与构建结果

- **全量静态分析**：`<tools-dir>\flutter\bin\flutter.bat analyze --no-pub` → **0 error / 0 warning**（198 条 `info` 均为 Flutter 3.50 基线已有的 `package:flutter/material.dart` 等 SDK 级提示，本轮改动 0 新增非基线告警）。
- **单元测试文件**：`test/navigation_tabs_test.dart` 已通过 `flutter analyze --no-pub`（0 issue）。（注：当前 Windows 宿主机未安装 Visual Studio C++ 工具链，Flutter 3.50 native assets 限制本地 `flutter test` 执行；在具备 C/C++ 工具链的环境可直接运行 `flutter test test/navigation_tabs_test.dart`。）
- **Release APK（android-arm64）**：
  - 构建命令：`<tools-dir>\flutter\bin\flutter.bat build apk --release --target-platform android-arm64`（230.8s，成功）
  - 产物路径：`<repo>\build\app\outputs\flutter-apk\app-release.apk`
  - 文件大小：`32,909,371` bytes（31.38 MB）
  - SHA256：`A65414F7AC155A03492A6CA995F10FE73584BA3EC28FA9EADEA166558E62FC93`

---

## 5. 回滚方式

> **注意**：当前工作区叠加在未提交的前三轮改造之上，请区分 **新增文件**、**仅本轮修改的跟踪文件（A 类）** 与 **与前三轮共享的修改文件（B 类）** 执行精准回滚，切勿对 B 类文件直接执行 `git checkout HEAD`。

### 5.1 删除本轮新增文件（8 个）
```powershell
Remove-Item -Recurse -Force `
  lib/pages/library, `
  lib/pages/settings/navigation_settings_page.dart, `
  test/navigation_tabs_test.dart, `
  docs/NAV_AND_LIBRARY.md
```

### 5.2 A 类文件直接回滚（3 个，前三轮未改动）
```powershell
git checkout HEAD -- lib/pages/router.dart lib/pages/init_page.dart lib/pages/onboarding/onboarding_page.dart
```

### 5.3 B 类文件按本轮变更点局部还原（5 个，保留前三轮改造）
| 文件路径 | 局部回滚要点 |
|---|---|
| `lib/services/storage/settings_keys.dart` | 移除 `SettingsKeys.navigationTabs` 声明及其在 `SettingsKeys.all` 中的条目（保留 `subtitle*` 与 `jellyfin*` 键）。 |
| `lib/pages/menu/menu.dart` | 移除 `_activeMenu` / `_currentLocation` / `_navSettingsSub` 监听与回落逻辑，恢复 4 项固定 `NavigationDestination` / `NavigationRailDestination`（保留第三轮 `height: 68`、横屏 `NavigationRail` 滚动与左侧 `removePadding`）。 |
| `lib/pages/index_module.dart` | 移除 `MediaLibraryTabState` 注册、`libraryModule` 挂载、`/library` 重定向路由，并将 `tabModule` 根守卫恢复为直接读取 `defaultStartupPage`（保留 `localModule` 与 `jellyfinModule`）。 |
| `lib/pages/settings/interface_settings.dart` | 移除「导航栏」`SettingsTile` 及 `defaultPageMap` 中的 `'/tab/library/': '媒体库'`（保留第三轮移动端分组布局）。 |
| `lib/pages/settings/settings_module.dart` | 移除 `'/interface/navigation'` 路由与导入（保留 `'/jellyfin'` 路由）。 |
