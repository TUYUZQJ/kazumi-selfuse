# CHANGELOG

Kazumi 自用 fork 的版本记录。上游基线见 `docs/HANDOVER.md` §6.1。
详细设计背景见 `docs/` 下各主题文档；本文件只记「哪个版本改了什么」，供快速回看与回滚。

---

## [2.9.15] - 2026-12-11

### 新增
- **B 站图片保存**：动态九宫格与评论区配图支持长按 / 点击角标保存到相册，成功与失败都有提示。
- **B 站用户主页**：视频卡片、视频详情、动态、评论、搜索结果里的 UP 主头像与昵称均可点击，进入个人空间查看头像、昵称、签名、粉丝/关注数与投稿视频列表（懒加载）。
- **B 站用户动态**：用户主页内可查看该用户的动态列表（`feed/space` + `host_mid`），支持分页与登录态恢复刷新。

### 优化
- **B 站播放启动提速**：点卡片/进详情即并行预取 playurl 并预热播放器（新增短期 LRU 缓存，含 TTL、容量上限与 CDN `deadline` 过期检测；过期缓存 403/404 自动重拉），不再「点了才请求」。
- **B 站音轨与响度修正**：音轨选择优先 192k 标准立体声 AAC（`30280 > 30232 > 30216`），默认跳过杜比（`30250/30255`）与 Hi-Res FLAC（`30251`），并启用立体声下混、与全局音量增强设置同步，解决背景声偏小/声道错位。

---

## [2.9.14] - 2026-12-10

### 修复
- **Jellyfin「继续观看」按剧集聚合**：此前每集各占一条（同一部番剧会出现 S01E09/S01E11 等多张卡），现在同一部剧只显示一张卡片——使用剧集海报与剧名，副标题显示「最近观看的分集 + 断点时间」，点击直接从该集断点续播；多部剧与电影按最近观看时间倒序，「N 项」改为聚合后的数量。电影（无 SeriesId）仍各自独立，不会被误合并。

---

## [2.9.13] - 2026-12-10

### 新增
- **媒体库「打开 Tailscale」入口**：Jellyfin 分段的顶栏新增盾牌按钮，Android 先用 `intent://#Intent;package=com.tailscale.ipn;end` 拉起 Tailscale App，失败回落 `login.tailscale.com/admin/machines`，再失败用 SnackBar 提示；当已配置的服务器地址里含 `*.ts.net` 时 tooltip 追加「当前服务器需要 Tailscale」，纯局域网配置点击时提示「可能不需要」。
- **B 站评论支持图片**：主评论与二级回复解析 `content.pictures`，新增 `bili_image_grid` 多图缩略图并接入项目图片预览；表情加载失败回退为 `[文字]`。

### 修复
- **B 站首页顶部遮挡**：`extendBodyBehindAppBar` 与手算 `CapsuleAppBar.extentOf()+4` 不匹配，账号卡被胶囊顶栏压住；改为由 `Scaffold` 按顶栏实际高度排布，并覆盖 0dp/44dp 顶部 inset 与 1.3× 字号。
- **B 站播放器未交接**：每次 `pushNamed('/bili/video')` 都新建播放后端且旧页留在栈里继续播放；现在交接前先停止并释放旧后端，快速连点多个视频只保留最后一个在播。
- **B 站评论翻页提前结束**：`cursorStuck` 分支在「游标相同但返回了新评论」时误判为结束；改为按 `is_end` 停止，重复页仍继续推进游标。
- **B 站搜索需点两次**：搜索页缺 `autofocus`，且等待历史写入后才发请求；现在进页即聚焦弹键盘、路由带关键词即自动搜索、回车直接提交、空关键词停在历史页。
- **B 站搜索历史与番剧搜索混用**：新增 `bili_search_history_repository`，两侧历史读写与清空完全隔离。

---

## [未发布]

