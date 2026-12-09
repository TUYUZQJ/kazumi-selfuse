# Kazumi 本地视频播放改造文档

> 基线提交：`66caffa`（`fix(storage): resolve MSIX app data through the physical LocalCache path`）  
> 目标：在不另起播放器、不引入第三方依赖、不破坏现有在线播放/离线下载/规则/弹幕/一起看/WebDAV 同步的前提下，为 Kazumi 增加完整的本地视频播放、音轨与外挂字幕管理以及独立本地历史记录能力。

---

## 1. 概述与核心设计

### 一句话核心说明

本次改造在「我的」页面新增「本地播放」入口（路由 `/local/`），通过扩展 `/video/` 路由参数 `LocalFileVideoPlaybackArgs` 直接复用原生 `VideoPage` / `VideoPageController` / `PlayerController` / `PlayerPlaybackController` 内置的 `media_kit` `Player` 与 `VideoController` 实例，零另起炉灶。

### 核心能力范围

- **本地视频零拷贝选择**：支持 `mkv`、`mp4`、`avi`、`ts`、`m2ts`、`mts`、`mov`、`flv`、`webm`、`wmv`、`rmvb`、`m4v`、`3gp`、`mpg`、`mpeg`、`vob` 等封装格式。Android 端通过原生 SAF 通道零拷贝打开大体积视频，桌面端复用既有 `file_picker`。
- **原生播放器能力完整复用**：直接复用 `/video/` 播放页的亮度/音量/进度/长按倍速手势、进度条与缩略信息、播放倍速、画面比例、着色器超分辨率、视频截图、画中画（PiP）、快捷键以及 `audio_service` 媒体通知会话；本地文件模式下自动隐藏剧集列表、弹幕、番剧收藏、远程投屏、一起看与调试控制台等在线专属控件。
- **音轨切换与字幕设置**：
  - 新增 `PlayerTrackController` 与播放页自适应底部弹窗「音轨与字幕」（`showPlayerTrackSubtitleSheet`，含「字幕」「音轨」「字幕设置」三标签页），并在「播放器设置」页同步暴露 6 项持久化字幕配置。
  - 支持原生 `libass` 渲染（Android 端默认绑定内置字体 `assets/fonts/MiSans-Regular.ttf` / `MiSans`，保留 ASS 特效并避免中文乱码）；当 Android 视频渲染器为 `mediacodec_embed` 或用户关闭 `libass` 时自动回退为 Flutter `SubtitleViewConfiguration` 文字叠加渲染，启用 `libass` 时关闭文字叠加层防止双字幕。
  - 支持字幕缩放（`0.5x ~ 2.0x`）、文字字号（`16 ~ 64`）、加粗、5 档预设颜色、底部边距（`0 ~ 96`，自动映射 MPV `sub-pos` `100 ~ 75`）以及 `-10.0s ~ +10.0s` 实时字幕时间偏移（MPV `sub-delay`）。
- **外挂字幕自动挂载与手动选择**：本地文件模式关闭 MPV 内置 `sub-auto`，由 `LocalSubtitleService` 按优先级自动挂载历史记忆字幕及同目录同名 `.ass`/`.srt`/`.ssa`/`.vtt` 字幕，并支持在播放页随时手动选择外挂字幕文件。
- **独立本地历史与数据隔离**：新增独立 Hive `Box<String>`（`GStorage.localHistory`，名称 `localHistory`），以纯 JSON 存储 `LocalHistoryItem`，支持断点续播（遵守 `SettingsKeys.playResume`，距片尾 `nearEndWatchedThreshold = 5s` 内自动归零）、打开前可访问性检查、记忆上次外挂字幕路径、遵守无痕模式（`SettingsKeys.privateMode`）、单条删除与一键清空，与在线历史 `GStorage.histories` 及 WebDAV 同步完全物理隔离。

### 调用链路概览

```text
MySpaceView (MyDestination.local)
  └─> MyPage ('/local/')
        └─> LocalPage (选片 / 权限提示 / 本地历史列表)
              ├─> LocalMediaPickerService
              │     ├─ Android: MethodChannel('com.predidit.kazumi/local_media') -> LocalMediaHandler.kt
              │     └─ 桌面/其他: file_picker
              └─> context.pushNamed('/video/', arguments: LocalFileVideoPlaybackArgs(...))
                    └─> VideoPage / VideoPageController (isLocalFileMode = true)
                          ├─> LocalSubtitleService.resolveAutoMountSubtitles(...)
                          ├─> PlayerController / PlayerPlaybackController (复用 media_kit Player + VideoController)
                          │     └─> PlayerTrackController (音轨/字幕轨/外挂字幕/样式/延迟)
                          └─> LocalHistoryController -> LocalHistoryRepository -> GStorage.localHistory
```

---

## 2. 改动清单（改动前后对比）

> 核对范围基于 `git status -uall --short` 与 `git diff --stat`（对比基线 `66caffa`）：
> - **新增文件**：11 个代码文件 + 本文档 `docs/LOCAL_PLAYBACK.md`，共 **12 个**。
> - **修改文件**：**19 个**代码文件（工作区另含 `pubspec.lock` 因本机依赖解析镜像切换产生的锁文件更新，`pubspec.yaml` 本身零改动）。

### 2.1 新增文件（11 个代码文件 + 1 个文档）

