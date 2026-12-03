import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/modules/neosekai/neosekai_models.dart';
import 'package:kazumi/pages/neosekai/library_neosekai_view.dart';
import 'package:kazumi/pages/neosekai/neosekai_route_args.dart';
import 'package:kazumi/services/neosekai/neosekai_service.dart';

/// Standalone route page (`/neosekai/`) hosting [LibraryNeoSekaiView].
class NeoSekaiBrowsePage extends StatefulWidget {
  const NeoSekaiBrowsePage({
    super.key,
    required this.service,
    this.args,
  });

  final NeoSekaiService service;
  final NeoSekaiBrowseRouteArgs? args;

  @override
  State<NeoSekaiBrowsePage> createState() => _NeoSekaiBrowsePageState();
}

class _NeoSekaiBrowsePageState extends State<NeoSekaiBrowsePage> {
  final _viewKey = GlobalKey<LibraryNeoSekaiViewState>();
  bool _loading = false;

  void _onLoadingChanged(bool loading) {
    if (!mounted || _loading == loading) {
      return;
    }
    setState(() => _loading = loading);
  }

  String get _title {
    final filter = widget.args?.initialFilter;
    if (filter == null || filter.isEmpty) {
      return 'NeoSekai';
    }
    final tagName = filter.tagName?.trim() ?? '';
    if (tagName.isNotEmpty) {
      return 'NeoSekai · $tagName';
    }
    if (filter.tagId != null) {
      return 'NeoSekai · 标签 #${filter.tagId}';
    }
    if (filter.contentType != null &&
        filter.contentType != NeoSekaiContentType.unknown) {
      return 'NeoSekai · ${filter.contentType!.label}';
    }
    final langLabel = neoSekaiLanguageLabel(filter.language);
    if (langLabel.isNotEmpty) {
      return 'NeoSekai · $langLabel';
    }
    if (filter.year != null) {
      return 'NeoSekai · ${filter.year}';
    }
    return 'NeoSekai';
  }

  void _openSettings() {
    final state = _viewKey.currentState;
    if (state != null) {
      state.openSettings();
    } else {
      unawaited(context.pushNamed('/settings/neosekai'));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.service,
      builder: (context, _) {
        final enabled = widget.service.enabled;
        return Scaffold(
          appBar: SysAppBar(
            title: Text(
              _title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            actions: [
              if (enabled)
                IconButton(
                  tooltip: '刷新列表',
                  icon: const Icon(Icons.refresh_rounded),
                  onPressed: _loading
                      ? null
                      : () => _viewKey.currentState?.refresh(force: true),
                ),
              IconButton(
                tooltip: 'NeoSekai 设置',
                icon: const Icon(Icons.settings_outlined),
                onPressed: _openSettings,
              ),
            ],
          ),
          body: SafeArea(
            top: false,
            bottom: false,
            child: LibraryNeoSekaiView(
              key: _viewKey,
              service: widget.service,
              initialFilter: widget.args?.initialFilter,
              onLoadingChanged: _onLoadingChanged,
            ),
          ),
        );
      },
    );
  }
}
