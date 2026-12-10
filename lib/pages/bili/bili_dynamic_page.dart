import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/pages/bili/bili_playback_adapter.dart';
import 'package:kazumi/pages/bili/bili_user_page.dart';
import 'package:kazumi/pages/bili/bili_video_page.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_activity_list.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_dynamic_card.dart';
import 'package:kazumi/services/bili/bili_activity.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_video.dart';

class BiliDynamicPage extends StatelessWidget {
  const BiliDynamicPage({
    super.key,
    required this.auth,
    this.onOpenUser,
  });

  final BiliAuthService auth;
  final BiliDynamicAuthorTapCallback? onOpenUser;

  void _openUser(BuildContext context, int mid, String name, String avatar) {
    if (mid <= 0) return;
    if (onOpenUser != null) {
      onOpenUser!(mid, name, avatar);
      return;
    }
    context.pushNamed(
      '/bili/user',
      arguments: BiliUserRouteArgs(
        mid: mid,
        initialName: name,
        initialFace: avatar,
      ),
    );
  }

  void _openVideo(BuildContext context, BiliVideoSummary video) {
    final trace = BiliPlaybackStartupTrace(
      videoKey:
          '${video.bvid.isNotEmpty ? video.bvid : 'av${video.aid}'}:${video.cid}',
    );
    try {
      unawaited(inject<BiliVideoService>().prefetchVideoSummary(video));
    } catch (_) {}
    context.pushNamed(
      '/bili/video',
      arguments: BiliVideoRouteArgs.fromSummary(video, startupTrace: trace),
    );
  }

  @override
  Widget build(BuildContext context) =>
      BiliActivityList<BiliDynamicEntry, String>(
        title: '动态',
        auth: auth,
        fetch: BiliActivityService(auth.client).dynamics,
        idOf: (entry) => entry.id,
        itemBuilder: (context, entry, _, _) => BiliDynamicCard(
          key: ValueKey(entry.id),
          entry: entry,
          onAuthorTap: (mid, name, avatar) =>
              _openUser(context, mid, name, avatar),
          onVideoTap: (video) => _openVideo(context, video),
        ),
      );
}