| # | 文件路径 | 职责 | 导出关键类 / 通道 / 符号 |
|---|----------|------|--------------------------|
| 1 | `android/app/src/main/kotlin/com/example/kazumi/LocalMediaHandler.kt` | Android 端 SAF 零拷贝选视频、选外挂字幕（含格式与 32MB 校验及原子缓存）、文件/URI 可访问性异步探测、存储访问权限查询与申请 | `LocalMediaHandler`；MethodChannel `com.predidit.kazumi/local_media`（`pickVideo`、`pickSubtitle`、`checkMediaAccessible`、`hasStorageAccess`、`requestStorageAccess`） |
| 2 | `lib/modules/local/local_history_item.dart` | 本地视频播放历史不可变数据模型、JSON 编解码及基于归一化路径的 SHA-256 键生成 | `LocalHistoryItem`（`computeId`、`toJson`、`fromJson`、`copyWith`、`progressRatio`） |
| 3 | `lib/repositories/local_history_repository.dart` | 独立本地历史仓储层，读写 `GStorage.localHistory`，`AsyncSerialQueue` 串行写入，遵守无痕模式、近结尾归零及键迁移 | `ILocalHistoryRepository`、`LocalHistoryRepository`（`getAll`、`findBySource`、`recordPlayback`、`updateLastSubtitle`、`deleteById`、`clearAll`、`changes`） |
| 4 | `lib/services/local/local_media_picker_service.dart` | 跨平台本地视频/字幕选择与可访问性检测服务：Android 走原生 MethodChannel，桌面走 `file_picker` | `PickedLocalMedia`、`LocalMediaPickerService`（`pickVideo`、`pickSubtitle`、`isMediaAccessible`、`hasDirectStorageAccess`、`requestDirectStorageAccess`） |
| 5 | `lib/services/local/local_subtitle_service.dart` | 同目录同名字幕扫描、优先级排序（含中文语言标签加权）与历史记忆字幕合并去重 | `DiscoveredSubtitle`、`LocalSubtitleService`（`discoverSiblingSubtitles`、`resolveAutoMountSubtitles`、`autoDiscoveryExtensions`） |
| 6 | `lib/pages/local/local_history_controller.dart` | 本地播放历史状态控制器，订阅仓储变更并通知 UI 刷新 | `LocalHistoryController`（`ChangeNotifier` + `Disposable`） |
| 7 | `lib/pages/local/local_module.dart` | 注册 `/local` 模块及 `/` 子路由，注入 `LocalHistoryController` 与 `LocalMediaPickerService` | `localModule` |
| 8 | `lib/pages/local/local_page.dart` | 「本地播放」Material 3 页面：选片 Hero 卡片、Android 可选存储权限横幅、最近播放列表、断点续播、单条/清空删除 | `LocalPage` |
| 9 | `lib/pages/player/controller/player_subtitle_style.dart` | 6 项字幕样式设置的值对象，负责 `SubtitleViewConfiguration` 构造（含 `libass` 互斥）与 MPV 属性映射 | `PlayerSubtitleStyle`（`colorPresets`、`fromStorage`、`toSubtitleViewConfiguration`、`toMpvSubPos`、`toMpvSubColor`） |
| 10 | `lib/pages/player/controller/player_track_controller.dart` | 播放器音轨/字幕轨/外挂字幕/样式与延迟控制器，附着在现有 `media_kit` `Player` 上并管理多字幕自动挂载 | `PlayerTrackController`（`attach`、`detach`、`selectAudioTrack`、`selectSubtitleTrack`、`loadExternalSubtitle`、`updateSubtitleStyle`、`setSubtitleDelay`、`applySubtitleStyleToNativePlayer`） |
| 11 | `lib/pages/player/player_track_subtitle_sheet.dart` | 播放页「音轨与字幕」自适应底部弹窗（字幕 / 音轨 / 字幕设置三标签页） | `showPlayerTrackSubtitleSheet` |
| 12 | `docs/LOCAL_PLAYBACK.md` | 本改造架构、改动清单、Android 权限/字幕机制、回滚手册与构建验证文档 | — |

### 2.2 修改文件（19 个代码文件）

