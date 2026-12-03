import 'package:flutter/material.dart';

import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/settings/settings_dropdown_tile.dart';
import 'package:kazumi/bean/settings/settings_search_highlight.dart';
import 'package:kazumi/bean/widget/content_section.dart';
import 'package:kazumi/bean/widget/split_list_row.dart';

enum _TileKind { plain, toggle, radio }

String? _extractPlainText(Widget? widget) {
  if (widget is Text) {
    return widget.data ?? widget.textSpan?.toPlainText();
  }
  return null;
}

bool _tileMatchesLabel(Widget tile, String targetLabel) {
  if (tile is SettingsTile) {
    return _extractPlainText(tile.title) == targetLabel;
  }
  if (tile is SettingsSliderTile) {
    return _extractPlainText(tile.title) == targetLabel;
  }
  if (tile is SettingsDropdownTile) {
    return _extractPlainText(tile.title) == targetLabel;
  }
  return false;
}

int? _findTargetSectionIndex(List<Widget> sections, String targetLabel) {
  for (var i = 0; i < sections.length; i++) {
    final section = sections[i];
    if (section is SettingsSection) {
      if (_extractPlainText(section.title) == targetLabel) {
        return i;
      }
      for (final tile in section.tiles) {
        if (_tileMatchesLabel(tile, targetLabel)) {
          return i;
        }
      }
    } else if (section is SettingsRadioSection) {
      if (_extractPlainText(section.title) == targetLabel) {
        return i;
      }
      for (final tile in section.tiles) {
        if (_tileMatchesLabel(tile, targetLabel)) {
          return i;
        }
      }
    }
  }
  return null;
}

class SettingsList extends StatefulWidget {
  const SettingsList({
    super.key,
    required this.sections,
    this.maxWidth = 1000,
  });

  final List<Widget> sections;

  final double maxWidth;

  @override
  State<SettingsList> createState() => _SettingsListState();
}

class _SettingsListState extends State<SettingsList> {
  final ScrollController _scrollController = ScrollController();
  SettingsSearchHighlightController? _highlightController;
  String? _currentRoute;
  int? _activeSearchRequestId;
  int _scrollAttempts = 0;
  bool _jumpedToEstimate = false;
  bool _wrappedToTop = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = SettingsPaneScope.of(context);
    final nextController = scope?.searchHighlight;
    _currentRoute = scope?.currentRoute;
    if (!identical(_highlightController, nextController)) {
      _highlightController?.removeListener(_onHighlightChanged);
      _highlightController = nextController;
      _highlightController?.addListener(_onHighlightChanged);
    }
    _onHighlightChanged();
  }

  @override
  void dispose() {
    _highlightController?.removeListener(_onHighlightChanged);
    _scrollController.dispose();
    super.dispose();
  }

  void _onHighlightChanged() {
    final controller = _highlightController;
    final request = controller?.activeRequest;
    if (controller == null || request == null) {
      _activeSearchRequestId = null;
      return;
    }
    if (_currentRoute != null &&
        normalizeSettingsRoute(_currentRoute!) != request.targetRoute) {
      return;
    }
    if (controller.isLocated(request.id)) {
      return;
    }
    if (_activeSearchRequestId == request.id) {
      return;
    }
    _activeSearchRequestId = request.id;
    _scrollAttempts = 0;
    _jumpedToEstimate = false;
    _wrappedToTop = false;
    _scheduleLocateStep(request);
  }

  void _scheduleLocateStep(SettingsSearchFocusRequest request) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final controller = _highlightController;
      if (controller == null ||
          controller.activeRequest?.id != request.id ||
          controller.isLocated(request.id)) {
        return;
      }
      if (!_scrollController.hasClients) return;
      final pos = _scrollController.position;
      if (pos.maxScrollExtent <= 0) return;

      if (!_jumpedToEstimate) {
        _jumpedToEstimate = true;
        final sectionIndex =
            _findTargetSectionIndex(widget.sections, request.targetLabel);
        if (sectionIndex != null && widget.sections.isNotEmpty) {
          final estimated = (pos.maxScrollExtent *
                  (sectionIndex / widget.sections.length))
              .clamp(0.0, pos.maxScrollExtent)
              .toDouble();
          if ((estimated - pos.pixels).abs() > 1.0) {
            _scrollController.jumpTo(estimated);
            _scrollAttempts++;
            _scheduleLocateStep(request);
            return;
          }
        }
      }

      if (_scrollAttempts >= 32) return;
      _scrollAttempts++;
      final step = pos.viewportDimension.clamp(160.0, 800.0);
      if (pos.pixels < pos.maxScrollExtent - 1.0) {
        _scrollController.jumpTo(
          (pos.pixels + step).clamp(0.0, pos.maxScrollExtent).toDouble(),
        );
        _scheduleLocateStep(request);
      } else if (!_wrappedToTop) {
        _wrappedToTop = true;
        _scrollController.jumpTo(0.0);
        _scheduleLocateStep(request);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      controller: _scrollController,
      padding: EdgeInsets.fromLTRB(
        0,
        12,
        0,
        12 + MediaQuery.paddingOf(context).bottom,
      ),
      itemCount: sectionsLength,
      itemBuilder: (context, index) => Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: widget.maxWidth),
          child: widget.sections[index],
        ),
      ),
    );
  }

  int get sectionsLength => widget.sections.length;
}

