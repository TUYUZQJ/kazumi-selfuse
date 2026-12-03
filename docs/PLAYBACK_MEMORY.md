# Kazumi 播放体验改造文档（字幕定位与外观 / 音轨偏好与记忆 / 解码与转码切换）

> 基线：既有四轮改造之上（本地播放、Jellyfin 多地址、布局微调、导航栏与媒体库、搜索镜像回退）  
> 目标：在不改变 Kazumi 配色/字体/圆角体系、不破坏弹幕/SyncPlay/WebDAV/搜索/导航/本地播放/Jellyfin 既有逻辑的前提下，实现字幕自动贴底与全局外观、按内容与系列记忆字幕/音轨、首选音轨语言自动匹配，以及本地/Jellyfin 固定片源下的即时解码方式切换与 Jellyfin 转码档位原地换源。

---

## 1. 新增存储键结构

本次改造严格遵守「新键独立、旧键兼容、零 Hive `TypeAdapter` 变更」原则：

- 所有既有 `SettingsKeys`（`subtitleFontSize`、`subtitleScale`、`subtitleBottomPadding`、`hAenable`、`hardwareDecoder` 等）保持原名与原语义不变。
- `lib/hive_registrar.g.dart` 与全部 `.g.dart` 生成文件零改动。

### 1.1 全局设置键（`GStorage` 既有 `setting` Box，`SettingGroup.player`）

| SettingKey | 类型 | 默认值 | 说明 |
|---|---|---|---|
| `subtitleFontScale` | `double` | `1.0` | 全局字幕字号倍率（`0.5 ~ 2.0`）。竖屏基准 `22sp`，横屏按画面高度 `6%`（钳制 `20~42sp`）自适应后乘以该倍率；`libass` 模式同步映射至 `sub-scale` |
| `subtitleBottomMarginPortrait` | `double` | `32.0` | 竖屏默认底部边距（`0 ~ 120 dp`，默认 `32dp`） |
| `subtitleBottomMarginLandscape` | `double` | `48.0` | 横屏默认底部边距（`0 ~ 120 dp`，默认 `48dp`） |
| `subtitleOutlineWidth` | `double` | `2.0` | 字幕描边宽度（`0.0 ~ 4.0`，`0` 为关闭） |
| `subtitleShadowEnabled` | `bool` | `true` | 字幕阴影开关 |
| `subtitleBackgroundOpacity` | `double` | `0.35` | 字幕背景底条不透明度（`0.0 ~ 0.85`，`0` 为关闭） |
| `preferredAudioLanguages` | `String` | `''` | JSON 有序数组 `[{"id":"zh","enabled":true}, ...]`，仅在 `audioSelectionMode == 'languagePriority'` 时生效；为空时解析为 `zh > ja > en > orig > other` |
| `audioSelectionMode` | `String` | `''` | 音轨自动选择模式独立键：`originalFirst` / `languagePriority`；为空或不存在时（含已有 `preferredAudioLanguages` 的老用户升级场景）一律默认解析为 `AudioSelectionMode.originalFirst` |
| `rememberManualAudioSelection` | `bool` | `true` | 记住手动选择的音轨开关；开启时按「单视频 > 同系列 > 全局策略」恢复手动选择，关闭时不写入也不读取音轨记忆 |
| `playerDecodeMode` | `String` | `''` | 解码方式偏好：`auto` / `hardware` / `software`；为空时兼容回退至旧键 `hAenable`（`true -> auto`、`false -> software`） |

### 1.2 按视频 / 系列记忆存储（独立 Hive `Box<String>`：`playbackMemory`）

文件位于 `<ApplicationSupportDirectory>/hive/playbackMemory.hive`（与 `histories`、`localHistory` 及 WebDAV 同步完全物理隔离）。遵守 `SettingsKeys.privateMode`（隐身模式开启时不写入新记忆）。

#### 键名命名空间与 LRU 上限

