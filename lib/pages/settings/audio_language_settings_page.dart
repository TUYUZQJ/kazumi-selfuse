import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/pages/player/controller/player_audio_preference.dart';

class AudioLanguageSettingsPage extends StatefulWidget {
  const AudioLanguageSettingsPage({super.key});

  @override
  State<AudioLanguageSettingsPage> createState() =>
      _AudioLanguageSettingsPageState();
}

class _AudioLanguageSettingsPageState extends State<AudioLanguageSettingsPage> {
  late AudioSelectionMode _mode;
  late bool _rememberManualSelection;
  late List<AudioLanguagePreference> _items;

  @override
  void initState() {
    super.initState();
    _mode = loadAudioSelectionMode();
    _rememberManualSelection = loadRememberManualAudioSelection();
    _items = List<AudioLanguagePreference>.from(loadAudioLanguagePreferences());
  }

  int get _enabledCount => _items.where((pref) => pref.enabled).length;

  bool get _isDefault =>
      _mode == AudioSelectionMode.originalFirst &&
      _rememberManualSelection &&
      isDefaultAudioLanguagePreferences(_items);

  void _resetToDefault() {
    setState(() {
      _mode = AudioSelectionMode.originalFirst;
      _rememberManualSelection = true;
      _items = List<AudioLanguagePreference>.from(
        defaultAudioLanguagePreferences,
      );
    });
    unawaited(resetAudioSelectionSettings());
    KazumiDialog.showToast(
      context: context,
      message: '已恢复默认音轨选择设置',
    );
  }

  void _selectMode(AudioSelectionMode? nextMode) {
    if (nextMode == null || nextMode == _mode) {
      return;
    }
    setState(() {
      _mode = nextMode;
    });
    unawaited(saveAudioSelectionMode(nextMode));
  }

  void _toggleRememberManualSelection(bool? value) {
    final next = value ?? !_rememberManualSelection;
    if (next == _rememberManualSelection) {
      return;
    }
    setState(() {
      _rememberManualSelection = next;
    });
    unawaited(saveRememberManualAudioSelection(next));
  }

  void _handleReorderItem(int oldIndex, int newIndex) {
    if (oldIndex == newIndex ||
        oldIndex < 0 ||
        oldIndex >= _items.length ||
        newIndex < 0 ||
        newIndex >= _items.length) {
      return;
    }
    setState(() {
      final moved = _items.removeAt(oldIndex);
      _items.insert(newIndex, moved);
      _mode = AudioSelectionMode.languagePriority;
    });
    unawaited(saveAudioSelectionMode(AudioSelectionMode.languagePriority));
    unawaited(saveAudioLanguagePreferences(_items));
  }

  void _toggleEnabled(int index, bool nextEnabled) {
    final pref = _items[index];
    if (pref.enabled == nextEnabled) {
      return;
    }
    setState(() {
      _items[index] = pref.copyWith(enabled: nextEnabled);
      _mode = AudioSelectionMode.languagePriority;
    });
    unawaited(saveAudioSelectionMode(AudioSelectionMode.languagePriority));
    unawaited(saveAudioLanguagePreferences(_items));
  }

  Widget _buildProxyDecorator(
    Widget child,
    int index,
    Animation<double> animation,
  ) {
    return AnimatedBuilder(
      animation: animation,
      builder: (context, child) {
        final progress = Curves.easeInOut.transform(animation.value);
        return _AudioDragProxyStyle(
          progress: progress,
          child: Material(
            type: MaterialType.transparency,
            child: child,
          ),
        );
      },
      child: child,
    );
  }

