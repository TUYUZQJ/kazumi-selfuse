import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/bean/widget/empty_state_widget.dart';
import 'package:kazumi/bean/widget/error_widget.dart';
import 'package:kazumi/bean/widget/loading_indicator.dart';
import 'package:kazumi/bean/widget/split_list_row.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/modules/neosekai/neosekai_models.dart';
import 'package:kazumi/pages/neosekai/neosekai_route_args.dart';
import 'package:kazumi/pages/neosekai/widgets/neosekai_cover_image.dart';
import 'package:kazumi/services/neosekai/neosekai_exception.dart';
import 'package:kazumi/services/neosekai/neosekai_service.dart';

/// Work detail page (`/neosekai/work`) displaying full metadata, tags, reading
/// or listening progress, and navigable content units for a NeoSekai work.
class NeoSekaiWorkDetailPage extends StatefulWidget {
  const NeoSekaiWorkDetailPage({
    super.key,
    required this.args,
    required this.service,
  });

  final NeoSekaiWorkRouteArgs args;
  final NeoSekaiService service;

  @override
  State<NeoSekaiWorkDetailPage> createState() => _NeoSekaiWorkDetailPageState();
}

class _NeoSekaiWorkDetailPageState extends State<NeoSekaiWorkDetailPage> {
  NeoSekaiWork? _work;
  List<NeoSekaiUnit> _units = const <NeoSekaiUnit>[];

  bool _loadingDetail = false;
  bool _loadingUnits = false;
  String? _detailError;
  NeoSekaiErrorKind? _detailErrorKind;
  String? _unitsError;
  NeoSekaiErrorKind? _unitsErrorKind;

  bool _descriptionExpanded = false;
  int _fetchGeneration = 0;
  CancelToken? _cancelToken;

  bool get _isLoading => _loadingDetail || _loadingUnits;

  @override
  void initState() {
    super.initState();
    _work = widget.args.initialWork;
    widget.service.progressRevision.addListener(_onProgressChanged);
    unawaited(_loadAll(force: true));
  }

