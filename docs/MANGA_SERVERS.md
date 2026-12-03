# Kazumi 自建漫画服务器接入文档（Komga / Kavita）

> 工程基线：`Kazumi 2.4.9+20409`（Flutter `3.50.1`）  
> 目标：在不新增任何第三方依赖、不修改 Jellyfin / 视频播放 / 字幕 / 音轨 / 本地漫画 / 弹幕 / 自动更新逻辑的前提下，接入 **Komga** 与 **Kavita** 两套开源自托管漫画服务器，复用既有本地漫画阅读器完成跨平台（Android / Windows）阅读与进度同步。

---

## 1. 入口与用户路径

- **配置入口**：`设置 → 资源 → 漫画服务器`（`/settings/manga-servers`）
  - 支持添加、编辑、删除多台 Komga / Kavita 服务器，每台服务器卡片支持一键「打开书库」。
- **浏览入口**：
  - 底部导航 `媒体库 → 远程漫画`（`MediaLibraryPage` 第 4 分段 `MediaLibrarySegment.mangaServer`）
  - 独立书库路由 `/manga-servers/`（支持多服务器顶部切换、按书库筛选、搜索、按最近更新/名称排序、封面网格分页加载）
- **添加 Komga 到开始看书的步骤（共 5 步）**：
  1. 进入 `设置 → 漫画服务器` 点击「添加漫画服务器」；
  2. 选择 `Komga`，填写服务器地址与账号密码（或 API Key），点击「连接测试并保存」；
  3. 点击「立即打开书库」进入封面网格；
  4. 点击任意漫画系列；
  5. 点击书籍条目（或「开始阅读 / 继续阅读」）进入既有漫画阅读器。

---

## 2. 认证流程与 REST 端点表

### 2.1 Komga

#### 认证流程（支持两种方式）
1. **HTTP Basic Auth（账号密码）**
   - 请求头：`Authorization: Basic base64("<username>:<password>")`
2. **API Key**
   - 请求头：`X-API-Key: <apiKey>`
- **连接校验**：优先请求 `GET /api/v2/users/me`（旧版本返回 `404` 时回退），随后请求 `GET /api/v1/libraries` 获取书库数量。若返回 `401` / `403` 则明确提示认证失败或权限不足，不保存失效会话。
- **图片请求**：封面缩略图与单页图片请求均携带相同的 `Authorization` 或 `X-API-Key` 请求头。

#### Komga 端点表

| 能力 | HTTP 方法与路径 | 关键参数 / 请求体 | 说明 |
|---|---|---|---|
| 多地址探测 | `GET /api/v1/libraries` | — | `200` / `401` / `403` 均确认服务与 TLS 可达 |
| 身份验证 | `GET /api/v2/users/me` | Auth Header | 提取用户邮箱作为身份标签（404 回退至 `/api/v1/libraries`） |
| 列出书库 | `GET /api/v1/libraries` | Auth Header | 解析 `id` / `name` / `unavailable` |
| 列出 / 搜索 / 排序系列 | `GET /api/v1/series`（404/405 自动回退 `POST /api/v1/series/list`） | `library_id`、`search`、`page`、`size`、`sort=lastModified,desc` 或 `metadata.titleSort,asc` | 默认按最近更新倒序；支持分页加载 |
| 列出系列下书籍 | `GET /api/v1/series/{seriesId}/books` | `unpaged=true`、`sort=metadata.numberSort,asc` | 解析 `media.pagesCount`、`media.mediaProfile` 与 `readProgress` |
| 获取单书最新详情 | `GET /api/v1/books/{bookId}` | Auth Header | 进入阅读器前拉取最新 `readProgress` |
| 获取书籍页面列表 | `GET /api/v1/books/{bookId}/pages` | Auth Header | 解析 `number`（1-based）、`fileName`、`mediaType`、`width`、`height` |
| 获取单页图片 | `GET /api/v1/books/{bookId}/pages/{pageNumber}` | 可选 `?convert=png` | `pageNumber` 为 1-based；对 TIFF / JXL / HEIC / BMP / PDF 自动附加 `?convert=png` |
| 系列 / 书籍封面 | `GET /api/v1/series/{id}/thumbnail`<br>`GET /api/v1/books/{id}/thumbnail` | Auth Header | 用于书库网格与章节列表封面 |
| 同步阅读进度 | `PATCH /api/v1/books/{bookId}/read-progress` | `{"page": <1-based>, "completed": <bool>}` | `200` / `204` 视为成功 |

