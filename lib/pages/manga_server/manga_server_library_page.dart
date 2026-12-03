import 'package:flutter/material.dart';
import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/pages/manga_server/library_manga_server_view.dart';
import 'package:kazumi/services/manga_server/manga_server_service.dart';

/// Standalone route page (`/manga-servers/`) hosting [LibraryMangaServerView].
class MangaServerLibraryPage extends StatefulWidget {
  const MangaServerLibraryPage({
    super.key,
    required this.mangaServerService,
    this.initialServerId,
  });

  final MangaServerService mangaServerService;
  final String? initialServerId;

  @override
  State<MangaServerLibraryPage> createState() => _MangaServerLibraryPageState();
}

class _MangaServerLibraryPageState extends State<MangaServerLibraryPage> {
  final _viewKey = GlobalKey<LibraryMangaServerViewState>();
  bool _loading = false;

  void _onLoadingChanged(bool loading) {
    if (!mounted || _loading == loading) return;
    setState(() => _loading = loading);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.mangaServerService,
      builder: (context, _) {
        final hasServers = widget.mangaServerService.hasServers;
        return Scaffold(
          appBar: SysAppBar(
            title: const Text('漫画服务器'),
            actions: [
              if (hasServers)
                IconButton(
                  tooltip: '刷新书库',
                  icon: const Icon(Icons.refresh_rounded),
                  onPressed: _loading
                      ? null
                      : () => _viewKey.currentState?.refresh(force: true),
                ),
              IconButton(
                tooltip: '服务器设置',
                icon: const Icon(Icons.settings_outlined),
                onPressed: () => _viewKey.currentState?.openSettings(),
              ),
            ],
          ),
          body: SafeArea(
            top: false,
            bottom: false,
            child: LibraryMangaServerView(
              key: _viewKey,
              mangaServerService: widget.mangaServerService,
              initialServerId: widget.initialServerId,
              onLoadingChanged: _onLoadingChanged,
            ),
          ),
        );
      },
    );
  }
}
