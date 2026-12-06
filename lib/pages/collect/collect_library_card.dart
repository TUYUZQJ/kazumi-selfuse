part of 'collect_library_view.dart';

class _CollectPosterCard extends StatelessWidget {
  const _CollectPosterCard({
    super.key,
    required this.entry,
    required this.width,
    required this.showRating,
    required this.showStatus,
    required this.onOpen,
    required this.onChangeType,
  });

  final CollectedBangumi entry;
  final double width;
  final bool showRating;
  final bool showStatus;
  final VoidCallback onOpen;
  final ValueChanged<CollectType>? onChangeType;

  static const _coverRatio = 0.65;
  static const _compactActionSize = 36.0;
  static bool _isCompact(double width) => width < 160;
  static double _titleHeight(TextScaler scaler, {bool compact = false}) =>
      (scaler.scale(compact ? 13 : 14) * 2.7).ceilToDouble();
  static double _detailsHeight(TextScaler scaler) =>
      (scaler.scale(12) * 1.4).ceilToDouble();
  static double _statusHeight(TextScaler scaler) =>
      (scaler.scale(11) * 1.4).ceilToDouble();
  static bool _stackCompactActions(double width, TextScaler scaler,
          {required bool showRating, required bool showStatus}) =>
      (showRating && scaler.scale(12) * 2.5 > width - 48) ||
      (showStatus && scaler.scale(11) * 2 > width - 48);
  static double _compactActionsHeight(double width, TextScaler scaler,
      {required bool showRating, required bool showStatus}) {
    final detailsHeight = (showRating ? _detailsHeight(scaler) : 0.0) +
        (showStatus ? _statusHeight(scaler) : 0.0) +
        (showRating && showStatus ? 2.0 : 0.0);
    return _stackCompactActions(width, scaler,
            showRating: showRating, showStatus: showStatus)
        ? detailsHeight + _compactActionSize
        : detailsHeight.clamp(_compactActionSize, double.infinity);
  }

  static double extent(double width, TextScaler scaler,
      {required bool showRating, required bool showStatus}) {
    final footerHeight = _isCompact(width)
        ? 10 +
            _titleHeight(scaler, compact: true) +
            _compactActionsHeight(width, scaler,
                showRating: showRating, showStatus: showStatus)
        : 16 +
            (_titleHeight(scaler) +
                    (showRating || showStatus ? 4 + _detailsHeight(scaler) : 0))
                .clamp(48.0, double.infinity);
    return width / _coverRatio + footerHeight;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final scaler = MediaQuery.textScalerOf(context);
    final item = entry.bangumiItem;
    final title = CollectLibraryQuery.titleOf(entry);
    final year = DateTime.tryParse(item.airDate)?.year;
    final type = CollectType.fromValue(entry.type);
    final hasRating = showRating && item.ratingScore > 0;
    final showDetails = showStatus || showRating;
    final compact = _isCompact(width);

    Widget detailLine(String value, {bool status = false}) => SizedBox(
          height: status ? _statusHeight(scaler) : _detailsHeight(scaler),
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: status ? 11 : 12,
              height: 1.4,
              color: colors.onSurfaceVariant,
            ),
          ),
        );

    final titleBlock = ExcludeSemantics(
      child: SizedBox(
        height: _titleHeight(scaler, compact: compact),
        child: Text(
          title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodyMedium?.copyWith(
            fontSize: compact ? 13 : 14,
            height: 1.35,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
    final detailsBlock = ExcludeSemantics(
      child: compact
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (showRating)
                  detailLine(
                      hasRating ? item.ratingScore.toStringAsFixed(1) : ''),
                if (showStatus) ...[
                  if (showRating) const SizedBox(height: 2),
                  detailLine(type.label, status: true),
                ],
              ],
            )
          : detailLine([
              if (hasRating) '${item.ratingScore.toStringAsFixed(1)} 分',
              if (showStatus) type.label,
            ].join(' · ')),
    );
    final menu = _CollectEntryMenu(
      entry: entry,
      onChanged: onChangeType,
      compact: compact,
    );
    final footer = compact
        ? Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(8, 6, 4, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 4),
                  child: titleBlock,
                ),
                SizedBox(
                  height: _compactActionsHeight(width, scaler,
                      showRating: showRating, showStatus: showStatus),
                  child: _stackCompactActions(width, scaler,
                          showRating: showRating, showStatus: showStatus)
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding: const EdgeInsetsDirectional.only(end: 4),
                              child: detailsBlock,
                            ),
                            Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: menu,
                            ),
                          ],
                        )
                      : Row(
                          children: [Expanded(child: detailsBlock), menu],
                        ),
                ),
              ],
            ),
          )
        : Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 0, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      titleBlock,
                      if (showDetails) ...[
                        const SizedBox(height: 4),
                        detailsBlock,
                      ],
                    ],
                  ),
                ),
                menu,
              ],
            ),
          );

    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(compact ? 16 : 20),
      clipBehavior: Clip.antiAlias,
      child: Semantics(
        button: true,
        label: [
          title,
          type.label,
          if (year != null) '$year 年',
          if (hasRating) '${item.ratingScore.toStringAsFixed(1)} 分',
        ].join('，'),
        child: InkWell(
          onTap: onOpen,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ExcludeSemantics(
                child: AspectRatio(
                  aspectRatio: _coverRatio,
                  child: _CollectCover(
                    item: item,
                    width: width,
                    height: width / _coverRatio,
                    borderRadius: BorderRadius.zero,
                  ),
                ),
              ),
              Expanded(child: footer),
            ],
          ),
        ),
      ),
    );
  }
}

