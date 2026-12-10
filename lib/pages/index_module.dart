import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/widget/error_widget.dart';
import 'package:kazumi/bean/widget/image_preview.dart';
import 'package:kazumi/pages/bili/bili_dynamic_page.dart';
import 'package:kazumi/pages/bili/bili_history_page.dart';
import 'package:kazumi/pages/bili/bili_home_page.dart';
import 'package:kazumi/pages/bili/bili_live_page.dart';
import 'package:kazumi/pages/bili/bili_login_page.dart';
import 'package:kazumi/pages/bili/bili_module.dart';
import 'package:kazumi/pages/bili/bili_player_page.dart';
import 'package:kazumi/pages/bili/bili_search_page.dart';
import 'package:kazumi/pages/bili/bili_toview_page.dart';
import 'package:kazumi/pages/bili/bili_user_page.dart';
import 'package:kazumi/pages/bili/bili_video_page.dart';
import 'package:kazumi/pages/collect/collect_module.dart';
import 'package:kazumi/pages/collect/collect_page.dart';
import 'package:kazumi/pages/index_page.dart';
import 'package:kazumi/pages/info/info_module.dart';
import 'package:kazumi/pages/init_page.dart';
import 'package:kazumi/pages/jellyfin/jellyfin_module.dart';
import 'package:kazumi/pages/library/library_module.dart';
import 'package:kazumi/pages/library/library_tab_state.dart';
import 'package:kazumi/pages/library/media_library_page.dart';
import 'package:kazumi/pages/local/local_history_controller.dart';
import 'package:kazumi/pages/local/local_module.dart';
import 'package:kazumi/pages/manga/manga_library_controller.dart';
import 'package:kazumi/pages/manga/manga_module.dart';
import 'package:kazumi/pages/manga_server/manga_server_module.dart';
import 'package:kazumi/pages/neosekai/neosekai_module.dart';
import 'package:kazumi/pages/my/my_module.dart';
import 'package:kazumi/pages/my/my_page.dart';
import 'package:kazumi/pages/onboarding/onboarding_page.dart';
import 'package:kazumi/pages/popular/popular_controller.dart';
import 'package:kazumi/pages/popular/popular_module.dart';
import 'package:kazumi/pages/popular/popular_page.dart';
import 'package:kazumi/pages/route_error_page.dart';
import 'package:kazumi/pages/router.dart';
import 'package:kazumi/pages/search/search_module.dart';
import 'package:kazumi/pages/settings/settings_module.dart';
import 'package:kazumi/pages/timeline/timeline_controller.dart';
import 'package:kazumi/pages/timeline/timeline_page.dart';
import 'package:kazumi/pages/video/video_module.dart';
import 'package:kazumi/repositories/search_history_repository.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_comment.dart';
import 'package:kazumi/services/bili/bili_danmaku.dart';
import 'package:kazumi/services/bili/bili_live.dart';
import 'package:kazumi/services/bili/bili_live_danmaku.dart';
import 'package:kazumi/services/bili/bili_search.dart';
import 'package:kazumi/services/bili/bili_toview_store.dart';
import 'package:kazumi/services/bili/bili_user.dart';
import 'package:kazumi/services/bili/bili_user_dynamic.dart';
import 'package:kazumi/services/bili/bili_video.dart';
import 'package:kazumi/services/jellyfin/jellyfin_playback_reporter.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/local/local_media_picker_service.dart';
import 'package:kazumi/services/manga_server/manga_server_service.dart';
import 'package:kazumi/services/neosekai/neosekai_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/pages/collect/collect_controller.dart';
import 'package:kazumi/pages/my/my_controller.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/services/shaders/shader_asset_service.dart';
import 'package:kazumi/services/sync/danmaku_shield_sync_service.dart';

final _tabTransition = CustomTransition(
  duration: const Duration(milliseconds: 70),
  transitionsBuilder: (context, animation, secondaryAnimation, child) {
    return FadeTransition(opacity: animation, child: child);
  },
);

final _imagePreviewTransition = CustomTransition(
  duration: const Duration(milliseconds: 220),
  transitionsBuilder: (context, animation, secondaryAnimation, child) {
    return FadeTransition(opacity: animation, child: child);
  },
);

