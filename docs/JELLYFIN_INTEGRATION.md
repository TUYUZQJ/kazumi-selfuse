# Kazumi 局域网 Jellyfin 媒体库接入改造文档

> 基线提交：`66caffa` + 上一轮「本地播放」改造（见 [LOCAL_PLAYBACK.md](LOCAL_PLAYBACK.md)）  
> 目标：在不新增第三方依赖、不另起播放器、不破坏现有在线番剧/规则/弹幕/一起看/离线下载/WebDAV 同步与上一轮本地播放链路的前提下，为 Kazumi 接入局域网 Jellyfin 影视服务器（已针对 Jellyfin 12.4.0 实测验证）。

---

## 1. 概述与核心设计

### 一句话核心说明

本次改造在「我的」页面与「本地播放」并列新增「Jellyfin 媒体库」入口（路由 `/jellyfin/`，配置入口位于「设置 → Jellyfin → Jellyfin 服务器」`/settings/jellyfin`），播放时通过 `/video/` 路由新参数 `JellyfinVideoPlaybackArgs` 直接复用原生 `VideoPage` / `VideoPageController` / `PlayerController` / `PlayerPlaybackController` 内置的同一个 `media_kit` `Player` 与 `VideoController` 实例，**默认优先走直链播放（Direct Play `/Videos/{itemId}/stream?static=true`），仅在直链不可用或起播失败时自动回退至 HLS 转码（`/Videos/{itemId}/master.m3u8`）**。

### 核心能力范围

- **Jellyfin 服务器设置与凭据持久化（`/settings/jellyfin`）**：
  - 在设置页新增独立「Jellyfin」区块，支持配置服务器地址、账号、密码，提供「连接测试并保存」「仅保存配置」「进入媒体库」「清除配置」操作。
  - 连接测试通过 `POST /Users/AuthenticateByName` + `GET /System/Info/Public`（失败回退 `GET /System/Info`），成功后展示服务器名称、服务器版本与用户名。
  - 凭据使用 Kazumi 既有 `GStorage`（`setting` Hive Box）+ 独立 `SettingGroup.jellyfin` 下的 8 个 `SettingsKeys.jellyfin*` 键持久化，完全不触碰任何 `webDav*` 键或 `localHistory` Box。
- **按媒体库分组的海报墙与剧集详情（`/jellyfin/`、`/jellyfin/series`）**：
  - 拉取 `/Users/{userId}/Views` 并按视频媒体库分组展示（支持顶部筛选芯片切换「全部」或单个媒体库，空媒体库同样清晰呈现分组与空态提示）。
  - 点击电影条目直接播放；点击剧集（`Series`）进入剧集详情页查看按季分组的分集列表、缩略图、分辨率/外挂字幕角标、已看进度与一键「继续观看 / 播放」按钮。
  - 缺少 Primary 封面的条目自动渲染 Material 3 渐变占位卡片，避免触发 404 请求。
- **复用原生播放器、直链优先与字幕继承**：
  - 通过 `JellyfinVideoPlaybackArgs` 复用 `VideoPage` + `PlayerController`，继承倍速、手势、画面比例、超分辨率、截图、PiP、`audio_service` 媒体通知、音轨/字幕轨切换面板与 `libass` / 文字叠加字幕渲染设置。
  - 多集剧集自动填充 `roadList`，支持播放页分集侧栏、上一集/下一集切集、自动连播下一集；自动隐藏弹幕、番剧评论、番剧收藏、下载、SyncPlay、WebDAV 历史同步与调试日志按钮。
  - 直链播放 MKV/MP4 时，MPV 原生解析全部内嵌音轨与内嵌字幕；同时自动提取 Jellyfin 返回的外挂文本字幕（`.ass`/`.ssa`/`.srt`/`.vtt` 等），按「默认 → 中文优先 → ASS/SSA → SRT → VTT」排序并通过 `PlayerTrackController` 挂载，支持带人类可读标题显示（绝不在 UI 或 Toast 中暴露 `api_key`）。
- **播放进度双向同步**：
  - 通过串行队列 `JellyfinPlaybackReporter` 在起播（`POST /Sessions/Playing`）、每 10 秒播放心跳及暂停/恢复/拖拽进度（`POST /Sessions/Playing/Progress`）、切集/播完/退出（`POST /Sessions/Playing/Stopped`）向 Jellyfin 上报播放进度（Ticks 单位：`1s = 10,000,000 ticks`），并遵守无痕模式（`SettingsKeys.privateMode`）。
  - 下次打开条目或切集时实时拉取最新 `UserData.PlaybackPositionTicks`，遵守 `SettingsKeys.playResume` 与近结尾归零阈值（`nearEndWatchedThreshold = 5s`）实现断点续播；退出播放后返回剧集详情页/媒体库页自动刷新进度条。
- **离线容错与局域网代理绕过**：
  - 应用启动期零网络请求，仅在用户进入 Jellyfin 页面或设置页时按需请求；服务器离线、超时、密码错误或未配置时展示明确中文提示与重试/设置跳转按钮，不影响 Kazumi 任何其他功能。
  - 自动识别局域网与回环主机（`localhost`、`127.0.0.0/8`、`::1`、`10.0.0.0/8`、`172.16.0.0/12`、`192.168.0.0/16`、`169.254.0.0/16`、`*.local`、`*.lan`、IPv6 ULA/Link-Local），在 API 请求（Dio）、封面图缓存（`JellyfinImageCacheManager`）和播放器流媒体（`PlaybackInitParams.bypassProxy`）全链路自动绕过 HTTP 代理直连，防止本机或系统代理阻断局域网视频流。

### 调用链路概览

