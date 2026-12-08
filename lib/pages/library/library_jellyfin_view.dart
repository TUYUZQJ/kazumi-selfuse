import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/widget/empty_state_widget.dart';
import 'package:kazumi/bean/widget/network_failure_state.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/pages/jellyfin/jellyfin_continue_watching_section.dart';
import 'package:kazumi/pages/jellyfin/jellyfin_poster_image.dart';
import 'package:kazumi/pages/library/library_tab_state.dart';
import 'package:kazumi/pages/video/video_playback_args.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/services/jellyfin/jellyfin_exception.dart';
import 'package:kazumi/services/jellyfin/jellyfin_network_utils.dart';
import 'package:kazumi/services/jellyfin/jellyfin_playback_reporter.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:skeletonizer/skeletonizer.dart';

class LibraryJellyfinView extends StatefulWidget {
  const LibraryJellyfinView({
    super.key,
    required this.jellyfinService,
    required this.playbackReporter,
    required this.tabState,
    required this.isActive,
    this.onLoadingChanged,
  });

  final JellyfinService jellyfinService;
  final JellyfinPlaybackReporter playbackReporter;
  final MediaLibraryTabState tabState;
  final bool isActive;
  final ValueChanged<bool>? onLoadingChanged;

  @override
  State<LibraryJellyfinView> createState() => LibraryJellyfinViewState();
}

class LibraryJellyfinViewState extends State<LibraryJellyfinView> {
  bool _loading = false;
  bool _reconnecting = false;
  NetworkFailure? _failure;
  List<JellyfinLibraryGroup> _groups = const <JellyfinLibraryGroup>[];
  List<JellyfinMediaItem> _resumeItems = const <JellyfinMediaItem>[];
  String? _selectedViewId;

  int _fetchGeneration = 0;
  bool _pendingSilentRefresh = false;
  bool _lastNotifiedLoading = false;
  late _ConfigSignature _lastConfigSignature;
  String _lastEffectiveServerUrl = '';
  String _lastAccessToken = '';

  bool get isLoading => _loading || _reconnecting;

  @override
  void initState() {
    super.initState();
    final config = widget.jellyfinService.loadConfig();
    _lastConfigSignature = _ConfigSignature.from(config);
    _lastEffectiveServerUrl = config.effectiveServerUrl;
    _lastAccessToken = config.accessToken;
    widget.jellyfinService.addListener(_onServiceChanged);
    widget.playbackReporter.progressRevision.addListener(
      _onProgressRevisionChanged,
    );

    if (config.isConfigured) {
      final hadMemoryCache = widget.tabState.cachedGroups.isNotEmpty;
      // 冷启动内存为空时同步从 Hive 恢复紧凑分组缓存，首帧即可直接出海报墙。
      if (!hadMemoryCache) {
        widget.tabState.hydrateJellyfinCacheIfNeeded(config);
      }
      final cachedGroups = widget.tabState.cachedGroups;
      if (cachedGroups.isNotEmpty) {
        _groups = List<JellyfinLibraryGroup>.unmodifiable(cachedGroups);
        _resumeItems = List<JellyfinMediaItem>.unmodifiable(
          widget.tabState.cachedResumeItems,
        );
        final cachedViewId = widget.tabState.selectedViewId;
        _selectedViewId =
            cachedViewId != null &&
                _groups.any((group) => group.view.id == cachedViewId)
            ? cachedViewId
            : null;
        final needsColdStartSync =
            !hadMemoryCache || widget.tabState.isJellyfinCacheFromDisk;
        final isWarmCacheFresh =
            !needsColdStartSync &&
            widget.tabState.isJellyfinCacheFresh(
              progressRevision: widget.playbackReporter.progressRevision.value,
            );
        if (needsColdStartSync) {
          // 缓存已先渲染，后台静默探测最优地址并拉取最新列表（探活与首屏渲染解耦）。
          unawaited(
            _fetchLibraries(
              silent: true,
              fromInitState: true,
              probeServerOverride: true,
            ),
          );
        } else if (!isWarmCacheFresh) {
          // 底部标签切换回来且内存缓存超过保鲜窗口时，静默刷新但不重复探测。
          unawaited(
            _fetchLibraries(
              silent: true,
              fromInitState: true,
              probeServerOverride: false,
            ),
          );
        }
      } else {
        unawaited(_fetchLibraries(fromInitState: true));
      }
    } else {
      widget.tabState.clearJellyfinCache(clearPersisted: true);
    }
  }