| # | 文件路径 | 改造前状态 | 改造后改动点 | 不破坏现有功能的保障 |
|---|----------|------------|--------------|----------------------|
| 1 | `android/app/src/main/kotlin/com/example/kazumi/MainActivity.kt` | 注册 `pip`、`download_directory`、`intent` 三个 MethodChannel | 注册与销毁 `LocalMediaHandler`（通道 `com.predidit.kazumi/local_media`），并在 `onActivityResult` / `onRequestPermissionsResult` 透传回调 | 使用独立请求码（`53020`~`53022`）与独立通道，与 `DownloadDirectoryHandler`、PiP、外部跳转零冲突 |
| 2 | `lib/core_module.dart` | 注册在线/离线仓储、服务及全局控制器 | 新增单例绑定：`ILocalHistoryRepository`、`LocalMediaPickerService`、`LocalHistoryController` | 纯增量 DI 注册，未改动任何既有依赖构造与生命周期 |
| 3 | `lib/pages/index_module.dart` | 注册 `infoModule`、`settingsModule`、`searchModule` 等根模块 | 追加 `..module(localModule)` 挂载 `/local/` 路由 | 独立路径前缀 `/local`，不影响已有路由表 |
| 4 | `lib/pages/my/my_page.dart` | `MyDestination` 映射到规则、历史、下载、同步、存储、关于路由 | 新增 `MyDestination.local => '/local/'` 分支 | 仅新增枚举分支，既有跳转路径不变 |
| 5 | `lib/pages/my/my_space_view.dart` | 「我的」页包含规则、历史、下载与设置入口 | `MyDestination` 新增 `local`；宽屏增加 `_LocalPlayBannerTile`，窄屏增加「本地播放」`_ToolTile` | 仅插入入口卡片，保留原有全部卡片与布局行为 |
| 6 | `lib/services/storage/settings_keys.dart` | 播放器分组含渲染器、解码器、音量等设置键 | 在 `SettingGroup.player` 新增 6 个字幕键：`subtitleUseLibass`、`subtitleFontSize`、`subtitleScale`、`subtitleColor`、`subtitleBold`、`subtitleBottomPadding`，并加入 `SettingsKeys.all` | 新增独立键名且具备默认值，不改动现有配置项与迁移逻辑 |
| 7 | `lib/services/storage/storage.dart` | 初始化 `favorites`、`collectibles`、`histories`、`setting`、`collectchanges`、`shieldList`、`searchHistory`、`downloads` 8 个 Hive Box | 新增 `static late Box<String> localHistory` 并在 `init()` 中 `_openBoxSafe<String>('localHistory')` | 独立 Box 文件（`localHistory.hive`），`WebDav` 仅同步 `histories` / `collectibles` / `collectchanges` / `shieldList`，完全隔离 |
| 8 | `lib/pages/settings/player_settings.dart` | 播放器设置页含解码、渲染器、跳过时长等分区 | 新增「字幕设置」`SettingsSection`（`libass` 开关、缩放、字号、加粗、颜色、底部边距） | 纯增量设置分区，重置播放器设置通过 `SettingGroup.player` 统一联动 |
| 9 | `lib/pages/video/video_playback_args.dart` | `sealed class VideoPlaybackArgs` 强制要求构造参数 `bangumiItem`（仅 `Online*` / `Offline*` 子类） | 基类移除强制 `bangumiItem`（下沉至 `OnlineVideoPlaybackArgs` / `OfflineVideoPlaybackArgs`），新增 `LocalFileVideoPlaybackArgs` | 在线与离线入参字段与签名完全保持兼容 |
| 10 | `lib/pages/video/video_module.dart` | 向 `VideoPage` 注入 `historyController`、`downloadController` 等 | 额外注入 `localHistoryController: inject<LocalHistoryController>()` | 纯增量构造注入，路由行为不变 |
| 11 | `lib/pages/video/video_controller.dart` | 仅支持在线与离线下载两种番剧播放模式 | 新增非 `@observable` 状态 `isLocalFileMode`、`_localFileArgs`、`hasBangumiContext`、`hasNextOrPrevEpisode`、`displayBarTitle`；实现 `_initForLocalFilePlayback` 与 `_changeLocalFile`（扫描同目录字幕并构建 `PlaybackInitParams`） | 通过 `isLocalFileMode` 严格隔离；在线/离线分支逻辑与 MobX 生成代码零变动 |
| 12 | `lib/pages/video/video_page.dart` | 默认加载番剧标签栏/侧边栏并按在线/离线初始化播放 | 接入 `localHistoryController`；新增 `_initLocalFileMode`（断点续播、绑定自动挂载 Toast 与外挂字幕记忆回调）与 `_flushLocalHistory`（退出/销毁落盘）；本地模式隐藏 `tabs`/`sidePanel`/调试按钮并优化加载提示与重试偏移 | 所有改动受 `videoPageController.isLocalFileMode` 守卫，在线/离线流程保持原样 |
| 13 | `lib/pages/video/video_page_layout.dart` | `tabs` 为必传 `Widget`，按 `fillsWindow` 决定 `SafeArea` | `tabs` 改为可选 `Widget?`；区分 `systemBarsHidden` 与 `fillsWindow`（`tabs == null` 时铺满窗口同时保留竖屏系统栏安全区） | `tabs != null` 时（在线/离线模式）`fillsWindow == systemBarsHidden`，布局完全等价 |
| 14 | `lib/pages/player/controller/player_models.dart` | `PlaybackInitParams` 仅描述视频 URL、偏移、番剧与弹幕信息 | 新增可选默认值字段 `initialExternalSubtitles = const []` 与 `isLocalFileMode = false` | 默认值完全向后兼容既有调用方 |
| 15 | `lib/pages/player/controller/player_playback_controller.dart` | `PlayerConfiguration` 未配置 `libass`；Android 渲染器选择位于 `Player` 创建之后 | 提前解析 Android `videoRenderer` 以计算 `effectiveLibass`（`subtitleUseLibass && videoRenderer != 'mediacodec_embed'`），记录 `lastEffectiveLibass`；配置 `libass` 与 `MiSans` 字体；本地模式设 `sub-auto=no`；打开媒体前应用持久化字幕样式 | `videoRenderer` 判断逻辑与原有一致，仅前移时机；不改动超分、硬解、缓存、起播逻辑与 `.g.dart` |
| 16 | `lib/pages/player/player_controller.dart` | 组合 `panel`、`screenshots`、`debug`、`danmaku`、`playback` 等子控制器 | 新增 `final PlayerTrackController tracks`、`isLocalFileMode`、`loadExternalSubtitle()`；在 `init()` 中 `tracks.attach(...)`，在 `stop()`/`dispose()` 中 `tracks.detach()`/`tracks.dispose()` | 子控制器解耦设计，不改动弹幕、一起看、音量、截图逻辑 |
| 17 | `lib/pages/player/player_item.dart` | 控制播放循环、媒体会话、在线历史与 WebDAV 同步、快捷键与弹窗 | 本地模式：禁用弹幕/切集/WebDAV 同步/SyncPlay 同步、每 3 次播放心跳写入 `localHistory`、更新本地 `audio_service` 会话与截图集数文案；全模式新增 `pickExternalSubtitle()` 与 `showTrackSubtitleSheet()` | 所有屏蔽逻辑均以 `isLocalFileMode` / `hasBangumiContext` 精确判定，在线与离线下载行为零回归 |
| 18 | `lib/pages/player/player_item_panel.dart` | 顶部与底部控制栏及更多菜单仅含弹幕、集数、投屏、一起看等项 | 宽屏控制栏与更多菜单新增「字幕与外挂字幕」「加载外挂字幕文件」「音轨切换」「字幕设置」入口；本地模式隐藏弹幕/下一集/收藏/一起看/远程投屏及 Android 外部播放，顶部显示 `displayBarTitle`；修复竖屏铺满窗口时全屏按钮显示条件 | 在线/离线模式保留全部既有按钮，仅额外获得音轨与字幕切换能力 |
| 19 | `lib/pages/player/player_item_surface.dart` | `Video` 组件硬编码粉色 `SubtitleViewConfiguration` | 用 `ListenableBuilder(listenable: playerController.tracks)` 包裹 `Video`，根据 `subtitleStyle.toSubtitleViewConfiguration(effectiveLibass: ...)` 动态渲染或关闭文字字幕层 | 仍复用同一 `VideoController` 实例，画面比例/镜像/弹幕叠加层零改动 |

