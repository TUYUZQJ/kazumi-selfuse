# 设置页全局搜索与定位说明（SETTINGS_SEARCH）

本文档说明设置页全局搜索的索引构建方式、中英/拼音首字母别名表、评分匹配规则，以及在不改动现有 18 个设置子页结构与路由前提下的自动滚动与高亮定位实现。

---

## 一、架构与零侵入原则

1. **不改动现有子页结构与路由**：
   - `lib/pages/settings/settings_module.dart` 全部既有路由原封不动。
   - 现有全部设置子页（播放、解码器、渲染器、超分、音轨语言、弹幕、弹幕屏蔽、操作快捷键、规则管理、下载、Jellyfin、漫画服务器、NeoSekai、外观、帧率、界面、导航栏、同步、Bangumi、WebDAV、网络代理、更新、存储、日志、备份与恢复、关于、致谢）均未改动其布局结构与路由契约。
2. **双布局统一搜索入口**：
   - 宽屏（桌面/平板分栏）：搜索框固定在左侧导航栏顶部，输入即在左侧列表实时展示跨所有子页的过滤结果，点击直接切换/推入右侧 `RouterOutlet` 并定位高亮。
   - 窄屏（移动端单栏）：搜索框固定在 `SettingsIndexPage` 顶部，输入即实时替换为全局过滤结果列表，点击直接推入对应子页并定位高亮；返回时保留当前搜索词，便于继续查看其他匹配项。
3. **清晰空态**：
   - 无匹配项时展示明确空态提示：`未找到与「<关键词>」相关的设置项`、搜索建议文案及「清空搜索」快捷按钮。

---

## 二、搜索索引构建与评分算法

索引定义与检索实现位于 `lib/pages/settings/settings_search_index.dart`：

- **数据结构（`SettingsSearchEntry`）**：
  - `id`：全局唯一标识
  - `title`：设置项名称或子页标题
  - `pageTitle`：所属子页名称（用于面包屑展示与搜索匹配）
  - `groupTitle`：所属一级分组名（`播放` / `资源` / `应用` / `其他`）
  - `sectionTitle`：所属子页内分组名（如 `解码与渲染`、`播放行为`、`界面增强`、`访问加速`、`备份与恢复` 等）
  - `description`：设置项说明文案
  - `route`：目标子页路由（如 `/settings/player`、`/settings/player/decoder`、`/settings/bangumi/`）
  - `categoryPath`：对应侧边栏主分类路由（用于宽屏二次路由导航后按返回键正确回到所属主分类）
  - `aliases`：中文同义词、英文关键词、拼音首字母列表
  - `highlightLabel`：跳转后需要定位与高亮的目标控件标题（默认为 `title`；对于以 `ContentSection` 分组的页面如快捷键页则指向对应分组标题）

- **覆盖范围**：
  - 覆盖全部 4 个一级分组、16 个主设置页 + 11 个嵌套子页（共 **27 条设置路由**、**90+ 条索引记录**），涵盖子页标题、分组名、各设置项名称与说明文字，以及新增的「双击左右快进快退」「双击快进步长」「双指点击截图」。

- **匹配与排序规则（`searchSettings`）**：
  - 支持空白分隔的多关键词联合查询（如 `字幕 颜色`、`danmaku color`），所有分词均须在条目的任一字段或别名中命中。
  - 权重排序：标题精确匹配（120）> 标题前缀（96）> 别名精确匹配（92）> 标题包含（80）> 别名前缀（74）> 子页标题 > 别名包含（58）> 分组名 > 说明文字。
  - 短 ASCII 词（长度 ≤ 2，如 `yl`、`dm`、`dl`、`bf`、`sr`）在别名中按精确/前缀匹配、在正文中按词首边界匹配，避免在长英文词中间产生无关误命中。

---

## 三、核心高频设置别名表（节选，共覆盖 50+ 项）

