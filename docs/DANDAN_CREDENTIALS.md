# 弹弹play（DanDanPlay）弹幕服务凭据配置与签名说明

本文档说明 Kazumi 接入弹弹play v2 OpenAPI 的凭据缺失根因、凭据申请步骤、应用内设置页用法、本地存储与加密备份策略、凭据读取优先级，以及请求签名算法与独立验证测试向量。

---

## 1. 背景与根因

- 弹弹play v2 OpenAPI（`https://api.dandanplay.net`，包含 `/api/v2/bangumi/{id}`、`/api/v2/bangumi/bgmtv/{bgmId}`、`/api/v2/search/episodes`、`/api/v2/comment/{episodeId}` 等接口）强制校验请求头中的 `X-AppId`、`X-Timestamp` 与 `X-Signature`。
- 当未提供凭据、凭据为空字符串或签名无效时，服务端会统一拒绝请求并返回 **`HTTP 403`**（响应头常包含 `X-Error-Message: Invalid AppId` 等具体原因）。
- 上游 Kazumi 官方发布包通过私有 CI 在编译期使用 `--dart-define=DANDANAPI_APPID=...` 与 `--dart-define=DANDANAPI_KEY=...` 注入应用凭据；社区自编译或 Fork 构建版本在未注入这两个编译参数时，编译期凭据默认为空字符串，导致所有弹幕相关请求全部 403、弹幕不可用。

为此，本版本支持在运行时通过应用设置页配置并热生效个人弹弹play `AppId` 与 `AppSecret`，同时在未配置凭据时进行请求前短路并给出明确引导。

---

## 2. 弹弹play 凭据申请流程摘要

1. 访问弹弹play 开发者中心：**`https://dev.dandanplay.com/`**（`ApiEndpoints.dandanDevCenter`），注册并登录账号。
2. 在开发者中心创建新应用，按页面要求填写应用名称、应用类型与使用说明并提交审核。
3. 审核通过后，在应用详情页获取系统分配的 **`AppId`** 与 **`AppSecret`**。

> **排查提示**：若新创建的应用仍处于审核中，或填写的 `AppId` 有误（含拼写错误、混入不可见字符或粘贴不完整），调用接口时会返回 `HTTP 403`，且响应头带有 `X-Error-Message: Invalid AppId`。可直接在应用内设置页点击「测试连接」查看服务端原始错误头以定位原因。

---

## 3. 设置页用法与空凭据提示

### 3.1 入口与路由

- **主入口**：**设置 → 弹幕服务凭据**（路由 `/settings/dandan-credentials`）
- **弹幕设置快捷入口**：**设置 → 弹幕设置 → 弹幕来源 → 弹幕服务凭据**

### 3.2 表单项与操作

| 控件 / 按钮 | 功能说明 |
| --- | --- |
| **`AppId` 输入框** | 输入在弹弹play 开发者中心申请的应用 `AppId` |
| **`AppSecret` 输入框** | 输入对应的应用 `AppSecret`；默认密码遮蔽，支持一键切换明文显示便于核对 |
| **保存** | 自动去除首尾空白（`trim()`）并持久化至 Hive（`saveRuntimeDandanCredentials` + `GStorage.flushSettings()`）。**无需重启 App**，下一次加载弹幕或搜索弹幕源时立即生效 |
| **清除** | 清空本地运行时保存的 `AppId` 与 `AppSecret` 并落盘（`clearRuntimeDandanCredentials`）。若构建时已通过 `--dart-define` 注入编译期凭据，清除后自动回退到编译期凭据；否则变为未配置状态 |
| **测试连接** | 使用当前输入框中的凭据实时调用 `DanmakuApi.testCredentials` / `DanmakuClient.testConnection`，向 `GET https://api.dandanplay.net/api/v2/bangumi/1` 发送带签名的验证请求（无需先保存即可验证）：<br>- 任一项为空时直接提示「请填写完整的 AppId 与 AppSecret」，不发网络请求；<br>- 成功时返回 HTTP 状态码与成功提示（如「连接成功（HTTP 200），弹弹play 凭据有效」）；<br>- 失败时展示 HTTP 状态码并**原样展示服务端响应头 `X-Error-Message`**（`DandanConnectionTestResult.serverErrorMessage`），便于用户自行排查 `Invalid AppId`、应用审核状态或网络连通性问题 |

### 3.3 空凭据短路与界面引导

