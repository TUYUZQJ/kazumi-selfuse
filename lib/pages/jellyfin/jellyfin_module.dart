import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/pages/jellyfin/jellyfin_library_page.dart';
import 'package:kazumi/pages/jellyfin/jellyfin_series_page.dart';
import 'package:kazumi/pages/route_error_page.dart';
import 'package:kazumi/services/jellyfin/jellyfin_playback_reporter.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';

final jellyfinModule = createModule(
  path: '/jellyfin',
  register: (c) {
    c
      ..route(
        '/',
        child: (context, state) => JellyfinLibraryPage(
          jellyfinService: inject<JellyfinService>(),
          playbackReporter: inject<JellyfinPlaybackReporter>(),
        ),
      )
      ..route(
        '/series',
        child: (context, state) {
          final args = state.arguments;
          if (args is! JellyfinMediaItem) {
            return const RouteErrorPage(message: '剧集参数无效，请返回后重试。');
          }
          return JellyfinSeriesPage(
            series: args,
            jellyfinService: inject<JellyfinService>(),
            playbackReporter: inject<JellyfinPlaybackReporter>(),
          );
        },
      );
  },
);
