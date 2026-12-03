# Kazumi 第二轮功能扩展文档（起播预缓冲 / 备份与恢复 / 弹幕源自动沿用）

> 基线：既有工程（Flutter 3.50.1，本地播放、Jellyfin 多地址探测、字幕贴底与记忆、音轨原声优先、5 Tab 导航排序、5 项可选界面特性开关、Bangumi 搜索镜像回退；基线 `flutter test` 351 passed / 0 failed）。  
> 约束遵守：零 `Hive` `TypeAdapter` 变更（`lib/hive_registrar.g.dart` 未改动）、零新增 `pubspec.yaml` 依赖、新增存储键全部独立、零 `BackdropFilter` / `ImageFilter.blur`、静止无常驻 `AnimationController`、大列表零 `shrinkWrap: true`、不改变既有配色/字体/圆角体系与功能语义。

---

## 1. 功能一：起播预缓冲（Startup Prebuffering）

### 1.1 策略选型与原因

选择**按预缓冲秒数（`ahead = buffer - effectiveStart`）**，而非按字节数或总时长百分比：

1. **码率跨度大**：在线番剧 720p（~1.5 Mbps）与 Jellyfin 1080p/4K 原盘直链（15~30 Mbps）码率相差一个量级，固定字节数在低码率下等太久、在高码率下缓冲不足；秒数直接代表可连续播放的抗抖动余量。
2. **HLS 与流媒体兼容性**：部分 HLS/转码流在起播阶段尚未上报完整字节大小或准确总时长，百分比容易失真；`media_kit` 的 `player.state.buffer`（已缓冲时间位置）可直接与起播偏移计算 `ahead`。
3. **相对上游 PR #2925 的取舍**：
   - 上游 PR #2925 将默认预缓冲设为 **180 秒（3 分钟）**，且仅在 `ahead >= 5s` 后连续停滞 20 秒才超时，弱网/慢源下会导致起播等待过长甚至退化体验。
   - 本实现改为**轻量默认 5 秒 + 双重超时兜底**，并显式引入 `PrebufferMediaAdapter` 抽象层以支持无 native libmpv 的确定性单元测试。

### 1.2 实现方案与状态流转

核心文件：
- `lib/services/player/prebuffer_gate.dart`（`PrebufferGate`、`PrebufferMediaAdapter`、`MediaKitPrebufferAdapter`、`PrebufferReleaseReason`、`formatPrebufferSeconds`）
- `lib/pages/player/prebuffer_overlay.dart`（`PrebufferOverlay`）
- 接入点：`lib/pages/player/controller/player_playback_controller.dart`、`lib/pages/player/player_controller.dart`、`lib/pages/player/player_item.dart`、`lib/pages/settings/player_settings.dart`

触发条件（`PrebufferGate.shouldGate`）：
- `prebufferEnabled == true` 且 `prebufferSeconds > 0`
- `!isLocalPlayback`（**本地文件播放与离线缓存播放均自动跳过**；**在线番剧与 Jellyfin 直链/转码生效**）
- `autoPlay == true`
- `cachePolicy.bufferSize >= 16 MiB`（低内存模式 2 MiB 缓存下自动跳过，避免受限于缓存上限导致无意义等待或消耗移动流量）
- `!syncPlayActive`（处于 SyncPlay 一起看会话时不额外拦截起播，不破坏同步时序）

