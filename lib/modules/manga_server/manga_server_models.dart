import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Supported self-hosted manga server engines.
enum MangaServerType {
  komga(
    storageValue: 'komga',
    displayName: 'Komga',
    defaultPortHint: 'http://192.168.x.x:25600',
    secondaryHint: 'http://100.x.x.x:25600',
    publicHint: 'https://komga.example.com',
  ),
  kavita(
    storageValue: 'kavita',
    displayName: 'Kavita',
    defaultPortHint: 'http://192.168.x.x:5000',
    secondaryHint: 'http://100.x.x.x:5000',
    publicHint: 'https://kavita.example.com',
  );

  const MangaServerType({
    required this.storageValue,
    required this.displayName,
    required this.defaultPortHint,
    required this.secondaryHint,
    required this.publicHint,
  });

  final String storageValue;
  final String displayName;
  final String defaultPortHint;
  final String secondaryHint;
  final String publicHint;

  static MangaServerType fromStorageValue(String? raw) {
    final normalized = raw?.trim().toLowerCase() ?? '';
    for (final value in MangaServerType.values) {
      if (value.storageValue == normalized || value.name == normalized) {
        return value;
      }
    }
    return MangaServerType.komga;
  }
}

/// Authentication method for a manga server.
///
/// - Komga supports both [basic] (username/password) and [apiKey] (`X-API-Key`).
/// - Kavita always uses [apiKey] exchanged via `POST /api/Plugin/authenticate`
///   for a Bearer JWT.
enum MangaServerAuthMode {
  basic(storageValue: 'basic', label: '账号密码（Basic Auth）'),
  apiKey(storageValue: 'apiKey', label: 'API Key');

  const MangaServerAuthMode({
    required this.storageValue,
    required this.label,
  });

  final String storageValue;
  final String label;

  static MangaServerAuthMode fromStorageValue(String? raw) {
    final normalized = raw?.trim().toLowerCase() ?? '';
    if (normalized == 'apikey' || normalized == 'api_key') {
      return MangaServerAuthMode.apiKey;
    }
    return MangaServerAuthMode.basic;
  }
}

/// Sort orders supported on the remote manga server library browsing screen.
enum MangaServerSortOrder {
  recentlyUpdated(label: '最近更新'),
  nameAsc(label: '按名称');

  const MangaServerSortOrder({required this.label});

  final String label;
}

/// Sensitive credentials for a single manga server, stored separately under
/// `SettingsKeys.mangaServerCredentials` (protected by BackupSchema).
class MangaServerCredentials {
  const MangaServerCredentials({
    this.username = '',
    this.password = '',
    this.apiKey = '',
    this.jwtToken = '',
    this.jwtObtainedAtMs = 0,
  });

  final String username;
  final String password;
  final String apiKey;
  final String jwtToken;
  final int jwtObtainedAtMs;

  bool get isEmpty =>
      username.trim().isEmpty &&
      password.isEmpty &&
      apiKey.trim().isEmpty &&
      jwtToken.trim().isEmpty;

  bool hasValidInputFor(MangaServerType type, MangaServerAuthMode authMode) {
    if (type == MangaServerType.kavita) {
      return apiKey.trim().isNotEmpty;
    }
    if (authMode == MangaServerAuthMode.apiKey) {
      return apiKey.trim().isNotEmpty;
    }
    return username.trim().isNotEmpty && password.isNotEmpty;
  }