| 设置项 / 子页 | 目标路由 | 英文别名 | 拼音首字母 / 中文别名 |
|---|---|---|---|
| 音量快捷键 / 滑动手势 / 精简播放提示 | `/settings/keyboard`, `/settings/player`, `/settings/interface` | `volume`, `mute`, `sound`, `brightness`, `gesture` | `yl`, `yinliang`, `jy`, `ld`, `hdss`, `音量`, `亮度` |
| 硬件解码 | `/settings/player` | `hwdec`, `hardware`, `decode`, `decoder` | `yjjm`, `yingjie`, `硬解` |
| 硬件解码器 | `/settings/player/decoder` | `decoder`, `mediacodec`, `d3d11va`, `nvdec`, `vulkan`, `vaapi`, `videotoolbox` | `yjjmq`, `jmq`, `解码器` |
| 视频渲染器 | `/settings/player/renderer` | `renderer`, `gpu`, `gpu-next`, `vulkan`, `opengl`, `mediacodec_embed` | `spxrq`, `xrq`, `xr`, `渲染器` |
| 超分辨率 | `/settings/player/super` | `super resolution`, `anime4k`, `upscale`, `shader`, `sr`, `4k` | `cfbl`, `cf`, `超分` |
| 双击左右快进快退 | `/settings/player` | `double tap`, `seek`, `fast forward`, `rewind` | `sjkj`, `sj`, `kj`, `kt`, `双击快进`, `双击快退` |
| 双击快进步长 | `/settings/player` | `double tap step`, `seek step`, `seconds` | `sjkjbc`, `kjbc`, `bc`, `快进步长` |
| 双指点击截图 | `/settings/player` | `two finger`, `screenshot`, `capture` | `szjt`, `szdjjt`, `jt`, `双指截图`, `截屏` |
| 低内存模式 | `/settings/player` | `low memory`, `memory`, `ram`, `cache` | `dnc`, `dncms`, `省内存`, `内存` |
| 低延迟音频 | `/settings/player` | `opensles`, `audio`, `latency` | `dycyp`, `yp`, `音频延迟` |
| 起播预缓冲 / 预缓冲时长 | `/settings/player` | `prebuffer`, `buffer`, `buffer time` | `yhc`, `qbyhc`, `hc`, `缓冲` |
| 自动进入画中画 | `/settings/player` | `pip`, `picture in picture` | `hzh`, `zdjrhzh`, `小窗` |
| 默认倍速 / 长按倍速 | `/settings/player` | `speed`, `playback speed`, `long press speed` | `mrbs`, `cabs`, `bs`, `倍速` |
| 首选音轨语言 | `/settings/player/audio-language` | `audio`, `track`, `language`, `original`, `dub` | `yg`, `sxygyy`, `音轨`, `原声优先` |
| 原生 ASS/SRT 字幕渲染 / 字号 / 颜色等 | `/settings/player` | `subtitle`, `libass`, `ass`, `srt`, `font size`, `color` | `zm`, `zhbl`, `zmys`, `zmmb`, `字幕` |
| 弹幕设置 / 关键词屏蔽 / 简繁转换等 | `/settings/danmaku`, `/settings/danmaku/shield` | `danmaku`, `bullet`, `shield`, `regex`, `bilibili`, `dandanplay` | `dm`, `dmsz`, `gjcpb`, `dmpb`, `jfzh`, `弹幕` |
| 操作设置（快捷键） | `/settings/keyboard` | `keyboard`, `shortcut`, `hotkey`, `keymap` | `czsz`, `kjj`, `aj`, `快捷键` |
| 规则管理 / 规则仓库 | `/settings/plugin`, `/settings/plugin/shop` | `plugin`, `rules`, `source`, `plugin shop` | `gzgl`, `gzck`, `gz`, `插件` |
| 下载设置 / 下载位置 / 并发 | `/settings/download-settings` | `download`, `offline`, `concurrency`, `directory`, `path` | `xz`, `xzsz`, `xzwz`, `xzml`, `bf`, `下载` |
| Jellyfin 服务器 | `/settings/jellyfin` | `jellyfin`, `nas`, `emby`, `media server` | `jf`, `媒体服务器` |
| 漫画服务器 | `/settings/manga-servers` | `komga`, `kavita`, `manga` | `mh`, `mhfwq`, `漫画`, `书库` |
| NeoSekai 源 | `/settings/neosekai` | `neosekai`, `manga`, `novel`, `asmr` | `ns`, `小说`, `音声` |
| 外观设置 / 深色模式 / 动态配色 / OLED / 屏幕帧率 | `/settings/theme`, `/settings/theme/display` | `theme`, `dark mode`, `dynamic color`, `material you`, `oled`, `fps`, `hz`, `font` | `wg`, `zt`, `ssms`, `yjms`, `dtps`, `pmzl`, `zl`, `刷新率` |
| 界面设置 / 导航栏 / 界面增强 | `/settings/interface`, `/settings/interface/navigation` | `interface`, `ui`, `navigation`, `nav`, `tab`, `capsule`, `wavy`, `immersive`, `rating` | `jm`, `dhl`, `qdjm`, `xspf`, `xfxy`, `jnys`, `bljdt`, `cjsbtl` |
| 同步设置 / Bangumi / WebDAV | `/settings/sync`, `/settings/bangumi/`, `/settings/webdav/` | `sync`, `bangumi`, `bgm`, `webdav`, `cloud` | `tb`, `zftb`, `dsbtb`, `云盘` |
| 网络设置 / 访问加速 / 代理配置 | `/settings/proxy`, `/settings/proxy/editor` | `network`, `proxy`, `mirror`, `ech`, `gh-proxy`, `gitcode` | `wl`, `dl`, `qydl`, `dlpz`, `镜像`, `代理` |
| 更新设置 / 更新源 | `/settings/update` | `update`, `upgrade`, `auto update`, `manifest`, `wifi` | `gx`, `zdgx`, `gxy`, `jcgx`, `更新` |
| 存储与日志 / 清除图片缓存 / 错误日志 | `/settings/storage`, `/settings/storage/logs` | `storage`, `cache`, `clear cache`, `logs`, `crash` | `cc`, `qchc`, `hc`, `rz`, `cwrz`, `日志` |
| 备份与恢复 / 自动快照 | `/settings/backup` | `backup`, `restore`, `export`, `import`, `snapshot`, `rollback` | `bf`, `hf`, `dcbf`, `kz`, `hg`, `备份`, `快照` |
| 关于 / 致谢 | `/settings/about`, `/settings/about/credits` | `about`, `version`, `license`, `credits` | `gy`, `bb`, `zx`, `开源` |

