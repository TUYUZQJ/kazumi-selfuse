import 'package:flutter/material.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/widget/image_preview.dart';

/// 动态与评论共用三列缩略图，点按后从当前图片打开预览。
class BiliImageGrid extends StatelessWidget {
  const BiliImageGrid({super.key, required this.images});

  final List<String> images;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      const spacing = 4.0;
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
              child: Semantics(
                image: true,
                label: '查看图片 ${index + 1}',
                child: NetworkImgLayer(
                  src: images[index],
                  width: size,
                  height: size,
                ),
              ),
            ),
        ],
      );
    },
  );
}
