import 'package:flutter/foundation.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:path/path.dart' as p;

enum MediaLibrarySegment {
  jellyfin,
  local,
  manga,
  mangaServer,
  neosekai,
}

/// Adaptive poster wall column count for the unified Media Library:
/// - `< 400dp`: 3 columns
/// - `400..600dp`: 4 columns
/// - `> 600dp`: 5 columns
int libraryPosterGridColumns(double width) {
  if (width < 400) return 3;
  if (width <= 600) return 4;
  return 5;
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
  MediaLibrarySegment _segment = MediaLibrarySegment.jellyfin;
  List<JellyfinLibraryGroup> _cachedGroups = const <JellyfinLibraryGroup>[];
  String? _selectedViewId;

  MediaLibrarySegment get segment => _segment;
  List<JellyfinLibraryGroup> get cachedGroups => _cachedGroups;
  String? get selectedViewId => _selectedViewId;

  void selectSegment(MediaLibrarySegment value) {
    if (_segment == value) return;
    _segment = value;
    notifyListeners();
  }

  void updateJellyfinCache({
    required List<JellyfinLibraryGroup> groups,
    required String? selectedViewId,
  }) {
    _cachedGroups = List<JellyfinLibraryGroup>.unmodifiable(groups);
    _selectedViewId = selectedViewId;
  }

  void clearJellyfinCache() {
    _cachedGroups = const <JellyfinLibraryGroup>[];
    _selectedViewId = null;
  }
}