/// 在启用底部导航左右滑动切换时，按 [MenuRouteItem.id] 懒加载构建对应 Tab 页面。
/// 复用的单例均来自 [tabModule] 与 [coreModule]，与各子模块路由完全一致。
Widget _buildTabPage(BuildContext context, MenuRouteItem item) {
  switch (item.id) {
    case 'bili':
      return const BiliHomePage();
    case 'popular':
      return PopularPage(controller: inject<PopularController>());
    case 'collect':
      return CollectPage(controller: inject<CollectController>());
    case 'library':
      return MediaLibraryPage(
        jellyfinService: inject<JellyfinService>(),
        playbackReporter: inject<JellyfinPlaybackReporter>(),
        localHistoryController: inject<LocalHistoryController>(),
        localPickerService: inject<LocalMediaPickerService>(),
        mangaLibraryController: inject<MangaLibraryController>(),
        mangaServerService: inject<MangaServerService>(),
        neosekaiService: inject<NeoSekaiService>(),
        tabState: inject<MediaLibraryTabState>(),
      );
    case 'my':
      return MyPage(controller: inject<MyController>());
    default:
      return const BiliHomePage();
  }
}

final tabModule = createModule(
  path: '/tab',
  register: (c) {
    c
      // Tab state survives tab switches, but is released with the whole shell.
      ..addSingleton<PopularController>(PopularController.new)
      ..addSingleton<MediaLibraryTabState>(MediaLibraryTabState.new)
      ..route(
        '/',
        child: (context, state) => IndexPage(
          location: state.uri.path,
          tabPageBuilder: _buildTabPage,
        ),
        transition: _tabTransition,
        children: (sub) {
          sub
            ..route(
              '/',
              guards: [
                (state) => resolveStartupRoute(
                  GStorage.getSetting(SettingsKeys.defaultStartupPage),
                ),
              ],
              child: (context, state) => const SizedBox.shrink(),
            )
            ..module(biliModule)
            ..module(popularModule)
            ..route(
              '/timeline',
              guards: [(state) => '/timeline/'],
              child: (context, state) => const SizedBox.shrink(),
              transition: TransitionType.none,
            )
            ..module(collectModule)
            ..module(libraryModule)
            ..module(myModule);
        },
      );
  },
);

