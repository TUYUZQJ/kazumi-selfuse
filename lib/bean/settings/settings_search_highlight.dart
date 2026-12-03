import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';

/// Normalizes a settings route path by stripping a trailing slash (except `/`).
String normalizeSettingsRoute(String route) {
  if (route.length > 1 && route.endsWith('/')) {
    return route.substring(0, route.length - 1);
  }
  return route;
}

/// Request to scroll to and visually highlight a specific setting item or
/// section inside a settings subpage.
class SettingsSearchFocusRequest {
  const SettingsSearchFocusRequest({
    required this.id,
    required this.targetRoute,
    required this.targetLabel,
    this.targetSectionTitle,
  });

  final int id;
  final String targetRoute;
  final String targetLabel;
  final String? targetSectionTitle;
}

/// Coordinates transient scroll-and-highlight requests from settings search
/// results to already-mounted or newly-pushed settings subpages without
/// modifying any subpage's structure or routes.
class SettingsSearchHighlightController extends ChangeNotifier {
  int _nextId = 0;
  SettingsSearchFocusRequest? _activeRequest;
  int? _locatedRequestId;
  Timer? _clearTimer;

  SettingsSearchFocusRequest? get activeRequest => _activeRequest;

  bool isLocated(int requestId) => _locatedRequestId == requestId;

  void requestFocus({
    required String targetRoute,
    required String targetLabel,
    String? targetSectionTitle,
    Duration highlightDuration = const Duration(milliseconds: 2200),
  }) {
    _clearTimer?.cancel();
    _locatedRequestId = null;
    _activeRequest = SettingsSearchFocusRequest(
      id: ++_nextId,
      targetRoute: normalizeSettingsRoute(targetRoute),
      targetLabel: targetLabel,
      targetSectionTitle: targetSectionTitle,
    );
    notifyListeners();
    _clearTimer = Timer(highlightDuration, () {
      _activeRequest = null;
      _locatedRequestId = null;
      _clearTimer = null;
      notifyListeners();
    });
  }

  void markTargetLocated(int requestId) {
    if (_activeRequest?.id == requestId) {
      _locatedRequestId = requestId;
    }
  }

  void clear() {
    _clearTimer?.cancel();
    _clearTimer = null;
    if (_activeRequest != null || _locatedRequestId != null) {
      _activeRequest = null;
      _locatedRequestId = null;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _clearTimer?.cancel();
    _clearTimer = null;
    super.dispose();
  }
}

/// Wraps a settings tile or section so it automatically scrolls into view and
/// highlights when targeted by [SettingsSearchHighlightController].
class SettingsSearchHighlightTarget extends StatefulWidget {
  const SettingsSearchHighlightTarget({
    super.key,
    required this.label,
    required this.child,
    this.borderRadius,
  });

  final String? label;
  final Widget child;
  final BorderRadius? borderRadius;

  @override
  State<SettingsSearchHighlightTarget> createState() =>
      _SettingsSearchHighlightTargetState();
}

class _SettingsSearchHighlightTargetState
    extends State<SettingsSearchHighlightTarget> {
  SettingsSearchHighlightController? _controller;
  String? _currentRoute;
  int? _lastEnsuredRequestId;
  bool _highlighted = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = SettingsPaneScope.of(context);
    final nextController = scope?.searchHighlight;
    _currentRoute = scope?.currentRoute;
    if (!identical(_controller, nextController)) {
      _controller?.removeListener(_syncHighlightState);
      _controller = nextController;
      _controller?.addListener(_syncHighlightState);
    }
    _syncHighlightState(fromBuildLifecycle: true);
  }

  @override
  void didUpdateWidget(covariant SettingsSearchHighlightTarget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.label != widget.label) {
      _syncHighlightState(fromBuildLifecycle: true);
    }
  }

  @override
  void dispose() {
    _controller?.removeListener(_syncHighlightState);
    super.dispose();
  }

  bool _matchesRequest(SettingsSearchFocusRequest? request) {
    final label = widget.label;
    if (request == null || label == null || label.isEmpty) {
      return false;
    }
    if (_currentRoute != null &&
        normalizeSettingsRoute(_currentRoute!) != request.targetRoute) {
      return false;
    }
    return label == request.targetLabel;
  }

  void _syncHighlightState({bool fromBuildLifecycle = false}) {
    final controller = _controller;
    final request = controller?.activeRequest;
    final matched = _matchesRequest(request);
    if (matched && request != null && _lastEnsuredRequestId != request.id) {
      _lastEnsuredRequestId = request.id;
      controller!.markTargetLocated(request.id);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final disableAnimations = MediaQuery.disableAnimationsOf(context);
        Scrollable.ensureVisible(
          context,
          duration: disableAnimations
              ? Duration.zero
              : const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic,
          alignment: 0.25,
        );
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
    if (_highlighted != matched) {
      if (fromBuildLifecycle) {
        _highlighted = matched;
      } else if (mounted) {
        setState(() {
          _highlighted = matched;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_controller == null || widget.label == null || widget.label!.isEmpty) {
      return widget.child;
    }
    final colorScheme = Theme.of(context).colorScheme;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final radius = widget.borderRadius ?? BorderRadius.circular(12);
    return AnimatedContainer(
      duration: disableAnimations
          ? Duration.zero
          : const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      foregroundDecoration: BoxDecoration(
        color: _highlighted
            ? colorScheme.primary.withValues(alpha: 0.14)
            : Colors.transparent,
        borderRadius: radius,
        border: _highlighted
            ? Border.all(
                color: colorScheme.primary.withValues(alpha: 0.85),
                width: 1.5,
              )
            : null,
      ),
      child: widget.child,
    );
  }
}
