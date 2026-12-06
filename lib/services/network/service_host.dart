import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:kazumi/request/core/network_config.dart';
import 'package:kazumi/services/storage/storage.dart';

/// 服务主机所属网络类型（按访问优先级排序：局域网 > Tailscale > 公网）。
enum ServiceHostType {
  lan('lan', '局域网', 0),
  tailscale('tailscale', 'Tailscale', 1),
  public('public', '公网', 2);

  const ServiceHostType(this.storageValue, this.displayName, this.priority);

  final String storageValue;
  final String displayName;
  final int priority;

  static ServiceHostType fromStorageValue(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final value in ServiceHostType.values) {
      if (value.storageValue == normalized) {
        return value;
      }
    }
    return ServiceHostType.public;
  }
}

final RegExp _invalidHostChars = RegExp(r'[\s\x00-\x1F\x7F]');
final RegExp _strictIpv4Pattern =
    RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$');
final RegExp _ipv4MappedIpv6Pattern = RegExp(
  r'^::ffff:(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})$',
  caseSensitive: false,
);

/// 规范化用户输入的主机字符串（剥离协议、端口、路径、首尾空白与 IPv6 方括号）。
///
/// 返回规范化后的小写纯主机名/IP；若输入非法则返回空字符串。
String normalizeServiceHost(String raw) {
  var trimmed = raw.trim();
  if (trimmed.isEmpty || _invalidHostChars.hasMatch(trimmed)) {
    return '';
  }

  Uri? parsed;
  if (trimmed.contains('://')) {
    parsed = Uri.tryParse(trimmed);
  } else if (trimmed.startsWith('[')) {
    parsed = Uri.tryParse('http://$trimmed');
  } else if (_looksLikeBareIpv6(trimmed)) {
    parsed = Uri.tryParse('http://[$trimmed]');
  } else {
    parsed = Uri.tryParse('http://$trimmed');
  }

  if (parsed == null) {
    return '';
  }

  var host = parsed.host.trim().toLowerCase();
  if (host.startsWith('[') && host.endsWith(']') && host.length > 2) {
    host = host.substring(1, host.length - 1);
  }
  while (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  if (host.isEmpty || _invalidHostChars.hasMatch(host)) {
    return '';
  }
  return host;
}

bool _looksLikeBareIpv6(String value) {
  if (value.contains('/')) {
    return false;
  }
  final firstColon = value.indexOf(':');
  if (firstColon == -1) {
    return false;
  }
  return value.indexOf(':', firstColon + 1) != -1;
}

List<int>? _parseStrictIpv4(String host) {
  final match = _strictIpv4Pattern.firstMatch(host);
  if (match == null) {
    return null;
  }
  final octets = <int>[];
  for (var i = 1; i <= 4; i++) {
    final octet = int.tryParse(match.group(i)!);
    if (octet == null || octet < 0 || octet > 255) {
      return null;
    }
    octets.add(octet);
  }
  return octets;
}

/// 根据主机地址自动识别网络类型：局域网 / Tailscale / 公网。
///
/// 复用 [NetworkConfig.isLanOrLoopbackHost]，并优先拆分 Tailscale
/// （`100.64.0.0/10`、`*.ts.net`、`fd7a:115c:a1e0::/48`）与普通局域网。
ServiceHostType classifyServiceHost(String rawHost) {
  final normalized = normalizeServiceHost(rawHost);
  if (normalized.isEmpty) {
    return ServiceHostType.public;
  }

  // 剥离 IPv6 zone 后缀（如 fe80::1%eth0）
  final zoneIndex = normalized.indexOf('%');
  final host = zoneIndex >= 0 ? normalized.substring(0, zoneIndex) : normalized;
  if (host.isEmpty) {
    return ServiceHostType.public;
  }

  // 处理 IPv4-mapped IPv6（::ffff:a.b.c.d）
  final mapped = _ipv4MappedIpv6Pattern.firstMatch(host);
  if (mapped != null) {
    return classifyServiceHost(mapped.group(1)!);
  }

  // 先判严格 IPv4（避免 192.168.1.999 等越界数值被误判）
  if (_strictIpv4Pattern.hasMatch(host)) {
    final octets = _parseStrictIpv4(host);
    if (octets == null) {
      return ServiceHostType.public;
    }
    final a = octets[0];
    final b = octets[1];
    // Tailscale / CGNAT：100.64.0.0/10（100.64.0.0 - 100.127.255.255）
    if (a == 100 && b >= 64 && b <= 127) {
      return ServiceHostType.tailscale;
    }
    // 复用 NetworkConfig 的私网 / 回环 / 链路本地判定
    if (NetworkConfig.isLanOrLoopbackHost(host)) {
      return ServiceHostType.lan;
    }
    return ServiceHostType.public;
  }

  // Tailscale MagicDNS 域名与 Tailscale IPv6 ULA（fd7a:115c:a1e0::/48）
  if (host.endsWith('.ts.net') || host.startsWith('fd7a:115c:a1e0:')) {
    return ServiceHostType.tailscale;
  }

  // 复用 NetworkConfig 的局域网域名与回环判定（localhost / *.local / *.lan / ::1）
  if (NetworkConfig.isLanOrLoopbackHost(host)) {
    return ServiceHostType.lan;
  }

  // IPv6 私有 ULA（fc00::/7）与链路本地（fe80::/10）
  if (host.contains(':')) {
    final firstSegment = host.split(':').first;
    final firstHextet = int.tryParse(firstSegment, radix: 16);
    if (firstHextet != null) {
      if ((firstHextet & 0xfe00) == 0xfc00 ||
          (firstHextet & 0xffc0) == 0xfe80) {
        return ServiceHostType.lan;
      }
    }
  }

  return ServiceHostType.public;
}

/// 生成默认的主机展示标签。
String defaultServiceHostLabel(ServiceHostType type, [int index = 1]) {
  final base = switch (type) {
    ServiceHostType.lan => '局域网主机',
    ServiceHostType.tailscale => 'Tailscale 主机',
    ServiceHostType.public => '公网主机',
  };
  return index <= 1 ? base : '$base $index';
}

/// 一条统一管理的服务主机条目（仅存主机名/IP，不含各服务端口与路径）。
class ServiceHost {
  const ServiceHost({
    required this.id,
    required this.label,
    required this.host,
    required this.type,
    this.typeOverridden = false,
    this.enabled = true,
  });

  final String id;
  final String label;
  final String host;
  final ServiceHostType type;

  /// 用户是否手动覆盖了自动识别的网络类型。
  final bool typeOverridden;
  final bool enabled;

  /// 当前生效的网络类型（未手动覆盖时始终按 [classifyServiceHost] 判定）。
  ServiceHostType get effectiveType =>
      typeOverridden ? type : classifyServiceHost(host);

  String get displayLabel =>
      label.trim().isNotEmpty ? label.trim() : defaultServiceHostLabel(effectiveType);

  ServiceHost copyWith({
    String? id,
    String? label,
    String? host,
    ServiceHostType? type,
    bool? typeOverridden,
    bool? enabled,
  }) {
    final nextHost = host ?? this.host;
    final nextOverridden = typeOverridden ?? this.typeOverridden;
    final nextType =
        type ?? (nextOverridden ? this.type : classifyServiceHost(nextHost));
    return ServiceHost(
      id: id ?? this.id,
      label: label ?? this.label,
      host: nextHost,
      type: nextType,
      typeOverridden: nextOverridden,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'label': label,
    'host': host,
    'type': effectiveType.storageValue,
    'typeOverridden': typeOverridden,
    'enabled': enabled,
  };

  static ServiceHost? fromJson(dynamic raw) {
    if (raw is! Map) {
      return null;
    }
    final rawHost = (raw['host'] ?? '').toString();
    final normalizedHost = normalizeServiceHost(rawHost);
    if (normalizedHost.isEmpty) {
      return null;
    }
    final id = (raw['id'] ?? '').toString().trim();
    final label = (raw['label'] ?? '').toString().trim();
    final typeOverridden = raw['typeOverridden'] == true;
    final autoType = classifyServiceHost(normalizedHost);
    final storedType = raw['type'] != null
        ? ServiceHostType.fromStorageValue(raw['type'].toString())
        : autoType;
    final enabled = raw['enabled'] is bool ? raw['enabled'] as bool : true;
    return ServiceHost(
      id: id.isEmpty ? 'host_$normalizedHost' : id,
      label: label,
      host: normalizedHost,
      type: typeOverridden ? storedType : autoType,
      typeOverridden: typeOverridden,
      enabled: enabled,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ServiceHost &&
        other.id == id &&
        other.label == label &&
        other.host == host &&
        other.type == type &&
        other.typeOverridden == typeOverridden &&
        other.enabled == enabled;
  }

  @override
  int get hashCode =>
      Object.hash(id, label, host, type, typeOverridden, enabled);
}

/// 单个服务的协议、端口与基础路径模板（用于结合共享主机派生完整候选 URL）。
class ServiceEndpointSpec {
  const ServiceEndpointSpec({
    this.scheme = 'http',
    this.port,
    this.path = '',
  });

  final String scheme;
  final int? port;
  final String path;

  /// 供 UI 展示的简短端口与路径摘要，如 `:8096`、`:8899/update.json`、`https/komga`。
  String get summaryLabel {
    final buffer = StringBuffer();
    if (scheme == 'https') {
      buffer.write('https');
    }
    if (port != null) {
      buffer.write(':$port');
    } else if (scheme != 'https') {
      buffer.write(':80');
    }
    if (path.isNotEmpty) {
      buffer.write(path.startsWith('/') ? path : '/$path');
    }
    return buffer.toString();
  }

  /// 从一条完整 URL 中提取协议、端口与路径模板。
  static ServiceEndpointSpec? extractFromUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final withScheme =
        trimmed.contains('://') ? trimmed : 'http://$trimmed';
    final uri = Uri.tryParse(withScheme);
    if (uri == null || uri.host.trim().isEmpty) {
      return null;
    }
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      return null;
    }
    int? port;
    if (uri.hasPort && uri.port > 0 && uri.port <= 65535) {
      final isDefaultPort =
          (scheme == 'http' && uri.port == 80) ||
          (scheme == 'https' && uri.port == 443);
      port = isDefaultPort ? null : uri.port;
    }
    var path = uri.path;
    if (!path.toLowerCase().endsWith('.json')) {
      while (path.endsWith('/')) {
        path = path.substring(0, path.length - 1);
      }
    }
    return ServiceEndpointSpec(
      scheme: scheme,
      port: port,
      path: path,
    );
  }

  /// 从多条服务地址中挑选最适合派生共享主机的模板。
  ///
  /// 优先挑选局域网或 Tailscale 地址作为模板，避免公网反代（如 https:443）覆盖内网端口。
  static ServiceEndpointSpec? extractFromUrls(
    Iterable<String> rawUrls, {
    bool Function(String url)? exclude,
  }) {
    ServiceEndpointSpec? fallback;
    for (final raw in rawUrls) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      if (exclude != null && exclude(trimmed)) {
        continue;
      }
      final spec = extractFromUrl(trimmed);
      if (spec == null) {
        continue;
      }
      final hostType = classifyServiceHost(trimmed);
      if (hostType == ServiceHostType.lan ||
          hostType == ServiceHostType.tailscale) {
        return spec;
      }
      fallback ??= spec;
    }
    return fallback;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ServiceEndpointSpec &&
        other.scheme == scheme &&
        other.port == port &&
        other.path == path;
  }

  @override
  int get hashCode => Object.hash(scheme, port, path);
}