### 2.3 明确零改动的关键文件与保护项

以下敏感文件在本次改造中**零修改**（已通过 `git diff` 验证）：

- `pubspec.yaml`：未新增任何第三方依赖，全部复用既有 `media_kit`、`media_kit_video`、`file_picker`、`hive_ce`、`crypto`、`path` 及内置字体 `assets/fonts/MiSans-Regular.ttf`。（注：本机执行依赖解析时 `pubspec.lock` 因切换至 `https://pub.flutter-io.cn` 产生锁文件刷新，可在提交或回滚时按需还原 `pubspec.lock`。）
- `android/app/src/main/AndroidManifest.xml`：零修改（直接复用既有的 `MANAGE_EXTERNAL_STORAGE` 与 `READ_EXTERNAL_STORAGE` 权限声明）。
- `lib/hive_registrar.g.dart` 及全部既有 Hive `typeId`：零修改（`localHistory` 使用 `Box<String>` 存 JSON，避免新增 `TypeAdapter` 与回滚后的反序列化兼容性风险）。
- `lib/pages/video/video_controller.g.dart`、`lib/pages/player/controller/player_playback_controller.g.dart` 等 MobX 生成文件：零修改（无需重新运行 `build_runner`）。

---

## 3. Android 存储权限与字幕挂载机制

### 3.1 为什么 Android 端不直接用 `file_picker` 选视频，而是新增 `LocalMediaHandler.kt`

`file_picker` 在 Android 上选择 SAF `content://` 文档时，为了向 Dart 提供本地文件系统路径，默认会将选中的文件完整拷贝到应用缓存目录。对于动辄数 GB 的 1080p/4K `.mkv`/`.m2ts` 视频，整文件拷贝会导致严重卡顿、存储空间爆满甚至触发系统清理或超时。

因此 Android 端新增原生 `LocalMediaHandler.kt`（通道 `com.predidit.kazumi/local_media`，注册于 `MainActivity.kt`）：

1. **零拷贝 SAF 选片（`pickVideo`）**：
   - 使用 `Intent.ACTION_OPEN_DOCUMENT` + `CATEGORY_OPENABLE` + `type = "*/*"`（使用 `*/*` 可避免部分 OEM 系统文件选择器将 `.mkv` / `.ts` / `.m2ts` 封装格式置灰不可选）+ `EXTRA_LOCAL_ONLY = true` + `FLAG_GRANT_READ_URI_PERMISSION | FLAG_GRANT_PERSISTABLE_URI_PERMISSION`。
   - 返回后尝试调用 `contentResolver.takePersistableUriPermission(uri, FLAG_GRANT_READ_URI_PERMISSION)` 持久化读取权限，以便重启后从「最近播放」直接重开（部分 DocumentProvider 不支持持久化时静默跳过）。
2. **直读路径解析与安全回退（`resolveDocumentFile`）**：
   - 若为 `file://` 或 `content://com.android.externalstorage.documents/...` 文档 URI，按卷 ID（`primary`、`home` 及通过 `StorageManager` / `getExternalFilesDirs` 获取的外置存储卷 UUID）拼接物理路径，并经 `contains(root, file)` 防路径穿越校验与 `exists() && isFile && canRead()` 校验。
   - **能直读时**：返回规范物理路径 `canonicalPath`（`uri = resolvedPath`、`filePath = resolvedPath`、`isContentUri = false`），既实现零拷贝播放，也支持同目录自动扫描字幕。
   - **无法直读时（例如未授予所有文件访问权限或第三方 Provider）**：不做任何视频拷贝，直接返回原始 `content://` URI（`filePath = null`、`isContentUri = true`）交由 `media_kit` / MPV 零拷贝播放。
3. **重开前异步可访问性探测（`checkMediaAccessible`）**：
   - 在单线程后台 `ioExecutor` 中检查 `filePath` 可读性或调用 `contentResolver.openAssetFileDescriptor(uri, "r")`，防止从本地历史点击已移动/删除/权限失效的文件直接进入黑屏报错页。

### 3.2 外挂字幕自动挂载优先级与手动选字幕机制

#### 自动挂载优先级（`LocalSubtitleService` + `PlayerTrackController`）

