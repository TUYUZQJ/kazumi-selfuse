import 'package:flutter/material.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_activity_list.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_toview_store.dart';

class BiliToviewButton extends StatefulWidget {
  const BiliToviewButton({
    super.key,
    required this.store,
    required this.video,
    required this.onLogin,
    this.color,
  });

  final BiliToviewStore store;
  final BiliVideoSummary video;
  final VoidCallback onLogin;
  final Color? color;

  @override
  State<BiliToviewButton> createState() => _BiliToviewButtonState();
}

class _BiliToviewButtonState extends State<BiliToviewButton> {
  @override
  void initState() {
    super.initState();
    widget.store.addListener(_ensureLoaded);
    _ensureLoaded();
  }

  void _ensureLoaded() {
    if (!widget.store.isLoggedIn ||
        widget.store.items != null ||
        widget.store.busy ||
        widget.store.error != null) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.store.load();
    });
  }

  @override
  void dispose() {
    widget.store.removeListener(_ensureLoaded);
    super.dispose();
  }

  Future<void> _add() async {
    final store = widget.store;
    final video = widget.video;
    final session = store.auth.credentials.sessdata;
    if (!store.isLoggedIn || biliNeedsLogin(store.error)) {
      widget.onLogin();
      return;
    }
    if (store.error != null) {
      await store.load(refresh: true);
      if (!mounted || store.auth.credentials.sessdata != session) return;
      final error = store.error;
      if (error != null) {
        showBiliActivityError(context, error);
        return;
      }
    }
    try {
      await store.add(video);
    } catch (error) {
      if (mounted) showBiliActivityError(context, error);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) {
      final added = widget.store.contains(widget.video);
      return IconButton(
        tooltip: added ? '已加入稍后再看' : '加入稍后再看',
        onPressed: added || widget.store.busy ? null : _add,
        disabledColor: added
            ? widget.color ?? Theme.of(context).colorScheme.primary
            : null,
        color: widget.color,
        icon: Icon(added ? Icons.watch_later : Icons.watch_later_outlined),
      );
    },
  );
}
