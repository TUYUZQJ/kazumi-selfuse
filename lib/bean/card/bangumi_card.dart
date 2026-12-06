import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';

// 视频卡片 - 垂直布局
class BangumiCardV extends StatelessWidget {
  const BangumiCardV({
    super.key,
    required this.bangumiItem,
    this.cardWidth,
    this.cardHeight,
  });

  final BangumiItem bangumiItem;
  final double? cardWidth;
  final double? cardHeight;

  Widget _buildCover(double width, double height) {
    return Hero(
      transitionOnUserGestures: true,
      flightShuttleBuilder: NetworkImgLayer.heroFlightShuttleBuilder,
      tag: bangumiItem.id,
      child: NetworkImgLayer(
        src: bangumiItem.images['large'] ?? '',
        width: width,
        height: height,
        borderRadius: BorderRadius.zero,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final fixedWidth = cardWidth;
    final fixedHeight = cardHeight;
    return Card(
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      child: InkWell(
        onTap: () => context.pushNamed('/info/', arguments: bangumiItem),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 0.65,
              child: fixedWidth != null && fixedHeight != null
                  ? _buildCover(fixedWidth, fixedHeight)
                  : LayoutBuilder(
                      builder: (context, constraints) => _buildCover(
                        constraints.maxWidth,
                        constraints.maxHeight,
                      ),
                    ),
            ),
            BangumiContent(bangumiItem: bangumiItem),
          ],
        ),
      ),
    );
  }
}

class BangumiContent extends StatelessWidget {
  const BangumiContent({super.key, required this.bangumiItem});

  final BangumiItem bangumiItem;

  @override
  Widget build(BuildContext context) {
    final textScaler =
        MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.1);
    final style = DefaultTextStyle.of(context).style.copyWith(
      fontWeight: FontWeight.w500,
      letterSpacing: 0.3,
    );

    return Expanded(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(5, 3, 5, 1),
        child: Text(
          bangumiItem.nameCn == '' ? bangumiItem.name : bangumiItem.nameCn,
          textAlign: TextAlign.start,
          style: style,
          textScaler: textScaler,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }
}
