import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:kazumi/services/logging/logger.dart';

/// 采集当前活跃网卡的网段/地址指纹（非回环、非链路本地），用于区分同类型网络切换
/// （例如家庭 Wi-Fi 切换到其他局域网 Wi-Fi）。无常驻轮询，仅在事件触发时调用。
Future<String?> defaultNetworkFingerprintLoader() async {
  try {
    final interfaces = await NetworkInterface.list(
      includeLoopback: false,
      includeLinkLocal: false,
    );
    final tokens = <String>{};
    for (final iface in interfaces) {
      for (final addr in iface.addresses) {
        final token = formatAddressFingerprintToken(addr);
        if (token != null) {
          tokens.add('${iface.name}:$token');
        }
      }
    }
    if (tokens.isEmpty) {
      return null;
    }
    final sorted = tokens.toList()..sort();
    return sorted.join('|');
  } catch (_) {
    return null;
  }
}

/// 将网卡地址转为稳定指纹片段：
/// - IPv4 保留完整接口地址（同时覆盖跨网段与同网段不同路由器 DHCP 分配变化）；
/// - IPv6 保留 `/64` 前缀（避免同一 Wi-Fi 下隐私临时地址轮换造成误判）。
@visibleForTesting
String? formatAddressFingerprintToken(InternetAddress address) {
  if (address.isLoopback || address.isLinkLocal) {
    return null;
  }
  final bytes = address.rawAddress;
  if (address.type == InternetAddressType.IPv4 && bytes.length == 4) {
    return 'v4:${bytes[0]}.${bytes[1]}.${bytes[2]}.${bytes[3]}';
  }
  if (address.type == InternetAddressType.IPv6 && bytes.length == 16) {
    final parts = <String>[
      for (var i = 0; i < 8; i += 2)
        ((bytes[i] << 8) | bytes[i + 1]).toRadixString(16),
    ];
    return 'v6:${parts.join(':')}/64';
  }
  return null;
}

/// 基于 `connectivity_plus` 与应用前后台生命周期事件驱动的网络切换监听器（无常驻轮询）。
///
/// - 网络类型集合变化（如 Wi-Fi ↔ 移动网络、开关 VPN）：立即清除服务探测缓存。
/// - 同类型网络切换（如 Wi-Fi → 另一个网段的 Wi-Fi）：比对网卡网段/SSID 指纹，
///   变化时触发失效；若平台无法读取网段标识，则退化为「回到前台后强制失效一次短期缓存」。
class NetworkConnectivityMonitor extends ChangeNotifier {
  NetworkConnectivityMonitor._({
    Stream<List<ConnectivityResult>>? connectivityStream,
    Future<List<ConnectivityResult>> Function()? initialConnectivityLoader,
    Future<String?> Function()? networkFingerprintLoader,
    bool observeAppLifecycle = true,
  }) : _streamOverride = connectivityStream,
       _initialConnectivityLoader = initialConnectivityLoader,
       _networkFingerprintLoader = networkFingerprintLoader,
       _observeAppLifecycle = observeAppLifecycle;

  /// 全局单例。
  static final NetworkConnectivityMonitor instance =
      NetworkConnectivityMonitor._(
        networkFingerprintLoader: defaultNetworkFingerprintLoader,
        observeAppLifecycle: true,
      );

  @visibleForTesting
  factory NetworkConnectivityMonitor.forTest({
    Stream<List<ConnectivityResult>>? connectivityStream,
    Future<List<ConnectivityResult>> Function()? initialConnectivityLoader,
    Future<String?> Function()? networkFingerprintLoader,
    bool observeAppLifecycle = false,
  }) {
    return NetworkConnectivityMonitor._(
      connectivityStream: connectivityStream,
      initialConnectivityLoader: initialConnectivityLoader,
      networkFingerprintLoader: networkFingerprintLoader,
      observeAppLifecycle: observeAppLifecycle,
    );
  }

