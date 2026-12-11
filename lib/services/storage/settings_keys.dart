import 'package:kazumi/services/player/syncplay_endpoint.dart';
import 'package:kazumi/utils/device.dart';

enum SettingGroup {
  player,
  danmaku,
  dandan,
  theme,
  interface,
  proxy,
  webdav,
  jellyfin,
  download,
  bangumi,
  collect,
  sync,
  update,
  manga,
  mangaServer,
  neosekai,
  bili,
  misc,
}

class SettingContext {
  const SettingContext({this.compactLayout = false});

  final bool compactLayout;
}

class SettingKey<T> {
  const SettingKey(
    this.name,
    this.defaultValue, {
    required this.group,
    this.defaultResolver,
    this.sensitive = false,
  });

  final String name;
  final T defaultValue;
  final SettingGroup group;
  final T Function(SettingContext context)? defaultResolver;

  /// 是否为敏感凭据项（如 Cookie / Token / 密钥），禁止写入日志或明文备份。
  final bool sensitive;

  T resolveDefault(SettingContext context) {
    return defaultResolver?.call(context) ?? defaultValue;
  }
}

// Add new settings here. SettingsKeys is the public typed registry used by
// callers; new keys can use literal string names directly.
class SettingsKeys {
  static const hAenable = SettingKey<bool>(
    _SettingBoxKey.hAenable,
    true,
    group: SettingGroup.player,
  );
  static const hardwareDecoder = SettingKey<String>(
    _SettingBoxKey.hardwareDecoder,
    'auto-safe',
    group: SettingGroup.player,
  );
  static const searchEnhanceEnable = SettingKey<bool>(
    _SettingBoxKey.searchEnhanceEnable,
    true,
    group: SettingGroup.misc,
  );
  static const autoUpdate = SettingKey<bool>(
    _SettingBoxKey.autoUpdate,
    true,
    group: SettingGroup.update,
  );
  static const checkPluginUpdateOnStartup = SettingKey<bool>(
    'checkPluginUpdateOnStartup',
    true,
    group: SettingGroup.update,
  );
  static const updateManifestUrls = SettingKey<String>(
    'updateManifestUrls',
    '',
    group: SettingGroup.update,
  );
  static const updateActiveSourceUrl = SettingKey<String>(
    'updateActiveSourceUrl',
    '',
    group: SettingGroup.update,
  );
  static const autoUpdateWifiOnly = SettingKey<bool>(
    'autoUpdateWifiOnly',
    true,
    group: SettingGroup.update,
  );
  static const lastUpdateCheckAt = SettingKey<int>(
    'lastUpdateCheckAt',
    0,
    group: SettingGroup.update,
  );
  static const lastUpdateCheckStatus = SettingKey<String>(
    'lastUpdateCheckStatus',
    '',
    group: SettingGroup.update,
  );
  static const lastUpdateCheckResult = SettingKey<String>(
    'lastUpdateCheckResult',
    '',
    group: SettingGroup.update,
  );
  static const alwaysOntop = SettingKey<bool>(
    _SettingBoxKey.alwaysOntop,
    false,
    group: SettingGroup.misc,
  );
  /// 音量增强档位：off / light / strong / custom
  static const audioBoostMode = SettingKey<String>(
    'audioBoostMode',
    'off',
    group: SettingGroup.player,
  );

  /// 自定义音量增益（dB，0-12）
  static const audioBoostDb = SettingKey<double>(
    'audioBoostDb',
    6,
    group: SettingGroup.player,
  );
  static const defaultPlaySpeed = SettingKey<double>(
    _SettingBoxKey.defaultPlaySpeed,
    1.0,
    group: SettingGroup.player,
  );
  static const defaultShortcutForwardPlaySpeed = SettingKey<double>(
    _SettingBoxKey.defaultShortcutForwardPlaySpeed,
    2.0,
    group: SettingGroup.player,
  );
  static const defaultAspectRatioType = SettingKey<int>(
    _SettingBoxKey.defaultAspectRatioType,
    1,
    group: SettingGroup.player,
  );
  static const buttonSkipTime = SettingKey<int>(
    _SettingBoxKey.buttonSkipTime,
    80,
    group: SettingGroup.player,
  );
  static const arrowKeySkipTime = SettingKey<int>(
    _SettingBoxKey.arrowKeySkipTime,
    10,
    group: SettingGroup.player,
  );
  static const danmakuEnhance = SettingKey<bool>(
    _SettingBoxKey.danmakuEnhance,
    true,
    group: SettingGroup.danmaku,
  );
  /// Off on desktop and on on mobile, like the B 站 client.
  /// 弹幕服务地址；留空表示使用官方弹弹play（需凭据）。
  /// 自建 danmu_api 等服务填完整地址，如 http://192.168.1.10:9321
  static const danmakuApiServer = SettingKey<String>(
    'danmakuApiServer',
    '',
    group: SettingGroup.danmaku,
  );

