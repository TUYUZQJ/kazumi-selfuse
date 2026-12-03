# Kazumi 公开内容源接入文档（NeoSekai）

> 工程基线：`Kazumi 2.5.0+20500`（Flutter `3.50.1`）  
> 目标：在不新增任何第三方依赖、不改动既有番剧播放 / Jellyfin / Komga & Kavita / 本地漫画 / 备份 / 弹幕 / 自动更新逻辑的前提下，接入公开 REST 内容源 **NeoSekai**，支持 **漫画（manga）**、**小说（novel）**、**音声与附带视频（asmr）** 三类内容，以及全局搜索与设置管理。

---

## 1. 入口与用户路径

- **媒体库入口**：底部导航 `媒体库 → NeoSekai`（`MediaLibrarySegment.neosekai`，默认启用；窄屏自动启用横向滚动分段栏避免溢出）
- **全局搜索入口**：搜索页（`/search/`）顶部 `番剧 | NeoSekai` 源切换器（在 NeoSekai 启用时显示；禁用时自动隐藏并回退至纯番剧搜索）
- **设置入口**：`设置 → 资源 → NeoSekai 源`（`/settings/neosekai`）
  - 启用/关闭开关（`SettingsKeys.neosekaiEnabled`，默认开启）
  - 可自定义 Base URL（默认 `https://api.neosek.ai/api/v1`，支持合法性校验、一键连接测试与恢复默认）
  - 「打开 NeoSekai 书库」快捷入口（跳转 `/neosekai/`）
- **独立路由表（`neosekaiModule`，根路径 `/neosekai`）**：
  - `/neosekai/`：`NeoSekaiBrowsePage`（支持带初始标签/分类筛选直达）
  - `/neosekai/work`：`NeoSekaiWorkDetailPage`（作品详情 + 分组标签 + 章节/单元列表）
  - `/neosekai/manga-reader`：`NeoSekaiMangaReaderPage`（复用既有 `MangaReaderPage`）
  - `/neosekai/novel-reader`：`NeoSekaiNovelReaderPage`（纯文本护眼阅读器）
  - `/neosekai/asmr-player`：`NeoSekaiAsmrPlayerPage`（音频 + VTT 字幕 + 附带视频 + 后台锁屏控制）

**用户从打开 Kazumi 到看第一章漫画的步骤（共 4 步，零配置）**：
1. 点击底部导航「媒体库」；
2. 切换到「NeoSekai」分段；
3. 点击任意漫画卡片进入作品详情页；
4. 点击「开始阅读」（或章节条目）直接进入漫画阅读器查看第一章。

---

## 2. 三块内容各自的实现方式

### 2.1 漫画（`content_type = manga`，条目 `kind = image`）
- **浏览与筛选**（`lib/pages/neosekai/library_neosekai_view.dart`）：
  - 启动时并发拉取 `GET /works/facets`（15 分钟内存 TTL 缓存，不含任何签名 URL）与 `GET /works`。
  - 顶部提供内容类型切换（`全部 / 漫画 / 小说 / 音声`）与自适应底部筛选面板（按语言、年份、热门标签过滤，带作品计数展示）。
  - 封面墙沿用 `libraryPosterGridColumns`（3 / 4 / 5 列自适应）与 `NeoSekaiWorkCard`，列表卡片展示 `thumb` 封面、类型/语言/R18 徽章、标题与 `tag_highlights` 标签高亮。
- **作品详情**（`lib/pages/neosekai/neosekai_work_detail_page.dart`）：
  - 并行请求 `GET /works/{id}` 与 `GET /works/{id}/units`，展示中/大图封面、标题、原名、别名、作者/社团/声优、外部编号（如 `RJ` 码可点击复制）、统计数据（浏览/收藏/点赞/播放/评分/页数/字数/时长/体积）、可折叠简介、按 namespace 分组的标签（点击标签可直接按该标签筛选浏览）以及章节/单元列表。
- **零改动复用既有漫画阅读器**：
  - 未修改 `lib/modules/manga/`、`lib/pages/manga/`、`lib/services/manga/`、`lib/repositories/manga_repository.dart` 任何文件。
  - 通过 `NeoSekaiMangaImageCacheScope extends MangaImageCacheScope` 与 `NeoSekaiMangaReaderRepository implements IMangaRepository` 接入 Kazumi 原生 `MangaReaderPage`，完整继承竖滚 / 单页 / 双页、缩放、±N 页预加载、快捷键与沉浸式顶底栏。
  - 阅读进度按 `workId` 持久化至 `SettingsKeys.neosekaiMangaProgressMap`（最多保留最近 200 条）。

