# Kazumi 自建更新源自动更新文档（Auto Update）

> 适用对象：Kazumi 自建分支（当前包名 `com.predidit.kazumi.selfuse`，Flutter `3.50.1`）。

从 Android 2.9.11（旧包名 `com.predidit.kazumi`）迁移时，系统会将新包作为独立应用安装。先在旧版进入「设置 → 其他 → 备份与恢复 → 导出配置备份」，将 JSON 保存到两版均可访问的位置。安装并打开「Kazumi 自用版」，在同一设置入口选择「从备份文件恢复」。如导出时勾选了敏感凭据，恢复时需要原备份密码。离线下载、私有缓存和系统存储授权需单独处理。确认恢复完成后，再决定是否卸载旧版。
> 核心原则：**零 GitHub Releases 依赖**、**零新增 `pubspec.yaml` 依赖**、**零 Hive `TypeAdapter` 变更**、**禁止静默安装**。更新清单 `update.json` 与 APK 均存放于自建目录 `<release-dir>\`，通过 HTTP 在局域网（LAN）与 Tailscale 私有网络提供服务。

---

## 目录

1. [概述与平台行为差异](#1-概述与平台行为差异)
2. [更新源清单格式（`update.json`）](#2-更新源清单格式updatejson)
3. [多源探测规则与网络策略](#3-多源探测规则与网络策略)
4. [检查频率与 Wi-Fi 策略](#4-检查频率与-wi-fi-策略)
5. [断点续传、取消与安全校验](#5-断点续传取消与安全校验)
6. [Android 权限与安装机制](#6-android-权限与安装机制)
7. [回滚方式与紧急停推](#7-回滚方式与紧急停推)
8. [常见故障排查](#8-常见故障排查)

---

## 1. 概述与平台行为差异

Kazumi 自建自动更新系统采用「静态清单 + 多源优先探测 + 原生系统安装器」的轻量闭环设计，复用项目既有依赖（`dart:io`、`crypto`、`connectivity_plus`、`path_provider`、`dio`、`url_launcher`），不依赖任何外部托管平台或第三方分发服务。

### 1.1 跨平台行为对比

| 平台 | 支持能力 | 具体流程 |
|---|---|---|
| **Android** | **完整应用内更新闭环** | 顺序探测更新源 → 校验清单与版本号 → 弹窗展示更新日志并由用户确认 → 断点续传下载至私有缓存目录 → 流式 SHA-256 强制校验 → 校验 Android 8+ 未知来源安装权限（未授权则引导授权并自动续接）→ 通过独立 `UpdateFileProvider` + `ACTION_VIEW` 调起系统安装器 |
| **Windows 桌面端**（及其他桌面平台） | **检查版本 + 提示 + 打开下载页** | 顺序探测更新源 → 校验清单与版本号 → 弹窗提示发现新版本与更新日志 → 用户点击「打开下载页」后调用系统浏览器打开 `downloadPageUrl`（留空则打开清单所在目录），**不尝试应用内自动下载或静默安装** |

### 1.2 安全底线：严禁静默安装

- **所有平台均不允许任何形式的自动静默安装或无感知替换**。
- 发现新版本后仅以弹窗提示用户；下载动作必须由用户主动触发；下载并完成 SHA-256 校验后，仍需由用户点击「立即安装」，并交由 Android 系统安装器（PackageInstaller）完成最终签名核验与安装确认。

---

## 2. 更新源清单格式（`update.json`）

### 2.1 文件部署位置

将清单文件 `update.json` 放置在 `<release-dir>\update.json`，与待分发的 APK 安装包位于**同一目录**并通过 HTTP 对局域网和/或 Tailscale 暴露：

```text
<release-dir>\
├── update.json
├── Kazumi-2.4.7+20407-arm64.apk
└── Kazumi-2.4.8+20408-arm64.apk
```

> **提示**：为了支持断点续传（HTTP `206 Partial Content`），推荐使用支持 `Accept-Ranges` 的轻量静态 HTTP 服务（如 Caddy、Nginx、miniserve、rclone serve http 或 `npx http-server`）。若服务端不支持 `Range` 请求而直接返回 `200 OK`，客户端下载器也能自动兼容并回退为完整覆写下载。

### 2.2 完整示例 JSON

以下示例严格对应 `UpdateManifest`（`lib/services/update/update_manifest.dart`）的数据结构与校验规则：

```json
{
  "schemaVersion": 1,
  "versionName": "2.4.8",
  "buildNumber": 20408,
  "minSupportedVersion": "2.4.0+20400",
  "publishedAt": "2026-12-03T12:00:00+08:00",
  "apkUrl": "Kazumi-2.4.8+20408-arm64.apk",
  "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
  "fileSize": 52428800,
  "changelog": "1. 新增自建更新源自动更新能力\n2. 支持局域网 / Tailscale 多源优先探测与断点续传\n3. 安装前强制执行流式 SHA256 完整性校验",
  "downloadPageUrl": "./"
}
```

### 2.3 字段说明与校验规则

| 字段名 | 类型 | 是否必填 | 校验规则 | 说明 |
|---|---|---|---|---|
| `schemaVersion` | `int` | 可选（默认 `1`） | 必须为整数且仅支持 `1` | 清单格式版本号，便于后续平滑演进；传入不兼容版本将直接拒收并报错 |
| `versionName` | `string` | **必填** | 非空语义版本号，**不可包含 `+buildNumber`**（如 `"2.4.8"` 或 `"2.4.8-beta.1"`） | 展示版本号，对应 `pubspec.yaml` 中 `+` 之前的部分 |
| `buildNumber` | `int` | **必填** | 正整数（`> 0`），如 `20408` | 构建号，对应 `pubspec.yaml` 中 `+` 后的数字（或编译参数 `--build-number`）。**版本比较规则**：当本地与远端均存在 `buildNumber` 时，**`buildNumber` 更大即判定为更新**；否则退化按 `versionName` 数字段逐段比较 |
| `minSupportedVersion` | `string` | **必填** | 合法版本字符串，支持 `"2.4.0"` 或 `"2.4.0+20400"` | 最低支持版本。当本地版本低于该值时，更新弹窗会显示醒目的版本过旧提醒，但**仍由用户点击确认更新，不强制静默安装** |
| `apkUrl` | `string` | **必填** | 相对路径或完整 `http://`/`https://` URL；禁止空白、控制字符、反斜杠 `\`、`file://` 等非法协议以及省略协议的 `//host` | APK 下载路径。**强烈推荐使用相对路径**（如 `"Kazumi-2.4.8+20408-arm64.apk"`），使同一份 `update.json` 在局域网与 Tailscale 下自动解析到当前命中的更新源域名/IP |
| `sha256` | `string` | **必填** | 64 位十六进制 SHA-256 字符串；大小写不敏感，兼容可选 `sha256:` 前缀 | APK 文件完整性校验哈希，下载完成后强制流式比对 |
| `fileSize` | `int` | **必填** | 正整数（`> 0`），单位为字节（Byte） | APK 精确字节大小，用于进度展示与断点续传边界检查 |
| `changelog` | `string` | **必填** | 字符串，支持 `\n` 换行 | 本次发版的更新说明，展示于更新提示弹窗中 |
| `publishedAt` | `string` | 可选（默认 `""`） | 字符串，推荐 ISO-8601 格式（如 `"2026-12-03T12:00:00+08:00"`） | 发布时间，用于弹窗元信息展示 |
| `downloadPageUrl` | `string` | 可选 | 相对路径（如 `"./"`）或完整 `http://`/`https://` URL；校验规则同 `apkUrl` | Windows/桌面端点击「打开下载页」时跳转的目标地址；**留空时默认解析为当前命中清单的目录地址**（`manifestUri.resolve('./')`） |