起播与释放逻辑：
1. `PlayerPlaybackController.createVideoController` 在开启预缓冲时设置 `cache=yes`、`cache-secs=36000`，以 `player.open(Media(...), play: false)` 暂停态起播，并启动 `PrebufferGate`。
2. `PrebufferGate` 监听 `bufferStream` 与 `playingStream`，仅在 `active == true` 期间运行 `250ms` 轮询定时器（释放或取消后立即销毁，**静止零常驻定时器/动画**）。
3. 释放触发条件（任一满足即刻释放并起播）：
   - **达标起播（`targetReached`）**：`ahead >= target`（考虑续播偏移 `offset`；若 `offset >= duration` 则回退以 `0` 为锚点）。
   - **短片/临近结尾（`reachedEnd`）**：`duration > 0 && buffer >= duration - 1s` 或 `completed`。
   - **弱网停滞兜底（`stalledWithBuffer`）**：连续 `4s` 缓冲无增长且已缓冲 `>= 1.5s`，直接起播。
   - **硬超时兜底（`hardTimeout`）**：总等待时长达到 `computeHardTimeout(target)`（`<=5s` 目标为 **8 秒**，`6~15s` 为 `target + 5s`，`>15s` 为 `target + 10s` 且封顶 `45s`），直接起播并轻提示「缓冲超时，已直接起播」，确保弱网/慢源不会因预缓冲等得更久。
   - **用户立即播放（`skipped`）**：点击卡片上的「立即播放」按钮立即开始播放。
   - **外部起播（`externalPlay`）**：收到播放键或 SyncPlay 起播事件后立刻结束门控，不重复调用 `play()`。
   - **取消（`cancelled`）**：切集、`stop()`、`switchMediaInPlace()`、用户主动暂停/拖动进度条或销毁播放器时立即释放。
4. 释放回调同步刷新 `playing = true`、`isBuffering = false`，消除原播放器 1 秒轮询带来的状态延迟。

UI 与手势隔离：
- `PrebufferOverlay` 仅在 `gate.active == true` 时渲染居中半透明暗色卡片（`Colors.black.withValues(alpha: 0.72)`、圆角 `16`、**零 `BackdropFilter`**、确定进度环 + 已缓冲/目标秒数 + 实时下载速度 + 「立即播放」按钮）；非激活态返回 `SizedBox.shrink()`。
- 当预缓冲激活时隐藏通用居中的 `CircularProgressIndicator`，避免双指示器重叠。
- 卡片使用 `Center` 而非全屏 `Positioned.fill`，卡片外区域点击/滑动手势、控制栏滑出与自动隐藏计时器、字幕/音轨面板均完全不受影响。

配置入口：
- **设置 → 播放设置 → 播放行为**：
  - `起播预缓冲`（开关，默认开启）
  - `起播预缓冲时长`（档位：`3 秒` / `5 秒（推荐）` / `8 秒` / `15 秒` / `30 秒`，默认 `5 秒`；关闭开关时置灰）

---

## 2. 功能二：备份与恢复（Backup & Restore）

### 2.1 方案选型与相对上游 PR #2445 的差异

未采用上游 PR #2445「打包原始 `.hive` 二进制文件到 `.zip`」的方案，而是采用**结构化、带 schema 版本与 SHA-256 校验的 JSON 备份格式（`kazumi.backup` v1）**，原因如下：

1. **敏感凭据安全**：原始 `setting.hive` 会直接将 `jellyfinPassword`、`jellyfinAccessToken`、`bangumiAccessToken`、`webDavPasswd` 明文落盘进备份文件，无法精细剥离或独立加密。
2. **合并 vs 覆盖**：结构化 JSON 允许按条目精细对比时间戳执行**合并恢复**与**覆盖恢复**，且保留目标设备的同步设备 ID（`historySyncDeviceId`、`danmakuShieldSyncDeviceId`、`jellyfinDeviceId`）和本机路径/书签，避免跨设备污染 WebDAV 增量同步。
3. **跨版本可演进与零额外依赖**：仅使用项目既有 `crypto` 与 `file_picker` 依赖，无需引入新包，并在恢复前做严格的 `schemaVersion` 兼容检查与校验和验证。

核心文件：
- `lib/services/backup/backup_crypto.dart`
- `lib/services/backup/backup_models.dart`
- `lib/services/backup/backup_service.dart`
- `lib/services/backup/backup_controller.dart`
- `lib/pages/settings/backup_settings_page.dart`
- 接入点：`lib/core_module.dart`、`lib/pages/settings/settings_page.dart`、`lib/pages/settings/settings_module.dart`、`lib/services/storage/storage.dart`、`lib/plugins/plugins_controller.dart`、`lib/services/jellyfin/jellyfin_service.dart`

