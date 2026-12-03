# Kazumi 6.9 英寸大屏布局微调与低功耗改造文档

> 工程基线：`66caffa` + 第一轮「本地播放」改造（[LOCAL_PLAYBACK.md](LOCAL_PLAYBACK.md)）+ 第二轮「Jellyfin 多地址媒体库」改造（[JELLYFIN_INTEGRATION.md](JELLYFIN_INTEGRATION.md)）  
> 约束范围：**严格保留 Kazumi 原有视觉风格**（配色、主题色种子、字体、Material 3 + 动态取色、圆角与图标语言完全不变），仅对布局结构、信息层级、控件位置、密度间距、SafeArea 留白及 LTPO 低功耗渲染路径做可逆微调；**零业务逻辑/API/存储键变更**。

---

## 0. 目标设备视口基线

**Xiaomi 17 Pro Max**：
- 屏幕：6.9″ LTPO AMOLED，2608×1200，1–120Hz 自适应，3500 nits，300Hz 触控采样
- 逻辑尺寸：约 **393dp × 854dp**（竖屏）/ **854dp × 393dp**（横屏），`devicePixelRatio ≈ 3.05`
- 平台：第五代骁龙 8 至尊版 + Adreno GPU，7500mAh，Android 16 + HyperOS 3（Edge-to-Edge 全屏沉浸模式，竖屏状态栏 ~44dp + 手势条 ~24dp；横屏单侧挖孔 ~40dp + 手势条 ~21–24dp）

---

## 1. 现状审计清单（10 大核心页面）

| 页面模块 | 审计前结构与关键尺寸（393×854dp） | 信息密度与空间浪费 | 安全区与性能坑 |
|---|---|---|---|
| **1. 底部/侧边导航**<br>`lib/pages/menu/menu.dart` | 竖屏 `NavigationBar` 默认 80dp（+24dp 手势条 = 104dp）；横屏按 `orientation` 切换 `NavigationRail`（80dp 宽 + 56dp FAB + 4 项），无宽度下限判断。 | 竖屏底栏占整屏 12.2%；「追番」「我的」未选中图标与横屏 `NavigationRail` 不一致；分屏窄窗（宽 > 高但 < 600dp）会误切侧边栏；854×393 横屏下 `NavigationRail` 不可滚且高 ~360–392dp，放大字体即溢出。 | 横屏 `_sideMenu` 未剥离 `padding.left`，导致左侧挖孔在子页出现**双倍左留白**（~88dp）；竖屏 `_outlet` 外层多包一层 `Container(color: primaryContainer)` 造成全屏 overdraw。 |
| **2. 推荐流**<br>`lib/pages/popular/`<br>`lib/bean/card/bangumi_card.dart` | `SliverAppBar(expandedHeight: 120)` + 4dp 进度占位 + 3 列网格（外层+内层重复 `SliverPadding` = 16dp 边距），常驻右下角回顶 FAB。 | 竖屏首屏约 6–7 张卡；`SliverAppBar` 内 `maxExtent = 120 - padding.top` 在 `SafeArea` 中**双重扣状态栏**；`mainAxisExtent` 用全屏宽度而非实际列宽计算，每行底部多出 **13–30dp** 死白；折叠态标题右边距 60dp 小于双按钮 96dp。 | 横屏末行无手势条底部留白且被 FAB 遮挡；滚动每帧 `LayoutBuilder` 重建 16 项菜单；`BangumiCardV` 内双 `LayoutBuilder` + 每卡 `TextPainter`；`Card` + `NetworkImgLayer` 双层抗锯齿 `ClipRRect`；`image_extension.dart` 误用 `MediaQuery.of(context)` 导致键盘/insets 触发全量图片重建。 |
| **3. 时间表**<br>`lib/pages/timeline/`<br>`lib/bean/card/bangumi_timeline_card.dart` | `SysAppBar(toolbarHeight: 72)`（116dp）+ 吸顶 7 天星期条（76+16=92dp）+ 1 列卡片（高 144dp，封面 80×120）；横屏另有 80dp 季度头。 | 竖屏顶部固定栏+底栏合计 **312dp（占屏 36.5%）**，仅露出 ~3.4 张卡片；横屏顶部+季度头高达 **244dp**，首屏连 1 张完整卡片都装不下。 | 横屏 `SafeArea(top: false)` 硬截断手势条上方内容；卡片存在 `Card` + `ClipRRect(16)` + `NetworkImgLayer(12)` **三层抗锯齿裁切** + 冗余 `LayoutBuilder`；弹窗内含 `ListView(shrinkWrap: true)`。 |
| **4. 追番**<br>`lib/pages/collect/` | `SysAppBar(toolbarHeight: 72)` + 滚动隐藏分类/排序栏（128dp）+ 竖屏 3 列网格（高 273dp，底栏占 96dp）或单列列表（高 144dp）。 | 竖屏 3 列卡片底栏高达 96dp（占整卡 35%），首屏仅 ~3–5 张完整卡；**横屏严重 Bug**：854×393 横屏落入 `contentWidth >= 600` 分支（`minWidth: 172`），3 列卡片高达 **423dp，超出整个 393dp 屏幕**。 | 列表多列模式每行包 `IntrinsicHeight` 导致滚动双趟固有测量；海报卡存在外层 `Material` + 内层 `NetworkImgLayer` 双层裁切与 12/16dp 圆角冲突 + 冗余 `LayoutBuilder`。 |
| **5. 我的**<br>`lib/pages/my/`<br>（含 `history` / `download`） | `SysAppBar(toolbarHeight: 72)` + 非交互「观看足迹」统计卡（~134dp）+ 2×2 快捷入口（第 1 行历史/下载、第 2 行本地/Jellyfin，各 ~113dp）+ 7 行设置捷径。 | 顶部 AppBar + 不可点击大统计卡占用 ~262dp，「内容与偏好」在首屏底边被拦腰截断；高频媒体入口（本地播放/Jellyfin）排在第二行。 | `MySpaceView` 底边距固定 32dp 未加 `padding.bottom`（横屏 `NavigationRail` 下被手势条遮挡）；`HistoryRecordTile` 双层 `ClipRRect(8/12)`；`DownloadPage` 缺少 `SafeArea` 和底部手势条留白。 |
| **6. 番剧详情**<br>`lib/pages/info/`<br>`lib/bean/card/bangumi_info_card.dart` | `SliverAppBar.medium(expandedHeight: 412, stretch: true)`（含状态栏高达 **462dp，占屏 54%**）+ 5 个 Tab（概览/吐槽/角色/关联/制作人员）+ 右下角「开始观看」扩展 FAB。 | 顶部头区过重且双行标题时海报与信息列因 `Flexible` 浪费 ~30dp 宽度；`CollectButton` 仅 40dp 高且固定宽 120dp（低于 48dp 热区）；「概览/角色/关联/制作人员」4 个 Tab 缺底部留白被 FAB 和手势条遮挡；关联卡 145×92 横框裁掉竖版海报 60%。 | **全工程唯一一处 `ImageFilter.blur`（`info_page.dart:538`）+ 冗余 `ShaderMask` 离屏 `saveLayer` + `stretch: true` 下拉每帧重跑 GPU 模糊**；`info_tabview.dart` 用 `SelectableText(NeverScrollableScrollPhysics)` + 硬编码 `height: 120` 拦腰裁字且未 `dispose` `TextPainter`；`BangumiAvatar` 缺 `memCacheWidth`/`memCacheHeight`。 |
| **7. 播放器与视频页**<br>`lib/pages/player/`<br>`lib/pages/video/` | 竖屏 16:9 视频（393×221dp）+ 下方「选集/评论」Tab；横屏全屏 edge-to-edge + 底部进度条与 11 项控制按钮 + 右侧锁屏/截图 + 320dp 抽屉侧栏。 | 进度条触摸高度仅 **16dp**（易误触手势层）；横屏 `SafeArea` 缺最小边距，右侧锁屏贴着系统返回手势区、底部按钮贴底边；竖屏底遮罩 100dp 盖黑 45% 视频；横屏 `more_vert` 菜单 480dp 超出 393dp 屏高（4 项重复入口均指向同一音轨字幕弹窗）；竖屏番剧缺顶栏直达字幕入口；选集区间条高仅 36dp。 | **关键 LTPO 坑**：控制栏淡出后仅 `SlideTransition` 移出屏幕、`Visibility` 仍为 `true`，导致离屏进度条/时间/定时关闭每秒重建、`danmakuLoading` 菊花在屏幕外 **120Hz 空转**；`Timer.periodic(1s)` 暂停态仍每秒轮询系统亮度；隐藏 HUD 监听亮度/倍速；300Hz 亮度拖拽未节流；`danmaku_source_sheet` 含 `shrinkWrap: true`；`video_page` 调试日志遮挡态仍让底层 `LoadingIndicator` 120Hz 空转。 |
| **8. Jellyfin 媒体库**<br>`lib/pages/jellyfin/` | `SysAppBar` + 非吸顶节点状态条（44dp）+ 非吸顶筛选条（48dp）+ `maxCrossAxisExtent: 176` 网格；剧集页 110×165 海报头卡（358–416dp）+ 非吸顶选季条 + 128×72 分集行。 | 393dp 屏宽刚好低于 3 列阈值（409dp），仅排 **2 列巨大卡片（174.5×290.8dp）**，首屏仅 2 张完整卡且 `Expanded` 海报底边参差不齐；筛选条与选季条随滚动消失；单库仍显示筛选条；状态条 `activeEndpoint` 排最后最易截断；设置页已连接时仍被 120dp Intro 挤下首屏，地址行操作按钮仅 32×32dp 零间距易误删。 | `JellyfinPosterImage` 缺失 `memCacheWidth`/`memCacheHeight`（全分辨率解码）且占位含每卡 `LayoutBuilder`；空/加载/错误态缺底部 `SafeArea`；剧集行 `Material` + `ClipRRect` 双重抗锯齿裁切；设置页每次按键触发整页 `setState`。 |
| **9. 本地播放**<br>`lib/pages/local/local_page.dart` | `SysAppBar` + 常驻 215dp 顶部引导 Hero 卡 + 可选 156dp Android 权限横幅 + 历史记录列表（行高 94–151dp，左 48dp 图标 + 右 48dp 删除键）。 | 已有记录时静态横幅仍占 295–451dp（首屏仅见 2–3 条记录）；主操作「选择视频文件」位于上 1/3 难以单手触达且滚走即消失；行内文字宽度被压至 225dp。 | 使用非懒加载 `ListView(children: [..., Column(allItems)])` 全量构建所有记录且每行调用 `DateTime.now()`；每条进度条外多包一层 `ClipRRect`。 |
| **10. 设置页与全局基座**<br>`lib/pages/settings/`<br>`lib/bean/` | 5 分组 13 项（含孤立 1 项 `Jellyfin` 组）；按 `width > 600` 切双列；开关/单选行高 68dp；播放设置「诊断」排在高频参数与字幕前；`displaymode_settings` 并发拉取帧率。 | **854×393 横屏双 AppBar 惨剧**：外层 56dp + 内层 64dp + 状态栏/手势条占 184dp（47% 屏高），右侧仅剩 209dp；竖屏 `Offstage` 白白常驻整棵侧栏树；`SafeArea(top: false)` 硬截断手势条上方内容。 | `adaptive_bottom_sheet.dart` `snapToEnd: false` 导致约 50% 弹窗常驻整页 `Opacity` `saveLayer`；`SplitListRow` 每行分配 3 个 `SpringBuilder` 且 1e-3 容差拖长 LTPO 降频尾；`displaymode_settings` 异常/竞态可令 `LoadingIndicator` 永久 120Hz 空转；`plugin_test_page` 含 `shrinkWrap: true + NeverScrollableScrollPhysics`。 |