```text
MySpaceView (MyDestination.jellyfin，与 MyDestination.local 并列)
  └─> MyPage ('/jellyfin/')
        └─> JellyfinLibraryPage (按媒体库分组海报墙 / 离线容错 / 筛选)
              ├─> SettingsPage ('/settings/jellyfin') -> JellyfinSettingsPage
              ├─> Movie 点击 -> context.pushNamed('/video/', arguments: JellyfinVideoPlaybackArgs(...))
              └─> Series 点击 -> JellyfinSeriesPage ('/jellyfin/series')
                    └─> 分集点击 -> context.pushNamed('/video/', arguments: JellyfinVideoPlaybackArgs(...))
                          └─> VideoPage / VideoPageController (isJellyfinMode = true)
                                ├─> JellyfinService.resolvePlayback(...)
                                │     ├─ 直链优先: /Videos/{itemId}/stream?static=true
                                │     ├─ 转码回退: /Videos/{itemId}/master.m3u8
                                │     └─ 外挂字幕提取 + 最新断点拉取
                                ├─> PlayerController / PlayerPlaybackController (复用 media_kit Player + VideoController)
                                │     └─> PlayerTrackController (内嵌音轨/字幕轨 + Jellyfin 外挂字幕标题挂载)
                                └─> JellyfinPlaybackReporter
                                      ├─ POST /Sessions/Playing
                                      ├─ POST /Sessions/Playing/Progress
                                      └─ POST /Sessions/Playing/Stopped
```

---

## 2. 改动清单

> 统计说明：本轮改造叠加在基线 `66caffa` + 上一轮「本地播放」改造之上。
> - **本轮新增文件**：**10 个** Dart 代码文件 + 本文档 `docs/JELLYFIN_INTEGRATION.md`，共 **11 个**。
> - **本轮修改文件**：**17 个** Dart 代码文件（其中 2 个为本轮首次修改的既有文件，13 个为在上一轮改动基础上增量扩展的跟踪文件，2 个为上一轮新增的 `player_track_*` 文件）。

### 2.1 本轮新增文件（10 个代码文件 + 1 个文档）

| # | 文件路径 | 职责 | 关键导出类 / 符号 |
|---|----------|------|-------------------|
| 1 | `lib/modules/jellyfin/jellyfin_models.dart` | Jellyfin 配置、连接结果、媒体库视图、媒体条目、流/源信息、外挂字幕、解析播放结果与播放会话等不可变模型及 Ticks 转换工具 | `JellyfinConfig`、`JellyfinConnectionResult`、`JellyfinLibraryView`、`JellyfinMediaStream`、`JellyfinMediaSource`、`JellyfinMediaItem`、`JellyfinLibraryGroup`、`JellyfinPlayableItem`、`JellyfinExternalSubtitle`、`JellyfinResolvedPlayback`、`JellyfinPlaybackSession` |
| 2 | `lib/services/jellyfin/jellyfin_exception.dart` | Jellyfin 领域错误分类与中文化异常封装 | `JellyfinErrorKind`、`JellyfinException` |
| 3 | `lib/services/jellyfin/jellyfin_network_utils.dart` | 局域网/回环主机检测、服务器 URL 规范化、LAN 自动绕过代理的 `HttpClient` 与图片缓存管理器 | `isPrivateOrLoopbackHost`、`normalizeJellyfinBaseUrl`、`createJellyfinHttpClient`、`JellyfinImageFileService`、`JellyfinImageCacheManager` |
| 4 | `lib/services/jellyfin/jellyfin_service.dart` | Jellyfin 凭据读写、设备 ID 持久化、`MediaBrowser` 认证头构造、401 自动重登、媒体库/分集/详情查询、直链/HLS 转码与外挂字幕解析、进度上报 HTTP 封装 | `JellyfinService`（`ChangeNotifier`） |
| 5 | `lib/services/jellyfin/jellyfin_playback_reporter.dart` | 基于 `AsyncSerialQueue` 的播放会话进度串行上报器，幂等停止上报、遵守无痕模式并在停止后通知 UI 刷新 | `JellyfinPlaybackReporter`（`startSession`、`reportProgress`、`stopSession`、`clearSession`、`progressRevision`） |
| 6 | `lib/pages/jellyfin/jellyfin_module.dart` | 注册 `/jellyfin` 模块及 `/`（媒体库）、`/series`（剧集详情）路由 | `jellyfinModule` |
| 7 | `lib/pages/jellyfin/jellyfin_settings_page.dart` | 「Jellyfin 服务器」设置页：地址/账号/密码表单、连接状态卡、连接测试并保存（展示服务器名/版本/用户名）、仅保存与清除配置 | `JellyfinSettingsPage` |
| 8 | `lib/pages/jellyfin/jellyfin_poster_image.dart` | 通用海报/缩略图组件：集成 `JellyfinImageCacheManager`、认证请求头与无图/失败时的 Material 3 渐变占位图 | `JellyfinPosterImage` |
| 9 | `lib/pages/jellyfin/jellyfin_library_page.dart` | 「Jellyfin 媒体库」页：媒体库筛选栏、按库分组海报墙、观看进度/未看角标、下拉刷新、未配置引导与离线错误页 | `JellyfinLibraryPage` |
| 10 | `lib/pages/jellyfin/jellyfin_series_page.dart` | 「剧集详情」页：剧集概览与智能「继续观看」按钮、多季切换、分集缩略图列表、分辨率/外挂字幕标识、返回自动刷新进度 | `JellyfinSeriesPage` |
| 11 | `docs/JELLYFIN_INTEGRATION.md` | 本改造架构、改动清单、接口用法、回滚步骤与构建验证文档 | — |

### 2.2 本轮修改文件（17 个代码文件）