- 当当前有效凭据为空时，`DanmakuClient.get`（`lib/request/clients/danmaku_client.dart`）会在发出 HTTP 请求前直接短路并抛出 `DandanCredentialsMissingException`，不会向 `api.dandanplay.net` 发送空的 `X-AppId` 或无效签名。
- 播放器与弹幕面板捕获该状态后，统一向用户展示引导文案（常量 `dandanCredentialsMissingMessage`）：
  > `未配置弹弹play凭据，弹幕不可用。前往 设置 → 弹幕服务凭据 填写，或在弹弹play开发者中心申请`
- 提示界面同时提供直达 `/settings/dandan-credentials` 设置页的快捷跳转按钮，配置完成后返回即可重新拉取弹幕。

---

## 4. 存储与备份策略

### 4.1 独立存储键与设置分组

定义位于 `lib/services/storage/settings_keys.dart`：

| 常量 | 存储键名 | 默认值 | 所属分组 |
| --- | --- | --- | --- |
| `SettingsKeys.dandanAppId` | `'dandanAppId'` | `''` | `SettingGroup.dandan` |
| `SettingsKeys.dandanAppSecret` | `'dandanAppSecret'` | `''` | `SettingGroup.dandan` |

两个键隶属于独立的 `SettingGroup.dandan` 分组，不归入 `SettingGroup.player` 或 `SettingGroup.danmaku`。因此：

- 执行「恢复默认播放设置」（`GStorage.resetPlayerSettings()`）**不会**清空弹弹play 凭据；
- 执行「恢复默认弹幕设置」（`GStorage.resetDanmakuSettings()`）**不会**清空弹弹play 凭据。

### 4.2 备份与恢复安全策略

`SettingsKeys.dandanAppId.name` 与 `SettingsKeys.dandanAppSecret.name` 均已加入 `BackupSchema.sensitiveSettingKeys`（`lib/services/backup/backup_models.dart`）：

- **普通备份（默认）**：导出 `sections.settings` 时会自动过滤全部 `sensitiveSettingKeys`，绝不会将 `dandanAppId` 或 `dandanAppSecret` 以明文写入普通备份文件或未加密配置段。
- **加密备份**：启用「包含加密敏感凭据」并设置备份密码时，`BackupService` 将所有非空敏感凭据通过 `BackupCrypto.encryptJson`（认证对称加密，算法标识 `PBKDF2-HMAC-SHA256+HMAC-SHA256-CTR-ETM`：PBKDF2-HMAC-SHA256 密钥派生 + HMAC-SHA256-CTR 流加密 + Encrypt-then-MAC 完整性校验）封装至备份 JSON 的 `encryptedSecrets` 字段中；恢复前自动本地快照同样以本地私钥加密保存，绝不落盘明文。
- **带密码恢复**：恢复备份时选择解密敏感凭据并输入正确密码，`BackupService` 会先在修改任何本地存储前完成密文校验与解密，校验通过后写入 Hive 并 `flushSettings()`，弹弹play 凭据随即自动还原生效。

---

## 5. 凭据读取优先级

凭据解析统一由 `resolveDandanCredentials()`（`lib/utils/dandan_credentials.dart`）完成，优先级如下：

```text
运行时设置（Hive）  >  编译期 --dart-define（DANDANAPI_APPID / DANDANAPI_KEY）  >  空（DandanCredentials.empty）
```

具体规则：

1. **来源标识**：解析结果 `DandanCredentials.source` 明确标注来源为 `DandanCredentialsSource.runtime`、`DandanCredentialsSource.compileTime` 或 `DandanCredentialsSource.none`。
2. **成对校验，绝不混用**：
   - 仅当运行时 `dandanAppId` 与 `dandanAppSecret` 经 `.trim()` 后**同时非空**时，采用运行时凭据；
   - 若运行时只填写了其中一项，**绝不会**把运行时 `AppId` 与编译期 `AppSecret` 拼在一起使用（反之亦然），而是回退检查编译期 `DANDANAPI_APPID` 与 `DANDANAPI_KEY` 是否成对非空；
   - 若编译期亦未成对配置，则返回 `DandanCredentials.empty`。
3. **自动去首尾空白**：读取（`resolveDandanCredentials` / `readRuntimeDandanCredentials`）、保存（`saveRuntimeDandanCredentials`）、签名计算（`generateDandanSignature`）及连接测试（`DanmakuClient.testConnection`）均自动执行 `.trim()`。
4. **编译期注入参考**（供自定义 CI 构建使用）：

