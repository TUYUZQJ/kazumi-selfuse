import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/widget/image_preview.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_image_saver.dart';

enum _BiliImageGridAction { save, preview }

/// 动态与评论共用三列缩略图：单击预览、长按菜单保存、右下角快捷角标一键保存。
class BiliImageGrid extends StatefulWidget {
  const BiliImageGrid({
    super.key,
    required this.images,
    this.imageSaver,
  });

  final List<String> images;
  final BiliImageSaver? imageSaver;

  @override
  State<BiliImageGrid> createState() => _BiliImageGridState();
}

class _BiliImageGridState extends State<BiliImageGrid> {
  final Set<int> _savingIndices = <int>{};
  BiliImageSaver? _cachedSaver;
  BiliClient? _ownedClient;

  @override
  void didUpdateWidget(covariant BiliImageGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageSaver != widget.imageSaver) {
      _cachedSaver = null;
      _ownedClient?.resetHttpClient();
      _ownedClient = null;
    }
  }

  @override
  void dispose() {
    _ownedClient?.resetHttpClient();
    _ownedClient = null;
    super.dispose();
  }

  BiliImageSaver _resolveSaver() {
    final explicit = widget.imageSaver;
    if (explicit != null) {
      return explicit;
    }
    final cached = _cachedSaver;
    if (cached != null) {
      return cached;
    }
    try {
      final injected = inject<BiliImageSaver>();
      _cachedSaver = injected;
      return injected;
    } catch (_) {}
    try {
      final client = inject<BiliClient>();
      final saver = BiliImageSaver(client);
      _cachedSaver = saver;
      return saver;
    } catch (_) {}
    final owned = BiliClient();
    _ownedClient = owned;
    final fallback = BiliImageSaver(owned);
    _cachedSaver = fallback;
    return fallback;
  }

  Future<void> _saveImage(int index) async {
    if (index < 0 ||
        index >= widget.images.length ||
        _savingIndices.contains(index)) {
      return;
    }
    final imageUrl = widget.images[index];
    setState(() => _savingIndices.add(index));
    try {
      final result = await _resolveSaver().saveImageUrl(imageUrl);
      if (!mounted) {
        return;
      }
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(
        SnackBar(content: Text(result.message)),
      );
    } finally {
      if (mounted) {
        setState(() => _savingIndices.remove(index));
      } else {
        _savingIndices.remove(index);
      }
    }
  }

  Future<void> _showImageActionsSheet(int index) async {
    if (index < 0 || index >= widget.images.length) {
      return;
    }
    final action = await showModalBottomSheet<_BiliImageGridAction>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.download_rounded),
              title: const Text('保存图片'),
              onTap: () => Navigator.of(sheetContext).pop(
                _BiliImageGridAction.save,
              ),
            ),
            ListTile(
              leading: const Icon(Icons.photo_outlined),
              title: const Text('查看原图'),
              onTap: () => Navigator.of(sheetContext).pop(
                _BiliImageGridAction.preview,
              ),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) {
      return;
    }
    switch (action) {
      case _BiliImageGridAction.save:
        await _saveImage(index);
      case _BiliImageGridAction.preview:
        await ImageViewer.show(
          context,
          imageUrls: widget.images,
          initialIndex: index,
        );
    }
  }

  Widget _buildSaveBadge(int index) {
    final isSaving = _savingIndices.contains(index);
    return Semantics(
      button: true,
      enabled: !isSaving,
      label: '保存图片 ${index + 1}',
      child: Tooltip(
        message: '保存图片',
        child: Material(
          color: Colors.black.withValues(alpha: 0.56),
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey<String>('bili_image_save_btn_$index'),
            // 保存进行中仍拦截点击，避免误穿透触发底层缩略图跳转预览。
            onTap: isSaving ? () {} : () => _saveImage(index),
            child: SizedBox(
              width: 26,
              height: 26,
              child: Center(
                child: isSaving
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            Colors.white,
                          ),
                        ),
                      )
                    : const Icon(
                        Icons.download_rounded,
                        size: 16,
                        color: Colors.white,
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      const spacing = 4.0;
      final rawSize = (constraints.maxWidth - 2 * spacing) / 3;
      final size = rawSize > 0 ? rawSize : 0.0;
      return Wrap(
        spacing: spacing,
        runSpacing: spacing,
        children: [
          for (var index = 0; index < widget.images.length; index++)
            SizedBox(
              width: size,
              height: size,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  InkWell(
                    onTap: () => ImageViewer.show(
                      context,
                      imageUrls: widget.images,
                      initialIndex: index,
                    ),
                    onLongPress: () => _showImageActionsSheet(index),
                    child: Semantics(
                      image: true,
                      label: '查看图片 ${index + 1}',
                      child: NetworkImgLayer(
                        src: widget.images[index],
                        width: size,
                        height: size,
                      ),
                    ),
                  ),
                  Positioned(
                    right: 4,
                    bottom: 4,
                    child: _buildSaveBadge(index),
                  ),
                ],
              ),
            ),
        ],
      );
    },
  );
}
