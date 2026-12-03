import 'package:kazumi/modules/manga_server/manga_server_models.dart';

/// Route arguments for `/settings/manga-servers/editor`.
class MangaServerEditorRouteArgs {
  const MangaServerEditorRouteArgs({this.serverId});

  /// Null when creating a new server; existing server ID when editing.
  final String? serverId;
}

/// Route arguments for `/manga-servers/`.
class MangaServerLibraryRouteArgs {
  const MangaServerLibraryRouteArgs({this.initialServerId});

  final String? initialServerId;
}

/// Route arguments for `/manga-servers/series`.
class MangaServerSeriesRouteArgs {
  const MangaServerSeriesRouteArgs({
    required this.serverId,
    required this.series,
  });

  final String serverId;
  final MangaServerSeries series;
}

/// Route arguments for `/manga-servers/reader`.
class MangaServerReaderRouteArgs {
  const MangaServerReaderRouteArgs({
    required this.serverId,
    required this.series,
    required this.chapters,
    required this.initialChapterIndex,
    this.startFromBeginning = false,
  });

  final String serverId;
  final MangaServerSeries series;
  final List<MangaServerChapter> chapters;
  final int initialChapterIndex;
  final bool startFromBeginning;
}
