import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/pages/collect/collect_controller.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/pages/history/history_controller.dart';
import 'package:kazumi/pages/local/local_history_controller.dart';
import 'package:kazumi/pages/manga/manga_library_controller.dart';
import 'package:kazumi/pages/my/my_controller.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/repositories/collect_crud_repository.dart';
import 'package:kazumi/repositories/collect_repository.dart';
import 'package:kazumi/repositories/download_repository.dart';
import 'package:kazumi/repositories/danmaku_shield_repository.dart';
import 'package:kazumi/repositories/danmaku_source_memory_repository.dart';
import 'package:kazumi/repositories/history_repository.dart';
import 'package:kazumi/repositories/local_history_repository.dart';
import 'package:kazumi/repositories/manga_repository.dart';
import 'package:kazumi/repositories/playback_memory_repository.dart';
import 'package:kazumi/repositories/search_history_repository.dart';
import 'package:kazumi/services/backup/backup_controller.dart';
import 'package:kazumi/services/backup/backup_service.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_comment.dart';
import 'package:kazumi/services/bili/bili_danmaku.dart';
import 'package:kazumi/services/bili/bili_image_saver.dart';
import 'package:kazumi/services/bili/bili_live.dart';
import 'package:kazumi/services/bili/bili_live_danmaku.dart';
import 'package:kazumi/services/bili/bili_search.dart';
import 'package:kazumi/services/bili/bili_toview_store.dart';
import 'package:kazumi/services/bili/bili_user.dart';
import 'package:kazumi/services/bili/bili_user_dynamic.dart';
import 'package:kazumi/services/bili/bili_video.dart';
import 'package:kazumi/services/download/download_manager.dart';
import 'package:kazumi/services/jellyfin/jellyfin_playback_reporter.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/local/local_media_picker_service.dart';
import 'package:kazumi/services/manga/manga_archive_service.dart';
import 'package:kazumi/services/manga/manga_picker_service.dart';
import 'package:kazumi/services/manga/manga_scanner_service.dart';
import 'package:kazumi/services/manga_server/manga_server_service.dart';
import 'package:kazumi/services/neosekai/neosekai_service.dart';
import 'package:kazumi/services/network/network_connectivity_monitor.dart';
import 'package:kazumi/services/network/service_host.dart';
import 'package:kazumi/services/player/audio_controller.dart';
import 'package:kazumi/services/player/history_playback_service.dart';
import 'package:kazumi/services/shaders/shader_asset_service.dart';
import 'package:kazumi/services/sync/danmaku_shield_sync_service.dart';
import 'package:kazumi/services/sync/webdav.dart';