> **版本比较与构建提示**：
> - `AppVersion.compareTo`（`lib/utils/version.dart`）优先比较双方的 `buildNumber`：例如本地 `2.4.7+20407` 遇到远端 `2.4.7+20408` 也会判定为可更新，非常适合同版本号的紧急热修发布。
> - `update.json` 中的 `buildNumber` 应与 `pubspec.yaml` 中 `version: X.Y.Z+BUILD` 的 `BUILD` 一致（Dart 层通过编译期 `appBuildNumber` 读取）；若使用 `flutter build apk --release --split-per-abi` 构建，Gradle 会自动为不同 ABI 派生 `versionCode * 10 + abiCode`，但 `update.json` 仍填写 `pubspec.yaml` 中的基础 `BUILD` 即可。

### 2.4 PowerShell 一键生成脚本示例

可将以下脚本保存为 `<release-dir>\generate-update-manifest.ps1`，每次构建完新 APK 并复制到 `<release-dir>\` 后运行，自动通过 `Get-FileHash -Algorithm SHA256` 和 `(Get-Item ...).Length` 计算真实的 `sha256` 与 `fileSize` 并生成**无 BOM UTF-8** 的 `<release-dir>\update.json`：

```powershell
# <release-dir>\generate-update-manifest.ps1
# 兼容 Windows PowerShell 5.1 与 PowerShell 7+
param(
    [Parameter(Mandatory = $true)]
    [string]$ApkFileName,

    [Parameter(Mandatory = $true)]
    [string]$VersionName,

    [Parameter(Mandatory = $true)]
    [int]$BuildNumber,

    [string]$MinSupportedVersion = "2.4.0+20400",
    [string]$Changelog = "1. 常规修复与体验优化",
    [string]$DownloadPageUrl = "./",
    [string]$ApkDir = "<release-dir>"
)

