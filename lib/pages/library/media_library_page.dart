import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/bean/widget/connected_button_group.dart';
import 'package:kazumi/pages/library/library_jellyfin_view.dart';
import 'package:kazumi/pages/library/library_local_view.dart';
import 'package:kazumi/pages/library/library_tab_state.dart';
import 'package:kazumi/pages/local/local_history_controller.dart';
import 'package:kazumi/pages/manga/library_manga_view.dart';
import 'package:kazumi/pages/manga/manga_library_controller.dart';
import 'package:kazumi/pages/manga_server/library_manga_server_view.dart';
import 'package:kazumi/pages/menu/route_visibility.dart';
import 'package:kazumi/pages/neosekai/library_neosekai_view.dart';
import 'package:kazumi/repositories/manga_repository.dart';
import 'package:kazumi/services/jellyfin/jellyfin_network_utils.dart';
import 'package:kazumi/services/jellyfin/jellyfin_playback_reporter.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/local/local_media_picker_service.dart';
import 'package:kazumi/services/manga/manga_archive_service.dart';
import 'package:kazumi/services/manga/manga_picker_service.dart';
import 'package:kazumi/services/manga/manga_scanner_service.dart';
import 'package:kazumi/services/manga_server/manga_server_service.dart';
import 'package:kazumi/services/neosekai/neosekai_service.dart';
import 'package:kazumi/services/storage/feature_flags.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:url_launcher/url_launcher.dart';

class MediaLibraryPage extends StatefulWidget {
  const MediaLibraryPage({
    super.key,
    required this.jellyfinService,
    required this.playbackReporter,
    required this.localHistoryController,
    required this.localPickerService,
    required this.tabState,
    this.mangaLibraryController,
    this.mangaServerService,
    this.neosekaiService,
  });

  final JellyfinService jellyfinService;
  final JellyfinPlaybackReporter playbackReporter;
  final LocalHistoryController localHistoryController;
  final LocalMediaPickerService localPickerService;
  final MediaLibraryTabState tabState;
  final MangaLibraryController? mangaLibraryController;
  final MangaServerService? mangaServerService;
  final NeoSekaiService? neosekaiService;

  @override
  State<MediaLibraryPage> createState() => _MediaLibraryPageState();
}

class _MediaLibraryPageState extends State<MediaLibraryPage> {
  static const _androidIntentChannel = MethodChannel(
    'com.predidit.kazumi/intent',
  );
  static final _tailscaleIntent = Uri.parse(
    'intent://#Intent;package=com.tailscale.ipn;end',
  );
  static final _tailscaleMachinesUrl = Uri.https(
    'login.tailscale.com',
    '/admin/machines',
  );

  final _jellyfinKey = GlobalKey<LibraryJellyfinViewState>();
  final _localKey = GlobalKey<LibraryLocalViewState>();
  final _mangaKey = GlobalKey<LibraryMangaViewState>();
  final _mangaServerKey = GlobalKey<LibraryMangaServerViewState>();
  final _neosekaiKey = GlobalKey<LibraryNeoSekaiViewState>();
  MangaLibraryController? _ownedMangaController;
  MangaServerService? _ownedMangaServerService;
  NeoSekaiService? _ownedNeoSekaiService;
  late Listenable _headerListenable;
  late Listenable _bodyListenable;
  bool _openingTailscale = false;
  // 懒加载：只有访问过的分段才真正构建（媒体库首开曾一次性 init 5 个重页面）
  final Set<MediaLibrarySegment> _visitedSegments = <MediaLibrarySegment>{};
  // 加载/忙碌状态仅影响 AppBar 按钮，使用 ValueNotifier 合并进 _headerListenable，
  // 避免任何分段加载态切换都触发整个媒体库与所有已挂载 IndexedStack 子页面重建。
  final ValueNotifier<bool> _jellyfinLoading = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _localBusy = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _mangaBusy = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _mangaServerLoading = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _neosekaiLoading = ValueNotifier<bool>(false);

