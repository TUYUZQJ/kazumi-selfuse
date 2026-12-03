import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/pages/manga/manga_detail_page.dart';
import 'package:kazumi/pages/manga/manga_library_controller.dart';
import 'package:kazumi/pages/manga/manga_library_page.dart';
import 'package:kazumi/pages/manga/manga_reader_page.dart';
import 'package:kazumi/pages/manga/manga_route_args.dart';
import 'package:kazumi/pages/route_error_page.dart';
import 'package:kazumi/repositories/manga_repository.dart';
import 'package:kazumi/services/manga/manga_archive_service.dart';

final mangaModule = createModule(
  path: '/manga',
  register: (c) {
    c
      ..route(
        '/',
        child: (context, state) => MangaLibraryPage(
          controller: inject<MangaLibraryController>(),
        ),
      )
      ..route(
        '/detail',
        child: (context, state) {
          final args = state.arguments;
          if (args is! MangaDetailRouteArgs) {
            return const RouteErrorPage(message: '漫画参数无效，请返回后重试。');
          }
          return MangaDetailPage(
            manga: args.manga,
            libraryController: inject<MangaLibraryController>(),
          );
        },
      )
      ..route(
        '/reader',
        child: (context, state) {
          final args = state.arguments;
          if (args is! MangaReaderRouteArgs) {
            return const RouteErrorPage(message: '漫画阅读参数无效，请返回后重试。');
          }
          return MangaReaderPage(
            args: args,
            repository: inject<IMangaRepository>(),
            archiveService: inject<MangaArchiveService>(),
          );
        },
      );
  },
);
