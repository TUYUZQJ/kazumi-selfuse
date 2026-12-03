import 'package:flutter/widgets.dart';
import 'package:kazumi/services/platform/android_caption_bar.dart';
import 'package:kazumi/services/storage/feature_flags.dart';
import 'package:kazumi/services/storage/storage.dart';

class AndroidCaptionBarTopPadding extends StatelessWidget {
  const AndroidCaptionBarTopPadding({
    super.key,
    required this.child,
    this.enabled = true,
    this.featureEnabledOverride,
  });

  final Widget child;
  final bool enabled;
  final bool? featureEnabledOverride;

  Widget _buildContent(bool featureEnabled, Widget child) {
    if (!enabled || !featureEnabled) {
      return child;
    }
    AndroidCaptionBar.ensureInitialized();
    return ValueListenableBuilder<double>(
      valueListenable: AndroidCaptionBar.topInset,
      child: child,
      builder: (context, topInset, child) {
        return Padding(
          padding: EdgeInsets.only(
            top: topInset / MediaQuery.devicePixelRatioOf(context),
          ),
          child: child!,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!enabled) {
      return child;
    }
    final override = featureEnabledOverride;
    if (override != null) {
      return _buildContent(override, child);
    }
    return FeatureFlagBuilder(
      featureKey: SettingsKeys.featureImmersiveBars,
      child: child,
      builder: (context, featureEnabled, child) =>
          _buildContent(featureEnabled, child!),
    );
  }
}
