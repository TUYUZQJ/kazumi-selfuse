import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

class LocalHistoryItem {
  const LocalHistoryItem({
    required this.id,
    required this.uri,
    required this.title,
    this.filePath,
    this.isContentUri = false,
    this.lastPositionMs = 0,
    this.durationMs = 0,
    required this.lastPlayedAtMs,
    this.lastSubtitlePath,
  });

  final String id;
  final String uri;
  final String title;
  final String? filePath;
  final bool isContentUri;
  final int lastPositionMs;
  final int durationMs;
  final int lastPlayedAtMs;
  final String? lastSubtitlePath;

  Duration get lastPosition => Duration(milliseconds: lastPositionMs);
  Duration get duration => Duration(milliseconds: durationMs);
  DateTime get lastPlayedAt =>
      DateTime.fromMillisecondsSinceEpoch(lastPlayedAtMs);

  double get progressRatio =>
      durationMs > 0 ? (lastPositionMs / durationMs).clamp(0.0, 1.0) : 0.0;

  /// Deterministic Hive-safe key (64-char sha256 hex, safely under Hive's 255-char key limit).
  static String computeId(String sourceKey) {
    final normalized =
        Platform.isWindows ? sourceKey.trim().toLowerCase() : sourceKey.trim();
    return sha256.convert(utf8.encode(normalized)).toString();
  }

  LocalHistoryItem copyWith({
    String? id,
    String? uri,
    String? title,
    String? filePath,
    bool? isContentUri,
    int? lastPositionMs,
    int? durationMs,
    int? lastPlayedAtMs,
    String? lastSubtitlePath,
    bool clearLastSubtitlePath = false,
  }) {
    return LocalHistoryItem(
      id: id ?? this.id,
      uri: uri ?? this.uri,
      title: title ?? this.title,
      filePath: filePath ?? this.filePath,
      isContentUri: isContentUri ?? this.isContentUri,
      lastPositionMs: lastPositionMs ?? this.lastPositionMs,
      durationMs: durationMs ?? this.durationMs,
      lastPlayedAtMs: lastPlayedAtMs ?? this.lastPlayedAtMs,
      lastSubtitlePath: clearLastSubtitlePath
          ? null
          : (lastSubtitlePath ?? this.lastSubtitlePath),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'uri': uri,
      'title': title,
      'filePath': filePath,
      'isContentUri': isContentUri,
      'lastPositionMs': lastPositionMs,
      'durationMs': durationMs,
      'lastPlayedAtMs': lastPlayedAtMs,
      'lastSubtitlePath': lastSubtitlePath,
    };
  }

  static LocalHistoryItem? fromJson(Map<String, dynamic> json) {
    try {
      final rawId = json['id'];
      final rawUri = json['uri'];
      final rawTitle = json['title'];
      final rawLastPlayedAtMs = json['lastPlayedAtMs'];

      if (rawId is! String || rawId.trim().isEmpty) {
        return null;
      }
      if (rawUri is! String || rawUri.trim().isEmpty) {
        return null;
      }
      if (rawTitle is! String || rawTitle.trim().isEmpty) {
        return null;
      }
      if (rawLastPlayedAtMs is! int || rawLastPlayedAtMs < 0) {
        return null;
      }

      final rawFilePath = json['filePath'];
      if (rawFilePath != null && rawFilePath is! String) {
        return null;
      }
      final filePath =
          rawFilePath is String && rawFilePath.isNotEmpty ? rawFilePath : null;

      final rawIsContentUri = json['isContentUri'];
      if (rawIsContentUri != null && rawIsContentUri is! bool) {
        return null;
      }
      final isContentUri = rawIsContentUri is bool ? rawIsContentUri : false;

      final rawLastPositionMs = json['lastPositionMs'];
      if (rawLastPositionMs != null && rawLastPositionMs is! int) {
        return null;
      }
      final lastPositionMs = rawLastPositionMs is int
          ? (rawLastPositionMs < 0 ? 0 : rawLastPositionMs)
          : 0;

      final rawDurationMs = json['durationMs'];
      if (rawDurationMs != null && rawDurationMs is! int) {
        return null;
      }
      final durationMs =
          rawDurationMs is int ? (rawDurationMs < 0 ? 0 : rawDurationMs) : 0;

      final rawLastSubtitlePath = json['lastSubtitlePath'];
      if (rawLastSubtitlePath != null && rawLastSubtitlePath is! String) {
        return null;
      }
      final lastSubtitlePath =
          rawLastSubtitlePath is String && rawLastSubtitlePath.isNotEmpty
              ? rawLastSubtitlePath
              : null;

      return LocalHistoryItem(
        id: rawId,
        uri: rawUri,
        title: rawTitle,
        filePath: filePath,
        isContentUri: isContentUri,
        lastPositionMs: lastPositionMs,
        durationMs: durationMs,
        lastPlayedAtMs: rawLastPlayedAtMs,
        lastSubtitlePath: lastSubtitlePath,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is LocalHistoryItem &&
        other.id == id &&
        other.uri == uri &&
        other.title == title &&
        other.filePath == filePath &&
        other.isContentUri == isContentUri &&
        other.lastPositionMs == lastPositionMs &&
        other.durationMs == durationMs &&
        other.lastPlayedAtMs == lastPlayedAtMs &&
        other.lastSubtitlePath == lastSubtitlePath;
  }

  @override
  int get hashCode => Object.hash(
        id,
        uri,
        title,
        filePath,
        isContentUri,
        lastPositionMs,
        durationMs,
        lastPlayedAtMs,
        lastSubtitlePath,
      );

  @override
  String toString() {
    return 'LocalHistoryItem(id: $id, title: $title, uri: $uri, '
        'lastPositionMs: $lastPositionMs, durationMs: $durationMs, '
        'lastPlayedAtMs: $lastPlayedAtMs)';
  }
}