$ErrorActionPreference = "Stop"

$apkPath = Join-Path $ApkDir $ApkFileName
if (-not (Test-Path -LiteralPath $apkPath -PathType Leaf)) {
    throw "找不到 APK 文件：$apkPath"
}

$fileItem = Get-Item -LiteralPath $apkPath
$sha256 = (Get-FileHash -LiteralPath $apkPath -Algorithm SHA256).Hash.ToLowerInvariant()
$publishedAt = (Get-Date).ToString("yyyy-MM-ddTHH:mm:sszzz")

$manifest = [ordered]@{
    schemaVersion       = 1
    versionName         = $VersionName
    buildNumber         = $BuildNumber
    minSupportedVersion = $MinSupportedVersion
    publishedAt         = $publishedAt
    apkUrl              = $ApkFileName
    sha256              = $sha256
    fileSize            = [int64]$fileItem.Length
    changelog           = $Changelog
    downloadPageUrl     = $DownloadPageUrl
}

$json = $manifest | ConvertTo-Json -Depth 4
$outPath = Join-Path $ApkDir "update.json"

# 使用无 BOM 的 UTF-8 写入，避免 Windows PowerShell 5.1 默认写出 UTF-8 BOM 导致 JSON 解析失败
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($outPath, $json + "`n", $utf8NoBom)

Write-Host "已生成更新清单：$outPath" -ForegroundColor Green
Write-Host "  版本    : $VersionName+$BuildNumber"
Write-Host "  文件大小: $($fileItem.Length) bytes"
Write-Host "  SHA-256 : $sha256"
```

使用示例（在 PowerShell 中执行）：

```powershell
<release-dir>\generate-update-manifest.ps1 `
    -ApkFileName "Kazumi-2.4.8+20408-arm64.apk" `
    -VersionName "2.4.8" `
    -BuildNumber 20408 `
    -MinSupportedVersion "2.4.0+20400" `
    -Changelog "1. 新增自建更新源自动更新能力`n2. 支持局域网 / Tailscale 多源优先探测与断点续传`n3. 安装前强制执行流式 SHA256 完整性校验"
```

---

## 3. 多源探测规则与网络策略

### 3.1 多源优先级配置

进入 App **「设置 → 更新设置 → 更新源配置」**，按优先级从高到低添加多个更新源地址。典型配置示例：

| 优先级 | 适用场景 | 示例配置地址 |
|---|---|---|
| `#1`（最高） | 家庭/办公室局域网直连 | `http://192.168.1.10:8080/update.json`（或目录地址 `http://192.168.1.10:8080`） |
| `#2`（回退） | 户外/跨网 Tailscale 隧道 | `http://100.64.12.34:8080/update.json`（或 `http://my-pc.tailxxxx.ts.net:8080`） |

### 3.2 地址自动补全

- 若输入的是**目录地址**（如 `http://192.168.1.10:8080` 或 `http://192.168.1.10:8080/apk/`），系统会自动补全为对应目录下的 `/update.json`（如 `http://192.168.1.10:8080/update.json`、`http://192.168.1.10:8080/apk/update.json`）。
- 若输入的是以 **`.json` 结尾**的完整清单路径，则直接使用该地址，不再附加后缀。

### 3.3 顺序探测（先通先用）与并发诊断

