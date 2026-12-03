# 上游搜索修复方案对齐报告（PR #2775 / Issue #2771）

本文档记录将本地工程 `<repo>`（基线提交 `66caffa`）的搜索与 Bangumi 请求降级实现，从上一轮本地「镜像 401/403 → 直连回退 + 无凭据强制直连」策略，替换为上游仓库 `Predidit/Kazumi` PR #2775 方案的逐字查证、差异比对、融合移植与验证结果。

---

## 1. 上游依据与原文摘录

### 1.1 关键链接与元信息

- **PR #2775**：`https://github.com/Predidit/Kazumi/pull/2775`
  - 标题：`fix(search): 首页搜索恒为空 —— 直连不可达时降级到免签名镜像`
  - 作者：`hutu-sensei`（head：`hutu-sensei:pr/search-fix`，base：`Predidit:main` @ `57d13399df3f34641a1b3100822671e8c545cf30`）
  - 提交：
    - `4030c6052f8d7fab8540397be1d9f1542515d265`（2026-10-28T07:35:07Z）：`fix(search): 首页搜索恒为空 —— 直连不可达时降级到免签名镜像`
    - `51b2c024c37b946e3f49aaf8295928f6992c44a5`（2026-10-28T10:10:24Z）：`fix(search): 不把 /p1/calendar 降级到免签名镜像`
  - 真实状态（GitHub API 实查）：`state: "closed"`、`merged: false`（2026-10-28T10:57:58Z 关闭未合入；维护者 `Predidit` 在 #2771 中说明官方发布版通过 CI 注入签名凭据、不支持未注入凭据的非官方自编译版本，作者随后关闭 PR 并将改动保留在其 fork 中）。
- **关联 Issue #2771**：`https://github.com/Predidit/Kazumi/issues/2771`
  - 标题：`[BUG]: 无法使用搜索`
- **PR #2775 代码评审意见**：`https://github.com/Predidit/Kazumi/pull/2775#discussion_r4399467042`（`kilo-code-bot[bot]`）

### 1.2 PR #2775 原文摘录

> 改动：
>
> 1. BangumiClient 增加连接层降级。官方域名 connectionTimeout / receiveTimeout / connectionError 时，用免签名镜像重放一次。只对公共 API 域名生效，业务错误不重试，镜像模式下不重复降级。
> 2. 搜索结果不再丢弃 nameCn 为空的条目。原来新番生肉、冷门作品会被整条过滤，看起来同样是一条都没有。
> 3. 「接口没响应」和「确实没搜到」分开处理。原来 isTimeOut 只要「0 条且没有下一页」就为 true，真实空结果也会弹重试按钮；现在按请求是否返回 null 判断。
> 4. /p1/calendar 不做降级。免签名镜像没有实现这个路径，实测返回 404，降级过去只会把超时换成 404，更难排查。

Commit `51b2c024` 说明摘录：

> 免签名镜像只实现了 bgm.tv 公开 API 的子集，/p1/calendar 在它上面是 404（实测 body 为 `{"request":"/p1/calendar","code":404}`）。原降级逻辑会把「超时」换成「404」，对排查更不友好，这里跳过。

### 1.3 PR #2775 Review Comment 原文摘录（融合关键依据）

`discussion_r4399467042` 指出：

> **WARNING:** Mirror mode without credentials now sends every public API path to the unsigned mirror, including paths it does not support
>
> When no credentials are injected, this sends *every* `api.bgm.tv` / `next.bgm.tv` request in mirror mode to `api.bgmapi.com`. Only search (`POST /v0/search/subjects`) and the `/p1/*/comments` paths need signatures (see `_shouldSignProtectedMirrorRequest`). Other paths worked on `api.kazumi.fyi` without a signature.
> ...
> Before this change, those requests worked through `api.kazumi.fyi`. Consider using the unsigned mirror only for the signed paths, and keeping `bangumiMirrorDomain` for everything else.

### 1.4 实测双镜像接口可用性验证（2026-12-02，经 `http://127.0.0.1:7890`）

