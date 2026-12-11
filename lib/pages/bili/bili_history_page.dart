import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/pages/bili/bili_playback_adapter.dart';
import 'package:kazumi/pages/bili/bili_player_page.dart';
import 'package:kazumi/pages/bili/bili_video_page.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_activity_list.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_formatters.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_toview_button.dart';
import 'package:kazumi/services/bili/bili_activity.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_toview_store.dart';
import 'package:kazumi/services/bili/bili_video.dart';

String biliHistoryDay(DateTime viewedAt, DateTime now) {
  final date = DateUtils.dateOnly(viewedAt.toLocal());
  final today = DateUtils.dateOnly(now.toLocal());
  if (date == today) return '今天';
  if (date == DateTime(today.year, today.month, today.day - 1)) return '昨天';
  return '更早';
}

class BiliHistoryPage extends StatelessWidget {
  const BiliHistoryPage({super.key, required this.toview});

  final BiliToviewStore toview;

  @override
  Widget build(BuildContext context) {
    final activity = BiliActivityService(toview.auth.client);
    return BiliActivityList<BiliHistoryEntry, BiliHistoryCursor>(
      title: '观看历史',
      auth: toview.auth,
      fetch: activity.history,
      idOf: (entry) => entry.deletionKey,
      itemBuilder: (context, entry, previous, remove) {
        final now = DateTime.now();
        final day = biliHistoryDay(entry.viewedAt, now);
        return Column(
          key: ValueKey(entry.deletionKey),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (previous == null ||
                day != biliHistoryDay(previous.viewedAt, now))
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                child: Text(day, style: Theme.of(context).textTheme.titleSmall),
              ),
            _HistoryTile(
              entry: entry,
              toview: toview,
              onDelete: () async {
                await activity.deleteHistory(entry.deletionKey);
                remove();
              },
            ),
          ],
        );
      },
    );
  }
}

class _HistoryTile extends StatefulWidget {
  const _HistoryTile({
    required this.entry,
    required this.toview,
    required this.onDelete,
  });

  final BiliHistoryEntry entry;
  final BiliToviewStore toview;
  final Future<void> Function() onDelete;

  @override
  State<_HistoryTile> createState() => _HistoryTileState();
}

class _HistoryTileState extends State<_HistoryTile> {
  bool _deleting = false;

  static BiliVideoService? _tryInjectVideoService() {
    try {
      return inject<BiliVideoService>();
    } catch (_) {
      return null;
    }
  }

  void _open() {
    final entry = widget.entry;
    final video = entry.video;
    final start = Duration(seconds: entry.progress < 0 ? 0 : entry.progress);
    final videoService = _tryInjectVideoService();
    if (entry.business == 'pgc') {
      final trace = BiliPlaybackStartupTrace(
        videoKey: 'ep:${entry.episodeId}:cid:${video.cid}',
      );
      if (videoService != null && (entry.episodeId > 0 || video.cid > 0)) {
        unawaited(
          videoService.prefetchBangumiPlayUrl(
            epId: entry.episodeId > 0 ? entry.episodeId : null,
            cid: video.cid > 0 ? video.cid : null,
            aid: video.aid > 0 ? video.aid : null,
          ),
        );
      }
      context.pushNamed(
        '/bili/player',
        arguments: BiliPlayerRouteArgs(
          aid: video.aid,
          cid: video.cid,
          epId: entry.episodeId,
          seasonId: entry.seasonId > 0 ? entry.seasonId : null,
          isBangumi: true,
          title: video.title,
          cover: video.cover,
          initialPosition: start,
          startupTrace: trace,
        ),
      );
    } else {
      final trace = BiliPlaybackStartupTrace(
        videoKey:
            '${video.bvid.isNotEmpty ? video.bvid : 'av${video.aid}'}:${video.cid}',
      );
      if (videoService != null) {
        unawaited(videoService.prefetchVideoSummary(video));
      }
      context.pushNamed(
        '/bili/video',
        arguments: BiliVideoRouteArgs.fromSummary(
          video,
          initialPosition: start,
          startupTrace: trace,
        ),
      );
    }
  }

  Future<void> _delete() async {
    setState(() => _deleting = true);
    try {
      await widget.onDelete();
    } catch (error) {
      if (mounted) showBiliActivityError(context, error);
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final video = entry.video;
    final canPlay = entry.business == 'pgc'
        ? entry.episodeId > 0
        : video.aid > 0 || video.bvid.isNotEmpty;
    final progress = entry.progress == -1
        ? '已看完'
        : formatBiliDuration(entry.progress);
    return BiliActivityVideoTile(
      video: video,
      onTap: canPlay ? _open : null,
      detail: '$progress / ${formatBiliDuration(video.duration)}',
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (canPlay && entry.business == 'archive')
            BiliToviewButton(
              store: widget.toview,
              video: video,
              onLogin: () => context.pushNamed('/bili/login'),
            ),
          IconButton(
            tooltip: '删除历史记录',
            onPressed: _deleting ? null : _delete,
            icon: const Icon(Icons.delete_outline),
          ),
        ],
      ),
    );
  }
}