/// 根据主机、端口与路径派生规范化的完整 URL。
///
/// 兼容以下输入情况：
/// - 纯 IP / 域名 / IPv6（如 `192.168.1.10`、`my-pc.tail.ts.net`、`::1`）
/// - 主机已带协议或尾部斜杠（如 `https://nas.example.com/`、`http://100.64.1.2/`）
/// - 路径带或不带前导/尾部斜杠（如 `''`、`'/'`、`'/komga/'`、`'update.json'`）
String? deriveServiceUrl({
  required String host,
  int? port,
  String path = '',
  String defaultScheme = 'http',
  bool stripTrailingSlash = true,
}) {
  final trimmedHost = host.trim();
  if (trimmedHost.isEmpty || _invalidHostChars.hasMatch(trimmedHost)) {
    return null;
  }

  var scheme = defaultScheme.trim().toLowerCase();
  if (scheme != 'http' && scheme != 'https') {
    scheme = 'http';
  }

  int? effectivePort = port;
  String bareHost;

  if (trimmedHost.contains('://')) {
    final parsed = Uri.tryParse(trimmedHost);
    if (parsed == null || parsed.host.trim().isEmpty) {
      return null;
    }
    final parsedScheme = parsed.scheme.toLowerCase();
    if (parsedScheme != 'http' && parsedScheme != 'https') {
      return null;
    }
    scheme = parsedScheme;
    bareHost = parsed.host.trim().toLowerCase();
    if (effectivePort == null && parsed.hasPort) {
      effectivePort = parsed.port;
    }
  } else {
    bareHost = normalizeServiceHost(trimmedHost);
    if (bareHost.isEmpty) {
      return null;
    }
  }

  if (effectivePort != null && (effectivePort <= 0 || effectivePort > 65535)) {
    return null;
  }
  final isDefaultPort =
      (scheme == 'http' && effectivePort == 80) ||
      (scheme == 'https' && effectivePort == 443);
  final uriPort = isDefaultPort ? null : effectivePort;

  var normalizedPath = path.trim();
  if (normalizedPath.isNotEmpty) {
    // 合并多余前导斜杠
    normalizedPath = normalizedPath.replaceFirst(RegExp(r'^/+'), '/');
    if (!normalizedPath.startsWith('/')) {
      normalizedPath = '/$normalizedPath';
    }
    if (stripTrailingSlash) {
      while (normalizedPath.endsWith('/')) {
        normalizedPath = normalizedPath.substring(0, normalizedPath.length - 1);
      }
    }
  }

  final uri = Uri(
    scheme: scheme,
    host: bareHost,
    port: uriPort,
    path: normalizedPath.isEmpty ? null : normalizedPath,
  );
  var result = uri.toString();
  if (stripTrailingSlash && normalizedPath.isEmpty) {
    while (result.endsWith('/')) {
      result = result.substring(0, result.length - 1);
    }
  }
  return result;
}

