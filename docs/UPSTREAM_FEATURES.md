# 上游界面特性移植说明（可选开关版）

本文档记录将上游 `Predidit/Kazumi` 5 个界面相关 PR 移植到本工程（Flutter **3.50.1** 定制 fork）后的完整配置、架构、改动清单与回滚方案。

## 设计原则

- **默认全部关闭**：5 个特性均对应独立的 `SettingKey<bool>`（归属 `SettingGroup.interface`），默认值均为 `false`，安装后默认行为与移植前完全一致。
- **独立可开关、即时生效**：统一位于 **设置 → 界面 → 界面增强**，通过 `FeatureFlagBuilder` / `MultiFeatureFlagBuilder` 监听 Hive `setting` Box 的变更流（`GStorage.tryWatchSettings`），切换后无需重启应用即可即时生效。
- **关闭路径零残余**：每个开关关闭时，页面/组件/原生代码均严格走移植前的原始代码路径，不残留半套逻辑，确保本地播放、Jellyfin 媒体库、播放记忆（字幕贴底 + 原声优先）、底部 5 Tab 及导航拖动排序、Bangumi 搜索官方优先+镜像降级、以及零 `BackdropFilter`/零大列表 `shrinkWrap` 的基线不受影响。

---

## 5 个特性总览

| 序号 | 设置项名称 | 存储键（`SettingsKeys`） | 默认值 | 上游 PR & Head SHA | 生效时机 |
|---|---|---|---|---|---|
| 1 | 新发现页 | `featureNewHome` | `false`（关） | [#2715](https://github.com/Predidit/Kazumi/pull/2715) (`fc54bb52464d029963032fc8ea83596f282cd545`) | **即时生效**：通过 `MultiFeatureFlagBuilder` 监听变更，切回推荐 Tab 或页面处于活跃状态时立即切换为深夜蓝发现页（`DiscoveryHomeView`）与配套导航配色；关闭即刻恢复经典 `PopularPage` 番剧网格 |
| 2 | 胶囊样式 | `featureCapsuleAppBar` | `false`（关） | [#2924](https://github.com/Predidit/Kazumi/pull/2924) (`7154a568e80fa0e6c7d2f3d431afbc846c23a31a`) | **即时生效**：`ScaffoldMenu` 与 5 个主 Tab 页（推荐/时间表/追番/媒体库/我的）均监听该键，返回主界面后顶栏（`CapsuleAppBar`）与浮动胶囊底栏/侧边栏立即切换；关闭即刻恢复 `SysAppBar` 与标准导航栏 |
| 3 | 精简播放提示 | `featureCompactHud` | `false`（关） | [#2916](https://github.com/Predidit/Kazumi/pull/2916) (`e7675aec442c1a01b43d1c797dfbb223f4a03763`) | **即时生效**：`PlayerItemPanel`、`PlayerAdjustmentHud`、`PlayerSpeedHud` 均响应式监听，下次进入播放器或当前播放页触发亮度/音量/倍速 HUD 时立即使用精简样式（倍速顶距 `12.5`）；关闭即刻恢复原滑块/图标药丸样式（倍速顶距 `25`） |
| 4 | 波浪进度条 | `featureWavyProgress` | `false`（关） | [#2819](https://github.com/Predidit/Kazumi/pull/2819) (`ec5fcc54d02a40c15e9ba2e87e47309d7f5a0a4b`) | **即时生效**：所有替换点均通过 `AdaptiveLinearProgressIndicator` / `FeatureFlagBuilder` 响应式监听，切换后下载页、追番同步弹窗、同步反馈条、插件仓库/测试页、自动更新弹窗与经典推荐页加载条立即切换为 `WavyProgressIndicator`；关闭即刻恢复原生 `LinearProgressIndicator` |
| 5 | 沉浸式标题栏（Android 16） | `featureImmersiveBars` | `false`（关） | [#2495](https://github.com/Predidit/Kazumi/pull/2495) (`efe254d591ebe8ce2ede22c6cb0e3f83528ca060`) | **即时生效（Android 15/16+，API ≥ 35）**：切换开关时立即通过 `com.predidit.kazumi/caption_bar` MethodChannel 通知 `MainActivity.kt` 开启或清除透明融合式标题栏外观并更新顶部 inset，`AndroidCaptionBarTopPadding` 实时响应；应用重启时在 `AppWidget._initializePlatformIntegrations` 自动按已保存设置同步（关闭时启动零原生调用）；非 Android 或 API < 35 设备安全无副作用 |

---

## Flutter 3.50.1 兼容性记录

- 上游 5 个 PR 原始 SDK 约束各不相同（#2715 钉 `3.47.7`、#2819 钉 `3.47.9`、#2916/#2924 为 `>=3.50.1`），本工程统一运行在 **Flutter 3.50.1 / Dart 3.14.0**。
- **PR #2819 (`WavyProgressIndicator`)**：
  - 使用 Flutter 3.50.1 推荐的 `TickerMode.valuesOf(context).enabled`（替代已废弃的 `TickerMode.of(context)`）。
  - 省略上游仅用于开发预览的 `package:flutter/widget_previews.dart` 与 `@Preview` 辅助函数，保持生产组件干净无额外依赖。
- **PR #2924 (`CapsuleAppBar` & `ScaffoldMenu`)**：
  - 使用 Flutter 3.50.1 原生支持的 `dart:ui` `SemanticsRole.tabBar` / `SemanticsRole.tab`、`NavigationRail.scrollable`、`NavigationRail.trailingAtBottom`、`PinnedHeaderSliver`。
- **PR #2916 (`PlayerAdjustmentHud`)**：
  - 使用 Flutter 3.50.1 Material 3 `LinearProgressIndicator(stopIndicatorRadius: 0, trackGap: 0)`。
- **PR #2495 (`MainActivity.kt`)**：
  - 使用 `Build.VERSION_CODES.VANILLA_ICE_CREAM`（API 35）守卫与 `WindowInsets.Type.captionBar()`，与本工程 Android SDK 35/36/37 及 `flutter.compileSdkVersion` 完全兼容。
- **性能与渲染约束复核**：所有新增与修改文件均保持 **0 处 `BackdropFilter` / `ImageFilter.blur`**、**0 处大列表 `shrinkWrap: true`**。

---

## 逐文件改动说明

### 基础设施与设置入口

| 文件 | 改动说明 |
|---|---|
| `lib/services/storage/settings_keys.dart` | 新增 5 个独立布尔键 `featureNewHome`、`featureCapsuleAppBar`、`featureCompactHud`、`featureWavyProgress`、`featureImmersiveBars`（默认均为 `false`，归属 `SettingGroup.interface`）并注册到 `SettingsKeys.all`。 |
| `lib/services/storage/storage.dart` | 新增 `isSettingReady`、`tryGetSetting<T>`、`tryWatchSettings`，在 Hive `setting` Box 未打开的孤立单测环境下安全回退默认值而不抛 `LateInitializationError`。 |
| `lib/services/storage/feature_flags.dart` *(新增)* | 封装 `FeatureFlags` 静态访问器及 `FeatureFlagBuilder` / `MultiFeatureFlagBuilder` 响应式构建组件。 |
| `lib/pages/settings/interface_settings.dart` | 在 `设置 → 界面` 下新增「界面增强」分组与 5 个独立 `SettingsTile.switchTile` 开关（移动端与桌面端均展示），并在切换 `featureImmersiveBars` 时即时同步 `AndroidCaptionBar.setEnabled(...)`。 |

### 特性 1：新发现页（PR #2715，`featureNewHome`）

| 文件 | 改动说明 |
|---|---|
| `lib/pages/popular/popular_controller.dart` | 移植上游 `PopularController.withTagLoader` 构造、`_tagRequestId` 过时请求拦截、`_trendLoading` 并发防重、`try/finally` 状态回收、以及 `bangumiList` 去重（兼容现有 `popular_controller.g.dart`）。 |
| `lib/pages/popular/discovery_home_view.dart` *(新增)* | 完整移植 PR #2715 的发现页布局：深夜蓝（`#101827`）+ 面板蓝（`#1B2737`）+ 杏橙（`#FFB66B`）、桌面端固定顶栏与窗口拖拽/关闭按钮、6 个分类胶囊、搜索与时间表快捷入口、「✦ 本周焦点」焦点大卡、「正在热议」与「值得慢慢看」横向流、「更多发现」响应网格（`SliverGrid.builder`）。同时尊重本 fork 的 `showRating` 设置，并在与「胶囊样式」同开时自动适配底部浮动留白。 |
| `lib/pages/popular/popular_page.dart` | 通过 `MultiFeatureFlagBuilder` 调度：开启 `featureNewHome` 时渲染 `DiscoveryHomeView`（时间表快捷入口调用 `ScaffoldMenu.selectPath(context, '/timeline')`，兼容自定义 Tab 排序/隐藏）；关闭时完全走现有经典番剧网格路径。 |
| `lib/pages/menu/menu.dart` | 新增 `ScaffoldMenu.selectDestination` 与 fork 安全的 `ScaffoldMenu.selectPath`；当 `featureNewHome` 开启且当前处于 `/popular` 路由（按路由路径而非硬编码索引判断，兼容 Tab 拖动排序）时，底部/侧边导航栏同步应用深夜蓝 + 杏橙主题色（同时兼容经典导航与胶囊导航两种样式）。 |

### 特性 2：胶囊样式（PR #2924，`featureCapsuleAppBar`）

| 文件 | 改动说明 |
|---|---|
| `lib/bean/appbar/sys_app_bar.dart` | 新增 `CapsuleAppBar` 组件（顶部渐变遮罩 + 桌面拖拽 + `StadiumBorder` 胶囊容器包装 `SysAppBar`）；原 `SysAppBar` 实现保持完全不变。 |
| `lib/pages/menu/menu.dart` | 在 `featureCapsuleAppBar` 开启时切换为浮动胶囊底栏（`extendBody: true` + `_ElasticIndicatorTween` 弹性滑动指示器）与浮动胶囊侧边 `NavigationRail`（`scrollable: true`、`trailingAtBottom: true`），并完全基于本 fork 的动态 `_activeMenu.menuList` 驱动（完整保留 5 Tab、媒体库 Tab 与拖动排序/显隐）。关闭时完全走原 `NavigationBar` 与 `NavigationRail`。 |
| `lib/pages/popular/popular_page.dart` | 当 `featureNewHome == false && featureCapsuleAppBar == true` 时，`SliverAppBar` 切换为 `CapsuleAppBar` 弹性顶栏，并应用 `_ScrollToTopLocation` 避免 FAB 被浮动底栏遮挡。 |
| `lib/pages/collect/collect_page.dart` & `lib/pages/collect/collect_library_view.dart` | 开启时切换为 `extendBodyBehindAppBar: true` + `CapsuleAppBar` 与横屏/顶底 insets 适配，保留本 fork 的 `compactHeight` 与响应式网格；关闭时完全走原逻辑。 |
| `lib/pages/my/my_page.dart` & `lib/pages/my/my_space_view.dart` | 开启时切换为 `CapsuleAppBar` 与顶部/底部 insets 适配，完整保留本地播放与 Jellyfin 入口；关闭时完全走原逻辑。 |
| `lib/pages/timeline/timeline_page.dart` | 开启时切换为 `CapsuleAppBar`、`PinnedHeaderSliver` 顶部占位、透明 `_WeekHeaderDelegate` 及底部 insets 适配，保留 `seasonInAppBar` 与 `compactHeight`；关闭时完全走原逻辑。 |
| `lib/pages/library/media_library_page.dart` | 为本 fork 独有的第 5 个「媒体库」Tab（Jellyfin / 本地文件）同步适配 `CapsuleAppBar` 与顶部/横屏 `SafeArea`，避免开启胶囊样式后视觉割裂或内容被遮挡；关闭时完全走原逻辑。 |

### 特性 3：精简播放提示（PR #2916，`featureCompactHud`）

| 文件 | 改动说明 |
|---|---|
| `lib/pages/player/player_adjustment_hud.dart` | 为 `PlayerAdjustmentHud` 与 `PlayerSpeedHud` 增加可开关的精简分支（并保留完整 `_HudSliderTrackShape` / `_HudSliderThumbShape` 原实现）；暴露 `PlayerSpeedHud.topInset = 12.5`。开启时亮度/音量 HUD 为 160×50 居中轻量 `LinearProgressIndicator` 条，倍速 HUD 为 94×32 `'2.0x 倍速'` 轻量胶囊；关闭时完全走原实现。`PlayerSeekHud` 保持不变。 |
| `lib/pages/player/player_item_panel.dart` | 通过 `MultiFeatureFlagBuilder` 监听 `featureCompactHud`：开启时 `PlayerSpeedHud` 顶距改为 `PlayerSpeedHud.topInset`（`12.5`）并传入 `compact: true`；关闭时保持 `top: 25` 与 `compact: false`。完整保留字幕/音轨/解码/Jellyfin 转码档位与控制栏淡出卸载。 |

### 特性 4：波浪进度条（PR #2819，`featureWavyProgress`）

| 文件 | 改动说明 |
|---|---|
| `lib/bean/widget/wavy_progress_indicator.dart` *(新增)* | 移植 PR #2819 的 `WavyProgressIndicator` 与 `_WavyProgressPainter`，并提供响应式包装组件 `AdaptiveLinearProgressIndicator`（关闭时严格返回原 `LinearProgressIndicator`，开启时返回 `WavyProgressIndicator`）。 |
| `lib/pages/collect/collect_sync_dialog.dart` | 追番同步步骤进度条替换为 `AdaptiveLinearProgressIndicator`，关闭时保留原 `minHeight: 4` / `borderRadius` / `trackGap: 4`。 |
| `lib/pages/download/download_widgets.dart` | `DownloadRecordCard` 与 `DownloadEpisodeTile` 的进度条替换为 `AdaptiveLinearProgressIndicator`。 |
| `lib/pages/plugin_editor/plugin_catalog_view.dart` | 保留本 fork 现有 `RefreshIconButton`；开启 `featureWavyProgress` 且刷新已有规则目录时额外显示 `WavyProgressIndicator`，关闭时零变化。 |
| `lib/pages/plugin_editor/plugin_test_page.dart` | 插件测试进行中的线性进度条替换为 `AdaptiveLinearProgressIndicator`。 |
| `lib/pages/settings/sync/sync_settings_widgets.dart` | `SyncFeedback` 同步反馈条的进度指示器替换为 `AdaptiveLinearProgressIndicator`。 |
| `lib/services/update/auto_updater.dart` | 更新下载弹窗中的进度条替换为 `AdaptiveLinearProgressIndicator`。 |
| `lib/pages/popular/popular_page.dart` | 经典推荐页加载更多指示器在 `featureWavyProgress` 开启时切换为 `WavyProgressIndicator`，关闭时保持 `LinearProgressIndicator(minHeight: 4)`。 |

### 特性 5：沉浸式标题栏（Android 16）（PR #2495，`featureImmersiveBars`）

| 文件 | 改动说明 |
|---|---|
| `android/app/src/main/kotlin/com/example/kazumi/MainActivity.kt` | 保留 `DownloadDirectoryHandler` 与本 fork `LocalMediaHandler` 等全部逻辑；新增 `com.predidit.kazumi/caption_bar` MethodChannel（支持 `getCaptionBarTopInset` 与 `setImmersiveCaptionBarEnabled`），默认 `immersiveCaptionBarEnabled = false` 不改动窗口外观，仅在开关开启时（API ≥ 35）应用透明融合式标题栏并回传 `captionBar` 顶部 inset，关闭时立即清除 appearance 掩码并重置 inset 为 0。 |
| `lib/services/platform/android_caption_bar.dart` *(新增)* | 封装 `AndroidCaptionBar` 平台服务（`topInset`、`ensureInitialized`、`setEnabled`、`syncFromSettings`、`refresh`），在开关关闭时不产生任何平台通道调用。 |
| `lib/bean/widget/android_caption_bar_padding.dart` *(新增)* | 封装 `AndroidCaptionBarTopPadding`，响应式监听 `featureImmersiveBars`：关闭或非全屏/画中画时直接透传 `child`（零额外 `Padding`），开启时按 `topInset / devicePixelRatio` 施加顶部留白。 |
| `lib/pages/video/video_page.dart` | 保留本地播放、Jellyfin、`VideoPageLayout` 等全部改造，仅在加载/错误遮罩顶栏的 `EmbeddedNativeControlArea` 外层包裹 `AndroidCaptionBarTopPadding`。 |
| `lib/pages/player/player_item_panel.dart` | 由于本工程已将旧 `smallest_player_item_panel.dart` 统一合并入 `PlayerItemPanel`，直接在 `_buildTopControls` 中按 `featureImmersiveBars` 分支包裹 `AndroidCaptionBarTopPadding` 并调整 `requireOffset`，同时覆盖宽屏与紧凑模式；关闭时零包装透传。 |
| `lib/app_widget.dart` | 在 `_initializePlatformIntegrations` 中调用 `AndroidCaptionBar.syncFromSettings()`，仅当用户主动开启时于启动期恢复原生标题栏外观。 |

### 自动化测试

| 文件 | 改动说明 |
|---|---|
| `test/upstream_features_test.dart` *(新增)* | 覆盖 5 个键注册与默认值、5 个开关各自 ON/OFF 双路径渲染与响应式切换、`DiscoveryHomeView` 多尺寸/字体缩放/并发竞态/暗色错误可读性、`CapsuleAppBar` 覆盖 5 个 Tab 与动态 5 Tab 导航栏（含媒体库）、`PlayerAdjustmentHud`/`PlayerSpeedHud` 精简切换、`WavyProgressIndicator` 覆盖下载/同步/推荐页、以及 `AndroidCaptionBarTopPadding` 开关与 inset 响应。 |
| `test/interface_settings_features_test.dart` *(新增)* | 独立验证 `InterfaceSettingsPage` 「界面增强」分组中 5 个开关的交互切换与 Hive 持久化闭环。 |

---

## 回滚方法

### 1. 运行时单个特性回滚（推荐，无需重新编译）

前往 **设置 → 界面 → 界面增强**，关闭对应开关即可即时回滚该特性的全部界面与原生行为：

- 关闭 **新发现页**（`featureNewHome = false`）→ 回滚 PR #2715
- 关闭 **胶囊样式**（`featureCapsuleAppBar = false`）→ 回滚 PR #2924
- 关闭 **精简播放提示**（`featureCompactHud = false`）→ 回滚 PR #2916
- 关闭 **波浪进度条**（`featureWavyProgress = false`）→ 回滚 PR #2819
- 关闭 **沉浸式标题栏（Android 16）**（`featureImmersiveBars = false`）→ 回滚 PR #2495

### 2. 代码级回滚

若需彻底移除某一项特性代码，仅需按上表删除其对应新增文件并移除对应 `SettingsKeys.feature*` 分支即可；各特性间互不耦合，移除单项不会影响其余特性或本 fork 既有功能。

---

## 审查修复记录

以下记录独立审查报告中 3 个阻断项及顺手修问题的根因定位、修复方案与回归验证用例（全部已在修复前复现失败、修复后转绿）。

### 阻断项修复

#### 阻断 1：`PlayerSpeedHud` 热切换 `featureCompactHud` 崩溃

- **现象**：播放中且开启动画（`disableAnimations: false`）时，在线切换「精简播放提示」开关会触发 `BoxConstraints.lerp` 断言崩溃（`Cannot interpolate between finite constraints and unbounded constraints`）并污染元素树。
- **根因**：`lib/pages/player/player_adjustment_hud.dart` 中 `PlayerSpeedHud._buildHud` 的 `compact` 分支（固定 `width: 94, height: 32`）与标准分支（固定 `width: 94`，未指定 `height`）共享相同的外层组件结构（`IgnorePointer -> AnimatedOpacity -> AnimatedSlide -> AnimatedScale -> AnimatedContainer`）且无区分 `Key`。热切换时 Flutter 对 `AnimatedContainer` 执行就地更新，触发 `BoxConstraintsTween` 在有限高度与无界高度之间线性插值而触发断言。
- **修法**：为 `PlayerSpeedHud._buildHud` 的两条分支根节点 `IgnorePointer` 分别添加不同的 `ValueKey`（`ValueKey<String>('player_speed_hud_compact')` 与 `ValueKey<String>('player_speed_hud_standard')`），强制 Flutter 走组件替换而非就地更新。
- **验证用例**：`test/upstream_features_test.dart` → `PR #2916: 精简播放提示 (featureCompactHud) PlayerSpeedHud hot-toggles cleanly between compact (ON) and icon pill (OFF) with animations enabled`

#### 阻断 2：`WavyProgressIndicator` 静止态空转

- **现象**：当进度为 `0%` 或 `100%`（以及振幅为 0 的两端区间），或下载处于暂停 / 失败 / 等待状态时，`AnimationController` 仍以 60/120fps 持续调度帧，违反静止无常驻动画（LTPO 降至 1Hz）的性能约束。
- **根因**：
  1. `lib/bean/widget/wavy_progress_indicator.dart` 中 `_WavyProgressIndicatorState` 仅在 `didChangeDependencies` 无条件启动 `_controller.repeat()`，未判断 `value` 是否处于有效波形振幅区间（`0.1 < value < 0.95` 或 `value == null`），也未在 `didUpdateWidget` 响应 `value` 变化停止控制器。
  2. 组件缺少外部启停开关，下载页非活跃状态（已暂停 / 失败 / 等待）且处于中间进度时无法暂停动画。
- **修法**：
  1. 在 `WavyProgressIndicator` 与 `AdaptiveLinearProgressIndicator` 新增可选参数 `animate`（默认 `true`），并在 `_WavyProgressIndicatorState` 通过 `_hasWaveAmplitude` 与 `_syncAnimation()` 在 `didChangeDependencies` 及 `didUpdateWidget` 中统一控制：仅当 `animate == true`、处于有效振幅区间且未禁用动画/Ticker 时才 `repeat()`，否则停止 `_controller`（且 `animate: false` 时向 painter 透传 `reducedMotion` 以保证不定进度条仍有静态占位）。
  2. 在 `lib/pages/download/download_widgets.dart` 的 `DownloadRecordCard` 与 `DownloadEpisodeTile` 中，仅在存在 `downloading` / `resolving` 活跃下载时传 `animate: true`，其余非活跃状态（暂停 / 失败 / 等待）传 `animate: false`。
- **验证用例**：`test/upstream_features_test.dart` → `PR #2819: 波浪进度条 (featureWavyProgress) WavyProgressIndicator stays idle at 0 and 1 and stops for inactive downloads`

#### 阻断 3：`featureNewHome` + 隐藏「时间表」Tab 导致导航死锁

- **现象**：开启「新发现页」并在「导航栏」设置隐藏「时间表」Tab 后，点击发现页的「时间表」快捷按钮会导致 `RouterOutlet` 切至时间表页，但 `ScaffoldMenu` 的 `_selectedIndex` 仍停留在「推荐」（`0`）且底栏维持深夜蓝样式；此时再点「推荐」Tab 因 `index == _selectedIndex` 直接返回，造成「推荐」Tab 永久失效（导航死锁）。
- **根因**：`lib/pages/menu/menu.dart` 中 `ScaffoldMenu.selectPath` 在目标路径不在 `_activeMenu` 中（`exact == null`）时，直接调用 `shell._outletKey.currentState?.navigate(normalized)` 篡改了嵌套 `RouterOutlet` 的内容，却未同步（也无法同步到隐藏 Tab 的）`_selectedIndex` 与 `_currentLocation`。
- **修法**：
  1. 在 `lib/pages/index_module.dart` 注册顶层独立路由 `/timeline/`（通过 `provide` 独立注入 `TimelineController` 并渲染 `TimelinePage`，退出时自动回收；`SysAppBar` / `CapsuleAppBar` 自动展示返回按钮）。
  2. 在 `lib/pages/menu/menu.dart` 的 `ScaffoldMenu.selectPath` 中，当目标 Tab 被隐藏（`exact == null`）时改为 `context.pushNamed(standalonePath)` 独立入栈，不占用也不污染 `ScaffoldMenu` 的 Tab 状态与 `_selectedIndex`。
  3. 在 `lib/pages/timeline/timeline_page.dart` 中同步校正独立入栈与窄横屏场景下的侧边栏判断，避免胶囊模式下丢失左侧安全区留白。
- **验证用例**：`test/upstream_features_test.dart` → `PR #2715: 新发现页 (featureNewHome) DiscoveryHomeView timeline shortcut pushes standalone route without deadlocking hidden timeline tab`

### 顺手修项目

- **`CapsuleAppBar` 横屏/分屏边距**（`lib/bean/appbar/sys_app_bar.dart`）：仅在存在侧边 `NavigationRail`（横屏且 `width >= 600` 且非独立入栈页）时省略左侧常规边距，其余场景（含 `width < 600` 分屏与刘海屏）按 `MediaQuery.paddingOf(context)` 动态避让安全区。（用例：`CapsuleAppBar respects left safe-area notch in narrow landscape split-screen`）
- **`DiscoveryHomeView._artwork` 图片解码缓存尺寸**（`lib/pages/popular/discovery_home_view.dart`）：通过 `width.cacheSize(context)` 为 `CachedNetworkImage` 传入 `memCacheWidth`，避免原图常驻 `ImageCache`。（用例：`DiscoveryHomeView._artwork passes bounded memCacheWidth`）
- **焦点卡 2.0x 字体缩放溢出约束**（`lib/pages/popular/discovery_home_view.dart`）：为焦点卡底栏「查看详情」添加 `Expanded` + `Align(AlignmentDirectional.centerEnd)` + `maxLines: 1, overflow: TextOverflow.ellipsis` 约束，并按文本缩放同步扩展卡片高度，消除 2.0x 字体缩放下的水平/垂直溢出。（用例：`DiscoveryHomeView fits Size(...) at text scale 2.0`）
- **遗留预览文件清理**：移除非产品代码的 `test/home_preview_test.dart` 与 `test/goldens/home_phone.png`。