- **正式检查更新（顺序探测、先通先用）**：
  - 严格按照列表顺序从 `#1` 开始逐个探测，单源默认连接/响应超时为 **3 秒**。
  - 首个返回 `HTTP 200` 且通过 `UpdateManifest` 完整 JSON 校验的更新源立即命中并返回，**不再请求后续低优先级源**。
  - 这保证了设备在局域网环境时优先命中高速局域网源，离家后局域网源快速超时（≤ 3 秒）并自动无缝回退到 Tailscale 源；同时因为 `apkUrl` 使用相对路径，后续 APK 下载也将直接从命中的最优源拉取。
- **设置页「探测更新源」（并发诊断）**：
  - 在「设置 → 更新设置」中点击「探测更新源」时，客户端会**并发**测试全部候选源，分别展示每个源的连通状态、响应延迟与远端版本号，方便排查防火墙、端口或清单格式错误，并据此调整源优先级。

### 3.4 内网与 Tailscale 代理直连绕过

更新模块通过专用 HTTP 客户端构造器（`lib/services/update/update_http_client.dart` 中的 `createUpdateHttpClient` / `shouldBypassUpdateProxy` / `isUpdatePrivateOrLoopbackHost`）对私有地址与 Tailscale 域名自动强制走 `DIRECT` 直连，彻底避免应用内代理或系统代理（如 Clash / Mihomo 的 `127.0.0.1:7890`）错误劫持局域网/Tailscale 更新流量：

| 类别 | 自动直连绕过规则（`DIRECT`） |
|---|---|
| **IPv4 私网与回环** | `192.168.0.0/16`、`10.0.0.0/8`、`172.16.0.0/12`、`127.0.0.0/8`、`169.254.0.0/16`（链路本地） |
| **Tailscale IPv4** | `100.64.0.0/10`（RFC 6598 CGNAT，`100.64.0.0` – `100.127.255.255`） |
| **IPv6 私网 / Tailscale** | `::1`（回环）、`fc00::/7`（ULA，覆盖 Tailscale `fd7a:115c:a1e0::/48`）、`fe80::/10`（链路本地），以及映射到上述私网 IPv4 的 `::ffff:a.b.c.d` |
| **本地与 MagicDNS 域名** | `localhost`、`*.localhost`、`*.local`、`*.lan`、`*.ts.net` |

对于上述范围之外的公网更新源，客户端自动遵循应用代理设置、Windows 系统代理或环境变量代理；且即使公网地址发生 HTTP 重定向指向内网/Tailscale 地址，重定向目标也会动态走 `DIRECT`。

---

## 4. 检查频率与 Wi-Fi 策略

### 4.1 自动检查与手动检查

- **启动时自动检查**：
  - 默认**开启**（`SettingsKeys.autoUpdate = true`）。
  - App 启动完成后延迟 **`500ms`**（`startupUpdateCheckDelay`，`lib/services/update/startup_update_check.dart`）异步触发，不阻塞首页渲染与首屏交互。
  - 若尚未配置任何更新源，启动自动检查会**静默跳过**，不弹窗也不打扰用户。
- **仅 Wi-Fi 检查**：
  - 默认**开启**（`SettingsKeys.autoUpdateWifiOnly = true`），仅在 Wi-Fi 或有线网络（Ethernet）下执行启动自动检查。
  - **Android + Tailscale VPN 场景兼容**：Android 同时开启 Wi-Fi 与 Tailscale VPN 时，系统网络状态为 `[wifi, vpn]`，客户端正确识别其中包含 Wi-Fi 并允许检查；若处于移动数据 + Tailscale VPN 状态 `[mobile, vpn]`，则判定为非 Wi-Fi 并自动跳过启动检查，防止后台消耗移动流量。
- **手动检查**：
  - 在 **「设置 → 更新设置」** 或 **「设置 → 关于」** 点击「检查更新」时，**不受「仅 Wi-Fi 检查」开关限制**，可在移动网络 + Tailscale 下按需立即检查并下载。

### 4.2 独立存储键清单

本次新增的 6 个设置键全部归属于 `SettingGroup.update`（定义于 `lib/services/storage/settings_keys.dart`），与既有设置及业务数据完全隔离，不改动任何 Hive `TypeAdapter`：