/// 按「局域网 → Tailscale → 公网」稳定排序主机列表，同类型内保持原有顺序。
List<ServiceHost> sortServiceHosts(Iterable<ServiceHost> hosts) {
  final indexed = hosts.toList(growable: false).asMap().entries.toList();
  indexed.sort((a, b) {
    final priorityDiff =
        a.value.effectiveType.priority.compareTo(b.value.effectiveType.priority);
    if (priorityDiff != 0) {
      return priorityDiff;
    }
    return a.key.compareTo(b.key);
  });
  return List<ServiceHost>.unmodifiable(indexed.map((entry) => entry.value));
}

/// 将各服务自有候选 URL 与共享服务主机派生 URL 合并、去重并排序。
///
/// 规则：
/// 1. 若共享主机列表为空或无法提取有效模板，**完全原样返回**规范化后的 `customUrls`（向后兼容）。
/// 2. 启用共享主机时，按「局域网 → Tailscale → 公网」分档排序；
///    同档内「共享主机派生候选」优先于「服务自有旧地址」（换网段只需改一处即优先命中），
///    随后保留自定义地址作为覆盖/补充兜底。
/// 3. 命中 [keepCustomAtEnd] 的自定义地址（如 GitHub 更新源、官方弹弹play）始终排在自建候选之后。
List<String> mergeServiceCandidateUrls({
  required Iterable<String> customUrls,
  required Iterable<ServiceHost> hosts,
  required ServiceEndpointSpec? spec,
  String? Function(String rawUrl)? normalizeUrl,
  bool Function(String url)? keepCustomAtEnd,
}) {
  String? norm(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    return normalizeUrl != null ? normalizeUrl(trimmed) : trimmed;
  }

  final normalizedCustom = <String>[];
  final customSeen = <String>{};
  for (final raw in customUrls) {
    final candidate = norm(raw);
    if (candidate == null || candidate.isEmpty) {
      continue;
    }
    if (customSeen.add(candidate)) {
      normalizedCustom.add(candidate);
    }
  }

  final enabledHosts = sortServiceHosts(
    hosts.where((h) => h.enabled && normalizeServiceHost(h.host).isNotEmpty),
  );
  if (enabledHosts.isEmpty || spec == null) {
    return List<String>.unmodifiable(normalizedCustom);
  }

  final pinnedTail = <String>[];
  final customSelfHosted = <String>[];
  for (final url in normalizedCustom) {
    if (keepCustomAtEnd != null && keepCustomAtEnd(url)) {
      pinnedTail.add(url);
    } else {
      customSelfHosted.add(url);
    }
  }

  // 构建待排序条目：(url, typePriority, sourcePriority[0=derived, 1=custom], orderIndex)
  final entries = <({String url, int typePriority, int sourcePriority, int index})>[];
  final seen = <String>{};
  var order = 0;

  for (final host in enabledHosts) {
    final derived = deriveServiceUrl(
      host: host.host,
      port: spec.port,
      path: spec.path,
      defaultScheme: spec.scheme,
    );
    if (derived == null) {
      continue;
    }
    final normalized = norm(derived);
    if (normalized == null || normalized.isEmpty) {
      continue;
    }
    if (seen.add(normalized)) {
      entries.add((
        url: normalized,
        typePriority: host.effectiveType.priority,
        sourcePriority: 0,
        index: order++,
      ));
    }
  }

  for (final url in customSelfHosted) {
    if (seen.add(url)) {
      entries.add((
        url: url,
        typePriority: classifyServiceHost(url).priority,
        sourcePriority: 1,
        index: order++,
      ));
    }
  }

  entries.sort((a, b) {
    final typeDiff = a.typePriority.compareTo(b.typePriority);
    if (typeDiff != 0) {
      return typeDiff;
    }
    final sourceDiff = a.sourcePriority.compareTo(b.sourcePriority);
    if (sourceDiff != 0) {
      return sourceDiff;
    }
    return a.index.compareTo(b.index);
  });

  final merged = <String>[
    for (final entry in entries) entry.url,
  ];
  for (final tail in pinnedTail) {
    if (seen.add(tail)) {
      merged.add(tail);
    }
  }
  return List<String>.unmodifiable(merged);
}

