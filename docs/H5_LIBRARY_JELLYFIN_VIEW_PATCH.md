# H5 补丁：`lib/pages/library/library_jellyfin_view.dart`

> 本文件由 H5 修复（无网络状态）附带产出。`lib/pages/library/` 目录被派工约束为「另一代理正在改，禁止触碰」，
> 因此该页**未直接改动**，改动以本补丁形式交付，由该目录的负责人套用。
> 前置依赖已就绪：`lib/bean/widget/network_failure_state.dart`、`lib/request/core/network_error_mapper.dart`
> 的扩展（`NetworkFailure` / `NetworkFailureKind` / `NetworkErrorMapper.resolve`）。

## 0. 为什么这一页必须改

报告 H5 原文点名三处：

- `:183` `'重新探测并连接 Jellyfin 服务器失败，请检查网络连接或服务器状态'`
- `:374` `'加载媒体库失败，请检查网络连接或服务器状态'`
- `:697-700` 固定标题「无法连接 Jellyfin 服务器」+ `Icons.cloud_off_rounded`

即：断网、DNS 挂了、容器没起、密码过期，用户看到同一句糊话 + 同一个图标。

## 1. import（第 4-18 行）

```dart
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/widget/network_failure_state.dart'; // +
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/pages/jellyfin/jellyfin_poster_image.dart';
import 'package:kazumi/pages/library/library_tab_state.dart';
import 'package:kazumi/pages/video/video_playback_args.dart';
import 'package:kazumi/request/core/network_error_mapper.dart'; // +
import 'package:kazumi/services/jellyfin/jellyfin_exception.dart';
```

`empty_state_widget.dart` / `error_widget.dart` 若在替换后不再被引用，一并删除，否则 analyze 报 unused_import。

## 2. 状态字段（第 43 行）

```dart
-  String? _errorMessage;
+  NetworkFailure? _failure;
```

并把文件内所有 `_errorMessage = null;` 换成 `_failure = null;`（共 6 处：`:157 :234 :250 :290 :315 :342 :350` 一带，
按实际行号搜索替换）。

## 3. `reconnect()` 的 catch（第 181-188 行）

```dart
-      final message = e is JellyfinException
-          ? e.message
-          : '重新探测并连接 Jellyfin 服务器失败，请检查网络连接或服务器状态';
-      setState(() {
-        _reconnecting = false;
-        _loading = false;
-        _errorMessage = message;
-      });
+      final failure = await NetworkErrorMapper.resolve(
+        error: e is JellyfinException ? (e.cause ?? e) : e,
+        statusCode: e is JellyfinException ? e.statusCode : null,
+        message: e is JellyfinException
+            ? e.message
+            : '重新探测并连接 Jellyfin 服务器失败，请检查网络连接或服务器状态',
+        kind: e is JellyfinException
+            ? networkFailureKindOfJellyfin(e.kind)
+            : null,
+      );
+      if (!mounted || generation != _fetchGeneration) return;
+      setState(() {
+        _reconnecting = false;
+        _loading = false;
+        _failure = failure;
+      });
```

## 4. `_fetchLibraries()` 的 catch（第 372-379 行）

```dart
-      final message = e is JellyfinException
-          ? e.message
-          : '加载媒体库失败，请检查网络连接或服务器状态';
-      setState(() {
-        _loading = false;
-        _reconnecting = false;
-        _errorMessage = message;
-      });
+      final failure = await NetworkErrorMapper.resolve(
+        error: e is JellyfinException ? (e.cause ?? e) : e,
+        statusCode: e is JellyfinException ? e.statusCode : null,
+        message: e is JellyfinException
+            ? e.message
+            : '加载媒体库失败，请检查网络连接或服务器状态',
+        kind: e is JellyfinException
+            ? networkFailureKindOfJellyfin(e.kind)
+            : null,
+      );
+      if (!mounted || generation != _fetchGeneration) return;
+      setState(() {
+        _loading = false;
+        _reconnecting = false;
+        _failure = failure;
+      });
```

## 5. `build()` 的分支（第 451-453 行）

```dart
-    if (_errorMessage != null && _groups.isEmpty) {
-      return _buildErrorState(context, config, _errorMessage!);
+    if (_failure != null && _groups.isEmpty) {
+      return _buildErrorState(context, config, _failure!);
     }
```

`_buildErrorState` 签名同时改：`String errorMessage` → `NetworkFailure failure`。

## 6. `_buildErrorState` 的主题体（第 694-709 行）

```dart
                 SliverFillRemaining(
                   hasScrollBody: false,
-                  child: GeneralErrorWidget(
-                    title: '无法连接 Jellyfin 服务器',
-                    errMsg: errorMessage,
-                    icon: Icons.cloud_off_rounded,
-                    onRetry: () => refresh(force: true),
-                    actions: [
-                      StateActionButton.tonal(
-                        text: '去设置里填服务器地址',
-                        icon: Icons.settings_outlined,
-                        onPressed: openSettings,
-                      ),
-                    ],
-                  ),
+                  child: NetworkFailureView(
+                    failure: failure,
+                    scope: NetworkFailureScope.jellyfin,
+                    onRetry: () => refresh(force: true),
+                    actions: [
+                      StateActionButton.tonal(
+                        text: '去设置里填服务器地址',
+                        icon: Icons.settings_outlined,
+                        onPressed: openSettings,
+                      ),
+                    ],
+                  ),
                 ),
```

## 7. 海报墙顶部陈旧数据横幅（第 807-810 行）

```dart
-                      if (_errorMessage != null) ...[
-                        const SizedBox(height: 8),
-                        _buildStaleErrorBanner(context, _errorMessage!),
-                      ],
+                      if (_failure != null) ...[
+                        const SizedBox(height: 8),
+                        NetworkFailureBanner(
+                          failure: _failure!,
+                          scope: NetworkFailureScope.jellyfin,
+                          onRetry: () => refresh(force: true),
+                          enabled: !_loading,
+                          maxLines: 6,
+                        ),
+                      ],
```

## 8. 删除 `_buildStaleErrorBanner`（第 1029-1076 行，整段）

已由 `NetworkFailureBanner` 取代（图标随状态变化，文案带可操作项）。保留会出现 unused_element。

## 9. 空态（第 742-744 行，可选但推荐）

```dart
-                  child: GeneralEmptyState(
-                    icon: Icons.video_library_outlined,
-                    title: '暂无可用影视媒体库',
+                  child: NetworkEmptyState(
+                    icon: Icons.video_library_outlined,
+                    title: '暂无可用影视媒体库',
+                    hint: '已成功连上服务器，但服务器上还没有可展示的影视库。',
```

## 10. 验收

```powershell
flutter analyze --no-pub
flutter test test/navigation_tabs_test.dart test/jellyfin_multi_url_test.dart
```

预期：断网时标题「当前无网络」+「检查手机网络」；容器没起时「服务器不可达」+「检查服务器是否正在运行、地址与端口是否正确」+
「在家可改用局域网地址（例如 http://192.168.1.10:8096）」；密码过期时「未授权（401）」+「账号或密码/API Key 失效，去设置里更新」；
成功但空库时副标题「已成功连上服务器，但服务器上还没有可展示的影视库」。

参考实现（已合入的三处）：`lib/pages/jellyfin/jellyfin_library_page.dart`、`lib/pages/jellyfin/jellyfin_series_page.dart`、
`lib/pages/neosekai/library_neosekai_view.dart`。