在本地文件模式启动时，`PlayerPlaybackController` 先为 MPV 设置 `sub-auto = no`，屏蔽 MPV 默认自动扫字幕行为，避免顺序不可控或出现重复字幕轨；随后由 `LocalSubtitleService.resolveAutoMountSubtitles` 生成有序且去重的候选列表（仅当 `videoFilePath` 为可读本地物理路径时扫描同目录，自动跳过 `content://`、`http://`、`https://`；扩展名匹配不区分大小写，Windows 去重不区分大小写）：

| 优先级 | 匹配规则 | 说明 |
|-------|----------|------|
| 最高 | **历史记忆字幕**（`preferredSubtitlePath` / `LocalHistoryItem.lastSubtitlePath`） | 若上次播放记忆的外挂字幕文件仍存在，永远排在首位 |
| 0 | **同名 `.ass`**（`<视频文件名>.ass`） | 精准同名优先于带语言后缀的字幕，`.ass` 优先于 `.srt` |
| 1 | **同名 `.srt`**（`<视频文件名>.srt`） | — |
| 2 | **同名 `.ssa` / `.vtt`** | — |
| 3 | **带后缀 `.ass`**（`<视频文件名>.<suffix>.ass`） | 同级中**含中文语言标签优先**，其次按文件名字母序 |
| 4 | **带后缀 `.srt`**（`<视频文件名>.<suffix>.srt`） | 同级中**含中文语言标签优先**，其次按文件名字母序 |
| 5 | **带后缀 `.ssa` / `.vtt`**（`<视频文件名>.<suffix>.ssa/.vtt`） | 同级中**含中文语言标签优先**，其次按文件名字母序 |

> 中文语言标签识别集合：`zh`、`chs`、`sc`、`cht`、`tc`、`cn`、`hans`、`hant`、`jpsc`、`jptc`、`gb`、`big5`、`chi`、`简体`、`繁中`、`简日`、`繁日`、`简中`、`繁体`。

挂载执行流程（`PlayerTrackController._tryMountInitialSubtitles`）：
- 等待媒体轨就绪或时长大于 0（兜底 1200ms 定时器，带会话 ID 与取消守卫，若用户提前手动切字幕则取消自动挂载）。
- 首位候选通过 `player.setSubtitleTrack(SubtitleTrack.uri(...))` 激活并弹出 Toast `已自动挂载字幕：<文件名>`。
- 其余同目录候选通过 MPV 命令 `sub-add <path> auto <title>` 静默挂入字幕轨列表，用户可在「音轨与字幕」弹窗中一键切换。

#### 手动选字幕安全与缓存机制（`LocalMediaHandler.pickSubtitle`）

当用户在播放页菜单或「音轨与字幕」弹窗点击选择外挂字幕时：

1. **格式校验**：支持扩展名 `ass`、`srt`、`ssa`、`vtt`、`sub`、`idx`、`smi`、`lrc`（无扩展名时回退校验 `text/*` 及字幕白名单 MIME）。校验不通过返回 `INVALID_SUBTITLE`，Dart 层提示 `请选择 .ass / .srt / .ssa / .vtt 格式的字幕文件`。
2. **大小上限（32 MB）**：`MAX_SUBTITLE_BYTES = 32 * 1024 * 1024`。在查询 `OpenableColumns.SIZE` / `file.length()` 阶段先预检，流式拷贝阶段实时累计字节数双保险拦截；超限返回 `SUBTITLE_TOO_LARGE`，Dart 层提示 `字幕文件过大（超过 32MB）`。
3. **直读或原子缓存**：若 `resolveDocumentFile` 返回可读物理文件则直接复用；若为不可直读的 `content://` URI，则在后台 `ioExecutor` 流式拷贝至 `cacheDir/local_subtitles/<sha256前16位>_<清洗后的安全文件名>`：
   - 清洗路径分隔符、连续点号与非法字符，限制文件名最长 120 字符，并用 `contains(cacheSubDir, targetFile)` 校验目标路径不越界。
   - 先写入 `.tmp` 临时文件，完整写入并 `flush()` 后通过 `replaceFileAtomically` 原子替换目标文件；若异常、超限或 Activity 销毁则自动清理 `.tmp`。
4. **状态同步**：`PlayerTrackController.loadExternalSubtitle` 加载成功后，通过 `onExternalSubtitleChanged` 立即将最新外挂字幕路径持久化至 `localHistory`。

### 3.3 Android 11+ 存储访问权限说明（可选增强）

- **权限检查与申请**：
  - Android 11+（API 30+）：检查 `Environment.isExternalStorageManager()`，申请时跳转 `Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION`（失败回退 `ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION`）。
  - Android 10 及以下：检查并申请 `READ_EXTERNAL_STORAGE`。
- **不授权依然可用**：未授予存储访问权限时，用户仍可通过 SAF 零拷贝选择播放本地视频，并可在播放页手动选择外挂字幕（自动经 `cacheDir/local_subtitles` 缓存后挂载）。
- **授权后的增益**：`resolveDocumentFile` 可读取同目录文件系统路径，自动启用同目录同名 `.ass`/`.srt`/`.ssa`/`.vtt` 字幕发现与多字幕挂载。「本地播放」页仅在 Android 且未授权时展示引导横幅，不强制弹窗阻断使用。

### 3.4 字幕设置项与渲染回退对照

6 项设置均位于 `SettingsKeys`（`SettingGroup.player`），在「播放器设置」页与播放页「字幕设置」标签共享同一份存储：