/// 统一的服务主机注册表：持久化到 `SettingsKeys.serviceHosts`，供四个服务共享派生。
class ServiceHostRegistry extends ChangeNotifier {
  ServiceHostRegistry._({
    bool useStorage = true,
    List<ServiceHost>? initialHosts,
  }) : _useStorage = useStorage {
    if (initialHosts != null) {
      _hosts = sortServiceHosts(initialHosts);
      _loaded = true;
    }
    if (_useStorage) {
      _attachSettingsWatcher();
    }
  }

  /// 应用全局单例。
  static final ServiceHostRegistry instance = ServiceHostRegistry._();

  /// 测试用独立实例（默认不读写 Hive，或可显式开启存储）。
  @visibleForTesting
  factory ServiceHostRegistry.forTest({
    List<ServiceHost> initialHosts = const [],
    bool useStorage = false,
  }) {
    return ServiceHostRegistry._(
      useStorage: useStorage,
      initialHosts: initialHosts,
    );
  }

  final bool _useStorage;
  final Random _random = Random();
  StreamSubscription<void>? _settingsSub;
  List<ServiceHost> _hosts = const [];
  bool _loaded = false;
  bool _internalWriteInProgress = false;

  void _attachSettingsWatcher() {
    if (_settingsSub != null || !GStorage.isSettingReady) {
      return;
    }
    _settingsSub = GStorage.tryWatchSettings(const [
      SettingsKeys.serviceHosts,
    ]).listen((_) {
      if (_internalWriteInProgress) {
        return;
      }
      reloadFromStorage(notify: true);
    });
  }

