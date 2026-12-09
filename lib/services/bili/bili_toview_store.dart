import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:kazumi/services/bili/bili_activity.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_models.dart';

/// 稍后再看列表与播放器使用同一份账号状态。服务端确认后才更新列表。
class BiliToviewStore extends ChangeNotifier {
  BiliToviewStore(this.auth)
    : _activity = BiliActivityService(auth.client),
      _session = auth.credentials.sessdata {
    auth.addListener(_onAuthChanged);
  }

  final BiliAuthService auth;
  final BiliActivityService _activity;
  String _session;
  List<BiliVideoSummary>? _items;
  Object? _error;
  bool _busy = false;
  CancelToken _token = CancelToken();
  bool get isLoggedIn => auth.isLoggedIn;
  List<BiliVideoSummary>? get items => _items;
  Object? get error => _error;
  bool get busy => _busy;

  bool contains(BiliVideoSummary video) =>
      _items?.any(
        (item) =>
            (video.aid > 0 && item.aid == video.aid) ||
            (video.bvid.isNotEmpty && item.bvid == video.bvid),
      ) ??
      false;

  void _onAuthChanged() {
    final session = auth.credentials.sessdata;
    if (session == _session) return;
    _session = session;
    _token.cancel();
    _token = CancelToken();
    _items = null;
    _error = null;
    _busy = false;
    notifyListeners();
  }

  Future<void> load({bool refresh = false}) async {
    if (!isLoggedIn ||
        busy ||
        (!refresh && (_items != null || _error != null))) {
      return;
    }
    final token = _token;
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      final items = await _activity.toview(token);
      if (!token.isCancelled) _items = List.unmodifiable(items);
    } catch (error) {
      if (!token.isCancelled) _error = error;
    } finally {
      if (!token.isCancelled) {
        _busy = false;
        notifyListeners();
      }
    }
  }

  Future<void> add(BiliVideoSummary video) => _mutate(() async {
    if (contains(video)) return items;
    await _activity.addToview(video);
    // 只有 BVID 的条目 aid 为 0：直接缓存会让移除按钮失效，必须回读服务端拿到真实 aid
    if (video.aid <= 0) {
      try {
        final refreshed = await _activity.toview(_token);
        return List<BiliVideoSummary>.unmodifiable(refreshed);
      } catch (_) {
        return items;
      }
    }
    return [video, ...?items];
  });

  Future<void> remove(int aid) => _mutate(() async {
    await _activity.removeToview(aid);
    return items?.where((video) => video.aid != aid).toList();
  });

  Future<void> clear() => _mutate(() async {
    await _activity.clearToview();
    return [];
  });

  Future<void> _mutate(
    Future<List<BiliVideoSummary>?> Function() operation,
  ) async {
    if (busy || !isLoggedIn || _items == null) return;
    final token = _token;
    _busy = true;
    notifyListeners();
    try {
      if (token.isCancelled) return;
      final next = await operation();
      if (!token.isCancelled && next != null) _items = List.unmodifiable(next);
    } catch (_) {
      if (!token.isCancelled) rethrow;
    } finally {
      if (!token.isCancelled) {
        _busy = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    auth.removeListener(_onAuthChanged);
    _token.cancel();
    super.dispose();
  }
}
