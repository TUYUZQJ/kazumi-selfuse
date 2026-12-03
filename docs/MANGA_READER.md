# Kazumi 本地漫画阅读器设计、实现与验收文档

> 工程基线：`Kazumi 2.4.8+20408`（Flutter `3.50.1` / Dart `3.14.0`）  
> 约束核查：未改动视频播放、字幕、音轨、Jellyfin、备份恢复、弹幕、自动更新逻辑；未改动配色、字体与圆角体系；未引入 `BackdropFilter`、`ImageFilter.blur`、`ShaderMask` 与 `shrinkWrap: true` 列表。

---

## 1. 入口与整体组织

- **主入口（推荐）**：底部导航「**媒体库**」（`/tab/library/`，`MediaLibraryPage`）顶部 40dp `ConnectedButtonGroup<MediaLibrarySegment>` 新增第三分段「**本地漫画**」（与 `Jellyfin`、`本地文件` 并列），底部导航仍维持原有 5 个 Tab，不破坏既有导航自定义配置与排序测试。
- **辅助入口**：在「我的 → 本地播放」（`/local/`，`LocalPage`）的 `SysAppBar` 右上角增加漫画图标入口，点击跳转独立漫画书架页 `/manga/`。
- **独立路由模块**（`lib/pages/manga/manga_module.dart`）：
  - `/manga/`：`MangaLibraryPage`（复用 `LibraryMangaView`）
  - `/manga/detail`：`MangaDetailPage`（章节列表、继续阅读、从头开始、隐藏/取消隐藏）
  - `/manga/reader`：`MangaReaderPage`（沉浸式漫画阅读器）
- **交互路径**：
  - **首次使用**（未添加目录）：打开 App → 点「媒体库」→ 切「本地漫画」→ 点「选择目录」（或点「打开 CBZ/ZIP」直接打开压缩包）→ 点击漫画卡片开始阅读（单章直达阅读器，多章进入章节页点「开始阅读」或第一章）。
  - **已添加目录（日常续读）**：打开 App → 点「媒体库」→ 切「本地漫画」→ 点击漫画（单章直达，共 3 步；多章进详情点「继续阅读 / 第 1 话」，共 4 步）。

---

## 2. 目录与压缩包识别规则

核心实现位于 `lib/modules/manga/manga_models.dart`、`lib/services/manga/manga_scanner_service.dart` 与 `lib/services/manga/manga_archive_service.dart`。

### 2.1 支持格式与噪声过滤
- **图片格式**（不区分大小写）：`jpg`、`jpeg`、`png`、`webp`、`gif`、`avif`。
  - 注：`jpg/jpeg/png/webp/gif` 在全平台原生支持；`avif` 取决于平台/引擎解码器（如 Android 12+），若设备不支持某张图片解码，阅读器单页降级为可重试错误卡片而不崩溃。
- **压缩包格式**：`cbz`、`zip`（纯 Dart 读取，无需平台通道）。
- **忽略规则**（`isIgnoredMangaEntryName`）：自动过滤隐藏文件与目录（`.` 开头）、macOS 压缩元数据（`__MACOSX/`、`._*`、`.DS_Store`）、Windows 缩略图缓存（`Thumbs.db`、`desktop.ini`）以及所有非图片/非压缩包文件（如 `ComicInfo.xml`、`README.txt`、视频等）。

### 2.2 自然排序（`compareMangaNatural`）
对漫画标题、章节名、图片文件名均采用自然数字排序：
- 将字符串按连续数字段与非数字段切分，数字段按数值大小（`BigInt`）比较，避免字典序下 `10.jpg` 排在 `2.jpg` 或 `第10话` 排在 `第2话` 之前。
- 示例：`001.jpg < 2.jpg < 010.jpg < 100.jpg`；`第1话 < 第2话 < 第10话`；`Ch.01 < Ch.2 < Ch.10`。

### 2.3 目录结构识别规则
扫描用户添加的每个根目录 `R` 时按以下优先级识别：

