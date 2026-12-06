import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:kazumi/services/logging/logger.dart';

/// 基于 `connectivity_plus` 事件驱动的网络切换监听器（无常驻轮询）。
///
/// 当设备网络状态发生实际变化（例如 Wi-Fi ↔ 移动网络、开关 Tailscale VPN）时，
/// 通知各服务清除旧的探测缓存/失败记录，使下一次请求重新按「局域网优先」排序探测。
class NetworkConnectivityMonitor extends ChangeNotifier {
  NetworkConnectivityMonitor._({
    Stream<List<ConnectivityResult>>? connectivityStream,
  }) : _streamOverride = connectivityStream;

  /// 全局单例。
  static final NetworkConnectivityMonitor instance =
      NetworkConnectivityMonitor._();

  @visibleForTesting
  factory NetworkConnectivityMonitor.forTest({
    Stream<List<ConnectivityResult>>? connectivityStream,
  }) {
    return NetworkConnectivityMonitor._(
      connectivityStream: connectivityStream,
    );
  }

  final Stream<List<ConnectivityResult>>? _streamOverride;
  final Set<VoidCallback> _invalidationHooks = <VoidCallback>{};
  StreamSubscription<List<ConnectivityResult>>? _subscription;
  Set<ConnectivityResult>? _lastSignature;
  int _networkRevision = 0;

  /// 网络切换递增版本号，每次有效网络状态变更 +1。
  int get networkRevision => _networkRevision;

  bool get isListening => _subscription != null;

  /// 注册缓存失效回调（网络变化时触发）。返回取消注册函数。
  VoidCallback registerInvalidationHook(VoidCallback hook) {
    _invalidationHooks.add(hook);
    return () => _invalidationHooks.remove(hook);
  }

  /// 启动事件监听（幂等；不创建任何定时器或轮询）。
  void start() {
    if (_subscription != null) {
      return;
    }
    try {
      final stream = _streamOverride ?? Connectivity().onConnectivityChanged;
      _subscription = stream.listen(
        handleConnectivityResults,
        onError: (Object error) {
          KazumiLogger().w('NetworkMonitor: 网络状态变化监听异常 $error');
        },
      );
    } catch (error) {
      KazumiLogger().w('NetworkMonitor: 启动网络监听失败 $error');
    }
  }

  /// 停止监听（主要用于测试清理）。
  Future<void> stop() async {
    final sub = _subscription;
    _subscription = null;
    await sub?.cancel();
  }

  /// 处理一次连接状态事件；仅当连接类型集合实际变化时才触发缓存清理。
  void handleConnectivityResults(List<ConnectivityResult> results) {
    final signature = results.toSet();
    final previous = _lastSignature;
    _lastSignature = signature;

    // 首次收到基线事件时不误清缓存
    if (previous == null) {
      return;
    }
    if (setEquals(previous, signature)) {
      return;
    }

    // 仅从有网切到完全断网（none）时也清理，保证恢复网络后按局域网优先重新探测
    _networkRevision++;
    KazumiLogger().i(
      'NetworkMonitor: 网络连接变化 (${_formatSignature(previous)} → '
      '${_formatSignature(signature)})，已清除服务探测缓存以按局域网优先重探',
    );
    _dispatchInvalidation();
  }

  /// 手动触发一次缓存失效（供测试或用户切换主机时联动）。
  void invalidateAllProbeCaches() {
    _networkRevision++;
    _dispatchInvalidation();
  }

  void _dispatchInvalidation() {
    for (final hook in List<VoidCallback>.of(_invalidationHooks)) {
      try {
        hook();
      } catch (error) {
        KazumiLogger().w('NetworkMonitor: 清理探测缓存回调异常 $error');
      }
    }
    notifyListeners();
  }

  static String _formatSignature(Set<ConnectivityResult> signature) {
    if (signature.isEmpty) {
      return 'empty';
    }
    final names = signature.map((r) => r.name).toList()..sort();
    return names.join('+');
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _subscription = null;
    _invalidationHooks.clear();
    super.dispose();
  }
}
