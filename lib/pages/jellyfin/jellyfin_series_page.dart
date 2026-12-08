import 'dart:async';
import 'dart:math' as math;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/bean/widget/loading_indicator.dart';
import 'package:kazumi/bean/widget/network_failure_state.dart';
import 'package:kazumi/bean/widget/split_list_row.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/pages/jellyfin/jellyfin_poster_image.dart';
import 'package:kazumi/pages/video/video_playback_args.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/services/jellyfin/jellyfin_exception.dart';
import 'package:kazumi/services/jellyfin/jellyfin_playback_reporter.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/utils/format.dart';

class JellyfinSeriesPage extends StatefulWidget {
  const JellyfinSeriesPage({
    super.key,
    required this.series,
    required this.jellyfinService,
    required this.playbackReporter,
  });

  final JellyfinMediaItem series;
  final JellyfinService jellyfinService;
  final JellyfinPlaybackReporter playbackReporter;

  @override
  State<JellyfinSeriesPage> createState() => _JellyfinSeriesPageState();
}

class _JellyfinSeriesPageState extends State<JellyfinSeriesPage> {
  bool _loading = false;
  NetworkFailure? _failure;
  List<JellyfinMediaItem> _episodes = const <JellyfinMediaItem>[];
  List<JellyfinMediaItem> _resumeItems = const <JellyfinMediaItem>[];
  List<_SeasonGroup> _seasonGroups = const <_SeasonGroup>[];
  int? _selectedSeasonKey;
  bool _overviewExpanded = false;

  int _fetchGeneration = 0;
  bool _pendingSilentRefresh = false;

  @override
  void initState() {
    super.initState();
    widget.playbackReporter.progressRevision.addListener(
      _onProgressRevisionChanged,
    );
    unawaited(_loadEpisodes());
  }

