import 'dart:math' as math;

import 'package:flutter/material.dart';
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
  // 懒加载：只有访问过的分段才真正构建（媒体库首开曾一次性 init 5 个重页面）
  final Set<MediaLibrarySegment> _visitedSegments = <MediaLibrarySegment>{};
  bool _jellyfinLoading = false;
  bool _localBusy = false;
  bool _mangaBusy = false;
  bool _mangaServerLoading = false;
  bool _neosekaiLoading = false;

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
      ]);

  /// 主体仅关心分段切换与 NeoSekai 开关，避免服务状态变更（如 Jellyfin 探测/漫画扫描进度）
  /// 级联重建整个媒体库主体与分段按钮。
  Listenable _buildBodyListenable() => Listenable.merge([
        widget.tabState,
        _neosekaiService,
      ]);

  void _onJellyfinLoadingChanged(bool loading) {
    if (!mounted || _jellyfinLoading == loading) return;
    setState(() => _jellyfinLoading = loading);
  }

  void _onLocalBusyChanged(bool busy) {
    if (!mounted || _localBusy == busy) return;
    setState(() => _localBusy = busy);
  }

  void _onMangaBusyChanged(bool busy) {
    if (!mounted || _mangaBusy == busy) return;
    setState(() => _mangaBusy = busy);
  }

  void _onMangaServerLoadingChanged(bool loading) {
    if (!mounted || _mangaServerLoading == loading) return;
    setState(() => _mangaServerLoading = loading);
  }

  void _onNeoSekaiLoadingChanged(bool loading) {
    if (!mounted || _neosekaiLoading == loading) return;
    setState(() => _neosekaiLoading = loading);
  }

  List<Widget> _buildAppBarActions(
    MediaLibrarySegment segment, {
    required bool neosekaiEnabled,
  }) {
    final isJellyfin = segment == MediaLibrarySegment.jellyfin;
    final isLocal = segment == MediaLibrarySegment.local;
    final isManga = segment == MediaLibrarySegment.manga;
    final isMangaServer = segment == MediaLibrarySegment.mangaServer;
    final isNeoSekai = segment == MediaLibrarySegment.neosekai;
    final isJellyfinConfigured = widget.jellyfinService.isConfigured;
    final hasLocalItems = widget.localHistoryController.items.isNotEmpty;
    final hasMangaSources = _mangaController.totalSourceCount > 0;
    final hasMangaServers = _mangaServerService.hasServers;

    return <Widget>[
      if (isJellyfin) ...[
        if (isJellyfinConfigured)
          IconButton(
            tooltip: '刷新媒体库',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _jellyfinLoading
                ? null
                : () => _jellyfinKey.currentState?.refresh(force: true),
          ),
        IconButton(
          tooltip: 'Jellyfin 设置',
          icon: const Icon(Icons.settings_outlined),
          onPressed: () => _jellyfinKey.currentState?.openSettings(),
        ),
      ] else if (isLocal && hasLocalItems)
        IconButton(
          tooltip: '清空记录',
          icon: const Icon(Icons.delete_sweep_outlined),
          onPressed: _localBusy
              ? null
              : () => _localKey.currentState?.confirmClearAll(),
        )
      else if (isManga) ...[
        if (hasMangaSources)
          IconButton(
            tooltip: '重新扫描漫画',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _mangaBusy || _mangaController.isScanning
                ? null
                : () => _mangaKey.currentState?.refresh(),
          ),
        IconButton(
          tooltip: '管理漫画来源',
          icon: const Icon(Icons.folder_copy_outlined),
          onPressed: _mangaBusy
              ? null
              : () => _mangaKey.currentState?.openSourceManager(),
        ),
      ] else if (isMangaServer) ...[
        if (hasMangaServers)
          IconButton(
            tooltip: '刷新远程书库',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _mangaServerLoading
                ? null
                : () => _mangaServerKey.currentState?.refresh(force: true),
          ),
        IconButton(
          tooltip: '漫画服务器设置',
          icon: const Icon(Icons.settings_outlined),
          onPressed: () => _mangaServerKey.currentState?.openSettings(),
        ),
      ] else if (isNeoSekai) ...[
        if (neosekaiEnabled)
          IconButton(
            tooltip: '刷新 NeoSekai',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _neosekaiLoading
                ? null
                : () => _neosekaiKey.currentState?.refresh(force: true),
          ),
        IconButton(
          tooltip: 'NeoSekai 源设置',
          icon: const Icon(Icons.settings_outlined),
          onPressed: () => _neosekaiKey.currentState?.openSettings(),
        ),
      ],
    ];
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
                        var requiredWidth = 0.0;
                        var widestSegment = 0.0;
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
                          requiredWidth += segmentWidth;
                          widestSegment = math.max(widestSegment, segmentWidth);
                        }
                        final gapWidth =
                            (definitions.length - 1) * segmentGap;
                        requiredWidth += gapWidth;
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