| 存储键（`SettingsKeys`） | 类型 | 默认值 | 说明 |
|---|---|---|---|
| `updateManifestUrls` | `String` | `""` | 用户配置的多更新源列表（按优先级保存） |
| `updateActiveSourceUrl` | `String` | `""` | 最近一次成功命中的有效更新源地址 |
| `autoUpdateWifiOnly` | `bool` | `true` | 启动自动检查是否仅限 Wi-Fi / 有线网络 |
| `lastUpdateCheckAt` | `int` | `0` | 最近一次检查更新的 Unix 毫秒时间戳 |
| `lastUpdateCheckStatus` | `String` | `""` | 最近一次检查的状态标识（如成功/失败/跳过） |
| `lastUpdateCheckResult` | `String` | `""` | 最近一次检查的结果摘要文案 |

> 既有的 `SettingsKeys.autoUpdate`（默认 `true`，控制启动时自动检查应用更新）与 `SettingsKeys.checkPluginUpdateOnStartup`（默认 `true`，控制启动时检查规则更新）保持原有语义不变。

---

## 5. 断点续传、取消与安全校验

核心实现位于 `lib/services/update/update_downloader.dart` 与 `lib/utils/crypto.dart`。

### 5.1 私有缓存路径与防跨版本污染

- APK 均下载至应用私有缓存目录下的 `<cacheDir>/updates/`，临时文件命名为 `<target>.part`。
- 目标文件名同时包含**版本号**与清单 **`sha256` 前 8 位**，彻底隔离不同版本或同版本号重新构建产物的 `.part` 文件，防止跨版本续传拼接导致文件损坏。
- 发起新版本下载时，自动调用 `cleanupStaleUpdateFiles` 清理 `<cacheDir>/updates/` 中不再需要的旧 `.apk` 与 `.part` 残留，避免长期占用存储空间。
- **本地完整缓存复用**：若目标路径已存在同名 `.apk` 文件，下载器会先对其执行流式 SHA-256 校验；校验通过则直接复用该安装包并清理多余 `.part`，无需重复消耗流量。

### 5.2 断点续传与低速长连接适配

1. **HTTP `Range` 续传**：检测到未完成的 `.part` 文件（且长度小于 `fileSize`）时，自动携带 `Range: bytes=<已下载字节>-` 发起续传请求（并关闭 `HttpClient.autoUncompress` 以确保字节偏移准确）。
2. **多状态码容错处理**：
   - `206 Partial Content`：解析响应头 `Content-Range` 并严格核对起始偏移是否等于本地已下载字节；匹配则以追加模式（`FileMode.append`）续写，不匹配则自动清理 `.part` 后从 `0` 重试一次。
   - `200 OK`：服务端不支持 `Range` 断点续传时，自动切换为覆写模式（`FileMode.write`）从 `0` 重新写入。
   - `416 Range Not Satisfiable`：本地偏移越界或服务端文件变更时，自动删除 `.part` 并从 `0` 重新下载一次。
   - 若本地 `.part` 字节数已大于 `fileSize`，直接删除并从 `0` 重下；若恰好等于 `fileSize`，跳过网络传输直接进入 SHA-256 校验。
3. **空闲超时而非总时长超时**：连接超时默认 **15 秒**，数据传输阶段采用**单次读取空闲超时（45 秒）**——每收到一个数据块即重置空闲计时器，不限制整体下载总耗时，完美适配 Tailscale DERP 中继或低速网络下的大文件长连接下载。
4. **流式背压刷盘**：每累积写入 `512 KiB` 即暂停流并 `flush()` 落盘后再恢复读取，兼顾磁盘写入效率与低内存占用。

### 5.3 安全取消

- 下载过程中用户可随时点击「取消」按钮。
- 取消触发后立即中止底层 HTTP 请求，并执行安全的 `sink.flush()` 与 `sink.close()`，**保留已落盘的 `.part` 进度**；用户下次点击更新同一版本时可无缝断点续传。

### 5.4 强制流式 SHA-256 完整性校验

- 传输完成后，调用 `calculateFileHash`（`sha256.bind(file.openRead()).first`）以**流式分块**方式计算整包 SHA-256（不会将整个 APK 读入内存）。
- 校验通过后才将 `.part` 原子重命名为最终 `.apk` 文件并进入安装确认流程。
- 若实际哈希与清单 `sha256` **不匹配**：**立即删除 `.part` 与目标文件，抛出 `UpdateIntegrityException` 并向用户报错，绝对禁止安装**。

