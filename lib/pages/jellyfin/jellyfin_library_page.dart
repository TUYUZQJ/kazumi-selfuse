import 'dart:async';
import 'dart:math' as math;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/bean/widget/loading_indicator.dart';
import 'package:kazumi/bean/widget/network_failure_state.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/pages/jellyfin/jellyfin_continue_watching_section.dart';
import 'package:kazumi/pages/jellyfin/jellyfin_poster_image.dart';
import 'package:kazumi/pages/video/video_playback_args.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/services/jellyfin/jellyfin_exception.dart';
import 'package:kazumi/services/jellyfin/jellyfin_playback_reporter.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';

class JellyfinLibraryPage extends StatefulWidget {
  const JellyfinLibraryPage({
    super.key,
    required this.jellyfinService,
    required this.playbackReporter,
  });

  final JellyfinService jellyfinService;
  final JellyfinPlaybackReporter playbackReporter;

  @override
  State<JellyfinLibraryPage> createState() => _JellyfinLibraryPageState();
}

class _JellyfinLibraryPageState extends State<JellyfinLibraryPage> {
  bool _loading = false;
  NetworkFailure? _failure;
  List<JellyfinLibraryGroup> _groups = const <JellyfinLibraryGroup>[];
  List<JellyfinMediaItem> _resumeItems = const <JellyfinMediaItem>[];
  String? _selectedViewId;

  int _fetchGeneration = 0;
  bool _pendingSilentRefresh = false;
  late _ConfigSignature _lastConfigSignature;

  @override
  void initState() {
    super.initState();
    _lastConfigSignature = _ConfigSignature.from(
      widget.jellyfinService.loadConfig(),
    );
    widget.jellyfinService.addListener(_onServiceChanged);
    widget.playbackReporter.progressRevision.addListener(
      _onProgressRevisionChanged,
    );
    if (widget.jellyfinService.isConfigured) {
      unawaited(_fetchLibraries());
    }
  }

