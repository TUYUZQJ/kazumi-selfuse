# 播放器触控手势说明（PLAYER_GESTURES）

本文档说明 Kazumi 播放器中三类触控手势的识别阈值、冲突处理策略、配置项与默认值，以及关键实现文件。

---

## 一、配置项与默认值总览

所有播放器手势设置键均独立注册于 `lib/services/storage/settings_keys.dart`，统一归属 `SettingGroup.player`（执行「播放设置 → 恢复默认设置」时自动同步重置），入口位于 **设置 → 播放设置 → 播放行为**。

| 手势能力 | 设置项名称 | 存储键（`SettingsKeys`） | 类型 | 归属分组 | 默认值 | 可选值 / 说明 |
|---|---|---|---|---|---|---|
| 单指滑动手势（已有） | 滑动手势 | `brightnessVolumeGesture` | `bool` | `SettingGroup.player` | `true`（开） | 竖向滑动左侧调亮度、右侧调音量；横向滑动拖动进度 |
| 双击左/右快进快退（新增） | 双击左右快进快退 | `doubleTapSeek` | `bool` | `SettingGroup.player` | **`false`（关）** | 仅触屏/触控笔生效；桌面端鼠标双击始终保持切换全屏 |
| 双击快进步长（新增） | 双击快进步长 | `doubleTapSeekSeconds` | `int` | `SettingGroup.player` | **`10`** | `5` / `10` / `15` / `30` 秒（开启 `doubleTapSeek` 后可调） |
| 双指点击截图（新增） | 双指点击截图 | `twoFingerTapScreenshot` | `bool` | `SettingGroup.player` | **`false`（关）** | 两指同时轻点画面复用 `handleScreenshot()` 截图与反馈动画 |

---

## 二、三大手势识别规则与阈值

### 1. 单指横向/纵向滑动手势（已有 + 多指互斥加固）

- **横向拖动（进度调节）**：
  - 由 `PlayerGestureDetector`（`lib/pages/player/player_gesture_detector.dart`）响应 `onHorizontalDragStart/Update/End`。
  - **边缘取消逻辑（`isAtEdge`）保持原样**：当触点位于 `dx <= 0`、`dy <= 0`、`dx >= maxWidth` 或 `dy >= maxHeight` 时置 `cancelPending = true`，本次增量清零；松手时若仍处于边缘则触发 `onSeekEnd(cancelled: true)`，回滚预览进度而不执行底层 seek。
- **纵向拖动（亮度 / 音量调节）**：
  - 受 `brightnessVolumeGesture` 开关控制；左半屏（`dx < width / 2`）调亮度，右半屏调音量。
- **多指互斥加固**：
  - `PlayerGestureDetector` 在 `Listener` 层维护 `_activePointers` 与 `_multiTouchBlocked`。
  - 只要同一次触摸会话中同时按下 **≥ 2 根手指**，立即置 `_multiTouchBlocked = true`，取消正在进行中的横向/纵向单指拖动，并在所有手指全部抬起并开启下一次单指会话前阻断任何单指拖动回调。

### 2. 双击左/右快进快退（`doubleTapSeek`）

- **设备类型区分**：
  - 复用 `isTouchLikePointer(PointerDeviceKind?)`（`touch` / `stylus` / `invertedStylus`）与 `shouldToggleFullscreenOnDoubleTap`。
  - 桌面端鼠标（`PointerDeviceKind.mouse` 等非触控指针）双击**始终**触发 `handleFullscreen()`，不受 `doubleTapSeek` 开关影响。
  - 当 `doubleTapSeek == false`（默认关闭）时，触屏双击严格维持原有行为（`playOrPause()`），零副作用。
- **屏幕区域划分**（基于播放器手势层 `LayoutBuilder` 实际视口宽度 `viewportWidth`）：
  - **左区（快退 `-N` 秒）**：`0 <= localDx / viewportWidth < 0.4`（左侧 40%）
  - **中区（不动作，防误触）**：`0.4 <= localDx / viewportWidth <= 0.6`（中间 20%）
  - **右区（快进 `+N` 秒）**：`0.6 < localDx / viewportWidth <= 1.0`（右侧 40%）
  - 异常宽度（`<= 0` 或 `NaN`）安全回退为中区（不动作）。
- **步长与反馈 HUD**：
  - 步长由 `SettingsKeys.doubleTapSeekSeconds` 控制，支持预设 `[5, 10, 15, 30]` 秒（非法持久值自动回退至 `10`）。
  - 执行 `playerController.seekBy(Duration(seconds: ±step))`（经 `_seekWithPlayerTimer` 串行保护），并通过 `PlayerPanelController.doubleTapSeekFeedback`（`ValueNotifier<DoubleTapSeekFeedback?>`）直接复用现有 `PlayerSeekHud` 呈现反馈（如 `+10s` / `-10s` 及快进/快退图标、目标时间与进度条）。
  - 在 HUD 停留窗口（`850ms`）内连续同向双击会自动累加显示（如 `+10s` → `+20s`）；反向双击则重置为新方向步长；若用户开始拖动进度条，立即清除双击 HUD，优先展示拖动进度 HUD。