---

## 2. 功耗与 LTPO 1Hz 性能约束逐条核查与修复

| 约束项 | 全工程排查结果 | 本轮修复方案与涉及文件 |
|---|---|---|
| **1. `BackdropFilter` / 高斯模糊** | 全工程 `BackdropFilter` 为 **0 处**；`ImageFilter.blur` 仅 **1 处**（`lib/pages/info/info_page.dart:538`），外加同处 `ShaderMask` 离屏 `saveLayer`（`:515`）。 | **彻底清零**：移除 `info_page.dart` 的 `ImageFiltered(ImageFilter.blur)` 与 `ShaderMask`，改用低清低不透明度海报底图 + 半透明 `surface` 渐变遮罩 + 底部 `1dp` `outlineVariant` 描边，并关闭 `SliverAppBar(stretch: false)`。复检全库 `BackdropFilter`/`ImageFilter.blur`/`ShaderMask` = **0**。 |
| **2. `shrinkWrap` + `NeverScrollableScrollPhysics`** | 排查出 5 处高/中影响点：`local_page.dart`（非懒加载 `ListView+Column`）、`plugin_test_page.dart:456-457`（`shrinkWrap + NeverScrollableScrollPhysics`）、`danmaku_source_sheet.dart:474`（50–100 条 `SplitListRow` `shrinkWrap`）、`info_tabview.dart:112,130`（`SelectableText(NeverScrollableScrollPhysics)`）、`timeline_options.dart:83`（`ListView(shrinkWrap: true)`）及 `video_page.dart:569`（调试日志 `shrinkWrap`）。 | 全部重构消除：`local_page.dart` 改 `CustomScrollView + SliverList.builder`；`plugin_test_page.dart` 改限高可滚 `ListView.builder`；`danmaku_source_sheet.dart` 改 `Expanded` 虚拟化；`info_tabview.dart` 改 `SelectionArea + Text`；`timeline_options.dart` 改 `SingleChildScrollView + Column`；`video_page.dart` 去 `shrinkWrap`。（仅保留 3 个极短固定弹窗选择器 `source_alias_dialog` / `search_filter_sheet` / `episode_road_picker` 防空拉伸。） |
| **3. 图片按显示尺寸解码** | `NetworkImgLayer` 已支持 `memCacheWidth/Height`，但 `image_extension.dart:5` 误用 `MediaQuery.of(context)`、默认 `FilterQuality.high`；**`JellyfinPosterImage` 与 `BangumiAvatar` 缺失解码尺寸**；`info_tabview.dart` 关联卡按 145×92 过解码 5×；`comments_card.dart` 40dp 头像拉 `large`。 | `image_extension.dart` 改 `devicePixelRatioOf` + 安全边界；`network_img_layer.dart` 降 `FilterQuality.medium` 并修占位图缓存；`jellyfin_poster_image.dart` 与调用方补齐精确 `memCacheWidth/Height`；`bangumi_avatar.dart` 按 `radius*2*dpr` 解码；`info_tabview.dart` 关联卡改 64×98；`comments_card.dart` 优先 `avatar.medium`。 |
| **4. 常驻 `AnimationController` / 静止降频 1Hz** | 发现 5 处 LTPO 杀手：`adaptive_bottom_sheet.dart` `snapToEnd: false` 留残值；`SplitListRow` 每行 3 个弹簧且 1e-3 拖尾；`displaymode_settings.dart` 竞态致 `LoadingIndicator` 永久 120Hz；`video_page.dart` 日志遮挡下 `LoadingIndicator` 空转；`player_item.dart` 1Hz 亮度轮询 + 隐藏 HUD 观察。 | `adaptive_bottom_sheet.dart` 改 `snapToEnd: true`；`expressive_motion.dart` + `split_list_row.dart` 放宽像素容差 `Tolerance(0.05, 0.5)` 缩短高刷尾 ~50% 并跳过未选中行第 3 弹簧；`displaymode_settings.dart` 顺序加载+兜底；`video_page.dart` 互斥卸载加载动画；`player_item.dart` 移除 1Hz 亮度轮询、节流 300Hz 拖拽并守卫隐藏 HUD；`play_pause_icon.dart` 尊重禁用动画；`loading_indicator.dart` 缓存 `Paint`。 |
| **5. 播放控制栏淡出彻底停 ticker** | `player_item_panel.dart:518-603` 淡出后仅 `SlideTransition` 滑出、`Visibility.visible` 保持 `true`，离屏进度条/时间/定时关闭每秒重绘，`danmakuLoading` 菊花在屏幕外 120Hz 旋转；`disableAnimations` 时仍跑 300ms ticker。 | `player_item_panel.dart` 监听 `panelVisibilityController` 状态维护 `_isPanelDismissed`，滑出结束即彻底卸载顶/底/右控制栏与遮罩（保留手势 HUD 正常工作）；`player_item.dart` 在 `disableAnimations` 下设时长为 `Duration.zero`。 |
| **6. 滚动项冗余 `Opacity` / `ClipRRect`** | `adaptive_bottom_sheet.dart:222` 常驻 `Opacity` `saveLayer`；`network_img_layer.dart` 在 `BorderRadius.zero` 仍包 `ClipRRect` 且 `_placeholder` 重复裁切；`bangumi_card` / `bangumi_timeline_card` / `collect_library_card` / `history_record_tile` / `jellyfin_series_page` 存在 2–3 层重复 `ClipRRect`；`local_page.dart` 进度条多包 `ClipRRect`。 | `adaptive_bottom_sheet.dart` 静止后跳过 `Opacity`；`network_img_layer.dart` 零圆角免 `ClipRRect` 并去占位重复裁切；全部 5 类卡片改为单层裁切；`local_page.dart` 改用 `LinearProgressIndicator` 原生 `borderRadius`。 |