| SettingKey | 类型 | 默认值 | 生效模式与说明 |
|------------|------|--------|----------------|
| `subtitleUseLibass` | `bool` | `true` | 开启后启用 MPV 原生 `libass` 渲染（Android 绑定 `MiSans`）；`mediacodec_embed` 模式下自动回退；切换引擎需重新打开视频生效 |
| `subtitleScale` | `double` | `1.0` | `0.5 ~ 2.0`，映射 MPV `sub-scale`，`libass` 模式下实时生效 |
| `subtitleFontSize` | `double` | `32.0` | `16 ~ 64`，仅非 `libass` 文字叠加模式下实时生效 |
| `subtitleBold` | `bool` | `false` | 映射 MPV `sub-bold`（`yes`/`no`）与文字叠加 `FontWeight`，实时生效 |
| `subtitleColor` | `int` | `0xFFFFFFFF` | 5 档预设（白色/亮黄/浅蓝/浅绿/粉色），映射 MPV `sub-color`（`#RRGGBB`）与文字颜色 |
| `subtitleBottomPadding` | `double` | `24.0` | `0 ~ 96`，`libass` 模式下映射 MPV `sub-pos`（`100 ~ 75`）实时生效；文字叠加模式下随配置生效 |

---

## 4. 回滚步骤（保留完整回滚能力）

所有回滚命令均以基线提交 **`66caffa`** 为基准，且采用**显式路径还原 + 显式路径删除**，绝不使用 `git clean -fd`，不会误删工作区其他未跟踪文件。

### 4.1 方式一：整体一键回滚（还原全部本地播放与音轨/字幕改动）

#### PowerShell（Windows）

```powershell
# 1. 还原全部 19 个修改的代码文件到基线 66caffa
git checkout 66caffa -- `
  android/app/src/main/kotlin/com/example/kazumi/MainActivity.kt `
  lib/core_module.dart `
  lib/pages/index_module.dart `
  lib/pages/my/my_page.dart `
  lib/pages/my/my_space_view.dart `
  lib/pages/player/controller/player_models.dart `
  lib/pages/player/controller/player_playback_controller.dart `
  lib/pages/player/player_controller.dart `
  lib/pages/player/player_item.dart `
  lib/pages/player/player_item_panel.dart `
  lib/pages/player/player_item_surface.dart `
  lib/pages/settings/player_settings.dart `
  lib/pages/video/video_controller.dart `
  lib/pages/video/video_module.dart `
  lib/pages/video/video_page.dart `
  lib/pages/video/video_page_layout.dart `
  lib/pages/video/video_playback_args.dart `
  lib/services/storage/settings_keys.dart `
  lib/services/storage/storage.dart

# （可选）如需同时还原 pubspec.lock：
# git checkout 66caffa -- pubspec.lock

# 2. 精确删除全部 12 个新增文件（11 个代码文件 + 本文档）
$newFiles = @(
  'android/app/src/main/kotlin/com/example/kazumi/LocalMediaHandler.kt',
  'lib/modules/local/local_history_item.dart',
  'lib/repositories/local_history_repository.dart',
  'lib/services/local/local_media_picker_service.dart',
  'lib/services/local/local_subtitle_service.dart',
  'lib/pages/local/local_history_controller.dart',
  'lib/pages/local/local_module.dart',
  'lib/pages/local/local_page.dart',
  'lib/pages/player/controller/player_subtitle_style.dart',
  'lib/pages/player/controller/player_track_controller.dart',
  'lib/pages/player/player_track_subtitle_sheet.dart',
  'docs/LOCAL_PLAYBACK.md'
)
$newFiles | ForEach-Object { if (Test-Path $_) { Remove-Item -LiteralPath $_ -Force } }

# 3. 清理上述文件留下的空目录（仅当目录为空时删除）
@('lib/modules/local', 'lib/pages/local', 'lib/services/local') | ForEach-Object {
  if ((Test-Path $_) -and -not (Get-ChildItem -LiteralPath $_ -Force)) {
    Remove-Item -LiteralPath $_ -Force
  }
}

# 4. 校验工作区状态
git status --short
```

#### Bash（Linux / macOS / Git Bash）

```bash
# 1. 还原全部 19 个修改的代码文件到基线 66caffa
git checkout 66caffa -- \
  android/app/src/main/kotlin/com/example/kazumi/MainActivity.kt \
  lib/core_module.dart \
  lib/pages/index_module.dart \
  lib/pages/my/my_page.dart \
  lib/pages/my/my_space_view.dart \
  lib/pages/player/controller/player_models.dart \
  lib/pages/player/controller/player_playback_controller.dart \
  lib/pages/player/player_controller.dart \
  lib/pages/player/player_item.dart \
  lib/pages/player/player_item_panel.dart \
  lib/pages/player/player_item_surface.dart \
  lib/pages/settings/player_settings.dart \
  lib/pages/video/video_controller.dart \
  lib/pages/video/video_module.dart \
  lib/pages/video/video_page.dart \
  lib/pages/video/video_page_layout.dart \
  lib/pages/video/video_playback_args.dart \
  lib/services/storage/settings_keys.dart \
  lib/services/storage/storage.dart

# （可选）如需同时还原 pubspec.lock：
# git checkout 66caffa -- pubspec.lock

# 2. 精确删除全部 12 个新增文件
rm -f \
  android/app/src/main/kotlin/com/example/kazumi/LocalMediaHandler.kt \
  lib/modules/local/local_history_item.dart \
  lib/repositories/local_history_repository.dart \
  lib/services/local/local_media_picker_service.dart \
  lib/services/local/local_subtitle_service.dart \
  lib/pages/local/local_history_controller.dart \
  lib/pages/local/local_module.dart \
  lib/pages/local/local_page.dart \
  lib/pages/player/controller/player_subtitle_style.dart \
  lib/pages/player/controller/player_track_controller.dart \
  lib/pages/player/player_track_subtitle_sheet.dart \
  docs/LOCAL_PLAYBACK.md