| # | 文件路径 | 本轮改动点 | 隔离与兼容保障 |
|---|----------|------------|----------------|
| 1 | `lib/services/storage/settings_keys.dart` | 新增 `SettingGroup.jellyfin` 及 8 个独立 `SettingsKeys.jellyfin*` 键并注册到 `SettingsKeys.all` | 不碰任何 `webDav*`、播放器或历史键；默认值均为空串，零硬编码 |
| 2 | `lib/core_module.dart` | 新增单例绑定 `JellyfinService`、`JellyfinPlaybackReporter` | 纯增量 DI 注册，启动期不触发任何网络 IO |
| 3 | `lib/pages/index_module.dart` | 挂载 `..module(jellyfinModule)` 注册 `/jellyfin/` 路由 | 独立路径前缀 `/jellyfin`，与 `/local/` 及既有路由零冲突 |
| 4 | `lib/pages/settings/settings_page.dart` | `_settingsGroups` 新增独立 `'Jellyfin'` 区块（指向 `/settings/jellyfin`） | 仅追加分组，不改动其他设置分类与导航逻辑 |
| 5 | `lib/pages/settings/settings_module.dart` | 注册 `/settings/jellyfin` 子路由并注入 `JellyfinService` | 纯增量路由注册 |
| 6 | `lib/pages/my/my_page.dart` | `MyDestination` 跳转映射新增 `MyDestination.jellyfin => '/jellyfin/'` | 仅追加枚举分支 |
| 7 | `lib/pages/my/my_space_view.dart` | `MyDestination` 新增 `jellyfin`；宽屏与窄屏均将「本地播放」与「Jellyfin 媒体库」以 `_AdaptivePair` 并列呈现 | 保留上一轮「本地播放」与全部既有卡片 |
| 8 | `lib/pages/video/video_playback_args.dart` | 新增 `JellyfinVideoPlaybackArgs` 子类（携带 `seriesTitle`、`episodes`、`initialEpisodeIndex`） | `Online*` / `Offline*` / `LocalFile*` 签名零变动 |
| 9 | `lib/pages/video/video_controller.dart` | 注入 `JellyfinService` 与 `JellyfinPlaybackReporter`；新增非 `@observable` 状态 `isJellyfinMode`、`_initForJellyfinPlayback`、`_changeJellyfinEpisode`（直链优先 + HLS 回退 + 字幕标题映射 + 断点恢复）、`reportJellyfinProgress`、`flushJellyfinStopped`；`hasBangumiContext` 更新为 `!isLocalFileMode && !isJellyfinMode` | 严格隔离在 `isJellyfinMode` 分支，未改动 `.g.dart` 生成文件与在线/离线/本地分支 |
| 10 | `lib/pages/video/video_page.dart` | 接入 `_initJellyfinMode`、退出/销毁幂等 `_flushJellyfinStopped`；多集剧集展示独立分集列表面板（不含番剧评论与下载按钮），单部电影隐藏侧栏/标签栏；`episodePanel` 下载查询增加 `hasBangumiContext` 守卫 | 所有改动由 `isJellyfinMode` / `hasBangumiContext` 守卫，在线/离线/本地行为零变化 |
| 11 | `lib/pages/player/controller/player_models.dart` | `PlaybackInitParams` 新增可选默认值字段 `initialExternalSubtitleTitles = const {}` 与 `bypassProxy = false` | 100% 向后兼容既有调用方 |
| 12 | `lib/pages/player/controller/player_playback_controller.dart` | `createVideoController` 新增可选参数 `bypassProxy = false`，为 `true` 时跳过为 MPV 设置 `http-proxy` | 默认 `false`，在线播放代理逻辑保持不变 |
| 13 | `lib/pages/player/controller/player_track_controller.dart` | `attach` 新增可选 `initialExternalSubtitleTitles`；新增 `labelForExternalSubtitle` 与 `activeExternalSubtitleLabel` 清洗 HTTP 字幕标题并防止泄露 `api_key` | 本地文件路径仍按 `p.basename` 显示，完全兼容本地播放 |
| 14 | `lib/pages/player/player_controller.dart` | 将 `params.bypassProxy` 透传给 `playback.createVideoController`，将 `params.initialExternalSubtitleTitles` 透传给 `tracks.attach` | 纯增量透传 |
| 15 | `lib/pages/player/player_track_subtitle_sheet.dart` | 当前外挂字幕展示优先使用 `tracks.activeExternalSubtitleLabel` | 避免在 UI 中显示含查询参数的原始字幕 URL |
| 16 | `lib/pages/player/player_item.dart` | Jellyfin 模式下禁用弹幕与 WebDAV 历史同步、接入 `audio_service` 媒体会话、每 10 秒心跳及暂停/恢复/Seek/播完上报 Jellyfin 进度、切集/连播支持服务端断点恢复 | 与在线历史、WebDAV、SyncPlay、本地历史完全隔离 |
| 17 | `lib/pages/player/player_item_panel.dart` | 将弹幕栏/紧凑顶栏标题/紧凑字幕按钮/更多菜单弹幕项判断从 `isLocalFileMode` 泛化为 `hasBangumiContext`；保留 Jellyfin HTTP 流的远程投屏与外部播放能力 | 在线/离线/本地播放 UI 零回归 |

### 2.3 零改动保护项

- `pubspec.yaml`：零修改，完全复用既有 `dio`、`cached_network_image`、`flutter_cache_manager`、`hive_ce`、`flutter_modular`、`media_kit`、`media_kit_video`。
- `android/app/src/main/AndroidManifest.xml`：零修改（既有 `android:usesCleartextTraffic="true"` 已允许局域网 HTTP）。
- `lib/services/storage/storage.dart` 与 `lib/hive_registrar.g.dart`：零修改（复用既有 `setting` Box，无新增 `TypeAdapter`）。
- `lib/services/sync/webdav.dart` 与所有 `webDav*` 键：零修改。
- `lib/pages/local/`、`lib/services/local/`、`lib/repositories/local_history_repository.dart`、`LocalMediaHandler.kt`：零修改。
- 所有 `.g.dart` 生成文件（`video_controller.g.dart`、`player_playback_controller.g.dart` 等）：零修改。

---

## 3. Jellyfin 接口用法与协议细节（Jellyfin 12.4.0 实测）

### 3.1 认证与请求头规范