  /// 自建弹幕服务的访问令牌（官方服务留空）。
  static const danmakuApiToken = SettingKey<String>(
    'danmakuApiToken',
    '',
    group: SettingGroup.danmaku,
  );
  static final pauseOnDanmakuEdit = SettingKey<bool>(
    'pauseOnDanmakuEdit',
    true,
    group: SettingGroup.danmaku,
    defaultResolver: (_) => !isDesktop(),
  );
  static const danmakuBorder = SettingKey<bool>(
    _SettingBoxKey.danmakuBorder,
    true,
    group: SettingGroup.danmaku,
  );
  static const danmakuBorderSize = SettingKey<double>(
    _SettingBoxKey.danmakuBorderSize,
    1.5,
    group: SettingGroup.danmaku,
  );
  static const danmakuOpacity = SettingKey<double>(
    _SettingBoxKey.danmakuOpacity,
    1.0,
    group: SettingGroup.danmaku,
  );
  static final danmakuFontSize = SettingKey<double>(
    _SettingBoxKey.danmakuFontSize,
    25.0,
    group: SettingGroup.danmaku,
    defaultResolver: (context) => context.compactLayout ? 16.0 : 25.0,
  );
  static const danmakuTop = SettingKey<bool>(
    _SettingBoxKey.danmakuTop,
    true,
    group: SettingGroup.danmaku,
  );
  static const danmakuScroll = SettingKey<bool>(
    _SettingBoxKey.danmakuScroll,
    true,
    group: SettingGroup.danmaku,
  );
  static const danmakuBottom = SettingKey<bool>(
    _SettingBoxKey.danmakuBottom,
    false,
    group: SettingGroup.danmaku,
  );
  static const danmakuMassive = SettingKey<bool>(
    _SettingBoxKey.danmakuMassive,
    false,
    group: SettingGroup.danmaku,
  );
  static const danmakuDeduplication = SettingKey<bool>(
    _SettingBoxKey.danmakuDeduplication,
    false,
    group: SettingGroup.danmaku,
  );
  static const danmakuChConvert = SettingKey<int>(
    'danmakuChConvert',
    0,
    group: SettingGroup.danmaku,
  );
  static const danmakuArea = SettingKey<double>(
    _SettingBoxKey.danmakuArea,
    1.0,
    group: SettingGroup.danmaku,
  );
  static const danmakuColor = SettingKey<bool>(
    _SettingBoxKey.danmakuColor,
    true,
    group: SettingGroup.danmaku,
  );
  static const danmakuDuration = SettingKey<double>(
    _SettingBoxKey.danmakuDuration,
    8.0,
    group: SettingGroup.danmaku,
  );
  static const danmakuLineHeight = SettingKey<double>(
    _SettingBoxKey.danmakuLineHeight,
    1.6,
    group: SettingGroup.danmaku,
  );
  static const danmakuTimeOffset = SettingKey<double>(
    _SettingBoxKey.danmakuTimeOffset,
    0.0,
    group: SettingGroup.danmaku,
  );
  static const danmakuEnabledByDefault = SettingKey<bool>(
    _SettingBoxKey.danmakuEnabledByDefault,
    false,
    group: SettingGroup.danmaku,
  );
  static const danmakuBiliBiliSource = SettingKey<bool>(
    _SettingBoxKey.danmakuBiliBiliSource,
    true,
    group: SettingGroup.danmaku,
  );
  static const danmakuGamerSource = SettingKey<bool>(
    _SettingBoxKey.danmakuGamerSource,
    true,
    group: SettingGroup.danmaku,
  );
  static const danmakuDanDanSource = SettingKey<bool>(
    _SettingBoxKey.danmakuDanDanSource,
    true,
    group: SettingGroup.danmaku,
  );
  static const danmakuFontWeight = SettingKey<int>(
    _SettingBoxKey.danmakuFontWeight,
    4,
    group: SettingGroup.danmaku,
  );
  static const danmakuFollowSpeed = SettingKey<bool>(
    _SettingBoxKey.danmakuFollowSpeed,
    true,
    group: SettingGroup.danmaku,
  );
  static const danmakuRememberSource = SettingKey<bool>(
    'danmakuRememberSource',
    true,
    group: SettingGroup.danmaku,
  );
  static const dandanAppId = SettingKey<String>(
    'dandanAppId',
    '',
    group: SettingGroup.dandan,
  );
  static const dandanAppSecret = SettingKey<String>(
    'dandanAppSecret',
    '',
    group: SettingGroup.dandan,
  );
  static const themeMode = SettingKey<String>(
    _SettingBoxKey.themeMode,
    'system',
    group: SettingGroup.theme,
  );
  static const themeColor = SettingKey<String>(
    _SettingBoxKey.themeColor,
    'default',
    group: SettingGroup.theme,
  );
  static const privateMode = SettingKey<bool>(
    _SettingBoxKey.privateMode,
    false,
    group: SettingGroup.player,
  );
  static const autoPlay = SettingKey<bool>(
    _SettingBoxKey.autoPlay,
    true,
    group: SettingGroup.player,
  );
  static const autoPlayNext = SettingKey<bool>(
    _SettingBoxKey.autoPlayNext,
    true,
    group: SettingGroup.player,
  );
  static const playResume = SettingKey<bool>(
    _SettingBoxKey.playResume,
    true,
    group: SettingGroup.player,
  );
  static const showPlayerError = SettingKey<bool>(
    _SettingBoxKey.showPlayerError,
    false,
    group: SettingGroup.player,
  );
  static const oledEnhance = SettingKey<bool>(
    _SettingBoxKey.oledEnhance,
    false,
    group: SettingGroup.theme,
  );
  static const displayMode = SettingKey<String?>(
    _SettingBoxKey.displayMode,
    null,
    group: SettingGroup.interface,
  );
  static const enableGitProxy = SettingKey<bool>(
    _SettingBoxKey.enableGitProxy,
    true,
    group: SettingGroup.proxy,
  );
  static const ruleRepositoryUrl = SettingKey<String>(
    'ruleRepositoryUrl',
    '',
    group: SettingGroup.proxy,
  );
  static const enableBangumiProxy = SettingKey<bool>(
    _SettingBoxKey.enableBangumiProxy,
    true,
    group: SettingGroup.proxy,
  );
  static const imageAcceleration = SettingKey<String>(
    'imageAcceleration',
    'ech',
    group: SettingGroup.proxy,
  );
  // Unset modes inherit the old mirror switches (enabled by default).
  static const bangumiAcceleration = SettingKey<String>(
    'bangumiAcceleration',
    '',
    group: SettingGroup.proxy,
  );
  static const rulesMirror = SettingKey<String>(
    'rulesMirror',
    '',
    group: SettingGroup.proxy,
  );
  static const enableSystemProxy = SettingKey<bool>(
    _SettingBoxKey.enableSystemProxy,
    false,
    group: SettingGroup.proxy,
  );
  static const defaultStartupPage = SettingKey<String>(
    _SettingBoxKey.defaultStartupPage,
    '/tab/bili/',
    group: SettingGroup.interface,
  );
  static const navigationTabs = SettingKey<String>(
    'navigationTabs',
    '',
    group: SettingGroup.interface,
  );
  /// 是否允许在主内容区左右滑动切换相邻底部导航标签（默认开启）。
  static const navigationSwipe = SettingKey<bool>(
    'navigationSwipe',
    true,
    group: SettingGroup.interface,
  );
  static const featureNewHome = SettingKey<bool>(
    'featureNewHome',
    false,
    group: SettingGroup.interface,
  );
  static const featureCapsuleAppBar = SettingKey<bool>(
    'featureCapsuleAppBar',
    false,
    group: SettingGroup.interface,
  );
  static const featureCompactHud = SettingKey<bool>(
    'featureCompactHud',
    false,
    group: SettingGroup.interface,
  );
  static const featureWavyProgress = SettingKey<bool>(
    'featureWavyProgress',
    false,
    group: SettingGroup.interface,
  );
  static const featureImmersiveBars = SettingKey<bool>(
    'featureImmersiveBars',
    false,
    group: SettingGroup.interface,
  );
  static const webDavEnable = SettingKey<bool>(
    _SettingBoxKey.webDavEnable,
    false,
    group: SettingGroup.webdav,
  );
  static const webDavEnableHistory = SettingKey<bool>(
    _SettingBoxKey.webDavEnableHistory,
    false,
    group: SettingGroup.webdav,
  );
  static const webDavEnableCollect = SettingKey<bool>(
    _SettingBoxKey.webDavEnableCollect,
    false,
    group: SettingGroup.webdav,
  );
  static const webDavEnableDanmakuShield = SettingKey<bool>(
    'webDavEnableDanmakuShield',
    false,
    group: SettingGroup.webdav,
  );
  static const danmakuShieldSyncDeviceId = SettingKey<String>(
    'danmakuShieldSyncDeviceId',
    '',
    group: SettingGroup.sync,
  );
  static const danmakuShieldSyncState = SettingKey<String>(
    'danmakuShieldSyncState',
    '',
    group: SettingGroup.sync,
  );
  static const danmakuShieldSyncCorruptState = SettingKey<String>(
    'danmakuShieldSyncCorruptState',
    '',
    group: SettingGroup.sync,
  );
  static const webDavURL = SettingKey<String>(
    _SettingBoxKey.webDavURL,
    '',
    group: SettingGroup.webdav,
  );
  static const webDavUsername = SettingKey<String>(
    _SettingBoxKey.webDavUsername,
    '',
    group: SettingGroup.webdav,
  );
  static const webDavPassword = SettingKey<String>(
    _SettingBoxKey.webDavPassword,
    '',
    group: SettingGroup.webdav,
  );
  static const lowMemoryMode = SettingKey<bool>(
    _SettingBoxKey.lowMemoryMode,
    false,
    group: SettingGroup.player,
  );
  // Null preserves the legacy lowMemoryMode choice until a policy is selected.
  static const lowMemoryPolicy = SettingKey<String?>(
    'lowMemoryPolicy',
    null,
    group: SettingGroup.player,
  );
  /// Whether startup prebuffering is enabled for online and Jellyfin playback.
  static const prebufferEnabled = SettingKey<bool>(
    'prebufferEnabled',
    true,
    group: SettingGroup.player,
  );
  /// Target seconds to buffer ahead before starting online/Jellyfin playback.
  static const prebufferSeconds = SettingKey<int>(
    'prebufferSeconds',
    5,
    group: SettingGroup.player,
  );
  static const showWindowButton = SettingKey<bool>(
    _SettingBoxKey.showWindowButton,
    false,
    group: SettingGroup.theme,
  );
  static const useDynamicColor = SettingKey<bool>(
    _SettingBoxKey.useDynamicColor,
    false,
    group: SettingGroup.theme,
  );
  static const exitBehavior = SettingKey<int>(
    _SettingBoxKey.exitBehavior,
    2,
    group: SettingGroup.interface,
  );
  static const playerDebugMode = SettingKey<bool>(
    _SettingBoxKey.playerDebugMode,
    false,
    group: SettingGroup.player,
  );
  static const syncPlayEndPoint = SettingKey<String>(
    _SettingBoxKey.syncPlayEndPoint,
    defaultSyncPlayEndPoint,
    group: SettingGroup.player,
  );
  static const syncPlayUserName = SettingKey<String>(
    'syncPlayUserName',
    '',
    group: SettingGroup.player,
  );
  static const androidEnableOpenSLES = SettingKey<bool>(
    _SettingBoxKey.androidEnableOpenSLES,
    true,
    group: SettingGroup.player,
  );
  static const androidVideoRenderer = SettingKey<String>(
    _SettingBoxKey.androidVideoRenderer,
    'auto',
    group: SettingGroup.player,
  );
  static const androidAutoEnterPIP = SettingKey<bool>(
    _SettingBoxKey.androidAutoEnterPIP,
    false,
    group: SettingGroup.player,
  );
  static const defaultSuperResolutionMode = SettingKey<int>(
    _SettingBoxKey.defaultSuperResolutionMode,
    1,
    group: SettingGroup.player,
  );
  static const disableSuperResolutionWarning = SettingKey<bool>(
    _SettingBoxKey.disableSuperResolutionWarning,
    false,
    group: SettingGroup.player,
  );
  static const playerDisableAnimations = SettingKey<bool>(
    _SettingBoxKey.playerDisableAnimations,
    false,
    group: SettingGroup.player,
  );
  static const playerLogLevel = SettingKey<int>(
    _SettingBoxKey.playerLogLevel,
    2,
    group: SettingGroup.player,
  );
  static const timelineNotShowAbandonedBangumis = SettingKey<bool>(
    _SettingBoxKey.timelineNotShowAbandonedBangumis,
    false,
    group: SettingGroup.collect,
  );
  static const timelineNotShowWatchedBangumis = SettingKey<bool>(
    _SettingBoxKey.timelineNotShowWatchedBangumis,
    false,
    group: SettingGroup.collect,
  );
  static const timelineOnlyShowWatchingBangumis = SettingKey<bool>(
    _SettingBoxKey.timelineOnlyShowWatchingBangumis,
    false,
    group: SettingGroup.collect,
  );
  static const useSystemFont = SettingKey<bool>(
    _SettingBoxKey.useSystemFont,
    false,
    group: SettingGroup.theme,
  );
  static const forceAdBlocker = SettingKey<bool>(
    _SettingBoxKey.forceAdBlocker,
    false,
    group: SettingGroup.player,
  );
  static const backgroundPlayback = SettingKey<bool>(
    _SettingBoxKey.backgroundPlayback,
    false,
    group: SettingGroup.player,
  );
  static const proxyEnable = SettingKey<bool>(
    _SettingBoxKey.proxyEnable,
    false,
    group: SettingGroup.proxy,
  );
  static const proxyConfigured = SettingKey<bool>(
    _SettingBoxKey.proxyConfigured,
    false,
    group: SettingGroup.proxy,
  );
  static const proxyUrl = SettingKey<String>(
    _SettingBoxKey.proxyUrl,
    '',
    group: SettingGroup.proxy,
  );
  static const proxyTestUrl = SettingKey<String>(
    _SettingBoxKey.proxyTestUrl,
    '',
    group: SettingGroup.proxy,
  );
  // 统一服务主机列表（JSON 数组，含局域网 / Tailscale / 公网主机，跨设备备份同步）
  static const serviceHosts = SettingKey<String>(
    'serviceHosts',
    '[]',
    group: SettingGroup.proxy,
  );
  // 本地迁移标记：是否已执行过首次启动从各服务配置提取主机（不进入 SettingsKeys.all）
  static const serviceHostsMigrated = SettingKey<bool>(
    'serviceHostsMigrated',
    false,
    group: SettingGroup.proxy,
  );
  static const showRating = SettingKey<bool>(
    _SettingBoxKey.showRating,
    true,
    group: SettingGroup.interface,
  );
  static const defaultCollectLayout = SettingKey<String>(
    'defaultCollectLayout',
    'list',
    group: SettingGroup.interface,
  );
  static const downloadParallelEpisodes = SettingKey<int>(
    _SettingBoxKey.downloadParallelEpisodes,
    2,
    group: SettingGroup.download,
  );
  static const downloadParallelSegments = SettingKey<int>(
    _SettingBoxKey.downloadParallelSegments,
    3,
    group: SettingGroup.download,
  );
  static const downloadDanmaku = SettingKey<bool>(
    _SettingBoxKey.downloadDanmaku,
    true,
    group: SettingGroup.download,
  );
  static const downloadDirectory = SettingKey<String>(
    _SettingBoxKey.downloadDirectory,
    '',
    group: SettingGroup.download,
  );
  // macOS only: security-scoped bookmark that keeps downloadDirectory
  // writable across app restarts under the sandbox.
  static const downloadDirectoryBookmark = SettingKey<String>(
    'downloadDirectoryBookmark',
    '',
    group: SettingGroup.download,
  );
  static const shortcutDialogShown = SettingKey<bool>(
    _SettingBoxKey.shortcutDialogShown,
    false,
    group: SettingGroup.misc,
  );
  static const onboardingCompleted = SettingKey<bool>(
    'onboardingCompleted',
    false,
    group: SettingGroup.misc,
  );
  static const bangumiSyncEnable = SettingKey<bool>(
    _SettingBoxKey.bangumiSyncEnable,
    false,
    group: SettingGroup.bangumi,
  );
  static const bangumiAccessToken = SettingKey<String>(
    _SettingBoxKey.bangumiAccessToken,
    '',
    group: SettingGroup.bangumi,
  );
  static const bangumiSyncPriority = SettingKey<int>(
    _SettingBoxKey.bangumiSyncPriority,
    0,
    group: SettingGroup.bangumi,
  );
  static const bangumiImmediateSyncToastEnable = SettingKey<bool>(
    _SettingBoxKey.bangumiImmediateSyncToastEnable,
    true,
    group: SettingGroup.bangumi,
  );
  static const brightnessVolumeGesture = SettingKey<bool>(
    _SettingBoxKey.brightnessVolumeGesture,
    true,
    group: SettingGroup.player,
  );
  static const doubleTapSeek = SettingKey<bool>(
    'doubleTapSeek',
    false,
    group: SettingGroup.player,
  );
  static const doubleTapSeekSeconds = SettingKey<int>(
    'doubleTapSeekSeconds',
    10,
    group: SettingGroup.player,
  );
  /// 触屏双击左右快进/快退的侧区宽度占比（0.30 ~ 0.45，默认 0.40）。
  static const doubleTapSeekSideZoneRatio = SettingKey<double>(
    'doubleTapSeekSideZoneRatio',
    0.4,
    group: SettingGroup.player,
  );
  static const twoFingerTapScreenshot = SettingKey<bool>(
    'twoFingerTapScreenshot',
    false,
    group: SettingGroup.player,
  );
  static const historySyncDeviceId = SettingKey<String>(
    _SettingBoxKey.historySyncDeviceId,
    '',
    group: SettingGroup.sync,
  );
  static const historySyncSequence = SettingKey<int>(
    _SettingBoxKey.historySyncSequence,
    0,
    group: SettingGroup.sync,
  );
  static const historySyncSnapshotInitialized = SettingKey<bool>(
    _SettingBoxKey.historySyncSnapshotInitialized,
    false,
    group: SettingGroup.sync,
  );
  static const playerControllerLayerDisappearTime = SettingKey<int>(
    'playerControllerLayerDisappearTime',
    4000,
    group: SettingGroup.player,
  );
  static const defaultVolume = SettingKey<double>(
    'defaultVolume',
    100.0,
    group: SettingGroup.player,
  );
  static const playerMuted = SettingKey<bool>(
    'playerMuted',
    false,
    group: SettingGroup.player,
  );
  static const subtitleUseLibass = SettingKey<bool>(
    'subtitleUseLibass',
    true,
    group: SettingGroup.player,
  );
  static const subtitleFontSize = SettingKey<double>(
    'subtitleFontSize',
    32.0,
    group: SettingGroup.player,
  );
  static const subtitleScale = SettingKey<double>(
    'subtitleScale',
    1.0,
    group: SettingGroup.player,
  );
  static const subtitleColor = SettingKey<int>(
    'subtitleColor',
    0xFFFFFFFF,
    group: SettingGroup.player,
  );
  static const subtitleBold = SettingKey<bool>(
    'subtitleBold',
    false,
    group: SettingGroup.player,
  );
  static const subtitleBottomPadding = SettingKey<double>(
    'subtitleBottomPadding',
    24.0,
    group: SettingGroup.player,
  );
  // Global subtitle appearance v2 (independent keys; legacy keys kept intact).
  static const subtitleFontScale = SettingKey<double>(
    'subtitleFontScale',
    1.0,
    group: SettingGroup.player,
  );
  static const subtitleBottomMarginPortrait = SettingKey<double>(
    'subtitleBottomMarginPortrait',
    32.0,
    group: SettingGroup.player,
  );
  static const subtitleBottomMarginLandscape = SettingKey<double>(
    'subtitleBottomMarginLandscape',
    48.0,
    group: SettingGroup.player,
  );
  static const subtitleOutlineWidth = SettingKey<double>(
    'subtitleOutlineWidth',
    2.0,
    group: SettingGroup.player,
  );
  static const subtitleShadowEnabled = SettingKey<bool>(
    'subtitleShadowEnabled',
    true,
    group: SettingGroup.player,
  );
  static const subtitleBackgroundOpacity = SettingKey<double>(
    'subtitleBackgroundOpacity',
    0.35,
    group: SettingGroup.player,
  );
  static const preferredAudioLanguages = SettingKey<String>(
    'preferredAudioLanguages',
    '',
    group: SettingGroup.player,
  );
  // Empty string resolves to AudioSelectionMode.originalFirst (including for
  // legacy users who already have preferredAudioLanguages saved).
  static const audioSelectionMode = SettingKey<String>(
    'audioSelectionMode',
    '',
    group: SettingGroup.player,
  );
  static const rememberManualAudioSelection = SettingKey<bool>(
    'rememberManualAudioSelection',
    true,
    group: SettingGroup.player,
  );
  // Empty string defers to legacy hAenable until the user selects a mode.
  static const playerDecodeMode = SettingKey<String>(
    'playerDecodeMode',
    '',
    group: SettingGroup.player,
  );
  static const jellyfinServerUrl = SettingKey<String>(
    'jellyfinServerUrl',
    '',
    group: SettingGroup.jellyfin,
  );
  static const jellyfinUsername = SettingKey<String>(
    'jellyfinUsername',
    '',
    group: SettingGroup.jellyfin,
  );
  static const jellyfinPassword = SettingKey<String>(
    'jellyfinPassword',
    '',
    group: SettingGroup.jellyfin,
  );
  static const jellyfinAccessToken = SettingKey<String>(
    'jellyfinAccessToken',
    '',
    group: SettingGroup.jellyfin,
  );
  static const jellyfinUserId = SettingKey<String>(
    'jellyfinUserId',
    '',
    group: SettingGroup.jellyfin,
  );
  static const jellyfinServerName = SettingKey<String>(
    'jellyfinServerName',
    '',
    group: SettingGroup.jellyfin,
  );
  static const jellyfinServerVersion = SettingKey<String>(
    'jellyfinServerVersion',
    '',
    group: SettingGroup.jellyfin,
  );
  /// 已绑定的 Jellyfin 服务器唯一标识（ServerId），用于探测阶段校验派生地址身份。
  static const jellyfinServerId = SettingKey<String>(
    'jellyfinServerId',
    '',
    group: SettingGroup.jellyfin,
  );
  static const jellyfinDeviceId = SettingKey<String>(
    'jellyfinDeviceId',
    '',
    group: SettingGroup.jellyfin,
  );
  static const jellyfinServerUrls = SettingKey<String>(
    'jellyfinServerUrls',
    '',
    group: SettingGroup.jellyfin,
  );
  static const jellyfinActiveServerUrl = SettingKey<String>(
    'jellyfinActiveServerUrl',
    '',
    group: SettingGroup.jellyfin,
  );
  /// Jellyfin 媒体库本地紧凑缓存（仅用于冷启动首屏秒开，不纳入 SettingsKeys.all 跨设备备份）。
  static const jellyfinLibraryCache = SettingKey<String>(
    'jellyfinLibraryCache',
    '',
    group: SettingGroup.jellyfin,
  );
  /// Jellyfin 弹幕匹配记忆缓存（JSON 映射表，不纳入 SettingsKeys.all 跨设备备份）。
  static const jellyfinDanmakuMatchMemory = SettingKey<String>(
    'jellyfinDanmakuMatchMemory',
    '',
    group: SettingGroup.jellyfin,
  );
  static const mangaReadingMode = SettingKey<String>(
    'mangaReadingMode',
    'vertical',
    group: SettingGroup.manga,
  );
  static const mangaReadingModesByPath = SettingKey<String>(
    'mangaReadingModesByPath',
    '{}',
    group: SettingGroup.manga,
  );
  static const mangaReadingDirection = SettingKey<String>(
    'mangaReadingDirection',
    'rtl',
    group: SettingGroup.manga,
  );
  static const mangaProgressMap = SettingKey<String>(
    'mangaProgressMap',
    '{}',
    group: SettingGroup.manga,
  );
  static const mangaHiddenPaths = SettingKey<String>(
    'mangaHiddenPaths',
    '[]',
    group: SettingGroup.manga,
  );
  static const mangaPreloadPages = SettingKey<int>(
    'mangaPreloadPages',
    3,
    group: SettingGroup.manga,
  );
  static const mangaRootDirectories = SettingKey<String>(
    'mangaRootDirectories',
    '[]',
    group: SettingGroup.manga,
  );
  static const mangaArchiveFiles = SettingKey<String>(
    'mangaArchiveFiles',
    '[]',
    group: SettingGroup.manga,
  );
  static const mangaServers = SettingKey<String>(
    'mangaServers',
    '[]',
    group: SettingGroup.mangaServer,
  );
  static const mangaServerCredentials = SettingKey<String>(
    'mangaServerCredentials',
    '{}',
    group: SettingGroup.mangaServer,
  );
  static const mangaServerProgressMap = SettingKey<String>(
    'mangaServerProgressMap',
    '{}',
    group: SettingGroup.mangaServer,
  );
  static const neosekaiEnabled = SettingKey<bool>(
    'neosekaiEnabled',
    true,
    group: SettingGroup.neosekai,
  );
  static const neosekaiBaseUrl = SettingKey<String>(
    'neosekaiBaseUrl',
    'https://api.neosek.ai/api/v1',
    group: SettingGroup.neosekai,
  );
  static const neosekaiMangaProgressMap = SettingKey<String>(
    'neosekaiMangaProgressMap',
    '{}',
    group: SettingGroup.neosekai,
  );
  static const neosekaiNovelProgressMap = SettingKey<String>(
    'neosekaiNovelProgressMap',
    '{}',
    group: SettingGroup.neosekai,
  );
  static const neosekaiNovelReaderPrefs = SettingKey<String>(
    'neosekaiNovelReaderPrefs',
    '{}',
    group: SettingGroup.neosekai,
  );
  static const neosekaiAsmrProgressMap = SettingKey<String>(
    'neosekaiAsmrProgressMap',
    '{}',
    group: SettingGroup.neosekai,
  );