  MangaServerCredentials copyWith({
    String? username,
    String? password,
    String? apiKey,
    String? jwtToken,
    int? jwtObtainedAtMs,
  }) {
    return MangaServerCredentials(
      username: username ?? this.username,
      password: password ?? this.password,
      apiKey: apiKey ?? this.apiKey,
      jwtToken: jwtToken ?? this.jwtToken,
      jwtObtainedAtMs: jwtObtainedAtMs ?? this.jwtObtainedAtMs,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        if (username.isNotEmpty) 'username': username,
        if (password.isNotEmpty) 'password': password,
        if (apiKey.isNotEmpty) 'apiKey': apiKey,
        if (jwtToken.isNotEmpty) 'jwtToken': jwtToken,
        if (jwtObtainedAtMs > 0) 'jwtObtainedAtMs': jwtObtainedAtMs,
      };

  static MangaServerCredentials fromJson(Object? raw) {
    if (raw is! Map) {
      return const MangaServerCredentials();
    }
    return MangaServerCredentials(
      username: _asString(raw['username']),
      password: _asString(raw['password']),
      apiKey: _asString(raw['apiKey']),
      jwtToken: _asString(raw['jwtToken']),
      jwtObtainedAtMs: _asNonNegativeInt(raw['jwtObtainedAtMs']),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MangaServerCredentials &&
        other.username == username &&
        other.password == password &&
        other.apiKey == apiKey &&
        other.jwtToken == jwtToken &&
        other.jwtObtainedAtMs == jwtObtainedAtMs;
  }

  @override
  int get hashCode =>
      Object.hash(username, password, apiKey, jwtToken, jwtObtainedAtMs);

  @override
  String toString() =>
      'MangaServerCredentials(hasUsername: ${username.isNotEmpty}, '
      'hasPassword: ${password.isNotEmpty}, hasApiKey: ${apiKey.isNotEmpty}, '
      'hasJwt: ${jwtToken.isNotEmpty})';
}

/// Non-sensitive profile metadata for a configured self-hosted manga server.
///
/// Stored under `SettingsKeys.mangaServers` and safely exported in portable
/// backups without leaking secrets.
class MangaServerProfile {
  MangaServerProfile({
    required this.id,
    required this.type,
    required this.name,
    required List<String> serverUrls,
    this.activeServerUrl = '',
    MangaServerAuthMode? authMode,
    this.allowInsecureTls = false,
    this.serverVersion = '',
    this.accountLabel = '',
    this.serverFingerprint = '',
    List<String> confirmedDerivedUrls = const <String>[],
    List<String> resolvedCandidateUrls = const <String>[],
  })  : serverUrls = List<String>.unmodifiable(serverUrls),
        confirmedDerivedUrls = List<String>.unmodifiable(confirmedDerivedUrls),
        resolvedCandidateUrls =
            List<String>.unmodifiable(resolvedCandidateUrls),
        authMode = type == MangaServerType.kavita
            ? MangaServerAuthMode.apiKey
            : (authMode ?? MangaServerAuthMode.basic);

  final String id;
  final MangaServerType type;
  final String name;
  final List<String> serverUrls;
  final String activeServerUrl;
  final MangaServerAuthMode authMode;
  final bool allowInsecureTls;
  final String serverVersion;
  final String accountLabel;

  /// 已绑定的稳定实例指纹（例如 installId / serverId）；为空时派生地址需用户显式确认。
  final String serverFingerprint;

  /// 用户已显式确认信任的派生地址列表（规范化后的 baseUrl）。
  final List<String> confirmedDerivedUrls;

  /// 仅内存态有效：结合共享服务主机派生后的完整候选地址列表（不持久化至 Hive）。
  final List<String> resolvedCandidateUrls;

  List<String> get candidateServerUrls {
    final result = <String>[];
    for (final raw in serverUrls) {
      final trimmed = raw.trim();
      if (trimmed.isNotEmpty) {
        result.add(trimmed);
      }
    }
    return List<String>.unmodifiable(result);
  }

  /// 包含共享服务主机派生地址的完整候选列表；未注入派生地址时退回 [candidateServerUrls]。
  List<String> get allCandidateServerUrls {
    if (resolvedCandidateUrls.isEmpty) {
      return candidateServerUrls;
    }
    final result = <String>[];
    final seen = <String>{};
    for (final raw in resolvedCandidateUrls) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      if (seen.add(_stripTrailingSlashes(trimmed))) {
        result.add(trimmed);
      }
    }
    for (final candidate in candidateServerUrls) {
      if (seen.add(_stripTrailingSlashes(candidate))) {
        result.add(candidate);
      }
    }
    return List<String>.unmodifiable(result);
  }

  String get primaryServerUrl {
    final candidates = candidateServerUrls;
    return candidates.isNotEmpty ? candidates.first : '';
  }

  bool _isTrustedActiveUrl(String normalizedActive) {
    final isUserEntered = candidateServerUrls.any(
      (candidate) => _stripTrailingSlashes(candidate) == normalizedActive,
    );
    if (isUserEntered) {
      return true;
    }
    if (serverFingerprint.trim().isNotEmpty) {
      return true;
    }
    return confirmedDerivedUrls.any(
      (confirmed) => _stripTrailingSlashes(confirmed) == normalizedActive,
    );
  }

  String get effectiveServerUrl {
    final active = _stripTrailingSlashes(activeServerUrl);
    final candidates = allCandidateServerUrls;
    if (active.isNotEmpty && _isTrustedActiveUrl(active)) {
      for (final candidate in candidates) {
        if (_stripTrailingSlashes(candidate) == active) {
          return candidate;
        }
      }
    }
    // 未确立已验证/已确认的活跃地址前优先返回用户手填地址，不回退到未验证的派生地址。
    final primary = primaryServerUrl;
    if (primary.isNotEmpty) {
      return primary;
    }
    return candidates.isNotEmpty ? candidates.first : '';
  }

  String get normalizedBaseUrl => _stripTrailingSlashes(effectiveServerUrl);

  String get displayName {
    final trimmed = name.trim();
    if (trimmed.isNotEmpty) {
      return trimmed;
    }
    return type.displayName;
  }

  MangaServerProfile copyWith({
    String? id,
    MangaServerType? type,
    String? name,
    List<String>? serverUrls,
    String? activeServerUrl,
    MangaServerAuthMode? authMode,
    bool? allowInsecureTls,
    String? serverVersion,
    String? accountLabel,
    String? serverFingerprint,
    List<String>? confirmedDerivedUrls,
    List<String>? resolvedCandidateUrls,
  }) {
    final nextType = type ?? this.type;
    return MangaServerProfile(
      id: id ?? this.id,
      type: nextType,
      name: name ?? this.name,
      serverUrls: serverUrls ?? this.serverUrls,
      activeServerUrl: activeServerUrl ?? this.activeServerUrl,
      authMode: nextType == MangaServerType.kavita
          ? MangaServerAuthMode.apiKey
          : (authMode ?? this.authMode),
      allowInsecureTls: allowInsecureTls ?? this.allowInsecureTls,
      serverVersion: serverVersion ?? this.serverVersion,
      accountLabel: accountLabel ?? this.accountLabel,
      serverFingerprint: serverFingerprint ?? this.serverFingerprint,
      confirmedDerivedUrls: confirmedDerivedUrls ?? this.confirmedDerivedUrls,
      resolvedCandidateUrls:
          resolvedCandidateUrls ?? this.resolvedCandidateUrls,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'type': type.storageValue,
        'name': name,
        'serverUrls': serverUrls,
        if (activeServerUrl.isNotEmpty) 'activeServerUrl': activeServerUrl,
        'authMode': authMode.storageValue,
        'allowInsecureTls': allowInsecureTls,
        if (serverVersion.isNotEmpty) 'serverVersion': serverVersion,
        if (accountLabel.isNotEmpty) 'accountLabel': accountLabel,
        if (serverFingerprint.isNotEmpty)
          'serverFingerprint': serverFingerprint,
        if (confirmedDerivedUrls.isNotEmpty)
          'confirmedDerivedUrls': confirmedDerivedUrls,
      };

  static MangaServerProfile? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final id = _asString(raw['id']).trim();
    if (id.isEmpty) {
      return null;
    }
    final type = MangaServerType.fromStorageValue(_asString(raw['type']));
    final name = _asString(raw['name']).trim();
    final rawUrls = raw['serverUrls'];
    final urls = <String>[];
    if (rawUrls is List) {
      for (final item in rawUrls) {
        if (item is String && item.trim().isNotEmpty) {
          urls.add(item.trim());
        }
      }
    }
    final rawConfirmed = raw['confirmedDerivedUrls'];
    final confirmed = <String>[];
    if (rawConfirmed is List) {
      for (final item in rawConfirmed) {
        if (item is String && item.trim().isNotEmpty) {
          confirmed.add(item.trim());
        }
      }
    }
    return MangaServerProfile(
      id: id,
      type: type,
      name: name.isNotEmpty ? name : type.displayName,
      serverUrls: urls,
      activeServerUrl: _asString(raw['activeServerUrl']).trim(),
      authMode: MangaServerAuthMode.fromStorageValue(_asString(raw['authMode'])),
      allowInsecureTls: raw['allowInsecureTls'] == true,
      serverVersion: _asString(raw['serverVersion']).trim(),
      accountLabel: _asString(raw['accountLabel']).trim(),
      serverFingerprint: _asString(raw['serverFingerprint']).trim(),
      confirmedDerivedUrls: confirmed,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MangaServerProfile &&
        other.id == id &&
        other.type == type &&
        other.name == name &&
        listEquals(other.serverUrls, serverUrls) &&
        listEquals(other.resolvedCandidateUrls, resolvedCandidateUrls) &&
        other.activeServerUrl == activeServerUrl &&
        other.authMode == authMode &&
        other.allowInsecureTls == allowInsecureTls &&
        other.serverVersion == serverVersion &&
        other.accountLabel == accountLabel &&
        other.serverFingerprint == serverFingerprint &&
        listEquals(other.confirmedDerivedUrls, confirmedDerivedUrls);
  }

  @override
  int get hashCode => Object.hash(
        id,
        type,
        name,
        Object.hashAll(serverUrls),
        Object.hashAll(resolvedCandidateUrls),
        activeServerUrl,
        authMode,
        allowInsecureTls,
        serverVersion,
        accountLabel,
        serverFingerprint,
        Object.hashAll(confirmedDerivedUrls),
      );

  @override
  String toString() =>
      'MangaServerProfile(id: $id, type: ${type.storageValue}, name: $name, '
      'urls: ${serverUrls.length}, active: $activeServerUrl, '
      'authMode: ${authMode.storageValue}, insecureTls: $allowInsecureTls)';
}

/// Combined view of a [MangaServerProfile] and its [MangaServerCredentials].
class MangaServerConfig {
  const MangaServerConfig({
    required this.profile,
    this.credentials = const MangaServerCredentials(),
    this.derivedServerUrls = const <String>[],
  });

  final MangaServerProfile profile;
  final MangaServerCredentials credentials;

  /// 由共享服务主机派生的额外候选地址（仅内存态，不持久化）。
  final List<String> derivedServerUrls;

  String get id => profile.id;
  MangaServerType get type => profile.type;
  MangaServerAuthMode get authMode => profile.authMode;
  bool get allowInsecureTls => profile.allowInsecureTls;
  List<String> get candidateServerUrls => profile.candidateServerUrls;

  /// 完整候选地址列表（合并共享服务主机派生地址并去重）。
  List<String> get allCandidateServerUrls {
    if (derivedServerUrls.isEmpty) {
      return profile.allCandidateServerUrls;
    }
    final result = <String>[];
    final seen = <String>{};
    final baseList = profile.resolvedCandidateUrls.isNotEmpty
        ? profile.resolvedCandidateUrls
        : <String>[...profile.candidateServerUrls, ...derivedServerUrls];
    for (final raw in baseList) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      if (seen.add(_stripTrailingSlashes(trimmed))) {
        result.add(trimmed);
      }
    }
    for (final raw in derivedServerUrls) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      if (seen.add(_stripTrailingSlashes(trimmed))) {
        result.add(trimmed);
      }
    }
    for (final candidate in profile.candidateServerUrls) {
      if (seen.add(_stripTrailingSlashes(candidate))) {
        result.add(candidate);
      }
    }
    return List<String>.unmodifiable(result);
  }