  // 缓存分段标签测量结果，避免 LayoutBuilder 每次重建重复创建/排版 4-5 个 TextPainter。
  _SegmentWidthCacheKey? _segmentWidthCacheKey;
  double _cachedRequiredWidth = 0.0;
  double _cachedWidestSegment = 0.0;

  MangaLibraryController get _mangaController {
    final provided = widget.mangaLibraryController;
    if (provided != null) return provided;
    return _ownedMangaController ??= _createFallbackMangaController();
  }

  MangaServerService get _mangaServerService {
    final provided = widget.mangaServerService;
    if (provided != null) return provided;
    return _ownedMangaServerService ??= MangaServerService();
  }

  NeoSekaiService get _neosekaiService {
    final provided = widget.neosekaiService;
    if (provided != null) return provided;
    return _ownedNeoSekaiService ??= NeoSekaiService();
  }

  MangaLibraryController _createFallbackMangaController() {
    final archiveService = MangaArchiveService();
    return MangaLibraryController(
      repository: MangaRepository(),
      scannerService: MangaScannerService(archiveService: archiveService),
      pickerService: const MangaPickerService(),
      archiveService: archiveService,
    );
  }

  @override
  void initState() {
    super.initState();
    _headerListenable = _buildHeaderListenable();
    _bodyListenable = _buildBodyListenable();
    // 立即登记当前初始分段，避免首次打开媒体库时 IndexedStack 命中 SizedBox.shrink() 白屏。
    _visitedSegments.add(_resolveActiveSegment());
  }

  MediaLibrarySegment _resolveActiveSegment() {
    final neosekaiEnabled = _neosekaiService.enabled;
    final rawSegment = widget.tabState.segment;
    if (!neosekaiEnabled && rawSegment == MediaLibrarySegment.neosekai) {
      return MediaLibrarySegment.jellyfin;
    }
    return rawSegment;
  }