| 形态 | 目录结构示例 | 识别结果 |
|---|---|---|
| **形态 A：单章平铺目录** | `漫画名/001.jpg, 002.jpg…`（直接选中 `漫画名` 或位于库目录下） | 1 部漫画，1 话（章节名 = 漫画名），封面 = 第 1 张图 |
| **形态 B：多章节漫画目录（作为库子目录）** | `库目录/漫画名/第01话/001.jpg…`、`库目录/漫画名/第02话/001.jpg…` | 1 部漫画，多个章节按自然排序（最多向下递归 2 级章节目录，如 `Vol.1/Ch.01`），封面 = 第 1 章第 1 张图 |
| **形态 C：用户直接选中某部多章漫画目录** | 直接选 `海贼王/`，其直接子目录为 `第01话`、`第02话`（无孙级目录与压缩包） | 当直接子目录名均匹配章节命名规则（`第\d+[话話章卷回册部]`、`Ch/Chapter/Vol/Ep/Part + 数字` 或纯数字）时，自动合并识别为 1 部多章漫画（标题 = `海贼王`） |
| **形态 D：漫画目录下的混合章节包** | `库目录/电锯人/Vol01.cbz, Vol02.cbz` | 1 部漫画（`电锯人`），每个 CBZ/ZIP 展开为其章节 |
| **形态 E：独立 CBZ / ZIP 文件** | `库目录/单行本.cbz` 或通过「打开 CBZ/ZIP」单文件导入 | 1 部漫画（标题 = 去掉扩展名的文件名） |
| **混合散图** | 多章漫画目录中同时存在根目录散图与章节子目录 | 根目录散图归为前置章节「第0话 / 序章」，不静默丢弃 |
| **无关目录** | `库目录/文档/notes.txt`（无图片与漫画包） | 自动跳过；若包含无关图片（如相册），可在书架中一键「隐藏」并随时通过「已隐藏 (N)」筛选条「取消隐藏」 |

### 2.4 CBZ / ZIP 内部结构识别规则
- 使用 `archive` 的 `InputFileStream` + `ZipDecoder().decodeStream(input)` **仅读取 ZIP 中央目录（Central Directory）**，扫描与打开章节时不解压全部文件内容。
- **冗余顶层目录剥离**：若压缩包内所有图片均位于同一个顶层目录下（例如 `MyManga/001.jpg` 或 `MyManga/Ch01/001.jpg`），分组时自动剥离该单一顶层目录，同时保留原始 `entryName` 用于精确解压。
- 剥离后若全部图片位于根目录 → 识别为 **1 章**；若按子目录分布 → 每个含图片的目录识别为 **1 章**（根目录若有散图则归为前置「封面与序章」）。
- **单页按需解压**：阅读时通过 `Isolate.run` + `ArchiveFile.writeContent(OutputMemoryStream(), freeMemory: true)` 仅解压当前所需单页，立即关闭 `InputFileStream` 避免 Windows 文件锁，配合有界 LRU 字节缓存（上限 16 项 / 32 MB）与并发去重。

---

## 3. 三种阅读模式与核心能力实现

核心实现位于 `lib/pages/manga/manga_reader_page.dart`、`manga_reader_controller.dart`、`widgets/manga_reader_views.dart`、`widgets/manga_zoomable_viewport.dart`、`widgets/manga_page_image.dart` 与 `lib/services/manga/manga_image_provider.dart`。

### 3.1 三种阅读模式
1. **竖向连续滚动（Webtoon，`MangaVerticalReaderView`）**
   - 采用工程已有的 `scrollview_observer`（`ListViewObserver` + `ListObserverController`）包裹 `ListView.builder`，图片满宽零间隙首尾相接（`BoxFit.fitWidth`）。
   - 设置有界 `scrollCacheExtent: ScrollCacheExtent.pixels(min(viewportHeight * 1.5, 1600.0))`，**不一次性 decode 全部图片**。
   - 记住每页解码后的真实宽高比（未解码前使用 `0.707` 占位，解码后按实际比例渲染），消除回滚抖动；通过 `ListViewObserver.onObserve` 实时同步当前页码，拖动底部进度条调用 `ListObserverController.jumpTo(index: ...)` 精准跳页。
   - 章节末尾展示「本章已完结 / 下一话」衔接条。
2. **单页翻页（`MangaSinglePageReaderView`）**
   - 采用 `PageView.builder` 左右滑动翻页，关闭隐式全量缓存（`allowImplicitScrolling: false`），由显式 ±N 预加载器接管。
   - `reverse: direction.isRtl`：日漫从右往左模式下首页在右、手指向右滑进入下一页；从左往右模式常规向右推进。