| 命名空间 | 键名格式 | 覆盖场景 | LRU 上限 |
|---|---|---|---|
| 单视频记忆 | `video:local:<sha256前20位>` | 本地文件（基于归一化路径或 `content://` URI） | `video:*` 合计最多 500 条 |
| 单视频记忆 | `video:jellyfin:<itemId>` | Jellyfin 电影或剧集单集 | 同上 |
| 单视频记忆 | `video:bangumi:<bangumiId>:<road>:<episode>` | 在线 / 离线番剧单集 | 同上 |
| 系列记忆 | `series:local:<sha256前20位>` | 同目录本地视频（基于父目录路径） | `series:*` 合计最多 200 条 |
| 系列记忆 | `series:jellyfin:<seriesId>`（无 `seriesId` 时回退 `series:jellyfin_title:<hash>`） | 同一 Jellyfin 剧集（电影不写入系列记忆） | 同上 |
| 系列记忆 | `series:bangumi:<bangumiId>` | 同一番剧条目 | 同上 |

#### JSON 数据格式（`PlaybackMemoryRecord`，`version: 1`）

```json
{
  "version": 1,
  "updatedAtMs": 1733139000000,
  "subtitle": {
    "disabled": false,
    "externalPath": "/storage/emulated/0/Videos/Show/ep01.chs.ass",
    "externalTitle": "简体中文 (ASS)",
    "externalStreamIndex": 3,
    "trackId": "2",
    "trackLanguage": "chi",
    "trackTitle": "简体中文",
    "trackCodec": "ass",
    "delaySeconds": 0.5,
    "fontScale": 1.2
  },
  "audio": {
    "disabled": false,
    "trackId": "2",
    "trackLanguage": "jpn",
    "trackTitle": "Japanese 5.1",
    "trackCodec": "flac",
    "jellyfinStreamIndex": 2
  }
}
```

> 安全与继承清洗规则：
> 1. 写入与读取 `externalPath` 时均自动剥离 HTTP(S) 查询串中的敏感令牌参数（`api_key` / `ApiKey` / `X-Emby-Token` / `access_token` / `token` 等，保留路径与 `static=true` 等非敏感查询参数），避免凭据落盘并兼容清理历史旧数据；Jellyfin 外挂字幕重新加载时由 `JellyfinService` 使用当前有效地址与当前会话令牌重新签名。
> 2. 传播到 `series:*` 记忆时，通过 `SubtitleMemoryRecord.forSeriesInheritance()` 自动去除单文件专属的 `externalPath` 与 `delaySeconds`，仅沿用语言/标题/编码、关闭状态与 `fontScale`，防止将第 1 集的外挂文件或时间偏移误套到第 2 集。

---

## 2. 优先级规则与字幕贴底策略

### 2.1 字幕记忆优先级

`单视频记忆 (video:*)` > `剧集/系列记忆 (series:*)` > `全局默认 (SettingsKeys.*)`

- **外挂字幕文件**：单视频记忆的外挂路径优先于历史记忆与同目录扫描；Jellyfin 外挂字幕按 `streamIndex` / 标题 / 语言 / 编码跨集或跨多地址匹配。
- **内嵌字幕轨 / 关闭字幕**：若单视频或系列记忆了「关闭字幕」（`disabled: true`），打开时自动切至 `SubtitleTrack.no()` 且不强行激活外挂字幕（仍静默挂入列表供手动开启）。
- **字号倍率**：播放页调整字号倍率默认按当前视频与系列记住，并提供「保存为全局默认」「恢复全局默认字号」一键操作。
- **时间偏移（`sub-delay`）**：仅按单视频记忆恢复，不跨集污染。

### 2.2 音轨自动选择策略与优先级

`单视频记忆 (video:*)` > `剧集/系列记忆 (series:*)` > `全局偏好策略 (audioSelectionMode)` > `媒体默认轨`

- 用户手动选过的音轨永远优先于自动策略，除非在设置页关闭「记住手动选择」（`SettingsKeys.rememberManualAudioSelection = false`）。
- 入口：「设置 → 播放设置 → 音轨设置 → 首选音轨语言」（`lib/pages/settings/audio_language_settings_page.dart`）：
  - 顶部单选模式：`原声优先（推荐）` / `指定语言优先`
  - 仅在选中「指定语言优先」时展开可拖拽排序的 5 组语言偏好列表
  - 底部提供「记住手动选择」开关

#### 策略枚举与默认值（`AudioSelectionMode`）

| 枚举值 | 持久化键 `audioSelectionMode` | 默认行为 | 说明 |
|---|---|---|---|
| `AudioSelectionMode.originalFirst` | `'originalFirst'`（空值/缺失默认） | **默认模式**（新装与老用户升级均默认启用） | 优先片源原声（日漫日语、美剧英语等），自动跳过所有配音轨 |
| `AudioSelectionMode.languagePriority` | `'languagePriority'` | 可选模式 | 保留原 `preferredAudioLanguages` 顺序匹配逻辑（默认 `中文 > 日语 > 英语 > 原声/默认 > 其它`） |

