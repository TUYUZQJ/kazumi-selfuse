import 'dart:convert';

import 'package:kazumi/modules/manga_server/manga_server_models.dart';
import 'package:kazumi/services/jellyfin/jellyfin_network_utils.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/update/update_source_prober.dart';
import 'package:kazumi/utils/danmaku_server.dart';

/// 从四个服务的既有配置中扫描并提取去重后的自建服务主机列表。
///
/// 只读提取主机名/IP，**不改写**任何原有服务配置；自动排除 GitHub 更新源与官方弹弹play。
List<ServiceHost> extractServiceHostsFromUrls({
  Iterable<String> jellyfinUrls = const [],
  Iterable<String> mangaServerUrls = const [],
  Iterable<String> updateSourceUrls = const [],
  Iterable<String> danmakuServerUrls = const [],
  String Function()? idGenerator,
}) {
  final allUrls = <String>[
    ...jellyfinUrls,
    ...mangaServerUrls,
    ...updateSourceUrls.where((u) => !isGitHubUpdateSourceUrl(u)),
    ...danmakuServerUrls.where((u) => !isOfficialDanmakuServer(u)),
  ];

  final seenHosts = <String>{};
  final rawHosts = <({String host, ServiceHostType type})>[];

  for (final rawUrl in allUrls) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) {
      continue;
    }
    // 过滤损坏 JSON 残留的非 URL 脏字符串，避免把无效片段迁移进共享主机表
    if (ServiceEndpointSpec.extractFromUrl(trimmed) == null) {
      continue;
    }
    final normalized = normalizeServiceHost(trimmed);
    if (normalized.isEmpty || !seenHosts.add(normalized)) {
      continue;
    }
    rawHosts.add((host: normalized, type: classifyServiceHost(normalized)));
  }

  // 先按 局域网 → Tailscale → 公网 排序，再分配可读编号标签
  rawHosts.sort((a, b) => a.type.priority.compareTo(b.type.priority));

  final typeCounts = <ServiceHostType, int>{};
  final result = <ServiceHost>[];
  for (final item in rawHosts) {
    final count = (typeCounts[item.type] ?? 0) + 1;
    typeCounts[item.type] = count;
    final id = idGenerator != null ? idGenerator() : 'migrated_${item.host}';
    result.add(
      ServiceHost(
        id: id,
        label: defaultServiceHostLabel(item.type, count),
        host: item.host,
        type: item.type,
        typeOverridden: false,
        enabled: true,
      ),
    );
  }
  return List<ServiceHost>.unmodifiable(result);
}

/// 从当前 Hive 存储中读取四个已配置服务的 URL，提取去重后的共享主机列表（只读）。
List<ServiceHost> extractServiceHostsFromStorage({
  String Function()? idGenerator,
}) {
  if (!GStorage.isSettingReady) {
    return const [];
  }

  // 1. Jellyfin
  final jellyfinUrls = parseStoredJellyfinServerUrls(
    GStorage.tryGetSetting(SettingsKeys.jellyfinServerUrls),
    fallbackSingleUrl: GStorage.tryGetSetting(SettingsKeys.jellyfinServerUrl),
  );

  // 2. 漫画服务器（Komga / Kavita）
  final mangaUrls = <String>[];
  final rawMangaServers = GStorage.tryGetSetting(SettingsKeys.mangaServers);
  if (rawMangaServers.trim().isNotEmpty && rawMangaServers.trim() != '[]') {
    try {
      final decoded = jsonDecode(rawMangaServers);
      if (decoded is List) {
        for (final item in decoded) {
          if (item is Map) {
            final profile = MangaServerProfile.fromJson(
              Map<String, dynamic>.from(item),
            );
            if (profile != null) {
              mangaUrls.addAll(profile.candidateServerUrls);
            }
          }
        }
      }
    } catch (_) {
      // 忽略损坏 JSON，避免影响启动与导入
    }
  }

  // 3. 自建更新源
  final updateUrls = parseStoredUpdateSourceUrls(
    GStorage.tryGetSetting(SettingsKeys.updateManifestUrls),
  );

  // 4. 自建弹幕服务
  final danmakuUrls = parseDanmakuServerList(
    GStorage.tryGetSetting(SettingsKeys.danmakuApiServer),
  );

  return extractServiceHostsFromUrls(
    jellyfinUrls: jellyfinUrls,
    mangaServerUrls: mangaUrls,
    updateSourceUrls: updateUrls,
    danmakuServerUrls: danmakuUrls,
    idGenerator: idGenerator,
  );
}

/// 首次启动自动迁移：仅扫描现有服务配置提取主机到 [ServiceHostRegistry]，
/// 不修改任何原有服务设置；若已完成迁移或已有主机则静默跳过。
Future<int> migrateServiceHostsIfNeeded({
  ServiceHostRegistry? registry,
}) async {
  if (!GStorage.isSettingReady) {
    return 0;
  }
  final target = registry ?? ServiceHostRegistry.instance;
  target.reloadFromStorage(notify: false);

  final alreadyMigrated =
      GStorage.tryGetSetting(SettingsKeys.serviceHostsMigrated);
  if (alreadyMigrated) {
    return 0;
  }

  if (target.isNotEmpty) {
    await GStorage.putSetting(SettingsKeys.serviceHostsMigrated, true);
    await GStorage.flushSettings();
    return 0;
  }

  final extracted = extractServiceHostsFromStorage(
    idGenerator: target.generateHostId,
  );
  final added = extracted.isEmpty ? 0 : await target.importHosts(extracted);
  await GStorage.putSetting(SettingsKeys.serviceHostsMigrated, true);
  await GStorage.flushSettings();

  if (added > 0) {
    KazumiLogger().i('ServiceHost: 首次启动已从现有服务配置提取 $added 台共享服务主机');
  }
  return added;
}

/// 设置页手动触发「从现有配置导入」：提取并合并未在注册表中的主机，返回新增数量。
Future<int> importServiceHostsFromExistingSettings({
  ServiceHostRegistry? registry,
}) async {
  final target = registry ?? ServiceHostRegistry.instance;
  final extracted = extractServiceHostsFromStorage(
    idGenerator: target.generateHostId,
  );
  if (extracted.isEmpty) {
    return 0;
  }
  return target.importHosts(extracted);
}
