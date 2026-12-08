# Kazumi 自用版（self-use fork）

基于 [Predidit/Kazumi](https://github.com/Predidit/Kazumi) 的个人自用分支，面向自己的 Android 手机使用，**不接受 issue / PR，不保证兼容性**。

本仓库按 **GPL-3.0** 分发（与上游一致），保留原作者版权声明与 `LICENSE`。

## 相对上游新增

| 功能 | 说明 |
|---|---|
| 本地视频播放 | 选择本地文件/目录直接播放 |
| B 站接入 | 扫码登录、WBI 签名、首页/搜索/视频详情、DASH 音视频双轨播放、评论区与直播间 |
| Jellyfin 接入 | 多地址探测、局域网优先、直连/转码、继续观看与进度上报 |
| 本地漫画阅读器 | 文件夹 / CBZ / ZIP，竖向滚动 / 单页 / 双页，±3 页预加载 |
| Komga / Kavita | 自托管漫画服务器（Basic/APIKey、JWT） |
| NeoSekai 源 | 公开 REST 内容源（漫画/小说/音声） |
| 自建自动更新 | 自定义 `update.json` 清单，多源探测 + 断点续传 + SHA256 校验 + 系统安装器 |
| 备份与恢复 | JSON 导出/导入，敏感凭据默认不导出、可选加密 |
| 音量增强 | mpv `af` 滤镜四档（dynaudnorm / loudnorm / 自定义 dB） |
| 播放优化 | `cache-secs` 90s、demuxer 上限 256MB、原声优先、字幕贴底记忆 |
| 界面特性开关 | 新发现页 / 胶囊标题栏 / 精简 HUD / 波浪进度条 / Android 16 沉浸式，全部默认关 |
| 手势 | 双击左右快进快退、双指点击截图（各有开关） |
| 设置搜索 | 中文/英文/拼音别名，跳转并高亮 |

## 构建

```bash
flutter pub get
flutter analyze
flutter test
flutter build apk --release --target-platform android-arm64
```

环境要求：Flutter 3.50.x、JDK 21、Android SDK 36。

> 注意：`third_party/ech_http` 是本地 vendor 包，修复了 MSVC 编译超大 CA 字符串（C2026）的问题；
> 用 `--dart-define=DANDANAPI_APPID/KEY` 可注入弹弹play 凭据（本分支默认留空，改用自建弹幕服务）。

## 更新清单格式

见 `docs/AUTO_UPDATE.md`。`update.json` 与 APK 放在同一目录，通过任意 HTTP 静态服务分发。

## 文档

- `docs/HANDOVER.md` —— 交接与维护（**本仓库版本已移除全部凭据**）
- `docs/BILI_INTEGRATION.md` —— B 站接入设计、安全边界与开源归属说明
- `docs/UI_AUDIT.md` —— UI 体检报告
- `docs/*_FIX.md`、`docs/*_SOURCE.md` —— 各功能的实现与排查记录

## 许可

GPL-3.0，见 `LICENSE`。上游版权归 Predidit 及贡献者所有。
B 站接入模块遵循 GPL-3.0，参考并保留了 `guozhigq/pilipala`（GPL-3.0）、`CKopoer/BiliSail`（GPL-3.0）、`nayuki/QR-Code-generator`（MIT）与 `SocialSisterYi/bilibili-API-collect` 的版权与许可声明（详见 `docs/BILI_INTEGRATION.md` 及应用内「关于 → 致谢 / 开源许可证」）。
