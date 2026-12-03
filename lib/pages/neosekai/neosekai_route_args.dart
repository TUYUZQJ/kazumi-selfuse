import 'package:flutter/foundation.dart';
import 'package:kazumi/modules/neosekai/neosekai_models.dart';

/// Route arguments for the NeoSekai browse page (`/neosekai/`).
@immutable
class NeoSekaiBrowseRouteArgs {
  const NeoSekaiBrowseRouteArgs({this.initialFilter});

  final NeoSekaiWorksFilter? initialFilter;
}

/// Route arguments for the NeoSekai work detail page (`/neosekai/work`).
@immutable
class NeoSekaiWorkRouteArgs {
  const NeoSekaiWorkRouteArgs({
    required this.workId,
    this.initialWork,
  });

  final int workId;
  final NeoSekaiWork? initialWork;
}

/// Route arguments for the NeoSekai manga reader page (`/neosekai/manga`).
@immutable
class NeoSekaiMangaReaderRouteArgs {
  const NeoSekaiMangaReaderRouteArgs({
    required this.work,
    required this.units,
    this.initialUnitIndex = 0,
    this.startFromBeginning = false,
  });

  final NeoSekaiWork work;
  final List<NeoSekaiUnit> units;
  final int initialUnitIndex;
  final bool startFromBeginning;
}

/// Route arguments for the NeoSekai novel reader page (`/neosekai/novel`).
@immutable
class NeoSekaiNovelReaderRouteArgs {
  const NeoSekaiNovelReaderRouteArgs({
    required this.work,
    required this.units,
    this.initialUnitIndex = 0,
    this.startFromBeginning = false,
  });

  final NeoSekaiWork work;
  final List<NeoSekaiUnit> units;
  final int initialUnitIndex;
  final bool startFromBeginning;
}

/// Route arguments for the NeoSekai ASMR audio/video player page (`/neosekai/asmr`).
@immutable
class NeoSekaiAsmrPlayerRouteArgs {
  const NeoSekaiAsmrPlayerRouteArgs({
    required this.work,
    required this.units,
    this.initialUnitIndex = 0,
    this.initialItemIndex = 0,
  });

  final NeoSekaiWork work;
  final List<NeoSekaiUnit> units;
  final int initialUnitIndex;
  final int initialItemIndex;
}