  @override
  void didUpdateWidget(covariant JellyfinSeriesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playbackReporter != widget.playbackReporter) {
      oldWidget.playbackReporter.progressRevision.removeListener(
        _onProgressRevisionChanged,
      );
      widget.playbackReporter.progressRevision.addListener(
        _onProgressRevisionChanged,
      );
    }
    if (oldWidget.series.id != widget.series.id) {
      _selectedSeasonKey = null;
      _overviewExpanded = false;
      _episodes = const <JellyfinMediaItem>[];
      _resumeItems = const <JellyfinMediaItem>[];
      _seasonGroups = const <_SeasonGroup>[];
      unawaited(_loadEpisodes(force: true));
    }
  }

  @override
  void dispose() {
    widget.playbackReporter.progressRevision.removeListener(
      _onProgressRevisionChanged,
    );
    super.dispose();
  }

  void _onProgressRevisionChanged() {
    if (!mounted) return;
    unawaited(_loadEpisodes(silent: true));
  }

  Future<void> _loadEpisodes({
    bool silent = false,
    bool force = false,
  }) async {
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
        if (_episodes.isEmpty) {
          _failure = null;
        }
      });
    } else {
      _loading = true;
    }

    try {
      final episodesFuture = widget.jellyfinService.fetchSeriesEpisodes(
        widget.series.id,
      );
      final resumeFuture = widget.jellyfinService
          .fetchResumeItems(limit: 20, probeServer: false)
          .catchError((_) => const <JellyfinMediaItem>[]);
      final episodes = await episodesFuture;
      final resumeItems = await resumeFuture;
      if (!mounted || generation != _fetchGeneration) return;

      final groups = _groupEpisodesBySeason(episodes);
      final target = _pickTargetEpisode(episodes, resumeItems: resumeItems);
      final currentStillExists =
          _selectedSeasonKey != null &&
          groups.any((group) => group.seasonKey == _selectedSeasonKey);
      final nextSeasonKey = currentStillExists
          ? _selectedSeasonKey
          : (target != null
                ? (target.seasonNumber ?? 0)
                : (groups.isNotEmpty ? groups.first.seasonKey : null));

      setState(() {
        _episodes = episodes;
        _resumeItems = resumeItems;
        _seasonGroups = groups;
        _selectedSeasonKey = nextSeasonKey;
        _failure = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || generation != _fetchGeneration) return;
      final failure = await NetworkErrorMapper.resolve(
        error: e is JellyfinException ? (e.cause ?? e) : e,
        statusCode: e is JellyfinException ? e.statusCode : null,
        message: e is JellyfinException
            ? e.message
            : '加载分集列表失败，请检查网络连接或服务器状态',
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
        unawaited(_loadEpisodes(silent: true));
      }
    }
  }

  List<_SeasonGroup> _groupEpisodesBySeason(List<JellyfinMediaItem> episodes) {
    final buckets = <int, List<JellyfinMediaItem>>{};
    for (final episode in episodes) {
      final key = episode.seasonNumber ?? 0;
      buckets.putIfAbsent(key, () => <JellyfinMediaItem>[]).add(episode);
    }

    final groups = <_SeasonGroup>[];
    for (final entry in buckets.entries) {
      final seasonEpisodes = entry.value;
      String? explicitSeasonName;
      for (final ep in seasonEpisodes) {
        final candidate = ep.seasonName?.trim() ?? '';
        if (candidate.isNotEmpty) {
          explicitSeasonName = candidate;
          break;
        }
      }

      final String label;
      if (explicitSeasonName != null) {
        label = explicitSeasonName;
      } else if (entry.key > 0) {
        label = '第 ${entry.key} 季';
      } else {
        label = '正片';
      }

      groups.add(
        _SeasonGroup(
          seasonKey: entry.key,
          label: label,
          episodes: List<JellyfinMediaItem>.unmodifiable(seasonEpisodes),
        ),
      );
    }
    return List<_SeasonGroup>.unmodifiable(groups);
  }

  JellyfinMediaItem? _pickTargetEpisode(
    List<JellyfinMediaItem> episodes, {
    List<JellyfinMediaItem>? resumeItems,
  }) {
    return pickJellyfinSeriesTargetEpisode(
      episodes,
      resumeItems: resumeItems ?? _resumeItems,
    );
  }

  Future<void> _playEpisode(JellyfinMediaItem episode) async {
    if (_episodes.isEmpty) return;

    final seriesCoverUrl = widget.jellyfinService.buildPrimaryImageUrl(
      widget.series,
      maxHeight: 600,
    );
    final allPlayable = _episodes
        .map((ep) {
          final coverUrl =
              widget.jellyfinService.buildPrimaryImageUrl(
                ep,
                maxWidth: 480,
                maxHeight: null,
              ) ??
              seriesCoverUrl;
          return JellyfinPlayableItem.fromMediaItem(
            ep,
            coverUrl: coverUrl,
          );
        })
        .toList(growable: false);

    final rawIndex = _episodes.indexWhere((ep) => ep.id == episode.id);
    final globalIndex = rawIndex < 0 ? 0 : rawIndex;

    await context.pushNamed(
      '/video/',
      arguments: JellyfinVideoPlaybackArgs(
        seriesTitle: widget.series.name,
        seriesId: widget.series.id,
        episodes: allPlayable,
        initialEpisodeIndex: globalIndex,
      ),
    );
    if (!mounted) return;
    unawaited(_loadEpisodes(silent: true));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: SysAppBar(
        title: Text(
          widget.series.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            tooltip: '刷新分集列表',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading ? null : () => _loadEpisodes(),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: _buildBody(context),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    if (_loading && _episodes.isEmpty) {
      return SafeArea(
        top: false,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const LoadingIndicator(),
              const SizedBox(height: 16),
              Text(
                '正在加载分集列表…',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (_failure != null && _episodes.isEmpty) {
      return SafeArea(
        top: false,
        child: NetworkFailureView(
          failure: _failure!,
          scope: NetworkFailureScope.jellyfin,
          onRetry: _loadEpisodes,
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

    final config = widget.jellyfinService.loadConfig();
    final authHeaders = widget.jellyfinService.buildAuthHeaders(
      token: config.accessToken,
    );
    final targetEpisode = _pickTargetEpisode(_episodes);
    final activeSeason = _seasonGroups.isEmpty
        ? null
        : _seasonGroups.firstWhere(
            (group) => group.seasonKey == _selectedSeasonKey,
            orElse: () => _seasonGroups.first,
          );
    final activeEpisodes =
        activeSeason?.episodes ?? const <JellyfinMediaItem>[];
    final bottomInset = 24 + MediaQuery.paddingOf(context).bottom;
    final textScaler = MediaQuery.textScalerOf(context);
    final seasonBarHeight = math.max(48.0, 16.0 + textScaler.scale(32.0));
    final hasMultipleSeasons = _seasonGroups.length > 1;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 600;
        final baseInset = isCompact ? 16.0 : 24.0;
        final contentWidth = (constraints.maxWidth - baseInset * 2).clamp(
          0.0,
          1000.0,
        );
        final horizontalInset = (constraints.maxWidth - contentWidth) / 2;

        return RefreshIndicator(
          onRefresh: () => _loadEpisodes(force: true),
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  horizontalInset,
                  isCompact ? 12 : 16,
                  horizontalInset,
                  hasMultipleSeasons ? 10 : 0,
                ),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_failure != null) ...[
                        NetworkFailureBanner(
                          failure: _failure!,
                          scope: NetworkFailureScope.jellyfin,
                          onRetry: () => _loadEpisodes(),
                          enabled: !_loading,
                        ),
                        const SizedBox(height: 12),
                      ],
                      _buildSeriesHeaderCard(
                        context,
                        authHeaders: authHeaders,
                        targetEpisode: targetEpisode,
                        isCompact: isCompact,
                      ),
                    ],
                  ),
                ),
              ),
              if (activeSeason == null)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalInset,
                    20,
                    horizontalInset,
                    bottomInset,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: NetworkEmptyState(
                      compact: true,
                      icon: Icons.video_library_outlined,
                      title: '该剧集暂无可用分集',
                      hint: '已成功连上服务器，只是这部剧集没有分集数据。',
                      actions: [
                        StateActionButton.tonal(
                          text: '刷新',
                          icon: Icons.refresh_rounded,
                          onPressed: _loadEpisodes,
                        ),
                      ],
                    ),
                  ),
                )
              else ...[
                if (hasMultipleSeasons) ...[
                  SliverPersistentHeader(
                    pinned: true,
                    delegate: _PinnedSeasonBarDelegate(
                      height: seasonBarHeight,
                      backgroundColor: theme.scaffoldBackgroundColor,
                      dividerColor: colors.outlineVariant.withValues(
                        alpha: 0.5,
                      ),
                      child: _buildSeasonChipBar(
                        context,
                        activeSeason,
                        horizontalInset,
                      ),
                    ),
                  ),
                  const SliverToBoxAdapter(child: SizedBox(height: 8)),
                ] else
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      horizontalInset,
                      16,
                      horizontalInset,
                      10,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: _buildSingleSeasonHeader(context, activeSeason),
                    ),
                  ),
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: horizontalInset),
                  sliver: SliverList.builder(
                    itemCount: activeEpisodes.length,
                    itemBuilder: (context, index) {
                      final episode = activeEpisodes[index];
                      return Padding(
                        padding: EdgeInsets.only(
                          top: index == 0 ? 0 : splitListRowGap,
                        ),
                        child: _buildEpisodeRow(
                          context,
                          episode: episode,
                          authHeaders: authHeaders,
                          borderRadius: splitListRowRadius(
                            first: index == 0,
                            last: index == activeEpisodes.length - 1,
                          ),
                        ),
                      );
                    },
                  ),
                ),
                SliverToBoxAdapter(child: SizedBox(height: bottomInset)),
              ],
            ],
          ),
        );
      },
    );
  }

  /// Opens the Jellyfin server settings page, then refreshes the episode list.
  Future<void> _openSettings() async {
    await context.pushNamed('/settings/jellyfin');
    if (!mounted) return;
    unawaited(_loadEpisodes(force: true));
  }

  Widget _buildSeriesHeaderCard(
    BuildContext context, {
    required Map<String, String> authHeaders,
    required JellyfinMediaItem? targetEpisode,
    required bool isCompact,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final seriesPosterUrl = widget.jellyfinService.buildPrimaryImageUrl(
      widget.series,
      maxHeight: 450,
    );
    final unplayedCount = _episodes.isNotEmpty
        ? _episodes.where((ep) => !ep.played).length
        : widget.series.unplayedItemCount;
    final overview = widget.series.overview.trim();
    final posterWidth = isCompact ? 96.0 : 110.0;
    final posterHeight = isCompact ? 144.0 : 165.0;

    String? ctaLabel;
    if (targetEpisode != null) {
      final isInProgress = targetEpisode.playbackPositionTicks > 0;
      final code = targetEpisode.episodeCode;
      if (isInProgress) {
        ctaLabel = code.isNotEmpty ? '继续观看 $code' : '继续观看';
      } else {
        ctaLabel = '播放 ${code.isNotEmpty ? code : '第 1 集'}';
      }
    }

    return TonalCard(
      padding: EdgeInsets.all(isCompact ? 14 : 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: posterWidth,
                height: posterHeight,
                child: JellyfinPosterImage(
                  imageUrl: seriesPosterUrl,
                  headers: authHeaders,
                  fallbackTitle: widget.series.name,
                  fallbackIcon: Icons.tv_rounded,
                  borderRadius: BorderRadius.circular(12),
                  cacheWidth: posterWidth,
                  cacheHeight: posterHeight,
                ),
              ),
              SizedBox(width: isCompact ? 14 : 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.series.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    SizedBox(height: isCompact ? 8 : 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        if (widget.series.productionYear != null)
                          _buildMetaChip(
                            context,
                            label: '${widget.series.productionYear}',
                          ),
                        if (widget.series.communityRating != null &&
                            widget.series.communityRating! > 0)
                          _buildMetaChip(
                            context,
                            icon: Icons.star_rounded,
                            iconColor: colors.primary,
                            label: widget.series.communityRating!
                                .toStringAsFixed(1),
                          ),
                        _buildMetaChip(
                          context,
                          label: '共 ${_episodes.length} 集',
                        ),
                        if (unplayedCount > 0)
                          _buildMetaChip(
                            context,
                            label: '未看 $unplayedCount 集',
                            backgroundColor: colors.primaryContainer,
                            foregroundColor: colors.onPrimaryContainer,
                          )
                        else if (_episodes.isNotEmpty)
                          _buildMetaChip(
                            context,
                            icon: Icons.check_circle_outline_rounded,
                            label: '已看完',
                            backgroundColor: colors.secondaryContainer,
                            foregroundColor: colors.onSecondaryContainer,
                          ),
                      ],
                    ),
                    if (!isCompact &&
                        targetEpisode != null &&
                        ctaLabel != null) ...[
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: () => _playEpisode(targetEpisode),
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: Text(ctaLabel),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (isCompact && targetEpisode != null && ctaLabel != null) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () => _playEpisode(targetEpisode),
                icon: const Icon(Icons.play_arrow_rounded),
                label: Text(ctaLabel),
              ),
            ),
          ],
          if (overview.isNotEmpty) ...[
            SizedBox(height: isCompact ? 12 : 14),
            _buildOverviewSection(context, overview),
          ],
        ],
      ),
    );
  }

  Widget _buildOverviewSection(BuildContext context, String overview) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    const collapsedMaxLines = 3;
    final style = theme.textTheme.bodyMedium?.copyWith(
      color: colors.onSurfaceVariant,
      height: 1.5,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: overview, style: style),
          maxLines: collapsedMaxLines,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: constraints.maxWidth);
        final exceedsMaxLines = painter.didExceedMaxLines;
        painter.dispose();

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              overview,
              maxLines: _overviewExpanded ? null : collapsedMaxLines,
              overflow: _overviewExpanded
                  ? TextOverflow.visible
                  : TextOverflow.ellipsis,
              style: style,
            ),
            if (exceedsMaxLines) ...[
              const SizedBox(height: 4),
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () =>
                    setState(() => _overviewExpanded = !_overviewExpanded),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 2,
                    vertical: 4,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _overviewExpanded ? '收起简介' : '展开全部',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colors.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        _overviewExpanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        size: 16,
                        color: colors.primary,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildMetaChip(
    BuildContext context, {
    required String label,
    IconData? icon,
    Color? iconColor,
    Color? backgroundColor,
    Color? foregroundColor,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final fg = foregroundColor ?? colors.onSurfaceVariant;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: backgroundColor ?? colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 14, color: iconColor ?? fg),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: fg,
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSingleSeasonHeader(
    BuildContext context,
    _SeasonGroup activeSeason,
  ) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Semantics(
        header: true,
        child: Text(
          '${activeSeason.label} · ${activeSeason.episodes.length} 集',
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  Widget _buildSeasonChipBar(
    BuildContext context,
    _SeasonGroup activeSeason,
    double horizontalInset,
  ) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.symmetric(horizontal: horizontalInset),
      child: Row(
        children: [
          for (var i = 0; i < _seasonGroups.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            ChoiceChip(
              label: Text(
                '${_seasonGroups[i].label} (${_seasonGroups[i].episodes.length})',
              ),
              selected: _seasonGroups[i].seasonKey == activeSeason.seasonKey,
              onSelected: (selected) {
                if (selected &&
                    _selectedSeasonKey != _seasonGroups[i].seasonKey) {
                  setState(
                    () => _selectedSeasonKey = _seasonGroups[i].seasonKey,
                  );
                }
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildEpisodeRow(
    BuildContext context, {
    required JellyfinMediaItem episode,
    required Map<String, String> authHeaders,
    required BorderRadius borderRadius,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final epThumbUrl = widget.jellyfinService.buildPrimaryImageUrl(
      episode,
      maxWidth: 360,
      maxHeight: null,
    );
    final hasProgress =
        episode.playbackPositionTicks > 0 && episode.runTimeTicks > 0;
    final resolutionLabel = episode.videoResolutionLabel;
    final overview = episode.overview.trim();

    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: borderRadius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _playEpisode(episode),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 112,
                height: 63,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  clipBehavior: Clip.hardEdge,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      JellyfinPosterImage(
                        imageUrl: epThumbUrl,
                        headers: authHeaders,
                        fallbackTitle: episode.displayEpisodeTitle,
                        fallbackIcon: Icons.play_circle_outline_rounded,
                        compactFallback: true,
                        cacheWidth: 112,
                        cacheHeight: 63,
                        clipBehavior: Clip.none,
                      ),
                      Positioned(
                        right: 6,
                        bottom: hasProgress ? 7 : 6,
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.58),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.play_arrow_rounded,
                            size: 14,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      if (hasProgress)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: LinearProgressIndicator(
                            value: episode.progressRatio,
                            minHeight: 3,
                            backgroundColor: Colors.black.withValues(
                              alpha: 0.45,
                            ),
                            color: colors.primary,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      episode.displayEpisodeTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        height: 1.25,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (episode.runTimeTicks > 0)
                          Text(
                            durationToString(episode.duration),
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: colors.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        if (episode.playbackPositionTicks > 0)
                          Text(
                            '看到 ${durationToString(episode.resumePosition)}',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: colors.primary,
                              fontWeight: FontWeight.w600,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          )
                        else if (episode.played)
                          Text(
                            '已看完',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: colors.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        if (resolutionLabel != null &&
                            resolutionLabel.isNotEmpty)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: colors.surfaceContainerHigh,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              resolutionLabel,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        if (episode.hasExternalSubtitle)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: colors.tertiaryContainer,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '外挂字幕',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.onTertiaryContainer,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (overview.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        overview,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PinnedSeasonBarDelegate extends SliverPersistentHeaderDelegate {
  const _PinnedSeasonBarDelegate({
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
  bool shouldRebuild(covariant _PinnedSeasonBarDelegate oldDelegate) {
    return oldDelegate.height != height ||
        oldDelegate.backgroundColor != backgroundColor ||
        oldDelegate.dividerColor != dividerColor ||
        oldDelegate.child != child;
  }
}

class _SeasonGroup {
  const _SeasonGroup({
    required this.seasonKey,
    required this.label,
    required this.episodes,
  });

  final int seasonKey;
  final String label;
  final List<JellyfinMediaItem> episodes;
}