---

### 2.2 Kavita

#### 认证流程（API Key → JWT → Bearer）
1. 用户在 Kavita 面板（`User Settings → 3rd Party Clients / Manage Auth Keys`）生成 API Key。
2. 客户端调用 `POST /api/Plugin/authenticate?apiKey=<apiKey>&pluginName=Kazumi`（同时附带请求头 `x-api-key: <apiKey>` 兼容 Kavita 0.7 / 0.8 / 0.9+）。
3. 服务端返回 JSON `{"token": "<jwt>", "username": "...", "kavitaVersion": "..."}`，客户端将 JWT 存入加密凭据区并解析 Payload 中的 `exp` 过期时间戳。
4. 后续所有 REST 请求携带 `Authorization: Bearer <jwt>`。
5. **自动续签**：若本地检测到 JWT 距过期不足 60 秒，或任意 API / 图片请求收到 `HTTP 401`，客户端自动重新调用 `POST /api/Plugin/authenticate` 刷新 JWT 并重试原请求 1 次；若仍失败则提示「API Key 无效或已失效」。

#### Kavita 端点表

| 能力 | HTTP 方法与路径 | 关键参数 / 请求体 | 说明 |
|---|---|---|---|
| 多地址探测 | `GET /api/Library/libraries` | — | `200` / `401` / `403` 确认服务与 TLS 可达 |
| API Key 换取 JWT | `POST /api/Plugin/authenticate` | `?apiKey=<key>&pluginName=Kazumi` + `x-api-key` | 返回 Bearer JWT 与用户名 / 版本 |
| 列出书库 | `GET /api/Library/libraries`（404 回退 `/api/Library`） | `Authorization: Bearer <jwt>` | 解析 `id` / `name` |
| 列出 / 搜索 / 排序系列 | `POST /api/Series/all-v2`（404/405 回退 `POST /api/Series/all`） | `?pageNumber={1-based}&pageSize=40`<br>`FilterV2Dto`: `field=19`（Libraries, `comparison=0`）、`field=1`（SeriesName, `comparison=7`）、`sortField=4`（LastChapterAdded）或 `1`（SortName） | 读取 `Pagination` 响应头判断分页 |
| 列出系列卷与章节 | `GET /api/Series/volumes?seriesId={id}` | `Authorization: Bearer <jwt>` | 展开 Volumes → Chapters；识别常规卷、连载章节（`-100000`）与番外篇（`100000`） |
| 单章页数回退查询 | `GET /api/Series/chapter?chapterId={id}` | `Authorization: Bearer <jwt>` | 章节 `pages == 0` 时补查页数 |
| 获取单页图片 | `GET /api/Reader/image` | `?chapterId={id}&page={0-based}&apiKey={key}&extractPdf=true` + `Authorization: Bearer <jwt>` | 同时携带 Bearer 头与 `apiKey` 参数以兼容 Kavita <0.9 与 ≥0.9（日志与错误文案严格脱敏） |
| 系列 / 章节封面 | `GET /api/Image/series-cover?seriesId={id}&apiKey={key}`<br>`GET /api/Image/chapter-cover?chapterId={id}&apiKey={key}` | `Authorization: Bearer <jwt>` | 带认证与自签 TLS 缓存管理器加载 |
| 同步阅读进度 | `POST /api/Reader/progress` | `{"libraryId": int, "seriesId": int, "volumeId": int, "chapterId": int, "pageNum": int}` | 翻页防抖上报与退出立即刷新 |

---

## 3. 多地址探测、局域网直连与 TLS 规则

实现位于 `lib/services/manga_server/manga_server_probe.dart` 与 `manga_server_network_utils.dart`，完整沿用 Jellyfin 多地址探测范式并针对多服务器和自签证书扩展：

1. **地址规范化与反向代理子路径支持**：
   - 仅接受 `http://` 与 `https://`，拒绝查询参数、Fragment 与空白字符；
   - 自动剥离末尾斜杠，**保留反向代理子路径**（如 `https://nas.example.com/komga`）；
   - 自动剥离 URL 中误嵌的 `user:pass@` 信息，防止凭据意外落入非敏感配置。