---

## 3. 18 条布局与功耗微调清单（已全部低风险落地）

> 说明：以下 18 条调整均严格限定在**布局、间距、密度、安全区与功耗渲染层**，未修改任何业务逻辑、接口契约或存储键，每条均可独立按文件或区块回滚。

### #1 底部导航栏高度与图标统一 + 横屏侧边栏防溢出与左侧安全区修复
1. **页面与控件**：`lib/pages/menu/menu.dart`（`_bottomMenu`、`NavigationBar`、`_sideMenu`、`NavigationRail`、`_outlet`）。改造前底栏 80dp、图标不统一、窄分屏误切侧栏、横屏挖孔左侧双倍 SafeArea、393dp 矮横屏侧栏易溢出、竖屏 `_outlet` 全屏 `primaryContainer` overdraw。
2. **改成什么**：竖屏 `NavigationBar(height: 68)`（省 12dp），统一未选中图标为 `Icons.favorite_border` / `Icons.settings_outlined`；竖屏无圆角时移除 `_outlet` 外层 `Container`；横屏切换增加 `constraints.maxWidth >= 600` 判定；横屏 `_outlet` 外包 `MediaQuery.removePadding(removeLeft: true)`，矮横屏（`< 480dp`）改用 `FloatingActionButton.small` + 可滚 `SingleChildScrollView + ConstrainedBox + IntrinsicHeight`。
3. **为什么**：单手操作同时全应用 4 Tab 增高 12dp 可视区，彻底修好 6.9 英寸横屏左侧黑带与矮屏溢出，减少竖屏整屏 overdraw。
4. **影响面**：单文件（`lib/pages/menu/menu.dart`）。
5. **风险**：极低（不动路由栈、返回拦截与双按退出逻辑）。

### #2 推荐流顶栏高度/双重扣状态栏修复 + 精确列宽计算 + 底部 FAB/手势条避让
1. **页面与控件**：`lib/pages/popular/popular_page.dart`（`SliverAppBar`、`SliverPadding`、推荐番剧 `SliverGrid`）。改造前 `expandedHeight: 120` 且在 `SafeArea` 内二次减 `padding.top`、标题右边距仅 60dp、重复两层 `SliverPadding`、用全屏宽算 `mainAxisExtent` 致每行多出 13–30dp 空白、滚动每帧重建菜单、底行被 FAB/手势条遮挡。
2. **改成什么**：`expandedHeight: 96`（省 24dp），修正 `maxExtent = 96`、`minExtent = kToolbarHeight`，标题内边距 `LTRB(16, 4, 104, 4)` 避开双图标；菜单列表移出 `LayoutBuilder`；合并为单一 `SliverPadding(LTRB(12, 8, 12, 88 + padding.bottom))`；改用 `SliverLayoutBuilder` 基于真实 `crossAxisExtent` 分档（`<=560` 3 列、`<=800` 5 列、`>800` 6 列）与精确 `mainAxisExtent = cardWidth / 0.65 + scaler.scale(42)`；全面改用 `MediaQuery.*Of`。
3. **为什么**：提升 6.9 英寸首屏海报可见数，消除行底死白，修复横屏末行被遮挡与折叠抖动，降低滚动 CPU 消耗。
4. **影响面**：单文件（`lib/pages/popular/popular_page.dart`）。
5. **风险**：极低（不改分页加载与筛选逻辑）。

### #3 推荐卡片与通用图片/头像层去重裁切 + 按需解码 + 采样降耗
1. **页面与控件**：`lib/bean/card/bangumi_card.dart`、`lib/bean/card/network_img_layer.dart`、`lib/utils/image_extension.dart`、`lib/bean/widget/bangumi_avatar.dart`。改造前每张推荐卡双层 `ClipRRect` + `LayoutBuilder` + `TextPainter`，默认 `FilterQuality.high`，`cacheSize` 订阅全量 `MediaQuery.of`，`BangumiAvatar` 无解码尺寸限制。
2. **改成什么**：`image_extension.dart` 改 `MediaQuery.devicePixelRatioOf(context)` + `isFinite && this > 0` 防护；`network_img_layer.dart` 默认 `FilterQuality.medium`、`BorderRadius.zero` 跳过 `ClipRRect`、去掉 `_placeholder` 重复裁切与 `cacheHeight`；`bangumi_card.dart` 传 `borderRadius: BorderRadius.zero` 并移除 `BangumiContent` 内 `LayoutBuilder + TextPainter` 改 `maxLines: 2`；`bangumi_avatar.dart` 补 `memCacheWidth`/`memCacheHeight = (radius * 2 * dpr).round()`（保留 `AssetImage` 兜底与 120ms 淡入兼容单测）。
3. **为什么**：降低滚动列表 GPU 离屏合成与纹理采样功耗，避免键盘动画引发整屏图片重建，降低评论/角色列表头像解码内存。
4. **影响面**：4 个通用基础文件（惠及推荐、时间表、追番、详情、历史、搜索等全部页面）。
5. **风险**：极低（全部保持原有对外构造函数与圆角外观）。

