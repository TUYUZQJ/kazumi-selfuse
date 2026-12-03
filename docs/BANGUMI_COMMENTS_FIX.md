# Bangumi 评论接口路由修复与双向回退说明

本文档记录 Kazumi 中 Bangumi 评论（番剧详情吐槽、分集讨论、人物吐槽）加载失败的实测排查证据、根因分析、`BangumiClient` 路由与双向回退策略，以及直连也失败时的响应体校验与 UI 错误展示方案。

---

## 1. 问题现象与实测证据

### 1.1 问题现象

在默认的 Bangumi 镜像加速模式（`BangumiAcceleration.mirror`）下，以下三个评论入口均无法加载评论数据：

- **番剧详情 → 吐槽**（`InfoCommentsView`，接口 `GET /p1/subjects/{id}/comments?limit=20&offset={offset}`）
- **播放页 → 分集讨论**（`EpisodeCommentsView`，接口 `GET /p1/episodes/{id}/comments`）
- **人物详情 → 吐槽**（`CharacterPage`，接口 `GET /p1/characters/{id}/comments`）

### 1.2 真实调用对照表

以典型接口 `/p1/subjects/1/comments` 为例，同时与 `/p1/calendar` 对照，各域名的真实响应如下：

| 请求地址 | HTTP 状态码 | 实测说明 |
| --- | --- | --- |
| `https://next.bgm.tv/p1/subjects/1/comments` | **200** | Bangumi Next 官方域名，正常返回评论 JSON |
| `https://api.bgm.tv/p1/subjects/1/comments` | **404** | Bangumi v0 官方域名不提供 `/p1/*` 评论接口 |
| `https://api.kazumi.fyi/p1/subjects/1/comments` | **401** | Kazumi 官方镜像将该路径列为受保护路径，无有效签名凭据恒返 401 |
| `https://api.bgmapi.com/p1/subjects/1/comments` | **404** | 免签名镜像仅代理部分公开 API，未实现 `/p1/*/comments`（404 或伪 200 错误体） |
| `https://api.kazumi.fyi/p1/calendar` | **200** | 对照项：官方镜像正常代理 `/p1/calendar` 等未受保护接口 |

实测结论：

1. `/p1/*/comments` 三类评论接口仅在官方 `next.bgm.tv` 上稳定可用；
2. 两个镜像域名均无法直接服务无凭据自编译版的 `/p1/*/comments`（`api.kazumi.fyi` 返 401，`api.bgmapi.com` 返 404）；
3. 与此同时，`api.kazumi.fyi` 仍能正常代理 `/p1/calendar`、`/p1/subjects/{id}` 等未受保护路径，因此不应禁用全局镜像模式，而应对评论接口精准分流。

---

## 2. 根因分析

1. **客户端路由改写导致请求偏离 `next.bgm.tv`**：
   - `BangumiApi`（`lib/request/apis/bangumi_api.dart`）构造三条评论请求时，原始 URL 本身就指向 `ApiEndpoints.bangumiAPINextDomain`（`https://next.bgm.tv`）：
     - `ApiEndpoints.bangumiCommentsByIDNext`：`/p1/subjects/{0}/comments?limit={1}&offset={2}`
     - `ApiEndpoints.bangumiEpisodeCommentsByIDNext`：`/p1/episodes/{0}/comments`
     - `ApiEndpoints.bangumiCharacterCommentsByIDNext`：`/p1/characters/{0}/comments`
   - 但在 `BangumiClient`（`lib/request/clients/bangumi_client.dart`）中，`next.bgm.tv` 与 `api.bgm.tv` 均属于 `ApiEndpoints.bangumiPublicApiHosts`。在默认镜像模式下，客户端将这两类域名的所有公开请求统一改写到镜像域名（`api.kazumi.fyi` 或无凭据受保护路径对应的 `api.bgmapi.com`）。
   - 因为镜像服务端仅代理部分接口（或对评论路径强制要求 CI 私有签名），导致评论请求在镜像侧恒返回 401 或 404。
