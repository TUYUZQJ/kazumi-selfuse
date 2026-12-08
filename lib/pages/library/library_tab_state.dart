import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path/path.dart' as p;

enum MediaLibrarySegment {
  jellyfin,
  local,
  manga,
  mangaServer,
  neosekai,
}

/// Upper bound for the poster wall content width of every media library
/// segment. Matches the 960/1000/1120 caps used elsewhere in the app
/// (`library_local_view`, `jellyfin_series_page`, `search_page`, ...).
const double libraryMaxContentWidth = 1120;

/// Adaptive poster wall column count for the unified Media Library, shared by
/// all four segments (Jellyfin / local manga / remote manga / NeoSekai).
///
/// [width] is the usable content width: the window width minus the segment's
/// horizontal insets, already capped at [libraryMaxContentWidth]. Breakpoints
/// keep the historical narrow behaviour (3 columns below 376dp of content, 4 up
/// to 576dp — the same numbers as the old 400/600dp window breakpoints with the
/// 12dp compact inset) and then spread wide layouts by a target tile width
/// instead of stretching a fixed 5 columns:
/// - `576..840dp`: target ≈156dp, 4–5 columns
/// - `>= 840dp`: target ≈160dp, 5–8 columns
int libraryPosterGridColumns(double width) {
  if (width < 376) return 3;
  if (width <= 576) return 4;
  if (width < 840) return (width / 156).floor().clamp(4, 5);
  return (width / 160).floor().clamp(5, 8);
}

/// Shared horizontal geometry for one media library segment: a centered
/// content box capped at [libraryMaxContentWidth] plus the resulting column
/// count, so wide windows stop stretching posters to the window width.
class LibraryPosterLayout {
  const LibraryPosterLayout({
    required this.horizontalInset,
    required this.contentWidth,
    required this.crossAxisCount,
  });

  /// Computes the centered layout for a segment rendered in [maxWidth].
  ///
  /// [compactInset] / [wideInset] are the segment's preferred side paddings at
  /// narrow / wide widths; they are only honored while the content box fits
  /// below [libraryMaxContentWidth], afterwards the leftover space is split
  /// evenly so the wall stays centered.
  factory LibraryPosterLayout.fromWidth(
    double maxWidth, {
    double compactInset = 12,
    double wideInset = 16,
    double compactBreakpoint = 600,
  }) {
    final baseInset = maxWidth < compactBreakpoint ? compactInset : wideInset;
    final available = math.max(0.0, maxWidth - baseInset * 2);
    final contentWidth = math.min(available, libraryMaxContentWidth);
    return LibraryPosterLayout(
      horizontalInset: math.max(0.0, (maxWidth - contentWidth) / 2),
      contentWidth: contentWidth,
      crossAxisCount: libraryPosterGridColumns(contentWidth),
    );
  }

  final double horizontalInset;
  final double contentWidth;
  final int crossAxisCount;
}

/// Formats the tail of a local file's parent directory path for compact display.
String formatLocalPathTail(String? filePath, {int maxSegments = 2}) {
  final trimmed = filePath?.trim() ?? '';
  if (trimmed.isEmpty) {
    return '系统文件';
  }
  final dir = p.dirname(trimmed);
  if (dir.isEmpty || dir == '.' || dir == p.separator || dir == '/') {
    return trimmed;
  }
  final parts = p
      .split(dir)
      .where(
        (segment) =>
            segment.isNotEmpty && segment != p.separator && segment != '/',
      )
      .toList(growable: false);
  if (parts.isEmpty) {
    return dir;
  }
  if (parts.length <= maxSegments) {
    return parts.join('/');
  }
  return '…/${parts.sublist(parts.length - maxSegments).join('/')}';
}

/// Extracts a short uppercase container extension (e.g. MKV, MP4) when present.
String? extractLocalVideoFormatBadge(String? filePath, String title) {
  final source = (filePath != null && filePath.trim().isNotEmpty)
      ? filePath.trim()
      : title.trim();
  final rawExt = p.extension(source).replaceFirst('.', '').trim().toUpperCase();
  if (rawExt.isEmpty || rawExt.length > 5) {
    return null;
  }
  return rawExt;
}

/// Lightweight tab-scoped state that survives bottom-tab switches inside `/tab`.
class MediaLibraryTabState extends ChangeNotifier {
  static const Duration jellyfinWarmFreshnessTtl = Duration(seconds: 30);

  MediaLibrarySegment _segment = MediaLibrarySegment.jellyfin;
  List<JellyfinLibraryGroup> _cachedGroups = const <JellyfinLibraryGroup>[];
  List<JellyfinMediaItem> _cachedResumeItems = const <JellyfinMediaItem>[];
  String? _selectedViewId;
  bool _hydratedFromDisk = false;
  DateTime? _lastSyncedAt;
  int? _lastSyncedProgressRevision;