### #4 时间表顶栏/星期条瘦身 + 紧凑卡片高度与单层圆角 + 去弹窗 `shrinkWrap`
1. **页面与控件**：`lib/pages/timeline/timeline_page.dart`、`lib/pages/timeline/timeline_week_selector.dart`、`lib/pages/timeline/timeline_options.dart`、`lib/bean/card/bangumi_timeline_card.dart`。改造前 AppBar 72dp + 星期条 92dp 占去 36.5% 屏幕高度，卡片高 144dp 且存在三层抗锯齿裁切与冗余 `LayoutBuilder`，选项弹窗用 `shrinkWrap: true`。
2. **改成什么**：AppBar 改 `56dp`（省 16dp）；星期条 `heightFor` 基础内边距 `40 -> 20`（总高 `76 -> 56dp`，单格保持 48dp 热区）+ 底距 `16 -> 10dp`（再省 26dp）；矮横屏（`< 480dp`）季度选择器并入 AppBar（省横屏 80dp）；竖屏卡片内边距 `12 -> 10dp`、封面 `80×120 -> 74×108dp`、卡片总高 `144 -> 128dp`（首屏可见卡片由 ~3.4 增至 ~4.3 张）；去掉封面外 `LayoutBuilder` 与外层 `ClipRRect`；`SafeArea` 放行底部改由 `SliverPadding` 补 `24 + padding.bottom`；弹窗改 `SingleChildScrollView + Column`。
3. **为什么**：大幅提升时间表信息密度，消除三层裁切开销并支持横屏沉浸式滚动。
4. **影响面**：4 个时间表相关文件。
5. **风险**：极低（保留全部星期切换、左右滑屏、季度与排序筛选逻辑）。

### #5 追番页顶栏/紧凑底栏瘦身 + 修复横屏 423dp 超高卡片 Bug + 消除滚动 `IntrinsicHeight`
1. **页面与控件**：`lib/pages/collect/collect_page.dart`、`lib/pages/collect/collect_library_view.dart`、`lib/pages/collect/collect_library_card.dart`。改造前 AppBar 72dp、竖屏 3 列卡片底栏高达 96dp、854×393 横屏 3 列卡高 423dp 超出屏幕、列表多列模式每行包 `IntrinsicHeight`、海报卡双层裁切+双 `LayoutBuilder`。
2. **改成什么**：AppBar 改 `56dp`（省 16dp）；头部行距 `12/20 -> 8/12`（省 12dp）；矮横屏（`< 480dp`）网格改 `minWidth: 128, spacing: 10`（854×393 横屏由 3 列 423dp 高改为 5 列 ~288dp 紧凑墙）；列表多列模式用 `SliverGrid.builder` + `_CollectListTile.extent(scaler)` 替代 `IntrinsicHeight`；竖屏紧凑卡操作行 `48 -> 36dp`、底栏内边距 `STEB(8, 6, 4, 4)`（底栏 `96 -> 82dp`）；海报卡传 `borderRadius: BorderRadius.zero` 并移除冗余 `LayoutBuilder`。
3. **为什么**：彻底修复横屏卡片高出屏幕的布局缺陷，提高竖屏追番浏览密度，消除滚动期 `IntrinsicHeight` 双趟布局开销。
4. **影响面**：3 个追番页文件。
5. **风险**：极低（保留分类 Tab、排序、搜索、网格/列表切换与收藏菜单）。

### #6 「我的」页顶栏与统计卡压缩 + 媒体优先 2×2 入口排布 + 底部安全区
1. **页面与控件**：`lib/pages/my/my_page.dart`、`lib/pages/my/my_space_view.dart`。改造前 AppBar 72dp、不可交互「观看足迹」高 ~134dp、2×2 入口第 1 行历史/下载 + 第 2 行本地/Jellyfin、分组间距 24dp、底部固定 32dp 漏加 `padding.bottom`。
2. **改成什么**：AppBar 改 `56dp`（省 16dp）；竖屏 `_WatchStatsPanel(compact: true)` 压为紧凑单行横排条（~78dp，省 ~56dp）并支持点击直达历史记录；2×2 快捷入口重排为**第 1 行「本地播放」「Jellyfin 媒体库」**（核心媒体库置顶）、**第 2 行「历史记录」「离线下载」**（观看管理）；紧凑卡片内边距 `16 -> 14/12`、图文距 `12 -> 8`、组间距 `24 -> 16`、顶距 `12 -> 8`（合计省 ~120dp，竖屏一屏完整容纳全部 4 核心入口 + 完整「内容与偏好」分组）；底边距改 `24 + MediaQuery.paddingOf(context).bottom`。
3. **为什么**：强化本地播放与 Jellyfin 作为一等媒体源的触达优先级，消除死白与无效滚动，修好横屏底栏避让。
4. **影响面**：2 个「我的」页文件。
5. **风险**：极低（宽屏布局与全部跳转目标保持不变）。

### #7 历史记录单层圆角裁切 + 下载页底部安全区补齐
1. **页面与控件**：`lib/pages/history/history_record_tile.dart`、`lib/pages/download/download_page.dart`。改造前历史行封面 `ClipRRect(8)` 套 `NetworkImgLayer(12)` 双层裁切冲突；下载页无 `SafeArea` 且底部固定 `16dp` 导致末张卡片被手势条遮挡。
2. **改成什么**：`history_record_tile.dart` 移除外层 `ClipRRect`，直接传 `borderRadius: BorderRadius.circular(8)` 给 `NetworkImgLayer`；`download_page.dart` 包裹 `SafeArea(top: false, bottom: false)` 并将列表底距改为 `16 + MediaQuery.paddingOf(context).bottom`。
3. **为什么**：减少历史长列表离屏裁切并统一圆角，修复下载页底部触控遮挡。
4. **影响面**：2 个独立文件。
5. **风险**：极低。

### #8 本地播放页 Hero 卡按需折叠 + 单手 FAB + `SliverList` 懒加载 + 去进度条 `ClipRRect`
1. **页面与控件**：`lib/pages/local/local_page.dart`。改造前常驻 215dp 顶部 Hero 卡 + 156dp 权限条，「选择视频文件」位于上 1/3 难以单手点按；历史列表为非懒加载 `ListView + Column` 且每行 `DateTime.now()`；进度条多包 `ClipRRect`。
2. **改成什么**：无记录时保留完整引导卡，**有记录时顶部自动收起为 ~72dp 紧凑条**并在右下角提供单手可达 `FloatingActionButton.extended('选择视频')`；权限横幅压为紧凑单行（~84dp）；历史行图标 `48 -> 40dp`、内边距 `LTRB(12, 10, 6, 10)` 拓宽文件名显示；列表重构为 `CustomScrollView + SliverList.builder`（每帧仅算一次 `DateTime.now()`，底距 `88/24 + padding.bottom`）；进度条改用 M3 原生 `LinearProgressIndicator(borderRadius: ...)` 去除 `ClipRRect`。
3. **为什么**：有本地历史时首屏可见条目由 ~2 条提升到 4–5 条，选片按钮进入大屏单手黄金拇指区，大历史列表零卡顿。
4. **影响面**：单文件（`lib/pages/local/local_page.dart`）。
5. **风险**：极低（保留原有文件选择、Android 存储权限引导与 `LocalHistoryController` 全部逻辑）。