  String get effectiveServerUrl {
    final active = _stripTrailingSlashes(profile.activeServerUrl);
    final candidates = allCandidateServerUrls;
    if (active.isNotEmpty && profile._isTrustedActiveUrl(active)) {
      for (final candidate in candidates) {
        if (_stripTrailingSlashes(candidate) == active) {
          return candidate;
        }
      }
    }
    final primary = profile.primaryServerUrl;
    if (primary.isNotEmpty) {
      return primary;
    }
    return candidates.isNotEmpty ? candidates.first : '';
  }

  String get normalizedBaseUrl => _stripTrailingSlashes(effectiveServerUrl);

  bool get isConfigured =>
      allCandidateServerUrls.isNotEmpty &&
      credentials.hasValidInputFor(profile.type, profile.authMode);

  MangaServerConfig copyWith({
    MangaServerProfile? profile,
    MangaServerCredentials? credentials,
    List<String>? derivedServerUrls,
  }) {
    return MangaServerConfig(
      profile: profile ?? this.profile,
      credentials: credentials ?? this.credentials,
      derivedServerUrls: derivedServerUrls ?? this.derivedServerUrls,
    );
  }
}

/// Result returned when testing a Komga or Kavita server connection.
class MangaServerConnectionResult {
  const MangaServerConnectionResult({
    required this.serverType,
    required this.activeServerUrl,
    this.accountLabel = '',
    this.serverVersion = '',
    this.jwtToken = '',
    this.libraryCount = 0,
  });