实测 Jellyfin 12.4.0 时发现：部分接口（如 `/Items`、`/Videos/{id}/master.m3u8`）仅传 query 参数 `api_key` 会返回 `401 Unauthorized`，而携带标准 `MediaBrowser` 授权头则全部稳定通过。因此本集成对所有请求统一发送：

- **登录前（`POST /Users/AuthenticateByName`）**：
  ```http
  Authorization: MediaBrowser Client="Kazumi", Device="<Platform>", DeviceId="<PersistedHexId>", Version="<AppVersion>"
  Content-Type: application/json
  ```
  Body：
  ```json
  { "Username": "<username>", "Pw": "<password>" }
  ```
  返回 `AccessToken`、`User.Id`、`User.Name`、`ServerId`。

- **登录后（所有业务接口、流媒体与图片请求）**：
  ```http
  Authorization: MediaBrowser Client="Kazumi", Device="<Platform>", DeviceId="<PersistedHexId>", Version="<AppVersion>", Token="<AccessToken>"
  X-Emby-Token: <AccessToken>
  ```
  流媒体 URL 与图片 URL 同时附加 `api_key=<AccessToken>` 兼容标准直链与外置播放器。若接口返回 `401`，`JellyfinService` 自动使用本地凭据静默重新认证一次并重试。

### 3.2 核心接口清单

| 用途 | 方法与路径 | 关键参数 / 说明 |
|------|------------|-----------------|
| 服务器信息 | `GET /System/Info/Public`（回退 `GET /System/Info`） | 读取 `ServerName`、`Version` |
| 用户认证 | `POST /Users/AuthenticateByName` | 返回 `AccessToken`、`User.Id`、`User.Name` |
| 媒体库分组 | `GET /Users/{userId}/Views` | 过滤非视频库（`music`/`books`/`playlists`/`livetv`/`trailers`/`photos`），保留 `tvshows`/`movies`/`mixed` 等 |
| 库内条目列表 | `GET /Items` | `UserId`、`ParentId`、`Recursive=true`、`IncludeItemTypes=Series,Movie`、`Fields=Path,ProductionYear,Overview,UserData,CommunityRating,MediaSources`、`SortBy=SortName` |
| 剧集分集列表 | `GET /Shows/{seriesId}/Episodes` | `UserId`、`Fields=Path,Overview,MediaSources,MediaStreams,UserData,RunTimeTicks` |
| 条目最新状态 | `GET /Users/{userId}/Items/{itemId}` | 播放前拉取最新 `UserData.PlaybackPositionTicks` |
| 封面 / 缩略图 | `GET /Items/{id}/Images/Primary` | `maxHeight=450`（或 `maxWidth=480`）、`tag=<PrimaryImageTag>`、`api_key=<token>`；无 `Primary` 标签时不发请求 |
| 播放信息与字幕 | `POST /Items/{itemId}/PlaybackInfo` | 传入 `UserId` 与 Kazumi `DeviceProfile`（声明 MKV/MP4/TS 等直链容器与 ASS/SRT/VTT 字幕能力），返回 `PlaySessionId`、`MediaSources` 与外挂字幕 `DeliveryUrl` |
| 直链播放（优先） | `GET /Videos/{itemId}/stream` | `static=true&mediaSourceId=<id>&api_key=<token>` + 认证头；MPV 原生解码全部内嵌音轨与内嵌字幕 |
| 转码回退（HLS） | `GET /Videos/{itemId}/master.m3u8`（或服务端 `TranscodingUrl`） | 仅当 `SupportsDirectPlay`/`SupportsDirectStream` 均不可用，或直链 `playerController.init` 失败时自动回退 |
| 外挂字幕流 | 优先 `DeliveryUrl`，回退 `GET /Videos/{itemId}/{mediaSourceId}/Subtitles/{index}/0/Stream.{ext}` | 通过 `PlayerTrackController` 挂载，保留 `DisplayTitle` |
| 上报开始播放 | `POST /Sessions/Playing` | `ItemId`、`MediaSourceId`、`PlaySessionId`、`PlayMethod`、`PositionTicks`、`IsPaused`、`CanSeek` |
| 上报播放进度 | `POST /Sessions/Playing/Progress` | 每 10 秒心跳（`EventName: "TimeUpdate"`）、暂停（`"Pause"`）、恢复（`"Unpause"`）及 Seek 后立即上报 |
| 上报停止播放 | `POST /Sessions/Playing/Stopped` | 退出播放页、切集或播放完成时幂等上报，落盘 `PositionTicks`（遵守 `SettingsKeys.privateMode`） |

> **说明**：Jellyfin 服务器端默认配置有最小续播百分比（通常为片长的 5%），低于该阈值时服务端不会写入断点；超过阈值后再次打开即可在 Kazumi 中自动续播。

### 3.3 持久化存储键（全部位于 `GStorage` `setting` Box，`SettingGroup.jellyfin`）

| SettingKey | 类型 | 默认值 | 说明 |
|------------|------|--------|------|
| `jellyfinServerUrl` | `String` | `''` | 规范化后的主服务器地址（去除末尾 `/`；多地址保存时持续与第 1 项主候选地址保持同步，用于向后兼容与回滚安全） |
| `jellyfinUsername` | `String` | `''` | Jellyfin 账号 |
| `jellyfinPassword` | `String` | `''` | Jellyfin 密码（仅存本地，日志脱敏不打印） |
| `jellyfinAccessToken` | `String` | `''` | 当前会话 AccessToken（仅存本地，不打印） |
| `jellyfinUserId` | `String` | `''` | 当前登录用户 `User.Id` |
| `jellyfinServerName` | `String` | `''` | 最近一次连接成功时的服务器名称 |
| `jellyfinServerVersion` | `String` | `''` | 最近一次连接成功时的服务器版本 |
| `jellyfinDeviceId` | `String` | `''` | 首次生成的 32 位随机十六进制设备 ID |
| `jellyfinServerUrls` | `String` | `''` | JSON 数组形式保存的有序候选服务器地址列表（第 1 项为主地址），为空时自动兼容读取老的 `jellyfinServerUrl` |
| `jellyfinActiveServerUrl` | `String` | `''` | 缓存最近一次探测/连接成功的当前生效服务器地址，下次优先尝试该地址 |