/// Root-owned application data and cross-feature coordinators.
///
/// This module intentionally has no path, so its registrations live for the
/// whole application. Page and feature-local state belongs in route `provide`
/// callbacks or path-bearing modules instead.
final coreModule = createModule(
  register: (c) {
    c
      // Repository layer.
      ..addSingleton<ICollectRepository>(CollectRepository.new)
      ..addSingleton<ISearchHistoryRepository>(SearchHistoryRepository.new)
      ..addSingleton<ICollectCrudRepository>(CollectCrudRepository.new)
      ..addSingleton<IHistoryRepository>(HistoryRepository.new)
      ..addSingleton<IDownloadRepository>(DownloadRepository.new)
      ..addSingleton<IDanmakuShieldRepository>(DanmakuShieldRepository.new)
      ..addSingleton<IDanmakuSourceMemoryRepository>(
        () => DanmakuSourceMemoryRepository(),
      )
      ..addSingleton<ILocalHistoryRepository>(LocalHistoryRepository.new)
      ..addSingleton<IMangaRepository>(MangaRepository.new)
      ..addSingleton<IPlaybackMemoryRepository>(PlaybackMemoryRepository.new)
      // Service layer.
      ..addSingleton<IDownloadManager>(DownloadManager.new)
      ..addSingleton<AudioController>(AudioController.new)
      ..addSingleton<HistoryPlaybackService>(HistoryPlaybackService.new)
      ..addSingleton<ShaderAssetService>(ShaderAssetService.new)
      ..addSingleton<WebDav>(WebDav.new)
      ..addSingleton<DanmakuShieldSyncService>(DanmakuShieldSyncService.new)
      ..addSingleton<LocalMediaPickerService>(LocalMediaPickerService.new)
      ..addSingleton<MangaArchiveService>(MangaArchiveService.new)
      ..addSingleton<MangaScannerService>(
        (MangaArchiveService archiveService) => MangaScannerService(
          archiveService: archiveService,
        ),
      )
      ..addSingleton<MangaPickerService>(MangaPickerService.new)
      ..addSingleton<JellyfinService>(JellyfinService.new)
      ..addSingleton<JellyfinPlaybackReporter>(JellyfinPlaybackReporter.new)
      ..addSingleton<MangaServerService>(MangaServerService.new)
      ..addSingleton<NeoSekaiService>(NeoSekaiService.new)
      ..addSingleton<BiliAuthService>(BiliAuthService.new)
      ..addSingleton<BiliClient>((BiliAuthService auth) => auth.client)
      ..addSingleton<BiliToviewStore>(BiliToviewStore.new)
      ..addSingleton<BiliSearchService>(
        (BiliClient client) => BiliSearchService(client),
      )
      ..addSingleton<BiliLiveService>(
        (BiliClient client) => BiliLiveService(client),
      )
      ..addSingleton<BiliVideoService>(
        (BiliClient client, BiliAuthService auth) =>
            BiliVideoService(client, authService: auth),
      )
      ..addSingleton<BiliCommentService>(
        (BiliClient client) => BiliCommentService(client),
      )
      ..addSingleton<BiliDanmakuService>(
        (BiliClient client) => BiliDanmakuService(client),
      )
      ..addSingleton<BiliLiveDanmakuService>(
        (BiliClient client) => BiliLiveDanmakuService(client),
      )
      ..addSingleton<BiliUserService>(
        (BiliClient client) => BiliUserService(client),
      )
      ..addSingleton<BiliUserDynamicService>(
        (BiliClient client) => BiliUserDynamicService(client),
      )
      ..addSingleton<BiliImageSaver>(
        (BiliClient client) => BiliImageSaver(client),
      )
      ..addSingleton<ServiceHostRegistry>(() => ServiceHostRegistry.instance)
      ..addSingleton<NetworkConnectivityMonitor>(
        () => NetworkConnectivityMonitor.instance,
      )
      // Cross-feature state and coordinators.
      ..addSingleton<PluginsController>(PluginsController.new)
      ..addSingleton<CollectController>(CollectController.new)
      ..addSingleton<HistoryController>(HistoryController.new)
      ..addSingleton<MyController>(MyController.new)
      ..addSingleton<DownloadController>(DownloadController.new)
      ..addSingleton<LocalHistoryController>(LocalHistoryController.new)
      ..addSingleton<MangaLibraryController>(
        (
          IMangaRepository repository,
          MangaScannerService scannerService,
          MangaPickerService pickerService,
          MangaArchiveService archiveService,
        ) =>
            MangaLibraryController(
          repository: repository,
          scannerService: scannerService,
          pickerService: pickerService,
          archiveService: archiveService,
        ),
      )
      ..addSingleton<BackupService>(
        (
          PluginsController pluginsController,
          CollectController collectController,
          HistoryController historyController,
          MyController myController,
          IDanmakuShieldRepository danmakuShieldRepository,
          JellyfinService jellyfinService,
          WebDav webDav,
        ) =>
            BackupService(
          pluginsController: pluginsController,
          collectController: collectController,
          historyController: historyController,
          myController: myController,
          danmakuShieldRepository: danmakuShieldRepository,
          jellyfinService: jellyfinService,
          webDav: webDav,
        ),
      )
      ..addSingleton<BackupController>(
        (BackupService service) => BackupController(service),
      );
  },
);