  final Stream<List<ConnectivityResult>>? _streamOverride;
  final Future<List<ConnectivityResult>> Function()? _initialConnectivityLoader;
  final Future<String?> Function()? _networkFingerprintLoader;
  final bool _observeAppLifecycle;
  final Set<VoidCallback> _invalidationHooks = <VoidCallback>{};
  StreamSubscription<List<ConnectivityResult>>? _subscription;
  _MonitorLifecycleObserver? _lifecycleObserver;
  Set<ConnectivityResult>? _lastSignature;
  String? _lastNetworkFingerprint;
  bool _wasBackgrounded = false;
  int _sessionGeneration = 0;
  int _fingerprintCheckSeq = 0;
  Future<void>? _initialFingerprintFuture;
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
  ///
  /// 启动时主动查询一次当前连接状态与网段指纹作为基线，避免 Android/Windows/Linux 上
  /// `onConnectivityChanged` 首次事件即为用户真实切网时被误当成基线吞掉。
  void start() {
    if (_subscription != null) {
      return;
    }
    _sessionGeneration++;
    final generation = _sessionGeneration;
    try {
      final stream = _streamOverride ?? Connectivity().onConnectivityChanged;
      _subscription = stream.listen(
        handleConnectivityResults,
        onError: (Object error) {
          KazumiLogger().w('NetworkMonitor: 网络状态变化监听异常 $error');
        },
      );
      if (_observeAppLifecycle) {
        _attachLifecycleObserver();
      }
      final loader = _initialConnectivityLoader ??
          (_streamOverride == null ? Connectivity().checkConnectivity : null);
      if (loader != null) {
        unawaited(_seedInitialBaseline(loader, generation));
      } else if (_networkFingerprintLoader != null) {
        unawaited(_seedInitialFingerprint(generation));
      }
    } catch (error) {
      KazumiLogger().w('NetworkMonitor: 启动网络监听失败 $error');
    }
  }

  void _attachLifecycleObserver() {
    if (_lifecycleObserver != null) {
      return;
    }
    try {
      final observer = _MonitorLifecycleObserver(handleAppLifecycleState);
      WidgetsBinding.instance.addObserver(observer);
      _lifecycleObserver = observer;
    } catch (_) {
      // 无 WidgetsBinding 的纯单元测试环境下静默跳过。
    }
  }

  void _detachLifecycleObserver() {
    final observer = _lifecycleObserver;
    _lifecycleObserver = null;
    if (observer == null) {
      return;
    }
    try {
      WidgetsBinding.instance.removeObserver(observer);
    } catch (_) {}
  }

  Future<void> _seedInitialBaseline(
    Future<List<ConnectivityResult>> Function() loader,
    int generation,
  ) async {
    try {
      final current = await loader();
      if (_subscription == null || generation != _sessionGeneration) {
        return;
      }
      _lastSignature ??= current.toSet();
    } catch (error) {
      KazumiLogger().w('NetworkMonitor: 读取初始网络状态失败 $error');
    }
    await _seedInitialFingerprint(generation);
  }

  Future<void> _seedInitialFingerprint(int generation) async {
    final fingerprintLoader = _networkFingerprintLoader;
    if (fingerprintLoader == null) {
      return;
    }
    final seq = ++_fingerprintCheckSeq;
    final task = () async {
      try {
        final fp = (await fingerprintLoader())?.trim();
        if (_subscription == null ||
            generation != _sessionGeneration ||
            seq != _fingerprintCheckSeq) {
          return;
        }
        if (fp != null && fp.isNotEmpty) {
          _lastNetworkFingerprint ??= fp;
        }
      } catch (error) {
        KazumiLogger().w('NetworkMonitor: 读取初始网段指纹失败 $error');
      }
    }();
    _initialFingerprintFuture = task;
    await task;
    if (identical(_initialFingerprintFuture, task)) {
      _initialFingerprintFuture = null;
    }
  }

  /// 停止监听（主要用于测试清理）。
  Future<void> stop() async {
    _sessionGeneration++;
    _fingerprintCheckSeq++;
    _initialFingerprintFuture = null;
    final sub = _subscription;
    _subscription = null;
    _lastSignature = null;
    _lastNetworkFingerprint = null;
    _wasBackgrounded = false;
    _detachLifecycleObserver();
    await sub?.cancel();
  }

