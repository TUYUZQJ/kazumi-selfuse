import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/widget/image_preview.dart';
import 'package:kazumi/pages/bili/bili_video_page.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_activity_list.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_formatters.dart';
import 'package:kazumi/services/bili/bili_activity.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_models.dart';

class BiliDynamicPage extends StatelessWidget {
  const BiliDynamicPage({super.key, required this.auth});

  final BiliAuthService auth;

  @override
  Widget build(BuildContext context) =>
      BiliActivityList<BiliDynamicEntry, String>(
        title: '动态',
        auth: auth,
        fetch: BiliActivityService(auth.client).dynamics,
        idOf: (entry) => entry.id,
        itemBuilder: (context, entry, _, _) => Card(
          key: ValueKey(entry.id),
          margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: _DynamicContent(entry: entry),
          ),
        ),
      );
}

class _DynamicContent extends StatelessWidget {
  const _DynamicContent({required this.entry});

  final BiliDynamicEntry entry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final video = entry.video;
    final original = entry.original;
    final time = entry.publishedLabel.isNotEmpty
        ? entry.publishedLabel
        : entry.publishedAt > 0
        ? DateTime.fromMillisecondsSinceEpoch(
            entry.publishedAt * 1000,
          ).toString().substring(0, 16)
        : '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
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
                  Text(entry.name, style: theme.textTheme.titleSmall),
                  if (time.isNotEmpty)
                    Text(time, style: theme.textTheme.bodySmall),
                ],
              ),
            ),
          ],
        ),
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
            child: _DynamicImages(images: entry.images),
          ),
        if (video != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: BiliActivityVideoTile(
              video: video,
              onTap: video.aid > 0 || video.bvid.isNotEmpty
                  ? () => context.pushNamed(
                      '/bili/video',
                      arguments: BiliVideoRouteArgs.fromSummary(video),
                    )
                  : null,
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
                      _DynamicContent(entry: original),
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

class _DynamicImages extends StatelessWidget {
  const _DynamicImages({required this.images});

  final List<String> images;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      const spacing = 4.0;
      // 固定三列：宽屏按可用宽度放大、窄屏压缩，避免出现第 4 列
      final size = (constraints.maxWidth - 2 * spacing) / 3;
      return Wrap(
        spacing: spacing,
        runSpacing: spacing,
        children: [
          for (var index = 0; index < images.length; index++)
            InkWell(
              onTap: () => ImageViewer.show(
                context,
                imageUrls: images,
                initialIndex: index,
              ),
              child: NetworkImgLayer(
                src: images[index],
                width: size,
                height: size,
              ),
            ),
        ],
      );
    },
  );
}