2. **并发优先级探测（2 秒单址超时）**：
   - 每台服务器最多配置 10 个候选地址，列表顺序即优先级（如 `局域网 IP > Tailscale > 公网域名`）。
   - **缓存优先（Cache-First）**：常规刷新时先探测上次可用地址 `activeServerUrl`，可达则立即返回，零多余请求；失效后才并发探测其余候选地址。
   - **保序竞争**：并发探测时等待更高优先级候选完成或失败，一旦最高优先级可达即取消低优先级请求并更新 `activeServerUrl`。
   - **运行时故障切换（Failover）**：常规 API 请求遇到网络错误或超时且存在多个候选地址时，自动触发全量探测并切换至可用地址重试。
   - **设置页全量诊断（`waitForAll: true`）**：点击「探测地址」或「连接测试并保存」时展示每个地址的状态标签与毫秒延迟（`可连接 · 18ms` / `超时` / `拒绝连接` / `证书错误` / `无法解析地址` / `HTTP 5xx`）。
3. **局域网与内网穿透自动绕过代理**：
   - 自动识别 `127.0.0.0/8`、`10.0.0.0/8`、`172.16.0.0/12`、`192.168.0.0/16`、`100.64.0.0/10`（Tailscale/CGNAT）、`169.254.0.0/16`、`localhost`、`*.local`、`*.lan`、`*.ts.net` 以及 IPv6 `::1`、`fc00::/7`、`fe80::/10`，全链路直连（`DIRECT`）绕过系统或应用 HTTP 代理。
4. **自签证书与「允许不安全 TLS」开关**：
   - 每台服务器提供独立的「允许不安全 TLS」布尔开关（默认关闭）。
   - 关闭时严格校验证书，若发生 TLS 握手/证书错误，探测与页面错误均明确提示「可在服务器设置中开启『允许不安全 TLS』」。
   - 开启时在探测客户端、API 客户端、封面缓存管理器（`MangaServerImageCacheManager.insecure`）与阅读器全页加载器（`RemoteMangaPageImageProvider`）全链路启用 `badCertificateCallback`。

---

## 4. 进度同步与冲突解决策略

实现位于 `resolveReadingProgressConflict`（`lib/modules/manga_server/manga_server_models.dart`）、`MangaServerService` 与 `RemoteMangaReaderRepository`。

### 4.1 页码索引映射
- Kazumi 阅读器内部统一使用 **0-based** `pageIndex`（`0 .. totalPages - 1`）。
- **Komga** 服务端使用 **1-based** `page`（`1 .. pagesCount`）：
  - 拉取转换：`remotePageIndex = max(0, komga.page - 1)`；
  - 上报转换：`komga.page = pageIndex + 1`，当 `pageIndex >= totalPages - 1` 时置 `completed = true`。
- **Kavita** 服务端使用 **0-based** `pageNum`（读完时等于 `totalPages`）。

### 4.2 冲突策略（Last-Write-Wins + 2 秒时钟偏移容忍 + 离线保护）
每次打开书籍/章节时，将本地 Hive 缓存记录（`local`）与服务端最新进度（`remote`）按以下规则合并：

1. **单边存在**：仅本地或仅远端有进度时直接采用该侧；若本地存在未同步记录（`dirty == true`），立即异步补传至服务端。
2. **双边均带有效时间戳（Komga `readProgress.lastModified` 等）**：
   - 采用 **Last-Write-Wins（LWW）** 并设置 **±2000ms 时钟偏移容忍窗口**：
     - `local.updatedAtMs - remote.updatedAtMs > 2000ms` → **本地胜出**，按本地页续读并推送至服务端；
     - `remote.updatedAtMs - local.updatedAtMs > 2000ms` → **远端胜出**，按远端页续读并更新本地缓存；
     - 差值在 `±2000ms` 内 → **进度靠前者胜出**（`completed == true` 优先，其次取较大的 `pageIndex`），防止同一次阅读或设备微小时间差导致回退。
