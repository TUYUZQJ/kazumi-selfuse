import 'package:kazumi/modules/danmaku/danmaku_episode_response.dart';

/// Response of `/api/v2/search/episodes`.
///
/// Entries carry no cover, rating or air date, unlike `/api/v2/search/anime`.
class DanmakuSearchAnime {
  final int animeId;
  final String animeTitle;
  final String typeDescription;

  /// 搜索结果中可能附带的分集列表（长篇可能被截断，需按需再查 `/api/v2/bangumi/{id}`）。
  final List<DanmakuEpisode> episodes;

  const DanmakuSearchAnime({
    required this.animeId,
    required this.animeTitle,
    required this.typeDescription,
    this.episodes = const <DanmakuEpisode>[],
  });

  factory DanmakuSearchAnime.fromJson(Map<String, dynamic> json) {
    final rawEpisodes = json['episodes'];
    final parsedEpisodes = <DanmakuEpisode>[];
    if (rawEpisodes is List) {
      for (final item in rawEpisodes) {
        if (item is Map) {
          final episodeId = _readInt(item['episodeId']);
          if (episodeId != null && episodeId > 0) {
            final rawTitle = item['episodeTitle'];
            parsedEpisodes.add(
              DanmakuEpisode(
                episodeId: episodeId,
                episodeTitle: rawTitle?.toString() ?? '',
              ),
            );
          }
        }
      }
    }
    return DanmakuSearchAnime(
      animeId: _readInt(json['animeId']) ?? 0,
      animeTitle: (json['animeTitle'] ?? '').toString(),
      typeDescription: (json['typeDescription'] ?? '').toString(),
      episodes: parsedEpisodes,
    );
  }

  static int? _readInt(Object? value) {
    if (value is int) return value;
    if (value is num && value.isFinite) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }
}

class DanmakuSearchResponse {
  final List<DanmakuSearchAnime> animes;

  /// Result set was truncated; the user should narrow the keyword.
  final bool hasMore;

  const DanmakuSearchResponse({
    required this.animes,
    required this.hasMore,
  });

  factory DanmakuSearchResponse.fromJson(Map<String, dynamic> json) {
    final rawList = json['animes'];
    final list = rawList is List ? rawList : const <dynamic>[];
    final animes = <DanmakuSearchAnime>[];
    for (final item in list) {
      if (item is Map<String, dynamic>) {
        animes.add(DanmakuSearchAnime.fromJson(item));
      } else if (item is Map) {
        animes.add(
          DanmakuSearchAnime.fromJson(
            item.map((k, v) => MapEntry(k.toString(), v)),
          ),
        );
      }
    }
    return DanmakuSearchResponse(
      animes: animes,
      hasMore: json['hasMore'] == true,
    );
  }
}