  final MangaServerType serverType;
  final String activeServerUrl;
  final String accountLabel;
  final String serverVersion;
  final String jwtToken;
  final int libraryCount;
}

/// Library / collection root on a Komga or Kavita server.
class MangaServerLibrary {
  const MangaServerLibrary({
    required this.id,
    required this.name,
    required this.serverId,
    required this.serverType,
    this.unavailable = false,
  });

  final String id;
  final String name;
  final String serverId;
  final MangaServerType serverType;
  final bool unavailable;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MangaServerLibrary &&
        other.id == id &&
        other.name == name &&
        other.serverId == serverId &&
        other.serverType == serverType &&
        other.unavailable == unavailable;
  }

  @override
  int get hashCode => Object.hash(id, name, serverId, serverType, unavailable);
}

/// Paginated list of series returned by a manga server.
class MangaServerSeriesPage {
  const MangaServerSeriesPage({
    required this.items,
    required this.page,
    required this.hasMore,
    this.totalElements,
  });

  final List<MangaServerSeries> items;
  final int page;
  final bool hasMore;
  final int? totalElements;
}

/// Unified series model representing a Komga Series or Kavita Series.
class MangaServerSeries {
  MangaServerSeries({
    required this.id,
    required this.serverId,
    required this.serverType,
    required this.libraryId,
    required this.title,
    this.sortTitle = '',
    this.summary = '',
    this.status = '',
    this.booksCount = 0,
    this.booksReadCount = 0,
    this.booksUnreadCount = 0,
    this.booksInProgressCount = 0,
    this.pagesCount = 0,
    this.pagesReadCount = 0,
    this.lastUpdatedAt,
    List<String> tags = const <String>[],
    List<String> authors = const <String>[],
  })  : tags = List<String>.unmodifiable(tags),
        authors = List<String>.unmodifiable(authors);