class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    required this.tiles,
    this.title,
    this.bottomInfo,
    this.margin,
  });

  final List<Widget> tiles;
  final Widget? title;
  final Widget? bottomInfo;
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: margin ?? const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: SettingsSearchHighlightTarget(
        label: _extractPlainText(title),
        borderRadius: BorderRadius.circular(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (title != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: SectionHeader(title: title!),
              ),
            SplitListGroup(children: tiles),
            if (bottomInfo != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: DefaultTextStyle.merge(
                  style: textTheme.bodySmall
                      ?.copyWith(color: colorScheme.onSurfaceVariant),
                  child: bottomInfo!,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class SettingsRadioSection<T> extends StatelessWidget {
  const SettingsRadioSection({
    super.key,
    required this.groupValue,
    required this.onChanged,
    required this.tiles,
    this.title,
  });

  final T? groupValue;
  final ValueChanged<T?> onChanged;
  final List<Widget> tiles;
  final Widget? title;

  @override
  Widget build(BuildContext context) {
    return RadioGroup<T>(
      groupValue: groupValue,
      onChanged: onChanged,
      child: SettingsSection(title: title, tiles: tiles),
    );
  }
}

Color _disabledOn(BuildContext context) =>
    Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.38);

class _TileLabel extends StatelessWidget {
  const _TileLabel({
    required this.title,
    this.leading,
    this.description,
    this.enabled = true,
  });

  final Widget title;
  final IconData? leading;
  final Widget? description;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final disabled = enabled ? null : _disabledOn(context);
    final foreground = disabled ?? colorScheme.onSurface;
    final secondary = disabled ?? colorScheme.onSurfaceVariant;

    return Row(
      children: [
        if (leading != null) ...[
          Icon(leading, size: 24, color: secondary),
          const SizedBox(width: 12),
        ],
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DefaultTextStyle.merge(
                style: textTheme.bodyLarge?.copyWith(color: foreground),
                child: title,
              ),
              if (description != null)
                DefaultTextStyle.merge(
                  style: textTheme.bodyMedium?.copyWith(color: secondary),
                  child: description!,
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class SettingsCategoryTile extends StatelessWidget {
  const SettingsCategoryTile({
    super.key,
    required this.icon,
    required this.title,
    required this.description,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String description;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return InkWell(
      onTap: onTap,
      statesController: SplitListRow.statesOf(context),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: colorScheme.secondaryContainer,
                shape: BoxShape.circle,
              ),
              child: Icon(
                icon,
                size: 18,
                color: colorScheme.onSecondaryContainer,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: textTheme.bodyLarge),
                  Text(
                    description,
                    style: textTheme.bodyMedium
                        ?.copyWith(color: colorScheme.onSurfaceVariant),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              color: colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}

class SettingsSliderTile extends StatelessWidget {
  const SettingsSliderTile({
    super.key,
    required this.title,
    required this.value,
    required this.valueLabel,
    required this.min,
    required this.max,
    required this.onChanged,
    this.divisions,
    this.leading,
    this.description,
  });

  final Widget title;
  final IconData? leading;
  final Widget? description;
  final String valueLabel;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return SettingsSearchHighlightTarget(
      label: _extractPlainText(title),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: _TileLabel(
                    title: title,
                    leading: leading,
                    description: description,
                  ),
                ),
                const SizedBox(width: 12),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: colorScheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    valueLabel,
                    style: textTheme.labelMedium?.copyWith(
                      color: colorScheme.onSecondaryContainer,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Slider(
              value: value,
              min: min,
              max: max,
              divisions: divisions,
              showValueIndicator: ShowValueIndicator.never,
              padding: EdgeInsets.zero,
              onChanged: onChanged,
            ),
          ],
        ),
      ),
    );
  }
}

class SettingsTile<T> extends StatelessWidget {
  const SettingsTile({
    super.key,
    required this.title,
    this.leading,
    this.description,
    this.trailing,
    this.value,
    this.onPressed,
    this.enabled = true,
  })  : _kind = _TileKind.plain,
        onToggle = null,
        initialValue = null,
        radioValue = null;

  /// Row taps pass null to [onToggle]; switch gestures pass the new value.
  const SettingsTile.switchTile({
    super.key,
    required this.title,
    required this.initialValue,
    required this.onToggle,
    this.leading,
    this.description,
    this.enabled = true,
  })  : _kind = _TileKind.toggle,
        trailing = null,
        value = null,
        onPressed = null,
        radioValue = null;

  const SettingsTile.radioTile({
    super.key,
    required this.title,
    required T this.radioValue,
    this.leading,
    this.description,
    this.enabled = true,
  })  : _kind = _TileKind.radio,
        trailing = null,
        value = null,
        onPressed = null,
        onToggle = null,
        initialValue = null;

  final Widget title;

  final IconData? leading;
  final Widget? description;
  final Widget? trailing;
  final Widget? value;
  final void Function(BuildContext context)? onPressed;
  final void Function(bool? value)? onToggle;
  final bool? initialValue;
  final T? radioValue;
  final bool enabled;
  final _TileKind _kind;

  VoidCallback? _tapHandler(BuildContext context) {
    if (!enabled) {
      return null;
    }
    switch (_kind) {
      case _TileKind.plain:
        return onPressed == null ? null : () => onPressed!(context);
      case _TileKind.toggle:
        return onToggle == null ? null : () => onToggle!(null);
      case _TileKind.radio:
        final registry = RadioGroup.maybeOf<T>(context);
        return registry == null ? null : () => registry.onChanged(radioValue);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final secondary =
        enabled ? colorScheme.onSurfaceVariant : _disabledOn(context);

    return SettingsSearchHighlightTarget(
      label: _extractPlainText(title),
      child: InkWell(
        onTap: _tapHandler(context),
        statesController: SplitListRow.statesOf(context),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: ConstrainedBox(
            constraints:
                BoxConstraints(minHeight: description == null ? 36 : 44),
            child: Row(
              children: [
                Expanded(
                  child: _TileLabel(
                    title: title,
                    leading: leading,
                    description: description,
                    enabled: enabled,
                  ),
                ),
                if (value != null) ...[
                  const SizedBox(width: 12),
                  DefaultTextStyle.merge(
                    style: textTheme.bodyMedium?.copyWith(color: secondary),
                    child: value!,
                  ),
                ],
                if (trailing != null) ...[
                  const SizedBox(width: 8),
                  IconTheme.merge(
                    data: IconThemeData(color: secondary),
                    child: trailing!,
                  ),
                ],
                if (_kind == _TileKind.toggle) ...[
                  const SizedBox(width: 12),
                  Switch(
                    value: initialValue ?? false,
                    onChanged: enabled ? onToggle : null,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ],
                if (_kind == _TileKind.radio) ...[
                  const SizedBox(width: 12),
                  Radio<T>(
                    value: radioValue as T,
                    enabled: enabled,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