### 2.2 导出范围清单

| 分类 | 状态 | 包含内容 |
|---|---|---|
| **应用与界面设置 (`settings`)** | **导出** | 外观/主题、全部界面设置、5 个界面特性开关（`featureNewHome` / `featureCapsuleAppBar` / `featureCompactHud` / `featureWavyProgress` / `featureImmersiveBars`）、导航栏顺序与默认启动页（`navigationTabs` / `defaultStartupPage`）、音轨偏好（`audioSelectionMode` / `preferredAudioLanguages` / `rememberManualAudioSelection`）、字幕样式全量键、起播预缓冲配置、弹幕设置与自动沿用开关、Jellyfin 多地址与账号名（`jellyfinServerUrls` / `jellyfinServerUrl` / `jellyfinActiveServerUrl` / `jellyfinUsername` / `jellyfinUserId` / `jellyfinServerName` / `jellyfinServerVersion`）、代理/镜像设置、键盘快捷键（`shortcut_*`）、弹幕关键词屏蔽列表（通过 `IDanmakuShieldRepository` 回放以维护 CRDT 一致性）、弹幕搜索历史（`danmakuSearchHistory_*`） |
| **播放记忆 (`playbackMemory`)** | **导出** | 单集与系列字幕/音轨记忆（`GStorage.playbackMemory`，自动清理敏感查询参数）+ 弹幕源自动沿用记忆（`GStorage.danmakuSourceMemory`） |
| **规则源列表 (`plugins`)** | **导出** | 已安装的番剧解析规则列表（`plugins.json`，经 `PluginsController` 串行队列读写） |
| **追番列表 (`collectibles`)** | **导出** | `GStorage.collectibles` 全部追番条目、分类与时间 |
| **观看历史 (`histories`)** | **导出** | `GStorage.histories` 观看历史与分集进度（保留 `entryKind` / `updatedAtMs`）+ `GStorage.searchHistory` 搜索历史 |
| **敏感凭据（加密保险箱）** | **默认不导出；可选密码加密导出** | `jellyfinPassword`、`jellyfinAccessToken`、`bangumiAccessToken`、`webDavPasswd`、`webDavUsername`；同时自动清洗 `webDavURL` / `proxyUrl` / `proxyTestUrl` / `jellyfinServerUrls` 中的内嵌 `userinfo@` |
| **明确不导出的项** | **不导出** | 1. 离线下载视频文件与 `downloads` 索引（大体积媒体且强绑定本机路径）<br>2. `localHistory` 本地视频历史（强绑定本机文件路径 / Android `content://` URI，跨设备不可用）<br>3. 图片缓存、错误日志、内存态插件验证码 Cookie<br>4. 设备专属键：`downloadDirectory`、`downloadDirectoryBookmark`、`displayMode`、`historySyncDeviceId`、`historySyncSequence`、`historySyncSnapshotInitialized`、`danmakuShieldSyncDeviceId`、`danmakuShieldSyncState`（原始 CRDT 文本）、`danmakuShieldSyncCorruptState`、`jellyfinDeviceId`、`shortcutDialogShown` |

### 2.3 敏感凭据加密机制

- **默认关闭**：导出弹窗中「包含敏感凭据（加密保护）」开关默认 **OFF**，导出的 JSON 文件内完全不包含任何密码或令牌（`containsEncryptedSecrets: false, encryptedSecrets: null`）。
- **显式加密保护**：开启后必须设置至少 6 位备份密码并二次确认；加密在 `Isolate.run` 中异步执行，不阻塞 UI：
  - **KDF**：`PBKDF2-HMAC-SHA256`（生产默认 `100,000` 次迭代，16 字节 `Random.secure()` 随机盐），派生 32 字节加密密钥 + 32 字节 MAC 密钥。
  - **加密**：`HMAC-SHA256-CTR` 流加密（16 字节 `Random.secure()` 随机 nonce）。
  - **认证**：Encrypt-then-MAC（`HMAC-SHA256(macKey, "kazumi-backup-secrets-v1" || salt || nonce || ciphertext)`），解密前常量时间比对 MAC；密码错误或密文被篡改时抛出 `BackupCryptoException`，**在改动任何本地数据前中止恢复**。