### 新增
- **B 站完整接入与导航重排（批次 1–4）**：
  - **导航重排与自定义顺序保护**：默认底部导航调整为 `B 站 → 推荐 → 追番 → 媒体库 → 我的`，`时间表` 从底部导航移除但保留在「推荐」页入口与 `/timeline` 深链；老配置（无 `bili` 项且未重排）平滑迁移并将 `B 站` 补至首位、完整保留已有显隐设置；已自定义顺序/隐藏项的用户配置严格受保护不被覆盖。
  - **B 站服务层与扫码登录（`lib/services/bili/`）**：新增 Dio/WBI 签名客户端、网页端扫码登录四态机与 `GStorage` 本机敏感凭据持久化（不进跨设备备份、不写日志）、分类搜索/推荐、视频详情与 DASH 音视频分离 `playurl`、直播流与实时弹幕（WSS + HTTP 轮询降级）、主评论游标与二级回复分页、XML 弹幕转 Kazumi `DanmakuEntry`。
  - **B 站完整 UI（`lib/pages/bili/`）**：新增首页（推荐/热门/直播分区）、四类搜索与历史复用、离线二维码扫码登录页、视频详情页（分 P/番剧选集/懒加载相关推荐/折叠二级评论区）、DASH 双轨播放器（复用 `PlayerDanmakuController` 弹幕渲染层、备用 CDN 节点切换、权限清晰度选择器）、直播间与设置页（`设置 → B 站`）。
  - **设置联动与弱网三态打磨**：`清晰度上限` 在 API 请求与 DASH 流选择双层严格生效（如设 720P 绝不请求 1080P）、`使用 B 站弹幕` 关闭后不拉取弹幕且不挂载弹幕渲染层、`首页显示直播入口` 实时隐藏直播分区；全部 B 站页面齐备骨架加载/空态/可重试错误态，区分网络超时与 403/风控提示，封面加载失败提供兜底占位。
  - **开源归属（GPL-3.0 / MIT）**：协议规范、WBI 编码、DASH 线路优选与客户端交互参考 `SocialSisterYi/bilibili-API-collect`、GPL-3.0 项目 `guozhigq/pilipala`（Copyright (c) guozhigq）与 `CKopoer/BiliSail`（Copyright (c) CKopoer）；本地纯 Dart 二维码编码参考 MIT 许可项目 `nayuki/QR-Code-generator`（Copyright (c) Project Nayuki），详见 `docs/BILI_INTEGRATION.md`。

### 修复
- **测试稳定性：`player_ui_consolidation_test.dart`** —— 将「音量增强收纳到音量控件并持久化」与手势持久化用例中的固定毫秒 `Future.delayed` 改为真实异步状态轮询与 `Zone.root` 刷盘同步，根治并发全量测试下的偶发时序失败（未跳过或放宽任何断言）。
- **播放器：双击暂停/播放失效** —— `resolveDoubleTapAction` 在 `doubleTapSeek` 开启（触屏）时把画面**中间区域**也
  判成 seek 动作，导致「双击中间 = 播放/暂停」分支永远走不到。
  现在中间区域固定回到播放/暂停，左右侧区仍按设置快进/快退。
  （`lib/pages/player/player_gesture_policy.dart`、`player_gesture_detector.dart`、`player_item.dart`）

### 性能
- **媒体库首屏**（用户反馈「打开 Jellyfin 界面要等好一会」）
  - 分段懒加载：`IndexedStack` 只构建访问过的分段，其余 `SizedBox.shrink()`
    （原来首次打开会同时 init Jellyfin 探测、漫画扫描、NeoSekai 拉取等 5 个重页面）
  - 拆分重建范围：主体 `_bodyListenable` 与 AppBar `_headerListenable` 分离，
    避免后台 `notifyListeners()` 级联重算分段栏 `TextPainter`
  - Jellyfin 分组**紧凑持久化**（`SettingsKeys.jellyfinLibraryCache`）：冷启动直接从 Hive 恢复海报墙，
    命中则首帧直出内容 + 后台静默刷新；未命中则首帧出骨架屏（不白屏）
  - 30 秒会话内热切保鲜窗口：切走再切回不重复拉取
  - `probeAndSelectServer` 加 60 秒 TTL + 并发去重；单地址+已有会话时跳过 `/System/Info/Public` 串行探测
  - 首屏探测超时 6s → 3s；修复「LAN 快速 connectionRefused 会跳过 15s 慢重试」的兜底缺陷
  - 新增 `test/media_library_perf_test.dart`