3. **双页并排（`MangaDoublePageReaderView`）**
   - 通过纯函数 `buildMangaSpreads(totalPages)` 按 2 页成对编排（奇数页末尾单页居中），`MangaSpread.orderedForDirection(direction)` 按阅读方向排列左右页：
     - **日漫 RTL**：`[第 N+1 页（左） | 第 N 页（右）]`
     - **常规 LTR**：`[第 N 页（左） | 第 N+1 页（右）]`
   - 每半屏图片严格按 `viewportWidth / 2 × devicePixelRatio` 降采样，整个跨页包裹于同一个 `MangaZoomableViewport` 中支持整体缩放平移。

### 3.2 缩放、手势、桌面端键鼠与沉浸
- **手势解耦（`MangaZoomableViewport`）**：
  - 基于 `InteractiveViewer` + `TransformationController` + `AnimationController`（180ms `easeOutCubic`，尊重系统减少动画）。
  - 未缩放（`scale <= 1.01`）时 `panEnabled: false`，单指水平/竖直拖动直接透传给 `PageView` / `ListView`；双指捏合（1x–4x）或双击放大到 2x（以点击点为中心且裁剪至边界不露黑边）后自动切换 `panEnabled: true` 并锁定父级翻页/滚动，实现顺滑单指拖动；再次双击或捏合回 1x 即复位并解锁翻页。
- **单击与返回**：
  - 单击切换顶部/底部阅读 HUD 显隐（顶部含返回、模式切换、章节目录、阅读设置；底部含 `第 X/Y 页`、拖动跳页 `Slider`、上下话切换、方向快速切换与「从头开始」）。
  - `PopScope(canPop: false)` 拦截系统返回键、手势返回与桌面 `Escape`，退出前同步持久化当前 `{chapterIndex, pageIndex}`。
- **桌面端支持（Windows）**：支持 `←`/`→`（遵循 RTL/LTR 方向）、`↑`/`↓`/`PageUp`/`PageDown`/`Space` 翻页或滚动，`Ctrl + 滚轮` 缩放，普通滚轮翻页/滚动。
- **沉浸式系统栏**：直接复用工程既有的 `DisplayModeService.setSystemBarsHidden(owner: this, hidden: true)` 与 `releaseSystemBars(this)`，进入阅读器隐藏系统状态栏与导航栏，退出后自动恢复。

### 3.3 性能、降采样、±N 预加载与退出缓存释放
- **按控件像素尺寸降采样**：所有页面与封面均通过 `ResizeImage.resizeIfNeeded(cacheWidth, null, baseProvider)` 在 Skia/Impeller 解码阶段直接降采样（`cacheWidth = (logicalWidth * devicePixelRatio).round().clamp(1, 2560)`；封面上限 900px；双页每页取半屏宽）。自定义 `MangaArchiveImageProvider` 原生兼容 `ResizeImage`。
- **±N 预加载（`MangaImageCacheScope.preloadAround`）**：默认 `N = 3`（可在设置面板调整 `0..10`），优先向后预解码 `+1..+N` 页、再预解码 `-1..-N` 页，同时自动驱逐距离当前页超过 `max(2N + 4, 12)` 页的远端缓存，防止超长条漫撑爆 `ImageCache`。
- **退出必释放缓存（`MangaImageCacheScope.releaseAll`）**：阅读器 `dispose()` 时立即按已记录的 `ImageProvider` 与已解析 Key 从全局 `PaintingBinding.instance.imageCache` 执行 `evict(..., includeLive: true)`，并在下一帧回调做二次清扫（确保刚卸载的 `RawImage` 彻底释放），同时清空 `MangaArchiveService` 字节缓存，不残留于全局 `ImageCache`。
- **实测性能**：`test/manga_reader_test.dart` 实测 100 页本地目录与 100 页 CBZ 压缩包的扫描 + 首张图片读取均远小于 800ms 目标。

---

## 4. 依赖清单与体积增量