  Widget _buildHeader(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final enabledItems = [
      for (final pref in _items)
        if (pref.enabled) pref.group,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RadioGroup<AudioSelectionMode>(
          groupValue: _mode,
          onChanged: _selectMode,
          child: SettingsSection(
            margin: const EdgeInsets.only(bottom: 12),
            title: const Text('自动选轨策略'),
            tiles: [
              for (final option in AudioSelectionMode.values)
                SettingsTile<AudioSelectionMode>.radioTile(
                  title: Text(option.optionLabel),
                  description: Text(option.description),
                  radioValue: option,
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Material(
            color: colors.surfaceContainerLow,
            borderRadius: BorderRadius.circular(16),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: _mode == AudioSelectionMode.originalFirst
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '原声优先说明',
                          style: textTheme.titleSmall?.copyWith(
                            color: colors.onSurface,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '原声优先会跳过所有配音轨（如中文配音、俄语配音等 dub 轨），严格按「默认/原声标记 → 影片原始语言 → 日语/英语 → 首条非配音轨 → 首条可用音轨」自动选择片源原声。',
                          style: textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '已启用 $_enabledCount / ${_items.length} 项语言偏好',
                          style: textTheme.titleSmall?.copyWith(
                            color: colors.onSurface,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '长按或拖动右侧手柄调整语言优先级；无匹配时保持默认音轨。若希望始终优先片源原声并跳过所有配音轨，请切换为「原声优先（推荐）」。',
                          style: textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        if (enabledItems.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (var i = 0; i < enabledItems.length; i++)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: colors.secondaryContainer,
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                  child: Text(
                                    '${i + 1}. ${enabledItems[i].label}',
                                    style: textTheme.labelMedium?.copyWith(
                                      color: colors.onSecondaryContainer,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildFooter(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        top: _mode == AudioSelectionMode.languagePriority ? 4 : 0,
      ),
      child: SettingsSection(
        margin: EdgeInsets.zero,
        title: const Text('手动选择记忆'),
        tiles: [
          SettingsTile.switchTile(
            leading: Icons.bookmark_outline_rounded,
            title: const Text('记住手动选择'),
            description: const Text(
              '开启后按「单视频 > 同系列 > 全局策略」优先恢复手动选过的音轨；关闭后每次打开都按上方策略自动选轨',
            ),
            initialValue: _rememberManualSelection,
            onToggle: _toggleRememberManualSelection,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomPadding = MediaQuery.paddingOf(context).bottom;
    final showLanguageList = _mode == AudioSelectionMode.languagePriority;

    return SettingsDetailScaffold(
      title: const Text('首选音轨语言'),
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: TextButton(
            onPressed: _isDefault ? null : _resetToDefault,
            child: const Text('恢复默认'),
          ),
        ),
      ],
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1000),
          child: ReorderableListView.builder(
            header: _buildHeader(context),
            footer: _buildFooter(context),
            padding: EdgeInsets.fromLTRB(16, 12, 16, 24 + bottomPadding),
            buildDefaultDragHandles: false,
            onReorderItem: _handleReorderItem,
            proxyDecorator: _buildProxyDecorator,
            itemCount: showLanguageList ? _items.length : 0,
            itemBuilder: (context, index) {
              final pref = _items[index];
              return ReorderableDelayedDragStartListener(
                key: ValueKey('audio-lang-${pref.group.id}'),
                index: index,
                child: _AudioLanguageCard(
                  index: index,
                  preference: pref,
                  onToggle: (value) => _toggleEnabled(index, value),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _AudioDragProxyStyle extends InheritedWidget {
  const _AudioDragProxyStyle({
    required this.progress,
    required super.child,
  });

  final double progress;

  static double progressOf(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<_AudioDragProxyStyle>()
            ?.progress ??
        0.0;
  }

  @override
  bool updateShouldNotify(_AudioDragProxyStyle oldWidget) {
    return progress != oldWidget.progress;
  }
}

class _AudioLanguageCard extends StatelessWidget {
  const _AudioLanguageCard({
    required this.index,
    required this.preference,
    required this.onToggle,
  });

  final int index;
  final AudioLanguagePreference preference;
  final ValueChanged<bool> onToggle;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final dragProgress = _AudioDragProxyStyle.progressOf(context);
    final elevation = lerpDouble(0, 4, dragProgress) ?? 0;
    final cardColor = dragProgress == 0
        ? colors.surfaceContainerLow
        : Color.lerp(
            colors.surfaceContainerLow,
            colors.surfaceContainerHigh,
            dragProgress,
          )!;
    final enabled = preference.enabled;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        elevation: elevation,
        shadowColor: colors.shadow,
        color: cardColor,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: enabled
                      ? colors.secondaryContainer
                      : colors.surfaceContainerHighest,
                  shape: BoxShape.circle,
                ),
                child: Text(
                  '${index + 1}',
                  style: textTheme.labelLarge?.copyWith(
                    color: enabled
                        ? colors.onSecondaryContainer
                        : colors.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      preference.group.label,
                      style: textTheme.bodyLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: enabled
                            ? colors.onSurface
                            : colors.onSurface.withValues(alpha: 0.6),
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      preference.group.description,
                      style: textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Switch(
                value: enabled,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onChanged: onToggle,
              ),
              const SizedBox(width: 4),
              ReorderableDragStartListener(
                index: index,
                child: Tooltip(
                  message: '拖动排序',
                  child: MouseRegion(
                    cursor: SystemMouseCursors.grab,
                    child: SizedBox(
                      width: 40,
                      height: 48,
                      child: Icon(
                        Icons.drag_handle_rounded,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