  /// B 站登录凭据（仅存本机，标记为敏感项，严禁纳入 SettingsKeys.all 跨设备备份与日志输出）。
  static const biliSessdata = SettingKey<String>(
    'biliSessdata',
    '',
    group: SettingGroup.bili,
    sensitive: true,
  );
  static const biliJct = SettingKey<String>(
    'biliJct',
    '',
    group: SettingGroup.bili,
    sensitive: true,
  );
  static const biliDedeUserId = SettingKey<String>(
    'biliDedeUserId',
    '',
    group: SettingGroup.bili,
    sensitive: true,
  );
  static const biliDedeUserIdCkMd5 = SettingKey<String>(
    'biliDedeUserIdCkMd5',
    '',
    group: SettingGroup.bili,
    sensitive: true,
  );
  static const biliBuvid3 = SettingKey<String>(
    'biliBuvid3',
    '',
    group: SettingGroup.bili,
    sensitive: true,
  );
  static const biliRefreshToken = SettingKey<String>(
    'biliRefreshToken',
    '',
    group: SettingGroup.bili,
    sensitive: true,
  );

  /// B 站当前账号 nav 信息本机缓存（JSON 字符串，不纳入 SettingsKeys.all 跨设备备份）。
  static const biliUserInfoCache = SettingKey<String>(
    'biliUserInfoCache',
    '',
    group: SettingGroup.bili,
  );