> **向后兼容说明**：启用多地址后，`jellyfinServerUrl` 仍会在每次保存或连接测试成功时与第 1 项主候选地址保持同步写入，确保旧版本读取或单地址回滚时不会丢失主服务器配置。

---

## 4. 回滚步骤

所有命令均采用**显式路径删除 + 显式路径还原**，绝不使用 `git clean -fd`。

### 4.1 场景 A：仅移除 Jellyfin 入口与新增代码（保留上一轮本地播放）

> 提示：由于上一轮本地播放与本轮 Jellyfin 均基于未提交工作区，且共用 15 个已修改文件；若你在本轮改造前已将上一轮提交为独立 commit（记作 `<local-playback-commit>`），可直接用方式一恢复至该提交；若尚未提交上一轮，请先保留备份或按以下清单精准移除 Jellyfin 相关分支。

#### 若已将上一轮本地播放提交为 `<local-playback-commit>`（PowerShell）

```powershell
# 1. 将本轮修改的 17 个文件还原到上一轮提交 <local-playback-commit>
git checkout <local-playback-commit> -- `
  lib/services/storage/settings_keys.dart `
  lib/core_module.dart `
  lib/pages/index_module.dart `
  lib/pages/settings/settings_page.dart `
  lib/pages/settings/settings_module.dart `
  lib/pages/my/my_page.dart `
  lib/pages/my/my_space_view.dart `
  lib/pages/video/video_playback_args.dart `
  lib/pages/video/video_controller.dart `
  lib/pages/video/video_page.dart `
  lib/pages/player/controller/player_models.dart `
  lib/pages/player/controller/player_playback_controller.dart `
  lib/pages/player/controller/player_track_controller.dart `
  lib/pages/player/player_controller.dart `
  lib/pages/player/player_track_subtitle_sheet.dart `
  lib/pages/player/player_item.dart `
  lib/pages/player/player_item_panel.dart

# 2. 精确删除本轮全部 11 个新增文件（10 个代码文件 + 本文档）
$jellyfinFiles = @(
  'lib/modules/jellyfin/jellyfin_models.dart',
  'lib/services/jellyfin/jellyfin_exception.dart',
  'lib/services/jellyfin/jellyfin_network_utils.dart',
  'lib/services/jellyfin/jellyfin_service.dart',
  'lib/services/jellyfin/jellyfin_playback_reporter.dart',
  'lib/pages/jellyfin/jellyfin_module.dart',
  'lib/pages/jellyfin/jellyfin_settings_page.dart',
  'lib/pages/jellyfin/jellyfin_poster_image.dart',
  'lib/pages/jellyfin/jellyfin_library_page.dart',
  'lib/pages/jellyfin/jellyfin_series_page.dart',
  'docs/JELLYFIN_INTEGRATION.md'
)
$jellyfinFiles | ForEach-Object { if (Test-Path $_) { Remove-Item -LiteralPath $_ -Force } }

# 3. 清理空目录
@('lib/modules/jellyfin', 'lib/services/jellyfin', 'lib/pages/jellyfin') | ForEach-Object {
  if ((Test-Path $_) -and -not (Get-ChildItem -LiteralPath $_ -Force)) {
    Remove-Item -LiteralPath $_ -Force
  }
}

# 4. 校验状态
git status --short
```

### 4.2 场景 B：一次性回滚到原始基线 `66caffa`（同时移除本轮 Jellyfin 与上一轮本地播放）

```powershell
# 1. 还原全部修改的跟踪文件到基线 66caffa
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
  lib/pages/settings/settings_module.dart `
  lib/pages/settings/settings_page.dart `
  lib/pages/video/video_controller.dart `
  lib/pages/video/video_module.dart `
  lib/pages/video/video_page.dart `
  lib/pages/video/video_page_layout.dart `
  lib/pages/video/video_playback_args.dart `
  lib/services/storage/settings_keys.dart `
  lib/services/storage/storage.dart

