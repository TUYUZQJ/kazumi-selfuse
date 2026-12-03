import 'dart:io';

import 'package:kazumi/services/update/update_manifest.dart';
import 'package:kazumi/services/update/update_source_prober.dart';
import 'package:kazumi/utils/version.dart';

enum UpdateCheckStatus {
  idle,
  checking,
  upToDate,
  updateAvailable,
  unconfigured,
  error,
  skippedNotWifi;

  String get storageValue => name;

  static UpdateCheckStatus fromStorageValue(String raw) {
    final cleaned = raw.trim();
    for (final value in UpdateCheckStatus.values) {
      if (value.name == cleaned) {
        return value;
      }
    }
    return UpdateCheckStatus.idle;
  }
}

class UpdateInfo {
  const UpdateInfo({
    required this.manifest,
    required this.currentVersion,
    required this.sourceUrl,
    required this.manifestUrl,
    required this.apkDownloadUrl,
    required this.downloadPageUrl,
    this.sourceLatency,
  });

  final UpdateManifest manifest;
  final AppVersion currentVersion;
  final String sourceUrl;
  final String manifestUrl;
  final String apkDownloadUrl;
  final String downloadPageUrl;
  final Duration? sourceLatency;

  AppVersion get remoteVersion => manifest.appVersion;

  String get versionDisplay => manifest.appVersion.displayString;

  String get changelog => manifest.changelog;

  int get fileSize => manifest.fileSize;

  String get sha256 => manifest.sha256;

  String get publishedAt => manifest.publishedAt;

  AppVersion get minSupportedVersion => manifest.minSupportedVersion;

  bool get isBelowMinSupportedVersion =>
      manifest.isLocalBelowMinSupported(currentVersion);

  String get sourceHostLabel {
    final uri = Uri.tryParse(sourceUrl.trim());
    if (uri == null || uri.host.isEmpty) {
      return sourceUrl;
    }
    final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
    return uri.hasPort ? '$host:${uri.port}' : host;
  }

  bool get supportsInAppInstall => Platform.isAndroid;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is UpdateInfo &&
        other.manifest == manifest &&
        other.currentVersion == currentVersion &&
        other.sourceUrl == sourceUrl &&
        other.manifestUrl == manifestUrl &&
        other.apkDownloadUrl == apkDownloadUrl &&
        other.downloadPageUrl == downloadPageUrl &&
        other.sourceLatency == sourceLatency;
  }

  @override
  int get hashCode => Object.hash(
        manifest,
        currentVersion,
        sourceUrl,
        manifestUrl,
        apkDownloadUrl,
        downloadPageUrl,
        sourceLatency,
      );

  @override
  String toString() =>
      'UpdateInfo(version: $versionDisplay, sourceUrl: $sourceUrl)';
}

class UpdateCheckOutcome {
  const UpdateCheckOutcome({
    required this.status,
    required this.checkedAt,
    required this.message,
    required this.currentVersion,
    this.updateInfo,
    this.probeReport,
  });

  final UpdateCheckStatus status;
  final DateTime checkedAt;
  final String message;
  final AppVersion currentVersion;
  final UpdateInfo? updateInfo;
  final UpdateSourceProbeReport? probeReport;

  bool get hasUpdate =>
      status == UpdateCheckStatus.updateAvailable && updateInfo != null;

  @override
  String toString() =>
      'UpdateCheckOutcome(status: ${status.name}, message: $message, '
      'currentVersion: ${currentVersion.displayString}, '
      'hasUpdate: $hasUpdate)';
}

class UpdateStatusSnapshot {
  const UpdateStatusSnapshot({
    this.status = UpdateCheckStatus.idle,
    this.lastCheckedAt,
    this.lastResultMessage = '',
    this.activeSourceUrl = '',
    this.availableUpdate,
    this.isChecking = false,
  });

  final UpdateCheckStatus status;
  final DateTime? lastCheckedAt;
  final String lastResultMessage;
  final String activeSourceUrl;
  final UpdateInfo? availableUpdate;
  final bool isChecking;

  UpdateStatusSnapshot copyWith({
    UpdateCheckStatus? status,
    DateTime? lastCheckedAt,
    bool clearLastCheckedAt = false,
    String? lastResultMessage,
    String? activeSourceUrl,
    UpdateInfo? availableUpdate,
    bool clearAvailableUpdate = false,
    bool? isChecking,
  }) {
    return UpdateStatusSnapshot(
      status: status ?? this.status,
      lastCheckedAt:
          clearLastCheckedAt ? null : (lastCheckedAt ?? this.lastCheckedAt),
      lastResultMessage: lastResultMessage ?? this.lastResultMessage,
      activeSourceUrl: activeSourceUrl ?? this.activeSourceUrl,
      availableUpdate: clearAvailableUpdate
          ? null
          : (availableUpdate ?? this.availableUpdate),
      isChecking: isChecking ?? this.isChecking,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is UpdateStatusSnapshot &&
        other.status == status &&
        other.lastCheckedAt == lastCheckedAt &&
        other.lastResultMessage == lastResultMessage &&
        other.activeSourceUrl == activeSourceUrl &&
        other.availableUpdate == availableUpdate &&
        other.isChecking == isChecking;
  }

  @override
  int get hashCode => Object.hash(
        status,
        lastCheckedAt,
        lastResultMessage,
        activeSourceUrl,
        availableUpdate,
        isChecking,
      );

  @override
  String toString() =>
      'UpdateStatusSnapshot(status: ${status.name}, '
      'lastCheckedAt: $lastCheckedAt, activeSourceUrl: $activeSourceUrl, '
      'isChecking: $isChecking)';
}