  /// B 站偏好清晰度上限（0=自动按账号权限最高，32=480P，64=720P，80=1080P，120=4K）。
  static const biliMaxQuality = SettingKey<int>(
    'biliMaxQuality',
    0,
    group: SettingGroup.bili,
  );

  /// 播放 B 站视频时是否默认启用 B 站弹幕源。
  static const biliUseDanmaku = SettingKey<bool>(
    'biliUseDanmaku',
    true,
    group: SettingGroup.bili,
  );

  /// 播放 B 站视频/番剧时是否将观看进度同步回写到当前 B 站账号。
  static const biliSyncProgress = SettingKey<bool>(
    'biliSyncProgress',
    true,
    group: SettingGroup.bili,
  );

  /// 是否在 B 站首页顶部分区栏显示「直播」入口。
  static const biliShowLiveEntry = SettingKey<bool>(
    'biliShowLiveEntry',
    true,
    group: SettingGroup.bili,
  );

  /// B 站全部本机敏感凭据键集合（仅存本机、禁止跨设备备份与日志输出）。
  static const List<SettingKey<String>> biliCredentialKeys =
      <SettingKey<String>>[
    biliSessdata,
    biliJct,
    biliDedeUserId,
    biliDedeUserIdCkMd5,
    biliBuvid3,
    biliRefreshToken,
  ];