# 2. 精确删除两轮改造的全部新增文件
$allNewFiles = @(
  'lib/modules/jellyfin/jellyfin_models.dart',
  'lib/services/jellyfin/jellyfin_exception.dart',
  'lib/services/jellyfin/jellyfin_network_utils.dart',
  'lib/services/jellyfin/jellyfin_service.dart',
  'lib/services/jellyfin/jellyfin_playback_reporter.dart',
  'lib/pages/jellyfin/jellyfin_module.dart',
  'lib/pages/jellyfin/jellyfin_settings_page.dart',
  'lib/pages/jellyfin/jellyfin_poster_image.dart',
  'lib/pages/jellyfin/jellyfin_library_page.dart',
  'lib/pages/jellyfin/jellyfin_series_page.dart',
  'docs/JELLYFIN_INTEGRATION.md',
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
$allNewFiles | ForEach-Object { if (Test-Path $_) { Remove-Item -LiteralPath $_ -Force } }

# 3. 清理空目录
@(
  'lib/modules/jellyfin', 'lib/services/jellyfin', 'lib/pages/jellyfin',
  'lib/modules/local', 'lib/services/local', 'lib/pages/local'
) | ForEach-Object {
  if ((Test-Path $_) -and -not (Get-ChildItem -LiteralPath $_ -Force)) {
    Remove-Item -LiteralPath $_ -Force
  }
}

git status --short
```

### 4.3 运行时残留数据说明

- `setting.hive` 中新增的 8 个 `jellyfin*` 键在回滚后会被旧版无害忽略，**无需删除 `setting.hive`**；如需主动清理，可在回滚前在「设置 → Jellyfin 服务器」点击「清除配置」。
- 独立图片缓存目录 `jellyfinImageCache` 位于应用临时缓存目录，可通过「设置 → 存储与日志」或系统清除缓存一并清理，不影响其他功能。

---

## 5. 构建与验证说明

### 5.1 静态分析与构建命令（PowerShell）

```powershell
$env:JAVA_HOME = '<tools-dir>\jdk21\jdk-21.0.12.1+1'
$env:ANDROID_HOME = '<tools-dir>\android-sdk'
$env:ANDROID_SDK_ROOT = '<tools-dir>\android-sdk'
$env:HTTP_PROXY = 'http://127.0.0.1:7890'
$env:HTTPS_PROXY = 'http://127.0.0.1:7890'
$env:PUB_HOSTED_URL = 'https://pub.flutter-io.cn'
$env:FLUTTER_STORAGE_BASE_URL = 'https://storage.flutter-io.cn'

# 1. 全量静态分析（要求 0 error / 0 warning）
<tools-dir>\flutter\bin\flutter.bat analyze --no-pub

# 2. 构建 Android arm64 Debug APK
<tools-dir>\flutter\bin\flutter.bat build apk --debug --target-platform android-arm64
```

### 5.2 功能验证清单

- **设置与连接测试**
  - [ ] 「设置 → Jellyfin → Jellyfin 服务器」填写局域网地址、账号、密码，点击「连接测试并保存」正确显示服务器名称、版本与用户名；重启应用后凭据持久化保留。
  - [ ] WebDAV 配置与同步状态未受任何影响。
- **入口与媒体库浏览**
  - [ ] 「我的」页面（窄屏与宽屏）与「本地播放」并列展示「Jellyfin 媒体库」入口，点击进入 `/jellyfin/`。
  - [ ] 媒体库按分组展示海报墙，支持筛选单个媒体库；空媒体库正常展示空态提示；无封面剧集展示占位海报无 404 报错。
  - [ ] 点击剧集进入 `/jellyfin/series`，正常显示分集列表、缩略图、时长、分辨率与外挂字幕角标。
- **播放与字幕**
  - [ ] 点击剧集分集或电影进入 Kazumi 原生 `VideoPage`，优先走直链播放；MKV 内嵌音轨/内嵌字幕与 Jellyfin 外挂 `.ass`/`.srt` 字幕均可在「音轨与字幕」面板切换且不泄露 `api_key`。
  - [ ] 多集剧集支持播放页分集侧栏、上一集/下一集与播完自动连播。
- **进度同步与离线可用**
  - [ ] 播放超过服务端最小续播阈值后暂停/退出，再次打开可从上次位置断点续播；返回剧集页进度条自动更新。
  - [ ] 关闭或断开 Jellyfin 服务器时，设置页与媒体库页给出明确中文错误提示，Kazumi 在线番剧、弹幕、离线下载、WebDAV 与本地播放全部正常可用。

---

## 6. 多地址与自动探测

为适配同一台 Jellyfin 服务器在不同网络环境下的访问需求（例如在家通过局域网直连 `http://192.168.x.x:8096`，外出通过 Tailscale 组网访问 `http://100.x.x.x:8096` 或 `http://jellyfin.example.ts.net:8096`），本轮在既有单地址 Jellyfin 接入基础上增量引入了**有序多候选地址配置、并发自动探测与缓存切换、Tailscale 网段代理绕过**能力。

### 6.1 功能与交互说明

- **多候选地址管理（`JellyfinSettingsPage` + `jellyfin_server_url_list.dart`）**：
  - 「设置 → Jellyfin → Jellyfin 服务器」支持配置多个有序候选服务器地址（支持 3 个及以上、可自由添加与删除，始终保留第 1 项为主地址）。
  - 每个候选地址支持「上移 / 下移」调整优先级顺序；列表顺序即自动探测时的优先级顺序（越靠前优先级越高）。
- **逐地址探测可视化与状态高亮**：
  - 设置页提供「探测地址」与「连接测试并保存」两个操作，点击后实时展示每个候选地址的探测状态：
    - `可连接`（`JellyfinEndpointStatus.reachable`，HTTP 200）
    - `超时`（`JellyfinEndpointStatus.timeout`）
    - `拒绝连接`（`JellyfinEndpointStatus.connectionRefused`）
    - `证书错误`（`JellyfinEndpointStatus.certificateError`）
    - `无法解析地址`（`JellyfinEndpointStatus.dnsError`）
    - `网络不可达`（`JellyfinEndpointStatus.networkError`）
    - `HTTP 状态码`（`JellyfinEndpointStatus.httpError`，如 `HTTP 404` / `HTTP 502`）
    - 以及 `地址无效`（`JellyfinEndpointStatus.invalidUrl`）/ `连接失败`（`JellyfinEndpointStatus.unknownError`）
  - 对当前已选中生效的候选地址高亮标注「当前使用中」，便于一眼确认当前路由。
- **媒体库页当前地址横幅（`JellyfinLibraryPage`）**：
  - 进入「Jellyfin 媒体库」页时，顶部信息横幅展示当前生效地址的主机名（例如局域网 IP、Tailscale IP 或域名），方便用户即时识别当前走的是局域网直连还是 Tailscale。

### 6.2 自动探测与缓存策略

端点探测引擎由 `lib/services/jellyfin/jellyfin_probe.dart` 中的 `JellyfinEndpointProber` 实现，并由 `JellyfinService` 统一调度：

- **统一探测协议与超时**：
  - 探测接口：`GET /System/Info/Public`（无需凭据即可验证服务可达性并提取 `ServerName` / `Version`）。
  - 单地址超时固定为 **2 秒**（常量 `jellyfinProbeTimeout = Duration(seconds: 2)`），由 Dio 超时 + 独立硬超时定时器与 `CancelToken` 双重保障，不会阻塞界面。
  - **仅 HTTP 200** 判定为可用（`JellyfinEndpointStatus.reachable`），其他状态码归类为 `HTTP <状态码>` 不可用。
- **进入媒体库页时（缓存优先 + 并发择优）**：
  - `JellyfinService.fetchLibraryGroups(probeServer: true)` 调用 `probeAndSelectServer(preferCached: true, waitForAll: false)`。
  - 若本地缓存的 `jellyfinActiveServerUrl` 非空且仍存在于当前候选列表中，**优先探测该缓存地址**；若返回 HTTP 200 则立即命中并返回（`usedCachedUrl = true`），跳过其余候选探测以缩短首屏等待。
  - 若缓存地址不可达或尚未缓存，则对其余/全部候选地址发起**并发探测**；一旦优先级最高的可用候选地址确认返回 HTTP 200，立即取消更低优先级的在途请求，选取该地址并持久化更新 `jellyfinActiveServerUrl`。
- **设置页点击「探测地址」或「连接测试并保存」时（全量并发探测）**：
  - `JellyfinService.probeServerUrls(..., waitForAll: true)` 与 `testAndSaveConnection(...)` 均以 `useCacheFirst: false, waitForAll: true` 并发探测全部候选地址，等待所有候选在 2 秒超时窗口内全部返回结果，以完整呈现每个地址的探测状态与耗时。
  - 按候选列表顺序选取优先级最高的 HTTP 200 地址作为当前生效地址；执行「连接测试并保存」时，进一步对该生效地址调用 `POST /Users/AuthenticateByName` 完成认证并保存全部配置与会话。
- **全部候选地址均不可用时**：
  - 通过 `JellyfinProbeReport.formatFailureMessage()` 生成明确中文错误提示，逐条列出每个候选地址及其具体失败原因（`超时` / `拒绝连接` / `证书错误` / `无法解析地址` / `网络不可达` / `HTTP <状态码>` / `地址无效` 等），便于快速定位问题。
- **运行期网络切换兜底（自动故障转移）**：
  - 当用户在播放中途或浏览剧集时发生网络环境切换（例如从家庭 Wi-Fi 切到蜂窝 + Tailscale），`JellyfinService._withAutoReauth(..., allowFailover: true)` 在 `resolvePlayback`（播放解析）、`fetchSeriesEpisodes`（分集查询）、`fetchItemDetails`（条目详情查询）等请求遭遇超时或网络异常（`JellyfinErrorKind.timeout` / `JellyfinErrorKind.network`）且配置了多个候选地址时，会自动调用 `probeAndSelectServer(preferCached: false, waitForAll: false)` 重新探测并切换到可用候选地址后重试一次。
  - 播放进度上报接口（`reportPlaybackStart` / `reportPlaybackProgress` / `reportPlaybackStopped`）显式设置 `allowFailover: false`，避免在会话上报串行队列中触发额外探测开销。

### 6.3 局域网与 Tailscale 代理绕过

`lib/services/jellyfin/jellyfin_network_utils.dart` 中的 `isPrivateOrLoopbackHost`、`shouldBypassJellyfinProxy` 与 `createJellyfinHttpClient` 已将自动直连（`DIRECT`，绕过系统代理与应用 HTTP 代理）的判定范围扩展至全部常见内网与 Tailscale 地址：

- **IPv4 网段**：
  - `10.0.0.0/8`（RFC 1918 私网）
  - `172.16.0.0/12`（RFC 1918 私网，`172.16.0.0`–`172.31.255.255`）
  - `192.168.0.0/16`（RFC 1918 私网）
  - `100.64.0.0/10`（RFC 6598 CGNAT / Tailscale 网段，`100.64.0.0`–`100.127.255.255`）
  - `127.0.0.0/8`（回环段，含 `127.0.0.1`）
  - `169.254.0.0/16`（链路本地 Link-Local）
- **主机名与域名后缀**：
  - `localhost`、`*.localhost`、`*.local`、`*.lan`、`*.ts.net`（Tailscale MagicDNS 域名）
- **IPv6 地址**：
  - `::1`（回环）、`fc00::/7`（ULA 唯一本地地址，含 Tailscale IPv6 `fd7a:115c:a1e0::/48`）、`fe80::/10`（链路本地地址，支持 `%zone` 后缀剥离）以及 IPv4 映射 IPv6 地址（`::ffff:a.b.c.d`，复用上述 IPv4 网段判定）
- **全链路覆盖**：
  - 端点探测（`JellyfinEndpointProber`）
  - Jellyfin 业务 API（`JellyfinService` 的 Dio `IOHttpClientAdapter`）
  - 封面与缩略图缓存（`JellyfinImageFileService` / `JellyfinImageCacheManager`）
  - MPV 视频流播放（`resolvePlayback` 计算 `bypassProxy = isPrivateOrLoopbackHost(...)` 并透传至 `PlaybackInitParams.bypassProxy`）
  - 确保所有候选内网与 Tailscale 地址在任何阶段都不会误走系统代理或应用内 HTTP 代理。

### 6.4 存储键与向后兼容说明

- **存储隔离**：
  - 所有 Jellyfin 存储键统一位于 `GStorage` 既有 `setting` Hive Box 的 `SettingGroup.jellyfin` 分组下（见 [3.3 持久化存储键](#33-持久化存储键全部位于-gstorage-setting-boxsettinggroupjellyfin)）。
  - 本轮仅追加 2 个新键 `jellyfinServerUrls` 与 `jellyfinActiveServerUrl`（连同原有 8 个键共 10 个 `jellyfin*` 键），均注册至 `SettingsKeys.all`；未复用任何既有键名，无新增 Hive `TypeAdapter`，`lib/services/storage/storage.dart`、`lib/hive_registrar.g.dart` 及全部 `webDav*` 键保持零改动。
- **老用户平滑升级**：
  - 升级后首次读取配置时，若 `jellyfinServerUrls` 为空而旧键 `jellyfinServerUrl` 有值，`parseStoredJellyfinServerUrls` 与 `JellyfinConfig.candidateServerUrls` 自动将旧地址读入为单元素候选列表，原有账号、密码、AccessToken、UserId 与服务器信息无缝保留，无需重新登录。
- **双写兼容与会话保护**：
  - 每次调用 `saveConfig` 或 `testAndSaveConnection` 保存多地址时，有序候选列表通过 `encodeJellyfinServerUrls` 以 JSON 数组形式写入 `jellyfinServerUrls`，同时**同步将第 1 项主地址写入 `jellyfinServerUrl`**，并将已选中的生效地址写入 `jellyfinActiveServerUrl`。
  - 若仅增删或调整备用候选地址、与旧候选列表仍有交集且账号/密码未变更，不会重置已有登录会话。

### 6.5 本轮增量改动清单

#### 新增文件（3 个）

| # | 文件路径 | 职责 | 关键导出类 / 符号 |
|---|----------|------|-------------------|
| 1 | `lib/services/jellyfin/jellyfin_probe.dart` | 多候选地址并发探测引擎（2 秒单地址超时、缓存优先、并发择优、中文失败详情汇总） | `jellyfinProbeTimeout`、`JellyfinEndpointStatus`、`JellyfinEndpointProbeResult`、`JellyfinProbeReport`、`JellyfinSingleProbeCallback`、`JellyfinEndpointProber` |
| 2 | `lib/pages/jellyfin/jellyfin_server_url_list.dart` | 多候选服务器地址列表交互组件（支持 3 个及以上地址增删、保留主地址、上移/下移优先级、探测状态与「当前使用中」高亮） | `JellyfinServerUrlEntry`、`JellyfinServerUrlList` |
| 3 | `test/jellyfin_multi_url_test.dart` | 多地址解析/序列化、局域网与 Tailscale 代理绕过、缓存优先/并发探测/全失败文案及老配置兼容迁移单元测试 | 多地址与探测测试套件 |

#### 修改文件（7 个）

| # | 文件路径 | 本轮增量改动点 |
|---|----------|----------------|
| 1 | `lib/services/storage/settings_keys.dart` | 在 `SettingGroup.jellyfin` 下追加 `jellyfinServerUrls` 与 `jellyfinActiveServerUrl`，并注册至 `SettingsKeys.all` |
| 2 | `lib/modules/jellyfin/jellyfin_models.dart` | `JellyfinConfig` 扩展 `serverUrls`、`activeServerUrl`、`candidateServerUrls`、`primaryServerUrl`、`effectiveServerUrl`、`normalizedPrimaryUrl`；`JellyfinConnectionResult` 新增 `activeServerUrl` |
| 3 | `lib/services/jellyfin/jellyfin_network_utils.dart` | 扩展 `100.64.0.0/10`、`*.localhost`、`*.ts.net` 等直连代理绕过规则；新增 `shouldBypassJellyfinProxy`、`normalizeJellyfinServerUrls`、`parseStoredJellyfinServerUrls`、`encodeJellyfinServerUrls` |
| 4 | `lib/services/jellyfin/jellyfin_service.dart` | 集成 `JellyfinEndpointProber`，支持多地址持久化与旧单地址兼容；新增 `probeServerUrls`、`probeAndSelectServer`、`lastProbeResults`、`activeServerUrl`；升级 `testAndSaveConnection`、`fetchLibraryGroups` 及 `_withAutoReauth` 运行期故障切换 |
| 5 | `lib/pages/jellyfin/jellyfin_settings_page.dart` | 接入多候选地址列表组件，新增「探测地址」操作，展示逐地址探测状态与「当前使用中」标记，支持多地址测试连接并保存 |
| 6 | `lib/pages/jellyfin/jellyfin_library_page.dart` | 媒体库页信息横幅展示当前生效服务器主机名（方便区分局域网直连或 Tailscale），并在自动切换地址后同步刷新显示 |
| 7 | `docs/JELLYFIN_INTEGRATION.md` | 更新 3.3 持久化存储键表，并新增「第 6 章 多地址与自动探测」设计、兼容与增量回滚说明 |

### 6.6 多地址功能回滚方法

如需**仅回滚本轮「多地址与自动探测」增量改动**（恢复至单地址 Jellyfin 版本，同时完整保留本地播放与基础 Jellyfin 能力），请基于单地址 Jellyfin 版本的提交（记作 `<jellyfin-single-url-commit>`）在 PowerShell 中执行以下显式命令（**绝不使用 `git clean -fd`**）：

```powershell
# 1. 将本轮修改的 7 个文件还原至单地址 Jellyfin 提交 <jellyfin-single-url-commit>
git checkout <jellyfin-single-url-commit> -- `
  lib/services/storage/settings_keys.dart `
  lib/modules/jellyfin/jellyfin_models.dart `
  lib/services/jellyfin/jellyfin_network_utils.dart `
  lib/services/jellyfin/jellyfin_service.dart `
  lib/pages/jellyfin/jellyfin_settings_page.dart `
  lib/pages/jellyfin/jellyfin_library_page.dart `
  docs/JELLYFIN_INTEGRATION.md

# 2. 精确删除本轮新增的 3 个文件
$multiUrlFiles = @(
  'lib/services/jellyfin/jellyfin_probe.dart',
  'lib/pages/jellyfin/jellyfin_server_url_list.dart',
  'test/jellyfin_multi_url_test.dart'
)
$multiUrlFiles | ForEach-Object { if (Test-Path $_) { Remove-Item -LiteralPath $_ -Force } }

# 3. 校验工作区状态
git status --short
```

#### 回滚后运行时残留数据说明

- `setting.hive` 中新增的 `jellyfinServerUrls` 与 `jellyfinActiveServerUrl` 两个键在回滚后会被旧版无害忽略，**无需删除 `setting.hive`**。
- 由于多地址保存时始终将第 1 项主地址同步写入 `jellyfinServerUrl`，回滚至单地址旧版后仍可直接继续使用主服务器地址及既有账号/会话，无需重新填写基础配置。