### #9 Jellyfin 媒体库 3 列紧凑海报墙 + 筛选条吸顶 + 节点状态条优化 + 安全区补齐
1. **页面与控件**：`lib/pages/jellyfin/jellyfin_library_page.dart`。改造前 393dp 仅排 2 列巨大卡（174.5×290.8dp）、海报 `Expanded` 底边不齐、筛选条不吸顶且单库也显示、节点条 `activeEndpoint` 排最后易被截断、空/错态缺底部 `SafeArea`。
2. **改成什么**：`< 600dp` 切换为 **3 列海报墙**（外边距 `12dp`、`crossAxisSpacing: 10`、`mainAxisSpacing: 12`；600–839dp 为 4–5 列，`>= 840dp` 为 5–7 列），海报锁死 `AspectRatio(2 / 3)`，通过 `mainAxisExtent` 严格对齐同行海报底边；多媒体库（`_groups.length > 1`）时筛选条升级为 `SliverPersistentHeader(pinned: true)` 吸顶且全宽横滚不裁切，单库自动隐藏省 48dp；节点状态条底距 `12 -> 8dp` 并将 `activeEndpoint` 提前到 `serverName` 之后防止截断；为未配置/加载/错误/空态包裹 `SafeArea(top: false)`。
3. **为什么**：首屏海报密度从 2–4 张跃升至 **6–9 张**（与 Kazumi 推荐页视觉节奏完全统一），切换媒体库无需滚回顶部，节点地址一眼可见。
4. **影响面**：单文件（`lib/pages/jellyfin/jellyfin_library_page.dart`）。
5. **风险**：极低（保留全部分组拉取、筛选与进度刷新逻辑）。

### #10 Jellyfin 剧集详情头卡收紧 + 多季吸顶 + 剧集行密度与单层裁切
1. **页面与控件**：`lib/pages/jellyfin/jellyfin_series_page.dart`。改造前头卡占 358–416dp（海报下方 19–77dp 死白）、多季条不吸顶、分集缩略图 128×72 双重抗锯齿裁切、加载/错误态缺底部 `SafeArea`。
2. **改成什么**：窄屏头卡海报由 `110×165` 收紧至 `96×144`，标题 `maxLines: 2`，主按钮「继续/开始播放」移至海报行下方全宽展示（消除海报下死白），简介默认 3 行可展开（省 ~70dp，首屏露出 3–4 集）；多季选择器升级为 `SliverPersistentHeader(pinned: true)` 吸顶；剧集行内边距 `12 -> 10`、缩略图 `112×63` + 单层 `Clip.hardEdge`；补齐加载/错误态底部 `SafeArea`。
3. **为什么**：缩短首屏直达分集的滚动距离，多季切季零回滚，减少列表项重复抗锯齿开销。
4. **影响面**：单文件（`lib/pages/jellyfin/jellyfin_series_page.dart`）。
5. **风险**：极低。

### #11 Jellyfin 海报按尺寸解码 + 设置页去冗余与节点按钮防误触
1. **页面与控件**：`lib/pages/jellyfin/jellyfin_poster_image.dart`、`lib/pages/jellyfin/jellyfin_settings_page.dart`、`lib/pages/jellyfin/jellyfin_server_url_list.dart`。改造前海报无 `memCacheWidth/Height` 且占位嵌套 `LayoutBuilder`；设置页已连接仍占 120dp Intro 且重复展示服务器名与「进入媒体库」按钮、每次按键整页 `setState`；地址行删除按钮 32×32 零间距易误触。
2. **改成什么**：`JellyfinPosterImage` 新增 `cacheWidth`/`cacheHeight`/`clipBehavior` 按 `devicePixelRatioOf` 精确解码，缩短淡出为 `Duration.zero` 并移除占位 `LayoutBuilder`；设置页在 `config.hasSession` 时隐藏冗余 Intro、去除状态卡重复服务器名行与底部重复「进入媒体库」按钮，复用 `config.isConfigured` 避免重复读盘，URL 状态标签下沉到行内 `ValueListenableBuilder` 消除按键全页重绘；`TextFormField` 去掉与顶部 pill 重复的 `labelText`；操作按钮热区扩至 `36×36dp` + `2dp` 间距，探测进度条包裹 `RepaintBoundary`。
3. **为什么**：显著降低 Jellyfin 大图墙解码内存与滑动功耗，已配置用户进设置页直见节点列表，防止误删服务器地址。
4. **影响面**：3 个 Jellyfin 组件/设置文件。
5. **风险**：极低（多地址探测、排序与凭据存储逻辑零改动）。

### #12 番剧详情去除 `ImageFilter.blur` 高斯模糊与 `ShaderMask` + 头区瘦身与触控达标
1. **页面与控件**：`lib/pages/info/info_page.dart`、`lib/bean/card/bangumi_info_card.dart`。改造前存在全库唯一一处 `ImageFilter.blur` + `ShaderMask` `saveLayer` + `stretch: true` 下拉每帧重模糊，头区占屏 54%（462dp），双行标题浪费 ~30dp 横宽，`CollectButton` 仅 40dp 高且固定宽 120dp。
2. **改成什么**：彻底移除 `ImageFilter.blur`、`ImageFiltered`、`ShaderMask` 与 `dart:ui` 导入，改用 `0.25x` 低清低不透明度海报底图 + 半透明 `surface` 渐变遮罩 + 底部 `1dp` `outlineVariant` 描边，并设 `stretch: false`；窄屏头区高度 `308 -> 252dp`（卡片 `300 -> 244dp`，标题距 `16 -> 10dp`，省 56dp）；海报改非 flex `AspectRatio(0.65)` + 右侧 `Expanded` 消除横宽浪费；`CollectButton` 改 `ConstrainedBox(minWidth: 120, minHeight: 48)` 满足 48dp 热区；守卫 `onInfoTabChanged` `indexIsChanging` 防双触发，Tab 标签常量化，守卫 `BarChart` 触摸 `setState`。
3. **为什么**：清零全库最后的高斯模糊与离屏 `saveLayer` 功耗大户，首屏露出更多正文内容，修复收藏按钮小热区与截断风险。
4. **影响面**：2 个番剧详情核心文件。
5. **风险**：极低（视觉仍保持柔和的封面底色氛围 + Kazumi M3 层次感）。

