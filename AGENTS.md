# AGENTS.md — Kazumi 自用 Fork 的项目宪法

> 任何 AI 代理（agy / Claude Code / Codex / DSH 子代理）进入本仓库，**先读这个文件，再读 `docs/HANDOVER.md`**。
> 这里写的是硬约束和门禁；具体功能背景在 `docs/` 下按主题拆分的 20+ 份文档里。

---

## 一、这是什么项目

上游 [Predidit/Kazumi](https://github.com/Predidit/Kazumi) 的个人自用 fork（Flutter 3.50.1）。
基线提交 `66caffa`，在其之上叠加了自建服务接入、播放体验改造、界面可选特性等。

**唯一 remote**：`https://github.com/Predidit/Kazumi.git`（上游）。
我们自己的发布走 `TUYUZQJ/kazumi-selfuse`（public，默认分支 `main`），**不是 git remote**，由 `release.ps1` 直接推。

---

## 二、门禁（每次改动后必须全绿，否则不要交付）

```powershell
$env:PUB_CACHE='<CACHE_DIR>\pub'
$env:PUB_HOSTED_URL='https://pub.flutter-io.cn'
$env:FLUTTER_STORAGE_BASE_URL='https://storage.flutter-io.cn'
Set-Location <REPO>

# 1. 静态检查 —— 必须 0 error / 0 warning（info 不管）
flutter analyze --no-pub

# 2. 全量测试 —— 必须 0 failed（当前基线 663 条）
flutter test
```

**两个坑，务必注意：**

1. `flutter analyze` 只要有任何 info 就 **exit code 1**，所以**不能看退出码**，要数输出行：
   ```powershell
   $o = flutter analyze --no-pub 2>&1
   ($o | Select-String '^\s+error\s+-').Count      # 必须 0
   ($o | Select-String '^\s+warning\s+-').Count    # 必须 0
   ```
2. PowerShell 里给 Dart 源文件写中文，**不要用** `Set-Content -Encoding utf8`（PS5.1 会加 BOM + 可能乱码）。
   用 `[IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding($false)))`，或直接用编辑器工具写入。

---

## 三、目录职责（改哪里、别碰哪里）

```
lib/
├── pages/
│   ├── library/        媒体库（Jellyfin / 本地 / 漫画 / 漫画服务器 / NeoSekai 五段）
│   ├── player/         播放器（手势、HUD、字幕、音轨）
│   ├── settings/       全部设置页（含全局搜索）
│   ├── manga/          漫画阅读器
│   └── neosekai/       NeoSekai 内容源
├── services/
│   ├── jellyfin/       Jellyfin 客户端与探测
│   ├── manga_*/        漫画扫描/仓库/归档
│   ├── neosekai/       NeoSekai API
│   ├── storage/        GStorage（Hive）、SettingsKeys
│   ├── update/         自建自动更新
│   └── perf/           性能工具（JSON 解码池等）
├── modules/jellyfin/   Jellyfin 数据模型
├── request/           网络层（含 third_party/ech_http vendor、代理旁路）
└── bean/settings/     设置页骨架组件
test/                   测试（当前 663 条）
docs/                   按主题的项目文档，见 §六
```

**跨模块改动的纪律**：动一个功能只碰它的目录 + 它的测试。要动共享文件（`settings_keys.dart`、
`media_library_page.dart`、`player_gesture_policy.dart`）时，在报告里单列一行说明为什么必须动。

---

## 四、版本与发布（代理不许碰）

**AI 代理只负责改代码 + 跑门禁。版本号和发布由人统一做。**

发布流程（`<TOOLS>\release.ps1`，9 步流水线）：

```
1 敏感信息门禁（IP/域名/token 扫描）  2 升版本号  3 analyze  4 test
5 build apk  6 归档 <RELEASE_DIR>  7 生成 update.json  8 写入清单  9 push + GitHub Release
```

```powershell
# 只本地出包
<TOOLS>\release.ps1 -Version 2.9.5 -Build 20905
# 出包 + 推 GitHub + 建 Release
<TOOLS>\release.ps1 -Version 2.9.5 -Build 20905 -PushGitHub
```

**版本号规则**：`versionName + buildNumber` 同时加一（`2.9.4+20904` → `2.9.5+20905`）。
**手机端靠 buildNumber 判断有没有新版，只改 versionName 收不到更新。**

**敏感信息门禁的坑**：`sanitize_repo.ps1` 会扫真实 IP / 域名 / token。
测试代码里如果要写 IP，用 `192.168.1.10` / `100.64.1.2` 这类通用值，**不要写真实内网 IP**（会被门禁拦下）。

---

## 五、路径规矩

> 下表的 <REPO> / <TOOLS> / <RELEASE_DIR> / <TOOLCHAIN_DIR> / <CACHE_DIR> 是占位符。
> 本机的真实取值见本地私有手册（不进仓库，避免把机器路径推到公开仓库）。

### 本机取值（占位符 → 实际）

| 用途 | 路径 |
|---|---|
| 构建工作区 | `<REPO>` |
| 发布产物 | `<RELEASE_DIR>` |
| 脚本与文档 | `<TOOLS>` |
| 工具链 | `<TOOLCHAIN_DIR>`（`jdk21`、`android-sdk`、`flutter`、`node`） |
| 缓存 | `<CACHE_DIR>\{gradle,pub}` |

**必须设置的环境变量**（构建前）：

```powershell
$env:JAVA_HOME='<TOOLCHAIN_DIR>\jdk21\jdk-21.0.12.1+1'
$env:ANDROID_HOME='<TOOLCHAIN_DIR>\android-sdk'
$env:GRADLE_USER_HOME='<CACHE_DIR>\gradle'
$env:PUB_CACHE='<CACHE_DIR>\pub'
$env:HTTPS_PROXY='http://127.0.0.1:7890'   # 需要外网时
```

---

## 六、文档索引（先读相关的，再动手）

| 主题 | 文档 |
|---|---|
| 交接总览、发布记录、回滚 | `docs/HANDOVER.md` |
| 播放器手势（**双击/双指的设计意图**） | `docs/PLAYER_GESTURES.md` |
| 播放体验（字幕、音轨、解码、记忆） | `docs/PLAYBACK_MEMORY.md`、`docs/LOCAL_PLAYBACK.md` |
| Jellyfin 集成与探测 | `docs/JELLYFIN_INTEGRATION.md` |
| 媒体库页与导航 | `docs/NAV_AND_LIBRARY.md`、`docs/H5_LIBRARY_JELLYFIN_VIEW_PATCH.md` |
| 漫画阅读器 / 漫画服务器 | `docs/MANGA_READER.md`、`docs/MANGA_SERVERS.md` |
| NeoSekai 内容源 | `docs/NEOSEKAI_SOURCE.md` |
| 自建自动更新 | `docs/AUTO_UPDATE.md` |
| 设置页全局搜索 | `docs/SETTINGS_SEARCH.md` |
| 上游 PR 移植 | `docs/UPSTREAM_FEATURES.md`、`docs/UPSTREAM_SEARCH_ALIGNMENT.md` |
| 界面审计与布局调优 | `docs/UI_AUDIT.md`、`docs/LAYOUT_TUNING.md` |
| 性能调研与 P0 | `docs/PERF_RESEARCH.md` |
| 弹幕凭据、评论修复 | `docs/DANDAN_CREDENTIALS.md`、`docs/BANGUMI_COMMENTS_FIX.md` |
| 测试约定 | `docs/TESTING.md` |

**改功能前先在 docs 里搜一下**——很多"新需求"其实之前已经设计过、或者踩过坑（双击中间区域被 seek 吃掉就是典型例子）。

---

## 七、代码风格

- 中文注释；变量/函数英文
- 状态管理：MobX（`@observable`）+ `ChangeNotifier` 混用，已有代码怎么写的就跟着
- 路由：`flutter_modular`；子路由用相对注册，跳转用 `pushNamed` 绝对路径
- 设置项：一律走 `SettingsKeys` + `GStorage`，**不要散落 `SharedPreferences`**
- 新增设置项要考虑：是否进 `SettingsKeys.all`（进了就会被跨设备备份带走，本地缓存类不要进）

---

## 八、已知坑（踩过的）

| 坑 | 表现 | 解法 |
|---|---|---|
| `flutter analyze` 退出码 | 有 info 就 exit 1 | 数输出行，不看退出码 |
| `$ErrorActionPreference='Stop'` + 原生命令 stderr | 误报"analyze 失败" | 改 `Continue` |
| PS5.1 `Set-Content -Encoding utf8` | 中文源文件被加 BOM / 乱码 | `[IO.File]::WriteAllText` + `UTF8Encoding($false)` |
| `$args` 是自动变量 | `curl.exe @args` 静默失败 | 改名 `$curlArgs` |
| 敏感信息门禁 | 发布被拦，提示 IP | 测试里的 IP 用 `192.168.1.10` 这类通用值 |
| Jellyfin 探测慢链路 | LAN 快速 `connectionRefused` 会跳过 15s 慢重试 | 见 `jellyfin_probe.dart` 的兜底条件 |
| 双击中间区域 | 被 `doubleTapSeek` 的 seek 分支吃掉，播放/暂停失效 | 策略层要先判中间区域 |
| `IndexedStack` 全量构建 | 打开媒体库同时 init 5 个重页面 | 用 `_visitedSegments` 懒加载（见 `media_library_page.dart`） |

---

## 九、给 AI 代理的工作要求

1. **先读文档再动手**：本文件 → 相关 `docs/*.md` → 涉及的源码
2. **方案自己定**：不要问"你想怎么做"，直接给最合适的做法并在报告里说明依据
3. **小步改**：一次任务只解决一件事；顺手发现的问题记进报告，别顺手改
4. **必跑门禁**：改了代码就跑 analyze + test，**贴原始输出**
5. **不许碰**：`pubspec.yaml` 版本号、`release.ps1`、`.github/`、发布产物
6. **报告格式**：根因（贴关键代码行）→ 改了什么+为什么 → analyze/test 输出 → 行为变化一句话
7. **发现是别人的改动造成的回归**，直接指出，不要悄悄绕过

---

## 十、可用的外部子代理（按需调用）

主代理（统筹调度）除了自己的 subagent，还可以调用本机这两个 CLI 作为**独立视角**的子代理。
两者都要设代理环境变量，且都通过 **stdin** 传任务书（长中文文本不要直接当命令行参数）。

### 10.1 Codex CLI（OpenAI Codex，独立模型视角）

```powershell
$env:HTTPS_PROXY='http://127.0.0.1:7890'; $env:HTTP_PROXY='http://127.0.0.1:7890'
Get-Content '<TOOLS>\codex_brief_<主题>.md' -Raw |
  codex exec --sandbox danger-full-access --skip-git-repo-check -
```

- 适合：**独立第三方审查**、找 bug、交叉验证（不同模型能发现主代理的盲区）
- 注意：它有自己的安全边界，涉及"提取/复用他人密钥"这类要求会被拒绝，brief 要写清楚边界
- 配额有限，只在难任务上用

### 10.2 DSH（本机 Harness，具备文件/命令/子代理能力）

```powershell
# 一般通过会话消息调度，不适合在构建脚本里直接调用
```

### 10.3 网页通道（Gemini / AI Studio）

本机已装 `gemini-web-agent` 技能，前提是 **CDP 端口 9229 上的隔离 Chrome Profile 已登录 Google 账号**。
若 `web_doctor` 报「额度页/远程开关超时」「aistudio 等待输入框超时」，说明该 Profile 未登录，
需要人工在那个窗口里登录一次；未登录时**直接回退本地模型**，不要卡在网页通道上重试。

### 10.4 并发与档位

- 并行子代理**上限 10 个**
- **子代理模型档位不得低于 Neon**
- 派工 brief 里显式写这两条，否则可能被降级

---

## 十一、审查流程（2026-12-06 起，用户指定）

**打包前双审，出包后单审。**

```
1. 改完代码、门禁全绿
2. 【打包前】双审（两个独立模型交叉，必须都过）
   · Antigravity 对抗性自审（agy，含 10 并行子代理，子代理不低于 Neon）
   · Codex 独立第三方审查（codex exec 走 stdin）
   → 两边发现的问题合并成一张修复单，修完再跑门禁
3. 打包 + 发布（release.ps1）
4. 【出包后】反重力单审（agy 单独一遍，确认产物行为与打包结果一致）
   · 只跑 agy，不再叠 codex —— 出包后的目标是"确认产物没跑偏"，单审足够
   · 审查对象是**已构建的产物 + 打包脚本 + 版本/清单一致性**，不是再重审一遍代码
```

**为什么这样分**：打包前要抓「代码里的 bug」（两个模型交叉最有效）；出包后要抓「编译/产物层面的偏差」
（单审足够，且此时成本更该压到最低）。

---

## 十二、开工前先上网查资料（用户明确要求）

**任何改动开工前，先去查外部资料，不要凭记忆或猜测写代码。**

优先级：

```
1. 上游仓库（GitHub）—— 有没有官方实现、相关 PR、issue 讨论、别人的踩坑记录
2. 官方文档 —— Flutter / Android / 依赖库的官方 API 文档（版本要对得上 pubspec 里的版本）
3. 同类项目 —— 别的开源项目怎么解决同一个问题
4. 最后才自己设计
```

具体做法：

- 用 `web_search` / `web_fetch`，或 GitHub 代码搜索（`api.github.com/search/code`）先摸清现状
- 涉及第三方 API（弹弹play / Jellyfin / Komga / Tailscale 等）**必须先读它的官方文档**再动手
- 报告里要写**参考了哪些链接**，以及「为什么采用这个方案而不是上游那个」
- 找不到资料时才自行设计，并在报告里说明「已检索但无先例」

**反例（已经踩过）**：
- 弹幕凭据：上游靠 CI 注入 `--dart-define`，我们本地构建漏了 → 弹幕失效。如果一开始查了 `.github/workflows/release.yaml`，就不会走这一圈
- 混淆注入：先写了混淆代码，但发布脚本仍传明文 define，等于没生效。查一下 `String.fromEnvironment` 的编译期行为就能避免

## 十三、开发日志（DEVLOG）—— 强制

**每个 agent 完成任务后，必须在 `DEVLOG.md` 末尾追加一节**（格式见该文件末尾模板）。

原因：每个任务跑在**独立会话**里，后面的 agent 不知道前面做了什么。DEVLOG 是唯一的跨会话交接面。

要求：
1. 范围（改了哪些文件/模块）
2. 决策（为什么这么做，尤其是放弃的方案）
3. 门禁（analyze / test 的实际结果）
4. 遗留（没做完的、已知问题）
5. 下一步（建议下一个 agent 先做什么）

不写 DEVLOG 视为任务未完成。

## 十四、派工并发（给 agy / codex 的固定要求）

每次派任务时，任务书或提示词里必须写明：

```
You may run up to 10 subagents in parallel.
Subagents must use the Neon tier or above; never downgrade below Neon.
When done, append a section to DEVLOG.md following its template.
```

小任务可以少开，但**上限是 10，下限是 Neon 档**，不许降级模型。