### 5.5 架构决策：为何不额外引入清单非对称签名校验

本更新系统有意**不引入**额外的清单非对称签名（如 Ed25519 / RSA 公钥验签）第三方加密依赖，基于以下安全模型与工程权衡：

1. **Android 系统级 APK 证书强制校验**：同一包名覆盖升级时，Android PackageInstaller 会校验新 APK 与已安装应用的签名兼容性。首次迁移到新包名属于新安装，系统不会用旧应用的签名验证新应用。
2. **强制流式 SHA-256 校验**：确保下载包未被传输截断、断点续传拼接错位或中间缓存污染。
3. **私有网络与加密隧道边界**：自建更新源面向个人局域网或 Tailscale（底层由 WireGuard 提供端到端加密与节点身份认证），而非开放公网匿名镜像。
4. **人工确认 + 零依赖开销**：严禁静默安装，结合上述多层校验已形成完整的完整性与防篡改闭环，同时保持 `pubspec.yaml` **零新增第三方依赖**与 **0 字节包体积增长**。

---

## 6. Android 权限与安装机制

### 6.1 独立 `UpdateFileProvider`（防插件冲突）

为避免与项目中已引入的 `open_filex`、`image_picker` 等第三方插件自带的 `FileProvider` 发生 Manifest 合并冲突或路径暴露范围扩大，本模块定义了独立的 FileProvider：

- **类实现**：`android/app/src/main/kotlin/com/example/kazumi/UpdateFileProvider.kt`（继承 `androidx.core.content.FileProvider`）。
- **Manifest 声明**（`android/app/src/main/AndroidManifest.xml`）：
  - `android:authorities="${applicationId}.update.fileprovider"`（实际解析为 `com.predidit.kazumi.selfuse.update.fileprovider`）
  - `android:exported="false"`、`android:grantUriPermissions="true"`
- **最小权限路径白名单**（`android/app/src/main/res/xml/update_file_paths.xml`）：仅暴露应用私有缓存目录（`cache-path` 下的 `updates/` 与 `.`），不暴露外部存储或应用数据目录。

### 6.2 调起系统安装器

Flutter 侧通过 `AndroidApkInstaller`（`lib/services/update/android_apk_installer.dart`）经 MethodChannel `com.predidit.kazumi/app_update_installer` 调用原生 `AppUpdateInstallerHandler`（`android/app/src/main/kotlin/com/example/kazumi/AppUpdateInstallerHandler.kt`）：

1. 校验目标 APK 文件存在且具备安装权限。
2. 通过 `FileProvider.getUriForFile` 生成临时 `content://` URI。
3. 构造 `Intent(Intent.ACTION_VIEW)`，设置 MIME 类型 `application/vnd.android.package-archive`，附加 `FLAG_ACTIVITY_NEW_TASK` 与 `FLAG_GRANT_READ_URI_PERMISSION`（并对系统可见安装器做 best-effort 显式 `grantUriPermission`），随后启动系统安装器界面。

### 6.3 Android 8+（API 26+）未知来源安装权限引导

- `AndroidManifest.xml` 已声明 `<uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES" />`。
- 当用户点击「立即安装」时：
  1. 先调用 `PackageManager.canRequestPackageInstalls()` 检测当前授权状态（Android 7.1 及以下默认返回 `true`）。
  2. 若尚未授权，App 弹窗向用户说明需要「允许安装未知应用」权限，确认后跳转至本应用专属的 `Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES`（URI 为 `package:com.predidit.kazumi.selfuse`，由运行时包名生成。若定制 ROM 缺少该 Activity，则回退至 `Settings.ACTION_SECURITY_SETTINGS`）。
  3. 用户授权并返回 Kazumi 后，`MainActivity.onActivityResult`（requestCode `53030`）重新查询 `canRequestPackageInstalls()`（兼容系统设置页即便授权成功也常返回 `RESULT_CANCELED` 的特性），若已通过授权则**自动续接调起系统安装器**，无需用户再次点击。

---

## 7. 回滚方式与紧急停推

### 7.1 服务端回滚（推荐）