### 2.2 小说（`content_type = novel`，条目 `kind = text`）
- **纯文本阅读器**（`lib/pages/neosekai/neosekai_novel_reader_page.dart`）：
  - 拉取 `GET /units/{id}`（用于获取 `prev` / `next` 章节衔接）与分页 `GET /units/{id}/items?start=0&limit=30`。
  - `NeoSekaiTextMedia` 兼容两种载荷形式：内联文本字段（`String`、`content` / `body` / `text` / `markdown` / `paragraphs` / 去标签 `html`）以及远端签名文本文件（`file.url` + `fallbacks[]` + `expires_at`），若单元夹带插画（`kind = image`）亦支持内嵌渲染。
  - 舒适阅读与护眼设置（持久化至 `SettingsKeys.neosekaiNovelReaderPrefs`）：
    - 字号调节：`14.0 – 28.0sp`（默认 `18.0`）
    - 行距调节：`1.3 – 2.2`（默认 `1.75`）
    - 左右页边距：`12.0 – 36.0dp`（默认 `20.0`，宽屏居中限宽 `760dp`）
    - 4 套护眼主题：`跟随系统`、`护眼米黄 (#F6F1E7)`、`护眼浅绿 (#E3EDCD)`、`夜间深色 (#16181D)`
  - 支持章节抽屉跳转、顶底 HUD 点击切换、章末「上一章 / 下一章」跳转，以及 500ms 防抖滚动位置记忆 + 切章/退出立即写入 `SettingsKeys.neosekaiNovelProgressMap`。

### 2.3 音声与附带视频（`content_type = asmr`，条目 `kind = audio` / `video != null`）
- **统一复用既有播放与字幕底座**（`lib/pages/neosekai/neosekai_asmr_player_page.dart`）：
  - 页面直接持有路由级 `PlayerController`（`media_kit` / libmpv），不改动 `lib/pages/player/` 与 `lib/pages/video/` 任何代码。
  - **音频流优先级**：`audio.hls` 非空时优先走 HLS（`VideoSourceFormat.hls`）并按 `hls.fallbacks[]` 回退，随后回退至 `audio.m4a` 及 `m4a.fallbacks[]`；`audio.hls` 为空时直接走 `audio.m4a.url` + `fallbacks[]`（`VideoSourceFormat.auto`）。
  - **视频播放**：当条目 `video != null`（且含有效候选流）时，按 `video.hls → video.mp4 → video.file`（含各自 `fallbacks[]`）播放，并通过 Kazumi 既有 `PlayerItemSurface` 渲染画面与 libass / Flutter 字幕，支持全屏切换与倍速控制。
  - **VTT 字幕接入既有字幕系统**：
    - 播放初始化时将 `audio.subtitles[]` / `video.subtitles[]`（按 `default == true` 优先、中文优先排序）通过 `PlaybackInitParams.initialExternalSubtitles`、`initialExternalSubtitleTitles`、`externalSubtitleMeta` 注册到 Kazumi 既有 `PlayerTrackController`；当默认字幕存在非零 `offset_ms` 时自动写入 `setSubtitleDelay(offsetMs / 1000.0)`。
    - 字幕设置入口直接复用 Kazumi 原生 `showPlayerTrackSubtitleSheet`（音轨切换、字幕轨切换、`-10s ~ +10s` 延迟微调、字号/颜色/样式设置与本地外挂字幕加载）。
    - 音频模式下同时通过纯 Dart `NeoSekaiVttParser`（`lib/modules/neosekai/neosekai_vtt_parser.dart`，支持 WebVTT / SRT / LRC）下载并解析当前选中字幕轨（带 `vtt.fallbacks[]` 与过期重拉），监听 `PlayerTrackController` 状态同步渲染可滚动双语歌词/台本视图，支持点击任意台词跳转对应时间点。
  - **封面与可选波形**：
    - 显示 `audio.cover`（缺失时回退至 `work.cover`），点击支持全屏 `ImageViewer` 查看。
    - 若存在 `audio.peaks`，异步静默拉取 `peaks.json` 并渲染轻量 `CustomPainter` 波形进度条；无 `peaks` 或加载失败时平滑回退为标准进度滑块。
  - **混合单元兼容**：若 ASMR 单元内包含特典插画（`kind = image`）或台本（`kind = text`），提供「特典插画」与「台本」入口；点击纯图片单元（如 `イラスト`）时直接展示插画画廊并支持全屏浏览。
  - **后台播放与锁屏控制**：
    - 复用全局单例 `AudioController`（`audio_service` + `audio_session` + Android `mediaPlayback` 前台服务 + Windows SMTC + Linux MPRIS），在每次 `PlayerController.init` 完成后重新绑定 `onPlay / onPause / onSkipToNext / onSkipToPrevious / onSeek` 与封面 `artworkUrl`，并通过周期与事件驱动调用 `updateSession(...)`。
    - 音频播放进入后台（`AppLifecycleState.paused`）时**不自动暂停**，仅立即落盘当前播放进度至 `SettingsKeys.neosekaiAsmrProgressMap`，退出页面时经 `beginShutdown()` / `dispose()` 释放播放器与媒体通知会话。