  void _ensureLoaded() {
    if (!_useStorage) {
      return;
    }
    if (_settingsSub == null && GStorage.isSettingReady) {
      _attachSettingsWatcher();
    }
    if (_loaded) {
      return;
    }
    reloadFromStorage(notify: false);
  }

  /// 从 Hive 重新加载服务主机列表（供启动、备份恢复及测试使用）。
  void reloadFromStorage({bool notify = true}) {
    if (!_useStorage) {
      return;
    }
    if (!GStorage.isSettingReady) {
      _hosts = const [];
      _loaded = false;
      return;
    }
    _attachSettingsWatcher();
    final raw = GStorage.tryGetSetting(SettingsKeys.serviceHosts);
    _hosts = _decodeHosts(raw);
    _loaded = true;
    if (notify) {
      notifyListeners();
    }
  }

  /// 测试辅助：重置全局单例的内存缓存，避免跨用例污染。
  @visibleForTesting
  void resetMemoryForTest() {
    _settingsSub?.cancel();
    _settingsSub = null;
    _hosts = const [];
    _loaded = false;
  }

  /// 当前有序主机列表（按 局域网 → Tailscale → 公网 排序）。
  List<ServiceHost> get hosts {
    _ensureLoaded();
    return _hosts;
  }

  /// 当前启用的有序主机列表。
  List<ServiceHost> get enabledHosts =>
      List<ServiceHost>.unmodifiable(hosts.where((h) => h.enabled));