将 `<release-dir>\update.json` 恢复为上一个稳定版本的清单内容，并确保对应的稳定版 APK 仍保留在 `<release-dir>\` 中：

- **情况 A：目标设备尚未升级到问题版本**  
  替换 `update.json` 后即刻生效，未升级设备不再收到问题版本推送。
- **情况 B：目标设备已经安装了问题版本**  
  由于 Android 系统安全策略**禁止同包名低 `versionCode` 降级覆盖安装**，仅仅把 `update.json` 改回旧版不会触发已升级设备降级。此时有两种选择：
  1. **构建更高 `buildNumber` 的回退/修复版（无损推荐）**：切回稳定代码提交，将 `pubspec.yaml` 中的 `buildNumber` 递增（例如由 `+20408` 升至 `+20409`），重新构建 APK 并更新 `update.json`，已升级设备即可通过正常覆盖安装无缝恢复且**不丢失任何本地数据**。
  2. **执行客户端手动回滚**：按下方 7.2 节步骤操作。

### 7.2 客户端回滚（Android）

若需要将已升级的 Android 设备直接退回历史低版本 APK，请务必按顺序操作以防数据丢失：

1. **导出本地备份**：打开当前版本 Kazumi，进入 **「设置 → 其他 → 备份与恢复」**，导出本地配置、追番列表、观看历史与播放记忆备份文件并妥善保存。
2. **卸载当前版本**：在系统应用管理中卸载当前的 Kazumi。
3. **重装历史版本并恢复备份**：从 `<release-dir>\` 获取历史稳定版本 APK 手动安装，打开后进入 **「设置 → 其他 → 备份与恢复」** 导入第 1 步导出的备份文件。

### 7.3 紧急停推

- **服务端停推**：删除或重命名 `<release-dir>\update.json`（例如改为 `update.json.disabled`），或暂时停止 `<release-dir>\` 对应的 HTTP 服务。
- **客户端停用**：在 App 中进入 **「设置 → 更新设置」**，关闭 **「启动时检查更新 → 应用更新」**。

---

## 8. 常见故障排查

| 现象 | 常见原因 | 排查与解决方法 |
|---|---|---|
| 探测更新源失败，但手机浏览器可打开同一地址 | 代理软件拦截内网地址，或填写了非标准主机名 | 确认更新源使用私网 IP、`100.64.0.0/10` 或 `*.ts.net` / `*.local` / `*.lan`；若使用了自定义公网域名解析到内网，请检查代理分流规则 |
| 探测报错「更新清单 JSON 解析失败」 | 在 Windows PowerShell 5.1 下直接用 `Set-Content -Encoding UTF8` 写入了 UTF-8 BOM，或 JSON 语法有尾逗号 | 使用本文 2.4 节脚本（`UTF8Encoding($false)` 无 BOM 写入），并检查 `changelog` 中的换行符已转义为 `\n` |
| 报错「`versionName` 不能包含构建号（+）」 | 在 `versionName` 中写成了 `"2.4.8+20408"` | 将 `versionName` 改为 `"2.4.8"`，把 `20408` 单独填入整数类型字段 `buildNumber` |
| 下载完成但提示 SHA-256 校验失败 | 更新了 APK 文件但忘记重新生成 `update.json`；或反代对 `.apk` 启用了压缩/改写 | 重新执行 2.4 节 PowerShell 脚本刷新 `sha256` 与 `fileSize`；确认 HTTP 服务未对 `.apk` 启用透明内容改写 |
| 局域网下载正常，切换 Tailscale 后提示下载失败 | `apkUrl` 写死了局域网绝对地址 `http://192.168.x.x/...` | 将 `apkUrl` 改为相对路径（如 `"Kazumi-2.4.8+20408-arm64.apk"`），使客户端自动拼接到当前命中的 Tailscale 更新源 |
| 安装时系统提示「应用未安装 / 软件包与现有软件包冲突」 | 新旧 APK 签名证书不一致，或目标 APK 的 `versionCode` 低于本机已安装版本 | 确认使用同一签名密钥构建新包，且 `pubspec.yaml` 中 `+` 后的 `buildNumber` 高于当前已安装版本 |
| 启动 App 未自动检查更新 | 未配置更新源、处于移动网络且开启了「仅 Wi-Fi 检查」、或已关闭「启动时检查应用更新」 | 进入「设置 → 更新设置」检查开关与更新源列表，点击「探测更新源」或「检查更新」验证 |