final indexModule = createModule(
  register: (c) {
    c
      ..route(
        '/',
        child: (context, state) => InitPage(
          pluginsController: inject<PluginsController>(),
          collectController: inject<CollectController>(),
          shaderAssetService: inject<ShaderAssetService>(),
          myController: inject<MyController>(),
          downloadController: inject<DownloadController>(),
          danmakuShieldSync: inject<DanmakuShieldSyncService>(),
        ),
        transition: TransitionType.none,
      )
      ..route(
        '/onboarding',
        child: (context, state) => OnboardingPage(
          pluginsController: inject<PluginsController>(),
          myController: inject<MyController>(),
        ),
        transition: TransitionType.none,
      )
      ..route(
        '/error',
        child: (context, state) => Scaffold(
          appBar: AppBar(title: const Text('Kazumi')),
          body: const GeneralErrorWidget(
            title: '初始化失败',
            errMsg: '请重新启动应用后再试。',
          ),
        ),
      )
      ..module(tabModule)
      ..route(
        '/bili',
        guards: [(state) => '/tab/bili/'],
        child: (context, state) => const SizedBox.shrink(),
        transition: TransitionType.none,
      )
      ..route(
        '/bili/search',
        child: (context, state) => BiliSearchScreen(
          authService: inject<BiliAuthService>(),
          searchService: inject<BiliSearchService>(),
          historyRepository: inject<ISearchHistoryRepository>(),
          initialQuery: state.uri.queryParameters['query'] ?? '',
        ),
      )
      ..route(
        '/bili/login',
        child: (context, state) => BiliLoginPage(
          authService: inject<BiliAuthService>(),
        ),
      )
      ..route(
        '/bili/history',
        child: (context, state) =>
            BiliHistoryPage(toview: inject<BiliToviewStore>()),
      )
      ..route(
        '/bili/toview',
        child: (context, state) =>
            BiliToviewPage(store: inject<BiliToviewStore>()),
      )
      ..route(
        '/bili/dynamic',
        child: (context, state) =>
            BiliDynamicPage(auth: inject<BiliAuthService>()),
      )
      ..route(
        '/bili/user',
        child: (context, state) {
          final args = state.arguments;
          final resolved = args is BiliUserRouteArgs
              ? args
              : BiliUserRouteArgs(
                  mid:
                      int.tryParse(state.uri.queryParameters['mid'] ?? '') ?? 0,
                  initialName: state.uri.queryParameters['name'] ?? '',
                  initialFace: state.uri.queryParameters['face'] ?? '',
                  initialTabIndex:
                      int.tryParse(state.uri.queryParameters['tab'] ?? '') ?? 0,
                );
          if (resolved.mid <= 0) {
            return const RouteErrorPage(message: '用户参数无效，请返回后重试。');
          }
          return BiliUserPage(
            args: resolved,
            authService: inject<BiliAuthService>(),
            userService: inject<BiliUserService>(),
            userDynamicService: inject<BiliUserDynamicService>(),
            videoService: inject<BiliVideoService>(),
          );
        },
      )
      ..route(
        '/bili/video',
        child: (context, state) {
          final args = state.arguments;
          final resolved = args is BiliVideoRouteArgs
              ? args
              : BiliVideoRouteArgs(
                  bvid: state.uri.queryParameters['bvid'] ?? '',
                  aid: int.tryParse(state.uri.queryParameters['aid'] ?? '') ?? 0,
                  cid: int.tryParse(state.uri.queryParameters['cid'] ?? '') ?? 0,
                  seasonId: int.tryParse(
                    state.uri.queryParameters['seasonId'] ?? '',
                  ),
                  title: state.uri.queryParameters['title'] ?? '',
                );
          if (resolved.bvid.isEmpty &&
              resolved.aid <= 0 &&
              !resolved.isBangumiMode) {
            return const RouteErrorPage(message: '视频参数无效，请返回后重试。');
          }
          return BiliVideoDetailPage(
            args: resolved,
            toview: inject<BiliToviewStore>(),
            authService: inject<BiliAuthService>(),
            videoService: inject<BiliVideoService>(),
            commentService: inject<BiliCommentService>(),
            danmakuService: inject<BiliDanmakuService>(),
          );
        },
      )
      ..route(
        '/bili/player',
        child: (context, state) {
          final args = state.arguments;
          if (args is! BiliPlayerRouteArgs) {
            return const RouteErrorPage(message: '播放参数无效，请返回后重试。');
          }
          return BiliPlayerPage(
            args: args,
            toview: inject<BiliToviewStore>(),
            authService: inject<BiliAuthService>(),
            videoService: inject<BiliVideoService>(),
            danmakuService: inject<BiliDanmakuService>(),
          );
        },
      )
      ..route(
        '/bili/live',
        child: (context, state) {
          final args = state.arguments;
          final resolved = args is BiliLiveRouteArgs
              ? args
              : BiliLiveRouteArgs(
                  roomId:
                      int.tryParse(state.uri.queryParameters['roomId'] ?? '') ??
                          0,
                  title: state.uri.queryParameters['title'] ?? '',
                );
          if (resolved.roomId <= 0) {
            return const RouteErrorPage(message: '直播间参数无效，请返回后重试。');
          }
          return BiliLivePage(
            args: resolved,
            authService: inject<BiliAuthService>(),
            liveService: inject<BiliLiveService>(),
            danmakuService: inject<BiliLiveDanmakuService>(),
          );
        },
      )
      ..route(
        '/timeline/',
        provide: (scoped) =>
            scoped.add<TimelineController>(TimelineController.new),
        child: (context, state) => TimelinePage(
          controller: context.read<TimelineController>(),
        ),
      )
      ..route(
        '/library',
        guards: [(state) => '/tab/library/'],
        child: (context, state) => const SizedBox.shrink(),
        transition: TransitionType.none,
      )
      ..module(videoModule)
      ..route(
        ImageViewer.routePath,
        child: (context, state) {
          final args = state.arguments;
          if (args is! ImageViewerRouteArgs) {
            return const RouteErrorPage(message: '图片预览参数无效，请返回后重试。');
          }
          return ImageViewer(
            imageUrls: args.imageUrls,
            initialIndex: args.initialIndex,
            heroTag: args.heroTag,
          );
        },
        transition: _imagePreviewTransition,
      )
      ..module(infoModule)
      ..module(settingsModule)
      ..module(searchModule)
      ..module(localModule)
      ..module(mangaModule)
      ..module(mangaServerModule)
      ..module(neosekaiModule)
      ..module(jellyfinModule);
  },
);