---

## 四、跳转与滚动高亮定位实现

核心协作链路位于 `lib/bean/settings/settings_search_highlight.dart`、`lib/bean/settings/settings_detail_scaffold.dart`、`lib/bean/settings/settings_list.dart`、`lib/bean/widget/content_section.dart` 与 `lib/pages/settings/settings_page.dart`：

1. **路由跳转**：
   - 在 `SettingsPage` 中维护 `SettingsSearchHighlightController` 并通过既有 `SettingsPaneScope`（新增可选字段 `searchHighlight` 与 `currentRoute`）向下透传给整个 `RouterOutlet`。
   - 宽屏下：目标为一级主分类时复用 `_replaceCategory`；目标为嵌套子页（如 `/settings/player/decoder`、`/settings/bangumi/`）时先 `outlet.navigate(categoryPath)` 再 `outlet.push(route)`，确保点击返回可平滑回到所属主分类。
   - 窄屏下：直接调用 `_pushCategory(route)` 将目标子页推入 `RouterOutlet`。
2. **懒加载列表滚动定位（`SettingsList`）**：
   - `SettingsList` 内部持有 `ScrollController` 并监听 `SettingsPaneScope.of(context)?.searchHighlight`。
   - 收到指向当前路由的 `SettingsSearchFocusRequest` 后，若目标条目位于屏幕外尚未被 `ListView.builder` 构建，则先估算目标分组索引占比跳转，再按视口高度逐帧步进（调用 `WidgetsBinding.instance.ensureVisualUpdate()` 确保即时驱动下一帧），直到目标控件挂载并回调 `markTargetLocated(requestId)` 即刻停止。
3. **精确定位与视觉高亮（`SettingsSearchHighlightTarget`）**：
   - 统一封装于通用组件 `SettingsTile`（同时自动覆盖 `SettingsDropdownTile` 与开关/单选瓦片）、`SettingsSliderTile`、`SettingsSection` 与 `ContentSection` 内部，无需逐一修改 18 个设置子页。
   - 目标挂载匹配时调用 `Scrollable.ensureVisible(context, alignment: 0.25, duration: 300ms)` 将条目平滑滚动至视口上方 1/4 视觉焦点位，并以 Material 3 `primary` 边框与半透明前景底色高亮约 `2.2s` 后自动淡出（同时尊重系统 `disableAnimations` 无障碍设置）。

---

## 五、测试文件

- `test/settings_search_test.dart`：覆盖索引完整性与路由覆盖率、中/英/拼音首字母别名检索、分组与说明检索、多词检索、空结果空态 UI、`SettingsList` 离屏自动滚动与高亮验证，以及 `ContentSection`（`KeyboardSettingsPage`）高亮验证。