```bash
flutter build apk --release \
  --dart-define=DANDANAPI_APPID=<your_app_id> \
  --dart-define=DANDANAPI_KEY=<your_app_secret>
```

---

## 6. 签名算法说明与独立验证测试向量

### 6.1 请求头规范

`DanmakuClient._buildSignedHeaders`（`lib/request/clients/danmaku_client.dart`）在每次向弹弹play v2 接口发起请求时附加以下认证头：

| Header | 说明 |
| --- | --- |
| `X-Auth` | 固定为 `1` |
| `X-AppId` | 当前生效的 `AppId`（已去除首尾空白） |
| `X-Timestamp` | 当前 UTC Unix 秒级时间戳（`DateTime.now().millisecondsSinceEpoch ~/ 1000`） |
| `X-Signature` | 按下方算法计算得到的 Base64 签名 |

### 6.2 签名算法

实现位于 `generateDandanSignature`（`lib/utils/crypto.dart`）：

```text
X-Signature = Base64(SHA256(UTF8(AppId + Timestamp + Path + AppSecret)))
```

注意事项：

- **`Path` 仅包含相对路径**：取 `Uri.parse(url).path`，**不含**协议、域名以及 `?` 之后的 query 参数。例如：
  - 请求 `https://api.dandanplay.net/api/v2/bangumi/1` → `Path = "/api/v2/bangumi/1"`
  - 请求 `https://api.dandanplay.net/api/v2/search/episodes?anime=xxx&v2=true` → `Path = "/api/v2/search/episodes"`
  - 请求 `https://api.dandanplay.net/api/v2/comment/123450001?withRelated=true&chConvert=0` → `Path = "/api/v2/comment/123450001"`
- **`Timestamp`** 以十进制无符号整数字符串形式拼接（UTC Unix 秒）。
- **`SHA256`** 输出原始 32 字节摘要（非 hex 字符串），再对该 32 字节执行标准 **`Base64`** 编码得到 `X-Signature`。

### 6.3 独立验证测试向量

以下 3 组测试向量已通过独立 SHA-256 + Base64 实现复算校验，可用于回归验证 `generateDandanSignature` 的跨平台一致性：

| # | `appId` | `appSecret` | `timestamp` | `path` | 待摘要拼接串（UTF-8） | SHA-256（hex） | `X-Signature`（Base64） |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | `test_app_id` | `test_app_secret` | `1700000000` | `/api/v2/bangumi/1` | `test_app_id1700000000/api/v2/bangumi/1test_app_secret` | `00df80dc6346f3ca5b3f097de8e097f76a2516b29b142bc031617c30e6bcc99a` | `AN+A3GNG88pbPwl96OCX92olFrKbFCvAMWF8MOa8yZo=` |
| 2 | `kazumi_demo` | `s3cr3t!key#2026` | `1735689600` | `/api/v2/search/episodes` | `kazumi_demo1735689600/api/v2/search/episodess3cr3t!key#2026` | `5ce0c14426a717ecd8492a7785dd4b05362e11f24e2301b8a244a98a012010e0` | `XODBRCanF+zYSSp3hd1LBTYuEfJOIwG4okSpigEgEOA=` |
| 3 | `demo123` | `abcdef0123456789` | `1700000123` | `/api/v2/comment/123450001` | `demo1231700000123/api/v2/comment/123450001abcdef0123456789` | `d910f0aab568c3ba62c3a660fb76dbf0d3397093ce4c2a287d28b1455e5fecaa` | `2RDwqrVow7piw6Zg+3bb8NM5cJPOTCoofSixRV5f7Ko=` |

---

## 7. 关联源码索引

- 凭据解析与持久化：`lib/utils/dandan_credentials.dart`
- 签名算法实现：`lib/utils/crypto.dart`（`generateDandanSignature`）
- 弹幕请求客户端与连接测试：`lib/request/clients/danmaku_client.dart`（`DandanCredentialsMissingException`、`DandanConnectionTestResult`、`DanmakuClient`）、`lib/request/apis/danmaku_api.dart`
- 独立存储键与分组：`lib/services/storage/settings_keys.dart`（`SettingGroup.dandan`、`SettingsKeys.dandanAppId`、`SettingsKeys.dandanAppSecret`）、`lib/services/storage/storage.dart`
- 备份加密与敏感凭据白名单：`lib/services/backup/backup_models.dart`（`BackupSchema.sensitiveSettingKeys`）、`lib/services/backup/backup_service.dart`、`lib/services/backup/backup_crypto.dart`