### 4.1 选型决策
| 候选库 | 最终决策 | 理由 |
|---|---|---|
| `archive: ^4.7.1` | **采用（提升为直接依赖）** | 已作为 `image: ^4.8.0` 的传递依赖存在于 `pubspec.lock`，提升为直接依赖几乎零额外体积；支持 `InputFileStream` 懒解析 ZIP 中央目录与按需单页解压，纯 Dart 跨 Android/Windows 一致。 |
| `scrollview_observer: ^1.22.0` | **复用工程已有直接依赖** | 工程已在 4 处使用，维护活跃且兼容 Flutter 3.50，支持竖向列表当前页监听与 `jumpTo(index)` 精准跳页，替代长期未维护的 `scrollable_positioned_list`。 |
| `extended_image` / `photo_view` | **未新增（自研 `MangaZoomableViewport`）** | 仅需本地文件/字节加载，复用 Flutter 原生 `InteractiveViewer` + `ResizeImage` + `precacheImage` 即可精准控制 `cacheWidth`、`PageView` 手势解耦与退出时精确驱逐缓存，避免引入额外第三方依赖体积与 Flutter 3.50 兼容风险。 |
| `file_picker` + `DownloadDirectoryHandler` | **复用工程已有能力** | 桌面端走 `FilePicker.platform`，Android 选目录直接复用已有 `com.predidit.kazumi/download_directory` 通道与 `com.predidit.kazumi/local_media` 权限通道，**零新增原生代码**。 |

### 4.2 构建产物与 APK 体积增量（实测）
- **基线 Android arm64 Release APK**（改造前同版本 `2.4.8+20408`）：
  - 大小：`33,182,183` bytes（`31.64 MB`）
  - SHA256：`E8A13827436EBFDD0369595561F03E90294109981038E24CF7D845A8EBFD6847`
- **本次 Android arm64 Release APK**：
  - 路径：`<repo>\build\app\outputs\flutter-apk\app-release.apk`
  - 大小：`33,499,127` bytes（`31.95 MB`）
  - **体积增量**：**`+316,944` bytes（`+309.52 KB` / `+0.3023 MB`）**，远低于 `< 1.5 MB` 预算上限。
  - SHA256：`2E78125B377ABBAE93800E855CF870E77F602DD0D21B37C69AEDED15DB2DC7F5`
- **Windows Release 构建**：
  - 路径：`<repo>\build\windows\x64\runner\Release\kazumi.exe`（构建成功，耗时 185.8s）

---

## 5. 存储结构与备份恢复集成

所有漫画配置与进度均注册为 `lib/services/storage/settings_keys.dart` 中 `SettingGroup.manga` 下的独立 `SettingKey`，并加入 `SettingsKeys.all`：

| `SettingsKeys` 键名 | 类型 | 默认值 | 用途与数据结构 |
|---|---|---|---|
| `mangaReadingMode` | `String` | `'vertical'` | 全局默认阅读模式（`'vertical'` / `'single'` / `'double'`） |
| `mangaReadingModesByPath` | `String` | `'{}'` | 每部漫画的阅读模式记忆 JSON：`{ "<规范化漫画路径>": "vertical" \| "single" \| "double" }` |
| `mangaReadingDirection` | `String` | `'rtl'` | 阅读方向（`'rtl'` 日漫从右往左 / `'ltr'` 从左往右） |
| `mangaProgressMap` | `String` | `'{}'` | 每部漫画的阅读进度 JSON：`{ "<规范化漫画路径>": { "chapterIndex": 0, "pageIndex": 2, "chapterTitle": "第01话", "totalPages": 20, "updatedAtMs": 1733200000000 } }` |
| `mangaHiddenPaths` | `String` | `'[]'` | 隐藏漫画的规范化路径 JSON 数组 |
| `mangaPreloadPages` | `int` | `3` | 当前页前后预加载页数 ±N（有效范围 `0..10`） |
| `mangaRootDirectories` | `String` | `'[]'` | 用户添加的本地漫画根目录路径 JSON 数组 |
| `mangaArchiveFiles` | `String` | `'[]'` | 用户单独导入的 `.cbz`/`.zip` 文件路径 JSON 数组 |