class _CollectListTile extends StatelessWidget {
  const _CollectListTile({
    super.key,
    required this.entry,
    required this.showRating,
    required this.onOpen,
    required this.onChangeType,
  });

  final CollectedBangumi entry;
  final bool showRating;
  final VoidCallback onOpen;
  final ValueChanged<CollectType>? onChangeType;

  static const _coverWidth = 80.0;
  static const _coverHeight = 120.0;

  static double extent(TextScaler scaler) {
    final titleHeight = (scaler.scale(16) * 2.75).ceilToDouble();
    final metadataHeight = 8 + (scaler.scale(12) * 1.5).ceilToDouble();
    final textBlockHeight =
        (12 + titleHeight + metadataHeight).clamp(76.0, double.infinity);
    final buttonHeight =
        (scaler.scale(14) * 1.5 + 8).ceilToDouble().clamp(48.0, double.infinity);
    return 20 +
        (textBlockHeight + buttonHeight).clamp(_coverHeight, double.infinity);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final item = entry.bangumiItem;
    final title = CollectLibraryQuery.titleOf(entry);
    final airDate = DateTime.tryParse(item.airDate);
    final metadata = [
      if (airDate != null) '${airDate.year} 年',
      if (showRating && item.ratingScore > 0)
        '${item.ratingScore.toStringAsFixed(1)} 分',
    ];

    return TonalCard(
      child: Stack(
        children: [
          // Isolate menu focus and taps from card navigation.
          Positioned.fill(
            child: Semantics(
              button: true,
              label: [title, ...metadata].join('，'),
              child: InkWell(onTap: onOpen),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 16, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ExcludeSemantics(
                  child: IgnorePointer(
                    child: SizedBox(
                      width: _coverWidth,
                      height: _coverHeight,
                      child: _CollectCover(
                        item: item,
                        width: _coverWidth,
                        height: _coverHeight,
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ExcludeSemantics(
                        child: IgnorePointer(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 76),
                            child: Padding(
                              padding: const EdgeInsets.only(top: 4, bottom: 8),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style:
                                        theme.textTheme.titleMedium?.copyWith(
                                      fontWeight: FontWeight.w700,
                                      height: 1.35,
                                    ),
                                  ),
                                  if (metadata.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 8),
                                      child: Text(
                                        metadata.join('  ·  '),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style:
                                            theme.textTheme.bodySmall?.copyWith(
                                          color: colors.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      _CollectEntryMenu(
                        entry: entry,
                        onChanged: onChangeType,
                        showStatusLabel: true,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CollectCover extends StatelessWidget {
  const _CollectCover({
    required this.item,
    required this.width,
    required this.height,
    this.borderRadius,
  });
  final BangumiItem item;
  final double width;
  final double height;
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context) => Hero(
        tag: item.id,
        transitionOnUserGestures: true,
        flightShuttleBuilder: NetworkImgLayer.heroFlightShuttleBuilder,
        child: NetworkImgLayer(
          src: item.images['large'] ?? item.images['common'] ?? '',
          width: width,
          height: height,
          borderRadius: borderRadius,
        ),
      );
}

class _CollectEntryMenu extends StatelessWidget {
  const _CollectEntryMenu({
    required this.entry,
    required this.onChanged,
    this.showStatusLabel = false,
    this.compact = false,
  });
  final CollectedBangumi entry;
  final ValueChanged<CollectType>? onChanged;
  final bool showStatusLabel;
  final bool compact;

  Future<void> _openMenu(BuildContext context) async {
    final callback = onChanged;
    if (callback == null) return;
    final box = context.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.maybeOf(context)?.context.findRenderObject() as RenderBox?;
    if (box == null || overlay == null) return;
    final topLeft = box.localToGlobal(Offset.zero, ancestor: overlay);
    final bottomRight = box.localToGlobal(
      box.size.bottomRight(Offset.zero),
      ancestor: overlay,
    );
    final position = RelativeRect.fromRect(
      Rect.fromPoints(topLeft, bottomRight),
      Offset.zero & overlay.size,
    );
    final colors = Theme.of(context).colorScheme;
    final currentType = CollectType.fromValue(entry.type);
    final selected = await showMenu<CollectType>(
      context: context,
      position: position,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(showStatusLabel ? 16 : 20),
      ),
      items: <PopupMenuEntry<CollectType>>[
        for (final status
            in CollectType.values.where((type) => type.isCollected))
          PopupMenuItem<CollectType>(
            value: status,
            enabled: status != currentType,
            child: Row(
              children: [
                Expanded(child: Text(status.label)),
                if (status == currentType)
                  Icon(Icons.check_rounded, size: 18, color: colors.primary),
              ],
            ),
          ),
        const PopupMenuDivider(),
        PopupMenuItem<CollectType>(
          value: CollectType.none,
          child: Text(
            '取消收藏',
            style: TextStyle(color: colors.error),
          ),
        ),
      ],
    );
    if (selected != null && selected != currentType) {
      callback(selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final type = CollectType.fromValue(entry.type);
    final title = CollectLibraryQuery.titleOf(entry);
    final VoidCallback? onPressed =
        onChanged == null ? null : () => _openMenu(context);
    // 懒创建弹窗菜单，避免视口内每张卡片都常驻 MenuAnchor 与 7 个菜单项子树。
    return showStatusLabel
        ? Tooltip(
            message: '调整《$title》的观看状态',
            child: FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.standard,
                tapTargetSize: MaterialTapTargetSize.padded,
                minimumSize: const Size(0, 40),
                padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 12, 0),
              ),
              onPressed: onPressed,
              iconAlignment: IconAlignment.end,
              icon: const Icon(Icons.expand_more_rounded, size: 18),
              label: Text(type.label),
            ),
          )
        : IconButton(
            tooltip: '管理《$title》 · ${type.label}',
            onPressed: onPressed,
            padding: compact ? EdgeInsets.zero : null,
            constraints: compact
                ? const BoxConstraints(minWidth: 36, minHeight: 36)
                : null,
            style: IconButton.styleFrom(
              foregroundColor: colors.onSurfaceVariant,
              minimumSize: compact ? const Size(36, 36) : const Size(48, 48),
              tapTargetSize: compact
                  ? MaterialTapTargetSize.shrinkWrap
                  : MaterialTapTargetSize.padded,
              visualDensity: VisualDensity.standard,
            ),
            icon: const Icon(Icons.more_horiz_rounded, size: 20),
          );
  }
}
