import 'package:kazumi/modules/manga/manga_models.dart';

/// Route arguments for `/manga/detail`.
class MangaDetailRouteArgs {
  const MangaDetailRouteArgs({required this.manga});

  final MangaItem manga;
}

/// Route arguments for `/manga/reader`.
class MangaReaderRouteArgs {
  const MangaReaderRouteArgs({
    required this.manga,
    this.initialChapterIndex,
    this.initialPageIndex,
    this.startFromBeginning = false,
  });

  final MangaItem manga;

  /// Explicit 0-based chapter index override. When null and
  /// [startFromBeginning] is false, resumes from persisted progress.
  final int? initialChapterIndex;

  /// Explicit 0-based page index override. When null and
  /// [startFromBeginning] is false, resumes from persisted progress.
  final int? initialPageIndex;

  /// When true, ignores saved progress and starts at chapter 0, page 0.
  final bool startFromBeginning;
}