### 3. 双指点击截图（`twoFingerTapScreenshot`）

由 `TwoFingerTapTracker`（`lib/pages/player/player_gesture_policy.dart`）在 `PlayerItem` 顶层 `Listener` 上监听原始触控事件：

| 参数 / 条件 | 阈值 / 规则 | 说明 |
|---|---|---|
| 指针类型 | 仅 `isTouchLikePointer(event.kind)` | 忽略鼠标/滚轮等非触控指针 |
| 同时触点数 | `maxSimultaneousPointers == 2` 且整次会话总独立触点数 `== 2` | 区分「两指同时点击」与「两次连续单指点击」 |
| 三指及以上 | `activePointers > 2` 或 `downPositions.length > 2` → 立即失效 | 留给系统手势（如系统三指截屏/分屏），应用绝不抢占 |
| 时长上限 | 末指抬起与首指按下时间差 **严格 `< 300ms`** | 超时（含 `>= 300ms`）不触发 |
| 位移上限 | 任一手指在 `PointerMove` 或 `PointerUp` 时相对各自按下点欧氏距离 **严格 `< 20dp`** | 滑动或缩放（即使滑出后再回到原点）均立即失效 |
| 取消事件 | 任一手指触发 `PointerCancelEvent` → 立即失效 | 避免系统手势中断后误截图 |
| 复用能力 | 触发时调用 `handleScreenshot()` | 移动端直存相册 + 播放现有 `PlayerScreenshotFeedbackOverlay` 快门框动画；桌面触屏走现有候选图库流程 |
| Android 画中画 | PiP 模式下自动禁用 | 避免小窗误触 |

---

## 三、手势冲突与面板锁定处理矩阵

| 场景 | 预期行为 | 设计理由 / 实现方式 |
|---|---|---|
| **面板锁定（`lockPanel == true`）+ 双击屏幕** | **不触发快进/快退**，维持现有语义（`onDoubleTap` / `onDoubleTapDown` 为 `null`） | 防止锁定状态下误触跳转进度；用户仍按原方式点按唤醒锁按钮解锁 |
| **面板锁定（`lockPanel == true`）+ 双指轻点** | **仍然生效**（当 `twoFingerTapScreenshot == true` 且非 PiP） | 看番时用户锁定面板主要是防单指误触进度/控制栏，同时仍常有随手截屏需求；双指点击需双指同步按下并满足 `<300ms` & `<20dp` 且默认关闭，单手持握几乎不可能误触，故挂在 `PlayerItem` 外层 `Listener` 而非锁定时卸载的 `PlayerGestureDetector` |
| **双指按下时手指轻微移动** | **不进入**横向进度拖动、**不进入**纵向音量/亮度拖动 | `PlayerGestureDetector` 检测到 `activePointers >= 2` 立即阻断并取消活动单指拖动 |
| **双指轻点截图完成后** | **不触发**单指 `onTap`（不意外呼出/隐藏控制栏）、不触发 `onDoubleTap`、不触发 `onLongPress` 倍速 | `TwoFingerTapTracker.hadMultiTouchInSession` 在整次多指会话结束后保持 `true` 直至下一次新的单指按下，拦截首指残留的延迟 `TapGestureRecognizer` 回调 |
| **三指及以上手势** | 应用内单指拖动、双指截图均不响应 | 完整让渡给操作系统手势 |
| **桌面端鼠标双击** | **始终切换全屏**（无论 `doubleTapSeek` 开关开或关） | `resolveDoubleTapAction` 优先判定 `shouldToggleFullscreenOnDoubleTap`（通过 `!isTouchLikePointer` 区分鼠标与触控） |

---

## 四、相关文件清单

- `lib/services/storage/settings_keys.dart`：新增 `doubleTapSeek`、`doubleTapSeekSeconds`、`twoFingerTapScreenshot`（均归属 `SettingGroup.player`）
- `lib/pages/player/player_gesture_policy.dart`：区域判定、动作决策、HUD 反馈状态与 `TwoFingerTapTracker` 纯逻辑状态机
- `lib/pages/player/player_gesture_detector.dart`：多指拖动阻断（完整保留 `isAtEdge` 边缘取消）
- `lib/pages/player/player_adjustment_hud.dart`：`PlayerSeekHud` 可选 `offsetTextOverride` 扩展
- `lib/pages/player/controller/player_panel_controller.dart`：`doubleTapSeekFeedback` 轻量 `ValueNotifier`
- `lib/pages/player/player_item_panel.dart`：在 `PlayerSeekHud` 原位置接入 `doubleTapSeekFeedback`
- `lib/pages/player/player_item.dart`：接入双击区域快进/快退与双指点击截图
- `lib/pages/settings/player_settings.dart`：在「播放行为」分组新增 3 项设置控件
- `test/player_gestures_test.dart`：单元测试与组件集成测试
