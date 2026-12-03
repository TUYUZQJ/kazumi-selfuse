import 'dart:convert';

import 'package:kazumi/utils/version.dart';

class UpdateManifestException implements FormatException {
  const UpdateManifestException(this.message, [this.source, this.offset]);

  @override
  final String message;

  @override
  final dynamic source;

  @override
  final int? offset;

  @override
  String toString() => 'UpdateManifestException: $message';
}

class UpdateManifest {
  static const int currentSchemaVersion = 1;

  static final RegExp _sha256HexPattern = RegExp(r'^[0-9a-f]{64}$');
  static final RegExp _unsafeUrlCharsPattern = RegExp(r'[\s\x00-\x1F\x7F\\]');

  UpdateManifest({
    this.schemaVersion = currentSchemaVersion,
    required this.versionName,
    required this.buildNumber,
    required this.appVersion,
    required this.apkUrl,
    required this.sha256,
    required this.fileSize,
    required this.changelog,
    required this.minSupportedVersionRaw,
    required this.minSupportedVersion,
    this.publishedAt = '',
    this.downloadPageUrl,
  });

  final int schemaVersion;
  final String versionName;
  final int buildNumber;
  final AppVersion appVersion;
  final String apkUrl;
  final String sha256;
  final int fileSize;
  final String changelog;
  final String minSupportedVersionRaw;
  final AppVersion minSupportedVersion;
  final String publishedAt;
  final String? downloadPageUrl;

  factory UpdateManifest.fromJsonString(String rawJson) {
    if (rawJson.trim().isEmpty) {
      throw UpdateManifestException('更新清单内容为空', rawJson);
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(rawJson);
    } on FormatException catch (e) {
      throw UpdateManifestException(
        '更新清单 JSON 解析失败: ${e.message}',
        e.source,
        e.offset,
      );
    }

    if (decoded is! Map) {
      throw UpdateManifestException('更新清单根节点必须是 JSON 对象', decoded);
    }

    final jsonMap = <String, dynamic>{};
    for (final entry in decoded.entries) {
      if (entry.key is! String) {
        throw UpdateManifestException('更新清单 JSON 键名必须是字符串', entry.key);
      }
      jsonMap[entry.key as String] = entry.value;
    }

    return UpdateManifest.fromJson(jsonMap);
  }

  factory UpdateManifest.fromJson(Map<String, dynamic> json) {
    final schemaVersion = _parseSchemaVersion(json['schemaVersion']);
    final buildNumber = _parsePositiveInt(
      json['buildNumber'],
      fieldName: 'buildNumber',
    );
    final parsedVersionName = _parseVersionName(json['versionName']);
    final appVersion = AppVersion.fromParts(
      parsedVersionName.versionName,
      buildNumber: buildNumber,
    );

    final apkUrl = _parseUrlOrRelativePath(
      json['apkUrl'],
      fieldName: 'apkUrl',
      requiredField: true,
    )!;
    final sha256 = _parseSha256(json['sha256']);
    final fileSize = _parsePositiveInt(
      json['fileSize'],
      fieldName: 'fileSize',
    );

    final rawChangelog = json['changelog'];
    if (rawChangelog is! String) {
      throw UpdateManifestException(
        '更新清单缺少有效的 changelog 字段（必须是字符串）',
        rawChangelog,
      );
    }
    final changelog = rawChangelog.trim();

    final rawMinSupported = json['minSupportedVersion'];
    if (rawMinSupported is! String || rawMinSupported.trim().isEmpty) {
      throw UpdateManifestException(
        '更新清单缺少有效的 minSupportedVersion 字段',
        rawMinSupported,
      );
    }
    final minSupportedVersionRaw = rawMinSupported.trim();
    final AppVersion minSupportedVersion;
    try {
      minSupportedVersion = AppVersion.parse(minSupportedVersionRaw);
    } on FormatException {
      throw UpdateManifestException(
        '更新清单字段 minSupportedVersion 版本格式无效: $minSupportedVersionRaw',
        rawMinSupported,
      );
    }

    final rawPublishedAt = json['publishedAt'];
    final String publishedAt;
    if (rawPublishedAt == null) {
      publishedAt = '';
    } else if (rawPublishedAt is String) {
      publishedAt = rawPublishedAt.trim();
    } else {
      throw UpdateManifestException(
        '更新清单字段 publishedAt 必须是字符串',
        rawPublishedAt,
      );
    }

    final downloadPageUrl = _parseUrlOrRelativePath(
      json['downloadPageUrl'],
      fieldName: 'downloadPageUrl',
      requiredField: false,
    );

    return UpdateManifest(
      schemaVersion: schemaVersion,
      versionName: appVersion.versionName,
      buildNumber: buildNumber,
      appVersion: appVersion,
      apkUrl: apkUrl,
      sha256: sha256,
      fileSize: fileSize,
      changelog: changelog,
      minSupportedVersionRaw: minSupportedVersionRaw,
      minSupportedVersion: minSupportedVersion,
      publishedAt: publishedAt,
      downloadPageUrl: downloadPageUrl,
    );
  }

