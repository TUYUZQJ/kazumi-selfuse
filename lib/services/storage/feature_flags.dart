import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:kazumi/services/storage/storage.dart';

/// Accessors for optional upstream UI features (all disabled by default).
class FeatureFlags {
  FeatureFlags._();

  static bool isEnabled(SettingKey<bool> key) => GStorage.tryGetSetting(key);

  static bool get newHome => isEnabled(SettingsKeys.featureNewHome);

  static bool get capsuleAppBar => isEnabled(SettingsKeys.featureCapsuleAppBar);

  static bool get compactHud => isEnabled(SettingsKeys.featureCompactHud);

  static bool get wavyProgress => isEnabled(SettingsKeys.featureWavyProgress);

  static bool get immersiveBars => isEnabled(SettingsKeys.featureImmersiveBars);
}

/// Rebuilds [builder] immediately whenever [featureKey] changes in [GStorage].
class FeatureFlagBuilder extends StatefulWidget {
  const FeatureFlagBuilder({
    super.key,
    required this.featureKey,
    required this.builder,
    this.child,
  });

  final SettingKey<bool> featureKey;
  final Widget Function(BuildContext context, bool enabled, Widget? child)
      builder;
  final Widget? child;

  @override
  State<FeatureFlagBuilder> createState() => _FeatureFlagBuilderState();
}

class _FeatureFlagBuilderState extends State<FeatureFlagBuilder> {
  StreamSubscription<void>? _sub;
  late bool _enabled;

  @override
  void initState() {
    super.initState();
    _enabled = FeatureFlags.isEnabled(widget.featureKey);
    _subscribe();
  }

  @override
  void didUpdateWidget(covariant FeatureFlagBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.featureKey.name != widget.featureKey.name) {
      _sub?.cancel();
      _enabled = FeatureFlags.isEnabled(widget.featureKey);
      _subscribe();
    }
  }

  void _subscribe() {
    _sub = GStorage.tryWatchSettings([widget.featureKey]).listen((_) {
      final next = FeatureFlags.isEnabled(widget.featureKey);
      if (mounted && next != _enabled) {
        setState(() => _enabled = next);
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _enabled, widget.child);
}

/// Rebuilds [builder] immediately whenever any key in [featureKeys] changes.
class MultiFeatureFlagBuilder extends StatefulWidget {
  const MultiFeatureFlagBuilder({
    super.key,
    required this.featureKeys,
    required this.builder,
  });

  final List<SettingKey<bool>> featureKeys;
  final WidgetBuilder builder;

  @override
  State<MultiFeatureFlagBuilder> createState() =>
      _MultiFeatureFlagBuilderState();
}

class _MultiFeatureFlagBuilderState extends State<MultiFeatureFlagBuilder> {
  StreamSubscription<void>? _sub;

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(covariant MultiFeatureFlagBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldNames = oldWidget.featureKeys.map((k) => k.name).join(',');
    final newNames = widget.featureKeys.map((k) => k.name).join(',');
    if (oldNames != newNames) {
      _sub?.cancel();
      _subscribe();
    }
  }

  void _subscribe() {
    _sub = GStorage.tryWatchSettings(widget.featureKeys).listen((_) {
      if (mounted) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}
