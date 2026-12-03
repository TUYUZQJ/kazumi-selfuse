import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/pages/neosekai/neosekai_asmr_player_page.dart';
import 'package:kazumi/pages/neosekai/neosekai_browse_page.dart';
import 'package:kazumi/pages/neosekai/neosekai_manga_reader_page.dart';
import 'package:kazumi/pages/neosekai/neosekai_novel_reader_page.dart';
import 'package:kazumi/pages/neosekai/neosekai_route_args.dart';
import 'package:kazumi/pages/neosekai/neosekai_work_detail_page.dart';
import 'package:kazumi/pages/route_error_page.dart';
import 'package:kazumi/repositories/danmaku_source_memory_repository.dart';
import 'package:kazumi/repositories/manga_repository.dart';
import 'package:kazumi/repositories/playback_memory_repository.dart';
import 'package:kazumi/services/manga/manga_archive_service.dart';
import 'package:kazumi/services/neosekai/neosekai_service.dart';
import 'package:kazumi/services/player/audio_controller.dart';
import 'package:kazumi/services/shaders/shader_asset_service.dart';

final neosekaiModule = createModule(
  path: '/neosekai',
  register: (c) {
    c
      ..route(
        '/',
        child: (context, state) {
          final rawArgs = state.arguments;
          final args = rawArgs is NeoSekaiBrowseRouteArgs ? rawArgs : null;
          return NeoSekaiBrowsePage(
            service: inject<NeoSekaiService>(),
            args: args,
          );
        },
      )
      ..route(
        '/work',
        child: (context, state) {
          final args = state.arguments;
          if (args is! NeoSekaiWorkRouteArgs) {
            return const RouteErrorPage(message: '作品参数无效，请返回后重试。');
          }
          return NeoSekaiWorkDetailPage(
            args: args,
            service: inject<NeoSekaiService>(),
          );
        },
      )
      ..route(
        '/manga-reader',
        child: (context, state) {
          final args = state.arguments;
          if (args is! NeoSekaiMangaReaderRouteArgs) {
            return const RouteErrorPage(message: '漫画阅读器参数无效，请返回后重试。');
          }
          return NeoSekaiMangaReaderPage(
            args: args,
            service: inject<NeoSekaiService>(),
            localMangaRepository: inject<IMangaRepository>(),
            archiveService: inject<MangaArchiveService>(),
          );
        },
      )
      ..route(
        '/novel-reader',
        child: (context, state) {
          final args = state.arguments;
          if (args is! NeoSekaiNovelReaderRouteArgs) {
            return const RouteErrorPage(message: '小说阅读器参数无效，请返回后重试。');
          }
          return NeoSekaiNovelReaderPage(
            args: args,
            service: inject<NeoSekaiService>(),
          );
        },
      )
      ..route(
        '/asmr-player',
        child: (context, state) {
          final args = state.arguments;
          if (args is! NeoSekaiAsmrPlayerRouteArgs) {
            return const RouteErrorPage(message: '音声播放器参数无效，请返回后重试。');
          }
          return NeoSekaiAsmrPlayerPage(
            args: args,
            service: inject<NeoSekaiService>(),
            shaderAssetService: inject<ShaderAssetService>(),
            downloadController: inject<DownloadController>(),
            audioController: inject<AudioController>(),
            playbackMemoryRepository: inject<IPlaybackMemoryRepository>(),
            danmakuSourceMemoryRepository:
                inject<IDanmakuSourceMemoryRepository>(),
          );
        },
      );
  },
);