  bool get isEmpty => hosts.isEmpty;
  bool get isNotEmpty => hosts.isNotEmpty;

  String generateHostId() {
    final ts = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final rand = _random.nextInt(1 << 20).toRadixString(36).padLeft(4, '0');
    return 'sh_${ts}_$rand';
  }

  Future<ServiceHost> addHost({
    required String host,
    String label = '',
    ServiceHostType? manualType,
    bool enabled = true,
  }) async {
    _ensureLoaded();
    final normalized = normalizeServiceHost(host);
    if (normalized.isEmpty) {
      throw const FormatException('主机地址格式无效');
    }
    final exists = _hosts.any((item) => item.host == normalized);
    if (exists) {
      throw const FormatException('该主机地址已存在');
    }
    final typeOverridden = manualType != null;
    final resolvedType = manualType ?? classifyServiceHost(normalized);
    final entry = ServiceHost(
      id: generateHostId(),
      label: label.trim(),
      host: normalized,
      type: resolvedType,
      typeOverridden: typeOverridden,
      enabled: enabled,
    );
    await _saveList([..._hosts, entry]);
    return entry;
  }

  Future<ServiceHost> updateHost(
    String id, {
    required String host,
    required String label,
    ServiceHostType? manualType,
    bool? enabled,
  }) async {
    _ensureLoaded();
    final normalized = normalizeServiceHost(host);
    if (normalized.isEmpty) {
      throw const FormatException('主机地址格式无效');
    }
    final duplicate = _hosts.any(
      (item) => item.id != id && item.host == normalized,
    );
    if (duplicate) {
      throw const FormatException('该主机地址已存在');
    }
    final index = _hosts.indexWhere((item) => item.id == id);
    if (index == -1) {
      throw StateError('未找到要更新的服务主机：$id');
    }
    final existing = _hosts[index];
    final typeOverridden = manualType != null;
    final resolvedType = manualType ?? classifyServiceHost(normalized);
    final updated = existing.copyWith(
      label: label.trim(),
      host: normalized,
      type: resolvedType,
      typeOverridden: typeOverridden,
      enabled: enabled ?? existing.enabled,
    );
    final next = List<ServiceHost>.of(_hosts)..[index] = updated;
    await _saveList(next);
    return updated;
  }

