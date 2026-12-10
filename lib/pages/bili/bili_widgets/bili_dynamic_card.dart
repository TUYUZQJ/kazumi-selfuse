// B 站可复用动态卡片组件（支持图文九宫格、视频卡片、转发原动态与作者点击回调）。

import 'package:flutter/material.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_activity_list.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_formatters.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_image_grid.dart';
import 'package:kazumi/services/bili/bili_models.dart';

/// 点击动态作者头像或昵称时的回调（传递 UP 主 mid、昵称与头像地址）。
typedef BiliDynamicAuthorTapCallback =
    void Function(int mid, String name, String avatar);

/// 可复用的 B 站动态卡片，供用户空间动态列表与关注动态页共用。
class BiliDynamicCard extends StatelessWidget {
  const BiliDynamicCard({
    super.key,
    required this.entry,
    this.onAuthorTap,
    this.onVideoTap,
    this.margin = const EdgeInsets.fromLTRB(12, 8, 12, 4),
  });

  final BiliDynamicEntry entry;
  final BiliDynamicAuthorTapCallback? onAuthorTap;
  final ValueChanged<BiliVideoSummary>? onVideoTap;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    return Card(
      key: ValueKey<String>('bili_dynamic_card_${entry.id}'),
      margin: margin,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: _BiliDynamicContent(
          entry: entry,
          onAuthorTap: onAuthorTap,
          onVideoTap: onVideoTap,
        ),
      ),
    );
  }
}

class _BiliDynamicContent extends StatelessWidget {
  const _BiliDynamicContent({
    required this.entry,
    this.onAuthorTap,
    this.onVideoTap,
  });

  final BiliDynamicEntry entry;
  final BiliDynamicAuthorTapCallback? onAuthorTap;
  final ValueChanged<BiliVideoSummary>? onVideoTap;

  String _formatPublishTime() {
    if (entry.publishedLabel.isNotEmpty) {
      return entry.publishedLabel;
    }
    if (entry.publishedAt > 0) {
      return DateTime.fromMillisecondsSinceEpoch(
        entry.publishedAt * 1000,
      ).toString().substring(0, 16);
    }
    return '';
  }

  Widget _buildAuthorHeader(BuildContext context, String time) {
    final theme = Theme.of(context);
    final row = Row(
      children: [
        NetworkImgLayer(
          src: entry.avatar,
          width: 38,
          height: 38,
          type: 'avatar',
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                entry.name,
                style: theme.textTheme.titleSmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (time.isNotEmpty)
                Text(
                  time,
                  style: theme.textTheme.bodySmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
            ],
          ),
        ),
      ],
    );

    if (entry.mid > 0 && onAuthorTap != null) {
      return InkWell(
        key: ValueKey<String>('bili_dynamic_author_${entry.id}_${entry.mid}'),
        borderRadius: BorderRadius.circular(8),
        onTap: () => onAuthorTap!(entry.mid, entry.name, entry.avatar),
        child: row,
      );
    }
    return row;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final video = entry.video;
    final original = entry.original;
    final time = _formatPublishTime();
    final canOpenVideo =
        video != null &&
        onVideoTap != null &&
        (video.aid > 0 || video.bvid.isNotEmpty);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildAuthorHeader(context, time),
        if (entry.title.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(entry.title, style: theme.textTheme.titleSmall),
          ),
        if (entry.body.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(entry.body),
          ),
        if (entry.images.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: BiliImageGrid(images: entry.images),
          ),
        if (video != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: BiliActivityVideoTile(
              video: video,
              onTap: canOpenVideo ? () => onVideoTap!(video) : null,
              detail: video.duration > 0
                  ? formatBiliDuration(video.duration)
                  : '',
            ),
          ),
        if (entry.isForward)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Material(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      original == null ? '原动态不可见' : '转发动态',
                      style: theme.textTheme.labelMedium,
                    ),
                    if (original != null) ...[
                      const SizedBox(height: 8),
                      _BiliDynamicContent(
                        entry: original,
                        onAuthorTap: onAuthorTap,
                        onVideoTap: onVideoTap,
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
}
