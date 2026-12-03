import 'package:flutter/material.dart';
import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/pages/manga/library_manga_view.dart';
import 'package:kazumi/pages/manga/manga_library_controller.dart';

/// Standalone scaffold page for route `/manga/`.
class MangaLibraryPage extends StatefulWidget {
  const MangaLibraryPage({
    super.key,
    required this.controller,
  });

  final MangaLibraryController controller;

  @override
  State<MangaLibraryPage> createState() => _MangaLibraryPageState();
}

class _MangaLibraryPageState extends State<MangaLibraryPage> {
  final _viewKey = GlobalKey<LibraryMangaViewState>();
  bool _busy = false;

  void _onBusyChanged(bool busy) {
    if (!mounted || _busy == busy) return;
    setState(() => _busy = busy);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: SysAppBar(
        title: const Text('本地漫画'),
        actions: [
          IconButton(
            tooltip: '重新扫描',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _busy ? null : () => _viewKey.currentState?.refresh(),
          ),
          IconButton(
            tooltip: '漫画来源管理',
            icon: const Icon(Icons.folder_copy_outlined),
            onPressed: _busy
                ? null
                : () => _viewKey.currentState?.openSourceManager(),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: LibraryMangaView(
          key: _viewKey,
          controller: widget.controller,
          onBusyChanged: _onBusyChanged,
        ),
      ),
    );
  }
}