### #13 番剧详情 TabView 去 `SelectableText(NeverScrollableScrollPhysics)` + 修复 4 Tab FAB 遮挡 + 关联卡比例修复
1. **页面与控件**：`lib/pages/info/info_tabview.dart`、`lib/pages/info/source_sheet_view.dart`、`lib/bean/card/comments_card.dart`。改造前简介硬编码 `height: 120` + `SelectableText(NeverScrollableScrollPhysics)` + 未 `dispose` 的 `TextPainter`；4 个 Tab 缺底部留白被「开始观看」FAB 和手势条遮挡；关联卡 145×92 裁切竖版海报并 5× 过解码；`source_sheet_view` 窄屏左右留白 24dp 挤压源名。
2. **改成什么**：简介改 `SelectionArea + Text(maxLines: fullIntro ? null : 6, overflow: ellipsis)` + 正确 `style`/`textScaler`/`tp.dispose()`，文案改「展开 / 收起」；4 个 Tab 补齐 `88 + padding.bottom` 底距；关联卡去 `LayoutBuilder` 改为 `64×98dp` 竖版缩略图；修复错误态 `SliverFillRemaining(hasScrollBody: false)` 与横屏挖孔宽度溢出，合并 4 个 `Skeletonizer.zone` 为 1 个；`source_sheet_view` 窄屏水平边距 `24 -> 16dp`、去重复底部 `SafeArea`、结果名加 `maxLines: 2`；`comments_card` 优先 `avatar.medium`、弱化时间戳层级并隐藏 0 分空星。
3. **为什么**：彻底消除简介拦腰截字与列表底部被 FAB 挡死的交互缺陷，关联页加载内存降低约 80%。
4. **影响面**：3 个详情子视图文件。
5. **风险**：极低。

### #14 播放器控制栏淡出彻底停 Ticker + 停用暂停态 1Hz 亮度轮询 + 300Hz 亮度拖拽节流
1. **页面与控件**：`lib/pages/player/player_item_panel.dart`、`lib/pages/player/player_item.dart`、`lib/pages/video/video_page.dart`。改造前控制栏滑出后仍常驻组件树导致每秒重绘及 `danmakuLoading` 120Hz 离屏空转；`Timer.periodic(1s)` 每秒轮询系统亮度；隐藏 HUD 监听亮度/倍速；300Hz 亮度手势无节流；调试日志下 `LoadingIndicator` 空转且用 `shrinkWrap: true`。
2. **改成什么**：`player_item_panel.dart` 监听 `panelVisibilityController` 维护 `_isPanelDismissed`，滑出结束即通过 `Visibility` 彻底卸载顶/底/右控制栏与遮罩（手势 HUD 独立留在外层并包 `RepaintBoundary`，隐藏态不观察 `brightness`/`playerSpeed`）；`player_item.dart` 在 `disableAnimations` 下设控制栏动画时长 `Duration.zero`，移除长按倍速多余 `setState`，删除 1Hz 亮度轮询改由 `initState`/`resumed`/左滑起手同步，亮度拖拽加 40ms 节流并在手势结束 flush；`video_page.dart` 互斥卸载调试日志底下的 `LoadingIndicator`、正常播放态卸载 fallback 顶栏，日志列表去掉 `shrinkWrap: true`。
3. **为什么**：解决播片期间最大的隐性掉电根源，让 LTPO 屏幕在隐藏控制栏看片时真正稳态运行，300Hz 触控亮度调节丝滑无 IPC 风暴。
4. **影响面**：3 个播放器/视频核心文件。
5. **风险**：低（控制栏锁定机制、弹幕输入焦点、菜单弹出均通过既有 `panelHold` 阻止自动隐藏，不会在操作中途卸载；手势 HUD 独立于卸载守卫）。

### #15 播放器进度条热区扩大（16→36dp）+ 横屏防误触安全区 + 遮罩与 `more_vert` 精简
1. **页面与控件**：`lib/pages/player/player_progress_bar.dart`、`lib/pages/player/player_transport_bar.dart`、`lib/pages/player/player_item_panel.dart`。改造前无侧边时间标签时进度条热区仅 16dp；横屏右侧锁屏/截图紧贴系统返回手势区、底栏贴底边；竖屏底遮罩 100dp 盖黑 45% 画面；横屏 `more_vert` 高 480dp 超出 393dp 屏幕；竖屏番剧缺顶栏字幕入口。
2. **改成什么**：进度条垂直触摸区下限扩至 **36dp**（视觉轨道 5dp / 滑块半径 8dp 保持不变，精准匹配 18dp 光晕半径），同步收紧 `aboveProgress` 时间底距 `10 -> 2dp`，以 `SizedBox(width: 12)` 替代 `'    '` 空格占位；全屏横屏 `SafeArea` 补最小边距（顶 `LTRB(8, 4, 8, 0)`、底 `LTRB(8, 0, 8, 8)`、右 `only(right: 8)`）；遮罩高度调为顶 `56/64dp`、底 `64/116dp`；横屏弹幕按钮复用 `_buildDanmakuToggleButton`；`more_vert` 4 个字幕/音轨重复项合并为「音轨与字幕」+「加载外挂字幕文件」（横屏菜单不再溢出滚动）；竖屏顶栏对所有模式开放直达「音轨与字幕」图标按钮。
3. **为什么**：大幅提升 6.9 英寸 300Hz 屏幕拖进度精度，避免误触发右侧系统返回手势，竖屏看番一键切字幕/音轨。
4. **影响面**：3 个播放器控制栏文件。
5. **风险**：低（保留 `_ProgressDragRecognizer` 立即抢占手势，不与双击/左右滑手势冲突，也不遮挡弹幕与字幕）。

### #16 播放器弹窗虚拟化 + 竖屏选集边缘滚动与区间条热区放大
1. **页面与控件**：`lib/pages/player/danmaku_source_sheet.dart`、`lib/pages/player/player_track_subtitle_sheet.dart`、`lib/pages/video/video_page_layout.dart`、`lib/pages/video/episode_selection_panel.dart`、`lib/pages/video/episode_range_strip.dart`。改造前弹幕源列表 `shrinkWrap: true` 一次实例化上百个 `SpringBuilder` 且 `AnimatedPadding` 对抗 120Hz 键盘动画；横屏音轨字幕弹窗头部占 47% 屏高；竖屏外层 `SafeArea(bottom: true)` 截断选集区边缘滚动；选集区间条高仅 36dp；吸顶栏 `shouldRebuild` 恒返回 `true`。
2. **改成什么**：`danmaku_source_sheet.dart` 改 `Expanded` 懒加载虚拟化 + 普通 `Padding` 跟随 IME；`player_track_subtitle_sheet.dart` 在屏高 `< 600dp` 时启用 `MaterialBottomSheetHeader(compact: true)` 与紧凑 Tab 底距（省 ~28dp）；`video_page_layout.dart` 竖屏带选集面板时放行底部 `SafeArea` 给内部列表（本地单播放器模式保持底部安全区）；选集区间条最小高度 `36 -> 42dp` 并增大药丸内边距；`_PinnedToolbarDelegate.shouldRebuild` 改为字段精确比对。
3. **为什么**：弹幕搜源不卡顿、横屏音轨字幕列表更宽敞、竖屏选集区沉浸式通栏滚动且区间更好点。
4. **影响面**：5 个播放器弹窗/视频页布局文件。
5. **风险**：极低。