> **老用户升级兼容**：已有 `preferredAudioLanguages` 键但不存在 `audioSelectionMode` 键的老用户，`loadAudioSelectionMode()` 仅读取 `audioSelectionMode` 并默认返回 `AudioSelectionMode.originalFirst`，不会因为读到旧语言列表而退回「中文优先」。切换为「指定语言优先」时仍可保留原排序列表。

#### `originalFirst` 五步判定顺序与配音轨排除

**配音轨硬排除规则（贯穿全部步骤）**：
- 通过 FFmpeg/MPV `disposition.dub` 标记或标题关键词（`dub`/`dubbed`/`dubbing`/`fandub`/`mvo`/`dvo`/`avo`/`配音`/`中配`/`国配`/`粤配`/`英配`/`日配`/`俄配`/`吹替`/`译制`/`дубляж`/`озвучка`/`doblaje`/`doublage` 等）识别配音轨。
- 凡是**语言与原声不符且被标注为配音（dub）**的音轨（以及本地文件无 `OriginalLanguage` 时任何显式标注为配音且未标 `original` 的音轨），在全部 5 步中一律排除，绝不被自动选中。

在排除违规配音轨后的候选集中，严格按以下 5 步依次判定：
1. **默认或原声标记/关联**：
   - 本地文件：解析 libmpv `track-list` 中 FFmpeg `disposition` 的 `default` / `original` 标记及标题原声关键词（`原声`/`原音`/`原版`/`original`）。
   - Jellyfin：结合 `MediaStreams` 的 `IsDefault` 与条目 `OriginalLanguage` 校验（若某音轨虽标 `IsDefault` 但语言与已知 `OriginalLanguage` 冲突，则忽略该 `IsDefault` 交由第 2 步处理）。
2. **音轨语言 == 媒体原始语言**：读取 Jellyfin 条目（或所属 Series）的 `OriginalLanguage` 元数据并归一化比对（`zh/chi/zho`、`ja/jpn`、`en/eng` 等自动等价）；本地文件拿不到原始语言时跳过此步。
3. **日语或英语兜底**：音轨语言归一化为 `ja` 或 `en`（覆盖绝大多数日漫与美剧），按容器顺序优先非评论主音轨。
4. **第一条未被标记为配音的音轨**：按容器顺序选取第一条非 dub 音轨（同级优先非评论/解说副音轨）。
5. **兜底**：选取第一条未排除的可用音轨；若全部音轨均属于语言与原声不符的配音轨，则返回 `null`（不主动切到配音轨）。

#### 验证结果（自动化单测 + 独立校验脚本）

| 编号 | 测试场景 | 预期结果 | 实测结果 |
|---|---|---|---|
| 1 | 本地 MKV：英语 `default` 轨 + 5 条俄语配音 + 1 条中文配音 | 选中英语（轨 1，`originalFirst`） | **PASS**（选中轨 1 `eng`） |
| 2 | Jellyfin 剧集：`OriginalLanguage=zh`，仅中文轨（`IsDefault=false`） | 选中中文（轨 1，`originalFirst`） | **PASS**（选中轨 1 `chi`） |
| 3 | 西班牙语 + 俄语配音，无 `default` 标记（正序/反序均测） | 选中西班牙语（第一条非配音，`originalFirst`） | **PASS**（均选中 `spa`） |
| 4 | 用户手动选过第 3 条后再次打开同一视频 | 恢复第 3 条（`videoMemory`） | **PASS**（选中轨 3 `videoMemory`） |
| 5 | 同一 Series 第 2 集无单集记忆 | 沿用第 1 集选择（轨 3，`seriesMemory`） | **PASS**（选中轨 3 `seriesMemory`） |
| 6 | 扩展边界：配音轨误标 `default=true` / 非原声轨误标 `IsDefault` / 全配音阻断 / 关闭「记住手动选择」 / 老用户无 `audioSelectionMode` 键 | 严格跳过配音、尊重 `OriginalLanguage`、关闭记忆回退自动策略、老用户默认 `originalFirst` | **PASS**（全部通过） |