- **按需跳过凭据**：恢复含加密凭据的备份时，用户可输入密码一并恢复，也可取消勾选「同时恢复加密的敏感凭据」仅恢复其它配置并保留当前设备已登录账号。

### 2.4 Schema 版本校验、恢复策略与自动快照回滚

- **版本与完整性校验**：
  - 校验 `format == "kazumi.backup"` 与 `schemaVersion`（当前 `1`，支持范围 `1..1`）；版本过高或过低抛出 `BackupCompatibilityException` 并向用户展示明确升级/不兼容提示，绝不静默失败。
  - 校验 canonical `sections`（及 `encryptedSecrets`）的 SHA-256 `checksum`，损坏或截断立即提示。
- **恢复策略（用户可选）**：
  - **合并恢复（默认推荐，`BackupRestoreMode.merge`）**：保留本地独有设置/规则/追番/历史；冲突时追番按最新 `time`、观看进度按分集 `updatedAtMs`、播放记忆与弹幕源记忆按 `updatedAtMs`（含 `episodeOverrides` 逐集比对）保留较新项；弹幕屏蔽词取并集。
  - **覆盖恢复（`BackupRestoreMode.overwrite`）**：用备份内容替换所选分类，但始终保留 `deviceLocalSettingKeys`；若未恢复敏感凭据，也保留当前设备的账号凭据。
- **恢复前自动快照与一键回滚**：
  - 每次执行恢复前，自动在 `<ApplicationSupportDirectory>/backups/snapshots/snapshot_<epochMs>.json` 保存当前完整配置快照（最多保留最近 5 份，本地快照中的敏感凭据使用应用私有目录 `<ApplicationSupportDirectory>/backups/.snapshot.key` 加密，同样不以明文落盘）。
  - 在「设置 → 备份与恢复 → 恢复前自动快照（可回滚）」列表中可随时查看、一键回滚或删除快照。
- **恢复后即时刷新**：自动刷新 `CollectController`、`HistoryController`、`MyController`、`JellyfinService`、`WebDav`、`ProxyManager` 以及 `ThemeProvider`（主题/配色/OLED/字体即时生效），5 项特性开关与导航栏排序通过 `GStorage.watchSettings` 自动响应。
- **跨平台文件保存与保存位置回显**：
  - Android / iOS 使用系统文件选择器（`FilePicker.platform.saveFile`，`FileType.any` + `bytes`，走系统 SAF）；Windows / 桌面端使用系统保存对话框并采用 `.tmp` 原子重命名写入（自动补全 `.json` 后缀）。
  - 导出成功后弹出「备份已导出」确认对话框，明确展示**实际保存路径/URI**、文件大小、导出分类与是否含加密凭据，并提供「复制路径」按钮。

入口位置：**设置 → 其他 → 备份与恢复**（`/settings/backup`）。

---

## 3. 功能三：弹幕源自动沿用（Automatic Danmaku Source Memory）

### 3.1 设计思路与优先级规则

参考上游 PR #2709 的集号偏移对齐思路，并扩展为独立持久化、三级优先级、非标准 `episodeId` 查表回退、可开关与多入口清除的完整方案：