| 路径 | `https://api.kazumi.fyi`（无签名） | `https://api.bgmapi.com`（免签名镜像） |
| --- | --- | --- |
| `POST /v0/search/subjects` | HTTP 401（`invalid request signature`） | HTTP 200（正常返回搜索结果） |
| `GET /p1/subjects/{id}/comments` | HTTP 401（`invalid request signature`） | HTTP 200（body 含 `code: 404`） |
| `GET /p1/calendar` | HTTP 200（正常返回每日放送） | HTTP 200（body `{"request":"\/p1\/calendar","code":404,"error":"Not Found"}`） |
| `GET /p1/subjects/{id}` | HTTP 200（正常返回条目详情） | HTTP 200（body 含 `code: 404`） |
| `GET /v0/subjects/{id}/subjects` | HTTP 200 | HTTP 200 |
| `GET /v0/subjects/{id}/characters` | HTTP 200 | HTTP 200 |
| `GET /v0/subjects/{id}/persons` | HTTP 200 | HTTP 200 |
| `GET /v0/episodes` | HTTP 200 | HTTP 200 |
| `GET /kazumi/v1/popular/subjects` | HTTP 200 | N/A |

实测完全印证了 PR #2775 commit `51b2c024` 与评审意见 `discussion_r4399467042`：无签名凭据的镜像模式下，仅需签名的受保护路径（`POST /v0/search/subjects`、`/p1/*/comments`）应改走 `https://api.bgmapi.com`，其余未受保护路径（如 `/p1/calendar`、`/p1/subjects/{id}`）保留在 `https://api.kazumi.fyi`，避免自建包时间表与详情页 404。

---

## 2. 逐文件差异说明（PR #2775 vs 本地现状 vs 移植结果）

说明：PR #2775 基于上游 `57d13399`（2026-10-28），而本工程当前基线为上游 `66caffa`（2026-11-29）。在这期间上游已移除 `lib/request/core/acceleration_interceptors.dart`，并将镜像域名改写、ECH 路由与请求签名全部内聚到 `lib/request/clients/bangumi_client.dart`。