  @override
  void didUpdateWidget(covariant LibraryJellyfinView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.jellyfinService != widget.jellyfinService) {
      oldWidget.jellyfinService.removeListener(_onServiceChanged);
      widget.jellyfinService.addListener(_onServiceChanged);
      final updatedConfig = widget.jellyfinService.loadConfig();
      _lastConfigSignature = _ConfigSignature.from(updatedConfig);
      _lastEffectiveServerUrl = updatedConfig.effectiveServerUrl;
      _lastAccessToken = updatedConfig.accessToken;
    }
    if (oldWidget.playbackReporter != widget.playbackReporter) {
      oldWidget.playbackReporter.progressRevision.removeListener(
        _onProgressRevisionChanged,
      );
      widget.playbackReporter.progressRevision.addListener(
        _onProgressRevisionChanged,
      );
    }
    if (oldWidget.tabState != widget.tabState) {
      if (widget.jellyfinService.isConfigured) {
        if (_groups.isNotEmpty) {
          widget.tabState.updateJellyfinCache(
            groups: _groups,
            resumeItems: _resumeItems,
            selectedViewId: _selectedViewId,
          );
        } else if (widget.tabState.cachedGroups.isNotEmpty) {
          final cached = widget.tabState.cachedGroups;
          final cachedViewId = widget.tabState.selectedViewId;
          _groups = List<JellyfinLibraryGroup>.unmodifiable(cached);
          _resumeItems = List<JellyfinMediaItem>.unmodifiable(
            widget.tabState.cachedResumeItems,
          );
          _selectedViewId =
              cachedViewId != null &&
                  _groups.any((group) => group.view.id == cachedViewId)
              ? cachedViewId
              : null;
        }
      } else {
        widget.tabState.clearJellyfinCache(clearPersisted: true);
      }
    }
  }

  @override
  void dispose() {
    widget.jellyfinService.removeListener(_onServiceChanged);
    widget.playbackReporter.progressRevision.removeListener(
      _onProgressRevisionChanged,
    );
    super.dispose();
  }

  Future<void> refresh({bool force = false}) {
    return _fetchLibraries(force: force);
  }

  Future<void> reconnect() async {
    if (!widget.jellyfinService.isConfigured) {
      if (!mounted) return;
      _fetchGeneration++;
      _pendingSilentRefresh = false;
      _clearAllState();
      return;
    }

    if (_reconnecting) {
      return;
    }

    final generation = ++_fetchGeneration;
    _pendingSilentRefresh = false;

    setState(() {
      _reconnecting = true;
      _loading = true;
      if (_groups.isEmpty) {
        _failure = null;
      }
    });
    _notifyLoadingChanged();

    try {
      await widget.jellyfinService.probeAndSelectServer(
        preferCached: false,
        waitForAll: false,
      );
      if (!mounted || generation != _fetchGeneration) return;

      final groups = await widget.jellyfinService.fetchLibraryGroups(
        probeServer: false,
      );
      final resumeItems = await _fetchResumeItemsBestEffort();
      if (!mounted || generation != _fetchGeneration) return;

      _applyLoadedGroups(groups, resumeItems: resumeItems);
    } catch (e) {
      if (!mounted || generation != _fetchGeneration) return;
      if (e is JellyfinException && e.kind == JellyfinErrorKind.unconfigured) {
        _clearAllState();
        return;
      }
      final failure = await NetworkErrorMapper.resolve(
        error: e is JellyfinException ? (e.cause ?? e) : e,
        statusCode: e is JellyfinException ? e.statusCode : null,
        message: e is JellyfinException
            ? e.message
            : '重新探测并连接 Jellyfin 服务器失败，请检查网络连接或服务器状态',
        kind: e is JellyfinException
            ? networkFailureKindOfJellyfin(e.kind)
            : null,
      );
      if (!mounted || generation != _fetchGeneration) return;
      setState(() {
        _reconnecting = false;
        _loading = false;
        _failure = failure;
      });
      _notifyLoadingChanged();
    } finally {
      if (mounted && generation == _fetchGeneration && _pendingSilentRefresh) {
        _pendingSilentRefresh = false;
        if (widget.jellyfinService.isConfigured) {
          unawaited(_fetchLibraries(silent: true));
        }
      }
    }
  }

  Future<void> openSettings() async {
    await context.pushNamed('/settings/jellyfin');
    if (!mounted) return;
    if (widget.jellyfinService.isConfigured) {
      await _fetchLibraries(silent: _groups.isNotEmpty);
    } else {
      _fetchGeneration++;
      _pendingSilentRefresh = false;
      _clearAllState();
    }
  }

  void _notifyLoadingChanged({bool defer = false}) {
    final current = isLoading;
    if (current == _lastNotifiedLoading) return;
    if (defer) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final latest = isLoading;
        if (latest == _lastNotifiedLoading) return;
        _lastNotifiedLoading = latest;
        widget.onLoadingChanged?.call(latest);
      });
      return;
    }
    _lastNotifiedLoading = current;
    widget.onLoadingChanged?.call(current);
  }

  void _clearAllState() {
    widget.tabState.clearJellyfinCache(clearPersisted: true);
    setState(() {
      _loading = false;
      _reconnecting = false;
      _failure = null;
      _groups = const <JellyfinLibraryGroup>[];
      _resumeItems = const <JellyfinMediaItem>[];
      _selectedViewId = null;
    });
    _notifyLoadingChanged();
  }

  Future<List<JellyfinMediaItem>?> _fetchResumeItemsBestEffort() async {
    try {
      return await widget.jellyfinService.fetchResumeItems(
        limit: 20,
        probeServer: false,
      );
    } catch (_) {
      return null;
    }
  }

  void _applyLoadedGroups(
    List<JellyfinLibraryGroup> groups, {
    List<JellyfinMediaItem>? resumeItems,
  }) {
    final validSelection =
        _selectedViewId != null &&
        groups.any((group) => group.view.id == _selectedViewId);
    final nextSelectedViewId = validSelection ? _selectedViewId : null;
    final nextGroups = List<JellyfinLibraryGroup>.unmodifiable(groups);
    final nextResumeItems = resumeItems != null
        ? List<JellyfinMediaItem>.unmodifiable(resumeItems)
        : _resumeItems;

    setState(() {
      _groups = nextGroups;
      _resumeItems = nextResumeItems;
      _failure = null;
      _loading = false;
      _reconnecting = false;
      _selectedViewId = nextSelectedViewId;
    });
    widget.tabState.updateJellyfinCache(
      groups: nextGroups,
      resumeItems: nextResumeItems,
      selectedViewId: nextSelectedViewId,
      persistForConfig: widget.jellyfinService.loadConfig(),
      progressRevision: widget.playbackReporter.progressRevision.value,
    );
    _notifyLoadingChanged();
  }

  void _selectViewId(String? viewId) {
    if (_selectedViewId == viewId) return;
    setState(() => _selectedViewId = viewId);
    widget.tabState.updateJellyfinCache(
      groups: _groups,
      selectedViewId: _selectedViewId,
    );
  }

  void _onServiceChanged() {
    if (!mounted) return;
    final config = widget.jellyfinService.loadConfig();
    final nextSignature = _ConfigSignature.from(config);
    final credentialsChanged = nextSignature != _lastConfigSignature;
    _lastConfigSignature = nextSignature;

    if (!config.isConfigured) {
      _fetchGeneration++;
      _pendingSilentRefresh = false;
      _clearAllState();
      return;
    }

    if (credentialsChanged) {
      _lastEffectiveServerUrl = config.effectiveServerUrl;
      _lastAccessToken = config.accessToken;
      widget.tabState.clearJellyfinCache(clearPersisted: true);
      setState(() {
        _groups = const <JellyfinLibraryGroup>[];
        _resumeItems = const <JellyfinMediaItem>[];
        _selectedViewId = null;
        _failure = null;
      });
      unawaited(_fetchLibraries(force: true));
    } else if (_lastEffectiveServerUrl != config.effectiveServerUrl ||
        _lastAccessToken != config.accessToken) {
      // 仅当实际生效地址或令牌变更时重建海报墙；纯探活延迟更新由状态栏独立监听。
      _lastEffectiveServerUrl = config.effectiveServerUrl;
      _lastAccessToken = config.accessToken;
      setState(() {});
    }
  }

  void _onProgressRevisionChanged() {
    if (!mounted || !widget.jellyfinService.isConfigured) {
      return;
    }
    unawaited(_fetchLibraries(silent: true));
  }

  Future<void> _fetchLibraries({
    bool silent = false,
    bool force = false,
    bool fromInitState = false,
    bool? probeServerOverride,
  }) async {
    if (!widget.jellyfinService.isConfigured) {
      if (fromInitState) {
        _loading = false;
        _reconnecting = false;
        _failure = null;
        _groups = const <JellyfinLibraryGroup>[];
        _resumeItems = const <JellyfinMediaItem>[];
        _selectedViewId = null;
        widget.tabState.clearJellyfinCache(clearPersisted: true);
        return;
      }
      if (!mounted) return;
      _fetchGeneration++;
      _pendingSilentRefresh = false;
      _clearAllState();
      return;
    }

    if (isLoading && !force) {
      if (silent) {
        _pendingSilentRefresh = true;
      }
      return;
    }

    final generation = ++_fetchGeneration;
    _pendingSilentRefresh = false;

    if (fromInitState) {
      _loading = true;
      _reconnecting = false;
      if (!silent && _groups.isEmpty) {
        _failure = null;
      }
      _notifyLoadingChanged(defer: true);
    } else if (!silent) {
      setState(() {
        _loading = true;
        _reconnecting = false;
        if (_groups.isEmpty) {
          _failure = null;
        }
      });
      _notifyLoadingChanged();
    } else {
      _loading = true;
      _reconnecting = false;
      _notifyLoadingChanged();
    }

    try {
      final groups = await widget.jellyfinService.fetchLibraryGroups(
        probeServer: probeServerOverride ?? (!silent || force),
      );
      final resumeItems = await _fetchResumeItemsBestEffort();
      if (!mounted || generation != _fetchGeneration) return;
      _applyLoadedGroups(groups, resumeItems: resumeItems);
    } catch (e) {
      if (!mounted || generation != _fetchGeneration) return;
      if (e is JellyfinException && e.kind == JellyfinErrorKind.unconfigured) {
        _clearAllState();
        return;
      }
      final failure = await NetworkErrorMapper.resolve(
        error: e is JellyfinException ? (e.cause ?? e) : e,
        statusCode: e is JellyfinException ? e.statusCode : null,
        message: e is JellyfinException
            ? e.message
            : '加载媒体库失败，请检查网络连接或服务器状态',
        kind: e is JellyfinException
            ? networkFailureKindOfJellyfin(e.kind)
            : null,
      );
      if (!mounted || generation != _fetchGeneration) return;
      setState(() {
        _loading = false;
        _reconnecting = false;
        _failure = failure;
      });
      _notifyLoadingChanged();
    } finally {
      if (mounted && generation == _fetchGeneration && _pendingSilentRefresh) {
        _pendingSilentRefresh = false;
        if (widget.jellyfinService.isConfigured) {
          unawaited(_fetchLibraries(silent: true));
        }
      }
    }
  }

  Future<void> _openResumeItem(JellyfinMediaItem item) async {
    await openJellyfinResumeItem(
      context,
      jellyfinService: widget.jellyfinService,
      item: item,
    );
    if (!mounted || !widget.jellyfinService.isConfigured) return;
    unawaited(_fetchLibraries(silent: true));
  }

  Future<void> _openItem(JellyfinMediaItem item) async {
    if (item.isSeries) {
      await context.pushNamed('/jellyfin/series', arguments: item);
      if (!mounted || !widget.jellyfinService.isConfigured) return;
      unawaited(_fetchLibraries(silent: true));
      return;
    }

    if (item.isMovie) {
      final coverUrl = widget.jellyfinService.buildPrimaryImageUrl(
        item,
        maxHeight: 600,
      );
      final playable = JellyfinPlayableItem.fromMediaItem(
        item,
        coverUrl: coverUrl,
      );
      await context.pushNamed(
        '/video/',
        arguments: JellyfinVideoPlaybackArgs(
          seriesTitle: item.name,
          episodes: <JellyfinPlayableItem>[playable],
          initialEpisodeIndex: 0,
        ),
      );
      if (!mounted || !widget.jellyfinService.isConfigured) return;
      unawaited(_fetchLibraries(silent: true));
    }
  }

  double _probeStatusBarHeight(TextScaler textScaler) {
    // Strictly 40dp (<= 44dp) at 1.0 text scale while expanding gracefully under large text.
    return 24.0 + textScaler.scale(16.0);
  }

  @override
  Widget build(BuildContext context) {
    final config = widget.jellyfinService.loadConfig();

    if (!config.isConfigured) {
      return SafeArea(
        top: false,
        child: GeneralEmptyState(
          icon: Icons.live_tv_rounded,
          title: '尚未配置 Jellyfin 服务器',
          actions: [
            StateActionButton(
              text: '去设置里填服务器地址',
              icon: Icons.settings_outlined,
              onPressed: openSettings,
            ),
          ],
        ),
      );
    }

    if (_loading && _groups.isEmpty) {
      return _buildLoadingSkeleton(context, config);
    }

    if (_failure != null && _groups.isEmpty) {
      return _buildErrorState(context, config, _failure!);
    }

    if (_groups.isEmpty) {
      return _buildEmptyLibraryState(context, config);
    }

    return _buildPosterWall(context, config);
  }

  Widget _buildLoadingSkeleton(BuildContext context, JellyfinConfig config) {
    final colors = Theme.of(context).colorScheme;
    final textScaler = MediaQuery.textScalerOf(context);
    final bottomInset = 24.0 + MediaQuery.paddingOf(context).bottom;
    final statusBarHeight = _probeStatusBarHeight(textScaler);

    return LayoutBuilder(
      builder: (context, constraints) {
        final metrics = _PosterGridMetrics.fromConstraints(
          constraints,
          textScaler,
        );
        final skeletonCount = metrics.crossAxisCount * 4;

        return Skeletonizer.zone(
          key: ValueKey<bool>(widget.isActive),
          enabled: widget.isActive,
          effect: ShimmerEffect(
            baseColor: colors.surfaceContainerHigh,
            highlightColor: colors.surfaceContainerHighest,
          ),
          child: CustomScrollView(
            physics: const NeverScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  metrics.horizontalInset,
                  8,
                  metrics.horizontalInset,
                  8,
                ),
                sliver: SliverToBoxAdapter(
                  child: _reconnecting
                      ? _buildProbeStatusBar(context, config)
                      : _buildStatusBarSkeleton(context, statusBarHeight),
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  metrics.horizontalInset,
                  8,
                  metrics.horizontalInset,
                  10,
                ),
                sliver: SliverToBoxAdapter(
                  child: Row(
                    children: [
                      Bone(
                        width: 96,
                        height: 20,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      const SizedBox(width: 8),
                      Bone(
                        width: 44,
                        height: 18,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      const Spacer(),
                      Bone(
                        width: 44,
                        height: 20,
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ],
                  ),
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.symmetric(
                  horizontal: metrics.horizontalInset,
                ),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: metrics.crossAxisCount,
                    mainAxisSpacing: metrics.mainAxisSpacing,
                    crossAxisSpacing: metrics.crossAxisSpacing,
                    mainAxisExtent: metrics.mainAxisExtent,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, _) => _buildSkeletonCard(
                      context,
                      tileWidth: metrics.tileWidth,
                    ),
                    childCount: skeletonCount,
                  ),
                ),
              ),
              SliverToBoxAdapter(child: SizedBox(height: bottomInset)),
            ],
          ),
        );
      },
    );
  }

  Widget _buildStatusBarSkeleton(BuildContext context, double height) {
    final colors = Theme.of(context).colorScheme;

    return Container(
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          const Bone.circle(size: 15),
          const SizedBox(width: 8),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: Bone(
                width: 148,
                height: 12,
                borderRadius: BorderRadius.circular(6),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Bone(
            width: 42,
            height: 18,
            borderRadius: BorderRadius.circular(8),
          ),
          const SizedBox(width: 6),
          Bone(
            width: 54,
            height: 22,
            borderRadius: BorderRadius.circular(8),
          ),
        ],
      ),
    );
  }

  Widget _buildSkeletonCard(
    BuildContext context, {
    required double tileWidth,
  }) {
    final colors = Theme.of(context).colorScheme;
    final horizontalPad = tileWidth < 100 ? 6.0 : 8.0;
    final innerWidth = math.max(24.0, tileWidth - horizontalPad * 2);

    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AspectRatio(
            aspectRatio: 2 / 3,
            child: Bone(width: double.infinity, height: double.infinity),
          ),
          Expanded(
            child: Padding(
              padding: EdgeInsets.fromLTRB(horizontalPad, 6, horizontalPad, 7),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Bone(
                        width: double.infinity,
                        height: 12,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      const SizedBox(height: 5),
                      Bone(
                        width: innerWidth * 0.62,
                        height: 12,
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: Bone(
                          width: double.infinity,
                          height: 10,
                          borderRadius: BorderRadius.circular(5),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Bone(
                        width: math.min(34.0, innerWidth * 0.36),
                        height: 13,
                        borderRadius: BorderRadius.circular(5),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorState(
    BuildContext context,
    JellyfinConfig config,
    NetworkFailure failure,
  ) {
    return SafeArea(
      top: false,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final horizontalInset = constraints.maxWidth < 600 ? 12.0 : 16.0;
          return RefreshIndicator(
            onRefresh: () => refresh(force: true),
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalInset,
                    8,
                    horizontalInset,
                    0,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: _buildProbeStatusBar(context, config),
                  ),
                ),
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: NetworkFailureView(
                    failure: failure,
                    scope: NetworkFailureScope.jellyfin,
                    onRetry: () => refresh(force: true),
                    actions: [
                      StateActionButton.tonal(
                        text: '去设置里填服务器地址',
                        icon: Icons.settings_outlined,
                        onPressed: openSettings,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildEmptyLibraryState(BuildContext context, JellyfinConfig config) {
    return SafeArea(
      top: false,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final horizontalInset = constraints.maxWidth < 600 ? 12.0 : 16.0;
          return RefreshIndicator(
            onRefresh: () => refresh(force: true),
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalInset,
                    8,
                    horizontalInset,
                    0,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: _buildProbeStatusBar(context, config),
                  ),
                ),
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: NetworkEmptyState(
                    icon: Icons.video_library_outlined,
                    title: '暂无可用影视媒体库',
                    hint: '已成功连上服务器，但服务器上还没有可展示的影视库。',
                    actions: [
                      StateActionButton(
                        text: '重新刷新',
                        icon: Icons.refresh_rounded,
                        onPressed: () => refresh(force: true),
                      ),
                      StateActionButton.tonal(
                        text: '去设置里填服务器地址',
                        icon: Icons.settings_outlined,
                        onPressed: openSettings,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildPosterWall(BuildContext context, JellyfinConfig config) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final authHeaders = widget.jellyfinService.buildAuthHeaders(
      token: config.accessToken,
    );
    final visibleGroups = _selectedViewId == null
        ? _groups
        : _groups
              .where((group) => group.view.id == _selectedViewId)
              .toList(growable: false);
    final bottomInset = 24.0 + MediaQuery.paddingOf(context).bottom;
    final textScaler = MediaQuery.textScalerOf(context);
    final showFilterBar = _groups.length > 1;
    final filterBarHeight = math.max(48.0, 16.0 + textScaler.scale(32.0));
    final normalizedBaseUrl = config.hasSession
        ? normalizeJellyfinBaseUrl(config.effectiveServerUrl)
        : null;

    return LayoutBuilder(
      builder: (context, constraints) {
        final metrics = _PosterGridMetrics.fromConstraints(
          constraints,
          textScaler,
        );

        return RefreshIndicator(
          onRefresh: () => refresh(force: true),
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  metrics.horizontalInset,
                  8,
                  metrics.horizontalInset,
                  8,
                ),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ListenableBuilder(
                        listenable: widget.jellyfinService,
                        builder: (context, _) => _buildProbeStatusBar(
                          context,
                          widget.jellyfinService.loadConfig(),
                        ),
                      ),
                      if (_failure != null) ...[
                        const SizedBox(height: 8),
                        NetworkFailureBanner(
                          failure: _failure!,
                          scope: NetworkFailureScope.jellyfin,
                          onRetry: () => refresh(force: true),
                          enabled: !_loading,
                          maxLines: 6,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (showFilterBar)
                SliverPersistentHeader(
                  pinned: true,
                  delegate: _PinnedChipBarDelegate(
                    height: filterBarHeight,
                    backgroundColor: theme.scaffoldBackgroundColor,
                    dividerColor: colors.outlineVariant.withValues(alpha: 0.5),
                    child: _buildLibraryFilterBar(
                      context,
                      metrics.horizontalInset,
                    ),
                  ),
                ),
              if (_resumeItems.isNotEmpty && _selectedViewId == null)
                SliverPadding(
                  padding: const EdgeInsets.only(bottom: 10),
                  sliver: SliverToBoxAdapter(
                    child: JellyfinContinueWatchingSection(
                      items: _resumeItems,
                      jellyfinService: widget.jellyfinService,
                      authHeaders: authHeaders,
                      horizontalInset: metrics.horizontalInset,
                      isCompact: constraints.maxWidth < 600,
                      config: config,
                      baseUrl: normalizedBaseUrl,
                      onTapItem: _openResumeItem,
                    ),
                  ),
                ),
              for (var i = 0; i < visibleGroups.length; i++) ...[
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    metrics.horizontalInset,
                    i == 0 ? 10 : 18,
                    metrics.horizontalInset,
                    10,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: _buildGroupHeader(context, visibleGroups[i]),
                  ),
                ),
                if (visibleGroups[i].items.isEmpty)
                  SliverPadding(
                    padding: EdgeInsets.symmetric(
                      horizontal: metrics.horizontalInset,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: _buildEmptyGroupCard(context, visibleGroups[i]),
                    ),
                  )
                else
                  SliverPadding(
                    padding: EdgeInsets.symmetric(
                      horizontal: metrics.horizontalInset,
                    ),
                    sliver: SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: metrics.crossAxisCount,
                        mainAxisSpacing: metrics.mainAxisSpacing,
                        crossAxisSpacing: metrics.crossAxisSpacing,
                        mainAxisExtent: metrics.mainAxisExtent,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (context, index) => _buildMediaCard(
                          context,
                          visibleGroups[i].items[index],
                          authHeaders,
                          config: config,
                          baseUrl: normalizedBaseUrl,
                          tileWidth: metrics.tileWidth,
                        ),
                        childCount: visibleGroups[i].items.length,
                      ),
                    ),
                  ),
              ],
              SliverToBoxAdapter(child: SizedBox(height: bottomInset)),
            ],
          ),
        );
      },
    );
  }

  Widget _buildProbeStatusBar(BuildContext context, JellyfinConfig config) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final textScaler = MediaQuery.textScalerOf(context);
    final barHeight = _probeStatusBarHeight(textScaler);

    final trimmedName = config.serverName.trim();
    final serverName = trimmedName.isNotEmpty ? trimmedName : 'Jellyfin';
    final effectiveUrl = config.effectiveServerUrl.trim();
    final parsedAuthority = Uri.tryParse(effectiveUrl)?.authority.trim() ?? '';
    final endpointAuthority = parsedAuthority.isNotEmpty
        ? parsedAuthority
        : effectiveUrl;

    final normalizedActiveUrl = normalizeJellyfinBaseUrl(effectiveUrl);
    final probeResult = normalizedActiveUrl != null
        ? widget.jellyfinService.lastProbeResults[normalizedActiveUrl]
        : widget.jellyfinService.lastProbeResults[effectiveUrl];
    final latency = probeResult?.latency;
    final busy = _loading || _reconnecting;

    return Container(
      height: barHeight,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            Icons.dns_outlined,
            size: 15,
            color: probeResult != null && !probeResult.isReachable
                ? colors.error
                : colors.primary,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: serverName,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.onSurface,
                      fontWeight: FontWeight.w600,
                      height: 1.15,
                    ),
                  ),
                  if (endpointAuthority.isNotEmpty) ...[
                    TextSpan(
                      text: ' · ',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        height: 1.15,
                      ),
                    ),
                    TextSpan(
                      text: endpointAuthority,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        height: 1.15,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              softWrap: false,
            ),
          ),
          if (latency != null) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: colors.secondaryContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '${latency.inMilliseconds}ms',
                maxLines: 1,
                softWrap: false,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.onSecondaryContainer,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  height: 1.15,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
          const SizedBox(width: 6),
          Semantics(
            button: true,
            enabled: !busy,
            label: _reconnecting ? '正在探测 Jellyfin 服务器' : '重新探测并连接 Jellyfin 服务器',
            child: Material(
              color: busy
                  ? colors.surfaceContainerHighest.withValues(alpha: 0.6)
                  : colors.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(8),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: busy ? null : reconnect,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.sync_rounded,
                        size: 15,
                        color: busy
                            ? colors.onSurfaceVariant.withValues(alpha: 0.55)
                            : colors.primary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        _reconnecting ? '探测中' : '重连',
                        maxLines: 1,
                        softWrap: false,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: busy
                              ? colors.onSurfaceVariant.withValues(alpha: 0.65)
                              : colors.onSurface,
                          fontWeight: FontWeight.w600,
                          height: 1.15,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLibraryFilterBar(BuildContext context, double horizontalInset) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.symmetric(horizontal: horizontalInset),
      child: Row(
        children: [
          ChoiceChip(
            label: const Text('全部'),
            selected: _selectedViewId == null,
            onSelected: (selected) {
              if (selected) {
                _selectViewId(null);
              }
            },
          ),
          for (final group in _groups) ...[
            const SizedBox(width: 8),
            ChoiceChip(
              label: Text('${group.view.name} (${group.items.length})'),
              selected: _selectedViewId == group.view.id,
              onSelected: (selected) {
                if (selected) {
                  _selectViewId(group.view.id);
                }
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildGroupHeader(BuildContext context, JellyfinLibraryGroup group) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Row(
      children: [
        Flexible(
          child: Semantics(
            header: true,
            child: Text(
              group.view.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: colors.secondaryContainer,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            group.view.displayTypeLabel,
            style: theme.textTheme.labelSmall?.copyWith(
              color: colors.onSecondaryContainer,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const Spacer(),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
          decoration: BoxDecoration(
            color: colors.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            '${group.items.length} 项',
            style: theme.textTheme.labelSmall?.copyWith(
              color: colors.onSurfaceVariant,
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyGroupCard(
    BuildContext context,
    JellyfinLibraryGroup group,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return TonalCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      child: Row(
        children: [
          Icon(
            Icons.movie_filter_outlined,
            size: 20,
            color: colors.onSurfaceVariant,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '「${group.view.name}」媒体库暂无影视内容',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMediaCard(
    BuildContext context,
    JellyfinMediaItem item,
    Map<String, String> authHeaders, {
    required JellyfinConfig config,
    required String? baseUrl,
    required double tileWidth,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final coverUrl = widget.jellyfinService.buildPrimaryImageUrl(
      item,
      maxHeight: 450,
      config: config,
      baseUrl: baseUrl,
    );
    final typeLabel = item.isSeries
        ? '剧集'
        : item.isMovie
        ? '电影'
        : item.type;
    final hasProgress =
        item.playbackPositionTicks > 0 && item.runTimeTicks > 0;

    final metaParts = <String>[
      if (item.productionYear != null) '${item.productionYear}',
      if (item.isSeries)
        item.unplayedItemCount > 0
            ? '余${item.unplayedItemCount}集'
            : (item.played ? '已看完' : '剧集')
      else if (item.isMovie)
        item.duration.inMinutes > 0 ? '${item.duration.inMinutes}分' : '电影',
    ];
    final metaText = metaParts.join(' · ');

    final resolutionLabel = item.videoResolutionLabel?.trim();
    final hasResolution =
        resolutionLabel != null && resolutionLabel.isNotEmpty;
    final hasRating =
        item.communityRating != null && item.communityRating! > 0;
    final String? specBadgeLabel = hasResolution
        ? resolutionLabel
        : (hasRating ? '★ ${item.communityRating!.toStringAsFixed(1)}' : null);

    final horizontalPad = tileWidth < 100 ? 6.0 : 8.0;
    final maxBadgeWidth = math.max(
      0.0,
      (tileWidth - horizontalPad * 2 - 4.0) * 0.48,
    );

    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openItem(item),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 2 / 3,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  JellyfinPosterImage(
                    imageUrl: coverUrl,
                    headers: authHeaders,
                    fallbackTitle: item.name,
                    fallbackIcon: item.isSeries
                        ? Icons.tv_rounded
                        : Icons.movie_rounded,
                    cacheWidth: tileWidth,
                    cacheHeight: tileWidth * 1.5,
                    clipBehavior: Clip.none,
                  ),
                  if (typeLabel.isNotEmpty)
                    Positioned(
                      top: 5,
                      left: 5,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.62),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          typeLabel,
                          maxLines: 1,
                          softWrap: false,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 10,
                            height: 1.15,
                          ),
                        ),
                      ),
                    ),
                  if (item.isSeries && item.unplayedItemCount > 0)
                    Positioned(
                      top: 5,
                      right: 5,
                      child: Container(
                        constraints: const BoxConstraints(minWidth: 20),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colors.primary,
                          borderRadius: BorderRadius.circular(9),
                        ),
                        child: Text(
                          '${item.unplayedItemCount}',
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          softWrap: false,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onPrimary,
                            fontWeight: FontWeight.w700,
                            fontSize: 10,
                            height: 1.15,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    )
                  else if (item.played)
                    Positioned(
                      top: 5,
                      right: 5,
                      child: Container(
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          color: colors.primary,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.check_rounded,
                          size: 12,
                          color: colors.onPrimary,
                        ),
                      ),
                    ),
                  if (hasProgress)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: LinearProgressIndicator(
                        value: item.progressRatio,
                        minHeight: 3,
                        backgroundColor: Colors.black.withValues(alpha: 0.45),
                        color: colors.primary,
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  horizontalPad,
                  6,
                  horizontalPad,
                  7,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      item.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        height: 1.25,
                      ),
                    ),
                    if (metaText.isNotEmpty || specBadgeLabel != null)
                      Row(
                        children: [
                          if (metaText.isNotEmpty)
                            Expanded(
                              child: Text(
                                metaText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                softWrap: false,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  fontSize: 10.5,
                                  color: colors.onSurfaceVariant,
                                  height: 1.2,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          if (specBadgeLabel != null) ...[
                            if (metaText.isNotEmpty) const SizedBox(width: 4),
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: metaText.isNotEmpty
                                    ? maxBadgeWidth
                                    : math.max(0.0, tileWidth - horizontalPad * 2),
                              ),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: hasResolution
                                      ? colors.secondaryContainer
                                      : colors.surfaceContainerHighest,
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                child: Text(
                                  specBadgeLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  softWrap: false,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w600,
                                    height: 1.2,
                                    color: hasResolution
                                        ? colors.onSecondaryContainer
                                        : colors.primary,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PosterGridMetrics {
  const _PosterGridMetrics({
    required this.horizontalInset,
    required this.crossAxisCount,
    required this.crossAxisSpacing,
    required this.mainAxisSpacing,
    required this.tileWidth,
    required this.mainAxisExtent,
  });

  factory _PosterGridMetrics.fromConstraints(
    BoxConstraints constraints,
    TextScaler textScaler,
  ) {
    final width = constraints.maxWidth;
    final layout = LibraryPosterLayout.fromWidth(width, wideInset: 16);
    final horizontalInset = layout.horizontalInset;
    final crossAxisCount = layout.crossAxisCount;
    final crossAxisSpacing = width < 400 ? 8.0 : 10.0;
    const mainAxisSpacing = 10.0;
    final contentWidth = layout.contentWidth;
    final tileWidth = math.max(
      1.0,
      (contentWidth - crossAxisSpacing * (crossAxisCount - 1)) / crossAxisCount,
    );
    // Padding (top 6 + bottom 7 + gap 4 + badge pad 2 = 19dp) plus scaled text budget
    // (2-line 12.5sp title + 1-line 10.5sp subtitle with CJK fallback margin).
    final mainAxisExtent = tileWidth * 1.5 + 19.0 + textScaler.scale(53.0);

    return _PosterGridMetrics(
      horizontalInset: horizontalInset,
      crossAxisCount: crossAxisCount,
      crossAxisSpacing: crossAxisSpacing,
      mainAxisSpacing: mainAxisSpacing,
      tileWidth: tileWidth,
      mainAxisExtent: mainAxisExtent,
    );
  }

  final double horizontalInset;
  final int crossAxisCount;
  final double crossAxisSpacing;
  final double mainAxisSpacing;
  final double tileWidth;
  final double mainAxisExtent;
}

class _PinnedChipBarDelegate extends SliverPersistentHeaderDelegate {
  const _PinnedChipBarDelegate({
    required this.height,
    required this.backgroundColor,
    required this.dividerColor,
    required this.child,
  });

  final double height;
  final Color backgroundColor;
  final Color dividerColor;
  final Widget child;

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: backgroundColor,
        border: overlapsContent
            ? Border(bottom: BorderSide(color: dividerColor, width: 0.5))
            : null,
      ),
      child: Align(alignment: Alignment.centerLeft, child: child),
    );
  }

  @override
  bool shouldRebuild(covariant _PinnedChipBarDelegate oldDelegate) {
    return oldDelegate.height != height ||
        oldDelegate.backgroundColor != backgroundColor ||
        oldDelegate.dividerColor != dividerColor ||
        oldDelegate.child != child;
  }
}

class _ConfigSignature {
  const _ConfigSignature({
    required this.isConfigured,
    required this.serverUrls,
    required this.username,
    required this.password,
  });

  factory _ConfigSignature.from(JellyfinConfig config) {
    return _ConfigSignature(
      isConfigured: config.isConfigured,
      serverUrls: List<String>.unmodifiable(
        config.allCandidateServerUrls.map((url) {
          var trimmed = url.trim();
          while (trimmed.endsWith('/')) {
            trimmed = trimmed.substring(0, trimmed.length - 1);
          }
          return trimmed;
        }),
      ),
      username: config.username.trim(),
      password: config.password,
    );
  }

  final bool isConfigured;
  final List<String> serverUrls;
  final String username;
  final String password;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! _ConfigSignature ||
        other.isConfigured != isConfigured ||
        other.username != username ||
        other.password != password ||
        other.serverUrls.length != serverUrls.length) {
      return false;
    }
    for (var i = 0; i < serverUrls.length; i++) {
      if (other.serverUrls[i] != serverUrls[i]) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode =>
      Object.hash(isConfigured, Object.hashAll(serverUrls), username, password);
}