---

## 3. 图片档位选择策略

实现位于 `NeoSekaiImageMedia.selectFile`（`lib/modules/neosekai/neosekai_models.dart`），严格区分场景避免默认拉取 4000×6000 超大原图：

| 使用场景 | 首选档位 | 回退顺序 | 典型分辨率 |
|---|---|---|---|
| 作品网格 / 搜索卡片封面 | `thumb` | `thumb → medium → large → original` | `213×320` / `320×240` |
| 作品详情页主封面 | `medium` | `medium → large → thumb → original` | `640×960` / `560×420` |
| 漫画阅读器正文页 / 小说插画 / ASMR 封面 | `large` | `large → medium → original → thumb` | `1280×1920` / `1920×1358` |
| 全屏原图预览（仅显式请求） | `original` | `original → large → medium → thumb` | 最高 `4000×6000`+ |

- 漫画阅读器默认固定请求 `NeoSekaiImageStyle.large`，并经 `ResizeImage.resizeIfNeeded(cacheWidth, null, ...)` 按控件逻辑像素 × DPR 降采样解码，显著降低内存峰值与流量消耗。
- 媒体域名（如 `*.hentai.wiki`）与 API 域名分离，图片/音频/字幕请求**不附带** `User-Agent: NeoSekai/1.8.1` 与 `Accept: application/json` API 头。

---

## 4. 签名 URL 过期处理与镜像回退策略

1. **禁止持久化缓存签名 URL**：
   - 所有 `/works/{id}/units`、`/units/{id}/items` 返回的带 `expires_at` 签名链接仅存于当前阅读/播放会话内存，绝不写入 Hive 或磁盘索引。
   - 封面组件 `NeoSekaiCoverImage` 检查 `file.expiresAt`：仅当 `expiresAt == null` 时走 `CachedNetworkImage` 磁盘缓存；若存在 `expires_at`，直接走内存 `Image.network` 避免落盘过期 URL。
   - 漫画阅读器在切换章节（`resetForChapterChange`）或退出（`releaseAll`）时清空所有 `NeoSekaiUnitItemPaginator` 与 32 MiB 内存字节缓存，确保每次进入章节均重新向 API 拉取最新签名链接。
2. **镜像 `fallbacks[]` 顺序回退**：
   - `NeoSekaiMediaFile.candidateUrls` 返回去重后的 `[url, ...fallbacks]` 列表。
   - `NeoSekaiClient.fetchMediaBytesWithFallback` / `fetchMediaTextWithFallback`、封面组件 `NeoSekaiCoverImage` 以及 ASMR 播放器均按顺序尝试主 URL 与每个 fallback 镜像。
3. **主动 + 被动双保险过期刷新（防死循环）**：
   - **主动检测**：`NeoSekaiMediaFile.isExpired(leeway: Duration(seconds: 60))` 在距 `expires_at` 不足 60 秒或已过时，请求前即刻触发 `onRefreshExpired()` 重新拉取对应分块的 `/units/{id}/items`。
   - **被动刷新**：若全部镜像候选 URL 均失败且出现 `HTTP 401/403/410`、`HTTP 404` 或签名已过期，自动触发**最多 1 次** `onRefreshExpired()` 重新获取签名并重试新镜像列表；若仍失败则停止重试，向用户展示明确的中文失败提示（区分「链接已过期」、「内容已删除 404」、「网络超时/连接失败」）。

---

## 5. 分页策略

- **作品列表 & 搜索（游标分页）**：
  - `GET /works?limit=20&cursor=<next_cursor>` 与 `GET /search?q=...&limit=20&cursor=<next_cursor>`，当 `next_cursor` 为空时停止加载；滚动距底部 `≤ 420dp` 自动加载下一页，翻页失败保留已加载条目并在底部展示可点击重试条。