  static final List<SettingKey<Object?>> all = [
    hAenable,
    hardwareDecoder,
    searchEnhanceEnable,
    autoUpdate,
    checkPluginUpdateOnStartup,
    updateManifestUrls,
    updateActiveSourceUrl,
    autoUpdateWifiOnly,
    lastUpdateCheckAt,
    lastUpdateCheckStatus,
    lastUpdateCheckResult,
    alwaysOntop,
    defaultPlaySpeed,
    defaultShortcutForwardPlaySpeed,
    defaultAspectRatioType,
    buttonSkipTime,
    arrowKeySkipTime,
    danmakuEnhance,
    pauseOnDanmakuEdit,
    danmakuBorder,
    danmakuBorderSize,
    danmakuOpacity,
    danmakuFontSize,
    danmakuTop,
    danmakuScroll,
    danmakuBottom,
    danmakuMassive,
    danmakuDeduplication,
    danmakuChConvert,
    danmakuArea,
    danmakuColor,
    danmakuDuration,
    danmakuLineHeight,
    danmakuTimeOffset,
    danmakuEnabledByDefault,
    danmakuBiliBiliSource,
    danmakuGamerSource,
    danmakuDanDanSource,
    danmakuFontWeight,
    danmakuFollowSpeed,
    danmakuRememberSource,
    dandanAppId,
    dandanAppSecret,
    themeMode,
    themeColor,
    privateMode,
    autoPlay,
    autoPlayNext,
    playResume,
    showPlayerError,
    oledEnhance,
    displayMode,
    enableGitProxy,
    ruleRepositoryUrl,
    enableBangumiProxy,
    imageAcceleration,
    bangumiAcceleration,
    rulesMirror,
    enableSystemProxy,
    defaultStartupPage,
    navigationTabs,
    navigationSwipe,
    featureNewHome,
    featureCapsuleAppBar,
    featureCompactHud,
    featureWavyProgress,
    featureImmersiveBars,
    webDavEnable,
    webDavEnableHistory,
    webDavEnableCollect,
    webDavEnableDanmakuShield,
    danmakuShieldSyncDeviceId,
    danmakuShieldSyncState,
    danmakuShieldSyncCorruptState,
    webDavURL,
    webDavUsername,
    webDavPassword,
    lowMemoryMode,
    lowMemoryPolicy,
    prebufferEnabled,
    prebufferSeconds,
    showWindowButton,
    useDynamicColor,
    exitBehavior,
    playerDebugMode,
    syncPlayEndPoint,
    syncPlayUserName,
    androidEnableOpenSLES,
    androidVideoRenderer,
    androidAutoEnterPIP,
    defaultSuperResolutionMode,
    disableSuperResolutionWarning,
    playerDisableAnimations,
    playerLogLevel,
    timelineNotShowAbandonedBangumis,
    timelineNotShowWatchedBangumis,
    timelineOnlyShowWatchingBangumis,
    useSystemFont,
    forceAdBlocker,
    backgroundPlayback,
    proxyEnable,
    proxyConfigured,
    proxyUrl,
    proxyTestUrl,
    serviceHosts,
    showRating,
    defaultCollectLayout,
    downloadParallelEpisodes,
    downloadParallelSegments,
    downloadDanmaku,
    downloadDirectory,
    downloadDirectoryBookmark,
    shortcutDialogShown,
    onboardingCompleted,
    bangumiSyncEnable,
    bangumiAccessToken,
    bangumiSyncPriority,
    bangumiImmediateSyncToastEnable,
    brightnessVolumeGesture,
    doubleTapSeek,
    doubleTapSeekSeconds,
    doubleTapSeekSideZoneRatio,
    twoFingerTapScreenshot,
    historySyncDeviceId,
    historySyncSequence,
    historySyncSnapshotInitialized,
    playerControllerLayerDisappearTime,
    defaultVolume,
    playerMuted,
    subtitleUseLibass,
    subtitleFontSize,
    subtitleScale,
    subtitleColor,
    subtitleBold,
    subtitleBottomPadding,
    subtitleFontScale,
    subtitleBottomMarginPortrait,
    subtitleBottomMarginLandscape,
    subtitleOutlineWidth,
    subtitleShadowEnabled,
    subtitleBackgroundOpacity,
    preferredAudioLanguages,
    audioSelectionMode,
    rememberManualAudioSelection,
    audioBoostMode,
    audioBoostDb,
    playerDecodeMode,
    jellyfinServerUrl,
    jellyfinUsername,
    jellyfinPassword,
    jellyfinAccessToken,
    jellyfinUserId,
    jellyfinServerName,
    jellyfinServerVersion,
    jellyfinServerId,
    jellyfinDeviceId,
    jellyfinServerUrls,
    jellyfinActiveServerUrl,
    mangaReadingMode,
    mangaReadingModesByPath,
    mangaReadingDirection,
    mangaProgressMap,
    mangaHiddenPaths,
    mangaPreloadPages,
    mangaRootDirectories,
    mangaArchiveFiles,
    mangaServers,
    mangaServerCredentials,
    mangaServerProgressMap,
    neosekaiEnabled,
    neosekaiBaseUrl,
    neosekaiMangaProgressMap,
    neosekaiNovelProgressMap,
    neosekaiNovelReaderPrefs,
    neosekaiAsmrProgressMap,
    biliMaxQuality,
    biliUseDanmaku,
    biliSyncProgress,
    biliShowLiveEntry,
  ];