2. **伪 200 响应体与错误态展示不完整**：
   - 部分镜像对未实现路径会返回 HTTP 200 但响应体为错误对象（例如 `{"code": 404, "error": "Not Found"}`）。若模型层未严格校验 `data`/`list`、`total` 与元素类型，容易误判为空列表或抛出含糊异常。
   - 在直连官方域名也因网络环境失败时，部分场景（如番剧详情已有个人吐槽、翻页加载失败、分集刷新失败）需要明确呈现失败原因与重试入口，避免界面停留在空白页或骨架屏。

---

## 3. 路由规则（`BangumiClient`）

### 3.1 评论路径匹配：`BangumiClient.isP1CommentsPath`

`lib/request/clients/bangumi_client.dart` 定义了静态正则与匹配方法：

```dart
static final RegExp _p1CommentsPathPattern = RegExp(
  r'^/p1/(subjects|episodes|characters)/[^/]+/comments/?$',
);

static bool isP1CommentsPath(String path) =>
    _p1CommentsPathPattern.hasMatch(path);
```

- **命中路径**：
  - `/p1/subjects/{id}/comments`（兼容可选尾斜杠 `/`）
  - `/p1/episodes/{id}/comments`（兼容可选尾斜杠 `/`）
  - `/p1/characters/{id}/comments`（兼容可选尾斜杠 `/`）
- **不命中路径**（防止误伤其他接口）：
  - `/p1/calendar`、`/p1/subjects/{id}`、`/p1/characters/{id}`
  - `/v0/search/subjects`、`/v0/subjects/{id}/comments`
  - `/p1/users/{id}/comments`、`/p1/subjects/{id}/comments/replies`、`/p1/subjects//comments`

### 3.2 路由决策：`BangumiClient.resolveRoute`

```dart
static BangumiAcceleration resolveRoute(
  Uri uri, {
  required bool requiresAuth,
  BangumiAcceleration? currentAcceleration,
})
```

按以下优先级确定本次请求的路由模式：

1. **非 Bangumi 公共 API 域名**（`uri.host` 不在 `{'api.bgm.tv', 'next.bgm.tv'}` 内，如直接访问 `api.kazumi.fyi/kazumi/v1/...`）→ 返回 `BangumiAcceleration.direct`；
2. **用户认证请求**（`requiresAuth == true`，如 `/v0/me`、收藏同步写入）→ 返回 `BangumiAcceleration.ech`（始终走官方域名 ECH，绝不将用户 `Authorization` Token 转发至镜像）；
3. **Bangumi Next 评论路径**（`isP1CommentsPath(uri.path) == true`）→ **强制返回 `BangumiAcceleration.direct`**：
   - 无论用户当前加速设置是 `mirror`、`ech` 还是 `direct`，也无论构建时是否注入了镜像签名凭据，均直接请求 `https://next.bgm.tv`；
   - 不改写为 `api.kazumi.fyi` / `api.bgmapi.com`；
   - 不附带 `X-AppId`、`X-Timestamp`、`X-Signature` 镜像签名头，也不附带 ECH `extra`。
4. **其余公开 API 路径** → 返回 `currentAcceleration ?? BangumiAcceleration.current`。

### 3.3 对非评论接口的兼容性保证

