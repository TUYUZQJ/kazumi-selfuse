import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/widget/empty_state_widget.dart';
import 'package:kazumi/bean/widget/network_failure_state.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_formatters.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_video_card.dart';
import 'package:kazumi/services/bili/bili_activity.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_models.dart';

bool biliNeedsLogin(Object? error) =>
    error is BiliException && error.kind == BiliErrorKind.unauthorized;

class BiliActivityLogin extends StatelessWidget {
  const BiliActivityLogin(this.title, {super.key});

  final String title;

  @override
  Widget build(BuildContext context) => Center(
    child: FilledButton.icon(
      onPressed: () => context.pushNamed('/bili/login'),
      icon: const Icon(Icons.login_rounded),
      label: Text('登录后查看$title'),
    ),
  );
}

const biliActivityEmpty = GeneralEmptyState(
  icon: Icons.inbox_outlined,
  title: '还没有记录',
);

class BiliActivityError extends StatelessWidget {
  const BiliActivityError(this.error, this.retry, {super.key});

  final Object error;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) => NetworkFailureView(
    failure: biliErrorToNetworkFailure(error),
    scope: NetworkFailureScope.bili,
    onRetry: retry,
  );
}

void showBiliActivityError(BuildContext context, Object error) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(biliErrorToNetworkFailure(error).message),
      action: biliNeedsLogin(error)
          ? SnackBarAction(
              label: '扫码登录',
              onPressed: () => context.pushNamed('/bili/login'),
            )
          : null,
    ),
  );
}

class BiliActivityVideoTile extends StatelessWidget {
  const BiliActivityVideoTile({
    super.key,
    required this.video,
    required this.onTap,
    this.detail = '',
    this.trailing,
  });

  final BiliVideoSummary video;
  final VoidCallback? onTap;
  final String detail;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => ListTile(
    onTap: onTap,
    leading: NetworkImgLayer(src: video.cover, width: 96, height: 54),
    title: Text(video.title, maxLines: 2, overflow: TextOverflow.ellipsis),
    subtitle: Text(
      [video.owner.name, detail].where((text) => text.isNotEmpty).join('\n'),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    ),
    trailing: trailing,
  );
}

/// 历史和动态共用游标推进、去重以及等待/错误/登录状态。
class BiliActivityList<T, C> extends StatefulWidget {
  const BiliActivityList({
    super.key,
    required this.title,
    required this.auth,
    required this.fetch,
    required this.idOf,
    required this.itemBuilder,
  });

  final String title;
  final BiliAuthService auth;
  final Future<BiliCursorPage<T, C>> Function(C?, CancelToken) fetch;
  final String Function(T) idOf;
  final Widget Function(BuildContext, T, T?, VoidCallback remove) itemBuilder;

  @override
  State<BiliActivityList<T, C>> createState() => _BiliActivityListState<T, C>();
}

class _BiliActivityListState<T, C> extends State<BiliActivityList<T, C>> {
  final _items = <T>[];
  final _seen = <String>{};
  final _usedCursors = <C>{};
  final _deleted = <String>{};
  late String _session;
  CancelToken _token = CancelToken();
  C? _next;
  Object? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _session = widget.auth.credentials.sessdata;
    widget.auth.addListener(_onAuthChanged);
    _load();
  }

  void _onAuthChanged() {
    final session = widget.auth.credentials.sessdata;
    if (session == _session) return;
    _session = session;
    _token.cancel();
    _token = CancelToken();
    _busy = false;
    _load(refresh: true);
  }

  Future<void> _load({bool refresh = false}) async {
    if (_busy) return;
    setState(() {
      if (refresh) {
        _items.clear();
        _seen.clear();
        _usedCursors.clear();
        _deleted.clear();
        _next = null;
      }
      _error = null;
      _busy = widget.auth.isLoggedIn;
    });
    if (!_busy) return;
    final token = _token;
    try {
      // 一页可能只有已见条目或非视频记录，继续推进游标直到有内容可展示。
      var appended = false;
      do {
        final page = await widget.fetch(_next, token);
        if (!mounted || token.isCancelled) return;
        setState(() {
          for (final item in page.items) {
            final id = widget.idOf(item);
            if (!_deleted.contains(id) && (id.isEmpty || _seen.add(id))) {
              _items.add(item);
              appended = true;
            }
          }
          final next = page.next;
          _next = next != null && _usedCursors.add(next) ? next : null;
        });
      } while (!appended && _next != null);
    } catch (error) {
      if (mounted && !token.isCancelled) setState(() => _error = error);
    } finally {
      if (mounted && !token.isCancelled) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    widget.auth.removeListener(_onAuthChanged);
    _token.cancel();
    super.dispose();
  }

  Widget _body() {
    final error = _error;
    if (!widget.auth.isLoggedIn || biliNeedsLogin(error)) {
      return BiliActivityLogin(widget.title);
    }
    if (_items.isEmpty) {
      if (_busy) return const BiliListSkeleton();
      if (error != null) return BiliActivityError(error, _load);
      // 保留可下拉刷新的空列表。
      if (_next == null) {
        return RefreshIndicator(
          onRefresh: () => _load(refresh: true),
          child: ListView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            itemCount: 1,
            itemBuilder: (context, _) => SizedBox(
              height: MediaQuery.sizeOf(context).height * .5,
              child: biliActivityEmpty,
            ),
          ),
        );
      }
    }
    final token = _token;
    final hasFooter = _next != null || error != null || _busy;
    return RefreshIndicator(
      onRefresh: () => _load(refresh: true),
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (notification) {
          if (notification.depth == 0 &&
              (notification.scrollDelta ?? 0) > 0 &&
              notification.metrics.extentAfter < 240 &&
              _next != null &&
              error == null) {
            _load();
          }
          return false;
        },
        child: ListView.builder(
          physics: const AlwaysScrollableScrollPhysics(),
          itemCount: _items.length + (hasFooter ? 1 : 0),
          itemBuilder: (context, index) {
            if (index == _items.length) {
              if (error != null) {
                return Padding(
                  padding: const EdgeInsets.all(12),
                  child: NetworkFailureBanner(
                    failure: biliErrorToNetworkFailure(error),
                    scope: NetworkFailureScope.bili,
                    onRetry: _load,
                  ),
                );
              }
              return Center(
                child: _busy
                    ? const Padding(
                        padding: EdgeInsets.all(16),
                        child: CircularProgressIndicator(),
                      )
                    : TextButton(onPressed: _load, child: const Text('加载更多')),
              );
            }
            final item = _items[index];
            return widget.itemBuilder(
              context,
              item,
              index > 0 ? _items[index - 1] : null,
              () {
                if (!mounted || token.isCancelled) return;
                final id = widget.idOf(item);
                setState(() {
                  _deleted.add(id);
                  _items.removeWhere((entry) => widget.idOf(entry) == id);
                });
              },
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.title)),
    body: _body(),
  );
}
