# 性能优化调研（多模块集成型 Flutter 应用）

> 日期：2026-12-04
> 对象：`<repo>`（自用 fork，533 个 dart 文件 / 14.5 万行 / 5 Tab + 媒体库 5 段 + 18 个设置子页）
> 目的：从"功能已经很杂的大型 Flutter 应用"里找可借鉴的性能做法，并对照我们自己的代码给出可执行清单。

---

## 一、外部参考（真实项目与官方文档）

| 来源 | 可借鉴的点 |
|---|---|
| [Flutter 官方：`WidgetsBinding.deferFirstFrame`](https://api.flutter.dev/flutter/widgets/WidgetsBinding/deferFirstFrame.html) | 首帧前需要异步初始化时，用 `deferFirstFrame()`/`allowFirstFrame()` 控制"何时把帧交给引擎"，而不是把 `await` 全堆在 `main()` 里干等 |
| [Flutter 性能实践综述（2026）](https://startup-house.com/nl/blog/flutter-app-performance) | 120Hz 设备单帧预算只有 ~8ms；主 isolate 上任何重计算都直接抢帧；`compute()` / 自定义 isolate + `Isolate.spawn` 处理重活 |
| [Immich PR #27663：修复缩略图缓存被错误驱逐](https://github.com/immich-app/immich/pull/27663) | 自定义 `ImageProvider` 必须正确处理"加载完成标志"，否则控件 dispose 时会**误驱逐仍在使用的解码位图**，导致反复重解码（我们已有类似机制，见第三节） |
| [Immich PR #32100：修复时间轴 provider 泄漏](https://github.com/immich-app/immich/pull/32100) | 以 `List` 为 family key 的非 autoDispose Provider 会按引用累积实例并长期驻留 → 列表型状态必须可自动释放 |
| [MobX 大 store vs 小 store 的性能差异](https://www.volcengine.com/article/3002680) | 观察粒度要小；列表项独立 `observer`；派生值用 `computed`；避免整体替换可观察数组 |
| [MobX 页面跳转后首页仍重建](https://www.volcengine.com/article/3024918) | 请求别写在 `build()`；`Observer` 只包需要变化的局部；`MediaQuery`（键盘/尺寸）变化会连带整页重建 |
| [Flutter Release 运行速度优化](https://www.volcengine.com/article/2489934) | `const` 构造、局部更新（`ValueListenableBuilder`）、图片降采样、清理无用依赖、动画控制器不要建在 build 里 |

---

## 二、我们自己的现状实测（静态统计）

```
总 dart 文件                                  533
AutomaticKeepAliveClientMixin                 0（没人用"整页常驻"这个重型手段，好）
IndexedStack                                  1 处（media_library_page.dart:457，5 段全常驻）
SingleChildScrollView                         54 处 / 40 文件（多为设置页，风险低）
非 builder 的 ListView                        26 处（多为短面板，风险低）
shrinkWrap: true                              4 处（审计已确认都在短内容里）
setState 调用点                               792 处 / 119 文件
MobX Observer 包裹                            76 处 / 40 文件
compute / Isolate                             9 处 / 3 文件
RepaintBoundary                               16 处 / 8 文件
addPostFrameCallback                          61 处 / 41 文件
addTimingsCallback（掉帧监控）                 0 处   ← 缺口
cacheWidth / memCacheWidth（图片降采样）        104 处 / 27 文件（做得好）
jsonDecode 调用                               12 处（全在主 isolate）
```

**结论**：图片缓存与降采样这一块我们做得比多数项目好（自定义 ImageProvider + scope 降采样 + 距屏驱逐，见 `manga_image_provider.dart:205/284/375`）。真正的短板是**启动阻塞**、**缺少性能可观测性**、**常驻页面内存**、**主 isolate 上解析大 JSON**。

---

## 三、分级建议

### P0 — 启动阶段（收益最直接）

**问题**：`lib/main.dart` 里 `runApp()` 之前串行 await 了一串重活：

```dart
await Hive.initFlutter(hivePath);
await GStorage.init();
await DownloadDirectoryService().restoreAccess();   // 磁盘/SAF 访问
await WebViewFeatureService.initialize();           // 平台通道探测
```

任何一项慢（低端机冷启动、外部存储慢）都会直接推迟首帧。

**做法**（参考官方 `deferFirstFrame`）：

1. 只保留 `Hive.initFlutter` + `GStorage.init()` 在首帧前（设置/主题依赖它）
2. `DownloadDirectoryService().restoreAccess()` 和 `WebViewFeatureService.initialize()` 移到首帧之后：
   - `WidgetsBinding.instance.addPostFrameCallback` 或 `SchedulerBinding.scheduleTask(..., Priority.idle)`
3. 若确有必须首帧前完成的异步初始化：改用
   ```dart
   WidgetsBinding.instance.deferFirstFrame();
   // ... await 初始化
   WidgetsBinding.instance.allowFirstFrame();
   ```
   好处是"引擎不显示半成品帧"，避免闪一下再重排

**验收**：冷启动到首帧的 `timeOrigin`→`firstFrameRasterized` 时间（DevTools Performance 面板，profile 模式），优化前后对比。

---

### P0 — 补上性能可观测性（现在 0 处）

没有度量就无法判断"卡顿是播放器还是 Flutter 侧"。建议新增一个**开发版可见**的掉帧统计：

```dart
SchedulerBinding.instance.addTimingsCallback((timings) {
  for (final t in timings) {
    final total = t.totalSpan.inMicroseconds / 1000;
    if (total > 16.7) { /* 记录 build/raster 超帧 */ }
  }
});
```

同时读取 mpv 侧指标（`frame-drop-count`、`decoder-frame-drop-count`、`mistimed-frame-count`、`demuxer-cache-duration`），两路数据放同一个面板。

**收益**：以后"感觉卡"能立刻定位是 UI 还是解码/网络，不用猜。**这是性价比最高的一项。**

---

### P1 — 媒体库 5 段常驻（`IndexedStack`）

`lib/pages/library/media_library_page.dart:457` 用 `IndexedStack` 让 5 段（Jellyfin/本地/漫画/漫画服务器/NeoSekai）全部保持挂载。代价：

- 5 套 controller + 5 套 service 实例常驻
- 首次进入媒体库时**一次构建 5 棵树**（即使只显示一段）
- NeoSekai 段首屏会触发网络请求，用户没点也在跑

**做法**：改成"懒加载 + 访问过才保留"：

```
未访问过 → 不构建
访问过 → 保留（可选：离开超过 N 分钟或内存紧张时释放）
```

Flutter 里可用 `IndexedStack` 配 `Visibility(maintainState: true)` 的自定义包装，或直接维护"已访问段集合"，未访问段渲染 `SizedBox.shrink()`。

**风险**：切回已释放的段会重新加载（需要 loading 态）。所以只对"重"的段（NeoSekai / 漫画服务器）做，轻的（本地文件）保持常驻。

---

### P1 — 大 JSON 解析搬到 isolate

12 处 `jsonDecode` 全在主 isolate。风险最大的几处：

| 位置 | 数据量级 |
|---|---|
| Jellyfin 列表/详情返回 | 大库可达数百 KB |
| Komga/Kavita 系列列表 | 数百 KB |
| NeoSekai `/works`、`/units/{id}/items` | 单章 1700+ 页，items 分页但单页也可能很大 |
| 弹幕 payload（`/api/v2/comment/...`） | 实测单集 1600+ 条 |

**做法**：加一个阈值化 helper：

```dart
Future<dynamic> decodeJsonMaybeIsolate(String body) async {
  if (body.length < 64 * 1024) return jsonDecode(body);      // 小包直接解
  return Isolate.run(() => jsonDecode(body));                 // 大包丢 isolate
}
```

在 `request/` 层的 response 处理处统一接入，避免逐个改业务。

**注意**：`Isolate.run` 每次会新建 isolate（约 1–3ms 开销），所以阈值不能太低；也不要对高频小请求用它。

---

### P2 — MobX 观察粒度复查

76 处 `Observer`。需要重点看两类：

1. **整个列表页被一个 `Observer` 包住**：任何一条数据变化都重渲染整表 → 应改为"列表项内部各自 `Observer`"（参考 MobX 官方建议）
2. **派生值没用 `@computed`**：`PopularController` / `CollectController` / `MangaServerService` 里如果有在 `build` 里现算的过滤/排序结果，改 `computed` 可缓存

**验收**：给这三个 controller 的 `build` 加临时计数器，记录"一次数据变更引发的重建次数"，优化前后对比。

---

### P2 — 包体积 / ABI

当前 release APK **34 MB 且含 3 个 ABI**（arm64-v8a + armeabi-v7a + x86_64，已记录在交接文档 §8.4）。

```gradle
defaultConfig { ndk { abiFilters 'arm64-v8a' } }
```

预期降到 ~20–24 MB，安装更快、首次解压更少。引用资料里也提到 `--split-per-abi`、`--split-debug-info=...` 可进一步压缩。

---

### P2 — `RepaintBoundary` 精准化

16 处 `RepaintBoundary`。值得检查的位置：

- 播放器控制层（有动画）与视频画面之间 —— 现在怎么包的？
- 弹幕层与视频层之间（弹幕是高频重绘，必须独立图层）
- 媒体库网格的**每个 tile**（滚动时不连带整屏重绘）

不需要无脑加，加错反而增加图层内存。建议用 DevTools 的 "Highlight repaints" 逐页看。

---

### P3 — 可选：延迟加载重页面（deferred components）

Flutter 支持 Android deferred components，把漫画阅读器 / NeoSekai 等重模块拆成按需下载的 `.so`。

- 收益：首装体积减小
- 代价：构建与发布流程复杂度大幅上升（需要 `--split-deferred-snapshot`、配置 `android/dynamic_feature`）
- **建议**：现阶段不做，等 P0/P1 做完再评估

---

## 四、建议的实施顺序

```
第 1 批（半天，风险低）
  ① 掉帧可观测性面板（addTimingsCallback + mpv 指标）
  ② main() 里两处重初始化移到首帧后
  ③ 大 JSON 解析阈值化 isolate

第 2 批（一天，需回归）
  ④ 媒体库懒加载（只对 NeoSekai / 漫画服务器）
  ⑤ MobX 观察粒度复查（三个 controller）
  ⑥ ABI 过滤（打一版验证装得上）

第 3 批（可选）
  ⑦ RepaintBoundary 精准化（按 DevTools 实测）
  ⑧ deferred components（暂缓）
```

## 五、验收指标（每项都要有数）

| 指标 | 怎么量 | 目标 |
|---|---|---|
| 冷启动到首帧 | `flutter run --profile` + DevTools Performance | 当前值记录后 ↓20% |
| 媒体库首次进入耗时 | 首帧回调到列表首帧绘制 | 记录基线后 ↓30% |
| 超帧占比（>16.7ms） | `addTimingsCallback` 统计 | < 2% |
| 播放掉帧 | mpv `frame-drop-count` 增量 | 修复前后对比同一片源 |
| APK 体积 | `ls -l` | 34MB → ≤24MB |

---

## 六、实施记录（2026-12-04）

P0 三项已实施并合并（提交见 git log `perf:` 前缀）：

| 项 | 结果 | 关键文件 |
|---|---|---|
| ① 启动延后 | `main()` 只保留 `Hive.initFlutter` + `GStorage.init()`；`DownloadDirectoryService.restoreAccess()` 与 `WebViewFeatureService.initialize()` 改为首帧后 `addPostFrameCallback` → `scheduleTask(Priority.idle)`。两个初始化都改成幂等（`??=` 备忘），下载目录在 `getDownloadDirectory()` 里 await 同一个 future | `lib/main.dart`、`lib/services/download/download_directory_service.dart`、`lib/services/platform/webview_feature_service.dart` |
| ② 掉帧可观测 | `FrameTimingMonitor`（总帧数/超帧占比/最大 build·raster/60 帧滑窗）+ `MpvPlaybackMetricsReader`（四个 mpv 属性）、诊断页在「设置 → 播放设置 → 诊断 → 播放诊断」；只在页面打开时采集 | `lib/services/perf/*`、`lib/pages/settings/playback_diagnostics_page.dart` |
| ③ JSON isolate | `decodeJsonAdaptive()`（≤64KB 主 isolate，否则 `Isolate.run`），接入 4 处：NeoSekai client、API 规则策略、规则引擎、备份解析 | `lib/request/core/json_decode_pool.dart` 等 |

### 调研结论修正（重要，避免以后重复劳动）

原文档说"Jellyfin / Komga / Kavita 列表、弹幕 payload 在主 isolate 解析"——**这条是错的**。
它们走 Dio 的 `BackgroundTransformer`：`ResponseType.json` 且 body > 50KB 时，Dio 自己已经 `compute(jsonDecode, text)` 放到后台 isolate 了
（`dio/lib/src/transformers/background_transformer.dart`）。所以给它们再加一层是重复搬运，还会造成 65KB 阈值口径不一致。

真正需要处理的是**我们自己 `jsonDecode` 的 String body**（`ResponseType.plain` 的 client、规则引擎、备份文件），已完成。

### 未做的（P1/P2，按需再启动）

- 媒体库 `IndexedStack` 5 段懒加载
- MobX 观察粒度复查（PopularController / CollectController / MangaServerService）
- ABI 过滤（`abiFilters 'arm64-v8a'`，预期 34MB → ≤24MB）
- `RepaintBoundary` 精准化（按 DevTools 实测决定）