  @override
  void didUpdateWidget(covariant JellyfinLibraryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.jellyfinService != widget.jellyfinService) {
      oldWidget.jellyfinService.removeListener(_onServiceChanged);
      widget.jellyfinService.addListener(_onServiceChanged);
      _lastConfigSignature = _ConfigSignature.from(
        widget.jellyfinService.loadConfig(),
      );
    }
    if (oldWidget.playbackReporter != widget.playbackReporter) {
      oldWidget.playbackReporter.progressRevision.removeListener(
        _onProgressRevisionChanged,
      );
      widget.playbackReporter.progressRevision.addListener(
        _onProgressRevisionChanged,
      );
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

  void _onServiceChanged() {
    if (!mounted) return;
    final config = widget.jellyfinService.loadConfig();
    final nextSignature = _ConfigSignature.from(config);
    final credentialsChanged = nextSignature != _lastConfigSignature;
    _lastConfigSignature = nextSignature;

    if (!config.isConfigured) {
      _fetchGeneration++;
      _pendingSilentRefresh = false;
      setState(() {
        _loading = false;
        _failure = null;
        _groups = const <JellyfinLibraryGroup>[];
        _resumeItems = const <JellyfinMediaItem>[];
        _selectedViewId = null;
      });
      return;
    }

    if (credentialsChanged) {
      setState(() {
        _resumeItems = const <JellyfinMediaItem>[];
        _selectedViewId = null;
      });
      unawaited(_fetchLibraries(force: true));
    } else {
      // Session metadata (e.g. serverName/serverVersion) may have updated.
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
  }) async {
    if (!widget.jellyfinService.isConfigured) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failure = null;
        _groups = const <JellyfinLibraryGroup>[];
        _resumeItems = const <JellyfinMediaItem>[];
        _selectedViewId = null;
      });
      return;
    }

    if (_loading && !force) {
      if (silent) {
        _pendingSilentRefresh = true;
      }
      return;
    }

    final generation = ++_fetchGeneration;
    _pendingSilentRefresh = false;

    if (!silent) {
      setState(() {
        _loading = true;
        if (_groups.isEmpty) {
          _failure = null;
        }
      });
    } else {
      _loading = true;
    }

    try {
      final groups = await widget.jellyfinService.fetchLibraryGroups(
        probeServer: !silent || force,
      );
      List<JellyfinMediaItem>? resumeItems;
      try {
        resumeItems = await widget.jellyfinService.fetchResumeItems(
          limit: 20,
          probeServer: false,
        );
      } catch (_) {
        resumeItems = null;
      }
      if (!mounted || generation != _fetchGeneration) return;

      final validSelection =
          _selectedViewId != null &&
          groups.any((group) => group.view.id == _selectedViewId);

      setState(() {
        _groups = groups;
        if (resumeItems != null) {
          _resumeItems = List<JellyfinMediaItem>.unmodifiable(resumeItems);
        }
        _failure = null;
        _loading = false;
        if (!validSelection) {
          _selectedViewId = null;
        }
      });
    } catch (e) {
      if (!mounted || generation != _fetchGeneration) return;
      if (e is JellyfinException && e.kind == JellyfinErrorKind.unconfigured) {
        setState(() {
          _loading = false;
          _failure = null;
          _groups = const <JellyfinLibraryGroup>[];
          _resumeItems = const <JellyfinMediaItem>[];
          _selectedViewId = null;
        });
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
        _failure = failure;
      });
    } finally {
      if (mounted && generation == _fetchGeneration && _pendingSilentRefresh) {
        _pendingSilentRefresh = false;
        if (widget.jellyfinService.isConfigured) {
          unawaited(_fetchLibraries(silent: true));
        }
      }
    }
  }

  Future<void> _openSettings() async {
    await context.pushNamed('/settings/jellyfin');
    if (!mounted) return;
    if (widget.jellyfinService.isConfigured) {
      await _fetchLibraries(silent: _groups.isNotEmpty);
    } else {
      setState(() {
        _loading = false;
        _failure = null;
        _groups = const <JellyfinLibraryGroup>[];
        _resumeItems = const <JellyfinMediaItem>[];
        _selectedViewId = null;
      });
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

  @override
  Widget build(BuildContext context) {
    final config = widget.jellyfinService.loadConfig();
    final isConfigured = config.isConfigured;

    return Scaffold(
      appBar: SysAppBar(
        title: const Text('Jellyfin 媒体库'),
        actions: [
          if (isConfigured)
            IconButton(
              tooltip: '刷新媒体库',
              icon: const Icon(Icons.refresh_rounded),
              onPressed: _loading ? null : () => _fetchLibraries(),
            ),
          IconButton(
            tooltip: 'Jellyfin 设置',
            icon: const Icon(Icons.settings_outlined),
            onPressed: _openSettings,
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: _buildBody(context, config),
      ),
    );
  }

  Widget _buildBody(BuildContext context, JellyfinConfig config) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    if (!config.isConfigured) {
      return SafeArea(
        top: false,
        child: NetworkEmptyState(
          icon: Icons.live_tv_rounded,
          title: '尚未连接 Jellyfin 服务器',
          hint: '填好服务器地址与账号后即可浏览媒体库。',
          actions: [
            StateActionButton(
              text: '前往 Jellyfin 设置',
              icon: Icons.settings_rounded,
              onPressed: _openSettings,
            ),
          ],
        ),
      );
    }

    if (_loading && _groups.isEmpty) {
      return SafeArea(
        top: false,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const LoadingIndicator(),
              const SizedBox(height: 16),
              Text(
                '正在探测并连接 Jellyfin 服务器…',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (_failure != null && _groups.isEmpty) {
      return SafeArea(
        top: false,
        child: NetworkFailureView(
          failure: _failure!,
          scope: NetworkFailureScope.jellyfin,
          onRetry: _fetchLibraries,
          actions: [
            StateActionButton.tonal(
              text: '服务器设置',
              icon: Icons.settings_outlined,
              onPressed: _openSettings,
            ),
          ],
        ),
      );
    }

    if (_groups.isEmpty) {
      return SafeArea(
        top: false,
        child: NetworkEmptyState(
          icon: Icons.video_library_outlined,
          title: '暂无可用影视媒体库',
          hint: '已成功连上服务器，但服务器上还没有可展示的影视库。',
          actions: [
            StateActionButton(
              text: '重新刷新',
              icon: Icons.refresh_rounded,
              onPressed: _fetchLibraries,
            ),
            StateActionButton.tonal(
              text: '服务器设置',
              icon: Icons.settings_outlined,
              onPressed: _openSettings,
            ),
          ],
        ),
      );
    }

    final authHeaders = widget.jellyfinService.buildAuthHeaders(
      token: config.accessToken,
    );
    final visibleGroups = _selectedViewId == null
        ? _groups
        : _groups
              .where((group) => group.view.id == _selectedViewId)
              .toList(growable: false);
    final bottomInset = 24 + MediaQuery.paddingOf(context).bottom;
    final textScaler = MediaQuery.textScalerOf(context);
    final showServerBanner = config.serverName.trim().isNotEmpty;
    final showFilterBar = _groups.length > 1;
    final filterBarHeight = math.max(48.0, 16.0 + textScaler.scale(32.0));

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 600;
        final horizontalInset = isCompact ? 12.0 : 24.0;
        final contentWidth = math.max(
          0.0,
          constraints.maxWidth - horizontalInset * 2,
        );
        final int crossAxisCount;
        if (constraints.maxWidth < 600) {
          crossAxisCount = 3;
        } else if (constraints.maxWidth < 840) {
          crossAxisCount = (contentWidth / 156).floor().clamp(4, 5);
        } else {
          crossAxisCount = (contentWidth / 160).floor().clamp(5, 7);
        }
        final crossAxisSpacing = isCompact ? 10.0 : 12.0;
        final mainAxisSpacing = isCompact ? 12.0 : 14.0;
        final tileWidth = math.max(
          1.0,
          (contentWidth - crossAxisSpacing * (crossAxisCount - 1)) /
              crossAxisCount,
        );
        // Padding LTRB(8, 6, 8, 8) + gap(3) = 17dp fixed;
        // 2-line 13sp title + 1-line 11sp meta with CJK fallback margin <= 54dp.
        final mainAxisExtent =
            tileWidth / (2 / 3) + 17.0 + textScaler.scale(54.0);

        return RefreshIndicator(
          onRefresh: () => _fetchLibraries(force: true),
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              if (showServerBanner || _failure != null)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalInset,
                    8,
                    horizontalInset,
                    8,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (showServerBanner)
                          _buildServerBanner(context, config),
                        if (showServerBanner && _failure != null)
                          const SizedBox(height: 8),
                        if (_failure != null)
                          NetworkFailureBanner(
                            failure: _failure!,
                            scope: NetworkFailureScope.jellyfin,
                            onRetry: () => _fetchLibraries(),
                            enabled: !_loading,
                            maxLines: 6,
                          ),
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
                    child: _buildLibraryFilterBar(context, horizontalInset),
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
                      horizontalInset: horizontalInset,
                      isCompact: isCompact,
                      onTapItem: _openResumeItem,
                    ),
                  ),
                ),
              for (var i = 0; i < visibleGroups.length; i++) ...[
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalInset,
                    i == 0 ? 12 : 20,
                    horizontalInset,
                    10,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: _buildGroupHeader(context, visibleGroups[i]),
                  ),
                ),
                if (visibleGroups[i].items.isEmpty)
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: horizontalInset),
                    sliver: SliverToBoxAdapter(
                      child: _buildEmptyGroupCard(context, visibleGroups[i]),
                    ),
                  )
                else
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: horizontalInset),
                    sliver: SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: crossAxisCount,
                        mainAxisSpacing: mainAxisSpacing,
                        crossAxisSpacing: crossAxisSpacing,
                        mainAxisExtent: mainAxisExtent,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (context, index) => _buildMediaCard(
                          context,
                          visibleGroups[i].items[index],
                          authHeaders,
                          tileWidth: tileWidth,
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

  Widget _buildServerBanner(BuildContext context, JellyfinConfig config) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final activeEndpoint =
        Uri.tryParse(config.effectiveServerUrl)?.authority.trim() ?? '';
    final parts = <String>[
      config.serverName.trim(),
      if (activeEndpoint.isNotEmpty) activeEndpoint,
      if (config.username.trim().isNotEmpty) config.username.trim(),
      if (config.serverVersion.trim().isNotEmpty)
        'v${config.serverVersion.trim()}',
    ];

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.dns_outlined,
            size: 16,
            color: colors.primary,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              parts.join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                color: colors.onSurfaceVariant,
                fontWeight: FontWeight.w600,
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
              if (selected && _selectedViewId != null) {
                setState(() => _selectedViewId = null);
              }
            },
          ),
          for (final group in _groups) ...[
            const SizedBox(width: 8),
            ChoiceChip(
              label: Text('${group.view.name} (${group.items.length})'),
              selected: _selectedViewId == group.view.id,
              onSelected: (selected) {
                if (selected && _selectedViewId != group.view.id) {
                  setState(() => _selectedViewId = group.view.id);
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
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
        const SizedBox(width: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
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
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: colors.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            '${group.items.length} 项',
            style: theme.textTheme.labelMedium?.copyWith(
              color: colors.onSurfaceVariant,
              fontWeight: FontWeight.w600,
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
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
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
    required double tileWidth,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final coverUrl = widget.jellyfinService.buildPrimaryImageUrl(
      item,
      maxHeight: 450,
    );
    final typeLabel = item.isSeries
        ? '剧集'
        : item.isMovie
        ? '电影'
        : item.type;
    final hasProgress =
        item.playbackPositionTicks > 0 && item.runTimeTicks > 0;
    final hasRating = item.communityRating != null && item.communityRating! > 0;
    final hasYear = item.productionYear != null;

    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(16),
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
                      top: 6,
                      left: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.62),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          typeLabel,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ),
                  if (item.isSeries && item.unplayedItemCount > 0)
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Container(
                        constraints: const BoxConstraints(minWidth: 22),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colors.primary,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '${item.unplayedItemCount}',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onPrimary,
                            fontWeight: FontWeight.w700,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    )
                  else if (item.played)
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: colors.primary,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.check_rounded,
                          size: 13,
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
                        minHeight: 3.5,
                        backgroundColor: Colors.black.withValues(alpha: 0.45),
                        color: colors.primary,
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    item.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      height: 1.25,
                    ),
                  ),
                  if (hasYear || hasRating) ...[
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        if (hasYear)
                          Text(
                            '${item.productionYear}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colors.onSurfaceVariant,
                              height: 1.25,
                            ),
                          ),
                        if (hasYear && hasRating) const SizedBox(width: 6),
                        if (hasRating) ...[
                          Icon(
                            Icons.star_rounded,
                            size: 13,
                            color: colors.primary,
                          ),
                          const SizedBox(width: 2),
                          Flexible(
                            child: Text(
                              item.communityRating!.toStringAsFixed(1),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                                height: 1.25,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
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
            ? Border(
                bottom: BorderSide(
                  color: dividerColor,
                  width: 0.5,
                ),
              )
            : null,
      ),
      child: Align(
        alignment: Alignment.centerLeft,
        child: child,
      ),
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
