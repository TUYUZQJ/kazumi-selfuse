# B 站接入设计文档（批次 1–4 完整版）

本文档记录 B 站接入（导航重排、API 与扫码登录、首页/搜索/视频详情/DASH 播放/评论/直播间、设置联动与弱网三态打磨）的设计、关键决策、用户使用路径、安全边界与开源归属说明。

---

## 一、模块结构（服务层 `lib/services/bili/`）

| 文件 | 职责 |
|---|---|
| `lib/services/bili/bili_client.dart` | Dio 封装（复用 `NetworkConfig` + `DioFactory` 代理旁路与 `NetworkErrorMapper` 错误映射）、`Referer`/`UA`/`buvid3` 注入、WBI 签名与缓存、错误归一与敏感信息脱敏 |
| `lib/services/bili/bili_models.dart` | 凭据、用户信息、扫码状态、视频/番剧/用户/直播/评论/弹幕模型、清晰度权限策略、DASH 线路优选与 `media_kit` 描述封装 |
| `lib/services/bili/bili_auth.dart` | 网页端扫码登录（`qrcode/generate` + `qrcode/poll` 四态机）、Cookie 持久化到 `GStorage`、`nav` 用户信息拉取、启动态校验与过期自动退回游客态 |
| `lib/services/bili/bili_search.dart` | WBI 分类搜索（视频 / 番剧 / 用户 / 直播）与首页推荐流（游客态自动回退热门榜） |
| `lib/services/bili/bili_video.dart` | 视频详情、相关推荐、普通稿件 `playurl`（DASH 音视频分离 + DURL 回退）与番剧 `pgc/player/web/v2/playurl`；按 `SettingsKeys.biliMaxQuality` 与游客权限收窄实际请求 `qn` 与 `fourk` |
| `lib/services/bili/bili_live.dart` | 直播分区、直播间列表、直播间详情、`getRoomPlayInfo`（HLS fmp4/ts + HTTP-FLV） |
| `lib/services/bili/bili_live_danmaku.dart` | 直播间实时弹幕（WebSocket 二进制 zlib 分包 + HTTP `gethistory` 轮询降级与错误态记录） |
| `lib/services/bili/bili_comment.dart` | 主评论游标分页（`pagination_str` + `next`）与二级楼中楼回复分页 |
| `lib/services/bili/bili_danmaku.dart` | XML 弹幕拉取（`comment.bilibili.com/{cid}.xml` 优先，失败回退 `list.so`；支持 raw deflate / zlib / gzip / 明文）并转换为 Kazumi `DanmakuEntry` |

---

## 二、关键技术决策

### 1. WBI 签名编码细节
- 严格实现 `SocialSisterYi/bilibili-API-collect`（`docs/misc/sign/wbi.md`）的 64 位 `mixinKeyEncTab` 混淆与前 32 位截取。
- 过滤值中的 `!`、`'`、`(`、`)`、`*`，参数按键名 ASCII 升序排列。
- 空格必须按 JS `encodeURIComponent` 编码为 `%20`（绝不能用 `Uri.encodeQueryComponent` 产生 `+`）；请求时直接将规范化查询串拼接到 URL，防止 Dio 二次编码破坏签名。
- WBI 口令按自然日 + 6 小时 TTL 缓存，遇到 `-352`/`-403` 自动强制刷新一次口令并重试。

### 2. DASH 音视频分离播放方案与清晰度上限生效
- `BiliVideoService.fetchPlayUrl` / `fetchBangumiPlayUrl` 默认传 `fnval=4048`（DASH + HDR + 4K + 杜比 + 8K + AV1），但在发出请求前严格读取 `SettingsKeys.biliMaxQuality` 与账号权限上限收窄 `qn` 与 `fourk`（例如设置上限为 `720P(64)` 时，发往接口的 `qn` 严格为 `64` 且 `fourk=0`，绝不请求 `1080P(80)`）。
- `BiliPlaybackResolver.resolve()` 与 `BiliPlayUrlResult.selectDashMedia()` 再次按 `maxQualitySetting` 与账号权限裁剪目标档位，优先选择官方 UPOS 节点（降权 `mcdn`/`pcdn`/`szbdyd`）、编码优先级 `AVC(7) > HEVC(12) > AV1(13)` 及最高码率音频流。
- `BiliDashMpvCommandPlan` 通过 `change-list audio-files clr ''` + `change-list audio-files append <audioUrl>` 将外挂音轨作为单元素注入 libmpv（避免 `https://` 冒号被拆段），再以携带 `Referer`/`User-Agent`（严格剥离 `Cookie`）的 `Media` 打开视频轨，无 DASH 时回退 DURL 混合流。

