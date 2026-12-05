import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/pages/collect/collect_controller.dart';
import 'package:kazumi/pages/history/history_controller.dart';
import 'package:kazumi/pages/library/library_tab_state.dart';
import 'package:kazumi/pages/library/media_library_page.dart';
import 'package:kazumi/pages/local/local_history_controller.dart';
import 'package:kazumi/pages/manga/library_manga_view.dart';
import 'package:kazumi/pages/manga/manga_detail_page.dart';
import 'package:kazumi/pages/manga/manga_library_controller.dart';
import 'package:kazumi/pages/manga/manga_reader_controller.dart';
import 'package:kazumi/pages/manga/manga_reader_page.dart';
import 'package:kazumi/pages/manga/manga_route_args.dart';
import 'package:kazumi/pages/manga/widgets/manga_reader_views.dart';
import 'package:kazumi/pages/my/my_controller.dart';
import 'package:kazumi/plugins/plugins.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/repositories/collect_crud_repository.dart';
import 'package:kazumi/repositories/danmaku_shield_repository.dart';
import 'package:kazumi/repositories/download_repository.dart';
import 'package:kazumi/repositories/history_repository.dart';
import 'package:kazumi/repositories/local_history_repository.dart';
import 'package:kazumi/repositories/manga_repository.dart';
import 'package:kazumi/services/backup/backup_models.dart';
import 'package:kazumi/services/backup/backup_service.dart';
import 'package:kazumi/services/jellyfin/jellyfin_playback_reporter.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/local/local_media_picker_service.dart';
import 'package:kazumi/services/manga/manga_archive_service.dart';
import 'package:kazumi/services/manga/manga_image_provider.dart';
import 'package:kazumi/services/manga/manga_picker_service.dart';
import 'package:kazumi/services/manga/manga_scanner_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/sync/webdav.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

/// Standard valid 67-byte 1x1 transparent PNG.
final Uint8List _tinyPngBytes = Uint8List.fromList(const <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.rootPath);

  final String rootPath;

  @override
  Future<String?> getApplicationSupportPath() async => rootPath;

  @override
  Future<String?> getTemporaryPath() async => rootPath;
}

File _writeFileBytes(String filePath, List<int> bytes) {
  final file = File(filePath);
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes, flush: true);
  return file;
}

File _writePng(String filePath) => _writeFileBytes(filePath, _tinyPngBytes);

File _writeZipArchive(String archivePath, Map<String, List<int>> entries) {
  final archive = Archive();
  entries.forEach((String name, List<int> data) {
    archive.addFile(ArchiveFile(name, data.length, data));
  });
  final encoded = ZipEncoder().encode(archive);
  return _writeFileBytes(archivePath, encoded);
}

Future<void> _pumpUntilCondition(
  WidgetTester tester,
  bool Function() predicate, {
  int maxAttempts = 60,
  Duration step = const Duration(milliseconds: 25),
}) async {
  for (var i = 0; i < maxAttempts; i++) {
    if (predicate()) return;
    await tester.runAsync(() => Future<void>.delayed(step));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _drainWidgetTreeAndHive(
  WidgetTester tester, {
  MangaRepository? repo,
}) async {
  // Unmount the widget tree while FakeAsync is still active so dispose() runs
  // before the test zone tears down.
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();

  // Interleave brief real-time waits with FakeAsync pumps so any unawaited
  // Hive writes started inside dispose() (e.g. saveProgressNow) complete their
  // real disk I/O AND run their FakeAsync microtask continuations to release
  // Hive's internal write lock.
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump();
  }

  await tester.runAsync(() async {
    if (repo != null) {
      await repo.setPreloadPages(repo.getPreloadPages());
    }
    await GStorage.flushSettings();
  });
  await tester.pump();

  PaintingBinding.instance.imageCache.clear();
  PaintingBinding.instance.imageCache.clearLiveImages();
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 20)),
  );
}