其余路径完整保留既有加速模式与 [PR #2775 搜索策略](UPSTREAM_SEARCH_ALIGNMENT.md)，不做回归改动：

- `/p1/calendar`、`/p1/subjects/{id}`、`/p1/characters/{id}` 等未受保护路径在镜像模式下继续走 `https://api.kazumi.fyi`；
- `POST /v0/search/subjects` 在镜像模式下沿用 `_mirrorBaseFor`：注入镜像凭据时走 `https://api.kazumi.fyi` 并附带签名，未注入凭据时走免签名镜像 `https://api.bgmapi.com` 且不发送空签名头；
- `ECH` 与 `direct` 模式下的非评论公开 API 均保持原有路由行为不变。

---

## 4. 双向回退策略完整矩阵

回退目标统一由 `BangumiClient.resolveFallbackUrl` 计算，并在 `_request` 中以 `BangumiAcceleration.direct` **最多重试一次**（若重放依然失败，直接经 `NetworkErrorMapper.mapException` 映射并抛出 `NetworkException`，杜绝循环重试）。

### 4.1 公共前置守卫（满足任一项即不回退）

- `cancelToken?.isCancelled == true`（请求已取消）；
- `requiresAuth == true`（用户态认证接口，不泄露个人 Token 至免签名镜像，也不绕过 ECH）；
- `!ApiEndpoints.bangumiPublicApiHosts.contains(uri.host)`（非 `api.bgm.tv` / `next.bgm.tv` 公共 API 域名）。

### 4.2 双向回退规则

| 初始路由 | 失败类型 / 状态码 | 目标路径条件 | 回退动作 | 不触发回退的情况 |
| --- | --- | --- | --- | --- |
| **镜像模式**（`mirror`，含 `api.kazumi.fyi` / `api.bgmapi.com`） | `DioExceptionType.badResponse` 且 HTTP **`401` 或 `404`** | 任意 Bangumi 公共 API 路径（`!requiresAuth`） | 回退到**原始官方 URL**（`https://api.bgm.tv/...` 或 `https://next.bgm.tv/...`，保留原 path 与 query），以 `BangumiAcceleration.direct` **无签名头、无 ECH** 重试一次 | `403`、`429`、`5xx`、连接超时/网络错误、`badCertificate`、`cancel`；直连重放失败后不再二次重试 |
| **直连 / ECH 模式**（`direct` / `ech`，保留 PR #2775） | **连接层失败**（`connectionTimeout`、`sendTimeout`、`receiveTimeout`、`connectionError`、`transformTimeout`，或 `unknown` 且底层为 `SocketException` / `HandshakeException`） | 公共 API 路径且**排除** `/p1/calendar` 与 `/p1/*/comments` | 降级到免签名镜像 **`https://api.bgmapi.com`**（保留原 path 与 query），以 `BangumiAcceleration.direct` **无签名头、无 ECH** 重试一次 | `/p1/calendar` 与 `/p1/*/comments`（免签名镜像未实现，跳过降级以避免把超时换成 404）；官方返回的 4xx/5xx 业务错误（`badResponse`）；`badCertificate`；`cancel`；`requiresAuth: true` |

---

## 5. 直连也失败时的明确错误展示

当网络受限导致直连 `next.bgm.tv` 本身也超时、断连、返回错误状态码或异常响应体时，数据层与 UI 层配合提供可理解的中文错误提示和可操作的重试入口，不再空白或无限转圈。

### 5.1 响应体格式校验

1. **`BangumiApi` 入口类型断言**（`lib/request/apis/bangumi_api.dart`）：
   - `getBangumiCommentsByID`：要求顶层响应为 `Map`，否则抛出 `FormatException('Bangumi 评论响应格式异常')`。
   - `getBangumiCommentsByEpisodeID` / `getCharacterCommentsByCharacterID`：要求顶层响应为 `List`，否则抛出 `FormatException('Bangumi 评论响应格式异常')`。
2. **评论模型强校验**（`lib/modules/comments/comment_response.dart`）：
   - `CommentResponse.fromJson`：校验 `json['list'] ?? json['data']` 必须为 `List`、`json['total']` 必须为 `int`，且列表中每项必须为 `Map`，否则抛出 `FormatException('Bangumi 评论数据格式异常')`。由此可准确区分合法空结果（`{"data": [], "total": 0}`）与伪 200 错误体（`{"code": 404, "error": "Not Found"}`）。
   - `EpisodeCommentResponse.fromJson` 与 `CharacterCommentResponse.fromJson`：校验列表中每项均为 `Map`，否则同样抛出 `FormatException`。

### 5.2 中文错误文案格式化：`formatBangumiCommentError`

`lib/request/apis/bangumi_api.dart` 中的 `formatBangumiCommentError(Object error)` 将底层异常转为面向用户的清晰中文提示：

| 异常类型 / 条件 | 生成提示文案 |
| --- | --- |
| `NetworkException` 且 `statusCode == 401` | `Bangumi 评论接口认证失败（HTTP 401），请稍后重试。` |
| `NetworkException` 且 `statusCode == 403` | `Bangumi 拒绝访问评论接口（HTTP 403），请稍后重试。` |
| `NetworkException` 且 `statusCode == 404` | `Bangumi 评论接口不可用（HTTP 404），请稍后重试。` |
| `NetworkException` 且 `statusCode == 429` | `Bangumi 请求过于频繁（HTTP 429），请稍后重试。` |
| `NetworkException` 且其他 `statusCode` | `Bangumi 服务请求失败（HTTP <statusCode>），请稍后重试。` |
| `NetworkException` 且无 `statusCode`（超时/断连/证书等） | 直接展示 `NetworkErrorMapper` 映射的中文原因（如「网络连接超时，请检查网络设置」「响应超时，请稍后重试！」「连接错误，请检查网络设置」）；若为空则兜底「请检查网络连接后重试。」 |
| `FormatException` 或 `TypeError` | `Bangumi 返回的评论数据格式异常，请稍后重试。` |
| 其他未知异常 | `评论加载失败，请检查网络连接后重试。` |

### 5.3 各评论视图层的错误态与重试入口

| 视图 / 入口 | 源码位置 | 失败态展示策略 |
| --- | --- | --- |
| **番剧详情吐槽**（`InfoCommentsView` + `InfoPage`） | `lib/pages/info/info_comments_view.dart`<br>`lib/pages/info/info_page.dart` | 1. **无个人吐槽且公共评论为空**：显示 `GeneralErrorWidget`（标题「评论加载失败」、详细 `errorMessage`、`onRetry` 重试按钮），停止骨架屏且不误展示「暂无吐槽」。<br>2. **已有个人吐槽（`ownComment != null`）且公共评论加载失败**：保留个人吐槽卡片，在其下方渲染内联错误卡 `_CommentsErrorCard`（标题「评论加载失败」、具体 `errorMessage`、「重试」触发 `onRetry`）。<br>3. **已有评论但上拉翻页失败**：保留已加载评论，底部渲染内联错误卡 `_CommentsErrorCard`（标题「更多评论加载失败」、具体 `errorMessage`、「重试」触发 `onLoadMore`），并在 `hasError == true` 时阻止滚动监听重复触发翻页。 |
| **分集讨论**（`EpisodeCommentsView` + `EpisodeCommentsSheet`） | `lib/pages/player/episode_comments_view.dart`<br>`lib/pages/player/episode_comments_sheet.dart` | 1. **当前分集无讨论且加载失败**：显示紧凑 `GeneralErrorWidget`（标题「评论暂时未能加载」、具体 `errorMessage`、「重试」按钮触发 `onRefresh`）。<br>2. **已有讨论但刷新失败**：保留当前讨论列表，在列表顶部展示内联横幅 `_RefreshErrorBanner`（标题「刷新失败，已保留当前讨论」、附 `errorMessage` 与「重试」按钮）。 |
| **人物吐槽**（`CharacterPage`） | `lib/pages/info/character_page.dart` | `_loadComments()` 捕获异常并调用 `formatBangumiCommentError(e)`，失败态展示 `GeneralErrorWidget`（标题「人物吐槽加载失败」、具体错误原因、`onRetry: _loadComments`）。 |

---

## 6. 关联文件与自动化测试

- 路由与双向回退：`lib/request/clients/bangumi_client.dart`、`lib/request/config/api_endpoints.dart`
- 评论请求与错误格式化：`lib/request/apis/bangumi_api.dart`、`lib/modules/comments/comment_response.dart`
- 评论视图层：`lib/pages/info/info_page.dart`、`lib/pages/info/info_comments_view.dart`、`lib/pages/info/character_page.dart`、`lib/pages/player/episode_comments_sheet.dart`、`lib/pages/player/episode_comments_view.dart`
- 单元与 Widget 测试：`test/bangumi_comments_routing_test.dart`（覆盖 `isP1CommentsPath`、`resolveRoute`、三种评论路径直连 `next.bgm.tv`、直连超时不降级免签名镜像、镜像 401/404 回退直连一次、镜像 403/500 不回退、伪 200 响应体抛 `FormatException`、`formatBangumiCommentError` 以及 `InfoCommentsView` / `EpisodeCommentsView` 各类错误态与重试交互）