  final String id;
  final String serverId;
  final MangaServerType serverType;
  final String libraryId;
  final String title;
  final String sortTitle;
  final String summary;
  final String status;
  final int booksCount;
  final int booksReadCount;
  final int booksUnreadCount;
  final int booksInProgressCount;
  final int pagesCount;
  final int pagesReadCount;
  final DateTime? lastUpdatedAt;
  final List<String> tags;
  final List<String> authors;

  bool get isCompleted {
    if (serverType == MangaServerType.komga) {
      return booksCount > 0 && booksReadCount >= booksCount;
    }
    return pagesCount > 0 && pagesReadCount >= pagesCount;
  }

  double get readProgressRatio {
    if (serverType == MangaServerType.komga) {
      if (booksCount <= 0) return 0.0;
      return (booksReadCount / booksCount).clamp(0.0, 1.0);
    }
    if (pagesCount <= 0) return 0.0;
    return (pagesReadCount / pagesCount).clamp(0.0, 1.0);
  }

  String get countBadgeLabel {
    if (serverType == MangaServerType.komga) {
      return booksCount > 0 ? '$booksCount 册' : '';
    }
    if (pagesCount > 0) {
      return '$pagesCount 页';
    }
    return booksCount > 0 ? '$booksCount 话' : '';
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MangaServerSeries &&
        other.id == id &&
        other.serverId == serverId &&
        other.serverType == serverType &&
        other.libraryId == libraryId &&
        other.title == title &&
        other.booksCount == booksCount &&
        other.booksReadCount == booksReadCount &&
        other.pagesCount == pagesCount &&
        other.pagesReadCount == pagesReadCount;
  }

  @override
  int get hashCode => Object.hash(
        id,
        serverId,
        serverType,
        libraryId,
        title,
        booksCount,
        booksReadCount,
        pagesCount,
        pagesReadCount,
      );
}

/// Unified readable unit representing a Komga Book or a Kavita Chapter.
class MangaServerChapter {
  const MangaServerChapter({
    required this.id,
    required this.serverId,
    required this.serverType,
    required this.seriesId,
    required this.libraryId,
    required this.title,
    this.volumeId = '',
    this.volumeLabel = '',
    this.numberLabel = '',
    this.sortOrder = 0.0,
    this.pagesCount = 0,
    this.sizeLabel = '',
    this.mediaProfile = '',
    this.isReadableAsImages = true,
    this.remoteReadPageIndex = -1,
    this.remoteCompleted = false,
    this.remoteReadProgressUpdatedAt,
    this.lastUpdatedAt,
  });

  final String id;
  final String serverId;
  final MangaServerType serverType;
  final String seriesId;
  final String libraryId;
  final String title;
  final String volumeId;
  final String volumeLabel;
  final String numberLabel;
  final double sortOrder;
  final int pagesCount;
  final String sizeLabel;
  final String mediaProfile;
  final bool isReadableAsImages;

