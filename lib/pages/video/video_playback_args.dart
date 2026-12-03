import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/modules/roads/road_module.dart';
import 'package:kazumi/plugins/plugins.dart';

/// Route arguments for '/video/'. Entry points hand playback context over
/// through the route instead of pre-filling a shared controller, which lets
/// [VideoPageController] live and die with the route.
sealed class VideoPlaybackArgs {
  const VideoPlaybackArgs();
}

class OnlineVideoPlaybackArgs extends VideoPlaybackArgs {
  const OnlineVideoPlaybackArgs({
    required this.bangumiItem,
    required this.plugin,
    required this.title,
    required this.src,
    required this.roads,
  });

  final BangumiItem bangumiItem;
  final Plugin plugin;
  final String title;
  final String src;
  final List<Road> roads;
}

class OfflineVideoPlaybackArgs extends VideoPlaybackArgs {
  const OfflineVideoPlaybackArgs({
    required this.bangumiItem,
    required this.pluginName,
    required this.episodeNumber,
    required this.road,
    required this.downloadedEpisodes,
  });

  final BangumiItem bangumiItem;
  final String pluginName;
  final int episodeNumber;
  final int road;
  final List<DownloadEpisode> downloadedEpisodes;
}

class LocalFileVideoPlaybackArgs extends VideoPlaybackArgs {
  const LocalFileVideoPlaybackArgs({
    required this.uri,
    required this.title,
    this.filePath,
    this.isContentUri = false,
    this.initialOffset = 0,
    this.preferredSubtitlePath,
  });

  final String uri;
  final String title;
  final String? filePath;
  final bool isContentUri;
  final int initialOffset;
  final String? preferredSubtitlePath;
}

class JellyfinVideoPlaybackArgs extends VideoPlaybackArgs {
  const JellyfinVideoPlaybackArgs({
    required this.seriesTitle,
    required this.episodes,
    this.seriesId,
    this.initialEpisodeIndex = 0,
  });

  /// Series title for TV shows, or movie title for a single movie.
  final String seriesTitle;

  /// Optional Jellyfin Series ID for series-level track/subtitle memory.
  final String? seriesId;

  /// Ordered playable Jellyfin items (1 for a movie, N for a series).
  final List<JellyfinPlayableItem> episodes;

  /// 0-based index into [episodes] to start playing.
  final int initialEpisodeIndex;
}
