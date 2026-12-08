import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/pages/about/about_module.dart';
import 'package:kazumi/pages/bili/bili_settings_page.dart';
import 'package:kazumi/pages/download/download_page_module.dart';
import 'package:kazumi/pages/history/history_module.dart';
import 'package:kazumi/pages/jellyfin/jellyfin_settings_page.dart';
import 'package:kazumi/pages/logs/logs_page.dart';
import 'package:kazumi/pages/manga_server/manga_server_editor_page.dart';
import 'package:kazumi/pages/manga_server/manga_server_route_args.dart';
import 'package:kazumi/pages/manga_server/manga_servers_settings_page.dart';
import 'package:kazumi/pages/neosekai/neosekai_settings_page.dart';
import 'package:kazumi/pages/plugin_editor/plugin_module.dart';
import 'package:kazumi/pages/settings/audio_language_settings_page.dart';
import 'package:kazumi/pages/settings/backup_settings_page.dart';
import 'package:kazumi/pages/settings/danmaku/dandan_credentials_settings_page.dart';
import 'package:kazumi/pages/settings/audio_boost_settings_page.dart';
import 'package:kazumi/pages/settings/danmaku/danmaku_server_settings_page.dart';
import 'package:kazumi/pages/settings/danmaku/danmaku_module.dart';
import 'package:kazumi/pages/settings/decoder_settings.dart';
import 'package:kazumi/pages/settings/displaymode_settings.dart';
import 'package:kazumi/pages/settings/download_settings.dart';
import 'package:kazumi/pages/settings/interface_settings.dart';
import 'package:kazumi/pages/settings/keyboard_settings.dart';
import 'package:kazumi/pages/settings/navigation_settings_page.dart';
import 'package:kazumi/pages/settings/playback_diagnostics_page.dart';
import 'package:kazumi/pages/settings/player_settings.dart';
import 'package:kazumi/pages/settings/proxy/proxy_module.dart';
import 'package:kazumi/pages/settings/renderer_settings.dart';
import 'package:kazumi/pages/settings/service_hosts_page.dart';
import 'package:kazumi/pages/settings/settings_page.dart';
import 'package:kazumi/pages/settings/storage_settings.dart';
import 'package:kazumi/pages/settings/super_resolution_settings.dart';
import 'package:kazumi/pages/settings/sync/bangumi_sync_page.dart';
import 'package:kazumi/pages/settings/sync/sync_settings_page.dart';
import 'package:kazumi/pages/settings/sync/webdav_server_page.dart';
import 'package:kazumi/pages/settings/sync/webdav_sync_page.dart';
import 'package:kazumi/pages/settings/theme_settings_page.dart';
import 'package:kazumi/pages/settings/update_settings.dart';
import 'package:kazumi/request/config/api_endpoints.dart';
import 'package:kazumi/services/bili/bili_auth.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:kazumi/services/manga_server/manga_server_service.dart';
import 'package:kazumi/services/neosekai/neosekai_service.dart';
import 'package:kazumi/services/sync/danmaku_shield_sync_service.dart';

final settingsModule = createModule(
  path: '/settings',
  register: (c) {
    c.route(
      '/',
      child: (context, state) => SettingsPage(location: state.uri.path),
      children: (sub) {
        sub
          ..route('/', child: (context, state) => const SettingsIndexPage())
          ..route('/sync', child: (context, state) => const SyncSettingsPage())
          ..route('/bangumi/',
              child: (context, state) => const BangumiSyncPage())
          ..route('/webdav/',
              child: (context, state) => WebDavSyncPage(
                    danmakuShieldSync: inject<DanmakuShieldSyncService>(),
                  ))
          ..route('/webdav/editor',
              child: (context, state) => const WebDavServerPage())
          ..route(
            '/update',
            child: (context, state) => const UpdateSettingsPage(),
          )
          ..route('/storage',
              child: (context, state) => const StorageSettingsPage())
          ..route('/storage/logs', child: (context, state) => const LogsPage())
          ..route('/backup',
              child: (context, state) => const BackupSettingsPage())
          ..route('/theme',
              child: (context, state) => const ThemeSettingsPage())
          ..route(
            '/theme/display',
            child: (context, state) => const SetDisplayMode(),
          )
          ..route(
            '/keyboard',
            child: (context, state) => const KeyboardSettingsPage(),
          )
          ..route('/player',
              child: (context, state) => const PlayerSettingsPage())
          ..route(
            '/player/audio-language',
            child: (context, state) => const AudioLanguageSettingsPage(),
          )
          ..route(
            '/player/decoder',
            child: (context, state) => const DecoderSettings(),
          )
          ..route(
            '/player/renderer',
            child: (context, state) => const RendererSettings(),
          )
          ..route(
            '/player/diagnostics',
            child: (context, state) => const PlaybackDiagnosticsPage(),
          )
          ..route(
            '/interface',
            child: (context, state) => const InterfaceSettingsPage(),
          )
          ..route(
            '/interface/navigation',
            child: (context, state) => const NavigationSettingsPage(),
          )
          ..module(proxyModule)
          ..route(
            '/service-hosts',
            child: (context, state) => const ServiceHostsPage(),
          )
          ..route(
            '/player/super',
            child: (context, state) => const SuperResolutionSettings(),
          )
          ..module(aboutModule)
          ..module(pluginModule)
          ..module(danmakuModule)
          ..route(
            '/dandan-credentials',
            child: (context, state) => const DandanCredentialsSettingsPage(),
          )
          ..route(
            '/danmaku-server',
            child: (context, state) => const DanmakuServerSettingsPage(),
          )          ..route(
            '/player/audio-boost',
            child: (context, state) => const AudioBoostSettingsPage(),
          )
          ..route(
            '/download-settings',
            child: (context, state) => const DownloadSettingsPage(),
          )
          ..route(
            '/jellyfin',
            child: (context, state) => JellyfinSettingsPage(
              jellyfinService: inject<JellyfinService>(),
            ),
          )
          ..route(
            '/manga-servers',
            child: (context, state) => MangaServersSettingsPage(
              mangaServerService: inject<MangaServerService>(),
            ),
          )
          ..route(
            '/manga-servers/editor',
            child: (context, state) {
              final args = state.arguments;
              final serverId =
                  args is MangaServerEditorRouteArgs ? args.serverId : null;
              return MangaServerEditorPage(
                mangaServerService: inject<MangaServerService>(),
                serverId: serverId,
              );
            },
          )
          ..route(
            '/neosekai',
            child: (context, state) => NeoSekaiSettingsPage(
              service: inject<NeoSekaiService>(),
            ),
          )
          ..route(
            '/bili',
            child: (context, state) => BiliSettingsPage(
              authService: inject<BiliAuthService>(),
            ),
          );
      },
    );
    c
      // Root route: the license browser must cover the settings shell.
      ..route(
        '/about/license',
        child: (context, state) => const LicensePage(
          applicationName: 'Kazumi',
          applicationVersion: ApiEndpoints.version,
          applicationLegalese: 'Kazumi · GNU General Public License v3.0',
        ),
      )
      ..module(historyModule)
      ..module(downloadModule);
  },
);