  /// 处理一次连接状态事件：
  /// - 连接类型集合变化时立即触发缓存清理；
  /// - 同类型网络（例如 Wi-Fi → Wi-Fi）时继续比对网卡网段/SSID 标识，
  ///   标识变化时同样触发一次失效。
  void handleConnectivityResults(List<ConnectivityResult> results) {
    final signature = results.toSet();
    final previous = _lastSignature;
    _lastSignature = signature;
    final generation = _sessionGeneration;

    // 首次收到基线事件时不误清缓存，但同步捕获网段指纹基线
    if (previous == null) {
      if (_networkFingerprintLoader != null && _lastNetworkFingerprint == null) {
        unawaited(_seedInitialFingerprint(generation));
      }
      return;
    }

    if (setEquals(previous, signature)) {
      if (_networkFingerprintLoader != null) {
        unawaited(
          _checkFingerprintTransition(
            generation: generation,
            trigger: '同类型网络事件 (${_formatSignature(signature)})',
            invalidateWhenUnavailable: false,
          ),
        );
      }
      return;
    }

    // 连接类型集合实际变化（含切到 none）时立即失效，并刷新网段指纹
    _networkRevision++;
    KazumiLogger().i(
      'NetworkMonitor: 网络连接变化 (${_formatSignature(previous)} → '
      '${_formatSignature(signature)})，已清除服务探测缓存以按局域网优先重探',
    );
    _dispatchInvalidation();
    if (_networkFingerprintLoader != null) {
      unawaited(_refreshFingerprintBaseline(generation));
    }
  }

  /// 处理应用前后台切换事件（事件驱动，无轮询）。
  void handleAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.inactive:
        _wasBackgrounded = true;
      case AppLifecycleState.resumed:
        if (_wasBackgrounded) {
          _wasBackgrounded = false;
          unawaited(handleAppResumed());
        }
      case AppLifecycleState.detached:
        break;
    }
  }

  /// 回到前台时的网络核验：
  /// - 能获取网段/SSID 标识时，仅在标识发生变化时清理缓存；
  /// - 无法获取标识时，退化为「回到前台强制失效一次短期缓存」，覆盖后台切 Wi-Fi 场景。
  Future<bool> handleAppResumed() {
    return _checkFingerprintTransition(
      generation: _sessionGeneration,
      trigger: '应用回到前台',
      invalidateWhenUnavailable: true,
    );
  }

  Future<void> _refreshFingerprintBaseline(int generation) async {
    final loader = _networkFingerprintLoader;
    if (loader == null) return;
    final seq = ++_fingerprintCheckSeq;
    try {
      final fp = (await loader())?.trim();
      if (generation != _sessionGeneration || seq != _fingerprintCheckSeq) {
        return;
      }
      _lastNetworkFingerprint = (fp != null && fp.isNotEmpty) ? fp : null;
    } catch (_) {}
  }

  Future<bool> _checkFingerprintTransition({
    required int generation,
    required String trigger,
    required bool invalidateWhenUnavailable,
  }) async {
    final pendingSeed = _initialFingerprintFuture;
    if (pendingSeed != null) {
      try {
        await pendingSeed;
      } catch (_) {}
      if (generation != _sessionGeneration) {
        return false;
      }
    }
    final seq = ++_fingerprintCheckSeq;
    final loader = _networkFingerprintLoader;
    String? currentFp;
    if (loader != null) {
      try {
        final raw = (await loader())?.trim();
        if (raw != null && raw.isNotEmpty) {
          currentFp = raw;
        }
      } catch (error) {
        KazumiLogger().w('NetworkMonitor: 读取网段指纹失败 $error');
      }
    }
    if (generation != _sessionGeneration || seq != _fingerprintCheckSeq) {
      return false;
    }

    if (currentFp == null) {
      if (!invalidateWhenUnavailable) {
        return false;
      }
      _networkRevision++;
      KazumiLogger().i(
        'NetworkMonitor: $trigger且无法获取网段/SSID标识，已执行一次短期探测缓存失效',
      );
      _dispatchInvalidation();
      return true;
    }

    final previousFp = _lastNetworkFingerprint;
    _lastNetworkFingerprint = currentFp;
    if (previousFp == null) {
      if (invalidateWhenUnavailable) {
        _networkRevision++;
        KazumiLogger().i(
          'NetworkMonitor: $trigger首次建立网段指纹，已执行一次短期探测缓存失效',
        );
        _dispatchInvalidation();
        return true;
      }
      return false;
    }

    if (previousFp == currentFp) {
      return false;
    }

    _networkRevision++;
    KazumiLogger().i(
      'NetworkMonitor: $trigger检测到网段/网络标识变化，已清除服务探测缓存以重新探测',
    );
    _dispatchInvalidation();
    return true;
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
    _sessionGeneration++;
    _subscription?.cancel();
    _subscription = null;
    _detachLifecycleObserver();
    _invalidationHooks.clear();
    super.dispose();
  }
}

class _MonitorLifecycleObserver with WidgetsBindingObserver {
  _MonitorLifecycleObserver(this.onStateChanged);

  final ValueChanged<AppLifecycleState> onStateChanged;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    onStateChanged(state);
  }
}
