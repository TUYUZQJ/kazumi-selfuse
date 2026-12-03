import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/pages/manga_server/manga_server_library_page.dart';
import 'package:kazumi/pages/manga_server/manga_server_reader_page.dart';
import 'package:kazumi/pages/manga_server/manga_server_route_args.dart';
import 'package:kazumi/pages/manga_server/manga_server_series_page.dart';
import 'package:kazumi/pages/route_error_page.dart';
import 'package:kazumi/repositories/manga_repository.dart';
import 'package:kazumi/services/manga/manga_archive_service.dart';
import 'package:kazumi/services/manga_server/manga_server_service.dart';

final mangaServerModule = createModule(
  path: '/manga-servers',
  register: (c) {
    c
      ..route(
        '/',
        child: (context, state) {
          final args = state.arguments;
          final initialServerId =
              args is MangaServerLibraryRouteArgs ? args.initialServerId : null;
          return MangaServerLibraryPage(
            mangaServerService: inject<MangaServerService>(),
            initialServerId: initialServerId,
          );
        },
      )
      ..route(
        '/series',
        child: (context, state) {
          final args = state.arguments;
          if (args is! MangaServerSeriesRouteArgs) {
            return const RouteErrorPage(message: '漫画系列参数无效，请返回后重试。');
          }
          return MangaServerSeriesPage(
            serverId: args.serverId,
            series: args.series,
            mangaServerService: inject<MangaServerService>(),
          );
        },
      )
      ..route(
        '/reader',
        child: (context, state) {
          final args = state.arguments;
          if (args is! MangaServerReaderRouteArgs) {
            return const RouteErrorPage(message: '漫画阅读参数无效，请返回后重试。');
          }
          return MangaServerReaderPage(
            args: args,
            mangaServerService: inject<MangaServerService>(),
            localMangaRepository: inject<IMangaRepository>(),
            archiveService: inject<MangaArchiveService>(),
          );
        },
      );
  },
);