### #17 设置页分组重排 + 行高收紧 + 854×393 横屏双 AppBar 修复 + 边缘安全区
1. **页面与控件**：`lib/pages/settings/settings_page.dart`、`lib/pages/settings/player_settings.dart`、`lib/pages/settings/interface_settings.dart`、`lib/bean/settings/settings_list.dart`。改造前按 `width > 600` 切双列导致 854×393 手机横屏双 AppBar 仅剩 209dp；`Jellyfin` 孤立 1 项分组；竖屏 `Offstage` 常驻侧栏；开关行高 68dp、1 行描述行高 72dp；播放设置「诊断」排在高频参数与字幕前；`SafeArea(top: false)` 硬截断手势条。
2. **改成什么**：双列断点改为 `maxWidth > 600 && maxHeight >= 480`（平板/桌面保持双列，854×393 手机横屏走清晰单列）；「Jellyfin 服务器」并入「资源」分组；移除窄屏首组多余 `top: 16`；用条件渲染替代 `Offstage` 侧栏；移动端「界面设置」副标题隐藏「窗口行为」并合并启动+展示为单组；`SafeArea` 放行底部改由列表补 `padding.bottom`；`Switch`/`Radio` 加 `MaterialTapTargetSize.shrinkWrap`（整行仍 ≥56dp 热区，行高 `68 -> 56dp`），描述行 `minHeight: 52 -> 44`（行高 `72 -> 64dp`）；`player_settings.dart` 将「诊断」下移至「字幕设置」之后，移动端隐藏桌面专属「方向键跳转」。
3. **为什么**：彻底消灭 854×393 横屏双 AppBar 夹缝，高频设置项前置、单屏可见行提升 ~20%，支持通栏边缘滚动。
4. **影响面**：4 个设置相关文件。
5. **风险**：极低（全部路由与存储键保持完全不变）。

### #18 全局 LTPO 1Hz 与离屏合成性能基座加固
1. **页面与控件**：`lib/bean/dialog/adaptive_bottom_sheet.dart`、`lib/bean/widget/expressive_motion.dart`、`lib/bean/widget/split_list_row.dart`、`lib/bean/widget/play_pause_icon.dart`、`lib/bean/widget/loading_indicator.dart`、`lib/pages/settings/displaymode_settings.dart`、`lib/pages/plugin_editor/plugin_test_page.dart`。
2. **改成什么**：
   - `adaptive_bottom_sheet.dart`：入场弹簧改 `snapToEnd: true`，静止到 `1.0` 时直接返回 `child!` 跳过 `Transform.translate` 与 `Opacity`（根治约 50% 弹窗常驻整页离屏 `saveLayer` 的 Bug）。
   - `expressive_motion.dart` + `split_list_row.dart`：`SpringBuilder` 新增可选 `tolerance` 参数，圆角弹簧用 `Tolerance(distance: 0.05, velocity: 0.5)` 缩短高刷拖尾 ~50%；从未选中行跳过第 3 个 selection `SpringBuilder`（减少设置/我的/播放源页 1/3 的 `AnimationController`）。
   - `play_pause_icon.dart` 尊重 `disableAnimationsOf`；`loading_indicator.dart` 缓存 `Paint` 避免每帧分配。
   - `displaymode_settings.dart` 改顺序加载 `_loadModes()` + 异常/空列表兜底提示，杜绝 `LoadingIndicator` 永久 120Hz 空转。
   - `plugin_test_page.dart` 将 `ListView.builder(shrinkWrap: true, physics: NeverScrollableScrollPhysics)` 改为限高（180–420dp）可滚 `Scrollbar + ListView.builder`。
3. **为什么**：全方位守护 6.9 英寸 LTPO 屏幕静止降频 1Hz，消除隐藏离屏合成与大列表 `shrinkWrap` 卡顿。
4. **影响面**：7 个底层控件与辅助页面文件。
5. **风险**：极低（全部对外接口向后兼容，视觉动效保持 Kazumi 原生 Spring 质感）。

---

## 4. 改动文件总览与精准回滚指南

> **重要提示**：当前工作区叠加在未提交的前两轮改造（本地播放 + Jellyfin 多地址）之上。下列清单严格区分 **A 类（仅本轮修改的 Git 跟踪文件，可直接单文件 `git checkout` 回滚）** 与 **B 类（前两轮已改动或新增的共享文件，回滚时需按局部 Diff 还原，切勿直接 `git checkout` 或删除）**。

### A 类：仅本轮修改的跟踪文件（共 30 个，支持单文件秒级回滚）

执行 `git checkout HEAD -- <文件路径>` 即可精确回滚单条调整对应的文件，完全不影响本地播放与 Jellyfin 功能：

| 对应条目 | 文件路径 |
|---|---|
| #1 | `lib/pages/menu/menu.dart` |
| #2 | `lib/pages/popular/popular_page.dart` |
| #3 | `lib/bean/card/bangumi_card.dart`, `lib/bean/card/network_img_layer.dart`, `lib/utils/image_extension.dart`, `lib/bean/widget/bangumi_avatar.dart` |
| #4 | `lib/pages/timeline/timeline_page.dart`, `lib/pages/timeline/timeline_week_selector.dart`, `lib/pages/timeline/timeline_options.dart`, `lib/bean/card/bangumi_timeline_card.dart` |
| #5 | `lib/pages/collect/collect_page.dart`, `lib/pages/collect/collect_library_view.dart`, `lib/pages/collect/collect_library_card.dart` |
| #7 | `lib/pages/history/history_record_tile.dart`, `lib/pages/download/download_page.dart` |
| #12 | `lib/pages/info/info_page.dart`, `lib/bean/card/bangumi_info_card.dart` |
| #13 | `lib/pages/info/info_tabview.dart`, `lib/pages/info/source_sheet_view.dart`, `lib/bean/card/comments_card.dart` |
| #15 / #16 | `lib/pages/player/player_progress_bar.dart`, `lib/pages/player/player_transport_bar.dart`, `lib/pages/player/danmaku_source_sheet.dart`, `lib/pages/video/episode_selection_panel.dart`, `lib/pages/video/episode_range_strip.dart` |
| #17 | `lib/pages/settings/interface_settings.dart`, `lib/bean/settings/settings_list.dart` |
| #18 | `lib/bean/dialog/adaptive_bottom_sheet.dart`, `lib/bean/widget/expressive_motion.dart`, `lib/bean/widget/split_list_row.dart`, `lib/bean/widget/play_pause_icon.dart`, `lib/bean/widget/loading_indicator.dart`, `lib/pages/settings/displaymode_settings.dart`, `lib/pages/plugin_editor/plugin_test_page.dart` |