  MediaLibrarySegment get segment => _segment;
  List<JellyfinLibraryGroup> get cachedGroups => _cachedGroups;
  List<JellyfinMediaItem> get cachedResumeItems => _cachedResumeItems;
  String? get selectedViewId => _selectedViewId;

  /// 当前内存缓存是否来自冷启动磁盘快照（尚未在本会话被真实网络数据覆盖）。
  bool get isJellyfinCacheFromDisk => _hydratedFromDisk;

  /// 判断本会话内存缓存是否足够新鲜，用于切走再切回底部标签时避免无意义重复拉取。
  bool isJellyfinCacheFresh({
    required int progressRevision,
    DateTime? now,
    Duration ttl = jellyfinWarmFreshnessTtl,
  }) {
    if (_cachedGroups.isEmpty || _hydratedFromDisk) {
      return false;
    }
    final syncedAt = _lastSyncedAt;
    if (syncedAt == null || _lastSyncedProgressRevision != progressRevision) {
      return false;
    }
    final elapsed = (now ?? DateTime.now()).difference(syncedAt);
    return !elapsed.isNegative && elapsed < ttl;
  }

  /// 冷启动时若内存缓存为空，同步从 Hive 恢复紧凑快照，让首屏 300ms 内先出海报墙。
  bool hydrateJellyfinCacheIfNeeded(JellyfinConfig config, {DateTime? now}) {
    if (_cachedGroups.isNotEmpty) {
      return true;
    }
    if (!config.isConfigured || !GStorage.isSettingReady) {
      return false;
    }
    final raw = GStorage.tryGetSetting(SettingsKeys.jellyfinLibraryCache);
    final snapshot = JellyfinLibraryCacheSnapshot.tryDecode(
      raw,
      expectedScope: JellyfinLibraryCacheSnapshot.buildScope(config),
      now: now,
    );
    if (snapshot == null) {
      return false;
    }
    _cachedGroups = snapshot.groups;
    _cachedResumeItems = snapshot.resumeItems;
    _selectedViewId = snapshot.selectedViewId;
    _hydratedFromDisk = true;
    return true;
  }

  void selectSegment(MediaLibrarySegment value) {
    if (_segment == value) return;
    _segment = value;
    notifyListeners();
  }

  void updateJellyfinCache({
    required List<JellyfinLibraryGroup> groups,
    required String? selectedViewId,
    List<JellyfinMediaItem>? resumeItems,
    JellyfinConfig? persistForConfig,
    int? progressRevision,
    DateTime? syncedAt,
  }) {
    _cachedGroups = List<JellyfinLibraryGroup>.unmodifiable(groups);
    if (resumeItems != null) {
      _cachedResumeItems = List<JellyfinMediaItem>.unmodifiable(resumeItems);
    }
    _selectedViewId = selectedViewId;
    if (persistForConfig != null) {
      _hydratedFromDisk = false;
      _lastSyncedAt = syncedAt ?? DateTime.now();
      _lastSyncedProgressRevision = progressRevision;
      if (GStorage.isSettingReady) {
        if (groups.isEmpty || !persistForConfig.isConfigured) {
          if (GStorage.tryGetSetting(
            SettingsKeys.jellyfinLibraryCache,
          ).isNotEmpty) {
            unawaited(
              GStorage.putSetting(
                SettingsKeys.jellyfinLibraryCache,
                '',
              ).catchError((_) {}),
            );
          }
        } else {
          final snapshot = JellyfinLibraryCacheSnapshot(
            scope: JellyfinLibraryCacheSnapshot.buildScope(persistForConfig),
            savedAtMs: _lastSyncedAt!.millisecondsSinceEpoch,
            selectedViewId: selectedViewId,
            groups: _cachedGroups,
            resumeItems: _cachedResumeItems,
          );
          unawaited(
            GStorage.putSetting(
              SettingsKeys.jellyfinLibraryCache,
              snapshot.encode(),
            ).catchError((_) {}),
          );
        }
      }
    }
  }

  void clearJellyfinCache({bool clearPersisted = false}) {
    _cachedGroups = const <JellyfinLibraryGroup>[];
    _cachedResumeItems = const <JellyfinMediaItem>[];
    _selectedViewId = null;
    _hydratedFromDisk = false;
    _lastSyncedAt = null;
    _lastSyncedProgressRevision = null;
    if (clearPersisted &&
        GStorage.isSettingReady &&
        GStorage.tryGetSetting(SettingsKeys.jellyfinLibraryCache).isNotEmpty) {
      unawaited(
        GStorage.putSetting(SettingsKeys.jellyfinLibraryCache, '').catchError(
          (_) {},
        ),
      );
    }
  }
}