- **记忆粒度**：按番剧（`seriesKey = "bangumi:<bangumiId>"`）独立隔离，不同番互不影响；同时在同一番剧记录内维护分集覆盖表 `episodeOverrides`。
- **三级解析优先级**：
  1. **本集已选（`episodeOverride`）**：若当前分集曾手动选定过具体 `episodeId`，优先直接加载该 `episodeId`。
  2. **同番记忆（`seriesMemory`）**：按上次手动选择记录的集号偏移 `targetEp = playEpisode + (sourceEpisodeNumber - playEpisodeNumber)` 推算目标集号，先请求 `getDanDanmaku(animeId, targetEp)`；若返回空或失败（如剧场版/SP/分季导致 `episodeId` 非标准拼接），再查询该弹幕番剧的完整分集列表 `getDanDanEpisodesByDanDanBangumiID(animeId)` 按 1-based 序号定位精确 `episodeId` 加载。
  3. **默认源（`defaultSource` / `fallbackToDefault`）**：当上述记忆源在本集无对应弹幕、推算集号 `<= 0` 或接口异常时，自动无缝回退到按 `BgmBangumiID` 匹配的默认弹幕源，不卡住、不留空白，并在播放器内弹出轻提示（「记忆的弹幕源暂无本集弹幕，已自动回退默认源」或「记忆的弹幕源暂无本集弹幕，默认源亦暂无弹幕」）。

### 3.2 边界与兼容性保障

- **可开关**：受 `SettingsKeys.danmakuRememberSource` 控制（默认开启）；关闭后不读取也不写入弹幕源记忆，行为完全等同旧版。
- **隐身模式尊重**：开启 `SettingsKeys.privateMode` 时，手动换源仅对当前播放生效，不落盘写入记忆。
- **手动切换清理**：手动切换弹幕源时安全清理当前屏幕待发弹幕并同步更新 `danmakuController.bangumiID`，避免旧源残留。
- **离线缓存与 SyncPlay 兼容**：离线播放优先读取本地缓存弹幕，无缓存时走同样的三级解析并回写缓存；SyncPlay 触发远程换集仍走标准 `_loadPlaybackDanmaku` 管线，不改动 SyncPlay 协议或聊天弹幕机制；弹幕设置面板（`DanmakuSettingsSheet`）未受影响。
- **恢复默认弹幕设置**：`GStorage.resetDanmakuSettings()` 重置 `danmakuRememberSource` 为默认 `true`，但保留已记忆的番剧弹幕源列表（与关键词屏蔽列表策略一致）。

### 3.3 清除入口

提供三个直观入口：
1. **播放器「选择弹幕源」面板顶部（`lib/pages/player/danmaku_source_sheet.dart`）**：若当前番剧存在已记忆弹幕源，顶部展示 `当前番剧已记忆弹幕源` 提示卡，附一键「清除记忆」按钮。
2. **番剧详情页右上角更多菜单（`lib/pages/info/info_actions_menu.dart`）**：当该番剧存在记忆记录时，动态显示「清除弹幕源记忆」菜单项。
3. **设置 → 弹幕设置 → 弹幕来源（`lib/pages/settings/danmaku/danmaku_settings.dart`）**：
   - `自动沿用手动弹幕源`（总开关）
   - `已记忆的弹幕源`（列表弹窗使用定高 `SizedBox` + `ListView.builder`，无 `shrinkWrap`，支持逐番清除与「全部清除」）

核心文件：
- `lib/modules/danmaku/danmaku_source_memory.dart`
- `lib/repositories/danmaku_source_memory_repository.dart`
- 接入点：`lib/pages/player/controller/player_danmaku_controller.dart`、`lib/pages/player/danmaku_source_sheet.dart`、`lib/pages/video/video_controller.dart`、`lib/pages/player/player_controller.dart`、`lib/pages/player/player_item.dart`、`lib/pages/info/info_actions_menu.dart`、`lib/pages/settings/danmaku/danmaku_settings.dart`、`lib/core_module.dart`

---

## 4. 新增存储键与配置项默认值

所有新增键均完全独立，不复用、不修改任何既有存储键，零 Hive `TypeAdapter` 变更。

### 4.1 新增全局设置键（`GStorage` `setting` Box）

