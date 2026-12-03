import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/pages/library/library_tab_state.dart';
import 'package:kazumi/pages/library/media_library_page.dart';
import 'package:kazumi/pages/local/local_history_controller.dart';
import 'package:kazumi/pages/manga/manga_library_controller.dart';
import 'package:kazumi/services/jellyfin/jellyfin_playback_reporter.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/local/local_media_picker_service.dart';
import 'package:kazumi/services/manga_server/manga_server_service.dart';
import 'package:kazumi/services/neosekai/neosekai_service.dart';

final libraryModule = createModule(
  path: '/library',
  register: (c) {
    c.route(
      '/',
      transition: TransitionType.none,
      child: (context, state) => MediaLibraryPage(
        jellyfinService: inject<JellyfinService>(),
        playbackReporter: inject<JellyfinPlaybackReporter>(),
        localHistoryController: inject<LocalHistoryController>(),
        localPickerService: inject<LocalMediaPickerService>(),
        mangaLibraryController: inject<MangaLibraryController>(),
        mangaServerService: inject<MangaServerService>(),
        neosekaiService: inject<NeoSekaiService>(),
        tabState: inject<MediaLibraryTabState>(),
      ),
    );
  },
);
