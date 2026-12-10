import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/pages/bili/bili_playback_adapter.dart';
import 'package:kazumi/pages/bili/bili_video_page.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_activity_list.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_formatters.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_video_card.dart';
import 'package:kazumi/services/bili/bili_toview_store.dart';
import 'package:kazumi/services/bili/bili_video.dart';

class BiliToviewPage extends StatefulWidget {
  const BiliToviewPage({super.key, required this.store});

  final BiliToviewStore store;

  @override
  State<BiliToviewPage> createState() => _BiliToviewPageState();
}

class _BiliToviewPageState extends State<BiliToviewPage> {
  BiliToviewStore get _store => widget.store;

  @override
  void initState() {
    super.initState();
    _store.addListener(_ensureLoaded);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refresh();
    });
  }

  void _ensureLoaded() {
    if (_store.isLoggedIn &&
        _store.items == null &&
        !_store.busy &&
        _store.error == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _store.load();
      });
    }
  }

  @override
  void dispose() {
    _store.removeListener(_ensureLoaded);
    super.dispose();
  }

  Future<void> _refresh() => _store.load(refresh: true);

  Future<void> _mutate(Future<void> Function() operation) async {
    try {
      await operation();
    } catch (error) {
      if (mounted) showBiliActivityError(context, error);
    }
  }

  Future<void> _confirmClear() async {
    final session = _store.auth.credentials.sessdata;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清空稍后再看？'),
        content: const Text('将移除列表中的所有视频。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (mounted &&
        confirmed == true &&
        session == _store.auth.credentials.sessdata) {
      await _mutate(_store.clear);
    }
  }

  Widget _body() {
    final error = _store.error;
    final items = _store.items;
    if (!_store.isLoggedIn || biliNeedsLogin(error)) {
      return const BiliActivityLogin('稍后再看');
    }
    if (error != null) return BiliActivityError(error, _refresh);
    if (items == null) return const BiliListSkeleton();
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: items.isEmpty ? 1 : items.length,
        itemBuilder: (context, index) {
          if (items.isEmpty) {
            return SizedBox(
              height: MediaQuery.sizeOf(context).height * .5,
              child: biliActivityEmpty,
            );
          }
          final video = items[index];
          return BiliActivityVideoTile(
            key: ValueKey(video.aid),
            video: video,
            detail: video.duration > 0
                ? formatBiliDuration(video.duration)
                : '',
            onTap: video.aid > 0 || video.bvid.isNotEmpty
                ? () {
                    final trace = BiliPlaybackStartupTrace(
                      videoKey:
                          '${video.bvid.isNotEmpty ? video.bvid : 'av${video.aid}'}:${video.cid}',
                    );
                    try {
                      unawaited(
                        inject<BiliVideoService>().prefetchVideoSummary(video),
                      );
                    } catch (_) {}
                    context.pushNamed(
                      '/bili/video',
                      arguments: BiliVideoRouteArgs.fromSummary(
                        video,
                        startupTrace: trace,
                      ),
                    );
                  }
                : null,
            trailing: IconButton(
              tooltip: '移除',
              onPressed: _store.busy || video.aid <= 0
                  ? null
                  : () => _mutate(() => _store.remove(video.aid)),
              icon: const Icon(Icons.playlist_remove_rounded),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _store,
    builder: (context, _) => Scaffold(
      appBar: AppBar(
        title: const Text('稍后再看'),
        actions: [
          TextButton(
            onPressed:
                _store.items?.isNotEmpty == true &&
                    !_store.busy &&
                    _store.error == null
                ? _confirmClear
                : null,
            child: const Text('清空'),
          ),
        ],
      ),
      body: _body(),
    ),
  );
}