- **漫画大章节（按块惰性分页，适配 1713+ 页）**：
  - 由 `NeoSekaiUnitItemPaginator`（`lib/services/neosekai/neosekai_manga_paginator.dart`）驱动，默认块大小 `chunkSize = 40`。
  - 进入章节时仅拉取起始页所在的**单个分块**（`loadInitialChunk(startPage: resumePage)`），依据 API 返回的 `total`（如 `1713`）构造轻量的延迟 `MangaPageSource` 占位序列，**绝不一次性拉全章**。
  - 同分块并发页面请求通过 `_inFlightChunks` 合并为**单次** API 调用；阅读距当前分块末尾剩余 `8` 页时后台静默预取下一分块。
  - 内存占用有界：页面解码字节缓存上限 `16 页 / 32 MiB` LRU，且 `MangaImageCacheScope` 持续驱逐视野窗口外（`keepRadius = max(preloadCount * 2 + 4, 12)`）的图片缓存。
- **小说与音声单元（分块按需分页）**：
  - 小说按 `limit = 30` 分块拉取文本条目，滚动接近底部或点击「加载更多章节段落」续拉后续分块。
  - ASMR 单元按 `limit = 50` 拉取曲目（单次初始化上限 200 条，超出时提供「加载更多曲目」手动续拉）。

---

## 6. 限流、重试与网络参数

| 参数 | 配置值 | 实现位置 |
|---|---|---|
| 默认 Base URL | `https://api.neosek.ai/api/v1`（设置页可修改） | `neosekai_models.dart` / `settings_keys.dart` |
| API 请求头 | `User-Agent: NeoSekai/1.8.1` + `Accept: application/json`（无鉴权/无 Token） | `neosekai_client.dart` |
| 速率限制 | 串行滑动窗口 **≤ 5 req/s**（`maxRequestsPerWindow = 5`, `window = 1s`） | `neosekai_rate_limiter.dart` |
| 最大重试次数 | **2 次**（总计最多 3 次尝试） | `neosekai_client.dart` |
| 退避策略 | 指数退避：`400ms` → `800ms`（`initialRetryDelay * 2^attempt`） | `neosekai_client.dart` |
| 可重试错误 | 连接超时、发送/接收超时、网络 Socket 异常、`HTTP 429`、`HTTP 5xx` | `neosekai_client.dart` |
| 立即失败不重试 | `HTTP 400`、`HTTP 403`（Cloudflare 拦截提示）、`HTTP 404`（内容已删除）、JSON 格式错误、业务 `code != 0`、主动取消 | `neosekai_client.dart` |
| 超时配置 | API 连接 12s / 接收 20s；图片媒体 30s；文本/字幕 20s | `neosekai_client.dart` |
| 代理规则 | 遵循 Kazumi 应用代理与 Windows 系统代理；自动对 `localhost` / `127.0.0.0/8` / 私有局域网 IP 走 `DIRECT` | `neosekai_client.dart` |
| 备份兼容 | 新增独立分组 `SettingGroup.neosekai`（6 个键注册于 `SettingsKeys.all`，无敏感凭据），自动纳入既有配置导出与恢复 | `settings_keys.dart` |

---

## 7. 已知限制

1. **机房 IP Cloudflare 403 限制**：NeoSekai API 对机房 / 数据中心 IP 会返回全局 `HTTP 403`，手机流量或普通家宽 IP 正常；客户端遇到 `403` 时会明确提示切换网络或检查代理，不进行无效重试。
2. **仅对接公开只读接口**：本轮无需登录、不含账号态接口（如服务端书签同步 `/bookmarks`、付费解锁、评论发表等）；阅读与播放进度保存在本地 Hive 设置项中，可随 Kazumi 配置备份迁移。
3. **无离线整本下载**：漫画、小说与音声均为在线流式加载，短生命周期签名 URL 与内存 LRU 缓存退出阅读器/播放器即清理，暂不提供整本离线缓存下载。
4. **ASMR 后台播放器为页面级实例**：离开 `NeoSekaiAsmrPlayerPage` 返回上一页时会自动停止播放并释放 `PlayerController` 与锁屏通知会话；留在播放页切后台或锁屏期间可持续后台播放并响应锁屏/通知栏控制。
5. **未改动既有模块**：番剧搜索/播放、Jellyfin、Komga/Kavita 漫画服务器、本地漫画、备份、弹幕与自动更新逻辑均保持原样未修改。
