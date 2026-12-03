import 'package:kazumi/modules/player/playback_memory_models.dart';
import 'package:kazumi/pages/player/controller/player_audio_preference.dart';
import 'package:kazumi/services/video_source/video_source_format.dart';

class PlaybackInitParams {
  final String videoUrl;
  final int offset;
  final bool isLocalPlayback;
  final VideoSourceFormat videoSourceFormat;
  final int bangumiId;
  final String pluginName;
  final int episode;
  final int danmakuEpisodeNumber;
  final String pageUrl;

  /// Parsed title number online, downloaded episode number offline.
  final int? sortNumber;
  final Map<String, String> httpHeaders;
  final bool adBlockerEnabled;
  final String episodeTitle;
  final String referer;
  final int currentRoad;
  final String? coverUrl;
  final String? bangumiName;
  final List<String> initialExternalSubtitles;
  final Map<String, String> initialExternalSubtitleTitles;
  final Map<String, ExternalSubtitleMeta> externalSubtitleMeta;
  final List<PlayerAudioTrackHint> audioTrackHints;
  final String? originalLanguage;
  final PlaybackMemoryContext? memoryContext;
  final bool isLocalFileMode;
  final bool bypassProxy;

  const PlaybackInitParams({
    required this.videoUrl,
    required this.offset,
    required this.isLocalPlayback,
    required this.bangumiId,
    required this.pluginName,
    required this.episode,
    required this.danmakuEpisodeNumber,
    required this.httpHeaders,
    required this.adBlockerEnabled,
    required this.episodeTitle,
    required this.referer,
    required this.currentRoad,
    this.videoSourceFormat = VideoSourceFormat.auto,
    this.pageUrl = '',
    this.sortNumber,
    this.coverUrl,
    this.bangumiName,
    this.initialExternalSubtitles = const [],
    this.initialExternalSubtitleTitles = const {},
    this.externalSubtitleMeta = const {},
    this.audioTrackHints = const [],
    this.originalLanguage,
    this.memoryContext,
    this.isLocalFileMode = false,
    this.bypassProxy = false,
  });

  PlaybackInitParams copyWith({
    String? videoUrl,
    int? offset,
    VideoSourceFormat? videoSourceFormat,
    Map<String, String>? httpHeaders,
    List<String>? initialExternalSubtitles,
    Map<String, String>? initialExternalSubtitleTitles,
    Map<String, ExternalSubtitleMeta>? externalSubtitleMeta,
    List<PlayerAudioTrackHint>? audioTrackHints,
    String? originalLanguage,
    PlaybackMemoryContext? memoryContext,
  }) {
    return PlaybackInitParams(
      videoUrl: videoUrl ?? this.videoUrl,
      offset: offset ?? this.offset,
      isLocalPlayback: isLocalPlayback,
      videoSourceFormat: videoSourceFormat ?? this.videoSourceFormat,
      bangumiId: bangumiId,
      pluginName: pluginName,
      episode: episode,
      danmakuEpisodeNumber: danmakuEpisodeNumber,
      pageUrl: pageUrl,
      sortNumber: sortNumber,
      httpHeaders: httpHeaders ?? this.httpHeaders,
      adBlockerEnabled: adBlockerEnabled,
      episodeTitle: episodeTitle,
      referer: referer,
      currentRoad: currentRoad,
      coverUrl: coverUrl,
      bangumiName: bangumiName,
      initialExternalSubtitles:
          initialExternalSubtitles ?? this.initialExternalSubtitles,
      initialExternalSubtitleTitles:
          initialExternalSubtitleTitles ?? this.initialExternalSubtitleTitles,
      externalSubtitleMeta: externalSubtitleMeta ?? this.externalSubtitleMeta,
      audioTrackHints: audioTrackHints ?? this.audioTrackHints,
      originalLanguage: originalLanguage ?? this.originalLanguage,
      memoryContext: memoryContext ?? this.memoryContext,
      isLocalFileMode: isLocalFileMode,
      bypassProxy: bypassProxy,
    );
  }
}

class SyncPlayChatMessage {
  final String username;
  final String message;
  final bool fromRemote;
  final DateTime time;

  SyncPlayChatMessage({
    required this.username,
    required this.message,
    this.fromRemote = true,
    DateTime? time,
  }) : time = time ?? DateTime.now();
}