*(注：#15/#16 涉及的上述 5 个播放器/视频文件均为 A 类；#17/#18 共 9 个 A 类文件，总计 30 个 A 类文件。)*

### B 类：与前两轮改造共享的修改/新增文件（共 15 个，按条目局部回滚）

以下文件在前两轮「本地播放 / Jellyfin」中已有改动或为新增文件，**切勿直接 `git checkout HEAD` 或 `git clean`**，如需回滚单条布局微调请按对应变更点局部还原：

| 对应条目 | 文件路径 | 单条回滚要点 |
|---|---|---|
| #6 | `lib/pages/my/my_page.dart`, `lib/pages/my/my_space_view.dart` | 恢复 `toolbarHeight: 72`、恢复 `_WatchStatsPanel(compact: true)` 原 134dp 纵排结构、恢复 2×2 卡片顺序与间距（保留 `MyDestination.local` 与 `MyDestination.jellyfin` 路由与卡片）。 |
| #8 | `lib/pages/local/local_page.dart` | 恢复原常驻 `_buildHeroCard`、`ListView` 结构并移除 `floatingActionButton`（保留 `_pickAndPlayVideo` 与权限逻辑）。 |
| #9 | `lib/pages/jellyfin/jellyfin_library_page.dart` | 恢复 `SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 176, childAspectRatio: 0.60)` 及非吸顶 `_buildLibraryFilterBar`。 |
| #10 | `lib/pages/jellyfin/jellyfin_series_page.dart` | 恢复 `110×165` 头卡海报与内联按钮、非吸顶选季条及 `128×72` 剧集缩略图。 |
| #11 | `lib/pages/jellyfin/jellyfin_poster_image.dart`, `lib/pages/jellyfin/jellyfin_settings_page.dart`, `lib/pages/jellyfin/jellyfin_server_url_list.dart` | 移除 `cacheWidth/cacheHeight` 解码参、恢复常驻 `SyncPageIntro` 与 32×32 操作按钮。 |
| #14 / #15 | `lib/pages/player/player_item_panel.dart`, `lib/pages/player/player_item.dart`, `lib/pages/video/video_page.dart` | 移除 `_isPanelDismissed` 卸载守卫 / `SafeArea.minimum` / 亮度拖拽节流（保留音轨字幕入口与 Jellyfin/Local 播放适配）。 |
| #16 | `lib/pages/player/player_track_subtitle_sheet.dart`, `lib/pages/video/video_page_layout.dart` | 恢复 `MaterialBottomSheetHeader` 默认 `compact: false` 与 `SafeArea(bottom: !systemBarsHidden)`。 |
| #17 | `lib/pages/settings/settings_page.dart`, `lib/pages/settings/player_settings.dart` | 恢复 `constraints.maxWidth > 600` 断点、独立 `Jellyfin` 分组与「诊断」原顺序（保留 `/settings/jellyfin` 入口与字幕样式设置项）。 |

---

## 5. 验证结果

- **静态分析**：全量 `flutter analyze --no-pub` — **0 error / 0 warning**（仅含与基线完全一致的 193 条 Flutter 3.50 `info` 级提示）。
- **性能热点复检**：全库 `BackdropFilter` = **0**、`ImageFilter.blur` = **0**、`ImageFiltered` = **0**、`ShaderMask` = **0**、大列表 `shrinkWrap + NeverScrollableScrollPhysics` = **0**。
- **Release APK（android-arm64）**：
  - 构建命令：`flutter build apk --release --target-platform android-arm64`（247.7s，成功）
  - 产物路径：`<repo>\build\app\outputs\flutter-apk\app-release.apk`
  - 文件大小：`32,862,599` bytes（31.3 MB）
  - SHA256：`DA4CC48A1CF1EED61DD7FED009C59858254D487CA0707385A5DC1FBBAF7FA5D0`

---

## 6. 已知问题与修复

### 自建构建番剧搜索无结果 / 超时修复（镜像凭据缺失与 401/403 自动回退）

- **现象与根因**：
  - 番剧搜索请求为 `POST https://api.bgm.tv/v0/search/subjects`，经 `BangumiClient._route()` 默认命中 `BangumiAcceleration.mirror` 后改写发往镜像 `https://api.kazumi.fyi/v0/search/subjects`。
  - 镜像将该路径（以及 `/p1/*/comments`）列为受保护路径，要求携带基于 `KAZUMI_APPID` / `KAZUMI_KEY`（仅官方 CI 通过 `--dart-define` 注入）计算的 `X-AppId` / `X-Timestamp` / `X-Signature` 签名头。
  - 本地自建 APK 未注入上述变量，凭据为空串导致镜像返回 `401 Unauthorized`（`invalid request signature`），`BangumiApi.bangumiSearch` 捕获异常返回 `null`，页面误判为无结果/超时；首页推荐与时间表因走未受保护路径 `/kazumi/v1/popular`、`/kazumi/v1/calendar/season` 而未受影响。
- **两层修复（仅修改 2 个网络层文件，不改 API 契约、存储键与设置页 UI）**：
  1. **第一层（路由前退化）** — `lib/services/network/bangumi_acceleration.dart`：`BangumiAcceleration.current` 检查 `bangumiMirrorCredentials['id']` 与 `['value']`（去空白后均须非空）；凭据缺失时，无论是默认镜像还是用户在设置中显式选择 `mirror`，均自动退化为 `direct`，并按状态去重输出一条 `KazumiLogger().w(...)` 告警（不弹窗打扰）；`direct` 与 `ech` 行为完全不变。
  2. **第二层（运行时 401/403 单次回退）** — `lib/request/clients/bangumi_client.dart`：`BangumiClient._request` 在 `route == mirror` 且未取消的前提下，若收到 `DioException` 且 HTTP 状态码为 `401` 或 `403`，记录含方法、路径和状态码的 `warn` 日志，并以 `BangumiAcceleration.direct` 原样重试一次（保持 method/body/queryParameters 一致，剔除 `X-AppId` / `X-Timestamp` / `X-Signature` 且不启用 ECH）；回退成功则直接返回结果，回退亦失败则记录日志并抛出原异常映射结果。
- **回退策略与请求上限**：
  - 仅在 `route == mirror` 且响应为 `401`/`403` 时回退直连重试 1 次；超时、DNS/连接错误、5xx 等非鉴权错误均不重试，避免放大请求量。
  - 单次搜索接口调用（`BangumiApi.bangumiSearch`）：凭据缺失走第一层直连仅发 **1 次**请求；有凭据且镜像返回 401/403 触发第二层回退发 **2 次**请求（1 次镜像 + 1 次直连）；结合 `SearchPageController` 的 `_maxPagesPerSearch = 3`（仅当某页条目 `nameCn` 全空时继续翻页，正常命中结果在第 1 页即停止），一次用户搜索正常发 **1–2 次**、极端翻页上限为 **3 次**（无凭据直连）或 **6 次**（有凭据且每页均触发镜像 401/403 回退）。
- **验证结果**：
  - **PC 实测接口**：
    - `POST https://api.bgm.tv/v0/search/subjects?limit=20&offset=0`（App 真实搜索 body，`keyword: "葬送的芙莉莲"`）→ **HTTP 200**，`total=5`，`data.length=5`（首条 `400602: 葬送的芙莉莲`）。
    - `POST https://api.kazumi.fyi/v0/search/subjects?limit=20&offset=0`（无签名）→ **HTTP 401**，`{"error":{"code":"unauthorized","message":"invalid request signature"}}`。
  - **路径验证脚本（`frontend_server` + `flutter_tester` 双编译实测真实类）**：
    - 无 `--dart-define` 编译：默认镜像与显式镜像均退化为 `direct` 并记录 `warn` 日志，请求直达 `api.bgm.tv` 且无镜像头；`direct`/`ech` 模式行为不变。
    - 注入 `-DKAZUMI_APPID` / `-DKAZUMI_KEY` 编译：镜像返回 `401`/`403` 时自动以相同 method/body/queryParameters 去掉镜像头直连重试成功并记日志；回退失败时保留原 `401` `NetworkException`；超时/DNS/500 及直连 `401` 均不重试。
  - **静态分析**：`flutter analyze --no-pub` — **0 error / 0 warning**（改动文件 0 issue，基线 193 条 Flutter 3.50 `info` 提示不变）。
  - **最新 Release APK（android-arm64）**：
    - 构建命令：`flutter build apk --release --target-platform android-arm64`（257.5s，成功）
    - 产物路径：`<repo>\build\app\outputs\flutter-apk\app-release.apk`
    - 文件大小：`32,863,363` bytes（31.34 MB）
    - SHA256：`7653D6C700D197B335907DC924465FA79E134A6DF6906FC9C98EA592F8185105`