# 3. 清理空目录并检查状态
rmdir lib/modules/local lib/pages/local lib/services/local 2>/dev/null || true
git status --short
```

---

### 4.2 方式二：按功能单元分步回滚（便于二分排查）

#### 单元 1：仅回滚「本地播放」入口 UI（独立可编译，零影响音轨/字幕能力）

适用于仅需隐藏入口、排查「我的」页面布局或路由问题时：

```bash
git checkout 66caffa -- \
  lib/pages/my/my_page.dart \
  lib/pages/my/my_space_view.dart \
  lib/pages/index_module.dart
```

> 说明：`MyDestination.local` 与 `localModule` 仅被以上 3 个文件引用，执行后可直接编译通过，在线/离线播放器的音轨与字幕功能继续生效。

#### 单元 2：仅回滚本地文件播放模式（`video_*` / `local_*` / `LocalMediaHandler`）

适用于排查本地视频播放页、本地历史存储或 Android SAF 通道问题：

```bash
# 先回滚入口与视频页、DI、Storage、Android 原生通道
git checkout 66caffa -- \
  lib/pages/my/my_page.dart \
  lib/pages/my/my_space_view.dart \
  lib/pages/index_module.dart \
  lib/pages/video/video_playback_args.dart \
  lib/pages/video/video_module.dart \
  lib/pages/video/video_controller.dart \
  lib/pages/video/video_page.dart \
  lib/pages/video/video_page_layout.dart \
  lib/core_module.dart \
  lib/services/storage/storage.dart \
  android/app/src/main/kotlin/com/example/kazumi/MainActivity.kt

rm -f \
  android/app/src/main/kotlin/com/example/kazumi/LocalMediaHandler.kt \
  lib/modules/local/local_history_item.dart \
  lib/repositories/local_history_repository.dart \
  lib/services/local/local_media_picker_service.dart \
  lib/services/local/local_subtitle_service.dart \
  lib/pages/local/local_history_controller.dart \
  lib/pages/local/local_module.dart \
  lib/pages/local/local_page.dart
```

> **交叉依赖提示**：`lib/pages/player/player_item.dart` 与 `lib/pages/player/player_item_panel.dart` 同时承载了本地模式分支（引用 `videoPageController.isLocalFileMode` / `hasBangumiContext` / `hasNextOrPrevEpisode` / `displayBarTitle` / `LocalHistoryController` / `LocalMediaPickerService`）以及音轨/字幕弹窗入口。若需要**彻底去除本地模式但保留在线音轨/字幕弹窗**，请同步清理 `player_item.dart` 与 `player_item_panel.dart` 中上述本地模式引用；若仅做二分验证，建议与单元 3 一并按方式一整体回滚。

#### 单元 3：仅回滚音轨与字幕设置（`player_track_*` / `player_subtitle_style.dart` / `player_settings.dart`）

适用于排查 `libass` 渲染、MPV 字幕属性、字幕样式设置或音轨/字幕弹窗引起的问题：

```bash
git checkout 66caffa -- \
  lib/pages/settings/player_settings.dart \
  lib/services/storage/settings_keys.dart \
  lib/pages/player/player_item_surface.dart \
  lib/pages/player/controller/player_playback_controller.dart \
  lib/pages/player/player_controller.dart \
  lib/pages/player/controller/player_models.dart \
  lib/pages/player/player_item.dart \
  lib/pages/player/player_item_panel.dart

rm -f \
  lib/pages/player/controller/player_subtitle_style.dart \
  lib/pages/player/controller/player_track_controller.dart \
  lib/pages/player/player_track_subtitle_sheet.dart
```

> **交叉依赖提示**：`lib/pages/video/video_controller.dart`（构建 `PlaybackInitParams(initialExternalSubtitles: ..., isLocalFileMode: ...)`）与 `lib/pages/video/video_page.dart`（绑定 `playerController.tracks.onExternalSubtitleChanged` / `onAutoSubtitleMounted` / `activeExternalSubtitlePath`）依赖 `PlayerTrackController` 与 `PlaybackInitParams` 新增字段。若仅单独回滚本单元以做排查，需同步移除这两处引用或连同单元 2 一起回滚。

#### 单元 4：清理运行时残留数据（不影响在线历史、收藏与离线下载）

回滚代码后，若希望同时清除运行期产生的本地历史文件与 Android 外挂字幕缓存，可按需执行：

1. **Hive 本地历史文件**：
   - 文件位置：`<ApplicationSupportDirectory>/hive/localHistory.hive` 与 `localHistory.lock`
   - Android（Debug 包，包名 `com.predidit.kazumi.selfuse`）：
     ```bash
     adb shell "run-as com.predidit.kazumi.selfuse rm -f files/hive/localHistory.hive files/hive/localHistory.lock"
     ```
   - Windows（默认支持目录，通常在 `%APPDATA%\com.example\kazumi\hive\` 或 MSIX `LocalCache` 下的 `hive\`）：仅删除 `localHistory.hive` 与 `localHistory.lock`。
   - 说明：`setting.hive` 中新增的 6 个 `subtitle*` 键在回滚后会被旧版无害忽略，**无需删除 `setting.hive`**。
2. **Android 外挂字幕缓存目录**：
   - 目录位置：`<cacheDir>/local_subtitles/`（对应 `/data/data/com.predidit.kazumi.selfuse/cache/local_subtitles`）
   - 清理命令（Debug 包）或通过系统设置「清除缓存」：
     ```bash
     adb shell "run-as com.predidit.kazumi.selfuse rm -rf cache/local_subtitles"
     ```

---

## 5. 构建与验证说明

### 5.1 工具链与环境配置

| 项目 | 验证版本 / 路径 |
|------|-----------------|
| Flutter | `3.50.1`（channel `stable`，Dart `3.14.0`），`<tools-dir>\flutter\bin\flutter.bat` |
| JDK | OpenJDK `21.0.12.1`（Temurin LTS），`JAVA_HOME=<tools-dir>\jdk21\jdk-21.0.12.1+1` |
| Android SDK | `ANDROID_HOME=<tools-dir>\android-sdk`、`ANDROID_SDK_ROOT=<tools-dir>\android-sdk` |
| 镜像 / 代理 | `PUB_HOSTED_URL=https://pub.flutter-io.cn`、`FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn`；按需配置 `HTTP_PROXY` / `HTTPS_PROXY`（如 `http://127.0.0.1:7890`） |