  @override
  void didUpdateWidget(covariant MediaLibraryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mangaLibraryController == null &&
        widget.mangaLibraryController != null) {
      _ownedMangaController?.dispose();
      _ownedMangaController = null;
    }
    if (oldWidget.mangaServerService == null &&
        widget.mangaServerService != null) {
      _ownedMangaServerService?.dispose();
      _ownedMangaServerService = null;
    }
    if (oldWidget.neosekaiService == null && widget.neosekaiService != null) {
      _ownedNeoSekaiService?.dispose();
      _ownedNeoSekaiService = null;
    }
    if (oldWidget.tabState != widget.tabState ||
        oldWidget.jellyfinService != widget.jellyfinService ||
        oldWidget.localHistoryController != widget.localHistoryController ||
        oldWidget.mangaLibraryController != widget.mangaLibraryController ||
        oldWidget.mangaServerService != widget.mangaServerService ||
        oldWidget.neosekaiService != widget.neosekaiService) {
      _headerListenable = _buildHeaderListenable();
      _bodyListenable = _buildBodyListenable();
    }
  }

  @override
  void dispose() {
    _jellyfinLoading.dispose();
    _localBusy.dispose();
    _mangaBusy.dispose();
    _mangaServerLoading.dispose();
    _neosekaiLoading.dispose();
    _ownedMangaController?.dispose();
    _ownedMangaServerService?.dispose();
    _ownedNeoSekaiService?.dispose();
    super.dispose();
  }

  Listenable _buildHeaderListenable() => Listenable.merge([
        widget.tabState,
        widget.jellyfinService,
        widget.localHistoryController,
        _mangaController,
        _mangaServerService,
        _neosekaiService,
        _jellyfinLoading,
        _localBusy,
        _mangaBusy,
        _mangaServerLoading,
        _neosekaiLoading,
      ]);

  /// 主体仅关心分段切换与 NeoSekai 开关，避免服务状态变更（如 Jellyfin 探测/漫画扫描进度）
  /// 级联重建整个媒体库主体与分段按钮。
  Listenable _buildBodyListenable() => Listenable.merge([
        widget.tabState,
        _neosekaiService,
      ]);

  void _onJellyfinLoadingChanged(bool loading) {
    if (!mounted || _jellyfinLoading.value == loading) return;
    _jellyfinLoading.value = loading;
  }

  void _onLocalBusyChanged(bool busy) {
    if (!mounted || _localBusy.value == busy) return;
    _localBusy.value = busy;
  }

  void _onMangaBusyChanged(bool busy) {
    if (!mounted || _mangaBusy.value == busy) return;
    _mangaBusy.value = busy;
  }

  void _onMangaServerLoadingChanged(bool loading) {
    if (!mounted || _mangaServerLoading.value == loading) return;
    _mangaServerLoading.value = loading;
  }

  void _onNeoSekaiLoadingChanged(bool loading) {
    if (!mounted || _neosekaiLoading.value == loading) return;
    _neosekaiLoading.value = loading;
  }

  List<Widget> _buildJellyfinAppBarActions() {
    final config = widget.jellyfinService.loadConfig();
    final hosts = normalizeJellyfinServerUrls(
      config.allCandidateServerUrls,
    ).map((url) => Uri.parse(url).host).toList();
    final needsTailscale = hosts.any(isTailscaleHost);
    final lanOnly =
        !needsTailscale &&
        hosts.isNotEmpty &&
        hosts.every(isPrivateOrLoopbackHost);

    return [
      if (config.isConfigured)
        IconButton(
          tooltip: '刷新媒体库',
          icon: const Icon(Icons.refresh_rounded),
          onPressed: _jellyfinLoading.value
              ? null
              : () => _jellyfinKey.currentState?.refresh(force: true),
        ),
      IconButton(
        tooltip: needsTailscale
            ? '打开 Tailscale（当前服务器需要 Tailscale）'
            : '打开 Tailscale',
        icon: const Icon(Icons.shield_outlined),
        onPressed: () => _openTailscale(lanOnly: lanOnly),
      ),
      IconButton(
        tooltip: 'Jellyfin 设置',
        icon: const Icon(Icons.settings_outlined),
        onPressed: () => _jellyfinKey.currentState?.openSettings(),
      ),
    ];
  }

  Future<void> _openTailscale({required bool lanOnly}) async {
    if (_openingTailscale) return;
    _openingTailscale = true;
    try {
      final opened =
          (!kIsWeb &&
              defaultTargetPlatform == TargetPlatform.android &&
              await _openTailscaleAndroid()) ||
          await _launchExternal(_tailscaleMachinesUrl);
      if (!mounted || (opened && !lanOnly)) return;

      final messages = <Widget>[
        if (!opened) const Text('未检测到 Tailscale，请先安装或在系统里打开'),
        if (lanOnly) const Text('当前使用的是局域网地址，可能不需要 Tailscale'),
      ];
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: messages,
          ),
        ),
      );
    } finally {
      _openingTailscale = false;
    }
  }

  Future<bool> _openTailscaleAndroid() async {
    if (await _launchExternal(_tailscaleIntent)) return true;

    // Android 插件用 ACTION_VIEW 转发 URI，不解析 #Intent 内的包名。
    try {
      return await _androidIntentChannel.invokeMethod<bool>('openTailscale') ??
          false;
    } on Exception {
      return false;
    }
  }

  Future<bool> _launchExternal(Uri uri) async {
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } on Exception {
      return false;
    }
  }

  List<Widget> _buildAppBarActions(
    MediaLibrarySegment segment, {
    required bool neosekaiEnabled,
  }) {
    // 仅查询当前激活分段对应的服务状态，避免非当前分段重复触发 loadConfig/loadProfiles。
    return switch (segment) {
      MediaLibrarySegment.jellyfin => _buildJellyfinAppBarActions(),
      MediaLibrarySegment.local => <Widget>[
          if (widget.localHistoryController.items.isNotEmpty)
            IconButton(
              tooltip: '清空记录',
              icon: const Icon(Icons.delete_sweep_outlined),
              onPressed: _localBusy.value
                  ? null
                  : () => _localKey.currentState?.confirmClearAll(),
            ),
        ],
      MediaLibrarySegment.manga => <Widget>[
          if (_mangaController.totalSourceCount > 0)
            IconButton(
              tooltip: '重新扫描漫画',
              icon: const Icon(Icons.refresh_rounded),
              onPressed: _mangaBusy.value || _mangaController.isScanning
                  ? null
                  : () => _mangaKey.currentState?.refresh(),
            ),
          IconButton(
            tooltip: '管理漫画来源',
            icon: const Icon(Icons.folder_copy_outlined),
            onPressed: _mangaBusy.value
                ? null
                : () => _mangaKey.currentState?.openSourceManager(),
          ),
        ],
      MediaLibrarySegment.mangaServer => <Widget>[
          if (_mangaServerService.hasServers)
            IconButton(
              tooltip: '刷新远程书库',
              icon: const Icon(Icons.refresh_rounded),
              onPressed: _mangaServerLoading.value
                  ? null
                  : () => _mangaServerKey.currentState?.refresh(force: true),
            ),
          IconButton(
            tooltip: '漫画服务器设置',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => _mangaServerKey.currentState?.openSettings(),
          ),
        ],
      MediaLibrarySegment.neosekai => <Widget>[
          if (neosekaiEnabled)
            IconButton(
              tooltip: '刷新 NeoSekai',
              icon: const Icon(Icons.refresh_rounded),
              onPressed: _neosekaiLoading.value
                  ? null
                  : () => _neosekaiKey.currentState?.refresh(force: true),
            ),
          IconButton(
            tooltip: 'NeoSekai 源设置',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => _neosekaiKey.currentState?.openSettings(),
          ),
        ],
    };
  }

  @override
  Widget build(BuildContext context) {
    final isCovered = RouteVisibility.isCoveredOf(context);

    return ListenableBuilder(
      listenable: _bodyListenable,
      builder: (context, _) {
        final neosekaiEnabled = _neosekaiService.enabled;
        final segment = _resolveActiveSegment();
        // 兜底登记当前分段（覆盖首次构建、程序化 selectSegment 及 NeoSekai 关闭回退）。
        _visitedSegments.add(segment);
        final isJellyfin = segment == MediaLibrarySegment.jellyfin;
        final isMangaServer = segment == MediaLibrarySegment.mangaServer;
        final isNeoSekai = segment == MediaLibrarySegment.neosekai;
        final title = Text(
          '媒体库',
          style: Theme.of(context)
              .textTheme
              .headlineSmall
              ?.copyWith(fontWeight: FontWeight.w700),
        );
        final actions = <Widget>[
          ListenableBuilder(
            listenable: _headerListenable,
            builder: (context, _) => Row(
              mainAxisSize: MainAxisSize.min,
              children: _buildAppBarActions(
                _resolveActiveSegment(),
                neosekaiEnabled: _neosekaiService.enabled,
              ),
            ),
          ),
        ];

        return FeatureFlagBuilder(
          featureKey: SettingsKeys.featureCapsuleAppBar,
          builder: (context, capsuleStyle, _) {
            final isLandscape = capsuleStyle &&
                MediaQuery.orientationOf(context) == Orientation.landscape;
            return Scaffold(
              extendBodyBehindAppBar: capsuleStyle,
              appBar: capsuleStyle
                  ? CapsuleAppBar(
                      context,
                      title: title,
                      actions: actions,
                    )
                  : SysAppBar(
                      needTopOffset: false,
                      toolbarHeight: kToolbarHeight,
                      title: title,
                      actions: actions,
                    ),
              body: SafeArea(
                minimum: isLandscape && MediaQuery.paddingOf(context).right == 0
                    ? const EdgeInsets.only(right: 16)
                    : EdgeInsets.zero,
                left: !isLandscape,
                top: capsuleStyle,
                bottom: false,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final isCompact = constraints.maxWidth < 600;
                        final showIcons = constraints.maxWidth >=
                            (neosekaiEnabled ? 600 : 460);
                        final horizontalInset = isCompact ? 12.0 : 16.0;
                        final textScaler = MediaQuery.textScalerOf(context);
                        final definitions =
                            <({
                              MediaLibrarySegment value,
                              String label,
                              IconData icon,
                            })>[
                          (
                            value: MediaLibrarySegment.jellyfin,
                            label: 'Jellyfin',
                            icon: Icons.live_tv_outlined,
                          ),
                          (
                            value: MediaLibrarySegment.local,
                            label: '本地文件',
                            icon: Icons.folder_outlined,
                          ),
                          (
                            value: MediaLibrarySegment.manga,
                            label: '本地漫画',
                            icon: Icons.menu_book_outlined,
                          ),
                          (
                            value: MediaLibrarySegment.mangaServer,
                            label: '远程漫画',
                            icon: Icons.library_books_outlined,
                          ),
                          if (neosekaiEnabled)
                            (
                              value: MediaLibrarySegment.neosekai,
                              label: 'NeoSekai',
                              icon: Icons.public_outlined,
                            ),
                        ];
                        final segments = <ButtonSegment<MediaLibrarySegment>>[
                          for (final definition in definitions)
                            ButtonSegment<MediaLibrarySegment>(
                              value: definition.value,
                              icon: showIcons
                                  ? Icon(definition.icon, size: 18)
                                  : null,
                              label: Text(definition.label),
                            ),
                        ];

                        // Decide the scroll branch from the measured intrinsic
                        // label widths (text scaler included) against the width
                        // actually available, instead of the NeoSekai flag: at
                        // 2.0x text every label needs more room than its equal
                        // share, which is what turned 「本地文件」into 「本…」.
                        const segmentGap = 2.0;
                        const segmentMinWidth = 48.0;
                        const segmentIconSize = 18.0;
                        const segmentIconGap = 8.0;
                        // Expanded segments only need an 8dp inset per side.
                        const segmentPadding = 8.0;
                        final labelStyle =
                            Theme.of(context).textTheme.labelLarge;
                        final textDirection = Directionality.of(context);
                        final locale = Localizations.maybeLocaleOf(context);
                        final cacheKey = _SegmentWidthCacheKey(
                          textScaler: textScaler,
                          labelStyle: labelStyle,
                          textDirection: textDirection,
                          locale: locale,
                          neosekaiEnabled: neosekaiEnabled,
                          showIcons: showIcons,
                        );
                        final gapWidth =
                            (definitions.length - 1) * segmentGap;
                        if (_segmentWidthCacheKey != cacheKey) {
                          var measuredRequired = 0.0;
                          var measuredWidest = 0.0;
                          for (final definition in definitions) {
                            final painter = TextPainter(
                              text: TextSpan(
                                text: definition.label,
                                style: labelStyle,
                              ),
                              textDirection: textDirection,
                              textScaler: textScaler,
                              locale: locale,
                              maxLines: 1,
                            )..layout();
                            final labelWidth = painter.width.ceilToDouble();
                            painter.dispose();
                            final segmentWidth = math.max(
                              segmentMinWidth,
                              labelWidth +
                                  (showIcons
                                      ? segmentIconSize + segmentIconGap
                                      : 0) +
                                  segmentPadding * 2,
                            );
                            measuredRequired += segmentWidth;
                            measuredWidest =
                                math.max(measuredWidest, segmentWidth);
                          }
                          measuredRequired += gapWidth;
                          _segmentWidthCacheKey = cacheKey;
                          _cachedRequiredWidth = measuredRequired;
                          _cachedWidestSegment = measuredWidest;
                        }
                        final requiredWidth = _cachedRequiredWidth;
                        final widestSegment = _cachedWidestSegment;
                        final availableWidth = math.max(
                          0.0,
                          constraints.maxWidth - horizontalInset * 2,
                        );
                        // Equal-width segments: the group has to scroll as soon
                        // as the widest label no longer fits its share.
                        final slotWidth = math.max(
                          segmentMinWidth,
                          (availableWidth - gapWidth) / definitions.length,
                        );
                        final useHorizontalScroll = widestSegment > slotWidth;

                        if (useHorizontalScroll) {
                          return Padding(
                            padding: const EdgeInsets.only(top: 6, bottom: 8),
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              padding: EdgeInsets.symmetric(
                                horizontal: horizontalInset,
                              ),
                              child: ConnectedButtonGroup<MediaLibrarySegment>(
                                expanded: false,
                                segments: segments,
                                selected: segment,
                                onSelected: (value) {
                                  _visitedSegments.add(value);
                                  widget.tabState.selectSegment(value);
                                },
                              ),
                            ),
                          );
                        }

                        return Padding(
                          padding: EdgeInsets.fromLTRB(
                            horizontalInset,
                            6,
                            horizontalInset,
                            8,
                          ),
                          child: Align(
                            alignment: isCompact
                                ? Alignment.center
                                : Alignment.centerLeft,
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: isCompact
                                    ? double.infinity
                                    : math.max(
                                        neosekaiEnabled ? 680 : 560,
                                        requiredWidth,
                                      ),
                              ),
                              child: ConnectedButtonGroup<MediaLibrarySegment>(
                                segments: segments,
                                selected: segment,
                                onSelected: (value) {
                                  _visitedSegments.add(value);
                                  widget.tabState.selectSegment(value);
                                },
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                    Expanded(
                      child: IndexedStack(
                        index: switch (segment) {
                          MediaLibrarySegment.jellyfin => 0,
                          MediaLibrarySegment.local => 1,
                          MediaLibrarySegment.manga => 2,
                          MediaLibrarySegment.mangaServer => 3,
                          MediaLibrarySegment.neosekai => 4,
                        },
                        children: [
                          if (_visitedSegments.contains(
                            MediaLibrarySegment.jellyfin,
                          ))
                            LibraryJellyfinView(
                              key: _jellyfinKey,
                              jellyfinService: widget.jellyfinService,
                              playbackReporter: widget.playbackReporter,
                              tabState: widget.tabState,
                              isActive: !isCovered && isJellyfin,
                              onLoadingChanged: _onJellyfinLoadingChanged,
                            )
                          else
                            const SizedBox.shrink(),
                          if (_visitedSegments.contains(
                            MediaLibrarySegment.local,
                          ))
                            LibraryLocalView(
                              key: _localKey,
                              historyController: widget.localHistoryController,
                              pickerService: widget.localPickerService,
                              onBusyChanged: _onLocalBusyChanged,
                            )
                          else
                            const SizedBox.shrink(),
                          if (_visitedSegments.contains(
                            MediaLibrarySegment.manga,
                          ))
                            LibraryMangaView(
                              key: _mangaKey,
                              controller: _mangaController,
                              onBusyChanged: _onMangaBusyChanged,
                            )
                          else
                            const SizedBox.shrink(),
                          if (_visitedSegments.contains(
                            MediaLibrarySegment.mangaServer,
                          ))
                            LibraryMangaServerView(
                              key: _mangaServerKey,
                              mangaServerService: _mangaServerService,
                              isActive: !isCovered && isMangaServer,
                              onLoadingChanged: _onMangaServerLoadingChanged,
                            )
                          else
                            const SizedBox.shrink(),
                          if (_visitedSegments.contains(
                            MediaLibrarySegment.neosekai,
                          ))
                            LibraryNeoSekaiView(
                              key: _neosekaiKey,
                              service: _neosekaiService,
                              isActive: !isCovered && isNeoSekai,
                              onLoadingChanged: _onNeoSekaiLoadingChanged,
                            )
                          else
                            const SizedBox.shrink(),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _SegmentWidthCacheKey {
  const _SegmentWidthCacheKey({
    required this.textScaler,
    required this.labelStyle,
    required this.textDirection,
    required this.locale,
    required this.neosekaiEnabled,
    required this.showIcons,
  });

  final TextScaler textScaler;
  final TextStyle? labelStyle;
  final TextDirection textDirection;
  final Locale? locale;
  final bool neosekaiEnabled;
  final bool showIcons;

  @override
  bool operator ==(Object other) =>
      other is _SegmentWidthCacheKey &&
      other.textScaler == textScaler &&
      other.labelStyle == labelStyle &&
      other.textDirection == textDirection &&
      other.locale == locale &&
      other.neosekaiEnabled == neosekaiEnabled &&
      other.showIcons == showIcons;

  @override
  int get hashCode => Object.hash(
        textScaler,
        labelStyle,
        textDirection,
        locale,
        neosekaiEnabled,
        showIcons,
      );
}