Future<bool> _tryDeleteDirectory(Directory dir) async {
  for (var attempt = 0; attempt < 5; attempt++) {
    if (!await dir.exists()) return true;
    try {
      await dir.delete(recursive: true);
      return true;
    } on FileSystemException {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
  }
  return !await dir.exists();
}

Future<void> _singleTapViewportAndSettleHud(
  WidgetTester tester,
  Offset position,
) async {
  await tester.tapAt(position);
  // Wait past kDoubleTapTimeout (300ms) so GestureDetector resolves single tap.
  await tester.pump(const Duration(milliseconds: 360));
  // Complete the 160ms HUD fade animation.
  await tester.pump(const Duration(milliseconds: 220));
}

MangaItem _createMultiChapterDiskManga(
  Directory baseDir, {
  required String title,
  required List<({String name, int pageCount})> chapters,
}) {
  final mangaDir = Directory(p.join(baseDir.path, title))
    ..createSync(recursive: true);
  final normalizedMangaPath = normalizeMangaPath(mangaDir.path);
  final builtChapters = <MangaChapter>[];

  for (var c = 0; c < chapters.length; c++) {
    final chapterSpec = chapters[c];
    final chapterDir = Directory(p.join(mangaDir.path, chapterSpec.name))
      ..createSync(recursive: true);
    final pages = <MangaPageSource>[];
    for (var i = 1; i <= chapterSpec.pageCount; i++) {
      final padded = i.toString().padLeft(3, '0');
      final file = _writePng(p.join(chapterDir.path, '$padded.png'));
      pages.add(MangaPageSource.file(file.path));
    }
    builtChapters.add(
      MangaChapter(
        id: normalizeMangaPath(chapterDir.path),
        title: chapterSpec.name,
        index: c,
        sourceType: MangaSourceType.folder,
        pages: pages,
      ),
    );
  }

  return MangaItem(
    id: normalizedMangaPath,
    title: title,
    path: normalizedMangaPath,
    rootDirectory: normalizeMangaPath(baseDir.path),
    sourceType: MangaSourceType.folder,
    chapters: builtChapters,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const backupTestKdfIterations = 2000;

  late Directory hiveRootDir;
  late Directory snapshotsDir;
  late PathProviderPlatform originalPaths;
  late PluginsController pluginsController;
  late CollectController collectController;
  late HistoryController historyController;
  late MyController myController;
  late DanmakuShieldRepository shieldRepository;
  late JellyfinService jellyfinService;
  late WebDav webDav;
  late BackupService backupService;
  late Directory tempDir;
  final pendingCleanupDirs = <Directory>[];

  Future<void> clearAllStorage() async {
    final existingSettings = GStorage.exportSettingEntries();
    for (final key in existingSettings.keys) {
      await GStorage.deleteRawSettingByName(key);
    }
    await GStorage.flushSettings();
    await GStorage.collectibles.clear();
    await GStorage.collectChanges.clear();
    await GStorage.histories.clear();
    await GStorage.shieldList.clear();
    await GStorage.searchHistory.clear();
    await GStorage.playbackMemory.clear();
    await GStorage.danmakuSourceMemory.clear();
    await GStorage.localHistory.clear();
    await GStorage.flushAllPersistentBoxes();

    await pluginsController.replacePluginsFromBackup(const <Plugin>[]);
    collectController.loadCollectibles();
    historyController.init();
    await myController.loadShieldList();
    jellyfinService.reloadFromStorage();
    webDav.initialized = false;

    if (await snapshotsDir.exists()) {
      await snapshotsDir.delete(recursive: true);
    }
    await snapshotsDir.create(recursive: true);
  }

  setUpAll(() async {
    hiveRootDir = await Directory.systemTemp.createTemp('kazumi_manga_hive_');
    snapshotsDir = Directory(p.join(hiveRootDir.path, 'snapshots'));
    await snapshotsDir.create(recursive: true);
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPathProvider(hiveRootDir.path);
    Hive.init(p.join(hiveRootDir.path, 'hive'));
    await GStorage.init();

    pluginsController = PluginsController();
    await pluginsController.init();
    final collectCrudRepo = CollectCrudRepository();
    collectController = CollectController(collectCrudRepo);
    final historyRepo = HistoryRepository(
      progressSyncAppender: ({
        required history,
        required episode,
        required road,
        required progressMs,
        required updatedAt,
      }) async {},
      deleteSyncAppender: (_) async {},
      clearSyncAppender: () async {},
    );
    historyController = HistoryController(historyRepo);
    shieldRepository = DanmakuShieldRepository();
    myController = MyController(
      historyRepo,
      DownloadRepository(),
      shieldRepository,
    );
    jellyfinService = JellyfinService();
    webDav = WebDav();
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('kazumi_manga_case_');
    var fakeNow = DateTime.utc(2026, 12, 3, 10, 0, 0);
    backupService = BackupService(
      pluginsController: pluginsController,
      collectController: collectController,
      historyController: historyController,
      myController: myController,
      danmakuShieldRepository: shieldRepository,
      jellyfinService: jellyfinService,
      webDav: webDav,
      snapshotDirectoryProvider: () => snapshotsDir,
      kdfIterations: backupTestKdfIterations,
      appVersionProvider: () => '2.4.7-test',
      platformProvider: () => 'windows',
      nowProvider: () {
        fakeNow = fakeNow.add(const Duration(seconds: 1));
        return fakeNow;
      },
    );
    await clearAllStorage();
  });

  tearDown(() async {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    if (!await _tryDeleteDirectory(tempDir)) {
      pendingCleanupDirs.add(tempDir);
    }
  });

  tearDownAll(() async {
    await shieldRepository.dispose();
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    for (final dir in pendingCleanupDirs) {
      await _tryDeleteDirectory(dir);
    }
    await _tryDeleteDirectory(hiveRootDir);
  });

  // ===========================================================================
  // Group 1: Models, Natural Sorting & Extension Filtering
  // ===========================================================================
  group('1. Models, Natural Sorting & Extension Filtering', () {
    test('compareMangaNatural sorts numeric filenames and CJK chapters naturally', () {
      final pageNames = <String>['100.jpg', '2.jpg', '10.jpg', '1.jpg']
        ..sort(compareMangaNatural);
      expect(pageNames, equals(<String>['1.jpg', '2.jpg', '10.jpg', '100.jpg']));

      final chapterNames = <String>['第10话', '第2话', '第100话', '第1话']
        ..sort(compareMangaNatural);
      expect(chapterNames, equals(<String>['第1话', '第2话', '第10话', '第100话']));

      final prefixed = <String>['Ch.10', 'Ch.2', 'Ch.01']
        ..sort(compareMangaNatural);
      expect(prefixed, equals(<String>['Ch.01', 'Ch.2', 'Ch.10']));
    });

    test('isSupportedMangaImage accepts supported formats case-insensitively and rejects junk', () {
      const supported = <String>[
        '001.jpg',
        '002.JPG',
        '003.jpeg',
        '004.JPEG',
        '005.png',
        '006.Png',
        '007.webp',
        '008.WEBP',
        '009.gif',
        '010.GIF',
        '011.avif',
        '012.AVIF',
        'folder/第01话/page_01.Jpg',
      ];
      for (final name in supported) {
        expect(isSupportedMangaImage(name), isTrue, reason: 'Expected $name to be supported');
      }

      const rejected = <String>[
        'readme.txt',
        'episode.mp4',
        '.DS_Store',
        '._001.jpg',
        '__MACOSX/001.jpg',
        'nested/__MACOSX/002.png',
        'Thumbs.db',
        'desktop.ini',
        '.hidden.png',
        'folder/.hidden_dir/001.jpg',
        'ComicInfo.xml',
      ];
      for (final name in rejected) {
        expect(isSupportedMangaImage(name), isFalse, reason: 'Expected $name to be rejected');
      }
    });

    test('buildMangaSpreads, orderedForDirection and mangaSpreadIndexForPage handle even/odd & RTL/LTR', () {
      // Even pages (4 pages -> 2 spreads: (0,1), (2,3))
      final evenSpreads = buildMangaSpreads(4);
      expect(evenSpreads, hasLength(2));
      expect(evenSpreads[0], equals(const MangaSpread(spreadIndex: 0, firstPageIndex: 0, secondPageIndex: 1)));
      expect(evenSpreads[1], equals(const MangaSpread(spreadIndex: 1, firstPageIndex: 2, secondPageIndex: 3)));
      expect(evenSpreads[0].isSingle, isFalse);
      expect(evenSpreads[0].orderedForDirection(MangaReadingDirection.rtl), equals((1, 0)));
      expect(evenSpreads[0].orderedForDirection(MangaReadingDirection.ltr), equals((0, 1)));

      // Odd pages (3 pages -> (0,1), (2,null))
      final oddSpreads = buildMangaSpreads(3);
      expect(oddSpreads, hasLength(2));
      expect(oddSpreads[0], equals(const MangaSpread(spreadIndex: 0, firstPageIndex: 0, secondPageIndex: 1)));
      expect(oddSpreads[1], equals(const MangaSpread(spreadIndex: 1, firstPageIndex: 2, secondPageIndex: null)));
      expect(oddSpreads[1].isSingle, isTrue);
      expect(oddSpreads[1].orderedForDirection(MangaReadingDirection.rtl), equals((null, 2)));
      expect(oddSpreads[1].orderedForDirection(MangaReadingDirection.ltr), equals((2, null)));

      // Empty pages
      expect(buildMangaSpreads(0), isEmpty);

      // Spread index mapping
      expect(mangaSpreadIndexForPage(0, 5), 0);
      expect(mangaSpreadIndexForPage(1, 5), 0);
      expect(mangaSpreadIndexForPage(2, 5), 1);
      expect(mangaSpreadIndexForPage(3, 5), 1);
      expect(mangaSpreadIndexForPage(4, 5), 2);
      expect(mangaSpreadIndexForPage(-3, 5), 0);
      expect(mangaSpreadIndexForPage(99, 5), 2);
      expect(mangaSpreadIndexForPage(0, 0), 0);
    });
  });

  // ===========================================================================
  // Group 2: Directory Scanning Rules (MangaScannerService)
  // ===========================================================================
  group('2. Directory Scanning Rules (MangaScannerService)', () {
    late MangaArchiveService archiveService;
    late MangaScannerService scanner;

    setUp(() {
      archiveService = MangaArchiveService();
      scanner = MangaScannerService(archiveService: archiveService);
    });

    test('scans multi-chapter folder layout with natural ordering and cover selection', () async {
      final libraryDir = Directory(p.join(tempDir.path, 'Library'));
      final ch1Dir = p.join(libraryDir.path, '海贼王', '第01话');
      final ch2Dir = p.join(libraryDir.path, '海贼王', '第02话');

      final coverFile = _writePng(p.join(ch1Dir, '001.jpg'));
      _writePng(p.join(ch1Dir, '002.png'));
      _writePng(p.join(ch1Dir, '010.webp'));
      _writePng(p.join(ch2Dir, '001.jpg'));

      final items = await scanner.scanDirectory(libraryDir.path);
      expect(items, hasLength(1));

      final manga = items.single;
      expect(manga.title, '海贼王');
      expect(manga.sourceType, MangaSourceType.folder);
      expect(manga.chapterCount, 2);
      expect(manga.totalPageCount, 4);
      expect(
        manga.chapters.map((c) => c.title).toList(),
        equals(<String>['第01话', '第02话']),
      );
      expect(
        manga.chapters[0].pages.map((page) => page.displayName).toList(),
        equals(<String>['001.jpg', '002.png', '010.webp']),
      );
      expect(manga.coverPage?.filePath, normalizeMangaPath(coverFile.path));
    });

    test('scans single-chapter flat folder inside library root', () async {
      final libraryDir = Directory(p.join(tempDir.path, 'Library'));
      final oneshotDir = p.join(libraryDir.path, '短篇集');

      final firstPage = _writePng(p.join(oneshotDir, '001.jpg'));
      _writePng(p.join(oneshotDir, '002.gif'));
      _writePng(p.join(oneshotDir, '003.avif'));

      final items = await scanner.scanDirectory(libraryDir.path);
      expect(items, hasLength(1));

      final manga = items.single;
      expect(manga.title, '短篇集');
      expect(manga.chapterCount, 1);
      expect(manga.totalPageCount, 3);
      expect(manga.coverPage?.filePath, normalizeMangaPath(firstPage.path));
      expect(
        manga.chapters.single.pages.map((page) => page.displayName).toList(),
        equals(<String>['001.jpg', '002.gif', '003.avif']),
      );
    });

    test('scans mixed library root and ignores unrelated non-image folders', () async {
      final libraryDir = Directory(p.join(tempDir.path, 'Library'));

      // 1. Multi-chapter folder
      _writePng(p.join(libraryDir.path, '海贼王', '第01话', '001.jpg'));
      _writePng(p.join(libraryDir.path, '海贼王', '第02话', '001.jpg'));
      _writePng(p.join(libraryDir.path, '海贼王', '第02话', '002.jpg'));

      // 2. Single-chapter folder
      _writePng(p.join(libraryDir.path, '短篇集', '001.png'));
      _writePng(p.join(libraryDir.path, '短篇集', '002.png'));

      // 3. CBZ archive at library root
      _writeZipArchive(p.join(libraryDir.path, '单行本.cbz'), <String, List<int>>{
        '001.png': _tinyPngBytes,
        '002.png': _tinyPngBytes,
        '003.png': _tinyPngBytes,
      });

      // 4. Unrelated folder & OS junk
      _writeFileBytes(
        p.join(libraryDir.path, 'notes', 'readme.txt'),
        'just notes'.codeUnits,
      );
      _writeFileBytes(p.join(libraryDir.path, '.DS_Store'), <int>[1, 2, 3]);
      _writeFileBytes(p.join(libraryDir.path, 'Thumbs.db'), <int>[4, 5, 6]);

      final items = await scanner.scanDirectory(libraryDir.path);
      expect(items, hasLength(3));

      final byTitle = <String, MangaItem>{for (final m in items) m.title: m};
      expect(byTitle.keys, containsAll(<String>['海贼王', '短篇集', '单行本']));
      expect(byTitle.containsKey('notes'), isFalse);

      expect(byTitle['海贼王']!.chapterCount, 2);
      expect(byTitle['海贼王']!.totalPageCount, 3);
      expect(byTitle['海贼王']!.sourceType, MangaSourceType.folder);

      expect(byTitle['短篇集']!.chapterCount, 1);
      expect(byTitle['短篇集']!.totalPageCount, 2);
      expect(byTitle['短篇集']!.sourceType, MangaSourceType.folder);

      expect(byTitle['单行本']!.chapterCount, 1);
      expect(byTitle['单行本']!.totalPageCount, 3);
      expect(byTitle['单行本']!.sourceType, MangaSourceType.archive);
    });

    test('auto-detects direct single-manga root with chapter-like child folders', () async {
      final mangaRoot = Directory(p.join(tempDir.path, '海贼王'));
      _writePng(p.join(mangaRoot.path, '第02话', '001.jpg'));
      _writePng(p.join(mangaRoot.path, '第01话', '001.jpg'));
      _writePng(p.join(mangaRoot.path, '第01话', '002.jpg'));

      final items = await scanner.scanDirectory(mangaRoot.path);
      expect(items, hasLength(1));

      final manga = items.single;
      expect(manga.title, '海贼王');
      expect(manga.chapterCount, 2);
      expect(manga.totalPageCount, 3);
      expect(
        manga.chapters.map((c) => c.title).toList(),
        equals(<String>['第01话', '第02话']),
      );
    });

    test('scans direct flat folder as single-chapter manga', () async {
      final flatRoot = Directory(p.join(tempDir.path, '短篇集'));
      _writePng(p.join(flatRoot.path, '002.jpg'));
      final first = _writePng(p.join(flatRoot.path, '001.jpg'));

      final items = await scanner.scanDirectory(flatRoot.path);
      expect(items, hasLength(1));

      final manga = items.single;
      expect(manga.title, '短篇集');
      expect(manga.chapterCount, 1);
      expect(manga.totalPageCount, 2);
      expect(manga.coverPage?.filePath, normalizeMangaPath(first.path));
    });

    test('scans mixed CBZ chapters inside a manga folder into 1 manga with 2 chapters', () async {
      final libraryDir = Directory(p.join(tempDir.path, 'Library'));
      final mangaDir = p.join(libraryDir.path, '电锯人');

      _writeZipArchive(p.join(mangaDir, 'Vol02.cbz'), <String, List<int>>{
        '001.png': _tinyPngBytes,
        '002.png': _tinyPngBytes,
      });
      _writeZipArchive(p.join(mangaDir, 'Vol01.cbz'), <String, List<int>>{
        '001.png': _tinyPngBytes,
      });

      final items = await scanner.scanDirectory(libraryDir.path);
      expect(items, hasLength(1));

      final manga = items.single;
      expect(manga.title, '电锯人');
      expect(manga.chapterCount, 2);
      expect(manga.totalPageCount, 3);
      expect(
        manga.chapters.map((c) => c.title).toList(),
        equals(<String>['Vol01', 'Vol02']),
      );
      expect(manga.chapters[0].sourceType, MangaSourceType.archive);
      expect(manga.chapters[1].sourceType, MangaSourceType.archive);
      expect(manga.chapters[0].pages.single.isArchiveEntry, isTrue);
    });
  });

  // ===========================================================================
  // Group 3: CBZ / ZIP Archive Reading (MangaArchiveService)
  // ===========================================================================
  group('3. CBZ / ZIP Archive Reading (MangaArchiveService)', () {
    late MangaArchiveService archiveService;
    late MangaScannerService scanner;

    setUp(() {
      archiveService = MangaArchiveService(maxEntries: 8);
      scanner = MangaScannerService(archiveService: archiveService);
    });

    test('reads flat CBZ in natural order while filtering macOS & XML junk', () async {
      final cbz = _writeZipArchive(
        p.join(tempDir.path, 'flat_comic.cbz'),
        <String, List<int>>{
          '010.png': _tinyPngBytes,
          '001.png': _tinyPngBytes,
          '002.png': _tinyPngBytes,
          '__MACOSX/._001.png': _tinyPngBytes,
          'ComicInfo.xml': '<ComicInfo />'.codeUnits,
        },
      );

      final entries = await archiveService.listImageEntries(cbz.path);
      expect(entries, equals(<String>['001.png', '002.png', '010.png']));

      final chapters = await archiveService.inspectArchiveChapters(cbz.path);
      expect(chapters, hasLength(1));
      expect(chapters.single.title, 'flat_comic');
      expect(
        chapters.single.pages.map((page) => page.displayName).toList(),
        equals(<String>['001.png', '002.png', '010.png']),
      );
    });

    test('strips redundant top-level wrapper folder while preserving exact entry names', () async {
      final zip = _writeZipArchive(
        p.join(tempDir.path, 'wrapped.zip'),
        <String, List<int>>{
          'Wrapper/第02话/002.png': _tinyPngBytes,
          'Wrapper/第01话/001.png': _tinyPngBytes,
          'Wrapper/第02话/001.png': _tinyPngBytes,
        },
      );

      final chapters = await archiveService.inspectArchiveChapters(zip.path);
      expect(chapters, hasLength(2));
      expect(chapters[0].title, '第01话');
      expect(chapters[0].pageCount, 1);
      expect(chapters[0].pages.single.archiveEntryName, 'Wrapper/第01话/001.png');

      expect(chapters[1].title, '第02话');
      expect(chapters[1].pageCount, 2);
      expect(
        chapters[1].pages.map((page) => page.archiveEntryName).toList(),
        equals(<String>['Wrapper/第02话/001.png', 'Wrapper/第02话/002.png']),
      );

      final bytes = await archiveService.readEntryBytes(
        chapters[0].pages.single.archivePath!,
        chapters[0].pages.single.archiveEntryName!,
      );
      expect(bytes, equals(_tinyPngBytes));
    });

    test('readEntryBytes populates LRU cache, deduplicates concurrent reads, and clearCache resets', () async {
      final cbz = _writeZipArchive(
        p.join(tempDir.path, 'cache_test.cbz'),
        <String, List<int>>{
          '001.png': _tinyPngBytes,
          '002.png': _tinyPngBytes,
        },
      );

      expect(archiveService.cachedEntryCount, 0);
      expect(archiveService.cachedBytes, 0);

      // Concurrent reads for the same entry should deduplicate in-flight.
      final f1 = archiveService.readEntryBytes(cbz.path, '001.png');
      final f2 = archiveService.readEntryBytes(cbz.path, '001.png');
      expect(identical(f1, f2), isTrue);

      final results = await Future.wait<Uint8List>(<Future<Uint8List>>[f1, f2]);
      expect(results[0], equals(_tinyPngBytes));
      expect(results[1], equals(_tinyPngBytes));
      expect(archiveService.cachedEntryCount, 1);
      expect(archiveService.cachedBytes, _tinyPngBytes.length);

      // Second read hits cache without increasing entry count.
      final cachedRead = await archiveService.readEntryBytes(cbz.path, '001.png');
      expect(cachedRead, equals(_tinyPngBytes));
      expect(archiveService.cachedEntryCount, 1);

      await archiveService.readEntryBytes(cbz.path, '002.png');
      expect(archiveService.cachedEntryCount, 2);
      expect(archiveService.cachedBytes, _tinyPngBytes.length * 2);

      archiveService.clearCache();
      expect(archiveService.cachedEntryCount, 0);
      expect(archiveService.cachedBytes, 0);
    });

    test('handles corrupt/non-ZIP .cbz file gracefully without uncaught crash', () async {
      final corrupt = _writeFileBytes(
        p.join(tempDir.path, 'corrupt.cbz'),
        'this is definitely not a zip archive'.codeUnits,
      );

      final entries = await archiveService.listImageEntries(corrupt.path);
      expect(entries, isEmpty);

      final scanned = await scanner.scanArchiveFile(corrupt.path);
      expect(scanned, isNull);

      await expectLater(
        archiveService.readEntryBytes(corrupt.path, '001.png'),
        throwsA(isA<MangaArchiveException>()),
      );
    });

    test('performance: 100-page local folder & 100-page CBZ scan + first page read stay under 800ms', () async {
      // 1. 100-page local folder chapter
      final folderDir = Directory(p.join(tempDir.path, 'perf_folder'));
      for (var i = 1; i <= 100; i++) {
        final padded = i.toString().padLeft(3, '0');
        _writePng(p.join(folderDir.path, '$padded.png'));
      }

      final folderWatch = Stopwatch()..start();
      final folderItems = await scanner.scanDirectory(folderDir.path);
      final firstFileBytes = await File(
        folderItems.single.chapters.single.pages.first.filePath!,
      ).readAsBytes();
      folderWatch.stop();

      expect(folderItems, hasLength(1));
      expect(folderItems.single.totalPageCount, 100);
      expect(firstFileBytes, equals(_tinyPngBytes));
      expect(
        folderWatch.elapsedMilliseconds,
        lessThan(800),
        reason: '100-page folder scan + first read took ${folderWatch.elapsedMilliseconds}ms',
      );

      // 2. 100-page CBZ archive
      final archiveEntries = <String, List<int>>{
        for (var i = 1; i <= 100; i++)
          '${i.toString().padLeft(3, '0')}.png': _tinyPngBytes,
      };
      final cbz = _writeZipArchive(
        p.join(tempDir.path, 'perf_100.cbz'),
        archiveEntries,
      );

      final cbzWatch = Stopwatch()..start();
      final cbzItem = await scanner.scanArchiveFile(cbz.path);
      final firstPage = cbzItem!.chapters.single.pages.first;
      final firstArchiveBytes = await archiveService.readEntryBytes(
        firstPage.archivePath!,
        firstPage.archiveEntryName!,
      );
      cbzWatch.stop();

      expect(cbzItem.totalPageCount, 100);
      expect(firstArchiveBytes, equals(_tinyPngBytes));
      expect(
        cbzWatch.elapsedMilliseconds,
        lessThan(800),
        reason: '100-page CBZ scan + first entry read took ${cbzWatch.elapsedMilliseconds}ms',
      );
    });
  });

  // ===========================================================================
  // Group 4: Storage Keys, Progress Persistence, Hide/Unhide & Backup/Restore
  // ===========================================================================
  group('4. Storage Keys, Persistence, Hide/Unhide & Backup/Restore', () {
    test('all 8 SettingsKeys.manga* keys belong to SettingGroup.manga and SettingsKeys.all', () {
      const expectedKeys = <SettingKey<Object?>>[
        SettingsKeys.mangaReadingMode,
        SettingsKeys.mangaReadingModesByPath,
        SettingsKeys.mangaReadingDirection,
        SettingsKeys.mangaProgressMap,
        SettingsKeys.mangaHiddenPaths,
        SettingsKeys.mangaPreloadPages,
        SettingsKeys.mangaRootDirectories,
        SettingsKeys.mangaArchiveFiles,
      ];

      expect(expectedKeys, hasLength(8));
      for (final key in expectedKeys) {
        expect(key.group, SettingGroup.manga, reason: '${key.name} group mismatch');
        expect(SettingsKeys.all, contains(key), reason: '${key.name} missing from SettingsKeys.all');
      }

      final byGroup = SettingsKeys.byGroup(SettingGroup.manga);
      expect(byGroup, hasLength(8));
      expect(byGroup.toSet(), equals(expectedKeys.toSet()));
    });

    test('MangaRepository persists per-manga modes, direction, progress, hidden, preload and sources', () async {
      final repo = MangaRepository();
      final pathA = p.join(tempDir.path, 'MangaA');
      final pathB = p.join(tempDir.path, 'MangaB');
      final pathC = p.join(tempDir.path, 'MangaC');

      // Defaults
      expect(repo.getDefaultReadingMode(), MangaReadingMode.vertical);
      expect(repo.getReadingDirection(), MangaReadingDirection.rtl);
      expect(repo.getPreloadPages(), 3);

      // Per-manga reading mode memory & default fallback
      await repo.setReadingModeForManga(pathA, MangaReadingMode.single);
      await repo.setReadingModeForManga(pathB, MangaReadingMode.doublePage);
      await repo.setDefaultReadingMode(MangaReadingMode.vertical);

      expect(repo.getReadingModeForManga(pathA), MangaReadingMode.single);
      expect(repo.getReadingModeForManga(pathB), MangaReadingMode.doublePage);
      expect(repo.getReadingModeForManga(pathC), MangaReadingMode.vertical);

      // Reading direction memory
      await repo.setReadingDirection(MangaReadingDirection.ltr);
      expect(repo.getReadingDirection(), MangaReadingDirection.ltr);
      await repo.setReadingDirection(MangaReadingDirection.rtl);
      expect(repo.getReadingDirection(), MangaReadingDirection.rtl);

      // Progress save, normalized path lookup, and clearProgress
      const progressA = MangaReadingProgress(
        chapterIndex: 2,
        pageIndex: 11,
        chapterTitle: '第03话',
        totalPages: 24,
        updatedAtMs: 1700000123456,
      );
      await repo.saveProgress('$pathA${p.separator}', progressA);
      expect(repo.getProgress(pathA), equals(progressA));
      expect(repo.getAllProgress()[normalizeMangaPath(pathA)], equals(progressA));

      await repo.clearProgress(pathA);
      expect(repo.getProgress(pathA), isNull);

      // Hidden list
      expect(repo.isHidden(pathB), isFalse);
      await repo.setHidden(pathB, true);
      expect(repo.isHidden(pathB), isTrue);
      expect(repo.getHiddenPaths(), contains(normalizeMangaPath(pathB)));
      await repo.setHidden(pathB, false);
      expect(repo.isHidden(pathB), isFalse);
      expect(repo.getHiddenPaths(), isEmpty);

      // Preload clamping 0..10
      await repo.setPreloadPages(-5);
      expect(repo.getPreloadPages(), 0);
      await repo.setPreloadPages(99);
      expect(repo.getPreloadPages(), 10);
      await repo.setPreloadPages(6);
      expect(repo.getPreloadPages(), 6);

      // Root directories & archive files add / dedup / remove
      final dir1 = p.join(tempDir.path, 'Roots', 'Dir1');
      final dir2 = p.join(tempDir.path, 'Roots', 'Dir2');
      await repo.addRootDirectory(dir1);
      await repo.addRootDirectory('$dir1${p.separator}');
      await repo.addRootDirectory(dir2);
      expect(
        repo.getRootDirectories(),
        equals(<String>[normalizeMangaPath(dir1), normalizeMangaPath(dir2)]),
      );
      await repo.removeRootDirectory(dir1);
      expect(repo.getRootDirectories(), equals(<String>[normalizeMangaPath(dir2)]));

      final arc1 = p.join(tempDir.path, 'Books', 'Vol1.cbz');
      final arc2 = p.join(tempDir.path, 'Books', 'Vol2.zip');
      await repo.addArchiveFile(arc1);
      await repo.addArchiveFile(arc1);
      await repo.addArchiveFile(arc2);
      expect(
        repo.getArchiveFiles(),
        equals(<String>[normalizeMangaPath(arc1), normalizeMangaPath(arc2)]),
      );
      await repo.removeArchiveFile(arc1);
      expect(repo.getArchiveFiles(), equals(<String>[normalizeMangaPath(arc2)]));
    });

    test('BackupService export & restore round-trip preserves all manga settings, progress and hidden list', () async {
      final repo = MangaRepository();
      final mangaA = normalizeMangaPath(p.join(tempDir.path, 'Library', '海贼王'));
      final mangaB = normalizeMangaPath(p.join(tempDir.path, 'Library', '电锯人'));
      final mangaC = normalizeMangaPath(p.join(tempDir.path, 'Library', '未设置'));
      final rootA = normalizeMangaPath(p.join(tempDir.path, 'Library'));
      final rootB = normalizeMangaPath(p.join(tempDir.path, 'ExtraComics'));
      final archiveA = normalizeMangaPath(p.join(tempDir.path, 'Standalone.cbz'));

      const savedProgress = MangaReadingProgress(
        chapterIndex: 2,
        pageIndex: 14,
        chapterTitle: '第03话',
        totalPages: 32,
        updatedAtMs: 1733200000000,
      );

      await repo.setReadingModeForManga(mangaA, MangaReadingMode.single);
      await repo.setReadingModeForManga(mangaB, MangaReadingMode.doublePage);
      await repo.setDefaultReadingMode(MangaReadingMode.vertical);
      await repo.setReadingDirection(MangaReadingDirection.ltr);
      await repo.saveProgress(mangaA, savedProgress);
      await repo.setHidden(mangaB, true);
      await repo.setPreloadPages(5);
      await repo.addRootDirectory(rootA);
      await repo.addRootDirectory(rootB);
      await repo.addArchiveFile(archiveA);

      // Export via real BackupService
      final backupBytes = await backupService.exportBackupBytes(
        BackupExportOptions(),
      );
      expect(backupBytes, isNotEmpty);

      // Wipe all Hive settings completely
      await clearAllStorage();
      expect(repo.getDefaultReadingMode(), MangaReadingMode.vertical);
      expect(repo.getReadingModeForManga(mangaA), MangaReadingMode.vertical);
      expect(repo.getReadingDirection(), MangaReadingDirection.rtl);
      expect(repo.getProgress(mangaA), isNull);
      expect(repo.getHiddenPaths(), isEmpty);
      expect(repo.getPreloadPages(), 3);
      expect(repo.getRootDirectories(), isEmpty);
      expect(repo.getArchiveFiles(), isEmpty);

      // Restore via real BackupService
      await backupService.restoreBackupBytes(
        backupBytes,
        categories: BackupCategory.values.toSet(),
        mode: BackupRestoreMode.overwrite,
        createAutoSnapshot: false,
      );

      // Verify every manga preference & state restored identically
      expect(repo.getDefaultReadingMode(), MangaReadingMode.vertical);
      expect(repo.getReadingModeForManga(mangaA), MangaReadingMode.single);
      expect(repo.getReadingModeForManga(mangaB), MangaReadingMode.doublePage);
      expect(repo.getReadingModeForManga(mangaC), MangaReadingMode.vertical);
      expect(repo.getReadingDirection(), MangaReadingDirection.ltr);
      expect(repo.getProgress(mangaA), equals(savedProgress));
      expect(repo.isHidden(mangaB), isTrue);
      expect(repo.getHiddenPaths(), equals(<String>{mangaB}));
      expect(repo.getPreloadPages(), 5);
      expect(repo.getRootDirectories(), equals(<String>[rootA, rootB]));
      expect(repo.getArchiveFiles(), equals(<String>[archiveA]));
    });
  });

  // ===========================================================================
  // Group 5: Reader Controller, UI Gestures, Back-Key Save, Cache Eviction & Shelf
  // ===========================================================================
  group('5. Reader Controller, Widget UI, Back-Key Save, Cache Eviction & Shelf', () {
    test('MangaReaderController resumes saved progress, supports startFromBeginning, mode & direction persistence', () async {
      final repo = MangaRepository();
      final manga = _createMultiChapterDiskManga(
        tempDir,
        title: '测试漫画',
        chapters: const [
          (name: '第01话', pageCount: 5),
          (name: '第02话', pageCount: 6),
        ],
      );

      await repo.saveProgress(
        manga.path,
        const MangaReadingProgress(chapterIndex: 1, pageIndex: 3),
      );

      final controller = MangaReaderController(manga: manga, repository: repo);
      addTearDown(controller.dispose);

      // Resumes saved {chapterIndex: 1, pageIndex: 3}
      expect(controller.chapterIndex, 1);
      expect(controller.pageIndex, 3);
      expect(controller.pageProgressLabel, '第 4/6 页');

      // Mode switching persists per manga
      expect(controller.readingMode, MangaReadingMode.vertical);
      await controller.setReadingMode(MangaReadingMode.single);
      expect(controller.readingMode, MangaReadingMode.single);
      expect(repo.getReadingModeForManga(manga.path), MangaReadingMode.single);

      await controller.setReadingMode(MangaReadingMode.doublePage);
      expect(controller.readingMode, MangaReadingMode.doublePage);
      expect(repo.getReadingModeForManga(manga.path), MangaReadingMode.doublePage);

      // Direction switching persists
      expect(controller.readingDirection, MangaReadingDirection.rtl);
      await controller.setReadingDirection(MangaReadingDirection.ltr);
      expect(controller.readingDirection, MangaReadingDirection.ltr);
      expect(repo.getReadingDirection(), MangaReadingDirection.ltr);

      await controller.setReadingDirection(MangaReadingDirection.rtl);
      expect(controller.readingDirection, MangaReadingDirection.rtl);
      expect(repo.getReadingDirection(), MangaReadingDirection.rtl);

      // startFromBeginning resets to (0, 0) and persists
      await controller.startFromBeginning();
      expect(controller.chapterIndex, 0);
      expect(controller.pageIndex, 0);
      final persisted = repo.getProgress(manga.path);
      expect(persisted?.chapterIndex, 0);
      expect(persisted?.pageIndex, 0);
    });

    testWidgets(
      'MangaReaderPage toggles HUD, switches reading modes & direction, jumps via slider, and persists per manga',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(900, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final repo = MangaRepository();
        final archiveService = MangaArchiveService();
        final manga = _createMultiChapterDiskManga(
          tempDir,
          title: '火影忍者',
          chapters: const [(name: '第01话', pageCount: 5)],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: MangaReaderPage(
              args: MangaReaderRouteArgs(manga: manga),
              repository: repo,
              archiveService: archiveService,
              enableImmersiveBars: false,
            ),
          ),
        );
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();

        // Initially vertical mode, HUD hidden
        expect(find.byType(MangaVerticalReaderView), findsOneWidget);
        expect(find.text('第 1/5 页'), findsNothing);

        // Single-tap shows HUD
        await _singleTapViewportAndSettleHud(tester, const Offset(450, 600));
        expect(find.text('第 1/5 页'), findsOneWidget);

        // Second single-tap hides HUD
        await _singleTapViewportAndSettleHud(tester, const Offset(450, 600));
        expect(find.text('第 1/5 页'), findsNothing);

        // Open HUD again for mode / direction / slider tests
        await _singleTapViewportAndSettleHud(tester, const Offset(450, 600));
        expect(find.text('第 1/5 页'), findsOneWidget);

        // Switch to single-page mode in HUD & verify persistence
        await tester.tap(find.text('单页'));
        await tester.pump();
        await _pumpUntilCondition(
          tester,
          () => repo.getReadingModeForManga(manga.path) == MangaReadingMode.single,
        );
        expect(find.byType(MangaSinglePageReaderView), findsOneWidget);
        expect(find.byType(MangaVerticalReaderView), findsNothing);
        expect(repo.getReadingModeForManga(manga.path), MangaReadingMode.single);

        // Verify RTL direction initially -> PageView.reverse == true
        expect(find.text('日漫 RTL'), findsOneWidget);
        expect(tester.widget<PageView>(find.byType(PageView)).reverse, isTrue);

        // Toggle direction to LTR -> PageView.reverse == false and persisted
        await tester.tap(find.text('日漫 RTL'));
        await tester.pump();
        await _pumpUntilCondition(
          tester,
          () => repo.getReadingDirection() == MangaReadingDirection.ltr,
        );
        expect(find.text('常规 LTR'), findsOneWidget);
        expect(tester.widget<PageView>(find.byType(PageView)).reverse, isFalse);
        expect(repo.getReadingDirection(), MangaReadingDirection.ltr);

        // Toggle back to RTL
        await tester.tap(find.text('常规 LTR'));
        await tester.pump();
        await _pumpUntilCondition(
          tester,
          () => repo.getReadingDirection() == MangaReadingDirection.rtl,
        );
        expect(find.text('日漫 RTL'), findsOneWidget);
        expect(tester.widget<PageView>(find.byType(PageView)).reverse, isTrue);

        // Switch to double-page mode in HUD & verify persistence
        await tester.tap(find.text('双页'));
        await tester.pump();
        await _pumpUntilCondition(
          tester,
          () => repo.getReadingModeForManga(manga.path) == MangaReadingMode.doublePage,
        );
        expect(find.byType(MangaDoublePageReaderView), findsOneWidget);
        expect(repo.getReadingModeForManga(manga.path), MangaReadingMode.doublePage);

        // Switch back to single mode and drag bottom progress slider to page 3 (index 2 of 0..4 = exact center)
        await tester.tap(find.text('单页'));
        await tester.pump();
        await _pumpUntilCondition(
          tester,
          () => repo.getReadingModeForManga(manga.path) == MangaReadingMode.single,
        );

        final sliderFinder = find.byType(Slider);
        expect(sliderFinder, findsOneWidget);
        final sliderRect = tester.getRect(sliderFinder);
        // Track starts 24dp from left edge (symmetric padding) so center == value 2.0 -> 第 3/5 页.
        final startOffset = Offset(sliderRect.left + 24, sliderRect.center.dy);
        await tester.dragFrom(startOffset, sliderRect.center - startOffset);
        await tester.pump();
        expect(find.text('第 3/5 页'), findsOneWidget);

        // Flush debounced save timer and drain Hive writes before leaving test zone.
        await tester.pump(const Duration(milliseconds: 500));
        await _drainWidgetTreeAndHive(tester, repo: repo);
      },
    );

    testWidgets(
      'MangaReaderPage saves current {chapterIndex, pageIndex} on back button tap and Navigator.maybePop',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(900, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final repo = MangaRepository();
        final archiveService = MangaArchiveService();
        final manga = _createMultiChapterDiskManga(
          tempDir,
          title: '进击的巨人',
          chapters: const [
            (name: '第01话', pageCount: 5),
            (name: '第02话', pageCount: 5),
          ],
        );

        late BuildContext hostContext;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (BuildContext context) {
                hostContext = context;
                return const Scaffold(body: Center(child: Text('HostShelf')));
              },
            ),
          ),
        );

        // 1. Push reader starting on ch0 page0, jump slider to page 3 (index 2), tap back button.
        final pushFuture1 = Navigator.of(hostContext).push<void>(
          MaterialPageRoute<void>(
            builder: (_) => MangaReaderPage(
              args: MangaReaderRouteArgs(manga: manga),
              repository: repo,
              archiveService: archiveService,
              enableImmersiveBars: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await _singleTapViewportAndSettleHud(tester, const Offset(450, 600));
        final sliderRect = tester.getRect(find.byType(Slider));
        await tester.tapAt(sliderRect.center);
        await tester.pump();
        expect(find.text('第 3/5 页'), findsOneWidget);

        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await _pumpUntilCondition(
          tester,
          () => find.byType(MangaReaderPage).evaluate().isEmpty,
        );
        await tester.pumpAndSettle();
        await pushFuture1;

        final savedAfterButton = repo.getProgress(manga.path);
        expect(savedAfterButton, isNotNull);
        expect(savedAfterButton!.chapterIndex, 0);
        expect(savedAfterButton.pageIndex, 2);

        // 2. Push reader at ch1 page 3, pop via Navigator.maybePop (back-key / PopScope path).
        final pushFuture2 = Navigator.of(hostContext).push<void>(
          MaterialPageRoute<void>(
            builder: (_) => MangaReaderPage(
              args: MangaReaderRouteArgs(
                manga: manga,
                initialChapterIndex: 1,
                initialPageIndex: 3,
              ),
              repository: repo,
              archiveService: archiveService,
              enableImmersiveBars: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final readerNavigator = Navigator.of(
          tester.element(find.byType(MangaReaderPage)),
        );
        final maybePopFuture = readerNavigator.maybePop();
        await _pumpUntilCondition(
          tester,
          () => find.byType(MangaReaderPage).evaluate().isEmpty,
        );
        await tester.pumpAndSettle();
        await maybePopFuture;
        await pushFuture2;

        final savedAfterMaybePop = repo.getProgress(manga.path);
        expect(savedAfterMaybePop, isNotNull);
        expect(savedAfterMaybePop!.chapterIndex, 1);
        expect(savedAfterMaybePop.pageIndex, 3);

        await _drainWidgetTreeAndHive(tester, repo: repo);
      },
    );

    testWidgets(
      'Cache Release Verification: exiting MangaReaderPage disposes MangaImageCacheScope and clears archive cache',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(900, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final repo = MangaRepository();
        final archiveService = MangaArchiveService();
        final scanner = MangaScannerService(archiveService: archiveService);
        final cbz = _writeZipArchive(
          p.join(tempDir.path, 'cache_release_book.cbz'),
          <String, List<int>>{
            '001.png': _tinyPngBytes,
            '002.png': _tinyPngBytes,
            '003.png': _tinyPngBytes,
            '004.png': _tinyPngBytes,
            '005.png': _tinyPngBytes,
          },
        );
        final manga = await tester.runAsync(() => scanner.scanArchiveFile(cbz.path));
        expect(manga, isNotNull);

        final cacheScope = MangaImageCacheScope(archiveService: archiveService);

        late BuildContext hostContext;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (BuildContext context) {
                hostContext = context;
                return const Scaffold(body: Center(child: Text('CacheHost')));
              },
            ),
          ),
        );

        final routeFuture = Navigator.of(hostContext).push<void>(
          MaterialPageRoute<void>(
            builder: (_) => MangaReaderPage(
              args: MangaReaderRouteArgs(manga: manga!),
              repository: repo,
              archiveService: archiveService,
              cacheScope: cacheScope,
              enableImmersiveBars: false,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _pumpUntilCondition(
          tester,
          () =>
              cacheScope.trackedProviderCount > 0 &&
              archiveService.cachedEntryCount > 0,
        );

        expect(cacheScope.isDisposed, isFalse);
        expect(cacheScope.trackedProviderCount, greaterThan(0));
        expect(archiveService.cachedEntryCount, greaterThan(0));

        // Pop MangaReaderPage and let disposal + post-frame eviction settle.
        final readerNavigator = Navigator.of(
          tester.element(find.byType(MangaReaderPage)),
        );
        final popFuture = readerNavigator.maybePop();
        await _pumpUntilCondition(
          tester,
          () => find.byType(MangaReaderPage).evaluate().isEmpty,
        );
        await tester.pumpAndSettle();
        await popFuture;
        await routeFuture;

        expect(cacheScope.isDisposed, isTrue);
        expect(cacheScope.trackedProviderCount, 0);
        expect(archiveService.cachedEntryCount, 0);
        expect(archiveService.cachedBytes, 0);

        await _drainWidgetTreeAndHive(tester, repo: repo);
      },
    );

    test('MangaLibraryController hide/unhide moves items between visibleItems and hiddenItems', () async {
      final repo = MangaRepository();
      final archiveService = MangaArchiveService();
      final scanner = MangaScannerService(archiveService: archiveService);

      final libraryRoot = Directory(p.join(tempDir.path, 'ShelfRoot'));
      _writePng(p.join(libraryRoot.path, '海贼王', '第01话', '001.png'));
      _writePng(p.join(libraryRoot.path, '电锯人', '001.png'));
      await repo.addRootDirectory(libraryRoot.path);

      final controller = MangaLibraryController(
        repository: repo,
        scannerService: scanner,
        pickerService: const MangaPickerService(),
        archiveService: archiveService,
      );
      addTearDown(controller.dispose);

      await controller.scan();
      expect(controller.visibleItems, hasLength(2));
      expect(controller.hiddenItems, isEmpty);

      final target = controller.visibleItems.firstWhere((m) => m.title == '海贼王');
      await controller.setHidden(target.path, true);

      expect(controller.visibleItems.map((m) => m.title).toList(), equals(<String>['电锯人']));
      expect(controller.hiddenItems.map((m) => m.title).toList(), equals(<String>['海贼王']));
      expect(controller.hiddenCount, 1);
      expect(controller.isHidden(target.path), isTrue);

      controller.setShowHidden(true);
      expect(controller.showHidden, isTrue);
      expect(controller.displayedItems.map((m) => m.title).toList(), equals(<String>['海贼王']));

      await controller.setHidden(target.path, false);
      expect(controller.visibleItems, hasLength(2));
      expect(controller.hiddenItems, isEmpty);
      expect(controller.showHidden, isFalse);
      expect(controller.displayedItems, hasLength(2));
    });

    testWidgets(
      'MediaLibraryPage renders all 3 segments and switches to 本地漫画 without overflow',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(420, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final repo = MangaRepository();
        final archiveService = MangaArchiveService();
        final scanner = MangaScannerService(archiveService: archiveService);
        final libraryRoot = Directory(p.join(tempDir.path, 'MediaLibComics'));
        _writePng(p.join(libraryRoot.path, '灌篮高手', '第01话', '001.png'));
        _writePng(p.join(libraryRoot.path, '灌篮高手', '第02话', '001.png'));

        await tester.runAsync(() => repo.addRootDirectory(libraryRoot.path));

        final playbackReporter = JellyfinPlaybackReporter(jellyfinService);
        final localHistoryController = LocalHistoryController(
          LocalHistoryRepository(),
        );
        final tabState = MediaLibraryTabState();
        final mangaLibraryController = MangaLibraryController(
          repository: repo,
          scannerService: scanner,
          pickerService: const MangaPickerService(),
          archiveService: archiveService,
        );
        addTearDown(() {
          playbackReporter.dispose();
          localHistoryController.dispose();
          tabState.dispose();
          mangaLibraryController.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: MediaLibraryPage(
              jellyfinService: jellyfinService,
              playbackReporter: playbackReporter,
              localHistoryController: localHistoryController,
              localPickerService: const LocalMediaPickerService(),
              tabState: tabState,
              mangaLibraryController: mangaLibraryController,
            ),
          ),
        );
        await tester.pump();
        await tester.pumpAndSettle();

        expect(find.text('Jellyfin'), findsOneWidget);
        expect(find.text('本地文件'), findsOneWidget);
        expect(find.text('本地漫画'), findsOneWidget);
        // 懒加载：未切换到本地漫画分段前不应提前触发扫描
        expect(mangaLibraryController.hasScannedOnce, isFalse);

        await tester.tap(find.text('本地漫画'));
        await tester.pump();
        await _pumpUntilCondition(
          tester,
          () => mangaLibraryController.hasScannedOnce,
        );
        await tester.pumpAndSettle();

        expect(tabState.segment, MediaLibrarySegment.manga);
        expect(find.byType(LibraryMangaView), findsOneWidget);
        expect(find.text('选择目录'), findsOneWidget);
        expect(find.text('打开 CBZ/ZIP'), findsOneWidget);
        expect(find.text('灌篮高手'), findsAtLeastNWidgets(1));
        expect(tester.takeException(), isNull);

        await _drainWidgetTreeAndHive(tester, repo: repo);
      },
    );

    testWidgets(
      'MangaDetailPage renders chapter list, metadata badges, and resume summary cleanly',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(500, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final repo = MangaRepository();
        final archiveService = MangaArchiveService();
        final scanner = MangaScannerService(archiveService: archiveService);
        final manga = _createMultiChapterDiskManga(
          tempDir,
          title: '钢之炼金术师',
          chapters: const [
            (name: '第01话', pageCount: 4),
            (name: '第02话', pageCount: 5),
          ],
        );

        await tester.runAsync(() async {
          await repo.saveProgress(
            manga.path,
            const MangaReadingProgress(chapterIndex: 1, pageIndex: 2),
          );
        });

        final libraryController = MangaLibraryController(
          repository: repo,
          scannerService: scanner,
          pickerService: const MangaPickerService(),
          archiveService: archiveService,
        );
        addTearDown(libraryController.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: MangaDetailPage(
              manga: manga,
              libraryController: libraryController,
            ),
          ),
        );
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pumpAndSettle();

        expect(find.text('继续阅读'), findsOneWidget);
        expect(find.text('从头开始'), findsOneWidget);
        expect(find.text('第01话'), findsOneWidget);
        expect(find.text('第02话'), findsOneWidget);
        expect(find.text('上次读至：第 2 话 · 第 3/5 页'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await _drainWidgetTreeAndHive(tester, repo: repo);
      },
    );
  });
}