### 5.2 静态分析与 APK 构建命令（PowerShell）

```powershell
$env:JAVA_HOME = '<tools-dir>\jdk21\jdk-21.0.12.1+1'
$env:ANDROID_HOME = '<tools-dir>\android-sdk'
$env:ANDROID_SDK_ROOT = '<tools-dir>\android-sdk'

# 1. Dart 静态分析（可对改动文件子集或全仓执行）
<tools-dir>\flutter\bin\flutter.bat analyze --no-pub `
  lib/core_module.dart `
  lib/modules/local/local_history_item.dart `
  lib/repositories/local_history_repository.dart `
  lib/services/local/local_media_picker_service.dart `
  lib/services/local/local_subtitle_service.dart `
  lib/services/storage/settings_keys.dart `
  lib/services/storage/storage.dart `
  lib/pages/index_module.dart `
  lib/pages/my/my_page.dart `
  lib/pages/my/my_space_view.dart `
  lib/pages/local/local_history_controller.dart `
  lib/pages/local/local_module.dart `
  lib/pages/local/local_page.dart `
  lib/pages/settings/player_settings.dart `
  lib/pages/video/video_playback_args.dart `
  lib/pages/video/video_module.dart `
  lib/pages/video/video_controller.dart `
  lib/pages/video/video_page.dart `
  lib/pages/video/video_page_layout.dart `
  lib/pages/player/controller/player_models.dart `
  lib/pages/player/controller/player_subtitle_style.dart `
  lib/pages/player/controller/player_track_controller.dart `
  lib/pages/player/controller/player_playback_controller.dart `
  lib/pages/player/player_controller.dart `
  lib/pages/player/player_track_subtitle_sheet.dart `
  lib/pages/player/player_item.dart `
  lib/pages/player/player_item_panel.dart `
  lib/pages/player/player_item_surface.dart

# 2. 构建 Android arm64 Debug APK
<tools-dir>\flutter\bin\flutter.bat build apk --debug --target-platform android-arm64
# 产出路径：build/app/outputs/flutter-apk/app-debug.apk
```

### 5.3 验证清单

- **本地播放主链路**
  - [ ] 「我的」页面（窄屏与宽屏）正常显示「本地播放」入口并跳转 `/local/`。
  - [ ] Android 端选择数 GB 的 `.mkv` / `.mp4` / `.ts` / `.m2ts` 时秒开无整文件拷贝，画面与音频正常播放。
  - [ ] 播放页手势（亮度/音量/进度/长按倍速）、倍速、画面比例、超分辨率、截图、PiP 与后台媒体控制正常复用。
  - [ ] 本地模式下自动隐藏剧集栏、侧边栏、弹幕开关/输入框、番剧收藏、下一集、一起看、远程投屏与调试控制台。
- **音轨与外挂字幕**
  - [ ] 已授存储权限时，打开含同目录同名 `.ass`/`.srt` 的视频自动按优先级挂载并弹出提示 Toast；存在多个同目录字幕时均出现在字幕轨列表可切换。
  - [ ] 未授存储权限时，仍可零拷贝播放视频并通过播放页手动选择 `.ass`/`.srt` 外挂字幕（走 `cacheDir/local_subtitles` 缓存）。
  - [ ] 手动选择非字幕格式文件触发错误提示；选择超过 32 MB 文件触发超限提示。
  - [ ] 多音轨 MKV 正常切换音轨，关闭音轨/恢复自动正常。
  - [ ] `libass` 开启时 ASS 特效与中文字体正常渲染且无双字幕；切至 `mediacodec_embed` 或关闭 `libass` 后正常回退至文字叠加模式；字号/缩放/加粗/颜色/底部边距/时间偏移调节正常并持久化。
- **本地历史与隔离**
  - [ ] 播放一段时间退出后，「最近播放」记录进度条、播放时间与外挂字幕角标；再次点击正确断点续播；接近结尾（≤5s）退出后进度归零。
  - [ ] 移动/删除原视频或撤销权限后点击历史卡片提示失效，不崩溃。
  - [ ] 单条删除、清空全部记录正常；开启无痕模式后不写入新本地历史。
  - [ ] 在线历史页与 WebDAV 同步不含任何本地视频记录。
- **既有功能回归**
  - [ ] 在线番剧搜索、规则解析、在线播放、弹幕、一起看、离线下载与离线播放、WebDAV 同步均无回归。