  Uri resolveApkUri(Uri manifestUri) {
    return _resolveAgainstManifest(apkUrl, manifestUri, fieldName: 'apkUrl');
  }

  Uri resolveDownloadPageUri(Uri manifestUri) {
    final rawPageUrl = downloadPageUrl;
    if (rawPageUrl != null && rawPageUrl.isNotEmpty) {
      return _resolveAgainstManifest(
        rawPageUrl,
        manifestUri,
        fieldName: 'downloadPageUrl',
      );
    }
    if (!_isValidHttpUri(manifestUri)) {
      throw UpdateManifestException(
        '更新源地址无效，无法推导下载页面地址',
        manifestUri.toString(),
      );
    }
    final resolved = manifestUri.resolve('./');
    if (!_isValidHttpUri(resolved)) {
      throw UpdateManifestException(
        '推导出的下载页面地址无效',
        resolved.toString(),
      );
    }
    return resolved;
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'schemaVersion': schemaVersion,
      'versionName': versionName,
      'buildNumber': buildNumber,
      'apkUrl': apkUrl,
      'sha256': sha256,
      'fileSize': fileSize,
      'changelog': changelog,
      'minSupportedVersion': minSupportedVersionRaw,
      'publishedAt': publishedAt,
      if (downloadPageUrl != null && downloadPageUrl!.isNotEmpty)
        'downloadPageUrl': downloadPageUrl,
    };
  }

  bool isNewerThan(AppVersion localVersion) =>
      appVersion.isNewerThan(localVersion);

  bool isLocalBelowMinSupported(AppVersion localVersion) =>
      localVersion.isOlderThan(minSupportedVersion);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is UpdateManifest &&
        schemaVersion == other.schemaVersion &&
        versionName == other.versionName &&
        buildNumber == other.buildNumber &&
        appVersion == other.appVersion &&
        apkUrl == other.apkUrl &&
        sha256 == other.sha256 &&
        fileSize == other.fileSize &&
        changelog == other.changelog &&
        minSupportedVersionRaw == other.minSupportedVersionRaw &&
        minSupportedVersion == other.minSupportedVersion &&
        publishedAt == other.publishedAt &&
        downloadPageUrl == other.downloadPageUrl;
  }

  @override
  int get hashCode => Object.hash(
        schemaVersion,
        versionName,
        buildNumber,
        appVersion,
        apkUrl,
        sha256,
        fileSize,
        changelog,
        minSupportedVersionRaw,
        minSupportedVersion,
        publishedAt,
        downloadPageUrl,
      );

  @override
  String toString() =>
      'UpdateManifest(version: ${appVersion.displayString}, '
      'apkUrl: $apkUrl, fileSize: $fileSize)';

  static int _parseSchemaVersion(Object? raw) {
    if (raw == null) {
      return currentSchemaVersion;
    }
    if (raw is! int) {
      throw UpdateManifestException('更新清单字段 schemaVersion 必须是整数', raw);
    }
    if (raw < 1 || raw > currentSchemaVersion) {
      throw UpdateManifestException(
        '不支持的更新清单格式版本 schemaVersion=$raw（仅支持 1..$currentSchemaVersion）',
        raw,
      );
    }
    return raw;
  }

  static int _parsePositiveInt(Object? raw, {required String fieldName}) {
    if (raw is! int || raw <= 0) {
      throw UpdateManifestException(
        '更新清单字段 $fieldName 必须是大于 0 的整数',
        raw,
      );
    }
    return raw;
  }

  static AppVersion _parseVersionName(Object? raw) {
    if (raw is! String || raw.trim().isEmpty) {
      throw UpdateManifestException('更新清单缺少有效的 versionName 字段', raw);
    }
    final trimmed = raw.trim();
    final AppVersion parsed;
    try {
      parsed = AppVersion.parse(trimmed);
    } on FormatException {
      throw UpdateManifestException(
        '更新清单字段 versionName 版本格式无效: $trimmed',
        raw,
      );
    }
    if (parsed.buildNumber != null) {
      throw UpdateManifestException(
        '更新清单字段 versionName 不能包含构建号（+），请单独填写 buildNumber',
        raw,
      );
    }
    return parsed;
  }

  static String _parseSha256(Object? raw) {
    if (raw is! String || raw.trim().isEmpty) {
      throw UpdateManifestException('更新清单缺少有效的 sha256 字段', raw);
    }
    var normalized = raw.trim();
    if (normalized.length >= 7 &&
        normalized.substring(0, 7).toLowerCase() == 'sha256:') {
      normalized = normalized.substring(7).trim();
    }
    normalized = normalized.toLowerCase();
    if (!_sha256HexPattern.hasMatch(normalized)) {
      throw UpdateManifestException(
        '更新清单字段 sha256 必须是 64 位十六进制校验值',
        raw,
      );
    }
    return normalized;
  }

  static String? _parseUrlOrRelativePath(
    Object? raw, {
    required String fieldName,
    required bool requiredField,
  }) {
    if (raw == null) {
      if (requiredField) {
        throw UpdateManifestException('更新清单缺少必填字段 $fieldName', raw);
      }
      return null;
    }
    if (raw is! String) {
      throw UpdateManifestException('更新清单字段 $fieldName 必须是字符串', raw);
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      if (requiredField) {
        throw UpdateManifestException('更新清单字段 $fieldName 不能为空', raw);
      }
      return null;
    }
    if (_unsafeUrlCharsPattern.hasMatch(trimmed)) {
      throw UpdateManifestException(
        '更新清单字段 $fieldName 包含非法空白或特殊字符',
        raw,
      );
    }

    final parsed = Uri.tryParse(trimmed);
    if (parsed == null) {
      throw UpdateManifestException(
        '更新清单字段 $fieldName 不是有效的链接或相对路径',
        raw,
      );
    }

    if (parsed.hasScheme) {
      if (!_isValidHttpUri(parsed)) {
        throw UpdateManifestException(
          '更新清单字段 $fieldName 仅支持 http/https 链接或相对路径',
          raw,
        );
      }
      return trimmed;
    }

    if (parsed.hasAuthority) {
      throw UpdateManifestException(
        '更新清单字段 $fieldName 不支持省略协议的绝对地址，请提供完整 http/https 链接或相对路径',
        raw,
      );
    }

    if (parsed.path.isEmpty && parsed.query.isEmpty) {
      throw UpdateManifestException(
        '更新清单字段 $fieldName 路径不能为空',
        raw,
      );
    }

    return trimmed;
  }

  static Uri _resolveAgainstManifest(
    String rawUrl,
    Uri manifestUri, {
    required String fieldName,
  }) {
    final parsed = Uri.tryParse(rawUrl);
    if (parsed == null) {
      throw UpdateManifestException(
        '更新清单字段 $fieldName 不是有效的链接或相对路径',
        rawUrl,
      );
    }

    final Uri resolved;
    if (parsed.hasScheme) {
      if (!_isValidHttpUri(parsed)) {
        throw UpdateManifestException(
          '更新清单字段 $fieldName 仅支持 http/https 链接',
          rawUrl,
        );
      }
      resolved = parsed;
    } else {
      if (!_isValidHttpUri(manifestUri)) {
        throw UpdateManifestException(
          '更新源地址无效，无法解析相对路径 $fieldName',
          manifestUri.toString(),
        );
      }
      resolved = manifestUri.resolve(rawUrl);
    }

    if (!_isValidHttpUri(resolved)) {
      throw UpdateManifestException(
        '解析后的 $fieldName 不是有效的 http/https 链接',
        resolved.toString(),
      );
    }
    return resolved;
  }

  static bool _isValidHttpUri(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    return (scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty;
  }
}