### 2.3 字幕自动贴底实现

- **ASS / libass 原生渲染（`effectiveLibass == true`）**：
  - 固定设置 `sub-pos=100` 锚定画面底部，避免旧版 `sub-pos=75..94` 将字幕抬至画面中部挡脸。
  - 通过 `sub-ass-force-style=MarginV=<N>` 与 `sub-ass-style-overrides=MarginV=<N>` 对 ASS 应用底部安全边距，并同步设置 `sub-margin-y`、`sub-scale`、`sub-font-size`、`sub-border-size`、`sub-shadow-offset`、`sub-back-color`、`sub-border-style`。
  - `PlayerItemSurface` 监听横竖屏与安全区变化并去重回调 `PlayerTrackController.updateViewportMetrics`，旋转屏幕即时切换竖屏（默认 `32dp`）与横屏（默认 `48dp` + 手势条安全区）参数。
- **SRT / Flutter 文字叠加模式（`effectiveLibass == false`）**：
  - `SubtitleViewConfiguration` 显式设置 `textScaler: TextScaler.noScaling`，消除 `media_kit_video` 默认按 `1920×1080` 面积开方缩小导致竖屏字号过小的问题。
  - 竖屏默认等效 `22sp × fontScale`，横屏按 `viewportHeight × 6% × fontScale` 自适应；底部 `EdgeInsets` 留出配置边距 + 手势条安全区，并在控制栏展开时平滑避让控制栏高度。
  - 通过 `GlobalKey<VideoState>.currentState?.setSubtitleViewPadding(...)` 实时刷新 `SubtitleView` 边距，无需重建播放器或重开视频。

---

## 3. 解码方式切换与 Jellyfin 转码档位

### 3.1 入口显示条件（替换原「超分辨率 / 画质档位」位置）

| 播放模式 | 原「超分辨率」入口 | 「解码方式」入口 | 「转码档位」入口 |
|---|---|---|---|
| 在线番剧（规则源）/ 离线番剧 | **保留不变** | 不显示 | 不显示 |
| 本地文件播放 | **隐藏** | **原位显示**（`自动 / 硬解 / 软解` + 实际解码器） | 不显示 |
| Jellyfin 直链播放 | **隐藏** | **原位显示**（`自动 / 硬解 / 软解` + 实际解码器） | 不显示 |
| Jellyfin 转码播放 | **隐藏** | 显示 | **显示**（原地切换码率/分辨率） |

### 3.2 解码方式即时切换实现

1. **优先运行时切换（零重建）**：在 `gpu` / `gpu-next` 及全部桌面渲染器下，直接对 libmpv 执行 `setProperty('hwdec', targetHwdec)`：
   - `自动` -> `auto-safe`
   - `硬解` -> `mediacodec,mediacodec-copy`（Android）/ 对应平台硬解列表或用户配置的解码器
   - `软解` -> `no`
2. **实际解码器探测**：通过 `NativePlayer.observeProperty('hwdec-current', ...)` 结合 `video-format` / `track.video.codec` 实时输出状态（如 `hardware · mediacodec` 或 `software · h264`）显示在解码菜单下方。
3. **无缝回退重建**：仅当 Android 视频渲染器为 `mediacodec_embed` 且用户切换为「软解」时（`mediacodec_embed` 仅支持硬件表面），自动快照当前进度、播放状态、倍速、音轨、字幕轨/外挂字幕与偏移，切换至 `vo=gpu` + `hwdec=no` 重建后无缝恢复进度与轨道。

### 3.3 Jellyfin 转码档位原地换源（不重建 `Player`）

- 仅当 `VideoPageController.isJellyfinTranscoding == true` 时展示「转码档位」（`自动 · 20 Mbps`、`1080p · 12 Mbps`、`1080p · 8 Mbps`、`720p · 4 Mbps`、`480p · 1.5 Mbps`）。
- 切换时调用 `JellyfinService.resolvePlayback(..., maxStreamingBitrate, maxVideoHeight, forceTranscode: true)` 重新请求 `/Items/{itemId}/PlaybackInfo`，再经由 `PlayerController.switchMediaInPlace` -> `PlayerPlaybackController.switchMediaInPlace` 在**同一个 `Player` 与 `VideoController` 实例**上执行 `player.open(Media(newUrl, start: currentPosition, httpHeaders: headers), play: wasPlaying)`，同时保留倍速与字幕/音轨状态并轮换 Jellyfin `PlaySessionId`，避免重建播放器导致的黑屏与重新初始化。