---

## [2.9.4+20904] — 2026-12-04

### 性能（P0 批次）
- JSON 解码池（`lib/request/core/json_decode_pool.dart`）：大响应体解析移出主 isolate 争用点
- 性能工具与调研：`lib/services/perf/*`、`docs/PERF_RESEARCH.md`

### 修复
- H5 媒体库 Jellyfin 视图补丁（`docs/H5_LIBRARY_JELLYFIN_VIEW_PATCH.md`）
- UI 审计问题批量修复（`docs/UI_AUDIT.md`）

---

## [2.9.0 – 2.9.3] — 2026-12-04

版本号快速递增，主要是性能 P0 的分步合入与回归修复。每次发布都跑完整门禁 + 生成 `update.json`。
逐条细节见 `docs/HANDOVER.md` §五「完整发布记录」。

---

## [2.8.0+20800] — 2026-12-04

### 新增
- **音量增强四档**（设置项）

### 性能
- 播放卡顿治理：`cache-secs` 36000 → 90s，`demuxer-max-bytes` 1500MB → 256MB

---

## [2.7.2+20702] — 2026-12-04

### 修复
- 「弹幕服务地址」页 `Route not found`（子路由注册问题）

---

## [2.7.1+20701] — 2026-12-04

### 改进
- Jellyfin **局域网优先**：不再优先使用慢速 Tailscale 缓存地址；
  LAN / 回环 / CGNAT（100.64/10）/ `.ts.net` 强制 `DIRECT` 旁路代理

---

## [2.7.0+20700] — 2026-12-04

### 新增
- 弹幕服务地址可配置（多地址候选 + 逐个测速 + 官方兜底）

### 修复
- NeoSekai 返回后底栏失灵
- Jellyfin 超时放宽（慢链路）

---

## [2.6.1+20601] — 2026-12-03

### 新增
- **双击快进/快退**（左右侧区分区，步长 5/10/15/30s 可调）
- **双指点击截图**
- **设置页全局搜索**（`docs/SETTINGS_SEARCH.md`）

---

## [2.6.0+20600] — 2026-12-03

### 新增
- **NeoSekai 内容源**：漫画 / 小说 / 音声，接入全局搜索（`docs/NEOSEKAI_SOURCE.md`）

---

## [2.5.0+20500] — 2026-12-03

### 新增
- **Komga / Kavita 漫画服务器**：多地址探测、自签证书开关、书架/系列/阅读进度同步
  （`docs/MANGA_SERVERS.md`）

---

## [2.4.9+20409] — 2026-12-03

### 新增
- **本地漫画阅读器**：文件夹 / CBZ 扫描、三种阅读模式、±3 页预加载（`docs/MANGA_READER.md`）

---

## [2.4.8+20408] — 2026-12-03

### 新增
- **自建自动更新**：自托管 `update.json` 清单 + APK 断点续传 + SHA256 校验 + 系统安装器
  （`docs/AUTO_UPDATE.md`）

---

## v2 – v10（2026-12-02 ~ 12-03，内部迭代，未正式版本号）

| 序 | 内容 |
|---|---|
| v2 | 布局调优、性能清理 |
| v3 | 搜索镜像修复（第一次方向错了，v7 重做） |
| v4 | 底部导航加「媒体库」Tab + 拖拽排序 |
| v5 | 播放体验：字幕贴底记忆、音轨记忆、解码切换 |
| v6 | 音轨「原声优先」自动选择 |
| v7 | 搜索对齐上游 PR #2775（免签名镜像降级） |
| v8 | 5 个可选界面特性（新首页 / 胶囊标题栏 / 精简 HUD / 波浪进度条 / 沉浸栏） |
| v9 | 独立审查后修复 3 个阻断缺陷（HUD 热切崩溃、进度条空转、导航死锁） |
| v10 | 起播预缓冲 + 备份恢复 + 弹幕源记忆 |

---

## 回滚

发布产物全部在 `<RELEASE_DIR>`，格式 `Kazumi-<versionName>+<buildNumber>-arm64.apk`，
SHA256 记录沿用 `docs/HANDOVER.md` §五。回滚 = 装回旧 APK + 把 `update.json` 指回旧版本。