  @override
  void didUpdateWidget(covariant NeoSekaiWorkDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      oldWidget.service.progressRevision.removeListener(_onProgressChanged);
      widget.service.progressRevision.addListener(_onProgressChanged);
    }
    if (oldWidget.args.workId != widget.args.workId) {
      _work = widget.args.initialWork;
      _units = const <NeoSekaiUnit>[];
      _detailError = null;
      _detailErrorKind = null;
      _unitsError = null;
      _unitsErrorKind = null;
      _descriptionExpanded = false;
      unawaited(_loadAll(force: true));
    }
  }

  @override
  void dispose() {
    _cancelActiveRequest();
    widget.service.progressRevision.removeListener(_onProgressChanged);
    super.dispose();
  }

  void _onProgressChanged() {
    if (!mounted) {
      return;
    }
    setState(() {});
  }

  void _cancelActiveRequest() {
    final token = _cancelToken;
    _cancelToken = null;
    if (token != null && !token.isCancelled) {
      token.cancel('Superseded by newer work detail request');
    }
  }

  bool _isCancellationError(Object error) {
    if (error is DioException && error.type == DioExceptionType.cancel) {
      return true;
    }
    if (error is NeoSekaiException &&
        error.cause is DioException &&
        (error.cause as DioException).type == DioExceptionType.cancel) {
      return true;
    }
    return false;
  }

  Future<void> _loadAll({bool force = false}) async {
    if (_isLoading && !force) {
      return;
    }
    _cancelActiveRequest();
    final generation = ++_fetchGeneration;
    final token = CancelToken();
    _cancelToken = token;

    setState(() {
      _loadingDetail = true;
      _loadingUnits = true;
      _detailError = null;
      _detailErrorKind = null;
      _unitsError = null;
      _unitsErrorKind = null;
    });

    final detailFuture = _fetchDetail(generation, token);
    final unitsFuture = _fetchUnits(generation, token);
    await Future.wait<void>(<Future<void>>[detailFuture, unitsFuture]);
  }

  Future<void> _fetchDetail(int generation, CancelToken token) async {
    try {
      final work = await widget.service.fetchWorkDetail(
        widget.args.workId,
        cancelToken: token,
      );
      if (!mounted || generation != _fetchGeneration) {
        return;
      }
      setState(() {
        _work = work;
        _detailError = null;
        _detailErrorKind = null;
        _loadingDetail = false;
      });
    } catch (e) {
      if (!mounted ||
          generation != _fetchGeneration ||
          _isCancellationError(e)) {
        return;
      }
      final kind =
          e is NeoSekaiException ? e.kind : NeoSekaiErrorKind.unknown;
      final message = e is NeoSekaiException
          ? e.message
          : '加载作品详情失败，请检查网络连接后重试';
      setState(() {
        _detailError = message;
        _detailErrorKind = kind;
        _loadingDetail = false;
      });
    }
  }

  Future<void> _fetchUnits(int generation, CancelToken token) async {
    try {
      final units = await widget.service.fetchWorkUnits(
        widget.args.workId,
        cancelToken: token,
      );
      if (!mounted || generation != _fetchGeneration) {
        return;
      }
      setState(() {
        _units = List<NeoSekaiUnit>.unmodifiable(units);
        _unitsError = null;
        _unitsErrorKind = null;
        _loadingUnits = false;
      });
    } catch (e) {
      if (!mounted ||
          generation != _fetchGeneration ||
          _isCancellationError(e)) {
        return;
      }
      final kind =
          e is NeoSekaiException ? e.kind : NeoSekaiErrorKind.unknown;
      final message = e is NeoSekaiException
          ? e.message
          : '加载内容单元列表失败，请检查网络连接后重试';
      setState(() {
        _unitsError = message;
        _unitsErrorKind = kind;
        _loadingUnits = false;
      });
    }
  }

  int _resolveUnitIndex(int? unitId, int fallbackIndex) {
    if (_units.isEmpty) {
      return 0;
    }
    if (unitId != null && unitId > 0) {
      final byId = _units.indexWhere((u) => u.id == unitId);
      if (byId >= 0) {
        return byId;
      }
    }
    return fallbackIndex.clamp(0, _units.length - 1);
  }

  ({int unitIndex, NeoSekaiAsmrProgress progress})? _latestAsmrProgress(
    int workId,
  ) {
    int? bestUnitIndex;
    NeoSekaiAsmrProgress? best;
    for (var i = 0; i < _units.length; i++) {
      final prog = widget.service.getAsmrProgress(workId, _units[i].id);
      if (prog != null &&
          (best == null || prog.updatedAtMs > best.updatedAtMs)) {
        best = prog;
        bestUnitIndex = i;
      }
    }
    if (best != null && bestUnitIndex != null) {
      return (unitIndex: bestUnitIndex, progress: best);
    }
    return null;
  }

  Future<void> _openUnit(
    NeoSekaiWork work,
    int unitIndex, {
    bool startFromBeginning = false,
    int? initialItemIndex,
  }) async {
    if (_units.isEmpty) {
      return;
    }
    final safeIndex = unitIndex.clamp(0, _units.length - 1);
    switch (work.contentType) {
      case NeoSekaiContentType.manga:
      case NeoSekaiContentType.unknown:
        await context.pushNamed(
          '/neosekai/manga-reader',
          arguments: NeoSekaiMangaReaderRouteArgs(
            work: work,
            units: _units,
            initialUnitIndex: safeIndex,
            startFromBeginning: startFromBeginning,
          ),
        );
      case NeoSekaiContentType.novel:
        await context.pushNamed(
          '/neosekai/novel-reader',
          arguments: NeoSekaiNovelReaderRouteArgs(
            work: work,
            units: _units,
            initialUnitIndex: safeIndex,
            startFromBeginning: startFromBeginning,
          ),
        );
      case NeoSekaiContentType.asmr:
        final saved = startFromBeginning
            ? null
            : widget.service.getAsmrProgress(work.id, _units[safeIndex].id);
        await context.pushNamed(
          '/neosekai/asmr-player',
          arguments: NeoSekaiAsmrPlayerRouteArgs(
            work: work,
            units: _units,
            initialUnitIndex: safeIndex,
            initialItemIndex: initialItemIndex ?? saved?.itemIndex ?? 0,
          ),
        );
    }
    if (mounted) {
      setState(() {});
    }
  }

  void _openTagFilter(int tagId, String tagName) {
    unawaited(
      context.pushNamed(
        '/neosekai/',
        arguments: NeoSekaiBrowseRouteArgs(
          initialFilter: NeoSekaiWorksFilter(
            tagId: tagId,
            tagName: tagName,
          ),
        ),
      ),
    );
  }

  void _copyCode(String value) {
    unawaited(Clipboard.setData(ClipboardData(text: value)));
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        content: Text('已复制编号：$value'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  static IconData _fallbackIconFor(NeoSekaiContentType contentType) {
    switch (contentType) {
      case NeoSekaiContentType.manga:
        return Icons.menu_book_outlined;
      case NeoSekaiContentType.novel:
        return Icons.auto_stories_outlined;
      case NeoSekaiContentType.asmr:
        return Icons.headphones_outlined;
      case NeoSekaiContentType.unknown:
        return Icons.menu_book_outlined;
    }
  }

  static String _errorTitleFor(NeoSekaiErrorKind? kind) {
    switch (kind) {
      case NeoSekaiErrorKind.notFound404:
        return '作品不存在或已被删除';
      case NeoSekaiErrorKind.blocked403:
        return '访问受限（HTTP 403）';
      case NeoSekaiErrorKind.timeout:
        return '请求超时';
      case NeoSekaiErrorKind.network:
        return '网络连接失败';
      case NeoSekaiErrorKind.rateLimited:
        return '请求过于频繁';
      default:
        return '作品加载失败';
    }
  }

  static IconData _errorIconFor(NeoSekaiErrorKind? kind) {
    switch (kind) {
      case NeoSekaiErrorKind.notFound404:
        return Icons.delete_outline_rounded;
      case NeoSekaiErrorKind.blocked403:
        return Icons.shield_outlined;
      case NeoSekaiErrorKind.timeout:
        return Icons.timer_off_outlined;
      case NeoSekaiErrorKind.network:
        return Icons.wifi_off_rounded;
      default:
        return Icons.cloud_off_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final titleText = _work?.title.trim() ?? '';
    return Scaffold(
      appBar: SysAppBar(
        title: Text(
          titleText.isEmpty ? '作品详情' : titleText,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            tooltip: '刷新详情',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _isLoading ? null : () => _loadAll(force: true),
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

    if (_detailErrorKind == NeoSekaiErrorKind.notFound404) {
      return GeneralErrorWidget(
        title: '作品不存在或已被删除',
        errMsg: _detailError ?? '该作品可能已被移除或下架（HTTP 404）',
        icon: Icons.delete_outline_rounded,
        onRetry: () => _loadAll(force: true),
      );
    }

    final work = _work;
    if (work == null) {
      if (_loadingDetail) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const LoadingIndicator(),
              const SizedBox(height: 16),
              Text(
                '正在加载作品详情…',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        );
      }

      final errorMsg = _detailError ?? _unitsError ?? '无法加载该作品信息';
      final errorKind = _detailErrorKind ?? _unitsErrorKind;
      return GeneralErrorWidget(
        title: _errorTitleFor(errorKind),
        errMsg: errorMsg,
        icon: _errorIconFor(errorKind),
        onRetry: () => _loadAll(force: true),
        actions: [
          if (errorKind == NeoSekaiErrorKind.blocked403 ||
              errorKind == NeoSekaiErrorKind.network ||
              errorKind == NeoSekaiErrorKind.timeout)
            StateActionButton.tonal(
              text: '源设置',
              icon: Icons.settings_outlined,
              onPressed: () => context.pushNamed('/settings/neosekai'),
            ),
        ],
      );
    }

    final bottomInset = 28.0 + MediaQuery.paddingOf(context).bottom;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 600;
        final baseInset = isWide ? 24.0 : 14.0;
        final contentWidth = (constraints.maxWidth - baseInset * 2).clamp(
          0.0,
          1040.0,
        );
        final horizontalInset = (constraints.maxWidth - contentWidth) / 2;

        return RefreshIndicator(
          onRefresh: () => _loadAll(force: true),
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  horizontalInset,
                  isWide ? 16 : 12,
                  horizontalInset,
                  12,
                ),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 12,
                    children: [
                      if (_detailError != null)
                        _buildErrorBanner(
                          context,
                          message: _detailError!,
                          onRetry: () => _loadAll(force: true),
                        ),
                      _buildHeroCard(context, work: work, isWide: isWide),
                      if (work.description.trim().isNotEmpty)
                        _buildDescriptionCard(context, work.description.trim()),
                      if (work.tags.isNotEmpty || work.tagHighlights.isNotEmpty)
                        _buildTagsCard(context, work),
                    ],
                  ),
                ),
              ),
              ..._buildUnitsSlivers(
                context,
                work: work,
                horizontalInset: horizontalInset,
                bottomInset: bottomInset,
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildHeroCard(
    BuildContext context, {
    required NeoSekaiWork work,
    required bool isWide,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final coverWidth = isWide ? 156.0 : 112.0;
    final coverHeight = coverWidth * 1.5;
    final dpr = MediaQuery.devicePixelRatioOf(context);

    final coverWidget = SizedBox(
      width: coverWidth,
      height: coverHeight,
      child: NeoSekaiCoverImage(
        image: work.cover,
        preferredStyle: NeoSekaiImageStyle.medium,
        width: coverWidth,
        height: coverHeight,
        memCacheWidth: (coverWidth * dpr).round(),
        memCacheHeight: (coverHeight * dpr).round(),
        borderRadius: BorderRadius.circular(12),
        fallbackIcon: _fallbackIconFor(work.contentType),
      ),
    );

    final originalTitle = _resolveOriginalTitle(work);
    final visibleAliases = _resolveAliases(work, originalTitle);
    final statsPills = _buildStatsItems(work);

    final metadataColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        Text(
          work.title.trim().isEmpty ? '未命名作品' : work.title.trim(),
          style: (isWide
                  ? theme.textTheme.headlineSmall
                  : theme.textTheme.titleMedium)
              ?.copyWith(
            fontWeight: FontWeight.w700,
            height: 1.25,
          ),
        ),
        if (originalTitle != null)
          Text(
            originalTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        if (visibleAliases.isNotEmpty)
          Text(
            '别名：${visibleAliases.join(' / ')}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        _buildMetaBadges(context, work),
        if (work.creators.isNotEmpty) _buildCreatorsWrap(context, work.creators),
        if (isWide && statsPills.isNotEmpty) _buildStatsStrip(context, statsPills),
        if (isWide) _buildPrimaryActionBar(context, work),
      ],
    );

    return TonalCard(
      padding: EdgeInsets.all(isWide ? 18 : 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              coverWidget,
              SizedBox(width: isWide ? 20 : 14),
              Expanded(child: metadataColumn),
            ],
          ),
          if (!isWide && statsPills.isNotEmpty)
            _buildStatsStrip(context, statsPills),
          if (!isWide) _buildPrimaryActionBar(context, work),
        ],
      ),
    );
  }

  String? _resolveOriginalTitle(NeoSekaiWork work) {
    final mainTitle = work.title.trim();
    for (final entry in work.titles) {
      final candidate = entry.text.trim();
      if (entry.original && candidate.isNotEmpty && candidate != mainTitle) {
        return candidate;
      }
    }
    for (final entry in work.titles) {
      final candidate = entry.text.trim();
      if (candidate.isNotEmpty && candidate != mainTitle) {
        return candidate;
      }
    }
    return null;
  }

  List<String> _resolveAliases(NeoSekaiWork work, String? originalTitle) {
    final mainTitle = work.title.trim();
    final seen = <String>{
      if (mainTitle.isNotEmpty) mainTitle,
      if (originalTitle != null && originalTitle.isNotEmpty) originalTitle,
    };
    final result = <String>[];
    for (final alias in work.aliases) {
      final trimmed = alias.trim();
      if (trimmed.isNotEmpty && seen.add(trimmed)) {
        result.add(trimmed);
      }
    }
    return result;
  }

  Widget _buildMetaBadges(BuildContext context, NeoSekaiWork work) {
    final colors = Theme.of(context).colorScheme;
    final categoryName = work.category?.name.trim() ?? '';
    final languageLabel = work.languageLabel.trim();
    final translationLabel = _formatTranslationStatus(work.translationStatus);
    final ratingRaw = work.rating?.trim() ?? '';
    final isR18 = ratingRaw.toLowerCase() == 'r18';
    final releaseDate = _formatReleaseDate(work);

    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        _DetailBadge(
          label: work.contentType.label,
          backgroundColor: colors.primaryContainer,
          foregroundColor: colors.onPrimaryContainer,
        ),
        if (categoryName.isNotEmpty && categoryName != work.contentType.label)
          _DetailBadge(
            label: categoryName,
            backgroundColor: colors.secondaryContainer,
            foregroundColor: colors.onSecondaryContainer,
          ),
        if (ratingRaw.isNotEmpty)
          _DetailBadge(
            label: ratingRaw.toUpperCase(),
            backgroundColor:
                isR18 ? colors.errorContainer : colors.surfaceContainerHighest,
            foregroundColor:
                isR18 ? colors.onErrorContainer : colors.onSurfaceVariant,
          ),
        if (languageLabel.isNotEmpty)
          _DetailBadge(
            label: translationLabel.isNotEmpty
                ? '$languageLabel · $translationLabel'
                : languageLabel,
          )
        else if (translationLabel.isNotEmpty)
          _DetailBadge(label: translationLabel),
        if (releaseDate.isNotEmpty)
          _DetailBadge(
            label: releaseDate,
            icon: Icons.calendar_today_outlined,
          ),
        for (final code in work.codes)
          if (code.value.trim().isNotEmpty)
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => _copyCode(code.value.trim()),
              child: _DetailBadge(
                label: code.value.trim(),
                icon: Icons.tag_rounded,
                backgroundColor: colors.tertiaryContainer,
                foregroundColor: colors.onTertiaryContainer,
              ),
            ),
      ],
    );
  }

  Widget _buildCreatorsWrap(
    BuildContext context,
    List<NeoSekaiCreator> creators,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final creator in creators)
          if (creator.name.trim().isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: colors.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _iconForCreatorRoles(creator.roles),
                    size: 13,
                    color: colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      _formatCreatorDisplay(creator),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSurface,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
  }

  List<_StatItem> _buildStatsItems(NeoSekaiWork work) {
    final items = <_StatItem>[];
    final stats = work.stats;

    if (stats?.score != null && stats!.score! > 0) {
      final scoreStr = stats.score!.toStringAsFixed(1);
      final countSuffix = stats.scoreCount > 0 ? ' (${stats.scoreCount})' : '';
      items.add(
        _StatItem(
          icon: Icons.star_rounded,
          label: '$scoreStr$countSuffix',
        ),
      );
    }

    if (stats != null && stats.views > 0) {
      items.add(
        _StatItem(
          icon: Icons.visibility_outlined,
          label: '${_formatCompactCount(stats.views)} 浏览',
        ),
      );
    }

    if (stats != null && stats.favorites > 0) {
      items.add(
        _StatItem(
          icon: Icons.bookmark_border_rounded,
          label: '${_formatCompactCount(stats.favorites)} 收藏',
        ),
      );
    }

    if (stats != null && stats.likes > 0) {
      items.add(
        _StatItem(
          icon: Icons.thumb_up_outlined,
          label: '${_formatCompactCount(stats.likes)} 赞',
        ),
      );
    }

    if (stats?.plays != null && stats!.plays! > 0) {
      items.add(
        _StatItem(
          icon: Icons.play_circle_outline_rounded,
          label: '${_formatCompactCount(stats.plays!)} 播放',
        ),
      );
    }

    switch (work.contentType) {
      case NeoSekaiContentType.manga:
        final pages = work.itemCounts['page'] ?? work.itemCount;
        if (pages > 0) {
          items.add(
            _StatItem(icon: Icons.collections_outlined, label: '$pages 页'),
          );
        }
      case NeoSekaiContentType.novel:
        final chapters = work.itemCounts['chapter'] ?? work.itemCount;
        if (chapters > 0) {
          items.add(
            _StatItem(icon: Icons.article_outlined, label: '$chapters 章'),
          );
        }
      case NeoSekaiContentType.asmr:
        final tracks = work.itemCounts['track'] ?? work.itemCount;
        if (tracks > 0) {
          items.add(
            _StatItem(icon: Icons.audiotrack_outlined, label: '$tracks 轨'),
          );
        }
      case NeoSekaiContentType.unknown:
        if (work.itemCount > 0) {
          items.add(
            _StatItem(
              icon: Icons.layers_outlined,
              label: '${work.itemCount} 项',
            ),
          );
        }
    }

    final words = work.wordCount;
    if (words != null && words > 0) {
      items.add(
        _StatItem(
          icon: Icons.text_fields_rounded,
          label: _formatWordCount(words),
        ),
      );
    }

    final duration = work.formattedDuration;
    if (duration.isNotEmpty) {
      items.add(
        _StatItem(icon: Icons.schedule_rounded, label: duration),
      );
    }

    final size = work.formattedSize;
    if (size.isNotEmpty) {
      items.add(
        _StatItem(icon: Icons.sd_storage_outlined, label: size),
      );
    }

    return items;
  }

  Widget _buildStatsStrip(BuildContext context, List<_StatItem> items) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Wrap(
      spacing: 12,
      runSpacing: 6,
      children: [
        for (final stat in items)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(stat.icon, size: 14, color: colors.onSurfaceVariant),
              const SizedBox(width: 4),
              Text(
                stat.label,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
      ],
    );
  }

  Widget _buildPrimaryActionBar(BuildContext context, NeoSekaiWork work) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final hasUnits = _units.isNotEmpty;

    String primaryLabel;
    IconData primaryIcon;
    VoidCallback? onPrimaryPressed;
    String? secondaryLabel;
    VoidCallback? onSecondaryPressed;

    switch (work.contentType) {
      case NeoSekaiContentType.manga:
      case NeoSekaiContentType.unknown:
        final progress = widget.service.getMangaProgress(work.id);
        primaryIcon = Icons.menu_book_rounded;
        if (progress != null) {
          primaryLabel = '继续阅读 · 第 ${progress.pageIndex + 1} 页';
          secondaryLabel = '从头阅读';
          if (hasUnits) {
            final targetIndex = _resolveUnitIndex(
              progress.unitId,
              progress.unitIndex,
            );
            onPrimaryPressed = () => _openUnit(work, targetIndex);
            onSecondaryPressed =
                () => _openUnit(work, 0, startFromBeginning: true);
          }
        } else {
          primaryLabel = '开始阅读';
          if (hasUnits) {
            onPrimaryPressed = () => _openUnit(work, 0);
          }
        }
      case NeoSekaiContentType.novel:
        final progress = widget.service.getNovelProgress(work.id);
        primaryIcon = Icons.auto_stories_rounded;
        if (progress != null) {
          primaryLabel = '继续阅读';
          secondaryLabel = '从头阅读';
          if (hasUnits) {
            final targetIndex = _resolveUnitIndex(
              progress.unitId,
              progress.unitIndex,
            );
            onPrimaryPressed = () => _openUnit(work, targetIndex);
            onSecondaryPressed =
                () => _openUnit(work, 0, startFromBeginning: true);
          }
        } else {
          primaryLabel = '开始阅读';
          if (hasUnits) {
            onPrimaryPressed = () => _openUnit(work, 0);
          }
        }
      case NeoSekaiContentType.asmr:
        final progressEntry = _latestAsmrProgress(work.id);
        primaryIcon = Icons.play_arrow_rounded;
        if (progressEntry != null) {
          primaryLabel = '继续播放';
          secondaryLabel = '从头播放';
          if (hasUnits) {
            onPrimaryPressed = () => _openUnit(
                  work,
                  progressEntry.unitIndex,
                  initialItemIndex: progressEntry.progress.itemIndex,
                );
            onSecondaryPressed = () => _openUnit(
                  work,
                  0,
                  startFromBeginning: true,
                  initialItemIndex: 0,
                );
          }
        } else {
          primaryLabel = '开始播放';
          if (hasUnits) {
            onPrimaryPressed = () => _openUnit(work, 0);
          }
        }
    }

    if (!hasUnits) {
      primaryLabel = _loadingUnits ? '正在加载章节…' : '暂无可读内容';
    }

    final viewer = work.viewer;
    final showBlockWarning = viewer != null && !viewer.canRead;
    final blockReason =
        viewer?.readBlockReason?.trim().isNotEmpty == true
            ? viewer!.readBlockReason!.trim()
            : '该作品可能需要登录或解锁';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.icon(
              onPressed: onPrimaryPressed,
              icon: !hasUnits && _loadingUnits
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colors.onSurfaceVariant,
                      ),
                    )
                  : Icon(primaryIcon, size: 19),
              label: Text(
                primaryLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (secondaryLabel != null)
              FilledButton.tonalIcon(
                onPressed: onSecondaryPressed,
                icon: const Icon(Icons.replay_rounded, size: 18),
                label: Text(secondaryLabel),
              ),
          ],
        ),
        if (showBlockWarning)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: colors.errorContainer.withValues(alpha: 0.75),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.lock_outline_rounded,
                  size: 15,
                  color: colors.onErrorContainer,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    blockReason,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.onErrorContainer,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildDescriptionCard(BuildContext context, String description) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isLong = description.length > 140 ||
        '\n'.allMatches(description).length >= 3;

    return TonalCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '简介',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (isLong)
                TextButton(
                  onPressed: () => setState(
                    () => _descriptionExpanded = !_descriptionExpanded,
                  ),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  child: Text(_descriptionExpanded ? '收起' : '展开全部'),
                ),
            ],
          ),
          GestureDetector(
            onTap: isLong
                ? () => setState(
                      () => _descriptionExpanded = !_descriptionExpanded,
                    )
                : null,
            child: Text(
              description,
              maxLines: !isLong || _descriptionExpanded ? null : 4,
              overflow: !isLong || _descriptionExpanded
                  ? TextOverflow.visible
                  : TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTagsCard(BuildContext context, NeoSekaiWork work) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final nonEmptyGroups = work.tags
        .where((group) => group.entries.isNotEmpty)
        .toList(growable: false);

    return TonalCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          Text(
            '标签',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          if (nonEmptyGroups.isNotEmpty)
            for (final group in nonEmptyGroups)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 6,
                children: [
                  Text(
                    _resolveNamespaceLabel(group),
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final entry in group.entries)
                        if (entry.name.trim().isNotEmpty)
                          if (entry.kind.toLowerCase() == 'tag' && entry.id > 0)
                            ActionChip(
                              label: Text(entry.name.trim()),
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              onPressed: () => _openTagFilter(
                                entry.id,
                                entry.name.trim(),
                              ),
                            )
                          else
                            Chip(
                              label: Text(entry.name.trim()),
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              backgroundColor: colors.surfaceContainerHigh,
                            ),
                    ],
                  ),
                ],
              )
          else
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final tag in work.tagHighlights)
                  if (tag.name.trim().isNotEmpty)
                    ActionChip(
                      label: Text(tag.name.trim()),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      onPressed: tag.id > 0
                          ? () => _openTagFilter(tag.id, tag.name.trim())
                          : null,
                    ),
              ],
            ),
        ],
      ),
    );
  }

  List<Widget> _buildUnitsSlivers(
    BuildContext context, {
    required NeoSekaiWork work,
    required double horizontalInset,
    required double bottomInset,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final sectionTitle = _unitsSectionTitle(work.contentType);
    final unitCountLabel = _unitsCountLabel(work.contentType, _units.length);

    if (_loadingUnits && _units.isEmpty) {
      return [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            horizontalInset,
            8,
            horizontalInset,
            bottomInset,
          ),
          sliver: SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const LoadingIndicator(size: 32),
                  const SizedBox(height: 12),
                  Text(
                    '正在加载$sectionTitle…',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ];
    }

    if (_unitsError != null && _units.isEmpty) {
      return [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            horizontalInset,
            8,
            horizontalInset,
            bottomInset,
          ),
          sliver: SliverToBoxAdapter(
            child: GeneralErrorWidget(
              compact: true,
              title: '$sectionTitle加载失败',
              errMsg: _unitsError!,
              icon: _errorIconFor(_unitsErrorKind),
              onRetry: () => _loadAll(force: true),
            ),
          ),
        ),
      ];
    }

    if (_units.isEmpty) {
      return [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            horizontalInset,
            8,
            horizontalInset,
            bottomInset,
          ),
          sliver: SliverToBoxAdapter(
            child: GeneralEmptyState(
              compact: true,
              icon: _fallbackIconFor(work.contentType),
              title: '该作品暂无可用的内容单元',
              actions: [
                StateActionButton.tonal(
                  text: '刷新',
                  icon: Icons.refresh_rounded,
                  onPressed: () => _loadAll(force: true),
                ),
              ],
            ),
          ),
        ),
      ];
    }

    final mangaProgress = work.contentType == NeoSekaiContentType.manga ||
            work.contentType == NeoSekaiContentType.unknown
        ? widget.service.getMangaProgress(work.id)
        : null;
    final novelProgress = work.contentType == NeoSekaiContentType.novel
        ? widget.service.getNovelProgress(work.id)
        : null;

    return [
      if (_unitsError != null)
        SliverPadding(
          padding: EdgeInsets.fromLTRB(horizontalInset, 0, horizontalInset, 8),
          sliver: SliverToBoxAdapter(
            child: _buildErrorBanner(
              context,
              message: _unitsError!,
              onRetry: () => _loadAll(force: true),
            ),
          ),
        ),
      SliverPadding(
        padding: EdgeInsets.fromLTRB(
          horizontalInset + 4,
          4,
          horizontalInset + 4,
          8,
        ),
        sliver: SliverToBoxAdapter(
          child: Row(
            children: [
              Expanded(
                child: Text(
                  sectionTitle,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                unitCountLabel,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
      SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: horizontalInset),
        sliver: SliverList.builder(
          itemCount: _units.length,
          itemBuilder: (context, index) {
            final unit = _units[index];
            return Padding(
              padding: EdgeInsets.only(top: index == 0 ? 0 : splitListRowGap),
              child: _buildUnitRow(
                context,
                work: work,
                unit: unit,
                index: index,
                mangaProgress: mangaProgress,
                novelProgress: novelProgress,
                borderRadius: splitListRowRadius(
                  first: index == 0,
                  last: index == _units.length - 1,
                ),
              ),
            );
          },
        ),
      ),
      SliverToBoxAdapter(child: SizedBox(height: bottomInset)),
    ];
  }

  Widget _buildUnitRow(
    BuildContext context, {
    required NeoSekaiWork work,
    required NeoSekaiUnit unit,
    required int index,
    required NeoSekaiMangaProgress? mangaProgress,
    required NeoSekaiNovelProgress? novelProgress,
    required BorderRadius borderRadius,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final unitTitle = unit.title.trim().isNotEmpty
        ? unit.title.trim()
        : _defaultUnitTitle(work.contentType, index);

    final metaParts = <String>[];
    if (unit.itemCount > 0) {
      metaParts.add(_formatUnitItemCount(work.contentType, unit.itemCount));
    }
    if (unit.formattedDuration.isNotEmpty) {
      metaParts.add(unit.formattedDuration);
    }
    if (unit.wordCount != null && unit.wordCount! > 0) {
      metaParts.add(_formatWordCount(unit.wordCount!));
    }
    if (unit.preview) {
      metaParts.add(
        work.contentType == NeoSekaiContentType.asmr ? '试听' : '试看',
      );
    }

    double? progressRatio;
    String? progressLabel;
    if (mangaProgress != null && mangaProgress.unitId == unit.id) {
      final total = mangaProgress.totalPages > 0
          ? mangaProgress.totalPages
          : unit.itemCount;
      final currentPage = mangaProgress.pageIndex + 1;
      if (total > 0) {
        progressRatio = (currentPage / total).clamp(0.0, 1.0);
        progressLabel = '已读 ${math.min(currentPage, total)}/$total 页';
      } else {
        progressLabel = '已读至第 $currentPage 页';
      }
    } else if (novelProgress != null && novelProgress.unitId == unit.id) {
      progressLabel = '上次读到 · 第 ${novelProgress.itemIndex + 1} 节';
    } else if (work.contentType == NeoSekaiContentType.asmr) {
      final asmrProg = widget.service.getAsmrProgress(work.id, unit.id);
      if (asmrProg != null) {
        final posStr = formatNeoSekaiDuration(asmrProg.positionMs / 1000.0);
        final durStr = formatNeoSekaiDuration(asmrProg.durationMs / 1000.0);
        if (asmrProg.durationMs > 0) {
          progressRatio =
              (asmrProg.positionMs / asmrProg.durationMs).clamp(0.0, 1.0);
        }
        progressLabel = <String>[
          '第 ${asmrProg.itemIndex + 1} 轨',
          if (posStr.isNotEmpty && durStr.isNotEmpty)
            '$posStr / $durStr'
          else if (posStr.isNotEmpty)
            posStr,
        ].join(' · ');
      }
    }

    final dpr = MediaQuery.devicePixelRatioOf(context);
    final Widget leading;
    if (unit.cover != null) {
      leading = SizedBox(
        width: 46,
        height: 62,
        child: NeoSekaiCoverImage(
          image: unit.cover,
          preferredStyle: NeoSekaiImageStyle.thumb,
          width: 46,
          height: 62,
          memCacheWidth: (46 * dpr).round(),
          memCacheHeight: (62 * dpr).round(),
          borderRadius: BorderRadius.circular(8),
          fallbackIcon: _fallbackIconFor(work.contentType),
        ),
      );
    } else {
      leading = Container(
        width: 40,
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: progressLabel != null
              ? colors.primaryContainer
              : colors.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          '${index + 1}',
          style: theme.textTheme.labelLarge?.copyWith(
            color: progressLabel != null
                ? colors.onPrimaryContainer
                : colors.onSurfaceVariant,
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      );
    }

    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: borderRadius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openUnit(work, index),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              leading,
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    Text(
                      unitTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: colors.onSurface,
                      ),
                    ),
                    if (metaParts.isNotEmpty)
                      Text(
                        metaParts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    if (progressRatio != null && progressRatio > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Row(
                          children: [
                            Expanded(
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: LinearProgressIndicator(
                                  value: progressRatio,
                                  minHeight: 4,
                                  backgroundColor:
                                      colors.surfaceContainerHighest,
                                ),
                              ),
                            ),
                            if (progressLabel != null) ...[
                              const SizedBox(width: 8),
                              Text(
                                progressLabel,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colors.primary,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      )
                    else if (progressLabel != null)
                      Text(
                        progressLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colors.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                work.contentType == NeoSekaiContentType.asmr
                    ? Icons.play_circle_outline_rounded
                    : Icons.chevron_right_rounded,
                size: 22,
                color: colors.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildErrorBanner(
    BuildContext context, {
    required String message,
    required VoidCallback onRetry,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: colors.errorContainer,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Row(
          children: [
            Icon(
              Icons.warning_amber_rounded,
              size: 20,
              color: colors.onErrorContainer,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onErrorContainer,
                ),
              ),
            ),
            TextButton(
              onPressed: _isLoading ? null : onRetry,
              style: TextButton.styleFrom(
                foregroundColor: colors.onErrorContainer,
              ),
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }

  static String _formatTranslationStatus(String? raw) {
    final normalized = raw?.trim().toLowerCase() ?? '';
    switch (normalized) {
      case '':
        return '';
      case 'original':
        return '原作';
      case 'translated':
        return '已汉化';
      case 'official':
        return '官方中文';
      case 'machine':
        return '机翻';
      case 'raw':
        return '生肉';
      case 'partial':
        return '部分翻译';
      default:
        return raw!.trim();
    }
  }

  static String _formatReleaseDate(NeoSekaiWork work) {
    final released = work.releasedOn?.trim() ?? '';
    if (released.isNotEmpty) {
      return released;
    }
    final dt = work.publishedAt;
    if (dt == null) {
      return '';
    }
    final local = dt.toLocal();
    final y = local.year.toString().padLeft(4, '0');
    final m = local.month.toString().padLeft(2, '0');
    final d = local.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  static IconData _iconForCreatorRoles(List<String> roles) {
    final lower = roles.map((r) => r.trim().toLowerCase()).toSet();
    if (lower.contains('cv') ||
        lower.contains('voice') ||
        lower.contains('va')) {
      return Icons.mic_none_rounded;
    }
    if (lower.contains('circle') || lower.contains('group')) {
      return Icons.groups_outlined;
    }
    return Icons.person_outline_rounded;
  }

  static String _formatCreatorDisplay(NeoSekaiCreator creator) {
    final name = creator.name.trim();
    if (creator.roles.isEmpty) {
      return name;
    }
    final labels = creator.roles
        .map(_translateRole)
        .where((r) => r.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (labels.isEmpty) {
      return name;
    }
    return '${labels.join('/')}：$name';
  }

  static String _translateRole(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'author':
        return '作者';
      case 'artist':
      case 'illustrator':
        return '画师';
      case 'circle':
      case 'group':
        return '社团';
      case 'cv':
      case 'voice':
      case 'va':
        return '声优';
      case 'translator':
        return '翻译';
      case 'scenario':
      case 'writer':
        return '剧本';
      default:
        return raw.trim();
    }
  }

  static String _resolveNamespaceLabel(NeoSekaiTagGroup group) {
    if (group.namespaceName.trim().isNotEmpty) {
      return group.namespaceName.trim();
    }
    switch (group.namespaceCode.trim().toLowerCase()) {
      case 'parody':
        return '原作';
      case 'character':
        return '角色';
      case 'female':
        return '女性';
      case 'male':
        return '男性';
      case 'genre':
      case 'theme':
        return '类型';
      case 'group':
      case 'circle':
        return '社团';
      case 'artist':
      case 'author':
        return '作者';
      case 'cv':
      case 'voice':
        return '声优';
      case 'misc':
      case 'other':
        return '其他';
      default:
        return group.namespaceCode.trim().isNotEmpty
            ? group.namespaceCode.trim()
            : '其他';
    }
  }

  static String _unitsSectionTitle(NeoSekaiContentType type) {
    switch (type) {
      case NeoSekaiContentType.manga:
        return '章节 / 卷';
      case NeoSekaiContentType.novel:
        return '章节 / 卷';
      case NeoSekaiContentType.asmr:
        return '音轨组';
      case NeoSekaiContentType.unknown:
        return '内容列表';
    }
  }

  static String _unitsCountLabel(NeoSekaiContentType type, int count) {
    switch (type) {
      case NeoSekaiContentType.manga:
        return '共 $count 话';
      case NeoSekaiContentType.novel:
        return '共 $count 卷';
      case NeoSekaiContentType.asmr:
        return '共 $count 组';
      case NeoSekaiContentType.unknown:
        return '共 $count 项';
    }
  }

  static String _defaultUnitTitle(NeoSekaiContentType type, int index) {
    final number = index + 1;
    switch (type) {
      case NeoSekaiContentType.manga:
        return '第 $number 话';
      case NeoSekaiContentType.novel:
        return '第 $number 卷';
      case NeoSekaiContentType.asmr:
        return '音轨组 $number';
      case NeoSekaiContentType.unknown:
        return '第 $number 项';
    }
  }

  static String _formatUnitItemCount(NeoSekaiContentType type, int count) {
    switch (type) {
      case NeoSekaiContentType.manga:
        return '$count 页';
      case NeoSekaiContentType.novel:
        return '$count 章';
      case NeoSekaiContentType.asmr:
        return '$count 轨';
      case NeoSekaiContentType.unknown:
        return '$count 项';
    }
  }

  static String _formatCompactCount(int value) {
    if (value >= 10000) {
      return '${(value / 10000).toStringAsFixed(1)} 万';
    }
    return '$value';
  }

  static String _formatWordCount(int words) {
    if (words >= 10000) {
      return '${(words / 10000).toStringAsFixed(1)} 万字';
    }
    return '$words 字';
  }
}

class _DetailBadge extends StatelessWidget {
  const _DetailBadge({
    required this.label,
    this.icon,
    this.backgroundColor,
    this.foregroundColor,
  });

  final String label;
  final IconData? icon;
  final Color? backgroundColor;
  final Color? foregroundColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final fg = foregroundColor ?? colors.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: backgroundColor ?? colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: fg),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: fg,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StatItem {
  const _StatItem({required this.icon, required this.label});

  final IconData icon;
  final String label;
}