  Future<void> setHostEnabled(String id, bool enabled) async {
    _ensureLoaded();
    final index = _hosts.indexWhere((item) => item.id == id);
    if (index == -1) {
      return;
    }
    final next = List<ServiceHost>.of(_hosts)
      ..[index] = _hosts[index].copyWith(enabled: enabled);
    await _saveList(next);
  }

  Future<void> removeHost(String id) async {
    _ensureLoaded();
    final next = _hosts.where((item) => item.id != id).toList(growable: false);
    if (next.length == _hosts.length) {
      return;
    }
    await _saveList(next);
  }

  Future<void> replaceAll(Iterable<ServiceHost> items) async {
    _ensureLoaded();
    final deduped = <ServiceHost>[];
    final seenHosts = <String>{};
    for (final item in items) {
      final normalized = normalizeServiceHost(item.host);
      if (normalized.isEmpty || !seenHosts.add(normalized)) {
        continue;
      }
      deduped.add(item.copyWith(host: normalized));
    }
    await _saveList(deduped);
  }

  Future<void> clear() async {
    _ensureLoaded();
    await _saveList(const []);
  }

  /// 合并导入新主机（按主机名大小写无关去重），返回实际新增数量。
  Future<int> importHosts(Iterable<ServiceHost> incoming) async {
    _ensureLoaded();
    final existingHosts = _hosts.map((h) => h.host.toLowerCase()).toSet();
    final toAdd = <ServiceHost>[];
    for (final item in incoming) {
      final normalized = normalizeServiceHost(item.host);
      if (normalized.isEmpty || !existingHosts.add(normalized)) {
        continue;
      }
      toAdd.add(
        item.copyWith(
          id: item.id.trim().isEmpty ? generateHostId() : item.id,
          host: normalized,
        ),
      );
    }
    if (toAdd.isEmpty) {
      return 0;
    }
    await _saveList([..._hosts, ...toAdd]);
    return toAdd.length;
  }

  Future<void> _saveList(List<ServiceHost> items) async {
    final sorted = sortServiceHosts(items);
    _hosts = sorted;
    _loaded = true;
    if (_useStorage && GStorage.isSettingReady) {
      final encoded = jsonEncode(
        sorted.map((item) => item.toJson()).toList(growable: false),
      );
      _internalWriteInProgress = true;
      try {
        await GStorage.putSetting(SettingsKeys.serviceHosts, encoded);
        await GStorage.flushSettings();
      } finally {
        _internalWriteInProgress = false;
      }
    }
    notifyListeners();
  }

  static List<ServiceHost> _decodeHosts(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed == '[]') {
      return const [];
    }
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! List) {
        return const [];
      }
      final parsed = <ServiceHost>[];
      final seenHosts = <String>{};
      for (final item in decoded) {
        final host = ServiceHost.fromJson(item);
        if (host != null && seenHosts.add(host.host)) {
          parsed.add(host);
        }
      }
      return sortServiceHosts(parsed);
    } catch (_) {
      return const [];
    }
  }

  @override
  void dispose() {
    _settingsSub?.cancel();
    _settingsSub = null;
    super.dispose();
  }
}