  /// 0-based remote page index (`-1` when unread on the server).
  final int remoteReadPageIndex;
  final bool remoteCompleted;
  final DateTime? remoteReadProgressUpdatedAt;
  final DateTime? lastUpdatedAt;

  bool get hasRemoteProgress => remoteCompleted || remoteReadPageIndex >= 0;

  double get remoteProgressRatio {
    if (remoteCompleted) return 1.0;
    if (pagesCount <= 0 || remoteReadPageIndex < 0) return 0.0;
    return ((remoteReadPageIndex + 1) / pagesCount).clamp(0.0, 1.0);
  }

  MangaServerChapter copyWith({
    int? pagesCount,
    int? remoteReadPageIndex,
    bool? remoteCompleted,
    DateTime? remoteReadProgressUpdatedAt,
  }) {
    return MangaServerChapter(
      id: id,
      serverId: serverId,
      serverType: serverType,
      seriesId: seriesId,
      libraryId: libraryId,
      title: title,
      volumeId: volumeId,
      volumeLabel: volumeLabel,
      numberLabel: numberLabel,
      sortOrder: sortOrder,
      pagesCount: pagesCount ?? this.pagesCount,
      sizeLabel: sizeLabel,
      mediaProfile: mediaProfile,
      isReadableAsImages: isReadableAsImages,
      remoteReadPageIndex: remoteReadPageIndex ?? this.remoteReadPageIndex,
      remoteCompleted: remoteCompleted ?? this.remoteCompleted,
      remoteReadProgressUpdatedAt:
          remoteReadProgressUpdatedAt ?? this.remoteReadProgressUpdatedAt,
      lastUpdatedAt: lastUpdatedAt,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MangaServerChapter &&
        other.id == id &&
        other.serverId == serverId &&
        other.serverType == serverType &&
        other.seriesId == seriesId &&
        other.title == title &&
        other.pagesCount == pagesCount &&
        other.remoteReadPageIndex == remoteReadPageIndex &&
        other.remoteCompleted == remoteCompleted;
  }

  @override
  int get hashCode => Object.hash(
        id,
        serverId,
        serverType,
        seriesId,
        title,
        pagesCount,
        remoteReadPageIndex,
        remoteCompleted,
      );
}

/// Metadata for a single remote page returned by Komga `/pages` or synthesized
/// for Kavita `0..pages-1`.
class MangaServerPage {
  const MangaServerPage({
    required this.index,
    required this.serverPageNumber,
    required this.imageUrl,
    this.fileName = '',
    this.mediaType = '',
    this.width,
    this.height,
  });

  /// 0-based index used by Kazumi's manga reader.
  final int index;

  /// Server-native page number (Komga: 1-based; Kavita: 0-based).
  final int serverPageNumber;

  final String imageUrl;
  final String fileName;
  final String mediaType;
  final int? width;
  final int? height;

  String get displayName {
    final trimmed = fileName.trim();
    if (trimmed.isNotEmpty) {
      return trimmed;
    }
    return '第 ${index + 1} 页';
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MangaServerPage &&
        other.index == index &&
        other.serverPageNumber == serverPageNumber &&
        other.imageUrl == imageUrl &&
        other.fileName == fileName &&
        other.mediaType == mediaType;
  }

  @override
  int get hashCode =>
      Object.hash(index, serverPageNumber, imageUrl, fileName, mediaType);
}

/// Persisted local progress snapshot for a remote book/chapter, used for
/// offline persistence and conflict resolution with Komga / Kavita.
class RemoteReadingProgressRecord {
  const RemoteReadingProgressRecord({
    required this.pageIndex,
    required this.totalPages,
    this.completed = false,
    this.updatedAtMs = 0,
    this.syncedAtMs = 0,
    this.dirty = false,
  });

  /// 0-based page index.
  final int pageIndex;
  final int totalPages;
  final bool completed;
  final int updatedAtMs;
  final int syncedAtMs;

  /// True when local progress has not yet been pushed to the server (e.g. read
  /// offline or failed during sync).
  final bool dirty;