| SettingKey | 分组 | 类型 | 默认值 | 说明 |
|---|---|---|---|---|
| `prebufferEnabled` | `SettingGroup.player` | `bool` | `true` | 是否为在线番剧与 Jellyfin 启用起播预缓冲（本地/离线/低内存/SyncPlay 自动跳过） |
| `prebufferSeconds` | `SettingGroup.player` | `int` | `5` | 起播预缓冲目标时长（秒），可选档位 `3 / 5 / 8 / 15 / 30` |
| `danmakuRememberSource` | `SettingGroup.danmaku` | `bool` | `true` | 切换同番下一集时是否自动沿用上次手动选择的弹幕源 |

### 4.2 新增独立 Hive Box 与快照路径

| 存储位置 | 类型 / 格式 | 上限 | 说明 |
|---|---|---|---|
| `<ApplicationSupportDirectory>/hive/danmakuSourceMemory.hive` | `Box<String>`（JSON，`version: 1`） | 500 部番剧（单番最多 200 条分集覆盖，LRU 淘汰） | 键名 `bangumi:<bangumiId>`，存储系列弹幕源、集号偏移及分集覆盖表；可被备份与恢复导出/合并/覆盖 |
| `<ApplicationSupportDirectory>/backups/snapshots/snapshot_<epochMs>.json` | JSON（`kazumi.backup` v1） | 最多保留 5 份 | 每次恢复前自动生成的本地回滚快照；敏感凭据使用私有 `.snapshot.key` 加密 |
| `<ApplicationSupportDirectory>/backups/.snapshot.key` | 32 字节随机十六进制密钥 | 1 个文件 | 仅存放在应用私有目录，用于加密本地恢复快照内的敏感凭据 |

---

## 5. 质量门禁验证记录

| 检查项 | 命令 | 结果 |
|---|---|---|
| 静态分析 | `flutter analyze --no-pub` | **0 error / 0 warning**（仅含仓库既有 Flutter 3.50 `material.dart` 弃用提示等 210 条 `info`，本轮新增/修改代码无额外非 `material.dart` 提示） |
| 单元测试与组件测试 | `flutter test` | **399 passed / 0 failed**（原基线 351 + 新增 48：预缓冲 16、备份恢复与 DI/设置集成 16、弹幕源沿用 16） |
| Android arm64 Release | `flutter build apk --release --target-platform android-arm64` | **成功**，产物 `<repo>\build\app\outputs\flutter-apk\app-release.apk`（`33,129,491` 字节 / `31.6 MB`）<br>SHA256：`9F9190D00C82EAA1EC5D586892BFBA72B1CCB8864382A703176B2F096D4DAE83` |
| Windows Release | `flutter build windows --release` | **成功**，产物 `<repo>\build\windows\x64\runner\Release\kazumi.exe` |

---

## 6. 改动文件清单与回滚方式

### 6.1 本轮新增文件（13 个）

- `lib/services/player/prebuffer_gate.dart`
- `lib/pages/player/prebuffer_overlay.dart`
- `lib/services/backup/backup_crypto.dart`
- `lib/services/backup/backup_models.dart`
- `lib/services/backup/backup_service.dart`
- `lib/services/backup/backup_controller.dart`
- `lib/pages/settings/backup_settings_page.dart`
- `lib/modules/danmaku/danmaku_source_memory.dart`
- `lib/repositories/danmaku_source_memory_repository.dart`
- `test/prebuffer_gate_test.dart`
- `test/backup_restore_test.dart`
- `test/danmaku_source_memory_test.dart`
- `docs/FEATURES_ROUND2.md`

### 6.2 本轮修改文件（16 个）

- `lib/services/storage/settings_keys.dart`
- `lib/services/storage/storage.dart`
- `lib/plugins/plugins_controller.dart`
- `lib/services/jellyfin/jellyfin_service.dart`
- `lib/core_module.dart`
- `lib/pages/player/controller/player_playback_controller.dart`
- `lib/pages/player/controller/player_danmaku_controller.dart`
- `lib/pages/player/player_controller.dart`
- `lib/pages/player/player_item.dart`
- `lib/pages/player/danmaku_source_sheet.dart`
- `lib/pages/video/video_controller.dart`
- `lib/pages/info/info_actions_menu.dart`
- `lib/pages/settings/player_settings.dart`
- `lib/pages/settings/danmaku/danmaku_settings.dart`
- `lib/pages/settings/settings_page.dart`
- `lib/pages/settings/settings_module.dart`