  static List<SettingKey<Object?>> byGroup(SettingGroup group) {
    return [
      for (final key in all)
        if (key.group == group) key
    ];
  }

  SettingsKeys._();
}

// Historical Hive key names used by settings created before the typed registry.
// Keep these strings stable so existing users keep their saved settings.
// New settings do not need to be added here unless they intentionally reuse an
// existing persisted key.
class _SettingBoxKey {
  static const String hAenable = 'hAenable',
      hardwareDecoder = 'hardwareDecoder',
      searchEnhanceEnable = 'searchEnhanceEnable',
      autoUpdate = 'autoUpdate',
      alwaysOntop = 'alwaysOntop',
      defaultPlaySpeed = 'defaultPlaySpeed',
      defaultShortcutForwardPlaySpeed = 'defaultShortcutForwardPlaySpeed',
      defaultAspectRatioType = 'defaultAspectRatioType',
      buttonSkipTime = 'buttonSkipTime',
      arrowKeySkipTime = 'arrowKeySkipTime',
      danmakuEnhance = 'danmakuEnhance',
      danmakuBorder = 'danmakuBorder',
      danmakuBorderSize = 'danmakuBorderSize',
      danmakuOpacity = 'danmakuOpacity',
      danmakuFontSize = 'danmakuFontSize',
      danmakuTop = 'danmakuTop',
      danmakuScroll = 'danmakuScroll',
      danmakuBottom = 'danmakuBottom',
      danmakuMassive = 'danmakuMassive',
      danmakuDeduplication = 'danmakuDeduplication',
      danmakuArea = 'danmakuArea',
      danmakuColor = 'danmakuColor',
      danmakuDuration = 'danmakuDuration',
      danmakuLineHeight = 'danmakuLineHeight',
      danmakuTimeOffset = 'danmakuTimeOffset',
      danmakuEnabledByDefault = 'danmakuEnabledByDefault',
      danmakuBiliBiliSource = 'danmakuBiliBiliSource',
      danmakuGamerSource = 'danmakuGamerSource',
      danmakuDanDanSource = 'danmakuDanDanSource',
      danmakuFontWeight = 'danmakuFontWeight',
      danmakuFollowSpeed = 'danmakuFollowSpeed',
      themeMode = 'themeMode',
      themeColor = 'themeColor',
      privateMode = 'privateMode',
      autoPlay = 'autoPlay',
      autoPlayNext = 'autoPlayNext',
      playResume = 'playResume',
      showPlayerError = 'showPlayerError',
      oledEnhance = 'oledEnhance',
      displayMode = 'displayMode',
      enableGitProxy = 'enableGitProxy',
      enableBangumiProxy = 'enableBangumiProxy',
      enableSystemProxy = 'enableSystemProxy',
      defaultStartupPage = 'defaultStartupPage',
      webDavEnable = 'webDavEnable',
      webDavEnableHistory = 'webDavEnableHistory',
      webDavEnableCollect = 'webDavEnableCollect',
      webDavURL = 'webDavURL',
      webDavUsername = 'webDavUsername',
      webDavPassword = 'webDavPasswd',
      lowMemoryMode = 'lowMemoryMode',
      showWindowButton = 'showWindowButton',
      useDynamicColor = 'useDynamicColor',
      exitBehavior = 'exitBehavior',
      playerDebugMode = 'playerDebugMode',
      syncPlayEndPoint = 'syncPlayEndPoint',
      androidEnableOpenSLES = 'androidEnableOpenSLES',
      androidVideoRenderer = 'androidVideoRenderer',
      androidAutoEnterPIP = 'androidAutoEnterPIP',
      defaultSuperResolutionMode = 'defaultSuperResolutionType',
      disableSuperResolutionWarning = 'superResolutionWarn',
      playerDisableAnimations = 'playerDisableAnimations',
      playerLogLevel = 'playerLogLevel',
      timelineNotShowAbandonedBangumis = 'timelineNotShowAbandonedBangumis',
      timelineNotShowWatchedBangumis = 'timelineNotShowWatchedBangumis',
      timelineOnlyShowWatchingBangumis = 'timelineOnlyShowWatchingBangumis',
      useSystemFont = 'useSystemFont',
      forceAdBlocker = 'forceAdBlocker',
      backgroundPlayback = 'backgroundPlayback',
      proxyEnable = 'proxyEnable',
      proxyConfigured = 'proxyConfigured',
      proxyUrl = 'proxyUrl',
      proxyTestUrl = 'proxyTestUrl',
      showRating = 'showRating',
      downloadParallelEpisodes = 'downloadParallelEpisodes',
      downloadParallelSegments = 'downloadParallelSegments',
      downloadDanmaku = 'downloadDanmaku',
      downloadDirectory = 'downloadDirectory',
      shortcutDialogShown = 'shortcutDialogShown',
      bangumiSyncEnable = 'bangumiSyncEnable',
      bangumiAccessToken = 'bangumiAccessToken',
      bangumiSyncPriority = 'bangumiSyncPriority',
      bangumiImmediateSyncToastEnable = 'bangumiImmediateSyncToastEnable',
      brightnessVolumeGesture = 'brightnessVolumeGesture',
      historySyncDeviceId = 'historySyncDeviceId',
      historySyncSequence = 'historySyncSequence',
      historySyncSnapshotInitialized = 'historySyncSnapshotInitialized';
}