  RemoteReadingProgressRecord copyWith({
    int? pageIndex,
    int? totalPages,
    bool? completed,
    int? updatedAtMs,
    int? syncedAtMs,
    bool? dirty,
  }) {
    return RemoteReadingProgressRecord(
      pageIndex: pageIndex ?? this.pageIndex,
      totalPages: totalPages ?? this.totalPages,
      completed: completed ?? this.completed,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      syncedAtMs: syncedAtMs ?? this.syncedAtMs,
      dirty: dirty ?? this.dirty,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'pageIndex': pageIndex,
        'totalPages': totalPages,
        'completed': completed,
        if (updatedAtMs > 0) 'updatedAtMs': updatedAtMs,
        if (syncedAtMs > 0) 'syncedAtMs': syncedAtMs,
        if (dirty) 'dirty': true,
      };

  static RemoteReadingProgressRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final rawPage = raw['pageIndex'];
    if (rawPage is! num) return null;
    final pageIndex = rawPage.toInt();
    if (pageIndex < 0) return null;
    return RemoteReadingProgressRecord(
      pageIndex: pageIndex,
      totalPages: _asNonNegativeInt(raw['totalPages']),
      completed: raw['completed'] == true,
      updatedAtMs: _asNonNegativeInt(raw['updatedAtMs']),
      syncedAtMs: _asNonNegativeInt(raw['syncedAtMs']),
      dirty: raw['dirty'] == true,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is RemoteReadingProgressRecord &&
        other.pageIndex == pageIndex &&
        other.totalPages == totalPages &&
        other.completed == completed &&
        other.updatedAtMs == updatedAtMs &&
        other.syncedAtMs == syncedAtMs &&
        other.dirty == dirty;
  }

  @override
  int get hashCode => Object.hash(
        pageIndex,
        totalPages,
        completed,
        updatedAtMs,
        syncedAtMs,
        dirty,
      );
}

enum ProgressResolutionSource {
  none,
  local,
  remote,
  tieBreakerLocal,
  tieBreakerRemote,
}

class ProgressConflictResolution {
  const ProgressConflictResolution({
    required this.pageIndex,
    required this.completed,
    required this.source,
    required this.shouldPushLocalToRemote,
  });

  /// Resolved 0-based page index to open in the reader.
  final int pageIndex;
  final bool completed;
  final ProgressResolutionSource source;