| # | 文件路径 | PR #2775 改动语义 | 本地上一轮现状与冲突点 | 融合移植结果 |
| --- | --- | --- | --- | --- |
| 1 | `lib/request/config/api_endpoints.dart` | 新增常量 `bangumiUnsignedMirrorDomain = 'https://api.bgmapi.com'` | 仅有 `bangumiMirrorDomain = 'https://api.kazumi.fyi'`，无免签名镜像常量 | 原样引入 `bangumiUnsignedMirrorDomain = 'https://api.bgmapi.com'` |
| 2 | `lib/utils/bangumi_mirror_credentials.dart` | 新增 getter `hasBangumiMirrorCredentials` 判断是否注入了 `KAZUMI_APPID` / `KAZUMI_KEY` | 本地增加了可测试 Provider（`setBangumiMirrorCredentialsProviderForTesting` / `reset...`），无 `hasBangumiMirrorCredentials` | 保留测试 Provider，新增 `hasBangumiMirrorCredentials`（对 `id`/`value` 做 `.trim().isNotEmpty` 校验） |
| 3 | `lib/services/network/bangumi_acceleration.dart` | PR #2775 未改动（镜像模式保持为 `mirror`） | **冲突点**：本地上一轮在 `BangumiAcceleration.current` 内加入无凭据时强制退回 `direct` 的逻辑 | **完全恢复为上游 `66caffa` 实现**，移除「凭据为空就不走镜像」分支 |
| 4 | `lib/request/core/acceleration_interceptors.dart`（PR #2775）→ `lib/request/clients/bangumi_client.dart`（`66caffa`） | 拦截器在镜像模式无凭据时改写为免签名镜像；`BangumiClient` 增加 `_execute`/`_fallbackUrlFor`/`_isConnectivityFailure`（直连/ECH 连接失败 → 降级到免签名镜像重放一次；业务错误不重试；镜像模式不重复降级；跳过 `/p1/calendar`；无凭据不发送 `X-AppId`/签名） | **核心冲突点**：本地上一轮在 `BangumiClient` 中实现的是反向逻辑 `_shouldFallbackToDirect`（镜像 HTTP 401/403 → 回退直连），方向与 PR #2775 相反 | 移除 `_shouldFallbackToDirect`；在 `BangumiClient` 内移植 `_fallbackUrlFor` 与 `_isConnectivityFailure`（官方公共域名连接层失败 → 重放一次到 `https://api.bgmapi.com`，跳过 `/p1/calendar`、镜像模式、非公共域名及 `requiresAuth` 认证请求）；镜像模式无凭据时跳过签名头，并按 PR #2775 评审意见将受保护路径（`POST /v0/search/subjects`、`/p1/*/comments`）导向 `https://api.bgmapi.com`、未受保护路径保留在 `https://api.kazumi.fyi` |
| 5 | `lib/request/apis/bangumi_api.dart` | `bangumiSearch` 放宽过滤条件：由 `bangumiItem.nameCn != ''` 改为 `bangumiItem.nameCn.isNotEmpty \|\| bangumiItem.name.isNotEmpty` | 仍为旧的 `if (bangumiItem.nameCn != '')`，无中文名条目被过滤 | 逐字按 PR #2775 替换 |
| 6 | `lib/pages/search/search_controller.dart` | `searchBangumi` 增加 `var requestFailed = false;`；仅在 `page == null` 时置为 `true`；`isTimeOut = bangumiList.isEmpty && requestFailed;` | 仍为旧逻辑 `bangumiList.isEmpty && (pagesFetched == 0 \|\| !hasMoreSearchResults)`，真实 0 条结果也会置 `isTimeOut = true` | 逐字按 PR #2775 替换 |
| 7 | `lib/pages/search/search_page.dart` | `allItems.isEmpty` 时按 `failed` 区分 UI：`failed == true` 显示 `Icons.cloud_off_rounded` + `'搜索失败，番剧条目接口没有响应'` + `'重试'` 按钮；`failed == false` 显示 `Icons.search_off_rounded` + `'没有找到番剧'` | 无论成功空结果还是失败均只展示 `'没有找到番剧'`，无重试入口 | 逐字按 PR #2775 替换 |
| 8 | `analysis_options.yaml` | — | 全量 `flutter analyze --no-pub` 扫描到 `third_party/ech_http/test/` 报依赖缺失 | 在 `analyzer.exclude` 中追加 `third_party/**`（按要求仅此一处配置变更） |

---

## 3. 移植后的实现摘要

1. **降级方向（官方域名 → 免签名镜像）**
   - 当请求处于直连（`direct`）或加密握手（`ech`）模式、目标为公共 API 域名（`api.bgm.tv` / `next.bgm.tv`）、非用户认证请求（`!requiresAuth`）且路径非 `/p1/calendar` 时，若出现连接层异常（`connectionTimeout`、`sendTimeout`、`receiveTimeout`、`connectionError`、`transformTimeout`，或 `unknown` 且底层为 `SocketException` / `HandshakeException`），自动将请求重放一次到免签名镜像 `https://api.bgmapi.com`（普通直连，不带 ECH `extra` 与镜像签名头）。
   - 业务错误（HTTP 4xx/5xx `badResponse`、`badCertificate`、`cancel`）直接映射抛出，不降级。
   - 镜像模式（`mirror`）下不再重复降级，也不存在旧的「镜像 401/403 → 直连回退」。
   - 自建包在默认镜像模式下无签名凭据时，搜索等受保护路径（`POST /v0/search/subjects`、`/p1/*/comments`）直接走 `https://api.bgmapi.com` 且不附带空 `X-AppId` / 无效 `X-Signature`；未受保护路径（`/p1/calendar`、`/p1/subjects/{id}` 等）继续走 `https://api.kazumi.fyi`。