### 3. 弹幕复用与开关控制
- 视频弹幕优先拉取 `https://comment.bilibili.com/{cid}.xml`（失败回退 `list.so`），直接转为 Kazumi `DanmakuEntry(source: '[BiliBili]')` 并复用现有 `PlayerDanmakuController` 与 `canvas_danmaku` 渲染层。
- 当 `SettingsKeys.biliUseDanmaku` 关闭时，`BiliPlayerView` 直接跳过弹幕网络请求且不挂载 `DanmakuScreen` 渲染层；重新开启后即时挂载并拉取。
- 直播间弹幕使用独立的轻量 `ListView.builder` 列表（不复用视频弹幕画布），支持 WebSocket 实时推送与 HTTP 轮询降级。

### 4. 登录凭据安全与游客可用边界
- 需要持久化的键：`SettingsKeys.biliSessdata`、`biliJct`、`biliDedeUserId`、`biliDedeUserIdCkMd5`、`biliBuvid3`、`biliRefreshToken`（均标记 `sensitive: true`，**不进 `SettingsKeys.all`**，且纳入 `BackupSchema.deviceLocalSettingKeys`，严格不进任何跨设备备份）。
- 所有日志、异常、`toString()` 与 `DioLoggerInterceptor` 查询参数脱敏均严禁泄露 Cookie/Token。
- 游客边界：未登录可搜索（自动通过 `/x/frontend/finger/spi` 补齐 `buvid3`）、看热门/推荐、拉弹幕与评论、播放普通视频 480P；请求高于 480P 时在 `BiliPlayUrlResult.degradeReason` 与 `BiliQualityOption.unavailableReason` 明确提示需要登录或大会员。

### 5. 导航自定义顺序保护与老配置迁移
- 新默认底部导航顺序为：`B 站` → `推荐` → `追番` → `媒体库` → `我的`；`时间表` 从底部导航移除，入口保留在「推荐」页及深链 `/timeline`。
- 老配置（无 `bili` 项且未曾自定义重排，包括 5 标签 `[popular, timeline, collect, library, my]`、早期 4 标签 `[popular, timeline, collect, my]` 与无 `timeline` 的 `[popular, collect, library, my]`）升级时自动将 `bili` 补齐到首位，并完整保留用户已有的各标签显隐状态。
- 用户若已在「界面 → 导航栏」修改过标签顺序或显隐状态，后续升级与重启严格尊重用户自定义顺序，不被默认顺序覆盖。

---

## 三、UI 结构（批次 3A / 3B / 4）

| 文件 | 职责 |
|---|---|
| `lib/pages/bili/bili_home_page.dart` | 推荐 / 热门 / 直播分区（受 `biliShowLiveEntry` 实时控制）、`SliverGrid.builder` 懒加载网格、下拉刷新、触底加载更多、未登录轻提示、弱网三态与重试 |
| `lib/pages/bili/bili_search_page.dart` | 视频 / 番剧 / 用户 / 直播四类搜索、复用 `ISearchHistoryRepository` 搜索历史、`ListView.builder` 懒加载分页与三态处理 |
| `lib/pages/bili/bili_login_page.dart` | 本地离线二维码绘制 + 四态机（等待扫码 / 已扫码待确认 / 登录成功 / 已过期可刷新）、账号信息展示、退出登录、骨架屏与风控/超时错误重试 |
| `lib/pages/bili/bili_video_page.dart` | 视频详情（顶部内嵌播放器 + 简介/选集/相关推荐懒加载 + 评论 Tab），详情/相关推荐/评论均具备骨架屏、空态与可重试错误态 |
| `lib/pages/bili/bili_player_page.dart` | 内嵌与独立全屏播放器、DASH 双轨播放、备用 CDN 节点自动切换、清晰度选择器、B 站弹幕开关与清晰度上限实时联动 |
| `lib/pages/bili/bili_live_page.dart` | 直播间播放（HLS/FLV 协议与画质切换）+ 轻量直播弹幕列表（连接中骨架 / 空态刷新 / 失败重试） |
| `lib/pages/bili/bili_settings_page.dart` | 设置 → B 站（`/settings/bili`）：账号卡片、扫码登录/退出、清晰度上限（按账号权限与提示）、使用 B 站弹幕开关、首页显示直播入口开关 |
| `lib/pages/bili/bili_widgets/` | `bili_qr_code.dart`、`bili_video_card.dart`、`bili_comment_list.dart`（主评论游标分页 + 二级回复折叠展开）、`bili_quality_sheet.dart`、`bili_formatters.dart`（超时 vs 403/风控错误映射） |