---

## 4. 改动文件清单与回滚步骤

### 4.1 本轮新增文件（7 个）

- `lib/modules/player/playback_memory_models.dart`
- `lib/repositories/playback_memory_repository.dart`
- `lib/pages/player/controller/player_audio_preference.dart`
- `lib/pages/player/controller/player_decode_mode.dart`
- `lib/pages/settings/audio_language_settings_page.dart`
- `test/playback_memory_and_preferences_test.dart`
- `docs/PLAYBACK_MEMORY.md`

### 4.2 本轮修改文件（19 个）

- `lib/services/storage/settings_keys.dart`
- `lib/services/storage/storage.dart`
- `lib/core_module.dart`
- `lib/modules/jellyfin/jellyfin_models.dart`
- `lib/services/jellyfin/jellyfin_service.dart`
- `lib/pages/video/video_playback_args.dart`
- `lib/pages/video/video_controller.dart`
- `lib/pages/jellyfin/jellyfin_series_page.dart`
- `lib/pages/player/controller/player_models.dart`
- `lib/pages/player/controller/player_subtitle_style.dart`
- `lib/pages/player/controller/player_track_controller.dart`
- `lib/pages/player/controller/player_playback_controller.dart`
- `lib/pages/player/player_controller.dart`
- `lib/pages/player/player_item.dart`
- `lib/pages/player/player_item_panel.dart`
- `lib/pages/player/player_item_surface.dart`
- `lib/pages/player/player_track_subtitle_sheet.dart`
- `lib/pages/settings/player_settings.dart`
- `lib/pages/settings/settings_module.dart`

### 4.3 回滚步骤（显式路径还原，禁用 `git clean -fd`）

若已在本轮之前为既有四轮改造建立了基线提交 `<prev-commit>`，可在 PowerShell 中执行以下命令精确回滚本轮全部改动：

```powershell
# 1. 还原全部修改文件到基线提交 <prev-commit>
git checkout <prev-commit> -- `
  lib/services/storage/settings_keys.dart `
  lib/services/storage/storage.dart `
  lib/core_module.dart `
  lib/modules/jellyfin/jellyfin_models.dart `
  lib/services/jellyfin/jellyfin_service.dart `
  lib/pages/video/video_playback_args.dart `
  lib/pages/video/video_controller.dart `
  lib/pages/jellyfin/jellyfin_series_page.dart `
  lib/pages/player/controller/player_models.dart `
  lib/pages/player/controller/player_subtitle_style.dart `
  lib/pages/player/controller/player_track_controller.dart `
  lib/pages/player/controller/player_playback_controller.dart `
  lib/pages/player/player_controller.dart `
  lib/pages/player/player_item.dart `
  lib/pages/player/player_item_panel.dart `
  lib/pages/player/player_item_surface.dart `
  lib/pages/player/player_track_subtitle_sheet.dart `
  lib/pages/settings/player_settings.dart `
  lib/pages/settings/settings_module.dart

# 2. 精确删除本轮新增的 7 个文件
@(
  'lib/modules/player/playback_memory_models.dart',
  'lib/repositories/playback_memory_repository.dart',
  'lib/pages/player/controller/player_audio_preference.dart',
  'lib/pages/player/controller/player_decode_mode.dart',
  'lib/pages/settings/audio_language_settings_page.dart',
  'test/playback_memory_and_preferences_test.dart',
  'docs/PLAYBACK_MEMORY.md'
) | ForEach-Object { if (Test-Path $_) { Remove-Item -LiteralPath $_ -Force } }

# 3. 清理空目录
if ((Test-Path 'lib/modules/player') -and -not (Get-ChildItem -LiteralPath 'lib/modules/player' -Force)) {
  Remove-Item -LiteralPath 'lib/modules/player' -Force
}

# 4. 校验工作区状态
git status --short
```

> 运行时残留说明：`setting.hive` 中新增的 8 个设置键回滚后会被旧版自动忽略，无需清空设置；独立记忆文件 `<ApplicationSupportDirectory>/hive/playbackMemory.hive`（与 `.lock`）可按需删除，不影响在线历史、本地历史与 WebDAV 同步。