### 6.3 精确回滚步骤

> 禁用 `git clean -fd`，避免误删前置改造的未提交文件。若在应用本轮前已对前置基线建立提交 `<prev-commit>`，在 PowerShell 中按以下显式路径回滚：

```powershell
# 1. 还原 16 个修改文件到本轮前提交 <prev-commit>
git checkout <prev-commit> -- `
  lib/services/storage/settings_keys.dart `
  lib/services/storage/storage.dart `
  lib/plugins/plugins_controller.dart `
  lib/services/jellyfin/jellyfin_service.dart `
  lib/core_module.dart `
  lib/pages/player/controller/player_playback_controller.dart `
  lib/pages/player/controller/player_danmaku_controller.dart `
  lib/pages/player/player_controller.dart `
  lib/pages/player/player_item.dart `
  lib/pages/player/danmaku_source_sheet.dart `
  lib/pages/video/video_controller.dart `
  lib/pages/info/info_actions_menu.dart `
  lib/pages/settings/player_settings.dart `
  lib/pages/settings/danmaku/danmaku_settings.dart `
  lib/pages/settings/settings_page.dart `
  lib/pages/settings/settings_module.dart

# 2. 精确删除本轮新增的 13 个文件
@(
  'lib/services/player/prebuffer_gate.dart',
  'lib/pages/player/prebuffer_overlay.dart',
  'lib/services/backup/backup_crypto.dart',
  'lib/services/backup/backup_models.dart',
  'lib/services/backup/backup_service.dart',
  'lib/services/backup/backup_controller.dart',
  'lib/pages/settings/backup_settings_page.dart',
  'lib/modules/danmaku/danmaku_source_memory.dart',
  'lib/repositories/danmaku_source_memory_repository.dart',
  'test/prebuffer_gate_test.dart',
  'test/backup_restore_test.dart',
  'test/danmaku_source_memory_test.dart',
  'docs/FEATURES_ROUND2.md'
) | ForEach-Object { if (Test-Path $_) { Remove-Item -LiteralPath $_ -Force } }

# 3. 清理空目录
if ((Test-Path 'lib/services/backup') -and -not (Get-ChildItem -LiteralPath 'lib/services/backup' -Force)) {
  Remove-Item -LiteralPath 'lib/services/backup' -Force
}

# 4. 验证状态
git status --short
```

> 运行时残留说明：回滚后 `setting.hive` 中新增的 3 个独立键会被旧版本自动忽略；`<ApplicationSupportDirectory>/hive/danmakuSourceMemory.hive`（及 `.lock`）与 `<ApplicationSupportDirectory>/backups/` 目录可按需删除，不影响既有追番、历史、播放记忆与 WebDAV 同步数据。

---

## 7. 三个功能的默认可感知行为变化

- **起播预缓冲**：打开在线番剧或 Jellyfin 视频时会先展示短暂的居中预缓冲进度卡（默认缓冲 5 秒，支持随时点「立即播放」，弱网停滞 4 秒或总耗时达 8 秒自动直接起播），画面稳定后再开始播放；本地与离线文件保持零等待直接起播。
- **备份与恢复**：默认不改变任何日常播放或同步行为，仅在「设置 → 备份与恢复」新增主动导出（默认不含敏感凭据、可选密码加密）、合并/覆盖恢复与恢复前自动快照回滚入口。
- **弹幕源自动沿用**：未手动切换弹幕源的番剧保持原有默认匹配不变；一旦某集手动换过弹幕源，同一番剧切至后续分集时将自动沿用该源，若新集无对应弹幕则自动回退默认源并弹出轻提示。