### 与既有「备份与恢复」的集成说明
- **已自动纳入，且未修改 `lib/services/backup/` 下任何文件**：既有的 `BackupService._exportSettingsSection()` 与 `_parseSettingsSection()` 自动遍历 `SettingsKeys.all` 中全部非敏感、非设备专属键，纳入 `BackupCategory.settings`（「应用与界面设置」）分类进行校验和签名导出与恢复。
- `MangaLibraryController` 通过 `GStorage.tryWatchSettings` 监听上述 8 个键，备份恢复完成后实时刷新书架进度、隐藏列表与来源目录。
- 该能力已在 `test/manga_reader_test.dart` 中通过真实 `BackupService` 的「导出 → 清空 Hive → 恢复 → 全量断言」闭环测试验证。

---

## 6. 改动文件清单

### 新增文件
- `lib/modules/manga/manga_models.dart`
- `lib/services/manga/manga_archive_service.dart`
- `lib/services/manga/manga_scanner_service.dart`
- `lib/services/manga/manga_picker_service.dart`
- `lib/services/manga/manga_image_provider.dart`
- `lib/repositories/manga_repository.dart`
- `lib/pages/manga/manga_route_args.dart`
- `lib/pages/manga/manga_library_controller.dart`
- `lib/pages/manga/manga_reader_controller.dart`
- `lib/pages/manga/manga_cover_image.dart`
- `lib/pages/manga/library_manga_view.dart`
- `lib/pages/manga/manga_library_page.dart`
- `lib/pages/manga/manga_detail_page.dart`
- `lib/pages/manga/manga_reader_page.dart`
- `lib/pages/manga/manga_module.dart`
- `lib/pages/manga/widgets/manga_zoomable_viewport.dart`
- `lib/pages/manga/widgets/manga_page_image.dart`
- `lib/pages/manga/widgets/manga_reader_views.dart`
- `lib/pages/manga/widgets/manga_reader_sheets.dart`
- `test/manga_reader_test.dart`
- `docs/MANGA_READER.md`

### 最小化修改既有文件
- `pubspec.yaml` / `pubspec.lock`：将已存在的传递依赖 `archive: ^4.7.1` 提升为直接依赖
- `lib/services/storage/settings_keys.dart`：新增 `SettingGroup.manga` 与 8 个独立 `manga*` 键
- `lib/core_module.dart`：注册漫画服务、仓库与书架控制器单例
- `lib/pages/index_module.dart`：挂载 `mangaModule`（`/manga`）
- `lib/pages/library/library_tab_state.dart`、`library_module.dart`、`media_library_page.dart`：在媒体库分段切换器中新增「本地漫画」分段（保持 `MediaLibraryPage` 构造函数向后兼容）
- `lib/pages/local/local_page.dart`：在顶栏增加直达 `/manga/` 的快捷按钮

---

## 7. 已知限制

1. **压缩包格式范围**：当前支持 `.cbz` 与 `.zip`（无密码）；不支持 `.cbr`（RAR）、`.cb7`（7z）及加密 ZIP。
2. **Android 存储权限**：扫描本地漫画文件夹需要直接文件系统访问权限（Android 11+ 的「所有文件访问权限」`MANAGE_EXTERNAL_STORAGE` / Android 10- 的存储读取权限）；未授权时书架顶部会展示一键授权提示条。
3. **跨平台备份路径差异**：漫画进度与隐藏列表按规范化本地路径索引；在同平台换机且目录结构一致时可直接续读，跨平台（如 Windows `D:\Manga\...` 恢复到 Android `/storage/emulated/0/Manga/...`）时因绝对路径不同需重新选择目录，阅读模式/方向/预加载页数等全局偏好则跨平台即时生效。
4. **备份合并粒度**：由于未改动既有的 `BackupService`，`mangaProgressMap` 作为 `SettingKey<String>` 在合并恢复模式下按整键覆盖写入，而非逐部漫画按时间戳合并。
5. **AVIF 解码**：已纳入扩展名识别列表，但实际解码能力依赖宿主机/设备的 Flutter 引擎与系统解码器支持；遇到无法解码的图片时将显示单页错误占位与重试按钮。
6. **竖向模式缩放状态**：在竖向连续模式下放大（>1x）后，为避免拖拽冲突，单指拖动用于在当前放大视口内平移，双击或捏合复位至 1x 后即刻恢复上下连续滚动。
