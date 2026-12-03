# Kazumi 测试与 Bangumi 路由凭据说明

## 1. 为什么自建构建默认走 Bangumi 官方直连

Kazumi 的 Bangumi 镜像域名（`https://api.kazumi.fyi`）对受保护接口（例如搜索 `/v0/search/subjects` 与评论接口）要求携带由 `KAZUMI_APPID` 与 `KAZUMI_KEY` 计算的签名请求头（`X-AppId`、`X-Timestamp`、`X-Signature`）。

- **自建构建 / 本地开发与测试**：默认未传入 `--dart-define=KAZUMI_APPID` 与 `--dart-define=KAZUMI_KEY`，两者在编译期为空字符串。如果此时仍然路由到 `api.kazumi.fyi`，受保护接口必然返回 `401 Unauthorized`，导致搜索等页面返回空结果。
- **自动退化策略**：`BangumiAcceleration.current`（[bangumi_acceleration.dart](../lib/services/network/bangumi_acceleration.dart)）在检测到镜像凭据为空时，即使设置中勾选了镜像模式（`enableBangumiProxy == true` 或 `bangumiAcceleration == 'mirror'`），也会自动退化为 `BangumiAcceleration.direct`（直连官方 `https://api.bgm.tv` / `https://next.bgm.tv`）。这是自建构建的**预期行为**。

## 2. 如何为官方 / CI 构建注入镜像凭据

官方发布或配置了镜像凭据的 CI 流水线可在 `flutter build` / `flutter run` 时通过 `--dart-define` 注入编译期凭据：

```powershell
flutter build apk --release --target-platform android-arm64 `
  --dart-define=KAZUMI_APPID=<your_app_id> `
  --dart-define=KAZUMI_KEY=<your_app_key>
```

请勿将任何真实凭据硬编码进仓库源码或测试文件中。

## 3. 单元测试中如何覆盖镜像与直连两种路由

[bangumi_mirror_credentials.dart](../lib/utils/bangumi_mirror_credentials.dart) 默认读取编译期常量 `String.fromEnvironment('KAZUMI_APPID')` / `String.fromEnvironment('KAZUMI_KEY')`，同时提供仅限测试使用的 provider 覆盖接口：

- `setBangumiMirrorCredentialsProviderForTesting(...)`：在 `setUp` 中注入假的非空凭据，验证开启镜像与 ECH 图片加速时请求正确路由到 `https://api.kazumi.fyi`。
- `resetBangumiMirrorCredentialsProviderForTesting()`：在 `setUp` / `tearDown` 中恢复默认编译期 provider，保证无凭据（自建默认状态）用例能够真实覆盖自动退化直连 `https://api.bgm.tv` / `https://next.bgm.tv` 的行为。

## 4. 常用测试与校验命令

```powershell
# 播放记忆与字幕凭据剥离测试
flutter test test/playback_memory_and_preferences_test.dart

# Bangumi 同步与镜像/直连路由测试
flutter test test/bangumi_sync_service_test.dart

# 全量测试与静态分析
flutter test
flutter analyze --no-pub
```