3. **远端缺少时间戳（如部分 Kavita 章节）**：
   - 若 `local.dirty == true`（离线阅读未上报）→ **本地胜出**并补传；
   - 否则取**进度靠前者**（已读完优先，其次取较大页码）。
4. **阅读期间上报与离线降级**：
   - 翻页时本地进度经 `MangaReaderController` 400ms 防抖立即写入 Hive（`dirty = true`）；
   - 远端同步采用 1200ms 防抖 + `AsyncSerialQueue` 串行队列，避免条漫快速滚动刷爆服务器；
   - 切换章节、到达末页或退出阅读器时立即 `flushPendingSync()`；
   - 若断网导致同步失败，不打断阅读且保持 `dirty = true`，待恢复网络再次打开系列或书籍时自动补传。

---

## 5. 阅读器复用、Hive 存储与备份集成

### 5.1 零改动复用既有本地漫画阅读器
- 未修改 `lib/modules/manga/`、`lib/pages/manga/`、`lib/services/manga/` 与 `lib/repositories/manga_repository.dart` 任何文件。
- 通过 `RemoteMangaImageCacheScope extends MangaImageCacheScope` 注入 `RemoteMangaPageImageProvider`（支持动态请求头、Kavita 401 自动刷新 JWT、有界 16 页 / 32 MB LRU 字节缓存、并发请求去重、`ResizeImage` 按控件像素降采样、±N 页预加载与退出清扫 `ImageCache`）。
- 通过 `RemoteMangaReaderRepository implements IMangaRepository` 继承全局/按漫画阅读模式（竖向/单页/双页）、RTL/LTR 方向与预加载页数设置，并将进度读写路由至远程同步链路。

### 5.2 Hive 存储与备份隐私保护
新增独立分组 `SettingGroup.mangaServer`（保持既有 `SettingGroup.manga` 的 8 个键不变）：

| `SettingsKeys` 键名 | 类型 | 默认值 | 备份规则 |
|---|---|---|---|
| `mangaServers` | `String` (JSON Array) | `'[]'` | 仅存非敏感元数据（类型、名称、脱敏候选地址、生效地址、认证方式、TLS 开关），随默认配置备份导出 |
| `mangaServerCredentials` | `String` (JSON Map) | `'{}'` | 已注册至 `BackupSchema.sensitiveSettingKeys`：**默认不导出**，仅在用户勾选「包含敏感凭据（加密保护）」并设置备份密码时经 AES+PBKDF2 加密导出与恢复 |
| `mangaServerProgressMap` | `String` (JSON Map) | `'{}'` | 远程章节本地缓存与离线 `dirty` 标记，随配置备份导出 |

- `MangaServerService` 通过 `GStorage.tryWatchSettings` 监听上述键，备份恢复或快照回滚后自动刷新内存状态，无需修改 `BackupService` 逻辑。

---

## 6. 已知限制

1. **仅支持图片型漫画**：Komga `DIVINA` / `PDF`（服务端栅格化）与 Kavita 图片/归档/PDF 章节均可正常阅读；纯文本 **EPUB** 电子书（非 Komga Divina 兼容包）会在章节列表标记「暂不支持阅读」并在点击时提示，不走图片阅读器渲染。
2. **仅支持手动浏览与在线阅读**：本轮未实现远程漫画离线整本缓存下载（阅读期间仅保留当前会话的 32 MB 内存 LRU 字节缓存，退出阅读器即释放）。
3. **Kavita 认证方式**：Kavita 仅实现规范要求的 `POST /api/Plugin/authenticate`（API Key 换 JWT）认证链路，未引入用户名/密码直接登录（`/api/Account/login`）。
4. **跨章节按需页面列表**：进入某册时优先调用 Komga `GET /api/v1/books/{id}/pages` 获取精确页面与格式（含 TIFF/JXL 自动 `?convert=png` 转换）；阅读器内直接点「下一话」切换至同系列其他册时，依据书籍列表已返回的 `media.pagesCount` 按 `1..pagesCount` 构造页面 URL（若目标册全部为 TIFF/JXL 等非常规图片格式，从系列详情页点开该册即可触发 `/pages` 精确格式识别）。
5. **不安全 TLS 风险**：开启「允许不安全 TLS」仅针对对应服务器生效，会跳过证书链与主机名校验，仅建议在可信局域网或自签证书环境启用。