---

## 四、用户使用路径（登录 → 浏览 → 搜索 → 播放 → 评论）

1. **扫码登录（可选但推荐）**
   - 入口：B 站首页顶部「未登录 · 去登录」横幅，或「我的 → 设置 → B 站 → 扫码登录」。
   - 打开哔哩哔哩手机 App 扫描应用内本地生成的二维码 → 页面实时推进「等待扫码 → 已扫码待确认 → 登录成功」；二维码过期时点击遮罩或「刷新二维码」即可重新生成。
   - 登录后自动拉取头像、昵称、等级与大会员状态；普通账号解锁 1080P 与番剧，大会员解锁 4K/HDR/1080P+。退出登录后清空本机 Cookie 并平滑回到游客态（保留 `buvid3`）。
2. **首页浏览（推荐 / 热门 / 直播）**
   - 应用启动默认进入底部导航第 1 位「B 站」（如用户在「界面设置 → 导航栏」改过顺序或启动页，则按用户自定义顺序展示）。
   - 顶部可切换「推荐」「热门」「直播」（在「设置 → B 站」关闭「在首页显示直播入口」后，首页分区即刻隐藏「直播」且不拉取直播列表）。
   - 支持下拉刷新与触底分页加载更多；弱网超时与 403/风控会显示不同的诊断提示与一键重试/扫码登录入口；封面加载失败自动展示占位图。
3. **搜索（视频 / 番剧 / 用户 / 直播）**
   - 点击 B 站首页右上角搜索图标进入搜索页，输入关键词提交并自动记入搜索历史（隐私模式下不记录）。
   - 可在「视频」「番剧」「用户」「直播」四个分类间切换，支持懒加载分页；点击视频/番剧进入详情页，点击直播间直接进入直播间。
4. **视频与直播播放**
   - 视频详情页顶部直接以 DASH（音视频分离外挂音轨）起播，支持多 P / 番剧分集切换、全屏播放、倍速、清晰度切换与备用 CDN 线路切换。
   - 清晰度严格遵守「设置 → B 站 → 清晰度上限」（例如选 720P 时接口仅请求 `qn=64` 且播放器仅拉 720P 流）；未登录自动降级 480P 并展示降级提示条。
   - 弹幕受「设置 → B 站 → 使用 B 站弹幕」控制：开启时复用 Kazumi 现有弹幕渲染层；关闭时不拉取 B 站弹幕且不挂载弹幕层。
   - 直播间支持 HLS / FLV 协议切换、画质切换、静音及下方独立实时弹幕列表。
5. **评论区浏览**
   - 在视频详情页切换到「评论」Tab，支持「按热度 / 按时间」排序、游标分页点击或触底加载更多。
   - 二级回复默认折叠，点击「展开全部 N 条回复」才按需分页拉取，避免一次性全量加载；评论中的 `[表情]` 与 `@用户` 安全渲染。

---

## 五、参考链接与开源许可归属声明

本模块遵循 **GPL-3.0** 许可，接口协议、算法与工程实践参考了以下项目与文档（保留原作者与许可声明）：

1. **SocialSisterYi/bilibili-API-collect**（B 站 Web API、WBI 签名、二维码登录、playurl DASH、直播与直播弹幕协议、评论游标分页、弹幕 XML 规范、错误码 `-352`/`-403`/`-412` 说明）
   - `https://github.com/SocialSisterYi/bilibili-API-collect`
2. **guozhigq/pilipala**（Copyright (c) guozhigq，**GPL-3.0**）
   - `https://github.com/guozhigq/pilipala`
   - 参考：Dart 侧 WBI 参数编码与 `%20` 处理、playurl DASH 流挑选与 PCDN/MCDN 线路降权思路、扫码登录轮询与 Cookie 提取策略、视频详情/评论区/播放器交互结构。
3. **CKopoer/BiliSail**（Copyright (c) CKopoer，**GPL-3.0**）
   - `https://github.com/CKopoer/BiliSail`
   - 参考：跨平台 B 站客户端的分层服务结构、DASH 音视频分轨封装与扫码认证流程。
4. **nayuki/QR-Code-generator**（Copyright (c) Project Nayuki，**MIT License**，与 GPL-3.0 兼容）
   - `https://github.com/nayuki/QR-Code-generator`
   - 参考：`lib/pages/bili/bili_widgets/bili_qr_code.dart` 的纯 Dart ISO/IEC 18004 Model 2（Byte 模式、EC Level M）二维码编码与掩码评估算法，零新增依赖、本地离线渲染，杜绝向外部二维码图片服务泄露 `qrcode_key`。