  /// True when local progress won (or was dirty) and should be synced upstream.
  final bool shouldPushLocalToRemote;
}

/// Reconciles local cached reading progress with remote server progress.
///
/// Strategy (documented in `docs/MANGA_SERVERS.md`):
/// 1. If only one side has progress, use it (pushing local upstream if dirty).
/// 2. If both sides have valid timestamps (`updatedAtMs > 0`):
///    - Last-Write-Wins (LWW) with a [clockSkewToleranceMs] window (default 2s).
///    - Within the tolerance window, prefer `completed == true`, then higher
///      `pageIndex` so the reader never regresses backwards.
/// 3. If remote has no timestamp:
///    - If local is `dirty` (unsynced offline reading), local wins and pushes.
///    - Otherwise prefer further progress (`completed` > higher `pageIndex`).
ProgressConflictResolution resolveReadingProgressConflict({
  required RemoteReadingProgressRecord? local,
  required int remotePageIndex,
  required bool remoteCompleted,
  required int remoteUpdatedAtMs,
  required int totalPages,
  int clockSkewToleranceMs = 2000,
}) {
  int clampPage(int idx) {
    if (totalPages <= 0) return idx < 0 ? 0 : idx;
    return idx.clamp(0, totalPages - 1);
  }

  final hasRemote = remoteCompleted || remotePageIndex >= 0;
  final normalizedRemotePage = hasRemote
      ? (remoteCompleted && remotePageIndex < 0 && totalPages > 0
          ? totalPages - 1
          : clampPage(remotePageIndex))
      : 0;

  if (local == null && !hasRemote) {
    return const ProgressConflictResolution(
      pageIndex: 0,
      completed: false,
      source: ProgressResolutionSource.none,
      shouldPushLocalToRemote: false,
    );
  }

  if (local != null && !hasRemote) {
    return ProgressConflictResolution(
      pageIndex: clampPage(local.pageIndex),
      completed: local.completed,
      source: ProgressResolutionSource.local,
      shouldPushLocalToRemote: local.dirty || local.pageIndex > 0 || local.completed,
    );
  }

  if (local == null && hasRemote) {
    return ProgressConflictResolution(
      pageIndex: normalizedRemotePage,
      completed: remoteCompleted,
      source: ProgressResolutionSource.remote,
      shouldPushLocalToRemote: false,
    );
  }

  final localRecord = local!;
  final normalizedLocalPage = clampPage(localRecord.pageIndex);

  // Both sides exist.
  if (localRecord.updatedAtMs > 0 && remoteUpdatedAtMs > 0) {
    final delta = localRecord.updatedAtMs - remoteUpdatedAtMs;
    if (delta > clockSkewToleranceMs) {
      return ProgressConflictResolution(
        pageIndex: normalizedLocalPage,
        completed: localRecord.completed,
        source: ProgressResolutionSource.local,
        shouldPushLocalToRemote: localRecord.dirty ||
            normalizedLocalPage != normalizedRemotePage ||
            localRecord.completed != remoteCompleted,
      );
    }
    if (delta < -clockSkewToleranceMs) {
      return ProgressConflictResolution(
        pageIndex: normalizedRemotePage,
        completed: remoteCompleted,
        source: ProgressResolutionSource.remote,
        shouldPushLocalToRemote: false,
      );
    }
    // Within clock skew tolerance -> prefer further reading progress.
    if (localRecord.completed && !remoteCompleted) {
      return ProgressConflictResolution(
        pageIndex: normalizedLocalPage,
        completed: true,
        source: ProgressResolutionSource.tieBreakerLocal,
        shouldPushLocalToRemote: true,
      );
    }
    if (remoteCompleted && !localRecord.completed) {
      return ProgressConflictResolution(
        pageIndex: normalizedRemotePage,
        completed: true,
        source: ProgressResolutionSource.tieBreakerRemote,
        shouldPushLocalToRemote: false,
      );
    }
    if (normalizedLocalPage > normalizedRemotePage) {
      return ProgressConflictResolution(
        pageIndex: normalizedLocalPage,
        completed: localRecord.completed,
        source: ProgressResolutionSource.tieBreakerLocal,
        shouldPushLocalToRemote: true,
      );
    }
    return ProgressConflictResolution(
      pageIndex: normalizedRemotePage,
      completed: remoteCompleted,
      source: ProgressResolutionSource.tieBreakerRemote,
      shouldPushLocalToRemote: false,
    );
  }

  // Remote timestamp missing: preserve unsynced offline progress first.
  if (localRecord.dirty) {
    return ProgressConflictResolution(
      pageIndex: normalizedLocalPage,
      completed: localRecord.completed,
      source: ProgressResolutionSource.local,
      shouldPushLocalToRemote: true,
    );
  }

  if (localRecord.completed && !remoteCompleted) {
    return ProgressConflictResolution(
      pageIndex: normalizedLocalPage,
      completed: true,
      source: ProgressResolutionSource.tieBreakerLocal,
      shouldPushLocalToRemote: true,
    );
  }
  if (remoteCompleted && !localRecord.completed) {
    return ProgressConflictResolution(
      pageIndex: normalizedRemotePage,
      completed: true,
      source: ProgressResolutionSource.tieBreakerRemote,
      shouldPushLocalToRemote: false,
    );
  }
  if (normalizedLocalPage > normalizedRemotePage) {
    return ProgressConflictResolution(
      pageIndex: normalizedLocalPage,
      completed: localRecord.completed,
      source: ProgressResolutionSource.tieBreakerLocal,
      shouldPushLocalToRemote: true,
    );
  }
  return ProgressConflictResolution(
    pageIndex: normalizedRemotePage,
    completed: remoteCompleted,
    source: ProgressResolutionSource.tieBreakerRemote,
    shouldPushLocalToRemote: false,
  );
}

/// Decodes the `exp` Unix timestamp (in milliseconds) from a JWT without
/// external dependencies, returning `null` if malformed or missing.
int? tryDecodeJwtExpiryMs(String jwt) {
  final parts = jwt.trim().split('.');
  if (parts.length < 2) return null;
  try {
    final normalized = base64Url.normalize(parts[1]);
    final payload = jsonDecode(utf8.decode(base64Url.decode(normalized)));
    if (payload is Map && payload['exp'] is num) {
      return (payload['exp'] as num).toInt() * 1000;
    }
  } catch (_) {
    return null;
  }
  return null;
}

String _stripTrailingSlashes(String raw) {
  var value = raw.trim();
  while (value.endsWith('/')) {
    value = value.substring(0, value.length - 1);
  }
  return value;
}

String _asString(Object? value) {
  if (value is String) return value;
  if (value == null) return '';
  return value.toString();
}

int _asNonNegativeInt(Object? value) {
  if (value is int) return value < 0 ? 0 : value;
  if (value is num) {
    final parsed = value.toInt();
    return parsed < 0 ? 0 : parsed;
  }
  if (value is String) {
    final parsed = int.tryParse(value.trim());
    if (parsed != null && parsed >= 0) return parsed;
  }
  return 0;
}