2. **保留 `nameCn` 为空的搜索条目**
   - `BangumiApi.bangumiSearch` 只要 `nameCn.isNotEmpty || name.isNotEmpty` 即保留条目，配合 `SearchPage` 卡片已有的 `item.nameCn.isNotEmpty ? item.nameCn : item.name` 展示原名。
3. **区分「真实空结果」与「接口无响应」**
   - `SearchPageController.isTimeOut` 仅在 `bangumiList.isEmpty && requestFailed`（即 `BangumiApi.bangumiSearch` 返回 `null`）时为 `true`。
   - `SearchPage` 对失败态展示「搜索失败，番剧条目接口没有响应」及「重试」按钮，对真实空结果保持「没有找到番剧」。
4. **本地 Fork 改造零回归**
   - 本次仅修改上述 7 个源码/配置与 2 个测试文件，未触及字幕记忆、音轨原声优先、解码切换、导航栏自定义、媒体库、本地播放、Jellyfin 多地址等既有改造。

---

## 4. 测试对齐与验证结果

### 4.1 测试用例更新与新增覆盖

- `test/bangumi_sync_service_test.dart`：
  - 更新原「无凭据退化为直连官方域名」断言，改为验证镜像模式下无凭据时受保护搜索走 `api.bgmapi.com`（无 `X-AppId`/`X-Signature`）、未受保护路径留守 `api.kazumi.fyi`，且有凭据时 401 不回退直连、镜像模式超时不重复降级。
  - 新增连接层降级测试组，覆盖：
    - ① 官方域名超时/连接错误（`connectionTimeout`、`receiveTimeout`、`connectionError`、`SocketException` 及 ECH 模式）→ 降级到 `https://api.bgmapi.com` 重放一次（保留 query 与 body，不带 ECH 与签名头）；
    - ② 业务错误（HTTP `400`、`401`、`403`、`404`）不降级；
    - ⑤ `/p1/calendar` 超时不降级；
    - 非公共 API 域名（`api.kazumi.fyi`）及 `requiresAuth: true` 用户认证接口超时不降级。
- `test/bangumi_search_params_test.dart`：
  - 新增测试组覆盖：
    - ③ `BangumiApi.bangumiSearch` 与 `SearchPage` 对 `nameCn` 为空但有原名条目的保留与展示；
    - ④ `SearchPageController` 与 `SearchPage` 对真实空结果（`isTimeOut == false`、展示「没有找到番剧」且无重试按钮）与接口失败（`isTimeOut == true`、展示「搜索失败，番剧条目接口没有响应」与「重试」按钮，点击重试后恢复结果）的区分。

### 4.2 全量测试真实输出

命令：`<tools-dir>\flutter\bin\flutter.bat test`

```text
00:13 +323: All tests passed!
```

- 结果：**323 passed / 0 failed**（基线 305 用例，净增 18 个测试全部通过）。

### 4.3 静态检查真实输出

命令：`<tools-dir>\flutter\bin\flutter.bat analyze --no-pub`

```text
ERRORS: 0
WARNINGS: 0
INFOS: 201 (non-deprecated: 17)
201 issues found. (ran in 23.7s)
```

- 结果：**0 error / 0 warning**（`third_party/**` 排除后，201 条 info 中 184 条为 Flutter 3.50 `package:flutter/material.dart` 弃用提示，17 条为未改动上游文件的既有 lint info；本次改动文件无任何 error/warning/新增非弃用 info）。

---

## 5. Release APK 产物信息

命令：`<tools-dir>\flutter\bin\flutter.bat build apk --release --target-platform android-arm64`

- 构建输出：`√ Built build\app\outputs\flutter-apk\app-release.apk (31.4MB)`（耗时 `351.9s`，退出码 `0`）
- 文件路径：`<repo>\build\app\outputs\flutter-apk\app-release.apk`
- 文件大小：`32,975,763` 字节（约 31.4 MB）
- **SHA256**：`5C6EA879583A96BA85AEE5E6DE3F4DFF7FB3EE6F981C8A588B8BE8C43996AA8D`
