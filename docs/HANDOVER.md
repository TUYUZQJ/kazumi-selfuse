# Kazumi 自用版 · 交接与维护文档

> 生成时间：2026-12-04 07:05
> 适用工程：`<repo>`（当前版本 `2.8.0+20800`）
> 本文档目的：任何人（包括未来的自己）接手后，能在一天内跑起来、改得动、发得出包。

---

## 一、这是什么

### 1.1 定位

一个 **个人自用的 Kazumi fork**。上游 [Predidit/Kazumi](https://github.com/Predidit/Kazumi) 是基于自定义 XPath 规则的番剧采集播放器（Flutter）。我们在上游基础上加了：

- 本地视频播放
- Jellyfin 媒体服务器接入
- 本地漫画 / CBZ 阅读器
- Komga / Kavita 漫画服务器接入
- NeoSekai 在线内容源（漫画/小说/音声）
- 自建自动更新（不依赖 GitHub Releases）
- 可选的界面特性开关、手势、音量增强等

**它只服务一台手机**（Xiaomi 17 Pro Max，Android 16 / HyperOS 3）。不为上架、不为分发、不追上游大版本。

### 1.2 与上游的关系（法务要求，别忽略）

- 上游仓库：`https://github.com/Predidit/Kazumi`
- 许可：**GPL-3.0**。我们分发 APK 就**必须**提供同样许可的源码，并保留原作者版权声明。
- 因此：**如果要建仓库托管，仓库必须 public，LICENSE 不能改、不能删。**

### 1.3 当前状态一句话

```
532 个 dart 文件 / 14.5 万行，44 个测试文件 / 568 条用例，
APK 32.44 MB（arm64），已发布 2.8.0，手机可自动更新。
```

---

## 二、环境与路径

### 2.1 盘符约定（这台机器的规矩）

| 路径 | 用途 |
|---|---|
| `<repo>` | 工程源码（**唯一工作副本**） |
| `<repo>-2715` 等 | 上游 PR 预览用的临时 checkout（可删） |
| `<release-dir>` | 所有发布产物 + `update.json` + 8899 静态服务器根目录 |
| `<tools-dir>` | 临时脚本、日志、截图、任务书（brief） |
| `<cache-dir>\gradle` / `<cache-dir>\pub` | Gradle / Pub 缓存（环境变量指过来） |
| `<tools-dir>\flutter` | Flutter SDK |
| `<tools-dir>\jdk21` | JDK 21 |
| `<tools-dir>\android-sdk` | Android SDK（aapt2 在 build-tools/35.0.0） |
| `<tools-dir>\danmu_api` | 自建弹幕服务源码 |
| `<media-dir>\剧集` / `<media-dir>\电影` | Jellyfin 媒体库 |
| `<proxy-dir>\FlClash\FlClash.exe` | 代理客户端（注意它会干扰 Tailscale，见 §9.4） |

### 2.2 工具链版本

```
Flutter 3.50.1（<tools-dir>\flutter）
Dart 随 Flutter
JDK 21.0.12.1+1
Android SDK：compileSdk 36 / minSdk 24 / targetSdk 36
Gradle 8.x（wrapper 走 <cache-dir>\gradle）
Node 26.x（danmu_api 用）
Python 3.13（C:\Users\<user>\AppData\Local\Programs\Python\Python313）
```

### 2.3 必须设置的环境变量

```powershell
$env:JAVA_HOME='<tools-dir>\jdk21\jdk-21.0.12.1+1'
$env:ANDROID_HOME='<tools-dir>\android-sdk'
$env:ANDROID_SDK_ROOT='<tools-dir>\android-sdk'
$env:GRADLE_USER_HOME='<cache-dir>\gradle'
$env:PUB_CACHE='<cache-dir>\pub'
$env:PUB_HOSTED_URL='https://pub.flutter-io.cn'
$env:FLUTTER_STORAGE_BASE_URL='https://storage.flutter-io.cn'
$env:HTTPS_PROXY='http://127.0.0.1:7890'   # 只在拉依赖/访问境外时用
$env:HTTP_PROXY='http://127.0.0.1:7890'
```

> 缺 `GRADLE_USER_HOME` 会重新下载 Gradle；缺镜像变量在国内会卡在 pub 拉包。

---

## 三、架构地图

`lib/` 分 13 个一级目录，按"改什么去哪找"组织：

| 目录 | 文件数 | 职责 | 你要改界面时的入口 |
|---|---|---|---|
| `lib/pages/` | 235 | 全部页面与页面级 controller | ✅ 大部分 UI 改动在这 |
| `lib/services/` | 111 | 业务服务（播放器、网络、插件、更新、存储、同步、备份…） | 改行为逻辑 |
| `lib/modules/` | 54 | 纯数据模型 + MobX store（无 UI） | 改数据结构 |
| `lib/bean/` | 50 | 可复用组件（widget/card/settings/dialog/appbar） | 改通用控件 |
| `lib/utils/` | 26 | 无状态工具（m3u8 解析、限流、音频滤镜…） | 加纯函数 |
| `lib/request/` | 19 | HTTP 层（dio factory / ECH / 错误映射 / clients / apis） | 改请求/域名 |
| `lib/repositories/` | 10 | 持久化仓储（历史、收藏、弹幕、播放记忆…） | 改读写 |
| `lib/webview/` | 10 | WebView 平台分片 + 验证码 | 极少动 |
| `lib/bbcode/` | 6 | Bangumi BBCode 渲染（ANTLR4 生成） | 别动 |
| `lib/plugins/` | 5 | 规则插件模型与控制器 | 改规则引擎 |

`lib/pages/` 内部按功能分了 23 个子目录，改动最多的几个：

```
player(45)  settings(38)  info(14)  video(14)  manga(13)
neosekai(12)  manga_server(10)  plugin_editor(10)  collect(9)  search(8)
library(5)  local(3)  menu(2)
```

### 3.1 我们新增的核心模块（相对上游）

| 模块 | 关键文件 | 说明 |
|---|---|---|
| 本地播放 | `lib/pages/local/`、`lib/services/local/` | 本地视频 + 文件选择 |
| Jellyfin | `lib/pages/jellyfin/`、`lib/services/jellyfin/`、`lib/modules/jellyfin/` | 5 文件服务层：service/probe/network_utils/exception/playback_reporter |
| 本地漫画 | `lib/pages/manga/`、`lib/services/manga/`、`lib/modules/manga/` | 三种阅读模式、CBZ/ZIP |
| 漫画服务器 | `lib/pages/manga_server/`、`lib/services/manga_server/` | Komga / Kavita |
| NeoSekai 源 | `lib/pages/neosekai/`、`lib/services/neosekai/`、`lib/modules/neosekai/` | 漫画/小说/音声 |
| 自动更新 | `lib/services/update/` | 自建清单 + 多源探测 + SHA256 |
| 备份恢复 | `lib/services/backup/` | JSON 导出导入、敏感项加密 |
| 音量增强 | `lib/utils/audio_boost.dart` | mpv `af` 滤镜四档 |
| 弹幕服务地址 | `lib/utils/danmaku_server.dart` | 官方 / 自建 danmu_api |
| 界面特性开关 | `lib/services/storage/feature_flags.dart` + `settings_keys.dart` | 5 个 `featureXxx` |

---

## 四、功能清单（按版本）

| 版本 | 日期 | 新增 |
|---|---|---|
| v2 | 12-02 | 布局调优、性能清理 |
| v3 | 12-02 | 搜索镜像修复（第一次，方向错了） |
| v4 | 12-02 | 底部导航加「媒体库」Tab + 拖拽排序 |
| v5 | 12-02 | 播放体验：字幕贴底记忆、音轨记忆、解码切换 |
| v6 | 12-02 | 音轨「原声优先」自动选择 |
| v7 | 12-02 | 搜索对齐上游 PR #2775（免签名镜像降级） |
| v8 | 12-03 | 5 个可选界面特性（新首页/胶囊标题栏/精简 HUD/波浪进度条/沉浸栏） |
| v9 | 12-03 | 独立审查后修复 3 个阻断缺陷（HUD 热切崩溃、进度条空转、导航死锁） |
| v10 | 12-03 | 起播预缓冲 + 备份恢复 + 弹幕源记忆 |
| 2.4.8 | 12-03 | **自建自动更新**（清单 + 断点续传 + SHA256 + 系统安装器） |
| 2.4.9 | 12-03 | **本地漫画阅读器**（文件夹/CBZ、三种模式、±3 页预加载） |
| 2.5.0 | 12-03 | **Komga / Kavita 漫画服务器**（多地址探测、自签证书开关） |
| 2.6.0 | 12-03 | **NeoSekai 内容源**（漫画/小说/音声 + 全局搜索切换） |
| 2.6.1 | 12-03 | 双击快进/快退 + 双指点击截图 + **设置页全局搜索** |
| 2.7.0 | 12-04 | 修复 NeoSekai 返回后底栏失灵；弹幕服务地址可配；Jellyfin 超时放宽 |
| 2.7.1 | 12-04 | Jellyfin **局域网优先**（不再优��使用慢速 Tailscale 缓存） |
| 2.7.2 | 12-04 | 修复「弹幕服务地址」页 Route not found |
| **2.8.0** | 12-04 | **音量增强四档** + 播放卡顿治理（cache-secs 36000→90s、demuxer 1500MB→256MB） |

---

## 五、完整发布记录（可用于校验/回滚）

| 文件 | 大小 | SHA256 |
|---|---|---|
| `Kazumi-2.4.8+20408-arm64.apk` | 31.64 MB | `e8a13827436ebfdd0369595561f03e90294109981038e24cf7d845a8ebfd6847` |
| `Kazumi-2.4.9+20409-arm64.apk` | 31.95 MB | `564a662d7e81b5109f63b84f479f48ec688813e83a74801b5ba706d6d2c7df8c` |
| `Kazumi-2.5.0+20500-arm64.apk` | 32.09 MB | `3ddba5fda5ba031b4074e9cf692e38a8f92363bdc9f7ca4be6423b2a694e8d80` |
| `Kazumi-2.6.0+20600-arm64.apk` | 32.37 MB | `b3f072a07c93e479d87d46e9c5c17ae46ee24cbbc656362ec2f2040e2a3b0bf6` |
| `Kazumi-2.6.1+20601-arm64.apk` | 32.41 MB | `c8e15d7a0b66c7246d1d4c47f1f2faf642087fd321cb7d2ca4adc2bbf050cebe` |
| `Kazumi-2.7.0+20700-arm64.apk` | 32.43 MB | `21a1fbbf69152e900fa66d2b98b8d799f096d7abdbcbdf1711cd99611abeb938` |
| `Kazumi-2.7.1+20701-arm64.apk` | 32.43 MB | `0fcb7ae5a7aa51c2ac60e5d8ad3783f77151dff855b01fa296032ce1772d4f22` |
| `Kazumi-2.7.2+20702-arm64.apk` | 32.43 MB | `ed705a8e2419a417d21be8462ea2a088874633d126f3eb764f043dc445a454e2` |
| **`Kazumi-2.8.0+20800-arm64.apk`** | **32.44 MB** | **`0dfa9444739d791198297e5dd5ddc1ad8040e23c44432011b443f42821763d96`** |

早期 v2–v10 归档（命名不规范，仅留痕）：`<release-dir>\Kazumi-release-v*.apk`。

---

## 六、上游来源与移植记录

### 6.1 基线

```
remote : https://github.com/Predidit/Kazumi.git（唯一 remote）
基线   : 66caffa212ef152f6420c869bca9aaefc17c3b3c
         "fix(storage): resolve MSIX app data through the physical LocalCache path"
浅克隆 : .git/shallow 存在（depth=1，git log 只有 1 条）
现状   : 全部 fork 改造都在工作区未提交（187 个文件改动）
```

> ⚠️ **这是一份"脏"工作区**：没有任何 commit 记录我们的改动。想做版本管理必须先提交（见 §14）。

### 6.2 移植的上游 PR

| PR | 功能 | 我们移植的东西 | 主要文件 |
|---|---|---|---|
| **#2715** | 新发现页 | `DiscoveryHomeView`（深夜蓝配色、6 分类胶囊、本周焦点、横向流、更多发现网格） | `pages/popular/discovery_home_view.dart`(新)、`popular_controller.dart` |
| **#2924** | 胶囊样式 | `CapsuleAppBar`、浮动胶囊底栏 + NavigationRail、5 个 Tab 页适配 | `bean/appbar/sys_app_bar.dart`、`menu.dart` |
| **#2916** | 精简播放提示 | 亮度/音量 HUD → 160×50 进度条；倍速 HUD → 94×32 胶囊 | `pages/player/player_adjustment_hud.dart` |
| **#2819** | 波浪进度条 | `WavyProgressIndicator` + 静止停帧（`animate` 参数） | `bean/widget/wavy_progress_indicator.dart`(新) |
| **#2495** | 沉浸式标题栏（Android 16） | `caption_bar` MethodChannel + API≥35 守卫 | `MainActivity.kt`、`services/platform/android_caption_bar.dart`(新) |
| **#2775** | 搜索降级修复 | 免签名镜像 `api.bgmapi.com`、连接层失败降级、空结果与失败区分 | `request/clients/bangumi_client.dart`、`search_controller.dart` |

参考但未采用的：**#2925**（预缓冲 180s 太重，我们自研轻量版）、**#2445**（备份用二进制 .hive，我们改 JSON）、**#2709**（集号偏移）。

### 6.3 本地 vendor 与补丁

| 包 | 原因 | 补丁位置 |
|---|---|---|
| `third_party/ech_http` 0.2.4 | **MSVC 编译 195KB CA 字符串报 C2026（单字面量上限 16380）** | `src/CMakeLists.txt` 把 PEM 切成 8000 字符一段的相邻 raw string literal |

`pubspec.yaml` 的 `dependency_overrides` **只有这 1 条**。

---

## 七、自建服务（都跑在这台电脑上）

| 服务 | 端口 | 监听 | 启动方式 | 凭据 |
|---|---|---|---|---|
| **Jellyfin** | 8096 | `0.0.0.0` | 系统服务，开机自启 | 管理员 `<user>` / 手机账号 `phone`（见 §15 密钥表） |
| **danmu_api**（弹幕） | 9321 | `::`（v6 通配） | **计划任务 `DanmuAPI`（登录时启动）** | token `<YOUR_DANMU_TOKEN>` |
| APK 下载服务器 | 8899 | `0.0.0.0` | `python <tools-dir>\serve_apk.py 8899`（手工/需要时起） | 无 |
| DSH Web（本会话 GUI） | 49803 | `127.0.0.1` | DSH 自带 | — |

**danmu_api 管理脚本**：`<tools-dir>\danmu.ps1 -Action start|stop|status|log`

**防火墙规则**（都在"入站、TCP、允许"）：
- `Jellyfin-HTTP-8096`：`192.168.0.0/16`、`100.64.0.0/10`、内网段
- `DanmuAPI-9321`：`192.168.0.0/16`、`100.64.0.0/10`
- `APK-HTTP-8899`（若存在）：同上

**地址速查**：

```
局域网   192.168.1.10       Tailscale  100.x.x.x
Jellyfin http://192.168.1.10:8096      http://100.x.x.x:8096
弹幕    http://192.168.1.10:9321      http://100.x.x.x:9321
APK     http://192.168.1.10:8899      http://100.x.x.x:8899
手机    100.x.x.x（xiaomi-17-pro-max）
```

---

## 八、构建与发布流程

### 8.1 标准六步（每次改动后照做）

```powershell
# 0. 设定环境变量（见 §2.3）

# 1. 改代码

# 2. 静态检查（必须 0 error / 0 warning）
cd <repo>
& <tools-dir>\flutter\bin\flutter.bat analyze --no-pub

# 3. 全量测试（必须 0 failed；目前有已知卡死问题，见 §10）
& <tools-dir>\flutter\bin\flutter.bat test

# 4. 升版本号（pubspec.yaml 的 version:）
#    versionName 与 buildNumber 同时加一，例如 2.8.0+20800 → 2.8.1+20801
#    ⚠️ 手机端靠 buildNumber 判断"有新版"，不改就收不到更新

# 5. 构建
& <tools-dir>\flutter\bin\flutter.bat build apk --release --target-platform android-arm64

# 6. 发布（复制 + 重写清单）
$apk='<repo>\build\app\outputs\flutter-apk\app-release.apk'
$name='Kazumi-<versionName>+<buildNumber>-arm64.apk'
Copy-Item $apk "<release-dir>\$name" -Force
# 生成 update.json（格式见 §8.2），sha256 用 (Get-FileHash ... -Algorithm SHA256) 取小写
```

### 8.2 `update.json` 格式（App 端已实现，字段不能少）

```json
{
  "schemaVersion": 1,
  "versionName": "2.8.0",
  "buildNumber": 20800,
  "minSupportedVersion": "2.4.0+20400",
  "apkUrl": "Kazumi-2.8.0+20800-arm64.apk",
  "fileSize": 34015911,
  "sha256": "0dfa9444....96",
  "publishedAt": "2026-12-04",
  "changelog": "1. ...\n2. ...",
  "downloadPageUrl": "./"
}
```

- `versionName` **不能带 `+buildNumber`**（要拆成两个字段）
- `apkUrl` 用**相对路径**，这样同一份清单在局域网与 Tailscale 下都能用
- `sha256` 必须与实际文件一致，否则 App 校验失败并删除下载文件

### 8.3 手机端接收更新

```
设置 → 软件更新 → 检查更新 → 下载 → 校验 → 立即安装
```

App 会自动探测多个更新源（设置里可配，默认 `http://192.168.1.10:8899/` 与 `http://100.x.x.x:8899/`）。

### 8.4 Android ABI 打包配置

旧版使用 `--target-platform android-arm64` 时，APK 仍带有依赖提供的 armeabi-v7a / x86_64 原生库。Flutter 的参数选择 Dart AOT 和引擎目标架构，Gradle 的 ABI 过滤控制 APK 实际打包的原生库。自用版现在由 `android/app/build.gradle` 限制为 arm64：

```gradle
defaultConfig { ndk { abiFilters 'arm64-v8a' } }
```

`android/gradle.properties` 里的 `disable-abi-filtering=true` 阻止 Flutter Gradle 插件重置自定义过滤规则。可用 `tool/check_android_apk.py` 检查 profile APK 中的实际架构。

---

## 九、关键实现说明（改之前先看）

### 9.1 自动更新

- 清单多源探测：`lib/services/update/update_source_prober.dart`
- 断点续传 + SHA256：`update_downloader.dart`
- Android 安装（FileProvider + ACTION_VIEW）：`android_apk_installer.dart` + `UpdateFileProvider.kt`
- **不再依赖 GitHub Releases**，全部走自建清单

### 9.2 Jellyfin 多地址与超时

- 探测：`lib/services/jellyfin/jellyfin_probe.dart`
  - `jellyfinProbeTimeout = 6s`（原 2s，Tailscale 中继下太短）
  - 全部超时 → 用 `jellyfinSlowProbeTimeout = 15s` 兜底重试一次
  - **候选排序**：真局域网(192.168/10./172.16-31/127) → Tailscale(100.64/10、*.ts.net) → 公网
  - 缓存优先规则：缓存是 LAN 才优先；缓存是 Tailscale 而存在 LAN 候选时**不优先**

### 9.3 播放器缓存与音量

| 参数 | 值 | 位置 |
|---|---|---|
| `cache-secs` | **90**（原 36000 = 10 小时） | `player_playback_controller.dart:283/605` |
| `demuxer-max-bytes` | **256 MB**（原 1500 MB） | `services/player/playback_cache_policy.dart:17` |
| `volume-max` | **200**（允许音量条 >100%） | 播放器初始化时设置 |
| 音量滤镜 | `dynaudnorm` / `loudnorm` / `volume=NdB` | `lib/utils/audio_boost.dart` |

> 音量增强目前**下次播放生效**；要热切换需改 vendor 的 media_kit。

### 9.4 ⚠️ FlClash 会干扰 Tailscale（重要）

现象：Tailscale 长期走 DERP 中继（338–615ms），`netcheck` 最近 DERP 变成德国/洛杉矶。

根因：**电脑端 FlClash 的 TUN 吞掉了 Tailscale 的 UDP 出站**，导致无法打洞。

验证与缓解：
```powershell
# 停掉 FlClash 后再测（已验证 hkg 从 355ms 回到 125ms）
& "C:\Program Files\Tailscale\tailscale.exe" netcheck
& "C:\Program Files\Tailscale\tailscale.exe" ping --c 5 100.x.x.x
# 直连时应显示 pong via [240a:...] in ~32ms；中继时显示 via DERP(<region>) in 300ms+
```
彻底解决：在 FlClash 规则最前面加（**规则在服务端订阅里，手改 UI 后更新会覆盖**）：
```yaml
- IP-CIDR,100.64.0.0/10,DIRECT,no-resolve
- PROCESS-NAME,Tailscale.exe,DIRECT
- DOMAIN-SUFFIX,tailscale.com,DIRECT
- DOMAIN-SUFFIX,tailscale.io,DIRECT
```
且需把 FlClash 的 `find-process-mode` 从 `off` 改为 `always`。

### 9.5 弹幕服务（替代被封的弹弹play）

- 官方 `api.dandanplay.net` 需要 AppId/AppSecret（上游 CI 私有 secrets，fork 拿不到；我们的申请被驳回）
- 方案：自建 `danmu_api`（兼容弹弹play 协议，聚合爱优腾芒哔咪人韩巴等源）
- App 侧：`lib/utils/danmaku_server.dart`（地址规范化、签名头矩阵、token 合并）
  - 官方地址 → 加 `X-AppId/X-Timestamp/X-Signature`
  - 自建地址 → 不签名，按需带 `?token=`

---

## 十、测试现状（⚠️ 目前是红的）

```
44 个测试文件 / 568 条用例
最近一次全量：+595 passed / -3 failed，然后卡死在
              upstream_features_test.dart 的 tearDownAll（185 秒无输出）
```

**3 个失败的现状**：

| 测试 | 原因 | 状态 |
|---|---|---|
| `dandan_credentials_test.dart`（widget） | 界面文案变了，找不到「当前生效：运行时配置」 | ❌ 待修 |
| `jellyfin_multi_url_test.dart`「2-second default probe timeout」 | 我把超时改成 6s | ✅ 已修（改为 6s） |
| `jellyfin_multi_url_test.dart`「cache-first hit…」 | 我加了 LAN 优先，语义变了 | ✅ 已修（拆成两条用例） |

**卡死**：疑似 `upstream_features_test.dart` 的 `tearDownAll` 里有未完成的异步（或 Hive/图片缓存未 dispose）。**接手第一件事就是把它修掉**，否则后面每次改动都没有门禁保护。

排查建议：
```powershell
# 单文件跑，观察是否复现
& <tools-dir>\flutter\bin\flutter.bat test test/upstream_features_test.dart
# 加超时让挂起变成失败
& <tools-dir>\flutter\bin\flutter.bat test --timeout 45s --reporter expanded
```

---

## 十一、已知问题与待办

### 11.1 UI 审计（`docs/UI_AUDIT.md`，共 21 项）

高优先级 6 项：

| 编号 | 问题 | 影响 |
|---|---|---|
| **H1** | 「本地文件」有两套界面（`local_page.dart` vs `library_local_view.dart`），代码逐行重复，左滑删除只在一边有且是内存态 | 改一处漏一处；删掉的条目切入口会复活 |
| **H2** | 媒体库前 3 段宽屏只拉伸（列数写死 5），第 4 段却是 5–7 列公式 | 同页密度跳变；1920dp 下单张海报 375dp→265dp |
| **H3** | 分段栏 `useHorizontalScroll` 以 NeoSekai 开启为前提，4 段时永不滚动 | 360dp + 2.0x 字号下标签压成「本…」 |
| **H4** | 设置菜单 17 项 vs 37 个叶子路由，23 个二级页不可直达 | 找功能靠记忆 |
| **H5** | 三个重点页缺「无网络」状态，断网与服务器故障同文案 | 用户不知道是网络还是服务器问题 |
| **H6** | `danmaku_source_sheet.dart:999` 用 `SizedBox(height:32)` 装 Text+Chip，该文件 0 处 textScaler | 2.0x 必溢出 |

中 9 / 低 6 项见报告。

### 11.2 功能待办

- [ ] **跳过片头/片尾 + 进度条章节标记**（Plezy 有，参考 AniSkip）
- [ ] 音量增强**热切换**（现在下次播放生效）
- [ ] 播放性能诊断面板（frame-drop-count / mistimed-frame / build 耗时）
- [ ] 在线字幕搜索下载
- [ ] 画中画 / 后台播放（Android）
- [ ] 下载管理器（队列/续传/离线库）
- [ ] 「继续观看 / 下一集」首页聚合
- [ ] 详情页重构（背景图 + 操作行 + 分季 Tab）

### 11.3 架构债

- [ ] 工作区 187 个文件未提交（**最高优先**，见 §14）
- [ ] H1 的两套本地文件界面需要合并
- [ ] `upstream_features_test.dart` 卡死

### 11.4 外部依赖风险

| 依赖 | 风险 | 断了的症状 |
|---|---|---|
| danmu_api（本机） | 电脑关机/服务没起 | 弹幕加载失败 |
| Jellyfin（本机） | 同上 | 媒体库连不上 |
| Tailscale 直连 | FlClash 干扰会掉回中继 | 外面访问极慢 |
| api.bgmapi.com 免签名镜像 | 上游可能关停 | 搜索恒为空 |
| NeoSekai 接口 | 对方改协议/封 IP | 该源白屏 |

---

## 十二、如何派任务给 AI（这是本项目的核心方法）

### 12.1 工具分工（血泪经验）

| 工具 | 擅长 | 不擅长 |
|---|---|---|
| **Gemini（agy CLI/GUI）** | 大规模代码修改、并行改多文件、按文档实现协议、写文档 | ❌ 拒绝逆向/绕过访问控制/抓 token；OAuth 会过期（60s 内要贴授权码） |
| **我（DSH 代理）** | 环境操作、服务部署、逆向分析、实机验证、发版 | 一次只能串行做一件事（可用 subagent 并行） |
| **subagent（我派生的）** | 只读审计、测试排查、文档核对 | 不宜多个同时改同一批文件 |

**结论**：**逆向/环境/发布交给我，写代码交给 Gemini，只读分析派生 subagent。**

### 12.2 任务书（brief）模板

写进 `<tools-dir>\agy_brief_<主题>.md`，然后：

```powershell
$agy="$env:LOCALAPPDATA\agy\bin\agy.exe"
$brief = Get-Content '<tools-dir>\agy_brief_xxx.md' -Raw -Encoding UTF8
$brief = $brief -replace '"','＂'      # ⚠️ 双引号会让 -p 参数解析失败
& $agy -p $brief --model gemini-4-neon-xhigh `
  --dangerously-skip-permissions --mode accept-edits `
  --add-dir '<repo>' --print-timeout 0 2>&1 |
  Tee-Object -FilePath '<tools-dir>\agy_xxx.log'
```

brief 必备六段：

```markdown
# 工程（路径 + 当前版本 + analyze/test 现状）
# 需求（要做什么，分点编号）
# 已有可复用的东西（告诉他先读哪些文件，避免重造轮子）
# 硬约束（不能改哪些、体积上限、文件互斥、最多几个并行子代理）
# 质量门禁（analyze 0/0、test ≥N 且 0 failed、双平台构建、贴原始输出）
# 交付（文档路径 + 测试输出 + APK 路径与 SHA256 + 一句话总结）
```

### 12.3 验证有效的写法

1. **给证据不给结论**：贴上游源码行号、贴实测 HTTP 响应、贴报错原文，它的产出质量立刻上一个档次
2. **让它先写"能复现失败的测试"再修**（v9 那轮的 3 个阻断缺陷就是这么修干净的）
3. **文件范围互斥**：`最多 N 个并行子代理，文件范围互斥，禁止两人改同一文件`
4. **禁止依赖实时网络做测试**：机房 IP 会被 Cloudflare 拦，让它用 mock + fixture
5. **要求"先出报告再改代码"**：UI 审计那种任务，先要 `docs/XXX_AUDIT.md`，再单独派修复

### 12.4 已知翻车点（一定会再遇到）

| 坑 | 表现 | 应对 |
|---|---|---|
| **Gemini 拒答逆向类任务** | 直接回"我不能协助逆向/绕过访问控制" | 拆解：只把「按文档实现协议」交给它，逆向自己做；或先自己抓样本 JSON 再给它 |
| **OAuth 过期** | `Authentication required... timeout 60s` | 打开交互窗口，60 秒内把授权码**粘到那个窗口**（不是发给 AI） |
| **`--dart-define` 缺失** | 弹幕全 403、`Invalid AppId` | 凭据类常量必须运行时配置或构建时注入，别用 `String.fromEnvironment` 裸奔 |
| **flutter_modular 路由前缀** | `Route not found` | 子路由注册用**相对路径**（`'/danmaku-server'`），`pushNamed` 用**完整路径** |
| **测试并发跑两份** | `flutter test` 莫名卡死、CPU 不动 | 同一工作区只允许一个 flutter 进程；卡住就 kill 所有 `dart`/`flutter_tester` |
| **PowerShell `.NET` 相对路径** | `ReadAllText` 找不到文件 | 一律用绝对路径 |
| **SendKeys 打中文到 GUI** | 路径变乱码 `F:���视��集` | 建 ASCII 目录给程序用，或直接改配置文件 |
| **PowerShell `Set-Content` 写含中文源码** | 文件变成双重编码，全篇乱码 | 用 `edit`/`write` 工具，或 `[IO.File]::WriteAllText(path, text, UTF8Encoding($false))`；`Set-Content` 一律禁用 |
| **多代理并行改同一文件** | 互相覆盖、编码被踩坏 | 派工时写死"文件互斥"；同一文件只允许一个代理；收尾跑一次全仓编码体检 |
| **qBittorrent 双配置** | 改 `qBittorrent.ini` 无效 | 真正生效的是同名 `.conf`（保存路径在 `[BitTorrent] Session\DefaultSavePath`） |

---

## 十三、交接检查清单（接手第一天）

```
□ 1. 读本文档 + docs/UI_AUDIT.md + docs/UPSTREAM_FEATURES.md
□ 2. 配好 §2.3 环境变量，跑通 flutter analyze（应 0/0）
□ 3. 跑 flutter test，确认 §10 的卡死现象并修掉（最高优先）
□ 4. 确认四个服务在跑：8096 / 9321 / 8899 / 49803
□ 5. 确认 tailscale ping 手机是直连（32ms）还是中继（600ms）
□ 6. 建 git 仓库并提交当前工作区（见 §14）
□ 7. 手机装最新 APK，验 4 件事：打开快、弹幕能加载、音量增强可用、底栏不卡死
□ 8. 按 §8 走一遍"升版本→构建→发布"，确认自动更新链路仍通
```

---

## 十四、版本管理（当前最大隐患）

**现状**：187 个文件改动全部在工作区，`git log` 只有上游那 1 条。**电脑坏了 = 全部丢失。**

### 14.1 立即要做

```powershell
cd <repo>
git checkout -b selfuse            # 建独立分支，不污染 main
git add -A
git commit -m "feat: self-use fork baseline (2.8.0+20800)

本地播放 / Jellyfin / 本地漫画 / Komga+Kavita / NeoSekai 源 /
自动更新 / 备份恢复 / 音量增强 / 界面特性开关 / 手势 / 设置搜索"
```

之后每次发版：`git commit` + `git tag v2.8.1`。

### 14.2 仓库托管方案（三选一）

| 方案 | 做法 | 适合 |
|---|---|---|
| **GitHub 公共仓库（推荐）** | public repo + Releases 放 APK + 仓库根放 `update.json` | 免费、无限流量、手机随时更新 |
| Gitee | 国内快，但 Release 有大小限制、审核严 | 备选 |
| 自建 Gitea | 完全自控，需一台常开的机器 | 折腾 |

**GitHub 做法（GPL 合规要点：仓库必须 public、保留 LICENSE）**：

```powershell
# 你有 token 后，我可以全自动完成；或你自己执行：
git remote add self https://github.com/<你的账号>/kazumi-selfuse.git
git push -u self selfuse
# 然后在 GitHub 网页建 Release，上传 <release-dir>\ 下的 APK
# update.json 里的 apkUrl 改成该 Release 的直链即可实现"出门也能更新"
```

> 需要你提供：① 建好的空仓库地址（我生成推送命令）或 ② fine-grained token（Contents + Releases 写权限，我只推这一个仓库）。

---

## 十五、密钥与凭据表

> 本公开版已移除。自建服务的账号密码另存在本机 <tools-dir>\凭据.md，不要提交进仓库。

## 十六、风险与回滚

| 场景 | 回滚手段 |
|---|---|
| APK 有问题 | `<release-dir>` 里保留全部历史版本，把 `update.json` 指回上一版即可 |
| FlClash 配置改坏 | `C:\Users\<user>\AppData\Roaming\com.follow\clash\database.sqlite.bak-*` |
| Jellyfin 数据库异常 | `C:\ProgramData\Jellyfin\Server\data\jellyfin.db` 定期备份 |
| danmu_api 起不来 | `<tools-dir>\danmu_api\run.err.log` 看报错；`danmu.ps1 -Action status` |
| 代码改坏 | **先做 §14.1 的提交**，之后 `git reset --hard <commit>` |

---

## 十七、术语表（给不熟开发的人）

| 词 | 意思 |
|---|---|
| fork | 拿别人的开源项目复制一份，自己改 |
| commit | 一次"存档"，把当前代码状态记下来 |
| APK | 安卓安装包 |
| analyze | 静态检查，找语法错误和代码异味 |
| test | 自动化测试，跑一遍验证功能没坏 |
| SHA256 | 文件指纹，用来确认文件没被篡改/没下坏 |
| CI / 门禁 | 提交前必须通过的检查（analyze 0 错、测试全过） |
| vendor / 本地依赖 | 把依赖库源码复制进项目，自己打补丁 |
| PR | 上游项目里别人提的"改进请求"，我们捡有用的移植过来 |
| Tailscale | 组网工具，让手机和电脑像在同一局域网（P2P 直连最快，中继最慢） |
| DERP | Tailscale 的中继服务器，直连失败时的兜底通道 |
| mpv / media_kit | 播放器内核，所有播放参数（缓存、滤镜）都调它 |
| 滤镜（af） | 音频处理链，音量增强就是往上挂滤镜 |

---

## 八补充：发布流程已自动化（含敏感信息门禁）

### 一键发布脚本 `<tools-dir>/release.ps1`

```powershell
# 只出本地包 + 更新本地清单
.\release.ps1 -Version 2.8.1 -Build 20801

# 额外推送 GitHub、建 Release、上传 APK、把远端 update.json 指向 Release 直链
$env:GH_TOKEN = '<你的 token>'
$env:CHANGELOG = "1. xxx`n2. yyy"
.\release.ps1 -Version 2.8.1 -Build 20801 -PushGitHub
```

脚本内置 9 步：

| 步 | 动作 | 失败即中止 |
|---|---|---|
| 1 | 调用 `sanitize_repo.ps1` 清洗文档/测试里的 IP、账号、令牌、本地路径 | — |
| 2 | **敏感信息兜底扫描**（`git grep` 命中即退出） | ✅ |
| 3 | 写入 `pubspec.yaml` 版本号 | — |
| 4 | `flutter analyze` | ✅ |
| 5 | `flutter test`（可 `-SkipTests`） | ✅ |
| 6 | `flutter build apk --release --target-platform android-arm64` | ✅ |
| 7 | 归档到 `<release-dir>` + 打印 SHA256 | ✅ |
| 8 | 生成 `<release-dir>/update.json`（相对路径，适配局域网/Tailscale） | — |
| 9 | （`-PushGitHub`）起 CONNECT 中继 → push → 建 Release → 上传 APK → 远端清单指向直链 | ✅ |

### 推送前钩子 `<repo>/.git/hooks/pre-push`

任何 `git push` 前自动扫描 HEAD 树，命中以下任一模式即**拒绝推送**并打印命中行：

```
内网/Tailscale IP、ghp_ token、本机用户名、<tools-dir> 路径、<repo> 绝对路径、本地服务默认令牌
```

处理提示会直接给出三步（清洗 → amend → 重推）。确认误报可用 `git push --no-verify`。

> 注意：钩子只拦**树内容**，拦不住「已经推上去的历史」。一旦发现敏感信息进过历史，
> 必须像本次一样重建孤立提交并 force push；旧对象会被 GitHub 保留一段时间（dangling），
> 彻底清除需要删库重建（要求 token 具备 `delete_repo`）。

### 本次实际发生过的泄露（记录在案）

首次推送（`166f440`）包含：内网 IP、Tailscale IP（含手机）、三个端口、Jellyfin 用户名、
danmu_api 默认令牌、若干本机绝对路径。

已处理：清洗 → 重建孤立提交 `56335a1` → force push main → 移动 tag `v2.8.0` → 复查远端文件干净。
未处理：旧提交仍可用 SHA 直接访问（dangling），直到 GitHub GC；判断风险低（私网地址 + 公开默认令牌）。

**教训**：`docs/` 里手写的部署说明最容易带出真实 IP/端口/账号。以后写文档一律用占位符
（`192.168.x.x`、`<YOUR_TOKEN>`、`<user>`、`<repo>`），真实值只放 `<tools-dir>/凭据.md`（不进仓库）。
